# Full-equilibrium RF assessment/sizing orchestration. This is independent of
# browser preview state; every derivative belongs to an accepted native solve.
const RF_DERIVATIVE_VERSION=1
include("rf_ritz_audit.jl")
include("rf_ritz_repair.jl")

function rf_json_safe(value)
    value isa Real&&return isfinite(value) ? value : nothing
    value isa AbstractMatrix&&return [rf_json_safe(collect(row)) for row in eachrow(value)]
    value isa AbstractDict&&return Dict(string(k)=>rf_json_safe(v) for (k,v) in value if !startswith(string(k),"_")&&!(v isa Function))
    value isa NamedTuple&&return Dict(string(k)=>rf_json_safe(v) for (k,v) in pairs(value) if !(v isa Function))
    value isa Union{AbstractVector,Tuple}&&return rf_json_safe.(collect(value))
    value isa Function&&return nothing
    value
end

function rf_signatures(m,request=Dict())
    assessment=Dict("policy"=>assessment_policy_payload(m.params),
        "allowables"=>get(m.params,"materials.allowables",Any[]),
        "fixities"=>Dict(k=>v for (k,v) in m.params if occursin("fixity",k)),
        "method"=>get(request,"method","maximum"),"percentile"=>get(request,"percentile",95),
        "cases"=>get(request,"case_ids",Any[]),"version"=>RF_DERIVATIVE_VERSION)
    if get(request,"operation","")=="optimize"
        assessment["required_rf"]=get(get(request,"options",Dict()),"minimum_rf",1.)
        assessment["response_ids"]=get(request,"response_ids",String[])
        aero=aeroelastic_options(get(request,"options",Dict()))
        aero["aero_strategy"]=="A"||(assessment["aeroelastic"]=aero)
    end
    hashvalue(x)=bytes2hex(SHA.sha256(JSON.json(sensitivity_canonical(x))))
    Dict("equilibrium"=>sensitivity_model_signature(m),
        "assessment"=>hashvalue(assessment),"design"=>hashvalue(Dict("variables"=>get(request,"variables",Any[]),
            "ties"=>get(request,"ties",Any[]),"bounds"=>get(request,"bounds",Any[]),"version"=>RF_DERIVATIVE_VERSION)))
end

"""Materialize inherited local dimensions at their unchanged physical values.
This makes the optimizer map explicit: selecting a local variable cannot
silently change which properties a shared default controls on the next step.
The authored Study and its minimum gauges are not mutated.
"""
function rf_materialized_model(m)
    is_imported_model(m)&&return m
    local_variables=[d for d in sensitivity_catalog(m;allow_semismooth=true)["variables"] if
        (haskey(d,"component_key")||haskey(d,"panel_key"))&&get(d,"inherited",false)]
    isempty(local_variables)&&return m
    parameters=deepcopy(m.params)
    for d in local_variables;sensitivity_set!(parameters,d,d["value"]);end
    sensitivity_model(m,parameters)
end

function rf_design_catalog(m;materialize=true)
    materialize&&(m=rf_materialized_model(m))
    catalog=sensitivity_catalog(m;allow_semismooth=true);variables=Any[]
    for raw in catalog["variables"]
        d=copy(raw);path=d["path"]
        field=length(path)>1 ? string(last(path)) : last(split(get(d,"field_key",string(last(path))),'.'))
        field=="square_side"&&(field="side")
        floors=Float64[]
        if get(d,"unit","")=="m"
            for pid in get(d,"pids",Int[])
                gauge=try property_minimum_gauge(m.params,pid) catch;nothing;end
                gauge===nothing&&continue
                for dimension in get(gauge,"dimensions",Any[])
                    last(split(dimension["field"],'.'))==field&&push!(floors,Float64(dimension["minimum_m"])/d["scale"])
                end
            end
            d["lower_bound"]=isempty(floors) ? Float64(d["value"]) : maximum(floors)
            d["upper_bound"]=max(5Float64(d["value"]),5d["lower_bound"],1e-8)
            d["sizing_variable"]=true
        else
            # Material changes require deliberate selection and explicit bounds;
            # reducing E or density is not an automatic sizing mechanism.
            d["lower_bound"]=Float64(d["value"]);d["upper_bound"]=Float64(d["value"])
            d["sizing_variable"]=false
        end
        d["min"]=d["lower_bound"];d["max"]=d["upper_bound"]
        push!(variables,d)
    end
    cases=[Dict("id"=>c.id,"label"=>c.label,"solution"=>string(get(c.params,"output.solution","101")),
        "available"=>string(get(c.params,"output.solution","101")) in ("101","106")&&
            !get(c.params,"loads.follower_forces",false),
        "reason"=>get(c.params,"loads.follower_forces",false) ? "RF derivatives require fixed-direction loads; follower-load tangents are not enabled" :
            string(get(c.params,"output.solution","101")) in ("101","106") ? "" :
            "RF sizing requires physical SOL101 or supported full-load SOL106 results, rather than normalized eigenmodes")
        for c in load_case_specs(m.params)]
    merge(catalog,Dict("variables"=>variables,"cases"=>cases,"rf_derivative_version"=>RF_DERIVATIVE_VERSION,
        "capabilities"=>Dict("SOL101"=>true,"SOL106"=>true,"fixed_geometry"=>true,
            "frozen_aerodynamics"=>true,"structural_inertia"=>true,"inertia_relief"=>false,
            "aeroelastic_derivatives"=>false,"mass_aero_strategies"=>["A","B","C","D"],"imported_engineering_criteria"=>false),
        "note"=>"True equilibrium sensitivities of physical RF criteria. No fixed-force preview or finite-difference fallback. Unsupported states remain explicitly unassessed."))
end

function rf_optimization_options(options,response_ids)
    settings=Dict{String,Any}(string(k)=>v for (k,v) in options)
    optimizer=get(settings,"optimizer","al")
    optimizer in ("al","slp") || throw(ArgumentError("Choose augmented Lagrangian (al) or sequential linear programming (slp) for mass sizing"))
    settings["optimizer"]=optimizer
    merge!(settings,aeroelastic_options(options))
    controls=rf_sizing_controls(get(settings,"minimum_rf",1.),get(settings,"active_percentile",10.))
    all_rf=get(settings,"all_rf_constraints",isempty(response_ids))
    all_rf isa Bool||throw(ArgumentError("All RF constraints must be true or false"))
    all_rf||!isempty(response_ids)||throw(ArgumentError("Choose all RF checks or select specific physical constraints"))
    settings["all_rf_constraints"]=all_rf
    if optimizer=="slp" && all_rf
        settings["ritz_max_repairs"]=rf_ritz_limit(get(settings,"ritz_max_repairs",3))
    else
        delete!(settings,"ritz_max_repairs")
    end
    settings["minimum_rf"]=controls.required_rf
    settings["active_percentile"]=controls.active_percentile
    settings
end

