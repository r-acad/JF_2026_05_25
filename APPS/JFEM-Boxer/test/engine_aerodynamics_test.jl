# julia --project=. --startup-file=no APPS/JFEM-Boxer/test/engine_aerodynamics_test.jl
using Test, LinearAlgebra, WingFEGen
const W = WingFEGen

function engine_aero_fixture()
    p=W.default_params()
    merge!(p,Dict{String,Any}(
        "planform.area"=>8., "planform.aspect_ratio"=>8., "planform.taper_ratio"=>1.,
        "planform.sweep"=>0., "planform.dihedral"=>0., "planform.twist_tip"=>0.,
        "airfoil.root"=>"NACA0012", "airfoil.tip"=>"NACA0012", "movable_surfaces.items"=>Any[],
        "engines.items"=>Any[Dict("name"=>"Pod","x"=>.25,"y"=>1.75,"z"=>-.6,
            "length"=>1.2,"aerodynamic_diameter"=>.45)],
        "loads.method"=>"vortex_lattice", "loads.match_aircraft_lift"=>false, "loads.load_factor"=>1.,
        "aero.chord_panels"=>4, "aero.span_panels"=>8, "aero.alpha"=>4., "aero.speed"=>30.))
end

@testset "Open octagonal engine geometry and compatibility" begin
    p=engine_aero_fixture();w=W.make_wing(p);engines=p["engines.items"]
    e=only(engines);tube=only(W.engine_aerodynamic_patches(w,engines,4))
    @test size(tube.grid)==(3,5,9)
    @test tube.grid[:,:,1]==tube.grid[:,:,9]
    @test extrema(tube.grid[1,:,:])==(.25-.6,.25+.6)
    for j in 1:8
        @test norm(tube.grid[:,1,j]-tube.grid[:,1,mod1(j+4,8)]) ≈ .45
        for metric in tube.metrics[:,j]
            @test dot(collect(metric.normal),collect(metric.corners[1].-tube.engine_center))>0
        end
    end
    @test sum(m.area for m in tube.metrics) ≈ 8*1.2*.45*sind(22.5)
    @test_throws ArgumentError W.engine_aerodynamic_patches(w,[merge(e,Dict("y"=>.05))],4)
    for invalid in (-.1,Inf,NaN,true)
        @test_throws ArgumentError W.normalize_engines([merge(e,Dict("aerodynamic_diameter"=>invalid))])
    end
    @test isempty(W.engine_aerodynamic_patches(w,[merge(e,Dict("enabled"=>false))],4))
    @test_throws ArgumentError W.solve_vlm(w,merge(p,Dict("engines.items"=>[merge(e,Dict("z"=>0.))])))
    bare=W.solve_vlm(w,merge(p,Dict("engines.items"=>Any[])))
    legacy=deepcopy(p);delete!(only(legacy["engines.items"]),"aerodynamic_diameter")
    @test W.solve_vlm(w,legacy).panels==bare.panels
    coupled=W.solve_vlm(w,p)
    @test coupled.summary["engine_panels"]==32
    @test length(coupled.panels)==length(bare.panels)+32
    @test isfinite(coupled.summary["CDi"])
    @test any(a.force!=b.force for (a,b) in zip(bare.panels,coupled.panels))
    matched=merge(p,Dict("loads.aircraft_mass"=>2*coupled.summary["lift_N"]/9.80665,
        "loads.match_aircraft_lift"=>true,"loads.maneuver_factor"=>1.,"loads.load_factor"=>-2.,"aero.alpha"=>2.))
    trimmed=W.solve_vlm(w,matched)
    @test trimmed.summary["alpha_deg"] ≈ 4. atol=1e-4
    for key in ("force_N","moment_Nm")
        @test only(trimmed.summary["engine_loads"])[key] ≈ -2 .* only(coupled.summary["engine_loads"])[key] rtol=1e-4
    end
end

@testset "Full-wing engine loads, sideslip and dynamic pressure" begin
    p=engine_aero_fixture()
    raw=Dict{String,Any}("chord_spacing"=>"uniform","derivatives"=>false,"chord_panels"=>4,"span_panels"=>8,
        "control_chord_panels"=>1,"alpha"=>4.,"speed"=>30.,"atmosphere"=>"manual","density"=>1.225,
        "speed_of_sound"=>340.,"compressibility"=>"incompressible","reference"=>[.4,.15,-.1])
    run(extra...)=only(W.run_aerodynamic_study(p,merge(raw,Dict(extra)))["cases"])
    c=run()
    @test c["engine_panels"]==64
    @test count(r->haskey(r,"engine_name"),c["panels"])==64
    @test all(s->s["width_m"]>0,c["strips"])
    right,left=c["engine_loads"]
    @test right["force_N"] ≈ left["force_N"].*[1,-1,1]
    @test right["moment_Nm"] ≈ left["moment_Nm"].*[-1,1,-1]
    @test right["force_N"][3]>0
    @test sum(s["force_per_m"].*s["width_m"] for s in c["strips"])+
        sum(e["force_N"] for e in c["engine_loads"]) ≈ c["force_N"]
    @test sum(s["moment_per_m"].*s["width_m"] for s in c["strips"])+
        sum(e["moment_Nm"]+cross(e["center_m"]-c["reference"],e["force_N"]) for e in c["engine_loads"]) ≈ c["moment_Nm"]
    @test norm(first(run("alpha"=>0.)["engine_loads"])["force_N"])<1e-10
    @test first(run("beta"=>3.)["engine_loads"])["force_N"][2]<0
    fast=first(run("speed"=>60.)["engine_loads"])
    for key in ("force_N","moment_Nm")
        @test fast[key] ≈ 4 .* right[key]
    end
