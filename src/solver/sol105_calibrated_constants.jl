# SOL105 shell controls: defaults, environment overrides and applicability.
# Empirical coefficients are implementation choices. Validate sensitivity to
# these settings for the geometry, laminate and load level of interest.
"""Default values and descriptions of the supported shell formulation controls."""
const SOL105_CALIBRATED_CONSTANTS = (
    # ─────────────────────────────────────────────────────────────────
    # MacNeal RBF shear kernel (post-1978 calibration)
    # ─────────────────────────────────────────────────────────────────
    macneal_rbf_zb_scale = (
        value           = 1.28,
        env             = "JFEM_Q4_MACNEAL_RBF_ZB_SCALE",
        site            = "JFEM/src/FEMKernels.jl:4968",
        description     = "MacNeal 1978 RBF Zb residual-bending-flexibility scale.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    macneal_warp_tol = (
        value           = 1e-2,
        env             = "JFEM_Q4_MACNEAL_WARP_TOL",
        site            = "JFEM/src/solver/assembly.jl:2863",
        description     = "Maximum warp_ratio for an element to be MacNeal-eligible.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    macneal_pcomp_thick_h_over_l_min = (
        value           = 0.015,
        env             = "JFEM_Q4_MACNEAL_PCOMP_THICK_H_OVER_L_MIN",
        site            = "JFEM/src/solver/assembly.jl (h/L MacNeal route, ~line 3105)",
        description     = "Minimum h/L for a curved PCOMP element to be routed to the MacNeal RBF kernel.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    macneal_pcomp_thick_aspect_max = (
        value           = 3.5,
        env             = "JFEM_Q4_MACNEAL_PCOMP_THICK_ASPECT_MAX",
        site            = "JFEM/src/solver/assembly.jl (h/L MacNeal route, ~line 3110)",
        description     = "Maximum aspect ratio for an element to be routed to MacNeal by the thickness gate.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    macneal_pcomp_thick_kappa_l_min = (
        value           = 0.0,
        env             = "JFEM_Q4_MACNEAL_PCOMP_THICK_KAPPA_L_MIN",
        site            = "JFEM/src/solver/assembly.jl (h/L MacNeal route, ~line 3110)",
        description     = "Minimum κ_L (curvature × char length) for an element to be routed to MacNeal by the thickness gate.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    macneal_pcomp_thick_h_min = (
        value           = 0.0,
        env             = "JFEM_Q4_MACNEAL_PCOMP_THICK_H_MIN",
        site            = "JFEM/src/solver/assembly.jl (h/L MacNeal route, ~line 3110)",
        description     = "Minimum absolute shell thickness for an element to be routed to MacNeal by the thickness gate.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    macneal_bending_mid_aspect_band = (
        value           = "enabled for SOL105; mode=band, aspect 3.5..4.6, peak=4.05, mid_scale=0.76, warp_min=8e-5, kappa_L_min=5e-6",
        env             = "JFEM_Q4_MACNEAL_BENDING_ASPECT_*",
        site            = "JFEM/src/solver/assembly.jl (bend_const_scale in CQUAD4 stiffness assembly)",
        description     = "Generic SOL105 bending-constitutive scale for moderately elongated, warped/curved CQUAD4 shell elements.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    macneal_bending_low_aspect_band = (
        value           = "enabled for SOL105; mode=band, aspect 1.5..3.4, peak=2.5, mid_scale=1.10",
        env             = "JFEM_Q4_MACNEAL_BENDING_ASPECT2_*",
        site            = "JFEM/src/solver/assembly.jl (bend_const_scale in CQUAD4 stiffness assembly)",
        description     = "Generic SOL105 bending-constitutive scale for low-aspect CQUAD4 shell elements.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    # ─────────────────────────────────────────────────────────────────
    kg_quad4_stress_field_auto = (
        value           = "auto",
        env             = "JFEM_KG_QUAD4_STRESS_FIELD_MODE",
        site            = "JFEM/src/solver/assembly.jl:295",
        description     = "CQUAD4 geometric-stiffness stress-field selector.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    # MITC4 shear-locking attenuation (phi2)
    # ─────────────────────────────────────────────────────────────────
    phi2_alpha = (
        value           = 10.0,
        env             = "(module Ref: JFEM.FEM.PHI2_ALPHA[])",
        site            = "JFEM/src/FEMKernels.jl:10",
        description     = "MITC4 phi2 = min(1, α·h²/L²) shear-locking attenuation factor.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    # ─────────────────────────────────────────────────────────────────
    # AUTOSPC (singular-DOF detection)
    # ─────────────────────────────────────────────────────────────────
    autospc_trans_rel = (
        value           = 1e-8,
        env             = "JFEM_AUTOSPC_TRANS_REL",
        site            = "JFEM/src/solver/boundary_conditions.jl:226",
        description     = "Relative threshold for translational DOFs vs max diagonal stiffness.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    autospc_rot_rel = (
        value           = 1e-8,  # inherits from trans default
        env             = "JFEM_AUTOSPC_ROT_REL",
        site            = "JFEM/src/solver/boundary_conditions.jl:230",
        description     = "Relative threshold for rotational DOFs vs max diagonal rotational stiffness.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    # ─────────────────────────────────────────────────────────────────
    # Drilling stabilization
    # ─────────────────────────────────────────────────────────────────
    k6rot_default = (
        value           = 0.0,   # linear sequences; 100.0 in SOL 106/129
        env             = "JFEM_PARAM_K6ROT",
        site            = "JFEM/src/solver/assembly.jl:reference_k6rot_default + assembly.jl:2450",
        description     = "Hughes-Brezzi drilling DOF stiffness coefficient, when the deck declares no PARAM,K6ROT.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    # ─────────────────────────────────────────────────────────────────
    # SOL105 buckling-spectrum filters. The spectral-gap cluster skip is
    # opt-in because broad low bands can be physical on large PCOMP
    # assemblies.
    # ─────────────────────────────────────────────────────────────────
    buckling_cluster_filter_enabled = (
        value           = false,
        env             = "JFEM_BUCKLING_CLUSTER_FILTER",
        site            = "JFEM/src/solver/sol105_options.jl:167 and JFEM/src/solver/solve_case.jl:3112",
        description     = "Spectral-gap low-band skip is opt-in; production keeps the recovered spectrum.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    buckling_cluster_filter_ratio = (
        value           = 1.25,
        env             = "JFEM_BUCKLING_CLUSTER_FILTER_RATIO",
        site            = "JFEM/src/solver/solve_case.jl:3041",
        description     = "Opt-in spectral-gap ratio for the cluster filter to identify a post-gap band.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
    # ─────────────────────────────────────────────────────────────────
    # Bmb·κ K_g recovery (always-on physics fix, not a calibration)
    # ─────────────────────────────────────────────────────────────────
    bmb_kappa_kg_fix_enabled = (
        value           = true,
        env             = "(unconditional; gated by maximum(abs, Bmb_local) > 1e-30)",
        site            = "JFEM/src/solver/assembly.jl (Bmb·κ in σ recovery, commit 856fb7a)",
        description     = "Add B·κ to N in K_g σ recovery for asymmetric laminates.",
        provenance      = "Solver implementation setting; see the description and assembly site.",
    ),
)

"""
    print_calibrated_constants(io::IO=stdout)

Pretty-print the SOL105_CALIBRATED_CONSTANTS table for inspection.
"""
function print_calibrated_constants(io::IO=stdout)
    println(io, "SOL105 calibrated constants (one canonical source — see ",
                "sol105_calibrated_constants.jl for provenance)")
    for (name, entry) in pairs(SOL105_CALIBRATED_CONSTANTS)
        println(io, "─"^78)
        println(io, "  $name")
        println(io, "    value : $(entry.value)")
        println(io, "    env   : $(entry.env)")
        println(io, "    site  : $(entry.site)")
        println(io, "    desc  : $(entry.description)")
        println(io, "    prov  : $(entry.provenance)")
    end
end
