# Production SOL101 shell derivatives shared by the standalone adjoint and
# grouped sizing. Reassemble once to capture the element calls. Never refactor
# or perturb the model for individual thicknesses.
function _sol101_shell_operator(results)
    model = _adjoint_forward_copy(results)
    native = parentmodule(@__MODULE__)
    membrane = native._sol101_static_membrane_incomp_enabled(model)
    packet = analytic_shell_contexts(model; sol101_context=true, membrane_incomp=membrane)
    K, ids, X, ndof, node_R, _, mpc, normals, _ = packet.assembly
    ndof == results["ndof"] && ids == results["id_map"] &&
        X == results["node_coords"] && node_R == results["node_R"] &&
        mpc == get(results,"rbe3_map",Dict()) ||
        error("[ADJOINT] Shell capture changed the forward coordinates or constraints")
    for sc in results["subcases"]
        original = get(sc,"K",results["K"])
        isapprox(K, original; rtol=1e-11, atol=0.) ||
            error("[ADJOINT] Shell capture differs from the forward stiffness. Rerun SOL101 with unchanged settings.")
    end
    by_pid = Dict{String,Vector{Int}}()
    for eid in sort!(collect(keys(packet.contexts)))
        push!(get!(by_pid,string(packet.contexts[eid].pid),Int[]),eid)
    end
    (;model,contexts=packet.contexts, by_pid, ids, X, node_R, normals)
end

# Keep only the element-local products, so storage scales with element count,
# even when each shell is assigned a separate property.
function _sol101_thickness_product(op, pid, u)
    contributions = Tuple{Vector{Int},Vector{Float64}}[]
    for eid in get(op.by_pid, pid, Int[])
        tangent = analytic_shell_tangent(op.contexts[eid], (thickness=1.,))
        dofs = collect(Int,tangent.dofs)
        push!(contributions,(dofs,tangent.dKe * u[dofs]))
    end
    contributions
end

function _sol101_thickness_sensitivity(op, dv, u, lambda, explicit, cache)
    pids = _dkdx_id_key.(dv["pids"])
    !isempty(pids) && allunique(pids) || error("[ADJOINT] Empty or duplicate thickness property IDs")
    values = Dict{String,Float64}()
    for pid in pids
        products = get!(cache,pid) do
            _sol101_thickness_product(op,pid,u)
        end
        implicit = sum((dot(view(lambda,dofs),v) for (dofs,v) in products);init=0.)
        label = "PID_" * pid
        values[label] = get(explicit,label,0.) - implicit
    end
    values
end

function _sol101_stress_eids(resp,model)
    resp["type"]=="von_mises" && return [Int(resp["eid"])]
    resp["type"]=="ks_von_mises" && return _ks_resolve_eids(resp,model)
    Int[]
end

function _sol101_vm_weights(resp, stresses)
    resp["type"]=="von_mises" && return only(stresses), [1.]
    scale = Float64(get(resp,"sigma_ref",1.))
    scale>0 || throw(ArgumentError("KS reference stress must be positive"))
    value, weights = _ks_aggregate(stresses ./ scale;rho=Float64(get(resp,"rho",50.)))
    value, weights ./ scale
end

# An ordinary PSHELL's recovery at fixed geometry and thickness is linear
# in displacement. Use unit basis columns, as for the Boxer stress adjoint.
# The explicit term comes from differentiating the same recovery at fixed u.
function _sol101_stress_linearization(op,resp,eids,u;value_only=false)
    side = _shell_response_bottom_surface(get(resp,"surface","top")) ? "z1" : "z2"
    direction = (thickness=1.,)
    stresses = Float64[]
    records = Any[]
    # Mixed KS sets can include several beam samples per element. Compute
    # their weights together with the native shell samples.
    other = filter(id -> !haskey(op.contexts,id),eids)
    length(other)==length(eids) && return nothing
    for eid in eids
        haskey(op.contexts,eid) || continue
        ctx = op.contexts[eid]
        prop = ctx.model["PSHELLs"][string(ctx.pid)]
        _guard_default_pshell_stress_response!((prop_type=get(prop,"TYPE","PSHELL"),prop=prop))
        if value_only
            s = analytic_shell_recovery_tangent(ctx,direction,u,op.ids,op.X,op.node_R,op.normals;value_only=true)["stress"][side]
            push!(stresses,first(_von_mises_plane_stress([s["normal_x"],s["normal_y"],s["shear_xy"]])))
            continue
        end
        sample = analytic_shell_stress_tangent(ctx,direction,u,op.ids,op.X,op.node_R,op.normals;surface=side)
        vm,gradient = _von_mises_plane_stress(sample.features)
        push!(stresses,vm)
        push!(records,(ctx,gradient,sample.dfeatures))
    end
    beam_vm, beam_cache = _ks_vm_per_element(other,get(resp,"surface","top"),u,
        op.model,op.ids,op.X,op.node_R,resp)
    all(c -> c!==nothing && c.kind==:beam,beam_cache) ||
        error("[ADJOINT] KS set includes an element without a captured shell or beam recovery")
    value, weights = _sol101_vm_weights(resp,append!(stresses,beam_vm))
    value_only && return (;value)
    rhs = zeros(length(u))
    basis = similar(rhs); fill!(basis,0.)
    explicit = Dict{String,Float64}()
    for ((ctx,gradient,dfeatures),weight) in zip(records,weights)
        iszero(weight) && continue
        key = "PID_$(ctx.pid)"
        explicit[key] = get(explicit,key,0.) + weight*dot(gradient,dfeatures)
        for dof in ctx.dofs
            basis[dof] = 1.
            features = analytic_shell_recovery_tangent(ctx,direction,basis,op.ids,op.X,op.node_R,op.normals;value_only=true)["stress"][side]
            basis[dof] = 0.
            rhs[dof] += weight*(gradient[1]*features["normal_x"] + gradient[2]*features["normal_y"] + gradient[3]*features["shear_xy"])
        end
    end
    beams = Tuple{Float64,Dict{String,Any}}[]
    for (i,c) in enumerate(beam_cache)
        weight = weights[length(records)+i]
        iszero(weight) && continue
        bd = c.bd
        rhs[bd.dofs] .+= weight .* (bd.T12' * (c.dvm_dnormal .* c.coeff' * bd.Ke_loc)')
        push!(beams,(weight,c.response))
    end
    (;value,rhs,explicit,beams)
end

function _sol101_beam_explicit(recovered,dv,model,id_map,X,node_R,u,ndof)
    result = Dict{String,Float64}()
    for (weight,spec) in recovered.beams
        for (k,v) in compute_dr_dx_explicit(spec,dv,model,id_map,X,node_R,u,ndof)
            result[k] = get(result,k,0.) + weight*v
        end
    end
    result
end
