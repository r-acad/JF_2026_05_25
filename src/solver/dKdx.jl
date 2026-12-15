# dKdx.jl — dK/dx computation for adjoint sensitivity analysis
#
# Computes the pseudo-load vector  psi = dK/dx * u  for each design variable.
#
# Architecture: each DV type has a registered derivative method:
#   :analytical      — exact closed-form (e.g. dK/dE = K/E, SIMP dK/dρ = p·ρ^(p-1)·K₀)
#   :element_fd      — central FD on per-element stiffness (shell_thickness, material_NU, bar_area)
#   :full_response_fd — verified complete SOL101 response differences for PCOMP
#                      (solve_adjoint only; old :clt_fd/:laminate_exact rejected)
#   :full_model_fd   — full reassembly FD (node_coord — expensive but exact for any geometry)
#   :ad_forward      — ForwardDiff through supported element kernels
#
# Local derivative methods return dK/dx*u; full-response methods bypass this API.
# To add a new DV type: register it in DV_REGISTRY and implement the _dKdx_u_* function.

# ============================================================================
# DV type registry: (method, group_key_field, group_prefix)
# ============================================================================
const DV_REGISTRY = Dict{String, NamedTuple{(:method, :key_field, :prefix), Tuple{Symbol, String, String}}}(
    "shell_thickness"      => (method=:ad_forward,    key_field="pids", prefix="PID"),
    "material_E"           => (method=:analytical,    key_field="mids", prefix="MID"),
    "material_NU"          => (method=:ad_forward,    key_field="mids", prefix="MID"),
    "bar_area"             => (method=:ad_forward,    key_field="pids", prefix="PID"),
    "pcomp_ply_thickness"  => (method=:full_response_fd,key_field="pids", prefix="PID"),
    "pcomp_ply_angle"      => (method=:full_response_fd,key_field="pids", prefix="PID"),
    "node_coord"           => (method=:full_model_fd, key_field="",     prefix=""),
    "topology_density"     => (method=:analytical,    key_field="eids", prefix="EID"),
)

# Dispatch table: method → implementation function
const _DKDX_DISPATCH = Dict{String, Function}(
    "shell_thickness"     => (dv, m, id, nc, nR, u, n) -> _dKdx_u_shell_thickness(dv, m, id, nc, nR, u, n),
    "material_E"          => (dv, m, id, nc, nR, u, n) -> _dKdx_u_material_E(dv, m, id, nc, nR, u, n),
    "material_NU"         => (dv, m, id, nc, nR, u, n) -> _dKdx_u_material_NU(dv, m, id, nc, nR, u, n),
    "bar_area"            => (dv, m, id, nc, nR, u, n) -> _dKdx_u_bar_area(dv, m, id, nc, nR, u, n),
    "pcomp_ply_thickness" => (dv, m, id, nc, nR, u, n) -> _dKdx_u_pcomp_ply(dv, m, id, nc, nR, u, n),
    "pcomp_ply_angle"     => (dv, m, id, nc, nR, u, n) -> _dKdx_u_pcomp_ply(dv, m, id, nc, nR, u, n),
    "node_coord"          => (dv, m, id, nc, nR, u, n) -> _dKdx_u_node_coord(dv, m, u, n),
    "topology_density"    => (dv, m, id, nc, nR, u, n) -> _dKdx_u_topology_density(dv, m, id, nc, nR, u, n),
)

@inline _dkdx_id_key(id) = string(id isa Real ? Int(id) : id)

# Condensing constitutive derivatives is not the derivative of condensation.
# Local PCOMP matrices also lack the production interpolation/rotation context.
function _pcomp_dv_properties(dv, model)
    typ = string(dv["type"])
    props = Dict{String,Any}()
    pids = Set(_dkdx_id_key.(get(dv, "pids", Any[])))
    mids = Set(_dkdx_id_key.(get(dv, "mids", Any[])))
    for (pid, prop) in get(model, "PSHELLs", Dict())
        get(prop, "TYPE", "") == "PCOMP_CLT" || continue
        selected = if typ in ("shell_thickness", "pcomp_ply_thickness", "pcomp_ply_angle")
            string(pid) in pids
        elseif typ in ("material_E", "material_NU")
            string(get(prop,"MID",0)) in mids || any(
                _dkdx_id_key(get(ply,"mid",get(ply,"MID",0))) in mids
                for ply in get(prop,"PLY_DATA",Any[]))
        else
            false
        end
        selected && (props[string(pid)] = prop)
    end
    return props
end

function _guard_pcomp_dv_semantics!(dv, model)
    props = _pcomp_dv_properties(dv,model)
    isempty(props) && return nothing
    dv["type"] in ("pcomp_ply_thickness", "pcomp_ply_angle", "material_E", "material_NU") ||
        throw(ArgumentError("[ADJOINT] $(dv["type"]) on PCOMP requires an explicit physical ply parameterization; use ply thickness/angle or actual isotropic ply material E/NU through solve_adjoint."))
    return nothing
end

function _guard_context_free_pcomp_dkdx!(dv, model)
    _guard_pcomp_dv_semantics!(dv, model)
    if !isempty(_pcomp_dv_properties(dv, model)) || dv["type"] in ("pcomp_ply_thickness", "pcomp_ply_angle")
        error("[ADJOINT] Direct PCOMP dK/dx lacks the forward condensation/assembly context. Use SOL101 solve_adjoint full-response finite differences; laminate_exact and clt_fd are unsupported local backends.")
    end
    return nothing
end

# A generic assemble_stiffness call and the element-local kernels do not carry
# the SOL101 blank-MID3 limit. Keep geometric eligibility separate from ENV:
# solve_adjoint must also detect settings changed since the forward solution.
function _sol101_blank_mid3_dv_candidate(dv, model)
    get(model, "SOL", get(get(model, "CASE_CONTROL", Dict()), "SOL", 101)) == 101 || return false
    for (eid, el) in get(model, "CSHELLs", Dict())
        length(get(el, "NODES", ())) == 4 || continue
        prop = get(get(model, "PSHELLs", Dict()), string(el["PID"]), Dict())
        get(prop, "TYPE", "") == "PCOMP_CLT" && continue
        get(prop, "MID3", 0) == 0 && get(prop, "BEND_RATIO", 1.0) > 1e-12 || continue
        if dv["type"] == "node_coord"
            Int(dv["grid"]) in el["NODES"] && return true
        elseif _dkdx_targets_quad4(dv, eid, el, model)
            return true
        end
    end
    return false
end

function _sol101_blank_mid3_policy_active()
    (solver_env_bool("JFEM_SOL101_PSHELL_BLANK_MID3_RIGID_SHEAR", true) ||
     solver_env_bool("JFEM_Q4_MACNEAL_RIGID_SHEAR_FORCE", false)) || return false
    kernel = lowercase(strip(get(ENV, "JFEM_Q4_KERNEL_STATIC", get(ENV, "JFEM_Q4_KERNEL", "macneal"))))
    return kernel in ("macneal", "macneal_pcomp", "macneal-pcomp", "macneal_aniso",
        "macneal_all", "mitc4_3d_aspect", "mitc4-3d-aspect", "mitc3d_aspect", "mitc3d-aspect")
end

@inline function _dkdx_targets_quad4(dv, eid_key, el, model)
    dv_type = string(dv["type"])
    pid_str = string(el["PID"])
    if dv_type == "shell_thickness" ||
       dv_type == "pcomp_ply_thickness" || dv_type == "pcomp_ply_angle"
        return pid_str in Set(_dkdx_id_key.(get(dv, "pids", Any[])))
    elseif dv_type == "material_E" || dv_type == "material_NU"
        prop = get(get(model, "PSHELLs", Dict()), pid_str, nothing)
        isnothing(prop) && return false
        mids = Set(_dkdx_id_key.(get(dv, "mids", Any[])))
        return any(string(get(prop, key, 0)) in mids for key in ("MID", "MID2", "MID3", "MID4")) ||
            any(_dkdx_id_key(get(ply,"mid",get(ply,"MID",0))) in mids for ply in get(prop,"PLY_DATA",Any[]))
    elseif dv_type == "topology_density"
        eid_str = string(get(el, "ID", eid_key))
        return eid_str in Set(_dkdx_id_key.(get(dv, "eids", Any[])))
    end
    return false
