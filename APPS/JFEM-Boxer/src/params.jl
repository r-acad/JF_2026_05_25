# ===========================================================================
#  params.jl - parameter schema, input file reading, validation
#
#  The schema below is the single source of truth for the input parameters.
#  The TOML input file, the validation rules and the browser form are all
#  driven from it, so a parameter added here appears in the web app with no
#  further work.
# ===========================================================================

"""
    ParamSpec

Description of one input parameter. `key` is the dotted TOML path, for example
`"planform.area"`. `kind` is one of `:float`, `:int`, `:bool`, `:string` or
`:choice`, `:loadcases`, `:planformpoints`, or a specialized table such as
`:supportsets`.
"""
struct ParamSpec
    key::String
    label::String
    kind::Symbol
    default::Any
    group::String
    unit::String
    help::String
    choices::Vector{String}
end

function ParamSpec(key, label, kind, default, group; unit = "", help = "",
                   choices = String[])
    startswith(label,"Minimum ")&&(help="Editable family minimum and inherited starting dimension. Active local overrides may equal or exceed it; values below it are rejected. Deliberately edit this minimum to change the lower bound for the whole family. "*help)
    return ParamSpec(key, label, kind, default, group, unit, help, choices)
end

const LOAD_MULTIPLIER_NOTE = "Dimensionless physical case multiplier applied once to prescribed lift, VLM forces and moments, prescribed torque, engine thrust and enabled inertia forces. Default 1 retains the defined LIMIT load case. This is separate from the strength safety factor and buckling policy in Solve / Analysis / Compute RFs; do not include either assessment factor here. It is not an additional n-g conversion."

const ASSESSMENT_FACTOR_KEYS = ("assessment.strength_safety_factor", "assessment.buckling_policy_factor")
const LOAD_POLICY_MIGRATION_NOTE = "Older Study load-case multipliers have been retained. If a multiplier already includes an ultimate safety factor, remove that safety factor from the case loads before using the new separate strength safety factor. Reserve factors now treat the authored case loads as LIMIT loads; no saved physical loads have been divided or rescaled automatically."
is_assessment_parameter(key) = startswith(String(key), "assessment.")
physical_parameter_fingerprint(p::AbstractDict) = hash(Dict(k=>v for (k,v) in p if !is_assessment_parameter(k)))

"""Sizing policy describes postprocessing demand levels; it never scales FE loads."""
function assessment_policy_payload(p::AbstractDict)
    safety=get(p, first(ASSESSMENT_FACTOR_KEYS), 1.5)
    buckling=get(p, last(ASSESSMENT_FACTOR_KEYS), 1.0)
    all(value->value isa Real&&!(value isa Bool)&&isfinite(value)&&value>0, (safety,buckling)) ||
        throw(ArgumentError("Strength safety factor and buckling policy factor must be finite and positive"))
    safety,buckling=Float64(safety),Float64(buckling)
    isfinite(safety)&&isfinite(buckling)||throw(ArgumentError("Sizing factors must be finite Float64 values"))
    Dict{String,Any}("load_basis"=>"limit", "strength_safety_factor"=>safety,
        "buckling_policy_factor"=>buckling, "strength_load_level"=>"ultimate",
        "strength_rf_definition"=>"allowable / (strength safety factor * LIMIT demand)",
        "buckling_rf_definition"=>"critical buckling load / (buckling policy factor * LIMIT load)",
        "migration_note"=>String(get(p,"assessment.migration_note","")))
end

"""Apply explicitly restored policy inputs without normalizing imported FE data."""
function apply_assessment_policy!(p::AbstractDict, raw::AbstractDict; reset=false)
    if reset
        for key in ASSESSMENT_FACTOR_KEYS
            p[key]=SCHEMA_BY_KEY[key].default
        end
        pop!(p,"assessment.migration_note",nothing)
    end
    for key in ASSESSMENT_FACTOR_KEYS
        haskey(raw,key)&&(p[key]=coerce_value(SCHEMA_BY_KEY[key],raw[key]))
    end
    if haskey(raw,"assessment.migration_note")
        note=raw["assessment.migration_note"]
        note isa AbstractString||throw(ArgumentError("assessment.migration_note must be text"))
        p["assessment.migration_note"]=String(note)
    end
    assessment_policy_payload(p) # Validate independently of generated-wing inputs.
    p
end

# Aircraft lift matching is independent of the physical case multiplier and sizing policy.
const AIRCRAFT_LIFT_GRAVITY = 9.80665
const AIRCRAFT_LIFT_NOTE = "For symmetric flight with the main wing carrying the aircraft lift, full-aircraft aerodynamic lift = n*m*g and half-wing lift = n*m*g/2 (g = 9.80665 m/s2). Use the complete aircraft mass, including its wing, engines and fuel. BASIC Z inertia at -n g acts on the modeled dry structure, engines and actual fuel mass. Their signed forces and the aerodynamic BASIC Fz give the net half-wing vertical force. For root-only support the reaction has the opposite sign. The physical case scale multiplies all applied loads once. Entered X/Y accelerations and fuel fill are retained."
aircraft_lift_matching(p::AbstractDict) = get(p, "loads.match_aircraft_lift", false)
aircraft_half_lift(p::AbstractDict) = 0.5 * Float64(p["loads.aircraft_mass"]) * AIRCRAFT_LIFT_GRAVITY * Float64(p["loads.maneuver_factor"])
effective_prescribed_lift(p::AbstractDict) = aircraft_lift_matching(p) ? aircraft_half_lift(p) : Float64(p["loads.lift_total"])
structure_inertia_enabled(p::AbstractDict)=aircraft_lift_matching(p)||get(p,"loads.structure_inertia",false)
inertia_acceleration_g(p::AbstractDict)=ntuple(k->k==3&&aircraft_lift_matching(p) ? -Float64(p["loads.maneuver_factor"]) : Float64(get(p,"loads.fuel_accel_"*("x","y","z")[k],k==3 ? -1. : 0.)),3)

