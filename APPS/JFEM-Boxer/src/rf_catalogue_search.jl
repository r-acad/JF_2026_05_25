# Research interface for discrete RF sizing. The optimizer sees only the
# oracle value of a design it requests. It has no global catalogue of scores.

function rf_stock_ranking(mass,u,minimum_rf)
    feasible=iszero(u) || (u<inv(Float64(minimum_rf)) && inv(u)>minimum_rf)
    feasible ? (0,0.,mass) : (1,u,mass)
end

# Traverse the exact one- and two-zone neighborhood without materializing
# the pair list. Number moves in the original zone/entry order. That order
# determines both the sum of floating-point increments and the tie breaker,
# even though the search visits moves in order of increasing mass.
function rf_stock_plan(model,zones,choices,current,incumbent,cache,pairs,cancelled)
    cancelled() && throw(InterruptException())
    u=model.utilizations
    all(x->isfinite(x) && x>=0,u) || throw(ArgumentError("Invalid screened utilizations"))
    isapprox(maximum(u;init=0.),incumbent.max_utilization;rtol=1e-8,atol=1e-12) ||
        throw(ArgumentError("The catalogue linearization must contain the current governing RF"))
    options=[(i,entry) for (i,z) in enumerate(zones) for entry in choices[z] if entry!=current[i]]
    moves=map(options) do (i,entry)
        cancelled() && throw(InterruptException())
        z=zones[i]
        e=model.effects[(z,entry)]
        isfinite(e.mass_delta) && length(e.du)==length(u) && all(isfinite,e.du) ||
            throw(ArgumentError("Incomplete RF or mass change for $z entry $entry"))
        mass=incumbent.mass_kg+e.mass_delta
        isfinite(mass) && mass>0 || throw(ArgumentError("Invalid stock proposal"))
        (;i,entry,mass,e.mass_delta,e.du)
    end
    # Encode no-good cuts as move numbers relative to this incumbent. This
    # avoids constructing a tuple of hundreds of zones for each promising pair.
    index=Dict(option=>i for (i,option) in enumerate(options))
    blocked=Set{Tuple{Int,Int}}()
    for key in keys(cache)
        cancelled() && throw(InterruptException())
        length(key)==length(current) || continue
        a=b=0
        for i in eachindex(current)
            key[i]==current[i] && continue
            j=get(index,(i,key[i]),0)
            if j==0 || b!=0
                a=0
                break
            end
            if a==0
                a=j
            else
                b=j
            end
        end
        a==0 || push!(blocked,(a,b))
    end
    # The sizing model supplies Float64 rows and deltas. Keep an unpruned
    # traversal for other numeric types. Casting mixed-precision effects to
    # one running minimum could round a valid bound in the wrong direction.
    bounded=eltype(u)===Float64 && all(m->m.mass isa Float64 &&
        m.mass_delta isa Float64 && eltype(m.du)===Float64,moves)
    order=bounded ? sortperm(moves;by=a->a.mass_delta) : collect(eachindex(moves))
    rows=sortperm(collect(u);rev=true)
    bounds=bounded && pairs && !isempty(moves) ? rf_stock_pair_bounds(moves,u,cancelled) : nothing
    (;moves,u,order,rows,pairs,bounded,bounds,blocked)
end

# For each move a, take the componentwise minima over all moves b in a
# strictly later zone. The minimizer can differ between rows. The resulting
# peak is a lower bound for every allowed pair, including after excluding
# previously evaluated designs. Only one running vector is needed.
function rf_stock_pair_bounds(moves,u,cancelled)
    n=length(moves)
    lower=fill((mass=Inf,peak=Inf),n)
    delta=collect(last(moves).du)
    min_mass=last(moves).mass_delta
    lastidx=n
    while lastidx>0
        cancelled() && throw(InterruptException())
        firstidx=lastidx
        while firstidx>1 && moves[firstidx-1].i==moves[lastidx].i
            firstidx-=1
        end
        if lastidx<n
            for i in firstidx:lastidx
                a=moves[i]
                peak=0.
                for k in eachindex(u)
                    peak=max(peak,u[k]+a.du[k]+delta[k])
                end
                mass=a.mass+min_mass
                isfinite(peak) && isfinite(mass) && mass>0 || throw(ArgumentError("Invalid stock proposal"))
                lower[i]=(;mass,peak)
            end
        end
        for i in firstidx:lastidx
            min_mass=min(min_mass,moves[i].mass_delta)
            delta.=min.(delta,moves[i].du)
        end
        lastidx=firstidx-1
    end
    lower
