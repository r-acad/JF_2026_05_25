# Standalone regression test. A small manufactured trimmed load model gives
# an independent dense reference without loading the application.
# For the real VLM directional check, run from the project root:
# julia --project=. APPS/JFEM-Boxer/test/aeroelastic_adjoint_test.jl --vlm
module AeroelasticAdjointTest
using Test, LinearAlgebra, SparseArrays, Random
import JFEMAeroAdjoint
include(joinpath(@__DIR__,"..","src","sensitivity_operators.jl"))
include(joinpath(@__DIR__,"..","src","rf_adjoint.jl"))
include(joinpath(@__DIR__,"..","src","aeroelastic_adjoint.jl"))

# One trim variable enforces a fixed total vertical force. A stationary
# nacelle (second reference) still experiences wing interference loads.
function aeroelastic_loads(wing,surface,q;lift_rtol,lift_atol)
    wing.calls[]+=1
    hasproperty(wing,:linear)&&return wing.linear*q
    raw=wing.offset+wing.influence*sin.(q)
    angle=(wing.target-raw[3]-raw[9])/(wing.alpha[3]+wing.alpha[9])
    raw+angle*wing.alpha
end
function aeroelastic_load_linearization(wing,surface,q,active;progress,cancelled,equilibrium_loads=nothing)
    evaluate=(v,a,cache)->(;output=aeroelastic_loads(wing,surface,v;lift_rtol=1e-12,lift_atol=1e-10),lift=a)
    JFEMAeroAdjoint.linearize(evaluate,q,active,0.;cancelled)
end

# Feed a manufactured state response and a design column through rf_vjp.
rfd_get(x,k,default)=x isa AbstractDict ? get(x,k,default) : hasproperty(x,Symbol(k)) ? getproperty(x,Symbol(k)) : default
rf_feature_token(key)=key
rf_prepare_recovery!(native,context,keys)=nothing
rf_feature_influence(native,context,key)=(;target=(;el=Dict("PID"=>1)))
rf_feature_state_gradient!(g,native,context,key,coeff)=(g[key]+=coeff)
rf_residual_design_column(native,context,variable::Int;cancelled)=context.column

