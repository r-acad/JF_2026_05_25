using Test, WingFEGen
const MS = WingFEGen

function multispar_fixture()
    merge(MS.default_params(),Dict{String,Any}(
        "planform.area"=>2., "planform.aspect_ratio"=>2., "planform.taper_ratio"=>1.,
        "planform.sweep"=>0., "planform.dihedral"=>0., "planform.twist_tip"=>0.,
        "box.front_spar_xc"=>.2, "box.rear_spar_xc"=>.8, "box.end_eta"=>.8,
        "airfoil.root"=>"NACA0012", "airfoil.tip"=>"NACA0012", "box.rib_pitch"=>.4,
        "box.stringer_pitch"=>.1, "mesh.elements_between_ribs"=>2, "mesh.elements_between_stringers"=>2,
        "mesh.elements_spar_height"=>2, "mesh.elements_stringer_height"=>2, "airfoil.n_points"=>31,
        "mesh.aero_chord_points"=>11, "fuel.enabled"=>false, "leading_edge.enabled"=>false,
        "aero.enabled"=>false, "loads.cases"=>Any[], "loads.structure_inertia"=>false,
        "loads.match_aircraft_lift"=>false, "output.solution"=>"101"))
end

@testset "Root pitch, closing pitch and internal spars" begin
    p=multispar_fixture()
    original=MS.build_model(copy(p))
    @test length(original.grid.stringer_indices)==5
    @test original.xyz==MS.build_model(merge(p,Dict("box.stringer_pitch_end"=>.1))).xyz
    merge!(p,Dict("box.stringer_pitch_end"=>.08,"box.internal_spars"=>"2,4"))
    for mode in ("beam","shell")
        p["stringers.model"]=mode
        q=mktempdir() do dir
            file=joinpath(dir,"box.toml")
            write(file,MS.params_to_toml(p))
            first(MS.normalize_params(MS.read_input(file)))
        end
        m=MS.build_model(q)
        g=m.grid
        @test all(last,m.checks)
        @test MS.internal_spar_ids(g)==[2,4]
        @test MS.internal_spar_columns(g)==g.stringer_indices[[2,4]]
        for j in 0:MS.nj(g), k in (0,g.nh)
            xs=[MS.grid_point(g,i,j,k)[1] for i in g.stringer_indices]
            @test all(isapprox.(diff(xs),.1-.02*g.etas[j+1]/.8;atol=1e-10))
            @test xs[3]≈MS.section_point(g.wing,0.,.5,0.)[1]
        end
        n(base)=sum((length(gr.eids) for gr in m.groups if MS.component_base_pid(gr.pid)==base);init=0)
        @test n(MS.PID_SPAR_WEB)==4*MS.nj(g)*g.nh
        @test n(MS.PID_SPAR_CAP)==8*MS.nj(g)
        for part in ("internal_web","internal_upper_cap","internal_lower_cap")
            for bay in 1:length(g.ribs)-1
                pid=MS.component_table_pid(q,part,bay,0)
                @test any(gr->gr.pid==pid,m.groups)
                @test MS.component_table_part(pid)==part
            end
        end
        sizes=deepcopy(q)
        sizes["properties.components"]=[Dict("key"=>"internal_web:1","thickness"=>.0025),
            Dict("key"=>"internal_upper_cap:1","side"=>.026)]
        MS.validate_minimum_gauges(sizes)
        @test MS.nominal_shell_thickness(sizes,21000001)==.0025
        @test MS.nominal_shell_thickness(sizes,17000001)==q["properties.t_spar_web"]
        @test MS.nominal_shell_thickness(sizes,21000002)==q["properties.t_spar_web"]
        @test n(MS.PID_STRINGER)==(mode=="shell" ? 0 : 6*MS.nj(g))
        layout=MS.stiffened_panel_layout(g)
        @test Set(x.stringer for x in layout.panels)==Set([1,3,5])
        @test count(row->row["internal_spar"],MS.physical_annotations(m)["stringers"])==4
        rf=MS.component_buckling_payload(m)
        for key in ("web_panels","columns")
            rows=filter(r->startswith(r["part"],"internal_"),rf[key])
            @test length(rows)==(length(g.ribs)-1)*(key=="columns" ? 4 : 2)
            @test all(r->r["applicable"] && r["status"]=="ready",rows)
            @test allunique(r["key"] for r in rows)
        end
        for rows in (MS.skin_buckling_payload(m),MS.stringer_euler_payload(m))
            @test !isempty(rows)
            @test isempty([r["reason"] for r in rows if r["status"]!="ready"])
        end
        plan=MS.solidcraft_geometry(q;include_structure=true,mirror=false,deflected=false)
        @test count(b->b["group"]=="Spar webs",plan["bodies"])==4*(length(g.ribs)-1)
        @test count(b->b["group"]=="Spar caps",plan["bodies"])==8
        body=first(b for b in plan["bodies"] if b["group"]=="Stringers")
        saved=deepcopy(body)
        retry=MS.solidcraft_local_cap_commands(body,MS.solidcraft_alternate_cap_commands(body))
        shift=only(c for c in retry if c["command"]=="solid.move")["params"]["translate"]
        origins(cmds)=[c["params"]["plane"]["origin"] for c in cmds if c["command"]=="sketch.create"]
        @test all(a.+shift≈b for (a,b) in zip(origins(retry),origins(body["commands"])))
        @test body==saved
        mktempdir() do dir
            MS.write_reference(m,joinpath(dir,"multi.bdf"))
        end
    end
    angled=merge(p,Dict("ribs.masters"=>[Dict("eta"=>.4,"mode"=>"rear_spar_angle","angle"=>85.,"pitch"=>.4)]))
    @test all(last,MS.build_model(first(MS.normalize_params(angled))).checks)
    all_spars=MS.build_model(merge(p,Dict("box.internal_spars"=>"1-5")))
    @test all(last,all_spars.checks)
    @test isempty(MS.stiffened_panel_layout(all_spars.grid).panels)
    @test MS.internal_spar_numbers(Dict("box.internal_spars"=>"1,3-5"))==[1,3,4,5]
    for changes in (Dict("box.stringer_pitch_end"=>-.1),Dict("box.internal_spars"=>"6"),
                    Dict("box.internal_spars"=>"0"),Dict("box.internal_spars"=>"1","box.stringer_pitch_end"=>.2))
        @test_throws ArgumentError MS.build_model(merge(p,changes))
    end
end
