# main.jl — JFEM entry point
#
# Three-stage architecture:
#   Stage 1: bdf_to_model(filename)           -> model Dict (JSON-serializable)
#   Stage 2: solve_model(model)               -> results Dict
#   Stage 3: export_results(results, ...)     -> writes JFEM binary by default
#                                                with JSON/VTK/HDF5 available on request
#
# The old monolithic main(filename) is preserved as a convenience wrapper
# that runs all three stages sequentially.

using JSON

_jfem_modules_preloaded =
    isdefined(@__MODULE__, :FEM) &&
    isdefined(@__MODULE__, :ReferenceParser) &&
    isdefined(@__MODULE__, :Solver) &&
    isdefined(@__MODULE__, :solve_model)

println(_jfem_modules_preloaded ? ">>> Reusing Loaded Modules..." : ">>> Loading Modules...")

include("jfem_bootstrap.jl")

# ============================================================================
# Convenience entry point: BDF file → solve → export (backward compatible)
# ============================================================================

function main(filename::String;
              output_dir::Union{String,Nothing}=nothing,
              export_model_json::Bool=false,
              export_card_inventory::Bool=false,
              export_json::Bool=false,
              export_vtk::Bool=false,
              export_hdf5::Bool=false,
              compact_buckling::Bool=false,
              export_element_energy::Bool=false,
              export_energy_density::Bool=false,
              export_jfem_binary::Bool=true,
              export_report::Bool=true)
    if !isfile(filename)
        throw(ArgumentError("File not found: $filename"))
    end

    script_dir = @__DIR__
    if isnothing(output_dir)
        output_dir = joinpath(script_dir, "..", "output")
    end
    _export_ensure_dir!(output_dir)

    # --- Stage 1: BDF → Model Dict ---
    # Parse BDF once, build model, and export card inventory
    phases = Dict{String,Any}()
    input_format=input_file_format(filename)
    cards, cc = _pipeline_measure!(phases, "parse") do
        if input_format===:abaqus
            println(">>> Reading Abaqus input: $filename")
            return abaqus_read_input(filename), nothing
        end
        println(">>> Reading BDF file: $filename")
        lines = readlines(filename)
        lines = ReferenceParser.resolve_includes(lines, dirname(abspath(filename)))
        println(">>> Checking format...")
        lines = ReferenceParser.convert_mystran_to_reference(lines)
        println(">>> Parsing Bulk Data...")
        cc, bulk = ReferenceParser.read_bulk_and_case(lines)
        cards = ReferenceParser.process_cards(bulk)
        if export_card_inventory
            _pipeline_detail_measure!("card_inventory","Write card inventory";category="export") do
                _ensure_export_extensions!()
                Base.invokelatest(getfield(@__MODULE__, :export_card_inventory), cards, output_dir, filename)
            end
        end
        cards, cc
    end
    t_parse = phases["parse"]["wall_seconds"]

    model = _pipeline_measure!(phases, "build_model") do
        println(">>> Constructing Model Data...")
        if input_format===:abaqus
            native=abaqus_to_model(cards)
            if export_card_inventory
                inventory_path=joinpath(output_dir,replace(basename(filename),r"(?i)\.inp(?:\.gz)?$"=>"")*".INPUT_INVENTORY.JSON")
                _ensure_export_extensions!()
                Base.invokelatest(_export_write_json,inventory_path,get(native,"abaqus_import",Dict()))
            end
            return native
        end
        model = build_model(cards, cc)
        resolve_nested_coords!(model)
        transform_geometry!(model)
        model
    end
    t_build = phases["build_model"]["wall_seconds"]
    # The native model owns the interpreted data. Release parser token tables
    # before large sparse assembly/factorization; closures otherwise retain
    # these full-deck tables until main returns.
    cards = nothing
    cc = nothing
    _apply_sol105_output_overrides!(model; compact_buckling,
        export_element_energy, export_energy_density)

    # Optionally write the model dict as JSON (e.g. test.bdf → test.bdf.json)
    if export_model_json
        _pipeline_measure!(phases, "model_export") do
            json_path = filename * ".json"
            println(">>> Exporting model JSON: $json_path")
            Base.invokelatest(_export_write_json, json_path, model, 2)
            println(">>> Model JSON exported: $json_path")
        end
    end

    # --- Stage 2: Solve ---
    # Binary/VTK/HDF5/report exporters use the native mode matrix. Construct
    # millions of per-GRID dictionaries only for self-contained JSON output.
    # With binary plus JSON, metadata references the already stored vectors.
    # Direct solve_model callers retain the historical public-list default.
    model["_sol103_store_public_mode_shapes"] = export_json && !export_jfem_binary
    solution=get(model,"SOL",get(get(model,"CASE_CONTROL",Dict()),"SOL",101))
    results = _pipeline_measure!(phases, "solve";solution) do
        solve_model(model)
    end
    t_solve = phases["solve"]["wall_seconds"]

    # --- Stage 3: Export ---
    # Run the non-report exporters first so we can measure their wall time
    # and include it in the markdown report, then write the report itself.
    _pipeline_measure!(phases, "export") do
        export_results(results, filename, output_dir;
            export_json=export_json,
            export_vtk=export_vtk,
            export_hdf5=export_hdf5,
            export_jfem_binary=export_jfem_binary,
            export_report=false)
    end
    t_export = phases["export"]["wall_seconds"]

    pipeline_timings = Dict{String,Any}(
        "parse"       => t_parse,
        "build_model" => t_build,
        "solve"       => t_solve,
        "export"      => t_export,
    )
    if export_report
        _pipeline_measure!(phases, "report") do
            Base.invokelatest(export_markdown_report, results, filename, output_dir; timings=_pipeline_timing_payload(phases))
        end
    end

    # --- Adjoint sensitivity (optional) ---
    adjoint_config = joinpath(dirname(abspath(filename)), "adjoint_config.json")
    if isfile(adjoint_config)
        _pipeline_measure!(phases, "adjoint") do
            sol = get(results, "sol_type", 0)
            base_name = splitext(basename(filename))[1]
            adj_output = joinpath(output_dir, base_name * ".ADJOINT.JSON")
            if sol == 101
                println(">>> Found adjoint_config.json — running adjoint sensitivity analysis (SOL 101)")
                adj_results = solve_adjoint(results, adjoint_config)
                _pipeline_detail_measure!("adjoint_export", "Write adjoint results"; category="export") do
                    export_adjoint_json(adj_results, adj_output)
                end
                println(">>> Adjoint results written to: $adj_output")
            elseif sol == 105
                println(">>> Found adjoint_config.json — running buckling sensitivity analysis (SOL 105)")
                adj_results = solve_adjoint_buckling(results, adjoint_config)
                _pipeline_detail_measure!("adjoint_export", "Write adjoint results"; category="export") do
                    export_adjoint_json(adj_results, adj_output)
                end
                println(">>> Buckling adjoint results written to: $adj_output")
            end
        end
    end

    timing_payload = _pipeline_timing_payload(phases)
    timing_path = joinpath(output_dir, splitext(basename(filename))[1] * ".TIMINGS.JSON")
    Base.invokelatest(_export_write_json, timing_path, timing_payload, 2)
    # Machine-readable log record also survives clients with bounded log tails.
    println("[JFEM_TIMINGS] " * JSON.json(timing_payload))
    flush(stdout)
    return results
end

# ============================================================================
# CLI entry point
# ============================================================================

function _main_cli(args=ARGS)
    usage = "usage: main.jl <model.bdf> [output_dir] [--export-model-json]"
    if isempty(args) || any(a -> a in ("-h", "--help"), args)
        println(usage)
        return isempty(args) ? 1 : 0
    end
    positional = filter(a -> !startswith(a, "--"), args)
    flags = filter(a -> startswith(a, "--"), args)
    all(==("--export-model-json"), flags) || throw(ArgumentError("Unknown option. $usage"))
    1 <= length(positional) <= 2 || throw(ArgumentError(usage))
    target_file = abspath(positional[1])
    out_dir = length(positional) == 2 ? abspath(positional[2]) : nothing
    main(target_file; output_dir=out_dir, export_model_json="--export-model-json" in flags)
    return 0
end

if normpath(abspath(PROGRAM_FILE)) == normpath(@__FILE__)
    exit(_main_cli())
end
