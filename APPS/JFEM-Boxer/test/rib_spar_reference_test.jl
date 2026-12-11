# The angle of a rib can be measured at the front spar or at the rear spar, for master ribs and for
# leading-edge ribs alike. The expected angles are worked out by hand on a rectangular wing whose spars
# have one kink each; test/rib_spar_reference_test.cjs checks the editor against the same numbers.
#   julia --project=. APPS/JFEM-Boxer/test/rib_spar_reference_test.jl
using Test, TOML, LinearAlgebra
include(joinpath(@__DIR__, "..", "src", "WingFEGen.jl"))
const W=WingFEGen
# Semispan 2 m, chord 1 m. Front spar at 0.20c, moved aft by 0.04c at mid span; rear spar at 0.55c,
# moved forward by 0.05c at mid span. One metre of span per spar segment.
base=merge(W.default_params(),Dict{String,Any}(
    "planform.area"=>4.,"planform.aspect_ratio"=>4.,"planform.taper_ratio"=>1.,
    "planform.sweep"=>0.,"planform.dihedral"=>0.,"planform.twist_tip"=>0.,
    "box.end_eta"=>1.,"box.front_spar_xc"=>.2,"box.rear_spar_xc"=>.55,"box.rib_pitch"=>.5,"box.stringer_pitch"=>.15,
    "mesh.elements_between_ribs"=>1,"mesh.elements_between_stringers"=>1,
    "box.front_spar_points"=>[Dict{String,Any}("eta"=>.5,"dxc"=>.04,"point_id"=>"front_mid")],
    "box.rear_spar_points"=>[Dict{String,Any}("eta"=>.5,"dxc"=>-.05)],
    "leading_edge.enabled"=>false,"aero.enabled"=>false,"fuel.enabled"=>false,"loads.cases"=>Any[]))
master(eta,mode,angle;extra...)=Dict{String,Any}("eta"=>eta,"mode"=>mode,"angle"=>angle,"pitch"=>.5,(String(k)=>v for (k,v) in extra)...)
delta(rows)=rad2deg(W.build_model(merge(base,Dict{String,Any}("ribs.masters"=>Any[rows])),).grid.rib_layout.deltas[2])
front_in,front_out,rear_in,rear_out=atand(.04),-atand(.04),-atand(.05),atand(.05)

