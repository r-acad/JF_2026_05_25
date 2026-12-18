# julia --project=. --startup-file=no APPS/JFEM-Boxer/test/aeroelastic_load_jacobian_test.jl [--c212]
module AeroelasticLoadJacobianTests
using LinearAlgebra, Test, JSON
import WingFEGen as W
import VortexLattice as V

function small_wing(;maneuver=nothing,compressible=true,pod=false,scale=1.25,torque=12.)
    engines=pod ? Any[Dict("name"=>"Pod","x"=>.1,"y"=>.45,"z"=>-.5,
        "mass"=>25.,"length"=>.6,"aerodynamic_diameter"=>.22,
        "front_rib"=>2,"aft_rib"=>3,"aft_xc"=>.55)] : Any[]
    p=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>2.,"planform.aspect_ratio"=>2.,"planform.taper_ratio"=>.8,
        "planform.sweep"=>12.,"planform.dihedral"=>3.,"planform.twist_tip"=>-2.,
        "airfoil.root"=>"NACA2412","airfoil.tip"=>"NACA2412","airfoil.n_points"=>31,
        "box.rib_pitch"=>.25,"box.stringer_pitch"=>.2,"mesh.elements_between_ribs"=>2,
        "mesh.elements_spar_height"=>2,"mesh.aero_chord_points"=>9,"engines.items"=>engines,
        "loads.method"=>"vortex_lattice","loads.match_aircraft_lift"=>maneuver!==nothing,
        "loads.aircraft_mass"=>300.,"loads.maneuver_factor"=>something(maneuver,1.),
        "loads.load_factor"=>scale,"loads.torque_y"=>torque,"loads.cases"=>Any[],
        "aero.atmosphere"=>"manual","aero.alpha"=>4.,"aero.density"=>1.18,
        "aero.speed"=>120.,"aero.speed_of_sound"=>(compressible ? 340. : 1e12),
        "aero.chord_panels"=>4,"aero.span_panels"=>8,"fuel.enabled"=>false,"output.solution"=>"101"))
    W.build_model(first(W.normalize_params(p)))
end

function pose(m,s)
    q=zeros(6length(s.refs))
    for (i,node) in enumerate(s.refs)
        eta=(m.xyz[3node-1]-m.wing.root_ref_y)/m.wing.semispan
        q[6i-5:6i].=(.001eta,-.0004eta,.015eta^2,.002eta,.01eta,-.003eta)
    end
    q
end

# Boxer discards panel circulation after the forward solve. Obtain it from
# upstream VortexLattice independently at the incidence found by Boxer.
function reference_circulation(m,s,q,alpha,beta,speed)
    w=m.wing
    origin=[w.root_ref_x,w.root_ref_y,w.root_ref_z+W.vertical_shift(w,0.)]
    grids=[W.aeroelastic_mesh(m,s,q).grid]
    engines=W.engine_aerodynamic_patches(w,m.params["engines.items"],Int(m.params["aero.chord_panels"]))
    append!(grids,(p.grid for p in engines))
    a,b=sincos(alpha)
    transform=beta==1. ? I : [b 0 a; 0 beta 0; -beta*a 0 beta*b]
    solve_grids=[reshape(transform*reshape(grid.-origin,3,:),size(grid)) for grid in grids]
    ratios=[repeat([.5,.75],1,size(g,2)-1,size(g,3)-1) for g in grids]
    system=V.System(solve_grids;ratios)
    ref=V.Reference(w.area,w.mac,w.span,zeros(3),speed)
    fs=V.Freestream(speed,beta==1. ? alpha : 0.,0.,zeros(3))
    V.steady_analysis!(system,ref,fs;symmetric=true,derivatives=false,
        trailing_vortices=true,xhat=V.freestream_velocity(fs)/speed)
    system.Γ ./ beta^2
end

