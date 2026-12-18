# Shared entry point for Analysis > Optimization. The response and RF solvers
# use the same physical property IDs and the same serialized solver worker.
function optimization_catalog(m)
    catalog=rf_design_catalog(m)
    variables=filter(v->v["sizing_variable"],catalog["variables"])
    tip=find_node(m,0,nj(m.grid),m.grid.nh)
    cases=[Dict("id"=>c.id,"label"=>c.label,"fixed_direction"=>!get(c.params,"loads.follower_forces",false),
        "vlm"=>get(c.params,"loads.method","")=="vortex_lattice")
        for c in load_case_specs(m.params)]
    Dict("variables"=>variables,"cases"=>cases,"solutions"=>catalog["solutions"],
         "tip_grid"=>tip)
end

function optimization_static_model(m,request)
    solution=get(request,"solution","101")
    solution in ("101","106")||throw(ArgumentError("Mass sizing needs SOL101 or a full-load SOL106 analysis."))
    params=copy(m.params)
    params["output.solution"]=solution
    sensitivity_model(m,params)
end

function optimization_request(m,raw)
    objective=get(raw,"objective",nothing)
    objective isa AbstractDict||throw(ArgumentError("Choose an optimization objective."))
    ids=get(raw,"variables",nothing)
    ids isa AbstractVector&&!isempty(ids)&&all(id->id isa AbstractString,ids)&&allunique(ids)||
        throw(ArgumentError("Choose at least one distinct design dimension."))
    cases=get(raw,"case_ids",nothing)
    cases isa AbstractVector&&!isempty(cases)&&all(c->c isa Integer&&!(c isa Bool),cases)&&allunique(cases)||
        throw(ArgumentError("Select one or more distinct load cases."))
    options=get(raw,"options",Dict())
    options isa AbstractDict||throw(ArgumentError("Supply the optimization settings as an object."))
    function positive(key,label,fallback,limit)
        value=get(options,key,fallback)
        value isa Real&&!(value isa Bool)&&isfinite(value)&&0<value<=limit||
            throw(ArgumentError("$label must be positive"*(isfinite(limit) ? " and at most $limit." : ".")))
        value
    end
    iterations=positive("max_iterations","Iteration limit",60,1000)
    iterations isa Integer||throw(ArgumentError("Use a whole number of iterations."))
    settings=Dict{String,Any}("max_iterations"=>iterations,
        "move_limit"=>positive("move_limit","Relative move limit",0.15,1),
        "tolerance"=>positive("tolerance","Convergence tolerance",1.e-4,0.1))
    # Never accept a client-supplied response subset for whole-model sizing.
    config=Dict{String,Any}("operation"=>"optimize","variables"=>ids,"case_ids"=>cases,
        "objective"=>objective,"options"=>settings,"bounds"=>get(raw,"bounds",Any[]))
    bounds=config["bounds"]
    bounds isa AbstractVector&&all(b->b isa AbstractDict&&get(b,"id",nothing) in ids&&
        all(k->get(b,k,nothing) isa Real&&!(b[k] isa Bool)&&isfinite(b[k]),("min","max"))&&
        0<b["min"]<b["max"],bounds)&&allunique(b["id"] for b in bounds)||
        throw(ArgumentError("Supply one pair of positive, ordered bounds for each edited dimension."))
    if get(objective,"type","")=="mass"
        merge!(settings,aeroelastic_options(options))
        settings["optimizer"]=get(options,"optimizer","al")
        if settings["optimizer"]=="slp"&&haskey(options,"ritz_max_repairs")
            settings["ritz_max_repairs"]=options["ritz_max_repairs"]
        end
        restart=get(raw,"restart",nothing)
        if restart!==nothing
            restart isa AbstractDict||throw(ArgumentError("Supply the saved sizing checkpoint as an object."))
            get(restart,"optimizer","al")==settings["optimizer"]||
                throw(ArgumentError("Resume with the saved sizing algorithm or start a new optimization."))
            config["restart"]=restart
        end
        settings["minimum_rf"]=positive("minimum_rf","Margin policy",1.,Inf)
        settings["active_percentile"]=positive("active_percentile","Worst RF percentage",10.,100)
        settings["all_rf_constraints"]=true
        config["response_ids"]=String[]
        config["solution"]=string(get(raw,"solution","101"))
        sized=optimization_static_model(m,config)
        config=rf_request(sized,config)
        all(d->d["sizing_variable"],rf_selected_variables(sized,config))||
            throw(ArgumentError("Select physical dimensions for mass sizing."))
        return config
    end
    get(options,"optimizer","al")=="al"||throw(ArgumentError("The sizing algorithm applies only to minimum-mass RF optimization."))
    get(options,"aero_strategy","A")=="A"||throw(ArgumentError("Aeroelastic updates are available for minimum-mass RF sizing only."))
    config["solution"]=sensitivity_solution(raw)
    response_optimization_request(m,config)
end

function compute_optimization(m,request,directory;kwargs...)
    mass=request["objective"]["type"]=="mass"
    compute=mass ? compute_rf_sensitivity : compute_response_optimization
    model=mass ? optimization_static_model(m,request) : m
    result=compute(model,request,directory;kwargs...)
    # The derivative catalog expands inherited dimensions to independent
    # entries. Only commit the selected local changes to the authored Study.
    params=deepcopy(m.params)
    for update in result["dimension_updates"]
        update["initial_value"]==update["optimized_value"]&&continue
        sensitivity_set!(params,update,update["optimized_value"])
    end
    result["optimized_params"]=rf_json_safe(params)
    result["weight_n"]=WEIGHT_GRAVITY*result["mass"]
    result["objective"]=get(result,"objective",request["objective"])
    sensitivity_json_write(joinpath(directory,"optimized_parameters.json"),params)
    result
end

# The full run archive contains two detailed records for every RF and case.
# Keep it on disk. Neither job monitoring nor Apply needs those large arrays.
function optimization_review(result)
    review=copy(result)
    for key in ("responses","response_ids","optimization_constraints","property_envelopes",
                "multipliers","utilizations","history","constraint_policy_history","best_feasible",
                "certified_bound_response_ids")
        delete!(review,key)
    end
    if haskey(review,"final_verification")
        final=review["final_verification"]=copy(review["final_verification"])
        delete!(final,"certified_bound_response_ids")
        for (report,detail) in (("ritz_audit","checks"),("ritz_repair","policy"))
            get(final,report,nothing) isa AbstractDict||continue
            final[report]=delete!(copy(final[report]),detail)
        end
    end
    review
end
