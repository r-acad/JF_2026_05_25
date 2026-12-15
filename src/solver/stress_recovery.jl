# stress_recovery.jl — Element stress/force/strain recovery

@inline function _stress_entry_public_id(key, entry)
    if entry isa AbstractDict && haskey(entry, "ID")
        value = entry["ID"]
        parsed = tryparse(Int, string(value))
        parsed !== nothing && return parsed
    end
    parsed = tryparse(Int, string(key))
    parsed !== nothing && return parsed
    m = match(r"^-?\d+", string(key))
    m !== nothing && return parse(Int, m.match)
    return 0
end

"""Ordered eigenvalues of a symmetric 2D tensor (xy is tensor shear)."""
@inline function _recovery_principal_2d(xx, yy, xy)
    # Preserve small diagonal entries even when their ratio would underflow.
    iszero(xy) && return (max(xx, yy), min(xx, yy))
    scale = max(abs(xx), abs(yy), abs(xy))
    a, b, c = xx / scale, yy / scale, xy / scale
    mean = (a + b) / 2
    radius = hypot((a - b) / 2, c)
    # Evaluate the larger-magnitude root without cancellation, then use the
    # determinant/root identity for the other. Divide before multiplying to
    # avoid squaring large dimensional components.
    large = (mean + copysign(radius, mean)) * scale
    if !isfinite(large)
        return ((mean + radius) * scale, (mean - radius) * scale)
    end
    hi, lo = abs(xx) >= abs(yy) ? (xx, yy) : (yy, xx)
    small = (hi / large) * lo - (xy / large) * xy
    return (max(large, small), min(large, small))
end

"""A blank PSHELL fiber follows T; a supplied distance remains fixed.
Legacy dictionaries without provenance treat present Z fields as explicit.
"""
@inline _pshell_stress_fiber_is_default(prop, key) =
    !haskey(prop, key) || get(prop, key * "_DEFAULT", false)

@inline function _pshell_stress_fiber_distance(prop, key)
    if _pshell_stress_fiber_is_default(prop, key)
        return (key == "Z1" ? -0.5 : 0.5) * prop["T"]
    end
    return prop[key]
end

@inline _pshell_stress_fibers_are_default(prop) =
    _pshell_stress_fiber_is_default(prop, "Z1") && _pshell_stress_fiber_is_default(prop, "Z2")

"""Engineering in-plane strain in axes rotated by `angle` from the source axes."""
@inline function _recovery_rotate_engineering_strain(e, angle)
    c, s = cos(angle), sin(angle)
    x, y, g = e
    [c*c*x+s*s*y+c*s*g, s*s*x+c*c*y-c*s*g,
     2c*s*(y-x)+(c*c-s*s)*g]
end

"""Explicit physical ply-face fields, separate from the legacy z1/z2 schema.

The recovered shell membrane strain and curvature are transformed into the
same laminate axes as the constitutive operator, then into each ply's axes.
Both faces of every ply are sampled at the element recovery location. These
are in-plane plane-stress fields; no transverse/interlaminar failure is implied.
Research settings with separate membrane/bending material frames do not define
one physical ply frame, so that case remains explicitly unavailable.
"""
function _recovery_ply_face_rows(prop, mats, eps_mem, kappa, membrane_angle, bending_angle)
    unavailable(note) = (Any[], Any[], note)
    abs(membrane_angle-bending_angle) <= 1e-10 ||
        return unavailable("Ply-face recovery unavailable: membrane and bending use different constitutive frames.")
    all(isfinite, eps_mem) && all(isfinite, kappa) ||
        return unavailable("Ply-face recovery unavailable: nonfinite generalized shell strain.")
    data = get(prop, "PLY_DATA", nothing)
    data isa AbstractVector && !isempty(data) ||
        return unavailable("Ply-face recovery unavailable: original laminate plies are missing.")
    membrane = _recovery_rotate_engineering_strain(eps_mem, membrane_angle)
    curvature = _recovery_rotate_engineering_strain(kappa, bending_angle)
    strain_rows, stress_rows = Any[], Any[]
    for (ip, pd) in enumerate(data)
        mid = get(pd, "mid", nothing)
        mid isa Integer || return unavailable("Ply-face recovery unavailable: a ply material ID is missing.")
        mat = get(mats, string(mid), nothing)
        mat isa AbstractDict || return unavailable("Ply-face recovery unavailable: a ply material is missing.")
        type = haskey(mat,"E1") ? "MAT8" :
            (haskey(mat,"G11") || get(mat,"TYPE","")=="MAT2") ? "unsupported" :
            haskey(mat,"E") ? "MAT1" : "unsupported"
        type == "unsupported" && return unavailable("Ply-face recovery unavailable: unsupported ply material.")
        lower, upper, theta = get(pd,"z_bot",nothing), get(pd,"z_top",nothing), get(pd,"theta",nothing)
        all(v -> v isa Real && isfinite(v), (lower, upper, theta)) && upper > lower ||
            return unavailable("Ply-face recovery unavailable: ply geometry is missing or invalid.")
        Q = get(pd,"Qbar",nothing)
        Q isa AbstractMatrix && size(Q)==(3,3) && all(isfinite,Q) ||
            return unavailable("Ply-face recovery unavailable: ply constitutive matrix is missing or invalid.")
        meta = Dict{String,Any}("ply"=>ip,"material_id"=>Int(mid),"material_type"=>type,
            "angle_deg"=>Float64(theta),"z_bottom"=>Float64(lower),"z_top"=>Float64(upper))
        strain, stress = copy(meta), copy(meta)
        angle = deg2rad(theta); c, s = cos(angle), sin(angle)
        for (face,z) in (("bottom",lower),("top",upper))
            laminate_strain = membrane .+ z .* curvature
            e = _recovery_rotate_engineering_strain(laminate_strain, angle)
            sigma = Q * laminate_strain
            sx, sy, txy = sigma
            s1 = c*c*sx+s*s*sy+2c*s*txy
            s2 = s*s*sx+c*c*sy-2c*s*txy
            t12 = c*s*(sy-sx)+(c*c-s*s)*txy
            all(isfinite,e) && all(isfinite,(s1,s2,t12)) ||
                return unavailable("Ply-face recovery unavailable: nonfinite ply response.")
            strain[face] = Dict("e1"=>e[1],"e2"=>e[2],"g12"=>e[3])
            stress[face] = Dict("s1"=>s1,"s2"=>s2,"t12"=>t12,
                "von_mises"=>sqrt(s1*s1-s1*s2+s2*s2+3t12*t12))
        end
        push!(strain_rows,strain);push!(stress_rows,stress)
    end
    return strain_rows, stress_rows, "Every ply bottom/top at the element recovery location; ply material axes, engineering shear strain. In-plane fields only; no transverse/interlaminar failure check."
end

# 2026-08-05: the CTRIA3 macro-quad moment blend (edge-connectivity-weighted
# average of virtual-sub-quad moments into interior-triangle recovery) was
# removed together with the macro-quad construction itself. Recovery is now
# the element's own constant-curvature field, consistent with the MITC3
# stiffness promoted 2026-08-01 and with the reference's element-local
# CTRIA3 recovery.

@inline function _quad4_equilibrium_shear_from_bending(coords::AbstractMatrix, M_corners::AbstractMatrix)
    dNdr = (-0.25, 0.25, 0.25, -0.25)
    dNds = (-0.25, -0.25, 0.25, 0.25)
    J11 = dNdr[1]*coords[1,1] + dNdr[2]*coords[2,1] + dNdr[3]*coords[3,1] + dNdr[4]*coords[4,1]
    J12 = dNdr[1]*coords[1,2] + dNdr[2]*coords[2,2] + dNdr[3]*coords[3,2] + dNdr[4]*coords[4,2]
    J21 = dNds[1]*coords[1,1] + dNds[2]*coords[2,1] + dNds[3]*coords[3,1] + dNds[4]*coords[4,1]
    J22 = dNds[1]*coords[1,2] + dNds[2]*coords[2,2] + dNds[3]*coords[3,2] + dNds[4]*coords[4,2]
    detJ = J11*J22 - J12*J21
    if abs(detJ) < 1e-12
        return nothing
    end
    invJ = [J22 -J12; -J21 J11] / detJ

    deriv_nat(vals) = (
        dNdr[1]*vals[1] + dNdr[2]*vals[2] + dNdr[3]*vals[3] + dNdr[4]*vals[4],
        dNds[1]*vals[1] + dNds[2]*vals[2] + dNds[3]*vals[3] + dNds[4]*vals[4],
    )

    function deriv_phys(vals)
        ddr, dds = deriv_nat(vals)
        grad = invJ * [ddr, dds]
        return grad[1], grad[2]
    end

    mx = view(M_corners, :, 1)
    my = view(M_corners, :, 2)
    dmx_dx, _ = deriv_phys(mx)
    _, dmy_dy = deriv_phys(my)
    return [dmx_dx, dmy_dy]
end

@inline function _quad4_blend_recovered_shear(current_Q::AbstractVector, eq_Q)
    eq_Q === nothing && return collect(current_Q)
    Q_out = [Float64(current_Q[1]), Float64(current_Q[2])]
    for i in 1:2
        eqi = Float64(eq_Q[i])
        !isfinite(eqi) && continue
        if abs(eqi) < abs(Q_out[i])
            Q_out[i] = eqi
        end
    end
    return Q_out
end


"""Whether two MAT1 IDs define the same mechanical shell law.

Material IDs and density are bookkeeping/mass data, not elastic recovery terms.
Keep temperature-dependent aliases separate until their active laws are known.
"""
function _pshell_equivalent_mat1_law(model, left::Int, right::Int)
    left == right && return true
    get(model,"_active_temp_sid",nothing) === nothing || return false
    mats=get(model,"MATs",Dict())
    a=get(mats,string(left),nothing);b=get(mats,string(right),nothing)
    a isa AbstractDict && b isa AbstractDict || return false
    get(a,"TYPE","MAT1")=="MAT1" && get(b,"TYPE","MAT1")=="MAT1" || return false
    # A separately supplied G determines transverse shear; do not replace it
    # by the E/nu relation or overlook a different MID3 law.
    for key in ("E","NU","G")
        av=get(a,key,nothing);bv=get(b,key,nothing)
        av isa Real && bv isa Real && isfinite(av) && isfinite(bv) && av==bv || return false
    end
    true
end

"""True when the legacy isotropic shell recovery/local derivative omits constitutive terms."""
function _pshell_local_constitutive_gap(prop, model; equivalent_materials::Bool=false)
    get(prop, "TYPE", "") == "PCOMP_CLT" && return false
    mid1 = Int(get(prop, "MID", 0))
    bending_active = get(prop, "BEND_RATIO", 1.0) > 1e-12
    mid4 = bending_active && solver_env_bool("JFEM_PSHELL_MID4_BMB", true) ? Int(get(prop, "MID4", 0)) : 0
    mid4 > 0 && return true
    mats = get(model, "MATs", Dict())
    for mid in (mid1, bending_active ? Int(get(prop, "MID2", 0)) : 0,
                      bending_active ? Int(get(prop, "MID3", 0)) : 0)
        mid > 0 || continue
        if mid != mid1
            equivalent_materials && _pshell_equivalent_mat1_law(model,mid1,mid) || return true
        end
        mat = get(mats, string(mid), nothing)
        mat !== nothing && get(mat, "TYPE", "") in ("MAT2", "MAT8") && return true
    end
    return false
end

# Work-conjugate output for the ordinary homogeneous isotropic shell law.
# More general constitutive or geometric branches retain their own contracts.
# Uniform physical-shear work is valid after the ordinary normal-moment
# displacement map. This selector only adds the previously omitted active
# normal recovery route; it does not select a different section strain law.
function _quad4_normal_moment_reference_backend(model)
    root=parentmodule(@__MODULE__)
    return root.backend_from_model(model) isa root.ReferenceParityBackend
end

function _quad4_normal_moment_mean_shear_enabled(model, snorm_pq, curvature;
        reference_backend::Bool=_quad4_normal_moment_reference_backend(model))
    get(model,"SOL",101) in (101,105) || return false
    reference_backend || return false
    snorm_pq !== nothing && curvature === nothing || return false
    snorm_curvature_enabled() && FEM.quad4_snorm_normal_moment_mode() || return false
    snorm_director_enabled() && return false
    shell_projected_reference_offset_enabled(model) || return false
    solver_env_bool("JFEM_Q4_SNORM_TRANSFORM_ONLY",false) && return false
    FEM.fem_env_bool("JFEM_Q4_WARP_TRANSFORM",true) || return false
    lowercase(strip(get(ENV,"JFEM_Q4_KERNEL_STATIC",get(ENV,"JFEM_Q4_KERNEL","macneal")))) == "macneal" || return false
    any(key -> solver_env_bool(key,false), (
        "JFEM_SOL101_Q4_ISO_EXACT_MEMBRANE", "JFEM_SOL101_Q4_PCOMP_EXACT_MEMBRANE",
        "JFEM_SOL105_STATIC_PCOMP_EXACT_MEMBRANE", "JFEM_SOL105_STATIC_FLAT_PCOMP_DKMQ",
        "JFEM_Q4_MACNEAL_RIGID_SHEAR_FORCE")) && return false
    solver_env_float("JFEM_Q4_MACNEAL_ASPECT_MAX",1e30) >= 1e30 || return false
    all(solver_env_float(key,1.0)==1.0 for key in (
        "JFEM_Q4_MACNEAL_BENDING_SCALE", "JFEM_Q4_MACNEAL_CURVED_BENDING_SCALE",
        "JFEM_Q4_MACNEAL_BENDING_ISOLATED_SCALE", "JFEM_Q4_STATIC_COMPONENT_CM_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CM11_SCALE", "JFEM_Q4_STATIC_COMPONENT_CM22_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CM66_SCALE", "JFEM_Q4_STATIC_COMPONENT_CB_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CS_SCALE", "JFEM_Q4_STATIC_COMPONENT_BMB_SCALE")) || return false
    return true
end