# Independent reference. Rebuild the deformed lattice, solve circulation,
# repeat the full incidence search (when selected), and transfer to the FE
# reference locations for every perturbation through the primal Boxer path.
function reference(m,s,q)
    loads=W.aeroelastic_loads(m,s,q;lift_rtol=1e-12,lift_atol=1e-10)
    f=W.aeroelastic_station_vector(s,loads)
    summary=loads.summary
    cy=2*summary["force_N"][2]/(summary["q_Pa"]*m.wing.area*m.params["loads.load_factor"])
    wind=[summary["CDi_nearfield"],cy,summary["CL"]]
    pressure=[panel.pressure for panel in loads.panels]
    alpha=deg2rad(summary["alpha_deg"])
    circulation=reference_circulation(m,s,q,alpha,summary["pg_beta"],summary["speed_m_s"])
    (;f,alpha,lift=summary["lift_N"],pressure,wind,circulation)
end

function compare(m,s,q,active)
    params=deepcopy(m.params)
    grid=copy(s.mesh.grid)
    previous=copy(q)
    original=copy(active)
    jac=W.aeroelastic_load_linearization(m,s,q,active;panels=true)
    @test isequal(m.params,params)
    @test s.mesh.grid==grid && q==previous && active==original
    @test size(jac.D)==(length(q),length(active))
    @test length(jac.alpha_gradient)==length(active)
    @test jac.factorizations==1
    base=reference(m,s,q)
    @test deg2rad(jac.alpha_deg)≈base.alpha atol=1e-9
    @test jac.load_replay_error<1e-9
    @test size(jac.pressure)==size(jac.circulation)==(length(base.pressure),length(active))
    @test size(jac.wind_coefficients)==(3,length(active))
    @test jac.output≈vcat(base.f,base.pressure,base.circulation,base.wind) rtol=1e-9
    n=length(s.refs)
    # Lift is measured along the wind normal, which rotates during trim.
    # Its derivative is zero at constant target even for a negative maneuver.
    a,b=sincos(base.alpha)
    force=vec(sum(reshape(base.f,6,n),dims=2))
    total=dropdims(sum(reshape(jac.D,6,n,:),dims=2),dims=2)
    dlift=b*total[3,:]-a*total[1,:]-(b*force[1]+a*force[3])*jac.alpha_gradient
    if W.aircraft_lift_matching(m.params)
        @test base.lift≈W.aircraft_half_lift(m.params)*m.params["loads.load_factor"] rtol=2e-10
        @test norm(jac.alpha_gradient)>1e-5
        @test norm(dlift)<1e-9*norm(jac.D)
    else
        @test all(iszero,jac.alpha_gradient)
        @test norm(dlift)>1e-3
    end
    centered_D=similar(jac.D)
    centered_pressure=similar(jac.pressure)
    centered_circulation=similar(jac.circulation)
    for (j,i) in enumerate(active)
        h=4e-6
        plus=copy(q);minus=copy(q)
        plus[i]+=h;minus[i]-=h
        hi=reference(m,s,plus)
        lo=reference(m,s,minus)
        fd=(hi.f-lo.f)/(2h)
        centered_D[:,j]=fd
        centered_pressure[:,j]=(hi.pressure-lo.pressure)/(2h)
        centered_circulation[:,j]=(hi.circulation-lo.circulation)/(2h)
        @test jac.alpha_gradient[j]≈(hi.alpha-lo.alpha)/(2h) rtol=2e-6 atol=1e-8
        @test jac.pressure[:,j]≈centered_pressure[:,j] rtol=2e-6 atol=1e-6
        @test jac.circulation[:,j]≈centered_circulation[:,j] rtol=2e-6 atol=1e-7
        @test jac.wind_coefficients[:,j]≈(hi.wind-lo.wind)/(2h) rtol=2e-6 atol=1e-8
        # A combined norm could hide moment errors behind larger force terms.
        for rows in (1:3,4:6)
            analytical=reshape(jac.D[:,j],6,n)[rows,:]
            centered=reshape(fd,6,n)[rows,:]
            @test analytical≈centered rtol=2e-6 atol=1e-6
        end
    end
    relative_error(x,y)=norm(x-y)/norm(y)
    println("$(length(s.refs)) stations at α=$(jac.alpha_deg)°: relative errors against centered differences: ",
        "station loads = $(relative_error(jac.D,centered_D)), panel pressures = $(relative_error(jac.pressure,centered_pressure)), ",
        "circulation = $(relative_error(jac.circulation,centered_circulation))")
    jac
