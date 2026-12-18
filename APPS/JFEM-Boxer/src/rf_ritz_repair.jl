# The requested RF and recorded physical utilizations never change. During
# a repair, a fixed per-row allowance tightens the search inequalities only.
function rf_ritz_limit(value)
    value isa Integer && !(value isa Bool) && 0<=value<=6 ||
        throw(ArgumentError("Choose a whole number of Ritz repairs between 0 and 6"))
    Int(value)
end

function rf_ritz_policy(raw)
    raw isa AbstractDict || throw(ArgumentError("Invalid saved Ritz repair policy"))
    policy=Dict{String,Any}()
    for (id,item) in raw
        id isa AbstractString && item isa AbstractDict || throw(ArgumentError("Invalid saved Ritz response"))
        a=get(item,"m",nothing);b=get(item,"n",nothing);d=get(item,"allowance",nothing)
        all(v->v isa Integer && !(v isa Bool) && 0<v<=2500,(a,b)) && a*b<=2500 &&
            d isa Real && !(d isa Bool) && isfinite(d) && 0<=d<=0.05 ||
            throw(ArgumentError("Invalid Ritz orders or utilization allowance at $id"))
        policy[id]=Dict{String,Any}("m"=>Int(a),"n"=>Int(b),"allowance"=>Float64(d))
    end
    policy
end

# Search scaling and dual variables belong to the last local model. The mass
# comparison and iteration trace span all searches in this invocation. Keep
# the original mass even when restarting from a later round's checkpoint.
function rf_ritz_campaign_result!(result,rounds,initial_mass)
    history=Any[]
    policies=Any[]
    evaluations=0
    for (number,search) in rounds
        offset=length(history)
        for item in search["history"]
            kg=item["mass"]
            record=merge(item,Dict{String,Any}("ritz_round"=>number,
                "round_iteration"=>item["iteration"],"iteration"=>length(history)+1,
                "mass_change_kg"=>kg-initial_mass,"mass_change_percent"=>100*(kg/initial_mass-1)))
            haskey(record,"evaluations") && (record["evaluations"]+=evaluations)
            push!(history,record)
        end
        for event in search["constraint_policy_history"]
            e=merge(event,Dict{String,Any}("ritz_round"=>number))
            haskey(e,"iteration") && (e["iteration"]+=offset)
            push!(policies,e)
        end
        evaluations+=search["evaluations"]
    end
    result["evaluations"]=evaluations
    result["initial_mass"]=initial_mass
    result["initial_design_projected_to_bounds"]=first(rounds)[2]["initial_design_projected_to_bounds"]
    result["mass_change_kg"]=result["mass"]-initial_mass
    result["mass_change_percent"]=100*(result["mass"]/initial_mass-1)
    result["history"]=history
    result["constraint_policy_history"]=policies
    result["constraint_policy_restarts"]=length(policies)
    result
end

function rf_ritz_allowances!(result,policy)
    isempty(policy) && return result
    ids=result["response_ids"]
    issubset(keys(policy),ids) || throw(ArgumentError("A repaired plate is absent from the current sizing responses"))
    bounded=Set(get(result,"certified_bound_response_ids",String[]))
    for row in get(result,"_rows",())
        get(row,"method","")=="Exact bounded integer sine-mode search" && push!(bounded,row["response_id"])
    end
    result["ritz_allowance"]=Float64[haskey(policy,id) && !(id in bounded) && u>0 ?
        policy[id]["allowance"] : 0. for (id,u) in zip(ids,result["utilizations"])]
    result
end

"""Re-evaluate promoted plates in spaces containing both the current native
basis and the largest previously requested basis. Bound rows stay bounded.
The returned rows also carry the correct basis for the individual adjoints.
"""
function rf_ritz_promoted_rows(state,rows,policy;progress=_->nothing,cancelled=()->false,
                               assess=rf_assessment_values)
    isempty(policy) && return rows
    bases=Dict{String,Vector{Tuple{Int,Int}}}()
    found=Set{String}()
    for r in rows
        id=r["response_id"]
        haskey(policy,id) || continue
        push!(found,id)
        get(r,"failure_mode","") in ("skin_buckling","spar_web_buckling","rib_web_buckling") ||
            throw(ArgumentError("A Ritz repair must refer to a physical plate, received $id"))
        get(r,"certified_bound",false) && continue
        get(r,"method","")=="Exact bounded integer sine-mode search" && continue
        modes=get(r,"selected_modes",nothing)
        if modes===nothing || isempty(modes)
            iszero(r["utilization"]) && continue
            throw(ArgumentError("Missing physical modes for repaired plate $id"))
        end
        a=max(policy[id]["m"],maximum(first,modes))
        b=max(policy[id]["n"],maximum(last,modes))
        a*b<=2500 || throw(ArgumentError("Combined Ritz space exceeds 2500 modes for $id"))
        length(modes)==a*b && continue
        bases[id]=[(i,j) for i in 1:a for j in 1:b]
    end
    found==Set(keys(policy)) || throw(ArgumentError("Repaired plate membership changed during sizing"))
    isempty(bases) && return rows
    cancelled() && throw(InterruptException())
    input=merge(state.input,Dict("response_ids"=>sort!(collect(keys(bases))),"restrict_responses"=>true))
    assessed=assess(input;derivatives=false,frozen_bases=bases,progress,cancelled)
    replacement=assessed["responses"]
    lookup=Dict(r["response_id"]=>r for r in replacement)
    length(lookup)==length(replacement) && keys(lookup)==keys(bases) ||
        throw(ArgumentError("Repaired plate membership changed during refinement"))
    rf_sizing_check_rows(replacement)
    output=copy(rows)
    for (i,r) in enumerate(rows)
        id=r["response_id"];haskey(lookup,id) || continue
        next=lookup[id]
        next["basis_size"]==length(bases[id]) || throw(ArgumentError("Unexpected repaired basis at $id"))
        next["utilization"]+1e-8*max(1.,r["utilization"])>=r["utilization"] ||
            throw(ArgumentError("A nested Ritz update reduced the utilization unexpectedly for $id"))
        output[i]=next
    end
    output