function rf_request(m,raw)
    raw isa AbstractDict||throw(ArgumentError("RF derivative request must be an object"))
    request=Dict{String,Any}(string(k)=>v for (k,v) in raw if k!="parameters"&&k!="params")
    options=get(request,"options",Dict())
    options isa AbstractDict||throw(ArgumentError("RF options must be an object"))
    for field in ("bounds","block_size","method","percentile")
        haskey(request,field)||!haskey(options,field)||(request[field]=options[field])
    end
    operation=String(get(request,"operation","jacobian"))
    operation in ("jacobian","jvp","vjp","directional","optimize","assess")||throw(ArgumentError("Unknown RF derivative operation"))
    request["operation"]=operation
    quantity=String(get(request,"quantity","utilization"))
    quantity in ("utilization","rf","reserve_factor")||throw(ArgumentError("Choose utilization or RF derivatives"))
    request["quantity"]=quantity=="reserve_factor" ? "rf" : quantity
    catalog=rf_design_catalog(m);lookup=Dict(d["id"]=>d for d in catalog["variables"])
    ids=String.(get(request,"variables",String[]))
    operation=="assess"||!isempty(ids)||throw(ArgumentError("Select at least one physical dimension"))
    length(unique(ids))==length(ids)&&all(id->haskey(lookup,id),ids)||throw(ArgumentError("Selected RF variables are duplicated or no longer control this model"))
    request["variables"]=ids
    response_ids=String.(get(request,"response_ids",String[]))
    if operation=="optimize"
        options=rf_optimization_options(options,response_ids)
        request["options"]=options
        options["all_rf_constraints"]&&(response_ids=String[])
    end
    length(unique(response_ids))==length(response_ids)||throw(ArgumentError("Select distinct physical RF responses"))
    request["response_ids"]=response_ids
    for field in ("direction","weights")
        values=get(request,field,nothing);values===nothing&&continue
        values isa AbstractVector&&all(v->v isa Real&&!(v isa Bool)&&isfinite(v),values)||
            throw(ArgumentError("RF $field must be a vector of finite numbers"))
    end
    cases=load_case_specs(m.params);case_ids=get(request,"case_ids",[c.id for c in cases])
    case_ids isa AbstractVector&&!isempty(case_ids)||throw(ArgumentError("Select at least one load case"))
    length(unique(string.(case_ids)))==length(case_ids)||throw(ArgumentError("RF load case IDs must be distinct"))
    all(id->any(c->string(c.id)==string(id),cases),case_ids)||throw(ArgumentError("A requested RF load case is no longer enabled"))
    all(c->!(string(c.id) in string.(case_ids))||string(get(c.params,"output.solution","101")) in ("101","106"),cases)||
        throw(ArgumentError("RF derivatives require physical SOL101 or supported full-load SOL106 results"))
    operation!="assess"&&any(c->string(c.id) in string.(case_ids)&&get(c.params,"loads.follower_forces",false),cases)&&
        throw(ArgumentError("RF derivatives require fixed-direction loads in SOL101 and SOL106; design-dependent follower-load tangents are not silently omitted"))
    request["case_ids"]=case_ids
    if get(options,"aero_strategy","A")!="A"
        operation=="optimize"||throw(ArgumentError("Aeroelastic updates are available for RF mass optimization only."))
        for case in cases
            string(case.id) in string.(case_ids)||continue
            get(case.params,"loads.method","")=="vortex_lattice"||
                throw(ArgumentError("Load case $(case.id) needs vortex-lattice loads for aeroelastic updates. Choose strategy A to keep prescribed loads."))
        end
    end
    block=Int(get(request,"block_size",32));1<=block<=256||throw(ArgumentError("RF block size must be between 1 and 256"))
    request["block_size"]=block;request["version"]=RF_DERIVATIVE_VERSION
    request
end

function rf_optimization_dimension_updates(design,final_values)
    physical_values=design.P*final_values
    lower=design.P*Float64[variable["lower_bound"] for variable in design.variables]
    upper=design.P*Float64[variable["upper_bound"] for variable in design.variables]
    updates=Dict{String,Any}[]
    for (index,variable) in enumerate(design.physical)
        update=Dict{String,Any}()
        for key in ("id","label","unit","path","pids","component_key","panel_key","field_key","scale","layout_token")
            haskey(variable,key)&&(update[key]=variable[key])
        end
        initial=Float64(variable["value"])
        optimized=Float64(physical_values[index])
        merge!(update,Dict("initial_value"=>initial,"optimized_value"=>optimized,
            "lower_bound"=>lower[index],"upper_bound"=>upper[index],
            "membership_pids"=>get(variable,"membership_pids",get(variable,"pids",Int[])),
            "change"=>optimized-initial,"change_percent"=>iszero(initial) ? nothing : 100*(optimized/initial-1)))
        push!(updates,update)
    end
    updates
end

"""Install independently verified constraints without reusing stale KKT claims."""
function rf_finalize_optimization_constraints!(result,constraint_policy,verified_constraints;
        tolerance=1e-4,checkpoint=_ -> nothing,progress=_ -> nothing)
    all_rf=get(result,"all_rf_constraints",false)
    all_rf&&(tolerance=0.)
    rf_sizing_check_rows(verified_constraints;require_status=all_rf)
    ids=String[row["response_id"] for row in verified_constraints]
    ids==String.(result["response_ids"])||throw(ArgumentError("Final independent RF response membership changed"))
    prior_policy=rf_sizing_constraint_policy(result)
    metadata=rf_optimization_policy_metadata(constraint_policy)
    replacement=rf_sizing_constraint_policy(merge(result,metadata))
    changed=rf_sizing_policy_changed(prior_policy,replacement)
    utilization=Float64[row["utilization"] for row in verified_constraints]
    all(v->isfinite(v)&&v>=0,utilization)||throw(ArgumentError("Invalid utilization in final RF verification"))
    required=get(result,"required_rf",1.)
    result["response_ids"]=ids;result["utilizations"]=utilization
    summary=rf_sizing_constraint_summary(Dict("utilizations"=>utilization,"response_ids"=>ids,
        "all_rf_constraints"=>all_rf,
        "required_rf"=>required,"active_percentile"=>get(result,"active_percentile",10.),"_rows"=>verified_constraints))
    merge!(result,summary)
    result["feasible"]=all_rf ? summary["violated_constraint_count"]==0 : required*maximum(utilization)<=1+tolerance
    result["final_verification"]=merge(summary,Dict("complete"=>true,"feasibility_tolerance"=>tolerance,
        "feasible"=>result["feasible"],"independent_forward_solve"=>true,
        "certified_bound_response_ids"=>metadata["certified_bound_response_ids"],
        "constraint_revision"=>constraint_policy.revision,"constraint_policy_changed"=>changed,
        "scope"=>all_rf ? "All physical RF criteria in every selected load case" : "Selected physical criteria and load cases"))
    result["converged"]&&!result["feasible"]&&(result["termination_reason"]="final_verification_below_target")
    result["converged"]=result["converged"]&&result["feasible"]&&!changed
    result["stationarity_constraint_revision"]=prior_policy.revision
    result["kkt_valid_for_final_constraint_policy"]=!changed
    merge!(result,metadata)
    if changed
        result["termination_reason"]="final_verification_constraint_policy_changed"
        result["multipliers"]=zeros(length(ids));result["penalty"]=1.
        result["best_feasible"]=nothing
        entry=Dict{String,Any}("trigger"=>"independent_final_verification","previous_revision"=>prior_policy.revision,
            "constraint_revision"=>constraint_policy.revision,
            "certified_bound_response_ids"=>metadata["certified_bound_response_ids"],"accepted_design"=>copy(result["design"]))
        push!(result["constraint_policy_history"],entry)
        result["constraint_policy_restarts"]=length(result["constraint_policy_history"])
        added=length(setdiff(replacement.ids,prior_policy.ids))
        message="Final independent verification required $added additional certified conservative plate check(s). Feasibility is reassessed, but stationarity under the new constraint policy is not verified; resume sizing to establish convergence"
        progress(merge(Dict("phase"=>"final_verification","event"=>"constraint_policy_changed",
            "detail"=>message,"log_message"=>message),entry))
        checkpoint(Dict("design"=>copy(result["design"]),"multipliers"=>copy(result["multipliers"]),
            "required_rf"=>required,"active_percentile"=>get(result,"active_percentile",10.),
            "penalty"=>result["penalty"],"mass_scale"=>result["mass_scale"],"kkt_scale"=>result["kkt_scale"],
            "response_ids"=>ids,"history"=>result["history"],
            "constraint_revision"=>constraint_policy.revision,
            "certified_bound_response_ids"=>metadata["certified_bound_response_ids"],
            "constraint_policy_history"=>result["constraint_policy_history"]))
    end
    result["status"]=result["converged"] ? "complete" : "partial"
    result["maximum_utilization"]=maximum(utilization)
    result["constraint_violation"]=max(0.,required*maximum(utilization)-1.)
    utilization
end

