# From the shared project root, provide an empty output directory for FE decks.
# julia --project=. APPS/JFEM-Boxer/test/aeroelastic_sizing_test.jl OUTPUT_DIR [--sizing | --slp | --repair]
module AeroelasticSizingTests
using LinearAlgebra, Test
import OpenJFEM as N
import WingFEGen as W

function small_wing(solution)
    p=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>2.,"planform.aspect_ratio"=>2.,"planform.taper_ratio"=>.8,
        "box.rib_pitch"=>.5,"box.stringer_pitch"=>.2,"box.end_eta"=>1.,
        "mesh.elements_between_ribs"=>1,"mesh.elements_spar_height"=>1,
        "mesh.aero_chord_points"=>17,"airfoil.n_points"=>31,
        "loads.method"=>"vortex_lattice","loads.cases"=>Any[],"loads.aircraft_mass"=>300.,
        "loads.maneuver_factor"=>1.,"loads.match_aircraft_lift"=>true,"loads.load_factor"=>1.,
        "loads.torque_y"=>0.,"loads.follower_forces"=>false,
        "aero.span_panels"=>4,"aero.chord_panels"=>2,"aero.speed"=>100.,"aero.alpha"=>2.,
        "aero.altitude"=>3000.,"fuel.enabled"=>false,"output.solution"=>solution,
        "nonlinear.load_steps"=>4,"nonlinear.max_iterations"=>100,
        "nonlinear.displacement_tolerance"=>1e-10,"nonlinear.residual_tolerance"=>1e-10))
    W.build_model(first(W.normalize_params(p)))
end

function report(d)
    haskey(d,"log_message")||return
    println(d["log_message"])
    flush(stdout)
end
solve(path)=N.solve_model(N.bdf_to_model(path))

function check_gradient(solution,out,mode="von_mises")
    m=W.rf_materialized_model(small_wing(solution))
    options=W.aeroelastic_options(Dict("aero_strategy"=>"D","aero_tolerance"=>1e-8))
    request=W.optimization_request(m,Dict("objective"=>Dict("type"=>"mass"),
        "case_ids"=>[1],"variables"=>["properties.t_skin_upper"],"solution"=>solution,"options"=>options))
    v=only(W.rf_selected_variables(m,request))
    x=v["value"]
    function evaluate(t,tag)
        p=deepcopy(m.params)
        W.sensitivity_set!(p,v,t)
        W.rf_evaluate_design(W.sensitivity_model(m,p),request,joinpath(out,solution,tag);
            native=N,solve,progress=report,coupling=options,derivatives=false)
    end
    state=evaluate(x,"center")
    case=state.forwards["1"]
    ctx=W.rf_derivative_context(N,case.forward,case.wing)
    interface=case.aeroelastic
    record=interface.diagnostics
    @test record["converged"] && record["iterations"]>=2
    @test max(record["displacement_residual"],record["load_residual"])<=options["aero_tolerance"]
    @test record["lift_N"]≈W.aircraft_half_lift(m.params) rtol=1e-9
    @test abs(record["lift_matching"]["residual_N"])<1e-6
    H=W.aeroelastic_station_map(ctx,interface.surface)
    @test H*ctx.u≈interface.q rtol=1e-8
    adj=W.aeroelastic_adjoint_solver(ctx,interface.surface,interface.q;progress=report,equilibrium_loads=case.loads)
    # Keep one physical response ID across all three independent re-equilibrations.
    candidates=findall(r->r["failure_mode"]==mode&&r["status"]=="ok",state.rows)
    i=argmax(i->state.rows[i]["utilization"],candidates)
    rows=W.rf_sizing_derivative_rows!(Dict{Int,Any}(),state,state.rows,[i])
    id=only(rows)["response_id"]
    contexts=Dict("1"=>ctx)
    function gradient(hook)
        only(W.rf_vjp(N,contexts,rows,[v],[1.];capacity_row_jvp=W.rf_capacity_callback,
            adjoint_solve=hook).values)
    end
    transpose_solve=(key,context,rhs)->adj(rhs)
    coupled=gradient(transpose_solve)
    # The individual SLP row and the augmented-Lagrangian unit-weight
    # product must agree at the same converged, lift-matched equilibrium.
    block=W.rf_response_jacobian(N,contexts,rows,[v];capacity_row_jvp=W.rf_capacity_callback,
        adjoint_solve=transpose_solve)
    @test block["complete"] && block["coupled_adjoint_rhs"]==1
    individual=only(block["jacobian"])
    @test individual≈coupled rtol=1e-10 atol=1e-11
    frozen=gradient(nothing)
    value(s)=only(r["utilization"] for r in s.rows if r["response_id"]==id)
    # Compare two independent step sizes. Recovered stress differences for a
    # weakly coupled property can be lost to solver noise at very small steps.
    h=0.0025*x
    function central(step,tag)
        plus=value(evaluate(x+step,tag*"_plus"))
        minus=value(evaluate(x-step,tag*"_minus"))
        (plus-minus)/(2step)
    end
    coarse=central(2h,"coarse")
    fine=central(h,"fine")
    fd=(4fine-coarse)/3
    error=abs(coupled-fd)/max(abs(fd),eps())
    @show solution id x coupled frozen coarse fine fd error
    W.sensitivity_json_write(joinpath(out,solution,"gradient.json"),
        Dict("response"=>id,"dimension_m"=>x,"coupled"=>coupled,"individual"=>individual,"frozen"=>frozen,"centered"=>fd,
             "relative_error"=>error,"step_m"=>h,"coarse"=>coarse,"fine"=>fine,"equilibrium"=>record))
    @test abs(fd)>1e-8
    @test coarse≈fine rtol=5e-4
    @test error<5e-4
    @test individual≈fd rtol=5e-4