function _pshell_macneal_mean_shear_data(model, prop, mat, coords, coords3d, snorm_pq, curvature;
        reference_backend::Bool=_quad4_normal_moment_reference_backend(model))
    get(prop, "TYPE", "") == "PCOMP_CLT" && return nothing
    # Parsed MAT1 dictionaries predate the optional material TYPE metadata.
    get(mat, "TYPE", "MAT1") == "MAT1" || return nothing
    _pshell_local_constitutive_gap(prop, model; equivalent_materials=true) && return nothing
    sol = get(model, "SOL", 101)
    # SOL106 retains this same linear transverse-shear energy, including
    # explicit formal membrane methods. Recover its work-conjugate mean Q.
    sol in (101, 105, 106) || return nothing
    curvature === nothing || return nothing
    normal_moment_shear = _quad4_normal_moment_mean_shear_enabled(model,snorm_pq,curvature;reference_backend)
    (snorm_pq === nothing || all(iszero, snorm_pq) || normal_moment_shear) || return nothing
    lowercase(strip(get(ENV, "JFEM_Q4_KERNEL_STATIC", get(ENV, "JFEM_Q4_KERNEL", "macneal")))) == "macneal" || return nothing
    all(solver_env_float(key, 1.0) == 1.0 for key in (
        "JFEM_Q4_MACNEAL_BENDING_SCALE", "JFEM_Q4_MACNEAL_CURVED_BENDING_SCALE",
        "JFEM_Q4_MACNEAL_BENDING_ISOLATED_SCALE", "JFEM_Q4_STATIC_COMPONENT_CM_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CM11_SCALE", "JFEM_Q4_STATIC_COMPONENT_CM22_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CM66_SCALE", "JFEM_Q4_STATIC_COMPONENT_CB_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CS_SCALE", "JFEM_Q4_STATIC_COMPONENT_BMB_SCALE")) || return nothing
    any(key -> solver_env_bool(key, false), (
        "JFEM_Q4_MACNEAL_RIGID_SHEAR_FORCE", "JFEM_SOL101_Q4_ISO_EXACT_MEMBRANE")) && return nothing
    solver_env_float("JFEM_Q4_MACNEAL_ASPECT_MAX", 1e30) >= 1e30 || return nothing
    h = Float64(get(prop, "T", 0.0))
    br = Float64(get(prop, "BEND_RATIO", 1.0))
    tst = Float64(get(prop, "TS_T", 5 / 6))
    h > 0 && br > 1e-12 && tst > 0 && all(isfinite, (h, br, tst)) || return nothing
    C = pshell_plane_stress_matrix(mat, 0.0)
    Cs, _ = shell_transverse_shear_matrix(mat, h, tst)
    all(isfinite, C) && all(isfinite, Cs) && isposdef(Symmetric(C)) && isposdef(Symmetric(Cs)) || return nothing
    rigid = get(prop, "MID3", 0) == 0 && ((sol == 101 &&
        solver_env_bool("JFEM_SOL101_PSHELL_BLANK_MID3_RIGID_SHEAR", true)) ||
        (sol == 105 && solver_env_bool("JFEM_SOL105_PSHELL_BLANK_MID3_RIGID_SHEAR", true)))
    # The caller still owns the physical reference-offset/CD displacement.
    # P includes normal-moment and finite-warp transport exactly once.
    warp = normal_moment_shear ? FEM.quad4_physical_displacement_map(coords,coords3d,snorm_pq) :
        coords3d === nothing || !FEM.fem_env_bool("JFEM_Q4_WARP_TRANSFORM", true) ? nothing :
        FEM.quad4_finite_warp_displacement_map(coords, coords3d)
    return (A=h * C, D=br * h^3 / 12 * C, Cs=Cs, h=h, rigid=rigid, warp=warp)
end

"""Bounded center recovery for homogeneous anisotropic rectangular PSHELLs.
The common MID1/MID2 identifies a physical through-thickness tensor. MID3
supplies an independent positive transverse law. Corners and other shell
formulations retain their unavailable-field status.
"""
function _pshell_rectangular_anisotropic_recovery_data(model,prop,el,id_map,X,snorm_normals;
        corner_thickness::Bool=false)
    get(prop,"TYPE","")=="PCOMP_CLT" && return nothing
    get(model,"SOL",101) in (corner_thickness ? (101,103,105) : (101,105)) || return nothing
    nids=get(el,"NODES",Int[]);length(nids)==4 || return nothing
    all(k->get(id_map,k,0)>0,nids) || return nothing
    mid=Int(get(prop,"MID",0));mid>0 && Int(get(prop,"MID2",0))==mid || return nothing
    Int(get(prop,"MID3",0))>0 && Int(get(prop,"MID4",0))==0 || return nothing
    br=Float64(get(prop,"BEND_RATIO",1.))
    (corner_thickness ? isfinite(br)&&br>0 : br==1.) || return nothing
    corner_data=corner_thickness ? shell_corner_thickness_data(el,prop) : nothing
    h=corner_data===nothing ? Float64(get(prop,"T",0.)) : corner_data.reference_thickness
    isfinite(h)&&h>0 || return nothing
    tst=Float64(get(prop,"TS_T",5/6));isfinite(tst)&&tst>0 || return nothing
    (corner_thickness || iszero(get(el,"ZOFFS",0.))) || return nothing
    get(model,"_active_temp_sid",nothing)===nothing || return nothing
    (corner_thickness || all(k->!haskey(snorm_normals,id_map[k]),nids)) || return nothing
    # Experimental kinematics have separate force-recovery contracts. An
    # explicitly supplied research option must not silently select this path.
    for key in keys(ENV)
        any(p->startswith(key,p),("JFEM_Q4_","JFEM_PSHELL_","JFEM_MAT8_",
            "JFEM_SOL101_","JFEM_SOL105_STATIC_","JFEM_PARAM_SNORM")) && return nothing
    end
    mats=get(model,"MATs",Dict());mat=get(mats,string(mid),nothing)
    mat!==nothing && get(mat,"TYPE","MAT1") in (corner_thickness ? ("MAT1","MAT2","MAT8") : ("MAT2","MAT8")) || return nothing
    required=get(mat,"TYPE","")=="MAT8" ? ("E1","E2","NU12","G12") :
        get(mat,"TYPE","MAT1")=="MAT1" ? ("E","NU") : ("G11","G12","G13","G22","G23","G33")
    all(k->get(mat,k,nothing) isa Real && isfinite(mat[k]),required) || return nothing
    shear=get(mats,string(prop["MID3"]),nothing);shear===nothing && return nothing
    typ=get(shear,"TYPE","MAT1");typ in ("MAT1","MAT2","MAT8") || return nothing
    if typ=="MAT2"
        all(iszero(get(shear,k,0.)) for k in ("G13","G23","G33")) || return nothing
    elseif typ=="MAT8"
        get(shear,"G1Z",0.)>0 && get(shear,"G2Z",0.)>0 || return nothing
    end
    p=[SVector{3}(X[id_map[k],:]) for k in nids]
    v1,v2,v3=shell_element_frame_quad4(p...,q4_frame_mode_from_env("JFEM_Q4_FRAME_MODE_STATIC"))
    if corner_thickness
        pq=snorm_element_pq(v1,v2,v3,[id_map[k] for k in nids],snorm_normals)
        (pq===nothing || !snorm_quad4_field_is_active(pq,p,v1,v3)) || return nothing
    end
    center=sum(p)/4;xy=[dot(q-center,v) for q in p,v in (v1,v2)]
    (corner_thickness || FEM.quad4_is_axis_aligned_rectangle(xy)) || return nothing
    xyz=reduce(vcat,permutedims.(p))
    (corner_thickness || FEM.quad4_finite_warp_displacement_map(xy,xyz)===nothing) || return nothing
    beta=shell_pcomp_material_rotation(:element,v1,v2,v3,p[1],p[2],
        deg2rad(Float64(get(el,"THETA",0.))),shell_material_coordinate_id(el),model["CORDs"])
    C=pshell_plane_stress_matrix(mat,beta)
    Cs,_=shell_transverse_shear_matrix(shear,h,tst,beta)
    all(isfinite,C)&&all(isfinite,Cs)&&isposdef(Symmetric(C))&&isposdef(Symmetric(Cs)) || return nothing
    (C=C,Cm=h*C,Cb=(br*h^3/12)*C,Cs=Cs,h=h)
end

"""Actual homogeneous PSHELL section for ordinary projected MacNeal output.

MID1 and MID2 may use distinct IDs with the same in-plane tensor. MID3 is
an independent physical transverse-shear law. MID4/thermal/research branches
still require their separate recovery contract; this does not relax AD guards.
"""
function _pshell_homogeneous_recovery_data(model,prop,el,id_map,X,snorm_normals)
    get(prop,"TYPE","")=="PCOMP_CLT" && return nothing
    get(model,"SOL",101) in (101,105) || return nothing
    nids=get(el,"NODES",Int[]);length(nids)==4 || return nothing
    all(k->get(id_map,k,0)>0,nids) || return nothing
    mid=Int(get(prop,"MID",0));mid2=Int(get(prop,"MID2",0));mid3=Int(get(prop,"MID3",0))
    min(mid,mid2,mid3)>0 && Int(get(prop,"MID4",0))==0 || return nothing
    get(model,"_active_temp_sid",nothing)===nothing || return nothing
    br=Float64(get(prop,"BEND_RATIO",1.));br==1. || return nothing
    h=Float64(get(prop,"T",0.));tst=Float64(get(prop,"TS_T",5/6))
    h>0 && tst>0 && all(isfinite,(h,tst)) || return nothing
    for key in keys(ENV)
        any(p->startswith(key,p),("JFEM_Q4_","JFEM_PSHELL_","JFEM_MAT8_",
            "JFEM_SOL101_","JFEM_SOL105_STATIC_","JFEM_PARAM_SNORM")) && return nothing
    end
    mats=get(model,"MATs",Dict());a=get(mats,string(mid),nothing)
    b=get(mats,string(mid2),nothing);shear=get(mats,string(mid3),nothing)
    all(m->m isa AbstractDict && get(m,"TYPE","MAT1") in ("MAT1","MAT2","MAT8"),(a,b,shear)) || return nothing
    # A physical fiber stress exists because both in-plane material laws are
    # identical, not merely because their numerical IDs happen to agree.
    C0=pshell_plane_stress_matrix(a,0.);D0=pshell_plane_stress_matrix(b,0.)
    C0==D0 || return nothing
    p=[SVector{3}(X[id_map[k],:]) for k in nids]
    indices=[id_map[k] for k in nids]
    v1,v2,v3=shell_element_frame_quad4(p...,q4_frame_mode_from_env("JFEM_Q4_FRAME_MODE_STATIC"))
    v1,v2,v3=apply_snorm_to_frame(v1,v2,v3,indices,snorm_normals)
    pq=snorm_element_pq(v1,v2,v3,indices,snorm_normals)
    pq!==nothing && !snorm_quad4_field_is_active(pq,p,v1,v3) && (pq=nothing)
    snorm_director_enabled() && return nothing
    pq===nothing || FEM.quad4_snorm_normal_moment_mode() || return nothing
    center=sum(p)/4;xy=[dot(q-center,v) for q in p,v in (v1,v2)]
    xyz=reduce(vcat,permutedims.(p))
    theta=deg2rad(Float64(get(el,"THETA",0.)))
    mcid=shell_material_coordinate_id(el)
    beta=shell_material_coordinate_active(mcid,model["CORDs"]) ?
        shell_pcomp_material_rotation(:element,v1,v2,v3,p...,theta,mcid,model["CORDs"]) :
        shell_material_rotation_from_g12(v1,v2,v3,p[1],p[2],theta)
    C=pshell_plane_stress_matrix(a,beta);Cs,_=shell_transverse_shear_matrix(shear,h,tst,beta)
    all(isfinite,C)&&all(isfinite,Cs)&&isposdef(Symmetric(C))&&isposdef(Symmetric(Cs)) || return nothing
    diagonal=max(norm(p[3]-p[1]),norm(p[4]-p[2]))
    warp=maximum(abs,FEM.quad4_local_z_from_coords3d(xyz))/max(diagonal,1e-12)
    compatible=q4_pshell_mat2_membrane_projection(get(a,"TYPE","")=="MAT2",warp;snorm_pq=pq)
    (C=C,Cm=h*C,Cb=(h^3/12)*C,Cs=Cs,h=h,compatible=compatible,beta=beta)
end

# Default projected MacNeal PCOMP branch, shared by physical recovery and
# analytic response tangents. Alternate/research operators retain their own
# recovery contracts. No geometric or constitutive threshold is calibrated.
function q4_pcomp_compatible_recovery_enabled(model, prop, coords, coords3d, snorm_pq)
    get(model,"SOL",101) in (101,105) || return false
    get(prop,"TYPE","")=="PCOMP_CLT" || return false
    get(prop,"IS_ISOTROPIC",nothing) isa Bool || return false
    all(get(prop,k,nothing) isa AbstractMatrix for k in ("Cm","Cb","Cs")) || return false
    B=get(prop,"Bmb",nothing)
    (B===nothing || all(iszero,B)) || return false
    # Alternative automatic/warp-switched material-axis routes need their
    # own four-corner recovery contract; keep this correction on the proven
    # default axis convention (including explicit THETA and MCID cards).
    q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_STATIC") === :element || return false
    (q4_pcomp_auto_global_x_enabled() || q4_flat_pcomp_auto_g12_enabled()) && return false
    # Only the common normal-moment kinematic composition is validated here.
    (snorm_pq===nothing || all(iszero,snorm_pq) || FEM.quad4_snorm_normal_moment_mode()) || return false
    curvature_keys=("JFEM_SOL101_Q4_PCOMP_EXACT_MEMBRANE","JFEM_SOL105_STATIC_PCOMP_EXACT_MEMBRANE",
        "JFEM_SOL105_STATIC_FLAT_PCOMP_DKMQ","JFEM_Q4_MACNEAL_RIGID_SHEAR_FORCE")
    any(k->solver_env_bool(k,false),curvature_keys) && return false
    lowercase(strip(get(ENV,"JFEM_Q4_KERNEL_STATIC",get(ENV,"JFEM_Q4_KERNEL","macneal"))))=="macneal" || return false
    all(solver_env_float(k,1.0)==1.0 for k in (
        "JFEM_Q4_MACNEAL_BENDING_SCALE","JFEM_Q4_MACNEAL_CURVED_BENDING_SCALE",
        "JFEM_Q4_MACNEAL_BENDING_ISOLATED_SCALE","JFEM_Q4_STATIC_COMPONENT_CM_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CM11_SCALE","JFEM_Q4_STATIC_COMPONENT_CM22_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CM66_SCALE","JFEM_Q4_STATIC_COMPONENT_CB_SCALE",
        "JFEM_Q4_STATIC_COMPONENT_CS_SCALE","JFEM_Q4_STATIC_COMPONENT_BMB_SCALE")) || return false
    # The default flat-kernel classification is deliberately independent of
    # finite warp when its equilibrium multiplier is enabled, exactly as K.
    diagonal=maximum(norm(view(coords3d,i,:)-view(coords3d,j,:)) for (i,j) in ((1,3),(2,4)))
    warp=maximum(abs,FEM.quad4_local_z_from_coords3d(coords3d))/max(diagonal,1e-12)
    flat_default=fem_env_bool_solver_warp_transform() ? 1e30 : 1e-2
    is_flat=warp < max(solver_env_float("JFEM_Q4_FLAT_TOL_REL",flat_default),1e-12)
    warp < max(solver_env_float("JFEM_Q4_MACNEAL_WARP_TOL",1e-2),1e-12) || return false
    q4_local_edge_aspect_ratio(coords) <= max(solver_env_float("JFEM_Q4_MACNEAL_ASPECT_MAX",1e30),1.0) || return false
    material_ok=!get(prop,"IS_ISOTROPIC",false) ||
        (solver_env_bool("JFEM_Q4_SKEW_MEMBRANE_ALLOW_ISOTROPIC",true) && shell_membrane_is_isotropic(prop["Cm"]))
    q4_selective_center_membrane_enabled(material_ok,is_flat,B)
end

function _pshell_rectangular_anisotropic_center(coords,u,data;recover_resultants::Bool=true)
    dr,ds=FEM.shape_derivs_quad(0.,0.);d=([dr';ds']*coords)\[dr';ds']
    eps=zeros(3);kap=zeros(3)
    for k=1:4
        j=6(k-1)
        eps[1]+=d[1,k]*u[j+1];eps[2]+=d[2,k]*u[j+2]
        eps[3]+=d[2,k]*u[j+1]+d[1,k]*u[j+2]
        kap[1]+=d[1,k]*u[j+5];kap[2]-=d[2,k]*u[j+4]
        kap[3]+=d[2,k]*u[j+5]-d[1,k]*u[j+4]
    end
    lower=eps-(data.h/2)*kap;upper=eps+(data.h/2)*kap
    # Compact SOL105 export consumes only the two fiber stresses and strains.
    # Keep their arithmetic identical while avoiding discarded force products
    # and the MacNeal transverse-shear workspace.
    if recover_resultants
        q=FEM.quad4_macneal_center_shear_resultant(coords,u,data.Cb,data.Cs,data.h;Cm=data.Cm)
        return data.Cm*eps,-data.Cb*kap,q,data.C*lower,data.C*upper,lower,upper
    end
    nothing,nothing,nothing,data.C*lower,data.C*upper,lower,upper
end

