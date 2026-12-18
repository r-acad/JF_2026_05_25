# Independent, fixed-design assessment. The relaxed field used in the upper
# bound is not a physical plate mode and is never used as an adjoint vector.

# Keep a complete Laplacian subspace. A mode outside the first k indices in
# either direction has at least k predecessors. Retain all frequencies
# strictly below the cut, even at a repeated root or on a very long plate.
function rf_spectral_modes(L,W,k)
    wave(m,n)=(pi*m/L)^2+(pi*n/W)^2
    # Merge the increasing sequences for each fixed m.
    nextn=ones(Int,k+1)
    head=[wave(m,1) for m in eachindex(nextn)]
    pairs=Tuple{Int,Int}[]
    values=Float64[]
    for _ in 1:k
        value,m=findmin(head)
        push!(pairs,(m,nextn[m]))
        push!(values,value)
        nextn[m]+=1
        head[m]=wave(m,nextn[m])
    end
    cut=minimum(head)*(1-128eps(Float64))
    isfinite(cut) && cut>0 || throw(ArgumentError("Unrepresentable plate frequencies"))
    n=count(<(cut),values)
    n>0 || throw(ArgumentError("Increase the spectral budget to resolve the first frequency"))
    pairs[1:n],values[1:n],cut
end

# The inverse metric must be integrated exactly once on each
# rectangle. A near match at a seam is insufficient for this inequality.
function rf_spectral_tiling(cells)
    rf_validate_tiling(cells)
    xs=sort!(unique([b for c in cells for b in (c.bounds[1],c.bounds[2])]))
    first(xs)==0 && 1-last(xs)<=8eps(Float64) || throw(ArgumentError("Incomplete spectral plate tiling"))
    for i in 2:length(xs)
        ys=sort!([(c.bounds[3],c.bounds[4]) for c in cells if
                  c.bounds[1]<=xs[i-1] && c.bounds[2]>=xs[i]])
        y=0.
        for (lo,hi) in ys
            lo==y || throw(ArgumentError("Spectral plate cells have a gap or overlap"))
            y=hi
        end
        y==1 || throw(ArgumentError("Incomplete spectral plate height"))
    end
    # Normalizing accumulated edge lengths can leave the last endpoint
    # one ulp short. The original geometric form integrates zero outside
    # the cells. Include that sliver explicitly in the inverse metric.
    last(xs)
end

# For compression-positive N and h above its largest principal value,
# M = I-N/h is positive. Only the three entries of M^-1 are needed.
function rf_spectral_weight(N,h)
    a=1-N[1]/h
    b=1-N[2]/h
    c=N[3]/h
    det=a*b-c*c
    a>0 && b>0 && isfinite(det) && det>1e-12*max(a,b)^2 || return nothing
    [b/det,a/det,c/det]
end

# A plate's slope is a gradient. Its inner product with any smooth
# divergence-free field is zero (w vanishes on the boundary). We can thus
# replace the test fields E by E+FZ for ANY matrix Z of such corrections.
# Minimize their weighted Gram matrix over the indicated finite F.
function rf_spectral_gradient_test(L,W,modes,wave,cut,R,parts)
    n=length(modes)
    # A tuple describes (a cos(mπx/L) sin(kπy/W), b sin(mπx/L) cos(kπy/W))
    # with the common normalization 2/√(LW). The first n columns already
    # include the factor sqrt(1-λ/τ) for the finite-rank subtraction.
    fields=Tuple{Int,Int,Float64,Float64}[]
    for curl in (false,true)
        for (i,(m,k)) in enumerate(modes)
            x=m*pi/L/sqrt(wave[i])
            y=k*pi/W/sqrt(wave[i])
            s=sqrt(1-wave[i]/cut)
            push!(fields,curl ? (m,k,-y,x) : (m,k,s*x,s*y))
        end
    end
    mx=maximum(first,modes)
    my=maximum(last,modes)
    append!(fields,[(0,k,sqrt(.5),0.) for k in 1:my])
    append!(fields,[(m,0,0.,sqrt(.5)) for m in 1:mx])
    total=length(fields)
    H=zeros(total,total)
    for (idx,r) in enumerate(R)
        x0,x1,y0,y1=parts===nothing ? (0.,1.,0.,1.) : parts[idx].bounds
        X=[rf_integrals(i,j,x0,x1) for i in 0:mx,j in 0:mx]
        Y=[rf_integrals(i,j,y0,y1) for i in 0:my,j in 0:my]
        for j in 1:total
            p,q,c,d=fields[j]
            for i in 1:j
                m,k,a,b=fields[i]
                x=X[m+1,p+1]
                y=Y[k+1,q+1]
                H[i,j]+=4*(a*c*r[1]*x.cc*y.ss+b*d*r[2]*x.ss*y.cc+
                    r[3]*(a*d*x.cs*y.sc+b*c*x.sc*y.cs))
            end
        end
    end
    all(isfinite,H) || return false
    factor=cholesky!(Symmetric(copy(@view H[n+1:end,n+1:end]));check=false)
    issuccess(factor) || return false
    Z=-(factor \ transpose(@view H[1:n,n+1:end]))
    T=vcat(Matrix{Float64}(I,n,n),Z)
    # Evaluate the chosen fields directly. Even an inexact minimizer is
    # admissible. Guard against cancellation in the small matrix product.
    K=transpose(T)*(Symmetric(H)*T)
    guard=max(1e-10,32total*eps(Float64)*opnorm(Symmetric(H),Inf)*opnorm(T,Inf)*opnorm(T,1))
    isfinite(guard) && guard<1 && all(isfinite,K) && isposdef!(Symmetric((1-guard)*I-K))
