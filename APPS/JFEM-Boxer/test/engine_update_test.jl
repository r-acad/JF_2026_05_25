# julia --project=. APPS/JFEM-Boxer/test/engine_update_test.jl
using Test
include(joinpath(@__DIR__,"..","src","WingFEGen.jl"))
const W=WingFEGen

@testset "Engine changes reuse the wing and reproduce a freshly assembled deck" begin
    inputs=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>8.,"planform.aspect_ratio"=>8.,"planform.taper_ratio"=>.8,
        "airfoil.root"=>"NACA2412","airfoil.tip"=>"NACA2412","box.end_eta"=>.8,
        "box.rib_pitch"=>.75,"box.stringer_pitch"=>.24,"mesh.elements_between_ribs"=>1,
        "mesh.elements_between_stringers"=>1,"mesh.elements_spar_height"=>2,
        "airfoil.n_points"=>21,"mesh.aero_chord_points"=>11,"loads.method"=>"analytic",
        "loads.structure_inertia"=>true,"loads.fuel_accel_z"=>-1.,"loads.lift_total"=>100.,
        "fuel.enabled"=>false,"output.solution"=>"101","engines.items"=>Any[]))
    normalized(p)=first(W.normalize_params(deepcopy(p)))
    base=W.build_model(normalized(inputs))
    @test !isempty(base.fuel_rbe3)&&any(sp->sp.station<0,base.rbe3)
    mount_ribs=W.engine_structure_payload(base)["mount_ribs"]
    @test length(mount_ribs)==length(base.grid.ribs)
    function check_update(previous,p)
        old_xyz=copy(previous.xyz)
        updated=W.build_or_update_engines(previous,normalized(p))
        full=W.build_model(normalized(p))
        @test updated.grid===base.grid&&updated.groups===base.groups
        @test previous.xyz==old_xyz
        @test updated.xyz==full.xyz&&updated.node_keys==full.node_keys
        @test updated.aero_map==full.aero_map
        @test updated.checks==full.checks
        @test W.engine_structure_payload(updated)==W.engine_structure_payload(full)
        @test W.engine_connection_payload(updated)==W.engine_connection_payload(full)
        @test W.weights_payload(updated)==W.weights_payload(full)
        deck(m)=sprint(io->W.write_deck(IOContext(io,:full_precision=>true),m))
        @test split(deck(updated),"BEGIN BULK")[end]==split(deck(full),"BEGIN BULK")[end]
        updated
    end
    row=merge(W.ENGINE_DEFAULTS,Dict("y"=>1.7,"x"=>.3,"length"=>1.1))
    inputs["engines.items"]=[row]
    inputs["loads.engine_thrust"]=[Dict("engine"=>row["name"],"thrust_n"=>-123.)]
    first_engine=check_update(base,inputs)
    front,aft=only(W.engine_structure_payload(first_engine)["engines"])["mounts"]
    @test front["nodes"]==[mount_ribs[i]["upper"] for i in front["cap_ribs"]]
    @test (aft["rib_node"],aft["actual_xc"]) in mount_ribs[aft["rib"]]["candidates"]
    merge!(row,Dict("mass"=>1300.,"length"=>2.8,"aft_xc"=>.23,"aft_rib"=>2,"y"=>.1,"A"=>.015))
    moved=check_update(first_engine,inputs)
    push!(inputs["engines.items"],merge(row,Dict("name"=>"Outboard","y"=>2.6)))
    both=check_update(moved,inputs)
    inputs["engines.items"]=Any[]
    inputs["loads.engine_thrust"]=Any[]
    removed=check_update(both,inputs)
    check_update(removed,inputs) # follow-up solver deck after viewport synchronization
    inputs["mesh.elements_between_ribs"]=2
    @test !W.engine_mesh_compatible(both,normalized(inputs))
    @test !W.engine_mesh_compatible(removed,normalized(inputs))
end