end

@testset "Station loads and incidence at fixed angle and fixed lift" begin
    for (maneuver,compressible) in ((nothing,false),(1.,true),(-.7,true))
        m=small_wing(;maneuver,compressible)
        s=W.aeroelastic_surface(m)
        q=pose(m,s)
        maneuver===nothing && fill!(q,0.)
        # All six DOFs in a deliberately non-monotone subset of the stations.
        u,v,w=findall(s.moving)[2:4]
        active=[6v-1,6u-5,6w,6v-3,6w-2,6u-4,6w-1,6u-3,6v-2]
        jac=compare(m,s,q,active)
        if maneuver==1.
            # The physical multiplier scales the wrenches only. A fixed torque
            # contributes no derivative, and neither changes the lift target.
            scaled=small_wing(;maneuver,compressible,scale=-.625,torque=-4.)
            other=W.aeroelastic_load_linearization(scaled,W.aeroelastic_surface(scaled),q,active)
            @test other.D≈-.5 .* jac.D rtol=1e-10
            @test other.alpha_gradient≈jac.alpha_gradient rtol=1e-10
            # SOL101 rejects unloaded studies. Exercise the aerodynamic kernel
            # directly to verify that its trim is unscaled even in that limit.
            zero_case=merge(W.aeroelastic_problem(m,s),(;multiplier=0.,dead=zero(q)))
            unloaded=W.JFEMAeroAdjoint.load_jacobian(zero_case,q,active,deg2rad(jac.alpha_deg);
                target=W.aircraft_half_lift(m.params),panels=true)
            @test all(iszero,unloaded.D) && all(iszero,unloaded.pressure)
            @test unloaded.alpha_gradient≈jac.alpha_gradient rtol=1e-10
            # A different design's load snapshot must never supply the gradient.
            wrong=W.aeroelastic_loads(scaled,W.aeroelastic_surface(scaled),q;lift_rtol=1e-11,lift_atol=1e-9)
            @test_throws "does not reproduce" W.aeroelastic_load_linearization(m,s,q,active;equilibrium_loads=wrong)
            wrong.summary["alpha_deg"]=30.0
            @test_throws "trim bound" W.aeroelastic_load_linearization(m,s,q,active;equilibrium_loads=wrong)
            @test_throws InterruptException W.aeroelastic_load_linearization(m,s,q,active;cancelled=()->true)
        end
    end
end

@testset "Wing interference changes loads on a stationary engine" begin
    m=small_wing(;pod=true,maneuver=1.)
    s=W.aeroelastic_surface(m)
    cg=s.by_node[only(W.engine_records(m))["cg_node"]]
    @test !s.moving[cg]
    u,v=findall(s.moving)[2:3]
    jac=compare(m,s,pose(m,s),[6v-1,6u-3,6v-5])
    @test norm(jac.D[6cg-5:6cg,:])>1e-4
end

if "--c212" in ARGS
    @testset "C212 control load paths on a coarse VLM grid" begin
        p=JSON.parsefile(joinpath(@__DIR__,"..","examples","CASA_212","CASA_212.wingfem.json"))["parameters"]
        p["aero.chord_panels"]=4
        p["aero.span_panels"]=12
        m=W.build_model(first(W.normalize_params(p)))
        s=W.aeroelastic_surface(m)
        control=[s.by_node[r.ref] for r in W.aerodynamic_references(m) if r.target_kind=="control_rbe3"]
        c=first(filter(i->s.moving[i],control))
        u=findall(s.moving)[3]
        jac=compare(m,s,pose(m,s),[6c-1,6u-3,6c-3])
        @test any(i->norm(jac.D[6i-5:6i,:])>1e-4,control)
    end
end
end