const SCHEMA = ParamSpec[
    ParamSpec("mass.structural_representation", "Structural mass representation", :choice, "distributed", "Mass";
        choices=["distributed","bay_concentrated"], help="Distributed keeps material and non-structural mass on the structural elements. Bay concentrated replaces their exported mass with one CONM2, including CG offset and inertia, at each physical rib bay's RBE3 reference. Study densities and stiffness remain unchanged; intended for global normal modes. Fuel retains its separate CONM2."),
    # Distributed additions to mass only; all physical bays of each component.
    [ParamSpec("nonstructural."*component,label,:float,0.,"Non-structural mass";
        unit=unit,help=unit=="kg/m2" ?
        "Added kilograms per square metre of actual FE shell midsurface, over every bay of this component. Independent of material density and thickness; adds mass and inertia loads without stiffness. Zero adds nothing." :
        "Added kilograms per metre of FE bar length, over every bay of this component. Independent of material density and section area; adds mass and inertia loads without stiffness. Zero adds nothing.")
        for (component,label,unit) in NONSTRUCTURAL_COMPONENTS]...,
    # --- airfoils ----------------------------------------------------------
    ParamSpec("airfoil.root_source", "Root profile source", :choice, "naca", "Airfoils"; choices=["naca","uiuc","file"], help="Generate a NACA profile, choose UIUC database coordinates, or embed a local XFoil coordinate file. Embedded coordinates remain available when the study is reopened offline"),
    ParamSpec("airfoil.root", "Root airfoil", :string, "NACA2412", "Airfoils";
              help = "NACA 4- or 5-digit code, e.g. NACA2412 or NACA23012"),
    ParamSpec("airfoil.root_profile", "Embedded root profile", :string, "", "Airfoils"; help="Database or local-file coordinates and provenance, stored with the model for offline use"),
    ParamSpec("airfoil.tip_source", "Tip profile source", :choice, "naca", "Airfoils"; choices=["naca","uiuc","file"], help="Generate a NACA profile, choose UIUC database coordinates, or embed a local XFoil coordinate file. Embedded coordinates remain available when the study is reopened offline"),
    ParamSpec("airfoil.tip", "Tip airfoil", :string, "NACA2410", "Airfoils";
              help = "NACA 4- or 5-digit code at the tip section"),
    ParamSpec("airfoil.tip_profile", "Embedded tip profile", :string, "", "Airfoils"; help="Database or local-file coordinates and provenance, stored with the model for offline use"),
    ParamSpec("airfoil.stations", "Intermediate airfoils", :airfoilstations, Any[], "Airfoils";
              help="Sections at ETA strictly between root (0) and tip (1), with NACA codes, embedded UIUC profiles or local XFoil coordinate files"),
    ParamSpec("airfoil.interpolation", "Spanwise interpolation", :choice, "cosine", "Airfoils";
              choices=["cosine","linear"], help="For adjacent eta_i, eta_j: t=(eta-eta_i)/(eta_j-eta_i). At fixed x/c, blend each surface ordinate z/c=(1-w)z_i/c+w*z_j/c. Linear uses w=t (constant interval slope); Cosine uses w=(1-cos(pi*t))/2 (zero blend slope at stations). Both reproduce station sections. Chord and planform remain independent; Loft thickness and twist schedules have their own interpolation controls."),
    ParamSpec("airfoil.n_points", "Section points", :int, 121, "Airfoils";
              help = "Number of cosine-spaced coordinates generated on each NACA airfoil surface, including nose and trailing edge; at least 21. More points resolve the section shape used by both structural and aerodynamic geometry. UIUC profiles retain their source coordinates. Structural mesh counts and Aero chord points are separate settings"),
    ParamSpec("airfoil.closed_trailing_edge", "Closed trailing edge", :bool, true,
              "Airfoils"; help = "Use the NACA closed-TE coefficient; database profiles retain their original trailing-edge gap"),

    # Independent scalar schedules applied to the common structural/aero loft.
    ParamSpec("loft.thickness_stations", "Thickness stations", :loftstations, Any[], "Loft";
              help="Optional ETA and target maximum t/c pairs. At each span station, scale upper/lower separation about their existing midpoint so the largest vertical thickness equals target t/c; camber is preserved. Empty retains the source profiles' thickness. Values outside the first/last station remain constant; one station sets a constant t/c"),
    ParamSpec("loft.thickness_interpolation", "Thickness interpolation", :choice, "linear", "Loft";
              choices=["linear","cosine"], help="Interpolate target t/c independently of airfoil shape and twist: for s=(eta-eta_i)/(eta_j-eta_i), linear weight is s and cosine weight is (1-cos(pi*s))/2. Cosine has zero slope at each anchor; both reproduce the specified thicknesses"),
    ParamSpec("loft.twist_stations", "Twist stations", :loftstations, Any[], "Loft";
              help="Optional ETA and section twist in degrees, about the Twist axis. Positive is nose up. Empty retains the legacy linear twist from zero at root to Tip twist. A nonempty schedule replaces Tip twist; outside its first/last station the angle is constant"),
    ParamSpec("loft.twist_interpolation", "Twist interpolation", :choice, "linear", "Loft";
              choices=["linear","cosine"], help="Interpolate twist independently of airfoil shape and thickness: s=(eta-eta_i)/(eta_j-eta_i), linear weight s or cosine weight (1-cos(pi*s))/2. Cosine reaches each specified angle with zero spanwise slope. Shared by the structural mesh and aerodynamic camber surface"),
    ParamSpec("loft.vertical_shift_stations", "Vertical shift stations", :loftstations, Any[], "Loft";
              help="Optional ETA and signed vertical shift in percent of projected semi-span: delta z = semi-span times shift percent / 100. Positive moves the complete section in BASIC +Z, normal to the reference XY planform, after thickness and twist. Chord, x/y coordinates and section thickness stay unchanged. Empty means zero shift; one station gives a constant translation; values beyond the first/last station remain constant"),
    ParamSpec("loft.vertical_shift_interpolation", "Vertical shift interpolation", :choice, "linear", "Loft";
              choices=["linear","cosine"], help="Interpolate vertical shift independently of thickness and twist. With t=(eta-eta_i)/(eta_j-eta_i), linear uses weight t; cosine uses (1-cos(pi*t))/2 and has zero shift slope at each station. The same translation applies to structural and aerodynamic geometry, fuel and mass locations"),

    ParamSpec("movable_surfaces.items", "Movable surfaces", :movablesurfaces, Any[], "Movable surfaces";
        help="Named leading- or trailing-edge regions defined by cutout/hinge span eta, independent control front-spar and true hinge x/c, and deflection. Optional inboard/outboard material end clearances in metres trim the moving surface in preview, FE shells and independent aerodynamics without moving the authored cutout or hinge anchors. Saved with the Study and TOML. Optional FE shells and hinge attachments are defined in Structure / Movable surfaces. The FE load-case VLM uses the original common loft; the Aerodynamics tab analyzes control deflections independently."),

    ParamSpec("movable_structure.surfaces", "Surface structures", :movablestructure, Any[], "Movable structures";
        help="Optional load-carrying shells for each defined movable surface: upper/lower skins, control front spar, optional secondary spar and ribs. Structural end eta can stop the box inboard of its aerodynamic tip. Independent properties per movable rib bay. Monolithic materials are selected from the material library. Distributed structural mass is required."),
    ParamSpec("movable_structure.attachments", "Attachments to main box", :movableattachments, Any[], "Movable structures";
        help="Locate each bearing by movable-surface eta and a main-box rib/front or rear spar. Triangular shell lugs extend both rib/spar edges to the true hinge. Main-box lateral stay defaults on and connects its hinge tip to the next outboard main-box rib upper rear cap. Movable lateral stay defaults off and connects its hinge tip to the next outboard movable rib upper front cap. These independent options use RBE2 dependent translations 123 only and keep the relative hinge rotation free. They apply to shell lugs and need an outboard rib; legacy idealized RBE3/RBE2 fittings remain available. Physical hinges join relative local DOFs 12356, leaving rotation 4 free about hinge x. Selected actuator ribs add a finite-length CBUSH K1 in N/m between the main rear upper spar cap and the control front upper spar cap. Rigid joins all six relative DOFs. Lateral stays are rigid arms, not axial-only rods or actuators. Legacy idealized hinges retain finite translation/tilt stiffness. A zero actuator stiffness omits the actuator."),

    ParamSpec("engines.items", "Engine / pylon", :engines, Any[], "Engines";
        help="Enter the engine CG in BASIC XYZ metres, bare mass, length, elastic moduli E/G and section A/I1/I2/J. Two massless CBAR halves run along BASIC X. A CONM2 at the CG carries the engine mass with Iy=Iz=mL^2/12 and Ix=0. An optional VLM tube uses the diameter across opposite vertices of an open octagon in metres. Its resultant acts at the CG. Set thrust in Loads / Cases. Rib 0 selects the nearest interior physical rib in BASIC Y. RBE3s connect the CG to neighboring upper front-spar caps and the aft beam end to neighboring lower caps plus one, three or five consecutive lower nodes on the selected aft rib. These nodes share one unit of weight and include the node nearest the requested x/c. Rigid mounts use direct interpolation. Elastic mounts add a six-direction BASIC CBUSH per station, with per-mount stiffness and strength limits. Extra mount mass is split equally between the two wing-side reference points. All masses participate in modal analysis. Include structural inertia enables static acceleration loads. Replace the illustrative section, stiffness and strength values with verified data."),

    # --- planform ----------------------------------------------------------
    ParamSpec("planform.area", "Base lifting surface area", :float, 16.0, "Planform";
              unit = "m2", help = "Projected area of the full base trapezoid. Perturbation points change the actual area reported with the mesh"),
    ParamSpec("planform.aspect_ratio", "Base aspect ratio", :float, 8.0, "Planform";
              help = "b^2 / S of the full base trapezoid; together with base area fixes the span"),
    ParamSpec("planform.taper_ratio", "Base taper ratio", :float, 0.45, "Planform";
              help = "c_tip / c_root of the base trapezoid, before edge perturbations"),
    ParamSpec("planform.twist_tip", "Tip twist", :float, -3.0, "Loft";
              unit = "deg", help = "Legacy tip section pitch: used when Twist stations is empty, varying linearly from zero at the root. Positive is nose up; negative is washout. A nonempty Twist stations table replaces this value for both structural and aerodynamic geometry"),
    ParamSpec("planform.sweep", "Sweep", :float, 15.0, "Planform";
              unit = "deg", help = "Sweep of the BASE trapezoid datum at the reference x/c. Edge perturbations follow this base when sweep changes"),
    ParamSpec("planform.sweep_ref_xc", "Sweep reference", :float, 0.25, "Planform";
              unit = "x/c", help = "Base chord fraction of the swept datum. Structural skins and aerodynamic surfaces share the refined airfoil loft; spar path inputs remain measured in base-trapezoid coordinates"),
    ParamSpec("planform.dihedral", "Dihedral", :float, 5.0, "Planform";
              unit = "deg", help = "Inclination of the spanwise reference line in the global y-z plane. Positive raises the tip: reference z increases by spanwise distance times tan(dihedral). Negative gives anhedral; zero keeps the reference line level"),
    ParamSpec("planform.twist_axis_xc", "Twist axis", :float, 0.25, "Loft";
              unit = "x/c", help = "Fraction of the refined chord about which both the aerodynamic surface and structural section are pitched"),
    ParamSpec("planform.root_ref_x", "Root reference x", :float, 0.0, "Planform";
              unit = "m", help = "Global x of the BASE trapezoid reference point at the root. Refined edge points can move the common aerodynamic/structural loft relative to this reference datum"),
    ParamSpec("planform.root_ref_y", "Root reference y", :float, 0.0, "Planform";
              unit = "m", help = "Global y translation of the entire lifting surface, constraints and aerodynamic geometry; symmetry remains about the translated root plane"),
    ParamSpec("planform.root_ref_z", "Root reference z", :float, 0.0, "Planform";
              unit = "m", help = "Global z translation of the entire lifting surface, constraints and aerodynamic geometry"),
    ParamSpec("planform.leading_edge_points", "Leading-edge perturbation points", :planformpoints, Any[], "Planform";
              help = "Leading-edge eta/dxc perturbations: dxc=0 follows the nominal leading edge; +0.2 moves aft by 20% of the base chord, -0.2 forward. Offsets follow changes to the base trapezoid. Missing endpoints have zero offset. Legacy xc coordinates are migrated on load"),
    ParamSpec("planform.trailing_edge_points", "Trailing-edge perturbation points", :planformpoints, Any[], "Planform";
              help = "Trailing-edge eta/dxc perturbations: dxc=0 follows the nominal trailing edge, positive moves aft and negative forward by that fraction of the base chord. Missing endpoints have zero offset. The refined chord must contain both spars throughout the modeled box"),

    # --- torsion box -------------------------------------------------------
    ParamSpec("box.front_spar_xc", "Front spar", :float, 0.20, "Torsion box";
              unit = "x/c", help = "Nominal front spar location in the BASE trapezoid chord. Every front spar perturbation is an offset from this value and follows changes to it"),
    ParamSpec("box.rear_spar_xc", "Rear spar", :float, 0.55, "Torsion box";
              unit = "x/c", help = "Nominal rear spar location in the BASE trapezoid chord. Every rear spar perturbation is an offset from this value and follows changes to it"),
    ParamSpec("box.front_spar_points", "Front spar perturbation points", :planformpoints, Any[], "Torsion box";
              help = "Front-spar eta/dxc offsets from the nominal Front spar location: zero nominal, positive aft, negative forward in base-chord fractions. Straight segments join the physical points. Missing endpoints use zero offset. Both spars must remain inside the refined lifting surface through End ETA"),
    ParamSpec("box.rear_spar_points", "Rear spar perturbation points", :planformpoints, Any[], "Torsion box";
              help = "Rear-spar eta/dxc offsets from the nominal Rear spar location: zero nominal, positive aft, negative forward in base-chord fractions. Each point has a stringer angle in degrees for its incoming segment, measured from the selected rear spar, front spar or global Y reference. The final segment repeats the last angle. An eta=0 angle is unused unless it is the only point. Incoming spar-segment angle is a separate optional constraint: it moves the preceding point's offset to achieve the specified angle to +Y."),
    ParamSpec("box.end_eta", "End ETA", :float, 0.9, "Torsion box";
              help = "Final closed rib position as a fraction of the full lifting surface semispan (0 < ETA <= 1). Aerodynamics retain the full lifting surface; outboard loads transfer to this rib with their moment arms"),
    ParamSpec("box.rib_pitch", "Root outgoing rib pitch", :float, 0.6, "Ribs";
              unit = "m",
              help = "Target pitch from the root master to the next master. With intermediate masters, pitch is measured along the 3D rear-spar reference path and rounded to whole bays per interval. Without intermediate masters the existing reference-line spacing is preserved"),
    ParamSpec("stringers.model", "Stringer elements", :choice, "beam", "Stringer layout";
              choices=["beam","shell"], help="Beam uses CBAR with PBARL T on each stringer path, or PBARL BAR [web thickness, full height] when flange width is zero; no flange is invented during shell/beam switching. Shell uses PSHELL webs and a bonded skin-plus-flange section sharing skin nodes. Its thickness is the additional flange thickness plus the thinnest skin on either side under its footprint; original footprint skin faces are replaced once. Mixed materials or composites use PCOMP. Set flange width to zero for blade-only stringers. Blade interiors are not welded to intersecting rib webs. Run-out links retain their small beam section."),
    ParamSpec("stringers.euler_fixity_coefficient", "Euler fixity coefficient", :float, 1.0, "Beam sections";
              help="Multiplier c in the analytical stringer-column estimate Pcr = c × pi² × EI / L², with L the full rib-to-rib stringer length. c=1 means pinned-pinned, 4 fixed-fixed, about 2.046 fixed-pinned, and 0.25 fixed-free. This assessment includes half the adjacent skin strip on each side and uses the weakest principal bending stiffness; it does not change FE constraints, stiffness or loads. Set c to reflect actual end restraint, not to adjust a calculated margin."),
    ParamSpec("stringers.skin_fixity_coefficient", "Skin buckling fixity coefficient", :float, 1.0, "Shell properties";
              help="Multiplier on the effective skin-plate bending stiffness in the analytical combined compression/shear buckling estimate. 1 uses simply supported rectangular-plate Ritz modes. A larger value is an engineering allowance for rotational edge restraint; it does not impose exact clamped edges or change FE constraints. The dimensions are the averages of opposite actual 3D rib/stringer/spar boundary-path lengths. Set a finite positive value based on justified restraint data; this is separate from the Euler stringer-column end coefficient."),
    ParamSpec("properties.spar_web_buckling_fixity", "Spar web buckling fixity coefficient", :float, 1.0, "Spar properties";
              help="Positive multiplier on web-plate bending stiffness. 1 uses simply supported rectangular-plate Ritz modes between actual adjacent ribs and upper/lower skin or cap paths. Local signed membrane resultants retain compression and shear variation across the web. The equivalent rectangle uses averages of opposite 3D boundary lengths. Values above 1 approximate justified rotational restraint; they do not impose exact clamped edges or change the FE model."),
    ParamSpec("properties.rib_web_buckling_fixity", "Rib web buckling fixity coefficient", :float, 1.0, "Rib properties";
              help="Positive multiplier on rib-web plate bending stiffness. 1 uses simply supported Ritz modes. Each actual compartment is bounded by skins and neighboring vertical rib stiffeners or spar webs; mesh refinement alone adds no supports. Without vertical stiffeners the whole rib web is assessed. Local compression and shear are retained. This equivalent rectangular-plate assessment does not alter FE constraints."),
    ParamSpec("properties.spar_cap_euler_fixity", "Spar cap Euler fixity coefficient", :float, 1.0, "Spar properties";
              help="Coefficient c in Pcr=c*pi^2*(EI)min/L^2 for each bare spar-cap member over its actual rib-to-rib path. 1 is pinned-pinned, 4 fixed-fixed, about 2.046 fixed-pinned and 0.25 fixed-free. Uses the actual section and material with signed beam axial force; no adjacent skin or web stiffness is credited. A varying or curved member uses an approximate local-stiffness envelope with the full path length. This is an assessment setting only."),
    ParamSpec("properties.rib_stiffener_euler_fixity", "Rib stiffener Euler fixity coefficient", :float, 1.0, "Rib properties";
              help="Coefficient c in Pcr=c*pi^2*(EI)min/L^2 for each actual vertical rib stiffener between lower and upper skin supports. 1 is pinned-pinned; use justified end restraint. The weakest centroidal bending stiffness of the actual T section is used, without rib-web stiffness credit. This elastic column estimate is separate from the local T free-web instability check and does not alter FE constraints."),
    ParamSpec("stringers.orientation", "Blade direction", :choice, "surface_normal", "Stringer layout";
              choices=["surface_normal","coordinate_axis"], help="Surface normal follows the local skin normal, directed into the box. Coordinate axis keeps the blade parallel to X, Y or Z of the selected rectangular coordinate system, choosing the inward sign on each skin. An axis tangent to the skin cannot define a blade and is rejected."),
    ParamSpec("stringers.shell_offsets", "Offset attached flanges inward", :bool, false, "Stringer layout";
              help="For shell stringers, replace each flange footprint by one skin-plus-flange section. Use the thinnest adjacent skin and add the flange thickness towards the inside of the box, preserving the skin outer face. The equivalent PCOMP reference-plane offset retains membrane/bending coupling and mass eccentricity. When off, the combined section is centered on the skin nodes. This does not move blade nodes."),
    ParamSpec("stringers.axis_cid", "Blade coordinate-system ID", :int, 0, "Stringer layout";
              help="0 is the global BASIC rectangular system. A positive ID selects an existing generated skin, spar or rib material coordinate system (shown in Display > Axes & Labels). Its X/Y/Z direction is evaluated on the current mesh before adding stringer shells. IDs can change when the mesh changes; check the selected frame after remeshing."),
    ParamSpec("stringers.axis", "Blade coordinate axis", :choice, "z", "Stringer layout";
              choices=["x","y","z"], help="Axis of the selected coordinate system to which the blade height direction is parallel. Its sign is chosen toward the inside of the box; Z of BASIC is useful for vertical blades. The direction must not be tangent to the skin."),
    ParamSpec("box.stringer_pitch", "Root stringer pitch", :float, 0.150, "Stringer layout";
              unit = "m",
              help = "Exact chordwise x-spacing between adjacent physical stringers at the root, in metres; 0.150 means 150 mm. Reducing it usually adds stringers. Paths follow the selected stringer direction reference and can run out into a spar. Elements between stringers refines shells without changing this physical pitch"),
    ParamSpec("box.stringer_pitch_end", "Closing rib pitch (0 = root pitch)", :float, 0.0, "Stringer layout";
              unit="m", help="Leave at zero for constant pitch. A positive value varies the spacing linearly from the root to the closing rib. The centre of the stringer pattern follows the specified directions."),
    ParamSpec("box.internal_spars", "Stringers to turn into spars", :string, "", "Stringer layout";
              help="Enter root stringer numbers from the front spar, starting at 1 (for example 2,4-6). Each selected line must reach the closing rib. Its two stringers become spar caps connected by a full web using the default spar properties."),
    ParamSpec("box.stringer_angle_reference", "Stringer angle reference", :choice, "rear_spar", "Stringer layout";
              choices=["rear_spar","front_spar","global_y"], help="Measure stringer angles from the local rear spar, local front spar, or BASIC +Y (Angle from Y axis). Positive rotates aft toward +X. Angle from Y axis uses one angle per box segment between root, intermediate master ribs and final closure. Spar-relative angles retain their rear-spar point intervals."),
    ParamSpec("box.stringer_angle", "Default stringer angle", :float, 0.0,
              "Stringer layout"; unit = "deg",
              help = "Used when there are no rear-spar perturbation points: angle in degrees from the selected Stringer angle reference, positive aft. With rear-spar points, their individual angle values define continuous piecewise paths and replace this fallback."),

    ParamSpec("box.stringer_segment_angles", "Angles between master ribs", :stringerangles, Float64[], "Stringer layout";
              help="Angles in degrees from BASIC +Y, ordered root to tip, one per segment between master ribs. Used with Angle from Y axis. Missing entries use Default stringer angle; zero is parallel to Y and positive sweeps aft. Paths remain continuous across segment boundaries."),

    ParamSpec("ribs.plane", "Default rib normal reference", :choice, "vertical", "Ribs";
              choices=["vertical","normal_to_chords_plane","normal_to_midplane"],
              help="Vertical retains BASIC-Z rib planes. Normal to chords plane places the rib normal in a reference XY plane rotated about BASIC +X by Chords plane inclination; enter the wing dihedral to follow straight covers. Normal to local midplane uses the mean upper/lower cover tangent at the rear-spar anchor, including camber, dihedral, loft vertical shift and twist. Applies to all interior ribs unless a master overrides it. Root/final closures remain vertical so they close the defined span."),
    ParamSpec("ribs.chords_plane_angle", "Chords plane inclination", :float, 0.0, "Ribs";
              unit="deg", help="Rotate the horizontal reference plane about BASIC +X. Positive angles raise its outboard +Y direction. Zero is horizontal; enter the wing dihedral for a straight dihedral wing. Used by Normal to chords plane. Local midplane computes its own reference from the loft. Angles must be strictly between -89 and 89 degrees."),
    ParamSpec("ribs.masters", "Intermediate master ribs", :masterribs, Any[], "Ribs";
              help = "Intermediate masters: ETA at the rear spar, orientation (flight_direction, rear_spar_angle or front_spar_angle), angle in degrees from the outboard tangent of the reference spar toward the nose (90 is perpendicular), and outgoing pitch in metres. The rear-spar reference is the segment immediately inboard of the master; the front-spar reference is the front-spar segment that the rib meets. Plane inherits Default rib normal reference unless overridden as Vertical, Normal to chords plane or Normal to local midplane. Secondary plane normals interpolate between masters. Root/final closures stay vertical. Snap rib stores a persistent spar-point link; Unlink or deleting the point releases it. Pitch follows the 3D rear-spar reference path"),

    # --- optional leading-edge structure ----------------------------------
    ParamSpec("leading_edge.enabled", "Create leading-edge structure", :bool, false, "Leading edge";
              help = "Structural skins from the nose to the front spar, between the selected physical ribs. Shares front-spar nodes and includes a closing rib at both ends"),
    ParamSpec("leading_edge.rib_orientation", "Leading-edge rib orientation", :choice, "flight_direction", "Leading edge";
              choices = ["flight_direction", "front_spar_angle", "rear_spar_angle"],
              help = "Line of flight keeps the existing constant-span ribs. Front-spar angle uses the local front-spar segment at each rib attachment. Rear-spar angle uses the local rear-spar segment at the rear datum of the same rib. At a spar kink, select the inboard or outboard segment"),
    ParamSpec("leading_edge.rib_angle", "Rib angle to the reference spar", :float, 90.0, "Leading edge"; unit = "deg",
              help = "Plan-view angle from the local segment of the reference spar, front or rear as selected in the orientation, measured from its outboard tangent toward the nose; 90 degrees is perpendicular. The kink-side selection resolves an attachment exactly at a spar breakpoint. Rib planes hinge on the existing front-spar nodes. Angled closure ribs must reach the nose inside the lifting surface; choose interior first/last ribs or adjust the angle if a closure would leave the lifting surface"),
    ParamSpec("leading_edge.rib_kink_side", "Spar segment at a kink", :choice, "inboard", "Leading edge";
              choices=["inboard","outboard"], help="When a leading-edge rib attaches exactly at a front-spar kink, use the inboard or outboard segment as its angle reference. Away from a kink the local segment is unambiguous. Individual rib overrides can select a different side."),
    ParamSpec("leading_edge.rib_orientations", "Individual leading-edge rib orientations", :riborientations, Any[], "Leading edge";
              help = "Optional overrides by physical rib number: flight_direction, front_spar_angle or rear_spar_angle and angle in degrees. Unlisted ribs inherit the global leading-edge setting. The local segment of the chosen spar is the angle reference; optional kink_side selects inboard or outboard at a kink, otherwise the global side is inherited"),
    ParamSpec("leading_edge.start_rib", "First leading-edge rib", :int, 1, "Leading edge";
              help = "Physical rib number at the inboard end; rib 1 is the root. Shell mesh subdivisions do not change the numbering"),
    ParamSpec("leading_edge.end_rib", "Last leading-edge rib", :int, 0, "Leading edge";
              help = "Physical rib number at the outboard end; 0 follows the final box rib at End ETA. Must be beyond the first selected rib"),
    ParamSpec("leading_edge.disabled_bays", "Omit leading-edge bays", :string, "", "Leading edge";
              help = "Physical bay numbers or inclusive ranges, e.g. 2,4-6. Bay b lies between ribs b and b+1. Removes leading-edge structure only in those bays; remaining segments have closing ribs. Empty means no gaps. Valid exclusions outside the selected first/last ribs are retained but ignored; bay bounds are checked when leading-edge structure is enabled"),
    # Keep dotted TOML sections contiguous; the group controls its UI placement.
    ParamSpec("leading_edge.chord_elements", "Leading-edge skin elements, nose to spar", :int, 8, "Mesh";
              help = "Whole number from 2 to 100 of shell elements across EACH leading-edge skin, from the nose to the front spar, in every spanwise mesh interval. Also sets the chordwise columns in leading-edge ribs. Default 8 gives 8 upper and 8 lower skin elements per interval, with approximately equal surface arc-length spacing. Elements per rib bay sets spanwise refinement; Vertical elements sets rib height refinement. Front-spar boundary nodes stay shared. Applies when Create leading-edge structure is enabled; independent of Aero chord points and VLM panels"),
    ParamSpec("leading_edge.t_skin", "Minimum leading-edge skin thickness", :float, 0.0015, "Leading-edge properties";
              unit = "m", help = "Monolithic thickness of both leading-edge skins; sandwich construction uses its face/core dimensions"),
    ParamSpec("leading_edge.t_rib", "Minimum leading-edge rib thickness", :float, 0.0015, "Leading-edge properties";
              unit = "m", help = "Monolithic thickness of leading-edge rib extensions; sandwich construction uses its face/core dimensions"),

    # --- fuel tank ---------------------------------------------------------
    ParamSpec("fuel.enabled", "Calculate fuel volume", :bool, false, "Fuel tank";
              help = "Calculate enclosed volume between selected ribs, skins and spars, excluding dry / vent bays. Fill efficiency factor converts this gross geometry into usable capacity. Adds a six-DOF fuel RBE3 per wet bay; Cases defines fuel fill and acceleration"),
    ParamSpec("fuel.start_rib", "First tank rib", :int, 1, "Fuel tank";
              help = "Physical rib number, starting with rib 1 at the root; unaffected by shell mesh subdivisions"),
    ParamSpec("fuel.end_rib", "Last tank rib", :int, 0, "Fuel tank";
              help = "Physical rib number; 0 automatically selects the final closed rib at End ETA. Must be beyond the first tank rib"),
    ParamSpec("fuel.disabled_bays", "Dry / vent bays", :string, "", "Fuel tank";
              help = "Enter comma-separated physical bay numbers or inclusive ranges, for example 2,4-6 excludes bays 2, 4, 5 and 6. Bay b lies between physical ribs Rb and R(b+1), numbered from root rib R1 independently of mesh subdivisions. These dry / vent bays contribute no fuel capacity, fuel mass, fuel inertia or fuel loads; their structure remains. Blank keeps every bay within the selected first/last tank ribs. Valid bay numbers outside that tank extent are retained but ignored. All selected bays may be dry, giving zero tank capacity"),
    ParamSpec("fuel.fill_efficiency", "Fill efficiency factor", :float, 0.9, "Fuel tank"; unit = "0 to 1",
              help = "Usable volume fraction of every non-dry tank bay, from 0 to 1. Usable capacity = gross geometric volume × this factor; 0.9 reserves 10% of the volume. Default 0.9 allows 10% for unusable volume; set 1 for the full geometric capacity. This uniform volumetric allowance scales fuel volume, mass, inertia and acceleration loads without changing the tank boundary, or the fill height and center of gravity for a given Fuel status. It does not locate individual internal obstructions. Cases sets Fuel status separately as a percentage of this usable capacity"),
    ParamSpec("fuel.density", "Fuel density", :float, 800.0, "Weights"; unit = "kg/m3",
              help = "Density used for per-bay CONM2 fuel masses and inertia. Edit for the actual fuel and temperature; 800 kg/m3 is an assumption, not a fuel specification"),
    ParamSpec("fuel.fill_fraction", "Fuel fill fraction", :float, 1.0, "Weights"; unit = "0 to 1",
              help = "Legacy input retained for compatibility. New Studies define Fuel status separately in every load case; a legacy file without that setting inherits this fraction"),

    # --- mesh --------------------------------------------------------------
    ParamSpec("mesh.elements_between_ribs", "Elements per rib bay", :int, 3, "Mesh";
              help = "Number of spanwise shell subdivisions between consecutive physical ribs. The box skins, spar webs and enabled leading-edge skins share these rows; geometry kinks may add rows or local splits. Refining this count adds mesh elements without adding physical ribs or changing their numbering"),
    ParamSpec("mesh.span_refinement", "Local span subdivisions", :string, "", "Mesh";
              help = "Optional per-bay element counts, for example 5-8=4,10=8. Bay 1 lies between physical ribs 1 and 2. Use non-overlapping ranges with counts from the global number of elements per rib bay through 1000. These add structural mesh rows without inserting ribs or increasing the requested VLM resolution."),
    ParamSpec("mesh.elements_stringer_height", "Elements through stringer blade height", :int, 2, "Mesh";
              help="Nominal number of shell elements from the skin attachment to the free blade edge, from 1 to 100. Applies only to shell stringers. Additional divisions may be inserted to share nodes where adjacent bays have different blade heights. Spanwise subdivisions follow Elements per rib bay; flange edges refine the skin automatically."),
    ParamSpec("mesh.elements_between_stringers", "Elements between stringers", :int, 1, "Mesh";
              help = "Whole number from 1 to 100 of chordwise shell subdivisions in each physical stringer bay, including the margins beside both spars. With shell stringers, flange edges add columns and this count subdivides the remaining gap between flange footprints. Refines box skins and main ribs while keeping the physical stringer count, pitch and positions. Leading-edge skins use their separate nose-to-spar count"),
    ParamSpec("mesh.stringer_runout_ratio", "Run-out threshold", :float, 0.75, "Stringer layout";
              unit = "distance / local pitch",
              help = "Trigger a run-out when either skin's projected x-clearance to an outer spar falls below this fraction of the local stringer pitch (greater than 0, at most 1). 0.75 means 75% of the pitch. The normal stringer ends at the preceding physical rib datum of that bay; a fixed 5 mm² square-section connector starts there and joins the spar immediately outboard. Both skins terminate together. Root stringer spacing is unchanged; 1 uses one pitch of clearance, with the same rib-datum termination rule"),
    ParamSpec("mesh.elements_spar_height", "Vertical elements: spars, ribs and leading edge", :int, 3, "Mesh";
              help = "Positive whole number of elements from lower to upper skin, shared by both spar webs, main ribs and leading-edge rib extensions. Leading-edge ribs reuse every front-spar height node, keeping their connection congruent. Rib stiffeners follow these subdivisions. Default: 3"),
    ParamSpec("mesh.aero_chord_points", "Aero chord points", :int, 41, "Mesh";
              help = "Cosine-spaced sample points along EACH upper/lower surface of the full-chord aerodynamic loft, including nose and trailing edge; at least 7, default 41. More points make the displayed wetted surface and its optional aero-shell export finer. The closed section loop has 2 times (points minus 1) vertices. This does not refine structural skins or change VLM loads; use Leading-edge skin elements for the structural nose and VLM Panels per chord for the aerodynamic calculation"),

    # --- RBE3 and supports -------------------------------------------------
    ParamSpec("rbe3.enabled", "Create RBE3 spiders", :bool, true, "RBE3 and supports";
              help = "Create one external-load RBE3 reference at each physical rib, connected to its main-box skin and spar perimeter. These references receive transferred aerodynamic forces and moments. VLM loading requires this option. Fuel and structural-inertia bay references are managed separately"),
    ParamSpec("rbe3.ref_xc", "Reference node", :float, 0.25, "RBE3 and supports";
              unit = "x/c", help = "Chord fraction for each external-load RBE3 reference: 0 is the leading edge and 1 the trailing edge. The point lies on the section chord line and follows the rib plane. Moving it changes load-transfer lever arms; transferred forces and moments retain the same overall resultant"),
    ParamSpec("supports.mode", "Constraint definition", :choice, "root", "RBE3 and supports";
              choices=["root","custom"], help="Root fixes global translations 1,2,3 on the main-box root skin/spar perimeter. Custom uses only the rib constraint sets below; an empty table leaves the structure unconstrained"),
    ParamSpec("supports.items", "Rib constraint sets", :supportsets, Any[], "RBE3 and supports";
              help="Select a physical rib (root is 1), a spar/skin intersection or corner, and global DOFs 1=x,2=y,3=z,4=Rx,5=Ry,6=Rz. Overlapping selections are combined per GRID. Leading-edge extension and RBE3 reference nodes are excluded"),

    # --- loads -------------------------------------------------------------
    ParamSpec("loads.label", "Load case name", :string, "Load case 1", "Loads";
              help = "Name of the first load case in the deck and results selector"),
    ParamSpec("loads.method", "Load method", :choice, "analytic", "Loads";
              choices = ["analytic", "vortex_lattice"],
              help = "Prescribed lift distribution, or aerodynamic forces and moments from VortexLattice.jl"),
    ParamSpec("loads.lift_total", "Lift, semi-span", :float, 6000.0, "Loads";
              unit = "N",
              help = "Unscaled LIMIT lift carried by the modelled half lifting surface before applying the physical case multiplier. Strength safety and buckling policy factors are separate assessment inputs"),
    ParamSpec("loads.match_aircraft_lift", "Match lift to aircraft mass and load factor", :bool, true, "Loads";
              help = "When enabled, prescribed loading uses n*m*g/2 instead of entered semi-span lift; VLM solves angle of attack to match that wind-axis lift at the entered speed and atmosphere. When disabled, all supplied lift and flight inputs are used as entered. " * AIRCRAFT_LIFT_NOTE),
    ParamSpec("loads.aircraft_mass", "Complete aircraft mass", :float, 1000.0, "Loads";
              unit = "kg", help = "Total aircraft mass at this load case's mass status, including structure, payload and fuel. Enter mass, not weight, and not half-wing mass. Used only when Match lift is enabled. " * AIRCRAFT_LIFT_NOTE),
    ParamSpec("loads.maneuver_factor", "Aircraft load factor n", :float, 1.0, "Loads";
              unit = "g", help = "LIMIT lift divided by complete-aircraft weight: 1 is level-flight lift, 3 requests three times weight, and negative values request downward lift. Distinct from the physical case multiplier, strength safety factor and buckling policy. When matching lift, also sets BASIC Z wing/engine/fuel inertia acceleration to -n g and enables structural inertia."),
    ParamSpec("loads.load_factor", "Physical case scale", :float, 1.0, "Loads";
              unit = "dimensionless", help = LOAD_MULTIPLIER_NOTE * " Negative values reverse forces and moments."),
    ParamSpec("loads.distribution", "Spanwise distribution", :choice, "elliptical",
              "Loads"; choices = ["elliptical", "schrenk", "chord", "uniform"],
              help = "Shape of prescribed lift along the full aerodynamic semispan: elliptical falls to zero at the tip, Schrenk averages equal-area elliptical and actual planform distributions (a preliminary unswept/untwisted-wing approximation, not a VLM solution), chord follows local chord length, and uniform gives constant lift per span. Each shape is normalized to Lift, semi-span before applying the load multiplier. Used by prescribed lift, not the VLM solution"),
    ParamSpec("loads.torque_y", "Torque about global y", :float, 0.0, "Loads";
              unit = "N m", help = "Unscaled prescribed couple at RBE3 centers; right-hand +y, distributed by tributary strips and scaled once by the same load multiplier"),
    ParamSpec("loads.follower_forces", "Follower forces", :bool, false, "Loads";
              help = "OpenJFEM FORCE directions follow RBE3 station rotation. SOL101 uses a first-order load linearization at zero rotation; SOL106 rotates forces during every equilibrium trial. MOMENT vectors, including prescribed global-y torque, remain fixed. This does not recompute aerodynamic pressures."),
    ParamSpec("loads.cases", "Additional load cases", :loadcases, Any[], "Loads";
              help = "Independent cases inherit unspecified lift, torque and flight inputs from load case 1"),
    ParamSpec("loads.fuel_percent", "Fuel status", :float, 100.0, "Loads"; unit = "%",
              help = "Percentage of each wet bay's usable capacity: 0 empty to 100 full. The bay fills upward at this percentage of its gross geometry, while the tank's Fill efficiency factor scales volume, mass and inertia uniformly without changing fill height or CG. Enable, bound and set the tank efficiency in Fuel tank"),
    ParamSpec("loads.structure_inertia", "Include structural inertia", :bool, true, "Loads";
              help = "Apply the same signed global acceleration and load multiplier to dry structural shell/bar mass and defined engine masses as to fuel. Includes bar centroid offsets; excludes separate aerodynamic display/export shells. Matched-lift cases enable this automatically and use -n g in BASIC Z. Otherwise existing definitions without this setting retain fuel-only acceleration until enabled"),
    ParamSpec("loads.engine_thrust", "Engine thrust", :enginethrust, Any[], "Loads";
              unit = "N", help = "Signed thrust for each defined engine at its center of gravity. Positive thrust points forward along BASIC -X; negative values reverse it. The load multiplier scales thrust once. Thrust is independent of Include structural inertia and remains fixed in BASIC axes, including SOL106. Disabled engines retain their values but apply no thrust. An additional case without a thrust schedule inherits the complete schedule from case 1. Engines omitted from an explicit schedule have zero thrust; an explicit empty table means all engines are off."),
    ParamSpec("loads.fuel_accel_x", "Inertia acceleration x", :float, 0.0, "Loads"; unit = "g",
              help = "Signed global force per unit mass, multiplied by standard gravity and the load multiplier. Applies to fuel and, when Include structural inertia is enabled, the dry structure and engines. Zero all axes for mass without inertia loads"),
    ParamSpec("loads.fuel_accel_y", "Inertia acceleration y", :float, 0.0, "Loads"; unit = "g",
              help = "Signed global y acceleration shared by fuel and enabled structural/engine inertia; scaled once by the load multiplier"),
    ParamSpec("loads.fuel_accel_z", "Inertia acceleration z", :float, -1.0, "Loads"; unit = "g",
              help = "Signed global z acceleration shared by fuel and enabled structural/engine inertia. Default -1 applies downward weight. In matched-lift cases this manual Z value is retained but overridden by -maneuver_factor; X/Y remain explicit. Scaled once by the load multiplier; fixed global directions, including SOL106"),

    # --- aerodynamics ------------------------------------------------------
    ParamSpec("aero.atmosphere", "Atmosphere", :choice, "isa1976", "Aerodynamics";
              choices = ["isa1976", "manual"], help = "ISA 1976 derives this case's temperature, pressure, density and speed of sound from altitude. Manual preserves independently entered density and speed of sound; older studies retain manual values"),
    ParamSpec("aero.altitude", "Geometric altitude", :float, 0.0, "Aerodynamics";
              unit = "m", help = "Canonical geometric height above sea level in metres, -5000 to 86000. Browser m/ft inputs are geometric; FL is standard pressure altitude in hundreds of feet (FL300 = 30000 pressure feet), converted through geopotential height under ISA conditions"),
    ParamSpec("aero.altitude_unit", "Altitude input unit", :choice, "m", "Aerodynamics";
              choices = ["m", "ft", "FL"], help = "Display choice only: m/ft geometric altitude or FL pressure altitude. Saved aero.altitude always contains geometric metres"),
    ParamSpec("aero.speed_unit", "True airspeed input unit", :choice, "m/s", "Aerodynamics";
              choices = ["m/s", "knots", "Mach"], help = "True airspeed, not indicated or equivalent airspeed. Saved aero.speed is always m/s. Mach uses this case's local speed of sound; altitude edits in Mach mode retain the entered Mach number"),
    ParamSpec("aero.speed", "True airspeed", :float, 70.0, "Aerodynamics";
              unit = "m/s", help = "Freestream speed used by VLM. Together with density it sets dynamic pressure q = 0.5 rho V^2; together with Speed of sound it sets Mach number. Supported through Mach 0.5 with linear Prandtl-Glauert compressibility and attached flow; no shocks, viscous drag or stall"),
    ParamSpec("aero.density", "Air density", :float, 1.225, "Aerodynamics";
              unit = "kg/m3", help = "Freestream mass density for the current aerodynamic case, in kg/m3. VLM dimensional forces, moments and pressure use dynamic pressure q = 0.5 rho V^2. Set this for the modeled flight condition; prescribed lift uses its entered force directly"),
    ParamSpec("aero.alpha", "Angle of attack", :float, 5.0, "Aerodynamics";
              unit = "deg", help = "Root chord incidence relative to the flow; positive gives positive lift. Large local incidence is allowed with an attached-flow validity warning; no stall prediction"),
    ParamSpec("aero.speed_of_sound", "Speed of sound", :float, 340.0, "Aerodynamics";
              unit = "m/s", help = "Mach = speed / speed of sound; maximum 0.5. A Prandtl-Glauert transformation accounts for linear subsonic compressibility. Attached flow is assumed; shocks and stall are not modeled"),
    ParamSpec("aero.span_panels", "Panels per semi-span", :int, 20, "Aerodynamics";
              help = "Requested minimum VLM panel count along the aerodynamic semispan, at least 4, with cosine spacing towards the tip. Geometry refinement can add panels for twist and local surface normals. Increase this to study spanwise aerodynamic load convergence; available memory and runtime govern practical mesh size. Structural shell subdivisions are controlled separately in Structural Mesh"),
    ParamSpec("aero.chord_panels", "Panels per chord", :int, 9, "Aerodynamics";
              help = "Requested minimum VLM panel count across the full camber-surface chord, at least 2, with cosine spacing. Camber and twist may add panels to resolve curved geometry and local normals. Available memory and runtime govern practical mesh size. Controls the aerodynamic solve; Aero chord points only samples the displayed wetted loft, and Leading-edge skin elements controls structural shells"),

    # --- material ----------------------------------------------------------
    ParamSpec("material.name", "Material 1 name", :string, "AL2024", "Materials";
              help = "Descriptive name of material ID 1, shown in material choices and deck comments. The name does not select database properties; set E, Poisson ratio and density explicitly"),
    ParamSpec("material.E", "Young modulus", :float, 7.1e10, "Materials"; unit = "Pa",
              help = "Elastic Young modulus of isotropic material ID 1. Higher E increases elastic stiffness for components assigned this material. Saved parameters and MAT1 use Pa; the browser entry is in GPa (71 GPa = 71000000000 Pa)"),
    ParamSpec("material.nu", "Poisson ratio", :float, 0.33, "Materials";
              help = "Dimensionless Poisson ratio of isotropic material ID 1, relating lateral contraction to axial extension. MAT1 derives shear modulus from E and nu. Supported range: 0 inclusive to 0.5 exclusive"),
    ParamSpec("material.rho", "Density", :float, 2780.0, "Materials"; unit = "kg/m3",
              help = "Mass per unit volume of material ID 1. It contributes to dry structural mass, CG, inertia, normal modes and enabled structural-inertia loads for assigned components. Fuel density is a separate parameter"),
    ParamSpec("materials.library", "Additional materials", :materials, default_material_library(), "Materials";
              help = "Material 1 uses the values above. Additional rows define id >= 2, name, E in Pa, nu and rho in kg/m3. " * MATERIAL_IDEALIZATION_NOTE),
    ParamSpec("materials.allowables", "Material allowables", :materialallowables, default_material_allowables(), "Materials";
              help = "Optional Study assessment limits. AL2024 starts with the user-requested editable von Mises design value of 300 MPa, not certified alloy-temper data. Other materials retain their explicit limits. Isotropic materials use a von Mises stress limit. Laminates made from one orthotropic material use two dimensionless limits compared with the tensile and compressive principal strains at both faces of every ply. Enter the compression limit as a positive magnitude; 0.005 strain means 0.5 percent. Missing principal-strain limits remain unassessed, and older directional limits are not converted automatically. These criteria do not change stiffness, mass or the solver deck."),
    ParamSpec("materials.shells", "Shell materials and construction", :shellmaterials, default_shell_materials(), "Materials";
              help = "Per-component monolithic MAT1 or symmetric face/core/face PCOMP. Face thickness is per face. Rib and spar-bay overrides are total thickness and change the core only, requiring total > twice face thickness"),
    ParamSpec("materials.bars", "Beam materials", :barmaterials, default_bar_materials(), "Materials";
              help = "Select an isotropic material for stringers, spar caps, rib stiffeners and shared P13 runout connectors"),

    # --- properties --------------------------------------------------------
    ParamSpec("properties.t_skin_upper", "Minimum upper skin thickness", :float, 0.0015,
              "Properties"; unit = "m", help = "Default monolithic thickness of the upper main-box skin in metres. It changes shell stiffness and mass; panel overrides can set local values. Sandwich skins use their assigned face/core thicknesses. Leading-edge skins have separate properties"),
    ParamSpec("properties.t_skin_lower", "Minimum lower skin thickness", :float, 0.0015,
              "Properties"; unit = "m", help = "Default monolithic thickness of the lower main-box skin in metres. It changes shell stiffness and mass; panel overrides can set local values. Sandwich skins use their assigned face/core thicknesses. Leading-edge skins have separate properties"),
    ParamSpec("properties.panels", "Individual stiffened-panel properties", :panelproperties, Any[], "Properties";
              help = "Physical panel key and layout token, with sparse skin and stringer properties. Blank values inherit shared defaults. Geometry and mesh-density edits retain overrides while physical rib/stringer/runout membership is unchanged. Changed membership requires reviewing or resetting the affected overrides"),
    ParamSpec("properties.components", "Physical component table overrides", :componentproperties, Any[], "Properties";
              help = "Sparse rib, spar, cap and leading-edge table overrides; blank cells inherit shared defaults"),
    ParamSpec("properties.t_spar_web", "Minimum spar web thickness", :float, 0.0015,
              "Spar properties"; unit = "m", help = "Default for both spars. Individual physical rib bays can override either web thickness below"),
    ParamSpec("properties.t_rib_web", "Minimum rib web thickness", :float, 0.0015,
              "Rib properties"; unit = "m", help = "Default main-box rib thickness; override individual physical ribs below"),
    ParamSpec("properties.rib_stiffeners_enabled", "Create vertical rib stiffeners", :bool, true, "Rib properties";
              help = "Vertical T bars at physical stringer columns of each main-box rib. Skin mesh subdivisions do not add stiffeners"),
    ParamSpec("properties.rib_stiffener_flange_width", "Minimum T flange width", :float, 0.030, "Rib properties"; unit = "m",
              help = "Full width of the rib stiffener's T-section flange (PBARL DIM1), whose outer face lies on the rib-web datum. Must exceed the T web thickness. Individual rib properties can override this default"),
    ParamSpec("properties.rib_stiffener_height", "Minimum T overall height", :float, 0.032, "Rib properties"; unit = "m",
              help = "Total depth of the rib stiffener's T cross-section, including flange thickness (PBARL DIM2), not its skin-to-skin bar length. The web extends outboard from the rib, or inboard at the final rib. Must exceed flange thickness"),
    ParamSpec("properties.rib_stiffener_flange_thickness", "Minimum T flange thickness", :float, 0.002, "Rib properties"; unit = "m",
              help = "Thickness of the rib stiffener's flange plate (PBARL T DIM3). Must be positive and less than its overall cross-section height. Together with the other T dimensions it sets area, bending stiffness and centroid offset"),
    ParamSpec("properties.rib_stiffener_web_thickness", "Minimum T web thickness", :float, 0.002, "Rib properties"; unit = "m",
              help = "Thickness of the rib stiffener's projecting web plate (PBARL T DIM4). Must be positive and less than flange width. This is the stiffener cross-section dimension; main rib shell thickness is set separately"),
    ParamSpec("properties.ribs", "Individual rib properties", :ribproperties, Any[], "Rib properties";
              help = "Overrides by physical rib number: web thickness, vertical stiffeners enabled, and PBARL T dimensions. Unset values inherit the defaults"),
    ParamSpec("properties.spar_bays", "Individual spar bay properties", :sparproperties, Any[], "Spar properties";
              help = "Optional front/rear web thickness overrides. Bay b spans physical ribs b and b+1; unset values inherit the default thickness"),
    ParamSpec("properties.stringer_flange_width", "Minimum stringer flange width", :float, 0.030,
              "Beam sections"; unit = "m",
              help = "Attached flange width, centred on the stringer path. A positive width defines a T flange (PBARL DIM1); zero defines a blade in either mode, exported as PBARL BAR in beam mode. In shell mode, a positive width replaces the footprint skin by one skin-plus-flange shell section. Neighbouring flange footprints must not overlap."),
    ParamSpec("properties.stringer_height", "Minimum stringer overall height", :float, 0.032,
              "Beam sections"; unit = "m",
              help = "Beam: full section height, including the flange for PBARL T or the entire blade for PBARL BAR; the CBAR includes the inward centroid offset. Shell: blade depth is overall height minus flange thickness, or the full height when flange width is zero. Shell flange and skin use a shared midsurface attachment."),
    ParamSpec("properties.stringer_flange_thickness", "Minimum stringer flange thickness", :float, 0.0015,
              "Beam sections"; unit = "m", help = "Additional attached flange thickness (PBARL DIM3). In shell mode the combined footprint property adds the thinnest adjacent skin thickness to this value. A composite flange uses this total with its specified face thicknesses and the remaining core. Must be less than overall height when a flange exists. Ignored for zero-width blades in either mode. Changing it changes blade depth and requires remeshing."),
    ParamSpec("properties.stringer_web_thickness", "Minimum stringer web thickness", :float, 0.0015,
              "Beam sections"; unit = "m", help = "Blade/web thickness (PBARL DIM4 or web PSHELL). With a flange it must be smaller than flange width. A zero-width blade has no flange-width restriction in either mode."),
    ParamSpec("properties.spar_cap_side", "Minimum square spar cap side", :float, 0.020,
              "Spar properties"; unit = "m",
              help = "PBARL BAR with equal DIM1 and DIM2. One face lies against the skin; the square extends into the box"),
    ParamSpec("properties.runout_side", "Minimum stringer runout square side", :float, sqrt(5.0e-6),
              "Beam sections"; unit="m", help="Minimum square side for the shared P13 bars joining stringer runouts to the spar. The default preserves the former 5 mm2 area. RF or Inspect property editing can increase the shared P13 section without changing normal stringers; all actual P13 elements use the same side and material."),

    # --- output ------------------------------------------------------------
    ParamSpec("output.title", "Model title", :string, "Lifting surface torsion box", "Analysis";
              help = "Descriptive model title written to the generated REFERENCE deck header and TITLE entry. It identifies the model in solver output; load-case labels are set separately in Cases"),
    ParamSpec("output.reference_file", "REFERENCE file", :string, "output/wing_box.bdf",
              "Analysis"; help = "Destination filename for the generated REFERENCE/BDF deck when writing it to the server filesystem. Relative paths resolve against the application folder. Solver runs retain their own decks in timestamped results folders"),
    ParamSpec("output.solution", "Solution", :choice, "103", "Analysis";
              choices = ["103", "101", "105", "106"],
              help = "103 normal modes, 101 linear static, 105 linear buckling, 106 experimental geometric nonlinear static with a matching SOL101 comparison for every enabled load case"),
    ParamSpec("output.n_modes", "Modes or buckling roots", :int, 10, "Analysis";
              help = "EIGRL ND: number of normal modes requested in SOL103, or buckling roots requested within the search interval in SOL105. The solver may find fewer roots within that interval"),
    ParamSpec("output.buckling_max_factor", "Buckling search limit", :float,
              50.0, "Analysis"; unit = "x load",
              help = "EIGRL V2: upper bound of the SOL105 buckling search. The generated lower bound V1 is 1e-6. Both bounds are dimensionless multipliers of each case's static preload, not frequencies in Hz. Raise this upper bound to widen the search if the run finds no roots"),
    ParamSpec("output.buckling_deformation_energy", "Export element strain energy and density (ESE)", :bool, false, "Analysis";
              help = "Writes the standard Case Control request ESE(PLOT) = ALL before the subcases. SOL105 exports both element strain energy (one half of uᵀ Kₑ u) and energy divided by physical element volume, separately for the static preload and each buckling mode. Units are J and J/m³ for N-m inputs. Modal energy scales with eigenvector amplitude squared and is not physical postbuckling energy. In imported decks, ESE = NONE suppresses output in that scope; ESE = n selects Case Control SET n. Compact eigenvalue output takes precedence"),
    ParamSpec("output.buckling_energy_density", "Legacy energy-density selection", :bool, false, "Analysis";
              help = "Old Study setting, migrated to the combined ESE strain-energy and density request"),
    ParamSpec("output.buckling_compact", "Only eigenvalues and peak-node properties", :bool, false, "Analysis";
              help = "Writes PARAM,JFBKCOMP,1, an optional JFEM-specific output request (not a material, stiffness or buckling-accuracy parameter). JFBKCOMP means JFEM buckling compact output. Use it for small reports or repeated studies needing only eigenvalues and the properties at each mode's largest translation. It retains each eigenvalue, preload/subcase identity, tied maximum-translation GRID IDs (relative tolerance 1e-6) and the property IDs of directly attached elements; rotations are excluded from the peak measure. The solve and eigenvalues are unchanged and eigenvectors are still computed internally. Compact output omits exported mode vectors, preload fields and energy data, so deformation and contour viewing are unavailable. Leave this off (or omit the PARAM, or set it to 0) for normal graphical results. Default off"),
    ParamSpec("output.include_aero_shells", "Export aero shells", :bool, false,
              "Analysis"; help = "Add the displayed full-chord aerodynamic loft to the exported deck as separate GRID/CQUAD4/PSHELL entries. These shells are disconnected from the structural box and form a free body; connect or remove them before solving that exported deck. Their resolution follows Aero chord points, not the VLM lattice"),
    ParamSpec("output.t_aero_shell", "Aero shell thickness", :float, 0.0015,
              "Analysis"; unit = "m", help = "PSHELL thickness in metres for the optional exported aerodynamic-loft shells. Used only when Export aero shells is enabled. It does not set structural skin thickness, VLM panel properties or displayed loft sampling"),
    ParamSpec("nonlinear.method", "Nonlinear formulation", :choice, "auto", "Analysis";
              choices=["auto","legacy_geometric","formal_shell_green_lagrange","formal_shell_von_karman"],
              help="Auto preserves the solver's normal selection. Legacy geometric uses the accepted geometric-stiffness equilibrium and its full consistent residual Jacobian for RF sensitivities. Formal Green-Lagrange and von Karman are separate energy formulations with additional response/element restrictions; they are not silently replaced by a linear analysis."),
    ParamSpec("nonlinear.load_steps", "Nonlinear load increments", :int, 8, "Analysis";
              help = "SOL106 nominal increments to the full selected load; native JFEM can cut back failed increments"),
    ParamSpec("nonlinear.max_iterations", "Iterations per increment", :int, 25, "Analysis";
              help = "Maximum equilibrium iterations in one attempted SOL106 load increment. Raising it permits more nonlinear correction work; if the increment still fails, the solver can reduce its size within the cutback limit. Range: 1 to 1000"),
    ParamSpec("nonlinear.displacement_tolerance", "Displacement convergence tolerance", :float, 1.0e-6, "Analysis";
              help = "Dimensionless relative displacement-correction tolerance for SOL106, written as JFEM NLTOL. A smaller value demands a tighter displacement correction before accepting convergence and may require more iterations. Must be at least 1e-12 and less than 1"),
    ParamSpec("nonlinear.residual_tolerance", "Residual convergence tolerance", :float, 1.0e-6, "Analysis";
              help = "Dimensionless relative force-residual tolerance for SOL106, written as JFEM NLRESTOL. A smaller value demands tighter equilibrium before accepting convergence and may require more iterations. Must be at least 1e-12 and less than 1"),
    ParamSpec("nonlinear.max_cutbacks", "Maximum increment cutbacks", :int, 8, "Analysis";
              help = "SOL106 cutback attempts before reporting incomplete convergence. If full load fails, the last verified accepted state is compared with SOL101 scaled to the same load, with a red warning"),

    # These assessment factors do not alter FE loads, stiffness or solution identity.
    ParamSpec("assessment.strength_safety_factor", "LIMIT to ULTIMATE strength factor", :float, 1.5, "Sizing load policy";
              unit="dimensionless", help="ULTIMATE strength demand is this factor times the authored LIMIT case demand. Default 1.5. Applied to material stress and strain checks, separately from all buckling policies; does not change the analyzed load case or aircraft maneuver factor."),
    ParamSpec("assessment.buckling_policy_factor", "Buckling policy factor", :float, 1.0, "Sizing load policy";
              unit="dimensionless", help="Required buckling load is this factor times the authored LIMIT load. Buckling RF = critical buckling load / (this factor * LIMIT load). Default 1 permits buckling at LIMIT load; a panel buckling at 1.5 times LIMIT therefore has RF 1.5. This is independent of the strength safety factor and end-fixity coefficients."),

    ParamSpec("sensitivity.settings", "Sensitivity setup", :string, "", "Sensitivity";
              help="Saved sensitivity objective and property selections; evaluated only when a sensitivity job is started"),

    # --- JFEM solver -------------------------------------------------------
    ParamSpec("jfem.repo", "JFEM repository", :string, "", "JFEM solver";
              help = "Leave empty to use this repository's integrated solver. " *
                     "This compatibility field accepts only the enclosing repository or its jfem launcher; another checkout is not supported. Relative paths are resolved from the app; jfem.path remains an input alias."),
    ParamSpec("jfem.output_dir", "Results folder", :string, "output/jfem",
              "JFEM solver";
              help = "Parent results folder, relative to the app. Each run keeps its own timestamped folder; SOL106 comparisons keep separate case/SOL101 and case/SOL106 decks and results"),
    ParamSpec("jfem.output_formats", "Output formats", :string, "jrs",
              "JFEM solver";
              help = "Choose files to write for each run. Boxer always needs results JSON (s). " *
                     "Optional formats include JFEM binary (j), Markdown report (r), VTK (v), " *
                     "HDF5 (h), model JSON (m) and card inventory (c)."),
    ParamSpec("jfem.timeout_minutes", "Run timeout (0 = unlimited)", :int, 0, "JFEM solver";
              unit = "min",
              help = "Optional elapsed-time limit in minutes. Zero (default) lets FE and sensitivity analyses finish without a time limit; Stop remains available. A positive value limits each individual FE run (including startup and compilation) or the whole sensitivity study. Each SOL101/SOL106 comparison child has its own limit. Saved with the Study; existing studies retain their chosen value."),
]

