module RFRitzRepairTests
using Test, LinearAlgebra, SparseArrays
for file in ("rf_kernels","rf_native_assessment","rf_recovery","rf_adjoint",
             "rf_conservative_buckling","rf_optimization","aeroelastic_equilibrium","rf_sensitivity")
    include(joinpath(@__DIR__,"..","src",file*".jl"))
end

plate(u=.9999)=Dict{String,Any}("failure_mode"=>"skin_buckling","utilization"=>u,
    "response_id"=>"plate","status"=>"ok","selected_modes"=>[[i,j] for i in 1:4 for j in 1:2])
state=(;input=Dict{String,Any}())
policy=Dict("plate"=>Dict{String,Any}("m"=>6,"n"=>3,"allowance"=>.002))
@testset "Search allowances never modify physical RFs" begin
    @test rf_optimization_options(Dict("optimizer"=>"slp"),[])["ritz_max_repairs"]==3
    @test !haskey(rf_optimization_options(Dict(),[]),"ritz_max_repairs")
    @test !haskey(rf_optimization_options(Dict("optimizer"=>"slp"),["plate"]),"ritz_max_repairs")
    for value in (false,1.5,-1,7)
        @test_throws ArgumentError rf_ritz_limit(value)
    end
    for (field,v) in (("allowance",NaN),("allowance",.051),("m",0),("n",2500))
        bad=deepcopy(policy);bad["plate"][field]=v
        @test_throws ArgumentError rf_ritz_policy(bad)
    end
    r=Dict{String,Any}("required_rf"=>1.25,"utilizations"=>[.4,.7999],
        "response_ids"=>["blade","plate"],"all_rf_constraints"=>true)
    g=rf_sizing_residual(r)
    rf_ritz_allowances!(r,policy)
    @test r["utilizations"]==[.4,.7999]
    @test rf_sizing_residual(r)≈g+[0.,.002]
    @test maximum(g)<0<maximum(rf_sizing_residual(r))
    r["certified_bound_response_ids"]=["plate"]
    @test rf_sizing_residual(rf_ritz_allowances!(r,policy))==g
    r["certified_bound_response_ids"]=String[]
    r["_rows"]=[merge(plate(),Dict("method"=>"Exact bounded integer sine-mode search"))]
    @test rf_sizing_residual(rf_ritz_allowances!(r,policy))==g
    @test_throws ArgumentError rf_ritz_allowances!(r,Dict("missing"=>policy["plate"]))
end

@testset "Promote the union of native and requested plate modes" begin
    p=plate();p["selected_modes"]=[[i,j] for i in 1:4 for j in 1:4]
    function promote(input;frozen_bases,kwargs...)
        @test input["response_ids"]==["plate"] && input["restrict_responses"]
        @test frozen_bases["plate"]==[(i,j) for i in 1:6 for j in 1:4]
        Dict("responses"=>[merge(plate(1.001),Dict("basis_size"=>24))])
    end
    q=rf_ritz_promoted_rows(state,[p],policy;assess=promote)
    @test only(q)["utilization"]==1.001 && p["utilization"]==.9999
    for extra in (Dict("certified_bound"=>true),Dict("method"=>"Exact bounded integer sine-mode search"))
        rows=[merge(p,extra)]
        @test rf_ritz_promoted_rows(state,rows,policy;assess=promote)==rows
        @test rf_sizing_ritz_audit(state,rows,1.;assess=promote).report["count"]==0
    end
    empty_result(input;kwargs...)=Dict("responses"=>Any[])
    @test_throws ArgumentError rf_ritz_promoted_rows(state,[p],policy;assess=empty_result)
    @test_throws ArgumentError rf_ritz_promoted_rows(state,Any[],policy;assess=empty_result)
    @test_throws InterruptException rf_ritz_promoted_rows(state,[p],policy;assess=promote,cancelled=()->true)
    missing_modes=merge(p,Dict("selected_modes"=>nothing))
    @test_throws ArgumentError rf_sizing_ritz_audit(state,[missing_modes],1.;assess=promote)
    check=Dict("response_id"=>"plate","new_failure"=>true,"original_utilization"=>.799,
        "refined_utilization"=>.801,"refined_m"=>9,"refined_n"=>5)
    next=rf_ritz_promote(policy,[check],1.25,1e-4)
    @test next["plate"]["allowance"]≈.0025
    @test policy["plate"]["m"]==6
    check["refined_utilization"]=1.2
    @test rf_ritz_promote(next,[check],1.25,1e-4)["plate"]["allowance"]==.05
end

