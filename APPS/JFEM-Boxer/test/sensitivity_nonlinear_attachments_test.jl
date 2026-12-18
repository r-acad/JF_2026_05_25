# From the shared project root, provide an empty output directory for the deck.
# julia --project=. APPS/JFEM-Boxer/test/sensitivity_nonlinear_attachments_test.jl OUTPUT_DIR
module NonlinearAttachmentTests
using LinearAlgebra, Test
import OpenJFEM as N
import WingFEGen as W

function attached_wing()
    p=merge(W.default_params(),Dict{String,Any}(
        "planform.area"=>2.,"planform.aspect_ratio"=>2.,"planform.taper_ratio"=>1.,
        "planform.sweep"=>0.,"planform.dihedral"=>0.,"planform.twist_tip"=>0.,
        "airfoil.root"=>"NACA0012","airfoil.tip"=>"NACA0012","box.end_eta"=>1.,
        "box.rib_pitch"=>.25,"box.stringer_pitch"=>.2,"mesh.elements_between_ribs"=>1,
        "mesh.elements_spar_height"=>2,"mesh.aero_chord_points"=>9,"airfoil.n_points"=>31,
        "loads.method"=>"analytic","loads.lift_total"=>700.,"loads.torque_y"=>12.,
        "loads.structure_inertia"=>true,"loads.follower_forces"=>false,"fuel.enabled"=>false,
        "loads.cases"=>Any[],"leading_edge.enabled"=>false,"output.solution"=>"106",
        "nonlinear.load_steps"=>3,"nonlinear.max_iterations"=>80,
        "nonlinear.displacement_tolerance"=>1e-10,"nonlinear.residual_tolerance"=>1e-10))
    p["movable_surfaces.items"]=[Dict("name"=>"Aileron","kind"=>"aileron","edge"=>"trailing",
        "eta_start"=>.1,"eta_end"=>.9,"hinge_start"=>.7,"hinge_end"=>.7,"front_spar_start"=>.78,
        "front_spar_end"=>.78,"hinge_z_start"=>0.,"hinge_z_end"=>0.,"deflection"=>0.,"color"=>"#29b6d1")]
    p["movable_structure.surfaces"]=[merge(W.MOVABLE_STRUCTURE_DEFAULTS,
        Dict("surface"=>"Aileron","span_bays"=>3,"span_elements"=>1,"chord_elements"=>2,"height_elements"=>2))]
    p["movable_structure.attachments"]=[merge(W.MOVABLE_ATTACHMENT_DEFAULTS,Dict("surface"=>"Aileron",
        "eta"=>eta,"fitting"=>"shell_lugs","actuator"=>true,"box_lateral_stay"=>true,
        "movable_lateral_stay"=>true,"stay_model"=>"tube")) for eta in (.25,.75)]
    p["engines.items"]=[Dict{String,Any}("name"=>"Test engine","mass"=>17.,"length"=>.45,
        "x"=>.05,"y"=>.47,"z"=>-.15,"mount_model"=>"elastic","mount_mass_kg"=>.75,
        "front_rib"=>3,"aft_rib"=>3,"aft_xc"=>.4,"aft_cap_length_m"=>.1)]
    params,issues=W.normalize_params(p)
    @test isempty(issues)
    W.build_model(params)
end

function check_registration(model,wing,objective)
    validate(m)=W.sensitivity_nonlinear_supported_model(N,m,objective,wing)
    members=validate(model)
    @test length(members.rods)==4
    @test length(members.beams)==2
    @test_throws ArgumentError W.sensitivity_nonlinear_supported_model(N,model,objective)
    r=string(first(members.rods));b=string(first(members.beams))
    bad=deepcopy(model);delete!(bad["CRODs"],r)
    @test_throws ArgumentError validate(bad)
    bad=deepcopy(model);bad["PRODs"][string(bad["CRODs"][r]["PID"])]["J"]=1e-7
    @test_throws ArgumentError validate(bad)
    bad=deepcopy(model);bad["CBARs"][b]["PA"]=6
    @test_throws ArgumentError validate(bad)
    bad=deepcopy(model);bad["CBARs"]["999999"]=bad["CBARs"][b]
    @test_throws ArgumentError validate(bad)
    bad=deepcopy(model);bad["CRODs"][r]["GA"]=bad["CRODs"][r]["GB"]
    @test_throws ArgumentError validate(bad)
end

function check_direction(ctx)
    # Differentiate the primal native geometric residual alone. Including K
    # on both sides could mask a missing prestress contribution.
    op=ctx.op
    function residual(u)
        expanded=W.sensitivity_expand_state(op,op.free,u)
        G=N.Solver.assemble_geometric_stiffness(op.model,op.id_map,op.X,op.node_R,op.ndof,
            expanded,op.snorm_normals,op.rbe3_map)
        ctx.coefficient*(G*W.sensitivity_independent_state(op,u))[op.free]
    end
    v=sin.(0.313 .* op.free) .+ cos.(0.027 .* op.free)
    h=1e-3*norm(ctx.u)/norm(v)
    fd=(residual(ctx.u+h*v)-residual(ctx.u-h*v))/(2h)
    exact=(ctx.A-op.K[op.free,op.free])*v
    rel=norm(fd-exact)/norm(fd)
    println("SOL106 geometric residual directional error ",rel)
    @test rel<1e-6
end

function run_case(out)
    mkpath(out)
    BLAS.set_num_threads(1)
    @testset "SOL106 fixed tube and engine prestress" begin
        wing=attached_wing()
        path=joinpath(out,"attached.bdf")
        open(path,"w") do io
            W.write_deck(IOContext(io,:full_precision=>true),wing)
        end
        objective=Dict("type"=>"displacement","node_id"=>wing.node_ids[only(W.engine_records(wing))["cg_node"]],"component"=>"z")
        model=N.bdf_to_model(path)
        check_registration(model,wing,objective)
        forward=N.solve_model(model)
        ctx=W.sensitivity_nonlinear_context(N,forward,wing,objective;context_only=true)
        @test ctx.diagnostics["nonlinear_method"]=="legacy_geometric"
        @test ctx.diagnostics["forward_replay_residual"]<1e-8
        @test ctx.diagnostics["geometric_replay_relative_error"]<2e-9
        check_direction(ctx)
    end
end

run_case(abspath(only(ARGS)))
end