function rf_optimization_gradient_progress(progress,event;case_count,design_variable_count,
        physical_dimension_count,active_constraint_count=0,adjoint_rhs=0)
    phase="gradient"
    if event===:preparation
        name="gradient_preparation"
        message="Preparing sizing gradients for $design_variable_count independent dimensions ($physical_dimension_count physical dimensions) across $case_count load case(s)"
    elseif event===:mass_ready
        name="mass_gradient_ready"
        message="Structural mass gradient ready for $design_variable_count independent sizing dimensions"
    elseif event===:weights&&iszero(active_constraint_count)
        name="mass_gradient_only"
        message="Current RF adjoint weights are zero; this step uses the structural mass gradient. No RF adjoint RHS is required"
    elseif event===:weights
        phase="adjoint";name="adjoint_gradient_started"
        message="Preparing weighted RF adjoint gradient for $active_constraint_count active constraint(s) across $case_count selected load case(s)"
    elseif event===:adjoint_ready
        phase="adjoint";name="adjoint_gradient_ready"
        message="Weighted RF gradient ready; $adjoint_rhs adjoint right-hand side(s) solved for $active_constraint_count active constraint(s)"
    else
        throw(ArgumentError("Unknown sizing gradient progress event"))
    end
    data=Dict{String,Any}("phase"=>phase,"event"=>name,"detail"=>message,"log_message"=>message,
        "case_count"=>case_count,"design_variable_count"=>design_variable_count,
        "physical_dimension_count"=>physical_dimension_count,"active_constraint_count"=>active_constraint_count)
    event===:adjoint_ready&&(data["adjoint_rhs"]=adjoint_rhs)
    progress(data)
end

"""Differentiate selected rows of one accepted equilibrium, preserving its plate
bases and the exact physical ordering of the primal constraints."""
function rf_sizing_derivative_rows!(cache,state,rows,indices;progress=_ -> nothing,cancelled=()->false)
    needed=filter(i->!haskey(cache,i),indices)
    ids=String[];bases=Dict{String,Any}()
    for i in needed
        cancelled()&&throw(InterruptException())
        row=rows[i];id=row["response_id"]
        if get(row,"certified_bound",false)
            # Rebuild the same certificate that supplied the primal RF.
            cache[i]=rf_conservative_plate_response(state.rows[i];
                strengthened=get(row,"basis_id","")=="all_modes_poincare_hessian_bound_v1")
        else
            push!(ids,id)
            modes=get(row,"selected_modes",nothing)
            modes===nothing||isempty(modes)||(bases[id]=[Tuple(Int.(mode)) for mode in modes])
        end
    end
    if !isempty(ids)
        input=merge(state.input,Dict("response_ids"=>ids,"restrict_responses"=>true))
        assessment=rf_assessment_values(input;derivatives=true,frozen_bases=bases,progress,cancelled)
        lookup=Dict(r["response_id"]=>r for r in assessment["responses"])
        for i in needed
            haskey(cache,i)||(cache[i]=lookup[rows[i]["response_id"]])
        end
    end
    for i in needed
        row=cache[i]
        row["status"]=="ok"&&rf_derivative_row_status(row)!="unavailable"||
            throw(ArgumentError("No supported derivative for active constraint $(row["response_id"]): $(get(row,"reason","inspect branch or basis status"))"))
        isapprox(row["utilization"],rows[i]["utilization"];rtol=1e-8,atol=1e-12)||
            throw(ArgumentError("Active RF derivative does not reproduce the assessed constraint $(row["response_id"])"))
    end
    [cache[i] for i in indices]
end

function rf_sizing_check_cases(rows,case_ids,excluded=Any[])
    isempty(excluded)||throw(ArgumentError("All-RF sizing cannot exclude requested cases: "*
        join([string(get(c,"case_id","?")," ",get(c,"reason","unavailable")) for c in excluded],", ")))
    scopes=Dict(string(id)=>Set{String}() for id in case_ids)
    for row in rows
        id=string(row["case_id"]);scope=get(row,"physical_criterion_id",nothing)
        haskey(scopes,id)&&scope isa AbstractString&&!isempty(scope)||
            throw(ArgumentError("Every sizing RF must identify its physical criterion and selected load case"))
        push!(scopes[id],scope)
    end
    !isempty(scopes)&&!isempty(first(values(scopes)))&&allequal(values(scopes))||
        throw(ArgumentError("All-RF sizing needs every physical RF criterion in every selected load case"))
end

function rf_sizing_check_rows(rows;require_status=true)
    isempty(rows)&&throw(ArgumentError("Sizing requires at least one RF constraint"))
    for row in rows
        value=get(row,"utilization",nothing)
        if get(row,"status",require_status ? nothing : "ok")!="ok"||get(row,"complete",true)!==true||
                get(row,"approximation",false)===true||get(row,"converged",true)===false||
                !(value isa Real&&!(value isa Bool)&&isfinite(value)&&value>=0)
            throw(ArgumentError("Sizing requires complete RF coverage for $(get(row,"response_id","unknown constraint")): "*
                string(get(row,"reason","invalid or incomplete assessment"))))
        end
    end
end