end

# The ordinary four-node material kernels and captured strip derivatives
# do not contain the independent CQUADR membrane and drilling work.
function _targets_reference_cquadr(dv, model)
    return any(get(el,"TYPE","") == "CQUADR" && _dkdx_targets_quad4(dv,eid,el,model)
               for (eid,el) in get(model,"CSHELLs",Dict())) && _uses_reference_cquadr(model)
end

function _dkdx_has_constitutive_gap(dv, model)
    for (eid, el) in get(model, "CSHELLs", Dict())
        _dkdx_targets_quad4(dv, eid, el, model) || continue
        get(el,"TYPE","") == "CQUADR" && _uses_reference_cquadr(model) && return true
        prop = get(get(model, "PSHELLs", Dict()), string(el["PID"]), nothing)
        prop !== nothing && _pshell_local_constitutive_gap(prop, model) && return true
    end
    return false
end

function _guard_scalar_isotropic_material_dv!(dv, model)
    dv["type"] in ("material_E", "material_NU") || return nothing
    for mid in get(dv, "mids", Any[])
        mat = get(get(model, "MATs", Dict()), _dkdx_id_key(mid), nothing)
        mat === nothing && continue
        get(mat, "TYPE", "") == "MAT1_EQUIV" && throw(ArgumentError(
            "[ADJOINT] Synthetic PCOMP equivalent material MID $mid is not an independent physical design variable; select the actual ply material."))
        get(mat, "TYPE", "") in ("MAT2", "MAT8") || continue
        throw(ArgumentError("[ADJOINT] $(dv["type"]) for $(mat["TYPE"]) MID $mid is undefined: scalar E/NU proxies do not parameterize its anisotropic constitutive entries. Use an explicit constitutive-parameter finite-difference study."))
    end
    return nothing
end

"""
Fail explicitly when an element-local analytical/AD/FD derivative would omit
one of the production shell physical-coordinate maps.  The normal-moment and
finite-warp maps are independent of material/thickness variables, but their
work-dual congruences still have to wrap `dKe`; the current local derivative
kernels build only the projected basic matrix.  Node-coordinate derivatives
already use full-model finite differences and bar-only variables do not touch
CQUAD4/CTRIA3, so neither is restricted here. The function name is retained
for callers predating the triangle normal-moment map. Full SOL101 response
replays may accept the finite-warp map because both perturbed solves apply it.
"""
function _guard_mapped_quad4_local_dkdx!(dv, model, id_map, node_coords; response_context=false, allow_warp=false)
    dv_type = string(dv["type"])
    dv_type in ("bar_area", "node_coord") && return nothing
    haskey(model, "CSHELLs") || return nothing

    base_raw = get(model, "PARAM_SNORM", 0.0)
    base_angle = base_raw isa Real ? Float64(base_raw) :
        something(tryparse(Float64, string(base_raw)), 0.0)
    override_raw = strip(get(
        ENV,
        "JFEM_PARAM_SNORM_OVERRIDE_STATIC",
        get(ENV, "JFEM_PARAM_SNORM_OVERRIDE", ""),
    ))
    snorm_angle = isempty(override_raw) ? base_angle :
        something(tryparse(Float64, override_raw), base_angle)
    snorm_normals =
        (snorm_curvature_enabled() || tria3_snorm_normal_moment_enabled()) ?
        compute_snorm_normals(model,id_map,node_coords;angle_deg=snorm_angle) :
        Dict{Int,SVector{3,Float64}}()
    frame_mode = q4_frame_mode_from_env("JFEM_Q4_FRAME_MODE_STATIC")
    warp_on = solver_env_bool("JFEM_Q4_WARP_TRANSFORM", true)

    for (eid_key, el) in model["CSHELLs"]
        nids = get(el, "NODES", nothing)
        nids === nothing && continue
        length(nids) in (3, 4) || continue
        _dkdx_targets_quad4(dv, eid_key, el, model) || continue
        all(nid -> haskey(id_map, nid), nids) || continue

        if length(nids) == 3
            indices = ntuple(k -> id_map[nids[k]], 3)
            points = ntuple(k -> SVector{3}(
                node_coords[indices[k],1], node_coords[indices[k],2],
                node_coords[indices[k],3]), 3)
            frame = shell_element_frame_fast(points..., SVector(0.0,0.0,0.0), 3)
            pq = tria3_snorm_element_pq(frame..., indices, snorm_normals)
            if pq !== nothing && any(!iszero, pq)
                eid = get(el, "ID", eid_key)
                dv_label = get(dv, "id", dv_type)
                operation = response_context ? "Native CTRIA3 shell response/gradient" : "Element-local CTRIA3 dK/dx"
                error("[ADJOINT] $operation is unsupported for " *
                    "an active PARAM,SNORM normal-moment map (EID $eid, DV $dv_label). " *
                    "Use captured analytic shell operators or a full end-to-end " *
                    "finite-difference sensitivity; node_coord already uses that route.")
            end
            continue
        end

        indices = ntuple(k -> id_map[nids[k]], 4)
        points = ntuple(k -> SVector{3}(
            node_coords[indices[k],1],
            node_coords[indices[k],2],
            node_coords[indices[k],3],
        ), 4)
        v1, v2, v3 = shell_element_frame_quad4(
            points[1], points[2], points[3], points[4], frame_mode)

        active_snorm = false
        if snorm_curvature_enabled() && !isempty(snorm_normals)
            pq = snorm_element_pq(v1, v2, v3, indices, snorm_normals)
            active_snorm = pq !== nothing && FEM.quad4_snorm_pq_has_active_rows(pq)
        end

        active_warp = warp_on && _dkdx_quad4_has_warp(points, v1, v2)

        if active_snorm || (active_warp && !allow_warp)
            maps = active_snorm && active_warp ? "PARAM,SNORM and finite-warp" :
                   active_snorm ? "PARAM,SNORM" : "finite-warp"
            eid = get(el, "ID", eid_key)
            dv_label = get(dv, "id", dv_type)
            error(
                "[ADJOINT] Element-local CQUAD4 dK/dx is unsupported for " *
                "active $maps coordinate maps (EID $eid, DV $dv_label). " *
                "Use a full end-to-end finite-difference sensitivity; " *
                "node_coord already uses that supported route."
            )
        end
    end
    return nothing
end

function _dkdx_quad4_has_warp(points, v1, v2)
    center = (points[1] + points[2] + points[3] + points[4]) / 4.0
    local_xy = zeros(4, 2)
    coords3d = zeros(4, 3)
    @inbounds for k in 1:4
        dp = points[k] - center
        local_xy[k,1] = dot(dp, v1)
        local_xy[k,2] = dot(dp, v2)
        coords3d[k,1] = points[k][1]
        coords3d[k,2] = points[k][2]
        coords3d[k,3] = points[k][3]
    end
    return FEM.quad4_finite_warp_displacement_map(local_xy, coords3d) !== nothing
end

function _sol101_warped_thickness_dv(dv, model, id_map, coords)
    dv["type"] == "shell_thickness" && solver_env_bool("JFEM_Q4_WARP_TRANSFORM", true) || return false
    selected = Set(_dkdx_id_key.(dv["pids"]))
    frame_mode = q4_frame_mode_from_env("JFEM_Q4_FRAME_MODE_STATIC")
    for el in values(get(model, "CSHELLs", Dict()))
        nodes = el["NODES"]
        length(nodes) == 4 && _dkdx_id_key(el["PID"]) in selected || continue
        all(n -> haskey(id_map, n), nodes) || continue
        points = ntuple(i -> SVector{3,Float64}(view(coords, id_map[nodes[i]], :)), 4)
        v1, v2, _ = shell_element_frame_quad4(points..., frame_mode)
        _dkdx_quad4_has_warp(points, v1, v2) && return true
    end
    return false
end