const SCHEMA_BY_KEY = Dict{String,ParamSpec}(s.key => s for s in SCHEMA)

"""
    default_params() -> Dict{String,Any}

Flat, dotted-key parameter dictionary holding every schema default.
"""
default_params() = merge(Dict{String,Any}(s.key => deepcopy(s.default) for s in SCHEMA),
                         Dict{String,Any}(REFERENCE_METADATA_KEY => Any[], PLAN_VIEW_METADATA_KEY => "", DRAWINGS_METADATA_KEY => ""))

"""Validate the same format string for generated models and imported decks."""
function solver_output_formats(p::AbstractDict)
    fmt = strip(String(p["jfem.output_formats"]), ['-', ' '])
    (!isempty(fmt) && all(c -> c in "jrsvhmc", fmt)) || throw(ArgumentError(
        "jfem.output_formats must be a non-empty combination of the letters " *
        "jrsvhmc, got $(repr(String(p["jfem.output_formats"])))"))
    occursin('s', fmt) || throw(ArgumentError(
        "jfem.output_formats must include 's', the results JSON the viewer reads"))
    return String(fmt)
end

function solver_output_summary(params)
    formats = solver_output_formats(params)
    names = ('j'=>"JFEM binary", 'r'=>"Markdown report", 's'=>"results JSON",
             'v'=>"VTK", 'h'=>"HDF5", 'm'=>"model JSON", 'c'=>"card inventory")
    return join((name for (flag,name) in names if flag in formats), ", ")