function compute_rf_optimization(m,request,directory,design;native,solve,progress=_ -> nothing,cancelled=()->false)
    options=rf_optimization_options(get(request,"options",Dict()),get(request,"response_ids",String[]))
    minimum_rf=options["minimum_rf"];active_percentile=options["active_percentile"]
    all_rf=options["all_rf_constraints"];frozen_loads=Dict{String,Any}()
    aero=aeroelastic_metadata(options)
    strategy=aero["strategy"]
    if strategy!="A"
        aero["julia_version"]=string(VERSION)
        aero["vlm_version"]=string(pkgversion(VortexLattice))
    end
    if strategy=="D"
        aero["adjoint_version"]=string(pkgversion(JFEMAeroAdjoint))
        aero["load_jacobians"]=0
        aero["derivative_factorizations"]=0
        aero["maximum_load_replay_error"]=0.
    end
    restart=get(request,"restart",nothing)
    adaptive=options["optimizer"]=="slp" && all_rf
    budget=get(options,"ritz_max_repairs",0)
    first_round=restart===nothing ? 0 : rf_ritz_limit(get(restart,"ritz_round",0))
    saved_policy=restart===nothing ? Dict() : get(restart,"ritz_policy",Dict())
    ritz_policy=Ref(rf_ritz_policy(saved_policy))
    ritz_round=Ref(first_round)
    searches=Tuple{Int,Any}[]
    baseline=Ref{Union{Nothing,Float64}}(restart===nothing ? nothing : get(restart,"ritz_initial_mass",nothing))
    if baseline[]!==nothing && !(isfinite(baseline[]) && baseline[]>0)
        throw(ArgumentError("Invalid original mass in the sizing checkpoint"))
    end
    if restart!==nothing
        get(restart,"optimizer","al")==options["optimizer"] ||
            throw(ArgumentError("This checkpoint belongs to a different sizing algorithm. Restore its algorithm or start a new optimization."))
        aeroelastic_options(get(restart,"aeroelastic_options",Dict()))==aeroelastic_options(options)||
            throw(ArgumentError("Resume with the saved aerodynamic strategy and tolerances or start a new optimization."))
    end
    evaluations=Ref(0);last_design=Ref{Any}(nothing);cached=Ref{Any}(nothing)
    initial_ids=Ref{Any}(nothing);constraint_policy=RFOptimizationConstraintPolicy(get(request,"restart",nothing))
    base_request=merge(request,Dict("operation"=>"jacobian","quantity"=>"utilization"))
    all_rf&&(base_request["response_ids"]=String[])
    cases=[case for case in load_case_specs(m.params) if string(case.id) in string.(request["case_ids"])]
    function counted_solve(path)
        aero["structural_solves"]+=1
        solve(path)
    end
    function refresh_loads(iteration,steps,trigger)
        empty!(frozen_loads)
        last_design[]=nothing
        cached[]=nothing
        message="Updating all aeroelastic load cases after $steps accepted sizing step(s). Rechecking the current design before continuing."
        progress(Dict("phase"=>"aeroelastic","event"=>"batch_refresh","iteration"=>iteration,
            "accepted_steps"=>steps,"trigger"=>trigger,"log_message"=>message,"detail"=>message))
    end
    function evaluate_cases(candidate,dir;verification=false)
        update=strategy in ("C","D") || (strategy=="B" && (verification || isempty(frozen_loads)))
        # A marginal RF pass can be smaller than the search's load residual.
        # Re-equilibrate at the strictest supported tolerance for final checks.
        controls=verification ? merge(options,Dict("aero_tolerance"=>aero["verification_tolerance"])) : options
        # A failed evaluation must never publish a partial set of refreshed cases.
        snapshot=update ? Dict{String,Any}() : frozen_loads
        state=rf_evaluate_design(candidate,base_request,dir;native,solve=counted_solve,progress,cancelled,
            frozen_loads=snapshot,derivatives=false,coupling=update ? controls : nothing)
        if update
            diagnostics=[state.forwards[string(case.id)].aeroelastic.diagnostics for case in cases]
            sensitivity_json_write(joinpath(dir,"aeroelastic.json"),rf_json_safe(diagnostics))
            aero["refresh_count"]+=1
            verification && (aero["final_cases"]=diagnostics)
            strategy=="B" && !verification && merge!(frozen_loads,snapshot)
        end
        state
    end
    case_descriptions=[Dict("id"=>case.id,"label"=>case.label,"solution"=>string(get(case.params,"output.solution","101"))) for case in cases]
    start_message="Minimum-mass sizing started with $(length(design.variables)) independent dimensions, $(length(design.physical)) physical dimensions and $(length(cases)) load case(s). All selected RF checks use one shared structural design. Required RF $(rf_sizing_number(minimum_rf)). Derivatives use the worst $(rf_sizing_number(active_percentile))% plus ties, binding, violated and multiplier-active constraints"
    algorithm=options["optimizer"]=="slp" ? "Sequential linear programming" : "Augmented Lagrangian"
    start_message*=". $algorithm. Aerodynamic strategy $strategy. "*aero["gradient"]*"."
    progress(Dict("phase"=>"optimization","event"=>"start","detail"=>start_message,"log_message"=>start_message,
        "design_variable_count"=>length(design.variables),"physical_dimension_count"=>length(design.physical),
        "case_ids"=>request["case_ids"],"required_rf"=>minimum_rf,"active_percentile"=>active_percentile,
        "all_rf_constraints"=>all_rf))
    for case in case_descriptions
        message="Sizing includes load case $(case["id"]), $(case["label"]), SOL$(case["solution"]); every selected strength and buckling check is enforced for this case"
        progress(Dict("phase"=>"optimization","event"=>"case_included","case_id"=>case["id"],
            "case_label"=>case["label"],"detail"=>message,"log_message"=>message))
    end
    function add_derivatives!(result,state)
        gradient_progress=(event;kwargs...)->rf_optimization_gradient_progress(progress,event;
            case_count=length(cases),design_variable_count=length(design.variables),
            physical_dimension_count=length(design.physical),kwargs...)
        gradient_progress(:preparation)
        contexts=state.contexts;factorizations=Dict{String,Any}();partials=Dict{Int,Any}()
        function context_for(id)
            get!(contexts,id) do
                case=state.forwards[id]
                rf_derivative_context(native,case.forward,case.wing;factorizations,progress,cancelled)
            end
        end
        first_context=context_for(string(first(cases).id))
        mass_gradient=Float64[rf_residual_design_column(native,first_context,v;cancelled).mass_derivative for v in design.physical]
        result["mass_gradient"]=transpose(design.P)*mass_gradient
        gradient_progress(:mass_ready)
        # One aerodynamic linearization per equilibrium and active load case,
        # shared by all multiplier updates at this design only.
        solvers=Dict{String,Any}()
        function coupled_transpose(id,context,rhs)
            solver=get!(solvers,id) do
                case=state.forwards[id]
                interface=case.aeroelastic
                function report(event)
                    if get(event,"event",nothing)=="load_jacobian_ready"
                        aero["load_jacobians"]+=1
                        aero["derivative_factorizations"]+=event["factorizations"]
                        aero["maximum_load_replay_error"]=max(aero["maximum_load_replay_error"],event["load_replay_error"])
                    end
                    progress(merge(event,Dict("case_id"=>case.aeroelastic.diagnostics["case_id"])))
                end
                aeroelastic_adjoint_solver(context,interface.surface,interface.q;
                    progress=report,cancelled,equilibrium_loads=case.loads)
            end
            solver(rhs)
        end
        if options["optimizer"]=="slp"
            result["jacobian_rows"]=indices->begin
                message="Linearizing $(length(indices)) RF checks for the next mass step. Every selected check will be reanalyzed on the trial wing."
                progress(Dict("phase"=>"adjoint","event"=>"slp_linearization","log_message"=>message,"detail"=>message))
                rows=rf_sizing_derivative_rows!(partials,state,result["_rows"],indices;progress,cancelled)
                for row in rows
                    context_for(rf_response_case(row))
                end
                block=rf_response_jacobian(native,contexts,rows,design.physical;
                    capacity_row_jvp=rf_capacity_callback,cancelled,progress,
                    block_size=Int(get(request,"block_size",32)),
                    adjoint_solve=strategy=="D" ? coupled_transpose : nothing)
                if !block["complete"]
                    reason=isempty(block["reasons"]) ? "Check for non-finite derivatives" : string(first(block["reasons"]))
                    throw(ArgumentError("Incomplete RF linearization. "*reason))
                end
                block["jacobian"]*design.P
            end
            return result
        end
        result["vjp"]=weights->begin
            active=count(value->!iszero(value),weights)
            gradient_progress(:weights;active_constraint_count=active)
            indices=rf_sizing_active_indices(result["utilizations"],minimum_rf,active_percentile,weights)
            result["active_constraint_count"]=length(indices)
            iszero(active)&&return zeros(length(design.variables))
            rows=rf_sizing_derivative_rows!(partials,state,result["_rows"],indices;progress,cancelled)
            for i in indices
                iszero(weights[i])||context_for(rf_response_case(result["_rows"][i]))
            end
            r=rf_vjp(native,contexts,rows,design.physical,weights[indices];
                capacity_row_jvp=rf_capacity_callback,cancelled,
                adjoint_solve=strategy=="D" ? coupled_transpose : nothing)
            active>0&&gradient_progress(:adjoint_ready;active_constraint_count=active,adjoint_rhs=r.adjoint_rhs)
            transpose(design.P)*r.values
        end
        result
    end
    function evaluate(x;need_gradient=true)
        cancelled()&&throw(InterruptException())
        if rf_optimization_cache_valid(last_design[],cached[],x,constraint_policy)
            need_gradient&&!haskey(cached[],"mass_gradient")&&add_derivatives!(cached[],cached[]["_evaluation"])
            return cached[]
        end
        params=deepcopy(m.params);physical_values=design.P*x
        for (variable,value) in zip(design.physical,physical_values);sensitivity_set!(params,variable,value);end
        validate_params(params);candidate=sensitivity_model(m,params)
        evaluations[]+=1;dir=joinpath(directory,"design_$(lpad(evaluations[],5,'0'))")
        message="Evaluating sizing design $(evaluations[]) across $(length(cases)) load case(s)"
        progress(Dict("phase"=>"optimization","event"=>"evaluation_started","evaluation"=>evaluations[],
            "detail"=>message,"log_message"=>message))
        # Reselect the native plate modes, then retain any higher orders
        # required by an independent verification in a previous round.
        state=evaluate_cases(candidate,dir)
        all_rf&&rf_sizing_check_cases(state.rows,request["case_ids"],state.assessment["excluded_cases"])
        rows=rf_optimization_policy_responses!(constraint_policy,state.rows;derivatives=false)
        rf_sizing_check_rows(rows)
        rows=rf_ritz_promoted_rows(state,rows,ritz_policy[];progress,cancelled)
        ids=String[r["response_id"] for r in rows]
        initial_ids[]===nothing ? (initial_ids[]=ids) : initial_ids[]==ids||throw(ArgumentError("Physical RF membership changed during sizing"))
        mass=weights_payload(candidate;include_mass_properties=false)["totals"]["structure_mass_kg"]
        result=Dict{String,Any}("mass"=>mass,"utilizations"=>Float64[r["utilization"] for r in rows],
            "required_rf"=>minimum_rf,"active_percentile"=>active_percentile,"all_rf_constraints"=>all_rf,
            "response_ids"=>ids,"complete"=>true,"_parameters"=>params,"_rows"=>rows,"_directory"=>dir,"_evaluation"=>state)
        merge!(result,rf_optimization_policy_metadata(constraint_policy))
        rf_ritz_allowances!(result,ritz_policy[])
        summary=rf_sizing_constraint_summary(result)
        message="Sizing design $(evaluations[]) assessed, structural mass $(rf_sizing_number(mass)) kg; "*rf_sizing_constraint_message(summary)
        progress(merge(Dict("phase"=>"optimization","event"=>"evaluation_completed","evaluation"=>evaluations[],
            "mass"=>mass,"constraint_count"=>length(rows),"detail"=>message,"log_message"=>message),summary))
        if need_gradient
            add_derivatives!(result,state)
        end
        last_design[]=copy(x);cached[]=result;result
    end
    lower=Float64[v["lower_bound"] for v in design.variables]
    upper=Float64[v["upper_bound"] for v in design.variables]
    x0=Float64[v["value"] for v in design.variables]
    signatures=rf_signatures(m,request)
    if adaptive && restart!==nothing && haskey(restart,"ritz_signatures")
        restart["ritz_signatures"]==signatures ||
            throw(ArgumentError("Restore the original wing, variables, bounds and load cases before resuming the saved Ritz search."))
        point=get(restart,"design",nothing)
        point isa AbstractVector && length(point)==length(x0) &&
            all(i->point[i] isa Real && !(point[i] isa Bool) && isfinite(point[i]) &&
                lower[i]<=point[i]<=upper[i],eachindex(x0)) ||
            throw(ArgumentError("The saved Ritz design is invalid or outside the original sizing bounds."))
        x0=Float64.(point)
    end
    tolerance=Float64(get(options,"tolerance",1e-4))
    function checkpoint(data)
        saved=merge(data,Dict{String,Any}("optimizer"=>options["optimizer"],"aeroelastic_options"=>aeroelastic_options(options)))
        if adaptive
            saved["ritz_round"]=ritz_round[]
            saved["ritz_policy"]=ritz_policy[]
            saved["ritz_initial_mass"]=something(baseline[],data["mass_scale"])
            saved["ritz_signatures"]=signatures
        end
        sensitivity_json_write(joinpath(directory,"sizing_checkpoint.json"),rf_json_safe(saved))
    end
    function search_round(start,policy,round)
        # A repaired problem must not inherit stale prices, cached analyses
        # or a Strategy B snapshot from the less resolved problem.
        ritz_round[]=round;ritz_policy[]=policy
        last_design[]=nothing;cached[]=nothing
        strategy=="B" && empty!(frozen_loads)
        sized=rf_optimize(evaluate,start;lower,upper,minimum_rf,active_percentile,all_rf_constraints=all_rf,
            optimizer=options["optimizer"],max_iterations=Int(get(options,"max_iterations",60)),
            inner_iterations=Int(get(options,"inner_iterations",5)),move_limit=Float64(get(options,"move_limit",.2)),
            feasibility_tolerance=tolerance,
            optimality_tolerance=Float64(get(options,"optimality_tolerance",all_rf ? tolerance : 1e-4)),
            progress,cancelled,checkpoint,restart=round==first_round ? restart : nothing,
            load_batch_size=strategy=="B" ? aero["batch_size"] : 0,
            refresh_loads=strategy=="B" ? refresh_loads : nothing)
        if adaptive
            baseline[]===nothing && (baseline[]=sized["initial_mass"])
            push!(searches,(round,sized))
        end
        sized
    end
    final_dir=joinpath(directory,"final_verification")
    round_dir(k)=adaptive ? joinpath(directory,"ritz_verification_$k") : final_dir
    function verify_round(sized,policy,round)
        params=deepcopy(m.params)
        for (variable,value) in zip(design.physical,design.P*sized["design"])
            sensitivity_set!(params,variable,value)
        end
        final_model=sensitivity_model(m,params)
        message="Independently solving and reassessing the sizing design across all $(length(cases)) selected load case(s)"
        strategy=="A"||(message*=". Starting from the original wing with FE/VLM tolerance $(aero["verification_tolerance"]).")
        progress(Dict("phase"=>"final_verification","event"=>"verification_started",
            "detail"=>message,"log_message"=>message,"ritz_round"=>round))
        path=round_dir(round)
        adaptive && ispath(path) && throw(ArgumentError("Use a new sizing output directory for each run"))
        state=evaluate_cases(final_model,path;verification=true)
        all_rf&&rf_sizing_check_cases(state.rows,request["case_ids"],state.assessment["excluded_cases"])
        rows=rf_optimization_policy_responses!(constraint_policy,state.rows;derivatives=false)
        rf_sizing_check_rows(rows;require_status=all_rf)
        rows=rf_ritz_promoted_rows(state,rows,policy;progress,cancelled)
        (;state,rows,params,path)
    end
    campaign=rf_ritz_repair_loop(search_round,verify_round,x0;minimum_rf,max_repairs=budget,tolerance,
        enabled=adaptive,initial_policy=saved_policy,first_round,progress,cancelled,
        save_audit=(round,test)->sensitivity_json_write(joinpath(round_dir(round),"ritz_audit.json"),rf_json_safe(test.report)))
    result=campaign.result;verification=campaign.verification
    final_x=result["design"];final_params=verification.params
    verified=verification.state;audit=verification.audit
    if adaptive
        rf_ritz_campaign_result!(result,searches,baseline[])
        mv(verification.path,final_dir)
        sensitivity_json_write(joinpath(final_dir,"ritz_repair.json"),rf_json_safe(campaign.report))
    end
    verified_constraints=audit===nothing ? verification.rows : audit.rows
    search_u=result["utilizations"]
    replay_u=Float64[r["utilization"] for r in verification.rows]
    rf_finalize_optimization_constraints!(result,constraint_policy,verified_constraints;
        tolerance,checkpoint,progress)
    result["stationarity_basis"]=aero["gradient"]
    if adaptive
        result["final_verification"]["ritz_repair"]=campaign.report
        if !isempty(campaign.policy)
            result["stationarity_basis"]*=" Stationarity refers to the repaired search inequalities including the numerical allowances."
            result["kkt_valid_for_final_constraint_policy"]=false
        end
    end
    result["final_verification"]["aeroelastic_equilibrium"]=strategy!="A"
    if strategy!="A"
        drift=maximum(abs.(replay_u.-search_u))
        result["final_verification"]["maximum_utilization_change"]=drift
        if minimum_rf*drift>tolerance && !result["final_verification"]["constraint_policy_changed"]
            result["kkt_valid_for_final_constraint_policy"]=false
            if result["converged"]
                result["converged"]=false
                result["status"]="partial"
                result["termination_reason"]="final_aeroelastic_verification_changed_utilization"
            end
            message="Tighter aeroelastic verification changed utilization by up to $(rf_sizing_number(drift)). Use a tighter search tolerance to check stationarity."
            progress(Dict("phase"=>"final_verification","event"=>"aerodynamic_drift","detail"=>message,"log_message"=>message))
        end
    end
    if strategy in ("B","C")
        result["kkt_valid_for_final_constraint_policy"]=false
        result["converged"]&&(result["termination_reason"]="feasible_frozen_load_stationary_point")
        message="Strategy $strategy checks stationarity with frozen aerodynamic loads. The final RF checks include aeroelastic equilibrium. Use D to include aerodynamic feedback in the gradient."
        progress(Dict("phase"=>"final_verification","event"=>"gradient_scope","detail"=>message,"log_message"=>message))
    end
    if audit!==nothing
        result["final_verification"]["ritz_audit"]=audit.report
        if !isempty(audit.report["basis_limit_ids"])
            result["feasible"]=false
            result["final_verification"]["feasible"]=false
            result["kkt_valid_for_final_constraint_policy"]=false
            result["converged"]=false
            result["status"]="partial"
            result["termination_reason"]="ritz_basis_limit"
            result["best_feasible"]=nothing
            message="A critical plate needs more than 2500 Ritz modes for the next check. Its margin remains unverified."
            progress(Dict("phase"=>"final_verification","event"=>"plate_resolution","detail"=>message,"log_message"=>message))
        end
        failures=audit.report["new_failures"]
        if isempty(audit.report["basis_limit_ids"]) && (failures>0 || minimum_rf*audit.report["maximum_utilization_increase"]>tolerance)
            result["kkt_valid_for_final_constraint_policy"]=false
            result["converged"]=false
            result["status"]="partial"
            result["best_feasible"]=nothing
            result["termination_reason"]=failures>0 ? "ritz_refinement_below_target" : "ritz_refinement_changed_utilization"
            message=failures>0 ? "The larger Ritz basis exposed $failures additional margin failure(s). Review the critical plates before applying this design." :
                "The larger Ritz basis changed a critical utilization beyond the sizing tolerance. Feasibility has been rechecked, but stationarity needs further study."
            progress(Dict("phase"=>"final_verification","event"=>"plate_resolution","detail"=>message,"log_message"=>message))
        end
    end
    final_summary=result["final_verification"]
    verified_message=if adaptive && campaign.report["status"]=="basis_limit"
        "could not verify the critical plates within the Ritz basis limit"
    elseif !result["final_verification"]["feasible"]
        "found checks that fail the margin policy"
    elseif adaptive && campaign.report["status"]!="passed"
        "met the RF target but left the Ritz refinement unresolved"
    else
        "passed"
    end
    final_message="Final independent verification $verified_message after $(length(result["history"])) iterations. Structural mass $(rf_sizing_number(result["mass"])) kg, change $(rf_sizing_number(result["mass_change_kg"])) kg; "*rf_sizing_constraint_message(final_summary)
    progress(merge(Dict("phase"=>"final_verification","event"=>"verification_completed",
        "detail"=>final_message,"log_message"=>final_message,"mass"=>result["mass"],
        "status"=>result["status"],"iteration"=>length(result["history"]),
        "constraint_count"=>length(verified_constraints)),final_summary))
    # Show the refined physical values in the RF map. Keep any certified
    # bound separate in the optimization constraint table.
    physical_rows=adaptive ? [get(row,"certified_bound",false) ? verified.rows[i] : row
                              for (i,row) in enumerate(verified_constraints)] : verified.rows
    merge!(result,Dict("format"=>"jfem-rf-sizing-1","operation"=>"optimize","quantity"=>"utilization",
        "all_rf_constraints"=>all_rf,"iteration_count"=>length(result["history"]),
        "variables"=>design.variables,"optimized_params"=>final_params,"responses"=>[rf_public_response(r) for r in physical_rows],
        "dimension_updates"=>rf_optimization_dimension_updates(design,final_x),"load_cases"=>case_descriptions,
        "optimization_constraints"=>[rf_public_response(r) for r in verified_constraints],
        "property_envelopes"=>rf_property_envelopes(physical_rows),
        "signatures"=>signatures,"mass_label"=>"Structural mass including fixed non-structural mass",
        "model_modified"=>false,"study_saved"=>false,"metadata"=>Dict("full_equilibrium_evaluations"=>evaluations[],
            "fixed_force_estimate"=>false,"method"=>result["method"],"optimizer"=>options["optimizer"],"aeroelastic"=>aero,
            "load_case_policy"=>"One shared design must satisfy every selected RF constraint in every selected load case")))
    sensitivity_json_write(joinpath(directory,"optimized_parameters.json"),final_params)
    rf_json_safe(result)