end

"""
    rf_spectral_plate_bounds(L,W,D,N; cells=nothing, budget=96,
                             factor=1., fixity=1., minimum_rf=1.)

Bracket utilization on a simply supported equivalent rectangle with constant
engineering bending law and uniform or tiled, piecewise constant membrane
resultants. The lower estimate is a finite Rayleigh quotient. The upper one
bounds all omitted modes in exact arithmetic. The numerical test uses a
positive-definiteness guard, not interval arithmetic. A straddling interval
is inconclusive. The output is an audit, with no change to sizing gradients.
"""
function rf_spectral_plate_bounds(L,W,D,N;cells=nothing,budget=96,factor=1.,fixity=1.,minimum_rf=1.)
    budget isa Integer && !(budget isa Bool) && 1<=budget<=2048 ||
        throw(ArgumentError("Choose a spectral budget between 1 and 2048"))
    all(v->rf_positive(v) && !(v isa Bool),(L,W,factor,fixity,minimum_rf)) ||
        throw(ArgumentError("Positive finite lengths, factors and RF target required"))
    L,W=Float64(L),Float64(W)
    d=Float64.(rf_flat(D))
    length(d)==9 && all(isfinite,d) || throw(ArgumentError("Expected a finite 3 by 3 bending law"))
    Dscale=maximum(abs,d)
    Dscale>0 || throw(ArgumentError("Zero plate stiffness"))
    A=Matrix(rf_matrix(d./Dscale))
    isapprox(A,A';rtol=1e-12) || throw(ArgumentError("Asymmetric bending law"))
    A=(A+A')/2
    de=eigmin(Symmetric(A))
    de>0 || throw(ArgumentError("Indefinite bending law"))
    # Both estimates bound the integrated energy by d0 times ||Δw||².
    d0=max(de,eigmin(Symmetric(rf_plate_hessian_bending(A))))-256eps(Float64)
    d0>0 || throw(ArgumentError("Plate stiffness is too ill-conditioned for a spectral bound"))
    if cells!==nothing
        edge=rf_spectral_tiling(cells)
        if edge<1
            cells=vcat(collect(cells),[(;bounds=(edge,1.,0.,1.),N=zeros(3))])
        end
    end
    loads=cells===nothing ? [N] : [cell.N for cell in cells]
    all(n->length(n)==3 && all(isfinite,n),loads) ||
        throw(ArgumentError("Expected finite membrane triples"))
    scale=maximum(n->maximum(abs,n),loads)
    allzero=iszero(scale)
    allzero && (scale=1.)
    tensors=[Float64.(collect(n)./scale) for n in loads]
    parts=cells===nothing ? nothing :
        [(;bounds=Tuple(Float64.(cell.bounds)),N=tensors[i]) for (i,cell) in enumerate(cells)]
    modes,wave,cut=rf_spectral_modes(L,W,Int(budget))
    conversion=Float64(factor)/fixity*(scale/Dscale)
    rf_positive(conversion) || throw(ArgumentError("Unrepresentable plate load scale"))
    peak=maximum(n->eigmax(Symmetric(rf_membrane_tensor(n))),tensors)
    p=allzero || peak < -256eps(Float64) ? 0. : max(0.,peak)+256eps(Float64)
    upper=p/(d0*first(wave))
    fallback=upper
    lower=0.
    gradient_test="unneeded"
    if p>0
        # The finite Ritz calculation uses the full bending law. It provides
        # an independent lower bound even for coupled anisotropic bending.
        pair=rf_plate_pair(L,W,A,first(tensors),modes;cells=parts)
        lower=max(0.,pair.mu-pair.resolution)
        integrals=rf_plate_integrals(parts,modes)
        # For v=∇w, let e_i=∇φ_i/√λ_i be the orthonormal sine gradients.
        # ||Δw||² ≥ τ||v||² - Σ_{λ_i<τ} (τ-λ_i)|<e_i,v>|².
        # With h=μ*d0*τ, positivity of I-N/h minus this finite-rank
        # correction follows by testing the weighted gradient Gram matrix.
        weights=sqrt.((1 .- wave./cut)./wave)
        function dominates(mu;corrected=false)
            h=mu*d0*cut
            h>p+1e-10 || return false
            R=Vector{Vector{Float64}}(undef,length(tensors))
            for (i,n) in enumerate(tensors)
                r=rf_spectral_weight(n,h)
                r===nothing && return false
                R[i]=r
            end
            corrected && return rf_spectral_gradient_test(L,W,modes,wave,cut,R,parts)
            field=parts===nothing ? nothing :
                [(;bounds=cell.bounds,N=R[i]) for (i,cell) in enumerate(parts)]
            _,G=_rf_plate_matrices(L,W,A,first(R),modes,field,integrals)
            # Strict, scaled Cholesky test. Losing the test to rounding
            # leaves the previous conservative upper estimate in place.
            G .*= -weights .* transpose(weights)
            for i in axes(G,1)
                G[i,i]+=1-1e-10
            end
            all(isfinite,G) && isposdef!(Symmetric(G))
        end
        lo=max(lower,p/(d0*cut))
        for _ in 1:40
            upper-lo<=1e-7*upper && break
            trial=lo+(upper-lo)/2
            if dominates(trial)
                upper=trial
            else
                lo=trial
            end
        end
        # If the simple interval straddles the target, attempt a stronger
        # sufficient test just inside the required strict margin.
        witness=(1-1e-6)/(minimum_rf*conversion)
        if lower<witness && upper*conversion*minimum_rf>=1
            if dominates(witness;corrected=true)
                upper=witness
                gradient_test="resolved"
            else
                gradient_test="inconclusive"
            end
        end
    end
    lower*=conversion
    upper*=conversion
    all(isfinite,(lower,upper)) && 0<=lower<=upper && (p==0 || upper>0) ||
        throw(ArgumentError("Inconsistent spectral plate bounds"))
    status=upper*minimum_rf<1 ? "pass" : lower*minimum_rf>=1 ? "fail" : "inconclusive"
    (;status,minimum_rf,budget,modes=length(modes),cutoff=cut,gradient_test,
      utilization_lower=lower,utilization_upper=upper,peak_upper=fallback*conversion,
      rf_lower=upper>0 ? inv(upper) : nothing,rf_upper=lower>0 ? inv(lower) : nothing)
end

function rf_spectral_plate_audit(row;budget=96,minimum_rf=1.)
    haskey(row,"_plate_matrices") || throw(ArgumentError("Spectral audit requires a physical plate response"))
    a=row["_plate_matrices"](vcat(row["feature_values"],row["capacity_values"]))
    bounds=rf_spectral_plate_bounds(a.L,a.W,a.D,a.N;cells=a.cells,budget,minimum_rf,
        factor=row["assessment_factor"],fixity=row["fixity_coefficient"])
    (;response_id=row["response_id"],bounds...)
end

rf_spectral_levels(budget)=unique(min.(budget,(8,32,96,256,512,1024,1536,2048)))

"""Check all physical plates at a fixed RF target. Only inconclusive plates
advance to the next level, up to the requested budget (at most 2048)."""
function rf_spectral_plate_sweep(rows;budget=256,minimum_rf=1.,progress=_->nothing,cancelled=()->false)
    budget isa Integer && !(budget isa Bool) && 1<=budget<=2048 ||
        throw(ArgumentError("Choose a spectral budget between 1 and 2048"))
    rf_positive(minimum_rf) && !(minimum_rf isa Bool) || throw(ArgumentError("Positive RF target required"))
    modes=("skin_buckling","spar_web_buckling","rib_web_buckling")
    plates=filter(r->get(r,"failure_mode","") in modes,rows)
    allunique(r["response_id"] for r in plates) || throw(ArgumentError("Duplicate spectral plate check"))
    checks=NamedTuple[]
    limits=rf_spectral_levels(budget)
    for (i,row) in enumerate(plates)
        if i==1 || i%25==0 || i==length(plates)
            msg="Checking buckling across all wavelengths on plate $i of $(length(plates))."
            progress(Dict("phase"=>"final_verification","event"=>"plate_spectral_check",
                "detail"=>msg,"log_message"=>msg))
        end
        for limit in limits
            cancelled() && throw(InterruptException())
            result=rf_spectral_plate_audit(row;budget=limit,minimum_rf)
            if result.status!="inconclusive" || limit==budget
                push!(checks,result)
                break
            end
        end
    end
    failed=count(r->r.status=="fail",checks)
    unresolved=count(r->r.status=="inconclusive",checks)
    (;budget,minimum_rf,checked=length(checks),failed,unresolved,
      passed=length(checks)-failed-unresolved,checks)
end
