module Hexa8AffineModesFixture
using LinearAlgebra, Test, OpenJFEM
const H = OpenJFEM.FEM
const signs = [-1. -1 -1; 1 -1 -1; 1 1 -1; -1 1 -1;
               -1 -1 1; 1 -1 1; 1 1 1; -1 1 1]

# A displacement v*r*s*t has zero projected natural shear. Each of its three
# orthogonal mixed monomials can relax through a shared transverse strain.
# Evaluate this work in Cartesian tensors independently of the Voigt kernel.
function trilinear_work(J, E, nu, v)
    mu = E / (2*(1+nu))
    lambda = 2mu*nu / (1-2nu)
    work(A,B) = 2mu*dot(A,B) + lambda*tr(A)*tr(B)
    G = inv(J)
    P = [G[:,i]*G[:,i]' for i in 1:3]
    total = 0.0
    for i in 1:3
        A = P[i]
        B = sum(dot(J[j,:],J[j,:]) * P[j] for j in 1:3 if i != j)
        total += dot(J[i,:],v)^2 * (work(A,A) - work(A,B)^2/work(B,B))
    end
    return (8/9)*abs(det(J))*total
end

@testset "Affine solid mixed normal modes" begin
    E = 7.0e10
    v = [0.6, -0.8, 0.7]
    u = vec(v * prod(signs,dims=2)')
    gp = [Tuple(s/sqrt(3)) for s in eachrow(signs)]
    # Proper cyclic and signed permutations of the reference axes.
    perms = ([2,3,1], [3,1,2], [2,1,3])
    for J in ([.5 0 0; .25 .5 0; 0 0 .025],
              [.6 .11 -.08; -.02 .42 .09; .04 -.12 .31]), nu in (0., .3, .48)
        X = signs*J
        f = H.hexa8_section_fields(X,E,nu,u;points=gp)
        K = f.stiffness
        @test dot(u,K*u) ≈ trilinear_work(J,E,nu,v) rtol=2e-11
        @test sum(s.weight*s.B'*s.stress for s in f.states) ≈ K*u rtol=3e-11
        @test norm(sum(s.weight*s.internal_B'*s.stress for s in f.states)) < 3e-11*norm(K*u)
        for p in perms
            S = signs[:,p]
            p == [2,1,3] && (S[:,3] .*= -1)
            ids = [only(i for i in 1:8 if signs[i,:] == s) for s in eachrow(S)]
            dofs = [3i-3+d for i in ids for d in 1:3]
            Kp = H._stiffness_hexa8_reduced_shear_bubble(X[ids,:],E,nu)
            @test Kp ≈ K[dofs,dofs] rtol=2e-11
        end
    end
end
end # module