end

function rf_selected_variables(m,request)
    lookup=Dict(d["id"]=>copy(d) for d in rf_design_catalog(m)["variables"])
    variables=[lookup[id] for id in request["variables"]]
    bounds=get(request,"bounds",Any[])
    bounds isa AbstractDict&&(bounds=[merge(Dict("id"=>string(id)),value) for (id,value) in bounds])
    for row in bounds
        id=String(row["id"]);haskey(lookup,id)||throw(ArgumentError("Unknown bounded design variable $id"))
        d=lookup[id];lo=Float64(get(row,"min",get(row,"lower_bound",d["lower_bound"])))
        hi=Float64(get(row,"max",get(row,"upper_bound",d["upper_bound"])))
        all(isfinite,(lo,hi))&&0<=lo<=hi||throw(ArgumentError("Sizing bounds must be finite, nonnegative and ordered"))
        lo+1e-12max(1.,abs(lo))>=d["lower_bound"]||throw(ArgumentError("A sizing bound cannot reduce the Study minimum gauge for $id"))
        d["lower_bound"]=lo;d["upper_bound"]=hi;d["min"]=lo;d["max"]=hi
    end
    variables
end

"""Explicit tied-variable map. Ratios are positive and units must agree."""
function rf_design_map(variables,ties=Any[])
    N=length(variables);lookup=Dict(d["id"]=>i for (i,d) in enumerate(variables))
    assigned=falses(N);columns=Any[];ii=Int[];jj=Int[];values=Float64[]
    for (k,tie) in enumerate(ties)
        members=get(tie,"members",Any[]);!isempty(members)||throw(ArgumentError("A tied group needs member dimensions"))
        unit=nothing;value=nothing;lo=-Inf;hi=Inf;column=length(columns)+1
        for member in members
            id=member isa AbstractString ? member : member["id"]
            haskey(lookup,id)||throw(ArgumentError("Tied dimension $id is not selected"))
            i=lookup[id];assigned[i]&&throw(ArgumentError("Dimension $id belongs to more than one tied group"))
            d=variables[i];ratio=member isa AbstractString ? 1. : Float64(get(member,"ratio",1.))
            isfinite(ratio)&&ratio>0||throw(ArgumentError("Tied dimension ratios must be positive"))
            unit===nothing ? (unit=d["unit"]) : unit==d["unit"]||throw(ArgumentError("Tied dimensions need matching units"))
            v=d["value"]/ratio;value===nothing ? (value=v) : isapprox(value,v;rtol=1e-10,atol=1e-14)||throw(ArgumentError("Starting dimensions do not satisfy the selected tie ratios"))
            lo=max(lo,d["lower_bound"]/ratio);hi=min(hi,d["upper_bound"]/ratio)
            push!(ii,i);push!(jj,column);push!(values,ratio);assigned[i]=true
        end
        lo<=hi||throw(ArgumentError("Tied dimensions have incompatible bounds"))
        push!(columns,Dict("id"=>String(get(tie,"id","tie_$k")),"label"=>String(get(tie,"label","Tied group $k")),
            "value"=>value,"unit"=>unit,"lower_bound"=>lo,"upper_bound"=>hi,"min"=>lo,"max"=>hi,"members"=>members))
    end
    for (i,d) in enumerate(variables)
        assigned[i]&&continue
        push!(ii,i);push!(jj,length(columns)+1);push!(values,1.);push!(columns,d)
    end
    (;physical=variables,variables=columns,P=sparse(ii,jj,values,N,length(columns)))
