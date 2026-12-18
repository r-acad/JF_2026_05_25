"""Verify a fixed stock assignment on successively larger plate spaces.

This holds the sections and recovered FE field fixed. Resolution and physical
feasibility are independent. Retain the greater utilization at every level.
"""
function rf_sizing_ritz_sweep(state,rows,minimum_rf;max_refinements=3,tolerance=1e-4,
        progress=_->nothing,cancelled=()->false,assess=rf_assessment_values)
    max_refinements isa Integer && !(max_refinements isa Bool) && 1<=max_refinements<=6 ||
        throw(ArgumentError("Choose 1 to 6 Ritz refinements for a fixed catalogue design"))
    all(x->x isa Real && !(x isa Bool) && isfinite(x) && x>0,(minimum_rf,tolerance)) ||
        throw(ArgumentError("A positive RF and refinement tolerance are required"))
    rf_sizing_check_rows(rows)
    allunique(r["response_id"] for r in rows) || throw(ArgumentError("Duplicate RF in Ritz sweep"))
    reports=Any[]
    verified=rows
    status="refinement_limit"
    for level in 1:max_refinements
        cancelled() && throw(InterruptException())
        audit=rf_sizing_ritz_audit(state,verified,minimum_rf;progress,cancelled,assess)
        push!(reports,audit.report)
        verified=audit.rows
        if !isempty(audit.report["basis_limit_ids"])
            status="basis_limit"
            break
        elseif minimum_rf*audit.report["maximum_utilization_increase"]<=tolerance
            status="resolved"
            break
        end
    end
    peak=maximum(r["utilization"] for r in verified)
    resolved=status=="resolved"
    (;rows=verified,reports,status,resolved,max_utilization=peak,
        feasible=resolved && rf_above_margin(peak,minimum_rf))
end
