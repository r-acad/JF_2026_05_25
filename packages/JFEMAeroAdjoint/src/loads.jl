# SPDX-License-Identifier: AGPL-3.0
# The physical panel recovery is shared with the Boxer forward calculation.

cross3(a,b)=(a[2]*b[3]-a[3]*b[2], a[3]*b[1]-a[1]*b[3], a[1]*b[2]-a[2]*b[1])
norm3(x)=sqrt(x[1]^2+x[2]^2+x[3]^2)

"""Prandtl–Glauert transformation for the steady right half-wing in wind axes."""
function vlm_pg_map(alpha, mach)
    beta=sqrt(1-mach^2)
    s,c=sincos(alpha)
    to_wind(v)=(c*v[1]+s*v[3],v[2],-s*v[1]+c*v[3])
    to_body(v)=(c*v[1]-s*v[3],v[2],s*v[1]+c*v[3])
    point(v)=to_body((v[1],v[2]/beta,v[3]/beta))
    normal(v)=begin
        n=to_body((v[1],beta*v[2],beta*v[3]));n./norm3(n)
    end
    velocity(v,speed)=to_body((speed+(v[1]-speed)/beta^2,v[2]/beta,v[3]/beta))
    forward(v)=begin
        q=to_wind(v);(q[1],beta*q[2],beta*q[3])
    end
    (;beta,to_wind,to_body,point,normal,velocity,forward)
end

"""Recover a panel resultant and intrinsic couple from its three vortex segments."""
function panel_wrench(panel,properties,i,j,pg,origin,speed,area,scale)
    prop=properties[i,j]
    compressible=pg.beta!=1.0
    unmap(v)=compressible ? pg.point(v) : Tuple(v)
    local_center=unmap(VortexLattice.top_center(panel))
    center=local_center .+ origin
    if compressible
        # Use physical, uncompressed segment arms. Only the bound segment
        # sees induced velocity under the upstream near-field convention.
        gamma=prop.gamma*speed/pg.beta^2
        gamma_bound=(i==1 ? prop.gamma : prop.gamma-properties[i-1,j].gamma)*speed/pg.beta^2
        velocity=pg.velocity(prop.velocity.*speed,speed)
        fs=pg.to_body((speed,0.0,0.0))
        coeffs=(
            gamma_bound.*cross3(velocity,unmap(VortexLattice.top_vector(panel)))./(0.5speed^2*area),
            gamma.*cross3(fs,unmap(VortexLattice.left_vector(panel)))./(0.5speed^2*area),
            gamma.*cross3(fs,unmap(VortexLattice.right_vector(panel)))./(0.5speed^2*area))
    else
        coeffs=(Tuple(prop.cfb),Tuple(prop.cfl),Tuple(prop.cfr))
    end
    force=moment=zero.(center)
    for (point,coefficient) in ((VortexLattice.top_center(panel),coeffs[1]),
                               (VortexLattice.left_center(panel),coeffs[2]),
                               (VortexLattice.right_center(panel),coeffs[3]))
        f=coefficient .* scale
        force=force .+ f
        moment=moment .+ cross3(unmap(point) .- local_center,f)
    end
    (;center,local_center,force,moment,coeffs)
end

# Material ownership and weights are independent of motion. At reference r,
# a small rotation contributes theta × (x-r) to the vertex displacement.
function displaced_grid(grid,stations,bindings,q::AbstractVector{T}) where T
    moved=similar(grid,T)
    for (k,weights) in enumerate(bindings)
        point=ntuple(i->grid[3k-3+i],3)
        displacement=ntuple(_->zero(T),3)
        for (station,weight) in weights
            u=ntuple(i->q[6station-6+i],3)
            theta=ntuple(i->q[6station-3+i],3)
            displacement=displacement .+ weight.*(u .+ cross3(theta,point .- stations[station]))
        end
        moved[3k-2:3k].=point .+ displacement
    end
    moved
end

function solver_grid(grid,origin,pg,::Type{T}) where T
    result=similar(grid,T)
    for j in axes(grid,3), i in axes(grid,2)
        p=ntuple(k->grid[k,i,j]-origin[k],3)
        result[:,i,j].=pg.beta==1.0 ? p : pg.forward(p)
    end
    result
end

function normal_pressure(grid,i,j,force)
    corner(u,v)=ntuple(k->grid[k,u,v],3)
    a,b,c,d=corner(i,j),corner(i+1,j),corner(i+1,j+1),corner(i,j+1)
    n1=cross3(b .- a,c .- a)
    n2=cross3(c .- a,d .- a)
    n=n1 .+ n2
    area=(norm3(n1)+norm3(n2))/2
    sum(force .* n)/(area*norm3(n))
end

"""Evaluate one differentiable lattice at fixed incidence, in radians.

The first grid is the wing. Additional fixed grids participate in the same
circulation solve. Lift for the trim equation is evaluated before the case
multiplier, even in a zero-load case. All reported station wrenches include
the case multiplier and any fixed prescribed couples.
"""
function response(problem,q::AbstractVector{T},alpha::T,cache;panels=false) where T
    (;grids,stations,vertices,receivers,origin,area,mac,span,speed,mach,density,multiplier,dead)=problem
    pg=vlm_pg_map(alpha,mach)
    wing=displaced_grid(first(grids),stations,vertices,q)
    solve_grids=[solver_grid(k==1 ? wing : grid,origin,pg,T) for (k,grid) in enumerate(grids)]
    fs_alpha=pg.beta==1.0 ? alpha : zero(T)
    system=lattice_state(solve_grids,area,mac,span,speed,fs_alpha,cache)
    dynamic=0.5*density*speed^2
    station_loads=T.(dead)
    pressure=panels ? Vector{T}(undef,length(receivers)) : T[]
    total=ntuple(_->zero(T),3)
    k=0
    for (index,surface) in enumerate(system.surfaces)
        properties=system.properties[index]
        for j in axes(surface,2), i in axes(surface,1)
            k+=1
            w=panel_wrench(surface[i,j],properties,i,j,pg,origin,speed,area,dynamic*area)
            total=total .+ w.force
            force=w.force .* multiplier
            moment=w.moment .* multiplier
            # A deformed line of action contributes to the moment derivative
            # even if no local pressure changes.
            for (s,weight) in receivers[k]
                couple=moment .+ cross3(w.center .- stations[s],force)
                for d in 1:3
                    station_loads[6s-6+d]+=weight*force[d]
                    station_loads[6s-3+d]+=weight*couple[d]
                end
            end
            if panels
                pressure[k]=normal_pressure(index==1 ? wing : grids[index],i,j,force)
            end
        end
    end
    k==length(receivers)||error("VLM panel count changed during aerodynamic differentiation")
    wind=pg.to_wind(total)
    # Optional observables are in upstream panel order. Coefficients use
    # the full symmetric planform, and are independent of the load factor.
    output=panels ? vcat(station_loads,pressure,system.Γ ./ pg.beta^2,
                          2 .* collect(wind) ./ (dynamic*area)) : station_loads
    (;output,lift=wind[3])
end