@testset "Nested checks of a fixed stock assignment" begin
    function replay(input;frozen_bases,kwargs...)
        modes=frozen_bases["plate"]
        peak=length(modes)==18 ? .9997 : .99975
        Dict("responses"=>[merge(plate(peak),Dict("basis_size"=>length(modes),"selected_modes"=>modes))])
    end
    r=rf_sizing_ritz_sweep(state,[plate(.999)],1.;assess=replay)
    @test r.resolved && r.feasible && r.max_utilization==.99975
    @test length(r.reports)==2
    @test [only(a["checks"])["refined_modes"] for a in r.reports]==[18,45]
    @test only(r.rows)["basis_size"]==45
    cap=rf_sizing_ritz_sweep(state,[plate(.999)],1.;assess=replay,max_refinements=1)
    @test !cap.resolved && !cap.feasible && cap.status=="refinement_limit"
    fail=rf_sizing_ritz_sweep(state,[plate(.999)],1.0003;assess=replay)
    @test fail.resolved && !fail.feasible && fail.reports[2]["new_failures"]==1
    limit=merge(plate(),Dict("selected_modes"=>[(40,40)]))
    @test rf_sizing_ritz_sweep(state,[limit],1.;assess=replay).status=="basis_limit"
    @test_throws ArgumentError rf_sizing_ritz_sweep(state,[plate(),plate()],1.;assess=replay)
    @test_throws ArgumentError rf_sizing_ritz_sweep(state,[plate()],1.;assess=replay,max_refinements=0)
    @test_throws InterruptException rf_sizing_ritz_sweep(state,[plate()],1.;assess=replay,cancelled=()->true)
end

function search(x,policy,k)
    Dict{String,Any}("mass"=>10. + k,"design"=>x.+1,"history"=>[Dict("iteration"=>1,"mass"=>10. + k,"evaluations"=>1)],
        "response_ids"=>["plate"],"evaluations"=>3,"constraint_policy_history"=>Any[],
        "initial_design_projected_to_bounds"=>k==0)
end
function verify(result,policy,k)
    p=plate(k==0 ? .9999 : .99)
    p["selected_modes"]=[[i,j] for i in 1:4+k for j in 1:2+k]
    (;state,rows=[p])
end
function audit(state,rows,r;kwargs...)
    p=only(rows)
    function assess(input;frozen_bases,kwargs...)
        n=length(frozen_bases["plate"])
        v=p["utilization"]+(n==18 ? .001 : n==40 ? .0002 : .00001)
        Dict("responses"=>[merge(plate(v),Dict("basis_size"=>n))])
    end
    rf_sizing_ritz_audit(state,rows,r;assess,kwargs...)
end
run_trial(n;kwargs...)=rf_ritz_repair_loop(search,verify,[0.];max_repairs=n,audit_fn=audit,kwargs...)

@testset "Fresh audits, finite repair budget, restart and accounting" begin
    @test run_trial(0).report["status"]=="audit_only"
    @test run_trial(1).report["status"]=="repair_limit"
    events=Any[];saves=Int[]
    r=run_trial(3;progress=e->push!(events,e),save_audit=(k,a)->push!(saves,k))
    @test saves==[0,1,2] && count(e->e["event"]=="ritz_repair",events)==2
    @test count(e->e["event"]=="plate_refinement",events)==3
    @test r.report["status"]=="passed" && r.report["repairs"]==2
    @test r.result["design"]==[3.]
    @test r.policy["plate"]["allowance"]≈.001
    @test r.report["rounds"][1]["new_failures"]==1
    @test r.report["rounds"][2]["new_failures"]==0
    @test r.report["rounds"][3]["audited_minimum_rf"]≈1/.99001
    resumed=run_trial(3;initial_policy=r.policy,first_round=2)
    @test only(resumed.report["rounds"])["round"]==2 && resumed.policy==r.policy
    @test_throws ArgumentError run_trial(1;initial_policy=r.policy,first_round=2)
    @test_throws InterruptException run_trial(1;cancelled=()->true)
    @test run_trial(0;enabled=false).report["status"]=="disabled"
    mismatched(args...)=(;state,rows=[merge(plate(),Dict("response_id"=>"other"))])
    @test_throws ArgumentError rf_ritz_repair_loop(search,mismatched,[0.];audit_fn=audit)
    limit(args...)=(;state,rows=[merge(plate(),Dict("selected_modes"=>[[41,41]]))])
    limited=rf_ritz_repair_loop(search,limit,[0.];audit_fn=audit)
    @test limited.report["status"]=="basis_limit"
    @test limited.verification.audit.report["basis_limit_ids"]==["plate"]
    failed(args...)=(;state,rows=[plate(1.)])
    @test rf_ritz_repair_loop(search,failed,[0.];audit_fn=audit).report["status"]=="nominal_infeasible"
    searches=[(k,search([0.],policy,k)) for k in 0:2]
    all=rf_ritz_campaign_result!(last(searches)[2],searches,15.)
    @test all["mass_change_kg"]==-3 && all["initial_mass"]==15
    @test all["evaluations"]==9 && all["initial_design_projected_to_bounds"]
    @test getindex.(all["history"],"iteration")==[1,2,3]
    @test getindex.(all["history"],"ritz_round")==[0,1,2]
    @test getindex.(all["history"],"evaluations")==[1,4,7]
    @test getindex.(all["history"],"mass_change_kg")==[-5,-4,-3]
end
end