end

function two_case_wing()
    p=deepcopy(small_wing("101").params)
    p["loads.cases"]=Any[Dict("id"=>2,"label"=>"Negative","method"=>"vortex_lattice",
        "match_aircraft_lift"=>true,"aircraft_mass"=>300.,"maneuver_factor"=>-0.7)]
    W.build_model(first(W.normalize_params(p)))
end

function check_repair(out)
    m=two_case_wing()
    signature=W.sensitivity_model_signature(m)
    function run_one(name,strategy,budget;restart=nothing)
        opt=Dict{String,Any}("optimizer"=>"slp","aero_strategy"=>strategy,
            "minimum_rf"=>1.5,"max_iterations"=>12,"aero_tolerance"=>1e-8,"ritz_max_repairs"=>budget)
        req=W.optimization_request(m,Dict{String,Any}("objective"=>Dict("type"=>"mass"),
            "variables"=>["properties.t_skin_upper","properties.t_skin_lower"],
            "case_ids"=>[1,2],"solution"=>"101","options"=>opt,"restart"=>restart))
        dir=joinpath(out,name)
        r=W.compute_optimization(m,req,dir;native=N,solve)
        W.sensitivity_json_write(joinpath(dir,"review.json"),W.optimization_review(r))
        a=r["final_verification"]["ritz_repair"]
        @test isfile(joinpath(dir,"final_verification","ritz_repair.json"))
        @test isfile(joinpath(dir,"final_verification","ritz_audit.json"))
        @test all(id->isfile(joinpath(dir,"final_verification","case_$id","baseline.bdf")),(1,2))
        @test r["minimum_rf"]≈1/maximum(r["utilizations"])
        @test getindex.(r["optimization_constraints"],"utilization")==r["utilizations"]
        @test getindex.(r["responses"],"response_id")==r["response_ids"]
        # A certified conservative inequality can exceed its physical value.
        bounded=Set(r["certified_bound_response_ids"])
        @test all(row["response_id"] in bounded ? row["utilization"]<=u : row["utilization"]==u
                  for (row,u) in zip(r["responses"],r["utilizations"]))
        @test r["iteration_count"]==sum(s["iterations"] for s in a["rounds"])==length(r["history"])
        @test getindex.(r["history"],"iteration")==collect(1:r["iteration_count"])
        @test issorted(getindex.(r["history"],"evaluations"))
        @test r["evaluations"]==sum(s["evaluations"] for s in a["rounds"])
        @test all(s->s["adjoint_rows"]>0 && s["lp_solves"]>0,a["rounds"])
        @test r["mass_change_kg"]≈r["mass"]-r["initial_mass"]
        @test W.sensitivity_model_signature(m)==signature
        r,a
    end
    control,baseline=run_one("audit","A",0)
    @test !control["feasible"] && !control["converged"] && baseline["status"]=="audit_only"
    @test first(baseline["rounds"])["nominal_minimum_rf"]>1.5>control["minimum_rf"]
    for strategy in ("A","D")
        r,a=run_one(strategy,strategy,3)
        @test r["feasible"] && r["minimum_rf"]>1.5 && a["status"]=="passed"
        @test !r["kkt_valid_for_final_constraint_policy"]
        @test r["initial_mass"]≈control["initial_mass"]
        @test a["repairs"]==1 && a["promoted_count"]==2
        @test a["rounds"][1]["new_failures"]==2 && a["rounds"][2]["new_failures"]==0
        @test isfile(joinpath(out,strategy,"ritz_verification_0","ritz_audit.json"))
        @test r["response_ids"]==control["response_ids"]
        if strategy=="D"
            @test r["metadata"]["aeroelastic"]["load_jacobians"]>0
            @test r["final_verification"]["aeroelastic_equilibrium"]
        else
            checkpoint=W.JSON.parsefile(joinpath(out,strategy,"sizing_checkpoint.json"))
            @test checkpoint["ritz_round"]==1 && checkpoint["ritz_policy"]==a["policy"]
            @test checkpoint["ritz_initial_mass"]≈control["initial_mass"]
            resumed,info=run_one("resume","A",3;restart=checkpoint)
            @test resumed["mass"]≈r["mass"] && resumed["initial_mass"]≈control["initial_mass"]
            @test info["status"]=="passed" && first(info["rounds"])["round"]==1
            checkpoint["ritz_signatures"]["design"]="changed"
            @test_throws ArgumentError run_one("stale","A",3;restart=checkpoint)
        end
    end
