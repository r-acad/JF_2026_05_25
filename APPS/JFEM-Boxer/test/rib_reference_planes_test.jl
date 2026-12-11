using Test, LinearAlgebra, TOML, WingFEGen
const RP=WingFEGen

function rib_reference_fixture()
    p=RP.default_params()
    merge!(p,Dict{String,Any}("planform.area"=>48.,"planform.aspect_ratio"=>3.,
        "planform.taper_ratio"=>1.,"planform.sweep"=>0.,"planform.dihedral"=>0.,
        "planform.twist_tip"=>0.,"airfoil.root"=>"NACA0012","airfoil.tip"=>"NACA0012",
        "box.end_eta"=>.9,"box.rib_pitch"=>1.,"box.stringer_pitch"=>.8,
        "mesh.elements_between_ribs"=>2,"mesh.elements_between_stringers"=>2,
        "mesh.elements_spar_height"=>2,"box.front_spar_xc"=>.2,"box.rear_spar_xc"=>.8,
        "fuel.enabled"=>false,"leading_edge.enabled"=>false,
        "loads.cases"=>Any[],"ribs.masters"=>Any[]))
    return p
end

@testset "Rib reference persistence and legacy defaults" begin
    p=rib_reference_fixture()
    old=deepcopy(p);delete!(old,"ribs.plane");delete!(old,"ribs.chords_plane_angle")
    @test RP.canonical_study_parameters(old)
    restored,unknown=RP.restore_study_params(old)
    @test isempty(unknown)
    @test restored["ribs.plane"]=="vertical"
    @test restored["ribs.chords_plane_angle"]==0.
    @test first(RP.normalize_params(old))==first(RP.normalize_params(p))
    p["ribs.plane"]="normal_to_chords_plane";p["ribs.chords_plane_angle"]=8.
    p["ribs.masters"]=[Dict("eta"=>.45,"mode"=>"flight_direction","angle"=>90.,"pitch"=>1.,
        "plane"=>"normal_to_chords_plane","plane_angle"=>-3.)]
    roundtrip,_=RP.normalize_params(RP.flatten_toml(TOML.parse(RP.params_to_toml(p))))
    @test roundtrip["ribs.plane"]==p["ribs.plane"]
    @test roundtrip["ribs.chords_plane_angle"]==8.
    @test roundtrip["ribs.masters"][1]["plane_angle"]==-3.
    for bad in (89.,-89.,NaN,Inf,true)
        @test_throws ArgumentError RP.normalize_params(merge(p,Dict("ribs.chords_plane_angle"=>bad)))
        row=merge(p["ribs.masters"][1],Dict("plane_angle"=>bad))
        @test_throws ArgumentError RP.normalize_rib_tables([row],"ribs.masters")
    end
    @test_throws ArgumentError RP.normalize_params(merge(p,Dict("ribs.plane"=>"unknown")))
end

@testset "Global chords plane applies without masters and preserves closures" begin
    p=rib_reference_fixture();p["planform.dihedral"]=8.
    w=RP.make_wing(p);vertical=RP.physical_rib_layout(w,p)
    p["ribs.plane"]="normal_to_chords_plane";p["ribs.chords_plane_angle"]=8.
    layout=RP.physical_rib_layout(w,p)
    sheet=(0.,-sind(8.),cosd(8.))
    for row in layout.physical[2:end-1]
        plane=RP.main_rib_plane(w,layout,row.eta)
        @test collect(plane.normal)≈[0.,cosd(8.),sind(8.)] atol=1e-12
        @test abs(dot(plane.normal,sheet))<1e-12
    end
    for eta in (0.,p["box.end_eta"])
        @test RP.main_rib_plane(w,layout,eta).normal==(0.,1.,0.)
    end
    p["ribs.masters"]=[Dict("eta"=>.45,"mode"=>"flight_direction","angle"=>90.,"pitch"=>1.,"plane"=>"vertical")]
    overridden=RP.physical_rib_layout(w,p)
    @test collect(RP.main_rib_plane(w,overridden,.45).normal)≈[0.,1.,0.]
    @test 0<RP.main_rib_plane(w,overridden,.225).normal[3]<sind(8.)
    delete!(p["ribs.masters"][1],"plane")
    @test collect(RP.main_rib_plane(w,RP.physical_rib_layout(w,p),.45).normal)≈[0.,cosd(8.),sind(8.)]
    # A zero-inclination reference is precisely the legacy default geometry.
    p=rib_reference_fixture();legacy=RP.build_model(p)
    p["ribs.plane"]="normal_to_chords_plane";zero=RP.build_model(p)
    @test zero.xyz==legacy.xyz
    @test zero.spc==legacy.spc
    @test zero.node_keys==legacy.node_keys
end

@testset "Local tangent uses the true cambered mean surface" begin
    p=rib_reference_fixture()
    merge!(p,Dict("planform.taper_ratio"=>.8,"planform.dihedral"=>6.,"planform.twist_tip"=>-4.,
        "airfoil.root"=>"NACA2412","airfoil.tip"=>"NACA4415","ribs.plane"=>"normal_to_midplane"))
    p["loft.vertical_shift_stations"]=[Dict("eta"=>0.,"shift_percent"=>0.),Dict("eta"=>1.,"shift_percent"=>10.)]
    w=RP.make_wing(p);layout=RP.physical_rib_layout(w,p);e=.45;x=.8;h=2e-6
    mid(e,x)=(RP.upper_point(w,e,x).+RP.lower_point(w,e,x))./2
    dx=(mid(e,x+h).-mid(e,x))./h;de=(mid(e+h,x).-mid(e,x))./h
    expected=normalize(cross(collect(dx),collect(de)))
    sheet=RP.local_midplane_normal(w,e,x)
    @test collect(sheet)≈expected atol=2e-6
    @test abs(sheet[1])>.01 # camber/twist contribute to the local chord tangent
    plane=RP.main_rib_plane(w,layout,e)
    @test abs(dot(plane.normal,expected))<2e-6
    @test abs(dot(plane.normal,plane.direction))<1e-12
    @test norm(collect(plane.origin).-collect(mid(e,x)))<1e-12
