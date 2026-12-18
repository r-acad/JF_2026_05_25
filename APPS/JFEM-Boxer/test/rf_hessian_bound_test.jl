module RFHessianBoundTests
using Test, LinearAlgebra, Random
include(joinpath(@__DIR__,"..","src","rf_kernels.jl"))
include(joinpath(@__DIR__,"..","src","rf_conservative_buckling.jl"))
BLAS.set_num_threads(1)

function plate(N,D;L=1.2,W=.43,assessment=1.,fixity=1.)
    n=length(N)
    @assert n in (3,6)
    unpack=x->(;N=x[1:3],D=x[n+1:n+9],L=x[n+10],W=x[n+11],
        cells=n==3 ? nothing : [(;bounds=(0.,.37,0.,1.),N=x[1:3]),
                                 (;bounds=(.37,1.,0.,1.),N=x[4:6])])
    Dict{String,Any}("feature_values"=>copy(N),"capacity_values"=>vcat(rf_flat(D),L,W),
        "raw_RF"=>2.,"utilization"=>.5,"assessment_factor"=>assessment,"fixity_coefficient"=>fixity,
        "response_id"=>"panel","basis_id"=>"finite_basis","approximation"=>true,"_plate_matrices"=>unpack)
end
coordinates(row)=vcat(row["feature_values"],row["capacity_values"])
gradient(b)=vcat(b["feature_gradient"],b["capacity_gradient"])
strong(row;derivatives=true)=rf_conservative_plate_response(row;strengthened=true,derivatives)
function value(row,x)
    n=length(row["feature_values"])
    r=merge(row,Dict("feature_values"=>x[1:n],"capacity_values"=>x[n+1:end]))
    strong(r;derivatives=false)["utilization"]
end
iso(d,nu)=d.*[1. nu 0.;nu 1. 0.;0. 0. (1-nu)/2]

@testset "Isotropic stiffness, simultaneous rescaling and unchanged default" begin
    nu=.33
    d=70e9*.0015^3/(12*(1-nu^2))
    N=[1e4,1e4,0.]
    row=plate(N,iso(d,nu))
    legacy=rf_conservative_plate_response(row;derivatives=false)
    @test legacy==rf_conservative_plate_response(row;strengthened=false,derivatives=false)
    @test !haskey(legacy,"bending_certificate")
    @test rf_plate_hessian_bending(iso(d,nu))≈d*I
    b=strong(row)
    @test b["bending_certificate"]=="hessian"
    @test b["bending_lower_bound"]≈d
    @test b["engineering_bending_lower_bound"]≈d*(1-nu)/2
    @test b["raw_RF"]/legacy["raw_RF"]≈2/(1-nu)
    @test b["derivative_status"]=="piecewise_smooth"
    # Uniform equal biaxial compression makes both inequalities tight.
    @test b["utilization"]≈rf_solve_plate(1.2,.43,iso(d,nu),N).mu
    @test b["reported_raw_RF"]==row["raw_RF"]==2.
    @test b["reported_utilization"]==row["utilization"]==.5
    @test row["basis_id"]=="finite_basis" && row["approximation"]
    @test !haskey(strong(row;derivatives=false),"feature_gradient")
    for scale in (1e-100,1.,1e100)
        r=plate(scale.*N,iso(d*scale,nu))
        c=strong(r)
        @test c["utilization"]≈b["utilization"] rtol=1e-12
        @test c["_evaluate"](coordinates(r))≈b["utilization"] rtol=1e-12
        @test all(isfinite,gradient(c))
        # Moving along the isotropic ray preserves the repeated Hessian root.
        v=vcat(zeros(3),rf_flat(iso(d*scale,nu)),0.,0.)
        @test c["_directional"](v)≈-b["utilization"] rtol=1e-12
        @test dot(gradient(c),v)≈-b["utilization"] rtol=1e-12
    end
    @test strong(plate([-1.,-2.,.1],iso(d,nu)))["no_demand"]
    @test_throws ArgumentError strong(plate(N,diagm([-1.,4.,.1])))
end

@testset "Anisotropic bending and variable membrane cells against nested Ritz spaces" begin
    rng=MersenneTwister(20261218)
    seen=Set{String}()
    for k in 1:48
        A=randn(rng,3,3)
        D=A'*A+.1I
        L,W=.4+rand(rng),.25+rand(rng)
        N=[.2+rand(rng),randn(rng),randn(rng)]
        iseven(k) && append!(N,2 .*randn(rng,3))
        r=plate(N,D;L,W,assessment=1.15,fixity=.8)
        b=strong(r;derivatives=false)
        push!(seen,b["bending_certificate"])
        @test b["utilization"]<=rf_conservative_plate_response(r;derivatives=false)["utilization"]
        @test b["bending_lower_bound"]≈max(eigmin(Symmetric(D)),eigmin(Symmetric(rf_plate_hessian_bending(D))))
        p=r["_plate_matrices"](coordinates(r))
        previous=0.
        for n in (3,6)
            modes=[(i,j) for i in 1:n for j in 1:n]
            B,G=rf_plate_matrices(L,W,D,p.N,modes;cells=p.cells)
            # Check coercivity independently of the applied membrane loads.
            wave=[((i*pi/L)^2+(j*pi/W)^2)^2 for (i,j) in modes]
            ratio=minimum(eigvals(Symmetric(B),Symmetric(diagm(wave))))
            @test ratio>=b["bending_lower_bound"]-1e-10
            mu=max(0.,maximum(eigvals(Symmetric(G),Symmetric(B))))
            @test previous<=mu+1e-11
            @test 1.15/.8*mu<=b["utilization"]+1e-11
            previous=mu
        end
    end
    @test seen==Set(["hessian","engineering"])
    # The transformed law can be indefinite despite positive physical D.
    D=[2.5 -1.5 0.;-1.5 2.5 0.;0. 0. .5]
    r=plate([1.,0.,0.,-1.,0.,0.],D)
    b=strong(r)
    @test b["bending_certificate"]=="engineering"
    @test b["hessian_bending_lower_bound"]<0
    @test b["utilization"]==rf_conservative_plate_response(r)["utilization"]>0