"""
    compute_dKdx_u(dv, model, id_map, node_coords, node_R, u_global, ndof) -> Vector{Float64}

Compute the pseudo-load vector  dK/dx * u  for a single design variable `dv`.
Returns a global-size vector (length ndof).

Dispatches to the appropriate implementation based on `dv["type"]`
and an optional `dv["method"]` override:
- Analytical methods (material_E, topology_density): exact, O(N_elements)
- Element FD methods (NU, optional shell and bar fallback paths): 2 element Ke evals per element, O(N_elements)
- PCOMP ply/material derivatives require solve_adjoint's full-response context
- Full-model FD (node_coord): 2 full assemble_stiffness calls, O(assembly)
"""
function compute_dKdx_u(dv, model, id_map, node_coords, node_R, u_global, ndof)
    dv_type = dv["type"]
    dv_method = get_dv_method(dv)
    _guard_scalar_isotropic_material_dv!(dv, model)
    _guard_context_free_pcomp_dkdx!(dv, model)
    if _sol101_blank_mid3_policy_active() && _sol101_blank_mid3_dv_candidate(dv, model)
        error("[ADJOINT] Direct dK/dx for SOL101 blank-MID3 rigid-shear shells lacks the forward assembly context. Use solve_adjoint for thickness/E/NU full-response finite differences; other variables require an independent end-to-end study.")
    end
    if _dkdx_has_constitutive_gap(dv, model)
        if dv_type in ("shell_thickness", "material_E", "material_NU") &&
           dv_method in (DV_REGISTRY[dv_type].method, :element_fd, :full_model_fd)
            # Include independent MID2/3/4 and material-axis rotations exactly
            # as assembled by the production operator, including its maps.
            pseudo_load = zeros(ndof)
            for dK in values(_full_model_dKdx_matrix_diffs(dv, model))
                mul!(pseudo_load, dK, u_global, 1.0, 1.0)
            end
            return pseudo_load
        end
        throw(ArgumentError("[ADJOINT] $(dv_type) with CQUADR or an anisotropic, independent-material or MID4 PSHELL requires full-model finite differences; this local derivative backend is unsupported."))
    end
    dv_method === :full_model_fd ||
        _guard_mapped_quad4_local_dkdx!(dv, model, id_map, node_coords)

    if dv_type == "shell_thickness"
        if dv_method == :ad_forward
            return _dKdx_u_shell_thickness_ad_forward(dv, model, id_map, node_coords, node_R, u_global, ndof)
        elseif dv_method == :element_fd
            return _dKdx_u_shell_thickness(dv, model, id_map, node_coords, node_R, u_global, ndof)
        else
            error("[ADJOINT] Unsupported derivative backend '$dv_method' for design variable type '$dv_type'")
        end
    elseif dv_type == "material_NU"
        if dv_method == :ad_forward
            return _dKdx_u_material_NU_ad_forward(dv, model, id_map, node_coords, node_R, u_global, ndof)
        elseif dv_method == :element_fd
            return _dKdx_u_material_NU(dv, model, id_map, node_coords, node_R, u_global, ndof)
        else
            error("[ADJOINT] Unsupported derivative backend '$dv_method' for design variable type '$dv_type'")
        end
    elseif dv_type == "bar_area"
        if dv_method == :ad_forward
            return _dKdx_u_bar_area_ad_forward(dv, model, id_map, node_coords, node_R, u_global, ndof)
        elseif dv_method == :element_fd
            return _dKdx_u_bar_area(dv, model, id_map, node_coords, node_R, u_global, ndof)
        else
            error("[ADJOINT] Unsupported derivative backend '$dv_method' for design variable type '$dv_type'")
        end
    elseif dv_type == "pcomp_ply_thickness" || dv_type == "pcomp_ply_angle"
        if dv_method == :laminate_exact
            return _dKdx_u_pcomp_ply_exact(dv, model, id_map, node_coords, node_R, u_global, ndof)
        elseif dv_method == :clt_fd
            return _dKdx_u_pcomp_ply_fd(dv, model, id_map, node_coords, node_R, u_global, ndof)
        else
            error("[ADJOINT] Unsupported derivative backend '$dv_method' for design variable type '$dv_type'")
        end
    elseif dv_method != DV_REGISTRY[dv_type].method
        error("[ADJOINT] Design variable type '$dv_type' does not support backend override '$dv_method'")
    end

    if haskey(_DKDX_DISPATCH, dv_type)
        return _DKDX_DISPATCH[dv_type](dv, model, id_map, node_coords, node_R, u_global, ndof)
    else
        registered = join(sort(collect(keys(DV_REGISTRY))), ", ")
        error("[ADJOINT] Unsupported design variable type: $dv_type. Registered types: $registered")
    end
end

"""
    get_dv_method(dv) -> Symbol

Return the derivative backend for the design variable, honoring an optional
`dv["method"]` override when present.
"""
function get_dv_method(dv)
    dv_type = dv["type"]
    if !haskey(DV_REGISTRY, dv_type)
        error("[ADJOINT] Unsupported design variable type for method lookup: $dv_type")
    end
    default_method = DV_REGISTRY[dv_type].method
    raw_method = get(dv, "method", default_method)
    if raw_method isa Symbol
        return raw_method
    elseif raw_method isa AbstractString
        return Symbol(raw_method)
    else
        return Symbol(string(raw_method))
    end
end

# ============================================================================
# Shared helper: extract shell element local frame, coords, rotation, DOFs
# ============================================================================
function _shell_elem_local_data(el, model, id_map, node_coords, node_R)
    nids = el["NODES"]
    n_nodes = length(nids)
    if !all(n -> haskey(id_map, n), nids); return nothing; end

    pid_str = string(el["PID"])
    pshells = model["PSHELLs"]
    prop = get(pshells, pid_str, nothing)
    if isnothing(prop); return nothing; end
    mid_str = string(prop["MID"])
    mats = model["MATs"]
    mat = get(mats, mid_str, nothing)
    if isnothing(mat); return nothing; end

    idxs = [id_map[n] for n in nids]
    ndof_elem = n_nodes * 6

    ps = [SVector{3}(node_coords[idx,1], node_coords[idx,2], node_coords[idx,3]) for idx in idxs]
    if n_nodes == 4
        v1, v2, v3 = shell_element_frame_fast(ps[1], ps[2], ps[3], ps[4], 4)
    else
        v1, v2, v3 = shell_element_frame_fast(ps[1], ps[2], ps[3], SVector{3}(0.0,0.0,0.0), 3)
    end

    c_center = sum(ps) / n_nodes
    lc = zeros(n_nodes, 2)
    for k in 1:n_nodes
        dp = ps[k] - c_center
        lc[k,1] = dot(dp, v1); lc[k,2] = dot(dp, v2)
    end

    T_mat = zeros(ndof_elem, ndof_elem)
    Rel = [v1[1] v1[2] v1[3]; v2[1] v2[2] v2[3]; v3[1] v3[2] v3[3]]
    for k in 1:n_nodes
        TR = Rel * node_R[idxs[k]]
        base = (k-1)*6
        T_mat[base+1:base+3, base+1:base+3] = TR
        T_mat[base+4:base+6, base+4:base+6] = TR
    end

    dofs = Vector{Int}(undef, ndof_elem)
    for k in 1:n_nodes
        base_g = (idxs[k]-1)*6; base_e = (k-1)*6
        for d in 1:6; dofs[base_e+d] = base_g+d; end
    end

    # Carry the EFFECTIVE drilling stabilisation with the element data. The
    # kernels take k6rot as a keyword defaulting to 100.0, and every call below
    # used to leave it there -- harmless only while the assembly default was
    # also a flat 100.0. Since the assembly default now follows the reference
    # solver's per-solution-sequence value, an unpassed keyword would compute
    # dK/dx from a different operator than K, i.e. a sensitivity of the wrong
    # matrix. Resolve it once, here, from the same source the assembly uses.
    k6rot = solver_k6rot(get(model, "PARAM_K6ROT", reference_k6rot_default(model)), false)

    return (n_nodes=n_nodes, lc=lc, T_mat=T_mat, dofs=dofs, ndof_elem=ndof_elem,
            prop=prop, mat=mat, pid_str=pid_str, mid_str=mid_str, idxs=idxs,
            k6rot=k6rot)
end

"""Scatter element contribution T' * f_local to global pseudo-load vector."""
function _scatter_elem_contribution!(pseudo_load, T_mat, dKe_local, u_global, dofs, ndof_elem)
    u_elem = zeros(ndof_elem)
    for i in 1:ndof_elem; u_elem[i] = u_global[dofs[i]]; end
    u_local = T_mat * u_elem
    f_local = dKe_local * u_local
    f_global = T_mat' * f_local
    for i in 1:ndof_elem
        pseudo_load[dofs[i]] += f_global[i]
    end
