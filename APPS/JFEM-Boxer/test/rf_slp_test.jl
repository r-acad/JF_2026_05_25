module RFSLPTests
using Test, LinearAlgebra, Random
include(joinpath(@__DIR__,"..","src","rf_optimization.jl"))
include(joinpath(@__DIR__,"..","src","rf_ritz_audit.jl"))
BLAS.set_num_threads(1)

rf_sizing_check_rows(rows)=all(r->isfinite(r["utilization"]),rows) || error("invalid check")
@testset "Nested Ritz audit keeps the governing physical utilization" begin
    base=Dict{String,Any}("failure_mode"=>"skin_buckling","utilization"=>.9999,
        "response_id"=>"skin","selected_modes"=>[[i,j] for i in 1:12 for j in 1:5])
    rows=[base,merge(base,Dict("response_id"=>"light","utilization"=>.5)),
        merge(base,Dict("response_id"=>"certified","certified_bound"=>true))]
    fixture=(;input=Dict{String,Any}())
    function check(input;frozen_bases,kwargs...)
        @test input["response_ids"]==["skin"] && input["restrict_responses"]
        @test length(frozen_bases["skin"])==18*8
        Dict("responses"=>[merge(base,Dict("utilization"=>1.001,"basis_size"=>144))])
    end
    a=rf_sizing_ritz_audit(fixture,rows,1.;assess=check)
    @test a.report["count"]==a.report["new_failures"]==1
    @test a.rows[1]["utilization"]==1.001 && rows[1]["utilization"]==.9999
    @test a.rows[2:3]==rows[2:3]
    missing(input;kwargs...)=Dict("responses"=>Any[])
    @test_throws ArgumentError rf_sizing_ritz_audit(fixture,rows,1.;assess=missing)
    @test_throws InterruptException rf_sizing_ritz_audit(fixture,rows,1.;assess=check,cancelled=()->true)
end

@testset "Elastic RF LP bounds and dual certificates" begin
    A=[-1. 0.;0. -1.;-1. 0.]
    r=rf_elastic_lp([2.,1.],A,[.3,.5,.3],[-.1,0.],[1.,1.],8.)
    @test r.step≈[.3,.5] atol=1e-8
    @test r.primal≈1.1 atol=1e-8
    @test r.dual≈1.1 atol=1e-8
    @test all(0 .<=r.lambda.<=8.)
    fixed=rf_elastic_lp([1.,1.],A,[.3,.5,.3],[.2,.1],[.2,1.],10.)
    @test fixed.step≈[.2,.5] atol=1e-8
    @test fixed.primal≈2.7 atol=1e-8
    @test rf_elastic_lp([-1.],zeros(0,1),Float64[],[-.1],[.2],1.).step==[.2]
    @test_throws ArgumentError rf_elastic_lp([NaN],zeros(0,1),Float64[],[-.1],[.2],1.)
    @test_throws InterruptException rf_elastic_lp([1.],zeros(0,1),Float64[],[-.1],[.2],1.;cancelled=()->true)
end

function wing(x;need_gradient=true)
    a,b=x
    r=Dict{String,Any}("mass"=>2a+b,"utilizations"=>[1/a,4/b^2,0.],
        "response_ids"=>["skin","web","unloaded"],"complete"=>true)
    if need_gradient
        r["mass_gradient"]=[2.,1.]
        r["jacobian_rows"]=idx->[-1/a^2 0.;0. -8/b^3;0. 0.][idx,:]
    end
    r
