# Sequential linear programming with elastic restoration and a trust region.
# The derivative screen never removes a row from nonlinear trial assessment.
function rf_slp_rows(result,indices,n)
    isempty(indices) && return zeros(0,n)
    J=if haskey(result,"jacobian_rows")
        result["jacobian_rows"](indices)
    elseif haskey(result,"jacobian")
        result["jacobian"][indices,:]
    else
        # Matrix-free evaluators can still provide the individual adjoints.
        seed=zeros(length(result["utilizations"]))
        block=zeros(length(indices),n)
        for (k,i) in enumerate(indices)
            seed[i]=1.
            block[k,:].=rf_sizing_vjp(result,seed)
            seed[i]=0.
        end
        block
    end
    size(J)==(length(indices),n) && all(isfinite,J) ||
        throw(ArgumentError("A screened RF Jacobian must cover every requested row and dimension"))
    Matrix{Float64}(J)
end

function rf_slp_optimize(evaluate,x0;lower,upper,scales,controls,all_rf_constraints,
        max_iterations,move_limit,feasibility_tolerance,optimality_tolerance,
        initial_penalty,max_penalty,cancelled,progress,checkpoint,restart,
        load_batch_size,refresh_loads)
    n=length(x0);required=controls.required_rf;percentile=controls.active_percentile
    scales=Float64.(restart===nothing ? scales : get(restart,"scales",scales))
    length(scales)==n && all(v->isfinite(v) && v>0,scales) ||
        throw(ArgumentError("Invalid SLP checkpoint variable scales"))
    lo=Float64.(lower)./scales;hi=Float64.(upper)./scales
    x=clamp.(Float64.(x0),lower,upper);z=x./scales
    projected=x!=Float64.(x0)
    evaluations=0;pending=0
    history=Any[];policy_history=Any[]
    diagnostics=Dict("lp_solves"=>0,"adjoint_rows"=>0,"rejected_trials"=>0,
        "screen_additions"=>0,"assessment_failures"=>0,"accepted_steps"=>0,
        "penalty_updates"=>0,"aero_refreshes"=>0)
    function emit(event,message,details=Dict())
        progress(merge(Dict{String,Any}("phase"=>"optimization","event"=>event,
            "detail"=>message,"log_message"=>message,"optimizer"=>"slp"),details))
    end
    function assess(point;need_gradient=true)
        cancelled() && throw(InterruptException())
        evaluations+=1
        r=rf_sizing_evaluation(evaluate,point;need_gradient)
        r["required_rf"]=required
        r["all_rf_constraints"]=all_rf_constraints
        r["active_percentile"]=percentile
        r
    end
    identifiers(r)=String.(get(r,"response_ids",string.(eachindex(r["utilizations"]))))
    function feasible(r)
        all_rf_constraints || return maximum(rf_sizing_residual(r))<=feasibility_tolerance
        rf_above_margin(maximum(r["utilizations"]),required) || return false
        !haskey(r,"ritz_allowance") || all(required.*r["utilizations"].+r["ritz_allowance"].<1.)
    end
    current=assess(x)
    ids=identifiers(current)
    length(ids)==length(current["utilizations"]) && allunique(ids) ||
        throw(ArgumentError("Each physical sizing constraint needs one unique ID"))
    function membership(r)
        length(r["utilizations"])==length(ids) && identifiers(r)==ids ||
            throw(ArgumentError("Physical RF membership changed during sequential linear programming"))
        rf_sizing_constraint_policy(r)
    end
    policy=membership(current)
    mass_scale=Float64(current["mass"])
    kkt_scale=max(norm(scales.*current["mass_gradient"]./mass_scale),eps())
    rho=Float64(initial_penalty)
    radius=Float64(move_limit)
    dual=zeros(length(ids));remember=falses(length(ids))
    best=nothing
    function reset_policy!(replacement,iteration,trigger)
        entry=Dict{String,Any}("previous_revision"=>policy.revision,
            "constraint_revision"=>replacement.revision,"iteration"=>iteration,"trigger"=>trigger,
            "new_certified_bound_response_ids"=>sort!(collect(setdiff(replacement.ids,policy.ids))),
            "accepted_design"=>copy(x))
        push!(policy_history,entry)
        policy=replacement
        best=nothing;fill!(dual,0.);fill!(remember,false)
        rho=Float64(initial_penalty);radius=Float64(move_limit)
        emit("constraint_policy_restart","The conservative plate checks changed. Rebuilding the linear model at the last accepted wing.",entry)
    end
    if restart!==nothing
        get(restart,"required_rf",nothing)==required && get(restart,"response_ids",nothing)==ids &&
            Float64.(restart["design"])==x || throw(ArgumentError("Restore the same sizing dimensions, cases and minimum RF before resuming SLP"))
        mass_scale=Float64(restart["mass_scale"]);kkt_scale=Float64(restart["kkt_scale"])
        dual=Float64.(restart["multipliers"]);rho=Float64(restart["penalty"])
        radius=min(Float64(move_limit),Float64(get(restart,"trust_radius",move_limit)))
        all(isfinite,(mass_scale,kkt_scale,rho,radius)) && min(mass_scale,kkt_scale,radius)>0 &&
            0<rho<=max_penalty && length(dual)==length(ids) && all(v->isfinite(v)&&v>=0,dual) ||
            throw(ArgumentError("Invalid SLP checkpoint scaling, radius or multipliers"))
        policy_history=Any[deepcopy(get(restart,"constraint_policy_history",Any[]))...]
        restored=policy;policy=rf_sizing_constraint_policy(merge(Dict("utilizations"=>current["utilizations"]),restart))
        rf_sizing_policy_changed(policy,restored) && reset_policy!(restored,0,"resume_reassessment")
    end
    function save!()
        checkpoint(Dict{String,Any}("optimizer"=>"slp","design"=>copy(x),"response_ids"=>ids,
            "multipliers"=>copy(dual),"penalty"=>rho,"trust_radius"=>radius,"history"=>history,"scales"=>copy(scales),
            "required_rf"=>required,"active_percentile"=>percentile,"mass_scale"=>mass_scale,
            "kkt_scale"=>kkt_scale,"constraint_revision"=>policy.revision,
            "certified_bound_response_ids"=>sort!(collect(policy.ids)),"constraint_policy_history"=>deepcopy(policy_history)))
    end
    function update!(iteration,trigger;refresh=false)
        if refresh
            refresh_loads(iteration,pending,trigger)
            pending=0;diagnostics["aero_refreshes"]+=1
            fill!(dual,0.);fill!(remember,false)
        end
        current=assess(x)
        replacement=membership(current)
        rf_sizing_policy_changed(policy,replacement) && reset_policy!(replacement,iteration,trigger)
    end
    function remember_best!()
        if pending==0 && feasible(current) && (best===nothing || current["mass"]<best["mass"])
            best=Dict("design"=>copy(x),"mass"=>current["mass"],"utilizations"=>copy(current["utilizations"]))
        end
    end
    function derivatives(indices)
        diagnostics["adjoint_rows"]+=length(indices)
        J=rf_slp_rows(current,indices,n)
        J.*=required.*transpose(scales)
        J
    end
    function model_rows()
        scores=current["utilizations"]
        if haskey(current,"ritz_allowance")
            scores=scores.+current["ritz_allowance"]./required
        end
        indices=rf_sizing_active_indices(scores,required,percentile,dual)
        union!(indices,findall(remember))
        sort!(indices)
        current["active_constraint_count"]=length(indices)
        indices,derivatives(indices)
    end
    function metrics!(A,indices,c,g,lp)
        fill!(dual,0.)
        # The LP objective is normalized by the initial scaled mass gradient.
        # Convert prices back to the same convention used by the AL solver.
        dual[indices].=lp.lambda.*kkt_scale
        grad=c+transpose(A)*lp.lambda
        pg=norm(z.-clamp.(z.-grad,lo,hi))
        comp=norm(dual.*g,Inf)/kkt_scale
        (;pg,comp,augmented=norm(z.-clamp.(z.-grad.*kkt_scale,lo,hi)))
    end
    function subproblem(c,A,g,indices)
        cancelled() && throw(InterruptException())
        limit=radius.*max.(abs.(z),1.)
        diagnostics["lp_solves"]+=1
        rf_elastic_lp(c,A,g[indices],max.(lo.-z,-limit),min.(hi.-z,limit),rho;cancelled)
    end
    function step_model(A,indices,g,c)
        lp=subproblem(c,A,g,indices)
        # Raise the exact penalty only when an elastic violation is buying
        # a cheaper design or the merit is stalled outside the feasible set.
        v=sum(max.(g,0.))
        for attempt in 1:6
            er=sum(max.(g[indices].+A*lp.step,0.))
            er>max(1e-10,0.95v) && rho<max_penalty || break
            any(lp.lambda.>=0.95rho) || break
            rho=min(5rho,Float64(max_penalty))
            diagnostics["penalty_updates"]+=1
            lp=subproblem(c,A,g,indices)
        end
        lp
    end
    emit("baseline","Starting sequential linear programming at $(rf_sizing_number(mass_scale)) kg. Every trial will be checked against all $(length(ids)) selected criteria.",rf_sizing_constraint_summary(current))
    converged=false;reason="iteration_limit";metrics=nothing

    while length(history)<max_iterations
        cancelled() && throw(InterruptException())
        iteration=length(history)+1
        remember_best!()
        g=rf_sizing_residual(current)
        c=scales.*current["mass_gradient"]./(mass_scale*kkt_scale)
        indices,A=model_rows()
        lp=step_model(A,indices,g,c)
        metrics=metrics!(A,indices,c,g,lp)
        stationary=feasible(current) && max(metrics.pg,metrics.comp)<=optimality_tolerance
        if stationary && pending>0
            update!(iteration,"stationarity";refresh=true)
            continue
        end
        record=merge(Dict{String,Any}("iteration"=>iteration,"mass"=>current["mass"],
            "weight_n"=>9.80665*current["mass"],"mass_change_kg"=>current["mass"]-mass_scale,
            "mass_change_percent"=>100*(current["mass"]/mass_scale-1),
            "projected_gradient_norm"=>metrics.pg,"complementarity_norm"=>metrics.comp,
            "constraint_violation"=>max(0.,maximum(g)),"trust_radius"=>radius,
            "constraint_revision"=>policy.revision,"penalty"=>rho,"lp_gap"=>lp.gap,
            "evaluations"=>evaluations,"design"=>copy(x),"rejected_trials"=>0,
            "status"=>feasible(current) ? "feasible" : "infeasible"),rf_sizing_constraint_summary(current))
        push!(history,record)
        emit("iteration","SLP iteration $iteration. Structural mass $(rf_sizing_number(current["mass"])) kg. The "*rf_sizing_constraint_message(record)*". Linearizing $(length(indices)) of $(length(ids)) checks.",record)
        if stationary
            converged=true;reason="feasible_stationary_point";save!()
            emit("converged","The wing meets the margin, stationarity and complementarity tests.",record)
            break
        end
        accepted=false;restarted=false;valid=0
        for trial in 1:18
            cancelled() && throw(InterruptException())
            trial>1 && (lp=step_model(A,indices,g,c))
            metrics=metrics!(A,indices,c,g,lp)
            trial_z=clamp.(z.+lp.step,lo,hi)
            trial_x=clamp.(trial_z.*scales,lower,upper)
            step=trial_x./scales.-z
            modeled=sum(max.(g[indices].+A*step,0.))
            predicted=-dot(c,step)+rho*(sum(max.(g[indices],0.))-modeled)
            if norm(step,Inf)<1e-12 || predicted<=1e-13
                break
            end
            candidate=try
                assess(trial_x;need_gradient=false)
            catch failure
                failure isa InterruptException && rethrow()
                failure isa Union{ArgumentError,DomainError,ErrorException,LinearAlgebra.SingularException,LinearAlgebra.PosDefException} || rethrow()
                diagnostics["assessment_failures"]+=1
                record["last_rejected_trial"]=sprint(showerror,failure)
                emit("trial_failed","The trial could not be assessed. Reducing the move limit. "*record["last_rejected_trial"])
                nothing
            end
            expand=false
            if candidate!==nothing
                candidate_policy=membership(candidate)
                if rf_sizing_policy_changed(policy,candidate_policy)
                    # Reject any step priced against a superseded plate model.
                    update!(iteration,"trial_reassessment")
                    rf_sizing_policy_changed(candidate_policy,policy)
                    record["constraint_policy_restarted"]=true
                    restarted=true;break
                end
                valid+=1
                next_g=rf_sizing_residual(candidate)
                actual=(current["mass"]-candidate["mass"])/(mass_scale*kkt_scale)+
                    rho*(sum(max.(g,0.))-sum(max.(next_g,0.)))
                ratio=actual/predicted
                record["reduction_ratio"]=ratio
                # A violated row omitted from the screen is a new cut. Price
                # it at the accepted point and solve again before accepting.
                missed=setdiff(findall(>=(0.),next_g),indices)
                if !isempty(missed)
                    diagnostics["screen_additions"]+=length(missed)
                    remember[missed].=true
                    A=vcat(A,derivatives(missed));append!(indices,missed)
                    record["active_constraint_count"]=length(indices)
                    expand=true
                    emit("screen_expanded","Rebuilding this step with $(length(missed)) newly critical checks found by the full trial assessment.")
                elseif ratio>=0.05 && actual>0
                    record["accepted_step"]=copy(step)
                    record["actual_reduction"]=actual;record["predicted_reduction"]=predicted
                    hit=maximum(abs.(step)./max.(abs.(z),1.))>=0.9radius
                    ratio<0.25 && (radius*=0.5)
                    ratio>0.75 && hit && (radius=min(Float64(move_limit),2radius))
                    x=trial_x;z=x./scales
                    # Keep significant prices for the next screen. Values
                    # below LP accuracy should not promote every inactive row.
                    dual[dual.<1e-9*kkt_scale].=0.
                    fill!(remember,false)
                    load_batch_size>0 && (pending+=1)
                    refresh=pending>0 && (pending>=load_batch_size || iteration==max_iterations)
                    update!(iteration,refresh ? "batch" : "accepted_step";refresh)
                    diagnostics["accepted_steps"]+=1
                    accepted=true
                    emit("step_accepted","Accepted a reanalyzed wing at $(rf_sizing_number(current["mass"])) kg. The "*rf_sizing_constraint_message(rf_sizing_constraint_summary(current))*".",
                        merge(Dict("mass"=>current["mass"],"iteration"=>iteration,"trust_radius"=>radius),rf_sizing_constraint_summary(current)))
                    break
                end
            end
            diagnostics["rejected_trials"]+=1;record["rejected_trials"]+=1
            if !expand
                radius*=0.35
                radius<1e-10 && break
            end
        end
        if !(accepted || restarted)
            if pending>0
                update!(iteration,"stalled";refresh=true)
                radius=Float64(move_limit)
            else
                reason=valid==0 && haskey(record,"last_rejected_trial") ? "assessment_limited_line_search" : "trust_region_stalled"
                save!();break
            end
        end
        save!()
    end
    pending>0 && update!(length(history),"iteration_limit";refresh=true)
    remember_best!()
    diagnostics["restored_feasible"]=0
    if !converged && best!==nothing && (!feasible(current) || best["mass"]<current["mass"])
        # A trust-region step may temporarily leave the feasible set. A budget
        # stop must not discard a verified feasible incumbent. Reassess both
        # the constraints and derivatives before reporting its KKT residuals.
        x=copy(best["design"]);z=x./scales
        fill!(dual,0.);fill!(remember,false)
        emit("restoring_feasible","Returning to the best feasible wing and rechecking all selected load cases.")
        update!(length(history),"best_feasible";refresh=load_batch_size>0)
        diagnostics["restored_feasible"]=1
        remember_best!()
    end
    g=rf_sizing_residual(current)
    # A new accepted point, policy or set of loads invalidates all prices.
    # Always report derivatives at the returned design, even at a budget stop.
    if !converged
        indices,A=model_rows()
        c=scales.*current["mass_gradient"]./(mass_scale*kkt_scale)
        lp=step_model(A,indices,g,c)
        metrics=metrics!(A,indices,c,g,lp)
        if feasible(current) && max(metrics.pg,metrics.comp)<=optimality_tolerance
            converged=true;reason="feasible_stationary_point"
        end
        save!()
    end
    summary=rf_sizing_constraint_summary(current)
    emit("search_finished","SLP stopped after $(length(history)) iterations ($(replace(reason,'_'=>' '))). Structural mass $(rf_sizing_number(current["mass"])) kg. The "*rf_sizing_constraint_message(summary)*". A fresh solve will check the returned design.",summary)
    merge(Dict{String,Any}("method"=>"sequential_linear_programming","optimizer"=>"slp",
        "status"=>converged ? "converged" : "not_converged","converged"=>converged,
        "termination_reason"=>reason,"design"=>x,"mass"=>current["mass"],"initial_mass"=>mass_scale,
        "history"=>history,"evaluations"=>evaluations,"best_feasible"=>best,"response_ids"=>ids,
        "utilizations"=>copy(current["utilizations"]),"feasible"=>feasible(current),
        "all_rf_constraints"=>all_rf_constraints,"initial_design_projected_to_bounds"=>projected,
        "multipliers"=>dual,"penalty"=>rho,"kkt_scale"=>kkt_scale,"mass_scale"=>mass_scale,
        "constraint_revision"=>policy.revision,"certified_bound_response_ids"=>sort!(collect(policy.ids)),
        "constraint_policy_history"=>policy_history,"constraint_policy_restarts"=>length(policy_history),
        "projected_gradient_norm"=>metrics.pg,"complementarity_norm"=>metrics.comp,
        "complementarity_residual_norm"=>metrics.comp*kkt_scale,
        "augmented_projected_gradient_norm"=>metrics.augmented,"constraint_violation"=>max(0.,maximum(g)),
        "verification"=>"Independent reanalysis required","slp_diagnostics"=>diagnostics,
        "mass_change_kg"=>current["mass"]-mass_scale,
        "mass_change_percent"=>100*(current["mass"]/mass_scale-1)),summary)
end
