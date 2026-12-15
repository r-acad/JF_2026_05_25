# Section tensors and coordinate transforms shared by the structural
# backends. Kinematics and initial-stress work belong to each formulation.
function _ensure_section_reference!(prop::AbstractDict)
    uppercase(string(get(prop, "TYPE", "PSHELL"))) == "PCOMP_CLT" || return prop
    haskey(prop, "T_REF") || (prop["T_REF"] = Float64(get(prop, "T", 0.0)))
    haskey(prop, "Cm_ref") || (prop["Cm_ref"] = Matrix{Float64}(prop["Cm"]))
    haskey(prop, "Cb_ref") || (prop["Cb_ref"] = Matrix{Float64}(prop["Cb"]))
    haskey(prop, "Cs_ref") || (prop["Cs_ref"] = Matrix{Float64}(prop["Cs"]))
    if !haskey(prop, "Bmb_ref")
        Bmb = get(prop, "Bmb", nothing)
        prop["Bmb_ref"] = Bmb === nothing ? nothing : Matrix{Float64}(Bmb)
    end
    return prop
end

function _shell_section_angle(model::Dict, el::AbstractDict, ctx, X; edge_reference::Bool=false)
    mcid = shell_material_coordinate_id(el)
    mcid == 0 && return shell_material_basic_rotation(ctx.v1, ctx.v2, ctx.v3)
    if mcid > 0
        coord = get(get(model, "CORDs", Dict()), string(mcid), nothing)
        coord === nothing && error("Shell $(ctx.element_id) references missing material coordinate $mcid.")
        return shell_material_rotation_from_coord(ctx.v1, ctx.v2, ctx.v3, coord)
    end
    theta = deg2rad(Float64(get(el, "THETA", 0.0)))
    # The reference CQUADR measures even laminate angles from the first
    # projected edge. Explicit material coordinate systems take precedence.
    if edge_reference || uppercase(string(get(ctx.property, "TYPE", "PSHELL"))) == "PSHELL"
        p1 = SVector{3,Float64}(X[ctx.node_indices[1], :])
        p2 = SVector{3,Float64}(X[ctx.node_indices[2], :])
        return shell_material_rotation_from_g12(ctx.v1, ctx.v2, ctx.v3, p1, p2, theta)
    end
    return theta
end

function _shell_section_tensors(model::Dict, prop::AbstractDict, el::AbstractDict;
                                  material_angle=deg2rad(Float64(get(el, "THETA", 0.0))))
    prop_type = uppercase(string(get(prop, "TYPE", "PSHELL")))
    if prop_type == "PCOMP_CLT"
        _ensure_section_reference!(prop)
        h = prop["T"]
        href = Float64(get(prop, "T_REF", h))
        href > 0.0 || error("PCOMP_CLT reference thickness must be positive.")
        ratio = h / href
        ratio > 0.0 || error("PCOMP_CLT thickness must be positive.")
        # Rotate the reference tensors before applying a possibly dual
        # thickness ratio. Rotation itself is independent of thickness.
        Cm = Matrix{Float64}(prop["Cm_ref"])
        Cb = Matrix{Float64}(prop["Cb_ref"])
        Cs = Matrix{Float64}(prop["Cs_ref"])
        Bmb = get(prop, "Bmb_ref", get(prop, "Bmb", nothing))
        Bmb_local = Bmb === nothing ? nothing : Matrix{Float64}(Bmb)
        Eref =
            if haskey(prop, "E_ref")
                Float64(prop["E_ref"])
            else
                maximum(abs.(Matrix{Float64}(prop["Cm_ref"]))) / max(Float64(get(prop, "T_REF", 1.0)), 1e-30)
            end
        Eref > 0.0 || (Eref = 1.0)

        beta = material_angle
        if abs(beta) > 1e-12
            FEM.rotate_constitutive_3x3!(Cm, beta)
            FEM.rotate_constitutive_3x3!(Cb, beta)
            FEM.rotate_constitutive_2x2!(Cs, beta)
            Bmb_local !== nothing && FEM.rotate_constitutive_3x3!(Bmb_local, beta)
        end
        return ratio .* Cm, ratio^3 .* Cb, ratio .* Cs, h, Eref,
               Bmb_local === nothing ? nothing : ratio^2 .* Bmb_local
    end

    # PSHELL's four materials describe independent membrane, bending,
    # transverse-shear and membrane/bending-coupling operators. Reuse the
    # common tensor semantics, including MAT2's *leading 2x2* MID3 block.
    # Build unit-thickness tensors so ForwardDiff can retain h's dual type.
    h = get(prop, "T", 0.0)
    h > 0 || error("PSHELL thickness must be positive.")
    mats = model["MATs"]
    mid = Int(get(prop, "MID", 0))
    material(id) = get(mats, string(id), nothing)
    mid2 = Int(get(prop, "MID2", mid))
    # A bending-only PSHELL has no membrane rigidity. Use MID2 for the
    # material scale and default shear law while preserving that zero.
    mat = mats[string(mid == 0 ? mid2 : mid)]
    mid3 = Int(get(prop, "MID3", mid))
    mid4 = Int(get(prop, "MID4", 0))
    br = Float64(get(prop, "BEND_RATIO", 1.0))
    tst = Float64(get(prop, "TS_T", 5.0 / 6.0))
    theta = material_angle
    Qm = pshell_plane_stress_matrix(mat, theta)
    Cm = (mid == 0 ? zero(h) : h) .* Qm
    bend_mat = mid2 == 0 ? nothing : material(mid2)
    mid2 != 0 && bend_mat === nothing && error("PSHELL references missing MID2 $mid2.")
    Cb = h^3 .* pshell_bending_constitutive_matrix(bend_mat, 1.0, br, theta)
    shear_mat = mid3 == 0 ? mat : material(mid3)
    shear_mat === nothing && error("PSHELL references missing MID3 $mid3.")
    Qs, _ = shell_transverse_shear_matrix(shear_mat, 1.0, tst, theta)
    Cs = (mid2 == 0 || br <= 1e-12) ? zero(h) .* Qs : h .* Qs
    Bmb = if mid4 != 0 && mid2 != 0 && br > 1e-12
        bmat = material(mid4)
        bmat === nothing && error("PSHELL references missing MID4 $mid4.")
        h^2 .* pshell_mid4_bmb_matrix(bmat, 1.0, theta)
    else
        nothing
    end
    # Retain the material-specific stabilization modulus used by the
    # existing shell operator; changing PSHELL's section tensors must not
    # also change an isotropic/orthotropic drilling penalty.
    mat_type = uppercase(string(get(mat, "TYPE", "MAT1")))
    Eref = if mat_type == "MAT1" || mat_type == "MAT1_EQUIV"
        Float64(get(mat, "E", 0.0))
    elseif mat_type == "MAT8"
        maximum(Float64(get(mat, key, 0.0)) for key in ("E1", "E2", "G12", "G1Z", "G2Z"))
    else
        max(maximum(abs, Qm), 1.0)
    end
    return Cm, Cb, Cs, h, Eref, Bmb
