# Static coupling uses the same symmetric VLM and structural load paths as
# generated FE decks. Build the material surface once per case. Each update
# starts from this surface, never from the preceding deformed coordinates.

"""Reference lattice and FE GRID indices in the order used by the coupling vectors."""
function aeroelastic_surface(m::Model)
    m.params["loads.method"] == "vortex_lattice" ||
        throw(ArgumentError("Static aeroelasticity requires vortex-lattice loading for this case."))
    isempty(m.rbe3) && throw(ArgumentError("Static aeroelasticity requires external-load RBE3 references."))
    mesh = vlm_mesh(m.wing, Int(m.params["aero.chord_panels"]), Int(m.params["aero.span_panels"]))
    routing = aerodynamic_routing(m)
    refs = unique([r.ref for r in routing.refs])
    by_node = Dict(node => i for (i, node) in enumerate(refs))
    points = vec([Tuple(mesh.grid[:,i,j]) for i in axes(mesh.grid,2), j in axes(mesh.grid,3)])
    # VortexLattice reports each wing wrench at the midpoint of the top
    # quarter-chord segment. Keep that material point for ownership queries.
    centers = map(vec(mesh.metrics)) do metric
        a, b, c, d = metric.corners
        0.375 .* (a .+ d) .+ 0.125 .* (b .+ c)
    end
    # Include every force recipient in refs, even a fixed engine patch whose
    # load changes through interference. Only these slots move wing vertices.
    moving = falses(length(refs))
    for point in points, (j, weight) in aerodynamic_target_weights(routing, point)
        iszero(weight) || (moving[by_node[routing.refs[j].ref]] = true)
    end
    return (; refs, mesh, points, centers, by_node, moving)
end

function aeroelastic_mesh(m, surface, q)
    length(q) == 6length(surface.refs) ||
        throw(DimensionMismatch("Expected six BASIC displacement and rotation components per aerodynamic reference."))
    all(isfinite, q) || throw(ArgumentError("The aeroelastic displacement vector contains non-finite values."))
    all(iszero, q) && return surface.mesh
    translations = zeros(length(m.xyz))
    rotations = zeros(length(m.xyz))
    for (i, node) in enumerate(surface.refs)
        translations[3node-2:3node] .= @view q[6i-5:6i-3]
        rotations[3node-2:3node] .= @view q[6i-2:6i]
    end
    # u + theta × r with the original component, interpolation weights and arm.
    offsets = aerodynamic_point_displacements(m, surface.points, translations, rotations)
    grid = copy(surface.mesh.grid)
    for (k, offset) in enumerate(offsets)
        grid[3k-2:3k] .+= offset
    end
    metrics = validate_vlm_grid(grid; reference=surface.mesh)
    for (metric, original) in zip(metrics, surface.mesh.metrics)
        sum(metric.normal .* original.normal) > 0 ||
            throw(ArgumentError("The deformed VLM mesh reverses a panel normal. Check the deflection and the structural supports."))
    end
    return merge(surface.mesh, (; grid, metrics))
end

# The rigid VLM warnings use the authored twist. Add the elastic rotation of
# each leading-to-trailing chord in the incidence plane before reporting it.
function aeroelastic_incidence!(summary, wing, reference, mesh)
    angle(g,j) = atand(g[3,1,j]-g[3,end,j], g[1,end,j]-g[1,1,j])
    angles = [rad2deg(twist(wing,eta)) + (angle(mesh.grid,j)-angle(reference.grid,j))
              for (j,eta) in enumerate(reference.etas)]
    incidence = angles .+ summary["alpha_deg"]
    summary["incidence_root_deg"] = first(incidence)
    summary["incidence_tip_deg"] = last(incidence)
    summary["max_strip_twist_deg"] = maximum(abs, diff(angles))
    peak = maximum(abs, incidence)
    summary["validity"] = peak > 12 ? "high_incidence_extrapolation" : "attached_flow_assumed"
    summary["warnings"] = peak > 12 ?
        [@sprintf("Maximum absolute local incidence on the elastic wing is %.2f degrees. VLM assumes attached flow and cannot predict stall.",peak)] : String[]
    # A strip can remain nearly planar even as an attachment allows two
    # span rows to approach each other. Compare each edge with its own
    # material length so the intended cosine spacing at the tip is harmless.
    spacing(g)=diff(view(g,2,:,:);dims=2)
    original=spacing(reference.grid)
    current=spacing(mesh.grid)
    retained,index=findmin(current./original)
    summary["minimum_span_spacing_ratio"]=retained
    if retained<0.1
        i,j=Tuple(index)
        push!(summary["warnings"],@sprintf(
            "VLM rows %d and %d at %.2f%% chord retain only %.2f%% of their original span spacing (%.3f mm of %.3f mm). Review lateral motion, attachments and mesh sensitivity before using these loads.",
            j,j+1,100*reference.xcs[i],100*retained,1000*current[index],1000*original[index]))
    end
    summary