end

function check_sizing(out;optimizer="al")
    m=two_case_wing()
    signature=W.sensitivity_model_signature(m)
    for strategy in ("A","B","C","D")
        # Two steps exercise the update schedule and active plate adjoint.
        # This is intentionally a short integration check, not an optimum.
        options=Dict{String,Any}("optimizer"=>optimizer,"aero_strategy"=>strategy,"aero_batch_size"=>2,
            "aero_tolerance"=>1e-4,"max_iterations"=>2,"minimum_rf"=>1.5)
        req=W.optimization_request(m,Dict("objective"=>Dict("type"=>"mass"),
            "variables"=>["properties.t_skin_upper"],"case_ids"=>[1,2],"solution"=>"101","options"=>options))
        events=Any[]
        progress=d->begin report(d);push!(events,d) end
        dir=joinpath(out,strategy)
        r=W.compute_optimization(m,req,dir;native=N,solve,progress)
        W.sensitivity_json_write(joinpath(dir,"review.json"),W.optimization_review(r))
        a=r["metadata"]["aeroelastic"]
        @test a["strategy"]==strategy
        @test r["final_verification"]["independent_forward_solve"]
        @test r["feasible"]==(r["minimum_rf"]>1.5)
        if optimizer=="slp"
            @test r["optimizer"]=="slp" && r["method"]=="sequential_linear_programming"
            d=r["slp_diagnostics"]
            @test d["lp_solves"]>=length(r["history"])>0
            @test d["adjoint_rows"]>0 && d["assessment_failures"]==0
            @test all(h->isfinite(h["lp_gap"]) && h["trust_radius"]>0,r["history"])
            @test all(isfinite,(r["projected_gradient_norm"],r["complementarity_norm"]))
            @test r["all_rf_constraints"] && r["final_verification"]["complete"]
            @test getindex.(r["optimization_constraints"],"response_id")==r["response_ids"]
            @test getindex.(r["optimization_constraints"],"utilization")==r["utilizations"]
            @test r["minimum_rf"]≈1/maximum(r["utilizations"])
            @test r["violated_constraint_count"]==count(u->!W.rf_above_margin(u,1.5),r["utilizations"])
            @test Set(string(c["case_id"]) for c in r["optimization_constraints"])==Set(["1","2"])
            @test all(id->isfile(joinpath(dir,"final_verification","case_$id","baseline.bdf")),(1,2))
            @test (strategy=="B")==(d["aero_refreshes"]>0)
            @test any(e->get(e,"event","")=="verification_completed",events)
        end
        @test (strategy=="D")==any(e->get(e,"phase","")=="aeroelastic_adjoint",events)
        if strategy=="D"
            @test a["vlm_version"]=="0.2.3"
            @test a["adjoint_version"]==string(pkgversion(W.JFEMAeroAdjoint))
            ready=filter(e->get(e,"event","")=="load_jacobian_ready",events)
            @test a["derivative_factorizations"]==a["load_jacobians"]==length(ready)>0
            @test all(e->e["case_id"] in (1,2) && e["factorizations"]==1,ready)
            @test a["maximum_load_replay_error"]<1e-9
        end
        @test (strategy=="B")==any(e->get(e,"event","")=="batch_refresh",events)
        @test W.sensitivity_model_signature(m)==signature
        if strategy=="A"
            @test isempty(a["final_cases"])&&a["refresh_count"]==0
        else
            @test getindex.(a["final_cases"],"case_id")==[1,2]
            @test a["verification_tolerance"]==1e-8
            @test all(c->c["converged"]&&max(c["load_residual"],c["displacement_residual"])<=1e-8,a["final_cases"])
            @test a["final_cases"][1]["lift_N"]>0>a["final_cases"][2]["lift_N"]
            @test isfile(joinpath(dir,"final_verification","aeroelastic.json"))
        end
    end
end

out=abspath(first(ARGS))
if "--repair" in ARGS
    @testset "Two-case Ritz repair, coupled derivative and checkpoint replay" begin
        check_repair(out)
    end
elseif "--slp" in ARGS
    @testset "Two-case sequential linear programming with all aerodynamic strategies" begin
        check_sizing(out;optimizer="slp")
    end
elseif "--sizing" in ARGS
    @testset "Two-case FE sizing with prescribed, periodic and fully refreshed loads" begin
        check_sizing(out)
    end
    @testset "Active skin buckling utilization gradient" begin
        check_gradient("101",joinpath(out,"plate"),"skin_buckling")
    end
else
    for solution in ("101","106")
        @testset "Full FE/VLM RF utilization gradient SOL$solution" begin
            check_gradient(solution,out)
        end
    end
end
end