end

"""User-selected elapsed-time limit for FE/sensitivity jobs; zero disables it."""
function solver_timeout_seconds(params::AbstractDict)
    minutes=get(params,"jfem.timeout_minutes",0)
    minutes isa Real && !(minutes isa Bool) && isfinite(minutes) && minutes>=0 ||
        throw(ArgumentError("Run timeout must be nonnegative; use 0 for unlimited"))
    return 60.0*Float64(minutes)
end

"""
    flatten_toml(nested, prefix = "") -> Dict{String,Any}

Turn the nested dictionary produced by `TOML.parse` into a flat dictionary
keyed on dotted paths.
"""
function flatten_toml(nested::AbstractDict, prefix::String = "")
    out = Dict{String,Any}()
    for (k, v) in nested
        key = isempty(prefix) ? String(k) : string(prefix, ".", String(k))
        if v isa AbstractDict
            merge!(out, flatten_toml(v, key))
        else
            out[key] = v
        end
    end
    return out
end

"""Nominal base-chord location about which a point's dxc is defined."""
function point_nominal(p::AbstractDict, key::AbstractString)
    key == "planform.trailing_edge_points" && return 1.0
    for edge in ("front", "rear")
        key == "box.$(edge)_spar_points" || continue
        scalar = "box.$(edge)_spar_xc"
        return Float64(get(p, scalar, SCHEMA_BY_KEY[scalar].default))
    end
    return 0.0
