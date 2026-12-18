# Bind the generic aerodynamic derivative to Boxer's existing material
# ownership map. A structural design update cannot change this topology.
function aeroelastic_problem(m,surface)
    w=m.wing
    p=m.params
    flight=flight_condition(p)
    routing=aerodynamic_routing(m)
    stations=[Tuple(m.xyz[3node-2:3node]) for node in surface.refs]
    function weights(point;engine_name=nothing)
        Tuple{Int,Float64}[(surface.by_node[routing.refs[j].ref],weight)
            for (j,weight) in aerodynamic_target_weights(routing,point;engine_name) if !iszero(weight)]
    end
    vertices=map(weights,surface.points)
    receivers=map(weights,surface.centers)
    grids=[surface.mesh.grid]
    for engine in engine_aerodynamic_patches(w,p["engines.items"],Int(p["aero.chord_panels"]))
        push!(grids,engine.grid)
        append!(receivers,fill(weights(engine.engine_center;engine_name=engine.engine_name),length(engine.metrics)))
    end
    dead=zeros(6length(stations))
    torque=get(p,"loads.torque_y",0.)*p["loads.load_factor"]
    if !iszero(torque)
        for (spider,share) in zip(m.rbe3,station_load_shares(m))
            dead[6*surface.by_node[spider.ref]-1]+=torque*share
        end
    end
    (;grids,stations,vertices,receivers,dead,
      origin=(w.root_ref_x,w.root_ref_y,w.root_ref_z+vertical_shift(w,0.0)),
      area=w.area,mac=w.mac,span=w.span,speed=flight["speed_m_s"],density=flight["density_kg_m3"],
      mach=flight["Mach"],multiplier=p["loads.load_factor"])
end

"""Station loads differentiated at the actual incidence used to write the FE deck.

The optional panel outputs use the forward VLM ordering. The pressure derivative
includes the area and normal changes of each physical panel.
"""
function aeroelastic_load_linearization(m,surface,q,active;progress=_->nothing,cancelled=()->false,
        equilibrium_loads=nothing,panels=false)
    cancelled()&&throw(InterruptException())
    base=equilibrium_loads===nothing ?
        aeroelastic_loads(m,surface,q;lift_rtol=1e-11,lift_atol=1e-9) : equilibrium_loads
    alpha_deg=base.summary["alpha_deg"]
    target=aircraft_lift_matching(m.params) ? aircraft_half_lift(m.params) : nothing
    target===nothing || abs(alpha_deg)<30 ||
        throw(ArgumentError("The matched incidence is at a trim bound. Check the flight condition before using the coupled gradient."))
    function report(completed,total)
        completed==total && return # Report completion only after checking trim and station loads.
        message=completed==0 ? "Differentiating circulation, panel forces and station moments at the accepted wing shape." :
            "Computed $completed of $total aerodynamic derivatives using the shared influence matrix factorization."
        progress(Dict("phase"=>"aeroelastic_adjoint","detail"=>message,"log_message"=>message,
            "completed"=>completed,"total"=>total))
    end
    result=JFEMAeroAdjoint.load_jacobian(aeroelastic_problem(m,surface),q,active,deg2rad(alpha_deg);
        target,progress=report,cancelled,panels)
    expected=aeroelastic_station_vector(surface,base)
    difference=norm(view(result.output,eachindex(expected)).-expected)/max(norm(expected),1.)
    difference<=1e-9||error("Differentiated VLM state does not reproduce the station loads in the accepted FE deck (relative change $difference).")
    total=length(active)+Int(target!==nothing)
    message="Computed the load derivatives for $(length(active)) station motions. The VLM calculation reproduced the applied loads with relative error $(round(difference;sigdigits=3))."
    progress(Dict{String,Any}("phase"=>"aeroelastic_adjoint","event"=>"load_jacobian_ready",
        "detail"=>message,"log_message"=>message,"completed"=>total,"total"=>total,
        "active_components"=>length(active),"factorizations"=>result.factorizations,"load_replay_error"=>difference))
    merge(result,(;alpha_deg,load_replay_error=difference))
end