end

function rf_stock_consider(plan,i,j,mass,best,minimum_rf)
    a=plan.moves[i]
    peak=0.
    # A running maximum only increases. Once the candidate cannot beat the
    # best violation, further row products cannot change the choice.
    tie=(j!=0,i,j)
    limit=best===nothing ? Inf : first(best.rank)==0 ? inv(Float64(minimum_rf)) : best.peak
    wins_tie=best===nothing || (mass,tie)<(best.mass,best.tie)
    for k in plan.rows
        peak=max(peak,plan.u[k]+a.du[k]+(j==0 ? 0. : plan.moves[j].du[k]))
        isfinite(peak) || throw(ArgumentError("Invalid stock proposal"))
        (peak>limit || (peak==limit && !wins_tie)) && return best
    end
    isfinite(mass) && mass>0 || throw(ArgumentError("Invalid stock proposal"))
    rank=rf_stock_ranking(mass,peak,minimum_rf)
    if (best===nothing || (rank,tie)<(best.rank,best.tie)) && !((i,j) in plan.blocked)
        return (;rank,tie,mass,peak)
    end
    best
end

# A rejected proposal adds a cut to the same plan. All other data are valid
# until a new incumbent is accepted and a fresh linearization is requested.
function rf_stock_next!(plan,current,minimum_rf,cancelled)
    cancelled() && throw(InterruptException())
    (;moves,order,bounded,bounds)=plan
    best=nothing
    for i in order
        cancelled() && throw(InterruptException())
        mass=moves[i].mass+0.
        bounded && best!==nothing && first(best.rank)==0 && mass>best.mass && break
        best=rf_stock_consider(plan,i,0,mass,best,minimum_rf)
    end
    if plan.pairs
        for i in order
            cancelled() && throw(InterruptException())
            a=moves[i]
            # This global lower bound increases along the outer traversal.
            bounded && best!==nothing && first(best.rank)==0 &&
                a.mass+moves[first(order)].mass_delta>best.mass && break
            if bounds!==nothing
                lb=bounds[i]
                isfinite(lb.mass) || continue
                best!==nothing && rf_stock_ranking(lb.mass,lb.peak,minimum_rf)>best.rank && continue
            end
            for (p,j) in enumerate(order)
                p%1024==0 && cancelled() && throw(InterruptException())
                b=moves[j]
                b.i>a.i || continue
                mass=a.mass+b.mass_delta
                # Equality must remain eligible to preserve the original tie order.
                bounds!==nothing && best!==nothing &&
                    rf_stock_ranking(mass,lb.peak,minimum_rf)>best.rank && break
                best=rf_stock_consider(plan,i,j,mass,best,minimum_rf)
            end
        end
    end
    best===nothing && return nothing
    _,i,j=best.tie
    push!(plan.blocked,(i,j))
    a=moves[i]
    key=Base.setindex(current,a.entry,a.i)
    if j!=0
        b=moves[j]
        key=Base.setindex(key,b.entry,b.i)
    end
    (;key,best.rank,best.mass,best.peak)
end

function rf_catalogue_proposal(model,zones,choices,current,incumbent,cache,
                               minimum_rf,pairs,cancelled)
    plan=rf_stock_plan(model,zones,choices,current,incumbent,cache,pairs,cancelled)
    rf_stock_next!(plan,current,minimum_rf,cancelled)
end