end

# Sparse tie-map multiplication must not let 0*NaN spread an unavailable
# derivative into unrelated independent columns.
function rf_chain_jacobian(J,P::SparseMatrixCSC)
    out=zeros(size(J,1),size(P,2));rows=rowvals(P);values=nonzeros(P)
    for k in axes(P,2),entry in nzrange(P,k)
        out[:,k].+=values[entry].*view(J,:,rows[entry])
    end
    out
end

function rf_native_input(m,case_records;request=Dict(),metadata=nothing)
    elements=Dict{String,Any}()
    for g in m.groups
        isempty(g.eids)&&continue
        group=Dict("name"=>g.name,"kind"=>String(g.kind),"pid"=>g.pid,"properties"=>element_properties(m,g))
        for (i,eid) in enumerate(g.eids)
            elements[string(eid)]=Dict("group"=>group,"points"=>[collect(p) for p in element_points(m,g,i)])
        end
    end
    if metadata===nothing
        metadata=Dict("eulerColumns"=>stringer_euler_payload(m;compact=false),
            "stringerBlades"=>stringer_blade_payload(m),"skinBucklingPanels"=>skin_buckling_payload(m),
            "componentBuckling"=>component_buckling_payload(m))
    end
    merge(Dict{String,Any}("elements"=>elements,"cases"=>case_records,
        "attachmentChecks"=>attachment_checks(m),
        "allowables"=>get(m.params,"materials.allowables",Any[]),
        "response_ids"=>get(request,"response_ids",String[]),
        "method"=>get(request,"method","maximum"),"percentile"=>get(request,"percentile",95),
        "assessmentPolicy"=>Dict("strengthSafetyFactor"=>m.params["assessment.strength_safety_factor"],
            "bucklingPolicyFactor"=>m.params["assessment.buckling_policy_factor"]),
        "eulerFixityCoefficient"=>get(m.params,"stringers.euler_fixity_coefficient",1.),
        "skinFixityCoefficient"=>get(m.params,"stringers.skin_fixity_coefficient",1.)),metadata)
