# For PBARL T the flange and web overlap only in the bounding rectangle.
# A = b*tf + (h-tf)*tw, with h measured from web tip to the outer flange face.
function rf_catalogue_t_area_partial(field,section)
    field=="flange_width" && return section["flange_thickness"]
    field=="height" && return section["web_thickness"]
    field=="flange_thickness" && return section["flange_width"]-section["web_thickness"]
    field=="web_thickness" && return section["height"]-section["flange_thickness"]
    throw(ArgumentError("Unknown T section dimension $field"))
end

# Structural mass is proportional to sheet thickness or bar area. For a
# quadratic or bilinear area the midpoint derivative integrates the change
# exactly. Scale the *mass* column only. Utilization is a local linear model.
function rf_catalogue_mass_increment(family,field,current,target,dm)
    dx=target[field]-current[field]
    family=="sheet_or_plate" && return dm*dx
    if family=="t_stringer"
        # Each area partial varies linearly over the complete section move.
        # The profile checks guarantee positive partials at both endpoints.
        from=rf_catalogue_t_area_partial(field,current)
        to=rf_catalogue_t_area_partial(field,target)
        return dm*dx*(1+to/from)/2
    end
    other=if family=="square_cap"
        "side"
    elseif family=="blade"
        field=="height" ? "web_thickness" : "height"
    else
        throw(ArgumentError("Unsupported variable section family $family"))
    end
    dm*dx*(1+target[other]/current[other])/2
end

"""Linearize the screened RF rows at one accepted, fully reanalyzed catalogue choice.

Each replacement has one exact structural mass change and a vector of
first-order utilization changes, summed over every physical member of its
zone. These estimates guide trial selection only. All RFs still require a
fresh assessment at the candidate. The coupled transpose, if requested,
uses the load equilibrium of the accepted choice for each active case.
"""
function rf_catalogue_linearization(b,zones,options,choice,state,rows;
        native,equilibrate,minimum_rf,active_percentile,progress,cancelled)
    cancelled() && throw(InterruptException())
    rf_sizing_controls(minimum_rf,active_percentile)
    rf_sizing_check_rows(rows)
    length(rows)==length(state.rows) &&
        all(r["response_id"]==s["response_id"] for (r,s) in zip(rows,state.rows)) ||
        throw(ArgumentError("The catalogue RF rows must match the accepted equilibrium in physical order"))
    u=Float64[r["utilization"] for r in rows]
    indices=rf_sizing_active_indices(u,minimum_rf,active_percentile)
    response_ids=String[rows[i]["response_id"] for i in indices]
    message="Linearizing $(length(indices)) of $(length(rows)) RF checks to rank catalogue changes. All checks will be evaluated on the proposed wing."
    progress(Dict("phase"=>"adjoint","event"=>"catalogue_linearization","log_message"=>message,"detail"=>message))
    partials=rf_sizing_derivative_rows!(Dict{Int,Any}(),state,rows,indices;progress,cancelled)
    factors=Dict{String,Any}()
    function context_for(id)
        get!(state.contexts,id) do
            case=state.forwards[id]
            rf_derivative_context(native,case.forward,case.wing;factorizations=factors,progress,cancelled)
        end
    end
    for row in partials
        context_for(rf_response_case(row))
    end
    # Mass is independent of case. Reuse an active context so that its
    # design columns are also available to the first block of RF adjoints.
    ctx=context_for(rf_response_case(isempty(partials) ? first(rows) : first(partials)))
    vars=Dict{String,Any}[]
    column=Dict{Int,Int}()
    for zone in sort!(collect(keys(zones)))
        length(options[zone])>1 || continue
        for pid in zones[zone]
            cancelled() && throw(InterruptException())
            loc=b.locations[pid]
            actual=rf_catalogue_match(b.entries,loc.choices,loc.family,ctx.properties_by_pid[pid])
            actual==choice[zone] || throw(ArgumentError("The accepted section at P$pid does not match zone $zone"))
            for i in loc.indices
                v=copy(b.variables[i])
                v["value"]=b.entries[actual].values[last(v["path"])]
                push!(vars,v)
                column[i]=length(vars)
            end
        end
    end
    dm=Float64[rf_residual_design_column(native,ctx,v;cancelled).mass_derivative for v in vars]
    all(x->isfinite(x)&&x>0,dm) || error("Invalid structural mass gradient for an active catalogue section")
    solvers=Dict{String,Any}()
    function coupled_transpose(id,context,rhs)
        solver=get!(solvers,id) do
            case=state.forwards[id]
            interface=case.aeroelastic
            interface!==nothing && interface.diagnostics["converged"] ||
                throw(ArgumentError("Case $id requires a converged aerodynamic equilibrium for catalogue derivatives"))
            report=event->progress(merge(event,Dict("case_id"=>interface.diagnostics["case_id"])))
            aeroelastic_adjoint_solver(context,interface.surface,interface.q;
                progress=report,cancelled,equilibrium_loads=case.loads)
        end
        solver(rhs)
    end
    block=rf_response_jacobian(native,state.contexts,partials,vars;
        capacity_row_jvp=rf_capacity_callback,cancelled,progress,
        adjoint_solve=equilibrate ? coupled_transpose : nothing)
    if !block["complete"] || !isempty(block["reasons"])
        reason=isempty(block["reasons"]) ? "Nonfinite sensitivity" : string(first(block["reasons"]))
        throw(ArgumentError("Incomplete catalogue RF linearization. "*reason))
    end
    J=block["jacobian"]
    effects=Dict{Tuple{keytype(zones),String},NamedTuple}()
    for (zone,pids) in zones, entry in options[zone]
        entry==choice[zone] && continue
        cancelled() && throw(InterruptException())
        current=b.entries[choice[zone]].values
        target=b.entries[entry].values
        mass_delta=0.
        du=zeros(length(indices))
        for pid in pids
            loc=b.locations[pid]
            for i in loc.indices
                j=column[i]
                field=last(vars[j]["path"])
                mass_delta+=rf_catalogue_mass_increment(loc.family,field,current,target,dm[j])
                axpy!(target[field]-current[field],view(J,:,j),du)
            end
        end
        isfinite(mass_delta)&&all(isfinite,du) || error("Invalid catalogue prediction for zone $zone and entry $entry")
        effects[(zone,entry)]=(;mass_delta,du)
    end
    (;utilizations=u[indices],effects,response_ids)
end
