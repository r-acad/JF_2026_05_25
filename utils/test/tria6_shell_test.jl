module Tria6ShellFixture
using Test, LinearAlgebra, OpenJFEM
const FEMK = OpenJFEM.FEM

function triangle(x, y)
    v = [0.0 0.0 0.0; 0.4 0.0 0.0; x y 0.0]
    vcat(v, (v + v[[2, 3, 1], :]) / 2)
end

const A = [310.0 90.0 12.0; 90.0 230.0 15.0; 12.0 15.0 110.0]
const D = [2.4 0.8 -0.02; 0.8 1.1 0.10; -0.02 0.10 0.7]
const B = [0.2 0.04 -0.03; 0.04 -0.3 0.0; -0.03 0.0 0.01]
const S = [72.0 -6.0; -6.0 90.0]
stiffness(x) = FEMK.stiffness_tria6_shell(x; membrane=A, bending=D, coupling=B, shear=S)

@testset "CTRIA6 geometry and constant strain fields" begin
    for xyz in (triangle(0.0, 0.2), triangle(0.30, 0.05), triangle(-0.2, 0.34))
        @test FEMK.tria6_shell_straight(xyz)
        R, centre = FEMK.tria6_shell_axes(xyz)
        @test R ≈ I
        @test centre ≈ vec(sum(xyz[1:3, :]; dims=1)) / 3
        K = stiffness(xyz)
        @test K == K'
        @test minimum(eigvals(Symmetric(K))) >= -1e-12 * norm(K)
        @test rank(K; rtol=1e-10) == 24
        @test iszero(K[:, 6:6:end])

        # A constant membrane strain and curvature with zero transverse shear.
        e = [0.03, -0.01, 0.015]
        k = [-0.4, 0.1, 0.07]
        u = zeros(36)
        for i in 1:6
            x, y = xyz[i, 1], xyz[i, 2]
            u[6i-5:6i] .= (e[1]*x + e[3]*y, e[2]*y,
                -(k[1]*x^2 + k[2]*y^2 + k[3]*x*y)/2,
                -k[2]*y - k[3]*x/2, k[1]*x + k[3]*y/2, 0.0)
        end
        p = FEMK._t6s_kinematics(xyz, 0.24, 0.35)
        @test sum(p.N) ≈ 1
        @test p.Bm * u ≈ e
        @test p.Bb * u ≈ k
        area = 0.2 * xyz[3, 2]
        @test p.detJ ≈ 2area
        @test dot(u, K*u) ≈ area * (dot(e, A*e) + 2dot(e, B*k) + dot(k, D*k))

        # Linear transverse displacement without rotations gives uniform shear.
        fill!(u, 0.0)
        slope = [0.08, -0.03]
        u[3:6:end] .= xyz[:, 1:2] * slope
        F = inv(S) + 0.03area * Diagonal(1 ./ diag(D)[1:2])
        @test dot(u, K*u) ≈ area * dot(slope, F \ slope)
        rigid = FEMK.stiffness_tria6_shell(xyz; bending=D)
        @test dot(u, rigid*u) ≈ dot(slope, Diagonal(diag(D)[1:2])*slope)/0.03
    end
end

@testset "CTRIA6 rotations and connectivity" begin
    x = triangle(0.11, 0.32)
    K = stiffness(x)
    Q = [0.6 -0.8 0.0; 0.48 0.36 -0.8; 0.64 0.48 0.6]
    y = x * Q' .+ [1.0 -2.0 3.5]
    T = kron(Matrix{Float64}(I, 12, 12), Q)
    @test stiffness(y) ≈ T*K*T'
    for i in 1:3
        u = zeros(36)
        u[i:6:end] .= 1
        @test norm(K*u) < 1e-12 * norm(K)
        axis = zeros(3)
        axis[i] = 1.0
        for k in 1:6
            u[6k-5:6k-3] .= cross(axis, x[k, :])
            u[6k-2:6k] .= axis
        end
        @test norm(K*u) < 1e-12 * norm(K)
    end
    shifted = copy(x)
    shifted[5, 1] += 0.01
    @test !FEMK.tria6_shell_straight(shifted)
    @test !FEMK.tria6_shell_straight(triangle(0.1, 0.0))
    @test_throws ArgumentError stiffness(shifted)
    @test_throws ArgumentError FEMK.stiffness_tria6_shell(x; bending=D, shear=-1.0)
end
end