end

function _shell_quad_local_geometry(p1, p2, p3, p4)
    v1, v2, v3 = shell_element_frame_quad4(p1, p2, p3, p4, :diag)
    center = 0.25 .* (p1 .+ p2 .+ p3 .+ p4)
    lc = zeros(Float64, 4, 2)
    for (i, p) in enumerate((p1, p2, p3, p4))
        d = p - center
        lc[i, 1] = dot(d, v1)
        lc[i, 2] = dot(d, v2)
    end
    return lc, v1, v2, v3
end

function _shell_quad_transform(node_indices, v1, v2, v3, node_R)
    T = zeros(Float64, 24, 24)
    for k in 1:4
        idx = node_indices[k]
        base = (k - 1) * 6
        Rel = @SMatrix [v1[1] v1[2] v1[3]; v2[1] v2[2] v2[3]; v3[1] v3[2] v3[3]]
        Rn = node_R[idx]
        for rr in 1:3, cc in 1:3
            val = Rel[rr, 1] * Rn[1, cc] + Rel[rr, 2] * Rn[2, cc] + Rel[rr, 3] * Rn[3, cc]
            T[base + rr, base + cc] = val
            T[base + 3 + rr, base + 3 + cc] = val
        end
    end
    return T
end

function _shell_node_dofs(idxs)
    n = length(idxs)
    dofs = Vector{Int}(undef, 6n)
    for k in 1:n
        base_global = (idxs[k] - 1) * 6
        for d in 1:6
            dofs[(k - 1) * 6 + d] = base_global + d
        end
    end
    return dofs
end

function _shell_quad_B_center(lc::AbstractMatrix)
    dNr, dNs = FEM.shape_derivs_quad(0.0, 0.0)
    J11 = dNr[1] * lc[1,1] + dNr[2] * lc[2,1] + dNr[3] * lc[3,1] + dNr[4] * lc[4,1]
    J12 = dNr[1] * lc[1,2] + dNr[2] * lc[2,2] + dNr[3] * lc[3,2] + dNr[4] * lc[4,2]
    J21 = dNs[1] * lc[1,1] + dNs[2] * lc[2,1] + dNs[3] * lc[3,1] + dNs[4] * lc[4,1]
    J22 = dNs[1] * lc[1,2] + dNs[2] * lc[2,2] + dNs[3] * lc[3,2] + dNs[4] * lc[4,2]
    detJ = J11 * J22 - J12 * J21
    abs(detJ) > 1e-14 || error("SOL105 Kg recovery found a singular CQUAD4 Jacobian.")
    inv_det = 1.0 / detJ
    iJ11 =  J22 * inv_det
    iJ12 = -J12 * inv_det
    iJ21 = -J21 * inv_det
    iJ22 =  J11 * inv_det

    Bm = zeros(Float64, 3, 24)
    Bb = zeros(Float64, 3, 24)
    for k in 1:4
        dNdx = iJ11 * dNr[k] + iJ12 * dNs[k]
        dNdy = iJ21 * dNr[k] + iJ22 * dNs[k]
        base = (k - 1) * 6
        Bm[1, base + 1] = dNdx
        Bm[2, base + 2] = dNdy
        Bm[3, base + 1] = dNdy
        Bm[3, base + 2] = dNdx
        Bb[1, base + 5] = dNdx
        Bb[2, base + 4] = -dNdy
        Bb[3, base + 5] = dNdy
        Bb[3, base + 4] = -dNdx
    end
    return Bm, Bb
end