# Validation cache is local to one recovery invocation. It contains no frame,
# THETA/MCID transform, constitutive result or output row from another element.
function _recovery_compact_ply_data_safe(ply_data)
    ply_data isa Vector && !isempty(ply_data) || return false
    for pd in ply_data
        pd isa Dict || return false
        Qbar=get(pd,"Qbar",nothing)
        Qbar isa Matrix{Float64} && size(Qbar)==(3,3) && all(isfinite,Qbar) || return false
        zbot=get(pd,"z_bot",nothing);ztop=get(pd,"z_top",nothing)
        zbot isa Float64 && ztop isa Float64 && isfinite(zbot) && isfinite(ztop) || return false
    end
    return true
end

# The mean-force identity is used only with the same ordinary linear laminate
# operator as assembly. Other triangle routes retain their existing recovery.
function _tria3_pcomp_mean_shear_supported(model,prop,p1,p2,p3,indices,normals,pq)
    get(model,"SOL",101) in (101,103,105) || return false
    root = parentmodule(@__MODULE__)
    root.backend_from_model(model) isa root.ReferenceParityBackend || return false
    get(prop,"TYPE","") == "PCOMP_CLT" || return false
    all(haskey(prop,k) for k in ("Cm","Cb","Cs")) || return false
    lowercase(strip(FEM.fem_env_str("JFEM_TRIA3_PLATE_KERNEL","mitc3"))) == "mitc3" || return false
    snorm_director_enabled() && return false
    (pq === nothing || all(iszero,pq)) || return false
    if get(model,"SOL",101)==103
        q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_EIG") ==
            q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_STATIC") || return false
    end
    raw_normal = cross(p2-p1,p3-p1)
    normal_length = norm(raw_normal)
    isfinite(normal_length) && normal_length > 0 || return false
    normal = raw_normal / normal_length
    for idx in indices
        haskey(normals,idx) || continue
        ni=normals[idx]
        # A tilted recovery frame must not hide an active director map.
        norm(cross(normal,ni)) <= 64eps(Float64)*norm(ni) || return false
    end
    return true
end

"""Recover full shell rows, or only lazy SOL105 tuples into `static_fields`.
The compact request preserves unavailable-field diagnostics and skips unused
force/corner tables; the default retains the complete recovery schema.
"""
function recover_shell_stresses!(model, id_map, X, node_R, u_global, snorm_normals, stresses, results_json;
                                 static_fields=nothing, static_fields_capture=nothing, element_displacements=nothing)
    shells = model["CSHELLs"]
    # Restrict threaded recovery to ordinary static PSHELLs. Compact
    # preload, coupled, thermal and corotational routes keep their own state.
    if Threads.nthreads()>1 && length(shells)>=1024 && get(model,"SOL",101)==101 &&
       static_fields===nothing && static_fields_capture===nothing && element_displacements===nothing &&
       isempty(get(model,"MATT1s",())) && solver_env_bool("JFEM_THREADED_SHELL_RECOVERY",true) &&
       all(p->!haskey(p,"PLY_DATA") && !_pshell_local_constitutive_gap(p,model;equivalent_materials=true),
           values(model["PSHELLs"]))
        entries = collect(shells)
        parts = min(Threads.nthreads(),cld(length(entries),512))
        chunks = Vector{Tuple{Dict{Int,Float64},Dict{String,Any}}}(undef,parts)
        Threads.@threads for part in 1:parts
            lo = fld((part-1)*length(entries),parts)+1
            hi = fld(part*length(entries),parts)
            local_stress = Dict{Int,Float64}()
            rows = Dict{String,Any}(key=>Dict("quad4"=>Any[],"tria3"=>Any[])
                       for key in ("forces","forces_bilin","stresses","strains"))
            _recover_shell_batch!(model,id_map,X,node_R,u_global,snorm_normals,local_stress,
                rows,view(entries,lo:hi))
            chunks[part] = (local_stress,rows)
        end
        # Preserve the serial order of both output rows and diagnostic
        # element lists. The last element writing a description wins, as in
        # the serial loop. Partial/unsupported fields need global reporting.
        if all(chunk->!haskey(last(chunk),"solver_diagnostics"),chunks)
            for (local_stress,rows) in chunks
                merge!(stresses,local_stress)
                for key in ("forces","forces_bilin","stresses","strains"), shape in ("quad4","tria3")
                    isempty(rows[key][shape]) || append!(results_json[key][shape],rows[key][shape])
                end
                if haskey(rows,"recovery_diagnostics")
                    combined=get!(results_json,"recovery_diagnostics",Dict{String,Any}())
                    for (key,value) in rows["recovery_diagnostics"]
                        if value isa Vector{Int}
                            append!(get!(combined,key,Int[]),value)
                        else
                            combined[key]=value
                        end
                    end
                end
            end
            return nothing
        end
    end
    _recover_shell_batch!(model,id_map,X,node_R,u_global,snorm_normals,stresses,results_json,
        shells; static_fields, static_fields_capture, element_displacements)
end

