# julia --project=. APPS/JFEM-Boxer/test/rf_catalogue_search_test.jl
module CatalogueSearchTests
using Test, Random
include(joinpath(@__DIR__,"..","src","rf_catalogue_search.jl"))

# Independent reference with no bounds, sorting of moves or compact no-good
# encoding. Stable ordering preserves the original single-then-pair tie order.
function brute_stock(model,zones,choices,current,incumbent,cache,margin,pairs)
    candidates=NamedTuple[]
    moves=[(i,id) for (i,z) in enumerate(zones) for id in choices[z] if id!=current[i]]
    function add(a,b=nothing)
        i,id=a
        x=model.effects[(zones[i],id)]
        key=Base.setindex(current,id,i)
        mass=incumbent.mass_kg+x.mass_delta
        u=model.utilizations.+x.du
        if b!==nothing
            j,other=b
            y=model.effects[(zones[j],other)]
            key=Base.setindex(key,other,j)
            mass+=y.mass_delta
            u.+=y.du
        end
        haskey(cache,key) && return
        peak=maximum(u;init=0.)
        rank=rf_stock_ranking(mass,peak,margin)
        push!(candidates,(;key,rank,mass,peak))
    end
    foreach(add,moves)
    if pairs
        for (i,a) in enumerate(moves), j in i+1:length(moves)
            first(a)!=first(moves[j]) && add(a,moves[j])
        end
    end
    sort!(candidates;by=p->p.rank,alg=Base.Sort.MergeSort)
end

@testset "Bounded proposal order matches every exhaustive move" begin
    rng=MersenneTwister(20261218)
    for trial in 1:96
        n=rand(rng,1:6)
        zones=collect(11:10+n)
        choices=Dict(z=>shuffle!(rng,["stock$i" for i in 1:rand(rng,1:5)]) for z in zones)
        current=Tuple(rand(rng,choices[z]) for z in zones)
        # Include zero rows, infeasible neighborhoods, tied ranks and a
        # non-unit RF cutoff whose reciprocal rounds below the target.
        margin=rand(rng,[1.,1.27,1.5])
        u=trial%8==0 ? Float64[] : rand(rng,[0.,.5,inv(margin),1.,1.5,2.],rand(rng,1:12))
        incumbent=(;mass_kg=10.,max_utilization=maximum(u;init=0.))
        effects=Dict{Tuple{Int,String},NamedTuple}()
        for z in zones,id in choices[z]
            dm=trial%3==0 ? randn(rng)/4 : rand(rng,[-2.,-1.,0.,1.])
            du=trial%3==0 ? randn(rng,length(u)) : rand(rng,[-.5,0.,.5],length(u))
            if trial%8==2 && iseven(z)
                # Mixed numeric inputs must retain their native arithmetic.
                du=round.(Int,du.*2)
            end
            effects[z,id]=(;mass_delta=dm,du)
        end
        model=(;utilizations=u,effects)
        cache=Dict{Tuple,Bool}(current=>true)
        for _ in 1:rand(rng,0:15)
            cache[Tuple(rand(rng,choices[z]) for z in zones)]=true
        end
        for pairs in (false,true)
            expected=brute_stock(model,zones,choices,current,incumbent,cache,margin,pairs)
            plan=rf_stock_plan(model,zones,choices,current,incumbent,cache,pairs,()->false)
            actual=[rf_stock_next!(plan,current,margin,()->false) for _ in eachindex(expected)]
            @test actual==expected
            @test rf_stock_next!(plan,current,margin,()->false)===nothing
            @test_throws InterruptException rf_stock_next!(plan,current,margin,()->true)
        end
    end
end

