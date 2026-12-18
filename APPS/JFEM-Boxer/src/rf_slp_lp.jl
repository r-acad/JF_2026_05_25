# Solve the elastic, box-constrained LP used by sequential linear programming.
# No solver package or external worker is required. The dual box gives a lower
# bound on this local LP for ANY multipliers, including at a degenerate vertex.
using LinearAlgebra

function rf_lp_certificate(c,A,g,lo,hi,rho,d,lambda)
    reduced=c+transpose(A)*lambda
    primal=dot(c,d)+rho*sum(max.(g+A*d,0.))
    dual=dot(g,lambda)+sum(min.(lo.*reduced,hi.*reduced))
    (;primal,dual,gap=primal-dual)
end

function rf_lp_fraction(x,dx)
    a=1.
    @inbounds for i in eachindex(x)
        dx[i]<0 && (a=min(a,-x[i]/dx[i]))
    end
    a
end

"""Minimize c'd + rho * sum(max.(g + A*d, 0)) subject to lo <= d <= hi.

Each RF inequality has its own nonnegative elastic variable. A primal-dual
predictor/corrector uses one factorization for both directions. The stopping
test evaluates the original primal and dual objectives independently.
"""
function rf_elastic_lp(c,A,g,lo,hi,rho;tol=1e-10,maxiter=80,cancelled=()->false)
    n=length(c);m=length(g)
    size(A)==(m,n) && length(lo)==length(hi)==n && all(lo.<=hi) ||
        throw(ArgumentError("Inconsistent linearized RF dimensions or step bounds"))
    all(x->all(isfinite,x),(c,A,g,lo,hi)) && isfinite(rho) && rho>0 && tol>0 ||
        throw(ArgumentError("The elastic LP needs finite inputs and a positive penalty"))
    cancelled() && throw(InterruptException())
    free=findall(hi.>lo)
    if isempty(free) || m==0
        d=ifelse.(c.>=0,lo,hi)
        lambda=rho.*Float64.(g+A*d.>0)
        return (;step=d,lambda,iterations=0,rf_lp_certificate(c,A,g,lo,hi,rho,d,lambda)...)
    elseif length(free)<n
        d=Float64.(lo);d[free].=0
        sub=rf_elastic_lp(c[free],A[:,free],g+A*d,lo[free],hi[free],rho;tol,maxiter,cancelled)
        d[free].=sub.step
        return (;step=d,sub.lambda,sub.iterations,rf_lp_certificate(c,A,g,lo,hi,rho,d,sub.lambda)...)
    end
    # l,u are the distances to the two bounds. h-s = g + A*d.
    # The dual variables of s,h are lambda and rho-lambda respectively.
    d=(lo.+hi)./2
    l=(hi.-lo)./2;u=copy(l)
    w=g+A*d
    h=max.(w,0.).+1.;s=max.(-w,0.).+1.
    lambda=fill(rho/2,m);eta=copy(lambda)
    r=c+transpose(A)*lambda
    p=max.(r,0.).+1.;q=max.(-r,0.).+1.
    K=zeros(n+m,n+m)
    K[1:n,n+1:end].=transpose(A)
    K[n+1:end,1:n].=A
    gap=Inf
    for iter in 1:maxiter
        cancelled() && throw(InterruptException())
        step=clamp.(d,lo,hi)
        prices=clamp.(lambda,0.,rho)
        check=rf_lp_certificate(c,A,g,lo,hi,rho,step,prices)
        gap=check.gap
        scale=1+abs(check.primal)+abs(check.dual)
        if abs(gap)<=tol*scale
            return (;step,lambda=prices,iterations=iter-1,check...)
        end
        mu=(dot(l,p)+dot(u,q)+dot(s,lambda)+dot(h,eta))/(2*(n+m))
        dual=c+transpose(A)*lambda-p+q
        # The augmented equations avoid forming the normal equations A'WA.
        # Regularization applies to the Newton system only. It never changes
        # the primal/dual certificate or the physical acceptance test.
        @inbounds for j in 1:n
            K[j,j]=p[j]/l[j]+q[j]/u[j]+1e-13
        end
        @inbounds for i in 1:m
            K[n+i,n+i]=-(s[i]/lambda[i]+h[i]/eta[i]+1e-13)
        end
        factor=bunchkaufman(Symmetric(K))
        function direction(rl,ru,rs,rh)
            rhs=vcat(rl./l.-ru./u.-dual,rh./eta.-rs./lambda)
            sol=factor\rhs
            dd=sol[1:n];dl=sol[n+1:end]
            dp=(rl.-p.*dd)./l
            dq=(ru.+q.*dd)./u
            ds=(rs.-s.*dl)./lambda
            dh=(rh.+h.*dl)./eta
            alpha=min(rf_lp_fraction(l,dd),rf_lp_fraction(u,-dd),rf_lp_fraction(h,dh),
                      rf_lp_fraction(s,ds),rf_lp_fraction(p,dp),rf_lp_fraction(q,dq),
                      rf_lp_fraction(lambda,dl),rf_lp_fraction(eta,-dl))
            (;dd,dl,dp,dq,ds,dh,alpha)
        end
        rl=-l.*p;ru=-u.*q;rs=-s.*lambda;rh=-h.*eta
        a=direction(rl,ru,rs,rh)
        prod_step(x,y,dx,dy)=dot(x.+a.alpha.*dx,y.+a.alpha.*dy)
        mu_aff=(prod_step(l,p,a.dd,a.dp)+prod_step(u,q,-a.dd,a.dq)+
                prod_step(s,lambda,a.ds,a.dl)+prod_step(h,eta,a.dh,-a.dl))/(2*(n+m))
        target=mu*clamp(mu_aff/mu,0.,1.)^3
        b=direction(rl.+target.-a.dd.*a.dp,ru.+target.+a.dd.*a.dq,
                    rs.+target.-a.ds.*a.dl,rh.+target.+a.dh.*a.dl)
        t=0.995*b.alpha
        d.+=t.*b.dd;l.+=t.*b.dd;u.-=t.*b.dd
        s.+=t.*b.ds;h.+=t.*b.dh
        lambda.+=t.*b.dl;eta.-=t.*b.dl
        p.+=t.*b.dp;q.+=t.*b.dq
    end
    error("The elastic RF linear program failed its primal-dual gap test after $maxiter iterations (gap $gap)")
end