end

# ============================================================================
# Shell thickness: dK/dh via central FD on element stiffness
# ============================================================================
function _dKdx_u_shell_thickness(dv, model, id_map, node_coords, node_R, u_global, ndof)
    pids = Set(string.(dv["pids"]))
    pseudo_load = zeros(ndof)

    for (_, el) in model["CSHELLs"]
        pid_str = string(el["PID"])
        if !(pid_str in pids); continue; end
        ed = _shell_elem_local_data(el, model, id_map, node_coords, node_R)
        if isnothing(ed); continue; end

        h = ed.prop["T"]; E = ed.mat["E"]; nu = ed.mat["NU"]
        delta = max(abs(h) * 1e-6, 1e-12)

        if ed.n_nodes == 4
            Ke_plus  = FEM.stiffness_quad4(ed.lc, E, nu, h + delta; k6rot=ed.k6rot)
            Ke_minus = FEM.stiffness_quad4(ed.lc, E, nu, h - delta; k6rot=ed.k6rot)
        else
            Ke_plus  = FEM.stiffness_tria3(ed.lc, E, nu, h + delta; k6rot=ed.k6rot)
            Ke_minus = FEM.stiffness_tria3(ed.lc, E, nu, h - delta; k6rot=ed.k6rot)
        end
        dKe_local = (Ke_plus - Ke_minus) / (2.0 * delta)
        _scatter_elem_contribution!(pseudo_load, ed.T_mat, dKe_local, u_global, ed.dofs, ed.ndof_elem)
    end
    return pseudo_load
end

function _shell_thickness_dKe_forward_ad(ed)
    h0 = Float64(ed.prop["T"])
    E = Float64(ed.mat["E"])
    nu = Float64(ed.mat["NU"])
    stiffness_fun = if ed.n_nodes == 4
        x -> vec(FEM.stiffness_quad4_generic(ed.lc, E, nu, x[1]; k6rot=ed.k6rot))
    else
        x -> vec(FEM.stiffness_tria3_generic(ed.lc, E, nu, x[1]; k6rot=ed.k6rot))
    end
    jac = ForwardDiff.jacobian(stiffness_fun, [h0])
    return reshape(jac[:, 1], ed.ndof_elem, ed.ndof_elem)
end

function _dKdx_u_shell_thickness_ad_forward(dv, model, id_map, node_coords, node_R, u_global, ndof)
    pids = Set(string.(dv["pids"]))
    pseudo_load = zeros(ndof)

    for (_, el) in model["CSHELLs"]
        pid_str = string(el["PID"])
        if !(pid_str in pids); continue; end
        ed = _shell_elem_local_data(el, model, id_map, node_coords, node_R)
        if isnothing(ed); continue; end

        dKe_local = _shell_thickness_dKe_forward_ad(ed)

        _scatter_elem_contribution!(pseudo_load, ed.T_mat, dKe_local, u_global, ed.dofs, ed.ndof_elem)
    end
    return pseudo_load
end

# ============================================================================
# Material E: dK/dE = K_elem / E (analytical — K proportional to E)
# ============================================================================
function _dKdx_u_material_E(dv, model, id_map, node_coords, node_R, u_global, ndof)
    mids = Set(string.(dv["mids"]))
    pseudo_load = zeros(ndof)

    for (_, el) in model["CSHELLs"]
        ed = _shell_elem_local_data(el, model, id_map, node_coords, node_R)
        if isnothing(ed); continue; end
        if !(ed.mid_str in mids); continue; end

        h = ed.prop["T"]; E = ed.mat["E"]; nu = ed.mat["NU"]
        Ke_local = ed.n_nodes == 4 ?
            FEM.stiffness_quad4(ed.lc, E, nu, h; k6rot=ed.k6rot) :
            FEM.stiffness_tria3(ed.lc, E, nu, h; k6rot=ed.k6rot)
        dKe_local = Ke_local / E
        _scatter_elem_contribution!(pseudo_load, ed.T_mat, dKe_local, u_global, ed.dofs, ed.ndof_elem)
    end

    _dKdx_u_material_E_bars!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global, ndof)
    _dKdx_u_material_E_rods!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    _dKdx_u_material_E_solids!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    return pseudo_load
end

# ============================================================================
# Material NU: dK/dnu via central FD on element stiffness
# ============================================================================
function _dKdx_u_material_NU(dv, model, id_map, node_coords, node_R, u_global, ndof)
    mids = Set(string.(dv["mids"]))
    pseudo_load = zeros(ndof)

    for (_, el) in model["CSHELLs"]
        ed = _shell_elem_local_data(el, model, id_map, node_coords, node_R)
        if isnothing(ed); continue; end
        if !(ed.mid_str in mids); continue; end

        h = ed.prop["T"]; E = ed.mat["E"]; nu = ed.mat["NU"]
        delta = max(abs(nu) * 1e-6, 1e-8)

        if ed.n_nodes == 4
            Ke_plus  = FEM.stiffness_quad4(ed.lc, E, nu + delta, h; k6rot=ed.k6rot)
            Ke_minus = FEM.stiffness_quad4(ed.lc, E, nu - delta, h; k6rot=ed.k6rot)
        else
            Ke_plus  = FEM.stiffness_tria3(ed.lc, E, nu + delta, h; k6rot=ed.k6rot)
            Ke_minus = FEM.stiffness_tria3(ed.lc, E, nu - delta, h; k6rot=ed.k6rot)
        end
        dKe_local = (Ke_plus - Ke_minus) / (2.0 * delta)
        _scatter_elem_contribution!(pseudo_load, ed.T_mat, dKe_local, u_global, ed.dofs, ed.ndof_elem)
    end

    _dKdx_u_material_NU_bars!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    _dKdx_u_material_NU_solids!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    return pseudo_load
end

function _material_nu_dKe_forward_ad(ed)
    h = Float64(ed.prop["T"])
    E = Float64(ed.mat["E"])
    nu0 = Float64(ed.mat["NU"])
    stiffness_fun = if ed.n_nodes == 4
        x -> vec(FEM.stiffness_quad4_generic(ed.lc, E, x[1], h; k6rot=ed.k6rot))
    else
        x -> vec(FEM.stiffness_tria3_generic(ed.lc, E, x[1], h; k6rot=ed.k6rot))
    end
    jac = ForwardDiff.jacobian(stiffness_fun, [nu0])
    return reshape(jac[:, 1], ed.ndof_elem, ed.ndof_elem)
end

function _dKdx_u_material_NU_ad_forward(dv, model, id_map, node_coords, node_R, u_global, ndof)
    mids = Set(string.(dv["mids"]))
    pseudo_load = zeros(ndof)

    for (_, el) in model["CSHELLs"]
        ed = _shell_elem_local_data(el, model, id_map, node_coords, node_R)
        if isnothing(ed); continue; end
        if !(ed.mid_str in mids); continue; end

        dKe_local = _material_nu_dKe_forward_ad(ed)
        _scatter_elem_contribution!(pseudo_load, ed.T_mat, dKe_local, u_global, ed.dofs, ed.ndof_elem)
    end

    _dKdx_u_material_NU_bars!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    _dKdx_u_material_NU_solids!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    return pseudo_load
end

# ============================================================================
# Bar area: dK/dA via central FD on bar element stiffness
# ============================================================================
function _dKdx_u_bar_area(dv, model, id_map, node_coords, node_R, u_global, ndof)
    return _beam_area_pseudo_load(dv, model, id_map, node_coords, node_R, u_global, ndof; method=:element_fd)
end

function _bar_area_dKe_forward_ad(L, A, Iy, Iz, Jtorsion, E, G, K1, K2, Iyz)
    x0 = [Float64(A)]
    jac = ForwardDiff.jacobian(x -> begin
        a = x[1]
        As_y = (K1 > 0.0) ? K1 * a : Inf
        As_z = (K2 > 0.0) ? K2 * a : Inf
        vec(FEM.stiffness_frame3d_generic(L, a, Iy, Iz, Jtorsion, E, G; As_y=As_y, As_z=As_z, I12=Iyz))
    end, x0)
    return reshape(jac[:, 1], 12, 12)