end

@testset "Explicit opt-in when constructing a fixed set of constraints" begin
    r=plate([2.,0.,.3],iso(4.,.25))
    other=merge(r,Dict("response_id"=>"unbounded","approximation"=>false))
    rows=[r,other]
    ids=Set(["panel"])
    a=rf_optimization_responses(rows,ids;discover=false,derivatives=false)
    b=rf_optimization_responses(rows,ids;discover=false,derivatives=false,strengthened=true)
    @test a[2]===b[2]===other
    @test a[1]==rf_conservative_plate_response(r;derivatives=false)
    @test b[1]==strong(r;derivatives=false)
    @test b[1]["utilization"]<a[1]["utilization"]
    @test ids==Set(["panel"])
    active=Set{String}()
    c=rf_optimization_responses(rows,active;strengthened=true)
    @test active==ids
    @test gradient(c[1])≈gradient(strong(r))
    @test c[1]["utilization"]==b[1]["utilization"]
    policy=RFOptimizationConstraintPolicy()
    @test rf_optimization_policy_responses!(policy,rows;derivatives=false)==a
end

@testset "Plate, load and length derivatives on both smooth branches" begin
    positive=[5. .7 .15;.7 3. .16;.15 .16 .8]
    negative=[2.5 -1.5 .02;-1.5 2.5 .04;.02 .04 .5]
    for (D,branch) in ((positive,"hessian"),(negative,"engineering"))
        r=plate([4.,-.8,.9,1.,.2,-.4],D;fixity=1.4,assessment=1.25)
        b=strong(r)
        @test b["bending_certificate"]==branch
        @test b["derivative_status"]=="analytic_local"
        x=coordinates(r)
        @test b["_evaluate"](x)≈b["utilization"]
        for v in (vcat([.3,-.4,.62,-.1,.2,-.3],zeros(11)),
                  vcat(zeros(6),rf_flat([.2 -.1 .5;-.1 -.3 .4;.5 .4 .1]),0.,0.),
                  vcat(zeros(15),.13,-.57))
            h=1e-5
            fd=(value(r,x+h*v)-value(r,x-h*v))/(2h)
            @test dot(gradient(b),v)≈fd rtol=5e-7 atol=1e-10
            @test b["_directional"](v)≈fd rtol=5e-7 atol=1e-10
            @test b["_evaluate"](x+h*v)≈value(r,x+h*v)
        end
    end
end

@testset "Certificate crossing and repeated roots have one-sided derivatives" begin
    D=[4. -1. 0.;-1. 4. 0.;0. 0. 1.]
    r=plate([2.,0.,0.],D)
    b=strong(r)
    x=coordinates(r)
    @test b["bending_certificate"]=="tie" && b["derivative_status"]=="piecewise_smooth"
    v=vcat(zeros(3),rf_flat([0. 1. 0.;1. 0. 0.;0. 0. 0.]),0.,0.)
    @test dot(gradient(b),v)≈-.5*b["utilization"]
    @test b["_directional"](v)≈-b["utilization"]
    @test iszero(b["_directional"](-v))
    for sign in (-1,1)
        h=1e-6
        @test b["_evaluate"](x+sign*h*v)≈value(r,x+sign*h*v)
        @test b["_directional"](sign*v)≈(value(r,x+sign*h*v)-value(r,x))/h rtol=2e-6 atol=1e-10
    end
    # Simultaneous crossing of active membrane cells, biaxial load roots
    # and all three Hessian bending eigenvalues at an isotropic point.
    rr=plate([2.,2.,0.,2.,2.,0.],iso(4.,.25))
    c=strong(rr)
    z=coordinates(rr)
    w=vcat([.3,-.4,.2,.6,-.3,-.1],rf_flat([.4 -.1 .2;-.1 .5 .3;.2 .3 -.2]),.1,-.1)
    for sign in (-1,1)
        h=1e-6
        fd=(value(rr,z+sign*h*w)-value(rr,z))/h
        @test c["_directional"](sign*w)≈fd rtol=2e-6 atol=1e-10
    end
end
end