end

"""Recompute the aerodynamic wrench at every reference, including lift trim when enabled.

The wing is a continuous sheet with small-rotation FE kinematics. Control regions
follow their structural references. The FE load solver does not open hinge gaps
or apply an independent control command. Enabled engine sheets retain their
original geometry but participate in every circulation solve.
"""
function aeroelastic_loads(m::Model, surface, q::AbstractVector; lift_rtol=1e-8, lift_atol=1e-6)
    mesh = aeroelastic_mesh(m, surface, q)
    solution = if aircraft_lift_matching(m.params)
        solve_vlm_aircraft_lift(m.wing, m.params; aerodynamic_mesh=mesh, lift_rtol, lift_atol)
    else
        solve_vlm(m.wing, m.params; aerodynamic_mesh=mesh)
    end
    panels = solution.panels
    # Shift the wrench to the material point before using the established
    # component and span interpolation. The downstream reference arm then
    # gives (x_deformed - r_reference) × F exactly once. Keep the actual
    # deformed points in the returned panels for pressure display and balance.
    material = map(eachindex(panels)) do i
        panel = panels[i]
        is_engine_panel(panel) && return panel
        point = surface.centers[i]
        eta = (point[2] - m.wing.root_ref_y) / m.wing.semispan
        moment = panel.moment .+ cross3(panel.position .- point, panel.force)
        merge(panel, (; position=point, eta, moment))
    end
    stations = add_prescribed_torque(m, transfer_aero_loads(m, material))
    torque = Float64(get(m.params, "loads.torque_y", 0.)) * m.params["loads.load_factor"]
    force, moment = load_resultant(stations)
    source_force, source_moment = load_resultant(panels)
    summary = solution.summary
    mesh === surface.mesh || aeroelastic_incidence!(summary, m.wing, surface.mesh, mesh)
    summary["force_error_N"] = norm3(force .- source_force)
    summary["moment_error_Nm"] = norm3(moment .- source_moment .- (0., torque, 0.))
    summary["moment_Nm"] = collect(moment)
    summary["prescribed_torque_y_Nm"] = torque
    summary["transfer"] = "Panel resultants retain their original structural ownership. Moments include the deformed force arm to the reference GRID."
    summary["control_loading_note"] = "Controls follow their FE references on the common camber sheet. Separate prescribed hinge motion and open hinge gaps are excluded."
    summary["limitations"] = "Symmetric steady attached flow with a straight wake through Mach 0.5. Wing motion uses small rotations. Engine geometry is fixed. No stall, viscous drag or unsteady effects."
    if summary["max_panel_warp_deg"] > VLM_MAX_PANEL_WARP_DEG ||
            summary["max_control_normal_error_deg"] > VLM_MAX_CONTROL_NORMAL_ERROR_DEG
        push!(summary["warnings"], "Elastic deformation exceeds the reference VLM mesh quality targets. Check the panel warp and repeat with a finer lattice.")
    end
    return (; panels, stations, summary)
end

"""Stack BASIC station forces and moments in the same order as the coupling DOFs.

Includes prescribed torque. The FE deck separately supplies thrust, weights
and inertia. Their design derivatives are outside the aerodynamic update.
"""
function aeroelastic_station_vector(surface, loads)
    values = zeros(6length(surface.refs))
    for s in loads.stations
        i = surface.by_node[s.node_index]
        values[6i-5:6i-3] .+= s.force
        values[6i-2:6i] .+= s.moment
    end
    return values
end