end

function engine_mount_fixture()
    merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>2.,"planform.aspect_ratio"=>2.,"planform.taper_ratio"=>.8,
        "airfoil.root"=>"NACA2412","airfoil.tip"=>"NACA2412",
        "planform.sweep"=>12.,"planform.dihedral"=>3.,"planform.twist_tip"=>-2.,
        "box.rib_pitch"=>.25,"box.stringer_pitch"=>.2,"mesh.elements_between_ribs"=>2,
        "mesh.elements_spar_height"=>2,"mesh.aero_chord_points"=>9,"airfoil.n_points"=>31,
        "loads.match_aircraft_lift"=>false,"loads.method"=>"vortex_lattice","aero.alpha"=>4.,
        "aero.chord_panels"=>4,"aero.span_panels"=>8,"aero.speed"=>30.,"loads.torque_y"=>0.,
        "loads.load_factor"=>1.5,"loads.structure_inertia"=>true,"loads.fuel_accel_z"=>-1.,"fuel.enabled"=>false,
        "loads.cases"=>Any[],"output.solution"=>"101",
        "engines.items"=>Any[
            Dict("name"=>"Inner","x"=>.1,"y"=>.45,"z"=>-.5,"aerodynamic_diameter"=>.22,
                "mass"=>25.,"length"=>.6,"front_rib"=>2,"aft_rib"=>3,"aft_xc"=>.55),
            Dict("name"=>"Outer","x"=>.2,"y"=>.7,"z"=>-.7,"aerodynamic_diameter"=>.22,
                "mass"=>30.,"length"=>.6,"front_rib"=>3,"aft_rib"=>3,"aft_xc"=>.6)],
        "loads.engine_thrust"=>Any[Dict("engine"=>"Inner","thrust_n"=>400.),Dict("engine"=>"Outer","thrust_n"=>250.)]))
end

@testset "Tube loads reach each CG once alongside fixed thrust and inertia" begin
    m=W.build_model(first(W.normalize_params(engine_mount_fixture())))
    loads=W.aerodynamic_loads(m);payload=W.load_payload(loads;model=m)
    @test loads.summary["force_error_N"]<1e-10
    @test loads.summary["moment_error_Nm"]<1e-10
    @test loads.summary["engine_panels"]==64
    applied=W.routed_applied_loads(m,loads)
    @test applied.diagnostics["terminal_aerodynamic"]["decomposition_error_Nm"]<1e-10
    plots=W.spanwise_load_data(m,loads)
    for key in ("shear_z_N","bending_x_Nm","torque_y_Nm")
        @test first(plots["components"]["aerodynamic"][key]) ≈ first(plots["fe_resultants"]["aerodynamic"][key])
    end
    @test all(>(0.),plots["distribution"]["strip_width_m"])
    io=IOBuffer();W.write_deck(IOContext(io,:full_precision=>true),m)
    cards=split.(split(String(take!(io)),'\n'),',')
    for engine in W.engine_records(m)
        name=engine["name"];gid=m.node_ids[engine["cg_node"]];cg=collect(engine["center_of_gravity_m"])
        ids=findall(p->get(p,:engine_name,nothing)==name,loads.panels)
        @test length(ids)==32
        F,M=W.load_resultant(loads.panels[ids])
        moment=collect(M)-cross(cg,collect(F))
        @test norm(moment)>0
        point=only(filter(s->s.gid==gid,loads.stations))
        @test collect(point.position) ≈ cg
        @test collect(point.force) ≈ collect(F)
        @test collect(point.moment) ≈ moment
        for i in ids
            @test only(payload["vlm"]["load_bindings"][i])["gid"]==gid
            @test all(b->only(b)["gid"]==gid,payload["vlm"]["vertex_bindings"][4i-3:4i])
        end
        fixed=only(filter(s->s.gid==gid,W.engine_applied_loads(m)))
        @test !iszero(fixed.inertia_force[3]) && !iszero(fixed.thrust_force[1])
        vectors(kind)=[parse.(Float64,c[6:8]).*parse(Float64,c[5]) for c in cards if c[1]==kind && c[3]==string(gid)]
        @test length(vectors("FORCE"))==2
        @test sum(vectors("FORCE")) ≈ collect(F)+collect(fixed.force)
        @test only(vectors("MOMENT")) ≈ moment
    end
end
