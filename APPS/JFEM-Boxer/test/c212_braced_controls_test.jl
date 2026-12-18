# julia --project=. APPS/JFEM-Boxer/test/c212_braced_controls_test.jl [accepted.bdf ...]
module C212BracedControlsTests
using Test, LinearAlgebra, JSON
import WingFEGen as W
import OpenJFEM as N

function check_deck(m, path)
    deck=N.bdf_to_model(path)
    rigid=deck["RBE2s"]
    @test length(rigid)==18 # six hinges, six main-box stays and six movable stays
    @test length(deck["CBUSHs"])==3
    # A hinge may drive the outboard cap while depending on its own box tip.
    # Every eliminated component must still have a unique constraint.
    dependent=[(g,c) for r in values(rigid) for g in r["GM"] for c in digits(r["CM"])]
    for r in values(deck["RBE3s"])
        @test isempty(r["UM"])
        append!(dependent,[(r["REFGRID"],c) for c in digits(r["REFC"])])
    end
    for mpc in deck["MPCs"]
        first_term=first(mpc["TERMS"])
        push!(dependent,(first_term["G"],first_term["C"]))
    end
    @test allunique(dependent)
    gid(n)=m.node_ids[n]
    grid(n)=deck["GRIDs"][string(gid(n))]
    for a in m.movable_structure["attachments"]
        joint=rigid[string(a["joint_eid"])]
        @test joint["GN"]==gid(a["box_ref"])
        @test joint["GM"]==[gid(a["surface_ref"])]
        @test joint["CM"]==12356
        @test grid(a["box_ref"])["CD"]==grid(a["surface_ref"])["CD"]==a["cid"]
        @test deck["CORDs"][string(a["cid"])]["U"]≈a["axis"] atol=1e-8
        @test (gid(a["surface_ref"]),4) ∉ dependent
        for stay in a["lateral_stays"]
            card=rigid[string(stay["eid"])]
            @test card["CM"]==123
            @test card["GN"]==gid(stay["independent"])
            @test card["GM"]==[gid(stay["dependent"])]
        end
    end
end

@testset "C212 braced flap and aileron hinges" begin
    study=joinpath(@__DIR__,"..","examples","CASA_212","CASA_212.wingfem.json")
    p=first(W.normalize_params(JSON.parsefile(study)["parameters"]))
    cases=W.load_case_specs(p)
    @test [c.id for c in cases]==[1,2]
    @test [c.params["loads.maneuver_factor"] for c in cases]==[2.5,-1.]
    for c in cases
        @test c.params["loads.method"]=="vortex_lattice"
        @test c.params["loads.match_aircraft_lift"] && c.params["loads.structure_inertia"]
        @test c.params["loads.aircraft_mass"]==7300
        @test c.params["loads.fuel_percent"]==50
        @test c.params["loads.fuel_accel_z"]==-c.params["loads.maneuver_factor"]
        @test (c.params["aero.chord_panels"],c.params["aero.span_panels"])==(16,96)
    end
    m=W.build_model(p)
    @test W.all_checks_pass(m)
    @test sort([s["kind"] for s in p["movable_surfaces.items"]])==["aileron","flap","flap"]
    surfaces=m.movable_structure["surfaces"]
    joints=m.movable_structure["attachments"]
    @test length(surfaces)==3 && length(joints)==6
    point(n)=m.xyz[3n-2:3n]
    for s in surfaces
        hinges=filter(a->a["surface"]==s["name"],joints)
        @test length(hinges)==2
        @test count(a->a["actuator"],hinges)==1
        for a in hinges
            @test a["kind"]=="hinge" && a["fitting"]=="shell_lugs"
            @test length(a["lateral_stays"])==2
            box=only(filter(r->r["side"]=="main box",a["lateral_stays"]))
            stay=only(filter(r->r["side"]=="movable surface",a["lateral_stays"]))
            @test box["dependent"]==a["box_ref"]
            @test m.node_keys[box["independent"]]==(W.ni(m.grid),m.grid.ribs[a["rib"]+1],m.grid.nh)
            @test stay["independent"]==a["surface_ref"]
            @test stay["dependent"]==s["rib_sections"][a["master_rib_index"]+1]["front_upper"]
            # A unit rotation about the common hinge line must induce precisely
            # the rigid-arm translation at the cap, with no cross-body link.
            origin=first(hinges)["origin"]
            axis=first(hinges)["axis"]
            cap=point(stay["dependent"])
            tip=point(stay["independent"])
            @test norm(cross(axis,tip-origin))<1e-9
            @test cross(axis,cap-origin)≈cross(axis,cap-tip) atol=1e-9
        end
    end
    if isempty(ARGS)
        mktempdir() do dir
            path=joinpath(dir,"c212.bdf")
            W.write_reference(m,path;large_field=true)
            check_deck(m,path)
        end
    else
        # Also permit exact decks from a converged FE/VLM run.
        foreach(path->check_deck(m,path),ARGS)
    end
end
end