end

# One observed increment in r*U is retained as a search allowance. It is an
# engineering safeguard, not an extrapolation or a bound on omitted modes.
function rf_ritz_promote(policy,checks,minimum_rf,tolerance)
    revised=deepcopy(policy)
    for row in checks
        change=minimum_rf*max(0.,row["refined_utilization"]-row["original_utilization"])
        (row["new_failure"] || change>tolerance) || continue
        id=row["response_id"]
        old=get(policy,id,Dict())
        # Keep the search well-defined for very large discretization jumps.
        # Passing the physical recheck remains mandatory at every round.
        revised[id]=Dict{String,Any}("m"=>max(row["refined_m"],get(old,"m",0)),
            "n"=>max(row["refined_n"],get(old,"n",0)),
            "allowance"=>max(get(old,"allowance",0.),min(change,0.05)))
    end
    rf_ritz_policy(revised)
end

"""Run clean SLP searches interleaved with independent final analyses.

search(x,policy,round) must start a new local model after each promotion.
verify(result,policy,round) returns the freshly solved state and all rows.
Only the final round's prices and optimality diagnostics remain valid.
"""
function rf_ritz_repair_loop(search,verify,x0;minimum_rf=1.,max_repairs=3,tolerance=1e-4,
        enabled=true,initial_policy=Dict(),first_round=0,progress=_->nothing,cancelled=()->false,
        audit_fn=rf_sizing_ritz_audit,save_audit=(round,audit)->nothing)
    budget=rf_ritz_limit(max_repairs)
    offset=rf_ritz_limit(first_round)
    offset<=budget || throw(ArgumentError("The saved Ritz round exceeds the configured repair limit"))
    isfinite(tolerance) && tolerance>0 && isfinite(minimum_rf) && minimum_rf>0 ||
        throw(ArgumentError("Ritz verification needs a positive RF and tolerance"))
    policy=rf_ritz_policy(initial_policy)
    enabled || isempty(policy) || throw(ArgumentError("Resume the repaired wing with all-RF SLP sizing"))
    rounds=Any[]
    x=copy(x0)
    ids=nothing
    for round in offset:budget
        cancelled() && throw(InterruptException())
        result=search(x,policy,round)
        cancelled() && throw(InterruptException())
        fresh=verify(result,policy,round)
        rows=fresh.rows
        row_ids=String[r["response_id"] for r in rows]
        ids===nothing && (ids=row_ids)
        ids==row_ids==result["response_ids"] && allunique(ids) ||
            throw(ArgumentError("Case or RF membership changed between the search and independent verification"))
        rf_sizing_check_rows(rows;require_status=enabled)
        peak=maximum(r["utilization"] for r in rows)
        audit=nothing
        status=enabled ? "nominal_infeasible" : "disabled"
        next=policy
        if enabled && rf_above_margin(peak,minimum_rf)
            audit=audit_fn(fresh.state,rows,minimum_rf;progress,cancelled)
            save_audit(round,audit)
            info=audit.report
            next=rf_ritz_promote(policy,info["checks"],minimum_rf,tolerance)
            needs=info["new_failures"]>0 || minimum_rf*info["maximum_utilization_increase"]>tolerance
            status=!isempty(get(info,"basis_limit_ids",String[])) ? "basis_limit" :
                !needs ? "passed" : budget==0 ? "audit_only" : round>=budget ? "repair_limit" :
                next==policy ? "repair_stalled" : "repair"
        end
        verified=audit===nothing ? rows : audit.rows
        final_peak=maximum(r["utilization"] for r in verified)
        info=audit===nothing ? Dict() : audit.report
        diagnostics=get(result,"slp_diagnostics",Dict())
        push!(rounds,Dict{String,Any}("round"=>round,"mass_kg"=>result["mass"],
            "evaluations"=>get(result,"evaluations",nothing),
            "adjoint_rows"=>get(diagnostics,"adjoint_rows",nothing),"lp_solves"=>get(diagnostics,"lp_solves",nothing),
            "search_termination"=>get(result,"termination_reason",nothing),
            "nominal_minimum_rf"=>iszero(peak) ? nothing : inv(peak),
            "audited_minimum_rf"=>iszero(final_peak) ? nothing : inv(final_peak),
            "new_failures"=>get(info,"new_failures",0),"count"=>get(info,"count",0),
            "maximum_utilization_increase"=>get(info,"maximum_utilization_increase",0.),
            "status"=>status,"iterations"=>length(result["history"]),"promoted_count"=>length(policy)))
        if status!="repair"
            report=Dict{String,Any}("rounds"=>rounds,"status"=>status,"repairs"=>round,
                "max_repairs"=>budget,"promoted_count"=>length(policy),"policy"=>policy)
            return (;result,verification=merge(fresh,(;audit)),report,policy)
        end
        policy=next
        x=copy(result["design"])
        message="Ritz repair $(round+1) of $budget. Re-optimizing $(length(policy)) refined plate checks at the original RF target $minimum_rf. Every case will be solved again."
        progress(Dict("phase"=>"optimization","event"=>"ritz_repair","round"=>round+1,
            "log_message"=>message,"detail"=>message,"promoted_count"=>length(policy)))
    end
    error("No sizing rounds executed")
end
