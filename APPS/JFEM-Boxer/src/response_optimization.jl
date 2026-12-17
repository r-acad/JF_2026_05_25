# Response sizing uses the same fixed-topology, minimum-gauge property map as
# RF sizing. Only the objective and its analytic adjoint are different.
response_optimization_request(m,raw)=response_optimization_setup(m,raw).request

function response_optimization_setup(source,raw)
    is_imported_model(source)&&throw(ArgumentError("Response sizing requires a generated wing with editable dimensions"))
    raw isa AbstractDict||throw(ArgumentError("Response optimization settings must be an object"))
    m=rf_materialized_model(source)
    raw_objective=get(raw,"objective",nothing)
    raw_objective isa AbstractDict||throw(ArgumentError("Select a response objective"))
    objective=Dict{String,Any}(raw_objective)
    if get(objective,"type","")=="displacement"&&get(objective,"node_id","tip")=="tip"
        # This is a structural GRID even when the last node is an RBE3 or
        # belongs to an engine, movable surface or aerodynamic mesh.
        objective["node_id"]=find_node(m,0,nj(m.grid),m.grid.nh)
        objective["node_id"]>0||throw(ArgumentError("The upper front-spar wing-tip GRID is missing"))
    end
    for key in ("node_id","element_id")
        haskey(objective,key)||continue
        objective[key] isa Integer&&!(objective[key] isa Bool)||throw(ArgumentError("Choose a valid numeric GRID or element ID"))
    end
    cases=load_case_specs(m.params)
    ids=get(raw,"case_ids",[c.id for c in cases])
    ids isa AbstractVector&&!isempty(ids)&&all(id->id isa Integer&&!(id isa Bool)&&any(c->c.id==id,cases),ids)&&
        allunique(ids)||throw(ArgumentError("Select distinct enabled load cases for optimization"))
    variables=get(raw,"variables",nothing)
    variables isa AbstractVector&&!isempty(variables)&&all(id->id isa AbstractString,variables)&&allunique(variables)||
        throw(ArgumentError("Select distinct wing dimensions for optimization"))
    # Reuse the sensitivity eligibility checks (including formulation, mode,
    # GRID, element, component, surface and per-case follower load restrictions).
    solution=sensitivity_solution(raw)
    checked=sensitivity_request(m,Dict("solution"=>solution,"case_id"=>first(ids),
        "objective"=>objective,"variables"=>variables,"derivative_method"=>"analytic"))
    eligibility=sensitivity_solutions(m)[solution]
    for id in ids
        id in eligibility["case_ids"]||throw(ArgumentError(eligibility["case_reasons"][string(id)]))
    end
    options=get(raw,"options",Dict())
    options isa AbstractDict||throw(ArgumentError("Optimization options must be an object"))
    iterations=get(options,"max_iterations",30)
    iterations isa Integer&&!(iterations isa Bool)&&iterations>=1||throw(ArgumentError("Supply a positive iteration count"))
    move=get(options,"move_limit",.2);tolerance=get(options,"tolerance",1e-4)
    for (value,name) in ((move,"move limit"),(tolerance,"tolerance"))
        value isa Real&&!(value isa Bool)&&isfinite(value)&&0<value<=1||
            throw(ArgumentError("Optimization $name must be positive and at most 1"))
    end
    bounds=get(raw,"bounds",Any[])
    bounds isa AbstractVector&&all(b->b isa AbstractDict&&get(b,"id",nothing) in variables&&
        all(k->!haskey(b,k)||(b[k] isa Real&&!(b[k] isa Bool)&&isfinite(b[k])),("min","max")),bounds)&&
        allunique(b["id"] for b in bounds)||throw(ArgumentError("Supply one pair of finite bounds per selected dimension"))
    request=Dict{String,Any}("operation"=>"optimize","case_ids"=>Int.(ids),"solution"=>solution,
        "objective"=>checked["objective"],"variables"=>String.(variables),"bounds"=>bounds,"ties"=>get(raw,"ties",Any[]),
        "options"=>Dict{String,Any}("max_iterations"=>Int(iterations),"move_limit"=>Float64(move),"tolerance"=>Float64(tolerance)))
    physical=rf_selected_variables(m,request)
    all(d->d["sizing_variable"],physical)||throw(ArgumentError("Select dimensions, not material constants, for response optimization"))
    design=rf_design_map(physical,request["ties"])
    (;m,request,design)
