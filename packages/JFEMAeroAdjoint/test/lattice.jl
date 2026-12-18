# SPDX-License-Identifier: AGPL-3.0
module LatticeTests

using Test
import ForwardDiff
import JFEMAeroAdjoint as A
import VortexLattice as V

function grids(z, patch)
    # The larger mesh crosses a receiving-row block boundary. A detached
    # fixed patch exercises the finite-core cross-surface interactions.
    nc, ns = patch ? (4, 17) : (2, 3)
    wing = Array{eltype(z)}(undef, 3, nc+1, ns+1)
    for j in 0:ns, i in 0:nc
        ξ, η = i/nc, j/ns
        wing[:,i+1,j+1] .= (0.2η + ξ*(1-0.18η) + z[1]*η^2, η + z[2]*η*ξ,
                            0.07η - 0.03ξ*η + z[3]*η^2*ξ)
    end
    patch || return [wing]
    extra = similar(wing, 3, 2, 3)
    for j in 0:2, i in 0:1
        extra[:,i+1,j+1] .= (0.25 + 0.3i, 0.4 + 0.12j, -0.15 + 0.025i)
    end
    [wing, extra]
end

function fields(system)
    out = copy(system.Γ)
    for surface in system.properties, p in surface
        append!(out, p.velocity)
        append!(out, p.cfb)
        append!(out, p.cfl)
        append!(out, p.cfr)
    end
    out
end

function upstream(z, patch)
    g = grids(z, patch)
    ratios = [repeat([0.5, 0.75], 1, size(grid,2)-1, size(grid,3)-1) for grid in g]
    system = V.System(g; ratios)
    ref = V.Reference(2.0, 1.0, 2.0, zeros(3), 50.0)
    fs = V.Freestream(50.0, z[4], 0.0, zeros(3))
    V.steady_analysis!(system, ref, fs; symmetric=true, derivatives=false,
                       xhat=V.freestream_velocity(fs)/50.0)
    fields(system)
end

@testset "Invalid lattice inputs" begin
    run(g,speed) = A.lattice_state(g, 2.0, 1.0, 2.0, speed, 0.0, Dict{Symbol,Any}())
    @test_throws ArgumentError run([zeros(3,2,1)], 50.0)
    @test_throws ArgumentError run([zeros(3,2,2)], 0.0)
    @test_throws ErrorException run([zeros(3,2,2)], 50.0)
end

@testset "Implicit circulation with patch = $patch" for patch in (false, true)
    x = [0.02, -0.01, 0.015, patch ? 0.0 : 0.08]
    cache = Dict{Symbol,Any}()
    f(z) = fields(A.lattice_state(grids(z,patch), 2.0, 1.0, 2.0, 50.0, z[4], cache))
    @test f(x) ≈ upstream(x,patch) rtol=2e-13
    config = ForwardDiff.JacobianConfig(f, x, ForwardDiff.Chunk{2}())
    J = ForwardDiff.jacobian(f, x, config)
    @test cache[:factorizations] == 1
    for k in eachindex(x)
        δ = zeros(length(x))
        δ[k] = 2e-6
        fd = (upstream(x+δ, patch) - upstream(x-δ, patch)) / (2δ[k])
        @test all(isapprox.(J[:,k], fd; rtol=1e-6, atol=5e-8))
    end
    x[1] += 0.01
    @test f(x) ≈ upstream(x,patch) rtol=2e-13
    @test cache[:factorizations] == 2
    calls = Ref(0)
    cache[:cancelled] = () -> (calls[] += 1) >= 3
    @test_throws InterruptException ForwardDiff.jacobian(f, x, config)
end

end