end

function rf_assessment_catalog(m,request=Dict())
    cases=Dict(string(c.id)=>Dict("analysis"=>"SOL$(get(c.params,"output.solution","101"))","static"=>true,"matches"=>true,"elementResults"=>Dict(),"label"=>c.label)
        for c in load_case_specs(m.params) if string(get(c.params,"output.solution","101")) in ("101","106"))
    input=rf_native_input(m,cases;request)
    input["catalog_only"]=true
    assessment=rf_assessment_values(input;derivatives=false)
    responses=[merge(rf_public_response(r),Dict("id"=>r["response_id"],"label"=>get(r,"label",r["physical_criterion_id"]),
        "mode"=>r["failure_mode"],"status"=>"not_analyzed")) for r in assessment["responses"]]
    merge(rf_design_catalog(m),Dict("responses"=>responses,"signatures"=>rf_signatures(m,request)))
end

function rf_case_forward(source,spec,directory;native,solve,frozen_load=nothing,coupling=nothing,progress=_ -> nothing,cancelled=()->false)
    cancelled()&&throw(InterruptException())
    params=deepcopy(spec.params);params["loads.cases"]=Any[];params["loads.label"]=spec.label
    solution=string(get(params,"output.solution","101"))
    solution in ("101","106")||throw(ArgumentError("RF derivatives require physical SOL101/SOL106 equilibrium; case $(spec.id) requests SOL$solution"))
    candidate=sensitivity_model(source,params)
    mkpath(directory);path=joinpath(directory,"baseline.bdf")
    message="Solving LIMIT load case $(spec.id), $(spec.label), SOL$solution"
    progress(Dict("phase"=>"forward","event"=>"case_solve_started","case_id"=>spec.id,
        "case_label"=>spec.label,"detail"=>message,"log_message"=>message))
    function solve_structure(applied)
        cancelled()&&throw(InterruptException())
        open(path,"w") do io
            write_deck(IOContext(io,:full_precision=>true),candidate;
                frozen_load_cases=[(id=1,label=spec.label,params,loads=applied)])
        end
        solve(path)
    end
    if coupling===nothing
        loads=frozen_load===nothing ? aerodynamic_loads(candidate) : frozen_load
        forward=solve_structure(loads)
        aeroelastic=nothing
    else
        frozen_load===nothing||throw(ArgumentError("A fresh FE/VLM equilibrium cannot reuse frozen loads."))
        (;loads,forward,aeroelastic)=aeroelastic_equilibrium(candidate,spec.id,solve_structure,coupling;progress,cancelled)
    end
    cancelled()&&throw(InterruptException())
    # Only fields required for RF assessment are exported. No VTK, HTML report,
    # eigenmodes, screenshots or unrelated output is requested.
    exportdir=joinpath(directory,"fields");mkpath(exportdir)
    Base.invokelatest(native.export_results,forward,"baseline.bdf",exportdir;export_json=true,
        export_vtk=false,export_hdf5=false,export_jfem_binary=false,export_report=false)
    result_path,data=find_results_json(exportdir);result_path===nothing&&error("RF baseline produced no physical recovered fields")
    selected=static_case_result(data,1,[1])
    proxy=JfemJob("rf_baseline",spec.label,path,directory,joinpath(directory,"solver.log"),"",
        candidate,nothing,String[],ReentrantLock(),time(),time(),:done,0,"")
    payload=jfem_case_results_payload(proxy,result_path,selected)
    get(payload,"available",false)===true||throw(ArgumentError("RF baseline result recovery is unavailable"))
    convergence=get(payload,"convergence",nothing)
    if solution=="106"
        convergence isa AbstractDict&&get(convergence,"converged",false)&&get(convergence,"full_load",false)&&!get(convergence,"partial",true)||
            throw(ArgumentError("SOL106 RF derivatives require an accepted converged full-load equilibrium"))
    end
    records=Dict{String,Any}("analysis"=>"SOL$solution","static"=>true,"matches"=>true,"status"=>"complete",
        "available"=>true,"elementResults"=>payload["element_results"],"label"=>spec.label)
    convergence===nothing||(records["convergence"]=convergence)
    message="Recovered displacements, element forces, stresses and strains for load case $(spec.id), $(spec.label)"
    progress(Dict("phase"=>"forward","event"=>"case_solve_completed","case_id"=>spec.id,
        "case_label"=>spec.label,"detail"=>message,"log_message"=>message))
    (;wing=candidate,forward,records,loads,aeroelastic)
end

function rf_evaluate_design(m,request,directory;native,solve,progress=_ -> nothing,cancelled=()->false,
        frozen_loads=Dict{String,Any}(),frozen_bases=Dict(),derivatives=true,coupling=nothing)
    specs=[c for c in load_case_specs(m.params) if string(c.id) in string.(request["case_ids"])]
    records=Dict{String,Any}();contexts=Dict{String,Any}();factors=Dict{String,Any}();forwards=Dict{String,Any}()
    for spec in specs
        id=string(spec.id);case=rf_case_forward(m,spec,joinpath(directory,"case_$id");native,solve,
            frozen_load=get(frozen_loads,id,nothing),coupling,progress,cancelled)
        records[id]=case.records;frozen_loads[id]=case.loads;forwards[id]=case
        derivatives&&(contexts[id]=rf_derivative_context(native,case.forward,case.wing;factorizations=factors,progress,cancelled))
    end
    progress(Dict("phase"=>"rf_assessment","detail"=>"Evaluating physical strength and buckling criteria"))
    input=rf_native_input(m,records;request)
    assessment=rf_assessment_values(input;derivatives,frozen_bases,progress,cancelled)
    rows=assessment["responses"]
    selected=String.(get(request,"response_ids",String[]))
    if !isempty(selected)
        lookup=Dict(r["response_id"]=>r for r in rows)
        all(id->haskey(lookup,id),selected)||throw(ArgumentError("RF response membership changed; refresh the response catalog"))
        rows=[lookup[id] for id in selected]
    end
    isempty(rows)&&throw(ArgumentError("No physical RF responses match this request"))
    isempty(selected)||Set(selected)==Set(r["response_id"] for r in rows)||throw(ArgumentError("RF response membership changed; refresh the response catalog"))
    (;assessment,rows,contexts,input,frozen_loads,forwards,derivatives_ready=derivatives)
end

rf_capacity_callback(context,row,variable,directions)=rf_capacity_jvp(context.wing,row,variable;
    properties=context.properties_by_pid,directions)

