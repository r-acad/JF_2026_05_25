using Test, WingFEGen, OpenJFEM, JSON
const W = WingFEGen

@testset "Aircraft mass and load-factor lift matching" begin
    p = W.default_params()
    p["loads.structure_inertia"] = false
    p["loads.fuel_accel_z"] = 0.0
    p["loads.aircraft_mass"] = 7450.0
    p["loads.maneuver_factor"] = 3.0
    p["loads.load_factor"] = 1.5
    p["loads.lift_total"] = 1234.0
    p["box.end_eta"] = 0.8
    p["loads.distribution"] = "schrenk"
    @test p["loads.match_aircraft_lift"]
    @test !first(W.normalize_params(Dict("loads.lift_total"=>1234.0)))["loads.match_aircraft_lift"]
    p["loads.match_aircraft_lift"] = false
    @test W.effective_prescribed_lift(p) == 1234.0
    p["loads.match_aircraft_lift"] = true
    target = 0.5 * 7450.0 * 3.0 * 9.80665
    @test isapprox(W.effective_prescribed_lift(p), target)
    m = W.build_model(p)
    loads = W.aerodynamic_loads(m)
    @test loads.summary["lift_N"] ≈ target * 1.5
    @test sum(s.force[3] for s in loads.stations) ≈ target * 1.5
    @test isapprox(loads.summary["lift_matching"]["target_unscaled_half_lift_N"], target)
    plots = W.spanwise_load_data(m, loads)
    @test plots["distribution"]["total_lift_N"] ≈ target * 1.5
    # Outboard loading and its moment arm scale consistently with the match.
    moment = W.analytic_outboard_couple(m)
    m.params["loads.match_aircraft_lift"] = false
    m.params["loads.lift_total"] = target
    @test all(isapprox.(moment, W.analytic_outboard_couple(m); rtol=1e-12))
    @test W.aerodynamic_loads(m).summary["lift_matching"]["enabled"] == false
    m.params["loads.lift_total"] = 1234.0
    @test W.aerodynamic_loads(m).summary["lift_N"] ≈ 1234.0 * 1.5

    p["loads.cases"] = [Dict("id"=>2,"label"=>"Negative maneuver", "maneuver_factor"=>-1.0),
        Dict("id"=>3,"label"=>"Entered flight condition", "match_aircraft_lift"=>false,"lift_total"=>2222.0)]
    m = W.build_model(p)
    cases = W.case_loads(m)
    @test cases[1].loads.summary["lift_N"] ≈ target * 1.5
    @test cases[2].loads.summary["lift_N"] ≈ -7450.0 * 9.80665 / 2 * 1.5
    @test cases[3].loads.summary["lift_N"] ≈ 2222.0 * 1.5
    deck = IOBuffer(); W.write_deck(deck,m)
    @test occursin("Aircraft lift match: complete mass",String(take!(deck)))
    normalized, unknown = W.normalize_params(Dict("loads.match_aircraft_lift"=>true,
        "loads.aircraft_mass"=>7450.0,"loads.maneuver_factor"=>3.0,"loads.cases"=>p["loads.cases"]))
    @test isempty(unknown)
    @test normalized["loads.cases"][2]["match_aircraft_lift"] == false
    for (key,value) in (("loads.aircraft_mass",0.0),("loads.aircraft_mass",Inf),("loads.maneuver_factor",NaN))
        bad=deepcopy(p);bad[key]=value
        @test_throws ArgumentError W.validate_params(bad)
    end
end

@testset "VLM incidence solves the requested aircraft lift" begin
    p = W.default_params()
    p["loads.method"] = "vortex_lattice"
    p["loads.load_factor"] = 1.0
    p["loads.structure_inertia"] = false
    p["loads.fuel_accel_z"] = 0.0
    p["loads.match_aircraft_lift"] = false
    p["aero.alpha"] = 5.0
    p["aero.span_panels"] = 4
    p["aero.chord_panels"] = 2
    w = W.make_wing(p)
    baseline = W.solve_vlm(w,p)
    target = baseline.summary["lift_N"]
    p["loads.aircraft_mass"] = 2target/9.80665
    p["loads.maneuver_factor"] = 1.0
    p["loads.match_aircraft_lift"] = true
    p["aero.alpha"] = -2.0
    p["loads.load_factor"] = 1.5
    solution = W.solve_vlm(w,p)
    @test solution.summary["lift_N"] ≈ 1.5target rtol=1e-8
    @test solution.summary["alpha_deg"] ≈ 5.0 atol=1e-6
    @test p["aero.alpha"] == -2.0 # trim never mutates the entered flight condition
    @test solution.summary["lift_matching"]["iterations"] > 1
    @test solution.summary["lift_matching"]["target_unscaled_half_lift_N"] ≈ target
    @test all(isapprox.(solution.panels[1].force, 1.5.*baseline.panels[1].force;rtol=1e-7))
    @test solution.summary["CL"] ≈ baseline.summary["CL"] rtol=1e-8
    m = W.build_model(p);loads=W.aerodynamic_loads(m)
    plots = W.spanwise_load_data(m,loads)
    @test plots["distribution"]["total_lift_N"] ≈ 1.5target rtol=1e-8
    balance=W.routed_applied_loads(m,loads).diagnostics["vertical_balance"]
    @test balance["lift_axis"]=="wind"
    @test balance["full_aircraft_lift_N"] ≈ 3target rtol=1e-8
    @test balance["half_wing_aero_Fz_N"] ≈ loads.summary["force_N"][3]
    @test !isapprox(balance["half_wing_aero_Fz_N"],loads.summary["lift_N"];rtol=1e-4)
    @test balance["net_Fz_N"] ≈ plots["applied_force_N"][3]
    @test loads.summary["force_error_N"] < 1e-7
    @test loads.summary["moment_error_Nm"] < 1e-7
    p["loads.match_aircraft_lift"] = false
    supplied = W.solve_vlm(w,p)
    @test supplied.summary["alpha_deg"] == -2.0
    @test !isapprox(supplied.summary["lift_N"],solution.summary["lift_N"];rtol=0.1)
    p["loads.match_aircraft_lift"] = true
    p["loads.maneuver_factor"] = -1.0
    negative = W.solve_vlm(w,p)
    @test negative.summary["lift_N"] ≈ -1.5target rtol=1e-8
    p["loads.aircraft_mass"] = 1e10
    @test_throws ArgumentError W.solve_vlm(w,p)