function _recover_shell_batch!(model,id_map,X,node_R,u_global,batch_normals,stresses,results_json,
                               shells; static_fields=nothing, static_fields_capture=nothing, element_displacements=nothing)
    compact_ply_validity = static_fields === nothing ? nothing : IdDict{Any,Bool}()
    lc_buf = zeros(4,2)
    u_quad = zeros(24)
    u_tria = zeros(18)
    Rel_t = zeros(3,3)
    node_transform = zeros(3,3)
    coupled_shear_workspace = nothing
    q4_frame_mode = q4_frame_mode_from_env("JFEM_Q4_FRAME_MODE_STATIC")
    pcomp_axis_mode = q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_STATIC")
    reference_backend = _quad4_normal_moment_reference_backend(model)
    no_normals = empty(batch_normals)
    membrane_incomp_center_jacobian = q4_sol105_membrane_incomp_center_jacobian_enabled()

    for (id, el) in shells
        eid = _stress_entry_public_id(id, el)
        pid = string(el["PID"])
        if !haskey(model["PSHELLs"], pid); continue; end
        # Reference CQUADR uses the element frame even where it shares
        # nodes with a CQUAD4 that needs an active normal-moment map.
        is_cquadr = uppercase(string(get(el,"TYPE",""))) == "CQUADR"
        snorm_normals = is_cquadr && reference_backend ? no_normals : batch_normals
        normal_moment_reference_backend = reference_backend && !is_cquadr
        prop = model["PSHELLs"][pid]
        corner_data = shell_corner_thickness_data(el,prop)
        variable_thickness = corner_data!==nothing && !corner_data.uniform
        variable_triangle = variable_thickness && length(corner_data.thickness)==3
        triangle_section = variable_triangle ?
            shell_tria3_corner_section(model,prop,el,corner_data) : nothing
        if variable_triangle
            prop=copy(prop);prop["T"]=triangle_section.mean_thickness
        elseif corner_data!==nothing && corner_data.uniform
            # Ti belongs to the element; never change a shared property in place.
            prop=copy(prop);prop["T"]=corner_data.thickness[1]
        end
        reported_thickness=Float64(prop["T"])
        # Equal MAT1 aliases are physically equivalent for output recovery.
        # Derivative callers keep the strict ID-based default: perturbing one
        # independent material ID need not preserve that equivalence.
        constitutive_gap = _pshell_local_constitutive_gap(prop, model; equivalent_materials=true)
        anisotropic_center = if variable_thickness && !variable_triangle
            _pshell_rectangular_anisotropic_recovery_data(model,prop,el,id_map,X,snorm_normals;corner_thickness=true)
        elseif constitutive_gap
            _pshell_homogeneous_recovery_data(model,prop,el,id_map,X,snorm_normals)
        else
            nothing
        end
        variable_thickness && !variable_triangle && anisotropic_center===nothing && throw(ArgumentError(
            "Shell $eid nonuniform corner-thickness recovery requires ordinary projected PSHELL kinematics and compatible positive material laws"))
        if constitutive_gap && anisotropic_center === nothing
            diagnostic = get!(results_json, "recovery_diagnostics") do
                Dict{String,Any}("status" => "partial",
                    "unavailable_shell_eids" => Int[],
                    "unavailable_fields" => ["forces", "forces_bilin", "stresses", "strains"],
                    "reason" => "PSHELL anisotropic, independent-material or MID4 constitutive recovery is unsupported, including thermal anisotropic recovery.")
            end
            get!(diagnostic,"unavailable_shell_eids",Int[])
            union!(get!(diagnostic,"unavailable_fields",String[]),["forces","forces_bilin","stresses","strains"])
            get!(diagnostic,"reason","PSHELL anisotropic, independent-material or MID4 constitutive recovery is unsupported, including thermal anisotropic recovery.")
            if isempty(diagnostic["unavailable_shell_eids"])
                @warn "Shell force/stress/strain recovery unavailable for anisotropic, independent-material or MID4 PSHELLs; affected element fields are omitted. Displacements and support reactions remain available."
            end
            push!(diagnostic["unavailable_shell_eids"], eid)
            get!(results_json, "solver_diagnostics", Dict{String,Any}())["shell_recovery"] = diagnostic
            continue
        end
        mid = string(prop["MID"])
        if !haskey(model["MATs"], mid); continue; end

        nids = el["NODES"]; n = length(nids)
        if any(x->get(id_map,x,0)==0, nids); continue; end
        # Recover with the same temperature-dependent MAT1 used by K and Kg.
        # A PCOMP_CLT property already carries its assembled constitutive
        # matrices; retain its surrogate material as in shell assembly.
        is_pcomp_clt = get(prop, "TYPE", "") == "PCOMP_CLT" && haskey(prop, "Cm")
        mat = is_pcomp_clt ? model["MATs"][mid] : _effective_mat1_for_nodes(model, mid, nids)
        mat === nothing && continue

        local N, M, Q, s_z1, s_z2, e_z1, e_z2, elem_key
        quad4_bilin_rows = Any[]
        stress_ok = true
        coupled_projected_recovery = false
        coupled_condensed_recovery = false
        rectangular_pcomp_recovery = false
        ply_strain_transform = nothing
        ply_membrane_transform = nothing
        ply_face_membrane_angle = 0.0
        ply_face_bending_angle = 0.0

        if n==4
            i1, i2, i3, i4 = id_map[nids[1]], id_map[nids[2]], id_map[nids[3]], id_map[nids[4]]
            p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
            p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])
            p3 = SVector{3}(X[i3,1], X[i3,2], X[i3,3])
            p4 = SVector{3}(X[i4,1], X[i4,2], X[i4,3])
            sr_indices = [i1, i2, i3, i4]

            v1, v2, v3 = shell_element_frame_quad4(p1, p2, p3, p4, q4_frame_mode)
            v1, v2, v3 = apply_snorm_to_frame(v1, v2, v3, sr_indices, snorm_normals)
            c = (p1+p2+p3+p4)/4.0
            lc_buf[1,1]=dot(p1-c,v1); lc_buf[1,2]=dot(p1-c,v2)
            lc_buf[2,1]=dot(p2-c,v1); lc_buf[2,2]=dot(p2-c,v2)
            lc_buf[3,1]=dot(p3-c,v1); lc_buf[3,2]=dot(p3-c,v2)
            lc_buf[4,1]=dot(p4-c,v1); lc_buf[4,2]=dot(p4-c,v2)
            snorm_pq = snorm_element_pq(v1, v2, v3, sr_indices, snorm_normals)
            # Match stiffness/geometric assembly: acceptance metadata is not
            # an active field on a planar facet, but remains physical under warp.
            if snorm_pq !== nothing && !snorm_quad4_field_is_active(snorm_pq,(p1,p2,p3,p4),v1,v3)
                snorm_pq = nothing
            end
            coords3d_sr = [p1[1] p1[2] p1[3];
                           p2[1] p2[2] p2[3];
                           p3[1] p3[2] p3[3];
                           p4[1] p4[2] p4[3]]
            curvature_membrane = nothing

            for d in 1:3
                Rel_t[1,d] = v1[d]; Rel_t[2,d] = v2[d]; Rel_t[3,d] = v3[d]
            end
            u_el = u_quad
            for k=1:4
                idx = id_map[nids[k]]
                mul!(node_transform, Rel_t, node_R[idx])
                source=element_displacements===nothing ? u_global : element_displacements[eid]
                base=element_displacements===nothing ? (idx-1)*6 : (k-1)*6
                mul!(view(u_el,(k-1)*6+1:(k-1)*6+3), node_transform, view(source,base+1:base+3))
                mul!(view(u_el,(k-1)*6+4:(k-1)*6+6), node_transform, view(source,base+4:base+6))
            end
            zoffs_recovery = Float64(get(el,"ZOFFS",0.0))
            projected_offset_recovery = !iszero(zoffs_recovery) &&
                shell_projected_reference_offset_enabled(model) &&
                curvature_membrane === nothing &&
                (snorm_pq === nothing || FEM.quad4_snorm_normal_moment_mode())
            if projected_offset_recovery
                offset_map = shell_projected_reference_offset_map(
                    view(lc_buf,1:4,:),coords3d_sr,zoffs_recovery;snorm_pq=snorm_pq)
                u_el .= offset_map*u_el
            else
                shell_reference_offset_displacement!(u_el,zoffs_recovery)
            end
            br = get(prop, "BEND_RATIO", 1.0)
            if !is_pcomp_clt
                _subtract_thermal_shell_displacements!(u_el,
                    _thermal_strain_for_nodes(model, mat, nids), Rel_t,
                    nids, id_map, X, node_R)
            end
            clt_Cm = nothing
            clt_Cb = nothing
            beta = 0.0
            material_shear_rotation = 0.0
            membrane_shear_center_row = false
            if get(prop, "TYPE", "") == "PCOMP_CLT" && haskey(prop, "Cm")
                clt_Cm = copy(prop["Cm"])
                clt_Cb = haskey(prop, "Cb") ? copy(prop["Cb"]) : nothing
                theta_rad = deg2rad(Float64(get(el, "THETA", 0.0)))
                beta = shell_pcomp_material_rotation(
                    pcomp_axis_mode,
                    v1, v2, v3, p1, p2,
                    theta_rad,
                    shell_material_coordinate_id(el),
                    model["CORDs"],
                )
                material_shear_rotation = beta
                if abs(beta) > 1e-10
                    cb = cos(beta); sb = sin(beta)
                    c2 = cb^2; s2 = sb^2; cs = cb*sb
                    _rotate_constitutive_3x3!(clt_Cm, c2, s2, cs, s2, c2, -cs, -2cs, 2cs, c2-s2)
                    if clt_Cb !== nothing
                        _rotate_constitutive_3x3!(clt_Cb, c2, s2, cs, s2, c2, -cs, -2cs, 2cs, c2-s2)
                    end
                end
            end
            # The projected elastic law uses the edge-to-local angle for all
            # work-conjugate tensors. MCID/g12/global_x already include it.
            # Match the elastic projected classification, including the finite
            # warp congruence; this is not a new geometric tolerance.
            bending_frame_phi = 0.0
            membrane_frame_phi = 0.0
            if is_pcomp_clt && !get(prop,"IS_ISOTROPIC",false) &&
               !shell_material_coordinate_active(shell_material_coordinate_id(el),model["CORDs"]) &&
               pcomp_axis_mode !== :g12 && pcomp_axis_mode !== :global_x
                diagonal=max(norm(p3-p1),norm(p4-p2))
                maxdev=maximum(abs(dot(p-c,v3)) for p in (p1,p2,p3,p4))
                flat_default=fem_env_bool_solver_warp_transform() ? 1e30 : 1e-2
                if maxdev < max(solver_env_float("JFEM_Q4_FLAT_TOL_REL",flat_default),1e-12)*max(diagonal,1e-12)
                    phi=shell_material_rotation_from_g12(v1,v2,v3,p1,p2,0.0)
                    membrane_frame_phi=solver_env_bool("JFEM_SOL105_PCOMP_SKEW_MEMBRANE",true) ? phi : 0.0
                    bending_frame_phi=solver_env_bool("JFEM_SOL105_PCOMP_SKEW_CB_FRAME",true) ? phi : 0.0
                    for (tensor,angle) in ((clt_Cm,membrane_frame_phi),(clt_Cb,bending_frame_phi))
                        if tensor!==nothing && abs(angle)>1e-10
                            cp=cos(angle);sp=sin(angle)
                            _rotate_constitutive_3x3!(tensor,cp^2,sp^2,cp*sp,sp^2,cp^2,-cp*sp,-2cp*sp,2cp*sp,cp^2-sp^2)
                        end
                    end
                end
            end
            clt_Bmb = get(prop,"Bmb",nothing)
            ply_face_membrane_angle = beta + membrane_frame_phi
            ply_face_bending_angle = beta + bending_frame_phi
            clt_Bmb = clt_Bmb === nothing ? nothing : copy(clt_Bmb)
            # Historical/raw PCOMP surrogates may contain only A/D/ply data.
            # Keep their existing recovery instead of inventing a transverse law.
            complete_clt_recovery = get(prop,"IS_ISOTROPIC",nothing) isa Bool &&
                get(prop,"Cs",nothing) isa AbstractMatrix && size(prop["Cs"]) == (2,2) &&
                get(prop,"Cb",nothing) isa AbstractMatrix && size(prop["Cb"]) == (3,3)
            planar_pcomp_recovery = complete_clt_recovery &&
                coupled_pcomp_projected_enabled(view(lc_buf,1:4,:),clt_Bmb;
                require_coupling=false,
                is_pcomp=is_pcomp_clt,isotropic=get(prop,"IS_ISOTROPIC",false),
                coords_3d=coords3d_sr,snorm_pq=snorm_pq,curvature_membrane=curvature_membrane,
                kernel_mode=get(ENV,"JFEM_Q4_KERNEL_STATIC",get(ENV,"JFEM_Q4_KERNEL","macneal")),
                sol_type=get(model,"SOL",101),rigid_shear=get(prop,"TRANSVERSE_SHEAR_RIGID_LIMIT",false),
                legacy_nonlinear=coupled_pcomp_legacy_nonlinear_enabled(model))
            rectangular_pcomp_recovery = planar_pcomp_recovery &&
                FEM.quad4_is_axis_aligned_rectangle(view(lc_buf,1:4,:)) &&
                (coords3d_sr === nothing || FEM.quad4_finite_warp_displacement_map(view(lc_buf,1:4,:),coords3d_sr) === nothing)
            coupled_projected_recovery = planar_pcomp_recovery &&
                clt_Bmb !== nothing && any(!iszero,clt_Bmb)
            clt_Cs = nothing
            ply_strain_transform = nothing
            # Recover the actual laminate section and transverse law for
            # ordinary MacNeal cells, including the finite-warp displacement
            # congruence. Material-dependent surrogate recovery would lose
            # the A-derived curvature enrichment and the physical B coupling.
            compatible_center_recovery = complete_clt_recovery &&
                q4_pcomp_compatible_recovery_enabled(model,prop,view(lc_buf,1:4,:),coords3d_sr,snorm_pq)
            # Active normal-moment fields still use the complete condensed
            # section law. The primitive applies P once; pass physical u here.
            normal_moment_coupled_recovery = complete_clt_recovery && is_pcomp_clt &&
                get(model,"SOL",101) in (101,105) &&
                clt_Bmb!==nothing && any(!iszero,clt_Bmb) && snorm_pq!==nothing &&
                FEM.quad4_snorm_normal_moment_mode() && !snorm_director_enabled() &&
                !solver_env_bool("JFEM_Q4_SNORM_TRANSFORM_ONLY",false) &&
                q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_STATIC") === :element &&
                !q4_pcomp_auto_global_x_enabled() && !q4_flat_pcomp_auto_g12_enabled()
            mean_shear_recovery = compatible_center_recovery || (complete_clt_recovery && is_pcomp_clt &&
                (get(model,"SOL",101) in (101,105) || coupled_pcomp_legacy_nonlinear_enabled(model)) &&
                !rectangular_pcomp_recovery && (snorm_pq === nothing || maximum(abs,snorm_pq) <= 1e-12 ||
                    normal_moment_coupled_recovery) &&
                curvature_membrane === nothing &&
                lowercase(get(ENV,"JFEM_Q4_KERNEL_STATIC",get(ENV,"JFEM_Q4_KERNEL","macneal"))) == "macneal" &&
                !solver_env_bool("JFEM_SOL101_Q4_PCOMP_EXACT_MEMBRANE",false) &&
                !solver_env_bool("JFEM_SOL105_STATIC_PCOMP_EXACT_MEMBRANE",false) &&
                !solver_env_bool("JFEM_SOL105_STATIC_FLAT_PCOMP_DKMQ",false) &&
                !solver_env_bool("JFEM_Q4_MACNEAL_RIGID_SHEAR_FORCE",false) &&
                solver_env_float("JFEM_Q4_MACNEAL_ASPECT_MAX",1e30) >= 1e30 &&
                all(solver_env_float(key,1.0)==1.0 for key in (
                    "JFEM_Q4_MACNEAL_BENDING_SCALE","JFEM_Q4_MACNEAL_CURVED_BENDING_SCALE",
                    "JFEM_Q4_MACNEAL_BENDING_ISOLATED_SCALE","JFEM_Q4_STATIC_COMPONENT_CM_SCALE",
                    "JFEM_Q4_STATIC_COMPONENT_CM11_SCALE","JFEM_Q4_STATIC_COMPONENT_CM22_SCALE",
                    "JFEM_Q4_STATIC_COMPONENT_CM66_SCALE","JFEM_Q4_STATIC_COMPONENT_CB_SCALE",
                    "JFEM_Q4_STATIC_COMPONENT_CS_SCALE","JFEM_Q4_STATIC_COMPONENT_BMB_SCALE")))
            # Q-only recovery for active ordinary normals, independent of the
            # membrane/curvature recovery branch and of the B=0 limit.
            normal_moment_mean_shear_recovery = !variable_thickness && complete_clt_recovery && is_pcomp_clt &&
                _quad4_normal_moment_mean_shear_enabled(model,snorm_pq,curvature_membrane;
                    reference_backend=normal_moment_reference_backend) &&
                q4_pcomp_axis_mode("JFEM_Q4_PCOMP_AXIS_MODE_STATIC") === :element &&
                !q4_pcomp_auto_global_x_enabled() && !q4_flat_pcomp_auto_g12_enabled() &&
                abs(membrane_frame_phi-bending_frame_phi)<=1e-10
            if compatible_center_recovery
                membrane_shear_center_row=true
                material_shear_rotation=0.0
            end
            if abs(membrane_frame_phi)>1e-10 || abs(bending_frame_phi-membrane_frame_phi)>1e-10
                angle=beta+membrane_frame_phi;ca=cos(angle);sa=sin(angle)
                ply_membrane_transform=[ca^2 sa^2 ca*sa;sa^2 ca^2 -ca*sa;-2ca*sa 2ca*sa ca^2-sa^2]
                if abs(bending_frame_phi-membrane_frame_phi)>1e-10
                    diagnostic=get!(results_json,"recovery_diagnostics",Dict{String,Any}())
                    push!(get!(diagnostic,"split_constitutive_frame_ply_stress_eids",Int[]),eid)
                    diagnostic["ply_stress_convention"]="Explicit legacy opt-out: separate membrane/bending constitutive frames."
                end
            end
            if planar_pcomp_recovery || mean_shear_recovery
                clt_Bmb=clt_Bmb === nothing ? nothing : copy(clt_Bmb)
                clt_Cs=copy(prop["Cs"])
                coupled_shear_workspace === nothing && (coupled_shear_workspace=FEM.create_macneal_shear_workspace())
                if abs(beta)>1e-10
                    cb=cos(beta);sb=sin(beta);c2=cb^2;s2=sb^2;cs=cb*sb
                    clt_Bmb === nothing || _rotate_constitutive_3x3!(clt_Bmb,c2,s2,cs,s2,c2,-cs,-2cs,2cs,c2-s2)
                    FEM.rotate_constitutive_2x2!(clt_Cs,beta)
                    ply_strain_transform=[c2 s2 cs;s2 c2 -cs;-2cs 2cs c2-s2]
                end
            end
            if clt_Bmb!==nothing && abs(membrane_frame_phi)>1e-10
                cp=cos(membrane_frame_phi);sp=sin(membrane_frame_phi)
                _rotate_constitutive_3x3!(clt_Bmb,cp^2,sp^2,cp*sp,sp^2,cp^2,-cp*sp,-2cp*sp,2cp*sp,cp^2-sp^2)
            end
            if abs(bending_frame_phi)>1e-10
                clt_Cs===nothing || FEM.rotate_constitutive_2x2!(clt_Cs,bending_frame_phi)
                angle=beta+bending_frame_phi;ca=cos(angle);sa=sin(angle)
                ply_strain_transform=[ca^2 sa^2 ca*sa;sa^2 ca^2 -ca*sa;-2ca*sa 2ca*sa ca^2-sa^2]
            end
            coupled_condensed_recovery = !planar_pcomp_recovery && !compatible_center_recovery &&
                mean_shear_recovery && solver_env_bool("JFEM_Q4_COUPLED_CONDENSED_RECOVERY",true)
            if variable_thickness
                data=anisotropic_center
                packet=shell_variable_thickness_packet(model,prop,el,view(lc_buf,1:4,:),
                    coords3d_sr,data.Cm,data.Cb,data.Cs,Float64(mat["E"]);
                    supported_kinematics=snorm_pq===nothing || all(iszero,snorm_pq))
                fields=FEM.quad4_variable_thickness_fields(packet,u_el)
                reported_thickness=fields.reported_thickness
                e_z1=fields.eps_center-(reported_thickness/2)*fields.kappa_center
                e_z2=fields.eps_center+(reported_thickness/2)*fields.kappa_center
                s_z1=data.C*e_z1;s_z2=data.C*e_z2
                N=fields.N_reported;M=-fields.M_reported;Q=fields.Q_mean
                diagnostic=get!(results_json,"recovery_diagnostics",Dict{String,Any}())
                push!(get!(diagnostic,"area_mean_transverse_shear_eids",Int[]),eid)
                diagnostic["transverse_shear_location"]="Area-mean variable-thickness shear from elastic virtual work; not distorted-element centroid extrapolation."
                if static_fields===nothing
                    get!(diagnostic,"status","partial")
                    push!(get!(diagnostic,"unavailable_corner_force_eids",Int[]),eid)
                    diagnostic["corner_force_reason"]="Variable-thickness center resultants and fiber fields are recovered; corner-force interpolation remains unsupported."
                    get!(results_json,"solver_diagnostics",Dict{String,Any}())["shell_recovery"]=diagnostic
                end
            elseif anisotropic_center !== nothing
                data=anisotropic_center
                fields=FEM.quad4_condensed_section_fields(view(lc_buf,1:4,:),u_el,
                    data.Cm,nothing,data.Cb,data.Cs,data.h,mat["E"];
                    membrane_incomp=!data.compatible,membrane_shear_center_row=data.compatible,
                    material_shear_rotation=data.compatible ? 0. : data.beta,
                    coords_3d=coords3d_sr,snorm_pq=snorm_pq,k6rot=0.,kernel_mode="macneal")
                eps=fields.eps_average;kap=fields.kappa_average
                e_z1=eps-(data.h/2)*kap;e_z2=eps+(data.h/2)*kap
                N=fields.N_average;M=-fields.M_average
                s_z1=data.C*e_z1;s_z2=data.C*e_z2
                Q=zeros(2)
                if static_fields === nothing
                    projected_u=FEM.quad4_physical_displacement_map(view(lc_buf,1:4,:),coords3d_sr,snorm_pq)*u_el
                    coupled_shear_workspace===nothing && (coupled_shear_workspace=FEM.create_macneal_shear_workspace())
                    Q=FEM.quad4_macneal_mean_shear_resultant(view(lc_buf,1:4,:),projected_u,
                        data.Cb,data.Cs,data.h;Cm=data.Cm,msws=coupled_shear_workspace)
                    diagnostic=get!(results_json,"recovery_diagnostics",Dict{String,Any}())
                    push!(get!(diagnostic,"area_mean_transverse_shear_eids",Int[]),eid)
                    diagnostic["transverse_shear_location"]="Area-mean physical MacNeal PSHELL shear; material tensors and warp/normal maps match elastic assembly."
                    nc=zeros(4,3);mc=zeros(4,3)
                    for (k,(r,s)) in enumerate(((-1.,-1.),(1.,-1.),(1.,1.),(-1.,1.)))
                        nc[k,:].=FEM.interp_2x2_gauss_sigma(fields.N,r,s)
                        mc[k,:].=-FEM.interp_2x2_gauss_sigma(fields.M,r,s)
                    end
                    shell_membrane_is_isotropic(data.Cm) && (mc[:,3].=M[3])
                    for k=0:4
                        nk=k==0 ? N : view(nc,k,:);mk=k==0 ? M : view(mc,k,:)
                        push!(quad4_bilin_rows,Dict("eid"=>eid,"grid_id"=>(k==0 ? "CEN/4" : nids[k]),
                            "fx"=>nk[1],"fy"=>nk[2],"fxy"=>nk[3],"mx"=>mk[1],"my"=>mk[2],"mxy"=>mk[3],"qx"=>Q[1],"qy"=>Q[2]))
                    end
                end
            else
            try
                recovered = FEM.stress_strain_quad4(view(lc_buf,1:4,:), u_el, mat["E"], mat["NU"], Float64(prop["T"]), Float64(prop["T"]);
                    bend_ratio=br,
                    Cm_override=clt_Cm,
                    Cb_override=clt_Cb,
                    coupled_projected=coupled_projected_recovery,Bmb_override=clt_Bmb,
                    coupled_condensed=coupled_condensed_recovery,
                    recovery_bending_incomp=solver_env_bool("JFEM_Q4_STATIC_BENDING_INCOMP",true),
                    recovery_membrane_incomp=get(model,"SOL",101)==105 ?
                        sol105_static_membrane_incomp_enabled() :
                        solver_env_bool("JFEM_Q4_STATIC_MEMBRANE_INCOMP",true),
                    recovery_kernel_mode=get(ENV,"JFEM_Q4_KERNEL_STATIC",get(ENV,"JFEM_Q4_KERNEL","macneal")),
                    compatible_center=compatible_center_recovery,
                    recover_shear=static_fields === nothing,
                    Cs_override=clt_Cs,shear_workspace=coupled_shear_workspace,
                    shear_rigid_limit=Bool(get(prop,"TRANSVERSE_SHEAR_RIGID_LIMIT",false)) &&
                        solver_env_bool("JFEM_MAT8_BLANK_TS_RIGID_LIMIT",true),
                    recover_corners=static_fields === nothing,
                    curvature_membrane=curvature_membrane,
                    membrane_shear_center_row=membrane_shear_center_row,
                    material_shear_rotation=material_shear_rotation,
                    membrane_incomp_center_jacobian=membrane_incomp_center_jacobian,
                    snorm_pq=snorm_pq,
                    coords_3d=coords3d_sr)
                N, M, Q, s_z1, s_z2, e_z1, e_z2 = recovered
                pshell_mean_shear_data = static_fields === nothing ?
                    _pshell_macneal_mean_shear_data(model, prop, mat, view(lc_buf, 1:4, :), coords3d_sr, snorm_pq, curvature_membrane;
                        reference_backend=normal_moment_reference_backend) : nothing
                if pshell_mean_shear_data !== nothing
                    data = pshell_mean_shear_data
                    projected_u = data.warp === nothing ? u_el : data.warp * u_el
                    coupled_shear_workspace === nothing && (coupled_shear_workspace = FEM.create_macneal_shear_workspace())
                    Q = FEM.quad4_macneal_mean_shear_resultant(view(lc_buf, 1:4, :), projected_u,
                        data.D, data.Cs, data.h; Cm=data.A, msws=coupled_shear_workspace, rigid_shear=data.rigid)
                    diagnostic = get!(results_json, "recovery_diagnostics", Dict{String,Any}())
                    push!(get!(diagnostic, "area_mean_transverse_shear_eids", Int[]), eid)
                    diagnostic["transverse_shear_location"] = "Area-mean MacNeal shear resultants; not a distorted-element centroid extrapolation."
                end
                # The symmetric branch retains its elastic and geometric
                # operators. Its center Q must nevertheless use the same
                # actual laminate shear law, continuously as B tends to zero.
                if rectangular_pcomp_recovery && !coupled_projected_recovery && !compatible_center_recovery
                    Q = FEM.quad4_macneal_center_shear_resultant(view(lc_buf,1:4,:),u_el,
                        clt_Cb,clt_Cs,Float64(prop["T"]);Cm=clt_Cm,Bmb=clt_Bmb,
                        msws=coupled_shear_workspace,
                        rigid_shear=Bool(get(prop,"TRANSVERSE_SHEAR_RIGID_LIMIT",false)) &&
                            solver_env_bool("JFEM_MAT8_BLANK_TS_RIGID_LIMIT",true))
                elseif mean_shear_recovery || coupled_projected_recovery
                    if !coupled_projected_recovery && !coupled_condensed_recovery && !compatible_center_recovery
                        Q = FEM.quad4_macneal_mean_shear_resultant(view(lc_buf,1:4,:),u_el,
                            clt_Cb,clt_Cs,Float64(prop["T"]);Cm=clt_Cm,Bmb=clt_Bmb,
                            msws=coupled_shear_workspace,
                            rigid_shear=Bool(get(prop,"TRANSVERSE_SHEAR_RIGID_LIMIT",false)) &&
                                solver_env_bool("JFEM_MAT8_BLANK_TS_RIGID_LIMIT",true))
                    end
                    diagnostic=get!(results_json,"recovery_diagnostics",Dict{String,Any}())
                    push!(get!(diagnostic,"area_mean_transverse_shear_eids",Int[]),eid)
                    diagnostic["transverse_shear_location"]="Area-mean MacNeal laminate shear resultants; not a distorted-element centroid extrapolation."
                elseif normal_moment_mean_shear_recovery && static_fields === nothing
                    # Preserve all existing N/M, stress, strain and ply fields.
                    # Rotate separate shear data rather than changing the
                    # section recovery flags or their constitutive buffers.
                    shear_Cs=copy(prop["Cs"])
                    shear_B=get(prop,"Bmb",nothing)
                    shear_B=shear_B===nothing ? nothing : copy(shear_B)
                    shear_angle=beta+bending_frame_phi
                    if abs(shear_angle)>1e-10
                        FEM.rotate_constitutive_2x2!(shear_Cs,shear_angle)
                    end
                    coupling_angle=beta+membrane_frame_phi
                    if abs(coupling_angle)>1e-10
                        cb=cos(coupling_angle);sb=sin(coupling_angle);c2=cb^2;s2=sb^2;cs=cb*sb
                        shear_B===nothing || _rotate_constitutive_3x3!(shear_B,c2,s2,cs,s2,c2,-cs,-2cs,2cs,c2-s2)
                    end
                    projected_u=FEM.quad4_physical_displacement_map(
                        view(lc_buf,1:4,:),coords3d_sr,snorm_pq)*u_el
                    coupled_shear_workspace===nothing && (coupled_shear_workspace=FEM.create_macneal_shear_workspace())
                    Q=FEM.quad4_macneal_mean_shear_resultant(view(lc_buf,1:4,:),projected_u,
                        clt_Cb,shear_Cs,Float64(prop["T"]);Cm=clt_Cm,Bmb=shear_B,
                        msws=coupled_shear_workspace,
                        rigid_shear=Bool(get(prop,"TRANSVERSE_SHEAR_RIGID_LIMIT",false)) &&
                            solver_env_bool("JFEM_MAT8_BLANK_TS_RIGID_LIMIT",true))
                    diagnostic=get!(results_json,"recovery_diagnostics",Dict{String,Any}())
                    push!(get!(diagnostic,"area_mean_transverse_shear_eids",Int[]),eid)
                    diagnostic["transverse_shear_location"]="Area-mean MacNeal laminate shear resultants; not a distorted-element centroid extrapolation."
                end
                if static_fields === nothing
                    N_corners, M_corners = recovered[8], recovered[9]
                    if pshell_mean_shear_data!==nothing && get(model,"SOL",101) in (101,105) &&
                       solver_env_bool("JFEM_Q4_STATIC_BENDING_INCOMP",true)
                        # Bb*u alone omits the stationary internal bending
                        # amplitudes. Recover the same condensed MacNeal
                        # field used by K before extrapolating corner moments.
                        data=pshell_mean_shear_data
                        fields=FEM.quad4_condensed_section_fields(view(lc_buf,1:4,:),u_el,
                            data.A,nothing,data.D,data.Cs,data.h,mat["E"];
                            coords_3d=coords3d_sr,snorm_pq=snorm_pq,k6rot=0.,kernel_mode="macneal",
                            macneal_rigid_shear=data.rigid)
                        for (k,(r,s)) in enumerate(((-1.,-1.),(1.,-1.),(1.,1.),(-1.,1.)))
                            M_corners[k,:].=-FEM.interp_2x2_gauss_sigma(fields.M,r,s)
                        end
                    end
                    Q_out = if pshell_mean_shear_data === nothing && clt_Cm === nothing && curvature_membrane === nothing && abs(br) > 1e-12
                        _quad4_blend_recovered_shear(Q, _quad4_equilibrium_shear_from_bending(view(lc_buf,1:4,:), M_corners))
                    else
                        collect(Q)
                    end
                    # Reference's bilinear shell-force output keeps twisting moment
                    # constant across the QUAD4 corner rows.
                    # Isotropic twisting is constant. With anisotropic D16
                    # or D26, varying normal curvature also contributes to
                    # twisting moment and must remain visible at corners.
                    (!is_pcomp_clt || get(prop,"IS_ISOTROPIC",false)) && (M_corners[:, 3] .= M[3])
                    Q .= Q_out
                    push!(quad4_bilin_rows, Dict(
                        "eid" => eid,
                        "grid_id" => "CEN/4",
                        "fx" => N[1], "fy" => N[2], "fxy" => N[3],
                        "mx" => M[1], "my" => M[2], "mxy" => M[3],
                        "qx" => Q_out[1], "qy" => Q_out[2],
                    ))
                    for k in 1:4
                        push!(quad4_bilin_rows, Dict(
                            "eid" => eid,
                            "grid_id" => nids[k],
                            "fx" => N_corners[k, 1], "fy" => N_corners[k, 2], "fxy" => N_corners[k, 3],
                            "mx" => M_corners[k, 1], "my" => M_corners[k, 2], "mxy" => M_corners[k, 3],
                            "qx" => Q_out[1], "qy" => Q_out[2],
                        ))
                    end
                end
            catch e
                @warn "Stress recovery failed for QUAD4 $eid: $e"
                stress_ok = false
            end
            end
            elem_key = "quad4"
        elseif n==3
            i1, i2, i3 = id_map[nids[1]], id_map[nids[2]], id_map[nids[3]]
            p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
            p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])
            p3 = SVector{3}(X[i3,1], X[i3,2], X[i3,3])
            p4=SVector(0.0,0.0,0.0)
            sr_indices = [i1, i2, i3]

            v1, v2, v3 = shell_element_frame_fast(p1, p2, p3, p4, 3)
            v1, v2, v3 = apply_snorm_to_frame(v1, v2, v3, sr_indices, snorm_normals)
            c = (p1+p2+p3)/3.0
            lc_buf[1,1]=dot(p1-c,v1); lc_buf[1,2]=dot(p1-c,v2)
            lc_buf[2,1]=dot(p2-c,v1); lc_buf[2,2]=dot(p2-c,v2)
            lc_buf[3,1]=dot(p3-c,v1); lc_buf[3,2]=dot(p3-c,v2)
            for d in 1:3
                Rel_t[1,d] = v1[d]; Rel_t[2,d] = v2[d]; Rel_t[3,d] = v3[d]
            end
            u_el = u_tria
            for k=1:3
                idx = id_map[nids[k]]
                mul!(node_transform, Rel_t, node_R[idx])
                mul!(view(u_el,(k-1)*6+1:(k-1)*6+3), node_transform, view(u_global,(idx-1)*6+1:(idx-1)*6+3))
                mul!(view(u_el,(k-1)*6+4:(k-1)*6+6), node_transform, view(u_global,(idx-1)*6+4:(idx-1)*6+6))
            end
            shell_reference_offset_displacement!(u_el,Float64(get(el,"ZOFFS",0.0)))
            br = get(prop, "BEND_RATIO", 1.0)
            if !is_pcomp_clt
                _subtract_thermal_shell_displacements!(u_el,
                    _thermal_strain_for_nodes(model, mat, nids), Rel_t,
                    nids, id_map, X, node_R)
            end
            tri_snorm_pq = tria3_snorm_element_pq(v1, v2, v3, sr_indices, snorm_normals)
            if tri_snorm_pq !== nothing && !all(iszero, tri_snorm_pq)
                u_el .= tria3_snorm_normal_moment_displacement_map(view(lc_buf, 1:3, :), tri_snorm_pq) * u_el
            end
            clt_Cm = nothing
            clt_Cb = nothing
            clt_Cs = nothing
            clt_Bmb = nothing
            if get(prop, "TYPE", "") == "PCOMP_CLT" && haskey(prop, "Cm")
                clt_Cm = copy(prop["Cm"])
                clt_Cb = haskey(prop, "Cb") ? copy(prop["Cb"]) : nothing
                clt_Cs = haskey(prop,"Cs") ? copy(prop["Cs"]) : nothing
                clt_Bmb = get(prop, "Bmb", nothing)
                clt_Bmb = clt_Bmb === nothing ? nothing : copy(clt_Bmb)
                beta = shell_pcomp_material_rotation(
                    pcomp_axis_mode,
                    v1, v2, v3, p1, p2,
                    deg2rad(Float64(get(el, "THETA", 0.0))),
                    shell_material_coordinate_id(el),
                    model["CORDs"],
                )
                ply_face_membrane_angle = beta
                ply_face_bending_angle = beta
                if abs(beta) > 1e-10
                    cb = cos(beta); sb = sin(beta)
                    c2 = cb^2; s2 = sb^2; cs = cb*sb
                    _rotate_constitutive_3x3!(clt_Cm, c2, s2, cs, s2, c2, -cs, -2cs, 2cs, c2-s2)
                    if clt_Cb !== nothing
                        _rotate_constitutive_3x3!(clt_Cb, c2, s2, cs, s2, c2, -cs, -2cs, 2cs, c2-s2)
                    end
                    if clt_Cs !== nothing
                        a11,a12,a22=clt_Cs[1,1],clt_Cs[1,2],clt_Cs[2,2]
                        shear_s=-sb
                        clt_Cs[1,1]=cb^2*a11+2cb*shear_s*a12+sb^2*a22
                        clt_Cs[1,2]=-cb*shear_s*a11+(cb^2-sb^2)*a12+cb*shear_s*a22
                        clt_Cs[2,1]=clt_Cs[1,2]
                        clt_Cs[2,2]=sb^2*a11-2cb*shear_s*a12+cb^2*a22
                    end
                    if clt_Bmb !== nothing
                        _rotate_constitutive_3x3!(clt_Bmb, c2, s2, cs, s2, c2, -cs, -2cs, 2cs, c2-s2)
                    end
                end
            end
            # Uniform explicit Ti uses the same section/recovery limit when
            # its ordinary isotropic static route is available.
            if triangle_section===nothing && corner_data!==nothing &&
               corner_data.uniform && get(model,"SOL",101)==101 &&
               !constitutive_gap && get(mat,"TYPE","MAT1")=="MAT1" &&
               Int(get(prop,"MID2",0))==Int(prop["MID"]) &&
               Int(get(prop,"MID3",0))==Int(prop["MID"]) &&
               get(prop,"BEND_RATIO",1.)>0 &&
               !any(k->any(p->startswith(k,p),("JFEM_TRIA3_","JFEM_PSHELL_",
                   "JFEM_MAT8_","JFEM_KG_","JFEM_SOL101_","JFEM_PARAM_SNORM")),keys(ENV))
                triangle_section=FEM.tria3_corner_thickness_section(corner_data.thickness)
            end
            if triangle_section!==nothing
                raw_normal=cross(p2-p1,p3-p1)
                ordinary=(tri_snorm_pq===nothing || all(iszero,tri_snorm_pq)) &&
                    all(i->!haskey(snorm_normals,i) ||
                        norm(cross(raw_normal,snorm_normals[i]))<=
                        64eps(Float64)*norm(raw_normal)*norm(snorm_normals[i]),sr_indices)
                ordinary || throw(ArgumentError(
                    "CTRIA3 $eid corner-thickness recovery requires ordinary planar triangle kinematics"))
            end
            try
                N, M, Q, s_z1, s_z2, e_z1, e_z2 = FEM.stress_strain_tria3(view(lc_buf,1:3,:), u_el, mat["E"], mat["NU"], Float64(prop["T"]); bend_ratio=br, Cm_override=clt_Cm)
                if triangle_section!==nothing
                    M .*= triangle_section.bending_scale
                    C=pshell_plane_stress_matrix(mat,0.)
                    Cm=triangle_section.mean_thickness*C
                    Cb=(br*triangle_section.mean_cube/12)*C
                    Cs,_=shell_transverse_shear_matrix(mat,triangle_section.mean_thickness,get(prop,"TS_T",5/6),0.)
                    Q=FEM.tria3_area_mean_shear_resultant(view(lc_buf,1:3,:),u_el,
                        Cm,Cb,Cs,triangle_section.mean_thickness,mat["G"];bend_ratio=br)
                end
                if static_fields === nothing
                    diagnostic=get!(results_json,"recovery_diagnostics",Dict{String,Any}())
                    if triangle_section!==nothing
                        push!(get!(diagnostic,"corner_thickness_tria3_eids",Int[]),eid)
                        diagnostic["tria3_corner_section_definition"]="Static three-edge-midpoint section quadrature: membrane/shear mean(t), bending mean(t^3); stress fibers at +/-mean(t)/2."
                        diagnostic["tria3_corner_shear_definition"]="Area-mean transverse shear from affine virtual work of the assembled triangle section."
                    elseif _tria3_pcomp_mean_shear_supported(model,prop,p1,p2,p3,sr_indices,snorm_normals,tri_snorm_pq)
                        Q=FEM.tria3_area_mean_shear_resultant(view(lc_buf,1:3,:),u_el,
                            clt_Cm,clt_Cb,clt_Cs,Float64(prop["T"]),mat["G"];
                            bend_ratio=br,Bmb=clt_Bmb)
                        push!(get!(diagnostic,"area_mean_tria3_transverse_shear_eids",Int[]),eid)
                        diagnostic["tria3_area_mean_shear_definition"]="Area-mean transverse shear from affine virtual work of the ordinary linear MITC3 laminate element; not a centroid extrapolation."
                    else
                        push!(get!(diagnostic,"legacy_tria3_transverse_shear_eids",Int[]),eid)
                        diagnostic["tria3_legacy_shear_definition"]="Legacy isotropic assumed-shear estimate; not verified as work-conjugate for this element route."
                    end
                end
            catch e
                @warn "Stress recovery failed for TRIA3 $eid: $e"
                stress_ok = false
            end
            elem_key = "tria3"
        else
            continue
        end

        if !stress_ok; continue; end

        eps_mem_out = (e_z1 .+ e_z2) ./ 2.0
        kappa_nast_out = (e_z1 .- e_z2) ./ reported_thickness
        stress_z1 = -reported_thickness / 2
        stress_z2 = reported_thickness / 2

        # The kernels recover ordinary-shell stresses at +/-T/2. PSHELL
        # Z1/Z2 select output locations in that same linear through-thickness
        # field; they do not change force resultants or generalized strains.
        # Keep the default endpoints untouched, including their arithmetic.
        if get(prop, "TYPE", "") != "PCOMP_CLT"
            requested_z1 = _pshell_stress_fiber_is_default(prop,"Z1") ? -reported_thickness/2 : Float64(prop["Z1"])
            requested_z2 = _pshell_stress_fiber_is_default(prop,"Z2") ? reported_thickness/2 : Float64(prop["Z2"])
            if requested_z1 != stress_z1 || requested_z2 != stress_z2
                stress_mid = (s_z1 .+ s_z2) ./ 2.0
                stress_gradient = (s_z2 .- s_z1) ./ reported_thickness
                requested_z1 != stress_z1 && (s_z1 = stress_mid .+ requested_z1 .* stress_gradient)
                requested_z2 != stress_z2 && (s_z2 = stress_mid .+ requested_z2 .* stress_gradient)
                stress_z1, stress_z2 = requested_z1, requested_z2
            end
        end

        is_pcomp = get(prop, "TYPE", "") == "PCOMP_CLT" && haskey(prop, "PLY_DATA")
        ply_face_strains, ply_face_stresses, ply_face_note = nothing, nothing, ""
        if is_pcomp
            t_total = prop["T"]
            eps_mem = (e_z1 .+ e_z2) ./ 2.0
            kappa = (e_z2 .- e_z1) ./ t_total
            if static_fields === nothing
                ply_face_strains, ply_face_stresses, ply_face_note = _recovery_ply_face_rows(
                    prop, model["MATs"], eps_mem, kappa, ply_face_membrane_angle, ply_face_bending_angle)
            end
            Cm_eff = clt_Cm === nothing ? prop["Cm"] : clt_Cm
            Cb_eff = clt_Cb === nothing ? prop["Cb"] : clt_Cb
            # These resultants are emitted only by full row recovery. Retain
            # original evaluation for custom types or malformed dimensions.
            plain_unused_resultants = static_fields !== nothing &&
                Cm_eff isa Matrix{Float64} && Cb_eff isa Matrix{Float64} &&
                size(Cm_eff) == (3,3) && size(Cb_eff) == (3,3) &&
                eps_mem isa Vector{Float64} && kappa isa Vector{Float64} &&
                length(eps_mem) == 3 && length(kappa) == 3
            if !plain_unused_resultants && !coupled_projected_recovery && !coupled_condensed_recovery
                N = Cm_eff * eps_mem
                M = -Cb_eff * kappa
                if elem_key == "tria3" && clt_Bmb !== nothing
                    # Integrate the same coupled laminate law used by elastic
                    # assembly and preload recovery. Printed M has opposite sign.
                    N += clt_Bmb * kappa
                    M -= transpose(clt_Bmb) * eps_mem
                end
            end

            ply_data = prop["PLY_DATA"]
            # Compact SOL105 stores endpoint VM, not the full-row all-ply max.
            # Keep general/unusual inputs on the original evaluation path.
            compact_endpoints = static_fields !== nothing && get!(compact_ply_validity, ply_data) do
                _recovery_compact_ply_data_safe(ply_data)
            end
            vm_max = 0.0
            s_z1_out = zeros(3)
            s_z2_out = zeros(3)
            e_z1_out = zeros(3)
            e_z2_out = zeros(3)
            for (ip, pd) in enumerate(ply_data)
                compact_endpoints && ip != 1 && ip != length(ply_data) && continue
                Qbar = pd["Qbar"]
                z_mid = (pd["z_bot"] + pd["z_top"]) / 2.0
                strain_ply = eps_mem .+ z_mid .* kappa
                stress_ply = if ply_membrane_transform !== nothing
                    # Work-conjugate ply stress for the same separate A/D
                    # frame conventions retained by the elastic operator.
                    # In a symmetric laminate its thickness moments recover
                    # exactly the assembled N and M, without changing K.
                    membrane_stress=transpose(ply_membrane_transform)*(Qbar*(ply_membrane_transform*eps_mem))
                    bending_stress=ply_strain_transform===nothing ? Qbar*kappa :
                        transpose(ply_strain_transform)*(Qbar*(ply_strain_transform*kappa))
                    membrane_stress+z_mid*bending_stress
                elseif ply_strain_transform !== nothing
                    transpose(ply_strain_transform)*(Qbar*(ply_strain_transform*strain_ply))
                else
                    Qbar * strain_ply
                end
                vm_ply = sqrt(stress_ply[1]^2 - stress_ply[1]*stress_ply[2] + stress_ply[2]^2 + 3*stress_ply[3]^2)
                if vm_ply > vm_max; vm_max = vm_ply; end
                if ip == 1; s_z1_out .= stress_ply; e_z1_out .= strain_ply; end
                if ip == length(ply_data); s_z2_out .= stress_ply; e_z2_out .= strain_ply; end
            end
            s_z1 = s_z1_out
            s_z2 = s_z2_out
            e_z1 = e_z1_out
            e_z2 = e_z2_out
            static_fields === nothing && (stresses[eid] = vm_max)
        else
            static_fields === nothing && (stresses[eid] = FEM.compute_principal_2d(s_z1[1], s_z1[2], s_z1[3])[1])
        end

        if static_fields !== nothing || static_fields_capture !== nothing
            # The binary SOL105 payload needs the same endpoint scalars as
            # full recovery. Capture them during full recovery when both
            # outputs are requested, avoiding a second element/kernel pass.
            # `static_fields` still selects the standalone compact-only path.
            vm1 = sqrt(s_z1[1]^2-s_z1[1]*s_z1[2]+s_z1[2]^2+3*s_z1[3]^2)
            vm2 = sqrt(s_z2[1]^2-s_z2[1]*s_z2[2]+s_z2[2]^2+3*s_z2[3]^2)
            vm = max(Float64(vm1), Float64(vm2))
            ex, ey, exy = Float64(eps_mem_out[1]), Float64(eps_mem_out[2]), Float64(eps_mem_out[3])
            eps = sqrt(max(0.0, ex*ex - ex*ey + ey*ey + 3.0*exy*exy))
            fields = (vm, eps, 0.5 * vm * eps)
            static_fields_capture === nothing || (static_fields_capture[eid] = fields)
            if static_fields !== nothing
                static_fields[eid] = fields
                continue
            end
        end

        push!(results_json["forces"][elem_key], Dict("eid" => eid, "fx" => N[1], "fy" => N[2], "fxy" => N[3], "mx" => M[1], "my" => M[2], "mxy" => M[3], "qx" => Q[1], "qy" => Q[2]))
        if elem_key == "quad4" && !isempty(quad4_bilin_rows)
            append!(results_json["forces_bilin"]["quad4"], quad4_bilin_rows)
        end

        function make_stress_entry(s, t)
            major, minor = _recovery_principal_2d(s[1], s[2], s[3])
            Dict("fiber_dist" => t, "normal_x" => s[1], "normal_y" => s[2], "shear_xy" => s[3], "von_mises" => sqrt(s[1]^2-s[1]*s[2]+s[2]^2+3*s[3]^2), "major" => major, "minor" => minor)
        end
        function make_strain_entry(e, t)
            # Both existing rows use engineering shear: membrane strain at
            # tag 0, and Reference-sign curvature at tag -1. Keep that schema;
            # the tensor off-diagonal is half the reported third component.
            major, minor = _recovery_principal_2d(e[1], e[2], e[3] / 2)
            Dict("fiber_dist" => t, "normal_x" => e[1], "normal_y" => e[2], "shear_xy" => e[3], "major" => major, "minor" => minor)
        end

        stress_row = Dict{String,Any}("eid" => eid, "z1" => make_stress_entry(s_z1, stress_z1), "z2" => make_stress_entry(s_z2, stress_z2))
        strain_row = Dict{String,Any}("eid" => eid, "z1" => make_strain_entry(eps_mem_out, 0.0), "z2" => make_strain_entry(kappa_nast_out, -1.0))
        if is_pcomp
            for (row, faces) in ((stress_row,ply_face_stresses),(strain_row,ply_face_strains))
                row["ply_faces"] = faces
                row["ply_faces_complete"] = !isempty(faces) && length(faces)==length(prop["PLY_DATA"])
                row["ply_faces_note"] = ply_face_note
                row["ply_faces_coordinate_system"] = "ply material 1/2 axes"
            end
        end
        push!(results_json["stresses"][elem_key], stress_row)
        push!(results_json["strains"][elem_key], strain_row)
    end
