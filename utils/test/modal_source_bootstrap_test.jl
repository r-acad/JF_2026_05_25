using Test

@testset "SOL103 as the first solve through the lean source loader" begin
    # A fresh process prevents imports from OpenJFEM, main.jl or an earlier
    # test from masking missing dependencies of the solver-only entry point.
    root = normpath(joinpath(@__DIR__, "..", ".."))
    executable = joinpath(Sys.BINDIR, Base.julia_exename())
    bootstrap = joinpath(root, "src", "jfem_solver_bootstrap.jl")
    deck = joinpath(root, "utils", "examples", "precompile", "sol103_quad_modes.bdf")
    check = """
        include(ARGS[1])
        result = solve_model(bdf_to_model(ARGS[2]))
        @assert result["sol_type"] == 103
        @assert length(result["frequencies"]) == 3
        @assert all(f -> isfinite(f) && f > 0, result["frequencies"])
        @assert length(result["modal_effective_mass"]) == 3
        @assert length(result["mode_shapes"]) == 3
    """
    cmd = `$executable --startup-file=no --project=$root --threads=1 --compile=min -O0 -e $check $bootstrap $deck`
    @test success(pipeline(addenv(cmd, "OPENBLAS_NUM_THREADS" => "1"), stdout=devnull))
end
