# julia --project=. APPS/JFEM-Boxer/test/optimization_contract_test.jl
using Test, WingFEGen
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
    @test all(v->v["unit"]=="m"&&v["sizing_variable"],catalog["variables"])
    d=first(catalog["variables"])
    raw=Dict{String,Any}("objective"=>Dict("type"=>"mass"),"variables"=>[d["id"]],
        "case_ids"=>[1,2],"response_ids"=>["ignore-subset"],"options"=>Dict("all_rf_constraints"=>false))
    config=W.optimization_request(m,raw)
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
    archive=Dict{String,Any}("final_verification"=>Dict{String,Any}("complete"=>true,"certified_bound_response_ids"=>["plate"]),
        "responses"=>["plate"],"history"=>[1],"variables"=>[d],"optimized_params"=>p,
        "critical_constraints"=>["skin"],"dimension_updates"=>[d])
    review=W.optimization_review(archive)
    @test !haskey(review,"responses")&&!haskey(review,"history")
    @test review["final_verification"]==Dict("complete"=>true)
    @test archive["final_verification"]["certified_bound_response_ids"]==["plate"]
    @test all(key->review[key]==archive[key],("variables","optimized_params","critical_constraints","dimension_updates"))
    for invalid in (Dict("variables"=>String[]),Dict("case_ids"=>Int[]),Dict("case_ids"=>[1,9]),
                    Dict("solution"=>"105"),Dict("options"=>Dict("minimum_rf"=>0)),
                    Dict("options"=>Dict("active_percentile"=>101)),Dict("options"=>Dict("active_percentile"=>0)),
                    Dict("bounds"=>[Dict("id"=>d["id"],"min"=>d["lower_bound"]/2,"max"=>d["upper_bound"])]))
        @test_throws ArgumentError W.optimization_request(m,merge(raw,invalid))
    end
end
