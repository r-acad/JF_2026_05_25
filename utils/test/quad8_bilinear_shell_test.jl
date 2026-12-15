# Mechanical invariants for the eight-node bilinear surface.
module Quad8BilinearShellFixture
using LinearAlgebra, Test, OpenJFEM
const F = OpenJFEM.FEM

with_midsides(c) = vcat(c, (c+c[[2,3,4,1],:])/2)

function check()
    corners = [0. 0. 0.; 1.2 0.12 0.; 1.35 0.82 0.; 0.15 1. 0.]
    A = 1e8 .* [3.0 0.5 0.2; 0.5 1.5 -0.07; 0.2 -0.07 0.8]
    B = 1e5 .* [-1.4 0.1 0.2; 0.1 1.1 -0.4; 0.2 -0.4 0.3]
    D = 1e3 .* [2.4 0.9 0.35; 0.9 3.9 -0.15; 0.35 -0.15 1.3]
    C = 1e7 .* [2.2 0.4; 0.4 3.4]
    stiffness(x) = F.stiffness_quad8_shell(x; membrane=A, coupling=B, bending=D, shear=C)
    @testset "CQUAD8 tapered and warped surfaces" begin
        for warp in (0.,0.07)
            corners[3,3] = warp
            xyz = with_midsides(corners)
            @test F.quad8_shell_supported(xyz)
            @test !F.quad8_shell_parallelogram(xyz)
            K = stiffness(xyz)
            @test issymmetric(K)
            values = eigvals(Symmetric(K))
            @test minimum(values) >= -1e-12*maximum(values)
            @test count(v -> abs(v) < 1e-11*maximum(values), values) == 14

            # Six rigid motions plus the eight independent director spins.
            V = zeros(48,14)
            for i in 1:8
                a = 6(i-1)
                x,y,z = xyz[i,:]
                r = (a+1):(a+3)
                V[r,1:3] .= Matrix{Float64}(I,3,3)
                V[r,4:6] .= [0. z -y; -z 0. x; y -x 0.]
                V[r.+3,4:6] .= Matrix{Float64}(I,3,3)
                _,dr,ds = F.shape_quad8(F._Q8S_NODES[i]...)
                V[r.+3,i+6] .= normalize(cross(xyz'*dr,xyz'*ds))
            end
            @test norm(K*V) <= 1e-12*norm(K)
            Q = [cosd(38) 0. sind(38); 0. 1. 0.; -sind(38) 0. cosd(38)]
            T = kron(Matrix{Float64}(I,16,16),Q)
            @test stiffness(xyz*Q' .+ [2. -3. 1.]) ≈ T*K*T' rtol=1e-11
        end
        crossed = corners[[1,3,2,4],:]
        @test !F.quad8_shell_supported(with_midsides(crossed))
        @test_throws ArgumentError stiffness(with_midsides(crossed))
    end

    @testset "CQUAD8 membrane and bending virtual work" begin
        # A constant x extension crossed with a constant x curvature
        # extracts exactly the laminate B11 times the area.
        corners[3,3] = 0.
        xyz = with_midsides(corners)
        area = norm(cross(corners[3,:]-corners[1,:],corners[4,:]-corners[2,:]))/2
        Q = [1.0 .3 0.; .3 1.0 0.; 0. 0. .35]
        K = F.stiffness_quad8_shell(xyz; membrane=2e8*Q, coupling=1e5*Q, bending=2e3*Q, shear=1e8)
        u = zeros(48); v = zeros(48)
        u[1:6:end] .= xyz[:,1]
        v[5:6:end] .= xyz[:,1]
        @test dot(u,K*u) ≈ 2e8*area rtol=1e-11
        @test dot(u,K*v) ≈ 1e5*area rtol=1e-11
    end
end
check()
end