end

"""Canonical delta points; legacy absolute xc is converted once using the loaded nominal."""
function normalize_planform_points(value, key::AbstractString = "planform points";
                                   nominal::Real = point_nominal(Dict(), key))
    value isa AbstractVector || throw(ArgumentError("$key must be an array of eta/dxc tables"))
    out = Dict{String,Any}[]
    used = Set{Float64}()
    rear = key == "box.rear_spar_points"
    for (i, raw) in enumerate(value)
        raw isa AbstractDict || throw(ArgumentError("$key point $i must be an eta/dxc table"))
        all(k -> k isa AbstractString || k isa Symbol, keys(raw)) ||
            throw(ArgumentError("$key point $i has invalid field names"))
        fields = Set(String(k) for k in keys(raw))
        coordinate = "dxc" in fields ? "dxc" : "xc"
        required=Set(["eta",coordinate]);allowed=union(required,Set(["incoming_angle_deg","point_id"]),rear ? Set(["stringer_angle"]) : Set{String}())
        issubset(required,fields)&&issubset(fields,allowed) ||
            throw(ArgumentError("$key point $i must contain eta and dxc (or legacy xc, never both), optionally incoming_angle_deg" * (rear ? " and stringer_angle" : "")))
        row = Dict(String(k) => v for (k, v) in raw)
        rear && !haskey(row,"stringer_angle") && (row["stringer_angle"] = 0.0)
        for field in union(rear ? ["eta",coordinate,"stringer_angle"] : ["eta",coordinate],haskey(row,"incoming_angle_deg") ? ["incoming_angle_deg"] : String[])
            v = row[field]
            v isa Real && !(v isa Bool) && isfinite(v) && isfinite(Float64(v)) ||
                throw(ArgumentError("$key point $i $field must be a finite number"))
        end
        eta = Float64(row["eta"])
        dxc = Float64(row[coordinate]) - (coordinate == "xc" ? Float64(nominal) : 0.0)
        isfinite(dxc) || throw(ArgumentError("$key point $i dxc must be finite"))
        0.0 <= eta <= 1.0 || throw(ArgumentError("$key point $i eta must be between 0 and 1"))
        eta == 0.0 && (eta = 0.0) # canonicalize -0.0 before Set/Dict endpoint handling
        eta in used && throw(ArgumentError("$key has duplicate eta $eta"))
        push!(used, eta)
        normalized = Dict{String,Any}("eta" => eta, "dxc" => dxc)
        if haskey(row,"point_id")
            id=row["point_id"]
            id isa AbstractString&&occursin(r"^[A-Za-z0-9_-]{1,80}$",id)&&!any(r->get(r,"point_id",nothing)==id,out)||
                throw(ArgumentError("$key point identities must be unique portable identifiers"))
            normalized["point_id"]=String(id)
        end
        rear && (normalized["stringer_angle"] = Float64(row["stringer_angle"]))
        if haskey(row,"incoming_angle_deg")
            angle=Float64(row["incoming_angle_deg"])
            -90<angle<90||throw(ArgumentError("$key incoming segment angle must be strictly between -90 and 90 degrees to +Y"))
            eta>0||throw(ArgumentError("$key root point has no previous segment to constrain"))
            normalized["incoming_angle_deg"]=angle
        end
        push!(out, normalized)
    end
    sort!(out; by = row -> row["eta"])
    return out
end

"""Enforce physical incoming segment angles, keeping each outboard anchor fixed.

Backward substitution allows adjacent constrained segments. Missing endpoints
are materialized only when a constraint needs them; unconstrained legacy rows
are preserved exactly. Constraints are defined in the untwisted BASIC XY plane.
"""
function apply_point_angle_constraints!(p::AbstractDict)
    for key in ("planform.leading_edge_points","planform.trailing_edge_points","box.front_spar_points","box.rear_spar_points")
        raw=get(p,key,Any[])
        raw isa AbstractVector||throw(ArgumentError("$key must be an array of perturbation points"))
        any(row->row isa AbstractDict&&haskey(row,"incoming_angle_deg"),raw)||continue
        nominal=point_nominal(p,key);rows=normalize_planform_points(raw,key;nominal)
        rear=key=="box.rear_spar_points";fallback=Float64(get(p,"box.stringer_angle",0.0))
        endpoint(eta)=rear ? Dict("eta"=>eta,"dxc"=>0.0,"stringer_angle"=>(isempty(rows) ? fallback : last(rows)["stringer_angle"])) : Dict("eta"=>eta,"dxc"=>0.0)
        first(rows)["eta"]>0&&pushfirst!(rows,endpoint(0.0));last(rows)["eta"]<1&&push!(rows,endpoint(1.0))
        s=sqrt(p["planform.area"]*p["planform.aspect_ratio"])/2
        cr=p["planform.area"]/(s*(1+p["planform.taper_ratio"]))
        chord(eta)=cr*(1-(1-p["planform.taper_ratio"])*eta)
        ref=Float64(p["planform.sweep_ref_xc"]);sweep=deg2rad(p["planform.sweep"])
        x(row)=row["eta"]*s*tan(sweep)+(nominal+row["dxc"]-ref)*chord(row["eta"])
        for i in length(rows):-1:2
            current,previous=rows[i],rows[i-1]
            haskey(current,"incoming_angle_deg")||continue
            xp=x(current)-(current["eta"]-previous["eta"])*s*tand(current["incoming_angle_deg"])
            previous["dxc"]=(xp-previous["eta"]*s*tan(sweep))/chord(previous["eta"])+ref-nominal
            # Incoming-angle back substitution can leave cancellation noise at
            # an authored zero offset. Keep that exact geometric anchor at zero.
            abs(previous["dxc"])<=64eps(Float64)&&(previous["dxc"]=0.0)
            isfinite(previous["dxc"])||throw(ArgumentError("$key constrained segment cannot be represented at these dimensions"))
        end
        p[key]=rows
    end
    return p