@testset "Adjoint proposals are checked before accepting a stock entry" begin
    options=Dict("skin"=>["A","B","C"])
    start=Dict("skin"=>"A")
    loads=Dict("A"=>(3.,.8),"B"=>(1.,1.1),"C"=>(2.,.95))
    function evaluate(x)
        m,u=loads[x["skin"]]
        (;mass_kg=m,max_utilization=u,critical_id="cap")
    end
    function prediction(x)
        m,u=loads[x["skin"]]
        effects=Dict(("skin",id)=>(;mass_delta=mass-m,du=[0.]) for (id,(mass,_)) in loads)
        (;utilizations=[u],effects)
    end
    r=rf_catalogue_search(options,start,evaluate;linearize=prediction,verify=evaluate)
    @test r.guided && r.feasible && r.verified && r.complete
    @test r.accepted==[1,3] && r.choice["skin"]=="C"
    @test !r.predictions[1].accepted && r.predictions[2].accepted
    @test r.evaluations==3 && r.linearizations==2
    conservative=x->begin
        p=prediction(x)
        foreach(e->e.du[1]=100.,values(p.effects))
        p
    end
    s=rf_catalogue_search(options,start,evaluate;linearize=conservative)
    @test s.termination=="no_predicted_improvement" && !s.complete && s.evaluations==1
    t=rf_catalogue_search(options,start,evaluate;linearize=conservative,certify=true)
    @test t.complete && t.choice==r.choice
    b=rf_catalogue_search(options,start,evaluate;linearize=prediction,max_evaluations=2)
    @test !b.complete && b.termination=="evaluation_limit" && b.choice==start
    @test_throws ArgumentError rf_catalogue_search(options,start,evaluate;
        linearize=x->merge(prediction(x),(;utilizations=[.5])))
    @test_throws "mass prediction" rf_catalogue_search(options,start,evaluate;
        linearize=x->begin
            p=prediction(x)
            p.effects[("skin","B")]=(;mass_delta=-1.9,du=[0.])
            p
        end)
end

@testset "Strict RF policy, paired swaps, budgets and verification" begin
    choices=Dict("skin"=>["thin","thick"],"blade"=>["small","large"])
    start=Dict("skin"=>"thick","blade"=>"small")
    seen=Dict{Tuple,Int}()
    function evaluate(choice)
        key=(choice["skin"],choice["blade"])
        seen[key]=get(seen,key,0)+1
        # A gauge reduction alone gives RF exactly 1. Adding blade area
        # restores margin. Both feasible single changes increase mass.
        mass,u=Dict(("thin","small")=>(2.,1.),("thin","large")=>(3.,.95),
                    ("thick","small")=>(4.,.8),("thick","large")=>(5.,.75))[key]
        (;mass_kg=mass,max_utilization=u,critical_id="case1")
    end
    s=rf_catalogue_search(choices,start,evaluate;pairs=false)
    @test s.feasible && !s.verified && s.complete && s.mass_kg==4.
    @test length(s.trail)==s.evaluations==3
    empty!(seen)
    r=rf_catalogue_search(choices,start,evaluate;verify=evaluate)
    @test r.mass_kg==3. && r.feasible && r.complete && r.verified
    @test r.choice==Dict("skin"=>"thin","blade"=>"large")
    @test r.termination=="local_minimum"
    @test r.evaluations==4 && sum(values(seen))==5 && seen[("thin","large")]==2
    @test r.trail[last(r.accepted)].choice==r.choice
    @test start==Dict("skin"=>"thick","blade"=>"small")
    low=Dict("skin"=>"thin","blade"=>"small")
    @test rf_catalogue_search(choices,low,evaluate).mass_kg==3.
    @test rf_catalogue_search(choices,low,evaluate;minimum_rf=1.1).mass_kg==4.
    infeasible=rf_catalogue_search(choices,low,evaluate;minimum_rf=2.)
    @test !infeasible.feasible && infeasible.termination=="infeasible_local_minimum"
    budget=rf_catalogue_search(choices,low,evaluate;max_evaluations=1)
    @test budget.termination=="evaluation_limit" && !budget.complete && !budget.feasible
    @test_throws ArgumentError rf_catalogue_search(choices,merge(start,Dict("skin"=>"bad")),evaluate)
    @test_throws ArgumentError rf_catalogue_search(choices,start,evaluate;max_evaluations=0)
    @test_throws ArgumentError rf_catalogue_search(choices,start,evaluate;minimum_rf=NaN)
    boundary=x->(;mass_kg=10.,max_utilization=inv(1.27),critical_id="case1")
    @test !rf_catalogue_search(choices,start,boundary;minimum_rf=1.27).feasible
    before=Dict("peak"=>0.9,"other"=>0.6)
    @test_throws "changed utilization at other" rf_catalogue_verify_rows(before,merge(before,Dict("other"=>0.7)))
    @test_throws "RF membership" rf_catalogue_verify_rows(before,Dict("peak"=>0.9))
    @test_throws InterruptException rf_catalogue_search(choices,start,evaluate;cancelled=()->true)
    @test_throws "Independent verification" rf_catalogue_search(choices,start,evaluate;
        verify=x->merge(evaluate(x),(;max_utilization=1.1)))
end
end