end

# The modal solver returns lambda = omega^2. Transform both the value and
# derivative to Hz before applying any objective scaling or convergence test.
function response_optimization_measure(kind,base)
    if kind=="frequency_eigenvalue"
        omega=sqrt(base.value)
        return (value=omega/(2pi),factor=1/(4pi*omega),unit="Hz")
    elseif kind=="buckling_factor"
        return (value=base.value,factor=1.,unit="1")
    end
    (value=abs(base.value),factor=sign(base.value),unit=base.unit)
end

function response_optimization_gradient(native,state,objective,solution,design,x;cancelled)
    nonlinear=solution=="106"
    forward=state.forward;wing=state.wing
    context=if solution=="101"
        Base.invokelatest(sensitivity_static_context,native,forward,wing,objective;analytic=true)
    else
        builder=nonlinear ? sensitivity_nonlinear_context : sensitivity_eigen_context
        Base.invokelatest(builder,native,forward,wing,objective;analytic=true,cancelled)
    end
    cache=nonlinear ? nothing : sensitivity_analytic_prepare(native,context,wing,objective)
    column=Float64[]
    for (variable,value) in zip(design.physical,design.P*x)
        cancelled()&&throw(InterruptException())
        # Keep the as-authored values in the output dimension updates.
        d=merge(variable,Dict("value"=>value))
        sample=nonlinear ? sensitivity_nonlinear_derivative(native,context,wing,d;cancelled) :
            sensitivity_analytic_derivative(native,context,wing,d,cache;cancelled)
        isfinite(sample["value"])||error("Nonfinite derivative for $(d["label"])")
        push!(column,state.factor*sample["value"])
    end
    transpose(design.P)*column
end

function response_optimization_evaluation(m,request,design,x,dir;native,solve,cancelled,progress,frozen_loads)
    params=deepcopy(m.params)
    for (variable,value) in zip(design.physical,design.P*x)
        sensitivity_set!(params,variable,value)
    end
    validate_params(params)
    model=sensitivity_model(m,params)
    mass=weights_payload(model;include_mass_properties=false)["totals"]["structure_mass_kg"]
    objective=request["objective"];kind=objective["type"];solution=request["solution"]
    maximize=kind in ("frequency_eigenvalue","buckling_factor")
    mkpath(dir)
    cases=Dict{String,Any}[]
    critical=nothing
    for spec in load_case_specs(params)
        spec.id in request["case_ids"]||continue
        cancelled()&&throw(InterruptException())
        message="Solving case $(spec.id), $(spec.label), SOL$solution"
        progress(Dict("phase"=>"forward","event"=>"case_solve_started","case_id"=>spec.id,
            "case_label"=>spec.label,"detail"=>message,"log_message"=>message))
        p=deepcopy(spec.params);p["loads.label"]=spec.label;p["output.solution"]=solution
        maximize&&(p["output.n_modes"]=min(24,max(objective["mode"]+4,6)))
        wing=sensitivity_model(model,p)
        loads=get!(frozen_loads,spec.id) do
            aerodynamic_loads(wing)
        end
        path=joinpath(dir,"case_$(spec.id).bdf")
        open(path,"w") do io
            write_deck(IOContext(io,:full_precision=>true),wing;frozen_load_cases=[(id=1,label=spec.label,params=p,loads)])
        end
        forward=solve(path)
        solution=="106"&&Base.invokelatest(sensitivity_nonlinear_supported_model,native,forward["model"],objective)
        # Re-evaluate the selected rank at each trial. Mode 1 continues to
        # represent the lowest extracted mode even after an order change.
        base=sensitivity_response(forward,wing,objective)
        measure=response_optimization_measure(kind,base)
        push!(cases,Dict("id"=>spec.id,"label"=>spec.label,"solution"=>solution,
            "objective_value"=>measure.value,"objective_unit"=>measure.unit,
            "response_value"=>base.value,"response_unit"=>base.unit,"mode"=>base.mode))
        # Keep only the governing forward state, not one stiffness matrix per
        # case. At a tie either active derivative is a valid subgradient. The
        # line search must improve the actual envelope across *all* cases.
        if critical===nothing||(maximize ? measure.value<critical.value : measure.value>critical.value)
            critical=(;forward,wing,id=spec.id,label=spec.label,measure...)
        end
    end
    (;mass,params,cases,critical)