end

"""Parse physical leading-edge bay exclusions without expanding unbounded ranges."""
leading_edge_disabled_bays(value::AbstractString)=numbered_ranges(value,"leading_edge.disabled_bays","bay")
internal_spar_numbers(p)=numbered_ranges(get(p,"box.internal_spars",""),"box.internal_spars","stringer")

function numbered_ranges(value,key,item)
    value isa AbstractString||throw(ArgumentError("$key must be a string such as 2,4-6"))
    length(value)<=100000||throw(ArgumentError("$key is too long"))
    isempty(strip(value))&&return Int[]
    bays=Set{Int}();expanded=0
    for token in split(value,',')
        entry=match(r"^\s*([0-9]+)\s*(?:-\s*([0-9]+)\s*)?$",token)
        entry===nothing&&throw(ArgumentError("$key needs positive $item numbers or ranges such as 2,4-6"))
        first_bay=tryparse(Int,entry.captures[1]);last_bay=entry.captures[2]===nothing ? first_bay : tryparse(Int,entry.captures[2])
        first_bay!==nothing&&last_bay!==nothing&&1<=first_bay<=last_bay||
            throw(ArgumentError("$key needs positive ascending integer ranges"))
        last_bay-first_bay<10000||throw(ArgumentError("$key supports at most 10000 listed $item entries"))
        expanded+=last_bay-first_bay+1
        expanded<=10000||throw(ArgumentError("$key supports at most 10000 listed $item entries"))
        union!(bays,first_bay:last_bay)
    end
    return sort!(collect(bays))
end

leading_edge_disabled_bays(value)=throw(ArgumentError("leading_edge.disabled_bays must be a string such as 2,4-6"))
function leading_edge_disabled_bays(p::AbstractDict)
    value=get(p,"leading_edge.disabled_bays","")
    value isa AbstractString||throw(ArgumentError("leading_edge.disabled_bays must be a string such as 2,4-6"))
    return leading_edge_disabled_bays(value)
end
function leading_edge_disabled_bays(p::AbstractDict,rib_count::Integer)
    bays=leading_edge_disabled_bays(p)
    if p["leading_edge.enabled"]&&!isempty(bays)
        last(bays)<rib_count||throw(ArgumentError("leading_edge.disabled_bays must use physical bays 1 to $(rib_count-1); got bay $(last(bays))"))
    end
    return bays
end

"""Strict table normalization shared by TOML, Studies and interactive rib editors."""
function normalize_rib_tables(value, key::AbstractString; end_eta::Real=1.0)
    value isa AbstractVector || throw(ArgumentError("$key must be an array of rib tables"))
    length(value)<=100 || throw(ArgumentError("$key supports at most 100 rows"))
    master=key=="ribs.masters";out=Dict{String,Any}[];seen=Set{Float64}()
    for (index,raw) in enumerate(value)
        raw isa AbstractDict || throw(ArgumentError("$key row $index must be a table"))
        all(k->k isa AbstractString||k isa Symbol,keys(raw))||throw(ArgumentError("$key row $index has invalid field names"))
        row=Dict(String(k)=>v for (k,v) in raw)
        allowed=master ? Set(["eta","mode","angle","pitch","plane","plane_angle","spar_link"]) : Set(["rib","mode","angle","kink_side"])
        all(k->k in allowed,keys(row)) || throw(ArgumentError("$key row $index has unsupported fields"))
        field=master ? "eta" : "rib"
        for required in (master ? (field,"mode","pitch") : (field,"mode"))
            haskey(row,required)||throw(ArgumentError("$key row $index needs $required"))
        end
        !master && haskey(row,"kink_side") && !(row["kink_side"] in ("inboard","outboard")) &&
            throw(ArgumentError("$key row $index kink_side must be inboard or outboard"))
        get!(row,"angle",90.0)
        if master
            get(row,"plane","inherit") in ("inherit","vertical","normal_to_chords_plane","normal_to_midplane")||throw(ArgumentError("$key plane must inherit the default, be vertical, normal_to_chords_plane or normal_to_midplane"))
            if haskey(row,"plane_angle")
                value=row["plane_angle"]
                value isa Real&&!(value isa Bool)&&isfinite(value)&&abs(value)<89||throw(ArgumentError("$key row $index chords plane inclination must be finite and strictly between -89 and 89 degrees"))
                row["plane_angle"]=Float64(value)
            end
            if haskey(row,"spar_link")
                link=row["spar_link"]
                link isa AbstractDict&&Set(String.(keys(link)))==Set(["edge","point_id"])&&get(link,"edge",nothing) in ("front","rear")&&get(link,"point_id",nothing) isa AbstractString&&occursin(r"^[A-Za-z0-9_-]{1,80}$",link["point_id"])||throw(ArgumentError("$key spar_link needs front/rear edge and a valid point_id"))
                row["spar_link"]=Dict{String,Any}(String(k)=>v for (k,v) in link)
            end
        end
        modes=("flight_direction","front_spar_angle","rear_spar_angle")
        row["mode"] in modes || throw(ArgumentError("$key row $index mode must be flight_direction, front_spar_angle or rear_spar_angle"))
        for number in (master ? (field,"angle","pitch") : (field,"angle"))
            v=row[number];v isa Real&&!(v isa Bool)&&isfinite(v)&&isfinite(Float64(v)) ||
                throw(ArgumentError("$key row $index $number must be a finite number"))
        end
        position=Float64(row[field])
        if master
            0<position<end_eta||throw(ArgumentError("$key row $index ETA must be strictly between 0 and box.end_eta=$end_eta; endpoint masters are automatic"))
            row["pitch"]>0||throw(ArgumentError("$key row $index outgoing pitch must be positive"))
            row["pitch"]=Float64(row["pitch"])
        else
            isinteger(position)&&1<=position<=100001||throw(ArgumentError("$key row $index rib must be a positive integer"))
        end
        position in seen&&throw(ArgumentError("$key has duplicate $field=$position"));push!(seen,position)
        0<row["angle"]<180||throw(ArgumentError("$key row $index angle must be strictly between 0 and 180 degrees"))
        row[field]=master ? position : Int(position);row["angle"]=Float64(row["angle"])
        push!(out,row)
    end
    sort!(out;by=row->row[master ? "eta" : "rib"])
    return out
end

"""One shared whole-number height subdivision for spars and all rib extensions."""
function vertical_mesh_count(value)
    number = value isa AbstractString ? tryparse(Float64, strip(value)) : value
    number isa Real && !(number isa Bool) && isfinite(number) && isinteger(number) && number >= 1 ||
        throw(ArgumentError("mesh.elements_spar_height must be a positive whole number"))
    try
        return Int(number)
    catch
        throw(ArgumentError("mesh.elements_spar_height is outside the supported integer range"))
    end
end

"""Independent nose-to-spar shell subdivision count, shared with LE rib columns."""
function leading_edge_chord_count(value)
    number = value isa AbstractString ? tryparse(Float64, strip(value)) : value
    number isa Real && !(number isa Bool) && isfinite(number) && isinteger(number) && 2 <= number <= 100 ||
        throw(ArgumentError("leading_edge.chord_elements must be a whole number between 2 and 100"))
    return Int(number)
end

"""Validate independent scalar loft schedules without adding implicit endpoints."""
function normalize_loft_stations(value, key::AbstractString)
    field = key == "loft.thickness_stations" ? "tc" : key == "loft.twist_stations" ? "twist" :
        key == "loft.vertical_shift_stations" ? "shift_percent" :
        throw(ArgumentError("unknown loft station table $key"))
    value isa AbstractVector || throw(ArgumentError("$key must be an array of ETA/$field rows"))
    rows=Dict{String,Float64}[]
    for (i,row) in enumerate(value)
        row isa AbstractDict || throw(ArgumentError("$key row $i must be an ETA/$field object"))
        Set(String.(keys(row)))==Set(["eta",field]) || throw(ArgumentError("$key row $i requires only eta and $field"))
        eta,scalar=get(row,"eta",nothing),get(row,field,nothing)
        eta isa Real && !(eta isa Bool) && isfinite(eta) && 0<=eta<=1 ||
            throw(ArgumentError("$key row $i ETA must be finite and between 0 and 1"))
        scalar isa Real && !(scalar isa Bool) && isfinite(scalar) ||
            throw(ArgumentError("$key row $i $field must be finite"))
        if field=="tc"
            0<scalar<=1 || throw(ArgumentError("$key row $i t/c must be greater than 0 and at most 1"))
        elseif field=="twist"
            abs(scalar)<45 || throw(ArgumentError("$key row $i twist must be strictly between -45 and 45 degrees"))
        end
        push!(rows,Dict("eta"=>Float64(eta),field=>Float64(scalar)))
    end
    sort!(rows;by=row->row["eta"])
    all(i->rows[i+1]["eta"]-rows[i]["eta"]>=1e-8,1:length(rows)-1) ||
        throw(ArgumentError("$key ETA stations must be distinct (separation at least 1e-8)"))
    return rows
end

function coerce_value(spec::ParamSpec, v)
    spec.key=="ribs.chords_plane_angle"&&v isa Bool&&throw(ArgumentError("ribs.chords_plane_angle must be a finite angle in degrees"))
    spec.key in ASSESSMENT_FACTOR_KEYS&&v isa Bool&&
        throw(ArgumentError("$(spec.key) must be a finite positive number"))
    # Saved definitions predating these assessment controls may contain null.
    # Explicit zero, blank or nonfinite edits still pass through strict validation.
    if spec.key in ("stringers.euler_fixity_coefficient","stringers.skin_fixity_coefficient",COMPONENT_RF_FIXITY_KEYS...)
        v===nothing&&return 1.0
        v isa Bool&&throw(ArgumentError("$(spec.key) must be a finite positive coefficient"))
    end
    # Preserve useful row-specific diagnostics for interactive point editing.
    if spec.kind === :stringerangles
        v isa AbstractVector || throw(ArgumentError("$(spec.key) must be an array of angles"))
        all(x->x isa Real && !(x isa Bool) && isfinite(x) && abs(x)<89,v) ||
            throw(ArgumentError("Angles from Y must be finite and strictly between -89 and 89 degrees"))
        return Float64.(v)
    end
    spec.kind === :planformpoints && return normalize_planform_points(v, spec.key)
    spec.kind in (:masterribs,:riborientations) && return normalize_rib_tables(v,spec.key)
    spec.kind === :airfoilstations && return normalize_airfoil_stations(v)
    spec.kind === :loftstations && return normalize_loft_stations(v,spec.key)
    spec.kind === :movablesurfaces && return normalize_movable_surfaces(v)
    spec.kind === :engines && return normalize_engines(v)
    spec.kind === :enginethrust && return normalize_engine_thrust(v)
    spec.kind in (:movablestructure,:movableattachments) && return normalize_movable_structure(v,spec.key)
    spec.kind === :supportsets && return normalize_support_sets(v)
    spec.kind === :loadcases && return normalize_load_cases(v)
    spec.kind in (:ribproperties,:sparproperties) && return normalize_component_properties(v,spec.key)
    spec.kind === :panelproperties && return normalize_panel_properties(v)
    spec.kind === :componentproperties && return normalize_component_table_properties(v)
    spec.kind === :materials && return normalize_material_library(v)
    spec.kind === :materialallowables && return normalize_material_allowables(v)
    spec.kind in (:shellmaterials,:barmaterials) && return normalize_material_assignments(v,spec.key)
    spec.key == "mesh.elements_spar_height" && return vertical_mesh_count(v)
    spec.key == "leading_edge.chord_elements" && return leading_edge_chord_count(v)
    if spec.key=="leading_edge.disabled_bays"
        v isa AbstractString||throw(ArgumentError("leading_edge.disabled_bays must be a string such as 2,4-6"))
        leading_edge_disabled_bays(v)
        return strip(v) # preserve range notation; signatures compare the visible string
    end
    if spec.key=="mesh.span_refinement"
        v isa AbstractString||throw(ArgumentError("mesh.span_refinement must be text such as 5-8=4,10=8"))
        return strip(v)
    end
    if spec.key=="fuel.disabled_bays"
        v isa AbstractString||throw(ArgumentError("fuel.disabled_bays must be a string such as 2,4-6"))
        fuel_disabled_bays(v)
        return strip(v)
    end
    try
        if spec.kind === :float
            v isa AbstractString && return parse(Float64, strip(v))
            return Float64(v)
        elseif spec.kind === :int
            v isa AbstractString && return round(Int, parse(Float64, strip(v)))
            return round(Int, Float64(v))
        elseif spec.kind === :bool
            v isa Bool && return v
            v isa Number && return v != 0
            return lowercase(strip(String(v))) in ("true", "yes", "on", "1")
        else
            return String(v)
        end
    catch
        throw(ArgumentError("parameter $(spec.key): cannot read $(repr(v)) as $(spec.kind)"))
    end
end

"""
    normalize_params(flat) -> (params, unknown_keys)

Merge a flat dictionary of user values over the schema defaults, coercing each
value to its declared type, then validate the result.
"""
coordinate_input_key(key)=occursin(r"(?:^|[._-])(?:eta|d?x_?c|z_?c|[xz]_over_c)(?:$|[._-])",key)||
    key in ("front_spar_start","front_spar_end","hinge_start","hinge_end")
function round_coordinate_inputs(value,key="")
    value isa AbstractDict && return Dict{String,Any}(String(k)=>round_coordinate_inputs(v,String(k)) for (k,v) in value)
    value isa AbstractVector && return [round_coordinate_inputs(v,key) for v in value]
    value isa Real&&!(value isa Bool)&&isfinite(value)&&coordinate_input_key(key) ? round(Float64(value);sigdigits=4) : value
end