@testset "Rib angle measured at the front or at the rear spar" begin
    @testset "Master ribs" begin
        # 90 degrees is perpendicular to the segment of the chosen spar.
        @test delta(master(.25,"front_spar_angle",90.))≈front_in atol=1e-9
        @test delta(master(.75,"front_spar_angle",90.))≈front_out atol=1e-9
        @test delta(master(.25,"rear_spar_angle",90.))≈rear_in atol=1e-9
        @test delta(master(.75,"rear_spar_angle",90.))≈rear_out atol=1e-9
        # The angle turns the rib about its rear anchor, whatever the reference.
        @test delta(master(.25,"front_spar_angle",80.))≈front_in+10 atol=1e-9
        @test delta(master(.25,"rear_spar_angle",80.))≈rear_in+10 atol=1e-9
        # Near the front kink the segment that the rib meets decides: just inboard, the inboard one.
        @test delta(master(.49,"front_spar_angle",90.))≈front_in atol=1e-9
        @test delta(master(.52,"front_spar_angle",90.))≈front_out atol=1e-9
        # Between both directions no segment is met; the nearer segment end is used.
        @test delta(master(.502,"front_spar_angle",90.))≈front_out atol=1e-9
        @test delta(master(.498,"front_spar_angle",90.))≈front_in atol=1e-9
        # The rib really arrives at the front spar at the stated angle.
        m=W.build_model(merge(base,Dict{String,Any}("ribs.masters"=>Any[master(.25,"front_spar_angle",75.)])))
        layout=m.grid.rib_layout;d=(-cos(layout.deltas[2]),sin(layout.deltas[2]))
        t=layout.arc.front_points[2].-layout.arc.front_points[1];t=(t[1],t[2])./hypot(t[1],t[2])
        @test acosd(clamp(dot(collect(t),collect(d)),-1,1))≈75 atol=1e-9
        # Parallel spars: both references give the same rib.
        straight=merge(base,Dict{String,Any}("box.front_spar_points"=>Any[],"box.rear_spar_points"=>Any[]))
        a=W.build_model(merge(straight,Dict{String,Any}("ribs.masters"=>Any[master(.4,"front_spar_angle",82.)])))
        b=W.build_model(merge(straight,Dict{String,Any}("ribs.masters"=>Any[master(.4,"rear_spar_angle",82.)])))
        @test a.grid.rib_layout.deltas≈b.grid.rib_layout.deltas atol=1e-12
        @test a.xyz≈b.xyz atol=1e-10
        # A rib that would point aft or along the span is refused, with either reference.
        @test_throws ArgumentError W.build_model(merge(base,Dict{String,Any}("ribs.masters"=>Any[master(.25,"front_spar_angle",1.)])))
        @test_throws ArgumentError W.normalize_rib_tables([master(.25,"spar_angle",90.)],"ribs.masters";end_eta=1.)
    end
    @testset "Master linked to a front-spar point" begin
        linked=merge(base,Dict{String,Any}("ribs.masters"=>Any[master(.3,"front_spar_angle",80.;spar_link=Dict("edge"=>"front","point_id"=>"front_mid"))]))
        n,_=W.normalize_params(linked);eta=n["ribs.masters"][1]["eta"]
        m=W.build_model(linked);layout=m.grid.rib_layout
        @test layout.master_etas[2]≈eta atol=1e-12
        @test rad2deg(layout.deltas[2])≈front_in+10 atol=1e-9
        # The rib from its rear anchor passes through the linked front point.
        rear=layout.arc.point(eta);front=layout.arc.front_points[2];d=(-cos(layout.deltas[2]),sin(layout.deltas[2]))
        @test abs((front[1]-rear[1])*d[2]-(front[2]-rear[2])*d[1])<1e-10
        restored,_=W.normalize_params(W.flatten_toml(TOML.parse(W.params_to_toml(n))))
        @test restored["ribs.masters"][1]["mode"]=="front_spar_angle"
        @test restored["ribs.masters"][1]["eta"]≈eta atol=1e-12
    end
    @testset "Leading-edge ribs" begin
        le=merge(base,Dict{String,Any}("leading_edge.enabled"=>true,"leading_edge.start_rib"=>2,"leading_edge.end_rib"=>4,
            "leading_edge.chord_elements"=>3,"leading_edge.rib_angle"=>90.))
        records(p)=Dict(r["rib"]=>r for r in W.build_model(p).le_rib_metadata)
        rear=records(merge(le,Dict{String,Any}("leading_edge.rib_orientation"=>"rear_spar_angle")))
        front=records(merge(le,Dict{String,Any}("leading_edge.rib_orientation"=>"front_spar_angle")))
        for rib in (2,3,4)
            @test !rear[rib]["fallback"]
            @test rear[rib]["reference_spar"]=="rear"&&front[rib]["reference_spar"]=="front"
            @test abs(dot(rear[rib]["reference_tangent"],rear[rib]["plane_direction"]))<1e-12
            @test rear[rib]["reference_eta"]≈(rib-1)/4
        end
        @test rear[2]["reference_segment_eta"]==[0.,.5]
        @test rear[4]["reference_segment_eta"]==[.5,1.]
        @test rear[2]["reference_tangent"]≈[-.05,1.,0.]./hypot(.05,1.)
        @test norm(rear[2]["plane_direction"]-front[2]["plane_direction"])>.05
        # At the rear kink the kink side chooses the segment, as it does at a front kink.
        outboard=records(merge(le,Dict{String,Any}("leading_edge.rib_orientation"=>"rear_spar_angle","leading_edge.rib_kink_side"=>"outboard")))
        @test rear[3]["reference_segment_eta"]==[0.,.5]
        @test outboard[3]["reference_segment_eta"]==[.5,1.]
        # One rib can take the rear spar while the others keep the front spar, and it survives a TOML round trip.
        custom=merge(le,Dict{String,Any}("leading_edge.rib_orientation"=>"front_spar_angle",
            "leading_edge.rib_orientations"=>Any[Dict{String,Any}("rib"=>2,"mode"=>"rear_spar_angle","angle"=>90.)]))
        restored=first(W.normalize_params(W.flatten_toml(TOML.parse(W.params_to_toml(custom)))))
        @test restored["leading_edge.rib_orientations"][1]["mode"]=="rear_spar_angle"
        mixed=records(restored)
        @test mixed[2]["plane_direction"]≈rear[2]["plane_direction"]
        @test mixed[4]["plane_direction"]≈front[4]["plane_direction"]
        @test_throws ArgumentError W.normalize_params(merge(le,Dict{String,Any}("leading_edge.rib_orientation"=>"spar_angle")))
    end
end
