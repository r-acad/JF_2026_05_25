# julia --project=. APPS/JFEM-Boxer/test/response_optimization_test.jl [output-dir]
using Test
import OpenJFEM
if !isdefined(@__MODULE__,:W)
    include(joinpath(@__DIR__,"..","src","WingFEGen.jl"))
    const W=WingFEGen
end
if !isdefined(@__MODULE__,:N)
    const N=OpenJFEM
end
function test_model()
    p=W.default_params()
    merge!(p,Dict("planform.area"=>2.,"planform.aspect_ratio"=>2.,"planform.taper_ratio"=>.8,
        "planform.dihedral"=>3.,"planform.twist_tip"=>-4.,"box.end_eta"=>1.,"box.rib_pitch"=>.5,
        "box.stringer_pitch"=>.15,"mesh.elements_between_ribs"=>1,"mesh.elements_spar_height"=>1,
        "aero.enabled"=>false,"fuel.enabled"=>false,"loads.structure_inertia"=>false,
        "loads.match_aircraft_lift"=>false,"loads.lift_total"=>7000.,"loads.torque_y"=>0.,"loads.follower_forces"=>false,
        "loads.cases"=>Any[Dict("id"=>8,"label"=>"Pull up","lift_total"=>14000.)],
        "output.solution"=>"101","nonlinear.load_steps"=>4,"nonlinear.max_iterations"=>100,
        "nonlinear.displacement_tolerance"=>1e-10,"nonlinear.residual_tolerance"=>1e-10))
    W.build_model(p)
end

function test_response_optimization(out)
    m=test_model()
    signature=W.sensitivity_model_signature(m)
    tip=W.find_node(m,0,W.nj(m.grid),m.grid.nh)
    ids=["properties.components#front_upper_cap:1#side",
         "properties.panels#upper:bay1:stringer1:segment1#skin#thickness"]
    objective=Dict("type"=>"displacement","node_id"=>"tip","component"=>"z")
    grid=W.find_node(m,W.ni(m.grid),W.nj(m.grid),0)
    displacement=merge(objective,Dict("node_id"=>grid,"component"=>"magnitude"))
    bounds=[Dict("id"=>ids[1],"min"=>.02,"max"=>.021),Dict("id"=>ids[2],"min"=>.0015,"max"=>.0016)]
    raw=Dict("variables"=>ids,"objective"=>objective,"case_ids"=>[1,8],"solution"=>"101",
        "bounds"=>bounds,"options"=>Dict("max_iterations"=>2))
    @testset "Response objective and bounds validation" begin
        request=W.optimization_request(m,raw)
        @test request["objective"]["node_id"]==tip
        @test W.response_optimization_request(m,request)==request
        @test W.optimization_request(m,merge(raw,Dict("objective"=>displacement)))["objective"]["node_id"]==grid
        for invalid in (Dict("case_ids"=>[1,1]),Dict("case_ids"=>[7]),
                Dict("objective"=>merge(objective,Dict("node_id"=>-1))),
                Dict("solution"=>"105"),Dict("bounds"=>[Dict("id"=>ids[1],"min"=>1.e-6,"max"=>.02)]),
                Dict("solution"=>"103","objective"=>Dict("type"=>"frequency_eigenvalue","mode"=>0)))
            @test_throws ArgumentError W.optimization_request(m,merge(raw,invalid))
        end
        hz=W.response_optimization_measure("frequency_eigenvalue",(value=(2pi*17.)^2,))
        @test hz.value≈17.
        @test hz.factor≈1/(8pi^2*17.)
        compression=W.response_optimization_measure("shell_stress",(value=-3.,unit="Pa"))
        @test compression.value==3.0 && compression.factor == -1.0
        @test_throws InterruptException W.compute_response_optimization(m,request,out;
            native=N,solve=_ -> error("cancelled before FE"),cancelled=()->true)
    end
    pids=Dict(v["id"]=>v["pids"] for v in W.optimization_catalog(m)["variables"])
    element(id,kind)=first(first(g for g in m.groups if g.pid in pids[id]&&g.kind==kind).eids)
    bar=Dict("type"=>"bar_stress","element_id"=>element(ids[1],:bar),"component"=>"axial")
    shell=Dict("type"=>"shell_stress","element_id"=>element(ids[2],:quad),"component"=>"von_mises","surface"=>"z1")
    for (solution,target,unit,tag) in (("101",objective,"m","tip"),("101",displacement,"m","grid"),
            ("103",Dict("type"=>"frequency_eigenvalue","mode"=>1),"Hz","frequency"),
            ("105",Dict("type"=>"buckling_factor","mode"=>1),"1","buckling"),("106",objective,"m","nonlinear"),
            ("101",bar,"Pa","bar"),("101",shell,"Pa","shell"))
        @testset "Full FE response improvement SOL$solution $tag" begin
            request=W.optimization_request(m,merge(raw,Dict("solution"=>solution,"objective"=>target)))
            paths=String[];events=Any[]
            function solve(path)
                push!(paths,path)
                N.solve_model(N.bdf_to_model(path))
            end
            dir=joinpath(out,"sol"*solution*"_"*tag)
            result=W.compute_optimization(m,request,dir;native=N,solve,progress=d->push!(events,d))
            @test result["verified"]&&result["final_verification"]["independent_forward_solve"]
            @test result["objective_unit"]==unit
            @test length(paths)==result["metadata"]["forward_solves"]==2*result["evaluations"]
            @test all(path->dirname(path)==joinpath(dir,"final_verification"),paths[end-1:end])
            @test [c["id"] for c in result["load_cases"]]==[1,8]
            values=[c["objective_value"] for c in result["load_cases"]]
            if solution in ("103","105")
                @test result["objective_value"]==minimum(values)>result["initial_objective"]
                solution=="103"&&@test values[1]≈sqrt(result["load_cases"][1]["response_value"])/(2pi)
            else
                @test result["objective_value"]==maximum(values)<result["initial_objective"]
                @test result["critical_case_id"]==8
            end
            @test result["mass"]>result["initial_mass"]
            @test result["weight_n"]≈W.WEIGHT_GRAVITY*result["mass"]
            @test any(d->d["change"]>0,result["dimension_updates"])
            @test all(d->d["lower_bound"]<=d["optimized_value"]<=d["upper_bound"],result["dimension_updates"])
            @test all(d->d["id"] in ids,result["dimension_updates"])
            @test W.sensitivity_model_signature(m)==signature
            @test result["optimized_params"]["output.solution"]==m.params["output.solution"]
            @test isfile(joinpath(dir,"optimized_parameters.json"))
            applied=W.build_model(W.normalize_params(result["optimized_params"])[1])
            actual=Dict(v["id"]=>v["value"] for v in W.rf_design_catalog(applied)["variables"])
            @test all(d->actual[d["id"]]≈d["optimized_value"],result["dimension_updates"])
            rows=filter(d->get(d,"event","")=="iteration",events)
            @test length(rows)==length(result["history"])>=2
            @test all(d->occursin("N at 1 g",d["log_message"])&&d["weight_n"]≈W.WEIGHT_GRAVITY*d["mass"]&&haskey(d,"active_bound_count")&&
                haskey(d,"critical_case_id")&&d["mass"]>0,rows)
        end
    end
end

isempty(ARGS) ? mktempdir(test_response_optimization) : test_response_optimization(abspath(only(ARGS)))