end
opts=(;optimizer="slp",lower=[.5,.5],upper=[5.,5.],all_rf_constraints=true,optimality_tolerance=1e-5)
@testset "SLP strict feasibility, full vs screened, restart" begin
    for start in ([.6,.6],[3.,4.],[1.,2.]), pct in (10.,100.)
        r=rf_optimize(wing,start;opts...,active_percentile=pct,minimum_rf=1.27)
        @test r["feasible"] && r["converged"]
        @test r["minimum_rf"]>1.27
        @test r["design"]≈[1.27,2sqrt(1.27)] atol=1e-5
        @test max(r["projected_gradient_norm"],r["complementarity_norm"])<=1e-5
        @test r["method"]=="sequential_linear_programming"
    end
    saved=Ref{Any}()
    r=rf_optimize(wing,[3.,4.];opts...,max_iterations=1,checkpoint=data->saved[]=deepcopy(data))
    @test r["design"]==saved[]["design"]
    @test saved[]["optimizer"]=="slp"
    @test !r["converged"]
    restarted=rf_optimize(wing,r["design"];opts...,restart=saved[])
    @test restarted["converged"]
    @test restarted["mass"]≈4. atol=1e-5
    @test_throws ArgumentError rf_optimize(wing,r["design"];opts...,optimizer="al",restart=saved[])
    @test_throws ArgumentError rf_optimize(wing,r["design"];opts...,optimizer="bad")
    @test_throws InterruptException rf_optimize(wing,[2.,3.];opts...,cancelled=()->true)
    bad(x;need_gradient=true)=merge(wing(x;need_gradient),Dict("jacobian_rows"=>(i->zeros(1,1))))
    @test_throws ArgumentError rf_optimize(bad,[2.,3.];opts...)
end

@testset "Critical row exchange, failed evaluations, fixed coordinates" begin
    function switch(x;need_gradient=true)
        a=only(x)
        Dict{String,Any}("mass"=>a,"utilizations"=>[.95,1/a],"mass_gradient"=>[1.],
            "jacobian"=>reshape([0.,-1/a^2],2,1),"complete"=>true)
    end
    p=(;optimizer="slp",lower=[.5],upper=[3.],all_rf_constraints=true,move_limit=.5)
    result=rf_optimize(switch,[1.25];p...)
    @test result["slp_diagnostics"]["screen_additions"]>=1
    @test result["feasible"] && result["minimum_rf"]>1.0
    @test result["design"]≈[1.] atol=1e-5
    function invalid(x;need_gradient=true)
        need_gradient || error("trial failed safely")
        switch(x;need_gradient)
    end
    stall=rf_optimize(invalid,[1.25];p...)
    @test stall["termination_reason"]=="assessment_limited_line_search"
    @test stall["feasible"] && !stall["converged"]
    @test stall["design"]==[1.25]
    eq=rf_optimize(switch,[1.];p...,lower=[1.],upper=[1.])
    @test !eq["feasible"] && !eq["converged"]
    @test !rf_above_margin(inv(1.27),1.27)
    @test rf_sizing_active_indices([1.,inv(1.27),.1],1.27,10.)==[1,2]
    # A finite step can cross the nonlinear limit even though its linearization
    # is feasible. A one-iteration budget must retain the feasible incumbent.
    short=rf_optimize(wing,[1.1,2.1];opts...,max_iterations=1)
    @test short["feasible"]
    @test short["slp_diagnostics"]["restored_feasible"]==1
end

@testset "Rebuild after a plate policy change and a periodic load update" begin
    promoted=Ref(false)
    function changing(x;need_gradient=true)
        !need_gradient && (promoted[]=true)
        r=wing(x;need_gradient)
        if promoted[]
            r["constraint_revision"]=1
            r["certified_bound_response_ids"]=["web"]
        end
        r
    end
    refreshes=Int[]
    r=rf_optimize(changing,[2.,3.];opts...,load_batch_size=2,
        refresh_loads=(iter,n,why)->push!(refreshes,n))
    @test r["constraint_policy_restarts"]==1
    @test r["history"][1]["constraint_policy_restarted"]
    @test r["converged"]
    @test !isempty(refreshes)
    @test sum(refreshes)==r["slp_diagnostics"]["accepted_steps"]
    @test maximum(refreshes)<=2
end
end
