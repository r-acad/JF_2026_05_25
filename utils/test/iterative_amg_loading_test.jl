module IterativeAMGLoadingTests

using Test, LinearAlgebra, SparseArrays, OpenJFEM

@testset "Iterative solver loads multigrid at first use" begin
    # Exercise the branch used for over two million free DOFs without
    # requiring that much memory on the installation test machine.
    n = 64
    A = spdiagm(-1 => fill(-1.0, n-1), 0 => fill(3.0, n), 1 => fill(-1.0, n-1))
    for (K, scale) in ((Symmetric(A), 1.0), (Symmetric(triu(A)), 0.3))
        expected = scale .* collect(1:n)
        rhs = K * expected
        diagnostics = Dict("linear_solver" => Dict{String,Any}())
        result = OpenJFEM.Solver._iterative_amg_solve(K, rhs, diagnostics)
        @test diagnostics["linear_solver"]["backend"] == "iterative_cg_amg"
        @test norm(K * result - rhs) / norm(rhs) <= 1e-8
        @test result ≈ expected rtol=1e-7
    end
end

end # module IterativeAMGLoadingTests