end

function _dKdx_u_bar_area_ad_forward(dv, model, id_map, node_coords, node_R, u_global, ndof)
    return _beam_area_pseudo_load(dv, model, id_map, node_coords, node_R, u_global, ndof; method=:ad_forward)
end

# Apply the same fixed neutral-axis map and release elimination as the primal.
# For a condensed operator dKc = S' dK S, where S recovers the released DOFs
# from retained displacements at the baseline. This differentiates condensation,
# rather than incorrectly condensing the derivative matrix itself.
function _beam_constitutive_derivative_map(bd, dK)
    dK = _apply_pbeam_neutral_axis_coupling(dK, bd.prop)
    pa, pb = Int(get(bd.beam,"PA",0)), Int(get(bd.beam,"PB",0))
    pa == 0 && pb == 0 && return dK
    released = Int[]
    for (flags, offset) in ((pa,0), (pb,6)), ch in string(flags)
        d = parse(Int,ch)
        1 <= d <= 6 && push!(released,offset+d)
    end
    unique!(released)
    isempty(released) && return dK
    retained = setdiff(1:12,released)
    K1, K2 = get(bd.prop,"K1",0.), get(bd.prop,"K2",0.)
    K = FEM.stiffness_frame3d(bd.L,bd.A,bd.Iy,bd.Iz,bd.prop["J"],bd.mat["E"],bd.mat["G"];
        As_y=K1>0 ? K1*bd.A : Inf, As_z=K2>0 ? K2*bd.A : Inf, I12=bd.I12)
    K = _apply_pbeam_neutral_axis_coupling(K,bd.prop)
    S = zeros(12,12)
    S[retained,retained] = Matrix{Float64}(I,length(retained),length(retained))
    S[released,retained] = -pinv(K[released,released])*K[released,retained]
    return S' * dK * S
end

function _beam_area_pseudo_load(dv, model, id_map, node_coords, node_R, u_global, ndof; method)
    pids = Set(_dkdx_id_key.(dv["pids"]))
    pseudo_load = zeros(ndof)
    for group in ("CBARs","CBEAMs"), (key,bar) in get(model,group,Dict())
        string(bar["PID"]) in pids || continue
        eid = _stress_entry_public_id(key,bar)
        bd = _get_beam_element_data(eid,model,id_map,node_coords,node_R)
        bd === nothing && continue
        K1,K2 = get(bd.prop,"K1",0.),get(bd.prop,"K2",0.)
        E,G,J = bd.mat["E"],bd.mat["G"],bd.prop["J"]
        dK = if method == :ad_forward
            _bar_area_dKe_forward_ad(bd.L,bd.A,bd.Iy,bd.Iz,J,E,G,K1,K2,bd.I12)
        else
            delta = max(abs(bd.A)*1e-6,1e-12)
            local_stiffness(a) = FEM.stiffness_frame3d(bd.L,a,bd.Iy,bd.Iz,J,E,G;
                As_y=K1>0 ? K1*a : Inf, As_z=K2>0 ? K2*a : Inf, I12=bd.I12)
            (local_stiffness(bd.A+delta)-local_stiffness(bd.A-delta))/(2delta)
        end
        dK = _beam_constitutive_derivative_map(bd,dK)
        _scatter_elem_contribution!(pseudo_load,bd.T12,dK,u_global,bd.dofs,12)
    end
    return pseudo_load
end

# E derivatives hold nu fixed, so G scales with E too. Both the neutral-axis
# congruence and a fixed-rank pin condensation preserve this homogeneity.
function _dKdx_u_material_E_bars!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global, ndof)
    for group in ("CBARs","CBEAMs"), (key,bar) in get(model,group,Dict())
        prop = get(get(model,"PBARLs",Dict()),string(bar["PID"]),nothing)
        prop === nothing && continue
        string(prop["MID"]) in mids || continue
        bd = _get_beam_element_data(_stress_entry_public_id(key,bar),model,id_map,node_coords,node_R)
        bd === nothing && continue
        _scatter_elem_contribution!(pseudo_load,bd.T12,bd.Ke_loc/bd.mat["E"],u_global,bd.dofs,12)
    end
    return pseudo_load
end

function _dKdx_u_material_NU_bars!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    for group in ("CBARs","CBEAMs"), (key,bar) in get(model,group,Dict())
        prop = get(get(model,"PBARLs",Dict()),string(bar["PID"]),nothing)
        prop === nothing && continue
        string(prop["MID"]) in mids || continue
        bd = _get_beam_element_data(_stress_entry_public_id(key,bar),model,id_map,node_coords,node_R)
        bd === nothing && continue
        E,nu = Float64(bd.mat["E"]),Float64(bd.mat["NU"])
        isapprox(bd.mat["G"],E/(2(1+nu));rtol=1e-10) ||
            throw(ArgumentError("[ADJOINT] Beam material_NU requires MAT1 G=E/(2(1+nu)); independent E/G/NU has no defined derivative."))
        K1,K2 = get(prop,"K1",0.),get(prop,"K2",0.)
        jac = ForwardDiff.jacobian([nu]) do x
            vec(FEM.stiffness_frame3d_generic(bd.L,bd.A,bd.Iy,bd.Iz,prop["J"],E,E/(2(1+x[1]));
                As_y=K1>0 ? K1*bd.A : Inf, As_z=K2>0 ? K2*bd.A : Inf, I12=bd.I12))
        end
        dK = _beam_constitutive_derivative_map(bd,reshape(jac[:,1],12,12))
        _scatter_elem_contribution!(pseudo_load,bd.T12,dK,u_global,bd.dofs,12)
    end
    return pseudo_load
end

# ============================================================================
# Rod elements (CROD, CONROD) for material_E  (K ∝ E)
# ============================================================================