end

"""Optimize the worst selected response with full FE line searches.
Use a single shared bounded design. Every accepted step must reduce the worst
absolute static response or increase the smallest selected frequency/factor.
"""
function compute_response_optimization(source,raw,directory;native,solve,progress=_ -> nothing,cancelled=()->false)
    cancelled()&&throw(InterruptException())
    (;m,request,design)=response_optimization_setup(source,raw)
    objective=request["objective"];kind=objective["type"];solution=request["solution"]
    options=request["options"];tolerance=options["tolerance"]
    maximize=kind in ("frequency_eigenvalue","buckling_factor")
    label=kind=="frequency_eigenvalue" ? "frequency of mode $(objective["mode"])" :
        kind=="buckling_factor" ? "buckling factor of mode $(objective["mode"])" :
        kind=="displacement" ? "absolute $(objective["component"]) displacement at GRID $(objective["node_id"])" :
        "absolute $(objective["component"]) stress at element $(objective["element_id"])"
    sense=maximize ? -1. : 1.
    initial=Float64[v["value"] for v in design.variables]
    lower=Float64[v["lower_bound"] for v in design.variables]
    upper=Float64[v["upper_bound"] for v in design.variables]
    x=clamp.(initial,lower,upper)
    frozen_loads=Dict{Int,Any}()
    evaluations=0;derivatives=0;forward_solves=0
    function solve_case(path)
        forward_solves+=1
        solve(path)
    end
    function evaluate(values,tag)
        cancelled()&&throw(InterruptException())
        state=response_optimization_evaluation(m,request,design,values,joinpath(directory,tag);
            native,solve=solve_case,cancelled,progress,frozen_loads)
        evaluations+=1
        state
    end
    function report(event,message,details=Dict();phase="optimization")
        progress(merge(Dict("phase"=>phase,"event"=>event,"detail"=>message,"log_message"=>message),details))
    end
    report("start","Optimizing $label across $(length(request["case_ids"])) load case(s) with $(length(x)) design dimensions")
    current=evaluate(initial,"baseline")
    initial_mass=current.mass;initial_objective=current.critical.value
    projected=x!=initial
    projected&&(current=evaluate(x,"bounded_start"))
    history=Dict{String,Any}[]
    function summary(state)
        critical=state.critical
        active=[v["id"] for (i,v) in enumerate(design.variables) if x[i]<=lower[i]||x[i]>=upper[i]]
        Dict{String,Any}("mass"=>state.mass,"weight_n"=>WEIGHT_GRAVITY*state.mass,"mass_change_kg"=>state.mass-initial_mass,
            "mass_change_percent"=>100*(state.mass/initial_mass-1),"objective_value"=>critical.value,
            "objective_unit"=>critical.unit,"critical_case_id"=>critical.id,"critical_case_label"=>critical.label,
            "active_bound_count"=>length(active),"active_bounds"=>active,"design"=>copy(x),"evaluations"=>evaluations)
    end
    function record(iteration,step)
        row=summary(current);critical=current.critical
        merge!(row,Dict("iteration"=>iteration,"step"=>step,"load_cases"=>current.cases))
        push!(history,row)
        message="Iteration $iteration, $label $(rf_sizing_number(critical.value)) $(critical.unit), "*
            "limiting case $(critical.id) ($(critical.label)), mass $(rf_sizing_number(current.mass)) kg, "*
            "weight $(rf_sizing_number(row["weight_n"])) N at 1 g, "*
            "$(row["active_bound_count"])/$(length(x)) dimensions at a bound"
        report("iteration",message,row)
    end
    record(0,0.)
    reason="iteration_limit"
    for iteration in 1:options["max_iterations"]
        cancelled()&&throw(InterruptException())
        critical=current.critical
        if iszero(critical.value)
            reason="zero_response"
            break
        end
        report("gradient","Computing the analytic gradient of $label for limiting case $(critical.id)")
        g=response_optimization_gradient(native,critical,objective,solution,design,x;cancelled)
        derivatives+=1
        # Work in relative dimension and response units so stiffness,
        # displacement, frequency and stress magnitudes do not set step size.
        scale=max.(abs.(x),1e-12)
        gradient=sense.*g.*scale./critical.value
        direction=clamp.(-gradient,(lower.-x)./scale,(upper.-x)./scale)
        projected_norm=norm(direction,Inf)
        history[end]["projected_gradient_norm"]=projected_norm
        if projected_norm<=tolerance
            reason="projected_gradient"
            break
        end
        delta=clamp.(x.+scale.*direction.*(options["move_limit"]/projected_norm),lower,upper).-x
        accepted=false;failure=nothing;valid_trials=0
        for line in 0:11
            step=0.5^line
            trial=clamp.(x.+step.*delta,lower,upper)
            trial==x&&break
            candidate=try
                evaluate(trial,"trial")
            catch err
                # A trial may invalidate a cross section, fail nonlinear
                # equilibrium or meet an unresolved modal cluster. Retry it
                # with a shorter step, never substituting a linear estimate.
                (cancelled()||!(err isa Union{ArgumentError,DomainError,ErrorException}))&&rethrow()
                failure=err
                report("trial_rejected","Rejected step $step at iteration $iteration. "*sprint(showerror,err))
                continue
            end
            valid_trials+=1
            improvement=sense*(critical.value-candidate.critical.value)
            if improvement>0&&improvement>=-1e-4*sense*dot(g,trial.-x)
                x=trial;current=candidate;accepted=true
                record(iteration,step)
                break
            end
        end
        if !accepted
            valid_trials==0&&failure!==nothing&&throw(failure)
            reason="line_search_stalled"
            break
        end
    end
    report("verification_started","Independently solving the final design across every selected case";phase="final_verification")
    verified=evaluate(x,"final_verification")
    for (before,after) in zip(current.cases,verified.cases)
        before["id"]==after["id"]&&isapprox(before["objective_value"],after["objective_value"];rtol=1e-5,atol=1e-12)||
            error("Independent response verification failed for case $(before["id"])")
    end
    converged=reason in ("zero_response","projected_gradient")
    result=summary(verified)
    stop_note=reason=="zero_response" ? "The response reached zero." :
        reason=="projected_gradient" ? "The remaining improvements within the bounds are below the search tolerance." :
        reason=="iteration_limit" ? "The iteration limit was reached before convergence." :
        "No trial step improved the governing response."
    report("verification_completed","The independent FE check passed. $stop_note Final $label $(rf_sizing_number(verified.critical.value)) $(verified.critical.unit), "*
        "mass $(rf_sizing_number(verified.mass)) kg, weight $(rf_sizing_number(result["weight_n"])) N at 1 g, "*
        "limiting case $(verified.critical.id)",result;phase="final_verification")
    merge!(result,Dict("format"=>"jfem-response-sizing-1","operation"=>"optimize","request"=>request,
        "objective"=>objective,"solution"=>solution,"initial_objective"=>initial_objective,"initial_mass"=>initial_mass,
        "direction"=>maximize ? "maximize" : "minimize","method"=>"projected_analytic_adjoint",
        "status"=>converged ? "converged" : "not_converged","termination_reason"=>reason,"converged"=>converged,
        "initial_design_projected_to_bounds"=>projected,"history"=>history,"load_cases"=>verified.cases,
        "variables"=>design.variables,"dimension_updates"=>rf_optimization_dimension_updates(design,x),
        "optimized_params"=>verified.params,"source_study_signatures"=>rf_signatures(source,request),
        "verified"=>true,"final_verification"=>Dict("complete"=>true,"independent_forward_solve"=>true,
            "objective_value"=>verified.critical.value,"load_cases"=>verified.cases),
        "model_modified"=>false,"study_saved"=>false,
        "metadata"=>Dict("full_equilibrium_evaluations"=>evaluations,"fixed_force_estimate"=>false,
            "analytic_gradients"=>derivatives,"forward_solves"=>forward_solves,
            "load_case_policy"=>maximize ? "Minimum selected modal response across cases" : "Maximum absolute response across cases")))
    sensitivity_json_write(joinpath(directory,"optimized_parameters.json"),verified.params)
    rf_json_safe(result)
end
