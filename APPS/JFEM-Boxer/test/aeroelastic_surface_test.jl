# julia --project=. --startup-file=no APPS/JFEM-Boxer/test/aeroelastic_surface_test.jl
module AeroelasticSurfaceTests

using Test, WingFEGen, JSON
const W = WingFEGen

function small_wing()
    p = merge(W.default_params(), Dict{String,Any}(
        "planform.area"=>2., "planform.aspect_ratio"=>2., "planform.taper_ratio"=>.8,
        "box.rib_pitch"=>.25, "box.stringer_pitch"=>.2, "mesh.elements_between_ribs"=>1,
        "mesh.elements_spar_height"=>1, "mesh.aero_chord_points"=>17, "airfoil.n_points"=>31,
        "loads.match_aircraft_lift"=>false, "loads.method"=>"vortex_lattice",
        "loads.load_factor"=>1.25, "loads.torque_y"=>12.,
        "aero.chord_panels"=>4, "aero.span_panels"=>8, "aero.alpha"=>4., "aero.speed"=>30.,
        "fuel.enabled"=>false, "loads.cases"=>Any[], "output.solution"=>"101"))
    W.build_model(first(W.normalize_params(p)))
end

function balance(m, surface, loads)
    f, t = W.load_resultant(loads.panels)
    force, moment = W.load_resultant(loads.stations)
    torque = m.params["loads.load_factor"] * m.params["loads.torque_y"]
    @test collect(force) ≈ collect(f) atol=1e-9
    @test collect(moment) ≈ collect(t) + [0.,torque,0.] atol=1e-9
    @test loads.summary["force_error_N"] < 1e-9
    @test loads.summary["moment_error_Nm"] < 1e-9
    @test all(s.position == Tuple(m.xyz[3s.node_index-2:3s.node_index]) for s in loads.stations)
    # The vector uses reference order, independently of load table order.
    ordered = W.aeroelastic_station_vector(surface, loads)
    reversed = W.aeroelastic_station_vector(surface, (;stations=reverse(loads.stations)))
    @test ordered == reversed
    @test vec(sum(reshape(ordered,6,:),dims=2))[1:3] ≈ collect(f) atol=1e-9
end

@testset "Elastic VLM surface and conservative station loads" begin
    m = small_wing()
    s = W.aeroelastic_surface(m)
    @test allunique(s.refs)
    @test any(s.moving)
    grid = copy(s.mesh.grid)
    q = zeros(6length(s.refs))
    rigid = W.compute_aerodynamic_loads(m)
    base = W.aeroelastic_loads(m,s,q)
    @test W.aeroelastic_station_vector(s,base) ≈ W.aeroelastic_station_vector(s,rigid) rtol=1e-12
    @test getproperty.(base.panels,:pressure) ≈ getproperty.(rigid.panels,:pressure)
    balance(m,s,base)

    for (i,node) in enumerate(s.refs)
        eta = (m.xyz[3node-1] - m.wing.root_ref_y) / m.wing.semispan
        q[6i-3] = 0.015eta^2
        q[6i-1] = 0.01eta
    end
    deformed = W.aeroelastic_loads(m,s,q)
    balance(m,s,deformed)
    @test !isapprox(deformed.summary["lift_N"],base.summary["lift_N"]; rtol=1e-4)
    @test deformed.panels[end].normal != base.panels[end].normal
    @test deformed.summary["incidence_tip_deg"] > base.summary["incidence_tip_deg"]
    @test s.mesh.grid == grid
    @test W.aeroelastic_loads(m,s,zero(q)).panels == base.panels
    @test_throws DimensionMismatch W.aeroelastic_loads(m,s,q[2:end])
    @test_throws ArgumentError W.aeroelastic_loads(m,s,fill(NaN,length(q)))
    folded = zero(q)
    folded[end-4] = -2 * m.wing.semispan
    @test_throws "Relative spanwise motion" W.aeroelastic_loads(m,s,folded)
    # A flat but heavily compressed grid must still be flagged. No automatic
    # rescaling or remeshing is allowed during a fixed-topology derivative.
    compressed=copy(grid)
    compressed[2,:,:].*=0.05
    diagnostic=Dict{String,Any}("alpha_deg"=>0.)
    W.aeroelastic_incidence!(diagnostic,m.wing,s.mesh,(;grid=compressed))
    @test diagnostic["minimum_span_spacing_ratio"]≈0.05
    @test any(w->occursin("original span spacing",w),diagnostic["warnings"])

    target = base.summary["lift_N"] / m.params["loads.load_factor"]
    m.params["loads.match_aircraft_lift"] = true
    m.params["loads.aircraft_mass"] = 2target / W.AIRCRAFT_LIFT_GRAVITY
    m.params["loads.maneuver_factor"] = 1.
    matched = W.aeroelastic_loads(m,s,q; lift_rtol=1e-10, lift_atol=1e-8)
    @test matched.summary["lift_N"] ≈ base.summary["lift_N"] rtol=1e-10
    @test matched.summary["lift_matching"]["iterations"] > 1
    @test abs(matched.summary["lift_matching"]["residual_N"]) <= max(1e-8,1e-10target)
    @test !isapprox(matched.summary["alpha_deg"],base.summary["alpha_deg"]; atol=1e-4)
    @test m.params["aero.alpha"] == 4.
    balance(m,s,matched)
end

@testset "C212 control ownership and trimmed deformation on a coarse VLM grid" begin
    p = JSON.parsefile(joinpath(@__DIR__, "..", "examples", "CASA_212", "CASA_212.wingfem.json"))["parameters"]
    p["aero.chord_panels"] = 4
    p["aero.span_panels"] = 12
    m = W.build_model(first(W.normalize_params(p)))
    s = W.aeroelastic_surface(m)
    q = zeros(6length(s.refs))
    rigid = W.compute_aerodynamic_loads(m)
    base = W.aeroelastic_loads(m,s,q)
    @test W.aeroelastic_station_vector(s,base) ≈ W.aeroelastic_station_vector(s,rigid) rtol=1e-12
    balance(m,s,base)
    for (i,node) in enumerate(s.refs)
        eta = (m.xyz[3node-1] - m.wing.root_ref_y) / m.wing.semispan
        q[6i-3] = 0.05eta^2
        q[6i-1] = 0.01eta
    end
    updated = W.aeroelastic_loads(m,s,q; lift_rtol=1e-10, lift_atol=1e-8)
    balance(m,s,updated)
    @test updated.summary["lift_N"] ≈ W.aircraft_half_lift(m.params) * m.params["loads.load_factor"] rtol=1e-10
    @test !isapprox(W.aeroelastic_station_vector(s,updated),W.aeroelastic_station_vector(s,rigid);rtol=1e-4)
    control = Set(r.ref for r in W.aerodynamic_references(m) if r.target_kind == "control_rbe3")
    @test any(st.node_index in control && !all(iszero, st.force) for st in updated.stations)
    # Moving a load-only reference cannot change the pressure distribution.
    q2 = copy(q)
    for i in findall(!, s.moving)
        q2[6i-3] += 0.1
    end
    @test W.aeroelastic_mesh(m,s,q2).grid == W.aeroelastic_mesh(m,s,q).grid
end
end
