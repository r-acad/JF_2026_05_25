# SPDX-License-Identifier: AGPL-3.0
struct StationSeeds end

"""Implicit differentiation of a single, already converged lift condition.

`evaluate(q,alpha,cache)` returns a vector `output` and scalar `lift`. Incidence
is in radians. A constant target gives dα/dq = −Lq/Lα. When lift matching is
disabled there is no incidence seed or correction. No trim iterations are
differentiated and no perturbed geometry is solved.
"""
function linearize(evaluate,q,active,alpha;target=nothing,cancelled=()->false,
                   progress=(completed,total)->nothing)
    all(isfinite,q)&&isfinite(alpha)||throw(ArgumentError("Non-finite aerodynamic state"))
    allunique(active)&&all(i->i isa Integer && !(i isa Bool) && i in eachindex(q),active)||
        throw(ArgumentError("Expected distinct station component indices"))
    target===nothing || isfinite(target)||throw(ArgumentError("Non-finite target lift"))
    cancelled()&&throw(InterruptException())
    cache=Dict{Symbol,Any}(:cancelled=>cancelled)
    m=length(active)
    trimmed=target!==nothing
    columns=m+Int(trimmed)
    # A single dual type controls compilation cost for different block sizes
    # and panel counts. The final block is padded with inactive lanes.
    width=8
    T=ForwardDiff.Dual{StationSeeds,Float64,width}
    seed(value,lane)=T(Float64(value),ForwardDiff.Partials(ntuple(k->Float64(k==lane),Val(width))))
    output=Float64[]
    J=zeros(0,0)
    lift=0.
    dL=zeros(columns)
    progress(0,columns)
    for start in 1:width:max(1,columns)
        cancelled()&&throw(InterruptException())
        stop=min(columns,start+width-1)
        state=T.(q)
        for j in start:min(stop,m)
            i=active[j]
            state[i]=seed(q[i],j-start+1)
        end
        angle=seed(alpha,trimmed ? columns-start+1 : 0)
        data=evaluate(state,angle,cache)
        if start==1
            lift=ForwardDiff.value(data.lift)
            output=ForwardDiff.value.(data.output)
            J=Matrix{Float64}(undef,length(output),columns)
            all(isfinite,output)&&isfinite(lift)||error("Non-finite aerodynamic response")
        end
        for j in start:stop
            lane=j-start+1
            dL[j]=ForwardDiff.partials(data.lift,lane)
            for i in eachindex(output)
                J[i,j]=ForwardDiff.partials(data.output[i],lane)
            end
        end
        progress(stop,columns)
    end
    cancelled()&&throw(InterruptException())
    all(isfinite,dL)&&all(isfinite,J)||error("Non-finite aerodynamic partial derivative")
    alpha_gradient=zeros(m)
    if trimmed
        isapprox(lift,target;rtol=1e-8,atol=1e-6)||
            throw(ArgumentError("The VLM state does not match the requested lift at the supplied incidence."))
        abs(dL[end])>sqrt(eps())*max(abs(lift),1.)||
            throw(ArgumentError("The lift slope is too small to differentiate the trim condition."))
        for j in 1:m
            alpha_gradient[j]=-dL[j]/dL[end]
            @views J[:,j].+=alpha_gradient[j].*J[:,end]
        end
    end
    all(isfinite,alpha_gradient)&&all(isfinite,J)||error("Non-finite trimmed load derivative")
    (;output,D=trimmed ? J[:,1:m] : J,lift,alpha_gradient,
      lift_slope=trimmed ? dL[end] : nothing, factorizations=get(cache,:factorizations,0))
end

"""Linearize the deformed lattice, circulation, panel recovery and transfer.

With `panels=true`, return pressure, physical circulation and wind-axis
coefficient Jacobians in addition to the station load Jacobian. Station rows
are six BASIC components per GRID, columns follow `active` exactly.
"""
function load_jacobian(problem,q,active,alpha;panels=false,kwargs...)
    n=6length(problem.stations)
    length(q)==length(problem.dead)==n || throw(DimensionMismatch("Expected six components per station"))
    length(problem.vertices)*3==length(first(problem.grids))||
        throw(DimensionMismatch("Missing wing vertex bindings"))
    evaluate=(state,angle,cache)->response(problem,state,angle,cache;panels)
    result=linearize(evaluate,q,active,alpha;kwargs...)
    panels||return result
    r=length(problem.receivers)
    J=result.D
    merge(result,(;D=J[1:n,:],pressure=J[n+1:n+r,:],
        circulation=J[n+r+1:n+2r,:],wind_coefficients=J[n+2r+1:end,:]))
end