function normalize_params(flat::AbstractDict; validate::Bool = true)
    # Precision is a UI presentation/committed-edit policy. Keep saved and
    # computed station coordinates exact so coincident rib/spar datums stay so.
    legacy_assessment=!isempty(flat)&&!any(key->haskey(flat,key),ASSESSMENT_FACTOR_KEYS)
    if haskey(flat,"jfem.path")
        flat=Dict{String,Any}(String(k)=>v for (k,v) in flat)
        haskey(flat,"jfem.repo")&&!isempty(strip(String(flat["jfem.repo"])))&&flat["jfem.repo"]!=flat["jfem.path"]&&
            throw(ArgumentError("jfem.repo and jfem.path specify different solver locations"))
        flat["jfem.repo"]=pop!(flat,"jfem.path")
    end
    p = default_params()
    # Older definitions without lift matching used the entered lift or incidence.
    !isempty(flat) && !haskey(flat,"loads.match_aircraft_lift") && (p["loads.match_aircraft_lift"]=false)
    # Sparse old TOMLs inherited 1.5 implicitly. Keep their physical loads;
    # fresh defaults and definitions carrying the new sizing policy use 1.
    legacy_assessment&&!haskey(flat,"loads.load_factor")&&(p["loads.load_factor"]=1.5)
    # Legacy inputs had independent density/speed-of-sound values. Never
    # reinterpret those as sea-level ISA merely because the new flag is absent.
    !isempty(flat) && !haskey(flat,"aero.atmosphere") && (p["aero.atmosphere"]="manual")
    # Saved panel overrides refer to the old physical runout boundaries. Keep
    # their original one-pitch rule; genuinely new definitions use 0.75.
    !isempty(flat) && !haskey(flat,"mesh.stringer_runout_ratio") &&
        (p["mesh.stringer_runout_ratio"]=1.0)
    if !isempty(flat)&&!haskey(flat,"loads.structure_inertia")
        p["loads.structure_inertia"]=false
        p["structure_inertia_migration_note"]="Legacy definition: structural inertia remains disabled, preserving its prior fuel-only acceleration loads. Enable Include structural inertia to load the dry structure too."
    end
    # Old definitions contain neither setting and must keep their original loft.
    !haskey(flat,"airfoil.interpolation") && !haskey(flat,"airfoil.stations") &&
        (p["airfoil.interpolation"]="linear")
    !haskey(flat,"loads.fuel_percent") && haskey(flat,"fuel.fill_fraction") &&
        (p["loads.fuel_percent"]=100coerce_value(SCHEMA_BY_KEY["fuel.fill_fraction"],flat["fuel.fill_fraction"]))
    unknown = String[]
    for (k, v) in flat
        key = String(k)
        if key in ("structure_inertia_migration_note", "assessment.migration_note")
            # Derived import provenance may accompany a native parameter snapshot.
            # It is not a model input and never overrides the actual boolean.
            v isa AbstractString && (p[key]=String(v))
            continue
        end
        if key == REFERENCE_METADATA_KEY
            p[key] = normalize_references(v)
            continue
        end
        if key == PLAN_VIEW_METADATA_KEY
            p[key] = normalize_plan_view(v)
            continue
        end
        if key == DRAWINGS_METADATA_KEY
            p[key] = normalize_drawings(v)
            continue
        end
        key in LEGACY_SECTION_KEYS && continue
        spec = get(SCHEMA_BY_KEY, key, nothing)
        if spec === nothing
            push!(unknown, key)
            continue
        end
        v isa Number && !isfinite(v) && throw(ArgumentError("$key must be finite"))
        # Point migration needs all scalar nominal locations, independent of
        # dictionary iteration order. Normalize these arrays after the merge.
        p[key] = spec.kind in (:planformpoints,:masterribs,:riborientations) ? v : coerce_value(spec, v)
    end
    structure_inertia_enabled(p) && pop!(p,"structure_inertia_migration_note",nothing)
    if legacy_assessment&&any(spec->spec.params["loads.load_factor"]!=1.0,load_case_specs(p))
        p["assessment.migration_note"]=LOAD_POLICY_MIGRATION_NOTE
    end
    p["output.buckling_deformation_energy"] |= p["output.buckling_energy_density"]
    p["output.buckling_energy_density"] = false
    for spec in SCHEMA
        spec.kind === :planformpoints || continue
        p[spec.key] = normalize_planform_points(p[spec.key], spec.key; nominal=point_nominal(p, spec.key))
    end
    p["ribs.masters"]=normalize_rib_tables(p["ribs.masters"],"ribs.masters";end_eta=p["box.end_eta"])
    p["ribs.masters"]=resolve_master_spar_links(p)
    p["leading_edge.rib_orientations"]=normalize_rib_tables(p["leading_edge.rib_orientations"],"leading_edge.rib_orientations")
    migrate_legacy_sections!(p, flat)
    apply_material_allowable_defaults!(p)
    # Restoring an editable Study needs schema/type migration, not construction
    # of every physical rib layout for every load case. Those checks still run
    # before generation/solving. Never allow nonfinite scalar values into forms.
    for spec in SCHEMA
        spec.kind in (:float,:int) || continue
        isfinite(p[spec.key]) || throw(ArgumentError("$(spec.key) must be finite"))
    end
    validate && validate_params(p)
    return p, unknown
end

"""Check portable JSON data without instantiating the physical input coercers."""
function check_restored_json(value, path::String="Study")
    if value isa AbstractDict
        for (key,item) in value
            key isa AbstractString||throw(ArgumentError("$path has a non-text field name"))
            check_restored_json(item,path*"."*String(key))
        end
    elseif value isa AbstractVector
        for item in value;check_restored_json(item,path);end
    elseif value isa Real
        isfinite(value)||throw(ArgumentError("$path must be finite"))
    elseif !(value===nothing||value isa AbstractString)
        throw(ArgumentError("$path has an unsupported value type"))
    end
    return nothing
end

"""Current complete native snapshots can populate forms without re-coercion.

Sparse/older definitions and legacy scalar encodings retain the migration path.
Physical validity and deep property-table rules are checked when creating a FEM.
"""
function canonical_study_parameters(flat::AbstractDict)
    (haskey(flat,"jfem.path")||any(key->haskey(flat,key),LEGACY_SECTION_KEYS))&&return false
    for spec in SCHEMA
        if !haskey(flat,spec.key)
            # These defaults preserve the physical behavior of snapshots saved
            # before rib reference planes and editable runout sizing.
            spec.key in ("ribs.plane","ribs.chords_plane_angle","properties.runout_side")&&continue
            return false
        end
        value=flat[spec.key]
        if spec.kind===:float
            value isa Real&&!(value isa Bool)||return false
        elseif spec.kind===:int
            value isa Real&&!(value isa Bool)&&isinteger(value)||return false
        elseif spec.kind===:bool
            value isa Bool||return false
        elseif spec.kind in (:choice,:string)
            value isa AbstractString||return false
        elseif spec.kind===:stringerangles
            value isa AbstractVector&&all(item->item isa Real&&!(item isa Bool),value)||return false
        else
            value isa AbstractVector&&all(item->item isa AbstractDict,value)||return false
        end
    end
    return true
end

function restore_study_params(flat::AbstractDict)
    check_restored_json(flat)
    # Infer the large legacy migration graph only for an actual legacy file.
    canonical_study_parameters(flat)||return Base.invokelatest(normalize_params,flat;validate=false)
    p=default_params()
    unknown=String[]
    metadata=(REFERENCE_METADATA_KEY,PLAN_VIEW_METADATA_KEY,DRAWINGS_METADATA_KEY,
        "structure_inertia_migration_note","assessment.migration_note")
    for (key,value) in flat
        k=String(key)
        if haskey(SCHEMA_BY_KEY,k)||k in metadata
            p[k]=deepcopy(value)
        elseif !(k in LEGACY_SECTION_KEYS)
            push!(unknown,k)
        end
    end
    return p,unknown
end

"""
    read_input(path) -> Dict{String,Any}

Read a TOML input file and return the validated flat parameter dictionary.
"""
function read_input(path::AbstractString)
    isfile(path) || throw(ArgumentError("input file not found: $path"))
    params, unknown = normalize_params(flatten_toml(TOML.parsefile(path)))
    isempty(unknown) || @warn "ignoring unknown input keys" file = path keys = unknown
    return params
end