end

@inline function _stress_beam_station_property_value(st::AbstractDict, prop::AbstractDict, field::AbstractString)
    fallback = field == "I1" ? get(prop, "I1", get(prop, "I", 0.0)) : get(prop, field, 0.0)
    return Float64(get(st, field, fallback))
end

function _stress_beam_sorted_stations(prop::AbstractDict)
    stations_raw = get(prop, "STATIONS", nothing)
    stations_raw isa AbstractVector || return Dict{String,Any}[]
    stations = Dict{String,Any}[]
    for st in stations_raw
        st isa AbstractDict || continue
        x = clamp(Float64(get(st, "X", 0.0)), 0.0, 1.0)
        push!(stations, Dict{String,Any}(string(k) => v for (k, v) in st))
        stations[end]["X"] = x
    end
    sort!(stations; by=s -> Float64(get(s, "X", 0.0)))
    unique_stations = Dict{String,Any}[]
    for st in stations
        if isempty(unique_stations) ||
           abs(Float64(get(st, "X", 0.0)) - Float64(get(last(unique_stations), "X", 0.0))) > 1e-10
            push!(unique_stations, st)
        else
            unique_stations[end] = st
        end
    end
    return unique_stations
end

function _stress_beam_station_properties_constant(prop::AbstractDict)
    stations = get(prop, "STATIONS", nothing)
    stations isa AbstractVector || return true
    length(stations) >= 2 || return true
    for field in ("A", "I1", "I2", "I12", "J")
        ref = _stress_beam_station_property_value(first(stations), prop, field)
        for st in stations
            val = _stress_beam_station_property_value(st, prop, field)
            abs(val - ref) <= 1e-10 * max(1.0, abs(ref), abs(val)) || return false
        end
        prop_val = field == "I1" ? Float64(get(prop, "I1", get(prop, "I", ref))) : Float64(get(prop, field, ref))
        abs(prop_val - ref) <= 1e-10 * max(1.0, abs(ref), abs(prop_val)) || return false
    end
    return true