end

@testset "Generated ribs, caps, skin nodes and selected supports share the plane" begin
    p=rib_reference_fixture()
    merge!(p,Dict("planform.dihedral"=>8.,"ribs.plane"=>"normal_to_chords_plane","ribs.chords_plane_angle"=>8.,
        "supports.mode"=>"custom","supports.items"=>[Dict("rib"=>2,"target"=>"front_upper","dofs"=>"123")]))
    m=RP.build_model(p);g=m.grid
    @test RP.oriented_ribs(g)
    for j in g.ribs,i in 0:RP.ni(g),k in 0:g.nh
        plane=RP.main_rib_plane(g,p,j);point=RP.grid_point(g,i,j,k)
        @test abs(dot(plane.normal,point.-plane.origin))<1e-8
    end
    @test length(m.spc)==1
    node=only(m.spc);point=m.xyz[3*node-2:3*node]
    selected=RP.main_rib_plane(g,p,g.ribs[2])
    @test abs(dot(selected.normal,point.-selected.origin))<1e-8
    @test m.node_keys[only(m.spc)][2]==g.ribs[2]
    payload=RP.rib_layout_payload(m)
    @test payload["default_plane_reference"]=="normal_to_chords_plane"
    @test payload["ribs"][2]["plane_normal"]≈collect(selected.normal)
end

@testset "Tilted rib at a sharp spar corner" begin
    p = merge(rib_reference_fixture(), Dict{String,Any}(
        "planform.area"=>4., "planform.aspect_ratio"=>4., "planform.dihedral"=>6.,
        "box.end_eta"=>1., "box.rib_pitch"=>.5, "box.stringer_pitch"=>.12,
        "box.front_spar_xc"=>.2, "box.rear_spar_xc"=>.55,
        "box.front_spar_points"=>[Dict("eta"=>.5,"dxc"=>.02)],
        "box.rear_spar_points"=>[Dict("eta"=>.5,"dxc"=>.02,"stringer_angle"=>0.)],
        "mesh.elements_spar_height"=>3,
        "ribs.masters"=>[Dict("eta"=>.5,"pitch"=>.5,"angle"=>90.,
                              "mode"=>"flight_direction","plane"=>"normal_to_midplane")]))
    for model in ("beam","shell")
        p["stringers.model"] = model
        p["properties.stringer_flange_width"] = .025
        m = RP.build_model(first(RP.normalize_params(p)))
        @test RP.all_checks_pass(m)
        grid = m.grid
        jr = only(j for j in grid.ribs if grid.etas[j+1] == .5)
        @test grid.lower_etas[end,jr+1] > .5 > grid.upper_etas[end,jr+1]
        # With three through-height cells the kink crosses the middle cell's
        # rib edge. Only one triangle on each side of each spar is needed.
        web_trias = [s for s in m.groups if s.kind == :tria && RP.component_base_pid(s.pid) == RP.PID_SPAR_WEB]
        @test sum(length(s.eids) for s in web_trias) == 4
        @test all(s -> s.kind != :tria || isempty(s.eids) || s in web_trias, m.groups)
        nodes(pid) = Set(id for s in m.groups if RP.component_base_pid(s.pid)==pid for id in s.conn)
        for i in (0,RP.ni(grid)), skin in (RP.PID_SKIN_UPPER,RP.PID_SKIN_LOWER)
            shared = intersect(nodes(skin), nodes(RP.PID_SPAR_WEB), nodes(RP.PID_SPAR_CAP))
            @test count(id -> m.node_keys[id][1]==i && abs(m.xyz[3id-1]/m.wing.semispan-.5)<1e-10, shared) == 1
        end
        eids = [eid for s in m.groups for eid in s.eids]
        @test allunique(eids)
    end
end

@testset "Smooth vertical-shift stations on inclined ribs" begin
    p = rib_reference_fixture()
    p["planform.dihedral"] = 6.
    p["ribs.plane"] = "normal_to_midplane"
    p["loft.vertical_shift_stations"] = [Dict("eta"=>e,"shift_percent"=>v) for (e,v) in ((.1,0.),(.45,2.),(.8,4.))]
    for method in ("cosine","linear")
        p["loft.vertical_shift_interpolation"] = method
        for model in ("beam","shell")
            p["stringers.model"] = model
            m = RP.build_model(p)
            @test RP.all_checks_pass(m)
            @test !(.45 in RP.loft_kink_etas(m.wing))
            # The linear schedule starts and ends inside the wing. Its slope
            # changes at both clamped ends. The cosine has zero end slopes.
            knots = [m.xyz[3id-1]/m.wing.semispan for (id,key) in enumerate(m.node_keys)
                     if key[1]==0 && key[3]<0]
            if method == "linear"
                @test all(e -> any(k -> abs(k-e)<1e-10, knots), (.1,.8))
                @test all(k -> min(abs(k-.1),abs(k-.8))<1e-10, knots)
            else
                @test .45 in m.grid.etas
                @test isempty(knots)
                @test all(s -> !endswith(s.name,"_KINKS"), m.groups)
            end
        end
    end
end
