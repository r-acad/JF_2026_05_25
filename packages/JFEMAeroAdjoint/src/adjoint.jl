# SPDX-License-Identifier: AGPL-3.0
"""Prepare a reusable transpose solve for a single converged equilibrium.

K is the structural tangent with an existing factorization. H' applies
station forces to the structure, B maps displacement to moving coordinates
and D differentiates the station wrenches with respect to those coordinates.
The maps may have different row counts, e.g. for a stationary nacelle.
The returned function solves (K - H' D B)' λ = rhs without assuming symmetry.
"""
function coupled_transpose(K,factor,H,B,D;progress=(j,m)->nothing,cancelled=()->false)
    n=size(K,1)
    r,m=size(D)
    size(K)==(n,n) && size(H)==(r,n) && size(B)==(m,n) ||
        throw(DimensionMismatch("Incompatible structural tangent, station maps or load derivative"))
    all(isfinite,D)||throw(ArgumentError("Non-finite aerodynamic load derivative"))
    # C = H K^(-T) B'. Keep only one structural RHS in memory at a time.
    # Only the small interface matrices are dense.
    Bt=copy(transpose(B))
    C=zeros(r,m)
    progress(0,m)
    for j in 1:m
        cancelled()&&throw(InterruptException())
        C[:,j]=H*(adjoint(factor)\Vector(Bt[:,j]))
        (j==m || j%20==0)&&progress(j,m)
    end
    cancelled()&&throw(InterruptException())
    schur=lu(I-transpose(D)*C;check=false)
    issuccess(schur)||error("The coupled aeroelastic tangent is singular. Check the equilibrium and possible divergence.")
    function solve(rhs::AbstractVector)
        cancelled()&&throw(InterruptException())
        length(rhs)==n||throw(DimensionMismatch("Expected one adjoint component per free structural DOF"))
        # Eliminate the large structural block to solve for y = D' H λ.
        z=adjoint(factor)\rhs
        y=schur\(transpose(D)*(H*z))
        lambda=isempty(y) ? z : adjoint(factor)\(rhs+Bt*y)
        cancelled()&&throw(InterruptException())
        residual=transpose(K)*lambda-Bt*(transpose(D)*(H*lambda))-rhs
        relative=norm(residual)/max(norm(rhs),eps())
        relative<1e-8||error("The coupled RF adjoint failed its transpose residual check ($relative)")
        lambda
    end
end
