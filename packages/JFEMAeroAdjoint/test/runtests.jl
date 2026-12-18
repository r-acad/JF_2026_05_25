# SPDX-License-Identifier: AGPL-3.0
using Test, LinearAlgebra
import JFEMAeroAdjoint as A
include("lattice.jl")

@testset "Implicit trim across seed blocks" begin
    q=collect(0.01:0.01:0.19)
    active=[19,4,5,6,9,3,2,1,7,8,11,15,12,10,14,13,16]
    alpha=0.07
    calls=Ref(0)
    function evaluate(x,a,cache)
        calls[]+=1
        (;output=sin.(x).+a^2,lift=sum(abs2,x)+3a)
    end
    target=sum(abs2,q)+3alpha
    events=Tuple{Int,Int}[]
    result=A.linearize(evaluate,q,active,alpha;target,progress=(j,n)->push!(events,(j,n)))
    @test calls[]==3
    @test events==[(0,18),(8,18),(16,18),(18,18)]
    @test result.output≈sin.(q).+alpha^2
    @test result.lift_slope==3
    da=-2q[active]./3
    @test result.alpha_gradient≈da
    fixed=Diagonal(cos.(q))[:,active]
    @test result.D≈fixed.+2alpha.*transpose(da)
    @test A.linearize(evaluate,q,active,alpha).D≈fixed
    @test size(A.linearize(evaluate,q,Int[],alpha).D)==(length(q),0)
    @test_throws ArgumentError A.linearize(evaluate,q,[1,1],alpha)
    @test_throws ArgumentError A.linearize(evaluate,q,[0],alpha)
    @test_throws ArgumentError A.linearize(evaluate,q,[1],alpha;target=target+1)
    @test_throws ArgumentError A.linearize(evaluate,[NaN],[1],alpha)
    flat(x,a,c)=(;output=x,lift=zero(a))
    @test_throws "lift slope" A.linearize(flat,q,[1],alpha;target=0.)
    @test_throws InterruptException A.linearize(evaluate,q,active,alpha;cancelled=()->true)
    bad(x,a,c)=(;output=[sqrt(first(x))],lift=a)
    @test_throws "partial derivative" A.linearize(bad,[0.],[1],alpha)
end

@testset "Constrained and stationary force recipients" begin
    K=[3. 1 4; 2 6 1; 0 1 7]
    H=[1. 0 0; 0 1 2]
    B=[0. 1 1]
    D=reshape([.5,-.4],2,1)
    solve=A.coupled_transpose(K,lu(K),H,B,D)
    for rhs in eachcol(Matrix(1.0I,3,3))
        @test solve(rhs)≈(K-H'*D*B)'\rhs
    end
    @test_throws DimensionMismatch solve(ones(4))
    @test_throws DimensionMismatch A.coupled_transpose(K,lu(K),H,H,D)
    @test_throws ArgumentError A.coupled_transpose(K,lu(K),H,B,D.*NaN)
    @test_throws InterruptException A.coupled_transpose(K,lu(K),H,B,D;cancelled=()->true)
end