end

function _stress_beam_station_section(st::AbstractDict, prop::AbstractDict)
    I1 = _stress_beam_station_property_value(st, prop, "I1")
    I2 = _stress_beam_station_property_value(st, prop, "I2")
    return (
        A = _stress_beam_station_property_value(st, prop, "A"),
        Iy = I2,
        Iz = I1,
        I12 = _stress_beam_station_property_value(st, prop, "I12"),
        J = _stress_beam_station_property_value(st, prop, "J"),
    )
end

function _stress_beam_recovery_points(prop::AbstractDict, station)
    value(field::AbstractString) = Float64(get(station isa AbstractDict ? station : prop, field, get(prop, field, 0.0)))
    return [
        (value("C1"), value("C2")),
        (value("D1"), value("D2")),
        (value("E1"), value("E2")),
        (value("F1"), value("F2")),
    ]
end

function _stress_beam_force_flexibility_recovery(L,prop,bar,E,G,u_local,fixed_end_load)
    _pbeam_force_flexibility_active(prop) || return nothing
    norm(fixed_end_load)<=1e-12 || error("PLOAD1 recovery for tapered PBEAM force-flexibility elements is not implemented.")
    stations=sort(collect(prop["STATIONS"]);by=s->Float64(s["X"]))
    Ke=Matrix(_beam_local_stiffness(L,prop,E,G))
    pa=Int(get(bar,"PA",0));pb=Int(get(bar,"PB",0))
    (pa!=0 || pb!=0) && apply_bar_pin_flags!(Ke,pa,pb)
    return (f_local=_pbeam_neutral_axis_section_forces(Ke*u_local,prop),
        station_a=first(stations),station_b=last(stations),
        section_a=_stress_beam_station_section(first(stations),prop),
        section_b=_stress_beam_station_section(last(stations),prop))
end

function _stress_beam_station_condensed_force_recovery(
    L::Float64,
    prop::AbstractDict,
    E::Float64,
    G::Float64,
    u_boundary_local::AbstractVector{<:Real},
)
    stations = _stress_beam_sorted_stations(prop)
    length(stations) >= 2 || return nothing
    first_x = Float64(get(first(stations), "X", 0.0))
    last_x = Float64(get(last(stations), "X", 0.0))
    first_x <= 1e-8 && last_x >= 1.0 - 1e-8 ||
        error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations requires stations spanning X=0.0 to X=1.0.")
    length(u_boundary_local) == 12 ||
        error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations requires a 12-DOF boundary displacement vector.")

    n = length(stations)
    nd = 6 * n
    K = zeros(Float64, nd, nd)
    segment_data = NamedTuple{(:dofs, :Ke),Tuple{Vector{Int},Matrix{Float64}}}[]
    K1 = Float64(get(prop, "K1", 0.0))
    K2 = Float64(get(prop, "K2", 0.0))

    for s in 1:(n - 1)
        xa = Float64(get(stations[s], "X", 0.0))
        xb = Float64(get(stations[s + 1], "X", 1.0))
        seg_frac = xb - xa
        seg_frac > 1e-10 || continue
        segL = seg_frac * L
        sec_a = _stress_beam_station_section(stations[s], prop)
        sec_b = _stress_beam_station_section(stations[s + 1], prop)
        A = 0.5 * (sec_a.A + sec_b.A)
        Iy = 0.5 * (sec_a.Iy + sec_b.Iy)
        Iz = 0.5 * (sec_a.Iz + sec_b.Iz)
        I12 = 0.5 * (sec_a.I12 + sec_b.I12)
        J = 0.5 * (sec_a.J + sec_b.J)
        A > 0.0 || error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations requires positive segment area.")
        Iy >= 0.0 || error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations requires nonnegative segment I2/Iy.")
        Iz >= 0.0 || error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations requires nonnegative segment I1/Iz.")
        J >= 0.0 || error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations requires nonnegative segment J.")
        As_y = K1 > 0.0 ? K1 * A : Inf
        As_z = K2 > 0.0 ? K2 * A : Inf
        Ke_seg = Matrix{Float64}(FEM.stiffness_frame3d(segL, A, Iy, Iz, J, E, G; As_y=As_y, As_z=As_z, I12=I12))
        dofs = collect(vcat(((s - 1) * 6 + 1):(s * 6), (s * 6 + 1):((s + 1) * 6)))
        for c in 1:12, r in 1:12
            K[dofs[r], dofs[c]] += Ke_seg[r, c]
        end
        push!(segment_data, (dofs=dofs, Ke=Ke_seg))
    end
    isempty(segment_data) && return nothing

    boundary = vcat(1:6, (nd - 5):nd)
    T = zeros(Float64, nd, length(boundary))
    T[boundary, :] .= Matrix{Float64}(I, length(boundary), length(boundary))
    if nd > 12
        internal = collect(7:(nd - 6))
        T[internal, :] .= -(K[internal, internal] \ K[internal, boundary])
    end
    u_station = T * Float64.(u_boundary_local)

    first_seg = first(segment_data)
    last_seg = last(segment_data)
    f_first = first_seg.Ke * u_station[first_seg.dofs]
    f_last = last_seg.Ke * u_station[last_seg.dofs]
    f_local = zeros(Float64, 12)
    f_local[1:6] .= f_first[1:6]
    f_local[7:12] .= f_last[7:12]
    return (
        f_local = f_local,
        station_a = first(stations),
        station_b = last(stations),
        section_a = _stress_beam_station_section(first(stations), prop),
        section_b = _stress_beam_station_section(last(stations), prop),
    )
