# Manufactured feedback and failure paths without a solver installation.
module AeroelasticEquilibriumTests
using LinearAlgebra, Test
include(joinpath(@__DIR__,"..","src","aeroelastic_equilibrium.jl"))

rf_sizing_number(x)=string(x)
aeroelastic_surface(m)=(;refs=[1])
aeroelastic_station_vector(surface,loads)=[loads.force,0.,0.,0.,0.,0.]
function aeroelastic_loads(m,surface,q;kwargs...)
    force=m.law(q[1])
    (;force,summary=Dict("alpha_deg"=>0.,"lift_N"=>force,"force_error_N"=>0.,"moment_error_Nm"=>0.))
end
function forward(dx)
    # GRID 20 is the second GRID in the native model. A local -Y translation
    # is +X in BASIC, and a local +X rotation is +Y.
    R=[0. -1. 0.;1. 0. 0.;0. 0. 1.]
    u=[zeros(6);0.;-dx;0.;0.01;0.;0.]
    sub=Dict("u_analysis"=>u,"id_map"=>Dict(20=>2),"node_R"=>[R,R])
    Dict("sol_type"=>101,"subcases"=>[sub])
end

@testset "Two residuals, bounded Aitken and fresh structural loads" begin
    m=(;wing=(;chord_root=2.),node_ids=[20],law=x->1-2x)
    opt=aeroelastic_options(Dict("aero_strategy"=>"C","aero_tolerance"=>1e-8))
    inputs=Float64[]
    solve=p->begin push!(inputs,p.force);forward(p.force) end
    result=aeroelastic_equilibrium(m,2,solve,opt)
    q=result.aeroelastic.q
    @test q≈[1/3,0.,0.,0.,.01,0.] atol=1e-8
    @test result.loads.force==last(inputs)
    @test result.aeroelastic.diagnostics["iterations"]==length(inputs)
    @test all(r->.1<=r["relaxation"]<=1.25,result.aeroelastic.diagnostics["history"])
    @test_throws InterruptException aeroelastic_equilibrium(m,2,solve,opt;cancelled=()->true)
    @test_throws ArgumentError aeroelastic_equilibrium(m,2,p->forward(NaN),opt)
    limit=merge(opt,Dict("aero_max_iterations"=>2))
    @test_throws ArgumentError aeroelastic_equilibrium(m,2,solve,limit)
    # q differs by less than tolerance at the second step, yet an abrupt
    # circulation change makes those two load fields inconsistent.
    discontinuous=merge(m,(;law=x->x>=1 ? 2. : 1.))
    steps=Ref(0)
    near=p->forward((steps[]+=1)==1 ? 1-1e-10 : 1.)
    @test_throws ArgumentError aeroelastic_equilibrium(discontinuous,2,near,limit)
    @test steps[]==2
end
end
