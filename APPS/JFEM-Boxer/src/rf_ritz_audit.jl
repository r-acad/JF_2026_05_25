# Recheck near-binding physical plates on the independently recovered FE field.
# Ritz trial spaces are nested. A larger space can increase utilization. The
# additional solve is a sensitivity test, not a discretization error bound.
include("rf_ritz_sweep.jl")

function rf_sizing_ritz_audit(state,rows,minimum_rf;progress=_ -> nothing,cancelled=()->false,
                              assess=rf_assessment_values)
    bases=Dict{String,Vector{Tuple{Int,Int}}}()
    limited=String[]
    for row in rows
        get(row,"certified_bound",false) && continue
        get(row,"failure_mode","") in ("skin_buckling","spar_web_buckling","rib_web_buckling") || continue
        minimum_rf*row["utilization"]>=0.98 || continue
        get(row,"method","")=="Exact bounded integer sine-mode search" && continue
        modes=get(row,"selected_modes",nothing)
        (modes===nothing || isempty(modes)) &&
            throw(ArgumentError("Missing Ritz basis for critical plate $(row["response_id"])"))
        a=maximum(first,modes);b=maximum(last,modes)
        m=cld(3a,2);n=cld(3b,2)
        if m*n>2500
            push!(limited,row["response_id"])
            continue
        end
        bases[row["response_id"]]=[(i,j) for i in 1:m for j in 1:n]
    end
    checked=Any[]
    output=copy(rows)
    report=Dict{String,Any}("count"=>length(bases),"basis_limit_ids"=>limited,"relative_threshold"=>0.98,
        "order_factor"=>1.5,"maximum_utilization_increase"=>0.,"new_failures"=>0,"checks"=>checked)
    isempty(bases) && return (;rows=output,report)
    cancelled() && throw(InterruptException())
    message="Checking $(length(bases)) critical plates on a larger Ritz basis using the independently recovered loads."
    progress(Dict("phase"=>"final_verification","event"=>"plate_refinement","log_message"=>message,"detail"=>message))
    input=merge(state.input,Dict("response_ids"=>sort!(collect(keys(bases))),"restrict_responses"=>true))
    replay=assess(input;derivatives=false,frozen_bases=bases,progress,cancelled)
    refined=replay["responses"]
    lookup=Dict(r["response_id"]=>r for r in refined)
    length(lookup)==length(refined) && keys(lookup)==keys(bases) ||
        throw(ArgumentError("Ritz verification changed the requested plate membership"))
    rf_sizing_check_rows(refined)
    for (i,row) in enumerate(rows)
        id=row["response_id"]
        haskey(bases,id) || continue
        other=lookup[id]
        length(bases[id])==get(other,"basis_size",0) ||
            throw(ArgumentError("Ritz verification did not recover the requested larger basis for $id"))
        u=row["utilization"];v=other["utilization"]
        v+1e-8*max(1.,u)>=u || throw(ArgumentError("The enlarged Ritz space unexpectedly reduced utilization at $id"))
        newly_failed=rf_above_margin(u,minimum_rf) && !rf_above_margin(v,minimum_rf)
        report["new_failures"]+=newly_failed
        report["maximum_utilization_increase"]=max(report["maximum_utilization_increase"],v-u)
        push!(checked,Dict("response_id"=>id,"original_utilization"=>u,"refined_utilization"=>v,
            "refined_m"=>maximum(first,bases[id]),"refined_n"=>maximum(last,bases[id]),
            "original_modes"=>length(row["selected_modes"]),"refined_modes"=>length(bases[id]),
            "new_failure"=>newly_failed))
        v>u && (output[i]=other)
    end
    (;rows=output,report)
end