@testset "Trimmed aeroelastic weighted adjoint and constrained virtual work" begin
    rng=MersenneTwister(437)
    # GRID order differs between FE and aerodynamic arrays. Includes both
    # prescribed and dependent components, and a rotated output frame.
    free=setdiff(1:18,[1,3,5,9])
    op=(;ndof=18,free,id_map=Dict(101=>2,302=>1,414=>3),
        node_R=[[0. -1 0;1 0 0;0 0 1],Matrix(1.0I,3,3),Matrix(1.0I,3,3)],
        rbe3_map=Dict(1=>[(7,.25),(14,.75)],5=>[(11,.8),(8,-.1)]))
    L=randn(rng,12,12)
    L[:,7:end].=0.
    wing=(;node_ids=[101,302,414],calls=Ref(0),offset=randn(rng,12),influence=L,
        alpha=collect(1.:12.),target=3.)
    surface=(;refs=[2,1],moving=BitVector([true,false]))
    n=length(free)
    u=randn(rng,n)/10
    K=21I+randn(rng,n,n)
    Kx=randn(rng,n,n)
    fx=randn(rng,n)
    column=(;residual=Kx*u-fx,directions=Dict{Int,Any}())
    context=(;op,wing,u,A=sparse(K),factor=lu(sparse(K)),column,signature="trimmed")
    H=aeroelastic_station_map(context,surface)
    M=zeros(12,18)
    M[1,2]=-1.; M[2,7]=.25; M[2,14]=.75
    M[4,11]=-.8; M[4,8]=.1; M[5,4]=1.; M[6,6]=1.
    M[7:12,7:12]=Matrix(1.0I,6,6)
    H0=M[:,free]
    @test issparse(H)
    @test Matrix(H)≈H0
    q=H0*u
    wrench=randn(rng,12)
    @test dot(wrench,q)≈dot(H'*wrench,u)
    # Derive a reference tangent from the analytical trim projection.
    selector=zeros(12);selector[[3,9]].=1
    projection=I-wing.alpha*selector'/dot(selector,wing.alpha)
    D=projection*L*Diagonal(cos.(q))
    T=K-H0'*D*H0
    rhs=randn(rng,n)
    progress=Any[]
    solve=aeroelastic_adjoint_solver(context,surface,q;progress=e->push!(progress,e))
    @test iszero(solve(zeros(n)))
    @test wing.calls[]==0
    @test solve(rhs)≈(T'\rhs) rtol=2e-10
    @test solve(u)≈(T'\u) rtol=2e-10
    @test wing.calls[]==1 # five active columns in a single derivative block, reused across RHS
    @test last(progress)["completed"]==last(progress)["total"]==5
    @test solve(rhs)≉(K'\rhs)
    @test_throws InterruptException aeroelastic_adjoint_solver(context,surface,q;cancelled=()->true)(rhs)
    @test_throws DimensionMismatch aeroelastic_adjoint_solver(context,surface,q[1:end-1])
    @test_throws ArgumentError aeroelastic_adjoint_solver(context,surface,fill(NaN,12))
    @test_throws DimensionMismatch solve(zeros(n-1))
    frozen=merge(surface,(;moving=falses(2)))
    @test aeroelastic_adjoint_solver(context,frozen,q)(rhs)≈K'\rhs
    @test wing.calls[]==1
    cancel_mid_call=aeroelastic_adjoint_solver(context,surface,q;cancelled=()->wing.calls[]>1)
    @test_throws InterruptException cancel_mid_call(rhs)
    @test wing.calls[]==2

    responses=[Dict("case_id"=>1,"feature_keys"=>[1,8],"feature_gradient"=>[.4,-.7]),
               Dict("case_id"=>2,"feature_keys"=>[2],"feature_gradient"=>[1.])]
    contexts=Dict("1"=>context,"2"=>context)
    weights=[2.,0.]
    function hook(id,c,b)
        @test id=="1" && c===context
        solve(b)
    end
    result=rf_vjp(nothing,contexts,responses,[1],weights;adjoint_solve=hook)
    @test result.adjoint_rhs==1
    @test result.method=="coupled_equilibrium_weighted_adjoint"
    g=zeros(18); g[1]=.8;g[8]=-1.4
    b=sensitivity_reduce_gradient(op,g)
    @test only(result.values)≈-dot(T'\b,column.residual) rtol=2e-10
    ordinary=rf_vjp(nothing,contexts,responses,[1],weights;adjoint_solve=(_,_,_)->nothing)
    @test only(ordinary.values)≈-dot(K'\b,column.residual)
    @test ordinary.method=="analytic_equilibrium_weighted_adjoint"

    # SLP needs each row separately. Reuse the same trimmed Schur solve for
    # both columns, even when separate response blocks arrive one at a time.
    calls=wing.calls[]
    selected=[responses[1],merge(responses[2],Dict("case_id"=>1))]
    individual=rf_response_jacobian(nothing,contexts,selected,[1];block_size=1,adjoint_solve=hook)
    @test individual["complete"]
    @test individual["coupled_adjoint_rhs"]==individual["adjoint_rhs"]==2
    @test wing.calls[]==calls
    @test 2*individual["jacobian"][1,1]≈only(result.values) rtol=2e-10
    b2=sensitivity_reduce_gradient(op,Float64.(collect(1:18).==2))
    @test individual["jacobian"][2,1]≈-dot(T'\b2,column.residual) rtol=2e-10

    # Independently re-equilibrate the perturbed designs by fixed point.
    P(v)=aeroelastic_loads(wing,surface,H0*v;lift_rtol=1e-12,lift_atol=1e-10)
    f0=K*u-H0'*P(u)
    function response(x)
        v=copy(u)
        for iter in 1:50
            vnext=(K+x*Kx)\(f0+x*fx+H0'*P(v))
            norm(vnext-v)<1e-14&&return dot(g,sensitivity_expand_state(op,free,vnext))
            v=vnext
        end
        error("Manufactured equilibrium did not converge")
    end
    h=1e-5
    @test only(result.values)≈(response(h)-response(-h))/(2h) rtol=2e-8
end

@testset "Divergence and invalid structural solve" begin
    K=sparse(1.0I,6,6)
    op=(;ndof=6,free=collect(1:6),id_map=Dict(123=>1),
        node_R=[Matrix(1.0I,3,3)],rbe3_map=Dict{Int,Vector{Tuple{Int,Float64}}}())
    wing=(;node_ids=[123],calls=Ref(0),linear=K)
    surface=(;refs=[1],moving=trues(1))
    context=(;op,wing,A=K,factor=lu(K))
    @test_throws "singular" aeroelastic_adjoint_solver(context,surface,zeros(6))(ones(6))
    inconsistent=merge(context,(;A=2K,wing=merge(wing,(;linear=0.1K))))
    @test_throws "residual check" aeroelastic_adjoint_solver(inconsistent,surface,zeros(6))(ones(6))
end

if "--vlm" in ARGS
    include("aeroelastic_surface_test.jl")
    @testset "Directional work of the trimmed VLM Jacobian" begin
        W=AeroelasticSurfaceTests.W
        m=AeroelasticSurfaceTests.small_wing()
        s=W.aeroelastic_surface(m)
        n=6length(s.refs)
        q=zeros(n)
        for (i,node) in enumerate(s.refs)
            eta=(m.xyz[3node-1]-m.wing.root_ref_y)/m.wing.semispan
            q[6i-3]=0.015eta^2
            q[6i-1]=0.01eta
        end
        target=W.aeroelastic_loads(m,s,zero(q)).summary["lift_N"]/m.params["loads.load_factor"]
        m.params["loads.match_aircraft_lift"]=true
        m.params["loads.aircraft_mass"]=2target/W.AIRCRAFT_LIFT_GRAVITY
        m.params["loads.maneuver_factor"]=1.
        # Identity station mapping and manufactured structural tangent isolate
        # the effects of trim and moving application points in the real VLM.
        op=(;ndof=n,free=collect(1:n),id_map=Dict(m.node_ids[id]=>i for (i,id) in enumerate(s.refs)),
            node_R=[Matrix(1.0I,3,3) for _ in s.refs],rbe3_map=Dict{Int,Vector{Tuple{Int,Float64}}}())
        K=sparse(3000.0I,n,n)
        context=(;wing=m,op,A=K,factor=lu(K))
        rng=MersenneTwister(32)
        b=randn(rng,n)
        lambda=W.aeroelastic_adjoint_solver(context,s,q)(b)
        load_at(v)=W.aeroelastic_station_vector(s,W.aeroelastic_loads(m,s,v;lift_rtol=1e-12,lift_atol=1e-10))
        for _ in 1:4
            d=normalize!(randn(rng,n))
            h=2e-5
            pdir=(load_at(q+h*d)-load_at(q-h*d))/(2h)
            @test dot(b,d)≈dot(lambda,K*d-pdir) rtol=1e-6
        end
    end
end
end