function _rod_local_frame_and_transform(i1, i2, node_coords, node_R)
    p1 = SVector{3}(node_coords[i1,1], node_coords[i1,2], node_coords[i1,3])
    p2 = SVector{3}(node_coords[i2,1], node_coords[i2,2], node_coords[i2,3])
    L = norm(p2 - p1)
    if L < 1e-9; return nothing; end
    vx = normalize(p2 - p1)
    ref = abs(vx[3]) < 0.9 ? SVector(0.0,0.0,1.0) : SVector(0.0,1.0,0.0)
    vz = normalize(cross(vx, ref))
    vy = cross(vz, vx)
    Rel_t = vcat(vx', vy', vz')

    T12 = zeros(12, 12)
    TR1 = Rel_t * node_R[i1]; TR2 = Rel_t * node_R[i2]
    T12[1:3,1:3] = TR1; T12[4:6,4:6] = TR1
    T12[7:9,7:9] = TR2; T12[10:12,10:12] = TR2

    dofs = Vector{Int}(undef, 12)
    for d in 1:6; dofs[d] = (i1-1)*6+d; dofs[6+d] = (i2-1)*6+d; end

    return (L=L, T12=T12, dofs=dofs)
end

function _rod_stiffness_inline(L, E, G, A, J)
    Ke = zeros(12, 12)
    EA_L = E * A / L
    Ke[1,1] = EA_L; Ke[1,7] = -EA_L; Ke[7,1] = -EA_L; Ke[7,7] = EA_L
    GJ_L = G * J / L
    Ke[4,4] = GJ_L; Ke[4,10] = -GJ_L; Ke[10,4] = -GJ_L; Ke[10,10] = GJ_L
    return Ke
end

function _dKdx_u_material_E_rods!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    prods = get(model, "PRODs", Dict())
    mats = model["MATs"]

    # CROD elements
    for (_, rod) in get(model, "CRODs", Dict())
        pid_str = string(rod["PID"])
        prop = get(prods, pid_str, nothing)
        if isnothing(prop); continue; end
        mid_str = string(prop["MID"])
        if !(mid_str in mids); continue; end
        mat = get(mats, mid_str, nothing)
        if isnothing(mat); continue; end
        if !haskey(id_map, rod["GA"]) || !haskey(id_map, rod["GB"]); continue; end
        i1, i2 = id_map[rod["GA"]], id_map[rod["GB"]]

        rd = _rod_local_frame_and_transform(i1, i2, node_coords, node_R)
        if isnothing(rd); continue; end

        Ke = _rod_stiffness_inline(rd.L, mat["E"], mat["G"], prop["A"], prop["J"])
        dKe = Ke / mat["E"]  # K ∝ E
        _scatter_elem_contribution!(pseudo_load, rd.T12, dKe, u_global, rd.dofs, 12)
    end

    # CONROD elements
    for (_, rod) in get(model, "CONRODs", Dict())
        mid_str = string(rod["MID"])
        if !(mid_str in mids); continue; end
        mat = get(mats, mid_str, nothing)
        if isnothing(mat); continue; end
        if !haskey(id_map, rod["GA"]) || !haskey(id_map, rod["GB"]); continue; end
        i1, i2 = id_map[rod["GA"]], id_map[rod["GB"]]

        rd = _rod_local_frame_and_transform(i1, i2, node_coords, node_R)
        if isnothing(rd); continue; end

        Ke = _rod_stiffness_inline(rd.L, mat["E"], mat["G"], rod["A"], Float64(get(rod, "J", 0.0)))
        dKe = Ke / mat["E"]
        _scatter_elem_contribution!(pseudo_load, rd.T12, dKe, u_global, rd.dofs, 12)
    end
end

# ============================================================================
# Solid elements (CHEXA, CPENTA, CTETRA) for material_E and material_NU
# ============================================================================

function _solid_elem_data(el, model, id_map, node_coords, node_R)
    nids = el["NODES"]
    nn = length(nids)
    if !all(n -> haskey(id_map, n), nids); return nothing; end

    pid_str = string(el["PID"])
    psolids = get(model, "PSOLIDs", Dict())
    prop = get(psolids, pid_str, nothing)
    if isnothing(prop); return nothing; end
    mid_str = string(prop["MID"])
    mats = model["MATs"]
    mat = get(mats, mid_str, nothing)
    if isnothing(mat); return nothing; end

    idxs = [id_map[n] for n in nids]
    ndof_elem = nn * 3  # translational DOFs only

    # Coordinates in global frame (solids use global coords directly)
    coords = zeros(nn, 3)
    for k in 1:nn
        for d in 1:3; coords[k,d] = node_coords[idxs[k], d]; end
    end

    # Transform: block-diagonal with node_R (translational only)
    T_mat = zeros(ndof_elem, ndof_elem)
    for k in 1:nn
        r = (k-1)*3
        for a in 1:3, b in 1:3
            T_mat[r+a, r+b] = node_R[idxs[k]][a, b]
        end
    end

    # DOF mapping: translational DOFs 1,2,3 of each node
    dofs = Vector{Int}(undef, ndof_elem)
    for k in 1:nn
        base = (idxs[k]-1)*6
        for d in 1:3; dofs[(k-1)*3+d] = base+d; end
    end

    etype = get(el,"ABAQUS_TYPE","")=="C3D8" ? "C3D8" : get(el, "TYPE", "")
    return (nn=nn, coords=coords, T_mat=T_mat, dofs=dofs, ndof_elem=ndof_elem,
            mat=mat, mid_str=mid_str, etype=etype)
end

function _solid_stiffness(etype, nn, coords, E, nu)
    if etype == "C3D8" && nn == 8
        return FEM.stiffness_hexa8_abaqus(coords, E, nu)
    elseif etype == "CTETRA" && nn == 10
        return FEM.stiffness_tetra10(coords, E, nu)
    elseif etype == "CTETRA" && nn == 4
        return FEM.stiffness_tetra4(coords, E, nu)
    elseif etype == "CHEXA" && nn == 8
        return FEM.stiffness_hexa8(coords, E, nu)
    elseif etype == "CPENTA" && nn == 6
        return FEM.stiffness_cpenta6(coords, E, nu)
    else
        return nothing
    end
end

function _dKdx_u_material_E_solids!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    for (_, el) in get(model, "CSOLIDs", Dict())
        sd = _solid_elem_data(el, model, id_map, node_coords, node_R)
        if isnothing(sd); continue; end
        if !(sd.mid_str in mids); continue; end

        E = sd.mat["E"]; nu = sd.mat["NU"]
        Ke = _solid_stiffness(sd.etype, sd.nn, sd.coords, E, nu)
        if isnothing(Ke); continue; end
        dKe = Ke / E  # K ∝ E for isotropic solids
        _scatter_elem_contribution!(pseudo_load, sd.T_mat, dKe, u_global, sd.dofs, sd.ndof_elem)
    end
end

function _dKdx_u_material_NU_solids!(pseudo_load, mids, model, id_map, node_coords, node_R, u_global)
    for (_, el) in get(model, "CSOLIDs", Dict())
        sd = _solid_elem_data(el, model, id_map, node_coords, node_R)
        if isnothing(sd); continue; end
        if !(sd.mid_str in mids); continue; end

        E = sd.mat["E"]; nu = sd.mat["NU"]
        delta = max(abs(nu) * 1e-6, 1e-8)

        Ke_plus = _solid_stiffness(sd.etype, sd.nn, sd.coords, E, nu + delta)
        Ke_minus = _solid_stiffness(sd.etype, sd.nn, sd.coords, E, nu - delta)
        if isnothing(Ke_plus) || isnothing(Ke_minus); continue; end

        dKe = (Ke_plus - Ke_minus) / (2.0 * delta)
        _scatter_elem_contribution!(pseudo_load, sd.T_mat, dKe, u_global, sd.dofs, sd.ndof_elem)
    end
end

# ============================================================================
# PCOMP ply: exact laminate derivatives with CLT FD fallback
# ============================================================================

function _qbar_plane_stress(E1, E2, nu12, G12, theta)
    T = promote_type(typeof(E1), typeof(E2), typeof(nu12), typeof(G12), typeof(theta))
    nu21 = nu12 * E2 / max(E1, T(1e-30))
    denom = one(T) - nu12 * nu21
    Q11 = E1 / denom
    Q22 = E2 / denom
    Q12 = nu12 * E2 / denom
    Q66 = G12
    c = cos(theta)
    s = sin(theta)
    c2 = c^2
    s2 = s^2
    cs = c * s
    Qb = zeros(T, 3, 3)
    Qb[1,1] = Q11*c2^2 + 2*(Q12 + 2*Q66)*c2*s2 + Q22*s2^2
    Qb[2,2] = Q11*s2^2 + 2*(Q12 + 2*Q66)*c2*s2 + Q22*c2^2
    Qb[1,2] = (Q11 + Q22 - 4*Q66)*c2*s2 + Q12*(c2^2 + s2^2)
    Qb[2,1] = Qb[1,2]
    Qb[1,3] = (Q11 - Q12 - 2*Q66)*cs*c2 + (Q12 - Q22 + 2*Q66)*cs*s2
    Qb[3,1] = Qb[1,3]
    Qb[2,3] = (Q11 - Q12 - 2*Q66)*cs*s2 + (Q12 - Q22 + 2*Q66)*cs*c2
    Qb[3,2] = Qb[2,3]
    Qb[3,3] = (Q11 + Q22 - 2*Q12 - 2*Q66)*c2*s2 + Q66*(c2^2 + s2^2)
    return Qb
end

function _qbar_shear(G13, G23, theta)
    T = promote_type(typeof(G13), typeof(G23), typeof(theta))
    c = cos(theta)
    s = sin(theta)
    Qs = zeros(T, 2, 2)
    Qs[1,1] = c^2 * G13 + s^2 * G23
    Qs[1,2] = c * s * (G13 - G23)
    Qs[2,1] = Qs[1,2]
    Qs[2,2] = s^2 * G13 + c^2 * G23
    return Qs
end

function _pcomp_ply_material_data(ply, mats)
    mid_raw = get(ply, "mid", get(ply, "MID", nothing))
    isnothing(mid_raw) && return nothing
    pm = get(mats, string(Int(mid_raw)), nothing)
    isnothing(pm) && return nothing

    if haskey(pm, "E1")
        E1 = Float64(pm["E1"])
        E2 = Float64(pm["E2"])
        nu12 = Float64(pm["NU12"])
        G12 = Float64(pm["G12"])
        G13 = Float64(get(pm, "G1Z", G12))
        G23 = Float64(get(pm, "G2Z", G12))
        G13 <= 0.0 && (G13 = G12)
        G23 <= 0.0 && (G23 = G12)
    else
        E1 = Float64(pm["E"])
        E2 = E1
        nu12 = Float64(pm["NU"])
        G12 = Float64(pm["G"])
        G13 = G12
        G23 = G12
    end

    return (E1=E1, E2=E2, nu12=nu12, G12=G12, G13=G13, G23=G23)
end

function _pcomp_ply_dQ_dtheta(ply, mats)
    pdata = _pcomp_ply_material_data(ply, mats)
    isnothing(pdata) && return nothing
    theta0 = deg2rad(Float64(ply["theta"]))

    qbar_jac = ForwardDiff.jacobian(
        x -> vec(_qbar_plane_stress(pdata.E1, pdata.E2, pdata.nu12, pdata.G12, x[1])),
        [theta0],
    )
    qshear_jac = ForwardDiff.jacobian(
        x -> vec(_qbar_shear(pdata.G13, pdata.G23, x[1])),
        [theta0],
    )

    dQb = reshape(qbar_jac[:, 1], 3, 3)
    dQs = reshape(qshear_jac[:, 1], 2, 2)
    return dQb, dQs
end

function _pcomp_exact_constitutive_derivative(prop, mats, ply_idx::Int, perturb_field::Symbol)
    ply_data = get(prop, "PLY_DATA", nothing)
    isnothing(ply_data) && return nothing
    if ply_idx < 1 || ply_idx > length(ply_data)
        return nothing
    end

    dA = zeros(3, 3)
    dB = zeros(3, 3)
    dD = zeros(3, 3)
    dAsh = zeros(2, 2)

    for (j, ply) in enumerate(ply_data)
        z_bot = Float64(ply["z_bot"])
        z_top = Float64(ply["z_top"])
        t = z_top - z_bot

        if perturb_field == :T
            Qb = Float64.(ply["Qbar"])
            Qs = Float64.(ply["Qshear"])
            dz_bot = j <= ply_idx ? -0.5 : 0.5
            dz_top = j < ply_idx ? -0.5 : 0.5

            if j == ply_idx
                dA .+= Qb
                dAsh .+= Qs
            end
            dB .+= Qb .* (z_top * dz_top - z_bot * dz_bot)
            dD .+= Qb .* (z_top^2 * dz_top - z_bot^2 * dz_bot)
        else
            j == ply_idx || continue
            dQ = _pcomp_ply_dQ_dtheta(ply, mats)
            isnothing(dQ) && return nothing
            dQb, dQs = dQ
            dA .+= dQb .* t
            dB .+= dQb .* ((z_top^2 - z_bot^2) / 2.0)
            dD .+= dQb .* ((z_top^3 - z_bot^3) / 3.0)
            dAsh .+= dQs .* t
        end
    end

    dCs = (5.0 / 6.0) .* dAsh
    dBmb = maximum(abs.(dB); init=0.0) > 0.0 ? dB : nothing
    return dA, dBmb, dD, dCs
end

"""
Recompute CLT matrices (A, B, D, Cs) from PLY_DATA with optional perturbation.
Uses the stored per-ply Qbar/z data in the PCOMP_CLT property dict.
`perturb_ply` = ply index to perturb (1-based), `perturb_field` = :T or :THETA,
`perturb_delta` = delta to add to the field.
"""
function _recompute_clt(prop, mats; perturb_ply::Int=0, perturb_field::Symbol=:T, perturb_delta::Float64=0.0)
    ply_data = prop["PLY_DATA"]
    n_plies = length(ply_data)

    ply_t = [Float64(ply_data[k]["z_top"] - ply_data[k]["z_bot"]) for k in 1:n_plies]
    ply_theta = [deg2rad(Float64(ply_data[k]["theta"])) for k in 1:n_plies]

    if perturb_ply > 0 && perturb_ply <= n_plies
        if perturb_field == :T
            ply_t[perturb_ply] += perturb_delta
        elseif perturb_field == :THETA
            ply_theta[perturb_ply] += perturb_delta
        end
    end

    total_t = sum(ply_t)
    z0 = -total_t / 2.0

    A = zeros(3, 3)
    B = zeros(3, 3)
    D = zeros(3, 3)
    Ash = zeros(2, 2)
    z_bot = z0

    for k in 1:n_plies
        t = ply_t[k]
        theta = ply_theta[k]
        z_top = z_bot + t

        if perturb_field == :THETA && k == perturb_ply
            pdata = _pcomp_ply_material_data(ply_data[k], mats)
            if !isnothing(pdata)
                Qb = _qbar_plane_stress(pdata.E1, pdata.E2, pdata.nu12, pdata.G12, theta)
                Qs = _qbar_shear(pdata.G13, pdata.G23, theta)
            else
                Qb = ply_data[k]["Qbar"]
                Qs = ply_data[k]["Qshear"]
            end
        else
            Qb = ply_data[k]["Qbar"]
            Qs = ply_data[k]["Qshear"]
        end

        A .+= Qb .* (z_top - z_bot)
        B .+= Qb .* (z_top^2 - z_bot^2) / 2.0
        D .+= Qb .* (z_top^3 - z_bot^3) / 3.0
        Ash .+= Qs .* (z_top - z_bot)
        z_bot = z_top
    end

    Cs = (5.0 / 6.0) .* Ash
    Bmb = maximum(abs.(B)) > 1e-10 * maximum(abs.(A); init=1.0) ? B : nothing
    return A, Bmb, D, Cs
end

function _dKdx_u_pcomp_ply_exact(dv, model, id_map, node_coords, node_R, u_global, ndof)
    error("[ADJOINT] laminate_exact was invalid for condensed PCOMP stiffness. Use SOL101 solve_adjoint full-response differences.")
end

function _dKdx_u_pcomp_ply_fd(dv, model, id_map, node_coords, node_R, u_global, ndof)
    error("[ADJOINT] clt_fd lacks PCOMP forward interpolation, shear and thickness context. Use SOL101 solve_adjoint full-response differences.")
end

function _dKdx_u_pcomp_ply(dv, model, id_map, node_coords, node_R, u_global, ndof)
    return _dKdx_u_pcomp_ply_exact(dv, model, id_map, node_coords, node_R, u_global, ndof)
end

# ============================================================================
# Node coordinate: dK/dx via full-model reassembly FD
# ============================================================================

# Record only discrete generated-normal choices. Continuous normal changes are
# part of the full reassembly derivative and must not be compared here.
function _node_coord_snorm_branch_signature(model)
    isempty(get(model,"CSHELLs",Dict())) && return Dict{Int,Any}()
    ids=sort(collect(keys(model["GRIDs"])),by=x->parse(Int,x))
    id_map=Dict(parse(Int,k)=>i for (i,k) in enumerate(ids))
    X=zeros(length(ids),3)
    for (i,key) in enumerate(ids);X[i,:].=model["GRIDs"][key]["X"];end
    raw=get(ENV,"JFEM_PARAM_SNORM_OVERRIDE_STATIC",get(ENV,"JFEM_PARAM_SNORM_OVERRIDE",""))
    selected=model
    if !isempty(strip(raw))
        selected=copy(model)
        selected["PARAM_SNORM"]=something(tryparse(Float64,raw),get(model,"PARAM_SNORM",0.0))
    end
    trace=Dict{Int,Any}()
    # The common provider reapplies the generic override, just as forward
    # assembly does, and removes explicit-overridden GRID entries.
    compute_snorm_normals(selected,id_map,X;branch_trace=trace)
    return trace
end

"""
Compute dK/dx · u where x is a node coordinate (grid, component 1/2/3).
Uses full model reassembly FD: perturb the GRID coordinate, call assemble_stiffness,
compute K_perturbed · u, then central difference.
"""
function _dKdx_u_node_coord(dv, model, u_global, ndof)
    grid = Int(dv["grid"])
    comp = Int(dv["comp"])  # 1=x, 2=y, 3=z
    grid_str = string(grid)

    if !haskey(model["GRIDs"], grid_str)
        error("[ADJOINT] Grid $grid not found in model for node_coord DV")
    end

    coords = model["GRIDs"][grid_str]["X"]
    x0 = Float64(coords[comp])
    delta = max(abs(x0) * 1e-6, 1e-8)

    branch_base = _node_coord_snorm_branch_signature(model)
    try
        coords[comp] = x0 + delta
        branch_plus = _node_coord_snorm_branch_signature(model)
        coords[comp] = x0 - delta
        branch_minus = _node_coord_snorm_branch_signature(model)
        branch_base == branch_plus == branch_minus || throw(ArgumentError(
            "[ADJOINT] node_coord GRID $grid component $comp crosses a generated SNORM " *
            "acceptance or normal-axis branch. A central secant is not a geometry " *
            "derivative at this transition; use an interior design state."))
        coords[comp] = x0 + delta
        K_plus, = assemble_stiffness(model)
        Ku_plus = K_plus * u_global
        coords[comp] = x0 - delta
        K_minus, = assemble_stiffness(model)
        Ku_minus = K_minus * u_global
        return (Ku_plus - Ku_minus) / (2.0 * delta)
    finally
        coords[comp] = x0
    end
end

# ============================================================================
# Topology density: dK/dρ = p · ρ^(p-1) · K_e0  (SIMP analytical)
# ============================================================================

"""
Compute dK/dρ · u for topology density design variables (SIMP model).

DV config:
  "type": "topology_density"
  "eids": [1, 2, 3, ...]       — element IDs with density variables
  "densities": {"1": 0.5, ...} — current density per element (ρ ∈ [ρ_min, 1])
  "penalization": 3.0           — SIMP penalization exponent p (default 3)
  "rho_min": 1e-3               — minimum density to avoid singularity (default 1e-3)

SIMP model: K_e(ρ) = ρ^p · K_e0
Derivative:  dK_e/dρ = p · ρ^(p-1) · K_e0 = (p/ρ) · K_e(ρ)

Since K_e(ρ) is the current element stiffness (as assembled), we just need
dK_e/dρ = (p/ρ) · K_e_current. No need to recover K_e0 separately.
"""
function _dKdx_u_topology_density(dv, model, id_map, node_coords, node_R, u_global, ndof)
    eids = [Int(e) for e in dv["eids"]]
    densities = dv["densities"]
    p = Float64(get(dv, "penalization", 3.0))
    pseudo_load = zeros(ndof)

    pshells = model["PSHELLs"]
    mats = model["MATs"]

    for eid in eids
        eid_str = string(eid)
        rho = Float64(get(densities, eid_str, 1.0))

        # Shell elements
        if haskey(model["CSHELLs"], eid_str)
            el = model["CSHELLs"][eid_str]
            ed = _shell_elem_local_data(el, model, id_map, node_coords, node_R)
            if isnothing(ed); continue; end

            h = ed.prop["T"]; E = ed.mat["E"]; nu = ed.mat["NU"]
            is_pcomp = get(ed.prop, "TYPE", "") == "PCOMP_CLT"

            # Compute K_e0 at full density (ρ=1)
            if is_pcomp && haskey(ed.prop, "Cm")
                Ke0 = ed.n_nodes == 4 ?
                    FEM.stiffness_quad4_matrices(ed.lc, ed.prop["Cm"], ed.prop["Cb"], ed.prop["Cs"],
                        h, get(ed.prop, "E_ref", E); Bmb=get(ed.prop, "Bmb", nothing), k6rot=ed.k6rot) :
                    FEM.stiffness_tria3_matrices(ed.lc, ed.prop["Cm"], ed.prop["Cb"], ed.prop["Cs"],
                        h, get(ed.prop, "E_ref", E); Bmb=get(ed.prop, "Bmb", nothing), k6rot=ed.k6rot)
            else
                Ke0 = ed.n_nodes == 4 ?
                    FEM.stiffness_quad4(ed.lc, E, nu, h; k6rot=ed.k6rot) :
                    FEM.stiffness_tria3(ed.lc, E, nu, h; k6rot=ed.k6rot)
            end

            # dK_e/dρ = (p/ρ) · K_e_current  (K_e_current already includes ρ^p scaling)
            dKe = (p / max(rho, 1e-30)) * Ke0
            _scatter_elem_contribution!(pseudo_load, ed.T_mat, dKe, u_global, ed.dofs, ed.ndof_elem)
            continue
        end

        # Beam elements use their actual orientation, offsets, neutral-axis
        # coupling and releases, just as in the forward stiffness.
        bd = _get_beam_element_data(parse(Int,string(eid)), model, id_map, node_coords, node_R)
        if bd !== nothing
            dKe = p * rho^(p - 1) * bd.Ke_loc
            _scatter_elem_contribution!(pseudo_load, bd.T12, dKe, u_global, bd.dofs, 12)
            continue
        end

        # Rod elements
        prods = get(model, "PRODs", Dict())
        for (_, rod) in get(model, "CRODs", Dict())
            if string(get(rod, "ID", -1)) != eid_str; continue; end
            prop = get(prods, string(rod["PID"]), nothing)
            if isnothing(prop); continue; end
            mat = get(mats, string(prop["MID"]), nothing)
            if isnothing(mat); continue; end
            if !haskey(id_map, rod["GA"]) || !haskey(id_map, rod["GB"]); continue; end
            i1, i2 = id_map[rod["GA"]], id_map[rod["GB"]]
            rd = _rod_local_frame_and_transform(i1, i2, node_coords, node_R)
            if isnothing(rd); continue; end

            Ke0 = _rod_stiffness_inline(rd.L, mat["E"], mat["G"], prop["A"], prop["J"])
            dKe = p * rho^(p - 1) * Ke0
            _scatter_elem_contribution!(pseudo_load, rd.T12, dKe, u_global, rd.dofs, 12)
            break
        end

        # Solid elements
        for (_, el) in get(model, "CSOLIDs", Dict())
            if string(get(el, "ID", -1)) != eid_str; continue; end
            sd = _solid_elem_data(el, model, id_map, node_coords, node_R)
            if isnothing(sd); continue; end
            Ke0 = _solid_stiffness(sd.etype, sd.nn, sd.coords, sd.mat["E"], sd.mat["NU"])
            if isnothing(Ke0); continue; end
            dKe = p * rho^(p - 1) * Ke0
            _scatter_elem_contribution!(pseudo_load, sd.T_mat, dKe, u_global, sd.dofs, sd.ndof_elem)
            break
        end
    end

    return pseudo_load
end

# ============================================================================
# Per-group decomposition (separate sensitivity per PID or MID)
# ============================================================================

"""
    compute_dKdx_u_per_group(dv, model, id_map, node_coords, node_R, u_global, ndof)

Returns Dict{String, Vector{Float64}} with separate pseudo-load per group (PID/MID/EID/GRID).
Uses the DV_REGISTRY to determine group key field and prefix.
"""
function compute_dKdx_u_per_group(dv, model, id_map, node_coords, node_R, u_global, ndof)
    dv_type = dv["type"]
    if !haskey(DV_REGISTRY, dv_type)
        error("[ADJOINT] Unsupported DV type for per-group: $dv_type")
    end
    reg = DV_REGISTRY[dv_type]

    # Single-variable types (no group key field)
    if reg.key_field == ""
        label = _single_dv_label(dv)
        return Dict(label => compute_dKdx_u(dv, model, id_map, node_coords, node_R, u_global, ndof))
    end

    # Multi-group types: split by group key and compute each separately
    return _per_group_by_key(dv, reg.key_field, reg.prefix, dv_type, model, id_map, node_coords, node_R, u_global, ndof)
end

"""Generate label for single-variable DV types (node_coord, etc.)."""
function _single_dv_label(dv)
    dv_type = dv["type"]
    if dv_type == "node_coord"
        return "GRID_$(Int(dv["grid"]))_$(Int(dv["comp"]))"
    else
        return dv["id"]
    end
end

function _per_group_by_key(dv, key_field, prefix, dv_type, model, id_map, node_coords, node_R, u_global, ndof)
    ids = dv[key_field]
    result = Dict{String, Vector{Float64}}()
    for id_val in ids
        id_str = string(Int(id_val))
        # Copy the full DV dict, overriding type and narrowing the group key
        dv_single = copy(dv)
        dv_single["type"] = dv_type
        dv_single[key_field] = [Int(id_val)]
        result["$(prefix)_$id_str"] = compute_dKdx_u(dv_single, model, id_map, node_coords, node_R, u_global, ndof)
    end
    return result
end