end

@testset "Matched LIMIT lift, written forces and root support reaction" begin
    p=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>2.0,"planform.aspect_ratio"=>2.0,"box.rib_pitch"=>0.25,
        "box.stringer_pitch"=>0.2,"mesh.elements_between_ribs"=>2,"mesh.elements_spar_height"=>2,
        "mesh.aero_chord_points"=>9,"airfoil.n_points"=>31,"loads.method"=>"analytic",
        "loads.aircraft_mass"=>1000.0,"loads.maneuver_factor"=>2.5,"loads.load_factor"=>1.0,
        "fuel.enabled"=>true,"loads.fuel_percent"=>60.0,"output.solution"=>"101",
        "engines.items"=>[merge(W.ENGINE_DEFAULTS,Dict("name"=>"Engine","x"=>0.1,"y"=>0.45,
            "z"=>-0.5,"mass"=>25.0,"length"=>0.6,"front_rib"=>2,"aft_rib"=>3,"aft_xc"=>0.55))]))
    m=W.build_model(first(W.normalize_params(p)))
    loads=W.aerodynamic_loads(m)
    balance=W.routed_applied_loads(m,loads).diagnostics["vertical_balance"]
    ng=2.5*9.80665
    @test balance["full_aircraft_target_N"] ≈ 1000ng
    @test balance["full_aircraft_lift_N"] ≈ 1000ng
    @test balance["half_wing_aero_Fz_N"] ≈ 500ng
    dry=sum(source.mass for source in W.structural_mass_sources(m))
    fuel=W.fuel_mass_state(m)["mass_kg"]
    @test dry>0 && fuel>0
    @test balance["structure_Fz_N"] ≈ -dry*ng
    @test balance["fuel_Fz_N"] ≈ -fuel*ng
    @test balance["engine_Fz_N"] ≈ -25ng
    expected=(500-dry-fuel-25)*ng
    @test balance["net_Fz_N"] ≈ expected
    plots=W.spanwise_load_data(m,loads)
    @test first(plots["resultants"]["shear_z_N"]) ≈ expected
    @test first(plots["fe_resultants"]["total"]["shear_z_N"]) ≈ expected

    out=isempty(ARGS) ? mktempdir() : mkpath(abspath(only(ARGS)))
    deck=joinpath(out,"matched_lift_root.bdf")
    open(deck,"w") do io
        W.write_deck(IOContext(io,:full_precision=>true),m)
    end
    parsed=OpenJFEM.bdf_to_model(deck)
    written=sum(Float64(card["Mag"])*card["Dir"][3] for card in parsed["FORCEs"] if card["SID"]==1)
    @test written ≈ expected rtol=1e-6
    solved=only(OpenJFEM.solve_model(parsed)["subcases"])
    @test !isempty(solved["spc_forces"])
    root_grids=Set(m.node_ids[m.spc])
    reaction=sum(row["t3"] for row in solved["spc_forces"] if row["grid_id"] in root_grids)
    @test reaction ≈ -expected rtol=1e-6
    if !isempty(ARGS)
        write(joinpath(out,"root_balance.json"),JSON.json(merge(balance,Dict(
            "dry_mass_kg"=>dry,"fuel_mass_kg"=>fuel,"engine_mass_kg"=>25.0,
            "written_FORCE_Fz_N"=>written,"SOL101_support_reaction_Fz_N"=>reaction,"closure_N"=>reaction+expected))))
    end

    # Fuel state and maneuver sign may vary independently between cases.
    m.params["loads.cases"]=[Dict("id"=>2,"fuel_percent"=>0.0),
        Dict("id"=>3,"fuel_percent"=>60.0,"maneuver_factor"=>-2.5),
        Dict("id"=>4,"load_factor"=>0.0)]
    cases=W.case_loads(m)
    function case_balance(c)
        W.routed_applied_loads(m,c.loads;params=c.params).diagnostics["vertical_balance"]
    end
    empty_tank,negative,zero_scale=case_balance.(cases[2:4])
    @test empty_tank["full_aircraft_lift_N"] ≈ balance["full_aircraft_lift_N"]
    @test empty_tank["fuel_Fz_N"] == 0
    @test empty_tank["net_Fz_N"] ≈ expected+fuel*ng
    @test negative["full_aircraft_lift_N"] ≈ -1000ng
    @test negative["net_Fz_N"] ≈ -expected
    @test zero_scale["full_aircraft_lift_N"] == zero_scale["net_Fz_N"] == 0
end
