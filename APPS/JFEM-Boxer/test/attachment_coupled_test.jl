# julia --project=. -t4 APPS/JFEM-Boxer/test/attachment_coupled_test.jl OUTPUT_DIR
# Use a small, independent wing so that each stencil point can be reconverged.
module AttachmentCoupledTest
using Test, LinearAlgebra
import OpenJFEM as N
include("attachment_physics_test.jl")

function run(folder)
    p=deepcopy(hardware_wing(true).params)
    merge!(p,Dict{String,Any}("loads.method"=>"vortex_lattice","loads.cases"=>Any[],
        "loads.aircraft_mass"=>300.,"loads.maneuver_factor"=>1.,"loads.match_aircraft_lift"=>true,
        "loads.load_factor"=>1.,"loads.torque_y"=>0.,"loads.follower_forces"=>false,
        "aero.span_panels"=>8,"aero.chord_panels"=>5,"aero.speed"=>100.,"aero.alpha"=>2.,
        "aero.altitude"=>3000.,"output.solution"=>"101"))
    m=W.rf_materialized_model(W.build_model(first(W.normalize_params(p))))
    options=W.aeroelastic_options(Dict("aero_strategy"=>"D","aero_tolerance"=>1e-8))
    req=W.optimization_request(m,Dict("objective"=>Dict("type"=>"mass"),
        "case_ids"=>[1],"variables"=>["properties.t_skin_upper"],"solution"=>"101","options"=>options))
    v=only(W.rf_selected_variables(m,req))
    x=v["value"]
    function evaluate(t,tag)
        params=deepcopy(m.params)
        W.sensitivity_set!(params,v,t)
        state=W.rf_evaluate_design(W.sensitivity_model(m,params),req,joinpath(folder,tag);
            native=N,solve=path->N.solve_model(N.bdf_to_model(path)),coupling=options,derivatives=false)
        @test state.forwards["1"].aeroelastic.diagnostics["converged"]
        state
    end
    state=evaluate(x,"center")
    case=state.forwards["1"];aero=case.aeroelastic
    ctx=W.rf_derivative_context(N,case.forward,case.wing)
    adj=W.aeroelastic_adjoint_solver(ctx,aero.surface,aero.q;equilibrium_loads=case.loads)
    modes=("stay_strength","stay_buckling","mount_force","mount_moment")
    idx=[argmax(i->state.rows[i]["utilization"],
        findall(r->r["failure_mode"]==mode&&r["status"]=="ok",state.rows)) for mode in modes]
    rows=W.rf_sizing_derivative_rows!(Dict{Int,Any}(),state,state.rows,idx)
    ids=[r["response_id"] for r in rows]
    @test all(r->r["utilization"]>0,rows)
    jac=W.rf_response_jacobian(N,Dict("1"=>ctx),rows,[v];capacity_row_jvp=W.rf_capacity_callback,
        adjoint_solve=(key,context,rhs)->adj(rhs))
    @test jac["complete"]
    gradients=vec(jac["jacobian"])
    values(s)=[only(r["utilization"] for r in s.rows if r["response_id"]==id) for id in ids]
    function central(h,tag)
        plus=values(evaluate(x+h,tag*"_plus"))
        minus=values(evaluate(x-h,tag*"_minus"))
        (plus-minus)/(2h)
    end
    coarse=central(.005x,"coarse")
    fine=central(.0025x,"fine")
    fd=(4fine-coarse)/3
    errors=abs.(fd.-gradients)./max.(abs.(fd),1e-12)
    W.sensitivity_json_write(joinpath(folder,"gradient.json"),
        Dict("ids"=>ids,"coupled"=>gradients,"x"=>x,"coarse"=>coarse,"fine"=>fine,
            "extrapolated"=>fd,"relative_errors"=>errors))
    @show ids gradients coarse fine fd errors
    @test maximum(errors)<1e-3
end
end
abspath(PROGRAM_FILE)==(@__FILE__) && AttachmentCoupledTest.run(only(ARGS))
