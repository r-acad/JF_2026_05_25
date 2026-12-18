using Test, LinearAlgebra, WingFEGen
const W=WingFEGen

function hardware_wing(finite)
    p=merge(W.default_params(),Dict{String,Any}("planform.area"=>2.,"planform.aspect_ratio"=>2.,
        "planform.taper_ratio"=>1.,"planform.sweep"=>0.,"planform.dihedral"=>0.,"planform.twist_tip"=>0.,
        "airfoil.root"=>"NACA0012","airfoil.tip"=>"NACA0012","box.end_eta"=>1.,"box.rib_pitch"=>.25,
        "box.stringer_pitch"=>.2,"mesh.elements_between_ribs"=>1,"mesh.elements_spar_height"=>2,
        "mesh.aero_chord_points"=>9,"airfoil.n_points"=>31,"loads.method"=>"analytic",
        "loads.lift_total"=>1.,"loads.structure_inertia"=>true,"fuel.enabled"=>false,"loads.cases"=>Any[],
        "loads.load_factor"=>2.5,"leading_edge.enabled"=>false))
    p["movable_surfaces.items"]=[Dict("name"=>"Aileron","kind"=>"aileron","edge"=>"trailing","eta_start"=>.1,"eta_end"=>.9,
        "hinge_start"=>.7,"hinge_end"=>.7,"front_spar_start"=>.78,"front_spar_end"=>.78,
        "hinge_z_start"=>0.,"hinge_z_end"=>0.,"deflection"=>0.,"color"=>"#29b6d1")]
    p["movable_structure.surfaces"]=[merge(W.MOVABLE_STRUCTURE_DEFAULTS,Dict("surface"=>"Aileron",
        "span_bays"=>3,"span_elements"=>1,"chord_elements"=>2,"height_elements"=>2))]
    p["movable_structure.attachments"]=[merge(W.MOVABLE_ATTACHMENT_DEFAULTS,Dict("surface"=>"Aileron",
        "eta"=>eta,"fitting"=>"shell_lugs","actuator"=>true,"box_lateral_stay"=>true,"movable_lateral_stay"=>true,
        "stay_model"=>finite ? "tube" : "rigid")) for eta in (.25,.75)]
    p["engines.items"]=[Dict{String,Any}("name"=>"Engine","mass"=>25.,"y"=>.4,"x"=>.3,"length"=>.9,
        "mount_model"=>finite ? "elastic" : "rigid","mount_mass_kg"=>finite ? 4. : 0.)]
    W.build_model(first(W.normalize_params(p)))
end

@testset "Fixed hardware, inertia, endpoint recovery and adjoint loads" begin
    base=hardware_wing(false);m=hardware_wing(true)
    @test isempty(W.attachment_checks(base))
    a=W.attachment_checks(m)
    @test length(a)==6
    w0=W.weights_payload(base);w=W.weights_payload(m)
    tube=sum(x["mass_kg"] for x in W.movable_tube_stays(m))
    for k in ("structure","loaded","deck")
        @test w["totals"][k*"_mass_kg"]-w0["totals"][k*"_mass_kg"]≈tube+4
    end
    for k in ("structure","loaded")
        @test only(filter(r->r["id"]==k,w["mass_properties"]))["mass_kg"]≈w["totals"][k*"_mass_kg"]
    end
    accel=collect(W.structure_acceleration(m.params))
    @test !iszero(accel)
    for (f,delta) in ((W.structure_applied_loads,tube),(W.engine_applied_loads,4.))
        force(model)=sum(collect(r.force) for r in f(model))
        @test force(m)-force(base)≈delta*accel
    end
    # Compare local adjoint action to independently perturbed BASIC results.
    # Rotate alternate output systems so a missing CD transform cannot pass.
    n=length(m.node_ids)
    rot=[isodd(i) ? [0. -1. 0.;1. 0. 0.;0. 0. 1.] : Matrix{Float64}(I,3,3) for i in 1:n]
    op=(id_map=Dict(id=>i for (i,id) in enumerate(m.node_ids)),node_R=rot,ndof=6n,free=1:6n,rbe3_map=Dict())
    function assess(u;derivatives=false)
        disps=Any[]
        for i in 1:n
            t=rot[i]*u[6i-5:6i-3];r=rot[i]*u[6i-2:6i]
            push!(disps,Dict{String,Any}("grid_id"=>m.node_ids[i],"t1"=>t[1],"t2"=>t[2],"t3"=>t[3],"r1"=>r[1],"r2"=>r[2],"r3"=>r[3]))
        end
        results=Dict{String,Any}();summary=Any[]
        W.attachment_results!(results,summary,m,Dict("displacements"=>disps))
        @test length(summary)==6
        input=Dict("cases"=>Dict("1"=>Dict("analysis"=>"SOL101","static"=>true,"matches"=>true,"elementResults"=>results)),
            "attachmentChecks"=>a,"elements"=>Dict())
        W.rf_assessment_values(input;derivatives)["responses"]
    end
    x=1e-4sin.(1:6n);v=1e-4cos.(1:6n);h=1e-5
    rows=assess(x;derivatives=true)
    @test length(rows)==12
    ctx=(op=op,wing=m,expanded=x,recovery_cache=Dict())
    pos=assess(x+h*v);neg=assess(x-h*v)
    @test all(r->r["status"]=="ok",rows)
    for (r,p,q) in zip(rows,pos,neg)
        gradient=W.rf_response_state_rhs(nothing,ctx,r)
        @test isapprox(dot(gradient,v),(p["utilization"]-q["utilization"])/(2h);rtol=1e-7,atol=1e-10)
        @test all(key->W.rf_feature_property_jvp(nothing,ctx,key,Dict())==0.,r["feature_keys"])
    end
    zero_rows=assess(zero(x);derivatives=true)
    for (r,s) in zip(zero_rows,rows)
        @test iszero(r["utilization"])&&iszero(r["feature_gradient"])
        @test r["_directional"](s["feature_values"])≈s["utilization"]
    end
    missing=Dict("case_id"=>1,"case_key"=>"1","result"=>Dict())
    @test W.rf_attachment_response(m.params,missing,a[1],"stay_strength")["status"]!="ok"
end
