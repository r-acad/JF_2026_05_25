module RFSpectralPlateTests
using Test, LinearAlgebra, Random
include(joinpath(@__DIR__,"..","src","rf_kernels.jl"))
include(joinpath(@__DIR__,"..","src","rf_conservative_buckling.jl"))
include(joinpath(@__DIR__,"..","src","rf_spectral_plate.jl"))
BLAS.set_num_threads(1)
iso=[1. .33 0.;.33 1. 0.;0. 0. .335]
bounds(D,N;kw...)=rf_spectral_plate_bounds(1.,.5,D,N;kw...)

@testset "Complete radial frequency cut and strict margin" begin
    for (L,W) in ((1.,1.),(.2,3.),(1.,400.),(700.,1.)), k in (3,17,50)
        modes,wave,tau=rf_spectral_modes(L,W,k)
        @test issorted(wave)
        @test Set(modes)==Set((m,n) for m in 1:k+1 for n in 1:k+1 if (m*pi/L)^2+(n*pi/W)^2<tau)
    end
    # Square with budget two cannot split the second double root.
    @test only(first(rf_spectral_modes(1.,1.,2)))==(1,1)
    p=5pi^2
    for f in (.1,1.,1.2), scale in (1e-80,1.,1e80)
        b=bounds(scale.*iso,scale.*[p,p,0.];budget=12,factor=2*f,fixity=2.)
        @test b.utilization_lower<=f+1e-13
        @test f-1e-13<=b.utilization_upper<=f*(1+1e-6)
        @test b.status==(f<1 ? "pass" : f==1 ? "inconclusive" : "fail")
    end
    @test bounds(iso,zeros(3)).utilization_upper==0
    @test bounds(iso,[-7.,-9.,2.]).rf_lower===nothing
    @test bounds(iso,[p/2,p/2,0.];minimum_rf=3.).status=="fail"
    # Analytical uniaxial long-plate optimum m=2, n=1.
    v=bounds(iso,[1.,0.,0.];budget=80)
    @test v.rf_lower<=16pi^2<=v.rf_upper
    @test v.rf_upper≈16pi^2 rtol=1e-9
end

@testset "Localization, shear reversal and independent higher orders" begin
    function testcells(D,cells)
        opts=(;cells,factor=1.5,fixity=1.2)
        small=bounds(D,zeros(3);budget=12,opts...)
        big=bounds(D,zeros(3);budget=64,opts...)
        modes=[(i,j) for i in 1:20 for j in 1:13]
        ref=1.25*max(0.,rf_plate_pair(1.,.5,D,zeros(3),modes;cells).mu)
        @test big.utilization_lower<=ref+1e-12
        @test ref<=big.utilization_upper+1e-12
        @test big.utilization_upper<=small.utilization_upper+1e-7*small.peak_upper
        @test big.utilization_lower+1e-11>=small.utilization_lower
        big
    end
    function strips(loads)
        [(;bounds=((i-1)/length(loads),i/length(loads),0.,1.),N=x) for (i,x) in enumerate(loads)]
    end
    c=strips([[80.,-5.,8.],[-5.,-1.,-3.],[-50.,1.,1.],[0.,0.,0.]])
    r=testcells(iso,c)
    @test r.peak_upper>1>r.utilization_upper
    short=[(;bounds=(0.,prevfloat(1.),0.,1.),N=[1.,2.,-3.])]
    padded=vcat(short,[(;bounds=(prevfloat(1.),1.,0.,1.),N=zeros(3))])
    @test bounds(iso,zeros(3);cells=short)==bounds(iso,zeros(3);cells=padded)
    flip=strips([v.N.*[1.,1.,-1.] for v in reverse(c)])
    @test testcells(iso,flip).utilization_upper≈r.utilization_upper rtol=1e-6
    # Discontinuously varying, signed membrane stresses, including tension
    # stronger than compression. The bending matrix need not be isotropic.
    rng=MersenneTwister(884)
    for k in 1:16
        Z=randn(rng,3,3)
        D=k%2==0 ? Z'*Z+I : iso
        loads=[50*randn(rng,3) for _ in 1:4]
        loads[1][1]=45.
        loads[2][2]=-900.
        testcells(D,strips(loads))
    end
    a=(;L=1.,W=.5,D=iso,N=zeros(3),cells=c)
    row=Dict("response_id"=>"a","_plate_matrices"=>(_ -> a),"feature_values"=>[1.],
        "capacity_values"=>[2.],"assessment_factor"=>1.5,"fixity_coefficient"=>1.2,"utilization"=>.01)
    b=rf_spectral_plate_audit(row;budget=64)
    @test b.response_id=="a" && b.status=="pass"
    @test b.rf_lower≈r.rf_lower
    @test row["utilization"]==.01
