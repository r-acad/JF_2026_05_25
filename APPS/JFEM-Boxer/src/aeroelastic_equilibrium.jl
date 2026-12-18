# Static FE/VLM coupling for RF mass sizing. Standalone sensitivity requests
# and ordinary Run FE jobs retain their prescribed-load interpretation.
const AEROELASTIC_VERIFICATION_TOLERANCE=1e-8

function aeroelastic_options(options)
    strategy=get(options,"aero_strategy","A")
    strategy isa AbstractString && strategy in ("A","B","C","D") ||
        throw(ArgumentError("Choose aerodynamic strategy A, B, C or D."))
    batch=get(options,"aero_batch_size",5)
    batch isa Integer && !(batch isa Bool) && 1<=batch<=100 ||
        throw(ArgumentError("Choose 1 to 100 accepted sizing steps between aerodynamic updates."))
    limit=get(options,"aero_max_iterations",30)
    limit isa Integer && 2<=limit<=200 ||
        throw(ArgumentError("Allow 2 to 200 iterations per aeroelastic equilibrium."))
    tol=get(options,"aero_tolerance",1e-4)
    tol isa Real && !(tol isa Bool) && AEROELASTIC_VERIFICATION_TOLERANCE<=tol<=1e-2 ||
        throw(ArgumentError("Use a relative aeroelastic tolerance between 1e-8 and 0.01."))
    Dict{String,Any}("aero_strategy"=>String(strategy),"aero_batch_size"=>Int(batch),
        "aero_max_iterations"=>Int(limit),"aero_tolerance"=>Float64(tol))
end

function aeroelastic_metadata(options)
    strategy=options["aero_strategy"]
    gradient=strategy=="D" ? "Coupled adjoint with implicit circulation and trim derivatives" :
        strategy=="A" ? "Structural adjoint with prescribed aerodynamic loads" :
        "Structural adjoint with frozen aerodynamic loads (approximate)"
    Dict{String,Any}("strategy"=>strategy,"batch_size"=>options["aero_batch_size"],
        "max_iterations"=>options["aero_max_iterations"],"tolerance"=>options["aero_tolerance"],
        "verification_tolerance"=>AEROELASTIC_VERIFICATION_TOLERANCE,
        "gradient"=>gradient,"refresh_count"=>0,"structural_solves"=>0,"final_cases"=>Any[])
end

"""Recover BASIC translations and rotations from the expanded FE solution, including RBE3s."""
function aeroelastic_pose(m,surface,forward)
    sub=only(forward["subcases"])
    Int(forward["sol_type"])==106 && sensitivity_nonlinear_convergence(sub)
    u=sub["u_analysis"]
    q=zeros(6length(surface.refs))
    for (i,node) in enumerate(surface.refs)
        j=sub["id_map"][m.node_ids[node]]
        R=sub["node_R"][j]
        for offset in (0,3)
            q[6i-5+offset:6i-3+offset].=R*view(u,6j-5+offset:6j-3+offset)
        end
    end
    all(isfinite,q)||throw(ArgumentError("The FE solution has non-finite motion at an aerodynamic reference."))
    q
end

function aeroelastic_relaxation(omega,previous,residual)
    previous===nothing && return 1.
    change=residual.-previous
    squared=dot(change,change)
    squared<=eps()*dot(previous,previous) && return omega
    clamp(-omega*dot(previous,change)/squared,0.1,1.25)
end

"""Iterate q = H u(P(q)) with bounded Aitken relaxation.

The two convergence tests compare unrelaxed interface motion and the change
in applied wrenches at that motion. A small relaxation factor cannot by
itself cause convergence. Return the exact loads used in the accepted deck.
"""
function aeroelastic_equilibrium(m,case_id,solve_structure,options;progress=_ -> nothing,cancelled=()->false)
    surface=aeroelastic_surface(m)
    n=length(surface.refs)
    chord=m.wing.chord_root
    # Compare translations with chord-scaled rotations, and forces with
    # moments divided by the same length, preserving the virtual work pairing.
    scale=repeat([1.,1.,1.,chord,chord,chord],n)
    tol=options["aero_tolerance"]
    limit=options["aero_max_iterations"]
    q=zeros(6n)
    function aero(pose)
        cancelled()&&throw(InterruptException())
        try
            aeroelastic_loads(m,surface,pose;lift_rtol=1e-11,lift_atol=1e-9)
        catch err
            err isa ArgumentError || rethrow()
            throw(ArgumentError("Load case $case_id could not update the aerodynamic loads. $(err.msg)"))
        end
    end
    loads=aero(q)
    previous=nothing
    omega=1.
    history=Dict{String,Any}[]
    for iteration in 1:limit
        cancelled()&&throw(InterruptException())
        forward=solve_structure(loads)
        solved=aeroelastic_pose(m,surface,forward)
        residual=(solved.-q).*scale
        dq=norm(residual)/max(norm(solved.*scale),norm(q.*scale),eps()*chord)
        # Compare actual wrenches on both shapes, not just the integrated lift
        # which may be held exactly constant by the angle-of-attack trim.
        check=aero(solved)
        applied=aeroelastic_station_vector(surface,loads)./scale
        updated=aeroelastic_station_vector(surface,check)./scale
        df=norm(updated.-applied)/max(norm(updated),norm(applied),eps())
        all(isfinite,(dq,df))||throw(ArgumentError("Non-finite FE/VLM residual for load case $case_id."))
        converged=dq<=tol && df<=tol
        omega=aeroelastic_relaxation(omega,previous,residual)
        summary=loads.summary
        record=Dict{String,Any}("case_id"=>case_id,"iterations"=>iteration,"displacement_residual"=>dq,
            "load_residual"=>df,"relaxation"=>omega,"alpha_deg"=>summary["alpha_deg"],
            "lift_N"=>summary["lift_N"],"converged"=>converged)
        push!(history,record)
        message="Load case $case_id, FE/VLM iteration $iteration of $limit. Relative motion change $(rf_sizing_number(dq)), load change $(rf_sizing_number(df)), target $tol. Half-wing lift $(rf_sizing_number(summary["lift_N"])) N at $(rf_sizing_number(summary["alpha_deg"])) degrees."
        progress(merge(record,Dict("phase"=>"aeroelastic","event"=>"equilibrium_iteration",
            "detail"=>message,"log_message"=>message)))
        if converged
            diagnostics=merge(record,Dict{String,Any}("history"=>history,"reference_count"=>n,
                "lift_matching"=>get(summary,"lift_matching",nothing),"warnings"=>get(summary,"warnings",String[]),
                "force_error_N"=>summary["force_error_N"],"moment_error_Nm"=>summary["moment_error_Nm"]))
            return (;loads,forward,aeroelastic=(;surface,q,diagnostics))
        end
        iteration==limit && throw(ArgumentError("FE/VLM equilibrium did not converge. "*message*
            " Review the supports, stiffness and flight condition or increase the equilibrium iteration limit."))
        previous=residual
        if omega==1.
            q=solved
            loads=check
        else
            q=q.+omega.*(solved.-q)
            loads=aero(q)
        end
    end
    error("No aeroelastic iterations requested")
end