"""Best-improvement search on a product of admissible section lists.

Each zone selects a complete entry. Try all single-zone changes and, when
enabled, all two-zone changes around the current design. The oracle takes a
zone-to-entry dictionary and returns mass_kg, max_utilization and critical_id.
It must check the same complete set of physical criteria at every candidate.
An infeasible start first minimizes peak utilization. Once feasible only
strict mass reductions are accepted. Equality at the RF threshold fails.

The evaluation budget counts distinct designs. A separate final call to
verify, if supplied, bypasses the cache. A local certificate requires a
complete neighborhood sweep. No global optimum is inferred here.

Supply linearize(choice) for adjoint-guided replacements. Return utilizations
and effects[(zone,entry)] = (;mass_delta,du) for each possible replacement.
Only assessed improvements are accepted. With certify=true check remaining
moves even if the linear model predicts no improvement.
"""
function rf_catalogue_search(choices,initial,evaluate;minimum_rf=1.0,pairs=true,
        max_evaluations=1000,verify=nothing,linearize=nothing,certify=false,
        progress=_->nothing,cancelled=()->false)
    minimum_rf isa Real && !(minimum_rf isa Bool) && isfinite(minimum_rf) && minimum_rf>0 ||
        throw(ArgumentError("The required reserve factor must be finite and positive"))
    max_evaluations isa Integer && !(max_evaluations isa Bool) && max_evaluations>0 ||
        throw(ArgumentError("The evaluation budget must be a positive integer"))
    !isempty(choices) && keys(initial)==keys(choices) ||
        throw(ArgumentError("Choose exactly one initial entry per catalogue zone"))
    zones=sort!(collect(keys(choices)))
    for z in zones
        ids=choices[z]
        allunique(ids) && all(id->id isa AbstractString && !isempty(id),ids) && initial[z] in ids ||
            throw(ArgumentError("Check catalogue options and starting entry in zone $z"))
    end
    design(key)=Dict(zip(zones,key))
    cache=Dict{Tuple,NamedTuple}()
    trail=NamedTuple[]
    function score(key,oracle)
        cancelled() && throw(InterruptException())
        r=oracle(design(key))
        mass=Float64(r.mass_kg)
        u=Float64(r.max_utilization)
        isfinite(mass) && mass>0 && isfinite(u) && u>=0 ||
            throw(ArgumentError("Invalid mass or peak utilization in a catalogue evaluation"))
        rank=rf_stock_ranking(mass,u,minimum_rf)
        feasible=first(rank)==0
        (;mass_kg=mass,max_utilization=u,critical_id=string(r.critical_id),feasible,rank)
    end
    function sample(key)
        cancelled() && throw(InterruptException())
        haskey(cache,key) && return cache[key]
        length(cache)<max_evaluations || return nothing
        val=score(key,evaluate)
        cache[key]=merge(val,(;index=length(trail)+1))
        push!(trail,(;choice=design(key),mass_kg=val.mass_kg,max_utilization=val.max_utilization,
                      critical_id=val.critical_id,feasible=val.feasible))
        cache[key]
    end
    current=Tuple(initial[z] for z in zones)
    accepted=Int[1]
    incumbent=sample(current)
    complete=false
    guided=linearize!==nothing
    screened_stop=false
    predictions=NamedTuple[]
    linearizations=0
    while true
        iteration=length(accepted)-1
        message="Catalogue iteration $iteration. Structural mass $(incumbent.mass_kg) kg. Peak utilization $(incumbent.max_utilization) at $(incumbent.critical_id). Evaluated $(length(cache)) designs."
        progress(Dict("phase"=>"catalogue_search","iteration"=>iteration,"log_message"=>message,"detail"=>message))
        if guided
            cancelled() && throw(InterruptException())
            model=linearize(design(current))
            linearizations+=1
            improved=false
            plan=rf_stock_plan(model,zones,choices,current,incumbent,cache,pairs,cancelled)
            while true
                p=rf_stock_next!(plan,current,minimum_rf,cancelled)
                if p===nothing
                    complete=true
                    break
                end
                if !certify && !(p.rank<incumbent.rank)
                    screened_stop=true
                    break
                end
                trial=sample(p.key)
                trial===nothing && break
                isapprox(p.mass,trial.mass_kg;rtol=1e-8,atol=1e-10) ||
                    error("Catalogue section mass prediction disagrees with structural mass after reanalysis")
                improved=trial.rank<incumbent.rank
                push!(predictions,(;base=incumbent.index,trial=trial.index,
                    predicted_mass_kg=p.mass,predicted_peak=p.peak,actual_peak=trial.max_utilization,accepted=improved))
                if improved
                    current=p.key;incumbent=trial
                    push!(accepted,trial.index)
                    break
                end
            end
            improved || break
            continue
        end
        best=current
        best_val=incumbent
        best_index=last(accepted)
        exhausted=false
        # Generate candidates lazily. Price all single-zone moves before pairs.
        function try_entry(key)
            value=sample(key)
            if value===nothing
                exhausted=true
            elseif value.rank<best_val.rank
                best=key
                best_val=value
                best_index=value.index
            end
        end
        for i in eachindex(zones),entry in choices[zones[i]]
            entry==current[i] && continue
            try_entry(Base.setindex(current,entry,i))
            exhausted && break
        end
        if pairs && !exhausted
            for i in eachindex(zones),j in i+1:length(zones),
                    a in choices[zones[i]],b in choices[zones[j]]
                (a==current[i] || b==current[j]) && continue
                try_entry(Base.setindex(Base.setindex(current,a,i),b,j))
                exhausted && break
            end
        end
        if best==current
            complete=!exhausted
            break
        end
        current=best
        incumbent=best_val
        push!(accepted,best_index)
        exhausted && break
    end
    cancelled() && throw(InterruptException())
    verified=verify!==nothing
    if verified
        check=score(current,verify)
        check.feasible==incumbent.feasible &&
            isapprox(check.mass_kg,incumbent.mass_kg;rtol=1e-10) &&
            isapprox(check.max_utilization,incumbent.max_utilization;rtol=1e-7,atol=1e-10) ||
            error("Independent verification changed the catalogue mass, utilization or feasibility")
        incumbent=check
    end
    (;choice=design(current),incumbent.mass_kg,incumbent.max_utilization,incumbent.critical_id,
      incumbent.feasible,verified,complete,minimum_rf,pairs,evaluations=length(cache),accepted,trail,
      guided,linearizations,predictions,
      termination=complete ? (incumbent.feasible ? "local_minimum" : "infeasible_local_minimum") :
          screened_stop ? "no_predicted_improvement" : "evaluation_limit")