end

@testset "Invalid spatial and constitutive assumptions" begin
    for k in (-1,0,2049,true,2.1)
        @test_throws ArgumentError bounds(iso,ones(3);budget=k)
        @test_throws ArgumentError rf_spectral_plate_sweep(Any[];budget=k)
    end
    for seam in (.5-1e-12,.5+1e-12)
        cells=[(;bounds=(0.,.5,0.,1.),N=ones(3)),(;bounds=(seam,1.,0.,1.),N=ones(3))]
        @test_throws ArgumentError bounds(iso,zeros(3);cells)
    end
    @test_throws ArgumentError bounds(iso,ones(3);factor=NaN)
    @test_throws ArgumentError bounds(iso,[Inf,1.,1.])
    @test_throws ArgumentError bounds(-iso,ones(3))
    @test_throws ArgumentError bounds([1. .3 0.;.2 1. 0.;0. 0. .5],ones(3))
    @test_throws ArgumentError rf_spectral_plate_audit(Dict())
end

@testset "Gradient correction, strict decisions and adaptive sweeps" begin
    # Uniform uniaxial compression is diagonal in the sine basis. Requiring
    # a gradient removes all finite-mode directional slack in this case.
    P=16pi^2
    for (r,expected) in ((.999,"pass"),(1.,"inconclusive"),(1.001,"fail"))
        b=bounds(iso,[P*r,0.,0.];budget=12)
        @test b.status==expected
        if r<1
            @test b.gradient_test=="resolved"
            @test b.utilization_lower<=r<=b.utilization_upper
        end
    end
    # Compare correction decisions against independent, much higher
    # Ritz roots for randomly rotated membrane tensors with both signs.
    rng=MersenneTwister(44)
    modes=[(i,j) for i in 1:22 for j in 1:13]
    corrected=0
    for i in 1:20
        N=[2.,randn(rng),2randn(rng)]
        cells=i%2==0 ? nothing : [(;bounds=(0.,.4,0.,1.),N),
            (;bounds=(.4,1.,0.,1.),N=[-1.,1.,-N[3]])]
        ref=rf_plate_pair(1.,.5,iso,N,modes;cells).mu
        for target in (.98,1.005)
            b=bounds(iso,N;cells,budget=48,factor=target/ref)
            @test b.utilization_upper>=target-1e-10
            corrected+=b.gradient_test=="resolved"
        end
    end
    @test corrected>0
    make(id,n)=Dict{String,Any}("failure_mode"=>"skin_buckling","response_id"=>id,
        "_plate_matrices"=>(_ -> (;L=1.,W=.5,D=iso,N=[P*n,0.,0.],cells=nothing)),
        "feature_values"=>[1.],"capacity_values"=>[2.],"assessment_factor"=>1.,"fixity_coefficient"=>1.)
    rows=[make("u",.999),make("v",1.),make("w",1.01),Dict("failure_mode"=>"other")]
    report=rf_spectral_plate_sweep(rows;budget=33)
    @test (report.checked,report.passed,report.unresolved,report.failed)==(3,1,1,1)
    @test report.checks[2].budget==33
    # Check escalation without assembling a dense 2048-mode eigenproblem.
    @test rf_spectral_levels(1024)==[8,32,96,256,512,1024]
    @test rf_spectral_levels(1700)==[8,32,96,256,512,1024,1536,1700]
    @test rf_spectral_levels(2048)==[8,32,96,256,512,1024,1536,2048]
    high=bounds(iso,zeros(3);budget=2048)
    @test high.status=="pass" && 1536<high.modes<=2048
    early=rf_spectral_plate_sweep(rows[[1,3]];budget=2048)
    @test (early.passed,early.failed,early.unresolved)==(1,1,0)
    @test early.checks==report.checks[[1,3]]
    @test_throws InterruptException rf_spectral_plate_sweep(rows;cancelled=()->true)
    @test_throws ArgumentError rf_spectral_plate_sweep([rows[1],rows[1]])
    @test_throws ArgumentError rf_spectral_plate_sweep([Dict("failure_mode"=>"skin_buckling","response_id"=>"a")])
end
end
