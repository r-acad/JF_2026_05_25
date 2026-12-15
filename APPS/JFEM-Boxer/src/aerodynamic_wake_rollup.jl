using SparseArrays
# For tightly spaced filaments the explicit integrated target can rotate a
# tip vortex through several radians in one step. Precondition with the
# transverse field of locally parallel vortices. v is half the transverse
# motion, M approximates I - dv/dY. Only the Jacobian drops weak interactions.
function aerodynamic_crossflow(Y,strength,halfstep,core;jac=false,triplets=nothing)
    n=length(strength)
    v=zeros(2n)
    Irow,Jcol,vals=triplets===nothing ? (Int[],Int[],Float64[]) : triplets
    empty!(Irow);empty!(Jcol);empty!(vals)
    for i in 1:n
        for j in 1:n
            i==j&&continue
            a=Y[2i-1]-Y[2j-1];b=Y[2i]-Y[2j]
            d=a*a+b*b+core^2
            q=halfstep*strength[j]/d
            v[2i-1]-=q*b;v[2i]+=q*a
            (!jac || d>100core^2 || abs(q)<1e-4)&&continue
            for (r,c,value) in ((1,1,2a*b/d),(1,2,2b*b/d-1),(2,1,1-2a*a/d),(2,2,-2a*b/d))
                push!(Irow,2i-2+r,2i-2+r)
                push!(Jcol,2i-2+c,2j-2+c)
                push!(vals,-q*value,q*value)
            end
        end
    end
    return v, jac ? sparse(Irow,Jcol,vals,2n,2n)+I : nothing
end

# Retain the specified stations and subdivide long rows uniformly across
# every patch. Bound the allocation even for very small input core radii.
function aerodynamic_wake_refinement(grids,core)
    core>0 || return nothing
    spacing=diff(first(grids)[1,:,1])
    maximum(spacing)>10core || return nothing
    sum(spacing)/(10core)<=4length(spacing) || return nothing
    any(g->any(j->norm(view(g,:,1,j+1)-view(g,:,1,j))<core/2,1:size(g,3)-1),grids) || return nothing
    rows=ceil.(Int,spacing./(10core))
    sum(rows)<=4length(spacing) || return nothing
    result=Array{Float64,3}[]
    for g in grids
        vlm_checked_size("Refined free-wake coordinates",3,sum(rows)+1,size(g,3))
        refined=zeros(3,sum(rows)+1,size(g,3))
        refined[:,1,:].=g[:,1,:];r=1
        for (i,count) in enumerate(rows),m in 1:count
            r+=1
            refined[:,r,:].=g[:,i,:]+(m/count).*(g[:,i+1,:]-g[:,i,:])
        end
        push!(result,refined)
    end
    result
end

# The integrated 3D target already contains all bound and wake influences.
# Subtract the old parallel-vortex estimate and restore it implicitly at the
# new midpoint. At a fixed point these terms cancel. Every trial is tested
# with the full coupled 3D field, including the straight far continuation.
function aerodynamic_rollup_trial(grids,current,core,w,speed)
    # A patch junction sheds the difference of the two strip strengths.
    shed=Dict{NTuple{3,Int},Float64}()
    for (g,gamma) in zip(grids,current.strengths)
        for (j,a) in enumerate(-diff(vcat(0.,gamma,0.)))
            key=aerodynamic_wake_origin_key(g[:,1,j],w.mac)
            shed[key]=get(shed,key,0.)+a
        end
    end
    out=deepcopy(grids)
    # sparse() owns the resulting matrix. Reuse the triplet capacity while
    # rebuilding the active interaction pattern at each Newton step.
    triplets=(Int[],Int[],Float64[])
    for (next,g,t) in zip(out,grids,current.targets)
        n=size(g,3)
        strength=[shed[aerodynamic_wake_origin_key(g[:,1,j],w.mac)]/(2pi*speed) for j in 1:n]
        for k in 2:size(g,2)
            step=(g[1,k,1]-g[1,k-1,1])/2
            Y=vec(g[2:3,k-1,:]+g[2:3,k,:])/2
            old=first(aerodynamic_crossflow(Y,strength,step,core;triplets))
            prev=vec(next[2:3,k-1,:])
            rhs=prev+vec(t[2:3,k,:]-t[2:3,k-1,:])/2-old
            guess=copy(prev)
            best=copy(guess);err=Inf
            for itr in 1:12
                v,M=aerodynamic_crossflow(guess,strength,step,core;jac=true,triplets)
                defect=rhs+v-guess
                if maximum(abs,defect)<err
                    err=maximum(abs,defect);best.=guess
                end
                err<1e-7*step && break
                correction=try
                    M\defect
                catch err
                    err isa SingularException || rethrow()
                    return nothing
                end
                all(isfinite,correction) || return nothing
                guess.+=correction.*min(1.,core/maximum(abs,correction))
            end
            isfinite(err) || return nothing
            next[2:3,k,:].=reshape(2best-prev,2,n)
        end
    end
    aerodynamic_shared_wake!(out,w.mac)
    out
end