end

function rf_catalogue_verify_rows(original,repeat)
    keys(original)==keys(repeat) || error("Independent verification changed RF membership")
    for (id,u) in repeat
        isapprox(original[id],u;rtol=1e-7,atol=1e-10) ||
            error("Independent verification changed utilization at $id from $(original[id]) to $u")
    end
end

"""Run a small, fully reanalyzed catalogue neighborhood using native Boxer RF checks.

The zones dictionary lists disjoint property IDs. Omitted properties keep
their original entries. Optional allowed lists further restrict the common
entries in a zone. The plate policy stays fixed across all evaluations.
Use strengthened_bounds=true to take the stronger of the two bending
certificates for the preselected bound_ids. This leaves Ritz rows alone.
With ritz_refinements > 0, recheck near-limit Ritz plates on nested spaces
at every design. Unresolved checks stop the search and are saved on disk.
Set spectral_budget to 1 through 2048 for an additional all-mode plate
check at final verification. Zero disables this check. Only inconclusive
plates can reach the optional 1536 and 2048 levels.
Use equilibrate=true to solve FE/VLM equilibrium at every design. The
default direct comparison uses no gradients. Set guided=true to rank
proposals by screened adjoints. Only a full sweep certifies a neighborhood.
"""
function rf_catalogue_sizing(b,zones,directory;native,solve,case_ids,initial=nothing,
        allowed=Dict(),bound_ids=String[],strengthened_bounds::Bool=false,minimum_rf=1.0,max_evaluations=100,
        ritz_refinements=0,ritz_tolerance=1e-4,spectral_budget=0,
        pairs=true,equilibrate=false,guided=false,certify=false,active_percentile=10.,
        progress=_->nothing,cancelled=()->false)
    if ispath(directory) && (!isdir(directory) || !isempty(readdir(directory)))
        throw(ArgumentError("Choose a new or empty catalogue run directory to avoid reusing stale analysis results"))
    end
    guided && rf_sizing_controls(minimum_rf,active_percentile)
    spectral_budget isa Integer && !(spectral_budget isa Bool) && 0<=spectral_budget<=2048 ||
        throw(ArgumentError("Use a spectral budget of 1 to 2048 or zero to disable the final plate audit"))
    ritz_refinements isa Integer && !(ritz_refinements isa Bool) && 0<=ritz_refinements<=6 &&
        ritz_tolerance isa Real && !(ritz_tolerance isa Bool) && isfinite(ritz_tolerance) && ritz_tolerance>0 ||
        throw(ArgumentError("Use a whole number of Ritz refinements from 0 to 6 and a positive tolerance"))
    cases=load_case_specs(b.model.params)
    allids=Set(string(c.id) for c in cases)
    case_ids isa AbstractVector && !isempty(case_ids) && allunique(string.(case_ids)) && issubset(string.(case_ids),allids) ||
        throw(ArgumentError("Choose distinct existing load cases for discrete sizing"))
    for c in cases
        string(c.id) in string.(case_ids) || continue
        string(get(c.params,"output.solution","101")) in ("101","106") ||
            throw(ArgumentError("Case $(c.id) requires a static SOL101 or SOL106 solution for RF sizing"))
        guided && !equilibrate && get(c.params,"loads.follower_forces",false) &&
            throw(ArgumentError("Case $(c.id) requires fixed-direction structural loads for catalogue sensitivities"))
        equilibrate || continue
        get(c.params,"loads.method","")=="vortex_lattice" ||
            throw(ArgumentError("Case $(c.id) needs vortex-lattice loads for aerodynamic equilibrium"))
        get(c.params,"loads.follower_forces",false) &&
            throw(ArgumentError("Disable follower forces in case $(c.id) before updating loads on the deformed lattice"))
    end
    issubset(keys(allowed),keys(zones)) || throw(ArgumentError("Unknown zone in catalogue restrictions"))
    options=Dict{keytype(zones),Vector{String}}()
    start=Dict{keytype(zones),String}()
    assigned=Set{Int}()
    for (name,pids) in zones
        allunique(pids) && isdisjoint(assigned,pids) ||
            throw(ArgumentError("A property can belong to only one catalogue zone"))
        union!(assigned,pids)
        common=rf_catalogue_choices(b,pids)
        ids=get(allowed,name,common)
        !isempty(ids) && issubset(ids,common) ||
            throw(ArgumentError("Zone $name needs entries admissible for every member"))
        options[name]=collect(ids)
        if initial===nothing
            entries=[b.locations[pid].initial for pid in pids]
            allequal(entries) || throw(ArgumentError("Choose a shared starting entry for zone $name"))
            start[name]=first(entries)
        end
    end
    membership=Ref{Union{Nothing,Set{String}}}(nothing)
    bounds=Set{String}(bound_ids)
    controls=equilibrate ? aeroelastic_options(Dict("aero_strategy"=>"C","aero_tolerance"=>1e-8)) : nothing
    request=Dict{String,Any}("case_ids"=>case_ids,"method"=>"maximum")
    zone_order=sort!(collect(keys(zones)))
    records=Dict{Tuple,String}()
    latest=Ref{Any}(nothing)
    function evaluate(choice,folder)
        cancelled() && throw(InterruptException())
        selection=Dict(pid=>choice[name] for (name,pids) in zones for pid in pids)
        model=rf_catalogue_model(b,selection)
        actual=rf_catalogue_assignment(b,model)
        all(actual[pid]==get(selection,pid,loc.initial) for (pid,loc) in b.locations) ||
            error("Catalogue assignment changed outside the selected zones")
        dir=joinpath(directory,folder)
        state=rf_evaluate_design(model,request,dir;native,solve,progress,cancelled,
            coupling=controls,derivatives=false)
        rf_sizing_check_cases(state.rows,case_ids,state.assessment["excluded_cases"])
        if equilibrate
            diagnostics=[state.forwards[string(id)].aeroelastic.diagnostics for id in case_ids]
            all(d->d["converged"] && max(d["displacement_residual"],d["load_residual"])<=controls["aero_tolerance"],
                diagnostics) || error("Incomplete aerodynamic equilibrium during catalogue sizing")
            sensitivity_json_write(joinpath(dir,"aeroelastic.json"),rf_json_safe(diagnostics))
        end
        physical=Set{String}(r["response_id"] for r in state.rows)
        length(physical)==length(state.rows) && issubset(bounds,physical) ||
            error("Duplicate RF checks or unknown fixed plate bounds")
        membership[]===nothing && (membership[]=physical)
        physical==membership[] || error("Physical RF membership changed during the catalogue search")
        rows=rf_optimization_responses(state.rows,bounds;discover=false,derivatives=false,
            strengthened=strengthened_bounds)
        rf_sizing_check_rows(rows)
        if ritz_refinements>0
            sweep=rf_sizing_ritz_sweep(state,rows,minimum_rf;max_refinements=ritz_refinements,
                tolerance=ritz_tolerance,progress,cancelled)
            sensitivity_json_write(joinpath(dir,"ritz_levels.json"),rf_json_safe(sweep.reports))
            sweep.resolved || throw(ArgumentError("Catalogue plate verification stopped at $folder "*
                "($(replace(sweep.status,'_'=>' '))). Review ritz_levels.json before resuming sizing."))
            rows=sweep.rows
        end
        critical=argmax(r->r["utilization"],rows)
        mass=weights_payload(model;include_mass_properties=false)["totals"]["structure_mass_kg"]
        record=(;mass_kg=mass,max_utilization=critical["utilization"],critical_id=critical["response_id"])
        utilizations=Dict(r["response_id"]=>r["utilization"] for r in rows)
        audit=(;record,case_ids,choice,utilizations,checks=length(rows),bound_ids=sort!(collect(bounds)),
               violations=count(r->!rf_above_margin(r["utilization"],minimum_rf),rows),
               catalogue=b.revision,sha256=b.sha256,minimum_rf,equilibrate,guided,active_percentile,
               strengthened_bounds,ritz_refinements,ritz_tolerance,spectral_budget)
        path=joinpath(dir,"catalogue_check.json")
        sensitivity_json_write(path,rf_json_safe(audit))
        key=Tuple(choice[z] for z in zone_order)
        if folder=="final_verification"
            original=JSON.parsefile(records[key])["utilizations"]
            rf_catalogue_verify_rows(original,utilizations)
            if spectral_budget>0
                # Check the recovered membrane fields directly. Sizing and
                # adjoint gradients keep their original, fixed plate policy.
                report=rf_spectral_plate_sweep(state.rows;budget=spectral_budget,
                    minimum_rf,progress,cancelled)
                sensitivity_json_write(joinpath(dir,"spectral_plates.json"),rf_json_safe(report))
                if audit.violations==0 && report.failed+report.unresolved>0
                    error("Final plate verification found $(report.failed) failed and "*
                        "$(report.unresolved) inconclusive checks out of $(report.checked). "*
                        "Review final_verification/spectral_plates.json before accepting this design.")
                end
            end
        else
            records[key]=path
            guided && (latest[]=(;choice,state,rows,dir))
        end
        record
    end
    sequence=Ref(0)
    function trial(choice)
        sequence[]+=1
        evaluate(choice,"design_$(lpad(sequence[],5,'0'))")
    end
    function linearization(choice)
        base=latest[]
        base.choice==choice || error("Catalogue adjoint state does not match the accepted design")
        latest[]=nothing
        model=rf_catalogue_linearization(b,zones,options,choice,base.state,base.rows;
            native,equilibrate,minimum_rf,active_percentile,progress,cancelled)
        sensitivity_json_write(joinpath(base.dir,"catalogue_screen.json"),rf_json_safe(
            (;model.response_ids,model.utilizations,active_percentile,equilibrate,strengthened_bounds)))
        model
    end
    result=rf_catalogue_search(options,something(initial,start),trial;minimum_rf,pairs,max_evaluations,
        linearize=guided ? linearization : nothing,certify,
        verify=choice->evaluate(choice,"final_verification"),progress,cancelled)
    sensitivity_json_write(joinpath(directory,"catalogue_search.json"),rf_json_safe(result))
    result
end
