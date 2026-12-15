using Test, OpenJFEM, ForwardDiff, LinearAlgebra

@testset "Compact modal extraction requires a certificate" begin
    guard = OpenJFEM.Solver._sol103_compact_rejection
    values = [1., 4., 9., 16.]
    residuals = fill(1e-14,4)
    check(x, count_at) = guard(x,residuals,4,2,1e-9,count_at)
    @test check(values, x->count(<=(x),values)) === nothing
    @test check(values, x->nothing) !== nothing
    @test check(values, x->3) !== nothing
    @test check(values[1:3], x->2) !== nothing
    @test check([0.,4.,9.,16.], x->2) !== nothing
    @test check([1.,4.,4.,9.], x->2) !== nothing
    @test check([1.,1.000001,4.,9.], x->2) !== nothing
    @test guard(values,fill(1e-7,4),4,2,1e-9,x->2) !== nothing
end

@testset "Formal membrane correction in the full shell layout" begin
    S = OpenJFEM.Solver
    C = [12.0 3.0 -0.3; 3.0 7.0 0.4; -0.3 0.4 4.0]
    for (coords,energy,local_terms) in (
        ([0.0 0.0; 1.4 0.1; 0.2 0.8], S._formal_vk_tria3_extra_energy, S._formal_vk_tria3_extra_local),
        ([0.0 0.0; 1.4 0.1; 1.1 0.9; 0.2 0.8], S._formal_vk_quad4_extra_energy, S._formal_vk_quad4_extra_local))
        u = 0.03 .* sin.(1:6size(coords,1))
        f, K, E = local_terms(coords,u,C)
        full(x) = energy(coords,x,C)
        @test E ≈ full(u) rtol=1e-13
        @test f ≈ ForwardDiff.gradient(full,u) rtol=1e-13
        @test K ≈ ForwardDiff.hessian(full,u) rtol=1e-13
        @test issymmetric(K)
        for k in 4:6
            @test all(iszero,f[k:6:end])
            @test all(iszero,K[k:6:end,:])
        end
    end
end