"""Property minima are projections of physical responses, not duplicate
optimization constraints. References point to the canonical Jacobian rows."""
function rf_property_envelopes(rows)
    memberships=Dict{Int,Vector{Int}}()
    for (i,row) in enumerate(rows),pid in get(row,"membership_pids",Int[])
        push!(get!(memberships,Int(pid),Int[]),i)
    end
    summaries=Any[]
    for pid in sort!(collect(keys(memberships)))
        indices=unique(memberships[pid])
        available=[i for i in indices if get(rows[i],"status","unavailable")=="ok"&&get(rows[i],"utilization",nothing) isa Real]
        unavailable=setdiff(indices,available)
        isempty(available)&&begin
            push!(summaries,Dict("pid"=>pid,"status"=>"unassessed","raw_RF"=>nothing,"utilization"=>nothing,
                "response_ids"=>[rows[i]["response_id"] for i in indices]));continue
        end
        peak=maximum(rows[i]["utilization"] for i in available)
        ties=[i for i in available if abs(rows[i]["utilization"]-peak)<=1e-10max(abs(peak),1e-12)]
        governing=first(ties);row=rows[governing]
        push!(summaries,Dict("pid"=>pid,"status"=>isempty(unavailable) ? "complete" : "unassessed",
            "raw_RF"=>isempty(unavailable)&&peak>0 ? inv(peak) : nothing,
            "utilization"=>isempty(unavailable) ? peak : nothing,"no_demand"=>isempty(unavailable)&&iszero(peak),
            "critical_case"=>row["case_id"],"critical_mode"=>row["failure_mode"],
            "governing_response_id"=>row["response_id"],"response_row_index"=>governing,
            "gradient_status"=>isempty(unavailable) ? (length(ties)>1 ? "active_set_tie" : get(row,"derivative_status","unavailable")) : "unavailable",
            "competing_response_ids"=>[rows[i]["response_id"] for i in ties],
            "unavailable_response_ids"=>[rows[i]["response_id"] for i in unavailable],
            "response_ids"=>[rows[i]["response_id"] for i in indices]))
    end
    summaries
end

function rf_matrix_export(directory,J,responses,variables;quantity="utilization")
    sink=rf_matrix_sink(directory,responses,variables;quantity)
    try
        sink.push_block(1,length(responses),J);sink.finish()
    catch
        sink.finish(;complete=false);rethrow()
    end
end

function compute_rf_sensitivity(m,raw,directory;native,solve,progress=_ -> nothing,cancelled=()->false)
    source=m;m=rf_materialized_model(m)
    request=rf_request(m,raw);mkpath(directory);started=time()
    is_imported_model(m)&&throw(ArgumentError("Imported RF engineering criteria need physical membership metadata; imported models are not silently assessed"))
    physical=rf_selected_variables(m,request);design=rf_design_map(physical,get(request,"ties",Any[]))
    if request["operation"]=="optimize"
        result=compute_rf_optimization(m,request,directory,design;native,solve,progress,cancelled)
        result["source_study_signatures"]=rf_signatures(source,request)
        return result
    end
    evaluation=rf_evaluate_design(m,request,directory;native,solve,progress,cancelled,
        derivatives=request["operation"]!="assess")
    rows=evaluation.rows
    result=Dict{String,Any}("format"=>"jfem-rf-sensitivity-1","operation"=>request["operation"],
        "quantity"=>request["quantity"],"responses"=>[merge(rf_public_response(r),Dict("id"=>r["response_id"],
            "label"=>get(r,"label",r["physical_criterion_id"]),"mode"=>r["failure_mode"],"rf"=>r["raw_RF"])) for r in rows],
        "variables"=>design.variables,"signatures"=>rf_signatures(source,request),
        "analysis_signatures"=>rf_signatures(m,request),"request"=>request,
        "property_envelopes"=>rf_property_envelopes(rows),
        "metadata"=>Dict("load_basis"=>"LIMIT","derivative_method"=>"analytic_equilibrium",
            "fixed_force_estimate"=>false,"derivative_version"=>RF_DERIVATIVE_VERSION,
            "scope"=>"Selected physical criteria and load cases",
            "all_eligible_responses"=>isempty(request["response_ids"]),
            "gradient_class"=>"Classical derivative on smooth branches; selected Clarke subgradient at reported ties or eigenclusters"))
    measure=request["quantity"]=="rf" ? "reserve_factor" : "utilization"
    if request["operation"]=="jacobian"
        streaming=length(rows)*length(physical)>1_000_000
        sink=rf_matrix_sink(directory,rows,design.variables;quantity=request["quantity"],
            provenance=Dict("study_signatures"=>result["signatures"],"analysis_signatures"=>result["analysis_signatures"],
                "derivative_version"=>RF_DERIVATIVE_VERSION,"request"=>request))
        derivative=try
            if streaming
                emit=(start,stop,block)->sink.push_block(start,stop,rf_chain_jacobian(block,design.P))
                rf_response_jacobian(native,evaluation.contexts,rows,physical;
                    capacity_row_jvp=rf_capacity_callback,measure,block_size=request["block_size"],cancelled,progress,
                    retain_matrix=false,block_sink=emit)
            else
                answer=rf_response_jacobian(native,evaluation.contexts,rows,physical;
                    capacity_row_jvp=rf_capacity_callback,measure,block_size=request["block_size"],cancelled,progress)
                answer["jacobian"]=rf_chain_jacobian(answer["jacobian"],design.P)
                sink.push_block(1,length(rows),answer["jacobian"]);answer
            end
        catch
            sink.finish(;complete=false);rethrow()
        end
        result["matrix_file"]=sink.finish(;derivative_complete=derivative["complete"])
        result["jacobian"]=streaming ? nothing : derivative["jacobian"]
        result["matrix_preview"]=streaming ? sink.preview : nothing
        result["reasons"]=derivative["reasons"];result["complete"]=derivative["complete"]
        result["metadata"]["physical_property_mapping_class"]=get(derivative,"property_mapping_class",Dict())
        result["metadata"]["adjoint_rhs"]=derivative["adjoint_rhs"];result["metadata"]["factorizations"]=derivative["factorizations"]
    elseif request["operation"] in ("jvp","directional")
        direction=Float64.(get(request,"direction",ones(length(design.variables))))
        length(direction)==length(design.variables)||throw(ArgumentError("The RF design direction has the wrong length"))
        method=request["operation"]=="directional" ? rf_directional : rf_jvp
        product=method(native,evaluation.contexts,rows,physical,design.P*direction;
            capacity_row_jvp=rf_capacity_callback,cancelled)
        values=collect(product.values)
        request["quantity"]=="rf"&&(values=[r["utilization"] isa Real&&r["utilization"]>0 ? -v/r["utilization"]^2 : NaN for (r,v) in zip(rows,values)])
        result["values"]=values;result["reasons"]=product.reasons;result["complete"]=all(isfinite,values)
        if hasproperty(product,:derivative_class)
            result["derivative_class"]=product.derivative_class
            for (row,class) in zip(result["responses"],product.derivative_class);row["derivative_class"]=class;end
        end
        if request["quantity"]=="rf"
            for (i,value) in enumerate(values)
                isfinite(value)||(result["reasons"][string(i)]=get(result["reasons"],string(i),"No finite RF derivative at zero demand; select utilization"))
            end
        end
    elseif request["operation"]=="vjp"
        weights=Float64.(get(request,"weights",ones(length(rows))))
        length(weights)==length(rows)||throw(ArgumentError("RF response weights have the wrong length"))
        request["quantity"]=="rf"&&(weights=[iszero(w) ? 0. : r["utilization"] isa Real&&r["utilization"]>0 ? -w/r["utilization"]^2 : throw(ArgumentError("A nonzero-weight unloaded response has no finite RF gradient; choose utilization")) for (r,w) in zip(rows,weights)])
        product=rf_vjp(native,evaluation.contexts,rows,physical,weights;capacity_row_jvp=rf_capacity_callback,cancelled)
        result["values"]=transpose(design.P)*product.values;result["complete"]=true
        result["metadata"]["adjoint_rhs"]=product.adjoint_rhs
    else
        result["complete"]=all(r["status"]=="ok" for r in rows)
    end
    result["seconds"]=time()-started;result["status"]=result["complete"] ? "complete" : "partial"
    rf_json_safe(result)
end
