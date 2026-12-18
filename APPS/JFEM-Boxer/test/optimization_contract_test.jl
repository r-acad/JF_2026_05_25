# julia --project=. APPS/JFEM-Boxer/test/optimization_contract_test.jl
using Test, WingFEGen
import JSON
const W=WingFEGen
@testset "Whole-model optimization request and isolation" begin
    p=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>4.,"planform.aspect_ratio"=>4.,"planform.taper_ratio"=>.9,
        "airfoil.root"=>"NACA2412","airfoil.tip"=>"NACA2412","box.rib_pitch"=>.6,
        "box.stringer_pitch"=>.2,"mesh.elements_between_ribs"=>1,"mesh.elements_between_stringers"=>1,
        "mesh.elements_spar_height"=>2,"airfoil.n_points"=>21,"mesh.aero_chord_points"=>11,
        "loads.method"=>"analytic","loads.structure_inertia"=>false,"loads.match_aircraft_lift"=>false,
        "loads.lift_total"=>700.,"fuel.enabled"=>false,"output.solution"=>"103",
        "loads.cases"=>Any[Dict("id"=>2,"label"=>"High lift","lift_total"=>1000.)]))
    m=W.build_model(first(W.normalize_params(p)))
    catalog=W.optimization_catalog(m)
    @test catalog["tip_grid"] in m.node_ids
    @test length(catalog["cases"])==2
    @test !any(c->c["vlm"],catalog["cases"])
    @test all(v->v["unit"]=="m"&&v["sizing_variable"],catalog["variables"])
    d=first(catalog["variables"])
    raw=Dict{String,Any}("objective"=>Dict("type"=>"mass"),"variables"=>[d["id"]],
        "case_ids"=>[1,2],"response_ids"=>["ignore-subset"],"options"=>Dict("all_rf_constraints"=>false))
    config=W.optimization_request(m,raw)
    @test config["options"]["optimizer"]=="al"
    @test !haskey(config["options"],"ritz_max_repairs")
    slp=merge(raw,Dict("options"=>Dict("optimizer"=>"slp")))
    slp_config=W.optimization_request(m,slp)
    @test slp_config["options"]["optimizer"]=="slp"
    @test slp_config["options"]["all_rf_constraints"]===true
    @test slp_config["options"]["ritz_max_repairs"]==3
    with_limit(n)=merge(slp,Dict("options"=>Dict{String,Any}("optimizer"=>"slp","ritz_max_repairs"=>n)))
    for n in (0,1,6)
        @test W.optimization_request(m,with_limit(n))["options"]["ritz_max_repairs"]==n
    end
    for invalid in (-1,7,false,1.5,"2",nothing)
        @test_throws ArgumentError W.optimization_request(m,with_limit(invalid))
    end
    @test isempty(slp_config["response_ids"])
    # Check the solver worker's JSON boundary, including the algorithm in a restart.
    checkpoint=Dict("optimizer"=>"slp","trust_radius"=>0.075)
    resumed=W.optimization_request(m,merge(slp,Dict("restart"=>checkpoint)))
    worker=JSON.parse(JSON.json(resumed))
    @test worker["options"]["optimizer"]=="slp"
    @test worker["options"]["ritz_max_repairs"]==3
    @test worker["restart"]==checkpoint
    @test_throws ArgumentError W.optimization_request(m,merge(raw,Dict("restart"=>checkpoint)))
    @test_throws ArgumentError W.optimization_request(m,merge(slp,Dict("restart"=>Dict("optimizer"=>"al"))))
    @test_throws ArgumentError W.optimization_request(m,merge(slp,Dict("restart"=>true)))
    legacy=W.optimization_request(m,merge(raw,Dict("restart"=>Dict("trust_radius"=>0.1))))
    @test legacy["options"]["optimizer"]=="al"
    @test_throws ArgumentError W.optimization_request(m,merge(slp,Dict("objective"=>Dict("type"=>"displacement"))))
    subset=W.rf_request(W.optimization_static_model(m,slp_config),merge(slp,Dict("operation"=>"optimize")))
    @test subset["options"]["optimizer"]=="slp"
    @test !subset["options"]["all_rf_constraints"]
    @test !haskey(subset["options"],"ritz_max_repairs")
    @test subset["response_ids"]==raw["response_ids"]
    @test config["options"]["aero_strategy"]=="A"
    for strategy in ("B","C","D")
        @test_throws ArgumentError W.optimization_request(m,merge(raw,Dict("options"=>Dict("aero_strategy"=>strategy))))
    end
    for options in (Dict("aero_strategy"=>"none"),Dict("aero_max_iterations"=>1),Dict("optimizer"=>"other"),
                    Dict("aero_batch_size"=>false),Dict("aero_batch_size"=>1.5),
                    Dict("aero_tolerance"=>NaN),Dict("aero_tolerance"=>0.1))
        @test_throws ArgumentError W.optimization_request(m,merge(raw,Dict("options"=>options)))
    end
    @test config["options"]["minimum_rf"]==1.0
    @test config["options"]["active_percentile"]==10
    @test config["options"]["all_rf_constraints"]===true
    @test isempty(config["response_ids"])
    @test config["case_ids"]==[1,2]
    @test W.optimization_static_model(m,config).params["output.solution"]=="101"
    @test m.params["output.solution"]=="103"
    custom=merge(raw,Dict("options"=>Dict("minimum_rf"=>1.25,"active_percentile"=>7.5),"case_ids"=>[2]))
    custom_config=W.optimization_request(m,custom)
    @test custom_config["case_ids"]==[2]
    @test custom_config["options"]["minimum_rf"]==1.25
    @test custom_config["options"]["active_percentile"]==7.5
    archive=Dict{String,Any}("final_verification"=>Dict{String,Any}("complete"=>true,"certified_bound_response_ids"=>["plate"],
            "ritz_audit"=>Dict("count"=>1,"checks"=>["plate"]),
            "ritz_repair"=>Dict("status"=>"passed","policy"=>Dict("plate"=>1),"rounds"=>[0,1])),
        "responses"=>["plate"],"history"=>[1],"variables"=>[d],"optimized_params"=>p,
        "metadata"=>Dict("optimizer"=>"slp"),"slp_diagnostics"=>Dict("lp_solves"=>3),
        "critical_constraints"=>["skin"],"dimension_updates"=>[d])
    review=W.optimization_review(archive)
    @test !haskey(review,"responses")&&!haskey(review,"history")
    @test review["final_verification"]==Dict("complete"=>true,"ritz_audit"=>Dict("count"=>1),
        "ritz_repair"=>Dict("status"=>"passed","rounds"=>[0,1]))
    @test archive["final_verification"]["certified_bound_response_ids"]==["plate"]
    @test archive["final_verification"]["ritz_audit"]["checks"]==["plate"]
    @test archive["final_verification"]["ritz_repair"]["policy"]==Dict("plate"=>1)
    @test review["metadata"]["optimizer"]=="slp"
    @test review["slp_diagnostics"]["lp_solves"]==3
    @test all(key->review[key]==archive[key],("variables","optimized_params","critical_constraints","dimension_updates"))
    for invalid in (Dict("variables"=>String[]),Dict("case_ids"=>Int[]),Dict("case_ids"=>[1,9]),
                    Dict("solution"=>"105"),Dict("options"=>Dict("minimum_rf"=>0)),
                    Dict("options"=>Dict("active_percentile"=>101)),Dict("options"=>Dict("active_percentile"=>0)),
                    Dict("bounds"=>[Dict("id"=>d["id"],"min"=>d["lower_bound"]/2,"max"=>d["upper_bound"])]))
        @test_throws ArgumentError W.optimization_request(m,merge(raw,invalid))
    end
end