end

function recover_bar_stresses!(
    model,
    id_map,
    X,
    node_R,
    u_global,
    stresses,
    results_json;
    active_load_id=nothing,
    active_load_scale::Float64=1.0,
)
    # A self-equilibrated distributed load can have a zero end-load vector
    # while retaining interior stress. Inspect selected load membership, not
    # only the condensed vector; unrelated inactive cards do not invalidate it.
    active_scales = _load_sid_scales(model, active_load_id, active_load_scale)
    active_body_loading = any(any(haskey(active_scales,Int(get(load,"SID",0)))
        for load in get(model,key,Any[])) for key in ("GRAVs","RFORCEs","ACCELs","ACCEL1s"))
    distributed_beams = Set(Int(get(load,"EID",0)) for load in get(model,"PLOAD1s",Any[])
        if haskey(active_scales,Int(get(load,"SID",0))))
    @inline function frame_force_dict_from_local(f_local)
        return Dict(
            "axial" => f_local[7],
            "shear_1" => -f_local[2],
            "shear_2" => -f_local[3],
            "torque" => -f_local[4],
            "moment_a1" => -f_local[6],
            "moment_a2" => f_local[5],
            "moment_b1" => f_local[12],
            "moment_b2" => -f_local[11],
        )
    end

    @inline function surface_stress_sign(prop)
        section_type = uppercase(string(get(prop, "TYPE", "")))
        return section_type in ("ROD", "TUBE", "TUBE2") ? 1.0 : -1.0
    end

    @inline function recover_surface_stress(prop, m1, m2, yj, zj, Iy, Iz, I12_sr)
        sigma = if abs(Iz*Iy - I12_sr^2) > 1e-30
            ((m1*Iy - m2*I12_sr)*yj + (m2*Iz - m1*I12_sr)*zj) / (Iz*Iy - I12_sr^2)
        else
            m1*yj/max(Iz, 1e-30) + m2*zj/max(Iy, 1e-30)
        end
        return surface_stress_sign(prop) * sigma
    end

    for (id, bar) in model["CBARs"]
        eid = _stress_entry_public_id(id, bar)
        pid = string(bar["PID"])
        if !haskey(model["PBARLs"], pid); continue; end
        prop = model["PBARLs"][pid]
        mid = string(prop["MID"])
        if !haskey(model["MATs"], mid); continue; end

        if !haskey(id_map, bar["GA"]) || !haskey(id_map, bar["GB"]); continue; end
        i1, i2 = id_map[bar["GA"]], id_map[bar["GB"]]
        mat = _effective_mat1_for_nodes(model, mid, [bar["GA"], bar["GB"]])
        mat === nothing && continue

        p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
        p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])

        wa, wb, has_offset, p1_eff, p2_eff = bar_offsets_and_endpoints(bar, p1, p2; model=model, id_map=id_map, node_coords=X)
        L = norm(p2_eff - p1_eff)
        if L < 1e-9; continue; end
        vx = normalize(p2_eff - p1_eff)
        v_ref = resolve_bar_vref(bar, p1, id_map, X; model=model)

        if norm(v_ref) < 1e-6
             v_ref = SVector(0.0,0.0,1.0)
             if abs(dot(vx, v_ref)) > 0.9; v_ref = SVector(0.0,1.0,0.0); end
        end
        vz = normalize(cross(vx, v_ref))
        vy = cross(vz, vx)
        Rel_t = vcat(vx', vy', vz')

        TR1 = Rel_t * node_R[i1]
        TR2 = Rel_t * node_R[i2]
        u_el = zeros(12)
        u_el[1:3] = TR1 * u_global[(i1-1)*6+1:(i1-1)*6+3]
        u_el[4:6] = TR1 * u_global[(i1-1)*6+4:(i1-1)*6+6]
        u_el[7:9] = TR2 * u_global[(i2-1)*6+1:(i2-1)*6+3]
        u_el[10:12] = TR2 * u_global[(i2-1)*6+4:(i2-1)*6+6]
        if has_offset
            S_wa = skew3(wa); S_wb = skew3(wb)
            θ_glob_A = node_R[i1] * u_global[(i1-1)*6+4:(i1-1)*6+6]
            θ_glob_B = node_R[i2] * u_global[(i2-1)*6+4:(i2-1)*6+6]
            u_el[1:3] -= Rel_t * S_wa * θ_glob_A
            u_el[7:9] -= Rel_t * S_wb * θ_glob_B
        end

        u_el[7] -= L * _thermal_strain_for_nodes(model, mat, (bar["GA"], bar["GB"]))
        pa = Int(get(bar, "PA", 0))
        pb = Int(get(bar, "PB", 0))
        fixed_end_load = _beam_pload1_local_load_vector_for_sid(
            model, eid, active_load_id, L, active_load_scale)

        station_recovery = _stress_beam_force_flexibility_recovery(
            L,prop,bar,mat["E"],mat["G"],u_el,fixed_end_load)
        if station_recovery === nothing && !_stress_beam_station_properties_constant(prop)
            if has_offset || pa != 0 || pb != 0
                error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations with WA/WB offsets or PA/PB releases is not guarded yet.")
            end
            if norm(fixed_end_load) > 1e-12
                error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations with PLOAD1 fixed-end loads is not guarded yet.")
            end
            station_recovery = _stress_beam_station_condensed_force_recovery(
                Float64(L), prop, Float64(mat["E"]), Float64(mat["G"]), u_el)
        end

        if station_recovery === nothing
            Iy, Iz = _bar_bending_inertias(prop)
            Iyz = Float64(get(prop, "I12", 0.0))
            K1 = get(prop, "K1", 0.0); K2 = get(prop, "K2", 0.0)
            As_y = (K1 > 0.0) ? K1 * prop["A"] : Inf
            As_z = (K2 > 0.0) ? K2 * prop["A"] : Inf
            Ke_loc = _beam_local_stiffness(L,prop,mat["E"],mat["G"])
            if pa != 0 || pb != 0
                Ke_loc = Matrix(Ke_loc)
                apply_bar_pin_flags!(Ke_loc, pa, pb)
            end
            forces = frame_force_dict_from_local(_pbeam_neutral_axis_section_forces(
                Ke_loc * u_el - fixed_end_load, prop))
            A_bar = Float64(prop["A"])
            section_a = (A=A_bar, Iy=Float64(Iy), Iz=Float64(Iz), I12=Float64(Iyz))
            section_b = section_a
            station_a = nothing
            station_b = nothing
        else
            forces = frame_force_dict_from_local(station_recovery.f_local)
            section_a = station_recovery.section_a
            section_b = station_recovery.section_b
            station_a = station_recovery.station_a
            station_b = station_recovery.station_b
        end

        sig_axial_a = (abs(section_a.A) > 1e-30) ? forces["axial"]/section_a.A : 0.0
        sig_axial_b = (abs(section_b.A) > 1e-30) ? forces["axial"]/section_b.A : 0.0
        sig_axial = abs(sig_axial_a) >= abs(sig_axial_b) ? sig_axial_a : sig_axial_b
        axial_strain = mat["E"] > 0 ? sig_axial / mat["E"] : 0.0
        axial_strain_a = mat["E"] > 0 ? sig_axial_a / mat["E"] : 0.0
        axial_strain_b = mat["E"] > 0 ? sig_axial_b / mat["E"] : 0.0
        stresses[eid] = abs(sig_axial)
        push!(results_json["forces"]["cbar"], Dict("eid" => eid, "axial" => forces["axial"], "shear_1" => forces["shear_1"], "shear_2" => forces["shear_2"], "torque" => forces["torque"], "moment_a1" => forces["moment_a1"], "moment_a2" => forces["moment_a2"], "moment_b1" => forces["moment_b1"], "moment_b2" => forces["moment_b2"]))

        end_a = Dict{String,Float64}()
        end_b = Dict{String,Float64}()
        for (j, (yj, zj)) in enumerate(_stress_beam_recovery_points(prop, station_a))
            end_a["p$j"] = recover_surface_stress(prop, forces["moment_a1"], forces["moment_a2"], yj, zj, section_a.Iy, section_a.Iz, section_a.I12)
        end
        for (j, (yj, zj)) in enumerate(_stress_beam_recovery_points(prop, station_b))
            end_b["p$j"] = recover_surface_stress(prop, forces["moment_b1"], forces["moment_b2"], yj, zj, section_b.Iy, section_b.Iz, section_b.I12)
        end
        stress_entry = Dict("eid"=>eid, "end_a"=>end_a, "end_b"=>end_b, "axial"=>sig_axial)
        strain_entry = Dict("eid"=>eid, "axial"=>axial_strain)
        if station_recovery !== nothing
            stress_entry["axial_end_a"] = sig_axial_a
            stress_entry["axial_end_b"] = sig_axial_b
            strain_entry["axial_end_a"] = axial_strain_a
            strain_entry["axial_end_b"] = axial_strain_b
        end
        merge!(stress_entry,beam_t_stress_envelope(prop,forces;
            material_type=get(mat,"TYPE","MAT1"),varying_section=station_recovery!==nothing,
            distributed_loading=norm(fixed_end_load)>1e-12||active_body_loading||eid in distributed_beams))
        push!(results_json["stresses"]["cbar"], stress_entry)
        push!(results_json["strains"]["cbar"], strain_entry)
    end

    # --- CBEAMs (identical recovery to CBAR) ---
    for (id, bar) in get(model, "CBEAMs", Dict())
        eid = _stress_entry_public_id(id, bar)
        pid = string(bar["PID"])
        if !haskey(model["PBARLs"], pid); continue; end
        prop = model["PBARLs"][pid]
        mid = string(prop["MID"])
        if !haskey(model["MATs"], mid); continue; end

        if !haskey(id_map, bar["GA"]) || !haskey(id_map, bar["GB"]); continue; end
        i1, i2 = id_map[bar["GA"]], id_map[bar["GB"]]
        mat = _effective_mat1_for_nodes(model, mid, [bar["GA"], bar["GB"]])
        mat === nothing && continue

        p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
        p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])

        wa, wb, has_offset, p1_eff, p2_eff = bar_offsets_and_endpoints(bar, p1, p2; model=model, id_map=id_map, node_coords=X)
        L = norm(p2_eff - p1_eff)
        if L < 1e-9; continue; end
        vx = normalize(p2_eff - p1_eff)
        v_ref = resolve_bar_vref(bar, p1, id_map, X; model=model)

        if norm(v_ref) < 1e-6
             v_ref = SVector(0.0,0.0,1.0)
             if abs(dot(vx, v_ref)) > 0.9; v_ref = SVector(0.0,1.0,0.0); end
        end
        vz = normalize(cross(vx, v_ref))
        vy = cross(vz, vx)
        Rel_t = vcat(vx', vy', vz')

        TR1 = Rel_t * node_R[i1]
        TR2 = Rel_t * node_R[i2]
        u_el = zeros(12)
        u_el[1:3] = TR1 * u_global[(i1-1)*6+1:(i1-1)*6+3]
        u_el[4:6] = TR1 * u_global[(i1-1)*6+4:(i1-1)*6+6]
        u_el[7:9] = TR2 * u_global[(i2-1)*6+1:(i2-1)*6+3]
        u_el[10:12] = TR2 * u_global[(i2-1)*6+4:(i2-1)*6+6]
        if has_offset
            S_wa = skew3(wa); S_wb = skew3(wb)
            θ_glob_A = node_R[i1] * u_global[(i1-1)*6+4:(i1-1)*6+6]
            θ_glob_B = node_R[i2] * u_global[(i2-1)*6+4:(i2-1)*6+6]
            u_el[1:3] -= Rel_t * S_wa * θ_glob_A
            u_el[7:9] -= Rel_t * S_wb * θ_glob_B
        end

        u_el[7] -= L * _thermal_strain_for_nodes(model, mat, (bar["GA"], bar["GB"]))
        pa = Int(get(bar, "PA", 0))
        pb = Int(get(bar, "PB", 0))
        fixed_end_load = _beam_pload1_local_load_vector_for_sid(
            model, eid, active_load_id, L, active_load_scale)

        station_recovery = _stress_beam_force_flexibility_recovery(
            L,prop,bar,mat["E"],mat["G"],u_el,fixed_end_load)
        if station_recovery === nothing && !_stress_beam_station_properties_constant(prop)
            if has_offset || pa != 0 || pb != 0
                error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations with WA/WB offsets or PA/PB releases is not guarded yet.")
            end
            if norm(fixed_end_load) > 1e-12
                error("SOL101 beam stress recovery for varying PBEAM/PBEAML stations with PLOAD1 fixed-end loads is not guarded yet.")
            end
            station_recovery = _stress_beam_station_condensed_force_recovery(
                Float64(L), prop, Float64(mat["E"]), Float64(mat["G"]), u_el)
        end

        if station_recovery === nothing
            Iy, Iz = _bar_bending_inertias(prop)
            Iyz = Float64(get(prop, "I12", 0.0))
            K1 = get(prop, "K1", 0.0); K2 = get(prop, "K2", 0.0)
            As_y = (K1 > 0.0) ? K1 * prop["A"] : Inf
            As_z = (K2 > 0.0) ? K2 * prop["A"] : Inf
            Ke_loc = _beam_local_stiffness(L,prop,mat["E"],mat["G"])
            if pa != 0 || pb != 0
                Ke_loc = Matrix(Ke_loc)
                apply_bar_pin_flags!(Ke_loc, pa, pb)
            end
            forces = frame_force_dict_from_local(_pbeam_neutral_axis_section_forces(
                Ke_loc * u_el - fixed_end_load, prop))
            A_bar = Float64(prop["A"])
            section_a = (A=A_bar, Iy=Float64(Iy), Iz=Float64(Iz), I12=Float64(Iyz))
            section_b = section_a
            station_a = nothing
            station_b = nothing
        else
            forces = frame_force_dict_from_local(station_recovery.f_local)
            section_a = station_recovery.section_a
            section_b = station_recovery.section_b
            station_a = station_recovery.station_a
            station_b = station_recovery.station_b
        end

        sig_axial_a = (abs(section_a.A) > 1e-30) ? forces["axial"]/section_a.A : 0.0
        sig_axial_b = (abs(section_b.A) > 1e-30) ? forces["axial"]/section_b.A : 0.0
        sig_axial = abs(sig_axial_a) >= abs(sig_axial_b) ? sig_axial_a : sig_axial_b
        axial_strain = mat["E"] > 0 ? sig_axial / mat["E"] : 0.0
        axial_strain_a = mat["E"] > 0 ? sig_axial_a / mat["E"] : 0.0
        axial_strain_b = mat["E"] > 0 ? sig_axial_b / mat["E"] : 0.0
        stresses[eid] = abs(sig_axial)
        push!(results_json["forces"]["cbar"], Dict("eid" => eid, "axial" => forces["axial"], "shear_1" => forces["shear_1"], "shear_2" => forces["shear_2"], "torque" => forces["torque"], "moment_a1" => forces["moment_a1"], "moment_a2" => forces["moment_a2"], "moment_b1" => forces["moment_b1"], "moment_b2" => forces["moment_b2"]))

        end_a = Dict{String,Float64}()
        end_b = Dict{String,Float64}()
        for (j, (yj, zj)) in enumerate(_stress_beam_recovery_points(prop, station_a))
            end_a["p$j"] = recover_surface_stress(prop, forces["moment_a1"], forces["moment_a2"], yj, zj, section_a.Iy, section_a.Iz, section_a.I12)
        end
        for (j, (yj, zj)) in enumerate(_stress_beam_recovery_points(prop, station_b))
            end_b["p$j"] = recover_surface_stress(prop, forces["moment_b1"], forces["moment_b2"], yj, zj, section_b.Iy, section_b.Iz, section_b.I12)
        end
        stress_entry = Dict("eid"=>eid, "end_a"=>end_a, "end_b"=>end_b, "axial"=>sig_axial)
        strain_entry = Dict("eid"=>eid, "axial"=>axial_strain)
        if station_recovery !== nothing
            stress_entry["axial_end_a"] = sig_axial_a
            stress_entry["axial_end_b"] = sig_axial_b
            strain_entry["axial_end_a"] = axial_strain_a
            strain_entry["axial_end_b"] = axial_strain_b
        end
        merge!(stress_entry,beam_t_stress_envelope(prop,forces;
            material_type=get(mat,"TYPE","MAT1"),varying_section=station_recovery!==nothing,
            distributed_loading=norm(fixed_end_load)>1e-12||active_body_loading||eid in distributed_beams))
        push!(results_json["stresses"]["cbar"], stress_entry)
        push!(results_json["strains"]["cbar"], strain_entry)
    end
end

function recover_rod_stresses!(model, id_map, X, node_R, u_global, stresses, results_json)
    # CROD recovery
    crods = get(model, "CRODs", Dict())
    prods = get(model, "PRODs", Dict())
    for (id, rod) in crods
        eid = _stress_entry_public_id(id, rod)
        pid = string(rod["PID"])
        if !haskey(prods, pid); continue; end
        prop = prods[pid]
        mid = string(prop["MID"])
        if !haskey(model["MATs"], mid); continue; end

        if !haskey(id_map, rod["GA"]) || !haskey(id_map, rod["GB"]); continue; end
        i1, i2 = id_map[rod["GA"]], id_map[rod["GB"]]
        mat = _effective_mat1_for_nodes(model, mid, [rod["GA"], rod["GB"]])
        mat === nothing && continue

        p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
        p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])
        L = norm(p2-p1)
        if L < 1e-9; continue; end
        vx = normalize(p2-p1)
        ref = abs(vx[3]) < 0.9 ? SVector(0.0,0.0,1.0) : SVector(0.0,1.0,0.0)
        vz = normalize(cross(vx, ref))
        vy = cross(vz, vx)
        Rel_t = vcat(vx', vy', vz')

        u_el = zeros(12)
        u_el[1:3] = Rel_t * node_R[i1] * u_global[(i1-1)*6+1:(i1-1)*6+3]
        u_el[4:6] = Rel_t * node_R[i1] * u_global[(i1-1)*6+4:(i1-1)*6+6]
        u_el[7:9] = Rel_t * node_R[i2] * u_global[(i2-1)*6+1:(i2-1)*6+3]
        u_el[10:12] = Rel_t * node_R[i2] * u_global[(i2-1)*6+4:(i2-1)*6+6]

        u_el[7] -= L * _thermal_strain_for_nodes(model, mat, (rod["GA"], rod["GB"]))
        axial_force = mat["E"] * prop["A"] / L * (u_el[7] - u_el[1])
        torque = mat["G"] * prop["J"] / L * (u_el[10] - u_el[4])
        axial_stress = prop["A"] > 0 ? axial_force / prop["A"] : 0.0
        torsional_stress = prop["J"] > 0 && haskey(prop, "C") && prop["C"] > 0 ? torque * prop["C"] / prop["J"] : 0.0
        stresses[eid] = abs(axial_stress)
        axial_strain = mat["E"] > 0 ? axial_stress / mat["E"] : 0.0
        push!(results_json["forces"]["crod"], Dict("eid" => eid, "axial" => axial_force, "torque" => torque))
        push!(results_json["stresses"]["crod"], Dict("eid" => eid, "axial" => axial_stress, "torsional" => torsional_stress))
        push!(results_json["strains"]["crod"], Dict("eid" => eid, "axial" => axial_strain, "torsional" => mat["G"] > 0 ? torsional_stress / mat["G"] : 0.0))
    end

    # CONROD recovery
    conrods = get(model, "CONRODs", Dict())
    for (id, rod) in conrods
        eid = _stress_entry_public_id(id, rod)
        mid = string(rod["MID"])
        if !haskey(model["MATs"], mid); continue; end
        if !haskey(id_map, rod["GA"]) || !haskey(id_map, rod["GB"]); continue; end
        i1, i2 = id_map[rod["GA"]], id_map[rod["GB"]]
        mat = _effective_mat1_for_nodes(model, mid, [rod["GA"], rod["GB"]])
        mat === nothing && continue
        p1 = SVector{3}(X[i1,1], X[i1,2], X[i1,3])
        p2 = SVector{3}(X[i2,1], X[i2,2], X[i2,3])
        L = norm(p2-p1)
        if L < 1e-9; continue; end
        vx = normalize(p2-p1)
        ref = abs(vx[3]) < 0.9 ? SVector(0.0,0.0,1.0) : SVector(0.0,1.0,0.0)
        vz = normalize(cross(vx, ref))
        vy = cross(vz, vx)
        Rel_t = vcat(vx', vy', vz')
        u_el = zeros(12)
        u_el[1:3] = Rel_t * node_R[i1] * u_global[(i1-1)*6+1:(i1-1)*6+3]
        u_el[4:6] = Rel_t * node_R[i1] * u_global[(i1-1)*6+4:(i1-1)*6+6]
        u_el[7:9] = Rel_t * node_R[i2] * u_global[(i2-1)*6+1:(i2-1)*6+3]
        u_el[10:12] = Rel_t * node_R[i2] * u_global[(i2-1)*6+4:(i2-1)*6+6]
        u_el[7] -= L * _thermal_strain_for_nodes(model, mat, (rod["GA"], rod["GB"]))
        axial_force = mat["E"] * rod["A"] / L * (u_el[7] - u_el[1])
        torque = mat["G"] * rod["J"] / L * (u_el[10] - u_el[4])
        axial_stress = rod["A"] > 0 ? axial_force / rod["A"] : 0.0
        torsional_stress = rod["J"] > 0 && rod["C"] > 0 ? torque * rod["C"] / rod["J"] : 0.0
        stresses[eid] = abs(axial_stress)
        axial_strain = mat["E"] > 0 ? axial_stress / mat["E"] : 0.0
        push!(results_json["forces"]["conrod"], Dict("eid" => eid, "axial" => axial_force, "torque" => torque))
        push!(results_json["stresses"]["conrod"], Dict("eid" => eid, "axial" => axial_stress, "torsional" => torsional_stress))
        push!(results_json["strains"]["conrod"], Dict("eid" => eid, "axial" => axial_strain, "torsional" => mat["G"] > 0 ? torsional_stress / mat["G"] : 0.0))
    end
end

function recover_spring_forces!(model, id_map, u_global, stresses, results_json)
    celases = get(model, "CELASs", Dict())
    pelases = get(model, "PELASs", Dict())
    for (id, spring) in celases
        eid = _stress_entry_public_id(id, spring)
        if get(spring, "TYPE", "CELAS1") == "CELAS2"
            K_spring = Float64(get(spring, "K", 0.0))
        else
            pid = string(get(spring, "PID", 0))
            if !haskey(pelases, pid); continue; end
            K_spring = Float64(pelases[pid]["K"])
        end
        g1 = spring["G1"]; c1 = spring["C1"]
        g2 = spring["G2"]; c2 = spring["C2"]
        u1 = 0.0; u2 = 0.0
        if g1 > 0 && haskey(id_map, g1) && c1 > 0
            u1 = u_global[(id_map[g1]-1)*6 + c1]
        end
        if g2 > 0 && haskey(id_map, g2) && c2 > 0
            u2 = u_global[(id_map[g2]-1)*6 + c2]
        end
        spring_force = K_spring * (u1 - u2)
        stresses[eid] = abs(spring_force)
        push!(results_json["forces"]["celas1"], Dict("eid" => eid, "force" => spring_force))
        push!(results_json["stresses"]["celas1"], Dict("eid" => eid, "force" => spring_force))
        push!(results_json["strains"]["celas1"], Dict("eid" => eid, "deformation" => u1 - u2))
    end
end

function recover_solid_stresses!(model, id_map, X, node_R, u_global, stresses, results_json)
    csolids = get(model, "CSOLIDs", Dict())
    psolids = get(model, "PSOLIDs", Dict())
    mats = model["MATs"]
    coords_buf = zeros(10, 3)

    for (id, el) in csolids
        eid = _stress_entry_public_id(id, el)
        pid = string(el["PID"])
        if !haskey(psolids, pid); continue; end
        prop = psolids[pid]
        nids = el["NODES"]
        nn = length(nids)
        mid = string(prop["MID"])
        if !haskey(mats, mid); continue; end
        mat = _effective_mat1_for_nodes(model, mid, nids)
        etype = get(el, "TYPE", "")

        valid = true
        for k in 1:nn
            if !haskey(id_map, nids[k]); valid = false; break; end
        end
        if !valid; continue; end

        # Gather coordinates
        for k in 1:nn
            idx = id_map[nids[k]]
            coords_buf[k,1] = X[idx,1]; coords_buf[k,2] = X[idx,2]; coords_buf[k,3] = X[idx,3]
        end

        # Extract element displacements (translational DOFs only, in global coords)
        ndof_el = nn * 3
        u_el = zeros(ndof_el)
        for k in 1:nn
            idx = id_map[nids[k]]
            u_local = u_global[(idx-1)*6+1:(idx-1)*6+3]
            u_glob = node_R[idx] * u_local
            u_el[(k-1)*3+1:(k-1)*3+3] = u_glob
        end

        _subtract_thermal_solid_displacements!(u_el,
            _thermal_strain_for_nodes(model, mat, nids), view(coords_buf, 1:nn, :))
        E_mat = Float64(mat["E"]); nu_mat = Float64(mat["NU"])
        D = FEM.iso_3d_constitutive(E_mat, nu_mat)

        # Use the same assumed strain and condensed normal modes as the
        # ordinary eight-node solid stiffness. Alternative formulations retain
        # their existing recovery convention.
        enhanced_fields = nothing
        if etype == "CHEXA" && nn == 8 && get(el,"ABAQUS_TYPE","") != "C3D8" &&
                FEM.fem_env_bool("JFEM_CHEXA8_EAS", true) &&
                FEM.fem_env_bool("JFEM_CHEXA8_NATURAL_SHEAR", true)
            points = ((0.,0.,0.), (-1.,-1.,-1.), (1.,-1.,-1.),
                (1.,1.,-1.), (-1.,1.,-1.), (-1.,-1.,1.),
                (1.,-1.,1.), (1.,1.,1.), (-1.,1.,1.))
            enhanced_fields = FEM.hexa8_section_fields(
                view(coords_buf, 1:8, :), E_mat, nu_mat, u_el; points=points)
        end

        # Compute B at centroid and recover stress
        local B_cen
        local elem_key::String
        if etype == "CTETRA" && nn == 10
            B_cen = FEM.solid_centroid_B_tetra10(view(coords_buf, 1:10, :))
            elem_key = "ctetra"
        elseif etype == "CTETRA" && nn == 4
            B_cen = FEM.solid_centroid_B_tetra4(view(coords_buf, 1:4, :))
            elem_key = "ctetra"
        elseif etype == "CHEXA" && nn == 8
            B_cen = get(el,"ABAQUS_TYPE","")=="C3D8" ? FEM.solid_centroid_B_hexa8_abaqus(view(coords_buf, 1:8, :)) : FEM.solid_centroid_B_hexa8(view(coords_buf, 1:8, :))
            elem_key = "chexa"
        elseif etype == "CPENTA" && nn == 6
            B_cen = FEM.solid_centroid_B_cpenta6(view(coords_buf, 1:6, :))
            elem_key = "cpenta"
        else
            continue
        end

        if enhanced_fields !== nothing
            B_cen = enhanced_fields.states[1].B
        end
        stress_vec, strain_vec, vm = FEM.stress_solid_3d(B_cen, D, u_el)
        stresses[eid] = vm

        # Corner stress recovery for CHEXA8 (at 8 corner nodes)
        corner_stresses = []
        if etype == "CHEXA" && nn == 8 && get(el,"ABAQUS_TYPE","")!="C3D8"
            xi_corners  = [-1.0, 1.0, 1.0,-1.0,-1.0, 1.0, 1.0,-1.0]
            eta_corners = [-1.0,-1.0, 1.0, 1.0,-1.0,-1.0, 1.0, 1.0]
            zet_corners = [-1.0,-1.0,-1.0,-1.0, 1.0, 1.0, 1.0, 1.0]
            xi_n  = [-1.0, 1.0, 1.0,-1.0,-1.0, 1.0, 1.0,-1.0]
            eta_n = [-1.0,-1.0, 1.0, 1.0,-1.0,-1.0, 1.0, 1.0]
            zet_n = [-1.0,-1.0,-1.0,-1.0, 1.0, 1.0, 1.0, 1.0]
            coords_view = view(coords_buf, 1:8, :)
            for ci in 1:8
                xi = xi_corners[ci]; eta = eta_corners[ci]; zet = zet_corners[ci]
                dN_dxi = zeros(3, 8)
                for i in 1:8
                    dN_dxi[1,i] = 0.125*xi_n[i]*(1+eta_n[i]*eta)*(1+zet_n[i]*zet)
                    dN_dxi[2,i] = 0.125*eta_n[i]*(1+xi_n[i]*xi)*(1+zet_n[i]*zet)
                    dN_dxi[3,i] = 0.125*zet_n[i]*(1+xi_n[i]*xi)*(1+eta_n[i]*eta)
                end
                J = dN_dxi * coords_view
                if abs(det(J)) < 1e-30; continue; end
                dN_dx = inv(J) * dN_dxi
                B_corner = zeros(6, 24)
                for i in 1:8
                    c = (i-1)*3
                    dx=dN_dx[1,i]; dy=dN_dx[2,i]; dz=dN_dx[3,i]
                    B_corner[1,c+1]=dx; B_corner[2,c+2]=dy; B_corner[3,c+3]=dz
                    B_corner[4,c+1]=dy; B_corner[4,c+2]=dx
                    B_corner[5,c+2]=dz; B_corner[5,c+3]=dy
                    B_corner[6,c+1]=dz; B_corner[6,c+3]=dx
                end
                if enhanced_fields !== nothing
                    B_corner = enhanced_fields.states[ci+1].B
                end
                s_c, _, vm_c = FEM.stress_solid_3d(B_corner, D, u_el)
                push!(corner_stresses, Dict("grid"=>nids[ci], "sxx"=>s_c[1],"syy"=>s_c[2],"szz"=>s_c[3],
                    "txy"=>s_c[4],"tyz"=>s_c[5],"tzx"=>s_c[6],"von_mises"=>vm_c))
            end
        end

        stress_entry = Dict{String,Any}(
            "eid" => eid,
            "sxx" => stress_vec[1], "syy" => stress_vec[2], "szz" => stress_vec[3],
            "txy" => stress_vec[4], "tyz" => stress_vec[5], "tzx" => stress_vec[6],
            "von_mises" => vm
        )
        if !isempty(corner_stresses); stress_entry["corners"] = corner_stresses; end
        push!(results_json["stresses"][elem_key], stress_entry)
        push!(results_json["strains"][elem_key], Dict(
            "eid" => eid,
            "exx" => strain_vec[1], "eyy" => strain_vec[2], "ezz" => strain_vec[3],
            "gxy" => strain_vec[4], "gyz" => strain_vec[5], "gzx" => strain_vec[6]
        ))
    end
end