"""
    validate_params(p)

Check the parameter set for the constraints the mesh generator relies on and
throw an `ArgumentError` naming the offending parameter.
"""
function validate_params(p::AbstractDict; check_cases::Bool = true)
    get(p,"ribs.plane","vertical") in ("vertical","normal_to_chords_plane","normal_to_midplane")||throw(ArgumentError("ribs.plane must be vertical, normal_to_chords_plane or normal_to_midplane"))
    plane_angle=get(p,"ribs.chords_plane_angle",0.)
    plane_angle isa Real&&!(plane_angle isa Bool)&&isfinite(plane_angle)&&abs(plane_angle)<89||throw(ArgumentError("ribs.chords_plane_angle must be finite and strictly between -89 and 89 degrees"))
    assessment_policy_payload(p)
    get(p,"mass.structural_representation","distributed") in ("distributed","bay_concentrated") ||
        throw(ArgumentError("mass.structural_representation must be distributed or bay_concentrated"))
    normalize_sensitivity_settings(get(p,"sensitivity.settings",""))
    for spec in SCHEMA
        spec.kind in (:float, :int) || continue
        isfinite(p[spec.key]) || throw(ArgumentError("$(spec.key) must be finite"))
    end
    pos(key) = p[key] > 0 ||
        throw(ArgumentError("$key must be positive, got $(p[key])"))
    for k in ("planform.area", "planform.aspect_ratio", "box.rib_pitch",
              "box.stringer_pitch", "mesh.stringer_runout_ratio", "material.E", "material.rho",
              "properties.t_skin_upper", "properties.t_skin_lower",
              "properties.t_spar_web", "properties.t_rib_web",
              "properties.spar_cap_side", "properties.runout_side", "fuel.density", "leading_edge.t_skin", "leading_edge.t_rib", ASSESSMENT_FACTOR_KEYS...)
        pos(k)
    end
    for k in ("output.t_aero_shell",)
        p[k] >= 0 || throw(ArgumentError("$k must not be negative, got $(p[k])"))
    end
    get(p,"stringers.model","beam") in ("beam","shell") || throw(ArgumentError("Stringer elements must be beam or shell"))
    coefficient=get(p,"stringers.euler_fixity_coefficient",1.0)
    coefficient isa Real && !(coefficient isa Bool) && isfinite(coefficient) && coefficient>0 ||
        throw(ArgumentError("Euler fixity coefficient must be finite and positive"))
    skin_coefficient=get(p,"stringers.skin_fixity_coefficient",1.0)
    skin_coefficient isa Real && !(skin_coefficient isa Bool) && isfinite(skin_coefficient) && skin_coefficient>0 ||
        throw(ArgumentError("Skin buckling fixity coefficient must be finite and positive"))
    for key in COMPONENT_RF_FIXITY_KEYS
        value=get(p,key,1.)
        value isa Real&&!(value isa Bool)&&isfinite(value)&&value>0||
            throw(ArgumentError("$key must be finite and positive"))
    end
    get(p,"stringers.orientation","surface_normal") in ("surface_normal","coordinate_axis") || throw(ArgumentError("Blade direction must be surface_normal or coordinate_axis"))
    get(p,"stringers.axis","z") in ("x","y","z") || throw(ArgumentError("Blade coordinate axis must be x, y or z"))
    cid=get(p,"stringers.axis_cid",0)
    cid isa Integer && !(cid isa Bool) && cid>=0 || throw(ArgumentError("Blade coordinate-system ID must be a non-negative integer; 0 is BASIC"))
    nh=get(p,"mesh.elements_stringer_height",2)
    nh isa Integer && !(nh isa Bool) && 1<=nh<=100 || throw(ArgumentError("Elements through stringer blade height must be an integer from 1 to 100"))
    validate_stringer_dimensions(p,Tuple(p["properties.stringer_"*f] for f in RIB_STIFFENER_FIELDS),"Stringer")

    0 < p["planform.taper_ratio"] <= 1.0 || throw(ArgumentError(
        "planform.taper_ratio must be in (0, 1], got $(p["planform.taper_ratio"])"))
    0.0 <= p["material.nu"] < 0.5 || throw(ArgumentError(
        "material.nu must be in [0, 0.5); negative (auxetic) ratios are not supported by the current solver input path, got $(p["material.nu"])"))

    fs = p["box.front_spar_xc"]
    rs = p["box.rear_spar_xc"]
    0.0 < fs < rs < 1.0 || throw(ArgumentError(
        "spar positions must satisfy 0 < front_spar_xc < rear_spar_xc < 1, " *
        "got $fs and $rs"))
    0.0 < p["box.end_eta"] <= 1.0 || throw(ArgumentError(
        "box.end_eta must be in (0, 1], got $(p["box.end_eta"])"))
    p["fuel.start_rib"] >= 1 || throw(ArgumentError("fuel.start_rib must be at least 1 (the root rib)"))
    p["fuel.end_rib"] >= 0 || throw(ArgumentError("fuel.end_rib must be 0 (the final rib) or a positive rib number"))
    fuel_disabled_bays(p)
    fuel_fill_efficiency(p)
    p["leading_edge.start_rib"] >= 1 || throw(ArgumentError("leading_edge.start_rib must be at least 1 (the root rib)"))
    p["leading_edge.end_rib"] >= 0 || throw(ArgumentError("leading_edge.end_rib must be 0 (the final rib) or a positive rib number"))
    get(p,"leading_edge.rib_orientation","flight_direction") in ("flight_direction","front_spar_angle","rear_spar_angle") ||
        throw(ArgumentError("leading_edge.rib_orientation must be flight_direction, front_spar_angle or rear_spar_angle"))
    get(p,"leading_edge.rib_kink_side","inboard") in ("inboard","outboard") ||
        throw(ArgumentError("leading_edge.rib_kink_side must be inboard or outboard"))
    0.0 < p["leading_edge.rib_angle"] < 180.0 ||
        throw(ArgumentError("leading_edge.rib_angle must be strictly between 0 and 180 degrees; 90 is perpendicular to the local front spar"))
    leading_edge_disabled_bays(p)
    closing_pitch=get(p,"box.stringer_pitch_end",0.)
    isfinite(closing_pitch)&&closing_pitch>=0 || throw(ArgumentError("Closing rib pitch must be positive or zero to use the root pitch"))
    internal_spar_numbers(p)
    0 <= p["fuel.fill_fraction"] <= 1 || throw(ArgumentError("fuel.fill_fraction must be between 0 (empty) and 1 (full)"))
    0 <= p["loads.fuel_percent"] <= 100 || throw(ArgumentError("Fuel status must be between 0% and 100%"))
    validate_rib_stiffener_defaults(p)
    validate_materials(p)
    validate_nonstructural_mass(p)
    validate_panel_properties(p)
    validate_minimum_gauges(p)

    for k in ("planform.sweep_ref_xc", "planform.twist_axis_xc", "rbe3.ref_xc")
        0.0 <= p[k] <= 1.0 || throw(ArgumentError("$k must be in [0, 1], got $(p[k])"))
    end

    p["mesh.elements_between_ribs"] >= 1 ||
        throw(ArgumentError("mesh.elements_between_ribs must be at least 1"))
    p["mesh.stringer_runout_ratio"] <= 1 ||
        throw(ArgumentError("mesh.stringer_runout_ratio must be greater than 0 and at most 1; the root layout reserves at least one pitch beside each spar"))
    leading_edge_chord_count(p["leading_edge.chord_elements"])
    1 <= p["mesh.elements_between_stringers"] <= 100 ||
        throw(ArgumentError("mesh.elements_between_stringers must be between 1 and 100"))
    vertical_mesh_count(p["mesh.elements_spar_height"])
    p["airfoil.n_points"] >= 21 ||
        throw(ArgumentError("airfoil.n_points must be at least 21"))
    p["mesh.aero_chord_points"] >= 7 ||
        throw(ArgumentError("mesh.aero_chord_points must be at least 7"))
    p["output.n_modes"] >= 1 ||
        throw(ArgumentError("output.n_modes must be at least 1"))

    abs(p["planform.dihedral"]) < 89.0 ||
        throw(ArgumentError("planform.dihedral must be below 89 deg"))
    abs(p["planform.sweep"]) < 89.0 ||
        throw(ArgumentError("planform.sweep must be below 89 deg"))
    abs(p["planform.twist_tip"]) < 45.0 ||
        throw(ArgumentError("planform.twist_tip must be below 45 deg"))

    # The edge difference is linear between the union of all point stations;
    # a positive chord at those stations is sufficient over the whole lifting surface.
    apply_point_angle_constraints!(p)
    planform = planform_geometry(p)
    spar_geometry(p)
    normalize_rib_tables(get(p,"ribs.masters",Any[]),"ribs.masters";end_eta=p["box.end_eta"])
    normalize_rib_tables(get(p,"leading_edge.rib_orientations",Any[]),"leading_edge.rib_orientations")
    get(p,"supports.mode","root") in ("root","custom") ||
        throw(ArgumentError("supports.mode must be root or custom"))
    support_sets=normalize_support_sets(get(p,"supports.items",Any[]))

    # Every active stringer segment must advance towards the tip; explicit
    # rear points supply local angles and ignore the scalar fallback angle.
    stringer_path(p)

    sol = String(p["output.solution"])
    sol in ("101", "103", "105", "106") ||
        throw(ArgumentError("output.solution must be 101, 103, 105 or 106"))
    String(get(p,"nonlinear.method","auto")) in SCHEMA_BY_KEY["nonlinear.method"].choices||
        throw(ArgumentError("Choose Auto, Legacy geometric, Green-Lagrange or von Karman for the nonlinear formulation"))
    for (key,lo,hi) in (("nonlinear.load_steps",1,1000),
            ("nonlinear.max_iterations",1,1000),("nonlinear.max_cutbacks",0,50))
        lo <= p[key] <= hi || throw(ArgumentError("$key must be between $lo and $hi"))
    end
    for key in ("nonlinear.displacement_tolerance","nonlinear.residual_tolerance")
        1e-12 <= p[key] < 1 || throw(ArgumentError("$key must be at least 1e-12 and less than 1"))
    end

    String(p["loads.distribution"]) in ("elliptical", "schrenk", "chord", "uniform") ||
        throw(ArgumentError("loads.distribution must be elliptical, schrenk, chord or uniform"))
    isfinite(p["loads.lift_total"]) && p["loads.lift_total"] >= 0 ||
        throw(ArgumentError("loads.lift_total must not be negative"))
    get(p,"loads.match_aircraft_lift",false) isa Bool ||
        throw(ArgumentError("loads.match_aircraft_lift must be true or false"))
    isfinite(get(p,"loads.aircraft_mass",1000.0)) && get(p,"loads.aircraft_mass",1000.0) > 0 ||
        throw(ArgumentError("loads.aircraft_mass must be a positive finite complete-aircraft mass in kg"))
    isfinite(get(p,"loads.maneuver_factor",1.0)) ||
        throw(ArgumentError("loads.maneuver_factor must be finite"))
    aircraft_lift_matching(p) && !isfinite(aircraft_half_lift(p)) &&
        throw(ArgumentError("aircraft mass and load factor produce a non-finite lift target"))
    isfinite(p["loads.load_factor"]) ||
        throw(ArgumentError("loads.load_factor must be a number"))
    String(p["loads.method"]) in ("analytic", "vortex_lattice") ||
        throw(ArgumentError("loads.method must be analytic or vortex_lattice"))
    for k in ("aero.speed", "aero.density", "aero.speed_of_sound")
        pos(k)
    end
    condition = flight_condition(p)
    vlm_count(p["aero.span_panels"],"aero.span_panels";minimum=4)
    vlm_count(p["aero.chord_panels"],"aero.chord_panels";minimum=2)
    if p["loads.method"] == "vortex_lattice"
        p["rbe3.enabled"] || throw(ArgumentError(
            "vortex_lattice transfers loads to RBE3 centers; rbe3.enabled must be true"))
        condition["Mach"] <= 0.5 + 8eps(0.5) || throw(ArgumentError(
            "vortex_lattice supports Mach <= 0.5 at this case's atmosphere with linear Prandtl-Glauert compressibility; reduce true airspeed or change the flight condition. Shocks and transonic flow are not modeled"))
        abs(p["aero.alpha"]) < 89 ||
            throw(ArgumentError("vortex_lattice angle of attack must stay strictly within +/-89 deg"))
        abs(p["planform.sweep"]) <= 60 && abs(p["planform.dihedral"]) <= 30 ||
            throw(ArgumentError("vortex_lattice supports sweep within +/-60 deg and dihedral within +/-30 deg"))
        planform.aspect_ratio >= 2 || throw(ArgumentError(
            "vortex_lattice requires actual planform aspect ratio >= 2"))
    end
    thrusts=engine_thrust_inputs(p)
    # Aerodynamic loads use station spiders; fuel has separate bay spiders.
    if sol in ("101", "105", "106")
        aero_loading=p["loads.method"]=="vortex_lattice" || abs(effective_prescribed_lift(p))+abs(p["loads.torque_y"])>0
        fuel_loading=p["fuel.enabled"] && fuel_fill_efficiency(p)>0 && p["loads.fuel_percent"]>0 && any(!iszero,inertia_acceleration_g(p))
        structure_loading=structure_inertia_enabled(p) && any(!iszero,inertia_acceleration_g(p))
        thrust_loading=any(!iszero,values(thrusts))
        (!aero_loading || p["rbe3.enabled"]) || throw(ArgumentError(
            "SOL $sol applies the lift at the RBE3 reference nodes, so " *
            "rbe3.enabled must be true"))
        (aero_loading || fuel_loading || structure_loading || thrust_loading) && abs(p["loads.load_factor"])>0 ||
            throw(ArgumentError(
                "SOL $sol needs nonzero lift, torque, engine thrust, enabled structural acceleration or fuel acceleration with fuel present, and a nonzero load multiplier"))
    end

    solver_timeout_seconds(p)
    solver_output_formats(p)

    # The generator needs both airfoil codes to be readable before meshing.
    validate_airfoil_selection(p, "root")
    validate_airfoil_selection(p, "tip")
    normalize_airfoil_stations(get(p,"airfoil.stations",Any[]))
    get(p,"airfoil.interpolation","linear") in ("linear","cosine") ||
        throw(ArgumentError("airfoil.interpolation must be linear or cosine"))
    normalize_movable_surfaces(get(p,"movable_surfaces.items",Any[]))
    validate_movable_structure(p)
    validate_engine_structure(p)
    for table in ("loft.thickness_stations","loft.twist_stations","loft.vertical_shift_stations")
        normalize_loft_stations(get(p,table,Any[]),table)
    end
    for key in ("loft.thickness_interpolation","loft.twist_interpolation","loft.vertical_shift_interpolation")
        get(p,key,"linear") in ("linear","cosine") || throw(ArgumentError("$key must be linear or cosine"))
    end
    if !isempty(strip(get(p,"mesh.span_refinement",""))) || p["fuel.enabled"] || p["leading_edge.enabled"] || !isempty(get(p,"ribs.masters",Any[])) || !isempty(p["properties.ribs"]) || !isempty(p["properties.spar_bays"]) || !isempty(get(p,"properties.components",Any[])) || get(p,"supports.mode","root")=="custom" && !isempty(support_sets)
        _, physical_ribs, _ = span_stations(make_wing(p), p)
        validate_component_property_bounds(p,length(physical_ribs))
        p["fuel.enabled"] && fuel_rib_bounds(p, length(physical_ribs))
        p["fuel.enabled"] && fuel_disabled_bays(p,length(physical_ribs))
        p["leading_edge.enabled"] && leading_edge_rib_bounds(p, length(physical_ribs))
        p["leading_edge.enabled"] && leading_edge_disabled_bays(p,length(physical_ribs))
        get(p,"supports.mode","root")=="custom" && validate_support_ribs(support_sets,length(physical_ribs))
        if p["leading_edge.enabled"]
            all(row["rib"]<=length(physical_ribs) for row in get(p,"leading_edge.rib_orientations",Any[]))||
                throw(ArgumentError("leading_edge.rib_orientations references a rib beyond the generated $(length(physical_ribs)) physical ribs"))
        end
    end
    if check_cases
        normalize_load_cases(p["loads.cases"])
        for spec in load_case_specs(p)[2:end]
            try
                validate_params(spec.params; check_cases = false)
            catch e
                throw(ArgumentError("load case $(spec.id) ($(spec.label)): " * sprint(showerror, e)))
            end
        end
    end
    return nothing
end

# ---------------------------------------------------------------------------
#  Writing the parameter set back out
# ---------------------------------------------------------------------------

function toml_string_literal(value::AbstractString)
    io = IOBuffer()
    TOML.print(io, Dict("value" => String(value)))
    return strip(split(String(take!(io)), '='; limit = 2)[2])
end

function toml_value(spec::ParamSpec, v)
    if spec.kind === :airfoilstations
        # Nested coordinate tables remain ordinary TOML data, not JSON strings.
        io=IOBuffer();TOML.print(io,Dict("stations"=>normalize_airfoil_stations(v)))
        return String(take!(io))
    elseif spec.kind === :panelproperties
        panel_literal(x) = x isa AbstractString ? toml_string_literal(x) : x isa AbstractDict ?
            "{"*join((string(k," = ",panel_literal(value)) for (k,value) in sort!(collect(x);by=first)),", ")*"}" : string(x)
        return "["*join(panel_literal.(normalize_panel_properties(v)),", ")*"]"
    elseif spec.kind === :stringerangles
        return "[" * join(string.(Float64.(v)), ", ") * "]"
    elseif spec.kind in (:engines, :enginethrust, :movablestructure, :movableattachments, :movablesurfaces, :loftstations, :loadcases, :planformpoints, :masterribs, :riborientations, :supportsets, :ribproperties, :sparproperties, :componentproperties, :materials, :materialallowables, :shellmaterials, :barmaterials)
        literal(x) = x isa AbstractString ? toml_string_literal(x) :
            x isa AbstractDict ? "{" * join((string(toml_string_literal(String(k)), " = ", literal(value)) for (k, value) in sort!(collect(x); by=first)), ", ") * "}" :
            x isa AbstractVector ? "[" * join(literal.(x), ", ") * "]" : string(x)
        return "[" * join(("{" * join((string(k, " = ", literal(v)) for (k, v) in sort!(collect(row); by = first)), ", ") * "}" for row in v), ", ") * "]"
    elseif spec.kind === :bool
        return v ? "true" : "false"
    elseif spec.kind === :int
        return string(Int(v))
    elseif spec.kind === :float
        return string(Float64(v))
    else
        return toml_string_literal(String(v))
    end
end

"""
    params_to_toml(p) -> String

Write the parameter set out as a TOML input file, preserving first-seen section
order and schema order within each section.
"""
function params_to_toml(p::AbstractDict)
    io = IOBuffer()
    println(io, "# =========================================================================")
    println(io, "#  Lifting surface torsion-box FE model generator - input file")
    println(io, "#  Written by JFEM-Boxer on ",
            Dates.format(Dates.now(), "yyyy-mm-dd HH:MM:SS"))
    println(io, "#  Units: SI  (m, N, kg, Pa)")
    println(io, "#  Axes:  x aft, y towards the tip, z up. Right-hand semi-span lifting surface.")
    println(io, "# =========================================================================")
    # UI schema groups may interleave keys from the same input section (for
    # example box geometry, then stringer controls, then box.stringer_pitch).
    # TOML forbids reopening a table, so collect each section before writing it.
    sections = unique(first(split(spec.key, '.'; limit=2)) for spec in SCHEMA)
    for section in sections
        println(io)
        println(io, "[", section, "]")
        for spec in SCHEMA
            sec, name = split(spec.key, '.'; limit = 2)
            sec == section || continue
            value = spec.kind === :planformpoints ? normalize_planform_points(p[spec.key], spec.key; nominal=point_nominal(p, spec.key)) : p[spec.key]
            if spec.kind === :airfoilstations
                # A table array changes TOML scope; emit it after scalar sections.
                continue
            end
            line = string(rpad(String(name), 22), "= ", toml_value(spec, value))
            comment = isempty(spec.unit) ? spec.help :
                      isempty(spec.help) ? spec.unit : string(spec.unit, ", ", spec.help)
            isempty(comment) || (line = string(rpad(line, 46), "  # ", comment))
            println(io, line)
        end
        if section=="assessment"&&!isempty(get(p,"assessment.migration_note",""))
            println(io,rpad("migration_note",22),"= ",toml_string_literal(String(p["assessment.migration_note"])))
        end
    end
    if !isempty(get(p,"airfoil.stations",Any[]))
        println(io)
        TOML.print(io,Dict("airfoil"=>Dict("stations"=>normalize_airfoil_stations(p["airfoil.stations"]))))
    end
    items = normalize_references(get(p, REFERENCE_METADATA_KEY, Any[]))
    if !isempty(items)
        println(io)
        TOML.print(io, Dict("references" => Dict("items" => items)))
    end
    view = Dict{String,Any}()
    plan_view = normalize_plan_view(get(p, PLAN_VIEW_METADATA_KEY, ""))
    drawings = normalize_drawings(get(p, DRAWINGS_METADATA_KEY, ""))
    isempty(plan_view) || (view["plan_view"] = plan_view)
    isempty(drawings) || (view["drawings"] = drawings)
    if !isempty(view)
        println(io)
        TOML.print(io, Dict("view" => view))
    end
    return String(take!(io))
end

"""
    schema_payload(p, input_path) -> Dict

The JSON payload the web app uses to build its parameter form. The schema is
sent as an ordered array so the browser can lay the form out without knowing
anything about the model.
"""
function schema_payload(p::AbstractDict, input_path::AbstractString)
    specs = Any[Dict{String,Any}(
        "key" => s.key, "label" => s.label, "kind" => String(s.kind),
        "group" => s.group, "unit" => s.unit, "help" => s.help,
        "choices" => s.choices) for s in SCHEMA]
    values = Dict{String,Any}(s.key => p[s.key] for s in SCHEMA)
    values[REFERENCE_METADATA_KEY] = deepcopy(get(p, REFERENCE_METADATA_KEY, Any[]))
    values[PLAN_VIEW_METADATA_KEY] = normalize_plan_view(get(p, PLAN_VIEW_METADATA_KEY, ""))
    values[DRAWINGS_METADATA_KEY] = normalize_drawings(get(p, DRAWINGS_METADATA_KEY, ""))
    haskey(p,"assessment.migration_note")&&(values["assessment.migration_note"]=String(p["assessment.migration_note"]))
    return Dict{String,Any}(
        "ok" => true,
        "input_file" => input_path,
        "units" => "SI (m, N, kg, Pa)",
        "schema" => specs,
        "material_presets" => report_alloy_presets(),
        "assessment_policy" => assessment_policy_payload(p),
        "values" => values,
    )
end
