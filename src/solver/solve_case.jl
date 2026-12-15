"""Extract at most `nev` pairs from a bounded symmetric transformed pencil.

The selected Hermitian driver preserves repeated eigenspaces. For a two-sided
magnitude request, value-only end searches determine the two selected vector
ranges; the total number of requested eigenvectors is still exactly `nev`.
"""
function _buckling_symmetric_subset(operator, n::Int, nev::Int, selector::Symbol)
    0 < nev <= n || throw(ArgumentError("Invalid selected buckling eigenpair count"))
    C=zeros(Float64,n,n)
    for j=1:n
        e=zeros(Float64,n);e[j]=1.0
        C[:,j]=operator(e)
    end
    all(isfinite,C) || throw(ArgumentError("Nonfinite symmetric buckling operator"))
    asymmetry=norm(C-C')/max(norm(C),floatmin(Float64))
    asymmetry<=100sqrt(eps(Float64)) || throw(ArgumentError("Buckling operator is not numerically self-adjoint"))
    C .= 0.5 .* (C+C')
    value_candidates=0
    selected=if selector===:LR
        collect(n:-1:n-nev+1)
    elseif selector===:SR
        collect(1:nev)
    elseif selector===:LM
        # Every largest-magnitude root belongs to one of these end ranges.
        # Their overlap is deduplicated by global index, preserving equal
        # eigenvalues as separate directions rather than unique numbers.
        lows=eigvals(Symmetric(C),1:nev)
        highs=eigvals(Symmetric(C),n-nev+1:n)
        candidates=Dict{Int,Float64}(i=>lows[i] for i=1:nev)
        for i=1:nev;candidates[n-nev+i]=highs[i];end
        value_candidates=length(candidates)
        sort!(collect(keys(candidates));by=i->(-abs(candidates[i]),i))[1:nev]
    else
        throw(ArgumentError("Unsupported symmetric buckling selector $selector"))
    end
    ordered=sort(selected)
    values=Dict{Int,Float64}();vectors=Dict{Int,Vector{Float64}}()
    first=1
    while first<=length(ordered)
        last=first
        while last<length(ordered)&&ordered[last+1]==ordered[last]+1;last+=1;end
        range=ordered[first]:ordered[last]
        result=eigen(Symmetric(C),range)
        for (j,index) in enumerate(range)
            values[index]=result.values[j]
            vectors[index]=Vector(result.vectors[:,j])
        end
        first=last+1
    end
    return [values[i] for i in selected],[vectors[i] for i in selected],
        (;converged=nev,numops=n,eigenvalue_only_candidates=value_candidates,
          eigenvectors_requested=nev,operator_asymmetry=asymmetry)
end

# solve_case.jl — Subcase solver orchestrator

@solver_stage "loads" "Assemble applied loads" function _assemble_applied_force(ndof, model, id_map, X, load_id, node_R, rbe3_map;
                                 load_scale::Float64=1.0,
                                 temp_load_id=nothing,
                                 log_rbe3::Bool=true)
    F_applied = zeros(ndof)
    if !isnothing(load_id)
        elem_map = Dict{Int, Any}()
        F_global_accum = zeros(ndof)
        had_disable = haskey(model, "_disable_thermal_in_resolve_loads")
        prev_disable = had_disable ? model["_disable_thermal_in_resolve_loads"] : nothing
        model["_disable_thermal_in_resolve_loads"] = true
        try
            resolve_loads(model, Int(load_id), load_scale, id_map, elem_map, X, F_global_accum)
        finally
            if had_disable
                model["_disable_thermal_in_resolve_loads"] = prev_disable
            else
                delete!(model, "_disable_thermal_in_resolve_loads")
            end
        end
        resolve_thermal_loads(model, temp_load_id, load_scale, id_map, elem_map, X, F_global_accum; node_R=node_R)
        for i in 1:length(id_map)
            idx = (i-1)*6
            F_applied[idx+1:idx+3] = node_R[i]' * view(F_global_accum, idx+1:idx+3)
            F_applied[idx+4:idx+6] = node_R[i]' * view(F_global_accum, idx+4:idx+6)
        end
    elseif !isnothing(temp_load_id)
        elem_map = Dict{Int, Any}()
        F_global_accum = zeros(ndof)
        resolve_thermal_loads(model, temp_load_id, load_scale, id_map, elem_map, X, F_global_accum; node_R=node_R)
        for i in 1:length(id_map)
            idx = (i-1)*6
            F_applied[idx+1:idx+3] = node_R[i]' * view(F_global_accum, idx+1:idx+3)
            F_applied[idx+4:idx+6] = node_R[i]' * view(F_global_accum, idx+4:idx+6)
        end
    end

    if !isempty(rbe3_map)
        n_force_redist = 0
        for (dep_dof, pairs) in rbe3_map
            f_dep = F_applied[dep_dof]
            if abs(f_dep) > 1e-30
                for (ind_dof, coeff) in pairs
                    F_applied[ind_dof] += f_dep * coeff
                end
                F_applied[dep_dof] = 0.0
                n_force_redist += 1
            end
        end
        if n_force_redist > 0 && log_rbe3
            log_msg("[SOLVER] RBE3: Redistributed forces from $n_force_redist dependent DOFs")
        end
    end
    return F_applied
end

function _deterministic_buckling_start_vector(n::Int, ordinal::Int)
    # Reuse the independent counter-hashed streams already used by modal
    # extraction. Phase changes in two sinusoids span at most four directions.
    return _deterministic_sol103_start_vector(n, ordinal)
end

function _buckling_raw_csv_cell(x)
    replace(string(x), "," => ";", "\n" => " ", "\r" => " ")
end

function _write_buckling_raw_eigen_csv(eigenvalues::AbstractVector, path::AbstractString;
                                       buckling_subcase=nothing,
                                       static_subcase=nothing,
                                       backend="",
                                       phase="pre_positive_filter",
                                       requested_modes::Int=0,
                                       requested_modes_internal::Int=0,
                                       eigrl_v1::Float64=0.0,
                                       eigrl_v2::Float64=0.0,
                                       positive_tol::Float64=1e-10)
    isempty(strip(path)) && return
    try
        dir = dirname(path)
        if !isempty(dir) && dir != "." && !isdir(dir)
            mkpath(dir)
        end
        vals = collect(Float64, eigenvalues)
        abs_rank = Dict{Int,Int}()
        for (rank, idx) in enumerate(sortperm(abs.(vals)))
            abs_rank[idx] = rank
        end
        has_range = (eigrl_v1 != 0.0 || eigrl_v2 != 0.0) && eigrl_v2 > eigrl_v1
        range_abs_tol = max(solver_env_float("JFEM_SOL105_RANGE_ABS_TOL", 0.0), 0.0)
        range_rel_tol = max(solver_env_float("JFEM_SOL105_RANGE_REL_TOL", 0.0), 0.0)
        v1_positive_eff = max(eigrl_v1, positive_tol)
        v2_eff = has_range ? eigrl_v2 + max(range_abs_tol, abs(eigrl_v2) * range_rel_tol) : eigrl_v2
        write_header = !isfile(path) || filesize(path) == 0
        open(path, write_header ? "w" : "a") do io
            if write_header
                println(io, "phase,buckling_subcase,static_subcase,backend,raw_index,abs_rank,lambda,abs_lambda,is_positive,in_signed_eigrl_range,in_positive_eigrl_range,eigrl_v1,eigrl_v2,eigrl_v2_eff,requested_modes,requested_modes_internal")
            end
            for (i, lam) in enumerate(vals)
                in_signed_range = !has_range || (lam >= eigrl_v1 && lam <= v2_eff)
                in_positive_range = lam > positive_tol && (!has_range || (lam >= v1_positive_eff && lam <= v2_eff))
                println(io,
                    _buckling_raw_csv_cell(phase), ",",
                    _buckling_raw_csv_cell(buckling_subcase === nothing ? "" : buckling_subcase), ",",
                    _buckling_raw_csv_cell(static_subcase === nothing ? "" : static_subcase), ",",
                    _buckling_raw_csv_cell(backend), ",",
                    i, ",", abs_rank[i], ",", lam, ",", abs(lam), ",",
                    lam > positive_tol, ",", in_signed_range, ",", in_positive_range, ",",
                    eigrl_v1, ",", eigrl_v2, ",", v2_eff, ",",
                    requested_modes, ",", requested_modes_internal)
            end
        end
        log_msg("[BUCKLING] Raw signed eigenvalue trace: $(length(vals)) rows -> $path")
    catch e
        log_msg("[BUCKLING] WARNING: failed to write JFEM_BUCKLING_RAW_EIGEN_CSV -> $path: $(sprint(showerror, e))")
    end
    return
end

# 2026-07-27 (strip Stage 1, Pass B): REMOVED the bounded signed-magnitude auto-selector
# (`_sol105_signedmag_auto_high_pm45_selector`), its 19 threshold accessors and the
# `_sol105_descriptor_quantile` helper that served only them — 223 lines. The selector was a
# whole-model DECK FINGERPRINT: aspect 5.0-6.6 AND h/Lmax 0.0130-0.0145 AND pm45 0.40-0.48 AND
# pm90 0.20-0.25 AND ply_count == 9 exactly AND >= 250 matching PCOMP quads. On a match it
# switched the buckling output to |lambda| ordering, i.e. it changed which eigenvalue a matching
# model reports as mode 1. Reference has no such concept.
@solver_stage "recovery" "Recover displacements, forces, stresses and strains" function _build_results_from_state(ndof, model, id_map, X, node_R, u_global, residual_vector,
                                   snorm_normals, solver_diagnostics;
                                   active_load_id=nothing,
                                   active_load_scale::Float64=1.0,
                                   spc_dofs=nothing, shell_static_fields_capture=nothing, corotational_context=nothing)
    results_json = Dict(
        "displacements" => [],
        "spc_forces" => [],
        "forces" => Dict("cbar" => [], "quad4" => [], "tria3" => [], "crod" => [], "conrod" => [], "celas1" => []),
        "forces_bilin" => Dict("quad4" => [], "tria3" => []),
        "stresses" => Dict("cbar" => [], "quad4" => [], "tria3" => [], "crod" => [], "conrod" => [], "celas1" => [], "ctetra" => [], "chexa" => [], "cpenta" => []),
        "strains" => Dict("cbar" => [], "quad4" => [], "tria3" => [], "crod" => [], "conrod" => [], "celas1" => [], "ctetra" => [], "chexa" => [], "cpenta" => []),
        "solver_diagnostics" => solver_diagnostics,
    )

    spc_mask = spc_dofs === nothing ? nothing : falses(ndof)
    if spc_mask !== nothing
        for dof in spc_dofs
            spc_mask[dof] = true
        end
        # Preserve the owned solve residual for diagnostics without duplicating
        # it as per-GRID dictionaries or serializing it in normal output files.
        results_json["raw_residual_analysis"] = residual_vector
        solver_diagnostics["reaction_recovery"] = Dict(
            "spc_forces_frame" => "BASIC",
            "spc_forces_components" => "SPC_AND_AUTOSPC_ONLY",
            "raw_residual_frame" => "GRID_CD_ANALYSIS",
            "raw_residual_layout" => "id_map order; six components per GRID",
            "support_dofs" => length(spc_dofs),
            "raw_residual_norm" => norm(residual_vector),
            "excluded_residual_norm" => sqrt(sum(abs2(residual_vector[d]) for d in 1:ndof if !spc_mask[d]; init=0.0)),
        )
    end

    u_out = zeros(ndof)
    sorted_nodes = sort(collect(keys(id_map)))
    for nid in sorted_nodes
        idx = id_map[nid]
        base = (idx - 1) * 6
        u_loc = view(u_global, base+1:base+6)

        t_glob = node_R[idx] * u_loc[1:3]
        r_glob = node_R[idx] * u_loc[4:6]
        if corotational_context!==nothing && get(model,"PARAM_LANGLE",1)==1
            r_glob=_corotational_gimbal_rotation(r_glob)
        end

        u_out[base+1:base+3] = t_glob
        u_out[base+4:base+6] = r_glob

        push!(results_json["displacements"], Dict(
            "grid_id" => nid,
            "t1" => t_glob[1], "t2" => t_glob[2], "t3" => t_glob[3],
            "r1" => r_glob[1], "r2" => r_glob[2], "r3" => r_glob[3],
        ))

        r_loc = view(residual_vector, base+1:base+6)
        # Constraint components are defined in the GRID output/analysis frame.
        # Mask there before rotating; masking a basic vector would be wrong for CD != 0.
        r_support = spc_mask === nothing ? r_loc :
            SVector{6,Float64}(ntuple(c -> spc_mask[base+c] ? r_loc[c] : 0.0, 6))
        r_moment=r_support[4:6]
        if corotational_context!==nothing
            r_moment=transpose(CorotationalShell.rotation_left_jacobian(u_loc[4:6]))\r_moment
        end
        r_reac_glob = vcat(node_R[idx] * r_support[1:3], node_R[idx] * r_moment)
        if norm(r_reac_glob) > 1e-20
            push!(results_json["spc_forces"], Dict(
                "grid_id" => nid,
                "t1" => r_reac_glob[1], "t2" => r_reac_glob[2], "t3" => r_reac_glob[3],
                "r1" => r_reac_glob[4], "r2" => r_reac_glob[5], "r3" => r_reac_glob[6],
            ))
        end
    end

    if corotational_context!==nothing
        results_json["nonlinear_rotation_coordinates"]=Dict("internal"=>"GRID_CD_ROTATION_VECTOR",
            "reported"=>get(model,"PARAM_LANGLE",1)==1 ? "BASIC_GIMBAL_Z_Y_X" : "BASIC_ROTATION_VECTOR",
            "grid_cd_rotations"=>[Dict("grid_id"=>nid,"angles"=>get(model,"PARAM_LANGLE",1)==1 ? _corotational_gimbal_rotation(
                node_R[id_map[nid]]*u_global[6id_map[nid]-2:6id_map[nid]];frame=node_R[id_map[nid]]) :
                collect(u_global[6id_map[nid]-2:6id_map[nid]])) for nid in sorted_nodes])
    end
    spc_fx = isempty(results_json["spc_forces"]) ? 0.0 : sum(s["t1"] for s in results_json["spc_forces"])
    spc_fy = isempty(results_json["spc_forces"]) ? 0.0 : sum(s["t2"] for s in results_json["spc_forces"])
    spc_fz = isempty(results_json["spc_forces"]) ? 0.0 : sum(s["t3"] for s in results_json["spc_forces"])
    solver_diagnostics["equilibrium"] = Dict(
        "spc_reaction_sum" => Dict("fx" => spc_fx, "fy" => spc_fy, "fz" => spc_fz),
        "residual" => sqrt(spc_fx^2 + spc_fy^2 + spc_fz^2),
        "relative_residual" => 0.0,
    )

    stresses = Dict{Int, Float64}()
    skip_stress_recovery =
        lowercase(strip(get(ENV, "JFEM_SKIP_STRESS_RECOVERY", "false"))) in ("1", "true", "yes", "on")
    if skip_stress_recovery
        results_json["stress_recovery_skipped"] = true
    else
        recover_shell_stresses!(model, id_map, X, node_R, u_global, snorm_normals, stresses, results_json;
                               static_fields_capture=shell_static_fields_capture,
                               element_displacements=corotational_context===nothing ? nothing :
                                   _corotational_element_distortions(corotational_context,u_global))
        recover_bar_stresses!(
            model, id_map, X, node_R, u_global, stresses, results_json;
            active_load_id=active_load_id,
            active_load_scale=active_load_scale,
        )
        recover_rod_stresses!(model, id_map, X, node_R, u_global, stresses, results_json)
        recover_spring_forces!(model, id_map, u_global, stresses, results_json)
        recover_solid_stresses!(model, id_map, X, node_R, u_global, stresses, results_json)
    end

    return u_out, stresses, results_json
end

@inline function _quad4_is_coplanar(p1::SVector{3,Float64}, p2::SVector{3,Float64},
                                    p3::SVector{3,Float64}, p4::SVector{3,Float64};
                                    tol::Float64=1e-8)
    n = cross(p2 - p1, p3 - p1)
    nn = norm(n)
    nn <= 1e-12 && return false
    return abs(dot(p4 - p1, n / nn)) <= tol * max(norm(p2-p1), norm(p3-p1), norm(p4-p1), 1.0)
end

function _formal_von_karman_shell_supported(model, id_map, X)
    return _formal_von_karman_shell_support_report(model, id_map, X).supported
end

function _formal_von_karman_shell_support_report(model, id_map, X)
    has_shell = false
    total_shell_count = 0
    quad4_count = 0
    tria3_count = 0
    planar_quad_count = 0
    warped_quad_count = 0
    for (_, el) in get(model, "CSHELLs", Dict())
        nids = get(el, "NODES", Int[])
        n = length(nids)
        n in (3, 4) || return (
            supported=false,
            support_class="unsupported",
            unsupported_reason="unsupported_shell_node_count_$n",
            total_shell_count=total_shell_count,
            quad4_count=quad4_count,
            tria3_count=tria3_count,
            planar_quad_count=planar_quad_count,
            warped_quad_count=warped_quad_count,
        )
        any(nid -> !haskey(id_map, nid), nids) && return (
            supported=false,
            support_class="unsupported",
            unsupported_reason="missing_grid_reference",
            total_shell_count=total_shell_count,
            quad4_count=quad4_count,
            tria3_count=tria3_count,
            planar_quad_count=planar_quad_count,
            warped_quad_count=warped_quad_count,
        )
        pid = string(get(el, "PID", 0))
        haskey(model["PSHELLs"], pid) || return (
            supported=false,
            support_class="unsupported",
            unsupported_reason="missing_pshell_property",
            total_shell_count=total_shell_count,
            quad4_count=quad4_count,
            tria3_count=tria3_count,
            planar_quad_count=planar_quad_count,
            warped_quad_count=warped_quad_count,
        )
        prop = model["PSHELLs"][pid]
        if get(prop, "TYPE", "") == "PCOMP_CLT"
            haskey(prop, "Cm") || return (
                supported=false,
                support_class="unsupported",
                unsupported_reason="missing_pcomp_clt_membrane_matrix",
                total_shell_count=total_shell_count,
                quad4_count=quad4_count,
                tria3_count=tria3_count,
                planar_quad_count=planar_quad_count,
                warped_quad_count=warped_quad_count,
            )
        else
            mid = string(get(prop, "MID", 0))
            haskey(model["MATs"], mid) || return (
                supported=false,
                support_class="unsupported",
                unsupported_reason="missing_material",
                total_shell_count=total_shell_count,
                quad4_count=quad4_count,
                tria3_count=tria3_count,
                planar_quad_count=planar_quad_count,
                warped_quad_count=warped_quad_count,
            )
        end
        total_shell_count += 1
        if n == 4
            quad4_count += 1
            i1, i2, i3, i4 = id_map[nids[1]], id_map[nids[2]], id_map[nids[3]], id_map[nids[4]]
            p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
            p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])
            p3 = SVector{3}(X[i3,1], X[i3,2], X[i3,3])
            p4 = SVector{3}(X[i4,1], X[i4,2], X[i4,3])
            if _quad4_is_coplanar(p1, p2, p3, p4)
                planar_quad_count += 1
            else
                warped_quad_count += 1
            end
        else
            tria3_count += 1
        end
        has_shell = true
    end
    has_shell || return (
        supported=false,
        support_class="unsupported",
        unsupported_reason="no_shell_elements",
        total_shell_count=0,
        quad4_count=0,
        tria3_count=0,
        planar_quad_count=0,
        warped_quad_count=0,
    )
    return (
        supported=true,
        support_class=warped_quad_count > 0 ? "warped_fallback" : "planar",
        unsupported_reason="",
        total_shell_count=total_shell_count,
        quad4_count=quad4_count,
        tria3_count=tria3_count,
        planar_quad_count=planar_quad_count,
        warped_quad_count=warped_quad_count,
    )
end

function _formal_shell_membrane_constitutive(model, prop, el, mat, v1, v2, v3, p1, p2; tri::Bool=false)
    if get(prop, "TYPE", "") == "PCOMP_CLT" && haskey(prop, "Cm")
        Cm = copy(prop["Cm"])
        beta =
            if tri
                shell_pcomp_material_rotation(
                    q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_STATIC"),
                    v1, v2, v3, p1, p2,
                    deg2rad(Float64(get(el, "THETA", 0.0))),
                    shell_material_coordinate_id(el),
                    model["CORDs"],
                )
            else
                theta_rad = deg2rad(Float64(get(el, "THETA", 0.0)))
                shell_pcomp_material_rotation(
                    q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_STATIC"),
                    v1, v2, v3, p1, p2, theta_rad,
                    shell_material_coordinate_id(el),
                    model["CORDs"],
                )
            end
        if abs(beta) > 1e-10
            cb = cos(beta); sb = sin(beta)
            c2 = cb^2; s2 = sb^2; cs = cb * sb
            _rotate_constitutive_3x3!(Cm, c2, s2, cs, s2, c2, -cs, -2cs, 2cs, c2-s2)
        end
        return Cm
    end

    h = Float64(get(prop, "T", 0.0))
    E = Float64(get(mat, "E", 0.0))
    nu = Float64(get(mat, "NU", 0.0))
    const_mem = E / max(1 - nu^2, 1e-12)
    return (const_mem .* [1 nu 0; nu 1 0; 0 0 (1-nu)/2]) * h
end

# Automatic selection is deliberately narrower than the explicit experimental
# formal route. Its added energy describes planar isotropic membrane stretching;
# it does not describe laminate coupling, offsets, normal smoothing, solids or
# geometrically nonlinear line elements. CBAR remains an elastic line element.
function _automatic_shell_energy_support(model, id_map, X, snorm_normals)
    report = _formal_von_karman_shell_support_report(model, id_map, X)
    report.supported || return (; supported=false, reason=report.unsupported_reason)
    report.warped_quad_count == 0 || return (; supported=false, reason="warped_shell")
    isempty(snorm_normals) || return (; supported=false, reason="smoothed_shell_normals")
    for family in ("CSOLIDs", "CBEAMs", "CRODs", "CONRODs", "CTUBEs", "CBUSHs")
        isempty(get(model, family, Dict())) || return (; supported=false, reason="unsupported_$family")
    end
    for el in values(get(model, "CSHELLs", Dict()))
        iszero(Float64(get(el, "ZOFFS", 0.0))) || return (; supported=false, reason="shell_offset")
        prop = model["PSHELLs"][string(el["PID"])]
        get(prop, "TYPE", "") == "PCOMP_CLT" && return (; supported=false, reason="composite_shell")
        get(prop, "MID4", 0) == 0 && get(prop, "Bmb", nothing) === nothing ||
            return (; supported=false, reason="membrane_bending_coupling")
        mat = model["MATs"][string(prop["MID"])]
        get(mat, "TYPE", "MAT1") == "MAT1" || return (; supported=false, reason="anisotropic_shell")
    end
    return (; supported=true, reason="planar_isotropic_shell_energy")
end

# Preserve the finite-strain membrane AUTO contract when the explicit
# constraints restrict every shell node to in-plane translations. This is a
# kinematic subspace test, independent of stiffness, AUTOSPC and load size.
# The caller also requires the existing planar isotropic energy scope.
function _explicit_shell_membrane_subspace(model, id_map, X, node_R, spc_id, rbe3_map)
    isempty(rbe3_map) || return false
    shells=get(model,"CSHELLs",Dict())
    isempty(shells) && return false
    fixed=Set{Int}()
    _apply_permanent_grid_constraints!(fixed,model,id_map)
    sets=selected_spc_sets(model,spc_id)
    for spc in get(model,"SPC1s",[])
        Int(spc["SID"]) in sets || continue
        comps=_constraint_grid_components(spc["C"],"SPC/SPC1 $(spc["SID"])")
        for nid in spc["NODES"]
            idx=_constraint_grid_index(id_map,nid,"SPC/SPC1 $(spc["SID"])")
            idx>0 || continue
            for c in comps
                push!(fixed,6(idx-1)+c)
            end
        end
    end
    for el in values(shells)
        ids=[id_map[nid] for nid in el["NODES"]]
        p1=X[ids[1],:];p2=X[ids[2],:];p3=X[ids[3],:]
        normal=cross(p2-p1,p3-p1)
        scale=norm(normal)
        isfinite(scale) && scale>0 || return false
        normal/=scale
        for idx in ids
            all(c->6(idx-1)+c in fixed,4:6) || return false
            for c in 1:3
                6(idx-1)+c in fixed && continue
                # CD basis vectors are unit vectors. Only geometric roundoff
                # is admitted; a genuinely free normal component stays out.
                abs(dot(normal,view(node_R[idx],:,c)))<=64eps(Float64) || return false
            end
        end
    end
    return true
end

function _automatic_linear_line_support(model)
    for family in ("CSHELLs", "CSOLIDs", "CBEAMs", "CRODs", "CONRODs", "CTUBEs", "CBUSHs")
        isempty(get(model, family, Dict())) || return false
    end
    return any(!isempty(get(model, family, Dict())) for family in ("CBARs", "CELAS1s", "CELAS2s"))
end

function _nonlinear_internal_force(K_linear, Kg, u_state; residual_model::Symbol=:tangent_operator)
    linear_force = K_linear * u_state
    geometric_force = Kg * u_state
    internal_force =
        if residual_model === :secant_geometric
            linear_force .+ 0.5 .* geometric_force
        else
            linear_force .+ geometric_force
        end
    return internal_force, linear_force, geometric_force
end

function _nonlinear_residual_metrics(K_linear, Kg, K_eff, F_applied, ndof, model, id_map, spc_id, rbe3_map, u_state;
                                     residual_model::Symbol=:tangent_operator)
    free_dofs, fixed_dofs, bc_diagnostics = compute_free_dofs(
        K_eff, ndof, model, id_map, spc_id, rbe3_map; return_diagnostics=true)
    internal_force, linear_force, geometric_force = _nonlinear_internal_force(
        K_linear, Kg, u_state; residual_model=residual_model)
    residual = internal_force - F_applied
    active_dofs = isempty(free_dofs) ? collect(1:ndof) : free_dofs
    residual_norm = norm(residual[active_dofs])
    internal_force_norm = norm(internal_force[active_dofs])
    linear_force_norm = norm(linear_force[active_dofs])
    geometric_force_norm = norm(geometric_force[active_dofs])
    force_norm = norm(F_applied[active_dofs])
    relative_residual = residual_norm / max(force_norm, 1e-30)
    return (
        residual_vector=residual,
        residual_norm=residual_norm,
        relative_residual=relative_residual,
        internal_force_norm=internal_force_norm,
        linear_force_norm=linear_force_norm,
        geometric_force_norm=geometric_force_norm,
        free_dofs=free_dofs,
        fixed_dofs=fixed_dofs,
        bc_diagnostics=bc_diagnostics,
    )
end

function _evaluate_nonlinear_state(K_linear, F_applied, ndof, model, id_map, X, spc_id, node_R, u_state,
                                   snorm_normals, rbe3_map;
                                   residual_model::Symbol=:tangent_operator,
                                   geometric_stiffness_builder=nothing)
    Kg =
        geometric_stiffness_builder === nothing ?
        assemble_geometric_stiffness(model, id_map, X, node_R, ndof, u_state, snorm_normals, rbe3_map) :
        geometric_stiffness_builder(model, id_map, X, node_R, ndof, u_state, snorm_normals, rbe3_map)
    K_eff = K_linear + Kg
    residual = _nonlinear_residual_metrics(
        K_linear, Kg, K_eff, F_applied, ndof, model, id_map, spc_id, rbe3_map, u_state;
        residual_model=residual_model)
    return (
        Kg=Kg,
        K_eff=K_eff,
        residual_vector=residual.residual_vector,
        residual_norm=residual.residual_norm,
        relative_residual=residual.relative_residual,
        internal_force_norm=residual.internal_force_norm,
        linear_force_norm=residual.linear_force_norm,
        geometric_force_norm=residual.geometric_force_norm,
        free_dofs=residual.free_dofs,
        fixed_dofs=residual.fixed_dofs,
        bc_diagnostics=residual.bc_diagnostics,
    )
end

function _evaluate_nonlinear_state_linear(K_linear, F_applied, ndof, model, id_map, spc_id, u_state, rbe3_map)
    Kg = spzeros(ndof, ndof)
    state = _nonlinear_residual_metrics(K_linear, Kg, K_linear, F_applied,
        ndof, model, id_map, spc_id, rbe3_map, u_state)
    energy = 0.5 * dot(u_state, K_linear * u_state)
    return merge(state, (Kg=Kg, K_eff=K_linear, nonlinear_force_norm=0.0,
        linear_strain_energy=energy, internal_energy=energy,
        potential_energy=energy-dot(F_applied, u_state)))
end

# Historical private helper names retain the VK prefix. The membrane strain
# now includes the complete Green-Lagrange quadratic displacement gradient;
# retaining only transverse slopes loses in-plane rigid-rotation work.
function _formal_vk_quad4_extra_energy(coords::AbstractMatrix, u_loc::AbstractVector{T}, Cm::AbstractMatrix, stride::Int=6) where {T}
    pt = 1.0 / sqrt(3.0)
    gauss_pts = (-pt, -pt, pt, -pt, pt, pt, -pt, pt)
    energy_extra = zero(T)

    for gp in 1:4
        r = gauss_pts[2gp-1]
        s = gauss_pts[2gp]
        dNr, dNs = FEM.shape_derivs_quad(r, s)
        J = [dNr'; dNs'] * coords
        detJ = max(abs(det(J)), T(1e-12))
        dN = inv(J) * [dNr'; dNs']

        ux = zero(T); uy = zero(T); vx = zero(T); vy = zero(T); wx = zero(T); wy = zero(T)
        for a in 1:4
            base = (a-1) * stride
            dNx = dN[1, a]
            dNy = dN[2, a]
            ux += dNx * u_loc[base+1]
            uy += dNy * u_loc[base+1]
            vx += dNx * u_loc[base+2]
            vy += dNy * u_loc[base+2]
            wx += dNx * u_loc[base+3]
            wy += dNy * u_loc[base+3]
        end

        eps_lin = [ux, vy, uy + vx]
        half = T(0.5)
        eps_nl = [half * (ux^2 + vx^2 + wx^2),
                  half * (uy^2 + vy^2 + wy^2),
                  ux * uy + vx * vy + wx * wy]
        N_lin = Cm * eps_lin
        N_tot = Cm * (eps_lin + eps_nl)
        energy_extra += (half * dot(eps_lin + eps_nl, N_tot) - half * dot(eps_lin, N_lin)) * detJ
    end

    return energy_extra
end

function _formal_vk_tria3_extra_energy(coords::AbstractMatrix, u_loc::AbstractVector{T}, Cm::AbstractMatrix, stride::Int=6) where {T}
    x1, y1 = coords[1,1], coords[1,2]
    x2, y2 = coords[2,1], coords[2,2]
    x3, y3 = coords[3,1], coords[3,2]
    area2 = (x2 - x1) * (y3 - y1) - (x3 - x1) * (y2 - y1)
    area = abs(area2) / 2.0
    area < 1e-12 && return zero(T)

    dNdx = [(y2 - y3) / area2, (y3 - y1) / area2, (y1 - y2) / area2]
    dNdy = [(x3 - x2) / area2, (x1 - x3) / area2, (x2 - x1) / area2]

    ux = zero(T); uy = zero(T); vx = zero(T); vy = zero(T); wx = zero(T); wy = zero(T)
    for a in 1:3
        base = (a-1) * stride
        ux += dNdx[a] * u_loc[base+1]
        uy += dNdy[a] * u_loc[base+1]
        vx += dNdx[a] * u_loc[base+2]
        vy += dNdy[a] * u_loc[base+2]
        wx += dNdx[a] * u_loc[base+3]
        wy += dNdy[a] * u_loc[base+3]
    end

    eps_lin = [ux, vy, uy + vx]
    half = T(0.5)
    eps_nl = [half * (ux^2 + vx^2 + wx^2),
              half * (uy^2 + vy^2 + wy^2),
              ux * uy + vx * vy + wx * wy]
    N_lin = Cm * eps_lin
    N_tot = Cm * (eps_lin + eps_nl)
    return area * (half * dot(eps_lin + eps_nl, N_tot) - half * dot(eps_lin, N_lin))
end

# The extra membrane energy depends only on the three translations at
# each node. Differentiate that smaller vector once, then scatter back to
# the six-DOF shell layout. Rotations still enter the linear shell operator.
function _formal_vk_extra_local(energy, coords, u_loc, Cm, n)
    dofs = [6*i+j for i in 0:n-1 for j in 1:3]
    translations = u_loc[dofs]
    f = u -> energy(coords, u, Cm, 3)
    result = ForwardDiff.hessian!(ForwardDiff.DiffResults.HessianResult(translations), f, translations)
    gradient = ForwardDiff.DiffResults.gradient(result)
    hessian = ForwardDiff.DiffResults.hessian(result)
    force = zeros(eltype(gradient),6n)
    tangent = zeros(eltype(hessian),6n,6n)
    force[dofs] = gradient
    for (j,b) in enumerate(dofs), (i,a) in enumerate(dofs)
        tangent[a,b] = 0.5 * (hessian[i,j] + hessian[j,i])
    end
    return force, tangent, ForwardDiff.DiffResults.value(result)
end

_formal_vk_quad4_extra_local(coords,u_loc,Cm) =
    _formal_vk_extra_local(_formal_vk_quad4_extra_energy,coords,u_loc,Cm,4)
_formal_vk_tria3_extra_local(coords,u_loc,Cm) =
    _formal_vk_extra_local(_formal_vk_tria3_extra_energy,coords,u_loc,Cm,3)

function _formal_vk_accumulate_local_contribution!(I_idx::Vector{Int}, J_idx::Vector{Int}, V_val::Vector{Float64},
                                                   f_extra::Vector{Float64}, dofs::Vector{Int},
                                                   f_glob::AbstractVector, K_glob::AbstractMatrix)
    for a in eachindex(dofs)
        f_extra[dofs[a]] += f_glob[a]
    end
    for cidx in eachindex(dofs), ridx in eachindex(dofs)
        val = K_glob[ridx, cidx]
        abs(val) <= 0.0 && continue
        push!(I_idx, dofs[ridx])
        push!(J_idx, dofs[cidx])
        push!(V_val, val)
    end
end

function _formal_vk_tria3_global_contribution(model, prop, el, mat, tri_indices::NTuple{3,Int},
                                              tri_points::NTuple{3,SVector{3,Float64}},
                                              node_R, u_state, snorm_normals;
                                              constitutive_tri::Bool=true,
                                              constitutive_edge::Tuple{SVector{3,Float64},SVector{3,Float64}}=(tri_points[1], tri_points[2]))
    i1, i2, i3 = tri_indices
    p1, p2, p3 = tri_points
    v1, v2, v3 = shell_element_frame_fast(p1, p2, p3, p3, 3)
    v1, v2, v3 = apply_snorm_to_frame(v1, v2, v3, [i1, i2, i3], snorm_normals)
    Rel_t = Matrix(vcat(v1', v2', v3'))
    c = (p1 + p2 + p3) / 3.0
    lc = zeros(3, 2)
    lc[1,1] = dot(p1-c, v1); lc[1,2] = dot(p1-c, v2)
    lc[2,1] = dot(p2-c, v1); lc[2,2] = dot(p2-c, v2)
    lc[3,1] = dot(p3-c, v1); lc[3,2] = dot(p3-c, v2)
    u_loc = zeros(18)
    T_buf = zeros(18, 18)
    for (k, idx) in enumerate((i1, i2, i3))
        base = (k-1) * 6
        TR = Rel_t * node_R[idx]
        T_buf[base+1:base+3, base+1:base+3] .= TR
        T_buf[base+4:base+6, base+4:base+6] .= TR
        u_loc[base+1:base+3] .= TR * u_state[(idx-1)*6+1:(idx-1)*6+3]
        u_loc[base+4:base+6] .= TR * u_state[(idx-1)*6+4:(idx-1)*6+6]
    end

    ref_p1, ref_p2 = constitutive_edge
    Cm = _formal_shell_membrane_constitutive(model, prop, el, mat, v1, v2, v3, ref_p1, ref_p2; tri=constitutive_tri)
    f_loc, K_loc, e_extra = _formal_vk_tria3_extra_local(lc, u_loc, Cm)
    f_glob = T_buf' * f_loc
    K_glob = T_buf' * K_loc * T_buf
    dofs = vcat([(idx-1)*6 .+ collect(1:6) for idx in (i1, i2, i3)]...)
    return dofs, f_glob, K_glob, e_extra
end

function _assemble_formal_shell_von_karman_extra(model, id_map, X, node_R, ndof, u_state, snorm_normals)
    I_idx = Int[]
    J_idx = Int[]
    V_val = Float64[]
    f_extra = zeros(ndof)
    q4_frame_mode = q4_frame_mode_from_env("JFEM_Q4_FRAME_MODE_STATIC")
    energy_extra = 0.0
    shell_count = 0
    warped_quad_fallback_count = 0
    warped_quad_split_triangle_count = 0

    for (_, el) in get(model, "CSHELLs", Dict())
        pid = string(get(el, "PID", 0))
        haskey(model["PSHELLs"], pid) || continue
        prop = model["PSHELLs"][pid]
        nids = get(el, "NODES", Int[])
        any(nid -> !haskey(id_map, nid), nids) && continue
        n = length(nids)

        if n == 4
            i1, i2, i3, i4 = id_map[nids[1]], id_map[nids[2]], id_map[nids[3]], id_map[nids[4]]
            p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
            p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])
            p3 = SVector{3}(X[i3,1], X[i3,2], X[i3,3])
            p4 = SVector{3}(X[i4,1], X[i4,2], X[i4,3])
            mid = string(get(prop, "MID", 0))
            mat = _effective_mat1_for_nodes(model, mid, nids)
            if _quad4_is_coplanar(p1, p2, p3, p4)
                v1, v2, v3 = shell_element_frame_quad4(p1, p2, p3, p4, q4_frame_mode)
                v1, v2, v3 = apply_snorm_to_frame(v1, v2, v3, [i1, i2, i3, i4], snorm_normals)
                Rel_t = Matrix(vcat(v1', v2', v3'))
                c = (p1 + p2 + p3 + p4) / 4.0
                lc = zeros(4, 2)
                lc[1,1]=dot(p1-c,v1); lc[1,2]=dot(p1-c,v2)
                lc[2,1]=dot(p2-c,v1); lc[2,2]=dot(p2-c,v2)
                lc[3,1]=dot(p3-c,v1); lc[3,2]=dot(p3-c,v2)
                lc[4,1]=dot(p4-c,v1); lc[4,2]=dot(p4-c,v2)
                u_loc = zeros(24)
                T_buf = zeros(24, 24)
                for (k, idx) in enumerate((i1, i2, i3, i4))
                    base = (k-1) * 6
                    TR = Rel_t * node_R[idx]
                    T_buf[base+1:base+3, base+1:base+3] .= TR
                    T_buf[base+4:base+6, base+4:base+6] .= TR
                    u_loc[base+1:base+3] .= TR * u_state[(idx-1)*6+1:(idx-1)*6+3]
                    u_loc[base+4:base+6] .= TR * u_state[(idx-1)*6+4:(idx-1)*6+6]
                end
                Cm = _formal_shell_membrane_constitutive(model, prop, el, mat, v1, v2, v3, p1, p2; tri=false)
                f_loc, K_loc, e_extra = _formal_vk_quad4_extra_local(lc, u_loc, Cm)
                energy_extra += e_extra
                f_glob = T_buf' * f_loc
                K_glob = T_buf' * K_loc * T_buf
                dofs = vcat([(idx-1)*6 .+ collect(1:6) for idx in (i1, i2, i3, i4)]...)
                _formal_vk_accumulate_local_contribution!(I_idx, J_idx, V_val, f_extra, dofs, f_glob, K_glob)
            else
                warped_quad_fallback_count += 1
                constitutive_edge = (p1, p2)
                for (tri_indices, tri_points) in (
                    ((i1, i2, i3), (p1, p2, p3)),
                    ((i1, i3, i4), (p1, p3, p4)),
                )
                    dofs, f_glob, K_glob, e_extra = _formal_vk_tria3_global_contribution(
                        model, prop, el, mat, tri_indices, tri_points, node_R, u_state, snorm_normals;
                        constitutive_tri=false,
                        constitutive_edge=constitutive_edge,
                    )
                    energy_extra += e_extra
                    _formal_vk_accumulate_local_contribution!(I_idx, J_idx, V_val, f_extra, dofs, f_glob, K_glob)
                    warped_quad_split_triangle_count += 1
                end
            end
            shell_count += 1
        elseif n == 3
            i1, i2, i3 = id_map[nids[1]], id_map[nids[2]], id_map[nids[3]]
            p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
            p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])
            p3 = SVector{3}(X[i3,1], X[i3,2], X[i3,3])
            mid = string(get(prop, "MID", 0))
            mat = get(model["MATs"], mid, Dict{String,Any}())
            dofs, f_glob, K_glob, e_extra = _formal_vk_tria3_global_contribution(
                model, prop, el, mat, (i1, i2, i3), (p1, p2, p3), node_R, u_state, snorm_normals;
                constitutive_tri=true,
                constitutive_edge=(p1, p2),
            )
            energy_extra += e_extra
            _formal_vk_accumulate_local_contribution!(I_idx, J_idx, V_val, f_extra, dofs, f_glob, K_glob)
            shell_count += 1
        end
    end

    K_extra = sparse(I_idx, J_idx, V_val, ndof, ndof)
    K_extra = 0.5 * (K_extra + K_extra')
    return f_extra, K_extra, Dict(
        "shell_count" => shell_count,
        "warped_quad_fallback_count" => warped_quad_fallback_count,
        "warped_quad_split_triangle_count" => warped_quad_split_triangle_count,
        "extra_energy" => energy_extra,
        "operator_nnz" => nnz(K_extra),
        "operator_norm" => nnz(K_extra) == 0 ? 0.0 : norm(K_extra.nzval),
        "operator_backend" => "forwarddiff_hessian",
        "membrane_kinematics" => "green_lagrange",
        "bending_shear_kinematics" => "linear_reference",
    )
end

function _evaluate_nonlinear_state_formal(K_linear, F_applied, ndof, model, id_map, X, spc_id, node_R, u_state,
                                          snorm_normals, rbe3_map)
    f_extra, K_extra, formal_diag = _assemble_formal_shell_von_karman_extra(
        model, id_map, X, node_R, ndof, u_state, snorm_normals)
    # The local energy is evaluated at the reconstructed physical displacement.
    # Its gradient and Hessian must use the same fixed-MPC pullback as K_linear.
    # This is also needed when a dependent DOF belongs to a shell, rather than
    # only to an auxiliary load center.
    f_extra = _apply_constraint_transpose(f_extra, rbe3_map)
    K_extra = _apply_constraint_congruence(K_extra, rbe3_map; expected_ndof=ndof)
    formal_diag["constraint_pullback"] = !isempty(rbe3_map)
    K_eff = K_linear + K_extra
    free_dofs, fixed_dofs, bc_diagnostics = compute_free_dofs(
        K_eff, ndof, model, id_map, spc_id, rbe3_map; return_diagnostics=true)
    linear_force = K_linear * u_state
    internal_force = linear_force + f_extra
    residual_vector = internal_force - F_applied
    active_dofs = isempty(free_dofs) ? collect(1:ndof) : free_dofs
    residual_norm = norm(residual_vector[active_dofs])
    force_norm = norm(F_applied[active_dofs])
    relative_residual = residual_norm / max(force_norm, 1e-30)
    nonlinear_force_norm = norm(f_extra[active_dofs])
    linear_strain_energy = 0.5 * dot(u_state, linear_force)
    internal_energy = linear_strain_energy + formal_diag["extra_energy"]
    potential_energy = internal_energy - dot(F_applied, u_state)
    return (
        Kg=K_extra,
        K_eff=K_eff,
        residual_vector=residual_vector,
        residual_norm=residual_norm,
        relative_residual=relative_residual,
        internal_force_norm=norm(internal_force[active_dofs]),
        linear_force_norm=norm(linear_force[active_dofs]),
        geometric_force_norm=nonlinear_force_norm,
        nonlinear_force_norm=nonlinear_force_norm,
        linear_strain_energy=linear_strain_energy,
        internal_energy=internal_energy,
        potential_energy=potential_energy,
        free_dofs=free_dofs,
        fixed_dofs=fixed_dofs,
        bc_diagnostics=bc_diagnostics,
        formal_diagnostics=formal_diag,
    )
end

_state_field(state, name::Symbol, default) =
    name in propertynames(state) ? getproperty(state, name) : default

@inline function _metric_reduced(after::Real, before::Real; rtol::Float64=1e-12, atol::Float64=1e-30)
    isfinite(after) && isfinite(before) || return false
    slack = max(atol, rtol * max(abs(before), abs(after), 1.0))
    return after <= before + slack
end

@inline function _normalized_residual_improvement(current_relative_residual::Real,
                                                  trial_relative_residual::Real)
    current = max(Float64(current_relative_residual), eps(Float64))
    return (Float64(current_relative_residual) - Float64(trial_relative_residual)) / current
end

@inline function _step_contraction_cost(step_scale::Real)
    return max(-log2(max(Float64(step_scale), eps(Float64))), 0.0)
end

@inline function _formal_cleanup_improvement_sufficient(current_relative_residual::Real,
                                                        trial_relative_residual::Real,
                                                        step_scale::Real,
                                                        efficiency_lambda::Float64)
    improvement = _normalized_residual_improvement(current_relative_residual, trial_relative_residual)
    return improvement >= efficiency_lambda * _step_contraction_cost(step_scale)
end

@inline function _line_search_merit(state)
    hasproperty(state,:line_search_merit) && return Float64(state.line_search_merit)
    residual_norm = Float64(state.residual_norm)
    return 0.5 * residual_norm * residual_norm
end

@inline function _line_search_merit_directional_derivative(state)
    hasproperty(state,:line_search_merit_directional_derivative) && return Float64(state.line_search_merit_directional_derivative)
    residual_norm = Float64(state.residual_norm)
    return -(residual_norm * residual_norm)
end

function _step_growth_quality(step_records; max_growth_iterations::Int=4)
    if isempty(step_records)
        return (
            eligible=false,
            all_full_step_iterations=false,
            monotone_residual_acceptance=false,
            used_best_available_trial=false,
            max_line_search_backtracks=0,
            max_accepted_trial_index=0,
            iteration_budget_satisfied=false,
        )
    end

    all_full_step_iterations = true
    monotone_residual_acceptance = true
    used_best_available_trial = false
    max_line_search_backtracks = 0
    max_accepted_trial_index = 0

    for iter in step_records
        all_full_step_iterations &= Float64(get(iter, "accepted_step_scale", 0.0)) >= 0.99
        monotone_residual_acceptance &= (
            Bool(get(iter, "residual_reduced", false)) ||
            String(get(iter, "accepted_by", "")) == "residual_tolerance"
        )
        used_best_available_trial |= Bool(get(iter, "used_best_available_trial", false))
        max_line_search_backtracks = max(
            max_line_search_backtracks,
            max(length(get(iter, "line_search_trials", Any[])) - 1, 0),
        )
        max_accepted_trial_index = max(max_accepted_trial_index, Int(get(iter, "accepted_trial_index", 0)))
    end

    # Full steps alone do not make an increment cheap: a slowly converging
    # fixed-point correction may accept every trial while using its whole
    # iteration budget. Grow only after a small number of Newton corrections.
    iteration_budget_satisfied = length(step_records) <= max_growth_iterations
    eligible =
        iteration_budget_satisfied &&
        all_full_step_iterations &&
        monotone_residual_acceptance &&
        !used_best_available_trial &&
        max_line_search_backtracks == 0

    return (
        eligible=eligible,
        all_full_step_iterations=all_full_step_iterations,
        monotone_residual_acceptance=monotone_residual_acceptance,
        used_best_available_trial=used_best_available_trial,
        max_line_search_backtracks=max_line_search_backtracks,
        max_accepted_trial_index=max_accepted_trial_index,
        iteration_budget_satisfied=iteration_budget_satisfied,
    )
end

function _cutback_recovery_quality(initial_relative_residual::Real, final_relative_residual::Real,
                                   attempted_increment::Real, requested_increment::Real)
    safe_initial = max(Float64(initial_relative_residual), 1e-30)
    safe_final = max(Float64(final_relative_residual), 1e-30)
    safe_attempted = max(Float64(attempted_increment), 1e-30)
    reference_ratio = max(Float64(requested_increment) / safe_attempted, 1.0)
    contraction_ratio = max(safe_initial / safe_final, 1.0)
    proposed_ratio = sqrt(contraction_ratio)
    bracket_midpoint_ratio = sqrt(reference_ratio)
    accepted_ratio = min(bracket_midpoint_ratio, max(1.0, proposed_ratio))
    return (
        contraction_ratio=contraction_ratio,
        reference_ratio=reference_ratio,
        bracket_midpoint_ratio=bracket_midpoint_ratio,
        proposed_ratio=proposed_ratio,
        accepted_ratio=accepted_ratio,
    )
end

struct _NonlinearNumericalFailure <: Exception
    message::String
end
Base.showerror(io::IO, error::_NonlinearNumericalFailure) = print(io, error.message)

# Only numerical breakdowns are eligible for a load retry. Bounds errors,
# missing model data and arbitrary callback exceptions must remain visible.
_nonlinear_numerical_failure(error) = error isa Union{
    _NonlinearNumericalFailure, CorotationalShell.TrialDomainError, LinearAlgebra.SingularException,
    LinearAlgebra.PosDefException, LinearAlgebra.ZeroPivotException,
    LinearAlgebra.LAPACKException}

function _solve_nonlinear_correction(K_eff, residual_rhs, ndof, model, id_map, spc_id, rbe3_map;
                                     free_dofs=nothing, fixed_dofs=nothing, bc_diagnostics=nothing,
                                     unsymmetric::Bool=false)
    reused_state_partition = !(isnothing(free_dofs) || isnothing(fixed_dofs) || isnothing(bc_diagnostics))
    if !reused_state_partition
        free_dofs, fixed_dofs, bc_diagnostics = compute_free_dofs(
            K_eff, ndof, model, id_map, spc_id, rbe3_map; return_diagnostics=true)
    end
    correction = zeros(ndof)

    if isempty(free_dofs)
        return correction, Dict{String,Any}(
            "backend" => "empty_system",
            "free_dofs" => 0,
            "fixed_dofs" => length(fixed_dofs),
            "rhs_norm" => 0.0,
            "relative_residual" => 0.0,
            "bc_partition" => bc_diagnostics,
            "reused_state_partition" => reused_state_partition,
        )
    end

    K_ff = K_eff[free_dofs, free_dofs]
    unsymmetric || (K_ff = 0.5 * (K_ff + K_ff'))
    rhs_ff = residual_rhs[free_dofs]
    if !all(isfinite, nonzeros(K_ff)) || !all(isfinite, rhs_ff)
        throw(_NonlinearNumericalFailure("nonfinite correction tangent or residual"))
    end
    backend = "direct_cholesky"
    used_lu_fallback = false

    delta_ff = if norm(rhs_ff) <= 1e-30
        zeros(length(free_dofs))
    elseif unsymmetric
        backend = "direct_lu_unsymmetric"
        _timed_factorization(lu,K_ff) \ rhs_ff
    else
        try
            _timed_factorization(cholesky,Symmetric(K_ff)) \ rhs_ff
        catch error
            _nonlinear_numerical_failure(error) || rethrow()
            backend = "direct_lu"
            used_lu_fallback = true
            _timed_factorization(lu,K_ff) \ rhs_ff
        end
    end

    all(isfinite, delta_ff) || throw(_NonlinearNumericalFailure("nonfinite correction solution"))
    correction[free_dofs] = delta_ff
    if !isempty(rbe3_map)
        for (dep_dof, pairs) in rbe3_map
            correction[dep_dof] = sum(coeff * correction[ind_dof] for (ind_dof, coeff) in pairs)
        end
    end

    solve_residual = K_ff * delta_ff - rhs_ff
    rel_residual = norm(solve_residual) / max(norm(rhs_ff), 1e-30)
    diagnostics = Dict{String,Any}(
        "backend" => backend,
        "used_lu_fallback" => used_lu_fallback,
        "free_dofs" => length(free_dofs),
        "fixed_dofs" => length(fixed_dofs),
        "rhs_norm" => norm(rhs_ff),
        "residual_norm" => norm(solve_residual),
        "relative_residual" => rel_residual,
        "bc_partition" => bc_diagnostics,
        "reused_state_partition" => reused_state_partition,
    )
    return correction, diagnostics
end

function _with_solver_thermal_state(f, model, temp_sid, scale)
    keys = ("_active_temp_sid", "_active_temp_scale")
    previous = [(haskey(model,key),get(model,key,nothing)) for key in keys]
    try
        if temp_sid === nothing
            delete!(model,keys[1])
        else
            model[keys[1]] = Int(temp_sid)
        end
        model[keys[2]] = scale
        return f()
    finally
        for (key,(present,value)) in zip(keys,previous)
            present ? (model[key] = value) : delete!(model,key)
        end
    end
end

@solver_stage "static_case" "Static equilibrium and recovery" function solve_case(K, ndof, model, id_map, X, load_id, spc_id, node_R;
                    temp_load_id=nothing, load_scale::Float64=1.0, kwargs...)
    return _with_solver_thermal_state(model,temp_load_id,load_scale) do
        _solve_case_impl(K,ndof,model,id_map,X,load_id,spc_id,node_R;
            temp_load_id=temp_load_id,load_scale=load_scale,kwargs...)
    end
end

function _solve_case_impl(K, ndof, model, id_map, X, load_id, spc_id, node_R;
                    max_elem_stiff=0.0,
                    rbe3_map=Dict{Int,Vector{Tuple{Int,Float64}}}(),
                    snorm_normals=Dict{Int,SVector{3,Float64}}(),
                    orig_diag=Float64[],
                    load_scale::Float64=1.0,
                    temp_load_id=nothing,
                    linear_cache=nothing,
                    recovery_state=nothing,
                    build_results::Bool=true)
    F_applied = _assemble_applied_force(
        ndof, model, id_map, X, load_id, node_R, rbe3_map;
        load_scale=load_scale,
        temp_load_id=temp_load_id,
        log_rbe3=true,
    )
    followers = _follower_context(ndof,model,id_map,X,load_id,node_R,rbe3_map)
    structural_bc_matrix=K
    if followers !== nothing
        _,load_tangent=_follower_load_update(followers,zeros(ndof),load_scale;linearized=true)
        K=K-load_tangent
        log_msg("[SOLVER] SOL101 first-order follower FORCE linearization; nonsymmetric load stiffness; MOMENT loads remain fixed")
    end

    # SPCD enforced displacements (selected by the LOAD set, Reference
    # semantics; the dof must also be SPC'd). Override the selected SPC
    # value inside the BC solve so its equivalent RHS is applied once.
    spcd_entries = Dict{Int,Float64}()
    selected_scales = isempty(get(model,"SPCDs",[])) ? Dict{Int,Float64}() :
        _load_sid_scales(model,load_id,load_scale;include_zero=true)
    for e in get(model, "SPCDs", [])
        e isa AbstractDict || continue
        sid=Int(get(e,"SID",-1));haskey(selected_scales,sid)||continue
        factor = selected_scales[sid]
        g = Int(get(e, "GID", 0))
        haskey(id_map, g) || throw(ArgumentError("SPCD references missing GRID $g"))
        d = Int(get(e, "C", 0))
        1 <= d <= 6 || throw(ArgumentError("SPCD requires a GRID component in 1:6"))
        dof = (id_map[g]-1)*6+d
        haskey(rbe3_map,dof) && throw(ArgumentError("SPCD on a dependent constraint DOF is unsupported"))
        value = Float64(get(e,"D",0.0)) * factor
        isfinite(value) || throw(ArgumentError("SPCD requires a finite displacement"))
        spcd_entries[dof] = get(spcd_entries,dof,0.0) + value
    end
    F_resid = F_applied
    if !isempty(spcd_entries)
        log_msg("[SOLVER] SPCD: $(length(spcd_entries)) enforced displacement(s) applied (load set $load_id)")
    end

    # Safe _spc_id mutation: preserve any prior value and restore via
    # try/finally so that an exception in apply_bc_and_solve does not leak
    # the temporary key into shared `model` state. (Phase B1 hygiene
    # per architectural-cleanup 2026-05-24.)
    prev_spc_id = get(model, "_spc_id", nothing)
    had_prev_spc_id = haskey(model, "_spc_id")
    model["_spc_id"] = spc_id
    local u_global, fixed_dofs, spc_dofs, solver_diagnostics
    try
        u_global, fixed_dofs, spc_dofs, solver_diagnostics = apply_bc_and_solve(
            K, ndof, model, id_map, F_applied, node_R, rbe3_map, max_elem_stiff, orig_diag;
            linear_cache=linear_cache,unsymmetric=followers!==nothing,autospc_matrix=structural_bc_matrix,
            enforced_overrides=spcd_entries)
    finally
        if had_prev_spc_id
            model["_spc_id"] = prev_spc_id
        else
            delete!(model, "_spc_id")
        end
    end

    # Callers that only need the displacement field (e.g. the SOL 105 static
    # reference solve feeding Kg) skip stress recovery and result-row
    # building entirely — previously computed unconditionally and discarded
    # (measured pure waste, PERF_AUDIT_SOL105_2026_08_05 item 9).
    if recovery_state !== nothing
        # Retain the solved state for lazy SOL105 preload export. No extra
        # solve or element recovery is performed until a consumer requests it.
        followers === nothing || (solver_diagnostics["follower_loading"] =
            _follower_result_metadata(followers,u_global,load_scale;linearized=true))
        recovery_state[] = (K=K, force=F_resid, spc_dofs=spc_dofs,
            diagnostics=solver_diagnostics, load_id=load_id, load_scale=Float64(load_scale))
    end
    if !build_results
        return nothing, nothing, nothing, u_global, fixed_dofs
    end

    R = K * u_global - F_resid
    if followers !== nothing
        solver_diagnostics["follower_loading"]=_follower_result_metadata(followers,u_global,load_scale;linearized=true)
    end
    u_out, stresses, results_json = _build_results_from_state(
        ndof, model, id_map, X, node_R, u_global, R, snorm_normals, solver_diagnostics;
        active_load_id=load_id,
        active_load_scale=Float64(load_scale),
        spc_dofs=spc_dofs,
    )

    return u_out, stresses, results_json, u_global, fixed_dofs
end

function _assert_nonlinear_pbeam_neutral_axis_supported(model)
    properties = get(model, "PBARLs", Dict())
    for family in ("CBARs", "CBEAMs"), (eid, beam) in get(model, family, Dict())
        prop = get(properties, string(beam["PID"]), nothing)
        prop === nothing && continue
        (_pbeam_force_flexibility_active(prop) || _pbeam_neutral_axis_transform(prop) !== nothing) || continue
        throw(ArgumentError("SOL106 does not support active PBEAM neutral-axis offsets N1/N2 or varying-section force-flexibility integration ($family element $eid). Linear static and normal-mode analyses support this elastic operator; nonlinear analysis requires a verified geometric-stiffness formulation."))
    end
    return nothing
end

function _nonlinear_convergence_checks(change, residual, work, tol, residual_tol, work_tol, criteria)
    passed = (U=isfinite(change) && change < tol,
              P=isfinite(residual) && residual < residual_tol,
              W=isfinite(work) && work < work_tol)
    converged = criteria == "LEGACY" ? passed.P && (passed.U || passed.W) :
        all(c -> getproperty(passed, Symbol(c)), criteria)
    return (; passed..., converged)
end

@solver_stage "nonlinear_solve" "Nonlinear equilibrium and recovery" function solve_nonlinear_static(K_linear, ndof, model, id_map, X, load_id, spc_id, node_R;
                                load_steps::Int=4,
                                max_iter::Int=8,
                                tol::Float64=1e-6,
                                relaxation::Float64=1.0,
                                residual_tol::Float64=1e-6,
                                work_tol::Float64=tol,
                                convergence_criteria::String="LEGACY",
                                intermediate_output::Bool=false,
                                residual_model::Symbol=:tangent_operator,
                                nonlinear_method::Symbol=:auto,
                                line_search_max_backtracks::Int=6,
                                line_search_reduction::Float64=0.5,
                                max_cutbacks::Int=6,
                                cutback_reduction::Float64=0.5,
                                step_growth::Float64=1.25,
                                max_elem_stiff=0.0,
                                rbe3_map=Dict{Int,Vector{Tuple{Int,Float64}}}(),
                                snorm_normals=Dict{Int,SVector{3,Float64}}(),
                                orig_diag=Float64[],
                                temp_load_id=nothing,
                                geometric_stiffness_builder=nothing,
                                nonlinear_state_builder=nothing)
    # Every nonlinear route needs this check, including formal shell models
    # mixed with beams and custom state builders that bypass Kg assembly.
    _assert_nonlinear_pbeam_neutral_axis_supported(model)
    _assert_nonlinear_thermal_supported(model, temp_load_id)
    _assert_nonlinear_prescribed_supported(model, load_id, spc_id)
    load_steps = max(load_steps, 1)
    max_iter = max(max_iter, 1)
    relaxation = clamp(relaxation, 1e-3, 1.0)
    isfinite(residual_tol) && residual_tol > 0.0 ||
        throw(ArgumentError("Nonlinear residual tolerance must be positive and finite"))
    convergence_criteria == "LEGACY" && (residual_tol = max(residual_tol, 1e-12))
    isfinite(tol) && tol > 0.0 && isfinite(work_tol) && work_tol > 0.0 ||
        throw(ArgumentError("Nonlinear displacement and work tolerances must be positive and finite"))
    convergence_criteria == "LEGACY" ||
        (!isempty(convergence_criteria) && all(c->c in ('U','P','W'), convergence_criteria)) ||
        throw(ArgumentError("Unsupported nonlinear convergence criteria $convergence_criteria"))
    residual_model = residual_model in (:secant_geometric, :tangent_operator) ? residual_model : :tangent_operator
    formal_support = _formal_von_karman_shell_support_report(model, id_map, X)
    formal_supported = formal_support.supported
    nonlinear_method === :formal_shell_von_karman && (nonlinear_method = :formal_shell_green_lagrange)
    nonlinear_method in (:auto, :legacy_geometric, :formal_shell_green_lagrange, :linear_elastic, :corotational_shell) ||
        throw(ArgumentError("Unsupported nonlinear method $nonlinear_method"))
    requested_nonlinear_method = nonlinear_method
    automatic_support = _automatic_shell_energy_support(model, id_map, X, snorm_normals)
    corotational_support = _corotational_shell_support_report(model,snorm_normals,rbe3_map;load_id=load_id)
    automatic_membrane_energy = automatic_support.supported &&
        _explicit_shell_membrane_subspace(model,id_map,X,node_R,spc_id,rbe3_map)
    nonlinear_selection_reason = "explicit_legacy_or_existing_experimental_fallback"
    nonlinear_method =
        if nonlinear_method === :corotational_shell
            corotational_support.supported || throw(ArgumentError("Corotational SOL106 is unsupported: "*corotational_support.reason))
            nonlinear_selection_reason=corotational_support.reason
            :corotational_shell
        elseif nonlinear_method === :formal_shell_green_lagrange
            formal_supported || error("[SOLVER] PARAM_NLMETHOD=formal_shell_green_lagrange requested, but the model is outside the currently supported flat-shell subset")
            nonlinear_selection_reason = "explicit_formal_shell_energy"
            :formal_shell_green_lagrange
        elseif nonlinear_method === :linear_elastic
            nonlinear_selection_reason = "explicit_linear_elastic"
            :linear_elastic
        elseif nonlinear_method === :auto && !haskey(model, "PARAM_NLRESMODEL") &&
               geometric_stiffness_builder === nothing && nonlinear_state_builder === nothing
            if get(model, "PARAM_LGDISP", -1) != 1
                nonlinear_selection_reason = "geometric_nonlinearity_disabled_by_LGDISP"
                :linear_elastic
            elseif automatic_membrane_energy
                nonlinear_selection_reason="explicitly_constrained_planar_membrane_energy"
                :formal_shell_green_lagrange
            elseif corotational_support.supported
                nonlinear_selection_reason=corotational_support.reason
                :corotational_shell
            elseif automatic_support.supported
                nonlinear_selection_reason = automatic_support.reason
                :formal_shell_green_lagrange
            elseif _automatic_linear_line_support(model)
                nonlinear_selection_reason = "linear_elastic_CBAR_and_springs"
                :linear_elastic
            else
                :legacy_geometric
            end
        else
            :legacy_geometric
        end
    if requested_nonlinear_method===:auto && get(model,"PARAM_LGDISP",-1)==1 &&
       corotational_support.has_quad && !corotational_support.supported
        log_msg("[SOLVER] Corotational shell work is outside the verified scope ("*corotational_support.reason*
            "); preserving the existing AUTO route "*String(nonlinear_method))
    end
    corotational_context=nonlinear_method===:corotational_shell ?
        _corotational_shell_context(K_linear,ndof,model,id_map,X,node_R,spc_id,rbe3_map;residual_tol=residual_tol) : nothing
    get(model,"PARAM_LANGLE",1) in (1,2) || corotational_context===nothing || throw(ArgumentError("SOL106 corotational rotation reporting supports LANGLE 1 or 2"))
    line_search_max_backtracks = max(line_search_max_backtracks, 0)
    line_search_reduction = clamp(line_search_reduction, 0.1, 0.9)
    max_cutbacks = max(max_cutbacks, 0)
    cutback_reduction = clamp(cutback_reduction, 0.1, 0.9)
    step_growth = max(step_growth, 1.0)
    formal_armijo_c1 = 1e-4
    near_converged_residual_band = 5.0 * residual_tol
    near_converged_efficiency_lambda = 1e-3

    u_committed = zeros(ndof)
    load_history = Any[]
    intermediate_results = Any[]
    final_bundle = nothing
    final_state_summary = nothing
    exported_step_index = 0
    exported_load_scale = 0.0
    exported_state_accepted = false
    nominal_increment = 1.0 / load_steps
    next_increment = nominal_increment
    current_load_scale = 0.0
    accepted_step = 0
    terminated_early = false
    state_evaluation_count = 0
    correction_partition_reuse_count = 0
    accepted_state_reuse_count = 0
    iteration_state_reuse_count = 0
    step_growth_applied_count = 0
    followers = _follower_context(ndof,model,id_map,X,load_id,node_R,rbe3_map)
    evaluate_structural_state = nonlinear_state_builder !== nothing ?
        (u_state, F_step) -> nonlinear_state_builder(
            K_linear, F_step, ndof, model, id_map, X, spc_id, node_R,
            u_state, snorm_normals, rbe3_map;
            residual_model=residual_model,
        ) :
        nonlinear_method === :corotational_shell ?
        (u_state,F_step)->_evaluate_nonlinear_state_corotational(corotational_context,K_linear,F_step,u_state) :
        nonlinear_method === :formal_shell_green_lagrange ?
        (u_state, F_step) -> _evaluate_nonlinear_state_formal(
            K_linear, F_step, ndof, model, id_map, X, spc_id, node_R, u_state, snorm_normals, rbe3_map
        ) :
        nonlinear_method === :linear_elastic ?
        (u_state, F_step) -> _evaluate_nonlinear_state_linear(
            K_linear, F_step, ndof, model, id_map, spc_id, u_state, rbe3_map
        ) :
        (u_state, F_step) -> _evaluate_nonlinear_state(
            K_linear, F_step, ndof, model, id_map, X, spc_id, node_R, u_state, snorm_normals, rbe3_map;
            residual_model=residual_model,
            geometric_stiffness_builder=geometric_stiffness_builder,
        )
    # Follower forces are nonconservative. Update their residual and exact load
    # Jacobian at every state evaluation and disable potential-based acceptance.
    follower_scale = 0.0
    evaluate_state = corotational_context!==nothing ?
        (u_state,F_step)->begin
            change,pressure_tangent=followers===nothing ? (zeros(ndof),spzeros(ndof,ndof)) :
                _follower_load_update(followers,u_state,follower_scale)
            physical=F_step+change
            applied,moment_tangent,work_map=_corotational_applied_force_tangent(physical,u_state)
            state=evaluate_structural_state(u_state,applied)
            merge(state,(K_eff=state.K_eff-sparse(moment_tangent)-work_map*pressure_tangent,applied_force=applied))
        end : followers === nothing ? evaluate_structural_state :
        (u_state,F_step) -> begin
            change,load_tangent=_follower_load_update(followers,u_state,follower_scale)
            applied=F_step+change
            state=evaluate_structural_state(u_state,applied)
            merge(state,(K_eff=state.K_eff-load_tangent,potential_energy=nothing,applied_force=applied))
        end

    while current_load_scale < 1.0 - 1e-12
        remaining = 1.0 - current_load_scale
        attempted_increment = min(next_increment, remaining)
        requested_increment = attempted_increment
        recovery_reference_increment = requested_increment
        attempted_scale = current_load_scale + attempted_increment
        cutback_count = 0
        attempt_history = Any[]
        step_start_state = copy(u_committed)
        step_accepted = false

        while !step_accepted
            follower_scale=attempted_scale
            F_step = _assemble_applied_force(
                ndof, model, id_map, X, load_id, node_R, rbe3_map;
                load_scale=attempted_scale,
                temp_load_id=temp_load_id,
                log_rbe3=false,
            )
            u_iter = copy(step_start_state)
            step_records = Any[]
            step_converged = false
            final_rel_change = Inf
            final_rel_residual = Inf
            final_relative_incremental_work = Inf
            initial_rel_residual = Inf
            last_accepted_state = nothing
            line_search_failed = false
            correction_failure = nothing
            initial_state_failure = nothing
            for iter in 1:max_iter
                # The accepted trial already evaluated this exact u and load.
                # Reuse its tangent, residual and BC partition within this
                # attempt; a new load increment always evaluates a new state.
                current_state = if last_accepted_state === nothing
                    state_evaluation_count += 1
                    try
                        evaluate_state(u_iter, F_step)
                    catch error
                        _nonlinear_numerical_failure(error) || rethrow()
                        initial_state_failure = error
                        nothing
                    end
                else
                    iteration_state_reuse_count += 1
                    last_accepted_state
                end
                current_state === nothing && break
                if iter == 1
                    initial_rel_residual = current_state.relative_residual
                end

                residual_rhs = -current_state.residual_vector
                delta_u, correction_diagnostics = try
                    _solve_nonlinear_correction(
                        current_state.K_eff, residual_rhs, ndof, model, id_map, spc_id, rbe3_map,
                        free_dofs=current_state.free_dofs,
                        fixed_dofs=current_state.fixed_dofs,
                        bc_diagnostics=current_state.bc_diagnostics,
                        unsymmetric=followers!==nothing || corotational_context!==nothing,
                    )
                catch error
                    _nonlinear_numerical_failure(error) || rethrow()
                    correction_failure = sprint(showerror, error)
                    (zeros(ndof), Dict{String,Any}("backend"=>"numerical_failure",
                        "message"=>correction_failure))
                end
                if get(correction_diagnostics, "reused_state_partition", false)
                    correction_partition_reuse_count += 1
                end

                line_search_trials = Any[]
                accepted_alpha = 0.0
                accepted_candidate = copy(u_iter)
                accepted_state = nothing
                accepted_reason = "rejected"
                accepted_trial_index = 0
                best_accepted_alpha = 0.0
                best_accepted_candidate = copy(u_iter)
                best_accepted_state = nothing
                best_accepted_reason = "rejected"
                best_accepted_trial_index = 0
                best_accepted_score = nothing
                best_accepted_is_residual_based = false
                best_alpha = 0.0
                best_candidate = copy(u_iter)
                best_state = nothing
                best_metric = Inf
                best_trial_index = 0
                alpha = relaxation
                current_potential = _state_field(current_state, :potential_energy, nothing)
                directional_derivative = dot(current_state.residual_vector, delta_u)
                current_line_search_merit = _line_search_merit(current_state)
                line_search_merit_directional_derivative = _line_search_merit_directional_derivative(current_state)

                for ls_trial in 1:(correction_failure === nothing ? line_search_max_backtracks + 1 : 0)
                    candidate = u_iter .+ alpha .* delta_u
                    state_evaluation_count += 1
                    candidate_state = try
                        evaluate_state(candidate, F_step)
                    catch error
                        _nonlinear_numerical_failure(error) || rethrow()
                        push!(line_search_trials, Dict{String,Any}(
                            "trial"=>ls_trial,"step_scale"=>alpha,"finite_state"=>false,
                            "acceptance_reason"=>"rejected","numerical_failure"=>sprint(showerror,error),
                            "relative_residual"=>Inf,"merit"=>Inf))
                        alpha *= line_search_reduction
                        continue
                    end
                    candidate_rel_change = norm(alpha .* delta_u) / max(norm(candidate), 1e-30)
                    candidate_formal = _state_field(candidate_state, :formal_diagnostics, Dict{String,Any}())
                    candidate_potential = _state_field(candidate_state, :potential_energy, nothing)
                    candidate_merit = _line_search_merit(candidate_state)
                    candidate_finite = all(isfinite, candidate) &&
                        isfinite(candidate_state.relative_residual) &&
                        isfinite(candidate_merit) &&
                        isfinite(candidate_state.internal_force_norm) &&
                        isfinite(candidate_state.linear_force_norm) &&
                        isfinite(candidate_state.geometric_force_norm) &&
                        (isnothing(candidate_potential) || isfinite(candidate_potential)) &&
                        let energy = _state_field(candidate_state, :internal_energy, nothing)
                            isnothing(energy) || isfinite(energy)
                        end &&
                        all(isfinite, candidate_state.residual_vector) &&
                        all(isfinite, nonzeros(candidate_state.K_eff)) &&
                        all(isfinite, nonzeros(candidate_state.Kg))
                    armijo_satisfied = corotational_context!==nothing &&
                        candidate_merit<=current_line_search_merit+formal_armijo_c1*alpha*line_search_merit_directional_derivative
                    if nonlinear_method === :formal_shell_green_lagrange &&
                       !(isnothing(current_potential) || isnothing(candidate_potential)) &&
                       directional_derivative < 0.0
                        armijo_satisfied =
                            candidate_potential <= current_potential + formal_armijo_c1 * alpha * directional_derivative
                    end
                    residual_reduced = _metric_reduced(candidate_state.relative_residual, current_state.relative_residual)
                    internal_force_reduced = _metric_reduced(candidate_state.internal_force_norm, current_state.internal_force_norm)
                    potential_reduced =
                        if isnothing(current_potential) || isnothing(candidate_potential)
                            missing
                        else
                            _metric_reduced(candidate_potential, current_potential)
                        end
                    acceptance_reason =
                        if !candidate_finite
                            "rejected"
                        elseif candidate_state.relative_residual <= residual_tol
                            "residual_tolerance"
                        elseif corotational_context!==nothing && armijo_satisfied
                            "armijo"
                        elseif residual_reduced && corotational_context===nothing
                            "residual_reduction"
                        elseif armijo_satisfied
                            "armijo"
                        else
                            "rejected"
                        end
                    push!(line_search_trials, Dict(
                        "trial" => ls_trial,
                        "step_scale" => alpha,
                        "merit" => candidate_merit,
                        "relative_change" => candidate_rel_change,
                        "internal_force_norm" => candidate_state.internal_force_norm,
                        "linear_force_norm" => candidate_state.linear_force_norm,
                        "geometric_force_norm" => candidate_state.geometric_force_norm,
                        "potential_energy" => isnothing(candidate_potential) ? missing : candidate_potential,
                        "armijo_satisfied" => armijo_satisfied,
                        "formal_operator_nnz" => get(candidate_formal, "operator_nnz", 0),
                        "formal_operator_norm" => get(candidate_formal, "operator_norm", 0.0),
                        "formal_extra_energy" => get(candidate_formal, "extra_energy", 0.0),
                        "formal_shell_count" => get(candidate_formal, "shell_count", 0),
                        "residual_norm" => candidate_state.residual_norm,
                        "relative_residual" => candidate_state.relative_residual,
                        "residual_reduced" => residual_reduced,
                        "internal_force_reduced" => internal_force_reduced,
                        "potential_reduced" => potential_reduced,
                        "acceptance_reason" => acceptance_reason,
                        "finite_state" => candidate_finite,
                        "kg_nnz" => nnz(candidate_state.Kg),
                        "kg_norm" => norm(candidate_state.Kg.nzval),
                    ))

                    if best_state === nothing || candidate_merit < best_metric
                        best_alpha = alpha
                        best_candidate = copy(candidate)
                        best_state = candidate_state
                        best_metric = candidate_merit
                        best_trial_index = ls_trial
                    end

                    if acceptance_reason != "rejected"
                        if nonlinear_method === :formal_shell_green_lagrange
                            near_converged_cleanup_active =
                                current_state.relative_residual <= near_converged_residual_band
                            if acceptance_reason == "residual_tolerance"
                                accepted_alpha = alpha
                                accepted_candidate = candidate
                                accepted_state = candidate_state
                                accepted_reason = acceptance_reason
                                accepted_trial_index = ls_trial
                                break
                            elseif residual_reduced
                                candidate_score = (
                                    Float64(candidate_state.relative_residual),
                                    -Float64(alpha),
                                    Int(ls_trial),
                                )
                                if ls_trial == 1
                                    accepted_alpha = alpha
                                    accepted_candidate = candidate
                                    accepted_state = candidate_state
                                    accepted_reason = acceptance_reason
                                    accepted_trial_index = ls_trial
                                    break
                                elseif near_converged_cleanup_active
                                    if _formal_cleanup_improvement_sufficient(
                                           current_state.relative_residual,
                                           candidate_state.relative_residual,
                                           alpha,
                                           near_converged_efficiency_lambda,
                                       )
                                        accepted_alpha = alpha
                                        accepted_candidate = candidate
                                        accepted_state = candidate_state
                                        accepted_reason = acceptance_reason
                                        accepted_trial_index = ls_trial
                                        break
                                    elseif best_accepted_state === nothing
                                        best_accepted_alpha = alpha
                                        best_accepted_candidate = copy(candidate)
                                        best_accepted_state = candidate_state
                                        best_accepted_reason = acceptance_reason
                                        best_accepted_trial_index = ls_trial
                                    end
                                elseif !best_accepted_is_residual_based ||
                                       isnothing(best_accepted_score) ||
                                       candidate_score < best_accepted_score
                                    best_accepted_alpha = alpha
                                    best_accepted_candidate = copy(candidate)
                                    best_accepted_state = candidate_state
                                    best_accepted_reason = acceptance_reason
                                    best_accepted_trial_index = ls_trial
                                    best_accepted_score = candidate_score
                                    best_accepted_is_residual_based = true
                                end
                            elseif !best_accepted_is_residual_based && best_accepted_state === nothing
                                best_accepted_alpha = alpha
                                best_accepted_candidate = copy(candidate)
                                best_accepted_state = candidate_state
                                best_accepted_reason = acceptance_reason
                                best_accepted_trial_index = ls_trial
                            end
                        else
                            accepted_alpha = alpha
                            accepted_candidate = candidate
                            accepted_state = candidate_state
                            accepted_reason = acceptance_reason
                            accepted_trial_index = ls_trial
                            break
                        end
                    end

                    alpha *= line_search_reduction
                end

                if accepted_state === nothing &&
                   nonlinear_method === :formal_shell_green_lagrange &&
                   best_accepted_state !== nothing
                    accepted_alpha = best_accepted_alpha
                    accepted_candidate = best_accepted_candidate
                    accepted_state = best_accepted_state
                    accepted_reason = best_accepted_reason
                    accepted_trial_index = best_accepted_trial_index
                elseif accepted_state === nothing
                    # A rejected trial is not an acceptable fallback, even if
                    # it is the least bad trial. Keep the current state and
                    # retry a smaller load increment. Explicit failure guards
                    # below prevent the zero correction being called converged.
                    accepted_alpha = 0.0
                    accepted_candidate = u_iter
                    accepted_state = current_state
                    accepted_reason = correction_failure === nothing ? "line_search_failed" : "correction_failed"
                    accepted_trial_index = 0
                    line_search_failed = true
                end

                u_iter .= accepted_candidate
                last_accepted_state = accepted_state
                rel_change = norm(accepted_alpha .* delta_u) / max(norm(u_iter), 1e-30)
                reference_work = max(abs(dot(u_iter, _state_field(accepted_state,:applied_force,F_step))), 1e-30)
                relative_incremental_work =
                    abs(dot(accepted_alpha .* delta_u, current_state.residual_vector)) / reference_work
                final_rel_change = rel_change
                final_rel_residual = accepted_state.relative_residual
                final_relative_incremental_work = relative_incremental_work
                convergence = _nonlinear_convergence_checks(rel_change,
                    accepted_state.relative_residual, relative_incremental_work,
                    tol, residual_tol, work_tol, convergence_criteria)
                current_formal = _state_field(current_state, :formal_diagnostics, Dict{String,Any}())
                accepted_formal = _state_field(accepted_state, :formal_diagnostics, Dict{String,Any}())
                accepted_residual_reduced = !line_search_failed && _metric_reduced(accepted_state.relative_residual, current_state.relative_residual)
                accepted_internal_force_reduced = !line_search_failed && _metric_reduced(accepted_state.internal_force_norm, current_state.internal_force_norm)
                accepted_potential = _state_field(accepted_state, :potential_energy, nothing)
                accepted_potential_reduced =
                    if isnothing(current_potential) || isnothing(accepted_potential)
                        missing
                    else
                        _metric_reduced(accepted_potential, current_potential)
                    end
                push!(step_records, Dict(
                    "iteration" => iter,
                    "load_scale" => attempted_scale,
                    "load_increment" => attempted_increment,
                    "relative_change" => rel_change,
                    "directional_derivative" => directional_derivative,
                    "line_search_merit_before" => current_line_search_merit,
                    "line_search_merit_directional_derivative" => line_search_merit_directional_derivative,
                    "correction_rhs_norm" => norm(residual_rhs),
                    "correction_solver" => correction_diagnostics,
                    "internal_force_norm_before" => current_state.internal_force_norm,
                    "linear_force_norm_before" => current_state.linear_force_norm,
                    "geometric_force_norm_before" => current_state.geometric_force_norm,
                    "potential_energy_before" => isnothing(current_potential) ? missing : current_potential,
                    "formal_operator_nnz_before" => get(current_formal, "operator_nnz", 0),
                    "formal_operator_norm_before" => get(current_formal, "operator_norm", 0.0),
                    "formal_extra_energy_before" => get(current_formal, "extra_energy", 0.0),
                    "formal_shell_count_before" => get(current_formal, "shell_count", 0),
                    "residual_norm_before" => current_state.residual_norm,
                    "relative_residual_before" => current_state.relative_residual,
                    "internal_force_norm_after" => accepted_state.internal_force_norm,
                    "linear_force_norm_after" => accepted_state.linear_force_norm,
                    "geometric_force_norm_after" => accepted_state.geometric_force_norm,
                    "potential_energy_after" => let pe = _state_field(accepted_state, :potential_energy, nothing)
                        isnothing(pe) ? missing : pe
                    end,
                    "formal_operator_nnz_after" => get(accepted_formal, "operator_nnz", 0),
                    "formal_operator_norm_after" => get(accepted_formal, "operator_norm", 0.0),
                    "formal_extra_energy_after" => get(accepted_formal, "extra_energy", 0.0),
                    "formal_shell_count_after" => get(accepted_formal, "shell_count", 0),
                    "residual_norm_after" => accepted_state.residual_norm,
                    "relative_residual_after" => accepted_state.relative_residual,
                    "accepted_step_scale" => accepted_alpha,
                    "accepted_trial_index" => accepted_trial_index,
                    "accepted_by" => accepted_reason,
                    "used_best_available_trial" => accepted_reason == "best_available_trial",
                    "line_search_merit_after" => _line_search_merit(accepted_state),
                    "relative_incremental_work" => relative_incremental_work,
                    "convergence_checks" => Dict(string(k)=>v for (k,v) in pairs(convergence)),
                    "line_search_selection_policy" => nonlinear_method === :formal_shell_green_lagrange ?
                        "prefer_non_worsening_residual_then_larger_armijo_step" :
                        "first_acceptable_trial",
                    "near_converged_cleanup_gate_active" =>
                        nonlinear_method === :formal_shell_green_lagrange &&
                        current_state.relative_residual <= near_converged_residual_band,
                    "near_converged_cleanup_efficiency_lambda" =>
                        nonlinear_method === :formal_shell_green_lagrange ? near_converged_efficiency_lambda : 0.0,
                    "minimum_merit_trial_index" => best_trial_index,
                    "minimum_merit_step_scale" => best_alpha,
                    "minimum_merit_value" => best_metric,
                    "minimum_acceptable_trial_index" =>
                        nonlinear_method === :formal_shell_green_lagrange && best_accepted_state !== nothing ?
                        best_accepted_trial_index :
                        accepted_trial_index,
                    "minimum_acceptable_step_scale" =>
                        nonlinear_method === :formal_shell_green_lagrange && best_accepted_state !== nothing ?
                        best_accepted_alpha :
                        accepted_alpha,
                    "accepted_is_minimum_merit_trial" => accepted_trial_index == best_trial_index,
                    "accepted_is_minimum_acceptable_trial" =>
                        accepted_trial_index ==
                        (nonlinear_method === :formal_shell_green_lagrange && best_accepted_state !== nothing ?
                         best_accepted_trial_index :
                         accepted_trial_index),
                    "residual_reduced" => accepted_residual_reduced,
                    "internal_force_reduced" => accepted_internal_force_reduced,
                    "potential_reduced" => accepted_potential_reduced,
                    "line_search_trials" => line_search_trials,
                    "kg_nnz" => nnz(accepted_state.Kg),
                    "kg_norm" => norm(accepted_state.Kg.nzval),
                ))

                log_msg("[SOLVER] NL target=$(round(attempted_scale, sigdigits=4)) iter $iter: rel_change=$(round(rel_change, sigdigits=4)), rel_res_before=$(round(current_state.relative_residual, sigdigits=4)), rel_res_after=$(round(accepted_state.relative_residual, sigdigits=4)), alpha=$(round(accepted_alpha, sigdigits=4))")

                if line_search_failed
                    message = correction_failure === nothing ?
                        "line search failed: no finite acceptable trial" : "correction failed: $correction_failure"
                    log_msg("[SOLVER] NL $message; requesting load cutback")
                    break
                elseif convergence.converged
                    step_converged = true
                    break
                end
            end

            if initial_state_failure !== nothing
                message = sprint(showerror, initial_state_failure)
                retry = cutback_count < max_cutbacks && attempted_increment > 1e-12
                push!(attempt_history, Dict{String,Any}(
                    "attempt"=>cutback_count+1,"load_scale"=>attempted_scale,
                    "load_increment"=>attempted_increment,"cutback_count"=>cutback_count,
                    "converged"=>false,"iterations"=>step_records,
                    "initial_relative_residual"=>Inf,"final_relative_change"=>Inf,
                    "final_relative_residual"=>Inf,"final_relative_incremental_work"=>Inf,
                    "recovery_relative_change"=>0.0,"reused_final_state"=>false,
                    "initial_state_failure"=>message,
                    "termination_reason"=>retry ? "cutback_retry" : "cutback_exhausted"))
                log_msg("[SOLVER] NL initial state failed: $message; requesting load cutback")
                if retry
                    recovery_reference_increment = attempted_increment
                    attempted_increment *= cutback_reduction
                    attempted_scale = current_load_scale + attempted_increment
                    cutback_count += 1
                    log_msg("[SOLVER] NL cutback: retrying with reduced load increment $(round(attempted_increment, sigdigits=4)) (target scale $(round(attempted_scale, sigdigits=4)))")
                    continue
                end
                # No evaluated trial exists to recover here. Export only a
                # real earlier checkpoint; with none, preserve the failure.
                final_bundle === nothing && throw(initial_state_failure)
                accepted_step += 1
                push!(load_history, Dict{String,Any}(
                    "step"=>accepted_step,"load_scale"=>attempted_scale,
                    "load_increment"=>attempted_increment,"accepted"=>false,"converged"=>false,
                    "cutback_count"=>cutback_count,"attempts"=>attempt_history,"iterations"=>step_records,
                    "initial_relative_residual"=>Inf,"final_relative_change"=>Inf,
                    "final_relative_residual"=>Inf,"final_relative_incremental_work"=>Inf,
                    "recovery_relative_change"=>0.0,"reused_final_state"=>false,
                    "initial_state_failure"=>message,"terminated_early"=>true,
                    "termination_reason"=>"cutback_exhausted",
                    "tiny_increment_step"=>attempted_increment<=max(1e-12,nominal_increment*1e-4)))
                terminated_early = true
                step_accepted = true
                break
            end

            reused_final_state = last_accepted_state !== nothing
            final_state = if reused_final_state
                accepted_state_reuse_count += 1
                last_accepted_state
            else
                state_evaluation_count += 1
                evaluate_state(u_iter, F_step)
            end
            final_solver_diagnostics = Dict{String,Any}(
                "backend" => "nonlinear_postprocess",
                "bc_partition" => final_state.bc_diagnostics,
                "residual_norm" => final_state.residual_norm,
                "relative_residual" => final_state.relative_residual,
            )
            if followers !== nothing
                final_solver_diagnostics["follower_loading"]=_follower_result_metadata(followers,u_iter,attempted_scale)
            end
            u_out, stresses, sub_res = _build_results_from_state(
                ndof, model, id_map, X, node_R, u_iter, final_state.residual_vector, snorm_normals, final_solver_diagnostics;
                active_load_id=load_id,
                active_load_scale=Float64(attempted_scale),
                # Dependent MPC/RBE3 residuals are constraint forces, not SPC
                # reactions. Mask in the analysis frame before rotating.
                spc_dofs=Set(d for d in final_state.fixed_dofs if !haskey(rbe3_map,d)),
                corotational_context=corotational_context,
            )
            recovery_relative_change = 0.0
            final_rel_residual = final_state.relative_residual
            final_checks = _nonlinear_convergence_checks(final_rel_change,
                final_rel_residual, final_relative_incremental_work,
                tol, residual_tol, work_tol, convergence_criteria)
            step_converged = !line_search_failed && (step_converged || final_checks.converged)
            attempt_termination_reason = step_converged ? "converged" :
                ((cutback_count < max_cutbacks && attempted_increment > 1e-12) ? "cutback_retry" : "cutback_exhausted")

            attempt_record = Dict(
                "attempt" => cutback_count + 1,
                "load_scale" => attempted_scale,
                "load_increment" => attempted_increment,
                "cutback_count" => cutback_count,
                "converged" => step_converged,
                "iterations" => step_records,
                "initial_relative_residual" => initial_rel_residual,
                "final_relative_change" => final_rel_change,
                "final_relative_residual" => final_rel_residual,
                "final_relative_incremental_work" => final_relative_incremental_work,
                "convergence_checks" => Dict(string(k)=>v for (k,v) in pairs(final_checks)),
                "recovery_relative_change" => recovery_relative_change,
                "reused_final_state" => reused_final_state,
                "line_search_failed" => line_search_failed,
                "correction_failure" => correction_failure,
                "termination_reason" => attempt_termination_reason,
            )
            push!(attempt_history, attempt_record)

            if step_converged
                accepted_step += 1
                current_load_scale = attempted_scale
                u_committed .= u_iter
                final_bundle = (u_out, stresses, sub_res, copy(u_committed), final_state.fixed_dofs, final_state.Kg)
                final_state_summary = final_state
                exported_step_index = accepted_step
                exported_load_scale = current_load_scale
                exported_state_accepted = true
                if intermediate_output
                    push!(intermediate_results, Dict{String,Any}(
                        "step"=>accepted_step, "load_scale"=>current_load_scale,
                        "displacements"=>deepcopy(sub_res["displacements"]),
                        "spc_forces"=>deepcopy(sub_res["spc_forces"]),
                        "forces"=>deepcopy(sub_res["forces"]),
                        "stresses"=>deepcopy(sub_res["stresses"]),
                        "strains"=>deepcopy(sub_res["strains"])))
                end
                remaining_after_accept = max(1.0 - current_load_scale, 0.0)
                tiny_increment_threshold = max(1e-12, nominal_increment * 1e-4)
                tiny_increment_step = attempted_increment <= tiny_increment_threshold
                growth_quality = _step_growth_quality(step_records)
                fast_convergence = growth_quality.eligible
                next_increment_reason = "nominal_schedule"
                candidate_next_increment = nominal_increment
                cutback_recovery_quality = nothing
                push!(load_history, Dict(
                    "step" => accepted_step,
                    "load_scale" => current_load_scale,
                    "load_increment" => attempted_increment,
                    "accepted" => true,
                    "converged" => true,
                    "cutback_count" => cutback_count,
                    "attempts" => attempt_history,
                    "iterations" => step_records,
                    "initial_relative_residual" => initial_rel_residual,
                    "final_relative_change" => final_rel_change,
                    "final_relative_residual" => final_rel_residual,
                    "final_relative_incremental_work" => final_relative_incremental_work,
                    "recovery_relative_change" => recovery_relative_change,
                    "reused_final_state" => reused_final_state,
                    "termination_reason" => "converged",
                    "fast_convergence" => fast_convergence,
                    "growth_eligible" => growth_quality.eligible,
                    "growth_all_full_step_iterations" => growth_quality.all_full_step_iterations,
                    "growth_monotone_residual_acceptance" => growth_quality.monotone_residual_acceptance,
                    "growth_used_best_available_trial" => growth_quality.used_best_available_trial,
                    "growth_max_line_search_backtracks" => growth_quality.max_line_search_backtracks,
                    "growth_max_accepted_trial_index" => growth_quality.max_accepted_trial_index,
                    "growth_iteration_budget_satisfied" => growth_quality.iteration_budget_satisfied,
                    "tiny_increment_step" => tiny_increment_step,
                ))
                if cutback_count > 0
                    cutback_recovery_quality = _cutback_recovery_quality(
                        initial_rel_residual,
                        final_rel_residual,
                        attempted_increment,
                        requested_increment,
                    )
                    if !fast_convergence
                        cutback_recovery_quality = merge(cutback_recovery_quality, (accepted_ratio=1.0,))
                    end
                    recovered_increment = attempted_increment * cutback_recovery_quality.accepted_ratio
                    candidate_next_increment = min(nominal_increment, recovered_increment)
                    next_increment_reason =
                        candidate_next_increment > attempted_increment + 1e-12 ?
                        "cutback_recovery" :
                        "hold_converged_increment"
                elseif fast_convergence && step_growth > 1.0
                    candidate_next_increment = max(nominal_increment, attempted_increment * step_growth)
                    next_increment_reason = "fast_convergence_growth"
                else
                    # Do not undo a successful cutback on the next slow step.
                    # Returning directly to the nominal increment can recreate
                    # the same rejected load jump indefinitely.
                    candidate_next_increment = min(nominal_increment, attempted_increment)
                    next_increment_reason = candidate_next_increment < nominal_increment ?
                        "hold_converged_increment" : "nominal_schedule"
                end
                next_increment = min(remaining_after_accept, candidate_next_increment)
                if next_increment_reason == "fast_convergence_growth" && next_increment > nominal_increment + 1e-12
                    step_growth_applied_count += 1
                    load_history[end]["step_growth_applied"] = true
                else
                    load_history[end]["step_growth_applied"] = false
                end
                load_history[end]["next_load_increment"] = next_increment
                load_history[end]["next_increment_reason"] = next_increment_reason
                load_history[end]["next_increment_ratio"] =
                    attempted_increment > 0.0 ? next_increment / attempted_increment : 0.0
                load_history[end]["recovery_reference_increment"] = recovery_reference_increment
                if cutback_count > 0
                    load_history[end]["recovery_reference_ratio"] =
                        attempted_increment > 0.0 ? recovery_reference_increment / attempted_increment : 0.0
                    load_history[end]["cutback_recovery_contraction_ratio"] =
                        cutback_recovery_quality === nothing ? 1.0 : cutback_recovery_quality.contraction_ratio
                    load_history[end]["cutback_recovery_proposed_ratio"] =
                        cutback_recovery_quality === nothing ? 1.0 : cutback_recovery_quality.proposed_ratio
                    load_history[end]["cutback_recovery_accepted_ratio"] =
                        cutback_recovery_quality === nothing ? 1.0 : cutback_recovery_quality.accepted_ratio
                end
                step_accepted = true
            elseif cutback_count < max_cutbacks && attempted_increment > 1e-12
                recovery_reference_increment = attempted_increment
                attempted_increment *= cutback_reduction
                attempted_scale = current_load_scale + attempted_increment
                cutback_count += 1
                log_msg("[SOLVER] NL cutback: retrying with reduced load increment $(round(attempted_increment, sigdigits=4)) (target scale $(round(attempted_scale, sigdigits=4)))")
            else
                accepted_step += 1
                # Keep the last accepted checkpoint, including its reactions,
                # element recovery and Kg. Never relabel this failed attempt
                # with the previous accepted load. No all-step arrays are kept.
                if final_bundle === nothing
                    final_bundle = (u_out, stresses, sub_res, copy(u_iter), final_state.fixed_dofs, final_state.Kg)
                    final_state_summary = final_state
                    exported_step_index = accepted_step
                    exported_load_scale = attempted_scale
                end
                push!(load_history, Dict(
                    "step" => accepted_step,
                    "load_scale" => attempted_scale,
                    "load_increment" => attempted_increment,
                    "accepted" => false,
                    "converged" => false,
                    "cutback_count" => cutback_count,
                    "attempts" => attempt_history,
                    "iterations" => step_records,
                    "initial_relative_residual" => initial_rel_residual,
                    "final_relative_change" => final_rel_change,
                    "final_relative_residual" => final_rel_residual,
                    "final_relative_incremental_work" => final_relative_incremental_work,
                    "recovery_relative_change" => recovery_relative_change,
                    "reused_final_state" => reused_final_state,
                    "terminated_early" => true,
                    "termination_reason" => "cutback_exhausted",
                    "tiny_increment_step" => attempted_increment <= max(1e-12, nominal_increment * 1e-4),
                ))
                terminated_early = true
                step_accepted = true
            end
        end

        if terminated_early
            break
        end
    end

    isnothing(final_bundle) && error("[SOLVER] Nonlinear static solve did not produce any iterate")
    u_out, stresses, sub_res, u_analysis, fixed_dofs, Kg = final_bundle
    final_formal_diagnostics = isnothing(final_state_summary) ?
        Dict{String,Any}() :
        _state_field(final_state_summary, :formal_diagnostics, Dict{String,Any}())
    final_potential_energy = isnothing(final_state_summary) ? nothing :
        _state_field(final_state_summary, :potential_energy, nothing)
    final_internal_energy = isnothing(final_state_summary) ? nothing :
        _state_field(final_state_summary, :internal_energy, nothing)
    line_search_acceptance_counts = Dict(
        "residual_tolerance" => 0,
        "residual_reduction" => 0,
        "armijo" => 0,
        "best_available_trial" => 0,
        "line_search_failed" => 0,
        "correction_failed" => 0,
    )
    line_search_trial_count = 0
    line_search_backtrack_count = 0
    iterations_with_residual_reduction = 0
    iterations_with_internal_force_reduction = 0
    iterations_with_potential_reduction = 0
    iterations_with_nonminimum_merit_acceptance = 0
    iterations_with_nonminimum_acceptable_acceptance = 0
    iterations_with_minimum_acceptable_distinct_from_minimum_merit = 0
    max_minimum_merit_trial_gap = 0
    max_minimum_acceptable_trial_gap = 0
    max_minimum_acceptable_vs_merit_trial_gap = 0
    tiny_increment_threshold = max(1e-12, nominal_increment * 1e-4)
    tiny_increment_step_count = 0
    tiny_increment_cutback_step_count = 0
    tiny_increment_nominal_recovery_count = 0
    tiny_increment_plateau_count = 0
    tiny_increment_plateaus = Any[]
    max_consecutive_tiny_increment_steps = 0
    max_consecutive_tiny_cutback_steps = 0
    current_tiny_increment_streak = 0
    current_tiny_cutback_streak = 0
    current_tiny_plateau_start_step = 0
    current_tiny_plateau_end_step = 0
    current_tiny_plateau_entry_load_scale = 0.0
    current_tiny_plateau_exit_load_scale = 0.0
    current_tiny_plateau_entry_increment = 0.0
    current_tiny_plateau_exit_increment = 0.0
    current_tiny_plateau_exit_next_increment = 0.0
    current_tiny_plateau_exit_next_reason = ""
    current_tiny_plateau_cutback_step_count = 0
    current_tiny_plateau_max_cutback_recovery_ratio = 0.0
    current_tiny_plateau_max_recovery_reference_ratio = 0.0
    current_tiny_plateau_iteration_count = 0
    current_tiny_plateau_line_search_trial_count = 0
    current_tiny_plateau_line_search_backtrack_count = 0
    current_tiny_plateau_residual_satisfied_retry_count = 0
    current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio = Inf
    max_next_increment_ratio = 0.0
    max_cutback_recovery_ratio = 0.0
    max_cutback_recovery_contraction_ratio = 0.0
    max_cutback_recovery_proposed_ratio = 0.0
    max_tiny_increment_recovery_ratio = 0.0
    tiny_increment_plateau_iteration_count = 0
    tiny_increment_plateau_line_search_trial_count = 0
    tiny_increment_plateau_line_search_backtrack_count = 0
    tiny_increment_plateau_residual_satisfied_retry_count = 0
    residual_satisfied_retry_count = 0
    tiny_increment_residual_satisfied_retry_count = 0
    min_residual_satisfied_retry_relative_change_ratio = Inf
    min_tiny_increment_residual_satisfied_retry_relative_change_ratio = Inf
    max_tiny_plateau_iteration_count = 0
    max_tiny_plateau_line_search_trial_count = 0
    max_tiny_plateau_line_search_backtrack_count = 0
    max_tiny_plateau_residual_satisfied_retry_count = 0
    for step in load_history
        accepted = get(step, "accepted", false)
        is_tiny_step = accepted && Float64(get(step, "load_increment", Inf)) <= tiny_increment_threshold
        is_tiny_cutback_step = is_tiny_step && Int(get(step, "cutback_count", 0)) > 0
        step_number = Int(get(step, "step", 0))
        step_load_scale = Float64(get(step, "load_scale", 0.0))
        step_load_increment = Float64(get(step, "load_increment", 0.0))
        step_next_increment = Float64(get(step, "next_load_increment", 0.0))
        step_next_increment_reason = String(get(step, "next_increment_reason", ""))
        step_next_increment_ratio =
            accepted && haskey(step, "next_increment_ratio") ?
            Float64(get(step, "next_increment_ratio", 0.0)) :
            0.0
        step_recovery_reference_ratio =
            accepted && haskey(step, "recovery_reference_ratio") ?
            Float64(get(step, "recovery_reference_ratio", 0.0)) :
            0.0
        step_iteration_count = 0
        step_line_search_trial_count = 0
        step_line_search_backtrack_count = 0
        step_residual_satisfied_retry_count = 0
        step_min_residual_satisfied_retry_relative_change_ratio = Inf
        for attempt in get(step, "attempts", Any[])
            iter_records = get(attempt, "iterations", Any[])
            step_iteration_count += length(iter_records)
            for iter_record in iter_records
                n_trials = length(get(iter_record, "line_search_trials", Any[]))
                step_line_search_trial_count += n_trials
                step_line_search_backtrack_count += max(n_trials - 1, 0)
            end
            if String(get(attempt, "termination_reason", "")) == "cutback_retry" &&
               Float64(get(attempt, "final_relative_residual", Inf)) < residual_tol
                step_residual_satisfied_retry_count += 1
                step_min_residual_satisfied_retry_relative_change_ratio = min(
                    step_min_residual_satisfied_retry_relative_change_ratio,
                    Float64(get(attempt, "final_relative_change", Inf)) / max(tol, 1e-30),
                )
            end
        end
        residual_satisfied_retry_count += step_residual_satisfied_retry_count
        if isfinite(step_min_residual_satisfied_retry_relative_change_ratio)
            min_residual_satisfied_retry_relative_change_ratio = min(
                min_residual_satisfied_retry_relative_change_ratio,
                step_min_residual_satisfied_retry_relative_change_ratio,
            )
        end

        if is_tiny_step
            current_tiny_increment_streak += 1
            if current_tiny_increment_streak == 1
                tiny_increment_plateau_count += 1
                current_tiny_plateau_start_step = step_number
                current_tiny_plateau_entry_load_scale = max(step_load_scale - step_load_increment, 0.0)
                current_tiny_plateau_entry_increment = step_load_increment
                current_tiny_plateau_cutback_step_count = 0
                current_tiny_plateau_max_cutback_recovery_ratio = 0.0
                current_tiny_plateau_max_recovery_reference_ratio = 0.0
                current_tiny_plateau_iteration_count = 0
                current_tiny_plateau_line_search_trial_count = 0
                current_tiny_plateau_line_search_backtrack_count = 0
                current_tiny_plateau_residual_satisfied_retry_count = 0
                current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio = Inf
            end
            current_tiny_plateau_end_step = step_number
            current_tiny_plateau_exit_load_scale = step_load_scale
            current_tiny_plateau_exit_increment = step_load_increment
            current_tiny_plateau_exit_next_increment = step_next_increment
            current_tiny_plateau_exit_next_reason = step_next_increment_reason
            is_tiny_cutback_step && (current_tiny_plateau_cutback_step_count += 1)
            current_tiny_plateau_iteration_count += step_iteration_count
            current_tiny_plateau_line_search_trial_count += step_line_search_trial_count
            current_tiny_plateau_line_search_backtrack_count += step_line_search_backtrack_count
            current_tiny_plateau_residual_satisfied_retry_count += step_residual_satisfied_retry_count
            if isfinite(step_min_residual_satisfied_retry_relative_change_ratio)
                current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio = min(
                    current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio,
                    step_min_residual_satisfied_retry_relative_change_ratio,
                )
            end
            if step_next_increment_reason == "cutback_recovery"
                current_tiny_plateau_max_cutback_recovery_ratio = max(
                    current_tiny_plateau_max_cutback_recovery_ratio,
                    step_next_increment_ratio,
                )
            end
            current_tiny_plateau_max_recovery_reference_ratio = max(
                current_tiny_plateau_max_recovery_reference_ratio,
                step_recovery_reference_ratio,
            )
            max_consecutive_tiny_increment_steps = max(max_consecutive_tiny_increment_steps, current_tiny_increment_streak)
        else
            if current_tiny_increment_streak > 0
                push!(tiny_increment_plateaus, Dict(
                    "start_step" => current_tiny_plateau_start_step,
                    "end_step" => current_tiny_plateau_end_step,
                    "step_count" => current_tiny_increment_streak,
                    "cutback_step_count" => current_tiny_plateau_cutback_step_count,
                    "nominal_recovery_exit" => current_tiny_plateau_exit_next_reason == "nominal_schedule",
                    "entry_load_scale" => current_tiny_plateau_entry_load_scale,
                    "exit_load_scale" => current_tiny_plateau_exit_load_scale,
                    "entry_load_increment" => current_tiny_plateau_entry_increment,
                    "exit_load_increment" => current_tiny_plateau_exit_increment,
                    "exit_next_increment" => current_tiny_plateau_exit_next_increment,
                    "exit_next_increment_reason" => current_tiny_plateau_exit_next_reason,
                    "max_cutback_recovery_ratio" => current_tiny_plateau_max_cutback_recovery_ratio,
                    "max_recovery_reference_ratio" => current_tiny_plateau_max_recovery_reference_ratio,
                    "iteration_count" => current_tiny_plateau_iteration_count,
                    "line_search_trial_count" => current_tiny_plateau_line_search_trial_count,
                    "line_search_backtrack_count" => current_tiny_plateau_line_search_backtrack_count,
                    "residual_satisfied_retry_count" => current_tiny_plateau_residual_satisfied_retry_count,
                    "min_residual_satisfied_retry_relative_change_ratio" =>
                        isfinite(current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio) ?
                        current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio : 0.0,
                    "load_scale_span" => max(current_tiny_plateau_exit_load_scale - current_tiny_plateau_entry_load_scale, 0.0),
                ))
                tiny_increment_plateau_iteration_count += current_tiny_plateau_iteration_count
                tiny_increment_plateau_line_search_trial_count += current_tiny_plateau_line_search_trial_count
                tiny_increment_plateau_line_search_backtrack_count += current_tiny_plateau_line_search_backtrack_count
                tiny_increment_plateau_residual_satisfied_retry_count += current_tiny_plateau_residual_satisfied_retry_count
                max_tiny_plateau_iteration_count = max(max_tiny_plateau_iteration_count, current_tiny_plateau_iteration_count)
                max_tiny_plateau_line_search_trial_count = max(max_tiny_plateau_line_search_trial_count, current_tiny_plateau_line_search_trial_count)
                max_tiny_plateau_line_search_backtrack_count = max(max_tiny_plateau_line_search_backtrack_count, current_tiny_plateau_line_search_backtrack_count)
                max_tiny_plateau_residual_satisfied_retry_count = max(max_tiny_plateau_residual_satisfied_retry_count, current_tiny_plateau_residual_satisfied_retry_count)
            end
            current_tiny_increment_streak = 0
            current_tiny_plateau_start_step = 0
            current_tiny_plateau_end_step = 0
            current_tiny_plateau_entry_load_scale = 0.0
            current_tiny_plateau_exit_load_scale = 0.0
            current_tiny_plateau_entry_increment = 0.0
            current_tiny_plateau_exit_increment = 0.0
            current_tiny_plateau_exit_next_increment = 0.0
            current_tiny_plateau_exit_next_reason = ""
            current_tiny_plateau_cutback_step_count = 0
            current_tiny_plateau_max_cutback_recovery_ratio = 0.0
            current_tiny_plateau_max_recovery_reference_ratio = 0.0
            current_tiny_plateau_iteration_count = 0
            current_tiny_plateau_line_search_trial_count = 0
            current_tiny_plateau_line_search_backtrack_count = 0
            current_tiny_plateau_residual_satisfied_retry_count = 0
            current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio = Inf
        end

        if is_tiny_cutback_step
            current_tiny_cutback_streak += 1
        else
            current_tiny_cutback_streak = 0
        end
        max_consecutive_tiny_cutback_steps = max(max_consecutive_tiny_cutback_steps, current_tiny_cutback_streak)

        if accepted && haskey(step, "next_increment_ratio")
            max_next_increment_ratio = max(max_next_increment_ratio, Float64(get(step, "next_increment_ratio", 0.0)))
        end
        if accepted && get(step, "next_increment_reason", "") == "cutback_recovery" && haskey(step, "next_increment_ratio")
            ratio = Float64(get(step, "next_increment_ratio", 0.0))
            max_cutback_recovery_ratio = max(max_cutback_recovery_ratio, ratio)
            if haskey(step, "cutback_recovery_contraction_ratio")
                max_cutback_recovery_contraction_ratio = max(
                    max_cutback_recovery_contraction_ratio,
                    Float64(get(step, "cutback_recovery_contraction_ratio", 0.0)),
                )
            end
            if haskey(step, "cutback_recovery_proposed_ratio")
                max_cutback_recovery_proposed_ratio = max(
                    max_cutback_recovery_proposed_ratio,
                    Float64(get(step, "cutback_recovery_proposed_ratio", 0.0)),
                )
            end
            is_tiny_step && (max_tiny_increment_recovery_ratio = max(max_tiny_increment_recovery_ratio, ratio))
        end

        if get(step, "accepted", false) &&
           Float64(get(step, "load_increment", Inf)) <= tiny_increment_threshold
            tiny_increment_step_count += 1
            Int(get(step, "cutback_count", 0)) > 0 && (tiny_increment_cutback_step_count += 1)
            step_next_increment_reason == "nominal_schedule" &&
                (tiny_increment_nominal_recovery_count += 1)
            tiny_increment_residual_satisfied_retry_count += step_residual_satisfied_retry_count
            if isfinite(step_min_residual_satisfied_retry_relative_change_ratio)
                min_tiny_increment_residual_satisfied_retry_relative_change_ratio = min(
                    min_tiny_increment_residual_satisfied_retry_relative_change_ratio,
                    step_min_residual_satisfied_retry_relative_change_ratio,
                )
            end
        end
        for attempt in get(step, "attempts", Any[])
            for iter_record in get(attempt, "iterations", Any[])
                reason = String(get(iter_record, "accepted_by", ""))
                if haskey(line_search_acceptance_counts, reason)
                    line_search_acceptance_counts[reason] += 1
                end
                get(iter_record, "residual_reduced", false) === true && (iterations_with_residual_reduction += 1)
                get(iter_record, "internal_force_reduced", false) === true && (iterations_with_internal_force_reduction += 1)
                get(iter_record, "potential_reduced", false) === true && (iterations_with_potential_reduction += 1)
                accepted_trial_idx = Int(get(iter_record, "accepted_trial_index", 0))
                minimum_merit_trial_idx = Int(get(iter_record, "minimum_merit_trial_index", accepted_trial_idx))
                minimum_acceptable_trial_idx = Int(get(iter_record, "minimum_acceptable_trial_index", accepted_trial_idx))
                accepted_trial_idx != minimum_merit_trial_idx &&
                    (iterations_with_nonminimum_merit_acceptance += 1)
                accepted_trial_idx != minimum_acceptable_trial_idx &&
                    (iterations_with_nonminimum_acceptable_acceptance += 1)
                minimum_acceptable_trial_idx != minimum_merit_trial_idx &&
                    (iterations_with_minimum_acceptable_distinct_from_minimum_merit += 1)
                max_minimum_merit_trial_gap = max(
                    max_minimum_merit_trial_gap,
                    abs(minimum_merit_trial_idx - accepted_trial_idx),
                )
                max_minimum_acceptable_trial_gap = max(
                    max_minimum_acceptable_trial_gap,
                    abs(minimum_acceptable_trial_idx - accepted_trial_idx),
                )
                max_minimum_acceptable_vs_merit_trial_gap = max(
                    max_minimum_acceptable_vs_merit_trial_gap,
                    abs(minimum_acceptable_trial_idx - minimum_merit_trial_idx),
                )
                n_trials = length(get(iter_record, "line_search_trials", Any[]))
                line_search_trial_count += n_trials
                line_search_backtrack_count += max(n_trials - 1, 0)
            end
        end
    end
    if current_tiny_increment_streak > 0
        push!(tiny_increment_plateaus, Dict(
            "start_step" => current_tiny_plateau_start_step,
            "end_step" => current_tiny_plateau_end_step,
            "step_count" => current_tiny_increment_streak,
            "cutback_step_count" => current_tiny_plateau_cutback_step_count,
            "nominal_recovery_exit" => current_tiny_plateau_exit_next_reason == "nominal_schedule",
            "entry_load_scale" => current_tiny_plateau_entry_load_scale,
            "exit_load_scale" => current_tiny_plateau_exit_load_scale,
            "entry_load_increment" => current_tiny_plateau_entry_increment,
            "exit_load_increment" => current_tiny_plateau_exit_increment,
            "exit_next_increment" => current_tiny_plateau_exit_next_increment,
            "exit_next_increment_reason" => current_tiny_plateau_exit_next_reason,
            "max_cutback_recovery_ratio" => current_tiny_plateau_max_cutback_recovery_ratio,
            "max_recovery_reference_ratio" => current_tiny_plateau_max_recovery_reference_ratio,
            "iteration_count" => current_tiny_plateau_iteration_count,
            "line_search_trial_count" => current_tiny_plateau_line_search_trial_count,
            "line_search_backtrack_count" => current_tiny_plateau_line_search_backtrack_count,
            "residual_satisfied_retry_count" => current_tiny_plateau_residual_satisfied_retry_count,
            "min_residual_satisfied_retry_relative_change_ratio" =>
                isfinite(current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio) ?
                current_tiny_plateau_min_residual_satisfied_retry_relative_change_ratio : 0.0,
            "load_scale_span" => max(current_tiny_plateau_exit_load_scale - current_tiny_plateau_entry_load_scale, 0.0),
        ))
        tiny_increment_plateau_iteration_count += current_tiny_plateau_iteration_count
        tiny_increment_plateau_line_search_trial_count += current_tiny_plateau_line_search_trial_count
        tiny_increment_plateau_line_search_backtrack_count += current_tiny_plateau_line_search_backtrack_count
        tiny_increment_plateau_residual_satisfied_retry_count += current_tiny_plateau_residual_satisfied_retry_count
        max_tiny_plateau_iteration_count = max(max_tiny_plateau_iteration_count, current_tiny_plateau_iteration_count)
        max_tiny_plateau_line_search_trial_count = max(max_tiny_plateau_line_search_trial_count, current_tiny_plateau_line_search_trial_count)
        max_tiny_plateau_line_search_backtrack_count = max(max_tiny_plateau_line_search_backtrack_count, current_tiny_plateau_line_search_backtrack_count)
        max_tiny_plateau_residual_satisfied_retry_count = max(max_tiny_plateau_residual_satisfied_retry_count, current_tiny_plateau_residual_satisfied_retry_count)
    end
    converged = !terminated_early && !isempty(load_history) && current_load_scale >= 1.0 - 1e-12 &&
        all(get(step, "converged", false) for step in load_history)
    sub_res["nonlinear_diagnostics"] = Dict(
        "scheme" => nonlinear_method === :corotational_shell ? "corotational_engineering_spin_compliance_line_search" :
            nonlinear_method === :formal_shell_green_lagrange ?
            "formal_shell_green_lagrange_line_search" :
            nonlinear_method === :linear_elastic ? "incremental_linear_elastic" :
            "experimental_geometric_residual_line_search",
        "nonlinear_method" => String(nonlinear_method),
        "requested_nonlinear_method" => String(requested_nonlinear_method),
        "nonlinear_selection_reason" => nonlinear_selection_reason,
        "automatic_shell_energy_supported" => automatic_support.supported,
        "automatic_membrane_energy_preserved" => automatic_membrane_energy &&
            requested_nonlinear_method===:auto && nonlinear_method===:formal_shell_green_lagrange,
        "corotational_shell_supported"=>corotational_support.supported,
        "corotational_shell_scope"=>corotational_support.reason,
        "corotational_force_precision_refinements"=>corotational_context===nothing ? 0 : corotational_context.precision_refinements[],
        "corotational_force_refinement_bits"=>corotational_context===nothing ? nothing : 128,
        "corotational_roundoff_force_trigger"=>corotational_context===nothing ? nothing : corotational_context.roundoff_force_bound,
        "automatic_shell_energy_scope" => automatic_support.reason,
        "load_steps" => load_history,
        "requested_load_step_count" => load_steps,
        "load_step_count" => length(load_history),
        "accepted_load_step_count" => count(step -> get(step, "accepted", false), load_history),
        "base_load_increment" => nominal_increment,
        "max_iterations_per_step" => max_iter,
        "tolerance" => tol,
        "residual_tolerance" => residual_tol,
        "work_tolerance" => work_tol,
        "convergence_criteria" => convergence_criteria,
        "convergence_policy" => convergence_criteria == "LEGACY" ? "P AND (U OR W)" : "all selected criteria",
        "intermediate_output_requested" => intermediate_output,
        "intermediate_output_count" => length(intermediate_results),
        "residual_model" => nonlinear_method === :corotational_shell ? "corotational_engineering_spin" : nonlinear_method === :formal_shell_green_lagrange ? "formal_internal_force" :
            nonlinear_method === :linear_elastic ? "linear_internal_force" : String(residual_model),
        "correction_tangent_model" => nonlinear_method === :corotational_shell ? "consistent_unsymmetric_force_jacobian" : nonlinear_method === :formal_shell_green_lagrange ? "formal_consistent_tangent" :
            nonlinear_method === :linear_elastic ? "linear_elastic" : "linear_plus_geometric",
        "relaxation" => relaxation,
        "line_search_max_backtracks" => line_search_max_backtracks,
        "line_search_reduction" => line_search_reduction,
        "max_cutbacks" => max_cutbacks,
        "cutback_reduction" => cutback_reduction,
        "step_growth" => step_growth,
        "formal_shell_supported" => formal_supported,
        "formal_support_class" => formal_support.support_class,
        "formal_support_unsupported_reason" =>
            isempty(formal_support.unsupported_reason) ? missing : formal_support.unsupported_reason,
        "formal_support_total_shell_count" => formal_support.total_shell_count,
        "formal_support_quad4_count" => formal_support.quad4_count,
        "formal_support_tria3_count" => formal_support.tria3_count,
        "formal_support_planar_quad_count" => formal_support.planar_quad_count,
        "formal_support_warped_quad_count" => formal_support.warped_quad_count,
        "final_formal_diagnostics" => final_formal_diagnostics,
        "final_potential_energy" => isnothing(final_potential_energy) ? missing : final_potential_energy,
        "final_internal_energy" => isnothing(final_internal_energy) ? missing : final_internal_energy,
        "state_evaluation_count" => state_evaluation_count,
        "correction_partition_reuse_count" => correction_partition_reuse_count,
        "accepted_state_reuse_count" => accepted_state_reuse_count,
        "iteration_state_reuse_count" => iteration_state_reuse_count,
        "step_growth_applied_count" => step_growth_applied_count,
        "line_search_acceptance_counts" => line_search_acceptance_counts,
        "line_search_trial_count" => line_search_trial_count,
        "line_search_backtrack_count" => line_search_backtrack_count,
        "iterations_with_residual_reduction" => iterations_with_residual_reduction,
        "iterations_with_internal_force_reduction" => iterations_with_internal_force_reduction,
        "iterations_with_potential_reduction" => iterations_with_potential_reduction,
        "iterations_with_nonminimum_merit_acceptance" => iterations_with_nonminimum_merit_acceptance,
        "iterations_with_nonminimum_acceptable_acceptance" => iterations_with_nonminimum_acceptable_acceptance,
        "iterations_with_minimum_acceptable_distinct_from_minimum_merit" =>
            iterations_with_minimum_acceptable_distinct_from_minimum_merit,
        "max_minimum_merit_trial_gap" => max_minimum_merit_trial_gap,
        "max_minimum_acceptable_trial_gap" => max_minimum_acceptable_trial_gap,
        "max_minimum_acceptable_vs_merit_trial_gap" => max_minimum_acceptable_vs_merit_trial_gap,
        "tiny_increment_threshold" => tiny_increment_threshold,
        "tiny_increment_step_count" => tiny_increment_step_count,
        "tiny_increment_cutback_step_count" => tiny_increment_cutback_step_count,
        "tiny_increment_nominal_recovery_count" => tiny_increment_nominal_recovery_count,
        "tiny_increment_plateau_count" => tiny_increment_plateau_count,
        "tiny_increment_plateaus" => tiny_increment_plateaus,
        "tiny_increment_plateau_iteration_count" => tiny_increment_plateau_iteration_count,
        "tiny_increment_plateau_line_search_trial_count" => tiny_increment_plateau_line_search_trial_count,
        "tiny_increment_plateau_line_search_backtrack_count" => tiny_increment_plateau_line_search_backtrack_count,
        "tiny_increment_plateau_residual_satisfied_retry_count" => tiny_increment_plateau_residual_satisfied_retry_count,
        "max_consecutive_tiny_increment_steps" => max_consecutive_tiny_increment_steps,
        "max_consecutive_tiny_cutback_steps" => max_consecutive_tiny_cutback_steps,
        "max_tiny_plateau_iteration_count" => max_tiny_plateau_iteration_count,
        "max_tiny_plateau_line_search_trial_count" => max_tiny_plateau_line_search_trial_count,
        "max_tiny_plateau_line_search_backtrack_count" => max_tiny_plateau_line_search_backtrack_count,
        "max_tiny_plateau_residual_satisfied_retry_count" => max_tiny_plateau_residual_satisfied_retry_count,
        "max_next_increment_ratio" => max_next_increment_ratio,
        "max_cutback_recovery_ratio" => max_cutback_recovery_ratio,
        "max_cutback_recovery_contraction_ratio" => max_cutback_recovery_contraction_ratio,
        "max_cutback_recovery_proposed_ratio" => max_cutback_recovery_proposed_ratio,
        "max_tiny_increment_recovery_ratio" => max_tiny_increment_recovery_ratio,
        "residual_satisfied_retry_count" => residual_satisfied_retry_count,
        "tiny_increment_residual_satisfied_retry_count" => tiny_increment_residual_satisfied_retry_count,
        "min_residual_satisfied_retry_relative_change_ratio" =>
            isfinite(min_residual_satisfied_retry_relative_change_ratio) ?
            min_residual_satisfied_retry_relative_change_ratio : 0.0,
        "min_tiny_increment_residual_satisfied_retry_relative_change_ratio" =>
            isfinite(min_tiny_increment_residual_satisfied_retry_relative_change_ratio) ?
            min_tiny_increment_residual_satisfied_retry_relative_change_ratio : 0.0,
        "converged" => converged,
        "termination_reason" => converged ? "full_load_converged" :
            (terminated_early ? "cutback_exhausted" : "stopped_before_full_load"),
        "final_load_scale" => current_load_scale,
        "exported_state_kind" => exported_state_accepted ? "accepted_checkpoint" : "failed_iterate",
        "exported_state_accepted" => exported_state_accepted,
        "exported_load_scale" => exported_load_scale,
        "exported_step" => exported_step_index,
        "exported_relative_residual" => get(load_history[exported_step_index], "final_relative_residual", Inf),
        "exported_relative_change" => get(load_history[exported_step_index], "final_relative_change", Inf),
        "exported_relative_incremental_work" => get(load_history[exported_step_index], "final_relative_incremental_work", Inf),
        "final_relative_change" => isempty(load_history) ? Inf : get(last(load_history), "final_relative_change", Inf),
        "final_relative_residual" => isempty(load_history) ? Inf : get(last(load_history), "final_relative_residual", Inf),
        "final_relative_incremental_work" =>
            isempty(load_history) ? Inf : get(last(load_history), "final_relative_incremental_work", Inf),
        "final_kg_nnz" => nnz(Kg),
        "final_kg_norm" => norm(Kg.nzval),
    )
    sub_res["nonlinear_intermediate_results"] = intermediate_results
    return u_out, stresses, sub_res, u_analysis, fixed_dofs, Kg
end

# =============================================================================
# SOL105 BUCKLING EIGENVALUE SOLVER
# Solves: [K + lambda * Kg] * phi = 0  →  K*phi = lambda*(-Kg)*phi
# =============================================================================
function _buckling_krylovdim(nev_request::Int, n_free::Int)
    factor = max(solver_env_float("JFEM_SOL105_KRYLOV_DIM_FACTOR", 2.0), 1.0)
    offset = max(solver_env_int("JFEM_SOL105_KRYLOV_DIM_OFFSET", 20), 0)
    min_dim = max(solver_env_int("JFEM_SOL105_KRYLOV_DIM_MIN", 40), 1)
    kd = max(ceil(Int, factor * nev_request) + offset, min_dim, nev_request + 1)
    kd = min(kd, n_free)
    # KrylovKit can return an entire invariant subspace even when `howmany` is
    # smaller. Avoid the guaranteed full-space case when possible, but do not
    # mistake this for a raw-return cap: KrylovKit's public contract permits
    # additional Ritz pairs that converged at the same cost. The harvesting
    # loops below enforce the authoritative `nev_request` consumer cap.
    if nev_request < n_free - 1
        kd = min(kd, n_free - 1)
    end
    return kd
end

function _buckling_krylovtol()
    return max(solver_env_float("JFEM_SOL105_KRYLOV_TOL", 1e-12), 0.0)
end

function _buckling_krylov_retry_tol()
    return max(solver_env_float("JFEM_SOL105_KRYLOV_RETRY_TOL", 1e-16), 0.0)
end

function _buckling_krylovmaxiter()
    return max(solver_env_int("JFEM_SOL105_KRYLOV_MAXITER", 1000), 1)
end

function _buckling_original_pencil_residual(K, B, u, lambda)
    isfinite(lambda) || return Inf
    u_norm = norm(u)
    isfinite(u_norm) && u_norm > 0.0 || return Inf
    # Multiply the original pencil directly. Reconstructing K*u from
    # (K-sigma*B)*u + sigma*(B*u) can hide shift-induced cancellation errors.
    Ku = K * u
    Bu = B * u
    return norm(Ku - lambda * Bu) /
           max(norm(Ku), abs(lambda) * norm(Bu), eps(Float64))
end

# K-orthogonal deflation preserves the other eigenpairs of a symmetric pencil
# with positive-definite K, without increasing the requested number of pairs.
function _buckling_deflate!(x, excluded_pairs)
    for _ in 1:2, (u, dual) in excluded_pairs
        axpy!(-dot(dual, x), u, x)
    end
    return x
end

# One workspace belongs to one real-vector Arnoldi invocation. Every returned
# vector remains independently owned: KrylovKit retains earlier operator values.
function _buckling_shifted_operator(F, B, excluded_pairs)
    rhs = zeros(eltype(B), size(B, 1))
    # SparseArrays versions without a native three-argument solve retain the
    # established backslash path. A generic LinearAlgebra fallback may require
    # a two-argument ldiv! method that CHOLMOD does not provide.
    native_ldiv = applicable(ldiv!, rhs, F, rhs) &&
        which(ldiv!, (typeof(rhs), typeof(F), typeof(rhs))).module in
            (SparseArrays.CHOLMOD, SparseArrays.UMFPACK)
    if native_ldiv
        return x -> begin
            mul!(rhs, B, x)
            _buckling_deflate!(ldiv!(similar(rhs), F, rhs), excluded_pairs)
        end
    end
    return x -> begin
        mul!(rhs, B, x)
        _buckling_deflate!(F \ rhs, excluded_pairs)
    end
end

function _buckling_add_excluded_pair!(excluded_pairs, K, vector)
    u = _buckling_deflate!(Vector{Float64}(vector), excluded_pairs)
    norm(u) > 1e-8 * norm(vector) || return false
    u ./= norm(u)
    Ku = K * u
    denominator = dot(u, Ku)
    denominator > 100 * eps(Float64) * norm(Ku) || return false
    push!(excluded_pairs, (u, Ku ./ denominator))
    return true
end

"""Target the admissible buckling factors nearest the unloaded state.

An EIGRL interval bounds the permitted signed factors; a distant negative V1
does not request the most negative factors first. Preserve the sign of every
factor, and target zero when the interval crosses it. One-sided intervals use
their endpoint nearest zero and the corresponding transformed spectral end.
"""
function _buckling_eigrl_target(lower::Float64, upper::Float64, has_range::Bool)
    from_upper = has_range && isfinite(upper) && upper <= 0.0
    from_lower = has_range && isfinite(lower) && lower >= 0.0
    base = from_upper ? upper : from_lower ? lower : 0.0
    selector = from_upper ? :SR : from_lower ? :LR : :LM
    sigma = if iszero(base)
        0.0
    else
        delta = max(abs(base)*1e-12, 16eps(max(abs(base),1.0)))
        base + (from_upper ? delta : -delta)
    end
    (;from_upper,from_lower,base,selector,sigma)
end

function _buckling_independence_metric(K, elastic_backend, shifted_state)
    elastic_backend == "cholesky" && return K, true
    # A Cholesky factor of K-sigma*B certifies that matrix, not K. It is
    # nevertheless a valid norm for comparing directions of the same pencil.
    # Never apply a reduced-space metric to full-space eigenvectors.
    if shifted_state !== nothing && !shifted_state.reduced &&
       shifted_state.factor_backend in ("cholesky", "cholesky_cached") &&
       size(shifted_state.M) == size(K)
        return shifted_state.M, true
    end
    return K, false
end

function _buckling_merge_unique_eigenpairs(K, base_vals::Vector{Float64}, base_vecs::AbstractMatrix,
                                 add_vals::Vector{Float64}, add_vecs::AbstractMatrix;
                                 positive_definite::Bool=false,
                                 rel_tol::Float64=1e-4, abs_tol::Float64=1e-8)
    merged_vals = copy(base_vals)
    merged_vec_cols = [Vector{Float64}(base_vecs[:, i]) for i in 1:size(base_vecs, 2)]
    added = 0
    for j in eachindex(add_vals)
        lam = Float64(add_vals[j])
        close_indices = findall(existing ->
            abs(existing - lam) <= max(abs_tol, rel_tol * max(abs(existing), abs(lam), 1.0)),
            merged_vals)
        # Equal/near-equal eigenvalues can represent a genuine eigenspace.
        # Treat a candidate as a duplicate only when its vector is also in
        # the span already retained for that eigenvalue cluster.
        duplicate = false
        if !isempty(close_indices)
            candidate = Vector{Float64}(add_vecs[:, j])
            candidate_norm = norm(candidate)
            if !(isfinite(candidate_norm) && candidate_norm > eps(Float64))
                duplicate = true
            else
                # Repeated eigenvectors need not be mutually orthogonal
                # in physical coordinates. Repeated projections against
                # those raw vectors do not project onto their span and
                # can count the same eigenspace again after a retry.
                cluster = hcat(merged_vec_cols[close_indices]...)
                for k in axes(cluster, 2)
                    column = view(cluster, :, k)
                    column ./= norm(column)
                end
                basis = qr(cluster, ColumnNorm())
                pivots = abs.(diag(basis.R))
                rank_tol = eps(Float64) * max(size(cluster)...) * maximum(pivots)
                basis_rank = count(>(rank_tol), pivots)
                # Apply implicit Q': never materialize the n-by-n Q on a
                # large model. Close but distinct modes retain their
                # component outside the existing cluster's span.
                coordinates = basis.Q' * candidate
                duplicate = norm(view(coordinates, (basis_rank + 1):length(coordinates))) <=
                            1e-7 * candidate_norm
                # Arnoldi on K^-1*B can return the same Ritz direction
                # twice with slightly different roots. Physical-coordinate
                # angles are unreliable for a poorly scaled FE pencil;
                # use a certified positive pencil metric to distinguish these
                # ghosts from a genuine repeated eigenspace. The supplied K
                # can be either the elastic matrix or its SPD shifted pencil.
                energy = dot(candidate, K * candidate)
                # An indefinite metric can assign zero energy to an independent
                # direction. Only use energy as a norm after the supplied matrix
                # has a successful Cholesky factorization; otherwise retain QR.
                if positive_definite && energy > 0 && isfinite(energy)
                    energy_basis = Tuple{Vector{Float64},Vector{Float64}}[]
                    for column in eachcol(cluster)
                        q = Vector{Float64}(column)
                        initial_energy = dot(q, K * q)
                        _buckling_deflate!(q, energy_basis)
                        Kq = K * q
                        remaining_energy = dot(q, Kq)
                        if remaining_energy > 1e-12 * abs(initial_energy)
                            push!(energy_basis, (q, Kq ./ remaining_energy))
                        end
                    end
                    if !isempty(energy_basis)
                        remainder = _buckling_deflate!(copy(candidate), energy_basis)
                        remaining_energy = dot(remainder, K * remainder)
                        if isfinite(remaining_energy) && remaining_energy >= 0
                            duplicate = remaining_energy <= 1e-10 * energy
                        end
                    end
                end
            end
        end
        if duplicate
            continue
        end
        push!(merged_vals, lam)
        push!(merged_vec_cols, Vector{Float64}(add_vecs[:, j]))
        added += 1
    end
    merged_vecs = isempty(merged_vec_cols) ? zeros(Float64, size(base_vecs, 1), 0) : hcat(merged_vec_cols...)
    return merged_vals, merged_vecs, added
end

# Largest free-DOF count for which the dense symmetric-definite eigensolver is
# used as the primary buckling strategy.
#
# Historically this was 4000: every system at or below 4000 DOFs was solved
# densely (full spectrum). That made the dense path the de-facto default for the
# entire validation corpus and let it dominate strategy selection. We are not
# interested in optimizing tiny cases, so the dense path is now only a fast exact
# oracle for *small* systems; everything larger goes straight to the iterative
# shift-invert Lanczos/Krylov path with an active Sturm completeness check.
#
# Default 200 (env-overridable via JFEM_SOL105_DENSE_MAX_DOF). 200 keeps the
# dense path for genuinely small benchmark/unit cases (where it is both faster
# and an exact reference) while routing real structures to the iterative solver.
# Set to 0 to disable the dense path entirely (force iterative for all sizes).
function _buckling_dense_max_dof()
    return max(solver_env_int("JFEM_SOL105_DENSE_MAX_DOF", 200), 0)
end

# Negative inertia of the symmetric pencil M(sigma) = K + sigma*Kg.
# This primitive returns a matrix sign count, not an interval certificate.
# It also serves modal pencils with Kg=-M; K need not be positive definite
# merely to evaluate inertia. The caller must establish the appropriate domain.
#
# For buckling with SPD K, write mu_i = eig(K^(-1/2)*(-Kg)*K^(-1/2))
# and finite lambda_i=1/mu_i. Then n(sigma)=#{i: 1-sigma*mu_i < 0}.
# At nonsingular endpoints a<b:
#   0 <= a < b: n(b)-n(a) counts the positive roots in (a,b);
#   a < b <= 0: n(a)-n(b) counts the negative roots in (a,b);
#   a < 0 < b: n(a)+n(b) counts the roots in (a,b), since n(0)=0.
# A signed interval crossing zero therefore cannot use one endpoint difference.
# Singular endpoints require an explicit boundary/roundoff policy before a
# closed or half-open interval count can be certified. This primitive does not
# provide that policy, nor does an inertia result alone certify SPD K.
#
# For modal pencils K-sigma*M with PSD M, inertia is nondecreasing for all
# sigma even if K is indefinite: subtract the lower-end inertia, including its
# massless/negative-root offset. Do not transfer that monotonicity to indefinite
# buckling Kg or to an unclassified indefinite modal mass matrix.
#
# Returns an integer, or `nothing` when factorization fails. The small-system
# path uses numerical symmetric eigenvalue signs, and the sparse path uses
# CHOLMOD LDL' pivot signs. Near-singular numerical signs require a separate
# stability check before either result supports a completeness certificate.
#
# NOTE on the CHOLMOD accessor: the inertia is `count(<(0), diag(F))` on the
# Factor itself. `diag(F.D)` does NOT work — `F.D` is a CHOLMOD `FactorComponent`
# that is not indexable (it throws CanonicalIndexError), and an earlier version
# of this code hit that, fell through to a dense `_timed_factorization(lu,Matrix(M))` fallback, and
# densified the 26k-60k+ sparse pencil into tens of GB — which is what made the
# Sturm check appear to "hang" on large models. There is no dense fallback now:
# the sparse LDLᵀ is the right algorithm and is fast (≈1.5 s/shift at 60k DOF).
function _buckling_sturm_count(K_ff, Kg_ff, sigma::Float64;
                               reuse::Union{Nothing,Base.RefValue{Any}}=nothing,
                               factor_out::Union{Nothing,Base.RefValue{Any}}=nothing)
    n = size(K_ff, 1)
    n == 0 && return 0
    try
        M = K_ff + sigma * Kg_ff
        # Enforce exact symmetry only when the sum is not already exactly
        # symmetric: for symmetric inputs 0.5*(M+M') is value-identical
        # (0.5*(x+x) == x in IEEE) and only costs two nnz-sized temporaries
        # (~170 MB per count at CRM-class sizes).
        issymmetric(M) || (M = 0.5 * (M + M'))
        if n <= 600
            # Sylvester inertia is unchanged by a nonsingular diagonal congruence.
            # Scale coordinate units before classifying the bounded dense pencil.
            Md = Matrix(M)
            scales = [v > 0 ? inv(sqrt(v)) : 1.0 for v in abs.(diag(Md))]
            for j in 1:n, i in 1:n
                Md[i,j] = (Md[i,j] * scales[i]) * scales[j]
            end
            evs = eigvals(Symmetric(Md))
            return count(<(0.0), evs)
        else
            # Sparse symmetric-indefinite inertia via CHOLMOD LDLᵀ pivot signs.
            # The sparsity pattern of K + sigma*Kg is sigma-independent, so a
            # caller-held Factor (`reuse`) skips the symbolic analysis on every
            # count after the first. The inertia is permutation-invariant
            # (Sylvester's law), so factor reuse cannot change the integer
            # result even if a fresh analysis would pick another ordering.
            #
            # `factor_out` (ShiftFactor fusion): request a FRESH factorization
            # whose Factor object is handed back to the caller for reuse as a
            # shift-invert solve operator — never routed through `reuse`, so a
            # later in-place refactorization cannot corrupt it.
            local F
            if factor_out !== nothing
                F = _timed_factorization(ldlt,M)
                factor_out[] = F
            elseif reuse !== nothing && reuse[] !== nothing
                # Julia's ldlt/ldlt! pin CHOLMOD to SIMPLICIAL mode, whose
                # numeric refactorization recomputes column patterns from the
                # ACTUAL matrix — so refactoring into a reuse factor is
                # pattern-safe by construction (verified empirically both
                # pattern directions). This try/catch covers the cases that
                # DO throw — dimension mismatch (CHOLMODException) and
                # singular pencils (ZeroPivotException) — by falling back to
                # a fresh analysis instead of silently disabling the
                # certificate for the subcase.
                F = try
                    ldlt!(reuse[], M)
                catch
                    _timed_factorization(ldlt,M)
                end
                reuse[] = F
            else
                F = _timed_factorization(ldlt,M)
                reuse !== nothing && (reuse[] = F)
            end
            return count(<(0.0), diag(F))
        end
    catch
        reuse !== nothing && (reuse[] = nothing)
        return nothing
    end
end

@solver_stage "eigensolve" "Buckling eigenvalue solution" function solve_buckling(K, Kg, ndof, model, id_map, X, spc_id, node_R, num_modes;
                        rbe3_map=Dict{Int,Vector{Tuple{Int,Float64}}}(),
                        max_elem_stiff=0.0, orig_diag=Float64[],
                        eigrl_v1::Float64=0.0, eigrl_v2::Float64=0.0,
                        eigrl_v1_specified::Bool=(eigrl_v1 != 0.0),
                        eigrl_v2_specified::Bool=(eigrl_v2 != 0.0),
                        eigrl_nd_specified::Bool=true,
                        eigb_request=nothing,
                        eigen_cache=nothing,
                        buckling_subcase=nothing,
                        static_subcase=nothing,
                        sol105_options=nothing,
                        zero_lower_window::Bool=true,
                        dense_residual_scaling::Bool=false,
                        return_diagnostics::Bool=false)

    if eigb_request !== nothing
        return _solve_eigb_buckling(K, Kg, ndof, model, id_map, X, spc_id, node_R, eigb_request;
            rbe3_map=rbe3_map, max_elem_stiff=max_elem_stiff, orig_diag=orig_diag,
            eigen_cache=eigen_cache, buckling_subcase=buckling_subcase,
            static_subcase=static_subcase, sol105_options=sol105_options,
            return_diagnostics=return_diagnostics)
    end
    if zero_lower_window && eigrl_v1_specified && iszero(eigrl_v1) &&
       !eigrl_v2_specified && eigrl_nd_specified
        return _solve_buckling_zero_lower_window(K, Kg, ndof, model, id_map, X, spc_id, node_R, num_modes;
            rbe3_map=rbe3_map, max_elem_stiff=max_elem_stiff, orig_diag=orig_diag,
            eigen_cache=eigen_cache, buckling_subcase=buckling_subcase,
            static_subcase=static_subcase, sol105_options=sol105_options,
            return_diagnostics=return_diagnostics)
    end
    opts = sol105_options === nothing ? from_env() : sol105_options
    t_buckling_total = time_ns()
    buckling_timings = Dict{String,Any}()
    log_msg("[BUCKLING] Computing free DOFs...")
    t_prepare_context = time_ns()
    eigen_ctx, eigen_cache_hit = prepare_eigen_solve_context(
        K, ndof, model, id_map, spc_id, rbe3_map; eigen_cache=eigen_cache)
    buckling_timings["prepare_context"] = (time_ns() - t_prepare_context) * 1e-9
    free_dofs = eigen_ctx.free_dofs
    fixed_dofs = eigen_ctx.fixed_dofs
    bc_diagnostics = eigen_ctx.bc_diagnostics
    n_free = length(free_dofs)
    log_msg("[BUCKLING] Free DOFs: $n_free, Fixed DOFs: $(length(fixed_dofs))")
    if eigen_cache_hit
        log_msg("[BUCKLING] Reusing eigen BC partition cache: Fixed DOFs=$(length(fixed_dofs)), Free DOFs=$n_free")
    end
    diagnostics = Dict{String,Any}(
        "bc_partition" => deepcopy(bc_diagnostics),
        "requested_modes" => num_modes,
        "requested_modes_internal" => 0,
        "free_dofs" => n_free,
        "fixed_dofs" => length(fixed_dofs),
        "eigrl_range" => Dict("v1" => eigrl_v1, "v2" => eigrl_v2),
        "eigen_cache" => Dict{String,Any}(
            "enabled" => eigen_cache !== nothing,
            "cache_hit" => eigen_cache_hit,
            "factorization_cache_hit" => false,
        ),
        "solver_backend" => "unsolved",
        "solver_attempts" => Any[],
        "eigsolve_requests" => Any[],
        "returned_modes" => 0,
    )
    if solver_env_bool("JFEM_SOL105_STORE_EIGEN_PARTITION", false)
        diagnostics["free_dof_indices"] = copy(free_dofs)
        diagnostics["fixed_dof_indices"] = sort!(collect(fixed_dofs))
    end

    t_slice = time_ns()
    K_ff  = eigen_ctx.K_ff
    Kg_ff = Kg[free_dofs, free_dofs]
    buckling_timings["slice_free_matrices"] = (time_ns() - t_slice) * 1e-9
    let em_prefix = strip(get(ENV, "JFEM_DUMP_ELEMENT_MATRICES", ""))
        if !isempty(em_prefix)
            try
                em_sparse = solver_env_bool("JFEM_DUMP_ELEMENT_MATRICES_SPARSE", false)
                dump_dense = (path, M) -> begin
                    Md = Matrix(M)
                    open(path, "w") do io
                        for r in 1:size(Md, 1)
                            for c in 1:size(Md, 2)
                                c > 1 && print(io, " ")
                                print(io, repr(Md[r, c]))
                            end
                            println(io)
                        end
                    end
                end
                # Sparse triplet dump (header "<nrows> <ncols> <nnz>" then "i j v")
                # for large assembled g-set matrices (box has ~45k DOF).
                dump_sparse = (path, M) -> begin
                    S = SparseArrays.sparse(M)
                    I, J, V = SparseArrays.findnz(S)
                    open(path, "w") do io
                        println(io, size(S, 1), " ", size(S, 2), " ", length(V))
                        for k in 1:length(V)
                            println(io, I[k], " ", J[k], " ", repr(V[k]))
                        end
                    end
                end
                dump_em = em_sparse ? dump_sparse : dump_dense
                dump_em(em_prefix * "_K.txt", K)
                dump_em(em_prefix * "_Kg.txt", Kg)
                open(em_prefix * "_dofmap.txt", "w") do io
                    for (gid, idx) in sort(collect(id_map); by = x -> x[2])
                        for comp in 1:6
                            println(io, (idx - 1) * 6 + comp, " ", gid, " ", comp)
                        end
                    end
                end
                log_msg("[BUCKLING] Dumped element matrices to $(em_prefix)_K/_Kg/_dofmap.txt (ndof=$(size(K,1)))")
            catch err
                log_msg("[BUCKLING] WARNING: JFEM_DUMP_ELEMENT_MATRICES failed: $err")
            end
        end
    end

    t_symmetry = time_ns()
    # K_ff is symmetrized once when the eigen solve context is prepared/cached.
    # Only Kg changes per buckling subcase, so keep the per-subcase symmetry work
    # focused there.
    K_asym_rel = 0.0
    if solver_env_bool("JFEM_MATRIX_ASYMMETRY_CHECK", true)
        Kg_norm_inf = max(norm(Kg_ff, Inf), 1e-30)
        Kg_asym_rel = norm(Kg_ff - Kg_ff', Inf) / Kg_norm_inf
        diagnostics["matrix_asymmetry"] = Dict(
            "status" => "computed",
            "K_inf_rel" => K_asym_rel,
            "Kg_inf_rel" => Kg_asym_rel,
        )
        asym_warn_rel = solver_env_float("JFEM_MATRIX_ASYMMETRY_WARN_REL", 1e-10)
        if K_asym_rel > asym_warn_rel || Kg_asym_rel > asym_warn_rel
            log_msg("[BUCKLING] Matrix asymmetry before symmetrization: K=$(K_asym_rel), Kg=$(Kg_asym_rel)")
        end
    else
        diagnostics["matrix_asymmetry"] = Dict("status" => "skipped")
    end

    # Symmetrize after recording diagnostics; the generalized buckling solver
    # expects the conservative symmetric Hessian pair.
    Kg_ff = 0.5 * (Kg_ff + Kg_ff')
    buckling_timings["symmetry_checks"] = (time_ns() - t_symmetry) * 1e-9
    # JFEM_DUMP_PENCIL: when set to a writable path prefix, dump the free-reduced
    # K_ff and Kg_ff (dense) so the buckling pencil can be solved offline for
    # operator research on small models. Writes <prefix>_Kff.txt / _Kgff.txt as
    # whitespace matrices. Debug hook only; no effect when unset.
    let dump_prefix = strip(get(ENV, "JFEM_DUMP_PENCIL", ""))
        if !isempty(dump_prefix)
            try
                # Per-subcase filenames: successive buckling subcases must never
                # overwrite each other's dump (the _dofs.txt file is written last
                # and marks that subcase's dump complete).
                dump_prefix = buckling_subcase === nothing ? dump_prefix :
                    dump_prefix * "_sc$(buckling_subcase)"
                sparse_dump = solver_env_bool("JFEM_DUMP_PENCIL_SPARSE", false)
                dump_dense_matrix = (path, M) -> begin
                    Kd = Matrix(M)
                    open(path, "w") do io
                        for r in 1:size(Kd, 1)
                            for c in 1:size(Kd, 2)
                                c > 1 && print(io, " ")
                                print(io, repr(Kd[r, c]))
                            end
                            println(io)
                        end
                    end
                end
                # Sparse triplet dump (I J V) for large systems: header line
                # "<nrows> <ncols> <nnz>" then one "i j v" per nonzero.
                dump_sparse_matrix = (path, M) -> begin
                    S = SparseArrays.sparse(M)
                    I, J, V = SparseArrays.findnz(S)
                    open(path, "w") do io
                        println(io, size(S, 1), " ", size(S, 2), " ", length(V))
                        for k in 1:length(V)
                            println(io, I[k], " ", J[k], " ", repr(V[k]))
                        end
                    end
                end
                dump_pencil_matrix = sparse_dump ? dump_sparse_matrix : dump_dense_matrix
                dump_pencil_matrix(dump_prefix * "_Kff.txt", K_ff)
                dump_pencil_matrix(dump_prefix * "_Kgff.txt", Kg_ff)
                open(dump_prefix * "_dofs.txt", "w") do io
                    for gd in free_dofs
                        node0 = div(gd - 1, 6)
                        comp = ((gd - 1) % 6) + 1
                        println(io, gd, " ", node0 + 1, " ", comp)
                    end
                end
                log_msg("[BUCKLING] Dumped pencil to $(dump_prefix)_Kff.txt / _Kgff.txt / _dofs.txt (n_free=$n_free)")
            catch err
                log_msg("[BUCKLING] WARNING: JFEM_DUMP_PENCIL failed: $err")
            end
        end
    end
    start_vector_ordinal = Ref(0)
    next_start_vector() = begin
        start_vector_ordinal[] += 1
        _deterministic_buckling_start_vector(n_free, start_vector_ordinal[])
    end

    # Resolve the EIGRL extraction contract before choosing an eigensolver.
    # Explicit ND requests are never inflated for post-filtering.
    num_modes > 0 || throw(ArgumentError(
        "SOL105 EIGRL ND must be a positive integer; received ND=$num_modes"))

    # Preserve blank-vs-explicit EIGRL fields.  In particular, an explicit
    # zero bound is not the same input as a blank bound.
    has_range = eigrl_v1_specified || eigrl_v2_specified
    range_lower = eigrl_v1_specified ? eigrl_v1 : -Inf
    range_upper = eigrl_v2_specified ? eigrl_v2 : Inf
    range_lower < range_upper || throw(ArgumentError(
        "SOL105 EIGRL requires V1 < V2; received V1=$range_lower, V2=$range_upper"))
    request_all_in_range = !eigrl_nd_specified && eigrl_v2_specified
    strict_requested_count = !request_all_in_range
    return_all_range = request_all_in_range
    nd_limited_range_output = has_range && strict_requested_count
    dense_max_dof = _buckling_dense_max_dof()
    # Dense eigen() necessarily computes every eigenpair. Use it only when the
    # input actually asks for the full finite spectrum: a small blank-ND range,
    # or an explicit ND at least as large as the reduced system. Partial ND
    # requests always remain on the partial eigensolver, even for tiny models.
    will_use_dense = n_free <= dense_max_dof &&
                     (request_all_in_range || num_modes >= n_free)
    if request_all_in_range && !will_use_dense
        throw(ArgumentError(
            "SOL105 EIGRL with blank ND and a specified V2 requests every root in the interval. " *
            "JFEM currently supports that all-roots form only up to $dense_max_dof free DOFs; " *
            "specify ND for a bounded partial solve instead of launching an O(n^2) Krylov request."))
    end
    if num_modes >= n_free && !will_use_dense
        throw(ArgumentError(
            "SOL105 EIGRL ND=$num_modes requests the full $n_free-DOF reduced spectrum. " *
            "JFEM limits dense full-spectrum extraction to $dense_max_dof free DOFs; " *
            "reduce ND to request a partial spectrum."))
    end

    # Effective bounds shared by targeting, filtering, and the optional
    # blank-ND completeness machinery below.
    # Buckling factors are dimensionless but can legitimately be arbitrarily
    # small. Do not impose a hidden unit/scale-dependent cutoff; callers that
    # intentionally want one may set it explicitly.
    positive_tol = max(solver_env_float("JFEM_SOL105_ZERO_ROOT_ABS_TOL", 0.0), 0.0)
    # A non-negative lower bound explicitly selects the positive compression
    # branch. Negative or open lower bounds retain signed buckling roots, as
    # required by EIGRL; merely having a positive V2 must not discard them.
    positive_range = has_range && range_lower >= 0.0
    v1_eff = has_range ?
        range_lower :
        -Inf
    range_abs_tol = max(solver_env_float("JFEM_SOL105_RANGE_ABS_TOL", 0.0), 0.0)
    range_rel_tol = max(solver_env_float("JFEM_SOL105_RANGE_REL_TOL", 0.0), 0.0)
    v2_eff = eigrl_v2_specified ?
        eigrl_v2 + max(range_abs_tol, abs(eigrl_v2) * range_rel_tol) :
        Inf
    num_modes_request = request_all_in_range ? n_free : num_modes

    # Clamp num_modes to system size
    max_modes = max(n_free, 1)
    if num_modes_request > max_modes
        log_msg("[BUCKLING] Reducing num_modes_request from $num_modes_request to $max_modes (system size limit)")
        num_modes_request = max_modes
    end
    diagnostics["requested_modes_internal"] = num_modes_request
    diagnostics["eigrl_field_presence"] = Dict(
        "v1" => eigrl_v1_specified,
        "v2" => eigrl_v2_specified,
        "nd" => eigrl_nd_specified,
    )
    diagnostics["request_all_in_range"] = request_all_in_range
    diagnostics["range_mode_factor"] = nothing
    diagnostics["range_nd_limited_output"] = nd_limited_range_output
    diagnostics["eigenpair_request_contract"] = Dict{String,Any}(
        "mode" => strict_requested_count ? "nd_limited" : "all_in_range",
        "requested_nd" => eigrl_nd_specified ? num_modes : nothing,
        "backend_request_limit" => strict_requested_count ? num_modes_request : nothing,
        "candidate_pairs_examined_limit" => strict_requested_count ? num_modes_request : nothing,
        "candidate_pairs_examined_limit_scope" => "per_backend_invocation",
        "output_pairs_limit" => strict_requested_count ? num_modes : nothing,
        "auxiliary_ritz_policy" => "record_raw_count_but_do_not_examine_or_expand_beyond_request",
    )

    log_msg("[BUCKLING] Solving eigenvalue problem ($num_modes modes, $n_free DOFs)...")

    local eigenvalues, eigenvectors
    solved = false
    t_eigen_search = time_ns()

    # ShiftFactor fusion (perf program Phase 3.3, env-flagged): one CHOLMOD
    # LDLᵀ of M(σ) = K + σ·Kg per shift serves BOTH as the shift-invert
    # solve operator AND the Sturm inertia certificate at σ. Certificate
    # factors kept here (bounded, most-recent-two) are consumed by shifted
    # searches at the same σ (the completeness pass-1 shift IS the
    # certificate bound b, so the recovery solve then costs no
    # factorization at all).
    shift_factor_fusion = solver_env_bool("JFEM_SOL105_SHIFT_FACTOR_FUSION", false)
    sturm_factor_cache = Dict{Float64,Any}()
    sturm_factor_order = Float64[]
    # Accuracy/deflation retries use the same immutable shifted pencil. Keep
    # just the most recent factor and matrices, independently of the optional
    # inertia-factor fusion, so those retries only repeat the Krylov work.
    shifted_search_cache = Ref{Any}(nothing)
    function merge_independent_eigenpairs(base_vals, base_vecs, add_vals, add_vecs)
        metric, positive_definite = _buckling_independence_metric(
            K_ff, eigen_ctx.factor_backend, shifted_search_cache[])
        return _buckling_merge_unique_eigenpairs(metric, base_vals, base_vecs,
            add_vals, add_vecs; positive_definite=positive_definite)
    end
    # Structural zero rows do not depend on the spectral shift. Compute the
    # mask once so retries do not allocate abs(K)/abs(Kg) repeatedly.
    pencil_row_activity = vec(sum(abs, K_ff; dims=2)) .+
                          vec(sum(abs, Kg_ff; dims=2))
    pencil_live_dofs = findall(!iszero, pencil_row_activity)
    function keep_sturm_factor!(sigma::Float64, F)
        F === nothing && return
        haskey(sturm_factor_cache, sigma) && return
        while length(sturm_factor_order) >= 2
            delete!(sturm_factor_cache, popfirst!(sturm_factor_order))
        end
        sturm_factor_cache[sigma] = F
        push!(sturm_factor_order, sigma)
        return
    end
    # Recover concrete factor/matrix types after the bounded heterogeneous
    # cache lookup, before entering the repeatedly applied Krylov operator.

    function attempt_shifted_buckling_search(sigma::Float64, attempt_name::String;
                                            modes_request_override::Union{Nothing,Int}=nothing,
                                            force_full_request::Bool=false,
                                            spectrum_selector::Symbol=:LM,
                                            excluded_pairs=Tuple{Vector{Float64},Vector{Float64}}[])
        push!(diagnostics["solver_attempts"], Dict("name" => attempt_name, "status" => "attempted", "sigma" => sigma))
        try
            log_msg("[BUCKLING] Range-targeted shift-invert at sigma=$sigma ...")
            cached_shift = shifted_search_cache[]
            shifted_factor_cache_hit = cached_shift !== nothing && cached_shift.sigma == sigma
            local B, B_pencil, M, live_dofs, reduced, full_shift_size, factor_backend, M_factor
            if shifted_factor_cache_hit
                B = cached_shift.B
                B_pencil = cached_shift.B_pencil
                M = cached_shift.M
                live_dofs = cached_shift.live_dofs
                reduced = cached_shift.reduced
                full_shift_size = cached_shift.full_shift_size
                factor_backend = cached_shift.factor_backend
                M_factor = cached_shift.factor
            else
                B = -Kg_ff
                B_pencil = B
                M = K_ff - sigma * B
                M = 0.5 * (M + M')

                # AUTOSPC=NO decks can leave free dofs with no stiffness in either
                # K or Kg (zero row/col in M for EVERY sigma) - UMFPACK then throws
                # SingularException(0) and the whole range augmentation dies (tail-box
                # iter_346: all shifts fail on both subcases). Detect and eliminate
                # those dofs from the shifted factorization; eigenvectors get zeros
                # there on re-embedding.
                # A cancelled diagonal at a particular shift does not make a DOF
                # structurally empty.  Eliminate only rows that are exactly empty
                # in both members of the original pencil; this is scale independent
                # and preserves legitimately coupled off-diagonal DOFs.
                live_dofs = pencil_live_dofs
                reduced = length(live_dofs) < size(M, 1)
                full_shift_size = size(M, 1)
                if reduced
                    log_msg("[BUCKLING] shift-invert: eliminating $(size(M,1) - length(live_dofs)) zero-stiffness dofs")
                    M = M[live_dofs, live_dofs]
                    B = B[live_dofs, live_dofs]
                end

                if sigma == 0.0 && !reduced
                    M_factor, factor_cache_hit = ensure_eigen_solve_factorization!(eigen_ctx)
                    factor_backend = factor_cache_hit ? "$(eigen_ctx.factor_backend)_cached" :
                                                        eigen_ctx.factor_backend
                    diagnostics["eigen_cache"]["factorization_cache_hit"] = factor_cache_hit
                    diagnostics["eigen_cache"]["factor_backend"] = eigen_ctx.factor_backend
                elseif shift_factor_fusion && !reduced && haskey(sturm_factor_cache, sigma)
                    # A certificate at exactly this σ already factored M: reuse
                    # its LDLᵀ as the solve operator — zero factorization cost.
                    factor_backend = "ldlt_cached"
                    M_factor = sturm_factor_cache[sigma]
                elseif shift_factor_fusion && !reduced
                    # LDLᵀ-first: one factorization yields the solve operator and
                    # a reusable certificate factor at σ. CHOLMOD LDLᵀ is
                    # simplicial with NO pivoting of any kind, so an
                    # accidentally-tiny pivot (a dof whose diagonal cancels near
                    # σ — the local-crippling condition) silently degrades the
                    # solve by up to ~11 digits without throwing: reject factors
                    # whose pivot spread exceeds sqrt(eps) and fall back to the
                    # proven cholesky→LU ladder (the σ-jitter retry upstream
                    # handles shifts landing exactly on eigenvalues).
                    factor_backend = "ldlt"
                    M_factor = try
                        _timed_factorization(ldlt,M)
                    catch
                        nothing
                    end
                    if M_factor !== nothing
                        dM = abs.(diag(M_factor))
                        if minimum(dM) < sqrt(eps(Float64)) * maximum(dM)
                            M_factor = nothing   # numerically untrustworthy pivots
                        end
                    end
                    if M_factor === nothing
                        factor_backend = "cholesky"
                        M_factor = try
                            _timed_factorization(cholesky,M)
                        catch
                            factor_backend = "lu"
                            _timed_factorization(lu,M)
                        end
                    else
                        keep_sturm_factor!(sigma, M_factor)
                    end
                else
                    factor_backend = "cholesky"
                    M_factor =
                        try
                            _timed_factorization(cholesky,M)
                        catch
                            factor_backend = "lu"
                            _timed_factorization(lu,M)
                        end
                end
                shifted_search_cache[] = (
                    sigma=sigma, B=B, B_pencil=B_pencil, M=M, live_dofs=live_dofs,
                    reduced=reduced, full_shift_size=full_shift_size,
                    factor_backend=factor_backend, factor=M_factor)
            end

            nd_limited_range_augmentation =
                nd_limited_range_output &&
                solver_env_bool("JFEM_SOL105_RANGE_AUGMENTATION_ND_LIMIT", true) &&
                !force_full_request
            range_aug_buffer_default = 40
            range_aug_buffer = strict_requested_count ? 0 :
                max(solver_env_int("JFEM_SOL105_RANGE_AUGMENTATION_BUFFER", range_aug_buffer_default), 0)
            local_num_modes_request = modes_request_override === nothing ?
                num_modes_request :
                min(max(modes_request_override, num_modes), max_modes)
            shifted_modes_request = strict_requested_count ? num_modes_request :
                (nd_limited_range_augmentation ?
                    min(local_num_modes_request, max(num_modes + range_aug_buffer, num_modes)) :
                    local_num_modes_request)
            shifted_modes_request = min(shifted_modes_request, n_free - 1)
            nev_request = shifted_modes_request
            kd = _buckling_krylovdim(nev_request, n_free)
            base_krylov_tol = _buckling_krylovtol()
            # Large buckling factors correspond to very small transformed
            # eigenvalues (theta = 1/lambda).  KrylovKit's transformed-space
            # convergence test can therefore be satisfied before the original
            # pencil residual is acceptable.  Keep the fast production
            # tolerance on the first pass, then tighten only the existing
            # same-target retry when residual screening found fewer than ND.
            accuracy_retry = occursin("_retry", attempt_name)
            krylov_tol = accuracy_retry ?
                min(base_krylov_tol, _buckling_krylov_retry_tol()) :
                base_krylov_tol
            krylov_maxiter = _buckling_krylovmaxiter()
            start_vec = next_start_vector()
            reduced && (start_vec = start_vec[live_dofs])
            active_excluded = reduced ?
                [(u[live_dofs], dual[live_dofs]) for (u, dual) in excluded_pairs] :
                excluded_pairs
            isempty(active_excluded) || _buckling_deflate!(start_vec, active_excluded)
            local vals_kk, vecs_kk, info
            raw_ritz_vectors_returned = 0
            block_lanczos = false
            symmetric_subset = false
            block_error = nothing
            # A single starting vector cannot span a repeated eigenspace.
            # Use a selected symmetric driver in the bounded small-pencil
            # regime. Larger jobs retain the optional BlockLanczos backend.
            partial_symmetric_max_dof = max(solver_env_int("JFEM_SOL105_PARTIAL_SYMMETRIC_MAX_DOF", 600), 0)
            small_symmetric_subset = size(M, 1) <= partial_symmetric_max_dof
            shifted_spd = occursin("cholesky", lowercase(string(factor_backend)))
            can_block = strict_requested_count && nev_request > 1 &&
                        isempty(active_excluded) &&
                        (small_symmetric_subset || (shifted_spd &&
                            solver_env_bool("JFEM_SOL105_BLOCK_LANCZOS", false)))
            if can_block
                try
                    default_block_size = small_symmetric_subset ? nev_request : min(nev_request, 2)
                    block_size = min(nev_request, max(solver_env_int(
                        "JFEM_SOL105_BLOCK_SIZE", default_block_size), 1))
                    # Interior shifts can be indefinite despite SPD elastic
                    # K. Its Cholesky frame makes the shifted operator
                    # C*(I-sigma*C)^(-1) symmetric, with C=L^-1*B*L^-T.
                    # This extra factorization is limited to small pencils.
                    block_metric = shifted_spd ? "shifted" : "elastic"
                    factor_copy = if shifted_spd
                        copy(M_factor)
                    elseif reduced
                        _timed_factorization(cholesky, Symmetric(K_ff[live_dofs,live_dofs]))
                    else
                        elastic_factor, _ = ensure_eigen_solve_factorization!(eigen_ctx)
                        eigen_ctx.factor_backend == "cholesky" || throw(ArgumentError(
                            "Symmetric buckling extraction requires an SPD elastic metric"))
                        copy(elastic_factor)
                    end
                    factor_perm = factor_copy.p
                    factor_L = LowerTriangular(sparse(factor_copy.L))
                    B_perm = B[factor_perm, factor_perm]
                    # Counter-hashed streams can span an arbitrary repeated
                    # eigenspace. Phase-shifted sinusoidal starts span at most
                    # four directions, regardless of requested block width.
                    starts = [_deterministic_sol103_start_vector(size(B, 1), j)
                              for j in 1:block_size]
                    push!(diagnostics["eigsolve_requests"], Dict{String,Any}(
                        "attempt" => attempt_name,
                        "requested_eigenpairs" => nev_request,
                        "selector" => string(spectrum_selector),
                        "sigma" => sigma,
                        "algorithm" => small_symmetric_subset ? "SymmetricSubset" : "BlockLanczos",
                        "block_size" => block_size,
                        "metric" => block_metric,
                    ))
                    block_operator = if shifted_spd
                        y -> factor_L \ (B_perm * (factor_L' \ Vector(y)))
                    else
                        y -> begin
                            u = zeros(Float64, size(B, 1))
                            u[factor_perm] = factor_L' \ Vector(y)
                            z = M_factor \ (B * u)
                            factor_L' * z[factor_perm]
                        end
                    end
                    vals_kk, vecs_y, info = if small_symmetric_subset
                        _buckling_symmetric_subset(block_operator, size(B, 1),
                            nev_request, spectrum_selector)
                    else
                        eigsolve(block_operator, Block(starts), nev_request,
                            spectrum_selector; krylovdim=kd, maxiter=krylov_maxiter,
                            tol=krylov_tol, eager=true, ishermitian=true)
                    end
                    if small_symmetric_subset
                        diagnostics["eigsolve_requests"][end]["eigenvalue_only_candidates"] =
                            info.eigenvalue_only_candidates
                        diagnostics["eigsolve_requests"][end]["eigenvectors_requested"] =
                            info.eigenvectors_requested
                    end
                    raw_ritz_vectors_returned = length(vecs_y)
                    n_backmap = min(nev_request, info.converged,
                                    raw_ritz_vectors_returned)
                    vecs_kk = [begin
                        u = zeros(Float64, size(B, 1))
                        u[factor_perm] = factor_L' \
                            Vector{Float64}(real.(vecs_y[i]))
                        u
                    end for i in 1:n_backmap]
                    symmetric_subset = small_symmetric_subset
                    block_lanczos = !small_symmetric_subset
                catch err
                    block_error = sprint(showerror, err)
                    method_name = small_symmetric_subset ? "Selected symmetric extraction" : "BlockLanczos"
                    log_msg("[BUCKLING] $method_name unavailable ($block_error); using Arnoldi")
                end
            end
            if !(block_lanczos || symmetric_subset)
                push!(diagnostics["eigsolve_requests"], Dict{String,Any}(
                    "attempt" => attempt_name,
                    "requested_eigenpairs" => nev_request,
                    "selector" => string(spectrum_selector),
                    "sigma" => sigma,
                    "algorithm" => "Arnoldi",
                ))
                vals_kk, vecs_kk, info = eigsolve(
                    _buckling_shifted_operator(M_factor, B, active_excluded),
                    start_vec, nev_request, spectrum_selector;
                    krylovdim=kd, maxiter=krylov_maxiter, tol=krylov_tol, eager=true)
                raw_ritz_vectors_returned = length(vecs_kk)
            end
            ritz_values_returned = length(vals_kk)
            ritz_vectors_returned = raw_ritz_vectors_returned
            operator_applications = hasproperty(info, :numops) ? getproperty(info, :numops) : nothing

            actual_lambdas = Float64[]
            actual_vecs = Vector{Float64}[]
            accepted_residuals = Float64[]
            residual_tol = max(solver_env_float(
                "JFEM_SOL105_EIGENPAIR_RESIDUAL_TOL", 1e-6), 0.0)
            # Only structurally empty rows were removed. Reuse one expanded
            # vector for residual products instead of copying the original K.
            residual_u_full = reduced ? zeros(Float64, full_shift_size) : nothing
            n_converged = min(info.converged, length(vals_kk), length(vecs_kk),
                              nev_request)
            for i in 1:n_converged
                theta = vals_kk[i]
                theta_r = real(theta)
                theta_i = abs(imag(theta))
                if !isfinite(theta_r) || !isfinite(theta_i) ||
                   theta_i > 1e-6 * max(abs(theta_r), 1e-20) || iszero(theta_r)
                    continue
                end
                lam = sigma + 1.0 / theta_r
                isfinite(lam) || continue
                abs(lam) > positive_tol || continue
                u = real.(vecs_kk[i])
                u_norm = norm(u)
                isfinite(u_norm) && u_norm > eps(Float64) || continue
                residual_u = if reduced
                    residual_u_full[live_dofs] = u
                    residual_u_full
                else
                    u
                end
                rel_res = _buckling_original_pencil_residual(K_ff, B_pencil, residual_u, lam)
                isfinite(rel_res) && rel_res <= residual_tol || continue
                push!(actual_lambdas, lam)
                push!(actual_vecs, u)
                push!(accepted_residuals, rel_res)
            end

            if isempty(actual_lambdas)
                diagnostics["solver_attempts"][end] = Dict(
                    "name" => attempt_name,
                    "status" => "no_valid_eigenvalues",
                    "sigma" => sigma,
                    "converged" => info.converged,
                    "factorization" => factor_backend,
                    "shifted_factor_cache_hit" => shifted_factor_cache_hit,
                    "requested_eigenpairs" => nev_request,
                    "ritz_values_returned" => ritz_values_returned,
                    "ritz_vectors_returned" => ritz_vectors_returned,
                    "operator_applications" => operator_applications,
                    "candidate_pairs_examined" => n_converged,
                    "pairs_retained" => 0,
                    "accepted_residuals" => accepted_residuals,
                )
                return nothing
            end

            perm = sortperm(abs.(actual_lambdas .- sigma))
            n_out = min(shifted_modes_request, length(perm))
            lambdas = [actual_lambdas[perm[i]] for i in 1:n_out]
            vecs = hcat([actual_vecs[perm[i]] for i in 1:n_out]...)
            if reduced
                vecs_full = zeros(Float64, full_shift_size, size(vecs, 2))
                vecs_full[live_dofs, :] = vecs
                vecs = vecs_full
            end

            diagnostics["solver_attempts"][end] = Dict(
                "name" => attempt_name,
                "status" => n_out == nev_request ? "succeeded" : "succeeded_partial",
                "sigma" => sigma,
                "returned_modes" => n_out,
                "requested_eigenpairs" => nev_request,
                "ritz_values_returned" => ritz_values_returned,
                "ritz_vectors_returned" => ritz_vectors_returned,
                "operator_applications" => operator_applications,
                "candidate_pairs_examined" => n_converged,
                "pairs_retained" => n_out,
                "requested_modes_internal" => shifted_modes_request,
                "requested_modes_override" => modes_request_override,
                "force_full_request" => force_full_request,
                "nd_limited_range_output" => nd_limited_range_augmentation,
                "range_augmentation_buffer" => range_aug_buffer,
                "krylovdim" => kd,
                "krylov_tol" => krylov_tol,
                "accuracy_retry" => accuracy_retry,
                "krylov_maxiter" => krylov_maxiter,
                "converged" => info.converged,
                "accepted_residuals" => accepted_residuals,
                "factorization" => factor_backend,
                "shifted_factor_cache_hit" => shifted_factor_cache_hit,
                "block_lanczos" => block_lanczos,
                "symmetric_subset" => symmetric_subset,
                "block_error" => block_error,
            )
            return lambdas, vecs
        catch e
            diagnostics["solver_attempts"][end] = Dict(
                "name" => attempt_name,
                "status" => "failed",
                "sigma" => sigma,
                "error" => sprint(showerror, e),
            )
            log_msg("[BUCKLING] Range-targeted shift-invert failed: $(sprint(showerror, e))")
            # A shift landing on (or numerically near) a pencil eigenvalue makes
            # K - sigma*B (numerically) singular (LinearAlgebra.SingularException).
            # Retry with progressively larger outward jitters instead of
            # abandoning the requested range. Lower-bound (:LR) targets move
            # below V1; upper-bound (:SR) targets move above V2, so the retry
            # cannot skip roots immediately inside the requested interval.
            if e isa LinearAlgebra.SingularException && !occursin("_jitter", attempt_name)
                for (tag, frac) in (("_jitter1", 3.0e-3), ("_jitter2", 2.0e-2), ("_jitter3", 5.0e-2))
                    direction = spectrum_selector == :SR ? 1.0 : -1.0
                    step = max(abs(sigma) * frac, 1.0e-9)
                    sigma_j = sigma + direction * step
                    res = attempt_shifted_buckling_search(sigma_j, attempt_name * tag;
                        modes_request_override=modes_request_override,
                        force_full_request=force_full_request,
                        spectrum_selector=spectrum_selector,
                        excluded_pairs=excluded_pairs)
                    res === nothing || return res
                end
            end
            return nothing
        end
    end

    function range_augmentation_sigmas(range_idx_current)
        raw = strip(get(ENV, "JFEM_SOL105_RANGE_AUGMENTATION_SIGMAS", ""))
        sigmas = Float64[]
        if !isempty(raw)
            for part in split(raw, ",")
                sigma = tryparse(Float64, strip(part))
                sigma === nothing && continue
                if sigma >= eigrl_v1 && sigma <= eigrl_v2
                    push!(sigmas, sigma)
                end
            end
        elseif solver_env_bool("JFEM_SOL105_RANGE_AUGMENTATION_MULTI", false)
            count_raw = strip(get(ENV, "JFEM_SOL105_RANGE_AUGMENTATION_MULTI_COUNT", "4"))
            n_mid = tryparse(Int, count_raw)
            n_mid = n_mid === nothing ? 4 : clamp(n_mid, 1, 12)
            positives = [eigenvalues[i] for i in range_idx_current if eigenvalues[i] > max(eigrl_v1, 0.0)]
            low = isempty(positives) ? max(eigrl_v1, eps(Float64)) : maximum(positives)
            low = max(low, eps(Float64))
            front_factor_raw = strip(get(ENV, "JFEM_SOL105_RANGE_AUGMENTATION_FRONT_FACTOR", "1.25"))
            front_factor = tryparse(Float64, front_factor_raw)
            front_factor = front_factor === nothing ? 1.25 : clamp(front_factor, 1.01, 10.0)
            front = min(eigrl_v2, low * front_factor)
            if front > low * (1.0 + 1e-8)
                push!(sigmas, front)
            end
            if eigrl_v2 > front * (1.0 + 1e-8)
                ratio = (eigrl_v2 / front)^(1.0 / n_mid)
                for k in 1:n_mid
                    push!(sigmas, front * ratio^k)
                end
            else
                push!(sigmas, eigrl_v2)
            end
        else
            push!(sigmas, eigrl_v2)
        end

        push!(sigmas, eigrl_v2)
        sort!(sigmas)
        unique_sigmas = Float64[]
        for sigma in sigmas
            if sigma < eigrl_v1 || sigma > eigrl_v2
                continue
            end
            if isempty(unique_sigmas) ||
               abs(sigma - unique_sigmas[end]) > max(1e-8, 1e-6 * max(abs(sigma), abs(unique_sigmas[end]), 1.0))
                push!(unique_sigmas, sigma)
            end
        end
        return unique_sigmas
    end

    # ND-limited extraction starts with one exact-count solve nearest zero
    # inside the allowed signed interval. An outward endpoint shift preserves
    # inclusion and avoids a singular pencil for a one-sided interval.
    strict_range_target_failed = false
    if strict_requested_count && !will_use_dense
        target = _buckling_eigrl_target(range_lower,range_upper,has_range)
        target_from_upper = target.from_upper
        target_from_lower = target.from_lower
        target_selector = target.selector
        target_sigma = target.sigma
        diagnostics["signed_interval_target"] = Dict(
            "policy"=>"nearest_zero_in_admissible_interval",
            "sigma"=>target_sigma,"selector"=>string(target_selector),
            "signed_eigenvalues_preserved"=>true)
        targeted = nothing
        best_partial_target = nothing
        excluded_pairs = Tuple{Vector{Float64},Vector{Float64}}[]
        boundary_retries = 0
        boundary_retry_limit = max(solver_env_int("JFEM_SOL105_BOUNDARY_RETRIES", 8), 0)
        accuracy_attempt = 1
        while accuracy_attempt <= 2
            attempt_name = boundary_retries > 0 ?
                "krylov_eigrl_target_boundary_retry_$boundary_retries" :
                (accuracy_attempt == 1 ? "krylov_eigrl_target" : "krylov_eigrl_target_retry")
            candidate = attempt_shifted_buckling_search(
                target_sigma, attempt_name;
                modes_request_override=num_modes_request,
                spectrum_selector=target_selector,
                excluded_pairs=excluded_pairs)
            added_exclusions = 0
            if candidate !== nothing
                candidate_vals, candidate_vecs = candidate
                original_count = length(candidate_vals)
                candidate_vals, candidate_vecs, _ = merge_independent_eigenpairs(
                    Float64[], zeros(Float64, n_free, 0), candidate_vals, candidate_vecs)
                duplicates = original_count - length(candidate_vals)
                diagnostics["solver_attempts"][end]["duplicate_ritz_pairs"] = duplicates
                in_range = findall(lam -> !has_range ||
                    (v1_eff <= lam <= v2_eff && (!positive_range || lam > positive_tol)),
                    candidate_vals)
                if has_range && !target_from_upper && !target_from_lower &&
                   length(in_range) < num_modes_request
                    # A highly asymmetric interval can exclude arbitrarily
                    # many near-zero roots of one sign. Repeated LM deflation
                    # then does expensive work outside the requested interval.
                    # At sigma=0, LR gives the nearest positive factors and SR
                    # the nearest negative factors. ND independent pairs from
                    # each end suffice for the nearest admissible ND overall.
                    # Use the original pencil and fresh exclusions for each;
                    # retain the same per-invocation ND and residual contract.
                    log_msg("[BUCKLING] Resolving the two signed branches of the bounded interval (up to $num_modes_request modes per branch)")
                    branch_vals = candidate_vals[in_range]
                    branch_vecs = candidate_vecs[:,in_range]
                    branch_counts = Dict{String,Any}()
                    branches_complete = true
                    for selector in (:LR,:SR)
                        branch_name = "krylov_eigrl_signed_branch_$(selector)" *
                            (accuracy_attempt == 1 ? "" : "_retry")
                        branch = attempt_shifted_buckling_search(0.0,
                            branch_name;
                            modes_request_override=num_modes_request,
                            spectrum_selector=selector)
                        if branch === nothing
                            branches_complete = false
                            branch_counts[string(selector)] = Dict("independent_pairs"=>0,"complete"=>false)
                            continue
                        end
                        bvals,bvecs,_ = merge_independent_eigenpairs(
                            Float64[],zeros(Float64,n_free,0),branch[1],branch[2])
                        complete = length(bvals) >= num_modes_request
                        branches_complete &= complete
                        admitted = findall(lam -> v1_eff <= lam <= v2_eff,bvals)
                        branch_counts[string(selector)] = Dict(
                            "independent_pairs"=>length(bvals),"admissible_pairs"=>length(admitted),
                            "complete"=>complete)
                        branch_vals,branch_vecs,_ = merge_independent_eigenpairs(
                            branch_vals,branch_vecs,bvals[admitted],bvecs[:,admitted])
                    end
                    diagnostics["signed_branch_targeting"] = Dict(
                        "sigma"=>0.0,"per_branch_requested_nd"=>num_modes_request,
                        "branches"=>branch_counts,"complete"=>branches_complete,
                        "original_pencil"=>true)
                    if branches_complete
                        order = sortperm(abs.(branch_vals))
                        keep = order[1:min(num_modes_request,length(order))]
                        targeted = (branch_vals[keep],branch_vecs[:,keep])
                        if length(keep) < num_modes_request
                            diagnostics["nd_interval_certificate"] = Dict(
                                "basis"=>"both_signed_spectral_ends",
                                "status"=>"all_interval_modes_returned",
                                "interval_count"=>length(keep),"requested_nd"=>num_modes_request)
                        end
                        break
                    end
                    # A partial branch cannot establish the requested root
                    # selection. Preserve only the original incomplete LM set
                    # and retry accuracy; do not turn its union into a pass.
                    if best_partial_target === nothing || length(in_range) > length(best_partial_target[1])
                        best_partial_target = (candidate_vals[in_range],candidate_vecs[:,in_range])
                    end
                    accuracy_attempt += 1
                    continue
                end
                # On a one-sided interval only its near boundary can mask the
                # next admissible root. Across zero, either excluded side may
                # consume an ND slot; deflate those directions, not their signs.
                if has_range && boundary_retries < boundary_retry_limit
                    for j in eachindex(candidate_vals)
                        lam = candidate_vals[j]
                        masked = target_from_upper ? lam > v2_eff :
                            target_from_lower ? lam < v1_eff :
                            (lam < v1_eff || lam > v2_eff)
                        if masked && _buckling_add_excluded_pair!(
                            excluded_pairs, K_ff, view(candidate_vecs, :, j))
                            added_exclusions += 1
                        end
                    end
                end
                candidate = (candidate_vals[in_range], candidate_vecs[:, in_range])
                if best_partial_target === nothing
                    best_partial_target = candidate
                else
                    merged_vals, merged_vecs, _ = merge_independent_eigenpairs(
                        best_partial_target[1], best_partial_target[2],
                        candidate[1], candidate[2])
                    order = sortperm(abs.(merged_vals .- target_sigma))
                    keep = order[1:min(num_modes_request, length(order))]
                    best_partial_target = (merged_vals[keep], merged_vecs[:, keep])
                end
                if length(best_partial_target[1]) >= num_modes_request
                    targeted = best_partial_target
                    break
                end
                if duplicates > 0
                    # A duplicate has consumed an ND slot. Deflate the valid
                    # directions and recover the missing roots with the same
                    # per-invocation ND limit, then merge/order the results.
                    for j in eachindex(candidate[1])
                        _buckling_add_excluded_pair!(excluded_pairs, K_ff,
                            view(candidate[2], :, j))
                    end
                    log_msg("[BUCKLING] Rejected $duplicates duplicate Ritz directions; recovering independent modes")
                end
                # A finite far bound may admit fewer than ND even when every
                # requested Ritz pair converged and passed the original-pencil
                # residual. For an SPD shifted matrix A=K+sigma*Kg, the roots
                # to its right have the symmetric-definite inertia count of
                # A+t*Kg. Certify that count before skipping an accuracy retry;
                # an indefinite factor, masked root, missing multiplicity, or
                # unstable endpoint retains the normal retry path.
                shift_state = shifted_search_cache[]
                attempt_diag = diagnostics["solver_attempts"][end]
                if accuracy_attempt == 1 && has_range && !target_from_upper && isfinite(v2_eff) &&
                   isempty(excluded_pairs) && shift_state !== nothing &&
                   shift_state.sigma <= v1_eff && shift_state.sigma < v2_eff &&
                   occursin("cholesky", lowercase(string(shift_state.factor_backend))) &&
                   get(attempt_diag, "pairs_retained", 0) == num_modes_request &&
                   length(candidate_vals) == num_modes_request
                    certificate = Dict{String,Any}(
                        "basis" => "SPD_shifted_pencil_inertia",
                        "sigma" => shift_state.sigma,
                        "upper_bound" => v2_eff,
                        "returned_count" => length(best_partial_target[1]),
                        "requested_nd" => num_modes_request)
                    diagnostics["nd_interval_certificate"] = certificate
                    if size(shift_state.M, 1) > 600
                        # Sparse LDL inertia can cost more than the accuracy
                        # retry (measured on the 58,704-DOF MR8 pencil). Keep
                        # the existing retry contract on large systems and
                        # reuse its shifted factor; never buy speed by making
                        # an unproved interval-completeness assumption.
                        certificate["status"] = "not_attempted_large_interval"
                        certificate["maximum_certificate_dofs"] = 600
                    else
                    try
                        # A count alone cannot distinguish a true repeated
                        # eigenspace from duplicated vectors. Check the small
                        # retained block without forming a squared-condition
                        # Gram matrix; uncertainty simply preserves the retry.
                        returned = length(best_partial_target[1])
                        independent = if returned <= 1
                            returned
                        else
                            columns = copy(best_partial_target[2])
                            for j in axes(columns, 2)
                                column = view(columns, :, j)
                                column ./= norm(column)
                            end
                            pivots = abs.(diag(qr(columns, ColumnNorm()).R))
                            count(>(sqrt(eps(Float64)) * maximum(pivots)), pivots)
                        end
                        certificate["independent_returned_count"] = independent
                        available = _eigb_interval_count(shift_state.M, -shift_state.B,
                            0.0, v2_eff - shift_state.sigma)
                        certificate["interval_count"] = available
                        complete = available == returned == independent
                        certificate["status"] = complete ? "all_interval_modes_returned" : "count_mismatch"
                        if complete
                            targeted = best_partial_target
                            certificate["accuracy_retry_skipped"] = true
                            log_msg("[BUCKLING] SPD shifted-pencil inertia confirms $available modes in the bounded interval (ND=$num_modes_request)")
                            break
                        end
                    catch err
                        certificate["status"] = "unresolved"
                        certificate["error"] = sprint(showerror, err)
                    end
                    end
                end
            end
            if added_exclusions > 0
                boundary_retries += 1
            else
                accuracy_attempt += 1
            end
        end
        diagnostics["boundary_targeting"] = Dict{String,Any}(
            "retries" => boundary_retries,
            "excluded_pairs" => length(excluded_pairs),
            "retry_limit" => boundary_retry_limit,
        )
        targeted === nothing && (targeted = best_partial_target)
        if targeted !== nothing
            eigenvalues, eigenvectors = targeted
            solved = true
            used_subset = any(get(a, "symmetric_subset", false)
                for a in diagnostics["solver_attempts"])
            diagnostics["solver_backend"] = used_subset ?
                "symmetric_subset_eigrl_target" : "krylov_eigrl_target"
        elseif has_range
            # Do not silently replace a failed [V1,V2] search with roots near
            # zero or the legacy hard-coded sigma=1 fallback. Those spectra can
            # be numerically valid yet completely outside the requested band.
            strict_range_target_failed = true
        end
    end

    # Strategy 1: Dense symmetric-definite eigensolver for SMALL systems only.
    # K is positive definite after SPC elimination, so solve the Cholesky-reduced
    # symmetric problem C*y = θ*y with C = L⁻¹*B*L⁻ᵀ, θ = 1/λ, B = -Kg.
    # Gated by _buckling_dense_max_dof() (default 200, was 4000) for blank-ND
    # requests. Explicit full-spectrum requests also use this path because a
    # partial eigensolver cannot return all n roots.
    if !solved && will_use_dense
        push!(diagnostics["solver_attempts"], Dict("name" => "dense_symmetric_definite", "status" => "attempted"))
        try
            log_msg("[BUCKLING] Using dense symmetric-definite eigensolver ($n_free DOFs)...")
            Kd = Matrix(K_ff)
            Bgd = Matrix(-Kg_ff)
            K_factor = _timed_factorization(cholesky,Symmetric(Kd))
            L = Matrix(K_factor.L)
            C = L \ (Bgd / L')
            C = 0.5 * (C + C')
            theta_vals, theta_vecs = eigen(Symmetric(C))
            # theta = 1/lambda. A fixed lower cutoff on |theta| silently
            # discards perfectly finite, very large buckling factors (for
            # example lambda >= 1e12 with the former 1e-12 threshold). Exclude
            # only exact transformed zeros/infinite roots here; the signed
            # EIGRL bounds below decide which finite factors are requested.
            valid = findall(x -> isfinite(x) && !iszero(x), theta_vals)
            if !isempty(valid)
                thetas = theta_vals[valid]
                lambdas = 1.0 ./ thetas
                vecs = K_factor.U \ theta_vecs[:, valid]
                residual_tol = max(solver_env_float(
                    "JFEM_SOL105_EIGENPAIR_RESIDUAL_TOL", 1e-6), 0.0)
                residuals = [_buckling_original_pencil_residual(
                    Kd, Bgd, view(vecs, :, i), lambdas[i]) for i in eachindex(lambdas)]
                # A factor far above the lowest one is known only to about
                # n*eps*|lambda|/|lambda_min| (theta = 1/lambda carries the
                # absolute round-off of the whole spectrum), so a fixed residual
                # test rejects valid far roots. The scaled test is opt-in.
                lambda_floor = minimum(abs, lambdas)
                accepted = findall(i -> isfinite(residuals[i]) && residuals[i] <=
                    (dense_residual_scaling ?
                        max(residual_tol, 64 * n_free * eps(Float64) * abs(lambdas[i]) / lambda_floor) :
                        residual_tol), eachindex(residuals))
                perm = accepted[sortperm(abs.(lambdas[accepted]))]
                # Dense solves already computed the whole spectrum. For ranged
                # SOL105 extraction, keep it until the positive/range filter
                # below; indefinite prestress can put many load-reversal roots
                # ahead of the requested positive branch in |lambda| ordering.
                n_out = has_range ? length(perm) : min(num_modes_request, length(perm))
                eigenvalues = real.(lambdas[perm[1:n_out]])
                eigenvectors = real.(vecs[:, perm[1:n_out]])
                solved = n_out > 0
                diagnostics["solver_backend"] = "dense_symmetric_definite"
                diagnostics["solver_attempts"][end] = Dict(
                    "name" => "dense_symmetric_definite",
                    "status" => solved ? "succeeded" : "no_valid_eigenpairs",
                    "returned_modes" => n_out,
                    "candidate_pairs_examined" => length(lambdas),
                    "pairs_retained" => n_out,
                    "accepted_residuals" => residuals[perm[1:n_out]],
                    "residual_rejections" => length(lambdas) - length(accepted))
                log_msg("[BUCKLING] Dense symmetric-definite eigensolver accepted $n_out modes")
            else
                diagnostics["solver_attempts"][end] = Dict("name" => "dense_symmetric_definite", "status" => "no_valid_eigenvalues")
                log_msg("[BUCKLING] Dense symmetric-definite eigensolver: no valid eigenvalues found")
            end
        catch e
            diagnostics["solver_attempts"][end] = Dict("name" => "dense_symmetric_definite", "status" => "failed", "error" => sprint(showerror, e))
            log_msg("[BUCKLING] Dense symmetric-definite eigensolver failed: $e")
        end

        if !solved
            push!(diagnostics["solver_attempts"], Dict("name" => "dense_generalized", "status" => "attempted"))
            try
                log_msg("[BUCKLING] Fallback dense generalized eigensolver ($n_free DOFs)...")
                Kd = Matrix(K_ff)
                Bgd = Matrix(-Kg_ff)
                all_vals, all_vecs = eigen(Kd, Bgd)
                valid = findall(x -> isfinite(x) && isreal(x) && abs(real(x)) > positive_tol, all_vals)
                if !isempty(valid)
                    lambdas = real.(all_vals[valid])
                    vecs = real.(all_vecs[:, valid])
                    residual_tol = max(solver_env_float(
                        "JFEM_SOL105_EIGENPAIR_RESIDUAL_TOL", 1e-6), 0.0)
                    residuals = [_buckling_original_pencil_residual(
                        Kd, Bgd, view(vecs, :, i), lambdas[i]) for i in eachindex(lambdas)]
                    accepted = findall(r -> isfinite(r) && r <= residual_tol, residuals)
                    perm = accepted[sortperm(abs.(lambdas[accepted]))]
                    n_out = has_range ? length(perm) : min(num_modes_request, length(perm))
                    eigenvalues = lambdas[perm[1:n_out]]
                    eigenvectors = vecs[:, perm[1:n_out]]
                    solved = n_out > 0
                    diagnostics["solver_backend"] = "dense_generalized"
                    diagnostics["solver_attempts"][end] = Dict(
                        "name" => "dense_generalized",
                        "status" => solved ? "succeeded" : "no_valid_eigenpairs",
                        "returned_modes" => n_out,
                        "candidate_pairs_examined" => length(lambdas),
                        "pairs_retained" => n_out,
                        "accepted_residuals" => residuals[perm[1:n_out]],
                        "residual_rejections" => length(lambdas) - length(accepted))
                    log_msg("[BUCKLING] Fallback dense generalized eigensolver accepted $n_out modes")
                else
                    diagnostics["solver_attempts"][end] = Dict("name" => "dense_generalized", "status" => "no_valid_eigenvalues")
                    log_msg("[BUCKLING] Fallback dense generalized eigensolver: no valid eigenvalues found")
                end
            catch e
                diagnostics["solver_attempts"][end] = Dict("name" => "dense_generalized", "status" => "failed", "error" => sprint(showerror, e))
                log_msg("[BUCKLING] Fallback dense generalized eigensolver failed: $e")
            end
        end
    end

    if !solved && will_use_dense
        # Both dense backends were attempted for a genuinely full-spectrum
        # request. The iterative fallback can return only n_free-1 pairs and
        # cannot establish that this full request was satisfied.
        full_request_residual_tol = max(solver_env_float(
            "JFEM_SOL105_EIGENPAIR_RESIDUAL_TOL", 1e-6), 0.0)
        throw(ErrorException(
            "SOL105 full-spectrum extraction failed: neither dense backend produced " *
            "an accepted finite eigenpair for $n_free free DOFs " *
            "(buckling subcase=$(buckling_subcase), " *
            "residual tolerance=$full_request_residual_tol). " *
            "Refusing an incomplete n_free-1 iterative fallback. " *
            "Check the pencil and its numerical conditioning, or specify a partial ND request."))
    end

    # Strategy 2: KrylovKit inverse iteration (pure Julia, no Fortran deps)
    # Generalized problem: K*x = λ*B*x where B = -Kg
    # Zero-shift inverse iteration: K⁻¹*B*x = θ*x where θ = 1/λ
    # Largest |θ| from KrylovKit → smallest |λ| (lowest buckling load)
    if !solved && !strict_range_target_failed
        push!(diagnostics["solver_attempts"], Dict("name" => "krylov_inverse_iteration", "status" => "attempted"))
        try
            log_msg("[BUCKLING] Using KrylovKit inverse iteration ($n_free DOFs)...")
            B = -Kg_ff

            # Factorize K (Cholesky when SPD, LU fallback otherwise).
            K_factor, factor_cache_hit = ensure_eigen_solve_factorization!(eigen_ctx)
            diagnostics["eigen_cache"]["factorization_cache_hit"] = factor_cache_hit
            diagnostics["eigen_cache"]["factor_backend"] = eigen_ctx.factor_backend
            if factor_cache_hit
                log_msg("[BUCKLING] Reusing eigen K factorization cache ($(eigen_ctx.factor_backend))")
            else
                log_msg("[BUCKLING] K factorization succeeded ($(eigen_ctx.factor_backend))")
            end

            # Preserve the resolved extraction request. For explicit ND this is
            # exactly ND; the only full-spectrum value is the separately guarded
            # small-system blank-ND all-roots form.
            nev_full = min(num_modes_request, n_free - 1)
            krylov_tol = _buckling_krylovtol()
            krylov_maxiter = _buckling_krylovmaxiter()

            # Adaptive nev (perf program Phase 3.2, env-flagged): range decks
            # inflate the request to ~8x ND although the output is capped at
            # ND — most of that Krylov space is provably discarded work. The
            # escalation ladder starts near ND + buffer and stops as soon as
            # the CONVERGED spectrum either holds >= ND positive in-range
            # roots or contains a positive root strictly ABOVE the range:
            # zero-shift inverse iteration enumerates by |lambda|, so a
            # converged positive root beyond V2 proves every positive root
            # below it was recovered. A rung that converges fewer than its
            # request escalates unconditionally (unconverged trailing Ritz
            # values invert to huge fake "bracketing" roots). Guards: only
            # ND-limited output (RETURN_ALL_IN_RANGE inspects the full
            # range), and only while the Sturm safety net — the
            # certificate-first gate or the completeness augmentation — is
            # env-armed to catch the converged-subset caveat; otherwise the
            # ladder collapses to the full request. One start vector serves
            # every rung, so ordinal consumption matches the flag-OFF run
            # exactly and an escalated final rung IS today's solve.
            # NOTE bounded_signed_magnitude_output is constant false since
            # the 2026-07-27 signed-magnitude strip and is defined AFTER
            # this block; the ladder's positive-only count is sound only
            # while that remains true — hoist it into the guard if the
            # signed-magnitude selector is ever reintroduced.
            # Promoted to default ON 2026-08-06: two consecutive clean
            # 42-deck fabric runs (retained spectra within 4e-14 of the
            # full-request baseline, parity row-identical, zero margin-rule
            # violations), suite values exactly equal, 20-repeat stability
            # exact-zero. Opt out with JFEM_SOL105_ADAPTIVE_NEV=false.
            adaptive_nev = has_range && nd_limited_range_output && !will_use_dense &&
                           solver_env_bool("JFEM_SOL105_ADAPTIVE_NEV", true) &&
                           (solver_env_bool("JFEM_SOL105_CERT_FIRST_AUGMENTATION", true) ||
                            solver_env_bool("JFEM_SOL105_RANGE_COMPLETENESS_AUGMENT", true))
            nev_ladder = if adaptive_nev
                nev_buf = max(solver_env_int("JFEM_SOL105_ADAPTIVE_NEV_BUFFER",
                                             max(num_modes, 8)), 1)
                sort(unique([min(num_modes + nev_buf, nev_full),
                             min(4 * num_modes + 5, nev_full),
                             nev_full]))
            else
                [nev_full]
            end

            # K⁻¹*B operator: find largest magnitude eigenvalues θ = 1/λ
            # tol tightened from 1e-10 → 1e-13 (2026-04-21): tail-box model has mode-1/2
            # pairs separated by <0.1%; loose convergence lets order wobble between
            # solver runs and between formulation changes, masking as a "bug".
            # Symmetric Lanczos via Cholesky congruence (perf program Phase
            # 3.4, env-flagged, default OFF): with K = Pᵀ L Lᵀ P SPD, the
            # operator S = L⁻¹ (P B Pᵀ) L⁻ᵀ is SYMMETRIC with the same
            # eigenvalues θ as K⁻¹B, so KrylovKit can run real Lanczos
            # (ishermitian=true) instead of general Arnoldi: three-term
            # recurrence, real tridiagonal Ritz problem, no complex-pair
            # filtering. Eigenvectors map back as u = Pᵀ L⁻ᵀ y. The L
            # extraction works on a COPY of the K factor — sparse(F.L) can
            # convert a supernodal factor in place, which would change the
            # rounding of every later F \ b for the shared cached factor.
            symm_ctx = nothing
            if solver_env_bool("JFEM_SOL105_SYMM_LANCZOS", false) &&
               eigen_ctx.factor_backend == "cholesky"
                symm_ctx = try
                    Fc = copy(K_factor)
                    pperm = Fc.p
                    LT = LowerTriangular(sparse(Fc.L))
                    (LT, pperm, B[pperm, pperm])
                catch err
                    log_msg("[BUCKLING] symmetric-Lanczos congruence unavailable ($(sprint(showerror, err))); using Arnoldi")
                    nothing
                end
            end

            local vals_kk, vecs_kk, info
            nev_request = nev_ladder[end]
            kd = _buckling_krylovdim(nev_request, n_free)
            adaptive_attempts = Any[]
            ladder_start_vec = next_start_vector()
            for (rung_i, nev_try) in enumerate(nev_ladder)
                nev_request = nev_try
                kd = _buckling_krylovdim(nev_request, n_free)
                push!(diagnostics["eigsolve_requests"], Dict{String,Any}(
                    "attempt" => "krylov_inverse_iteration",
                    "requested_eigenpairs" => nev_request,
                    "selector" => "LM",
                    "sigma" => 0.0,
                ))
                if symm_ctx !== nothing
                    LTs, pperm, Bp = symm_ctx
                    vals_kk, vecs_kk, info = eigsolve(
                        y -> LTs \ (Bp * (LTs' \ y)), ladder_start_vec, nev_request, :LM;
                        krylovdim=kd, maxiter=krylov_maxiter, tol=krylov_tol,
                        eager=true, ishermitian=true)
                else
                    vals_kk, vecs_kk, info = eigsolve(
                        x -> K_factor \ (B * x), ladder_start_vec, nev_request, :LM;
                        krylovdim=kd, maxiter=krylov_maxiter, tol=krylov_tol, eager=true)
                end
                if rung_i == length(nev_ladder)
                    adaptive_nev && push!(adaptive_attempts, Dict{String,Any}(
                        "nev" => nev_try, "kd" => kd,
                        "converged" => info.converged, "pos_in_range" => -1,
                        "brackets_above_v2" => false, "decision" => "final"))
                    break
                end
                pos_in_range = 0
                brackets = false
                if info.converged >= nev_try
                    n_ladder_examined = min(info.converged, length(vals_kk),
                                            length(vecs_kk), nev_try)
                    for theta in vals_kk[1:n_ladder_examined]
                        theta_r = real(theta)
                        (!isfinite(theta_r) || !isfinite(abs(imag(theta))) ||
                         abs(imag(theta)) > 1e-6 * max(abs(theta_r), 1e-20) ||
                         iszero(theta_r)) && continue
                        lam = 1.0 / theta_r
                        # mirror the θ→λ conversion floor exactly, so the
                        # ladder never counts a root the output would drop
                        (isfinite(lam) && lam > positive_tol) || continue
                        # hysteresis: clear V2 by 1e-6 rel to count as
                        # bracketing (decision-boundary robustness)
                        lam > v2_eff + max(1e-6 * abs(v2_eff), 1e-12) && (brackets = true)
                        v1_eff <= lam <= v2_eff && (pos_in_range += 1)
                    end
                end
                sufficient = pos_in_range >= num_modes || brackets
                push!(adaptive_attempts, Dict{String,Any}(
                    "nev" => nev_try, "kd" => kd, "converged" => info.converged,
                    "pos_in_range" => pos_in_range, "brackets_above_v2" => brackets,
                    "decision" => sufficient ? "sufficient" : "escalated"))
                if sufficient
                    log_msg("[BUCKLING] adaptive nev: rung $rung_i (nev=$nev_try, converged=$(info.converged)) sufficient ($pos_in_range in-range, brackets=$brackets)")
                    break
                end
                log_msg("[BUCKLING] adaptive nev: rung $rung_i (nev=$nev_try, converged=$(info.converged)) insufficient ($pos_in_range in-range) — escalating")
            end
            isempty(adaptive_attempts) ||
                (diagnostics["adaptive_nev"] = adaptive_attempts)

            ritz_values_returned = length(vals_kk)
            ritz_vectors_returned = length(vecs_kk)

            # Congruence back-map: eigsolve returned y-space vectors;
            # u = Pᵀ L⁻ᵀ y restores pencil eigenvectors (θ values unchanged).
            if symm_ctx !== nothing
                LTs, pperm, _ = symm_ctx
                n_backmap = min(nev_request, info.converged,
                                ritz_vectors_returned)
                vecs_y = vecs_kk
                vecs_kk = [begin
                    u = zeros(Float64, n_free)
                    u[pperm] = LTs' \ real.(vecs_y[i])
                    u
                end for i in 1:n_backmap]
                diagnostics["symm_lanczos"] = true
            end

            log_msg("[BUCKLING] KrylovKit returned $(length(vals_kk)) eigenvalues (converged=$(info.converged))")

            # Convert θ → λ = 1/θ
            actual_lambdas = Float64[]
            actual_vecs = Vector{Float64}[]
            accepted_residuals = Float64[]
            residual_tol = max(solver_env_float(
                "JFEM_SOL105_EIGENPAIR_RESIDUAL_TOL", 1e-6), 0.0)
            n_converged = min(info.converged, length(vals_kk), length(vecs_kk),
                              nev_request)
            for i in 1:n_converged
                theta = vals_kk[i]
                theta_r = real(theta)
                theta_i = abs(imag(theta))
                # Skip complex and near-zero eigenvalues
                if !isfinite(theta_r) || !isfinite(theta_i) ||
                   theta_i > 1e-6 * max(abs(theta_r), 1e-20) || iszero(theta_r)
                    continue
                end
                lam = 1.0 / theta_r
                isfinite(lam) || continue
                abs(lam) > positive_tol || continue
                u = real.(vecs_kk[i])
                u_norm = norm(u)
                isfinite(u_norm) && u_norm > eps(Float64) || continue
                rel_res = _buckling_original_pencil_residual(K_ff, B, u, lam)
                isfinite(rel_res) && rel_res <= residual_tol || continue
                push!(actual_lambdas, lam)
                push!(actual_vecs, u)
                push!(accepted_residuals, rel_res)
            end
            if !isempty(actual_lambdas)
                perm = sortperm(abs.(actual_lambdas))
                n_out = min(num_modes_request, length(perm))
                eigenvalues = [actual_lambdas[perm[i]] for i in 1:n_out]
                eigenvectors = hcat([actual_vecs[perm[i]] for i in 1:n_out]...)
                solved = true
                diagnostics["solver_backend"] = "krylov_inverse_iteration"
                diagnostics["solver_attempts"][end] = Dict(
                    "name" => "krylov_inverse_iteration",
                    "status" => n_out == nev_request ? "succeeded" : "succeeded_partial",
                    "returned_modes" => n_out,
                    "requested_eigenpairs" => nev_request,
                    "ritz_values_returned" => ritz_values_returned,
                    "ritz_vectors_returned" => ritz_vectors_returned,
                    "operator_applications" => hasproperty(info, :numops) ? getproperty(info, :numops) : nothing,
                    "candidate_pairs_examined" => n_converged,
                    "pairs_retained" => n_out,
                    "converged" => info.converged,
                    "accepted_residuals" => accepted_residuals,
                    "krylovdim" => kd,
                    "krylov_tol" => krylov_tol,
                    "krylov_maxiter" => krylov_maxiter,
                )
                log_msg("[BUCKLING] KrylovKit converged ($n_out modes)")
                if solver_env_bool("JFEM_BUCKLING_LOG_RAW_EIGENVALUES", false)
                    for lam in eigenvalues
                        log_msg("[BUCKLING]   θ=$(1.0/lam) → λ=$lam")
                    end
                end
                # Diagnostic: residual + Sturm count (env-gated, single case use).
                # JFEM_DEBUG_STURM_SIGMAS=0.1,0.5,1.0,1.2 → print Sturm counts
                # Residuals are always logged when the flag is set.
                if solver_env_bool("JFEM_DEBUG_BUCKLING", false)
                    # Residual per mode: ||K u - λ (-Kg) u|| / ||K u||
                    B_op = -Kg_ff
                    for m in 1:n_out
                        u_m = eigenvectors[:, m]
                        Ku  = K_ff * u_m
                        Bu  = B_op * u_m
                        lam = eigenvalues[m]
                        nrm_Ku = norm(Ku)
                        rel_res = norm(Ku - lam * Bu) / max(nrm_Ku, 1e-30)
                        log_msg("[BUCKLING][DBG] mode $m: λ=$lam, ||r||/||Ku||=$(rel_res)")
                    end
                    sigmas_env = get(ENV, "JFEM_DEBUG_STURM_SIGMAS", "")
                    if !isempty(strip(sigmas_env))
                        for s_str in split(sigmas_env, ",")
                            sigma = tryparse(Float64, strip(s_str))
                            isnothing(sigma) && continue
                            M = K_ff + sigma * Kg_ff
                            M = 0.5 * (M + M')
                            try
                                F = _timed_factorization(lu,M)
                                n_neg = count(d -> d < 0.0, diag(F.U))
                                log_msg("[BUCKLING][DBG] Sturm count at σ=$sigma: $n_neg negative diag(U) ⇒ ≈$n_neg eigenvalues below σ")
                            catch e
                                log_msg("[BUCKLING][DBG] Sturm count at σ=$sigma: LU failed ($(sprint(showerror, e)))")
                            end
                        end
                    end
                end
            else
                diagnostics["solver_attempts"][end] = Dict(
                    "name" => "krylov_inverse_iteration",
                    "status" => isempty(actual_lambdas) ?
                        "no_valid_eigenvalues" : "insufficient_converged_eigenpairs",
                    "requested_eigenpairs" => nev_request,
                    "ritz_values_returned" => ritz_values_returned,
                    "ritz_vectors_returned" => ritz_vectors_returned,
                    "operator_applications" => hasproperty(info, :numops) ? getproperty(info, :numops) : nothing,
                    "candidate_pairs_examined" => n_converged,
                    "pairs_retained" => length(actual_lambdas),
                    "converged" => info.converged,
                    "accepted" => length(actual_lambdas),
                    "accepted_residuals" => accepted_residuals)
                log_msg("[BUCKLING] KrylovKit: no valid real eigenvalues found")
            end
        catch e
            diagnostics["solver_attempts"][end] = Dict("name" => "krylov_inverse_iteration", "status" => "failed", "error" => sprint(showerror, e))
            log_msg("[BUCKLING] KrylovKit inverse iteration failed: $(sprint(showerror, e))")
        end
    end

    # Strategy 3: KrylovKit with shift near first mode (refine if Strategy 2 failed)
    if !solved && !strict_range_target_failed
        push!(diagnostics["solver_attempts"], Dict("name" => "krylov_shifted", "status" => "attempted"))
        try
            log_msg("[BUCKLING] Fallback: KrylovKit with small shift...")
            B = -Kg_ff
            sigma = 1.0  # small positive shift

            M = K_ff - sigma * B
            M = 0.5 * (M + M')
            local M_factor
            try
                M_factor = _timed_factorization(cholesky,M)
            catch
                M_factor = _timed_factorization(lu,M)
            end

            nev_request = min(num_modes_request, n_free - 1)
            kd = _buckling_krylovdim(nev_request, n_free)
            krylov_tol = _buckling_krylovtol()
            krylov_maxiter = _buckling_krylovmaxiter()
            push!(diagnostics["eigsolve_requests"], Dict{String,Any}(
                "attempt" => "krylov_shifted",
                "requested_eigenpairs" => nev_request,
                "selector" => "LM",
                "sigma" => sigma,
            ))
            vals_kk, vecs_kk, info = eigsolve(
                x -> M_factor \ (B * x), next_start_vector(), nev_request, :LM;
                krylovdim=kd, maxiter=krylov_maxiter, tol=krylov_tol, eager=true)

            actual_lambdas = Float64[]
            actual_vecs = Vector{Float64}[]
            accepted_residuals = Float64[]
            residual_tol = max(solver_env_float(
                "JFEM_SOL105_EIGENPAIR_RESIDUAL_TOL", 1e-6), 0.0)
            n_converged = min(info.converged, length(vals_kk), length(vecs_kk),
                              nev_request)
            for i in 1:n_converged
                theta = vals_kk[i]
                theta_r = real(theta)
                theta_i = abs(imag(theta))
                if !isfinite(theta_r) || !isfinite(theta_i) ||
                   theta_i > 1e-6 * max(abs(theta_r), 1e-20) || iszero(theta_r)
                    continue
                end
                lam = sigma + 1.0 / theta_r
                isfinite(lam) || continue
                abs(lam) > positive_tol || continue
                u = real.(vecs_kk[i])
                u_norm = norm(u)
                isfinite(u_norm) && u_norm > eps(Float64) || continue
                rel_res = _buckling_original_pencil_residual(K_ff, B, u, lam)
                isfinite(rel_res) && rel_res <= residual_tol || continue
                push!(actual_lambdas, lam)
                push!(actual_vecs, u)
                push!(accepted_residuals, rel_res)
            end
            if !isempty(actual_lambdas)
                perm = sortperm(abs.(actual_lambdas))
                n_out = min(num_modes_request, length(perm))
                eigenvalues = [actual_lambdas[perm[i]] for i in 1:n_out]
                eigenvectors = hcat([actual_vecs[perm[i]] for i in 1:n_out]...)
                solved = true
                diagnostics["solver_backend"] = "krylov_shifted"
                diagnostics["solver_attempts"][end] = Dict(
                    "name" => "krylov_shifted",
                    "status" => n_out == nev_request ? "succeeded" : "succeeded_partial",
                    "returned_modes" => n_out,
                    "requested_eigenpairs" => nev_request,
                    "ritz_values_returned" => length(vals_kk),
                    "ritz_vectors_returned" => length(vecs_kk),
                    "operator_applications" => hasproperty(info, :numops) ? getproperty(info, :numops) : nothing,
                    "candidate_pairs_examined" => n_converged,
                    "pairs_retained" => n_out,
                    "converged" => info.converged,
                    "accepted_residuals" => accepted_residuals,
                    "krylovdim" => kd,
                    "krylov_tol" => krylov_tol,
                    "krylov_maxiter" => krylov_maxiter,
                )
                log_msg("[BUCKLING] Fallback KrylovKit converged ($n_out modes)")
            else
                diagnostics["solver_attempts"][end] = Dict(
                    "name" => "krylov_shifted",
                    "status" => isempty(actual_lambdas) ?
                        "no_valid_eigenvalues" : "insufficient_converged_eigenpairs",
                    "requested_eigenpairs" => nev_request,
                    "ritz_values_returned" => length(vals_kk),
                    "ritz_vectors_returned" => length(vecs_kk),
                    "operator_applications" => hasproperty(info, :numops) ? getproperty(info, :numops) : nothing,
                    "candidate_pairs_examined" => n_converged,
                    "pairs_retained" => length(actual_lambdas),
                    "converged" => info.converged,
                    "accepted" => length(actual_lambdas),
                    "accepted_residuals" => accepted_residuals)
            end
        catch e
            diagnostics["solver_attempts"][end] = Dict("name" => "krylov_shifted", "status" => "failed", "error" => sprint(showerror, e))
            log_msg("[BUCKLING] Fallback KrylovKit failed: $(sprint(showerror, e))")
        end
    end

    if !solved
        log_msg("[BUCKLING] ERROR: All eigenvalue solvers failed")
        diagnostics["solver_backend"] = "failed"
        diagnostics["output_request_status"] = "shortage"
        diagnostics["output_pairs_shortage"] = num_modes_request
        buckling_timings["eigensolver_search"] = (time_ns() - t_eigen_search) * 1e-9
        buckling_timings["total"] = (time_ns() - t_buckling_total) * 1e-9
        diagnostics["timings"] = buckling_timings
        return return_diagnostics ? (Float64[], zeros(ndof, 0), diagnostics) : (Float64[], zeros(ndof, 0))
    end
    buckling_timings["eigensolver_search"] = (time_ns() - t_eigen_search) * 1e-9
    t_postprocess = time_ns()

    # Post-process eigenvalues for Reference-style SOL105 reporting.
    #
    # If EIGRL has no V1/V2 bounds, Reference reports signed real buckling
    # roots in extraction order, which is effectively increasing |lambda| for
    # the extraction used here. Keeping only positive roots in that case hides
    # tensile-direction roots printed by Reference and can move the first reported
    # eigenvalue by orders of magnitude on probe decks.
    #
    # Explicit EIGRL bounds are inclusive and signed. A non-negative V1 selects
    # the usual positive compression branch; a negative or blank V1 retains
    # load-reversal roots in the requested interval.
    n_found = length(eigenvalues)
    log_msg("[BUCKLING] Found $n_found eigenvalues (raw, pre-filter)")

    # (positive_tol is defined once, up with the range bounds.)
    raw_eigen_csv_path = strip(get(ENV, "JFEM_BUCKLING_RAW_EIGEN_CSV", ""))
    if !isempty(raw_eigen_csv_path)
        _write_buckling_raw_eigen_csv(eigenvalues, raw_eigen_csv_path;
            buckling_subcase=buckling_subcase,
            static_subcase=static_subcase,
            backend=get(diagnostics, "solver_backend", ""),
            phase="pre_positive_filter",
            requested_modes=num_modes,
            requested_modes_internal=num_modes_request,
            eigrl_v1=eigrl_v1,
            eigrl_v2=eigrl_v2,
            positive_tol=positive_tol)
        diagnostics["raw_eigen_csv"] = raw_eigen_csv_path
    end
    # Legacy sign-folding output conventions remain disabled. They replaced
    # negative factors with |lambda| and used whole-model fingerprints. This is
    # distinct from selecting the requested roots nearest zero while retaining
    # their actual signs. Blank-ND all-range extraction retains algebraic order.
    # The bounded variant was armed by `_sol105_signedmag_auto_high_pm45_selector`, a
    # whole-model deck fingerprint (aspect 5.0-6.6 AND h/Lmax 0.0130-0.0145 AND pm45 0.40-0.48
    # AND pm90 0.20-0.25 AND ply_count == 9 exactly AND >= 250 matching quads).
    # The selector and its 14 threshold accessors are removed in the follow-up pass.
    signed_unbounded_output = false
    signedmag_auto_info = Dict{String,Any}(
        "selector" => "removed_2026_07_27",
        "enabled" => false,
        "active" => false,
    )
    bounded_signed_magnitude_manual = false
    bounded_signed_magnitude_output = false
    if bounded_signed_magnitude_output && Bool(get(signedmag_auto_info, "active", false)) &&
       !bounded_signed_magnitude_manual
        log_msg("[BUCKLING] Bounded signed-magnitude output auto-enabled by PCOMP geometry selector: " *
                "$(get(signedmag_auto_info, "matching_pcomp_quads", 0))/" *
                "$(get(signedmag_auto_info, "total_pcomp_quads", 0)) matching PCOMP quads " *
                "(high+/-45=$(get(signedmag_auto_info, "matching_high_pm45_pcomp_quads", 0)), " *
                "balanced=$(get(signedmag_auto_info, "matching_balanced_pcomp_quads", 0)), " *
                "balanced_global=$(get(signedmag_auto_info, "balanced_global_active", false)))")
    elseif has_range && Bool(get(signedmag_auto_info, "enabled", false)) &&
           solver_env_bool("JFEM_SOL105_BOUNDED_SIGNED_MAGNITUDE_AUTO_DEBUG", false)
        log_msg("[BUCKLING] Bounded signed-magnitude selector inactive: " *
                "high+/-45=$(get(signedmag_auto_info, "matching_high_pm45_pcomp_quads", 0)), " *
                "balanced=$(get(signedmag_auto_info, "matching_balanced_pcomp_quads", 0)), " *
                "balanced_global=$(get(signedmag_auto_info, "balanced_global_active", false)), " *
                "aggregate=$(get(signedmag_auto_info, "aggregate_descriptors", Dict{String,Any}()))")
    end
    diagnostics["bounded_signed_magnitude_selector"] = merge(
        Dict{String,Any}(
            "manual" => bounded_signed_magnitude_manual,
            "output" => bounded_signed_magnitude_output,
        ),
        signedmag_auto_info,
    )
    # Sign folding is disabled unconditionally. The old auto-selectors used
    # whole-model fingerprints; the current interval selection depends only
    # on the requested bounds, count and the original generalized pencil.
    signed_magnitude_output = false
    valid_idx = if has_range && positive_range
        findall(x -> isfinite(x) && x > positive_tol, eigenvalues)
    else
        findall(x -> isfinite(x) && abs(x) > positive_tol, eigenvalues)
    end
    if length(valid_idx) < n_found
        dropped = n_found - length(valid_idx)
        if signed_magnitude_output
            log_msg("[BUCKLING] Dropped $dropped near-zero/non-finite eigenvalues")
        else
            log_msg("[BUCKLING] Dropped $dropped non-positive eigenvalues (bounded compression range)")
        end
    end

    # Apply EIGRL V1/V2 range filter if specified (v1_eff/v2_eff are the
    # hoisted effective bounds shared with the adaptive-nev ladder).
    if has_range
        range_idx = filter(i ->
            eigenvalues[i] >= v1_eff && eigenvalues[i] <= v2_eff, valid_idx)
        diagnostics["range_rejected_candidates"] = length(valid_idx) - length(range_idx)
        range_kind = positive_range ? "positive" : "signed"
        if eigrl_v2_specified && v2_eff > eigrl_v2
            log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2] with upper tolerance -> $v2_eff: $(length(range_idx)) of $(length(valid_idx)) $range_kind eigenvalues in range")
        else
            log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2]: $(length(range_idx)) of $(length(valid_idx)) $range_kind eigenvalues in range")
        end
        valid_idx = range_idx
        diagnostics["bounded_signed_magnitude_output"] = bounded_signed_magnitude_output

        # Sturm counts, shared by the certificate-first augmentation gate
        # below and the completeness augmentation: each count is a full
        # sparse LDL' of K + sigma*Kg — the dominant eigen-phase cost at
        # production sizes — and the symbolic analysis is additionally
        # shared across sigmas via sturm_reuse (the pattern is
        # sigma-independent). Cached, so whichever consumer runs first pays;
        # every later consumer at the same sigma is free. The reuse factor
        # is seeded from (and written back to) the per-deck eigen cache, so
        # the SECOND buckling subcase of a deck skips the symbolic analysis
        # entirely — inertia counts are permutation-invariant (Sylvester),
        # so cross-subcase reuse cannot change any integer result. Under
        # ShiftFactor fusion, counts instead keep their fresh Factor for
        # reuse as shift-invert operators, and a fused shifted solve can
        # prime a count for free (sturm_prime_count).
        sturm_reuse = Base.RefValue{Any}(eigen_ctx.sturm_factor)
        sturm_cache = Dict{Float64,Union{Int,Nothing}}()
        sturm_at(sig::Float64) = get!(sturm_cache, sig) do
            if shift_factor_fusion && haskey(sturm_factor_cache, sig)
                # a fused shifted solve already factored M(σ) (bit-identical
                # construction, audited): its pivot signs ARE the count
                Int(count(<(0.0), diag(sturm_factor_cache[sig])))
            elseif shift_factor_fusion
                fo = Base.RefValue{Any}(nothing)
                c = _buckling_sturm_count(K_ff, Kg_ff, sig; factor_out=fo)
                # keep only operator-grade factors: an accidentally-tiny
                # unpivoted LDLᵀ pivot is fine for the (pre-existing) count
                # semantics but would silently degrade a reused SOLVE
                if fo[] !== nothing
                    dF = abs.(diag(fo[]))
                    minimum(dF) >= sqrt(eps(Float64)) * maximum(dF) &&
                        keep_sturm_factor!(sig, fo[])
                end
                c
            else
                c = _buckling_sturm_count(K_ff, Kg_ff, sig; reuse=sturm_reuse)
                eigen_ctx.sturm_factor = sturm_reuse[]
                c
            end
        end

        # Sturm gap over the reported positive range, evaluated against the
        # CURRENT eigenvalues/valid_idx state at call time (pre- or
        # post-augmentation). Returns nothing when no certificate can be
        # formed (no positive roots, inertia unavailable).
        function current_range_sturm_gap()
            # Positive-branch monotonicity is certified only for SPD elastic K.
            eigen_ctx.factor_backend == "cholesky" || return nothing
            a_bound = max(eigrl_v1, positive_tol)
            pos_vals = sort!([eigenvalues[i] for i in valid_idx if eigenvalues[i] > positive_tol])
            isempty(pos_vals) && return nothing
            # ---------------------------------------------------------------
            # Completeness is only meaningful UP TO THE HIGHEST ROOT WE REPORT.
            #
            # The iterative extraction requests ~8x ND modes but the output is capped at
            # ND (see the EIGRL-ND cap below). Bounding this check by the highest
            # RECOVERED root therefore demands completeness over (v1, lambda_32] while
            # only (v1, lambda_4] is ever emitted: any root the Krylov solve did not
            # converge to between lambda_ND and lambda_max leaves a PERMANENT positive
            # gap, so the loop re-shifts to its budget on every narrow-EIGRL deck and
            # cannot ever close. Measured cost of that: 2917 s of a 2928 s solve
            # (99.6 %), for eigenvalues identical to the loop-disabled run.
            #
            # Bounding by the ND-th root instead gives the standard, SATISFIABLE
            # certificate -- "no eigenvalue was missed below the last root reported" --
            # which is exactly the guarantee that matters and terminates.
            cap_to_reported = solver_env_bool("JFEM_SOL105_COMPLETENESS_TO_REPORTED", true)
            n_report = cap_to_reported ? min(max(num_modes, 1), length(pos_vals)) : length(pos_vals)
            b_bound = pos_vals[n_report] * (1.0 + 1e-6)
            b_bound > a_bound || return nothing
            sc_b = sturm_at(b_bound)
            # Lower-bound short-circuit: with no positive V1 the lower
            # bound sits at +tol, and a PD-certified K_ff (its Cholesky
            # succeeded) has inertia 0 there by construction — skip a
            # full LDL' factorization for a count that cannot be nonzero.
            sc_a = if a_bound <= positive_tol && eigrl_v1 <= 0.0 &&
                      eigen_ctx.factor_backend == "cholesky"
                0
            else
                sturm_at(a_bound)
            end
            (sc_a === nothing || sc_b === nothing) && return nothing
            sc_b >= sc_a || return nothing
            expected = sc_b - sc_a
            found = count(i -> begin
                    v = eigenvalues[i]
                    v > positive_tol && v >= a_bound - eps(Float64) && v <= b_bound + eps(Float64)
                end, valid_idx)
            return Dict{String,Any}(
                "interval" => [a_bound, b_bound],
                "sturm_eigs_in_interval" => expected,
                "recovered_in_interval" => found,
                "gap" => expected - found,
                "sturm_lower" => sc_a,
                "sturm_upper" => sc_b,
            )
        end

        # Zero-shift inverse iteration naturally favors the smallest-|lambda| roots.
        # When a buckling range upper bound is present, augment the in-range spectrum
        # with a targeted shift-invert search near V2 so upper-branch modes are not
        # missed behind lower-|lambda| or negative clusters.
        if !will_use_dense && !strict_requested_count
            # --- Gate: should we run the augmentation at all? ---
            # Safe auto-skip: Strategy 2 has already produced eigenvalues BOTH
            # above V2 and below V1, AND returned enough in-range modes. That
            # proves the zero-shift search spanned the range (no "upper-branch
            # modes hiding behind low-|λ| clusters" can exist). Augmentation
            # would only rediscover duplicates. This branch is intentionally
            # strict so that the validation validation suite (where Strategy 2 only
            # reaches near zero) never takes it — parity preserved by default.
            #
            # Env opt-out: users may set JFEM_SOL105_SKIP_RANGE_AUGMENTATION=true
            # to force-skip even when the auto gate wouldn't — trades
            # in-range spectrum completeness for ~30-50% faster eigensolves.
            env_skip_aug = solver_env_bool("JFEM_SOL105_SKIP_RANGE_AUGMENTATION", false)
            explicit_aug_sigmas = !isempty(strip(get(ENV, "JFEM_SOL105_RANGE_AUGMENTATION_SIGMAS", "")))
            # Default ON (2026-04-29): the zero-shift inverse iteration only finds
            # smallest-|λ| roots, which for bending-dominant prestress (e.g. 3-point
            # bending) are spurious low/negative modes near 0, NOT the physical
            # buckling modes higher up in the [V1,V2] range. Without this shift-
            # invert near V2 the solver returns the wrong spectrum and reports
            # "no positive modes". The auto-skip gate below still prevents
            # redundant work when zero-shift already brackets the range.
            range_aug_requested =
                solver_env_bool("JFEM_SOL105_RANGE_AUGMENTATION", true) ||
                solver_env_bool("JFEM_SOL105_RANGE_AUGMENTATION_MULTI", false) ||
                explicit_aug_sigmas
            spans_above_V2 = any(v -> real(v) > eigrl_v2, eigenvalues)
            spans_below_V1 = any(v -> real(v) < eigrl_v1, eigenvalues)
            sufficient_in_range = length(range_idx) >= num_modes_request
            auto_skip_aug = spans_above_V2 && spans_below_V1 && sufficient_in_range

            # Certificate-first gate (perf program Phase 3.1). Promoted to
            # default ON 2026-08-06 after the full protocol: two consecutive
            # clean 42-deck fabric runs flag-ON (eigen_score exactly 0 vs
            # flag-OFF, parity 83/83 within 1%, zero margin-rule violations)
            # plus the public suite field-diff (values exactly equal,
            # verdicts identical). Opt out with
            # JFEM_SOL105_CERT_FIRST_AUGMENTATION=false: before paying
            # the V2-targeted shifted eigsolve, ask the Sturm certificate
            # whether the zero-shift pass already recovered every root up to
            # the ND-th reported one. When >= ND positive in-range roots
            # exist AND the inertia count over (a, lambda_ND*(1+1e-6)]
            # equals the recovered count, the ND-capped output is provably
            # invariant to skipping the augmentation: it could only add
            # duplicates below the cap (excluded by gap==0) or roots above
            # it (removed by the cap). Guards: ND-limited output only
            # (RETURN_ALL_IN_RANGE inspects the full range) and
            # positive-branch output only (the certificate counts positive
            # roots, so signed-magnitude decks keep today's behavior). The
            # recovered_from_empty rescue class fails the >=ND guard and is
            # untouched. The counts stay cached (sturm_cache above), so the
            # completeness section below re-certifies for free.
            cert_first = solver_env_bool("JFEM_SOL105_CERT_FIRST_AUGMENTATION", true)
            cert_skip_aug = false
            cert_gap_info = nothing
            cert_wall = 0.0
            if cert_first && range_aug_requested && !env_skip_aug && !auto_skip_aug &&
               nd_limited_range_output && !bounded_signed_magnitude_output
                t_cert = time_ns()
                n_pos_in_range = count(i -> eigenvalues[i] > positive_tol, valid_idx)
                if n_pos_in_range >= num_modes
                    cert_gap_info = current_range_sturm_gap()
                    cert_skip_aug = cert_gap_info !== nothing &&
                                    Int(get(cert_gap_info, "gap", 1)) <= 0
                end
                cert_wall = (time_ns() - t_cert) * 1e-9
            end
            do_augmentation = range_aug_requested &&
                              !(env_skip_aug || auto_skip_aug || cert_skip_aug)

            if !do_augmentation
                reason = !range_aug_requested ? "not_requested" :
                         (env_skip_aug ? "env_override" :
                          (auto_skip_aug ? "auto_brackets" : "certificate_complete"))
                log_msg("[BUCKLING] Skipping range-targeted shift-invert ($reason, $(length(range_idx)) in-range modes already)")
                diagnostics["range_augmentation"] = Dict{String,Any}(
                    "status" => "skipped",
                    "reason" => reason,
                    "requested" => range_aug_requested,
                    "in_range_modes_from_strategy2" => length(range_idx),
                )
                cert_gap_info !== nothing &&
                    (diagnostics["range_augmentation"]["certificate"] = cert_gap_info)
                buckling_timings["range_augmentation"] = cert_wall
            else
                t_aug_start = time_ns()
                aug_added = 0
                aug_result = "no_shifted_modes"
                aug_shift_count = 0
                aug_details = Any[]
                sigmas = range_augmentation_sigmas(valid_idx)
                for (isigma, sigma) in enumerate(sigmas)
                    shifted_modes = attempt_shifted_buckling_search(
                        sigma,
                        isigma == length(sigmas) && sigma == eigrl_v2 ?
                            "krylov_range_shifted" :
                            "krylov_range_shifted_mid",
                    )
                    shifted_modes === nothing && continue
                    aug_shift_count += 1
                    shifted_eigenvalues, shifted_eigenvectors = shifted_modes
                    # Match the main filter: positive-only by default, or signed
                    # magnitudes when explicitly requested for bounded ranges.
                    shifted_valid_idx = bounded_signed_magnitude_output ?
                        findall(x -> abs(x) > positive_tol, shifted_eigenvalues) :
                        findall(x -> x > positive_tol, shifted_eigenvalues)
                    shifted_range_idx = bounded_signed_magnitude_output ?
                        filter(i -> abs(shifted_eigenvalues[i]) >= max(eigrl_v1, positive_tol) && abs(shifted_eigenvalues[i]) <= v2_eff, shifted_valid_idx) :
                        filter(i -> shifted_eigenvalues[i] >= max(eigrl_v1, positive_tol) && shifted_eigenvalues[i] <= v2_eff, shifted_valid_idx)
                    if !isempty(shifted_range_idx)
                        shifted_vals = shifted_eigenvalues[shifted_range_idx]
                        shifted_vecs = shifted_eigenvectors[:, shifted_range_idx]
                        base_in_range = length(valid_idx)
                        if isempty(valid_idx)
                            eigenvalues = shifted_vals
                            eigenvectors = shifted_vecs
                            valid_idx = collect(eachindex(eigenvalues))
                            diagnostics["solver_backend"] = "krylov_range_shifted"
                            added = length(valid_idx)
                            aug_added += added
                            aug_result = "recovered_from_empty"
                            log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2]: recovered $(length(valid_idx)) in-range eigenvalues with targeted shift sigma=$sigma")
                        else
                            eigenvalues, eigenvectors, added = merge_independent_eigenpairs(
                                eigenvalues, eigenvectors, shifted_vals, shifted_vecs)
                            valid_idx = bounded_signed_magnitude_output ?
                                findall(x -> abs(x) > positive_tol && abs(x) >= max(eigrl_v1, positive_tol) && abs(x) <= v2_eff, eigenvalues) :
                                findall(x -> x > positive_tol && x >= max(eigrl_v1, positive_tol) && x <= v2_eff, eigenvalues)
                            aug_added += added
                            if added > 0
                                diagnostics["solver_backend"] = "$(diagnostics["solver_backend"])+range_shifted"
                                aug_result = "augmented"
                                log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2]: augmented in-range spectrum from $base_in_range to $(length(valid_idx)) modes with targeted shift sigma=$sigma")
                            elseif aug_result == "no_shifted_modes"
                                aug_result = "no_new_modes"
                                log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2]: targeted shift sigma=$sigma added no new in-range eigenvalues")
                            end
                        end
                        push!(aug_details, Dict(
                            "sigma" => sigma,
                            "shifted_in_range_modes" => length(shifted_range_idx),
                            "added_modes" => added,
                            "in_range_modes_after" => length(valid_idx),
                        ))
                    elseif isempty(valid_idx)
                        aug_result = "no_in_range_modes_found"
                        log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2]: targeted shift sigma=$sigma found no in-range eigenvalues, using all $(length(valid_idx))")
                    else
                        push!(aug_details, Dict(
                            "sigma" => sigma,
                            "shifted_in_range_modes" => 0,
                            "added_modes" => 0,
                            "in_range_modes_after" => length(valid_idx),
                        ))
                    end
                end
                if aug_shift_count == 0 && isempty(range_idx)
                    aug_result = "no_shifted_modes_empty_range"
                    log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2]: no eigenvalues in range, using all $(length(valid_idx))")
                end
                diagnostics["range_augmentation"] = Dict{String,Any}(
                    "status" => "ran",
                    "result" => aug_result,
                    "added_modes" => aug_added,
                    "sigmas" => sigmas,
                    "shift_count" => aug_shift_count,
                    "shifts" => aug_details,
                    "wall_seconds" => (time_ns() - t_aug_start) * 1e-9,
                )
                # When the certificate-first gate ran but could not certify
                # (gap > 0 or < ND recovered), record what it saw — the flag-ON
                # rescue path is the one place augmentation still pays.
                cert_gap_info !== nothing &&
                    (diagnostics["range_augmentation"]["pre_certificate"] = cert_gap_info)
                buckling_timings["range_augmentation"] =
                    diagnostics["range_augmentation"]["wall_seconds"]
            end
        end

        # (The Sturm cache and current_range_sturm_gap are defined above the
        # range augmentation so the certificate-first gate shares them; the
        # informational diagnostic further down is in a sibling scope and
        # carries its own local reuse Ref.)

        # If the iterative extraction is still missing roots below the highest
        # root it recovered, use the Sturm count as an honest completeness
        # certificate and increase the local shifted-solve budget. This is a
        # numerical recovery step only: it does not use case names, groups,
        # stresses, or reference answers, and it runs before any reporting cap.
        if !will_use_dense && !strict_requested_count &&
           solver_env_bool("JFEM_SOL105_RANGE_COMPLETENESS_AUGMENT", true) &&
           !isempty(valid_idx)

            function range_completeness_sigmas(a_bound::Float64, b_bound::Float64, n_sigmas::Int)
                sigmas = Float64[b_bound]
                if n_sigmas > 1
                    for k in 1:(n_sigmas - 1)
                        sigma = a_bound + (b_bound - a_bound) * (k / n_sigmas)
                        push!(sigmas, sigma)
                    end
                end
                unique_sigmas = Float64[]
                for sigma in sigmas
                    if sigma < eigrl_v1 || sigma > v2_eff
                        continue
                    end
                    if isempty(unique_sigmas) ||
                       all(s -> abs(s - sigma) > max(1e-8, 1e-6 * max(abs(s), abs(sigma), 1.0)),
                           unique_sigmas)
                        push!(unique_sigmas, sigma)
                    end
                end
                return unique_sigmas
            end

            t_complete_start = time_ns()
            max_passes = max(solver_env_int("JFEM_SOL105_RANGE_COMPLETENESS_MAX_PASSES", 2), 0)
            max_shifts = max(solver_env_int("JFEM_SOL105_RANGE_COMPLETENESS_MAX_SHIFTS", 4), 1)
            completion_buffer = max(solver_env_int("JFEM_SOL105_RANGE_COMPLETENESS_BUFFER", 8), 0)
            completion_details = Any[]
            completion_status = "not_needed"
            completion_added = 0
            for pass in 1:max_passes
                gap_info = current_range_sturm_gap()
                if gap_info === nothing
                    completion_status = "sturm_unavailable"
                    break
                end
                gap = Int(get(gap_info, "gap", 0))
                if gap <= 0
                    completion_status = pass == 1 ? "already_complete" : "completed"
                    push!(completion_details, merge(gap_info, Dict{String,Any}(
                        "pass" => pass,
                        "status" => completion_status,
                    )))
                    break
                end
                interval = gap_info["interval"]
                a_bound = Float64(interval[1])
                b_bound = Float64(interval[2])
                expected = Int(get(gap_info, "sturm_eigs_in_interval", length(valid_idx)))
                request_override = min(max_modes, max(num_modes_request, expected + completion_buffer))
                sigmas = range_completeness_sigmas(
                    a_bound, b_bound, pass == 1 ? 1 : max_shifts)
                pass_added = 0
                for sigma in sigmas
                    shifted_modes = attempt_shifted_buckling_search(
                        sigma,
                        "krylov_range_completeness";
                        modes_request_override=request_override,
                        force_full_request=true,
                    )
                    shifted_modes === nothing && continue
                    shifted_eigenvalues, shifted_eigenvectors = shifted_modes
                        shifted_valid_idx = bounded_signed_magnitude_output ?
                            findall(x -> abs(x) > positive_tol, shifted_eigenvalues) :
                            findall(x -> x > positive_tol, shifted_eigenvalues)
                        shifted_range_idx = bounded_signed_magnitude_output ?
                            filter(i ->
                                abs(shifted_eigenvalues[i]) >= max(eigrl_v1, positive_tol) &&
                                abs(shifted_eigenvalues[i]) <= v2_eff,
                                shifted_valid_idx) :
                            filter(i ->
                                shifted_eigenvalues[i] >= max(eigrl_v1, positive_tol) &&
                                shifted_eigenvalues[i] <= v2_eff,
                                shifted_valid_idx)
                    isempty(shifted_range_idx) && continue
                    shifted_vals = shifted_eigenvalues[shifted_range_idx]
                    shifted_vecs = shifted_eigenvectors[:, shifted_range_idx]
                    if isempty(valid_idx)
                        eigenvalues = shifted_vals
                        eigenvectors = shifted_vecs
                        valid_idx = collect(eachindex(eigenvalues))
                        added = length(valid_idx)
                    else
                        eigenvalues, eigenvectors, added = merge_independent_eigenpairs(
                            eigenvalues, eigenvectors, shifted_vals, shifted_vecs)
                        valid_idx = bounded_signed_magnitude_output ?
                            findall(x ->
                                abs(x) > positive_tol &&
                                abs(x) >= max(eigrl_v1, positive_tol) &&
                                abs(x) <= v2_eff,
                                eigenvalues) :
                            findall(x ->
                                x > positive_tol &&
                                x >= max(eigrl_v1, positive_tol) &&
                                x <= v2_eff,
                                eigenvalues)
                    end
                    pass_added += added
                    completion_added += added
                    if added > 0
                        diagnostics["solver_backend"] =
                            "$(diagnostics["solver_backend"])+range_complete"
                        log_msg("[BUCKLING] EIGRL range [$eigrl_v1, $eigrl_v2]: Sturm recovery added $added mode(s) at sigma=$sigma ($(length(valid_idx)) in range)")
                    end
                end
                post_gap = current_range_sturm_gap()
                push!(completion_details, Dict{String,Any}(
                    "pass" => pass,
                    "pre" => gap_info,
                    "post" => post_gap,
                    "requested_modes_internal" => request_override,
                    "sigmas" => sigmas,
                    "added_modes" => pass_added,
                ))
                if post_gap !== nothing && Int(get(post_gap, "gap", 0)) <= 0
                    completion_status = "completed"
                    break
                elseif pass_added == 0
                    completion_status = "stalled"
                else
                    completion_status = "partial"
                end
            end
            diagnostics["range_completeness_augmentation"] = Dict{String,Any}(
                "status" => completion_status,
                "added_modes" => completion_added,
                "max_passes" => max_passes,
                "max_shifts" => max_shifts,
                "details" => completion_details,
                "wall_seconds" => (time_ns() - t_complete_start) * 1e-9,
            )
        end
    end

    # --- Sturm inertia diagnostic (iterative paths only) -------------------
    #
    # Reports a positive-branch count only when elastic K is SPD. At stable,
    # nonsingular nonnegative endpoints it is n(b)-n(a); negative branches
    # require the reversed difference, and crossing zero requires both counts.
    # This optional diagnostic is not a numerical endpoint certificate and does
    # not replace original-pencil residual and independent-mode checks. Current
    # extraction retains valid roots; there is no localization/cluster deletion
    # that can justify ignoring an unexplained count discrepancy.
    completeness_enabled = solver_env_bool("JFEM_SOL105_STURM_COMPLETENESS", false)
    # The Sturm count needs an indefinite inertia factorization of M(sigma) at two
    # shifts. For n <= 600 that is a dense eigvals; above that it is a sparse
    # CHOLMOD LDLᵀ, which is fast (≈1.5 s/shift at 60k DOF) now that the inertia is
    # read correctly via diag(F) — see _buckling_sturm_count. The DOF gate is now
    # only a safety valve for pathologically large models; above the ceiling we
    # record "skipped_too_large" rather than block the solve. Override with
    # JFEM_SOL105_STURM_MAX_DOF (default 200000; 0 = never skip on size).
    sturm_max_dof = max(solver_env_int("JFEM_SOL105_STURM_MAX_DOF", 200_000), 0)
    sturm_too_large = sturm_max_dof > 0 && n_free > sturm_max_dof
    if completeness_enabled && !will_use_dense && sturm_too_large && !isempty(valid_idx)
        diagnostics["sturm_completeness"] = Dict{String,Any}(
            "status" => "skipped_too_large",
            "n_free" => n_free,
            "sturm_max_dof" => sturm_max_dof,
        )
        log_msg("[BUCKLING][STURM] completeness check skipped: $n_free DOF exceeds JFEM_SOL105_STURM_MAX_DOF=$sturm_max_dof (sparse inertia factorization too costly). Set JFEM_SOL105_STURM_MAX_DOF=0 to force it.")
    end
    if completeness_enabled && !will_use_dense && !sturm_too_large && !isempty(valid_idx) &&
       eigen_ctx.factor_backend != "cholesky"
        diagnostics["sturm_completeness"] = Dict{String,Any}(
            "status" => "not_certified",
            "reason" => "elastic_pencil_not_positive_definite",
        )
    end
    if completeness_enabled && !will_use_dense && !sturm_too_large && !isempty(valid_idx) &&
       eigen_ctx.factor_backend == "cholesky"
        t_sturm = time_ns()
        pos_tol_c = positive_tol
        # Interval to certify: "did the iterative solve skip any eigenvalue BELOW
        # the highest one it returned?" That is the genuine completeness question.
        # We certify (a_bound, max-found], NOT (V1, V2]: a SOL105 EIGRL commonly
        # carries a loose upper sentinel V2 (e.g. 1e8) while ND asks for only the
        # lowest few modes, so the full (V1,V2] window legitimately contains
        # hundreds of modes the solve was never asked to extract — counting those
        # as "missing" is a false alarm. The lower bound is V1 (clamped to +tol)
        # for a bounded range, else +tol.
        a_bound = has_range ? max(eigrl_v1, pos_tol_c) : pos_tol_c
        pos_vals = filter(x -> x > pos_tol_c, eigenvalues[valid_idx])
        b_bound = isempty(pos_vals) ? a_bound : maximum(pos_vals) * (1.0 + 1e-6)
        found_in_band = count(i -> begin
                v = eigenvalues[i]
                v > pos_tol_c && v >= a_bound - eps(Float64) && v <= b_bound + eps(Float64)
            end, valid_idx)
        if b_bound > a_bound
            # Local symbolic-reuse Ref (this block is outside the completeness
            # branch's scope): the second count reuses the first's analysis.
            sturm_info_reuse = Base.RefValue{Any}(nothing)
            sc_b = _buckling_sturm_count(K_ff, Kg_ff, b_bound; reuse=sturm_info_reuse)
            sc_a = _buckling_sturm_count(K_ff, Kg_ff, a_bound; reuse=sturm_info_reuse)
            if sc_a !== nothing && sc_b !== nothing && sc_b >= sc_a
                expected = sc_b - sc_a
                gap = expected - found_in_band
                # Keep the count informational until endpoint stability and
                # the rank of the recovered eigenspace are also certified.
                diagnostics["sturm_completeness"] = Dict{String,Any}(
                    "status" => "informational",
                    "interval" => [a_bound, b_bound],
                    "sturm_eigs_in_interval" => expected,
                    "recovered_in_interval" => found_in_band,
                    "sturm_minus_recovered" => gap,
                    "sturm_lower" => sc_a,
                    "sturm_upper" => sc_b,
                    "wall_seconds" => (time_ns() - t_sturm) * 1e-9,
                )
                log_msg("[BUCKLING][STURM] inertia: $expected pencil eigenvalue(s) in ($a_bound, $b_bound], $found_in_band recovered before output filters.")
            else
                diagnostics["sturm_completeness"] = Dict{String,Any}(
                    "status" => "unavailable",
                    "reason" => "inertia_count_failed_or_nonmonotone",
                )
                log_msg("[BUCKLING][STURM] inertia count unavailable; proceeding.")
            end
        end
        buckling_timings["sturm_completeness"] = (time_ns() - t_sturm) * 1e-9
    end

    # ND requests retain the admissible factors nearest zero with signs intact.
    # Their extraction order is by magnitude even when bounds straddle zero;
    # sorting a larger candidate set algebraically before the ND cap would
    # silently replace critical roots by distant load-reversal roots.
    sort_by_magnitude = strict_requested_count || !has_range
    sorted_idx = sort_by_magnitude ?
        valid_idx[sortperm(abs.(eigenvalues[valid_idx]))] :
        valid_idx[sortperm(eigenvalues[valid_idx])]


    # Honor explicit EIGRL ND exactly. Blank ND with V2 present has the distinct
    # Reference meaning "all roots in range" and therefore returns the complete
    # in-range set rather than applying an invented mode cap.
    if has_range
        if return_all_range
            n_out = length(sorted_idx)
            diagnostics["range_output"] = Dict{String,Any}(
                "mode" => "all_in_range",
                "available_in_range_modes" => length(sorted_idx),
            )
        else
            n_out = min(num_modes, length(sorted_idx))
            diagnostics["range_output"] = Dict{String,Any}(
                "mode" => "eigrl_nd",
                "available_in_range_modes" => length(sorted_idx),
                "requested_modes" => num_modes,
            )
        end
    else
        n_out = min(num_modes, length(sorted_idx))
    end
    if strict_requested_count
        diagnostics["output_request_status"] = n_out < num_modes_request ? "shortage" : "satisfied"
        diagnostics["output_pairs_shortage"] = max(num_modes_request - n_out, 0)
    end
    if n_out == 0
        log_msg("[BUCKLING] WARNING: No valid eigenvalues found")
        diagnostics["solver_backend"] = "no_valid_modes"
        buckling_timings["postprocess_filter_expand"] = (time_ns() - t_postprocess) * 1e-9
        buckling_timings["total"] = (time_ns() - t_buckling_total) * 1e-9
        diagnostics["timings"] = buckling_timings
        return return_diagnostics ? (Float64[], zeros(ndof, 0), diagnostics) : (Float64[], zeros(ndof, 0))
    end

    # 2026-07-27 (strip Stage 1): the spectral-gap CLUSTER FILTER is GONE. It skipped low
    # modes ahead of a detected eigenvalue gap so that a denser higher cluster would be
    # reported instead — another rule choosing which eigenvalue is mode 1, with no counterpart
    # in Reference, which returns the roots its Lanczos finds in the EIGRL range. Removed with it:
    # the 11 CLUSTER_FILTER_* thresholds and the n_skip re-cap branch.
    output_sorted_idx = sorted_idx[1:n_out]

    final_eigenvalues = bounded_signed_magnitude_output ?
        abs.(eigenvalues[output_sorted_idx]) :
        eigenvalues[output_sorted_idx]
    final_eigenvectors = eigenvectors[:, output_sorted_idx]

    # Expand to full DOF set
    t_expand_modes = time_ns()
    mode_shapes = zeros(ndof, n_out)
    for m in 1:n_out
        mode_shapes[free_dofs, m] = final_eigenvectors[:, m]
    end

    # Recover RBE3 dependent DOFs
    for (dep_dof, pairs) in rbe3_map
        for m in 1:n_out
            u_avg = 0.0
            for (ind_dof, coeff) in pairs
                u_avg += coeff * mode_shapes[ind_dof, m]
            end
            mode_shapes[dep_dof, m] = u_avg
        end
    end

    # Transform mode shapes to global coordinates via node_R
    mode_shapes_global = zeros(ndof, n_out)
    sorted_nodes = sort(collect(keys(id_map)))
    for nid in sorted_nodes
        idx = id_map[nid]; base = (idx-1)*6
        R = node_R[idx]
        for m in 1:n_out
            u1 = mode_shapes[base + 1, m]
            u2 = mode_shapes[base + 2, m]
            u3 = mode_shapes[base + 3, m]
            r1 = mode_shapes[base + 4, m]
            r2 = mode_shapes[base + 5, m]
            r3 = mode_shapes[base + 6, m]
            mode_shapes_global[base + 1, m] = R[1, 1] * u1 + R[1, 2] * u2 + R[1, 3] * u3
            mode_shapes_global[base + 2, m] = R[2, 1] * u1 + R[2, 2] * u2 + R[2, 3] * u3
            mode_shapes_global[base + 3, m] = R[3, 1] * u1 + R[3, 2] * u2 + R[3, 3] * u3
            mode_shapes_global[base + 4, m] = R[1, 1] * r1 + R[1, 2] * r2 + R[1, 3] * r3
            mode_shapes_global[base + 5, m] = R[2, 1] * r1 + R[2, 2] * r2 + R[2, 3] * r3
            mode_shapes_global[base + 6, m] = R[3, 1] * r1 + R[3, 2] * r2 + R[3, 3] * r3
        end
    end

    # Normalize mode shapes (max component = 1.0)
    for m in 1:n_out
        column = view(mode_shapes_global, :, m)
        max_val = maximum(abs, column)
        if max_val > 1e-30
            column ./= max_val
        end
    end
    buckling_timings["expand_modes"] = (time_ns() - t_expand_modes) * 1e-9

    log_msg("[BUCKLING] Eigenvalues (buckling load factors):")
    for (i, lam) in enumerate(final_eigenvalues)
        log_msg("  Mode $i: lambda = $(round(lam, digits=6))")
    end

    diagnostics["returned_modes"] = n_out

    # Phase A2 (architectural-cleanup 2026-05-24): expose the pre-filter
    # eigenvalue set + per-mode filter decisions to the caller via the
    # diagnostics dict. These are candidate-only values (no raw vector
    # expansion). Structured raw value/vector fields remain a reported mirror;
    # diagnostics retain this legacy key and expose explicit candidate aliases.
    #
    # raw_eigenvalues is in ASCENDING order over sorted_idx (the validity-
    # passed eigenspectrum the post-filter selection runs against).
    # filter_decisions[i] is the verdict for raw_eigenvalues[i]:
    #   :kept  — eigenvalue made it into final_eigenvalues
    #   :dropped — eigenvalue was filtered (localization, cluster, range, or num_modes cap)
    raw_eigenvalues = Float64.(eigenvalues[sorted_idx])
    kept_set = Set{Int}(output_sorted_idx)
    filter_decisions = [idx in kept_set ? :kept : :dropped for idx in sorted_idx]
    diagnostics["raw_eigenvalues"] = raw_eigenvalues
    diagnostics["filter_decisions"] = filter_decisions
    diagnostics["raw_to_sorted_index"] = collect(sorted_idx)
    diagnostics["kept_indices_in_sorted"] = [findfirst(==(i), sorted_idx) for i in output_sorted_idx]

    buckling_timings["postprocess_filter_expand"] = (time_ns() - t_postprocess) * 1e-9
    buckling_timings["total"] = (time_ns() - t_buckling_total) * 1e-9
    diagnostics["timings"] = buckling_timings
    return return_diagnostics ? (final_eigenvalues, mode_shapes_global, diagnostics) : (final_eigenvalues, mode_shapes_global)
end

# =============================================================================
# SOL103 MASS MATRIX ASSEMBLY
# =============================================================================
@inline function _sol103_param_enabled(raw, default::Bool)
    if raw isa AbstractString
        token = uppercase(strip(raw))
        isempty(token) && return default
        numeric = tryparse(Float64,token)
        numeric === nothing || return isfinite(numeric) && numeric > 0.0
        return !(token in ("NO", "N", "FALSE", "F", "OFF", "0", "NONE"))
    elseif raw isa Number
        return isfinite(Float64(raw)) && Float64(raw) > 0.0
    elseif raw === nothing
        return default
    end
    return Bool(raw)
end

function _beam_system_cell(model, number::Int, default::Int=0)
    cc = get(model, "CASE_CONTROL", Dict())
    systems = get(cc, "SYSTEMS", Dict())
    value = get(systems, string(number), get(systems, number, default))
    # Models saved before executive SYSTEM parsing retain the original
    # name and parenthesized number through generic Case Control parsing.
    if !haskey(systems, string(number)) && !haskey(systems, number) &&
       get(cc, "NASTRAN SYSTEM_MODIFIER", "") == string(number)
        value = get(cc, "NASTRAN SYSTEM", default)
    end
    value isa AbstractString && (value = tryparse(Int, strip(value)))
    value isa Real && isfinite(value) && isinteger(value) ||
        throw(ArgumentError("SYSTEM($number) requires a finite integer value."))
    return Int(value)
end

"""PBEAM NSM line mass and intrinsic polar inertia in the local beam frame."""
function _pbeam_nsm_mass(L::Float64, prop, coupled::Bool)
    nsm = Float64(get(prop, "NSM", 0.0))
    stations = sort(collect(get(prop, "STATIONS", [])); by=s -> Float64(s["X"]))
    variable = any(s -> Float64(get(s, "NSM", nsm)) != nsm, stations)
    mass = if coupled
        nsm .* FEM.consistent_mass_frame3d(L, 1.0, 1.0, 0.0, 0.0)
    else
        nsm .* FEM.reference_lumped_mass_frame3d(L, 1.0, 1.0, 0.0, 0.0, 0.0)
    end
    if variable
        # Four-point Gauss integration is exact for a linear density times
        # the degree-six Hermite products, on every station interval.
        profile = [(Float64(s["X"]), Float64(get(s, "NSM", nsm))) for s in stations]
        first(profile)[1] > 0.0 && pushfirst!(profile, (0.0, first(profile)[2]))
        last(profile)[1] < 1.0 && push!(profile, (1.0, last(profile)[2]))
        abscissae = (-0.8611363115940526, -0.3399810435848563,
                      0.3399810435848563, 0.8611363115940526)
        weights = (0.3478548451374538, 0.6521451548625461,
                   0.6521451548625461, 0.3478548451374538)
        fill!(mass, 0.0)
        for interval in 1:length(profile)-1
            left, right = profile[interval], profile[interval+1]
            width = right[1]-left[1]
            width > 0.0 || continue
            for (point, weight) in zip(abscissae, weights)
                fraction = (1+point)/2
                x = left[1]+fraction*width
                density = left[2]+fraction*(right[2]-left[2])
                scale = L*width*weight*density/2
                if coupled
                    interpolation = zeros(3,12)
                    interpolation[1,1] = 1-x
                    interpolation[1,7] = x
                    h1, h2 = 1-3x^2+2x^3, L*(x-2x^2+x^3)
                    h3, h4 = 3x^2-2x^3, L*(-x^2+x^3)
                    interpolation[2,[2,6,8,12]] = [h1,h2,h3,h4]
                    interpolation[3,[3,5,9,11]] = [h1,-h2,h3,-h4]
                    mass .+= scale .* (interpolation' * interpolation)
                else
                    for (base, shape) in ((0,1-x), (6,x)), component in 1:3
                        mass[base+component,base+component] += scale*shape
                    end
                end
            end
        end
    end
    # NSIA/NSIB are inertia per length about the NSM line itself. They
    # remain meaningful when the scalar NSM is zero and add independently.
    first_inertia = Float64(get(prop, "NSIA", 0.0))
    second_inertia = Float64(get(prop, "NSIB", first_inertia))
    if coupled
        mass[4,4] += L*(3first_inertia+second_inertia)/12
        mass[10,10] += L*(first_inertia+3second_inertia)/12
        mass[4,10] += L*(first_inertia+second_inertia)/12
        mass[10,4] += L*(first_inertia+second_inertia)/12
    else
        mass[4,4] += L*(2first_inertia+second_inertia)/6
        mass[10,10] += L*(first_inertia+2second_inertia)/6
    end
    return mass
end

@inline function sol103_shell_mass_formulation(model)
    if haskey(ENV, "JFEM_SOL103_SHELL_MASS")
        raw = lowercase(strip(ENV["JFEM_SOL103_SHELL_MASS"]))
        if raw in ("consistent", "coupled", "coupmass", "full")
            return :coupled_consistent
        elseif raw in ("lumped", "reference", "reference_lumped", "diagonal", "default")
            return :reference_lumped
        else
            @warn "Ignoring unknown JFEM_SOL103_SHELL_MASS value; using Reference lumped shell mass" value=ENV["JFEM_SOL103_SHELL_MASS"]
            return :reference_lumped
        end
    end
    if haskey(model, "PARAM_COUPMASS")
        return _sol103_param_enabled(get(model, "PARAM_COUPMASS", false), false) ?
            :coupled_consistent : :reference_lumped
    end
    return solver_env_bool("JFEM_SOL103_SHELL_COUPLED_MASS_DEFAULT", false) ?
        :coupled_consistent : :reference_lumped
end

@inline function sol103_shell_mass_formulation_name(model)
    return string(sol103_shell_mass_formulation(model))
end

"""Integrate current ply densities about the laminate reference surface.

Read PLY_DATA and MATs afresh so BDF/JSON inputs and design updates agree.
Uniform property-thickness scaling follows the existing CLT T/T_REF convention;
the zeroth, first and second density moments scale by s, s² and s³.
"""
function _pcomp_mass_moments(prop, mats)
    get(prop,"TYPE","") == "PCOMP_CLT" || return nothing
    plies=get(prop,"PLY_DATA",nothing)
    (plies === nothing || isempty(plies)) && return nothing
    m0=0.0;m1=0.0;m2=0.0;ply_thickness=0.0
    for ply in plies
        zb=Float64(ply["z_bot"]);zt=Float64(ply["z_top"])
        rho=Float64(get(mats[string(ply["mid"])],"RHO",0.0))
        m0+=rho*(zt-zb);m1+=rho*(zt^2-zb^2)/2;m2+=rho*(zt^3-zb^3)/3
        ply_thickness+=zt-zb
    end
    tref=Float64(get(prop,"T_REF",ply_thickness))
    scale=tref > 0.0 ? Float64(prop["T"])/tref : 1.0
    return (m0*scale,m1*scale^2,m2*scale^3)
end

"""Reference modal mass before MPC reduction.

With COUPMASS, shell inertia is integrated over the reference surface: no
through-thickness translation/rotation coupling or independent rotary inertia.
Physical section moments remain available through `assemble_mass` for body
loads and other uses. Line elements and concentrated masses are unaffected.
"""
assemble_modal_mass(model,id_map,node_coords,node_R,ndof;kwargs...) =
    assemble_mass(model,id_map,node_coords,node_R,ndof;shell_inertia=:reference_surface,kwargs...)

@solver_stage "mass_assembly" "Assemble mass matrix" function assemble_mass(model, id_map, node_coords, node_R, ndof;
                       constraint_map=nothing,shell_inertia::Symbol=:physical)
    shell_inertia in (:physical,:reference_surface) || throw(ArgumentError(
        "Unknown shell inertia policy $shell_inertia; expected :physical or :reference_surface"))
    log_msg("[SOLVER] Assembling Mass Matrix (SOL103)...")
    n_nodes = length(id_map)
    id_vec = _assembly_grid_lookup(id_map)

    # Flat node_R for transformation
    node_R_flat = zeros(3, 3, n_nodes)
    for i in 1:n_nodes
        for r in 1:3, c in 1:3; node_R_flat[r,c,i] = node_R[i][r,c]; end
    end

    I_idx = Vector{Int}(); J_idx = Vector{Int}(); V_val = Vector{Float64}()

    pshells = model["PSHELLs"]; mats = model["MATs"]
    pbarls = get(model, "PBARLs", Dict())
    prods = get(model, "PRODs", Dict())
    cshells = model["CSHELLs"]; cbars = model["CBARs"]
    cbeams = get(model, "CBEAMs", Dict()); crods = model["CRODs"]
    conrods = get(model, "CONRODs", Dict())
    csolids = get(model, "CSOLIDs", Dict())
    psolids = get(model, "PSOLIDs", Dict())
    conm2s = get(model, "CONM2s", Dict())

    # Reserve the translational diagonal entries for the common lumped
    # shell/line case. Coupling and constraints can grow these vectors.
    mass_nnz = 12length(cshells) + 6(length(cbars)+length(cbeams)+length(crods)+length(conrods))
    sizehint!(I_idx,mass_nnz)
    sizehint!(J_idx,mass_nnz)
    sizehint!(V_val,mass_nnz)
    T_buf = zeros(24, 24)
    Me_global = zeros(24, 24)
    tmp24 = zeros(24, 24)
    dofs_buf24 = Vector{Int}(undef, 24)
    lc_buf4 = zeros(4, 2)
    coords_buf_solid = zeros(10, 3)
    T_buf_solid = zeros(30, 30)
    dofs_buf_solid = Vector{Int}(undef, 30)
    shell_mass_formulation = sol103_shell_mass_formulation(model)
    log_msg("[SOLVER] SOL103 shell mass formulation: $(shell_mass_formulation)")
    # Per-assembly cache only: ply thicknesses and material densities may change
    # between assemblies during optimization or a native API update.
    shell_mass_moments=Dict{String,Union{Nothing,NTuple{3,Float64}}}()

    # --- Shell elements ---
    for (_, el) in cshells
        pid = string(el["PID"])
        !haskey(pshells, pid) && continue
        prop = pshells[pid]; mid = string(prop["MID"])
        !haskey(mats, mid) && continue
        nids = el["NODES"]; n = length(nids)
        mat = _effective_mat1_for_nodes(model, mid, nids)
        corner_data=shell_corner_thickness_model_data(model,prop,el)
        corner_data!==nothing && !corner_data.uniform && length(corner_data.thickness)==3 &&
            throw(ArgumentError("CTRIA3 $(get(el,"ID","?")) nonuniform corner-thickness mass is not implemented"))
        h=corner_data===nothing ? Float64(prop["T"]) :
            corner_data.uniform ? first(corner_data.thickness) : corner_data.reference_thickness
        rho = Float64(get(mat, "RHO", 0.0))
        nsm = Float64(get(prop, "NSM", 0.0))  # non-structural mass per unit area
        laminate_mass_moments=get!(shell_mass_moments,pid) do
            _pcomp_mass_moments(prop,mats)
        end
        mass_per_area=laminate_mass_moments === nothing ? rho*h+nsm : laminate_mass_moments[1]+nsm
        # Use current ply mass before the skip test; synthetic equivalent
        # material density can lag an individual ply-density design update.
        mass_per_area < 1e-30 && continue
        rho_eff=h > 1e-30 ? mass_per_area/h : rho
        # NSM, where supported, is a point mass per area at the reference plane.
        laminate_mass_moments === nothing ||
            (laminate_mass_moments=(laminate_mass_moments[1]+nsm,laminate_mass_moments[2],laminate_mass_moments[3]))
        inertia_moments = shell_inertia === :reference_surface ?
            (mass_per_area,0.0,0.0) : laminate_mass_moments

        valid = true
        for k in 1:n
            nid = nids[k]
            (nid < 1 || get(id_vec, nid, 0) == 0) && (valid = false; break)
        end
        !valid && continue

        if n == 4
            i1,i2,i3,i4 = id_vec[nids[1]], id_vec[nids[2]], id_vec[nids[3]], id_vec[nids[4]]
            p1 = SVector{3}(node_coords[i1,:])
            p2 = SVector{3}(node_coords[i2,:])
            p3 = SVector{3}(node_coords[i3,:])
            p4 = SVector{3}(node_coords[i4,:])
            v1, v2, v3 = shell_element_frame_quad4(p1, p2, p3, p4, :bisect)
            Rel_t = @SMatrix [v1[1] v1[2] v1[3]; v2[1] v2[2] v2[3]; v3[1] v3[2] v3[3]]

            c_ctr = (p1+p2+p3+p4)/4.0
            for k in 1:4
                pk = k==1 ? p1 : k==2 ? p2 : k==3 ? p3 : p4
                lc_buf4[k,1] = dot(pk-c_ctr, v1); lc_buf4[k,2] = dot(pk-c_ctr, v2)
            end

            Me_loc = if corner_data!==nothing && !corner_data.uniform
                xyz=[node_coords[idx,j] for idx in (i1,i2,i3,i4),j in 1:3]
                shell_variable_thickness_domain(model,prop,el,lc_buf4,xyz)
                shell_mass_formulation===:coupled_consistent || throw(ArgumentError(
                    "CQUAD4 $(el["ID"]) nonuniform corner thickness currently requires COUPMASS=1"))
                FEM.quad4_variable_thickness_mass(lc_buf4,corner_data.thickness,rho;
                    nsm=nsm,rotary=shell_inertia!==:reference_surface)
            elseif shell_mass_formulation === :coupled_consistent
                FEM.consistent_mass_quad4(lc_buf4, rho_eff, h; mass_moments=inertia_moments,
                                          cquadr=get(el,"TYPE","") == "CQUADR" && _uses_reference_cquadr(model))
            else
                FEM.reference_lumped_mass_quad4(lc_buf4, rho_eff, h)
            end

            # Build T (24×24)
            fill!(T_buf, 0.0)
            for k in 1:4
                idx = k==1 ? i1 : k==2 ? i2 : k==3 ? i3 : i4
                base = (k-1)*6
                TR = Rel_t * node_R[idx]
                for rr in 1:3, cc in 1:3
                    T_buf[base+rr, base+cc] = TR[rr,cc]
                    T_buf[base+3+rr, base+3+cc] = TR[rr,cc]
                end
            end

            # Me_global = T' * Me_loc * T
            fill!(Me_global, 0.0); fill!(tmp24, 0.0)
            @inbounds for jj in 1:24, ll in 1:24
                val = T_buf[ll, jj]
                val == 0.0 && continue
                for ii in 1:24; tmp24[ii, jj] += Me_loc[ii, ll] * val; end
            end
            @inbounds for jj in 1:24, ll in 1:24
                val = tmp24[ll, jj]
                val == 0.0 && continue
                for ii in 1:24; Me_global[ii, jj] += T_buf[ll, ii] * val; end
            end

            for k in 1:4
                idx = k==1 ? i1 : k==2 ? i2 : k==3 ? i3 : i4
                b = (idx-1)*6
                for d in 1:6; dofs_buf24[(k-1)*6+d] = b+d; end
            end
            for c in 1:24, r in 1:24
                _push_nonzero_triplet!(
                    I_idx, J_idx, V_val, dofs_buf24[r], dofs_buf24[c], Me_global[r, c])
            end

        elseif n == 3
            i1,i2,i3 = id_vec[nids[1]], id_vec[nids[2]], id_vec[nids[3]]
            p1 = SVector{3}(node_coords[i1,:])
            p2 = SVector{3}(node_coords[i2,:])
            p3 = SVector{3}(node_coords[i3,:])
            v1, v2, v3 = shell_element_frame_fast(p1, p2, p3, p3, 3)
            Rel_t = @SMatrix [v1[1] v1[2] v1[3]; v2[1] v2[2] v2[3]; v3[1] v3[2] v3[3]]

            c_ctr = (p1+p2+p3)/3.0
            lc3 = zeros(3,2)
            for k in 1:3
                pk = k==1 ? p1 : k==2 ? p2 : p3
                lc3[k,1] = dot(pk-c_ctr, v1); lc3[k,2] = dot(pk-c_ctr, v2)
            end

            Me_loc = shell_mass_formulation === :coupled_consistent ?
                FEM.consistent_mass_tria3(lc3, rho_eff, h;mass_moments=inertia_moments) :
                FEM.reference_lumped_mass_tria3(lc3, rho_eff, h)

            T18 = zeros(18, 18)
            for k in 1:3
                idx = k==1 ? i1 : k==2 ? i2 : i3
                base = (k-1)*6
                TR = Rel_t * node_R[idx]
                for rr in 1:3, cc in 1:3
                    T18[base+rr, base+cc] = TR[rr,cc]
                    T18[base+3+rr, base+3+cc] = TR[rr,cc]
                end
            end
            Me18 = T18' * Me_loc * T18

            dofs_t3 = Vector{Int}(undef, 18)
            for k in 1:3
                idx = k==1 ? i1 : k==2 ? i2 : i3
                b = (idx-1)*6
                for d in 1:6; dofs_t3[(k-1)*6+d] = b+d; end
            end
            for c in 1:18, r in 1:18
                _push_nonzero_triplet!(
                    I_idx, J_idx, V_val, dofs_t3[r], dofs_t3[c], Me18[r, c])
            end

        elseif n == 8 || n == 6
            # CQUAD8/CTRIA6: quadratic isoparametric mass on the true mid-surface,
            # integrated in BASIC and rotated to each GRID's analysis frame.
            corner_data === nothing || corner_data.uniform || throw(ArgumentError(
                "$(n == 8 ? "CQUAD8" : "CTRIA6") $(get(el,"ID","?")) nonuniform corner-thickness mass is not implemented"))
            idxs = [id_vec[nid] for nid in nids]
            xyz_ho = [node_coords[idx, j] for idx in idxs, j in 1:3]
            moments_ho = inertia_moments === nothing ?
                (mass_per_area, 0.0, rho_eff*h^3/12) : inertia_moments
            Me_basic = FEM.consistent_mass_shell_higher_order(xyz_ho, moments_ho;
                lumped = shell_mass_formulation !== :coupled_consistent,
                modal = shell_inertia === :reference_surface)
            nd_ho = 6n
            T_ho = zeros(nd_ho, nd_ho)
            for k in 1:n
                base = (k-1)*6
                TR = node_R[idxs[k]]
                for rr in 1:3, cc in 1:3
                    T_ho[base+rr, base+cc] = TR[rr,cc]
                    T_ho[base+3+rr, base+3+cc] = TR[rr,cc]
                end
            end
            Me_ho = T_ho' * Me_basic * T_ho
            dofs_ho = Vector{Int}(undef, nd_ho)
            for k in 1:n
                b = (idxs[k]-1)*6
                for d in 1:6; dofs_ho[(k-1)*6+d] = b+d; end
            end
            for c in 1:nd_ho, r in 1:nd_ho
                _push_nonzero_triplet!(
                    I_idx, J_idx, V_val, dofs_ho[r], dofs_ho[c], Me_ho[r, c])
            end
        end
    end

    # COUPMASS selects the line-element interpolation independently of the
    # shell-only environment override. Cardless/negative values retain the
    # established Reference lumped CBAR convention.
    cbar_coupled_mass = _sol103_param_enabled(get(model, "PARAM_COUPMASS", false), false)
    translational_beam_mass = !cbar_coupled_mass && _beam_system_cell(model, 414) > 0
    # --- CBAR elements ---
    for (eid, bar) in cbars
        if cbar_coupled_mass && (get(bar, "PA", 0) != 0 || get(bar, "PB", 0) != 0)
            throw(ArgumentError("Coupled CBAR mass with PA/PB releases is not implemented (CBAR $eid)."))
        end
        ga, gb = bar["GA"], bar["GB"]
        (!haskey(id_map, ga) || !haskey(id_map, gb)) && continue
        i1, i2 = id_map[ga], id_map[gb]
        pid = string(bar["PID"])
        !haskey(pbarls, pid) && continue
        prop = pbarls[pid]; mid = string(prop["MID"])
        !haskey(mats, mid) && continue
        mat = _effective_mat1_for_nodes(model, mid, [ga, gb])
        rho = Float64(get(mat, "RHO", 0.0))
        nsm_bar = Float64(get(prop, "NSM", 0.0))  # non-structural mass per unit length
        (rho < 1e-30 && nsm_bar < 1e-30) && continue

        p1 = SVector{3}(node_coords[i1,:]); p2 = SVector{3}(node_coords[i2,:])
        # Both interpolation choices describe inertia on the offset bar axis.
        # Lumping removes inter-node coupling, not the rigid-arm congruence
        # from the section endpoints to the GRID translations and rotations.
        wa, wb, has_offset, p1_mass, p2_mass = bar_offsets_and_endpoints(bar, p1, p2; model=model, id_map=id_map, node_coords=node_coords)
        L = norm(p2_mass - p1_mass)
        L < 1e-12 && continue

        A_bar = Float64(get(prop, "A", 0.0))
        Iy = Float64(get(prop, "I2", get(prop, "Iy", 0.0)))
        Iz = Float64(get(prop, "I1", get(prop, "Iz", 0.0)))
        J = Float64(get(prop, "J", 0.0))

        # Effective density: rho_eff = rho + NSM/A (NSM is mass per unit length)
        rho_bar = A_bar > 1e-30 ? rho + nsm_bar / A_bar : rho
        # The CBAR convention includes Hermite bending translations, its
        # axial consistent/lumped blend, and no section rotary inertia.
        Me_loc = cbar_coupled_mass ?
            FEM.reference_coupled_mass_cbar(L, rho_bar, A_bar) :
            FEM.reference_lumped_mass_frame3d(L, rho_bar, A_bar, J, Iy, Iz)

        # Transformation
        e1 = (p2_mass - p1_mass) / L
        vbar = resolve_bar_vref(bar, p1, id_map, node_coords; model=model)
        e2_raw = vbar - dot(vbar, e1)*e1
        e2_len = norm(e2_raw)
        e2 = e2_len > 1e-12 ? e2_raw/e2_len : SVector(0.0, 1.0, 0.0)
        e3 = cross(e1, e2)
        Rel_t = @SMatrix [e1[1] e1[2] e1[3]; e2[1] e2[2] e2[3]; e3[1] e3[2] e3[3]]

        T12 = zeros(12, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            base = (k-1)*6
            TR = Rel_t * node_R[idx]
            for rr in 1:3, cc in 1:3
                T12[base+rr, base+cc] = TR[rr,cc]
                T12[base+3+rr, base+3+cc] = TR[rr,cc]
            end
        end
        if has_offset
            T12[1:3, 4:6] = -Rel_t * skew3(wa) * node_R[i1]
            T12[7:9, 10:12] = -Rel_t * skew3(wb) * node_R[i2]
        end
        Me12 = T12' * Me_loc * T12

        dofs12 = Vector{Int}(undef, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            b = (idx-1)*6
            for d in 1:6; dofs12[(k-1)*6+d] = b+d; end
        end
        if translational_beam_mass
            Me12[4:6,:] .= 0.0
            Me12[10:12,:] .= 0.0
            Me12[:,4:6] .= 0.0
            Me12[:,10:12] .= 0.0
        end
        for c in 1:12, r in 1:12
            _push_nonzero_triplet!(
                I_idx, J_idx, V_val, dofs12[r], dofs12[c], Me12[r, c])
        end
    end

    # --- CROD elements ---
    for (_, rod) in crods
        ga, gb = rod["GA"], rod["GB"]
        (!haskey(id_map, ga) || !haskey(id_map, gb)) && continue
        i1, i2 = id_map[ga], id_map[gb]
        pid = string(rod["PID"])
        !haskey(prods, pid) && continue
        prop = prods[pid]; mid = string(prop["MID"])
        !haskey(mats, mid) && continue
        mat = _effective_mat1_for_nodes(model, mid, [ga, gb])
        rho = Float64(get(mat, "RHO", 0.0))
        nsm_rod = Float64(get(prop, "NSM", 0.0))  # non-structural mass per unit length
        (rho < 1e-30 && nsm_rod < 1e-30) && continue

        p1 = SVector{3}(node_coords[i1,:]); p2 = SVector{3}(node_coords[i2,:])
        L = norm(p2 - p1)
        L < 1e-12 && continue
        A_rod = Float64(get(prop, "A", 0.0))
        J_rod = Float64(get(prop, "J", 0.0))

        # Structural density and NSM are independent measures. Integrate
        # the NSM line directly so a zero-area rod retains its assigned mass.
        Me_loc = cbar_coupled_mass ? FEM.reference_coupled_mass_rod(L, rho, A_rod) :
                                   FEM.reference_lumped_mass_rod(L, rho, A_rod, J_rod)
        if !iszero(nsm_rod)
            unit_line = cbar_coupled_mass ? FEM.reference_coupled_mass_rod(L, 1.0, 1.0) :
                                           FEM.reference_lumped_mass_rod(L, 1.0, 1.0, 0.0)
            Me_loc .+= nsm_rod .* unit_line
        end

        e1 = (p2 - p1) / L
        e2 = abs(e1[3]) < 0.9 ? normalize(cross(e1, SVector(0.0,0.0,1.0))) : normalize(cross(e1, SVector(1.0,0.0,0.0)))
        e3 = cross(e1, e2)
        Rel_t = @SMatrix [e1[1] e1[2] e1[3]; e2[1] e2[2] e2[3]; e3[1] e3[2] e3[3]]

        T12 = zeros(12, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            base = (k-1)*6
            TR = Rel_t * node_R[idx]
            for rr in 1:3, cc in 1:3
                T12[base+rr, base+cc] = TR[rr,cc]
                T12[base+3+rr, base+3+cc] = TR[rr,cc]
            end
        end
        Me12 = T12' * Me_loc * T12

        dofs12 = Vector{Int}(undef, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            b = (idx-1)*6
            for d in 1:6; dofs12[(k-1)*6+d] = b+d; end
        end
        for c in 1:12, r in 1:12
            _push_nonzero_triplet!(
                I_idx, J_idx, V_val, dofs12[r], dofs12[c], Me12[r, c])
        end
    end

    # --- CONROD elements (rod with integrated properties, no PROD card) ---
    for (_, rod) in conrods
        ga, gb = rod["GA"], rod["GB"]
        (!haskey(id_map, ga) || !haskey(id_map, gb)) && continue
        i1, i2 = id_map[ga], id_map[gb]

        mid = string(rod["MID"])
        !haskey(mats, mid) && continue
        mat = _effective_mat1_for_nodes(model, mid, [ga, gb])
        rho = Float64(get(mat, "RHO", 0.0))
        (rho < 1e-30 && Float64(get(rod, "NSM", 0.0)) < 1e-30) && continue

        p1 = SVector{3}(node_coords[i1,:]); p2 = SVector{3}(node_coords[i2,:])
        L = norm(p2 - p1)
        L < 1e-12 && continue
        A_rod = Float64(get(rod, "A", 0.0))

        # Add non-structural mass (NSM) per unit length
        nsm = Float64(get(rod, "NSM", 0.0))

        J_rod = Float64(get(rod, "J", 0.0))
        # Structural density and NSM are independent measures. Integrate
        # the NSM line directly so a zero-area rod retains its assigned mass.
        Me_loc = cbar_coupled_mass ? FEM.reference_coupled_mass_rod(L, rho, A_rod) :
                                   FEM.reference_lumped_mass_rod(L, rho, A_rod, J_rod)
        if !iszero(nsm)
            unit_line = cbar_coupled_mass ? FEM.reference_coupled_mass_rod(L, 1.0, 1.0) :
                                           FEM.reference_lumped_mass_rod(L, 1.0, 1.0, 0.0)
            Me_loc .+= nsm .* unit_line
        end

        e1 = (p2 - p1) / L
        e2 = abs(e1[3]) < 0.9 ? normalize(cross(e1, SVector(0.0,0.0,1.0))) : normalize(cross(e1, SVector(1.0,0.0,0.0)))
        e3 = cross(e1, e2)
        Rel_t = @SMatrix [e1[1] e1[2] e1[3]; e2[1] e2[2] e2[3]; e3[1] e3[2] e3[3]]

        T12 = zeros(12, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            base = (k-1)*6
            TR = Rel_t * node_R[idx]
            for rr in 1:3, cc in 1:3
                T12[base+rr, base+cc] = TR[rr,cc]
                T12[base+3+rr, base+3+cc] = TR[rr,cc]
            end
        end
        Me12 = T12' * Me_loc * T12

        dofs12 = Vector{Int}(undef, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            b = (idx-1)*6
            for d in 1:6; dofs12[(k-1)*6+d] = b+d; end
        end
        for c in 1:12, r in 1:12
            _push_nonzero_triplet!(
                I_idx, J_idx, V_val, dofs12[r], dofs12[c], Me12[r, c])
        end
    end

    # CBEAM uses the consistent axial/Hermite interpolation and the physical
    # polar section inertia when coupled mass is requested. CBAR has its own
    # axial blend and must not be substituted here.
    for (eid, beam) in cbeams
        if cbar_coupled_mass && (get(beam, "PA", 0) != 0 || get(beam, "PB", 0) != 0)
            throw(ArgumentError("Coupled CBEAM mass with PA/PB releases is not implemented (CBEAM $eid)."))
        end
        ga, gb = beam["GA"], beam["GB"]
        (!haskey(id_map, ga) || !haskey(id_map, gb)) && continue
        i1, i2 = id_map[ga], id_map[gb]
        pid = string(beam["PID"])
        !haskey(pbarls, pid) && continue
        prop = pbarls[pid]; mid = string(prop["MID"])
        !haskey(mats, mid) && continue
        mat = _effective_mat1_for_nodes(model, mid, [ga, gb])
        rho = Float64(get(mat, "RHO", 0.0))
        nsm_beam = Float64(get(prop, "NSM", 0.0))
        nsm_active = !iszero(nsm_beam) || !iszero(get(prop,"NSIA",0.0)) ||
            !iszero(get(prop,"NSIB",0.0)) ||
            any(s -> !iszero(get(s,"NSM",nsm_beam)), get(prop,"STATIONS",[]))
        (rho < 1e-30 && !nsm_active) && continue

        p1 = SVector{3}(node_coords[i1,:]); p2 = SVector{3}(node_coords[i2,:])
        wa, wb, has_offset, p1_mass, p2_mass = bar_offsets_and_endpoints(beam, p1, p2; model=model, id_map=id_map, node_coords=node_coords)
        L = norm(p2_mass - p1_mass)
        L < 1e-12 && continue

        A_beam = Float64(get(prop, "A", 0.0))
        Iy = Float64(get(prop, "I2", get(prop, "Iy", 0.0)))
        Iz = Float64(get(prop, "I1", get(prop, "Iz", 0.0)))
        J = Float64(get(prop, "J", 0.0))

        # Interpolation choice is independent of the structural centroid and
        # the nonstructural mass line. NSIA/NSIB supply its independent
        # intrinsic polar inertia through the nonstructural mass operator.
        axis_mass(density,area,iy,iz) = cbar_coupled_mass ?
            FEM.consistent_mass_frame3d(L,density,area,iy,iz) :
            FEM.reference_lumped_mass_frame3d(L,density,area,0.,iy,iz;
                                             torsion_inertia=true)
        nsm_mass = _pbeam_nsm_mass(L, prop, cbar_coupled_mass)
        Me_loc = axis_mass(rho,A_beam,Iy,Iz) + nsm_mass
        centroid_mass_axis_active = _pbeam_neutral_axis_transform(prop)!==nothing
        independent_nsm_axis = nsm_active &&
            any(k->!iszero(get(prop,k,0.)),("M1A","M2A","M1B","M2B"))
        if centroid_mass_axis_active || independent_nsm_axis
            # Structural inertia follows the centroid, while an independent
            # NSM line follows its own M1/M2 offsets from the shear axis.
            function mass_axis_map(first1,first2,second1,second2)
                C=Matrix{Float64}(I,12,12)
                for (base,n1,n2) in ((0,first1,first2),(6,second1,second2))
                    C[base+1,base+5]=n2; C[base+1,base+6]=-n1
                    C[base+2,base+4]=-n2; C[base+3,base+4]=n1
                end
                C
            end
            n1=centroid_mass_axis_active ? get(prop,"N1A",0.) : 0.
            n2=centroid_mass_axis_active ? get(prop,"N2A",0.) : 0.
            n1b=centroid_mass_axis_active ? get(prop,"N1B",n1) : 0.
            n2b=centroid_mass_axis_active ? get(prop,"N2B",n2) : 0.
            C=mass_axis_map(n1,n2,n1b,n2b)
            Me_loc=C'*axis_mass(rho,A_beam,Iy,Iz)*C
            if nsm_active
                m1=get(prop,"M1A",0.);m2=get(prop,"M2A",0.)
                Cm=mass_axis_map(m1,m2,get(prop,"M1B",m1),get(prop,"M2B",m2))
                Me_loc += Cm' * nsm_mass * Cm
            end
        end

        # Transformation
        e1 = (p2_mass - p1_mass) / L
        vbar = resolve_bar_vref(beam, p1, id_map, node_coords; model=model)
        e2_raw = vbar - dot(vbar, e1)*e1
        e2_len = norm(e2_raw)
        e2 = e2_len > 1e-12 ? e2_raw/e2_len : SVector(0.0, 1.0, 0.0)
        e3 = cross(e1, e2)
        Rel_t = @SMatrix [e1[1] e1[2] e1[3]; e2[1] e2[2] e2[3]; e3[1] e3[2] e3[3]]

        T12 = zeros(12, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            base = (k-1)*6
            TR = Rel_t * node_R[idx]
            for rr in 1:3, cc in 1:3
                T12[base+rr, base+cc] = TR[rr,cc]
                T12[base+3+rr, base+3+cc] = TR[rr,cc]
            end
        end
        if has_offset
            T12[1:3, 4:6] = -Rel_t * skew3(wa) * node_R[i1]
            T12[7:9, 10:12] = -Rel_t * skew3(wb) * node_R[i2]
        end
        Me12 = T12' * Me_loc * T12

        dofs12 = Vector{Int}(undef, 12)
        for k in 1:2
            idx = k==1 ? i1 : i2
            b = (idx-1)*6
            for d in 1:6; dofs12[(k-1)*6+d] = b+d; end
        end
        if translational_beam_mass
            Me12[4:6,:] .= 0.0
            Me12[10:12,:] .= 0.0
            Me12[:,4:6] .= 0.0
            Me12[:,10:12] .= 0.0
        end
        for c in 1:12, r in 1:12
            _push_nonzero_triplet!(
                I_idx, J_idx, V_val, dofs12[r], dofs12[c], Me12[r, c])
        end
    end

    # --- SOLID elements ---
    for (_, el) in csolids
        pid = string(el["PID"])
        !haskey(psolids, pid) && continue
        prop = psolids[pid]
        mid = string(prop["MID"])
        !haskey(mats, mid) && continue

        nids = el["NODES"]
        nn = length(nids)
        etype = get(el, "TYPE", "")
        mat = _effective_mat1_for_nodes(model, mid, nids)
        rho = Float64(get(mat, "RHO", 0.0))
        rho < 1e-30 && continue

        valid = true
        for k in 1:nn
            nid = nids[k]
            if !haskey(id_map, nid)
                valid = false
                break
            end
        end
        !valid && continue

        for k in 1:nn
            idx = id_map[nids[k]]
            coords_buf_solid[k,1] = node_coords[idx,1]
            coords_buf_solid[k,2] = node_coords[idx,2]
            coords_buf_solid[k,3] = node_coords[idx,3]
        end

        local Me_loc
        local ndof_el::Int
        if etype == "CTETRA" && nn == 10
            Me_loc = FEM.consistent_mass_tetra10(view(coords_buf_solid, 1:10, :), rho)
            ndof_el = 30
        elseif etype == "CTETRA" && nn == 4
            Me_loc = cbar_coupled_mass ? FEM.consistent_mass_tetra4(view(coords_buf_solid, 1:4, :), rho) :
                                        FEM.reference_lumped_mass_tetra4(view(coords_buf_solid, 1:4, :), rho)
            ndof_el = 12
        elseif etype == "CHEXA" && nn == 8
            Me_loc = (cbar_coupled_mass || haskey(model,"abaqus_import")) ? FEM.consistent_mass_hexa8(view(coords_buf_solid, 1:8, :), rho) : FEM.reference_lumped_mass_hexa8(view(coords_buf_solid, 1:8, :), rho)
            ndof_el = 24
        elseif etype == "CPENTA" && nn == 6
            Me_loc = cbar_coupled_mass ? FEM.consistent_mass_cpenta6(view(coords_buf_solid, 1:6, :), rho) :
                                        FEM.reference_lumped_mass_cpenta6(view(coords_buf_solid, 1:6, :), rho)
            ndof_el = 18
        else
            continue
        end

        fill!(view(T_buf_solid, 1:ndof_el, 1:ndof_el), 0.0)
        for k in 1:nn
            idx = id_map[nids[k]]
            base = (k - 1) * 3
            TR = node_R[idx]
            for rr in 1:3, cc in 1:3
                T_buf_solid[base + rr, base + cc] = TR[rr, cc]
            end
        end
        T_sub = view(T_buf_solid, 1:ndof_el, 1:ndof_el)
        Me = T_sub' * Me_loc * T_sub

        for k in 1:nn
            idx = id_map[nids[k]]
            base = (idx - 1) * 6
            dofs_buf_solid[(k - 1) * 3 + 1] = base + 1
            dofs_buf_solid[(k - 1) * 3 + 2] = base + 2
            dofs_buf_solid[(k - 1) * 3 + 3] = base + 3
        end

        for c in 1:ndof_el, r in 1:ndof_el
            _push_nonzero_triplet!(
                I_idx, J_idx, V_val,
                dofs_buf_solid[r], dofs_buf_solid[c], Me[r, c])
        end
    end

    # Concentrated mass blocks are formed in basic axes, then transformed
    # into the same GRID analysis coordinates as the structural matrices.
    function scatter_nodal_mass!(idx, mass_basic)
        R6 = zeros(6, 6)
        R6[1:3, 1:3] = node_R[idx]
        R6[4:6, 4:6] = node_R[idx]
        block = R6' * mass_basic * R6
        base = (idx - 1) * 6
        for c in 1:6, r in 1:6
            _push_nonzero_triplet!(I_idx, J_idx, V_val, base+r, base+c, block[r,c])
        end
    end

    for (_, cm) in conm2s
        gid = cm["GID"]
        haskey(id_map, gid) || error("[SOLVER] CONM2 references missing GRID $gid")
        idx = id_map[gid]
        scatter_nodal_mass!(idx, _conm2_mass_basic(model, cm, view(node_coords, idx, :)))
    end

    # CONM1 supplies the complete symmetric six-by-six mass block in CID.
    for (_, cm) in get(model, "CONM1s", Dict())
        gid = cm["GID"]
        haskey(id_map, gid) || error("[SOLVER] CONM1 references missing GRID $gid")
        idx = id_map[gid]
        scatter_nodal_mass!(idx, _conm1_mass_basic(model, cm, view(node_coords, idx, :)))
    end

    # A two-terminal scalar mass acts on their relative scalar acceleration.
    # Grounded endpoints contribute only the remaining diagonal entry.
    function scatter_scalar_mass!(cm, mass)
        isfinite(mass) || error("[SOLVER] Scalar mass must be finite")
        dofs = Int[]
        for terminal in 1:2
            gid = Int(get(cm,"G$terminal",0)); component = Int(get(cm,"C$terminal",0))
            if gid == 0
                push!(dofs,0)
                continue
            end
            1 <= component <= 6 || error("[SOLVER] Scalar mass GRID component must be in 1:6; SPOINT terminals are unsupported")
            haskey(id_map,gid) || error("[SOLVER] Scalar mass references missing GRID $gid")
            push!(dofs,(id_map[gid]-1)*6+component)
        end
        dofs[1] != dofs[2] || error("[SOLVER] Scalar mass terminals must be distinct")
        for i in 1:2, j in 1:2
            dofs[i] == 0 || dofs[j] == 0 ||
                _push_nonzero_triplet!(I_idx,J_idx,V_val,dofs[i],dofs[j],i == j ? mass : -mass)
        end
    end
    for (_,cm) in get(model,"CMASS2s",Dict())
        scatter_scalar_mass!(cm,Float64(get(cm,"M",0.0)))
    end
    for (_,cm) in get(model,"CMASS1s",Dict())
        pid = string(get(cm,"PID",0))
        pm = get(get(model,"PMASSs",Dict()),pid,nothing)
        pm === nothing && error("[SOLVER] CMASS1 references missing PMASS $pid")
        scatter_scalar_mass!(cm,Float64(get(pm,"M",0.0)))
    end

    append_direct_matrix_triplets!(I_idx,J_idx,V_val,model,id_map;kind=:mass)
    log_msg("[SOLVER] Mass matrix: $(length(V_val)) triplets assembled")

    # K is assembled in the MPC-reduced coordinate space by redistributing
    # every triplet through the merged RBE2/RBE1/RSPLINE/RBE3/MPC map.  The
    # generalized eigenproblem must use the identical congruence for M:
    #
    #     K_r = T' K T,    M_r = T' M T.
    #
    # Formerly M was left in the unreduced space and the dependent rows were
    # merely sliced out by `compute_free_dofs`.  Any structural or concentrated
    # mass carried by a dependent grid was therefore discarded, even though its
    # stiffness had already been transferred to the independent coordinates.
    if constraint_map !== nothing && !isempty(constraint_map)
        _, I_idx, J_idx, V_val = _redistribute_constraint_triplets(
            constraint_map, I_idx, J_idx, V_val; skip_zeros=true)
        log_msg("[SOLVER] MPC mass congruence applied to $(length(constraint_map)) dependent DOFs")
    end
    M = sparse(I_idx, J_idx, V_val, ndof, ndof)

    # Apply WTMASS parameter (unit conversion: weight-density → mass-density)
    # Reference: M_effective = M * WTMASS  (default WTMASS = 1.0)
    # Common: WTMASS = 1/g = 0.00259 (lb-in-s), 0.001 (kg-mm-s → tonnes)
    wtmass = Float64(get(model, "PARAM_WTMASS", 1.0))
    if wtmass != 1.0 && wtmass > 0.0
        log_msg("[SOLVER] Applying WTMASS = $wtmass to mass matrix")
        M .*= wtmass
    end

    return M
end

# =============================================================================
# SOL103 NORMAL MODES EIGENVALUE SOLVER
# Solves: K*phi = omega^2 * M * phi
# =============================================================================

struct _SOL103CompletenessError <: Exception
    msg::String
end

Base.showerror(io::IO, err::_SOL103CompletenessError) = print(io, err.msg)

@inline function _sol103_completeness_gaps(
        naccepted::Int, retry_target::Int, strict_target::Int,
        interval_gap::Union{Nothing,Int})
    target_gap = retry_target - naccepted
    strict_target_gap = strict_target - naccepted
    known_interval_gap = something(interval_gap, 0)
    return (
        target_gap=target_gap,
        strict_target_gap=strict_target_gap,
        gap=max(known_interval_gap, target_gap, 0),
        strict_gap=max(known_interval_gap, strict_target_gap, 0),
    )
end

@inline function _sol103_eigrl_lambda_bounds(v1::Real, v2::Real)
    function tolerant_bound(frequency::Real, direction::Float64)
        lambda = (2pi * Float64(frequency))^2
        isfinite(lambda) || return lambda
        tolerance = max(abs(lambda) * 1.0e-10, 64.0 * eps(lambda))
        return max(lambda + direction * tolerance, 0.0)
    end
    lower = v1 > 0.0 ? tolerant_bound(v1, -1.0) : 0.0
    upper = v2 > 0.0 ? tolerant_bound(v2, 1.0) : Inf
    return lower, upper
end

@inline function _sol103_dense_max_dof()
    return max(solver_env_int("JFEM_SOL103_DENSE_MAX_DOF", 4000), 0)
end

@inline function _sol103_start_hash64(value::UInt64)
    mixed = value + 0x9e3779b97f4a7c15
    mixed = xor(mixed, mixed >> 30) * 0xbf58476d1ce4e5b9
    mixed = xor(mixed, mixed >> 27) * 0x94d049bb133111eb
    return xor(mixed, mixed >> 31)
end

function _deterministic_sol103_start_vector(n::Int, ordinal::Int)
    n >= 0 || throw(ArgumentError("SOL103 start-vector length must be nonnegative"))

    # Counter-based hashing gives each (entry, ordinal) pair an independent
    # deterministic value without touching Julia's global RNG. In particular,
    # successive starts are not phase shifts in a fixed four-function basis,
    # so a block can span the six-dimensional rigid-body eigenspace.
    seed_word = reinterpret(UInt64, Int64(buckling_rng_seed()))
    ordinal_word = reinterpret(UInt64, Int64(ordinal))
    stream = _sol103_start_hash64(
        xor(seed_word, ordinal_word * 0xd2b74407b1ce6e93))
    vector = Vector{Float64}(undef, n)
    @inbounds for i in 1:n
        bits = _sol103_start_hash64(
            xor(stream, UInt64(i) * 0xca5a826395121157))
        # Use bin midpoints so every entry lies strictly inside (-1, 1) and is
        # nonzero; the top 52 hash bits are exactly representable in Float64.
        bin = bits >> 12
        vector[i] = (Float64(bin) + 0.5) / 2251799813685248.0 - 1.0
    end
    return vector
end

function _sol103_progress(phase, label, state; kwargs...)
    event = Dict{String,Any}("schema_version" => 1,
        "phase" => phase, "label" => label, "state" => state)
    for (key, value) in kwargs
        event[string(key)] = value
    end
    println("[JFEM_MODAL_PROGRESS] " * JSON.json(event))
    flush(stdout)
    return nothing
end

# A small block may miss a repeated root even with excellent residuals.
# Require a separated spectrum and an independent count at the exact same
# cut used by the final completeness guard. Any uncertainty warrants a retry.
function _sol103_compact_rejection(values,residuals,candidates,requested,zero_tol,count_at)
    length(values)==candidates || return "incomplete candidate set"
    maximum(residuals) <= 1e-10 || return "candidate residual"
    ordered=sort(values)
    first(ordered)>zero_tol || return "near-zero mode"
    for i in 2:requested+1
        ordered[i]-ordered[i-1] > max(1e-5*ordered[i],zero_tol) || return "clustered modes"
    end
    highest=ordered[requested]
    bound=highest+max(abs(highest)*1e-6,zero_tol)
    count_at(bound) === requested || return "missing or inconsistent inertia certificate"
    nothing
end

# KrylovKit reports convergence when an extraction finishes. During a long
# extraction report actual operator work, never invent an iteration count or
# percentage from the number of requested modes. The wrapper leaves the
# operator and its returned values unchanged.
function _sol103_run_eigsolve(operator, initial, requested, selector;
        progress_label="Modal eigenvalue extraction", progress_interval_seconds=10.0,
        kwargs...)
    started = time_ns()
    last_report = Ref(started)
    applications = Ref(0)
    _sol103_progress("extraction", progress_label, "started";
        requested=requested, operator_applications=0, elapsed_seconds=0.0)
    log_msg("[MODES] $progress_label: requesting $requested candidate modes; searching the modal subspace...")
    function measured_operator(x)
        result = operator(x)
        applications[] += 1
        current = time_ns()
        if (current - last_report[]) / 1.0e9 >= progress_interval_seconds
            elapsed = (current - started) / 1.0e9
            _sol103_progress("extraction", progress_label, "running";
                requested=requested, operator_applications=applications[],
                elapsed_seconds=elapsed)
            log_msg("[MODES] $progress_label: $(applications[]) operator applications in $(round(Int, elapsed)) s; convergence is checked by the eigensolver before modes are accepted")
            last_report[] = current
        end
        return result
    end
    values, vectors, info = eigsolve(measured_operator, initial, requested, selector; kwargs...)
    elapsed = (time_ns() - started) / 1.0e9
    residual = info.normres isa Number ? info.normres : maximum(info.normres; init=0.0)
    _sol103_progress("extraction", progress_label, "completed";
        requested=requested, operator_applications=applications[], elapsed_seconds=elapsed,
        iteration=info.numiter, converged=info.converged,
        residual=isfinite(residual) ? residual : nothing, residual_kind="transformed")
    log_msg("[MODES] $progress_label finished in $(round(Int, elapsed)) s: $(info.converged) converged candidates, $(info.numiter) iterations, $(applications[]) operator applications; verifying original-pencil residuals and independent modes next")
    return values, vectors, info
end

function _sol103_shifted_factorization(K_ff, M_ff, mass_tol, stiff_tol, eigrl_v2;
        shift_fraction::Float64=1.0e-3)
    isfinite(shift_fraction) && shift_fraction > 0.0 || throw(ArgumentError(
        "SOL103 positive mass shift fraction must be finite and positive"))
    for (operator,label) in ((K_ff,"elastic stiffness"),(M_ff,"mass"))
        values = operator isa SparseMatrixCSC ? nonzeros(operator) : operator
        all(isfinite,values) || throw(ArgumentError(
            "SOL103 $label matrix contains non-finite entries; inspect the element/property data and assembly before eigenvalue extraction"))
    end
    kdiag = abs.(diag(K_ff))
    mdiag = abs.(diag(M_ff))
    ratios = Float64[]
    for i in eachindex(kdiag, mdiag)
        if kdiag[i] > stiff_tol && mdiag[i] > mass_tol
            ratio = kdiag[i] / mdiag[i]
            isfinite(ratio) && ratio > 0.0 && push!(ratios, ratio)
        end
    end

    diagonal_reference = isempty(ratios) ? 1.0 : median(ratios)
    band_reference = eigrl_v2 > 0.0 ? (2pi * eigrl_v2)^2 : Inf
    # When EIGRL provides an upper frequency, scale the transformed spectrum
    # against that requested band directly.  Using a smaller local diagonal
    # ratio can push upper-band Ritz values too close to zero for KrylovKit's
    # absolute residual tolerance.
    # Treat an upper bound many decades above the assembled diagonal scale as
    # an effectively unbounded sentinel (common in small verification decks).
    sensible_band = isfinite(band_reference) &&
        band_reference <= 1.0e6 * max(diagonal_reference, 1.0)
    lambda_reference = sensible_band ? band_reference : diagonal_reference
    if !(isfinite(lambda_reference) && lambda_reference > 0.0)
        lambda_reference = 1.0
    end

    max_kdiag = maximum(kdiag; init=0.0)
    max_mdiag = maximum(mdiag; init=0.0)
    max_mdiag > 0.0 || error("SOL103 positive mass shift unavailable: mass diagonal is zero")
    numerical_floor = 256.0 * eps(Float64) * (max_kdiag / max_mdiag)
    alpha0 = max(shift_fraction * lambda_reference, numerical_floor, eps(Float64))
    isfinite(alpha0) || throw(ArgumentError(
        "SOL103 mass-shift scale is non-finite; the stiffness/mass scale exceeds floating-point range. No sparse matrix scaling was attempted."))
    attempts = Any[]

    for exponent in 0:2
        alpha = alpha0 * 10.0^exponent
        A = K_ff + alpha * M_ff
        issymmetric(A) || (A = 0.5 * (A + A'))
        started = time_ns()
        _sol103_progress("factorization", "Shifted sparse Cholesky", "started";
            shift=alpha, attempt=exponent + 1, elapsed_seconds=0.0)
        log_msg("[MODES] Factoring shifted stiffness K + alpha*M: sparse Cholesky attempt $(exponent + 1), alpha=$alpha, $(size(A, 1)) DOFs; sparse factorization may take time without iteration messages")
        try
            factor = _timed_factorization(cholesky,Symmetric(A); check=true)
            elapsed = (time_ns() - started) / 1.0e9
            _sol103_progress("factorization", "Shifted sparse Cholesky", "completed";
                shift=alpha, attempt=exponent + 1, elapsed_seconds=elapsed)
            log_msg("[MODES] Shifted sparse Cholesky factorization completed in $(round(Int, elapsed)) s")
            push!(attempts, Dict{String,Any}(
                "alpha" => alpha,
                "status" => "succeeded",
                "factor_backend" => "positive_mass_shift_cholesky",
            ))
            return factor, alpha, lambda_reference, numerical_floor, attempts
        catch err
            (err isa OutOfMemoryError || err isa InterruptException) && rethrow()
            log_msg("[MODES] Shifted sparse Cholesky attempt $(exponent + 1) failed after $(round(Int, (time_ns() - started) / 1.0e9)) s; trying the next admissible factorization")
            push!(attempts, Dict{String,Any}(
                "alpha" => alpha,
                "status" => "failed",
                "error" => sprint(showerror, err),
            ))
        end
    end

    # A regular symmetric pencil may have indefinite stiffness in its
    # massless coordinates. No positive mass shift can make those directions
    # positive definite. Sparse LU still represents the *same* full pencil;
    # its nonsymmetric shift-invert operator must use Arnoldi, not the
    # Cholesky-only symmetric square-root transform below. A genuine joint
    # K/M nullspace remains singular and is not regularized here.
    alpha = alpha0
    A = K_ff + alpha * M_ff
    issymmetric(A) || (A = 0.5 * (A + A'))
    started = time_ns()
    _sol103_progress("factorization", "Shifted sparse LU", "started";
        shift=alpha, elapsed_seconds=0.0)
    log_msg("[MODES] Factoring shifted stiffness with sparse LU for an indefinite pencil; $(size(A, 1)) DOFs")
    try
        factor = _timed_factorization(lu, A; check=true)
        elapsed = (time_ns() - started) / 1.0e9
        _sol103_progress("factorization", "Shifted sparse LU", "completed";
            shift=alpha, elapsed_seconds=elapsed)
        log_msg("[MODES] Shifted sparse LU factorization completed in $(round(Int, elapsed)) s")
        push!(attempts, Dict{String,Any}(
            "alpha" => alpha,
            "status" => "succeeded",
            "factor_backend" => "positive_mass_shift_lu",
        ))
        return factor, alpha, lambda_reference, numerical_floor, attempts
    catch err
        (err isa OutOfMemoryError || err isa InterruptException) && rethrow()
        push!(attempts, Dict{String,Any}(
            "alpha" => alpha,
            "status" => "failed",
            "factor_backend" => "positive_mass_shift_lu",
            "error" => sprint(showerror, err),
        ))
    end
    error("SOL103 could not factor the unchanged K + alpha*M pencil using positive-shift Cholesky or sparse LU; the pencil may have a joint K/M nullspace")
end

# Roundoff scale of the quadratic form v'Mv. The absolute products retain
# physical units and are invariant under diagonal changes of DOF coordinates.
# Sparse traversal avoids materializing a second mass matrix.
function _sol103_mass_quadratic_roundoff(M,v)
    n=length(v)
    size(M)==(n,n) || throw(DimensionMismatch("Mass quadratic form dimensions differ"))
    scale=0.0
    if M isa SparseMatrixCSC
        rows=rowvals(M);values=nonzeros(M)
        for j in 1:n
            column=0.0
            for p in nzrange(M,j)
                column+=abs(v[rows[p]])*abs(values[p])
            end
            scale+=abs(v[j])*column
        end
    else
        for j in 1:n
            column=0.0
            for i in 1:n
                column+=abs(v[i])*abs(M[i,j])
            end
            scale+=abs(v[j])*column
        end
    end
    # Standard gamma bound for matrix-vector accumulation followed by a dot
    # product; no dimensional absolute floor or external result is involved.
    neps=(2n+2)*eps(Float64)
    return neps<1.0 ? (neps/(1.0-neps))*scale : Inf
end

# Numerical mass rank for bounded pencils, after diagonal congruence removes
# physical coordinate units. This finds massless linear combinations even
# when rigid offsets or coordinate rotations leave every diagonal nonzero.
function _sol103_small_mass_signature(M; max_dof::Int=600)
    n=size(M,1)
    size(M,2)==n || throw(DimensionMismatch("Modal mass matrix must be square"))
    n<=max(max_dof,0) || return (status=:outside_bound,rank=nothing,nullity=nothing,tolerance=nothing,minimum_eigenvalue=nothing)
    all(isfinite,M) || return (status=:nonfinite,rank=nothing,nullity=nothing,tolerance=nothing,minimum_eigenvalue=nothing)
    n==0 && return (status=:positive_semidefinite,rank=0,nullity=0,tolerance=0.0,minimum_eigenvalue=0.0)
    d=diag(M)
    any(<(0.0),d) && return (status=:indefinite,rank=nothing,nullity=nothing,tolerance=nothing,minimum_eigenvalue=nothing)
    scales=[v>0 ? inv(sqrt(v)) : 1.0 for v in d]
    H=Matrix{Float64}(M)
    for j in 1:n,i in 1:n
        H[i,j]=(H[i,j]*scales[i])*scales[j]
    end
    all(isfinite,H) || return (status=:nonfinite,rank=nothing,nullity=nothing,tolerance=nothing,minimum_eigenvalue=nothing)
    values=eigvals(Symmetric(H))
    # A dimension-scaled floating-point backward-error bound, independent of
    # the requested frequencies and of any external solver's result values.
    tolerance=n*eps(Float64)*maximum(abs,values;init=0.0)
    minimum(values)<-tolerance && return (status=:indefinite,rank=nothing,nullity=nothing,tolerance=tolerance,minimum_eigenvalue=minimum(values))
    mass_rank=count(>(tolerance),values)
    return (status=:positive_semidefinite,rank=mass_rank,nullity=n-mass_rank,tolerance=tolerance,minimum_eigenvalue=minimum(values))
end

function _sol103_dense_spectrum_resolution(vals,lambda_reference)
    scale=maximum((abs(Float64(x)) for x in vals if isfinite(x));init=1.0)
    zero_tolerance=512eps(Float64)*max(Float64(lambda_reference),1.0)
    spectral_error_bound=512eps(Float64)*max(scale,1.0)
    # Tiny positive mass coordinates can make the largest dense root enormous.
    # Its roundoff scale is evidence that the low spectrum is unresolved, not
    # permission to relabel sizeable negative roots as rigid-body zero modes.
    unresolved_negative=any(x->isfinite(x)&&
        -spectral_error_bound<=x < -zero_tolerance,vals)
    (;zero_tolerance,spectral_error_bound,unresolved_negative)
end

function _sol103_exact_zero_column(A, i)
    if A isa SparseMatrixCSC
        return all(p -> iszero(nonzeros(A)[p]), nzrange(A, i))
    end
    return all(iszero, view(A, :, i))
end

@solver_stage "eigensolve" "Modal eigenvalue solution" function solve_modes(K, M, ndof, model, id_map, X, spc_id, node_R, num_modes;
                     rbe3_map=Dict{Int,Vector{Tuple{Int,Float64}}}(),
                     max_elem_stiff=0.0, orig_diag=Float64[],
                     eigrl_v1::Float64=0.0, eigrl_v2::Float64=0.0,
                     eigrl_norm::AbstractString="MASS",
                     eigen_cache=nothing,
                     return_diagnostics::Bool=false)

    log_msg("[MODES] Computing free DOFs...")
    allow_factorization_autospc = solver_env_bool(
        "JFEM_SOL103_FACTORIZATION_AUTOSPC", false)
    eigen_ctx, eigen_cache_hit = prepare_eigen_solve_context(
        K, ndof, model, id_map, spc_id, rbe3_map; eigen_cache=eigen_cache,
        allow_factorization_autospc=allow_factorization_autospc)
    free_dofs = eigen_ctx.free_dofs
    fixed_dofs = eigen_ctx.fixed_dofs
    bc_diagnostics = eigen_ctx.bc_diagnostics
    n_free = length(free_dofs)
    log_msg("[MODES] Free DOFs: $n_free, Fixed DOFs: $(length(fixed_dofs))")
    if eigen_cache_hit
        log_msg("[MODES] Reusing eigen BC partition cache: Fixed DOFs=$(length(fixed_dofs)), Free DOFs=$n_free")
    end
    diagnostics = Dict{String,Any}(
        "bc_partition" => deepcopy(bc_diagnostics),
        "requested_modes" => num_modes,
        "requested_modes_internal" => 0,
        "free_dofs" => n_free,
        "fixed_dofs" => length(fixed_dofs),
        "eigrl_range" => Dict("v1" => eigrl_v1, "v2" => eigrl_v2),
        "eigrl_norm" => uppercase(strip(eigrl_norm)),
        "eigen_cache" => Dict{String,Any}(
            "enabled" => eigen_cache !== nothing,
            "cache_hit" => eigen_cache_hit,
            "factorization_cache_hit" => false,
        ),
        "solver_backend" => "unsolved",
        "solver_attempts" => Any[],
        "returned_modes" => 0,
        "factorization_autospc_allowed" => allow_factorization_autospc,
    )

    K_ff = eigen_ctx.K_ff
    M_ff = M[free_dofs, free_dofs]
    M_ff = 0.5 * (M_ff + M_ff')

    # Reference's SOL 103 READ/Lanczos path can work with massless-but-stiff
    # coordinates (for example shell bending rotations): they remain in KXX,
    # while MXX is singular. Only genuinely unsupported massless coordinates
    # should be removed. The remaining singular-M cases are sent to the
    # shift-invert solver below, which applies the positive-mass shifted pencil
    # without requiring M to be positive definite.
    mass_diag = abs.(diag(M_ff))
    mass_scale = isempty(mass_diag) ? 0.0 : maximum(mass_diag)
    mass_tol = mass_scale * 1.0e-12
    stiff_diag = abs.(diag(K_ff))
    stiff_scale = isempty(stiff_diag) ? 0.0 : maximum(stiff_diag)
    stiff_tol = stiff_scale * 1.0e-12
    massless_idx = findall(<=(mass_tol), mass_diag)
    # 2026-08-05: drop ONLY massless coordinates that are also stiffness-free
    # (true mechanisms). The former unconditional `component == 6` clause was
    # a shell-drilling-era heuristic that SPC'd every massless r3; on a bar
    # along x, r3 is a genuine bending rotation with real stiffness, and
    # constraining it locked the t2 bending plane (CBAR modal probe modes
    # 29159/169952 instead of the reference's 2582.69/68528.4 pair). The
    # reference retains massless-but-stiff coordinates; so does the
    # shift-invert path below. Some unstabilized shell-drilling combinations
    # can still leave a joint K/M nullspace; the shifted-factorization
    # diagnostic reports that profile mismatch instead of deleting physical
    # free-body modes through a full-K factorization AUTOSPC pass.
    # Zero diagonal implies a zero row only for positive-semidefinite K.
    # An indefinite but regular pencil can have a coupled massless coordinate
    # with K_ii=0; fixing it changes its finite spectrum. Check the actual
    # stiffness column before classifying a coordinate as unsupported.
    # Physical rotational stiffness may be arbitrarily small after a change of
    # length units. Only an exact joint-zero K/M column is an absent coordinate.
    drop_mass_idx = [i for i in massless_idx if
        _sol103_exact_zero_column(K_ff, i) && _sol103_exact_zero_column(M_ff, i)]
    diagnostics["massless_coordinate_removal_policy"] = "exact_joint_zero_K_M_columns"
    keep_mass_idx = isempty(drop_mass_idx) ? collect(1:n_free) : setdiff(collect(1:n_free), drop_mass_idx)
    mass_filter_removed = length(drop_mass_idx)
    if mass_filter_removed > 0
        removed_dofs = free_dofs[drop_mass_idx]
        free_dofs = free_dofs[keep_mass_idx]
        fixed_dofs = vcat(fixed_dofs, removed_dofs)
        K_ff = K_ff[keep_mass_idx, keep_mass_idx]
        M_ff = M_ff[keep_mass_idx, keep_mass_idx]
        n_free = length(free_dofs)
        diagnostics["free_dofs"] = n_free
        diagnostics["fixed_dofs"] = length(fixed_dofs)
        diagnostics["massless_free_dofs_removed"] = mass_filter_removed
        diagnostics["massless_free_dof_tolerance"] = mass_tol
        diagnostics["massless_zero_stiffness_dof_tolerance"] = 0.0
        log_msg("[MODES] AUTOSPC massless zero-stiffness filter removed $mass_filter_removed DOFs (exact joint-zero K/M columns)")
        if n_free == 0
            log_msg("[MODES] ERROR: No dynamic DOFs remain after massless-DOF filtering")
            diagnostics["solver_backend"] = "failed"
            return return_diagnostics ? (Float64[], Float64[], zeros(ndof, 0), diagnostics) : (Float64[], Float64[], zeros(ndof, 0))
        end
    else
        diagnostics["massless_free_dofs_removed"] = 0
        diagnostics["massless_free_dof_tolerance"] = mass_tol
        diagnostics["massless_zero_stiffness_dof_tolerance"] = 0.0
    end
    mass_diag = abs.(diag(M_ff))
    stiff_diag = abs.(diag(K_ff))
    singular_mass = any(<=(mass_tol), mass_diag)
    singular_mass_retained = count(<=(mass_tol), mass_diag)
    mass_signature = _sol103_small_mass_signature(M_ff;
        max_dof=max(solver_env_int("JFEM_SOL103_MASS_RANK_MAX_DOF",600),0))
    bounded_mass_rank = mass_signature.status===:positive_semidefinite ? mass_signature.rank : nothing
    singular_mass |= bounded_mass_rank!==nothing && bounded_mass_rank<n_free
    diagnostics["mass_spectrum_classification"] = Dict{String,Any}(
        "status"=>string(mass_signature.status),"rank"=>mass_signature.rank,
        "nullity"=>mass_signature.nullity,"scaled_tolerance"=>mass_signature.tolerance,
        "minimum_scaled_eigenvalue"=>mass_signature.minimum_eigenvalue,
        "policy"=>"Diagonal-congruence PSD rank within a bounded floating-point resolution")
    diagnostics["singular_mass_coordinates_retained"] = singular_mass_retained
    if bounded_mass_rank===0
        diagnostics["solver_backend"]="no_finite_mass"
        diagnostics["returned_modes"]=0
        diagnostics["failure_reason"]="The retained modal mass matrix has no positive mass directions; no finite natural modes exist."
        log_msg("[MODES] No positive mass directions remain; returning no finite natural modes")
        return return_diagnostics ? (Float64[],Float64[],zeros(ndof,0),diagnostics) : (Float64[],Float64[],zeros(ndof,0))
    end
    if singular_mass
        log_msg("[MODES] Retaining $singular_mass_retained massless stiff DOFs for shift-invert modal solve")
    end

    # All remaining dynamic DOFs can carry modes after SPC/AUTOSPC filtering.
    # The old n_free-2 cap hid valid roots in small verification decks such as
    # two-DOF rod chains, while doing nothing useful for production-size models.
    num_modes_request = min(max(num_modes * 3, 1), n_free)
    diagnostics["requested_modes_internal"] = num_modes_request

    log_msg("[MODES] Solving eigenvalue problem ($num_modes modes, $n_free DOFs)...")

    local eigenvalues, eigenvectors
    solved = false

    # Strategy 1: Dense eigensolver for small/medium systems
    dense_max_dof = _sol103_dense_max_dof()
    diagnostics["dense_max_dof"] = dense_max_dof
    if n_free <= dense_max_dof && !singular_mass
        push!(diagnostics["solver_attempts"], Dict("name" => "dense_symmetric_definite", "status" => "attempted"))
        try
            log_msg("[MODES] Using dense symmetric-definite eigensolver ($n_free DOFs)...")
            Kd = Matrix(K_ff); Md = Matrix(M_ff)
            vals, vecs = eigen(Symmetric(Kd), Symmetric(Md))
            # Filter: positive real eigenvalues (ω²)
            finite_abs = [abs(Float64(x)) for x in vals if isfinite(x)]
            spectral_scale = maximum(finite_abs; init=1.0)
            diagonal_ratios = Float64[]
            for i in 1:length(mass_diag)
                if mass_diag[i] > mass_tol && stiff_diag[i] > stiff_tol
                    ratio = stiff_diag[i] / mass_diag[i]
                    isfinite(ratio) && ratio > 0.0 && push!(diagonal_ratios, ratio)
                end
            end
            lambda_reference = isempty(diagonal_ratios) ? spectral_scale : median(diagonal_ratios)
            resolution=_sol103_dense_spectrum_resolution(vals,lambda_reference)
            diagnostics["dense_spectrum_resolution"]=Dict(
                "local_zero_tolerance"=>resolution.zero_tolerance,
                "spectral_error_bound"=>resolution.spectral_error_bound,
                "unresolved_negative_roots"=>resolution.unresolved_negative)
            resolution.unresolved_negative && throw(ArgumentError(
                "Dense modal spectrum is unresolved at its global roundoff scale; " *
                "retrying with shift-invert instead of converting negative roots to zero"))
            zero_tol = resolution.zero_tolerance
            valid = findall(x -> isfinite(x) && x >= -zero_tol, vals)
            if !isempty(valid)
                # The dense solve has already computed the whole spectrum.
                # Keep it through the EIGRL range filter so a positive V1 can
                # skip any number of lower roots; trim to ND only afterward.
                n_out = length(valid)
                eigenvalues = Float64[max(Float64(vals[i]), 0.0) for i in valid[1:n_out]]
                eigenvectors = vecs[:, valid[1:n_out]]
                solved = true
                diagnostics["solver_backend"] = "dense_symmetric_definite"
                diagnostics["near_zero_eigenvalue_tolerance"] = zero_tol
                diagnostics["negative_eigenvalues_rejected"] =
                    count(x -> isfinite(x) && x < -zero_tol, vals)
                diagnostics["solver_attempts"][end] = Dict("name" => "dense_symmetric_definite", "status" => "succeeded", "returned_modes" => n_out)
                log_msg("[MODES] Dense eigensolver converged ($n_out modes)")
            end
        catch e
            diagnostics["solver_attempts"][end] = Dict("name" => "dense_symmetric_definite", "status" => "failed", "error" => sprint(showerror, e))
            log_msg("[MODES] Dense eigensolver failed: $e")
        end
    elseif n_free <= dense_max_dof
        push!(diagnostics["solver_attempts"], Dict("name" => "dense_symmetric_definite", "status" => "skipped", "reason" => "singular_mass"))
    end

    # Strategy 2: nullspace-preserving shift-invert.  First retain the former
    # zero-shift path verbatim when K is SPD.  If K is positive semidefinite
    # (the normal free-free case), factor K + alpha*M and solve the equivalent
    # bounded operator alpha*(K + alpha*M)^-1*M.  Its rigid-body eigenvalues
    # are one, so an absolute Krylov residual tolerance remains meaningful.
    if !solved
        push!(diagnostics["solver_attempts"], Dict(
            "name" => "nullspace_preserving_shift_invert",
            "status" => "attempted",
        ))
        try
            K_factor = nothing
            factor_cache_hit = false
            factor_backend = "cholesky"
            # On large models with concentrated inertia, diagonal K/M ratios
            # measure local stiffness rather than the lowest global modes.
            # An excessive shift clusters all requested transformed roots at
            # one. Use a smaller positive shift for this bounded exact-support
            # case; factorization, original-pencil residual and completeness
            # checks remain unchanged. This changes only spectral conditioning.
            mass_support_candidate = n_free >= 10000 && eigrl_v2 <= 0.0 ?
                _sol103_mass_support(M_ff;
                    max_support=max(solver_env_int("JFEM_SOL103_MASS_SUPPORT_MAX_DOF",4096),0)) : nothing
            shift_fraction = mass_support_candidate !== nothing && mass_support_candidate.eligible ?
                solver_env_float("JFEM_SOL103_MASS_SUPPORT_SHIFT_FRACTION",1.0e-6) : 1.0e-3

            # Sparse Cholesky can numerically accept a semidefinite free-body K,
            # so success is not a reliable nullspace test.  Use the exact
            # positive-mass transform for every iterative SOL103 by default;
            # retain zero shift only as an explicit compatibility escape hatch.
            if solver_env_bool("JFEM_SOL103_ZERO_SHIFT_COMPAT", false)
                if mass_filter_removed == 0 &&
                   eigen_ctx.factor !== nothing &&
                   eigen_ctx.factor_backend == "cholesky"
                    K_factor = eigen_ctx.factor
                    factor_cache_hit = true
                else
                    try
                        K_factor = _timed_factorization(cholesky,Symmetric(K_ff); check=true)
                        if mass_filter_removed == 0
                            eigen_ctx.factor = K_factor
                            eigen_ctx.factor_backend = "cholesky"
                        end
                    catch err
                        if !(err isa LinearAlgebra.PosDefException ||
                             err isa LinearAlgebra.SingularException ||
                             err isa LinearAlgebra.ZeroPivotException)
                            rethrow(err)
                        end
                        K_factor = nothing
                    end
                end
            end

            shifted = K_factor === nothing
            alpha = 0.0
            shift_floor = 0.0
            shift_attempts = Any[]
            diagonal_ratios = Float64[]
            for i in eachindex(stiff_diag, mass_diag)
                if stiff_diag[i] > stiff_tol && mass_diag[i] > mass_tol
                    ratio = stiff_diag[i] / mass_diag[i]
                    isfinite(ratio) && ratio > 0.0 && push!(diagonal_ratios, ratio)
                end
            end
            lambda_reference = isempty(diagonal_ratios) ? 1.0 : median(diagonal_ratios)

            if shifted
                K_factor, alpha, lambda_reference, shift_floor, shift_attempts =
                    _sol103_shifted_factorization(
                        K_ff, M_ff, mass_tol, stiff_tol, eigrl_v2;shift_fraction)
                factor_backend = get(last(shift_attempts), "factor_backend", "positive_mass_shift_cholesky")
                log_msg("[MODES] Free/nullspace partition detected; using positive mass shift alpha=$alpha (reference lambda=$lambda_reference)")
            elseif factor_cache_hit
                log_msg("[MODES] Reusing zero-shift SOL103 Cholesky factorization")
            else
                log_msg("[MODES] Zero-shift SOL103 Cholesky factorization succeeded")
            end

            diagnostics["eigen_cache"]["factorization_cache_hit"] = factor_cache_hit
            diagnostics["eigen_cache"]["factor_backend"] = factor_backend
            diagnostics["positive_mass_shift"] = Dict{String,Any}(
                "used" => shifted,
                "alpha" => alpha,
                "lambda_reference" => lambda_reference,
                "numerical_floor" => shift_floor,
                "shift_fraction" => shift_fraction,
                "attempts" => shift_attempts,
            )

            block_size = min(
                max(solver_env_int("JFEM_SOL103_BLOCK_SIZE", 6), 1),
                max(n_free - 1, 1),
            )
            # A zero-shift transform returns the globally lowest roots.  Count
            # those below a positive V1 so the Krylov request is large enough
            # to pass them and still recover ND roots inside [V1,V2].
            sturm_reuse_modal = Base.RefValue{Any}(nothing)
            mass_neg = -M_ff
            indefinite_shift = factor_backend == "positive_mass_shift_lu"
            mass_support = shifted && !indefinite_shift ?
                (mass_support_candidate === nothing ?
                    _sol103_mass_support(M_ff;
                        max_support=max(solver_env_int("JFEM_SOL103_MASS_SUPPORT_MAX_DOF",4096),0)) :
                    mass_support_candidate) :
                (; eligible=false, reason="requires_positive_shift_cholesky")
            diagnostics["mass_support_reduction"] = Dict{String,Any}(
                "used"=>mass_support.eligible, "reason"=>mass_support.reason,
                "full_dofs"=>n_free,
                "supported_dofs"=>get(mass_support,:support_size,nothing),
                "policy"=>"Exact nonzero mass support; full shifted stiffness solves; no static condensation or mass truncation")
            if mass_support.eligible
                bounded_mass_rank = mass_support.support_size
                log_msg("[MODES] Exact mass-support extraction: $(mass_support.support_size) iterative coordinates instead of $n_free; all stiffness coordinates retained in every solve")
            end
            sturm_origin_parameter = -512.0 * eps(Float64) * max(lambda_reference, abs(alpha), 1.0)
            modal_inertia_cache = Dict{Float64,Int}()
            function modal_inertia_count(parameter, label; try_positive_definite=false)
                if haskey(modal_inertia_cache,parameter)
                    log_msg("[MODES] $label: reusing unchanged-pencil inertia certificate at omega^2=$parameter")
                    return modal_inertia_cache[parameter]
                end
                started = time_ns()
                _sol103_progress("inertia", label, "started";
                    omega_squared=parameter, elapsed_seconds=0.0)
                log_msg("[MODES] $label: counting spectrum roots using sparse inertia at omega^2=$parameter; this is a completeness check, not modal extraction")
                count_at_parameter = nothing
                if try_positive_definite
                    # A successful, checked Cholesky of this exact shifted
                    # matrix certifies zero negative pivots at the origin.
                    # Do not add regularization or change the inertia shift.
                    # Indefinite/singular origins retain the general LDL path.
                    try
                        origin_matrix = K_ff + parameter * mass_neg
                        _timed_factorization(cholesky, Symmetric(origin_matrix); check=true)
                        count_at_parameter = 0
                    catch err
                        (err isa LinearAlgebra.PosDefException ||
                         err isa LinearAlgebra.SingularException ||
                         err isa LinearAlgebra.ZeroPivotException) || rethrow()
                    end
                end
                if count_at_parameter === nothing
                    count_at_parameter = _buckling_sturm_count(
                        K_ff, mass_neg, parameter; reuse=sturm_reuse_modal)
                end
                elapsed = (time_ns() - started) / 1.0e9
                _sol103_progress("inertia", label, "completed";
                    omega_squared=parameter, negative_pivots=count_at_parameter,
                    elapsed_seconds=elapsed)
                log_msg("[MODES] $label finished in $(round(Int, elapsed)) s: " *
                    (count_at_parameter === nothing ? "inertia certificate unavailable" : "$count_at_parameter negative pivots"))
                count_at_parameter === nothing || (modal_inertia_cache[parameter] = count_at_parameter)
                return count_at_parameter
            end
            # For an indefinite pencil, inertia(K-lambda*M) contains the
            # negative stiffness of massless coordinates and negative finite
            # roots as a constant offset. Count a finite nonnegative interval
            # by subtracting its lower inertia, never by assuming it is zero.
            sturm_origin = shifted ? modal_inertia_count(
                sturm_origin_parameter, "Modal inertia origin";
                try_positive_definite=true) : 0
            nonnegative_inertia_count(bound) = begin
                count_at_bound = modal_inertia_count(bound, "Modal interval completeness")
                count_at_bound === nothing || sturm_origin === nothing || count_at_bound < sturm_origin ? nothing :
                    count_at_bound - sturm_origin
            end
            diagnostics["inertia_origin"] = Dict{String,Any}(
                "used" => shifted,
                "lambda" => sturm_origin_parameter,
                "negative_pivots" => sturm_origin,
            )
            eigrl_lambda_lower, eigrl_lambda_upper =
                _sol103_eigrl_lambda_bounds(eigrl_v1, eigrl_v2)
            diagnostics["eigrl_lambda_bounds"] = Dict{String,Any}(
                "lower" => eigrl_lambda_lower,
                "upper" => eigrl_lambda_upper,
            )
            lower_mode_count = if eigrl_v1 > 0.0
                nonnegative_inertia_count(eigrl_lambda_lower)
            else
                0
            end
            upper_mode_count = if eigrl_v2 > 0.0
                nonnegative_inertia_count(eigrl_lambda_upper)
            else
                nothing
            end
            band_mode_count = if upper_mode_count === nothing
                nothing
            elseif lower_mode_count === nothing
                upper_mode_count
            else
                max(upper_mode_count - lower_mode_count, 0)
            end
            if eigrl_v1 > 0.0 && lower_mode_count === nothing
                log_msg("[MODES] WARNING: Could not certify the number of roots below EIGRL V1; retaining conservative modal oversampling")
            end

            in_band_target = band_mode_count === nothing ?
                num_modes : min(num_modes, band_mode_count)
            global_mode_target = if lower_mode_count === nothing
                num_modes_request
            else
                lower_mode_count + in_band_target
            end
            # A singular mass pencil can contain infinite roots. For a bounded
            # PSD mass spectrum with a positive shifted factor and no negative
            # finite roots, require its numerical rank at most. Otherwise retain
            # interval-inertia completeness policy.
            strict_mode_target = if bounded_mass_rank!==nothing && !indefinite_shift &&
               sturm_origin===0 && upper_mode_count===nothing
                min(global_mode_target,bounded_mass_rank)
            elseif singular_mass && upper_mode_count === nothing
                0
            elseif lower_mode_count === nothing && upper_mode_count !== nothing
                min(num_modes_request, upper_mode_count, n_free)
            else
                min(global_mode_target, n_free)
            end
            request_mode_target = min(global_mode_target, n_free,
                bounded_mass_rank===nothing ? n_free : bounded_mass_rank)
            retry_mode_target = request_mode_target
            num_modes_request = min(max(
                request_mode_target > 0 ? request_mode_target : 1, 1), n_free)
            diagnostics["requested_modes_internal"] = num_modes_request
            diagnostics["eigenvalues_below_eigrl_v1"] = lower_mode_count
            diagnostics["eigenvalues_below_eigrl_v2"] = upper_mode_count
            diagnostics["eigenvalues_in_eigrl_band"] = band_mode_count

            krylov_target = num_modes_request
            nev = min(krylov_target + block_size, n_free)
            kd = min(max(2 * nev + 4 * block_size, 30), n_free)
            diagnostics["krylov_requested_modes"] = nev
            diagnostics["krylov_dimension"] = kd
            krylov_tol = max(solver_env_float("JFEM_SOL103_KRYLOV_TOL", 1.0e-10), eps(Float64))
            krylov_maxiter = max(solver_env_int("JFEM_SOL103_KRYLOV_MAXITER", 500), 1)
            zero_tol = 512.0 * eps(Float64) * max(lambda_reference, abs(alpha), 1.0)
            residual_tol = max(solver_env_float("JFEM_SOL103_EIGEN_RESIDUAL_TOL", 1.0e-6), eps(Float64))
            innovation_tol = max(solver_env_float("JFEM_SOL103_SUBSPACE_INNOVATION_TOL", 1.0e-8), eps(Float64))
            k_scale = maximum(stiff_diag; init=1.0)
            m_scale = maximum(mass_diag; init=1.0)

            # A positive shifted Cholesky factor and zero negative inertia
            # certify the regular PSD pencil eligible for a quadratic-form
            # evaluation bound. Higher-index/indefinite pencils need the
            # directional mass floor to exclude approximate infinite modes.
            certified_psd_mass_floor = bounded_mass_rank!==nothing &&
                factor_backend=="positive_mass_shift_cholesky" && sturm_origin===0
            scale_relative_mass_floor = bounded_mass_rank!==nothing && !certified_psd_mass_floor
            psd_mass_scale = maximum(mass_diag; init=0.0)
            diagnostics["quadratic_mass_floor_active"] = certified_psd_mass_floor
            diagnostics["scale_relative_mass_floor_active"] = scale_relative_mass_floor
            diagnostics["mass_acceptance_metric"] = certified_psd_mass_floor ?
                "quadratic_form_roundoff_gamma_2n_plus_2_certified_psd_pencil" :
                scale_relative_mass_floor ? "relative_diagonal_mass_floor_certified_psd_mass" :
                "legacy_unclassified_or_indefinite_pencil_policy"
            accepted_lambdas = Float64[]
            accepted_vecs = Vector{Float64}[]
            accepted_mvecs = Vector{Float64}[]
            accepted_residuals = Float64[]
            rejected_negative = Ref(0)
            rejected_residual = Ref(0)
            rejected_massless = Ref(0)
            rejected_duplicate = Ref(0)
            negative_finite_lambdas = Float64[]
            negative_finite_residuals = Float64[]

            function accept_mode!(lambda_seed, vector_seed)
                isfinite(lambda_seed) || return false
                v = Float64.(real.(vector_seed))
                mv = Vector{Float64}(M_ff * v)
                mass_norm = dot(v, mv)
                mass_floor = if certified_psd_mass_floor
                    _sol103_mass_quadratic_roundoff(M_ff,v)
                elseif scale_relative_mass_floor
                    # Preserve directional exclusion but make it homogeneous
                    # under common scaling of a certified PSD mass matrix.
                    256.0 * eps(Float64) * psd_mass_scale * dot(v, v)
                else
                    max(256.0 * eps(Float64) * m_scale * dot(v, v), 1.0e-30)
                end
                if !(isfinite(mass_norm) && mass_norm > mass_floor)
                    rejected_massless[] += 1
                    return false
                end
                scale = inv(sqrt(mass_norm))
                v .*= scale
                mv .*= scale

                # MGS2 against the whole accepted finite-mode subspace.  This
                # retains genuine repeated eigenvectors while rejecting a
                # rotated duplicate basis returned by another Arnoldi start.
                for _ in 1:2
                    for j in eachindex(accepted_vecs)
                        coefficient = dot(accepted_vecs[j], mv)
                        v .-= coefficient .* accepted_vecs[j]
                        mv .-= coefficient .* accepted_mvecs[j]
                    end
                end
                innovation = dot(v, mv)
                if !(isfinite(innovation) && innovation > innovation_tol)
                    rejected_duplicate[] += 1
                    return false
                end
                innovation_scale = inv(sqrt(innovation))
                v .*= innovation_scale
                mv .*= innovation_scale

                kv = Vector{Float64}(K_ff * v)
                lambda_value = shifted ? dot(v, kv) : Float64(lambda_seed)
                if -zero_tol <= lambda_value < 0.0
                    lambda_value = 0.0
                elseif lambda_value < -zero_tol
                    rejected_negative[] += 1
                    negative_residual = norm(kv - lambda_value .* mv) /
                        max((k_scale + abs(lambda_value) * m_scale) * norm(v), eps(Float64))
                    if isfinite(negative_residual) && negative_residual <= residual_tol &&
                       all(x -> !isapprox(x, lambda_value; rtol=1.0e-7, atol=zero_tol), negative_finite_lambdas)
                        push!(negative_finite_lambdas, lambda_value)
                        push!(negative_finite_residuals, negative_residual)
                    end
                    return false
                end

                residual = norm(kv - lambda_value .* mv) /
                    max((k_scale + abs(lambda_value) * m_scale) * norm(v), eps(Float64))
                if !(isfinite(residual) && residual <= residual_tol)
                    rejected_residual[] += 1
                    return false
                end

                push!(accepted_lambdas, lambda_value)
                push!(accepted_vecs, v)
                push!(accepted_mvecs, mv)
                push!(accepted_residuals, residual)
                return true
            end

            function harvest_modes!(vals, vecs, info; shifted_operator::Bool,
                                    vector_transform=nothing)
                before = length(accepted_lambdas)
                n_converged = min(Int(info.converged), length(vals), length(vecs))
                for i in 1:n_converged
                    theta = vals[i]
                    theta_real = real(theta)
                    theta_imag = abs(imag(theta))
                    theta_imag <= 1.0e-7 * max(abs(theta_real), 1.0e-20) || continue
                    if shifted_operator
                        (indefinite_shift ? abs(theta_real) : theta_real) > 1.0e-14 || continue
                        lambda_seed = alpha * ((1.0 - theta_real) / theta_real)
                        vector_seed = vector_transform === nothing ?
                            vecs[i] : vector_transform(vecs[i])
                        accept_mode!(lambda_seed, vector_seed)
                    else
                        theta_real > 1.0e-14 || continue
                        accept_mode!(1.0 / theta_real, vecs[i])
                    end
                end
                return length(accepted_lambdas) - before
            end

            modal_start_ordinal = Ref(0)
            next_modal_start() = begin
                modal_start_ordinal[] += 1
                _deterministic_sol103_start_vector(n_free, modal_start_ordinal[])
            end
            info_last = nothing
            block_succeeded = false
            block_error = nothing

            if shifted && !indefinite_shift && solver_env_bool("JFEM_SOL103_BLOCK_LANCZOS", true)
                # For large, restrained, unbounded low-mode requests, try a
                # smaller subspace first. Keep original settings for every retry.
                trial = !FEM.fem_env_has("JFEM_SOL103_BLOCK_SIZE") &&
                    solver_env_bool("JFEM_SOL103_COMPLETENESS_GUARD",true) &&
                    n_free >= 10_000 && !isempty(eigen_ctx.fixed_dofs) &&
                    1 <= krylov_target <= 6 && eigrl_lambda_lower == 0 &&
                    isinf(eigrl_lambda_upper) && sturm_origin === 0 &&
                    !mass_support.eligible && factor_backend == "positive_mass_shift_cholesky"
                block_dimension = mass_support.eligible ? mass_support.support_size : n_free
                for width in (trial ? (2,block_size) : (block_size,))
                    compact = trial && width == 2
                    block_nev = min(krylov_target + width,block_dimension)
                    block_kd = compact ? min(max(2 * block_nev + 4 * width,30),block_dimension) : min(kd,block_dimension)
                    try
                        starts = Block([begin
                            modal_start_ordinal[] += 1
                            _deterministic_sol103_start_vector(block_dimension,modal_start_ordinal[])
                        end for _ in 1:min(width, block_nev)])
                        transformed_operator, backmap = if mass_support.eligible
                            _sol103_mass_support_operator(K_factor,mass_support,alpha)
                        else
                            # Each triangular solve returns fresh storage. Avoid four
                            # vector copies per operator application.
                            map(y) = K_factor.UP \ convert(Vector{Float64}, y)
                            op(y) = lmul!(alpha, K_factor.PtL \ (M_ff * map(y)))
                            op, map
                        end
                        vals_block, vecs_block_y, info_block = _sol103_run_eigsolve(
                            transformed_operator, starts, block_nev, :LM;
                            progress_label=mass_support.eligible ? "Mass-support Block Lanczos extraction" : "Block Lanczos extraction",
                            krylovdim=block_kd, maxiter=krylov_maxiter,
                            tol=krylov_tol, eager=true, ishermitian=true)
                        added = harvest_modes!(
                            vals_block, vecs_block_y, info_block;
                            shifted_operator=true, vector_transform=backmap)
                        info_last = info_block
                        if compact
                            reason = _sol103_compact_rejection(accepted_lambdas, accepted_residuals,
                                block_nev, krylov_target, zero_tol, nonnegative_inertia_count)
                            if reason !== nothing
                                diagnostics["compact_block_retry"] = reason
                            else
                                diagnostics["krylov_requested_modes"] = block_nev
                                diagnostics["krylov_dimension"] = block_kd
                            end
                        end
                        block_succeeded = added > 0
                        log_msg("[MODES] Accepted $added residual-verified independent modes from Block Lanczos candidates")
                        diagnostics["block_lanczos"] = Dict{String,Any}(
                            "attempted" => true,
                            "succeeded" => block_succeeded,
                            "block_size" => min(width, block_nev),
                            "converged" => info_block.converged,
                            "returned" => length(vals_block),
                            "accepted" => added,
                            "iterative_dimension" => block_dimension,
                            "operator_applications" => info_block.numops,
                            "iterations" => info_block.numiter,
                        )
                    catch err
                        err isa InterruptException && rethrow()
                        block_error = sprint(showerror, err)
                        compact && (diagnostics["compact_block_retry"] = block_error)
                        diagnostics["block_lanczos"] = Dict{String,Any}(
                            "attempted" => true,
                            "succeeded" => false,
                            "error" => block_error,
                        )
                        compact || log_msg("[MODES] Shifted BlockLanczos unavailable ($block_error); falling back to deterministic multi-start Arnoldi")
                    end
                    if !compact || !haskey(diagnostics,"compact_block_retry")
                        break
                    end
                    log_msg("[MODES] Retrying with the full block: $(diagnostics["compact_block_retry"])")
                    # Discard the entire trial subspace. Reproduce the original
                    # deterministic starts, including the ordinal for Arnoldi.
                    for v in (accepted_lambdas,accepted_vecs,accepted_mvecs,accepted_residuals,
                              negative_finite_lambdas,negative_finite_residuals)
                        empty!(v)
                    end
                    for counter in (modal_start_ordinal,rejected_negative,rejected_residual,rejected_massless,rejected_duplicate)
                        counter[] = 0
                    end
                    block_succeeded = false
                    block_error = nothing
                    info_last = nothing
                end
            else
                diagnostics["block_lanczos"] = Dict{String,Any}(
                    "attempted" => false,
                    "succeeded" => false,
                )
            end

            modal_operator = shifted ?
                (x -> alpha .* (K_factor \ (M_ff * x))) :
                (x -> K_factor \ (M_ff * x))
            scalar_nev = min(nev, max(n_free - 1, 1))
            scalar_runs = Ref(0)
            function run_scalar_start!()
                vals_run, vecs_run, info_run = _sol103_run_eigsolve(
                    modal_operator, next_modal_start(), scalar_nev, :LM;
                    progress_label="Arnoldi extraction start $(scalar_runs[] + 1)",
                    krylovdim=kd, maxiter=krylov_maxiter,
                    tol=krylov_tol, eager=true)
                scalar_runs[] += 1
                info_last = info_run
                added = harvest_modes!(
                    vals_run, vecs_run, info_run; shifted_operator=shifted)
                log_msg("[MODES] Arnoldi start $(scalar_runs[]): accepted $added additional modes; $(length(accepted_lambdas)) residual-verified independent modes retained")
                return added, info_run
            end

            if !shifted || !block_succeeded
                run_scalar_start!()
            end

            completeness_log = Any[]
            diagnostics["completeness_retry_target_modes"] = retry_mode_target
            diagnostics["completeness_required_modes"] = strict_mode_target
            function completeness_state()
                naccepted = length(accepted_lambdas)
                if isempty(accepted_lambdas)
                    gaps = _sol103_completeness_gaps(
                        naccepted, retry_mode_target, strict_mode_target, nothing)
                    return (
                        bound=nothing,
                        expected=nothing,
                        found=0,
                        retry_required=retry_mode_target,
                        strict_required=strict_mode_target,
                        interval_gap=nothing,
                        target_gap=gaps.target_gap,
                        strict_target_gap=gaps.strict_target_gap,
                        gap=gaps.gap,
                        strict_gap=gaps.strict_gap,
                    )
                end
                ordered = sort(accepted_lambdas)
                n_report = min(max(num_modes_request, 1), length(ordered))
                highest = ordered[n_report]
                bound = highest + max(abs(highest) * 1.0e-6, zero_tol)
                count_b = nonnegative_inertia_count(bound)
                expected = count_b
                found = count(value -> value <= bound, accepted_lambdas)
                interval_gap = expected === nothing ? nothing : expected - found
                gaps = _sol103_completeness_gaps(
                    naccepted, retry_mode_target, strict_mode_target, interval_gap)
                return (bound=bound, expected=expected, found=found,
                        retry_required=retry_mode_target,
                        strict_required=strict_mode_target,
                        interval_gap=interval_gap,
                        target_gap=gaps.target_gap,
                        strict_target_gap=gaps.strict_target_gap,
                        gap=gaps.gap,
                        strict_gap=gaps.strict_gap)
            end

            if solver_env_bool("JFEM_SOL103_COMPLETENESS_GUARD", true)
                max_retries = max(solver_env_int(
                    "JFEM_SOL103_COMPLETENESS_TRIES", block_size), 0)
                for attempt in 0:max_retries
                    state = completeness_state()
                    push!(completeness_log, Dict{String,Any}(
                        "attempt" => attempt,
                        "omega_sq_bound" => state.bound,
                        "sturm_available" => state.expected !== nothing,
                        "sturm_interval_count" => state.expected,
                        "independent_modes" => state.found,
                        "retry_target_modes" => state.retry_required,
                        "strict_required_modes" => state.strict_required,
                        "interval_gap" => state.interval_gap,
                        "target_gap" => state.target_gap,
                        "strict_target_gap" => state.strict_target_gap,
                        "gap" => state.gap,
                    ))
                    state.gap <= 0 && break
                    attempt == max_retries && break
                    gap_sources = String[]
                    interval_missing = max(something(state.interval_gap, 0), 0)
                    target_missing = max(state.target_gap, 0)
                    interval_missing > 0 && push!(gap_sources,
                        "certified interval gap=$interval_missing below omega^2=$(state.bound)")
                    target_missing > 0 && push!(gap_sources,
                        "requested-target gap=$target_missing")
                    state.expected === nothing && push!(gap_sources,
                        "Sturm certificate unavailable")
                    log_msg("[MODES] completeness guard: $(join(gap_sources, "; ")); retrying deterministic Arnoldi start")
                    run_scalar_start!()
                end

                final_state = completeness_state()
                if final_state.strict_gap > 0 &&
                   solver_env_bool("JFEM_SOL103_COMPLETENESS_STRICT", true)
                    gap_sources = String[]
                    interval_missing = max(something(final_state.interval_gap, 0), 0)
                    target_missing = max(final_state.strict_target_gap, 0)
                    interval_missing > 0 && push!(gap_sources,
                        "certified interval gap=$interval_missing below omega^2=$(final_state.bound)")
                    target_missing > 0 && push!(gap_sources,
                        "required-target gap=$target_missing")
                    final_state.expected === nothing && push!(gap_sources,
                        "Sturm certificate unavailable")
                    throw(_SOL103CompletenessError(
                        "SOL103 eigensolve incomplete: $(join(gap_sources, "; "))"))
                end
            end

            isempty(completeness_log) ||
                (diagnostics["completeness_guard"] = completeness_log)
            diagnostics["near_zero_eigenvalue_tolerance"] = zero_tol
            diagnostics["eigen_residual_tolerance"] = residual_tol
            diagnostics["max_accepted_relative_residual"] =
                maximum(accepted_residuals; init=0.0)
            diagnostics["candidate_rejections"] = Dict{String,Any}(
                "negative" => rejected_negative[],
                "residual" => rejected_residual[],
                "massless" => rejected_massless[],
                "duplicate_subspace" => rejected_duplicate[],
            )
            negative_order = sortperm(negative_finite_lambdas)
            diagnostics["negative_finite_eigenvalues"] = negative_finite_lambdas[negative_order]
            diagnostics["negative_finite_eigenvalue_residuals"] = negative_finite_residuals[negative_order]
            diagnostics["negative_finite_spectrum_complete"] = false
            if !isempty(negative_finite_lambdas)
                log_msg("[MODES] WARNING: Residual-verified negative finite eigenvalues observed: $(negative_finite_lambdas[negative_order]); these indicate an unstable or indefinite model and are excluded from real-frequency results, not relabelled as rigid modes")
            end
            diagnostics["scalar_arnoldi_runs"] = scalar_runs[]

            if !isempty(accepted_lambdas)
                permutation = sortperm(accepted_lambdas)
                n_out = min(num_modes_request, length(permutation))
                selected = permutation[1:n_out]
                eigenvalues = accepted_lambdas[selected]
                eigenvectors = hcat(accepted_vecs[selected]...)
                solved = true
                backend = shifted ?
                    (indefinite_shift ? "shifted_lu_arnoldi" : block_succeeded ? "shifted_block_lanczos" : "shifted_multistart_arnoldi") :
                    "krylov_shift_invert"
                diagnostics["solver_backend"] = backend
                diagnostics["solver_attempts"][end] = Dict{String,Any}(
                    "name" => "nullspace_preserving_shift_invert",
                    "status" => "succeeded",
                    "backend" => backend,
                    "returned_modes" => n_out,
                    "converged" => info_last === nothing ? 0 : info_last.converged,
                    "shifted" => shifted,
                )
                log_msg("[MODES] Nullspace-preserving eigensolver converged ($n_out independent modes, backend=$backend)")
            end
        catch err
            (err isa _SOL103CompletenessError || err isa OutOfMemoryError || err isa InterruptException) && rethrow()
            diagnostics["solver_attempts"][end] = Dict{String,Any}(
                "name" => "nullspace_preserving_shift_invert",
                "status" => "failed",
                "error" => sprint(showerror, err),
            )
            log_msg("[MODES] Nullspace-preserving eigensolver failed: $(sprint(showerror, err))")
        end
    end

    if !solved
        log_msg("[MODES] ERROR: All eigenvalue solvers failed")
        diagnostics["solver_backend"] = "failed"
        return return_diagnostics ? (Float64[], Float64[], zeros(ndof, 0), diagnostics) : (Float64[], Float64[], zeros(ndof, 0))
    end

    n_out = length(eigenvalues)
    frequencies = sqrt.(max.(eigenvalues, 0.0)) ./ (2π)

    # --- EIGRL V1/V2 frequency range filtering ---
    # V1 and V2 are frequency bounds in Hz (Reference convention)
    has_range = (eigrl_v1 > 0.0 || eigrl_v2 > 0.0)
    if has_range
        v1 = eigrl_v1 > 0.0 ? eigrl_v1 : 0.0
        v2 = eigrl_v2 > 0.0 ? eigrl_v2 : Inf
        lambda_lower, lambda_upper = _sol103_eigrl_lambda_bounds(v1, v2)
        # Use the same tolerant squared-eigenvalue bounds as the Sturm target
        # counts. This preserves Reference's inclusive V1/V2 convention without
        # dropping a boundary root because of a zero inertia pivot or the last
        # few floating-point bits in sqrt(lambda)/(2*pi).
        range_idx = findall(lambda -> lambda >= lambda_lower && lambda <= lambda_upper,
                            eigenvalues)
        if !isempty(range_idx)
            log_msg("[MODES] EIGRL frequency filter: V1=$v1 Hz, V2=$v2 Hz → $(length(range_idx)) modes in range")
            eigenvalues = eigenvalues[range_idx]
            frequencies = frequencies[range_idx]
            eigenvectors = eigenvectors[:, range_idx]
            n_out = length(eigenvalues)
        else
            log_msg("[MODES] No modes found in frequency range [$v1, $v2] Hz")
            eigenvalues = Float64[]
            frequencies = Float64[]
            eigenvectors = zeros(Float64, n_free, 0)
            n_out = 0
        end
    end

    # --- Trim to requested number of modes ---
    if n_out > num_modes
        log_msg("[MODES] Trimming from $n_out to $num_modes requested modes")
        eigenvalues = eigenvalues[1:num_modes]
        frequencies = frequencies[1:num_modes]
        eigenvectors = eigenvectors[:, 1:num_modes]
        n_out = num_modes
    end

    # Bind each reported root to the unchanged reduced K/M pencil before
    # dependent-coordinate reconstruction or output-frame normalization.
    _sol103_progress("recovery", "Verify and reconstruct mode shapes", "started";
        requested=num_modes, converged=n_out, elapsed_seconds=0.0)
    log_msg("[MODES] Verifying $n_out eigenpairs against the original K/M matrices, then reconstructing dependent DOFs and global-coordinate mode shapes...")
    recovery_started = time_ns()
    eigenpair_residuals = Float64[]
    eigenpair_scaled_residuals = Float64[]
    k_diag_scale = maximum(abs, diag(K_ff); init=1.0)
    m_diag_scale = maximum(abs, diag(M_ff); init=1.0)
    for m in 1:n_out
        phi = view(eigenvectors, :, m)
        kv = K_ff * phi
        mv = M_ff * phi
        residual_norm = norm(kv - eigenvalues[m] .* mv)
        push!(eigenpair_residuals, residual_norm /
            max(norm(kv) + abs(eigenvalues[m]) * norm(mv), eps(Float64)))
        push!(eigenpair_scaled_residuals, residual_norm /
            max((k_diag_scale + abs(eigenvalues[m]) * m_diag_scale) * norm(phi), eps(Float64)))
    end
    diagnostics["eigenpair_relative_residuals"] = eigenpair_residuals
    diagnostics["eigenpair_scale_normalized_residuals"] = eigenpair_scaled_residuals
    diagnostics["eigenpair_relative_residual_definition"] = "norm(K*phi-lambda*M*phi)/(norm(K*phi)+abs(lambda)*norm(M*phi)); reduced original pencil before output normalization"

    # Expand to the full DOF set.
    mode_shapes = zeros(ndof, n_out)
    for m in 1:n_out
        mode_shapes[free_dofs, m] = eigenvectors[:, m]
    end

    # Reconstruct MPC-dependent coordinates before transforming to global
    # frames and exporting mode shapes.  K and M are solved in the reduced
    # coordinates, but physical GRID output must be u_full = T*u_reduced.
    # The static and SOL 105 paths already perform this same recovery.
    if !isempty(rbe3_map)
        for m in 1:n_out
            for (dep_dof, pairs) in rbe3_map
                value = 0.0
                for (ind_dof, coeff) in pairs
                    value += coeff * mode_shapes[ind_dof, m]
                end
                mode_shapes[dep_dof, m] = value
            end
        end
        diagnostics["mpc_dependent_dofs_recovered"] = length(rbe3_map)
        log_msg("[MODES] Recovered $(length(rbe3_map)) MPC-dependent mode-shape DOFs per mode")
    else
        diagnostics["mpc_dependent_dofs_recovered"] = 0
    end

    # Transform to global coordinates
    mode_shapes_global = zeros(ndof, n_out)
    sorted_nodes = sort(collect(keys(id_map)))
    # Process contiguous mode columns without allocating small vectors for
    # every node and mode (tens of millions of temporaries on aircraft decks).
    for m in 1:n_out
        for nid in sorted_nodes
            idx = id_map[nid]; base = (idx-1)*6
            R = node_R[idx]
            @inbounds for offset in (0,3)
                first = base + offset
                a,b,c = mode_shapes[first+1,m],mode_shapes[first+2,m],mode_shapes[first+3,m]
                mode_shapes_global[first+1,m] = R[1,1]*a + R[1,2]*b + R[1,3]*c
                mode_shapes_global[first+2,m] = R[2,1]*a + R[2,2]*b + R[2,3]*c
                mode_shapes_global[first+3,m] = R[3,1]*a + R[3,2]*b + R[3,3]*c
            end
        end
    end

    norm_mode = uppercase(strip(eigrl_norm))
    isempty(norm_mode) && (norm_mode = "MASS")
    if norm_mode != "MASS" && norm_mode != "MAX"
        log_msg("[MODES] WARNING: Unsupported EIGRL NORM=$norm_mode, using MASS normalization")
        norm_mode = "MASS"
    end

    # Normalize mode shapes according to the requested EIGRL NORM.
    for m in 1:n_out
        if norm_mode == "MAX"
            max_val = maximum(abs.(mode_shapes_global[:, m]))
            if max_val > 1e-30
                mode_shapes_global[:, m] ./= max_val
            end
        else
            phi = mode_shapes[free_dofs, m]  # use analysis-frame eigenvector
            gen_mass = dot(phi, M_ff * phi)
            if gen_mass > 1e-30
                scale = 1.0 / sqrt(gen_mass)
                mode_shapes_global[:, m] .*= scale
            else
                max_val = maximum(abs.(mode_shapes_global[:, m]))
                if max_val > 1e-30
                    mode_shapes_global[:, m] ./= max_val
                end
            end
        end
    end

    _sol103_progress("recovery", "Verify and reconstruct mode shapes", "completed";
        requested=num_modes, converged=n_out,
        elapsed_seconds=(time_ns() - recovery_started) / 1.0e9,
        residual=maximum(eigenpair_residuals; init=0.0), residual_kind="original_pencil")
    log_msg("[MODES] Eigenpair verification and global mode-shape reconstruction completed in $(round(Int, (time_ns() - recovery_started) / 1.0e9)) s")
    log_msg("[MODES] Natural frequencies:")
    for (i, f) in enumerate(frequencies)
        log_msg("  Mode $i: f = $(round(f, digits=4)) Hz (ω² = $(round(eigenvalues[i], sigdigits=6)))")
    end

    diagnostics["returned_modes"] = n_out
    return return_diagnostics ? (eigenvalues, frequencies, mode_shapes_global, diagnostics) : (eigenvalues, frequencies, mode_shapes_global)
end
