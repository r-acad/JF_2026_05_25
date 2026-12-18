using Test, WingFEGen
const W=WingFEGen
@testset "Structural span refinement follows physical bays" begin
    raw=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>8.,"planform.aspect_ratio"=>8.,"planform.taper_ratio"=>1.,
        "planform.sweep"=>0.,"planform.dihedral"=>0.,"planform.twist_tip"=>0.,
        "airfoil.root"=>"NACA0012","airfoil.tip"=>"NACA0012","airfoil.n_points"=>21,
        "box.end_eta"=>1.,"box.rib_pitch"=>.5,"box.stringer_pitch"=>.15,
        "mesh.elements_between_ribs"=>2,"mesh.elements_between_stringers"=>2,
        "mesh.elements_spar_height"=>2,"mesh.aero_chord_points"=>9,
        "fuel.enabled"=>false,"loads.cases"=>Any[],"loads.method"=>"analytic",
        "leading_edge.enabled"=>false))
    delete!(raw,"mesh.span_refinement")
    p,issues=W.normalize_params(raw)
    @test isempty(issues)
    @test p["mesh.span_refinement"]==""
    original=W.build_model(p)
    g=original.grid
    @test diff(g.ribs)==fill(2,8)
    config(v)=merge(deepcopy(raw),Dict("mesh.span_refinement"=>v))
    for value in ("0=3","9=4","2=1","2=0","2=-3","1-3=3,3=4","3=2,3=2",
                  "4-2=4","3=4,","5=2.2","2..4=6","1=1001","1=2=3",
                  "88888888888888888888888888=3","4=","5:4",true,3)
        @test_throws ArgumentError W.normalize_params(config(value))
    end
    for value in ("","  ","1-8=2")
        padding=first(W.normalize_params(config(value)))
        @test W.span_stations(W.make_wing(padding),padding)==(g.etas,g.ribs,8)
    end
    q=first(W.normalize_params(config(" 2 - 3 = 4,  7 = 8 ")))
    m=W.build_model(q)
    h=m.grid
    @test diff(h.ribs)==[2,4,4,2,2,2,8,2]
    @test h.etas[h.ribs.+1]==g.etas[g.ribs.+1]
    @test all(t->t in h.etas,g.etas)
    @test length(m.node_ids)>length(original.node_ids)
    @test length(m.rbe3)==length(original.rbe3)
    @test W.panel_layout_token(g,W.stiffened_panel_layout(g))==W.panel_layout_token(h,W.stiffened_panel_layout(h))
    @test Set(gr.pid for gr in m.groups)==Set(gr.pid for gr in original.groups)
    @test W.weights_payload(m)["totals"]["structure_mass_kg"]≈W.weights_payload(original)["totals"]["structure_mass_kg"] rtol=1e-10
    @test W.normalize_params(q)[1]["mesh.span_refinement"]==q["mesh.span_refinement"]
end
