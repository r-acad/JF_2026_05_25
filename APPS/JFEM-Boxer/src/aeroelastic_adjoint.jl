using LinearAlgebra
using SparseArrays

"""Sparse map H from free structural displacements to BASIC station motion.

The virtual-work transpose maps station wrenches back to free DOFs. Use the
native GRID ordering, flattened constraint map and GRID output frames for
both translation and rotation, including dependent reference points.
"""
function aeroelastic_station_map(context,surface)
    op=context.op
    free_index=zeros(Int,op.ndof)
    free_index[op.free].=eachindex(op.free)
    rows=Int[];cols=Int[];values=Float64[]
    for (station,ref) in enumerate(surface.refs)
        gid=context.wing.node_ids[ref]
        node=get(op.id_map,gid,0)
        node>0||error("Aerodynamic reference GRID $gid is missing from the structural model")
        R=op.node_R[node]
        for offset in (0,3),i in 1:3,j in 1:3
            iszero(R[i,j])&&continue
            local_dof=6(node-1)+offset+j
            for (dof,weight) in get(op.rbe3_map,local_dof,((local_dof,1.),))
                haskey(op.rbe3_map,dof)&&error("Aerodynamic coupling requires flattened structural constraints")
                index=free_index[dof]
                iszero(index)&&continue
                push!(rows,6(station-1)+offset+i)
                push!(cols,index)
                push!(values,R[i,j]*weight)
            end
        end
    end
    dropzeros!(sparse(rows,cols,values,6length(surface.refs),length(op.free)))
end

# Differentiate only the active station coordinates at the accepted incidence.
function aeroelastic_adjoint_linearization(context,surface,q,progress,cancelled;equilibrium_loads=nothing)
    full_H=aeroelastic_station_map(context,surface)
    # A stationary engine may still receive a changed load from interference.
    # Its motion columns vanish but its force rows must remain.
    recipients=sort!(unique(rowvals(full_H)))
    active=filter(i->surface.moving[cld(i,6)],recipients)
    H=full_H[recipients,:]
    B=full_H[active,:]
    D=isempty(active) ? zeros(length(recipients),0) :
        aeroelastic_load_linearization(context.wing,surface,q,active;
            progress,cancelled,equilibrium_loads).D[recipients,:]
    function report(j,m)
        message=j==0 ? "Computing structural flexibility at the aerodynamic stations." :
            "Computed structural flexibility for $j of $m station components."
        progress(Dict("phase"=>"aeroelastic_adjoint","log_message"=>message,"detail"=>message,"completed"=>j,"total"=>m))
    end
    JFEMAeroAdjoint.coupled_transpose(context.A,context.factor,H,B,D;progress=report,cancelled)
end

"""Return a cached transpose solver for one converged design and load case.

The residual is R_struct(u,x) - H' P(Hu). With K = ∂R_struct/∂u and
D = dP/dq, the weighted adjoint solves (K - H' D H)' λ = rhs.
Trim targets and reference geometry must be independent of sizing. The
existing structural residual columns retain the inertia derivatives.

Obtain D by implicit differentiation of circulation and optional lift trim.
Build it only when a response actually needs a nonzero adjoint.
Recreate the solver whenever the design, case or equilibrium changes.
"""
function aeroelastic_adjoint_solver(context,surface,q;progress=(_)->nothing,cancelled=()->false,
                                    equilibrium_loads=nothing)
    length(q)==6length(surface.refs)||throw(DimensionMismatch("Expected six motions per aerodynamic station"))
    all(isfinite,q)||throw(ArgumentError("Aerodynamic station motion must be finite"))
    state=collect(Float64,vec(q))
    cache=Ref{Any}(nothing)
    function solve(rhs::AbstractVector)
        cancelled()&&throw(InterruptException())
        length(rhs)==size(context.A,1)||throw(DimensionMismatch("The adjoint RHS must use the free structural DOFs"))
        all(iszero,rhs)&&return zeros(length(rhs))
        if cache[]===nothing
            cache[]=aeroelastic_adjoint_linearization(context,surface,state,progress,cancelled;equilibrium_loads)
        end
        cache[](rhs)
    end
end
