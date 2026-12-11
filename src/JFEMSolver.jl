# JFEMSolver.jl — Clean solver API for JFEM
#
# Architecture:
#   Stage 1: bdf_to_model(filename) -> model::Dict        (BDF parsing + model building)
#   Stage 2: solve_model(model)     -> results::Dict       (pure computation, no file I/O)
#   Stage 3: caller writes output files from results Dict  (see Export.jl helpers)
#
# The model Dict IS the JSON data structure. It can be serialized with JSON.json()
# and deserialized with JSON.parse() for cross-language interop (Python, etc.).
#
# Usage from Julia:
#   model = bdf_to_model("path/to/file.bdf")
#   results = solve_model(model)
#   export_results(results, "output_name", "output/dir")
#
# Usage from Python (via JSON):
#   model_json = julia.bdf_to_model_json("path/to/file.bdf")
#   results_json = julia.solve_model_json(model_json)

using LinearAlgebra
using SparseArrays
using Printf
using Statistics
using JSON
using CodecZlib
include("BucklingOutput.jl")
include("card_inventory.jl")

"""Identify an Abaqus keyword input or a Reference bulk-data deck."""
function input_file_format(filename::AbstractString)
    lower=lowercase(filename)
    (endswith(lower,".inp") || endswith(lower,".inp.gz")) && return :abaqus
    open(filename,"r") do io
        for line in eachline(io)
            text=strip(replace(line,'\ufeff'=>""))
            (isempty(text)||startswith(text,"**")||startswith(text,"\$")) && continue
            return startswith(text,"*") ? :abaqus : :reference
        end
        :reference
    end
end

"""Read a solver model, detecting Abaqus `.inp`/`.inp.gz` and Reference input."""
function input_to_model(filename::AbstractString;kwargs...)
    input_file_format(filename)===:abaqus ? abaqus_to_model(filename;kwargs...) : bdf_to_model(String(filename);kwargs...)
end

function _require_import_analysis(model)
    info=get(model,"abaqus_import",nothing)
    if info isa AbstractDict && !get(info,"analysis_ready",false)
        throw(ArgumentError("This Abaqus input is a mesh without a complete supported analysis. Define materials, sections, constraints and an analysis step; Boxer Read Abaqus provides an explicit analysis setup for mesh-only files."))
    end
    nothing
end

# ============================================================================
# Stage 1: BDF → Model Dict
# ============================================================================

"""
    bdf_to_model(filename::String; export_json::Bool=false) -> Dict

Parse a Reference BDF file and return a self-contained model Dict.
This Dict can be serialized to JSON for cross-language interop.

If `export_json=true`, writes the model to `<filename>.json`
(e.g. `test.bdf` → `test.bdf.json`).
"""
function bdf_to_model(filename::String; export_json::Bool=false)
    if !isfile(filename)
        error("File not found: $filename")
    end

    println(">>> Reading BDF file: $filename")
    lines = readlines(filename)
    lines = ReferenceParser.resolve_includes(lines, dirname(abspath(filename)))

    println(">>> Checking format...")
    lines = ReferenceParser.convert_mystran_to_reference(lines)

    println(">>> Parsing Bulk Data...")
    cc, bulk = ReferenceParser.read_bulk_and_case(lines)
    cards = ReferenceParser.process_cards(bulk)

    # Report card inventory
    _report_card_inventory(cards)

    println(">>> Constructing Model Data...")
    model = build_model(cards, cc)
    resolve_nested_coords!(model)
    transform_geometry!(model)

    if export_json
        json_path = filename * ".json"
        println(">>> Exporting model JSON: $json_path")
        _ensure_export_extensions!()
        Base.invokelatest(_export_write_json, json_path, model, 2)
        println(">>> Model JSON exported: $json_path")
    end

    return model
end

"""
    bdf_to_model_json(filename::String) -> String

Parse a BDF file and return the model as a JSON string.
Convenience wrapper for cross-language interop.
"""
function bdf_to_model_json(filename::String)
    model = bdf_to_model(filename)
    return JSON.json(model)
end

"""
    json_to_model(json_path::String; export_json::Bool=false) -> Dict

Read a raw JSON model file (as produced by bdf_to_json.jl) and build a solver-ready model.
The JSON must contain only raw BDF card data — all derived quantities (CLT matrices,
section properties, material completion) are computed by this function.
"""
function json_to_model(json_path::String; export_json::Bool=false)
    if !isfile(json_path)
        error("JSON file not found: $json_path")
    end
    println(">>> Reading raw JSON model: $json_path")
    raw = JSON.parsefile(json_path)
    model = build_model_from_json(raw)

    if export_json
        out_path = json_path * ".model.json"
        println(">>> Exporting derived model JSON: $out_path")
        _ensure_export_extensions!()
        Base.invokelatest(_export_write_json, out_path, model, 2)
    end

    return model
end

@inline function _solver_entry_public_id(key, entry)
    if entry isa AbstractDict && haskey(entry, "ID")
        value = entry["ID"]
        parsed = tryparse(Int, string(value))
        parsed !== nothing && return parsed
    end
    parsed = tryparse(Int, string(key))
    parsed !== nothing && return parsed
    m = match(r"^-?\d+", string(key))
    m !== nothing && return parse(Int, m.match)
    return 0
end

@inline function _canonical_sol_type(sol_type)
    return sol_type in (63, 103) ? 103 : sol_type
end

@inline function _sol200_lite_lookup_by_id(entries)
    lookup = Dict{Int, Dict{String,Any}}()
    for entry in entries
        lookup[Int(entry["id"])] = entry
    end
    return lookup
end

@inline function _model_has_temperature_dependent_mat1(model)
    return !isempty(get(model, "MATT1s", Dict())) && !isempty(get(model, "TABLEM1s", Dict()))
end

function _with_active_temperature_material(model::Dict, temp_sid, f::Function)
    had_prior = haskey(model, "_active_temp_sid")
    prior = had_prior ? model["_active_temp_sid"] : nothing
    if isnothing(temp_sid)
        had_prior && delete!(model, "_active_temp_sid")
    else
        model["_active_temp_sid"] = Int(temp_sid)
    end
    try
        return f()
    finally
        if had_prior
            model["_active_temp_sid"] = prior
        elseif haskey(model, "_active_temp_sid")
            delete!(model, "_active_temp_sid")
        end
    end
end

# Julia's do-block syntax passes the callback as the first argument.
_with_active_temperature_material(f::Function, model::Dict, temp_sid) =
    _with_active_temperature_material(model, temp_sid, f)

@inline function _sol200_lite_numeric_equal(a, b)
    af = Float64(a)
    bf = Float64(b)
    return abs(af - bf) <= 1e-10 * max(1.0, abs(af), abs(bf))
end

function _sol200_lite_uniform_value(values, label; default=nothing)
    filtered = Any[v for v in values if !isnothing(v)]
    isempty(filtered) && return default
    ref = filtered[1]
    for v in filtered[2:end]
        if ref isa Number && v isa Number
            _sol200_lite_numeric_equal(ref, v) || error("SOL 200-lite route requires uniform $label across the supported design variables")
        else
            v == ref || error("SOL 200-lite route requires uniform $label across the supported design variables")
        end
    end
    return ref
end

function _sol200_lite_property_usage(model, kind::Symbol)
    usage = Dict{Int, Int}()
    if kind == :shell_thickness
        for (_, el) in get(model, "CSHELLs", Dict())
            pid = Int(get(el, "PID", 0))
            pid > 0 || continue
            usage[pid] = get(usage, pid, 0) + 1
        end
    elseif kind == :bar_area
        for element_set in ("CBARs", "CBEAMs")
            for (_, el) in get(model, element_set, Dict())
                pid = Int(get(el, "PID", 0))
                pid > 0 || continue
                usage[pid] = get(usage, pid, 0) + 1
            end
        end
    end
    return usage
end

function _sol200_lite_property_membership(model, kind::Symbol)
    membership = Dict{Int, Vector{Int}}()
    if kind == :shell_thickness
        for (key, el) in get(model, "CSHELLs", Dict())
            pid = Int(get(el, "PID", 0))
            pid > 0 || continue
            eid = _solver_entry_public_id(key, el)
            eid > 0 || continue
            push!(get!(membership, pid, Int[]), eid)
        end
    elseif kind == :bar_area
        for element_set in ("CBARs", "CBEAMs")
            for (key, el) in get(model, element_set, Dict())
                pid = Int(get(el, "PID", 0))
                pid > 0 || continue
                eid = _solver_entry_public_id(key, el)
                eid > 0 || continue
                push!(get!(membership, pid, Int[]), eid)
            end
        end
    end

    for eids in values(membership)
        sort!(eids)
        unique!(eids)
    end
    return membership
end

function _sol200_lite_apply_group_initial_value!(model, kind::Symbol, pid::Int, value)
    if kind == :shell_thickness
        haskey(get(model, "PSHELLs", Dict()), string(pid)) ||
            error("SOL 200-lite route could not find PSHELL $pid while applying DESVAR initialization")
        model["PSHELLs"][string(pid)]["T"] = Float64(value)
    elseif kind == :bar_area
        haskey(get(model, "PBARLs", Dict()), string(pid)) ||
            error("SOL 200-lite route could not find bar property $pid while applying DESVAR initialization")
        model["PBARLs"][string(pid)]["A"] = Float64(value)
    else
        error("SOL 200-lite route does not support initial-value application for sizing family $kind")
    end
    return nothing
end

function _sol200_lite_validate_mass_scope(model, kinds; fixed_static_components=false)
    if !isempty(get(model, "CRODs", Dict())) || !isempty(get(model, "CONRODs", Dict())) ||
       !isempty(get(model, "CSOLIDs", Dict())) || !isempty(get(model, "CONM1s", Dict())) ||
       (!fixed_static_components && !isempty(get(model, "CONM2s", Dict()))) || !isempty(get(model, "CMASS1s", Dict())) ||
       !isempty(get(model, "CMASS2s", Dict())) || !isempty(get(model, "PMASSs", Dict()))
        fixed_static_components && error("SOL 200-lite static sizing supports shells, bars and fixed CONM2s. The deck contains another mass or structural element family.")
        error("SOL 200-lite route currently supports shell/bar sizing decks without rods, solids, or concentrated mass contributions")
    end

    fixed_static_components && return nothing
    if !(:shell_thickness in kinds) && !isempty(get(model, "CSHELLs", Dict()))
        error("SOL 200-lite route requires shell elements to be included in the selected sizing families")
    end
    if !(:bar_area in kinds) && (!isempty(get(model, "CBARs", Dict())) || !isempty(get(model, "CBEAMs", Dict())))
        error("SOL 200-lite route requires CBAR/CBEAM elements to be included in the selected sizing families")
    end

    return nothing
end

function _sol200_lite_select_subcases!(model, objective::Symbol, opt::Dict{String,Any})
    cc = model["CASE_CONTROL"]
    subcases = get(cc, "SUBCASES", Dict{Int, Dict{String,Any}}())
    dessub = get(opt, "global_design_subcase_selector", nothing)

    if objective in (:min_compliance, :min_mass_static_response)
        selected_sid = if !isnothing(dessub)
            sid = Int(dessub)
            haskey(subcases, sid) || error("SOL 200-lite route could not find DESSUB subcase $sid")
            sid
        elseif length(subcases) == 1
            first(sort(collect(keys(subcases))))
        else
            error("SOL 200-lite static routing requires exactly one subcase or a global DESSUB selector")
        end

        cc["SUBCASES"] = Dict(selected_sid => deepcopy(subcases[selected_sid]))
        return selected_sid
    end

    if !isnothing(dessub)
        selected_sid = Int(dessub)
        haskey(subcases, selected_sid) || error("SOL 200-lite route could not find DESSUB subcase $selected_sid")
        sub = subcases[selected_sid]
        if haskey(sub, "STATSUB") && !isnothing(sub["STATSUB"])
            static_sid = Int(sub["STATSUB"])
            haskey(subcases, static_sid) || error("SOL 200-lite route could not find STATSUB=$static_sid for buckling design subcase $selected_sid")
            cc["SUBCASES"] = Dict(
                selected_sid => deepcopy(sub),
                static_sid => deepcopy(subcases[static_sid]),
            )
        end
        return selected_sid
    end

    return nothing
end

function _sol200_lite_static_response_spec(response::Dict{String,Any}; ks_rho::Float64=50.0)
    family = get(response, "candidate_response_family", nothing)
    if family == "compliance"
        return :compliance, Dict{String,Any}("type" => "compliance")
    elseif family == "displacement"
        grid = get(response, "atta", nothing)
        dof = get(response, "attb", nothing)
        isnothing(grid) && error("SOL 200-lite displacement routing requires DRESP1 ATTA to identify the grid")
        isnothing(dof) && error("SOL 200-lite displacement routing requires DRESP1 ATTB to identify the component")
        return :displacement, Dict{String,Any}(
            "type" => "displacement",
            "grid" => Int(grid),
            "dof" => Int(dof),
        )
    elseif family == "ks_displacement"
        grid = get(response, "atta", nothing)
        dof = get(response, "attb", nothing)
        isnothing(grid) && error("SOL 200-lite KS displacement routing requires DRESP1 ATTA to identify the first grid")
        isnothing(dof) && error("SOL 200-lite KS displacement routing requires DRESP1 ATTB to identify the component")
        grids = Int[Int(grid)]
        for raw in get(response, "atti", Any[])
            raw isa Number || continue
            push!(grids, Int(raw))
        end
        return :ks_displacement, Dict{String,Any}(
            "type" => "ks_displacement",
            "grids" => sort!(unique(grids)),
            "dof" => Int(dof),
            "rho" => ks_rho,
            "displacement_ref" => 1.0,
        )
    elseif family == "von_mises"
        eids = sort!(collect(_sol200_lite_stress_response_eids(response)))
        isempty(eids) && (eids = "all")
        return :ks_von_mises, Dict{String,Any}(
            "type" => "ks_von_mises",
            "eids" => eids,
            "surface" => "top",
            "rho" => ks_rho,
            "sigma_ref" => 1.0,
        )
    end
    response_id = get(response, "id", nothing)
    response_label = get(response, "label", nothing)
    error("SOL 200-lite static response route only supports compliance, displacement, KS displacement, or KS von-Mises constraints (DRESP1 $(response_id), label=$(response_label), family=$(family))")
end

@inline function _sol200_lite_has_only_pcomp_ply_relations(model::Dict)
    opt = get(model, "OPTIMIZATION", nothing)
    opt isa Dict{String,Any} || return false
    property_relations = get(opt, "property_relations", Any[])
    !isempty(property_relations) || return false
    return all(get(rel, "candidate_design_variable_family", nothing) in ("pcomp_ply_thickness", "pcomp_ply_angle") for rel in property_relations)
end

@inline function _sol200_lite_has_only_material_relations(model::Dict)
    opt = get(model, "OPTIMIZATION", nothing)
    opt isa Dict{String,Any} || return false
    isempty(get(opt, "property_relations", Any[])) || return false
    material_relations = get(opt, "material_relations", Any[])
    !isempty(material_relations) || return false
    return all(get(rel, "candidate_design_variable_family", nothing) in ("material_E", "material_G", "material_NU", "material_E1", "material_E2", "material_G12", "material_NU12", "material_RHO") for rel in material_relations)
end

_sol200_lite_has_only_mat1_material_relations(model::Dict) = _sol200_lite_has_only_material_relations(model)

function _sol200_lite_pcomp_ply_current_value(model::Dict, pid::Int, ply_idx::Int, dv_type::AbstractString)
    prop = get(get(model, "PSHELLs", Dict()), string(pid), nothing)
    prop isa AbstractDict || error("SOL 200-lite PCOMP ply route could not find PCOMP property $pid")
    uppercase(string(get(prop, "TYPE", ""))) == "PCOMP_CLT" ||
        error("SOL 200-lite PCOMP ply route requires PCOMP_CLT property $pid")
    ply_data = get(prop, "PLY_DATA", Any[])
    1 <= ply_idx <= length(ply_data) || error("SOL 200-lite PCOMP ply route requested ply $ply_idx on property $pid with $(length(ply_data)) plies")
    ply = ply_data[ply_idx]
    if dv_type == "pcomp_ply_thickness"
        return Float64(ply["z_top"] - ply["z_bot"])
    elseif dv_type == "pcomp_ply_angle"
        return Float64(get(ply, "theta", get(ply, "THETA", 0.0)))
    end
    error("SOL 200-lite PCOMP ply route does not support design variable type '$dv_type'")
end

function _sol200_lite_apply_pcomp_ply_initial!(model::Dict, pid::Int, ply_idx::Int, dv_type::AbstractString, value::Float64)
    current = _sol200_lite_pcomp_ply_current_value(model, pid, ply_idx, dv_type)
    delta = value - current
    abs(delta) <= 1e-12 * max(1.0, abs(value), abs(current)) && return nothing
    updated = _tacs_model_with_pcomp_ply_delta(model, pid, ply_idx, dv_type, delta)
    empty!(model)
    merge!(model, updated)
    return nothing
end

function _sol200_lite_pcomp_ply_design_variables(model::Dict, opt::Dict{String,Any})
    design_vars = _sol200_lite_lookup_by_id(get(opt, "design_variables", Any[]))
    optimizer_params = get(opt, "optimizer_params", Dict{String,Any}())
    default_move_limit_raw = get(optimizer_params, "DELX", nothing)
    default_move_limit =
        if isnothing(default_move_limit_raw)
            0.2
        else
            value = Float64(default_move_limit_raw)
            value > 0.0 || error("SOL 200-lite PCOMP ply route requires DOPTPRM DELX to be positive when provided")
            value
        end
    dvs = Dict{String,Any}[]
    relation_summaries = Dict{String,Any}[]
    for relation in get(opt, "property_relations", Any[])
        relation_id = Int(relation["id"])
        family = string(get(relation, "candidate_design_variable_family", ""))
        family in ("pcomp_ply_thickness", "pcomp_ply_angle") ||
            error("SOL 200-lite PCOMP ply route received non-ply relation $relation_id")
        uppercase(string(get(relation, "card_type", ""))) == "PCOMP" ||
            error("SOL 200-lite PCOMP ply route requires DVPREL1 type PCOMP for relation $relation_id")
        ply_idx_raw = get(relation, "ply_index", nothing)
        isnothing(ply_idx_raw) && error("SOL 200-lite PCOMP ply route could not infer ply index from relation $relation_id field $(get(relation, "field", "?"))")
        ply_idx = Int(ply_idx_raw)
        pid = Int(relation["property_id"])
        coeffs = get(relation, "coefficients", Any[])
        length(coeffs) == 1 || error("SOL 200-lite PCOMP ply route requires one DESVAR per DVPREL1 relation")
        coef = Float64(coeffs[1]["COEF"])
        _sol200_lite_numeric_equal(coef, 1.0) || error("SOL 200-lite PCOMP ply route requires unit DVPREL1 coefficients")
        _sol200_lite_numeric_equal(get(relation, "offset", 0.0), 0.0) || error("SOL 200-lite PCOMP ply route requires zero DVPREL1 offset")
        desvar_id = Int(coeffs[1]["DESVAR_ID"])
        haskey(design_vars, desvar_id) || error("SOL 200-lite PCOMP ply route could not find DESVAR $desvar_id")
        dv_card = design_vars[desvar_id]
        label = isempty(strip(string(get(dv_card, "label", "")))) ? "desvar_$desvar_id" : strip(string(get(dv_card, "label", "")))
        x_init = Float64(get(dv_card, "x_init", _sol200_lite_pcomp_ply_current_value(model, pid, ply_idx, family)))
        lower_candidates = Float64[]
        upper_candidates = Float64[]
        dv_lower = get(dv_card, "lower_bound", nothing)
        dv_upper = get(dv_card, "upper_bound", nothing)
        relation_lower = get(relation, "lower_bound", nothing)
        relation_upper = get(relation, "upper_bound", nothing)
        !isnothing(dv_lower) && push!(lower_candidates, Float64(dv_lower))
        !isnothing(relation_lower) && push!(lower_candidates, Float64(relation_lower))
        !isnothing(dv_upper) && push!(upper_candidates, Float64(dv_upper))
        !isnothing(relation_upper) && push!(upper_candidates, Float64(relation_upper))
        x_min = isempty(lower_candidates) ? (family == "pcomp_ply_thickness" ? 1e-6 : -90.0) : maximum(lower_candidates)
        x_max = isempty(upper_candidates) ? (family == "pcomp_ply_thickness" ? 0.0 : 90.0) : minimum(upper_candidates)
        isfinite(x_min) || error("SOL 200-lite PCOMP ply route requires a finite lower bound for DESVAR $desvar_id")
        family == "pcomp_ply_angle" && !isfinite(x_max) &&
            error("SOL 200-lite PCOMP ply route requires a finite upper bound for ply-angle DESVAR $desvar_id")
        x_max > 0.0 || family == "pcomp_ply_angle" ||
            error("SOL 200-lite PCOMP ply route requires a positive upper bound for ply-thickness DESVAR $desvar_id")
        x_max + 1e-12 < x_min &&
            error("SOL 200-lite PCOMP ply route found incompatible lower/upper bounds for DESVAR $desvar_id")
        x_init + 1e-12 < x_min &&
            error("SOL 200-lite PCOMP ply route requires DESVAR $desvar_id initial value to satisfy the translated lower bound")
        x_init > x_max + 1e-12 &&
            error("SOL 200-lite PCOMP ply route requires DESVAR $desvar_id initial value to satisfy the translated upper bound")
        move_limit = isnothing(get(dv_card, "move_limit", nothing)) ? default_move_limit : Float64(dv_card["move_limit"])
        move_limit > 0.0 || error("SOL 200-lite PCOMP ply route requires positive move limits")
        _sol200_lite_apply_pcomp_ply_initial!(model, pid, ply_idx, family, x_init)
        push!(dvs, Dict{String,Any}(
            "id" => label,
            "type" => family,
            "pids" => [pid],
            "ply_index" => ply_idx,
        ))
        push!(relation_summaries, Dict{String,Any}(
            "relation_id" => relation_id,
            "design_var_id" => desvar_id,
            "label" => label,
            "type" => family,
            "property_id" => pid,
            "ply_index" => ply_idx,
            "initial_value" => x_init,
            "lower_bound" => x_min,
            "upper_bound" => x_max,
            "move_limit" => move_limit,
            "field" => get(relation, "field", nothing),
        ))
    end
    return dvs, relation_summaries
end

function _sol200_lite_pcomp_ply_design_value_map(relation_summaries, x_vec)
    values = Dict{String,Any}()
    for (i, relation) in enumerate(relation_summaries)
        values[string(relation["label"])] = Float64(x_vec[i])
    end
    return values
end

function _sol200_lite_pcomp_ply_apply_values!(model::Dict, relation_summaries, x_vec)
    for (i, relation) in enumerate(relation_summaries)
        _sol200_lite_apply_pcomp_ply_initial!(
            model,
            Int(relation["property_id"]),
            Int(relation["ply_index"]),
            string(relation["type"]),
            Float64(x_vec[i]),
        )
    end
    return nothing
end

function _sol200_lite_pcomp_ply_gradient_vector(gradient::AbstractDict, relation_summaries)
    g = Float64[]
    for relation in relation_summaries
        label = string(relation["label"])
        haskey(gradient, label) ||
            error("SOL 200-lite PCOMP ply route did not receive a gradient entry for design variable '$label'")
        value = Float64(gradient[label])
        isfinite(value) || error("SOL 200-lite PCOMP ply route received a non-finite gradient for design variable '$label'")
        push!(g, value)
    end
    return g
end

function _sol200_lite_pcomp_ply_projected_update(x_vec, gradient_vec, x_min, x_max, move_limit)
    scale = maximum(abs.(gradient_vec))
    if !isfinite(scale) || scale <= 1e-30
        return copy(x_vec)
    end
    candidate = Float64[]
    for i in eachindex(x_vec)
        push!(candidate, clamp(Float64(x_vec[i]) - Float64(move_limit[i]) * Float64(gradient_vec[i]) / scale,
            Float64(x_min[i]), Float64(x_max[i])))
    end
    return candidate
end

function _sol200_lite_pcomp_ply_mass_constraint(opt::Dict{String,Any}, responses::Dict{Int,Dict{String,Any}})
    mass_constraints = Dict{String,Any}[]
    for constraint in get(opt, "constraints", Any[])
        response_id = Int(constraint["response_id"])
        haskey(responses, response_id) || error("SOL 200-lite PCOMP ply route could not find DCONSTR response $response_id")
        response = responses[response_id]
        family = get(response, "candidate_response_family", nothing)
        if family == "mass" && isnothing(get(constraint, "lower_allowable", nothing)) && !isnothing(get(constraint, "upper_allowable", nothing))
            push!(mass_constraints, constraint)
        else
            error("SOL 200-lite PCOMP ply route currently supports only an optional upper-bound WEIGHT/MASS constraint")
        end
    end
    isempty(mass_constraints) && return nothing
    length(mass_constraints) == 1 || error("SOL 200-lite PCOMP ply route supports at most one upper-bound WEIGHT/MASS constraint")
    mass_target = Float64(mass_constraints[1]["upper_allowable"])
    mass_target > 0.0 || error("SOL 200-lite PCOMP ply route requires a positive WEIGHT/MASS upper bound")
    return Dict{String,Any}(
        "constraint_response_id" => Int(mass_constraints[1]["response_id"]),
        "constraint_response_family" => "mass",
        "absolute_mass_target" => mass_target,
    )
end

function _sol200_lite_upper_mass_constraint(opt::Dict{String,Any}, responses::Dict{Int,Dict{String,Any}}, route_name::AbstractString)
    mass_constraints = Dict{String,Any}[]
    for constraint in get(opt, "constraints", Any[])
        response_id = Int(constraint["response_id"])
        haskey(responses, response_id) || error("SOL 200-lite $route_name route could not find DCONSTR response $response_id")
        response = responses[response_id]
        family = get(response, "candidate_response_family", nothing)
        if family == "mass" && isnothing(get(constraint, "lower_allowable", nothing)) && !isnothing(get(constraint, "upper_allowable", nothing))
            push!(mass_constraints, constraint)
        else
            error("SOL 200-lite $route_name route currently supports only an optional upper-bound WEIGHT/MASS constraint")
        end
    end
    isempty(mass_constraints) && return nothing
    length(mass_constraints) == 1 || error("SOL 200-lite $route_name route supports at most one upper-bound WEIGHT/MASS constraint")
    mass_target = Float64(mass_constraints[1]["upper_allowable"])
    mass_target > 0.0 || error("SOL 200-lite $route_name route requires a positive WEIGHT/MASS upper bound")
    return Dict{String,Any}(
        "constraint_response_id" => Int(mass_constraints[1]["response_id"]),
        "constraint_response_family" => "mass",
        "absolute_mass_target" => mass_target,
    )
end

function _sol200_lite_pcomp_ply_area(model::Dict, pid::Int)
    area = 0.0
    for (_, el) in get(model, "CSHELLs", Dict())
        Int(el["PID"]) == pid || continue
        area += Solver._element_area(el["NODES"], model)
    end
    area > 0.0 || error("SOL 200-lite PCOMP ply route could not compute positive shell area for PCOMP $pid")
    return area
end

function _sol200_lite_shell_mass(model::Dict; elements=values(get(model, "CSHELLs", Dict())), fixed_components=false)
    total_mass = 0.0
    for el_any in elements
        el = el_any::AbstractDict
        pid = Int(el["PID"])
        prop = get(get(model, "PSHELLs", Dict()), string(pid), nothing)
        prop isa AbstractDict || error("SOL 200-lite material route could not find shell property $pid")
        if fixed_components
            length(el["NODES"]) in (3,4) || error("SOL 200-lite fixed-shell mass requires a CTRIA3 or CQUAD4")
            Solver.shell_corner_thickness_data(el, prop) === nothing ||
                error("SOL 200-lite cannot yet count fixed shells with element corner thicknesses")
        end
        area = Solver._element_area(el["NODES"], model)
        prop_type = uppercase(string(get(prop, "TYPE", "PSHELL")))
        if prop_type == "PCOMP_CLT"
            ply_mass_per_area = 0.0
            for (ply_idx, ply) in enumerate(get(prop, "PLY_DATA", Any[]))
                rho = _sol200_lite_pcomp_ply_density(model, pid, ply_idx; physical=fixed_components)
                ply_mass_per_area += rho * Float64(ply["z_top"] - ply["z_bot"])
            end
            total_mass += area * (ply_mass_per_area + Float64(get(prop, "NSM", 0.0)))
        else
            mid = Int(get(prop, "MID", 0))
            mat = get(get(model, "MATs", Dict()), string(mid), nothing)
            mat isa AbstractDict || error("SOL 200-lite material route could not find material $mid for PSHELL $pid")
            rho = Float64(get(mat, "RHO", 0.0))
            total_mass += area * (rho * Float64(get(prop, "T", 0.0)) + Float64(get(prop, "NSM", 0.0)))
        end
    end
    return total_mass
end

function _sol200_lite_material_density_mass_coefficients(model::Dict, relation_summaries)
    coeffs = zeros(Float64, length(relation_summaries))
    for (i, relation) in enumerate(relation_summaries)
        string(relation["type"]) == "material_RHO" || continue
        mid = Int(relation["material_id"])
        coeff = 0.0
        for (_, el_any) in get(model, "CSHELLs", Dict())
            el = el_any::AbstractDict
            pid = Int(el["PID"])
            prop = get(get(model, "PSHELLs", Dict()), string(pid), nothing)
            prop isa AbstractDict || error("SOL 200-lite material route could not find shell property $pid")
            area = Solver._element_area(el["NODES"], model)
            prop_type = uppercase(string(get(prop, "TYPE", "PSHELL")))
            if prop_type == "PCOMP_CLT"
                for ply in get(prop, "PLY_DATA", Any[])
                    ply_mid = Int(get(ply, "mid", get(ply, "MID", 0)))
                    ply_mid == mid || continue
                    coeff += area * Float64(ply["z_top"] - ply["z_bot"])
                end
            else
                Int(get(prop, "MID", 0)) == mid || continue
                coeff += area * Float64(get(prop, "T", 0.0))
            end
        end
        coeffs[i] = coeff
    end
    return coeffs
end

function _sol200_lite_pcomp_ply_density(model::Dict, pid::Int, ply_idx::Int; physical=false)
    prop = get(get(model, "PSHELLs", Dict()), string(pid), nothing)
    prop isa AbstractDict || error("SOL 200-lite PCOMP ply route could not find PCOMP property $pid")
    ply_data = get(prop, "PLY_DATA", nothing)
    ply_data isa AbstractVector || error("SOL 200-lite PCOMP ply route requires PLY_DATA for PCOMP $pid")
    1 <= ply_idx <= length(ply_data) || error("SOL 200-lite PCOMP ply route requested ply $ply_idx but PCOMP $pid has $(length(ply_data)) plies")
    ply = ply_data[ply_idx]
    mid = get(ply, "mid", get(ply, "MID", nothing))
    isnothing(mid) && error("SOL 200-lite PCOMP ply route could not identify material for PCOMP $pid ply $ply_idx")
    mat = get(get(model, "MATs", Dict()), string(mid), nothing)
    mat isa AbstractDict || error("SOL 200-lite PCOMP ply route could not find material $mid for PCOMP $pid ply $ply_idx")
    physical && return Float64(get(mat, "RHO", 0.0))
    rho = Float64(get(mat, "RHO", 1.0))
    return rho > 0.0 ? rho : 1.0
end

function _sol200_lite_pcomp_ply_mass_data(model::Dict, relation_summaries, x_vec)
    mass_coeffs = zeros(Float64, length(relation_summaries))
    for (i, entry) in enumerate(relation_summaries)
        if string(entry["type"]) == "pcomp_ply_thickness"
            pid = Int(entry["property_id"])
            ply_idx = Int(entry["ply_index"])
            mass_coeffs[i] = _sol200_lite_pcomp_ply_area(model, pid) *
                             _sol200_lite_pcomp_ply_density(model, pid, ply_idx)
        end
    end

    variable_mass = sum(mass_coeffs[i] * Float64(x_vec[i]) for i in eachindex(mass_coeffs))
    fixed_mass = 0.0
    for (_, prop_any) in get(model, "PSHELLs", Dict())
        prop = prop_any::AbstractDict
        uppercase(string(get(prop, "TYPE", ""))) == "PCOMP_CLT" || continue
        pid = Int(prop["PID"])
        area = _sol200_lite_pcomp_ply_area(model, pid)
        ply_mass = 0.0
        for (ply_idx, ply) in enumerate(get(prop, "PLY_DATA", Any[]))
            rho = _sol200_lite_pcomp_ply_density(model, pid, ply_idx)
            ply_mass += rho * Float64(ply["z_top"] - ply["z_bot"])
        end
        fixed_mass += area * (ply_mass + Float64(get(prop, "NSM", 0.0)))
    end
    fixed_mass = max(fixed_mass - variable_mass, 0.0)
    return mass_coeffs, variable_mass, fixed_mass, variable_mass + fixed_mass
end

function _solve_sol200_lite_pcomp_ply_optimization(model::Dict)
    backend_name(backend_from_model(model)) == "tacs_formulation" ||
        error("SOL 200-lite PCOMP ply route currently requires backend = tacs_formulation")
    opt = get(model, "OPTIMIZATION", nothing)
    opt isa Dict{String,Any} || error("SOL 200 deck is missing normalized OPTIMIZATION metadata")
    _sol200_lite_validate_mass_scope(model, [:shell_thickness])

    responses = _sol200_lite_lookup_by_id(get(opt, "responses", Any[]))
    mass_constraint = _sol200_lite_pcomp_ply_mass_constraint(opt, responses)
    objective_def = get(opt, "objective", nothing)
    objective_def isa AbstractDict || error("SOL 200-lite PCOMP ply route requires a DESOBJ objective")
    objective_response_id = Int(objective_def["response_id"])
    haskey(responses, objective_response_id) || error("SOL 200-lite objective response $objective_response_id was not found")
    objective_response = responses[objective_response_id]
    objective_family = get(objective_response, "candidate_response_family", nothing)
    objective_sense = uppercase(strip(string(get(objective_def, "sense", ""))))
    objective_family in ("compliance", "displacement") && objective_sense == "MIN" ||
        error("SOL 200-lite PCOMP ply route currently supports DESOBJ(MIN) compliance or displacement only")

    opt_model = deepcopy(model)
    opt_model["SOL"] = 101
    opt_model["CASE_CONTROL"]["SOL"] = 101
    dvs, relation_summaries = _sol200_lite_pcomp_ply_design_variables(opt_model, opt)
    selected_sid = _sol200_lite_select_subcases!(opt_model, :min_compliance, opt)

    response_kind, response_spec =
        objective_family == "compliance" ? (:compliance, Dict{String,Any}("type" => "compliance")) :
        _sol200_lite_static_response_spec(objective_response)
    optimizer_params = get(opt, "optimizer_params", Dict{String,Any}())
    max_iter = max(1, Int(round(Float64(get(optimizer_params, "DESMAX", 1)))))
    tol = Float64(get(optimizer_params, "CONV1", 1e-3))
    x_vec = Float64[entry["initial_value"] for entry in relation_summaries]
    initial_design_values = _sol200_lite_pcomp_ply_design_value_map(relation_summaries, x_vec)
    x_min = Float64[entry["lower_bound"] for entry in relation_summaries]
    x_max = Float64[entry["upper_bound"] for entry in relation_summaries]
    move_limit = Float64[entry["move_limit"] for entry in relation_summaries]
    mass_coeffs, variable_mass_initial, fixed_mass_initial, mass_initial =
        _sol200_lite_pcomp_ply_mass_data(opt_model, relation_summaries, x_vec)
    mass_target = isnothing(mass_constraint) ? nothing : Float64(mass_constraint["absolute_mass_target"])
    effective_variable_mass_target = isnothing(mass_target) ? nothing : max(mass_target - fixed_mass_initial, 0.0)
    iterations = Any[]
    history = Float64[]
    converged = false
    termination_reason = "max_iter"
    last_forward_results = nothing
    last_gradient = Dict{String,Any}()

    route_summary = Dict{String,Any}(
        "translation_mode" => "pcomp_ply_projected_gradient",
        "translated_objective" => objective_family == "compliance" ? "min_compliance_pcomp_ply_projected_gradient" : "min_displacement_pcomp_ply_projected_gradient",
        "forward_sol_type" => 101,
        "objective_response_id" => objective_response_id,
        "objective_response_family" => objective_family,
        "design_variable_types" => sort!(collect(Set(string(dv["type"]) for dv in dvs))),
        "relation_ids" => Int[entry["relation_id"] for entry in relation_summaries],
        "grouped_design_variable_count" => length(dvs),
        "grouped_design_variables" => relation_summaries,
        "max_iter" => max_iter,
        "tol" => tol,
        "variable_mass_initial" => variable_mass_initial,
        "fixed_mass_initial" => fixed_mass_initial,
        "total_mass_initial" => mass_initial,
        "optimizer_note" => isnothing(mass_target) ?
            "bounded projected-gradient TACS PCOMP ply route for SOL101 compliance/displacement objectives" :
            "bounded projected-gradient TACS PCOMP ply route with projected upper-bound mass constraint",
    )
    if !isnothing(mass_constraint)
        merge!(route_summary, mass_constraint)
        route_summary["effective_variable_mass_target"] = effective_variable_mass_target
        route_summary["vol_frac"] = mass_target / max(mass_initial, 1e-30)
    end
    !isnothing(selected_sid) && (route_summary["selected_subcase"] = selected_sid)

    for iter in 1:max_iter
        _sol200_lite_pcomp_ply_apply_values!(opt_model, relation_summaries, x_vec)
        forward_results = solve_model(opt_model)
        last_forward_results = forward_results
        sensitivity = response_kind == :compliance ?
            static_compliance_design_gradient(forward_results, dvs) :
            static_displacement_design_gradient(forward_results, response_spec, dvs)

        gradient = deepcopy(sensitivity["gradient"])
        last_gradient = gradient
        gradient_vec = _sol200_lite_pcomp_ply_gradient_vector(gradient, relation_summaries)
        objective_value = Float64(sensitivity["value"])
        rel_change = isempty(history) ? nothing : abs(objective_value - history[end]) / max(abs(history[end]), 1e-30)
        design_values = _sol200_lite_pcomp_ply_design_value_map(relation_summaries, x_vec)
        current_variable_mass = sum(mass_coeffs[i] * Float64(x_vec[i]) for i in eachindex(mass_coeffs))
        current_mass = current_variable_mass + fixed_mass_initial

        iteration = Dict{String,Any}(
            "iteration" => iter,
            "objective" => objective_value,
            "relative_change" => rel_change,
            "mass" => current_mass,
            "variable_mass" => current_variable_mass,
            "fixed_mass" => fixed_mass_initial,
            "mass_ratio" => current_mass / max(mass_initial, 1e-30),
            "mass_constraint_violation" => isnothing(mass_target) ? 0.0 : max(current_mass - mass_target, 0.0),
            "design_variables" => deepcopy(design_values),
            "gradient" => gradient,
            "gradient_norm" => sqrt(sum(abs2, gradient_vec)),
            "solver_diagnostics" => Dict{String,Any}(
                "backend" => forward_results["backend"],
                "formulation" => get(forward_results, "formulation", Dict{String,Any}()),
                "sensitivity" => Dict{String,Any}(
                    "response" => response_kind == :compliance ? "compliance" : "displacement",
                    "gradient_backend" => sensitivity["gradient_backend"],
                    "design_variable_type" => sensitivity["design_variable_type"],
                ),
            ),
        )
        if response_kind == :displacement
            iteration["solver_diagnostics"]["sensitivity"]["grid"] = Int(response_spec["grid"])
            iteration["solver_diagnostics"]["sensitivity"]["dof"] = Int(response_spec["dof"])
        end
        push!(history, objective_value)
        push!(iterations, iteration)

        if !isnothing(rel_change) && rel_change < tol
            converged = true
            termination_reason = "converged"
            break
        end
        iter == max_iter && break

        x_next = _sol200_lite_pcomp_ply_projected_update(x_vec, gradient_vec, x_min, x_max, move_limit)
        if !isnothing(effective_variable_mass_target)
            x_next = Solver._scale_design_to_mass_target(x_next, mass_coeffs, effective_variable_mass_target, x_min, x_max)
        end
        if maximum(abs.(x_next .- x_vec)) <= 1e-12 * max(1.0, maximum(abs.(x_vec)))
            termination_reason = "design_stalled"
            break
        end
        x_vec = x_next
    end
    final_design_values = _sol200_lite_pcomp_ply_design_value_map(relation_summaries, x_vec)
    _sol200_lite_pcomp_ply_apply_values!(opt_model, relation_summaries, x_vec)
    forward_results = last_forward_results::Dict{String,Any}
    route_summary["final_forward_sol_type"] = forward_results["sol_type"]
    route_summary["optimizer_iterations"] = length(iterations)

    opt_result = Dict{String,Any}(
        "objective" => route_summary["translated_objective"],
        "history" => history,
        "iterations" => iterations,
        "design_variable_types" => route_summary["design_variable_types"],
        "design_variables" => deepcopy(final_design_values),
        "initial_design_variables" => deepcopy(initial_design_values),
        "gradients" => last_gradient,
        "converged" => converged,
        "n_iter" => length(iterations),
        "mass_initial" => mass_initial,
        "mass_target" => mass_target,
        "variable_mass_initial" => variable_mass_initial,
        "fixed_mass" => fixed_mass_initial,
        "final_mass" => sum(mass_coeffs[i] * Float64(x_vec[i]) for i in eachindex(mass_coeffs)) + fixed_mass_initial,
        "mass_coefficients" => Dict(String(entry["label"]) => mass_coeffs[i] for (i, entry) in enumerate(relation_summaries)),
        "design_variable_count" => length(dvs),
        "termination_reason" => termination_reason,
        "model" => opt_model,
    )

    return Dict(
        "sol_type" => 200,
        "analysis_type" => "SOL200_LITE_PCOMP_PLY_OPTIMIZATION",
        "optimization" => opt_result,
        "route_summary" => route_summary,
        "forward_sol_type" => forward_results["sol_type"],
        "forward_results" => forward_results,
        "mesh" => get(forward_results, "mesh", Dict{String,Any}()),
        "model" => forward_results["model"],
        "id_map" => forward_results["id_map"],
        "node_coords" => forward_results["node_coords"],
        "solver_diagnostics" => Dict(
            "optimization_iterations" => length(iterations),
            "optimization_termination_reason" => termination_reason,
            "forward_sol_type" => forward_results["sol_type"],
        ),
    )
end

function _sol200_lite_material_current_value(model::Dict, mid::Int, family::AbstractString)
    mat = get(get(model, "MATs", Dict()), string(mid), nothing)
    mat isa AbstractDict || error("SOL 200-lite material route could not find material $mid")
    mat_type = uppercase(string(get(mat, "TYPE", "MAT1")))
    family == "material_RHO" || mat_type in ("MAT1", "MAT1_EQUIV", "MAT8") ||
        error("SOL 200-lite material route requires MAT1-like or MAT8 material $mid")
    field =
        family == "material_E" ? "E" :
        family == "material_G" ? "G" :
        family == "material_NU" ? "NU" :
        family == "material_E1" ? "E1" :
        family == "material_E2" ? "E2" :
        family == "material_G12" ? "G12" :
        family == "material_NU12" ? "NU12" :
        family == "material_RHO" ? "RHO" :
        error("SOL 200-lite material route does not support family '$family'")
    value = Float64(get(mat, field, 0.0))
    if field in ("E", "G", "E1", "E2", "G12")
        value > 0.0 || error("SOL 200-lite material route requires positive $field for material $mid")
    elseif field == "RHO"
        value >= 0.0 || error("SOL 200-lite material route requires nonnegative RHO for material $mid")
    else
        -0.49 < value < 0.49 || error("SOL 200-lite material route requires Poisson ratio in (-0.49, 0.49) for material $mid")
    end
    return value
end

_sol200_lite_mat1_material_current_value(model::Dict, mid::Int, family::AbstractString) =
    _sol200_lite_material_current_value(model, mid, family)

function _sol200_lite_apply_material!(model::Dict, mid::Int, family::AbstractString, value::Float64)
    mat = get(get(model, "MATs", Dict()), string(mid), nothing)
    mat isa AbstractDict || error("SOL 200-lite material route could not find material $mid while applying DESVAR")
    mat_type = uppercase(string(get(mat, "TYPE", "MAT1")))
    if family == "material_E" || family == "material_G" || family == "material_RHO"
        field = family == "material_E" ? "E" : family == "material_G" ? "G" : "RHO"
        if field == "RHO"
            value >= 0.0 || error("SOL 200-lite material route requires nonnegative RHO values")
            mat[field] = value
            return nothing
        end
        value > 0.0 || error("SOL 200-lite material route requires positive MAT1 $field values")
        mat[field] = value
    elseif family == "material_NU"
        -0.49 < value < 0.49 || error("SOL 200-lite material route requires MAT1 NU in (-0.49, 0.49)")
        mat["NU"] = value
        E = Float64(get(mat, "E", 0.0))
        E > 0.0 || error("SOL 200-lite material route requires positive MAT1 E when applying NU")
        mat["G"] = E / (2.0 * (1.0 + value))
    elseif family in ("material_E1", "material_E2", "material_G12", "material_NU12")
        mat_type == "MAT8" || error("SOL 200-lite MAT8 material route requires MAT8 material $mid")
        field =
            family == "material_E1" ? "E1" :
            family == "material_E2" ? "E2" :
            family == "material_G12" ? "G12" :
            "NU12"
        if field in ("E1", "E2", "G12")
            value > 0.0 || error("SOL 200-lite MAT8 material route requires positive $field values")
        else
            -0.49 < value < 0.49 || error("SOL 200-lite MAT8 material route requires NU12 in (-0.49, 0.49)")
        end
        mat[field] = value
        field == "E1" && (mat["E"] = value)
        field == "G12" && (mat["G"] = value)
        field == "NU12" && (mat["NU"] = value)
        isdefined(@__MODULE__, :_tacs_refresh_pcomp_clt_for_material!) &&
            _tacs_refresh_pcomp_clt_for_material!(model, mid)
    else
        error("SOL 200-lite material route does not support family '$family'")
    end
    return nothing
end

_sol200_lite_apply_mat1_material!(model::Dict, mid::Int, family::AbstractString, value::Float64) =
    _sol200_lite_apply_material!(model, mid, family, value)

function _sol200_lite_material_design_variables(model::Dict, opt::Dict{String,Any})
    design_vars = _sol200_lite_lookup_by_id(get(opt, "design_variables", Any[]))
    optimizer_params = get(opt, "optimizer_params", Dict{String,Any}())
    default_move_limit_raw = get(optimizer_params, "DELX", nothing)
    default_move_limit = isnothing(default_move_limit_raw) ? 0.2 : Float64(default_move_limit_raw)
    default_move_limit > 0.0 || error("SOL 200-lite material route requires DOPTPRM DELX to be positive when provided")

    dvs = Dict{String,Any}[]
    relation_summaries = Dict{String,Any}[]
    for relation in get(opt, "material_relations", Any[])
        relation_id = Int(relation["id"])
        family = string(get(relation, "candidate_design_variable_family", ""))
        family in ("material_E", "material_G", "material_NU", "material_E1", "material_E2", "material_G12", "material_NU12", "material_RHO") || error("SOL 200-lite material route received unsupported material relation $relation_id")
        card_type = uppercase(string(get(relation, "card_type", "")))
        if family == "material_RHO"
            card_type in ("MAT1", "MAT8") ||
                error("SOL 200-lite material density route requires DVMREL1 type MAT1 or MAT8 for relation $relation_id")
        elseif family in ("material_E1", "material_E2", "material_G12", "material_NU12")
            card_type == "MAT8" ||
                error("SOL 200-lite MAT8 material route requires DVMREL1 type MAT8 for relation $relation_id")
        else
            card_type == "MAT1" ||
                error("SOL 200-lite material route requires DVMREL1 type MAT1 for relation $relation_id")
        end
        field = uppercase(strip(string(get(relation, "field", ""))))
        expected_field =
            family == "material_E" ? "E" :
            family == "material_G" ? "G" :
            family == "material_NU" ? "NU" :
            family == "material_E1" ? "E1" :
            family == "material_E2" ? "E2" :
            family == "material_G12" ? "G12" :
            family == "material_NU12" ? "NU12" :
            "RHO"
        field == expected_field ||
            error("SOL 200-lite material route expected DVMREL1 field $expected_field for relation $relation_id, got $field")
        mid = Int(relation["material_id"])
        coeffs = get(relation, "coefficients", Any[])
        length(coeffs) == 1 || error("SOL 200-lite material route requires one DESVAR per DVMREL1 relation")
        coef = Float64(coeffs[1]["COEF"])
        _sol200_lite_numeric_equal(coef, 1.0) || error("SOL 200-lite material route requires unit DVMREL1 coefficients")
        _sol200_lite_numeric_equal(get(relation, "offset", 0.0), 0.0) || error("SOL 200-lite material route requires zero DVMREL1 offset")
        desvar_id = Int(coeffs[1]["DESVAR_ID"])
        haskey(design_vars, desvar_id) || error("SOL 200-lite material route could not find DESVAR $desvar_id")
        dv_card = design_vars[desvar_id]
        label = isempty(strip(string(get(dv_card, "label", "")))) ? "desvar_$desvar_id" : strip(string(get(dv_card, "label", "")))
        x_init = Float64(get(dv_card, "x_init", _sol200_lite_material_current_value(model, mid, family)))

        lower_candidates = Float64[]
        upper_candidates = Float64[]
        for source in (dv_card, relation)
            lower = get(source, "lower_bound", nothing)
            upper = get(source, "upper_bound", nothing)
            !isnothing(lower) && push!(lower_candidates, Float64(lower))
            !isnothing(upper) && push!(upper_candidates, Float64(upper))
        end
        stiffness_families = ("material_E", "material_G", "material_E1", "material_E2", "material_G12")
        x_min = isempty(lower_candidates) ? (family in stiffness_families ? 1e-9 : family == "material_RHO" ? 0.0 : -0.49) : maximum(lower_candidates)
        x_max = isempty(upper_candidates) ? (family in (stiffness_families..., "material_RHO") ? Inf : 0.49) : minimum(upper_candidates)
        if family in stiffness_families
            x_min > 0.0 || error("SOL 200-lite material route requires positive $(expected_field) lower bounds")
        elseif family == "material_RHO"
            x_min >= 0.0 || error("SOL 200-lite material route requires nonnegative RHO lower bounds")
        else
            -0.49 < x_min < 0.49 || error("SOL 200-lite material route requires Poisson-ratio lower bounds inside (-0.49, 0.49)")
            -0.49 < x_max < 0.49 || error("SOL 200-lite material route requires Poisson-ratio upper bounds inside (-0.49, 0.49)")
        end
        x_max > x_min || error("SOL 200-lite material route found incompatible lower/upper bounds for DESVAR $desvar_id")
        x_init + 1e-12 < x_min && error("SOL 200-lite material route requires DESVAR $desvar_id initial value to satisfy lower bound")
        x_init > x_max + 1e-12 && error("SOL 200-lite material route requires DESVAR $desvar_id initial value to satisfy upper bound")
        move_limit = isnothing(get(dv_card, "move_limit", nothing)) ? default_move_limit : Float64(dv_card["move_limit"])
        move_limit > 0.0 || error("SOL 200-lite material route requires positive move limits")
        _sol200_lite_apply_material!(model, mid, family, x_init)

        push!(dvs, Dict{String,Any}(
            "id" => label,
            "type" => family,
            "mids" => [mid],
        ))
        push!(relation_summaries, Dict{String,Any}(
            "relation_id" => relation_id,
            "design_var_id" => desvar_id,
            "label" => label,
            "type" => family,
            "material_id" => mid,
            "initial_value" => x_init,
            "lower_bound" => x_min,
            "upper_bound" => x_max,
            "move_limit" => move_limit,
            "field" => field,
        ))
    end
    return dvs, relation_summaries
end

_sol200_lite_mat1_material_design_variables(model::Dict, opt::Dict{String,Any}) =
    _sol200_lite_material_design_variables(model, opt)

function _sol200_lite_material_design_value_map(relation_summaries, x_vec)
    values = Dict{String,Any}()
    for (i, relation) in enumerate(relation_summaries)
        values[string(relation["label"])] = Float64(x_vec[i])
    end
    return values
end

function _sol200_lite_apply_material_values!(model::Dict, relation_summaries, x_vec)
    for (i, relation) in enumerate(relation_summaries)
        _sol200_lite_apply_material!(model, Int(relation["material_id"]), string(relation["type"]), Float64(x_vec[i]))
    end
    return nothing
end

function _solve_sol200_lite_material_optimization(model::Dict)
    backend_name(backend_from_model(model)) == "tacs_formulation" ||
        error("SOL 200-lite material route currently requires backend = tacs_formulation")
    opt = get(model, "OPTIMIZATION", nothing)
    opt isa Dict{String,Any} || error("SOL 200 deck is missing normalized OPTIMIZATION metadata")

    responses = _sol200_lite_lookup_by_id(get(opt, "responses", Any[]))
    mass_constraint = _sol200_lite_upper_mass_constraint(opt, responses, "material")
    !isnothing(mass_constraint) && _sol200_lite_validate_mass_scope(model, [:shell_thickness])
    objective_def = get(opt, "objective", nothing)
    objective_def isa AbstractDict || error("SOL 200-lite material route requires a DESOBJ objective")
    objective_response_id = Int(objective_def["response_id"])
    haskey(responses, objective_response_id) || error("SOL 200-lite objective response $objective_response_id was not found")
    objective_response = responses[objective_response_id]
    objective_family = get(objective_response, "candidate_response_family", nothing)
    objective_sense = uppercase(strip(string(get(objective_def, "sense", ""))))
    objective_family in ("compliance", "displacement", "mass") && objective_sense == "MIN" ||
        error("SOL 200-lite material route currently supports DESOBJ(MIN) compliance, displacement, or mass only")

    opt_model = deepcopy(model)
    opt_model["SOL"] = 101
    opt_model["CASE_CONTROL"]["SOL"] = 101
    dvs, relation_summaries = _sol200_lite_material_design_variables(opt_model, opt)
    selected_sid = _sol200_lite_select_subcases!(opt_model, :min_compliance, opt)
    design_variable_types = sort!(collect(Set(string(dv["type"]) for dv in dvs)))
    has_density_design = "material_RHO" in design_variable_types
    if objective_family == "mass"
        all(string(entry["type"]) == "material_RHO" for entry in relation_summaries) ||
            error("SOL 200-lite material mass objective currently requires only RHO design variables")
        isempty(get(opt, "constraints", Any[])) ||
            error("SOL 200-lite material mass-objective route does not yet support DCONSTR entries")
    elseif has_density_design
        error("SOL 200-lite RHO design variables currently support DESOBJ(MIN)=MASS only")
    end
    response_kind, response_spec =
        objective_family == "compliance" ? (:compliance, Dict{String,Any}("type" => "compliance")) :
        objective_family == "mass" ? (:mass, Dict{String,Any}("type" => "mass")) :
        _sol200_lite_static_response_spec(objective_response)
    optimizer_params = get(opt, "optimizer_params", Dict{String,Any}())
    max_iter = max(1, Int(round(Float64(get(optimizer_params, "DESMAX", 1)))))
    tol = Float64(get(optimizer_params, "CONV1", 1e-3))
    x_vec = Float64[entry["initial_value"] for entry in relation_summaries]
    initial_design_values = _sol200_lite_material_design_value_map(relation_summaries, x_vec)
    x_min = Float64[entry["lower_bound"] for entry in relation_summaries]
    x_max = Float64[entry["upper_bound"] for entry in relation_summaries]
    move_limit = Float64[entry["move_limit"] for entry in relation_summaries]
    mass_initial = _sol200_lite_shell_mass(opt_model)
    mass_target = isnothing(mass_constraint) ? nothing : Float64(mass_constraint["absolute_mass_target"])
    if !isnothing(mass_target) && mass_initial > mass_target * (1.0 + 1e-10)
        error("SOL 200-lite material route cannot satisfy WEIGHT/MASS upper bound $(mass_target) because stiffness/Poisson-ratio material variables do not change mass and initial mass is $(mass_initial)")
    end
    mass_coeffs = _sol200_lite_material_density_mass_coefficients(opt_model, relation_summaries)
    fixed_mass_initial = max(mass_initial - sum(mass_coeffs[i] * Float64(x_vec[i]) for i in eachindex(mass_coeffs)), 0.0)
    iterations = Any[]
    history = Float64[]
    converged = false
    termination_reason = "max_iter"
    last_forward_results = nothing
    last_gradient = Dict{String,Any}()

    route_summary = Dict{String,Any}(
        "translation_mode" => "material_projected_gradient",
        "translated_objective" =>
            objective_family == "compliance" ? "min_compliance_material_projected_gradient" :
            objective_family == "mass" ? "min_mass_material_density_projected_gradient" :
            "min_displacement_material_projected_gradient",
        "forward_sol_type" => 101,
        "objective_response_id" => objective_response_id,
        "objective_response_family" => objective_family,
        "design_variable_types" => design_variable_types,
        "relation_ids" => Int[entry["relation_id"] for entry in relation_summaries],
        "grouped_design_variable_count" => length(dvs),
        "grouped_design_variables" => relation_summaries,
        "max_iter" => max_iter,
        "tol" => tol,
        "mass_initial" => mass_initial,
        "fixed_mass_initial" => fixed_mass_initial,
        "optimizer_note" =>
            objective_family == "mass" ?
                "bounded projected-gradient TACS RHO material route for shell mass minimization" :
            isnothing(mass_target) ?
                "bounded projected-gradient TACS material route for SOL101 compliance/displacement objectives" :
                "bounded projected-gradient TACS material route with invariant upper-bound mass feasibility check",
    )
    if !isnothing(mass_constraint)
        merge!(route_summary, mass_constraint)
        route_summary["vol_frac"] = mass_target / max(mass_initial, 1e-30)
    end
    !isnothing(selected_sid) && (route_summary["selected_subcase"] = selected_sid)

    for iter in 1:max_iter
        _sol200_lite_apply_material_values!(opt_model, relation_summaries, x_vec)
        forward_results = solve_model(opt_model)
        last_forward_results = forward_results
        current_mass = fixed_mass_initial + sum(mass_coeffs[i] * Float64(x_vec[i]) for i in eachindex(mass_coeffs))
        sensitivity =
            if response_kind == :compliance
                static_compliance_design_gradient(forward_results, dvs)
            elseif response_kind == :mass
                Dict{String,Any}(
                    "response" => "mass",
                    "value" => current_mass,
                    "gradient" => Dict(String(entry["label"]) => mass_coeffs[i] for (i, entry) in enumerate(relation_summaries)),
                    "design_variable_type" => "material_RHO",
                    "gradient_backend" => "tacs_formulation_material_mass_coefficient",
                )
            else
                static_displacement_design_gradient(forward_results, response_spec, dvs)
            end
        gradient = deepcopy(sensitivity["gradient"])
        last_gradient = gradient
        gradient_vec = _sol200_lite_pcomp_ply_gradient_vector(gradient, relation_summaries)
        objective_value = Float64(sensitivity["value"])
        rel_change = isempty(history) ? nothing : abs(objective_value - history[end]) / max(abs(history[end]), 1e-30)
        design_values = _sol200_lite_material_design_value_map(relation_summaries, x_vec)
        iteration = Dict{String,Any}(
            "iteration" => iter,
            "objective" => objective_value,
            "relative_change" => rel_change,
            "mass" => current_mass,
            "mass_ratio" => current_mass / max(mass_initial, 1e-30),
            "mass_constraint_violation" => isnothing(mass_target) ? 0.0 : max(current_mass - mass_target, 0.0),
            "design_variables" => deepcopy(design_values),
            "gradient" => gradient,
            "gradient_norm" => sqrt(sum(abs2, gradient_vec)),
            "solver_diagnostics" => Dict{String,Any}(
                "backend" => forward_results["backend"],
                "formulation" => get(forward_results, "formulation", Dict{String,Any}()),
                "sensitivity" => Dict{String,Any}(
                    "response" => response_kind == :compliance ? "compliance" : response_kind == :mass ? "mass" : "displacement",
                    "gradient_backend" => sensitivity["gradient_backend"],
                    "design_variable_type" => sensitivity["design_variable_type"],
                ),
            ),
        )
        push!(history, objective_value)
        push!(iterations, iteration)
        if !isnothing(rel_change) && rel_change < tol
            converged = true
            termination_reason = "converged"
            break
        end
        iter == max_iter && break
        x_next = _sol200_lite_pcomp_ply_projected_update(x_vec, gradient_vec, x_min, x_max, move_limit)
        if maximum(abs.(x_next .- x_vec)) <= 1e-12 * max(1.0, maximum(abs.(x_vec)))
            termination_reason = "design_stalled"
            break
        end
        x_vec = x_next
    end

    final_design_values = _sol200_lite_material_design_value_map(relation_summaries, x_vec)
    _sol200_lite_apply_material_values!(opt_model, relation_summaries, x_vec)
    forward_results = last_forward_results::Dict{String,Any}
    route_summary["final_forward_sol_type"] = forward_results["sol_type"]
    route_summary["optimizer_iterations"] = length(iterations)

    opt_result = Dict{String,Any}(
        "objective" => route_summary["translated_objective"],
        "history" => history,
        "iterations" => iterations,
        "design_variable_types" => route_summary["design_variable_types"],
        "design_variables" => deepcopy(final_design_values),
        "initial_design_variables" => deepcopy(initial_design_values),
        "gradients" => last_gradient,
        "converged" => converged,
        "n_iter" => length(iterations),
        "mass_initial" => mass_initial,
        "mass_target" => mass_target,
        "fixed_mass" => fixed_mass_initial,
        "final_mass" => fixed_mass_initial + sum(mass_coeffs[i] * Float64(x_vec[i]) for i in eachindex(mass_coeffs)),
        "mass_coefficients" => Dict(String(entry["label"]) => mass_coeffs[i] for (i, entry) in enumerate(relation_summaries)),
        "design_variable_count" => length(dvs),
        "termination_reason" => termination_reason,
        "model" => opt_model,
    )

    return Dict(
        "sol_type" => 200,
        "analysis_type" => "SOL200_LITE_MATERIAL_OPTIMIZATION",
        "optimization" => opt_result,
        "route_summary" => route_summary,
        "forward_sol_type" => forward_results["sol_type"],
        "forward_results" => forward_results,
        "mesh" => get(forward_results, "mesh", Dict{String,Any}()),
        "model" => forward_results["model"],
        "id_map" => forward_results["id_map"],
        "node_coords" => forward_results["node_coords"],
        "solver_diagnostics" => Dict(
            "optimization_iterations" => length(iterations),
            "optimization_termination_reason" => termination_reason,
            "forward_sol_type" => forward_results["sol_type"],
        ),
    )
end

_solve_sol200_lite_mat1_material_optimization(model::Dict) =
    _solve_sol200_lite_material_optimization(model)

function _sol200_lite_stress_objective(model::Dict)
    opt = get(model, "OPTIMIZATION", nothing)
    opt isa Dict{String,Any} || return nothing
    objective_def = get(opt, "objective", nothing)
    objective_def isa AbstractDict || return nothing
    responses = _sol200_lite_lookup_by_id(get(opt, "responses", Any[]))
    response_id = Int(objective_def["response_id"])
    haskey(responses, response_id) || return nothing
    response = responses[response_id]
    family = get(response, "candidate_response_family", nothing)
    sense = uppercase(strip(string(get(objective_def, "sense", ""))))
    family == "von_mises" && sense == "MIN" || return nothing
    return Dict{String,Any}(
        "objective" => objective_def,
        "response" => response,
        "response_id" => response_id,
    )
end

function _sol200_lite_stress_response_eids(response::AbstractDict)
    eids = Set{Int}()
    for token in get(response, "atti", Any[])
        isnothing(token) && continue
        if token isa Number
            eid = Int(token)
            eid > 0 && push!(eids, eid)
        else
            text = strip(string(token))
            isempty(text) && continue
            try
                eid = parse(Int, text)
                eid > 0 && push!(eids, eid)
            catch
            end
        end
    end
    return eids
end

function _sol200_lite_shell_von_mises_values(forward_results::Dict, response::AbstractDict)
    subcases = get(forward_results, "subcases", Any[])
    !isempty(subcases) || error("SOL 200-lite stress route requires SOL101 subcase stress recovery")
    subcase = subcases[1]
    stresses = get(subcase, "stresses", Dict{String,Any}())
    requested_eids = _sol200_lite_stress_response_eids(response)
    filter_by_eid = !isempty(requested_eids)

    values = Dict{Int,Float64}()
    for elem_type in ("quad4", "tria3")
        for entry in get(stresses, elem_type, Any[])
            haskey(entry, "eid") || continue
            eid = Int(entry["eid"])
            filter_by_eid && !(eid in requested_eids) && continue
            vm_values = Float64[]
            for face in ("z1", "z2")
                face_entry = get(entry, face, nothing)
                face_entry isa AbstractDict || continue
                haskey(face_entry, "von_mises") || continue
                push!(vm_values, Float64(face_entry["von_mises"]))
            end
            isempty(vm_values) && continue
            values[eid] = maximum(vm_values)
        end
    end
    isempty(values) && error("SOL 200-lite stress route did not recover any shell von-Mises values for DRESP1 $(response["id"])")
    return values
end

function _sol200_lite_ks(values; rho::Float64=50.0)
    rho > 0.0 || error("SOL 200-lite stress route requires a positive KS aggregation rho")
    data = Float64[Float64(v) for v in values]
    !isempty(data) || error("SOL 200-lite stress route requires at least one stress value")
    peak = maximum(data)
    return peak + log(sum(exp(rho * (v - peak)) for v in data)) / rho
end

function _sol200_lite_stress_ks_rho(opt::Dict{String,Any})
    optimizer_params = get(opt, "optimizer_params", Dict{String,Any}())
    raw = get(optimizer_params, "KSRHO", nothing)
    isnothing(raw) && return 50.0
    rho = Float64(raw)
    rho > 0.0 || error("SOL 200-lite stress route requires positive DOPTPRM KSRHO when provided")
    return rho
end

function _sol200_lite_positive_int_param(optimizer_params::AbstractDict, key::AbstractString, route_label::AbstractString)
    raw = get(optimizer_params, key, nothing)
    isnothing(raw) && return nothing
    value = Int(round(Float64(raw)))
    value >= 1 || error("$route_label requires DOPTPRM $key to be a positive integer mode index")
    return value
end

function _sol200_lite_buckling_mode(optimizer_params::AbstractDict)
    mode = _sol200_lite_positive_int_param(optimizer_params, "BUCKMODE", "SOL 200-lite buckling route")
    return isnothing(mode) ? 1 : mode
end

function _sol200_lite_buckling_ks_modes(optimizer_params::AbstractDict, buckling_mode::Integer)
    indexed_modes = Tuple{Int,Int}[]
    for (key_raw, value) in optimizer_params
        key = uppercase(strip(string(key_raw)))
        m = match(r"^BUCKM([0-9]+)$", key)
        isnothing(m) && continue
        slot = parse(Int, m.captures[1])
        slot >= 1 || error("SOL 200-lite buckling route requires DOPTPRM $key to use a positive BUCKM slot")
        mode = Int(round(Float64(value)))
        mode >= 1 || error("SOL 200-lite buckling route requires DOPTPRM $key to be a positive integer mode index")
        push!(indexed_modes, (slot, mode))
    end
    if !isempty(indexed_modes)
        sort!(indexed_modes; by=first)
        modes = Int[mode for (_, mode) in indexed_modes]
        return sort!(unique(modes))
    end
    return haskey(optimizer_params, "BUCKMODE") ? [Int(buckling_mode)] : nothing
end

function _sol200_lite_buckling_cluster_policy(optimizer_params::AbstractDict)
    raw = get(optimizer_params, "BUCKPOL", nothing)
    isnothing(raw) && return "current_mode"
    return lowercase(strip(string(raw)))
end

function _sol200_lite_buckling_cluster_tolerances(optimizer_params::AbstractDict)
    rel_tol = Float64(get(optimizer_params, "BUCKRTOL", 1e-8))
    abs_tol = Float64(get(optimizer_params, "BUCKATOL", 1e-10))
    rel_tol >= 0.0 || error("SOL 200-lite buckling route requires nonnegative DOPTPRM BUCKRTOL")
    abs_tol >= 0.0 || error("SOL 200-lite buckling route requires nonnegative DOPTPRM BUCKATOL")
    return rel_tol, abs_tol
end

function _sol200_lite_bool_param(optimizer_params::AbstractDict, key::AbstractString; default::Bool=false)
    raw = get(optimizer_params, key, nothing)
    isnothing(raw) && return default
    if raw isa Number
        return Float64(raw) != 0.0
    end
    value = lowercase(strip(string(raw)))
    value in ("1", "yes", "y", "true", "on", "mac", "previous_solve_mac") && return true
    value in ("0", "no", "n", "false", "off", "none", "index") && return false
    error("SOL 200-lite route could not interpret DOPTPRM $key='$raw' as a boolean flag.")
end

function _sol200_lite_buckling_mode_tracking(optimizer_params::AbstractDict)
    enabled = _sol200_lite_bool_param(optimizer_params, "BUCKTRK"; default=false)
    window = Int(round(Float64(get(optimizer_params, "BUCKWIN", 1))))
    window >= 0 || error("SOL 200-lite buckling route requires nonnegative DOPTPRM BUCKWIN")
    minimum_mac = Float64(get(optimizer_params, "BUCKMAC", 0.0))
    0.0 <= minimum_mac <= 1.0 ||
        error("SOL 200-lite buckling route requires DOPTPRM BUCKMAC in [0, 1]")
    return enabled, window, minimum_mac
end

function _sol200_lite_stress_response_spec(response::AbstractDict, opt::Dict{String,Any})
    eids = sort!(collect(_sol200_lite_stress_response_eids(response)))
    isempty(eids) && (eids = "all")
    return Dict{String,Any}(
        "type" => "ks_von_mises",
        "eids" => eids,
        "surface" => "top",
        "rho" => _sol200_lite_stress_ks_rho(opt),
        "sigma_ref" => 1.0,
    )
end

function _sol200_lite_stress_design_variables!(model::Dict, opt::Dict{String,Any})
    design_vars = _sol200_lite_lookup_by_id(get(opt, "design_variables", Any[]))
    dvs = Dict{String,Any}[]
    for relation in get(opt, "property_relations", Any[])
        relation_id = Int(relation["id"])
        family = string(get(relation, "candidate_design_variable_family", ""))
        family == "shell_thickness" ||
            error("SOL 200-lite stress response route currently supports only uniform shell-thickness DVPREL1 design variables")
        card_type = uppercase(string(get(relation, "card_type", "")))
        card_type in ("PSHELL", "PCOMP") ||
            error("SOL 200-lite stress response route requires PSHELL/PCOMP shell-thickness relations")
        coeffs = get(relation, "coefficients", Any[])
        length(coeffs) == 1 || error("SOL 200-lite stress response route requires one DESVAR per DVPREL1 relation")
        _sol200_lite_numeric_equal(Float64(coeffs[1]["COEF"]), 1.0) ||
            error("SOL 200-lite stress response route requires unit DVPREL1 coefficients")
        _sol200_lite_numeric_equal(get(relation, "offset", 0.0), 0.0) ||
            error("SOL 200-lite stress response route requires zero DVPREL1 offsets")
        desvar_id = Int(coeffs[1]["DESVAR_ID"])
        haskey(design_vars, desvar_id) || error("SOL 200-lite stress response route could not find DESVAR $desvar_id")
        dv_card = design_vars[desvar_id]
        label = isempty(strip(string(get(dv_card, "label", "")))) ? "desvar_$desvar_id" : strip(string(get(dv_card, "label", "")))
        pid = Int(relation["property_id"])
        x_init = Float64(get(dv_card, "x_init", 0.0))
        x_init > 0.0 || error("SOL 200-lite stress response route requires positive shell-thickness DESVAR initial values")
        _sol200_lite_apply_group_initial_value!(model, :shell_thickness, pid, x_init)
        push!(dvs, Dict{String,Any}(
            "id" => label,
            "type" => "shell_thickness",
            "pids" => [pid],
            "relation_id" => relation_id,
            "design_var_id" => desvar_id,
        ))
    end
    isempty(get(opt, "material_relations", Any[])) ||
        error("SOL 200-lite stress response route does not yet support DVMREL-driven stress derivatives")
    return dvs
end

function _solve_sol200_lite_stress_response(model::Dict, stress_route::Dict{String,Any})
    backend_name(backend_from_model(model)) == "tacs_formulation" ||
        error("SOL 200-lite stress response route currently requires backend = tacs_formulation")
    opt = get(model, "OPTIMIZATION", nothing)
    opt isa Dict{String,Any} || error("SOL 200 deck is missing normalized OPTIMIZATION metadata")
    isempty(get(opt, "constraints", Any[])) ||
        error("SOL 200-lite stress response route currently supports an unconstrained DESOBJ(MIN) stress response only")

    objective_response = stress_route["response"]
    response_id = Int(stress_route["response_id"])
    rho = _sol200_lite_stress_ks_rho(opt)

    opt_model = deepcopy(model)
    opt_model["SOL"] = 101
    opt_model["CASE_CONTROL"]["SOL"] = 101
    dvs = _sol200_lite_stress_design_variables!(opt_model, opt)
    selected_sid = _sol200_lite_select_subcases!(opt_model, :min_compliance, opt)

    forward_results = solve_model(opt_model)
    stress_by_eid = _sol200_lite_shell_von_mises_values(forward_results, objective_response)
    sorted_eids = sort!(collect(keys(stress_by_eid)))
    stress_values = Float64[stress_by_eid[eid] for eid in sorted_eids]
    ks_value = _sol200_lite_ks(stress_values; rho=rho)
    peak_value = maximum(stress_values)

    route_summary = Dict{String,Any}(
        "translation_mode" => "stress_ks_response",
        "translated_objective" => "min_stress_ks_response",
        "forward_sol_type" => 101,
        "objective_response_id" => response_id,
        "objective_response_family" => "von_mises",
        "stress_aggregation" => "ks_von_mises",
        "ks_rho" => rho,
        "stress_element_count" => length(stress_values),
        "peak_von_mises" => peak_value,
        "ks_von_mises" => ks_value,
    )
    !isnothing(selected_sid) && (route_summary["selected_subcase"] = selected_sid)

    stress_map = Dict(string(eid) => stress_by_eid[eid] for eid in sorted_eids)
    gradient_result =
        isempty(dvs) ? nothing :
        static_ks_von_mises_design_gradient(forward_results, _sol200_lite_stress_response_spec(objective_response, opt), dvs)
    iteration = Dict{String,Any}(
        "iteration" => 1,
        "objective" => ks_value,
        "stress_ks_response" => ks_value,
        "peak_von_mises" => peak_value,
        "stress_values" => deepcopy(stress_map),
        "solver_diagnostics" => Dict{String,Any}(
            "backend" => forward_results["backend"],
            "formulation" => get(forward_results, "formulation", Dict{String,Any}()),
            "sensitivity" => Dict{String,Any}(
                "response" => "ks_von_mises",
                "gradient_backend" => isnothing(gradient_result) ? "not_computed_response_only" : gradient_result["gradient_backend"],
                "stress_element_count" => length(stress_values),
            ),
        ),
    )
    if !isnothing(gradient_result)
        iteration["gradient"] = deepcopy(gradient_result["gradient"])
        iteration["gradient_norm"] = sqrt(sum(abs2, Float64(v) for v in values(gradient_result["gradient"])))
        iteration["solver_diagnostics"]["sensitivity"]["design_variable_type"] = gradient_result["design_variable_type"]
    end
    opt_result = Dict{String,Any}(
        "objective" => "min_stress_ks_response",
        "history" => [ks_value],
        "iterations" => Any[iteration],
        "stress_ks_response" => ks_value,
        "peak_von_mises" => peak_value,
        "ks_rho" => rho,
        "stress_values" => stress_map,
        "design_variable_count" => length(dvs),
        "converged" => true,
        "n_iter" => 1,
        "termination_reason" => "response_evaluated",
        "model" => opt_model,
    )
    if !isnothing(gradient_result)
        opt_result["gradients"] = deepcopy(gradient_result["gradient"])
        opt_result["design_variable_types"] = sort!(collect(Set(string(dv["type"]) for dv in dvs)))
        opt_result["design_variable_diagnostics"] = deepcopy(gradient_result["design_variable_diagnostics"])
    end

    return Dict(
        "sol_type" => 200,
        "analysis_type" => "SOL200_LITE_STRESS_RESPONSE",
        "optimization" => opt_result,
        "route_summary" => route_summary,
        "forward_sol_type" => forward_results["sol_type"],
        "forward_results" => forward_results,
        "mesh" => get(forward_results, "mesh", Dict{String,Any}()),
        "model" => forward_results["model"],
        "id_map" => forward_results["id_map"],
        "node_coords" => forward_results["node_coords"],
        "solver_diagnostics" => Dict(
            "optimization_iterations" => 1,
            "optimization_termination_reason" => "response_evaluated",
            "forward_sol_type" => forward_results["sol_type"],
        ),
    )
end

function _sol200_lite_translate(model::Dict)
    opt = get(model, "OPTIMIZATION", nothing)
    opt isa Dict{String,Any} || error("SOL 200 deck is missing normalized OPTIMIZATION metadata")

    responses = _sol200_lite_lookup_by_id(get(opt, "responses", Any[]))
    design_vars = _sol200_lite_lookup_by_id(get(opt, "design_variables", Any[]))
    objective_def = get(opt, "objective", nothing)
    objective_def isa AbstractDict || error("SOL 200-lite route requires a DESOBJ objective")

    objective_response_id = Int(objective_def["response_id"])
    haskey(responses, objective_response_id) || error("SOL 200-lite objective response $objective_response_id was not found")
    objective_response = responses[objective_response_id]
    objective_family = get(objective_response, "candidate_response_family", nothing)
    objective_sense = uppercase(strip(string(get(objective_def, "sense", ""))))

    translated_objective, forward_sol_type =
        if objective_family == "compliance" && objective_sense == "MIN"
            (:min_compliance, 101)
        elseif objective_family == "mass" && objective_sense == "MIN"
            (:min_mass_static_response, 101)
        elseif objective_family == "buckling_eigenvalue" && objective_sense == "MAX"
            (:max_buckling, 105)
        else
            error("SOL 200-lite route currently supports DESOBJ(MIN)=compliance, DESOBJ(MIN)=weight/mass on a narrow static subset, or DESOBJ(MAX)=buckling only (DRESP1 $(objective_response_id), family=$(objective_family), sense=$(objective_sense))")
        end

    material_relations = get(opt, "material_relations", Any[])
    if !isempty(material_relations)
        relation_ids = sort!(Int[Int(rel["id"]) for rel in material_relations])
        error("SOL 200-lite route does not yet support DVMREL-driven material optimization (DVMREL1 IDs: $(join(relation_ids, ", ")))")
    end

    property_relations = get(opt, "property_relations", Any[])
    isempty(property_relations) && error("SOL 200-lite route requires supported DVPREL1 property relations")

    relation_ids = Int[]
    kinds_raw = Symbol[]
    property_owner = Dict{Symbol, Dict{Int, Int}}()
    group_specs = Dict{Int, Dict{String,Any}}()

    for relation in property_relations
        relation_id = Int(relation["id"])
        push!(relation_ids, relation_id)
        family = get(relation, "candidate_design_variable_family", nothing)
        family in ("shell_thickness", "bar_area") || error("SOL 200-lite route only supports shell-thickness and bar-area DVPREL1 relations")
        kind = Symbol(family)
        push!(kinds_raw, kind)
        property_id = Int(relation["property_id"])
        owner = get!(property_owner, kind, Dict{Int, Int}())
        if haskey(owner, property_id)
            error("SOL 200-lite route requires at most one supported DVPREL1 relation per active property in sizing family $kind")
        end
        owner[property_id] = relation_id

        coeffs = get(relation, "coefficients", Any[])
        length(coeffs) == 1 || error("SOL 200-lite route requires one DESVAR per supported DVPREL1 relation")
        coef = Float64(coeffs[1]["COEF"])
        _sol200_lite_numeric_equal(coef, 1.0) || error("SOL 200-lite route requires unit DVPREL1 coefficients on the supported subset")
        _sol200_lite_numeric_equal(get(relation, "offset", 0.0), 0.0) || error("SOL 200-lite route requires zero DVPREL1 offsets on the supported subset")

        desvar_id = Int(coeffs[1]["DESVAR_ID"])
        haskey(design_vars, desvar_id) || error("SOL 200-lite route could not find DESVAR $desvar_id referenced by DVPREL1 $relation_id")
        dv = design_vars[desvar_id]
        x_init = Float64(get(dv, "x_init", 0.0))
        group = get!(group_specs, desvar_id) do
            lower_candidates = Float64[]
            upper_candidates = Float64[]
            dv_lower = get(dv, "lower_bound", nothing)
            dv_upper = get(dv, "upper_bound", nothing)
            !isnothing(dv_lower) && push!(lower_candidates, Float64(dv_lower))
            !isnothing(dv_upper) && push!(upper_candidates, Float64(dv_upper))
            Dict{String,Any}(
                "design_var_id" => desvar_id,
                "label" => isempty(strip(string(get(dv, "label", "")))) ? "desvar_$desvar_id" : strip(string(get(dv, "label", ""))),
                "initial_value" => x_init,
                "move_limit" => get(dv, "move_limit", nothing),
                "relation_ids" => Int[],
                "property_ids_by_kind" => Dict{Symbol, Set{Int}}(),
                "lower_candidates" => lower_candidates,
                "upper_candidates" => upper_candidates,
            )
        end
        _sol200_lite_numeric_equal(Float64(group["initial_value"]), x_init) ||
            error("SOL 200-lite route found inconsistent DESVAR initialization for grouped design variable $desvar_id")
        push!(group["relation_ids"], relation_id)
        push!(get!(group["property_ids_by_kind"], kind, Set{Int}()), property_id)
        relation_lower = get(relation, "lower_bound", nothing)
        relation_upper = get(relation, "upper_bound", nothing)
        !isnothing(relation_lower) && push!(group["lower_candidates"], Float64(relation_lower))
        !isnothing(relation_upper) && push!(group["upper_candidates"], Float64(relation_upper))
    end

    kinds = Solver._normalize_sizing_kinds(kinds_raw)
    _sol200_lite_validate_mass_scope(model, kinds; fixed_static_components=(forward_sol_type == 101))

    for kind in kinds
        usage = _sol200_lite_property_usage(model, kind)
        isempty(usage) && error("SOL 200-lite route did not find any elements for sizing family $kind")
        selected_pids = Set{Int}()
        for group in values(group_specs)
            for pid in get(group["property_ids_by_kind"], kind, Set{Int}())
                push!(selected_pids, pid)
            end
        end
        issubset(selected_pids, keys(usage)) || error("SOL 200-lite DVPREL1 references an unused property in sizing family $kind")
        forward_sol_type == 101 || selected_pids == Set(keys(usage)) || error("SOL 200-lite route requires DVPREL1 coverage for every active property in sizing family $kind")
    end

    constraint_summary = Dict{String,Any}()
    mass_target = nothing
    response_constraints = Dict{String,Any}[]
    stress_ks_rho = _sol200_lite_stress_ks_rho(opt)
    if translated_objective == :min_compliance || translated_objective == :max_buckling
        mass_constraints = Dict{String,Any}[]
        for constraint in get(opt, "constraints", Any[])
            response_id = Int(constraint["response_id"])
            haskey(responses, response_id) || error("SOL 200-lite route could not find DCONSTR response $response_id")
            response = responses[response_id]
            family = get(response, "candidate_response_family", nothing)
            if family == "mass" && isnothing(get(constraint, "lower_allowable", nothing)) && !isnothing(get(constraint, "upper_allowable", nothing))
                push!(mass_constraints, constraint)
            else
                error("SOL 200-lite route currently supports exactly one upper-bound WEIGHT/MASS constraint and no other DCONSTR entries on the compliance/buckling subset")
            end
        end
        length(mass_constraints) == 1 || error("SOL 200-lite route requires exactly one upper-bound WEIGHT/MASS constraint")

        mass_constraint = mass_constraints[1]
        mass_target = Float64(mass_constraint["upper_allowable"])
        mass_target > 0.0 || error("SOL 200-lite route requires a positive WEIGHT/MASS upper bound")
        constraint_summary = Dict(
            "constraint_response_id" => Int(mass_constraint["response_id"]),
            "constraint_response_family" => "mass",
            "absolute_mass_target" => mass_target,
        )
    else
        static_constraints = Dict{String,Any}[]
        for constraint in get(opt, "constraints", Any[])
            isnothing(get(constraint, "lower_allowable", nothing)) ||
                error("SOL 200-lite mass-minimization route currently supports upper-bound static constraints only")
            !isnothing(get(constraint, "upper_allowable", nothing)) ||
                error("SOL 200-lite mass-minimization route requires an upper allowable on the routed static constraint")
            response_id = Int(constraint["response_id"])
            haskey(responses, response_id) || error("SOL 200-lite route could not find DCONSTR response $response_id")
            response = responses[response_id]
            family = get(response, "candidate_response_family", nothing)
            family in ("compliance", "displacement", "ks_displacement", "von_mises") ||
                error("SOL 200-lite mass-minimization route only supports upper-bound compliance, displacement, KS displacement, or KS von-Mises constraints on the routed static subset")
            push!(static_constraints, Dict(
                "constraint" => constraint,
                "response" => response,
                "family" => family,
            ))
        end
        !isempty(static_constraints) || error("SOL 200-lite mass-minimization route requires at least one upper-bound compliance, displacement, KS displacement, or KS von-Mises constraint")
        constraint_entries = Dict{String,Any}[]
        for selected_constraint in static_constraints
            response_upper_bound = Float64(selected_constraint["constraint"]["upper_allowable"])
            isfinite(response_upper_bound) || error("SOL 200-lite mass-minimization route requires finite static-response upper bounds")
            response_family, response_spec = _sol200_lite_static_response_spec(selected_constraint["response"]; ks_rho=stress_ks_rho)
            push!(response_constraints, Dict{String,Any}(
                "response_id" => Int(selected_constraint["constraint"]["response_id"]),
                "family" => response_family,
                "spec" => deepcopy(response_spec),
                "upper_bound" => response_upper_bound,
            ))
            entry = Dict{String,Any}(
                "constraint_response_id" => Int(selected_constraint["constraint"]["response_id"]),
                "constraint_response_family" => String(response_family),
                "constraint_response_upper_bound" => response_upper_bound,
            )
            if response_family == :displacement
                entry["constraint_grid"] = Int(response_spec["grid"])
                entry["constraint_dof"] = Int(response_spec["dof"])
            elseif response_family == :ks_displacement
                entry["constraint_grids"] = deepcopy(response_spec["grids"])
                entry["constraint_dof"] = Int(response_spec["dof"])
                entry["constraint_ks_rho"] = Float64(response_spec["rho"])
                entry["constraint_displacement_ref"] = Float64(response_spec["displacement_ref"])
            elseif response_family == :ks_von_mises
                entry["constraint_ks_rho"] = Float64(response_spec["rho"])
                entry["constraint_sigma_ref"] = Float64(response_spec["sigma_ref"])
                entry["constraint_eids"] = deepcopy(response_spec["eids"])
            end
            push!(constraint_entries, entry)
        end
        constraint_summary = Dict(
            "constraint_count" => length(constraint_entries),
            "constraint_responses" => deepcopy(constraint_entries),
        )
        if length(constraint_entries) == 1
            merge!(constraint_summary, constraint_entries[1])
        end
    end

    optimizer_params = get(opt, "optimizer_params", Dict{String,Any}())
    max_iter = Int(round(Float64(get(optimizer_params, "DESMAX", 50))))
    tol = Float64(get(optimizer_params, "CONV1", 1e-3))
    default_move_limit_raw = get(optimizer_params, "DELX", nothing)
    default_move_limit =
        if isnothing(default_move_limit_raw)
            0.2
        else
            value = Float64(default_move_limit_raw)
            value > 0.0 || error("SOL 200-lite route requires DOPTPRM DELX to be positive when provided")
            value
        end
    buckling_mode = _sol200_lite_buckling_mode(optimizer_params)
    buckling_ks_modes = _sol200_lite_buckling_ks_modes(optimizer_params, buckling_mode)
    buckling_cluster_policy = _sol200_lite_buckling_cluster_policy(optimizer_params)
    buckling_cluster_rel_tol, buckling_cluster_abs_tol =
        _sol200_lite_buckling_cluster_tolerances(optimizer_params)
    buckling_mode_tracking, buckling_mode_tracking_candidate_window, buckling_mode_tracking_minimum_mac =
        _sol200_lite_buckling_mode_tracking(optimizer_params)

    grouped_design_variables = Dict{String,Any}[]
    x_min = Float64[]
    x_max = Float64[]
    move_limit = Float64[]
    sorted_group_specs = Dict{String,Any}[]
    for desvar_id in sort!(collect(keys(group_specs)))
        group = group_specs[desvar_id]
        lower_candidates = Float64[group["lower_candidates"]...]
        upper_candidates = Float64[group["upper_candidates"]...]
        group_x_min = isempty(lower_candidates) ? 1e-4 : maximum(lower_candidates)
        group_x_max = isempty(upper_candidates) ? 0.0 : minimum(upper_candidates)
        group_move_limit = isnothing(group["move_limit"]) ? default_move_limit : Float64(group["move_limit"])
        x_init = Float64(group["initial_value"])
        group_x_max > 0.0 && group_x_max + 1e-12 < group_x_min &&
            error("SOL 200-lite route found incompatible lower/upper bounds on grouped design variable $desvar_id")
        x_init + 1e-12 < group_x_min &&
            error("SOL 200-lite route requires DESVAR $desvar_id initial value to satisfy the translated lower bound")
        group_x_max > 0.0 && x_init > group_x_max + 1e-12 &&
            error("SOL 200-lite route requires DESVAR $desvar_id initial value to satisfy the translated upper bound")

        property_ids_by_kind = Dict{String,Any}()
        design_variable_types = String[]
        for kind in sort!(collect(keys(group["property_ids_by_kind"])); by=String)
            push!(design_variable_types, String(kind))
            property_ids_by_kind[String(kind)] = sort!(collect(group["property_ids_by_kind"][kind]))
        end

        group_summary = Dict{String,Any}(
            "design_var_id" => desvar_id,
            "label" => String(group["label"]),
            "design_variable_types" => design_variable_types,
            "relation_ids" => sort!(copy(group["relation_ids"])),
            "property_ids_by_kind" => property_ids_by_kind,
            "initial_value" => x_init,
            "lower_bound" => group_x_min,
            "upper_bound" => group_x_max,
            "move_limit" => group_move_limit,
        )
        push!(grouped_design_variables, deepcopy(group_summary))

        push!(sorted_group_specs, Dict(
            "design_var_id" => desvar_id,
            "label" => String(group["label"]),
            "relation_ids" => sort!(copy(group["relation_ids"])),
            "property_ids_by_kind" => Dict(kind => sort!(collect(ids)) for (kind, ids) in group["property_ids_by_kind"]),
            "initial_value" => x_init,
        ))
        push!(x_min, group_x_min)
        push!(x_max, group_x_max)
        push!(move_limit, group_move_limit)
    end

    route_summary = Dict{String,Any}(
        "translation_mode" => translated_objective == :min_mass_static_response ?
            (length(sorted_group_specs) == 1 ?
                "single_group_static_response_mass_minimization" :
                "multi_group_static_response_mass_minimization") :
            "grouped_sizing_exact_on_supported_subset",
        "translated_objective" => String(translated_objective),
        "forward_sol_type" => forward_sol_type,
        "objective_response_id" => objective_response_id,
        "objective_response_family" => objective_family,
        "design_variable_types" => [String(kind) for kind in kinds],
        "relation_ids" => relation_ids,
        "grouped_design_variable_count" => length(sorted_group_specs),
        "grouped_design_variables" => grouped_design_variables,
        "group_semantics_preserved" => true,
        "default_move_limit" => default_move_limit,
        "max_iter" => max_iter,
        "tol" => tol,
    )
    merge!(route_summary, constraint_summary)
    if translated_objective == :max_buckling
        route_summary["buckling_mode"] = buckling_mode
        route_summary["buckling_mode_selection"] =
            haskey(optimizer_params, "BUCKMODE") ? "DOPTPRM_BUCKMODE" : "default_first_mode"
        route_summary["buckling_cluster_policy"] = buckling_cluster_policy
        route_summary["buckling_cluster_tolerances"] = Dict{String,Float64}(
            "rel_tol" => buckling_cluster_rel_tol,
            "abs_tol" => buckling_cluster_abs_tol,
        )
        route_summary["buckling_mode_tracking"] =
            buckling_mode_tracking ? "previous_solve_mac" : "off"
        route_summary["buckling_mode_tracking_candidate_window"] = buckling_mode_tracking_candidate_window
        route_summary["buckling_mode_tracking_minimum_mac"] = buckling_mode_tracking_minimum_mac
        if haskey(optimizer_params, "KSRHO")
            route_summary["buckling_aggregation"] = "smooth_min_load_factor"
            route_summary["buckling_ks_rho"] = stress_ks_rho
            route_summary["buckling_aggregation_opt_in"] = "DOPTPRM_KSRHO"
            if !isnothing(buckling_ks_modes)
                route_summary["buckling_modes"] = Int.(collect(buckling_ks_modes))
                route_summary["buckling_mode_selection"] =
                    any(!isnothing(match(r"^BUCKM[0-9]+$", uppercase(string(k)))) for k in keys(optimizer_params)) ?
                    "DOPTPRM_BUCKM" :
                    route_summary["buckling_mode_selection"]
            end
        else
            route_summary["buckling_aggregation"] = "first_mode"
        end
    end

    return translated_objective, forward_sol_type, kinds, x_min, x_max, move_limit, max_iter, tol, mass_target, response_constraints, route_summary, sorted_group_specs
end

# Keep untouched properties and their mass in the physical model. Only selected
# elements share the per-element property split used by the grouped optimizer.
function _sol200_lite_static_sizing_scope(model, group_specs, selected_sid)
    selected = Dict(kind => Set{Int}() for kind in (:shell_thickness, :bar_area))
    for group in group_specs, (kind, pids) in group["property_ids_by_kind"]
        union!(selected[kind], pids)
    end
    sizing_model = copy(model)
    fixed_mass = 0.0
    has_fixed = !isempty(get(model,"CONM2s",Dict()))
    for mass in values(get(model,"CONM2s",Dict()))
        m = Float64(mass["M"])
        isfinite(m) && m >= 0 || error("SOL 200-lite requires a finite nonnegative CONM2 mass")
        fixed_mass += m
    end
    for (family,kind) in (("CSHELLs",:shell_thickness),("CBARs",:bar_area),("CBEAMs",:bar_area))
        elements = get(model, family, Dict())
        design = filter(pair -> last(pair)["PID"] in selected[kind], elements)
        length(design) == length(elements) && continue
        has_fixed = true
        sizing_model[family] = design
        fixed = (el for (eid,el) in elements if !haskey(design,eid))
        if family == "CSHELLs"
            fixed_mass += _sol200_lite_shell_mass(model; elements=fixed, fixed_components=true)
        else
            for el in fixed
                prop = model["PBARLs"][string(el["PID"])]
                mat = model["MATs"][string(prop["MID"])]
                fixed_mass += Solver._bar_element_length(el,model) *
                    (Float64(prop["A"]) * Float64(get(mat,"RHO",0.0)) + Float64(get(prop,"NSM",0.0)))
            end
        end
    end
    if has_fixed
        load = Solver._adjoint_subcase_load_id(model, selected_sid)
        Solver._adjoint_guard_load_derivatives!(model, load,
            [Dict("type"=>String(kind)) for (kind,pids) in selected if !isempty(pids)])
    end
    isfinite(fixed_mass) && fixed_mass >= 0 || error("SOL 200-lite fixed component mass is invalid")
    return sizing_model, fixed_mass
end

function _solve_sol200_lite(model::Dict)
    stress_route = _sol200_lite_stress_objective(model)
    !isnothing(stress_route) && return _solve_sol200_lite_stress_response(model, stress_route)
    _sol200_lite_has_only_pcomp_ply_relations(model) && return _solve_sol200_lite_pcomp_ply_optimization(model)
    _sol200_lite_has_only_material_relations(model) && return _solve_sol200_lite_material_optimization(model)

    translated_objective, forward_sol_type, kinds, x_min, x_max, move_limit, max_iter, tol, mass_target, response_constraints, route_summary, group_specs =
        _sol200_lite_translate(model)

    opt_model = deepcopy(model)
    opt_model["SOL"] = forward_sol_type
    opt_model["CASE_CONTROL"]["SOL"] = forward_sol_type
    selected_sid = _sol200_lite_select_subcases!(opt_model, translated_objective, opt_model["OPTIMIZATION"])
    if !isnothing(selected_sid)
        route_summary["selected_subcase"] = selected_sid
    end

    membership_by_kind = Dict{Symbol, Dict{Int, Vector{Int}}}()
    for kind in kinds
        membership_by_kind[kind] = _sol200_lite_property_membership(opt_model, kind)
    end

    for group in group_specs
        for (kind, pids) in group["property_ids_by_kind"]
            for pid in pids
                _sol200_lite_apply_group_initial_value!(opt_model, kind, pid, group["initial_value"])
            end
        end
    end

    sizing_model, fixed_component_mass = forward_sol_type == 101 ?
        _sol200_lite_static_sizing_scope(opt_model, group_specs, selected_sid) : (opt_model, 0.0)
    vars = Solver._prepare_sizing_variable_data!(sizing_model, kinds)
    haskey(sizing_model, "_optimization") && (opt_model["_optimization"] = sizing_model["_optimization"])
    isempty(vars) && error("SOL 200-lite route did not produce any active sizing variables")
    var_lookup = Dict{Tuple{Symbol, Int}, Solver.SizingVarData}()
    for var in vars
        var_lookup[(var.kind, var.eid)] = var
    end

    grouped_vars = Solver.SizingGroupData[]
    for group in group_specs
        members = Solver.SizingVarData[]
        active_element_count_by_kind = Dict{String,Any}()
        for kind in sort!(collect(keys(group["property_ids_by_kind"])); by=String)
            member_eids = Int[]
            for pid in group["property_ids_by_kind"][kind]
                append!(member_eids, get(membership_by_kind[kind], pid, Int[]))
            end
            sort!(member_eids)
            unique!(member_eids)
            active_element_count_by_kind[String(kind)] = length(member_eids)
            for eid in member_eids
                haskey(var_lookup, (kind, eid)) ||
                    error("SOL 200-lite route could not map grouped design variable $(group["design_var_id"]) onto active element $eid in sizing family $kind")
                push!(members, var_lookup[(kind, eid)])
            end
        end

        sort!(members, by=var -> (String(var.kind), var.eid, var.pid_new))
        isempty(members) && error("SOL 200-lite route found no active split properties for grouped design variable $(group["design_var_id"])")
        mass_coeff = sum(var.mass_coeff for var in members)
        fixed_mass = sum(var.fixed_mass for var in members)
        push!(grouped_vars, Solver.SizingGroupData(
            String(group["label"]),
            Int(group["design_var_id"]),
            members,
            Float64(group["initial_value"]),
            Int[group["relation_ids"]...],
            Dict(kind => Int[ids...] for (kind, ids) in group["property_ids_by_kind"]),
            mass_coeff,
            fixed_mass,
        ))
        for entry in get(route_summary, "grouped_design_variables", Any[])
            if Int(entry["design_var_id"]) == Int(group["design_var_id"])
                entry["active_element_count_by_kind"] = deepcopy(active_element_count_by_kind)
                entry["member_count"] = length(members)
            end
        end
    end

    variable_mass_initial = sum(grouped_var.x0 * grouped_var.mass_coeff for grouped_var in grouped_vars)
    fixed_mass_initial = fixed_component_mass + sum(grouped_var.fixed_mass for grouped_var in grouped_vars)
    route_summary["fixed_component_mass"] = fixed_component_mass
    total_mass_initial = variable_mass_initial + fixed_mass_initial
    variable_mass_initial > 0.0 || error("SOL 200-lite route could not compute a positive initial sizing mass")
    route_summary["variable_mass_initial"] = variable_mass_initial
    route_summary["fixed_mass_initial"] = fixed_mass_initial
    route_summary["total_mass_initial"] = total_mass_initial

    opt_result = if translated_objective == :min_mass_static_response
        if length(grouped_vars) == 1
            route_summary["single_group_exact_search"] = true
            route_summary["grouped_design_variable_count"] = 1
            Solver.optimize_grouped_single_variable_mass_minimization(
                opt_model, solve_model, grouped_vars[1];
                fixed_mass=fixed_mass_initial,
                response_constraints=response_constraints,
                x_min=Float64(x_min[1]),
                x_max=Float64(x_max[1]),
                max_iter=max_iter,
                tol=tol,
            )
        else
            route_summary["single_group_exact_search"] = false
            route_summary["multi_group_response_search"] = true
            route_summary["multi_group_constraint_search"] = length(response_constraints) > 1
            Solver.optimize_grouped_static_response_mass_minimization(
                opt_model, solve_model, grouped_vars;
                fixed_mass=fixed_mass_initial,
                response_constraints=response_constraints,
                x_min=x_min,
                x_max=x_max,
                max_iter=max_iter,
                tol=tol,
                move_limit=move_limit,
            )
        end
    else
        if fixed_component_mass > 0
            minimum_mass = fixed_mass_initial + sum(group.mass_coeff * lower for (group,lower) in zip(grouped_vars,x_min))
            minimum_mass > mass_target && !_sol200_lite_numeric_equal(minimum_mass, mass_target) &&
                error("SOL 200-lite mass target $mass_target is below the minimum feasible mass $minimum_mass with the fixed components")
        end
        effective_variable_mass_target = max(mass_target - fixed_mass_initial, 0.0)
        vol_frac = mass_target / total_mass_initial
        route_summary["effective_variable_mass_target"] = effective_variable_mass_target
        route_summary["vol_frac"] = vol_frac
        Solver.optimize_grouped_sizing(opt_model, solve_model, grouped_vars;
            fixed_mass=fixed_mass_initial,
            objective=translated_objective,
            x_min=x_min,
            x_max=x_max,
            vol_frac=Float64(vol_frac),
            max_iter=max_iter,
            tol=tol,
            move_limit=move_limit,
            buckling_ks_rho=translated_objective == :max_buckling ? get(route_summary, "buckling_ks_rho", nothing) : nothing,
            buckling_ks_modes=translated_objective == :max_buckling ? get(route_summary, "buckling_modes", nothing) : nothing,
            buckling_mode=translated_objective == :max_buckling ? Int(get(route_summary, "buckling_mode", 1)) : 1,
            buckling_cluster_policy=translated_objective == :max_buckling ? get(route_summary, "buckling_cluster_policy", "current_mode") : "current_mode",
            buckling_cluster_rel_tol=translated_objective == :max_buckling ? Float64(get(get(route_summary, "buckling_cluster_tolerances", Dict{String,Any}()), "rel_tol", 1e-8)) : 1e-8,
            buckling_cluster_abs_tol=translated_objective == :max_buckling ? Float64(get(get(route_summary, "buckling_cluster_tolerances", Dict{String,Any}()), "abs_tol", 1e-10)) : 1e-10,
            buckling_mode_tracking=translated_objective == :max_buckling && get(route_summary, "buckling_mode_tracking", "off") != "off",
            buckling_mode_tracking_candidate_window=translated_objective == :max_buckling ? Int(get(route_summary, "buckling_mode_tracking_candidate_window", 1)) : 1,
            buckling_mode_tracking_minimum_mac=translated_objective == :max_buckling ? Float64(get(route_summary, "buckling_mode_tracking_minimum_mac", 0.0)) : 0.0)
    end

    if translated_objective == :min_mass_static_response
        mass_polish = get(opt_result, "mass_polish", nothing)
        if mass_polish isa AbstractDict
            route_summary["mass_polish_attempted"] = Bool(get(mass_polish, "attempted", false))
            route_summary["mass_polish_applied"] = Bool(get(mass_polish, "applied", false))
            route_summary["used_nonmonotone_mass_fallback"] = Bool(get(mass_polish, "fallback_due_to_nonmonotone_route", false))
            route_summary["mass_polish_iterations"] = Int(get(mass_polish, "n_iter", 0))
        end
    end

    forward_results = solve_model(opt_result["model"])
    route_summary["final_forward_sol_type"] = forward_results["sol_type"]

    return Dict(
        "sol_type" => 200,
        "analysis_type" => "SOL200_LITE_OPTIMIZATION",
        "optimization" => opt_result,
        "route_summary" => route_summary,
        "forward_sol_type" => forward_results["sol_type"],
        "forward_results" => forward_results,
        "mesh" => get(forward_results, "mesh", Dict{String,Any}()),
        "model" => forward_results["model"],
        "id_map" => forward_results["id_map"],
        "node_coords" => forward_results["node_coords"],
        "solver_diagnostics" => Dict(
            "optimization_iterations" => get(opt_result, "n_iter", 0),
            "optimization_termination_reason" => get(opt_result, "termination_reason", ""),
            "forward_sol_type" => forward_results["sol_type"],
        ),
    )
end

# ============================================================================
# Stage 2: Model Dict → Solver → Results Dict
# ============================================================================

function _jfem_env_bool(name::AbstractString, default::Bool)
    raw = lowercase(strip(get(ENV, name, default ? "true" : "false")))
    raw in ("1", "true", "yes", "on") && return true
    raw in ("0", "false", "no", "off") && return false
    return default
end

function _sol101_has_unsymmetric_pcomp(model::Dict)
    for prop in values(get(model, "PSHELLs", Dict()))
        get(prop, "TYPE", "") == "PCOMP_CLT" || continue
        Bmb = get(prop, "Bmb", nothing)
        Bmb === nothing && continue
        try
            maximum(abs, Bmb) > 1.0e-30 && return true
        catch
            return true
        end
    end
    return false
end

function _sol101_has_transverse_celas_support(model::Dict)
    for spring in values(get(model, "CELASs", Dict()))
        c1 = Int(get(spring, "C1", 0))
        c2 = Int(get(spring, "C2", 0))
        g1 = Int(get(spring, "G1", 0))
        g2 = Int(get(spring, "G2", 0))
        ((g1 > 0 && c1 == 3) || (g2 > 0 && c2 == 3)) && return true
    end
    return false
end

function _sol101_static_membrane_incomp_enabled(model::Dict)
    _ = model
    if haskey(ENV, "JFEM_SOL101_MEMBRANE_INCOMP")
        return _jfem_env_bool("JFEM_SOL101_MEMBRANE_INCOMP", true)
    end
    return true
end

"""
    solve_model(model::Dict) -> Dict

Run the FEM solver on the model Dict and return a results Dict.
No file I/O is performed. The model Dict must contain all required fields
(as produced by bdf_to_model or deserialized from JSON).

Returns a Dict with keys:
  - "sol_type" => Int (101, 103, 105, or experimental 106)
  - "mesh"     => Dict with node/element tables for export
  - ... solution-specific results (displacements, eigenvalues, etc.)
"""
function solve_model(model::Dict)
    _require_import_analysis(model)
    backend = backend_from_model(model)
    if backend isa ReferenceParityBackend && _model_has_cquadr_shells(model)
        forced_model = deepcopy(model)
        forced_model["backend"] = JFEM_BACKEND_TACS
        results = solve_model(TACSFormulationBackend(), forced_model)
        results["requested_backend"] = backend_name(backend)
        results["backend_forced_by"] = "CQUADR"
        results["backend_selection_note"] = "CQUADR shell elements are always formulated through the TACS backend."
        diagnostics = get(results, "solver_diagnostics", nothing)
        if diagnostics isa AbstractDict
            diagnostics["requested_backend"] = backend_name(backend)
            diagnostics["backend_forced_by"] = "CQUADR"
        elseif diagnostics isa AbstractVector
            push!(diagnostics, Dict{String,Any}(
                "phase" => "backend_selection",
                "backend" => results["backend"],
                "requested_backend" => backend_name(backend),
                "backend_forced_by" => "CQUADR",
            ))
        elseif diagnostics === nothing
            results["solver_diagnostics"] = Dict{String,Any}(
                "backend" => results["backend"],
                "requested_backend" => backend_name(backend),
                "backend_forced_by" => "CQUADR",
            )
        end
        return results
    end
    return solve_model(backend, model)
end

function _model_has_cquadr_shells(model::AbstractDict)::Bool
    for (_, el_any) in get(model, "CSHELLs", Dict())
        el = el_any::AbstractDict
        uppercase(string(get(el, "TYPE", ""))) == "CQUADR" && return true
    end
    return false
end

function _subcase_mpc_selection(cc, sub)
    global_mpc = get(cc, "MPC", get(get(cc, "GLOBAL", Dict()), "MPC", nothing))
    raw = get(sub, "MPC", global_mpc)
    sid = raw === nothing ? nothing :
        (raw isa Number ? Int(raw) : parse(Int, strip(string(raw))))
    sid === nothing || sid > 0 || throw(ArgumentError("MPC selections must be positive set IDs"))
    return sid
end

function _model_for_mpc_selection(model::Dict, sid)
    haskey(model, "_active_mpc_id") && model["_active_mpc_id"] === sid && return model
    scoped = copy(model)
    scoped["_active_mpc_id"] = sid
    return scoped
end

function _model_with_selected_mpc(model::Dict; allow_subcase_changes::Bool=false)
    cc = get(model, "CASE_CONTROL", Dict())
    normalized = [_subcase_mpc_selection(cc, sub) for sub in values(get(cc, "SUBCASES", Dict()))]
    isempty(normalized) && push!(normalized, _subcase_mpc_selection(cc, Dict()))
    allow_subcase_changes || length(unique(normalized)) == 1 || throw(ArgumentError(
        "Different MPC selections across subcases require separate stiffness assemblies. Run those selections as separate models; JFEM will not combine their constraints."))
    # A changing SOL105 selection is assembled separately for each preload
    # and perturbation below. This first assembly is only a reusable seed.
    return _model_for_mpc_selection(model, first(normalized))
end

function solve_model(backend::TACSFormulationBackend, model::Dict)
    _require_import_analysis(model)
    return _solve_model_tacs(backend, _model_with_selected_mpc(model))
end

function _solve_model_tacs(backend::TACSFormulationBackend, model::Dict)
    if get(model,"PARAM_JFFOLLOW",0)==1 && any(force->uppercase(string(get(force,"FLLW","")))=="ROT",get(model,"FORCEs",[]))
        throw(ArgumentError("PARAM,JFFOLLOW with FORCE ROT requires the native Reference-parity SOL101/SOL106 backend; the TACS backend does not implement follower load stiffness."))
    end
    sol_type = _canonical_sol_type(get(model, "SOL", get(get(model, "CASE_CONTROL", Dict()), "SOL", 101)))
    if _model_has_temperature_dependent_mat1(model)
        cc = get(model,"CASE_CONTROL",Dict())
        selections = collect(values(get(cc,"SUBCASES",Dict())))
        isempty(selections) && push!(selections,Dict{String,Any}())
        any(sub->Solver._subcase_temp_load_sid(sub,cc) !== nothing,selections) && error(
            "TACS-formulation SOL$sol_type does not support temperature-dependent MAT1 reassembly; select the Reference-parity backend.")
    end
    t_solve_start = time_ns()
    results =
        if sol_type == 101
            _solve_tacs_sol101(model)
        elseif sol_type == 103
            _solve_tacs_sol103(model)
        elseif sol_type == 105
            _solve_tacs_sol105(model)
        elseif sol_type == 106
            _solve_tacs_sol106(model)
        elseif sol_type == 200
            _solve_sol200_lite(model)
        else
            error("JFEM backend '$(backend_name(backend))' currently supports SOL 101, SOL 103, SOL 105, SOL 106, and SOL 200-lite only; got SOL $sol_type.")
        end
    results["input_sol_type"] = get(model, "SOL", get(get(model, "CASE_CONTROL", Dict()), "SOL", 101))
    existing_timings = get(results, "timings", Dict{String,Any}())
    merged_timings = Dict{String,Any}()
    if existing_timings isa AbstractDict
        for (k, v) in existing_timings
            merged_timings[string(k)] = v
        end
    end
    merged_timings["solve"] = (time_ns() - t_solve_start) * 1e-9
    results["timings"] = merged_timings
    attach_backend_metadata!(results, backend)
    return results
end

function solve_model(backend::ReferenceParityBackend, model::Dict)
    _require_import_analysis(model)
    cc = get(model, "CASE_CONTROL", Dict())
    sol = _canonical_sol_type(get(model, "SOL", get(cc, "SOL", 101)))
    return _solve_model_parity(backend,
        _model_with_selected_mpc(model; allow_subcase_changes=(sol == 105)))
end

function _solve_model_parity(backend::ReferenceParityBackend, model::Dict)
    t_solve_start = time_ns()
    cc = model["CASE_CONTROL"]
    raw_sol_type = get(model, "SOL", get(cc, "SOL", 101))
    sol_type = _canonical_sol_type(raw_sol_type)
    sol_type in (101, 103, 105, 106, 200) || throw(ArgumentError(
        "Unsupported solution SOL $sol_type; supported sequences are 101, 103, 105, 106 and 200-lite"))
    if sol_type == 200
        results = _solve_sol200_lite(model)
        attach_backend_metadata!(results, backend)
        results["input_sol_type"] = raw_sol_type
        results["timings"] = Dict{String,Any}(
            "solve" => (time_ns() - t_solve_start) * 1e-9,
        )
        return results
    end
    sol105_snorm_angle = sol_type == 105 ? Solver.sol105_snorm_angle_override() : nothing

    # --- Assemble global stiffness ---
    t_asm = time_ns()
    static_membrane_incomp =
        if sol_type == 105
            Solver.sol105_static_membrane_incomp_enabled()
        elseif sol_type == 101
            _sol101_static_membrane_incomp_enabled(model)
        else
            true
        end
    K, id_map, X, ndof, node_R, max_elem_stiff, rbe3_map, snorm_normals, orig_diag = Solver.assemble_stiffness(
        model; snorm_angle_override=sol105_snorm_angle,
        membrane_incomp=static_membrane_incomp,
        sol105_context=(sol_type == 105),
        sol101_context=(sol_type == 101),
    )
    t_asm_K = (time_ns() - t_asm) * 1e-9

    K_eig = K
    t_asm_Keig = 0.0

    sorted_sids = sort(collect(keys(cc["SUBCASES"])))

    # --- Build mesh tables for output ---
    mesh = _build_mesh_output(model, id_map, X)

    # --- Dispatch to solution type ---
    t_disp = time_ns()
    results = if sol_type == 105
        _solve_sol105(model, cc, K, K_eig, id_map, X, ndof, node_R,
            max_elem_stiff, rbe3_map, snorm_normals, orig_diag,
            sorted_sids, sol105_snorm_angle, mesh)
    elseif sol_type == 103
        _solve_sol103(model, cc, K, id_map, X, ndof, node_R,
            max_elem_stiff, rbe3_map, orig_diag, sorted_sids, mesh)
    elseif sol_type == 106
        _solve_sol106(model, cc, K, id_map, X, ndof, node_R,
            max_elem_stiff, rbe3_map, snorm_normals, orig_diag,
            sorted_sids, sol105_snorm_angle, mesh)
    else
        _solve_sol101(model, cc, K, id_map, X, ndof, node_R,
            max_elem_stiff, rbe3_map, snorm_normals, orig_diag,
            sorted_sids, mesh)
    end
    t_dispatch = (time_ns() - t_disp) * 1e-9

    results["input_sol_type"] = raw_sol_type
    existing_timings = get(results, "timings", Dict{String,Any}())
    merged_timings = Dict{String,Any}()
    if existing_timings isa AbstractDict
        for (k, v) in existing_timings
            merged_timings[string(k)] = v
        end
    end
    merge!(merged_timings, Dict{String,Any}(
        "assembly_K"    => t_asm_K,
        "assembly_Keig" => t_asm_Keig,
        "solve_cases"   => t_dispatch,
        "solve"         => (time_ns() - t_solve_start) * 1e-9,
    ))
    results["timings"] = merged_timings
    attach_backend_metadata!(results, backend)
    return results
end

include("nonlinear_controls.jl")

function _solve_sol106(model, cc, K, id_map, X, ndof, node_R,
                       max_elem_stiff, rbe3_map, snorm_normals, orig_diag,
                       sorted_sids, sol106_snorm_angle, mesh;
                       geometric_stiffness_builder=nothing,
                       nonlinear_state_builder=nothing)
    println("\n>>> SOL 106 Experimental Geometric Nonlinear Static Analysis")

    nl_residual_raw = lowercase(strip(string(get(model, "PARAM_NLRESMODEL", "tangent_operator"))))
    nl_residual_model =
        if nl_residual_raw in ("tangent", "tangent_operator", "keff", "linear_plus_geometric")
            :tangent_operator
        else
            :secant_geometric
        end
    nl_method_raw = lowercase(strip(string(get(model, "PARAM_NLMETHOD", "auto"))))
    nl_method =
        if nl_method_raw in ("formal", "formal_shell_green_lagrange", "green_lagrange",
                             "formal_shell_von_karman", "formal_von_karman", "formal_shell_vk")
            :formal_shell_green_lagrange
        elseif nl_method_raw in ("corot", "corotational", "corotational_shell")
            :corotational_shell
        elseif nl_method_raw in ("legacy", "legacy_geometric")
            :legacy_geometric
        elseif nl_method_raw in ("", "auto")
            :auto
        else
            throw(ArgumentError("Unsupported SOL106 NLMETHOD=$nl_method_raw; use AUTO, COROT, FORMAL or LEGACY"))
        end

    subcases_results = []
    solver_diagnostics = Any[]
    last_Kg = spzeros(ndof, ndof)
    last_K = K

    for sid in sorted_sids
        sub = cc["SUBCASES"][sid]
        controls = _sol106_controls(model, cc, sub, sid)
        println(">>> Solving Nonlinear Subcase $sid...")
        load_id = get(sub, "LOAD", nothing)
        spc_id = get(sub, "SPC", nothing)
        temp_load_id = Solver._subcase_temp_load_sid(sub, cc)
        needs_temp_reassembly = !isnothing(temp_load_id) && _model_has_temperature_dependent_mat1(model)

        K_sub = K
        id_map_sub = id_map
        X_sub = X
        ndof_sub = ndof
        node_R_sub = node_R
        max_elem_stiff_sub = max_elem_stiff
        rbe3_map_sub = rbe3_map
        snorm_normals_sub = snorm_normals
        orig_diag_sub = orig_diag

        run_subcase = function ()
            if needs_temp_reassembly
                K_sub, id_map_sub, X_sub, ndof_sub, node_R_sub, max_elem_stiff_sub, rbe3_map_sub, snorm_normals_sub, orig_diag_sub =
                    Solver.assemble_stiffness(model)
            end
            return Solver.solve_nonlinear_static(
                K_sub, ndof_sub, model, id_map_sub, X_sub, load_id, spc_id, node_R_sub;
                load_steps=controls.load_steps,
                max_iter=controls.max_iter,
                tol=controls.tol,
                relaxation=controls.relaxation,
                residual_tol=controls.residual_tol,
                work_tol=controls.work_tol,
                convergence_criteria=controls.convergence_criteria,
                intermediate_output=controls.intermediate_output,
                residual_model=nl_residual_model,
                nonlinear_method=nl_method,
                line_search_max_backtracks=controls.line_search_max_backtracks,
                line_search_reduction=controls.line_search_reduction,
                max_cutbacks=controls.max_cutbacks,
                cutback_reduction=controls.cutback_reduction,
                step_growth=controls.step_growth,
                max_elem_stiff=max_elem_stiff_sub,
                rbe3_map=rbe3_map_sub,
                snorm_normals=snorm_normals_sub,
                orig_diag=orig_diag_sub,
                temp_load_id=temp_load_id,
                geometric_stiffness_builder=geometric_stiffness_builder,
                nonlinear_state_builder=nonlinear_state_builder,
            )
        end

        t_sc = time_ns()
        u, stresses, sub_res, u_analysis, fixed_dofs_sc, Kg =
            !isnothing(temp_load_id) ?
                _with_active_temperature_material(model, temp_load_id, run_subcase) :
                run_subcase()
        wall_seconds = (time_ns() - t_sc) * 1e-9
        sub_res["nonlinear_diagnostics"]["resolved_controls"] = controls.metadata
        last_K = K_sub
        last_Kg = Kg
        push!(solver_diagnostics, Dict(
            "sid" => sid,
            "details" => get(sub_res, "nonlinear_diagnostics", Dict{String,Any}()),
        ))

        push!(subcases_results, Dict(
            "sid" => sid,
            "displacements" => sub_res["displacements"],
            "spc_forces" => sub_res["spc_forces"],
            "forces" => sub_res["forces"],
            "forces_bilin" => get(sub_res, "forces_bilin", Dict("quad4" => Any[], "tria3" => Any[])),
            "stresses" => sub_res["stresses"],
            "strains" => sub_res["strains"],
            "solver_diagnostics" => get(sub_res, "solver_diagnostics", Dict{String,Any}()),
            "nonlinear_diagnostics" => get(sub_res, "nonlinear_diagnostics", Dict{String,Any}()),
            "nonlinear_intermediate_results" => get(sub_res, "nonlinear_intermediate_results", Any[]),
            "nonlinear_rotation_coordinates" => get(sub_res,"nonlinear_rotation_coordinates",nothing),
            "raw_displacement" => collect(u),
            "element_vonmises" => stresses,
            "u_analysis" => u_analysis,
            "fixed_dofs" => fixed_dofs_sc,
            "K" => K_sub,
            "id_map" => id_map_sub,
            "node_coords" => X_sub,
            "node_R" => node_R_sub,
            "temp_load_id" => temp_load_id,
            "wall_seconds" => wall_seconds,
        ))
    end

    return Dict(
        "sol_type" => 106,
        "subcases" => subcases_results,
        "solver_diagnostics" => solver_diagnostics,
        "mesh" => mesh,
        "model" => model,
        "id_map" => id_map,
        "node_coords" => X,
        "K" => last_K,
        "Kg" => last_Kg,
        "ndof" => ndof,
        "node_R" => node_R,
        "rbe3_map" => rbe3_map,
    )
end

"""
    solve_model_json(model_json::String) -> String

Solve from JSON input and return JSON output.
Convenience wrapper for cross-language interop.
"""
function solve_model_json(model_json::String)
    model = JSON.parse(model_json)
    results = solve_model(model)
    return JSON.json(results)
end

# ============================================================================
# SOL 101: Linear Static
# ============================================================================
function _solve_sol101(model, cc, K, id_map, X, ndof, node_R,
                       max_elem_stiff, rbe3_map, snorm_normals, orig_diag,
                       sorted_sids, mesh)
    println("\n>>> SOL 101 Linear Static Analysis")

    subcases_results = []
    last_K = K
    linear_solve_cache = ndof >= Solver.linear_solve_cache_min_ndof() ? Solver.create_linear_solve_cache() : nothing
    for sid in sorted_sids
        sub = cc["SUBCASES"][sid]
        println(">>> Solving Subcase $sid...")
        load_id = get(sub, "LOAD", nothing)
        spc_id = get(sub, "SPC", nothing)
        temp_load_id = Solver._subcase_temp_load_sid(sub, cc)
        needs_temp_reassembly = !isnothing(temp_load_id) && _model_has_temperature_dependent_mat1(model)

        K_sub = K
        id_map_sub = id_map
        X_sub = X
        ndof_sub = ndof
        node_R_sub = node_R
        max_elem_stiff_sub = max_elem_stiff
        rbe3_map_sub = rbe3_map
        snorm_normals_sub = snorm_normals
        orig_diag_sub = orig_diag

        run_subcase = function ()
            if needs_temp_reassembly
                K_sub, id_map_sub, X_sub, ndof_sub, node_R_sub, max_elem_stiff_sub, rbe3_map_sub, snorm_normals_sub, orig_diag_sub =
                    Solver.assemble_stiffness(model)
            end
            return Solver.solve_case(
                K_sub, ndof_sub, model, id_map_sub, X_sub, load_id, spc_id, node_R_sub;
                max_elem_stiff=max_elem_stiff_sub, rbe3_map=rbe3_map_sub,
                snorm_normals=snorm_normals_sub, orig_diag=orig_diag_sub,
                temp_load_id=temp_load_id, linear_cache=linear_solve_cache)
        end

        t_sc = time_ns()
        u, stresses, sub_res, u_analysis, fixed_dofs_sc =
            !isnothing(temp_load_id) ?
                _with_active_temperature_material(model, temp_load_id, run_subcase) :
                run_subcase()
        wall_seconds = (time_ns() - t_sc) * 1e-9
        last_K = K_sub

        # Store raw displacement vector for VTK/binary export
        push!(subcases_results, Dict(
            "sid" => sid,
            "displacements" => sub_res["displacements"],
            "spc_forces" => sub_res["spc_forces"],
            "forces" => sub_res["forces"],
            "forces_bilin" => get(sub_res, "forces_bilin", Dict("quad4" => Any[], "tria3" => Any[])),
            "stresses" => sub_res["stresses"],
            "strains" => sub_res["strains"],
            "solver_diagnostics" => get(sub_res, "solver_diagnostics", Dict{String,Any}()),
            "raw_displacement" => collect(u),
            "element_vonmises" => stresses,
            "u_analysis" => u_analysis,
            "fixed_dofs" => fixed_dofs_sc,
            "K" => K_sub,
            "id_map" => id_map_sub,
            "node_coords" => X_sub,
            "node_R" => node_R_sub,
            "temp_load_id" => temp_load_id,
            "wall_seconds" => wall_seconds,
        ))
        if haskey(sub_res, "raw_residual_analysis")
            subcases_results[end]["raw_residual_analysis"] = sub_res["raw_residual_analysis"]
        end
        if haskey(sub_res, "recovery_diagnostics")
            subcases_results[end]["recovery_diagnostics"] = sub_res["recovery_diagnostics"]
        end
    end

    return Dict(
        "sol_type" => 101,
        "subcases" => subcases_results,
        "mesh" => mesh,
        "model" => model,      # pass through for export functions that need it
        "id_map" => id_map,
        "node_coords" => X,
        "K" => last_K,
        "ndof" => ndof,
        "node_R" => node_R,
        "rbe3_map" => rbe3_map,
    )
end

# ============================================================================
# SOL 103: Normal Modes
# ============================================================================
# Preserve literal EIGRL presence flags before a modal extraction starts.
# The EIGRL contract distinguishes a missing ND from
# the parser's legacy numeric placeholder: V2 with blank ND means all roots
# in the interval, while blank ND without V2 requests the lowest root.
function _resolve_sol103_eigen_request(model, cc, sub, sid::Integer)
    method_raw = let local_method = get(sub, "METHOD", nothing)
        isnothing(local_method) ? get(cc, "METHOD", nothing) : local_method
    end
    if isnothing(method_raw)
        # Retain the existing non-EIGRL programmatic convenience path.
        num_modes = Int(get(sub, "MODES", 10))
        num_modes <= 0 && (num_modes = 10)
        return (method_id=nothing, nd=num_modes, v1=0.0, v2=0.0,
            norm="MASS", v1_specified=false, v2_specified=false,
            nd_specified=false, source="implicit_legacy_modes")
    end
    if !(method_raw isa Real) || !isfinite(method_raw) ||
       !isinteger(method_raw) || method_raw <= 0 || method_raw > typemax(Int)
        throw(ArgumentError("SOL 103 subcase $sid has invalid METHOD=$(repr(method_raw)); expected a positive integer"))
    end
    method_id = Int(method_raw)
    eigrl = _sol105_request_lookup(get(model, "EIGRLs", Dict()), method_id)
    isnothing(eigrl) && throw(ArgumentError(
        "SOL 103 subcase $sid METHOD=$method_id does not reference a supported EIGRL entry; " *
        "an explicit missing or unsupported METHOD cannot use the default mode count"))
    v1 = Float64(get(eigrl, "V1", 0.0))
    v2 = Float64(get(eigrl, "V2", 0.0))
    isfinite(v1) && isfinite(v2) || throw(ArgumentError(
        "SOL 103 EIGRL SID=$method_id requires finite V1 and V2 values"))
    v1_specified = _sol105_request_bool(eigrl, "V1_SPECIFIED", v1 != 0.0)
    v2_specified = _sol105_request_bool(eigrl, "V2_SPECIFIED", v2 != 0.0)
    nd_specified = _sol105_request_bool(eigrl, "ND_SPECIFIED", haskey(eigrl, "ND"))
    if !nd_specified && v2_specified
        throw(ArgumentError(
            "SOL 103 EIGRL SID=$method_id has blank ND and a specified V2: this requests all roots " *
            "in the frequency interval. That complete-interval request is not supported by the " *
            "current modal API; specify an explicit positive ND. The parser's numeric placeholder " *
            "must not silently limit the spectrum."))
    end
    nd = nd_specified ? _sol105_request_count(eigrl, "EIGRL", method_id) : 1
    num_modes = Int(get(sub, "MODES", nd))
    num_modes <= 0 && (num_modes = max(nd,1))
    return (method_id=method_id, nd=num_modes, v1=v1, v2=v2,
        norm=string(get(eigrl, "NORM", "MASS")),
        v1_specified=v1_specified, v2_specified=v2_specified,
        nd_specified=nd_specified, source="EIGRL")
end

function _solve_sol103(model, cc, K, id_map, X, ndof, node_R,
                       max_elem_stiff, rbe3_map, orig_diag, sorted_sids, mesh;
                       modal_mass_builder=nothing)
    println("\n>>> SOL 103 Normal Modes Analysis")

    modal_sids = Int[]
    global_method = get(cc, "METHOD", nothing)
    for sid in sorted_sids
        sub = cc["SUBCASES"][sid]
        method_id = get(sub, "METHOD", global_method)
        if !isnothing(method_id) || isempty(sorted_sids)
            push!(modal_sids, sid)
        end
    end
    if isempty(modal_sids) && !isempty(sorted_sids)
        push!(modal_sids, sorted_sids[1])
    end

    # Resolve every selected request before any modal mass assembly or solve.
    modal_requests = Dict(sid => _resolve_sol103_eigen_request(
        model, cc, cc["SUBCASES"][sid], sid) for sid in modal_sids)

    all_eigenvalues = Float64[]
    all_frequencies = Float64[]
    all_mode_shape_blocks = Matrix{Float64}[]
    all_modal_effective_mass = Any[]
    modal_subcases = Any[]
    modal_case_diagnostics = Any[]
    eigen_solve_cache = ndof >= Solver.eigen_solve_cache_min_ndof() ? Solver.create_eigen_solve_cache() : nothing

    id_map_modal = id_map
    X_modal = X
    first_mass_summary = Dict{String,Any}()
    # Direct solve_model callers retain the public per-node representation.
    # The file runner supplies an explicit output policy: binary, VTK and HDF5
    # exporters consume the raw matrix and do not need millions of node Dicts.
    store_public_mode_shapes = Bool(get(model, "_sol103_store_public_mode_shapes", true))

    for sid in modal_sids
        sub = cc["SUBCASES"][sid]
        request = modal_requests[sid]
        method_id = request.method_id
        num_modes = request.nd
        eigrl_v1 = request.v1
        eigrl_v2 = request.v2
        eigrl_norm = request.norm
        spc_id = get(sub, "SPC", get(cc, "SPC", nothing))
        temp_load_id = Solver._subcase_temp_load_sid(sub, cc)
        needs_temp_reassembly = !isnothing(temp_load_id) && _model_has_temperature_dependent_mat1(model)

        K_sub = K
        id_map_sub = id_map
        X_sub = X
        ndof_sub = ndof
        node_R_sub = node_R
        max_elem_stiff_sub = max_elem_stiff
        rbe3_map_sub = rbe3_map
        orig_diag_sub = orig_diag

        run_modal = function ()
            if needs_temp_reassembly
                K_sub, id_map_sub, X_sub, ndof_sub, node_R_sub, max_elem_stiff_sub, rbe3_map_sub, _, orig_diag_sub =
                    Solver.assemble_stiffness(model)
            end
            return _sol103_modal_mass_matrices(
                model, id_map_sub, X_sub, node_R_sub, ndof_sub,
                rbe3_map_sub, modal_mass_builder)
        end

        modal_mass = needs_temp_reassembly ?
            _with_active_temperature_material(model, temp_load_id, run_modal) :
            run_modal()
        M = modal_mass.eigensolve
        M_physical = modal_mass.physical

        if length(modal_sids) == 1
            println(">>> Solving Normal Modes ($num_modes modes)")
        else
            println(">>> Solving modal subcase $sid ($num_modes mode$(num_modes == 1 ? "" : "s"), METHOD=$(something(method_id, "none")), SPC=$(something(spc_id, "none")))")
        end

        t_modes = time_ns()
        eigenvalues, frequencies, mode_shapes, solver_diagnostics = Solver.solve_modes(
            K_sub, M, ndof_sub, model, id_map_sub, X_sub, spc_id, node_R_sub, num_modes;
            rbe3_map=rbe3_map_sub, max_elem_stiff=max_elem_stiff_sub, orig_diag=orig_diag_sub,
            eigrl_v1=eigrl_v1, eigrl_v2=eigrl_v2, eigrl_norm=eigrl_norm,
            eigen_cache=eigen_solve_cache, return_diagnostics=true)
        modal_wall_seconds = (time_ns() - t_modes) * 1e-9
        if get(solver_diagnostics, "solver_backend", "") == "failed"
            attempts = get(solver_diagnostics, "solver_attempts", Any[])
            reasons = [string(get(attempt, "error", "Unspecified eigensolver failure"))
                for attempt in attempts if get(attempt, "status", "") == "failed"]
            throw(ErrorException("SOL 103 subcase $sid failed to extract eigenvalues: " * join(reasons, "; ")))
        end

        wtmass = Float64(get(model, "PARAM_WTMASS", 1.0))
        total_mass, modal_effective_mass = _pipeline_detail_measure!(
                "modal_mass_metrics", "Compute modal masses and participation") do
            Solver.log_msg("[MODES] Computing physical modal masses and participation for $(length(frequencies)) modes")
            mode_shapes_analysis = _sol103_global_to_analysis_modes(mode_shapes, id_map_sub, node_R_sub)
            _sol103_modal_mass_metrics(
                M_physical, mode_shapes_analysis, frequencies,
                id_map_sub, node_R_sub, ndof_sub)
        end

        if length(modal_sids) > 1
            println(">>> SOL 103 modal subcase $sid results")
        end
        _print_sol103_results(eigenvalues, frequencies, total_mass, wtmass, modal_effective_mass)

        mass_summary = Dict(
            "total_mass_x" => total_mass[1],
            "total_mass_y" => total_mass[2],
            "total_mass_z" => total_mass[3],
            "wtmass" => wtmass,
            "shell_mass_formulation" => Solver.sol103_shell_mass_formulation_name(model),
            "shell_inertia_policy" => modal_mass_builder === nothing ? "reference_surface" : "custom_backend",
        )
        solver_diagnostics["shell_mass_formulation"] = mass_summary["shell_mass_formulation"]
        solver_diagnostics["shell_inertia_policy"] = mass_summary["shell_inertia_policy"]
        solver_diagnostics["modal_effective_mass_frame"] =
            "global_translation_in_analysis_dof_frame"
        solver_diagnostics["modal_generalized_mass"] =
            [m["generalized_mass"] for m in modal_effective_mass]
        mode_shapes_out = if store_public_mode_shapes
            _pipeline_detail_measure!("modal_output", "Prepare modal result tables"; category="preparation") do
                _mode_shapes_to_list(mode_shapes, id_map_sub)
            end
        else
            Solver.log_msg("[MODES] Keeping $(size(mode_shapes, 2)) mode shapes in the binary-ready matrix; per-node JSON tables were not requested")
            Any[]
        end

        push!(modal_subcases, Dict(
            "sid" => sid,
            "method_id" => method_id,
            "requested_modes" => num_modes,
            "spc_id" => spc_id,
            "temp_load_id" => temp_load_id,
            "eigenvalues" => collect(eigenvalues),
            "frequencies" => collect(frequencies),
            "mode_shapes" => mode_shapes_out,
            "mass_summary" => mass_summary,
            "modal_effective_mass" => modal_effective_mass,
            "solver_diagnostics" => solver_diagnostics,
            "_raw_mode_shapes" => mode_shapes,
            "wall_seconds" => modal_wall_seconds,
        ))
        push!(modal_case_diagnostics, Dict(
            "sid" => sid,
            "details" => solver_diagnostics,
        ))

        isempty(first_mass_summary) && merge!(first_mass_summary, mass_summary)
        id_map_modal = id_map_sub
        X_modal = X_sub
        push!(all_mode_shape_blocks, mode_shapes)

        for i in eachindex(frequencies)
            push!(all_eigenvalues, eigenvalues[i])
            push!(all_frequencies, frequencies[i])
            push!(all_modal_effective_mass, Dict(
                "mode" => length(all_modal_effective_mass) + 1,
                "sid" => sid,
                "local_mode" => i,
                "freq" => frequencies[i],
                "generalized_mass" => modal_effective_mass[i]["generalized_mass"],
                "meff_x" => modal_effective_mass[i]["meff_x"],
                "meff_y" => modal_effective_mass[i]["meff_y"],
                "meff_z" => modal_effective_mass[i]["meff_z"],
            ))
        end
    end

    combined_mode_shapes = if isempty(all_mode_shape_blocks)
        zeros(ndof, 0)
    elseif length(all_mode_shape_blocks) == 1
        only(all_mode_shape_blocks)
    else
        hcat(all_mode_shape_blocks...)
    end
    # Reuse the already constructed tables rather than constructing another
    # full set of per-node Dicts for the top-level compatibility view.
    combined_mode_shapes_out = if !store_public_mode_shapes || isempty(modal_subcases)
        Any[]
    elseif length(modal_subcases) == 1
        modal_subcases[1]["mode_shapes"]
    else
        vcat((sc["mode_shapes"] for sc in modal_subcases)...)
    end
    top_level_diagnostics = length(modal_subcases) == 1 ?
        modal_subcases[1]["solver_diagnostics"] :
        modal_case_diagnostics

    return Dict(
        "sol_type" => 103,
        "eigenvalues" => collect(all_eigenvalues),
        "frequencies" => collect(all_frequencies),
        "mode_shapes" => combined_mode_shapes_out,
        "mode_shape_storage" => Dict{String,Any}(
            "public_list_stored" => store_public_mode_shapes,
            "raw_matrix_stored" => true,
            "policy" => haskey(model, "_sol103_store_public_mode_shapes") ? "explicit_file_output_policy" : "public_solver_api_default",
        ),
        "mass_summary" => first_mass_summary,
        "modal_effective_mass" => all_modal_effective_mass,
        "solver_diagnostics" => top_level_diagnostics,
        "subcases" => modal_subcases,
        "mesh" => mesh,
        "model" => model,
        "id_map" => id_map_modal,
        "node_coords" => X_modal,
        "_raw_mode_shapes" => combined_mode_shapes,  # kept for binary export, not serialized to JSON
    )
end

# ============================================================================
# SOL 105: static-preload element recovery (for .jfem export)
#
# Recovers the static reference subcase's per-element shell results (von Mises
# stress, an equivalent membrane strain, and a strain-energy density proxy) from
# the static displacement `u_static`. Returns a Dict eid=>(vm, eps, sed) plus the
# global static displacement vector, both ready for the v5 .jfem STATIC block.
# Pure post-processing - it does NOT touch the solved state.
# ============================================================================
function _recover_sol105_static_fields(model, id_map, X, node_R, u_static, snorm_normals;
                                      recovery_diagnostics=nothing)
    _pipeline_detail_measure!("recovery", "Recover compact preload fields") do
        _recover_sol105_static_fields_impl(model, id_map, X, node_R, u_static, snorm_normals;
                                          recovery_diagnostics)
    end
end
function _recover_sol105_static_fields_impl(model, id_map, X, node_R, u_static, snorm_normals;
                                           recovery_diagnostics=nothing)
    out = Dict{Int,NTuple{3,Float64}}()
    try
        stresses = Dict{Int,Float64}()
        rj = Dict{String,Any}(
            "forces"      => Dict("quad4" => [], "tria3" => []),
            "forces_bilin"=> Dict("quad4" => [], "tria3" => []),
            "stresses"    => Dict("quad4" => [], "tria3" => []),
            "strains"     => Dict("quad4" => [], "tria3" => []),
        )
        Solver.recover_shell_stresses!(model, id_map, X, node_R, u_static, snorm_normals, stresses, rj;
                                      static_fields=out)
        if recovery_diagnostics !== nothing && haskey(rj, "recovery_diagnostics")
            merge!(recovery_diagnostics, rj["recovery_diagnostics"])
        end
    catch err
        @error "SOL105 static field recovery failed" exception=(err, catch_backtrace())
        rethrow()
    end
    return out
end

"""Recover and cache SOL101-compatible fields from a solved SOL105 preload.

This performs result recovery only: the retained displacement, force and
stiffness states are reused without another equilibrium solve. Case-control
output requests are applied by the exporter, leaving this raw cache reusable.
"""
function _sol105_static_results!(results, static_sid::Int)
    states = get(results, "static_states", nothing)
    states === nothing && return nothing
    haskey(states, static_sid) || error("SOL105 has no static preload state $static_sid")
    state = states[static_sid]
    hasproperty(state, :recovery) && state.recovery !== nothing || return nothing
    cache = get!(results, "static_results_by_subcase", Dict{Int,Any}())
    return get!(cache, static_sid) do
        recovery = state.recovery
        residual = recovery.K * state.u_static - recovery.force
        model = hasproperty(state, :model) ? state.model : results["model"]
        fields = Dict{Int,NTuple{3,Float64}}()
        _, _, data = _with_active_temperature_material(model, state.temp_load_id) do
            Solver._with_solver_thermal_state(model, state.temp_load_id, recovery.load_scale) do
                Solver._build_results_from_state(length(state.u_static), model, state.id_map,
                    state.X, state.node_R, state.u_static, residual, state.snorm_normals,
                    deepcopy(recovery.diagnostics); active_load_id=recovery.load_id,
                    active_load_scale=recovery.load_scale, spc_dofs=recovery.spc_dofs,
                    shell_static_fields_capture=fields)
            end
        end
        delete!(data, "raw_residual_analysis")
        data["analysis_type"] = "SOL101_STATIC"
        data["coordinate_frame"] = "BASIC_GLOBAL"
        data["static_subcase_id"] = static_sid
        data["source"] = "SOL105_PRELOAD"
        data["solver_diagnostics"] = [Dict("sid"=>static_sid, "details"=>data["solver_diagnostics"])]
        # JSON and binary export share a preload. Full shell recovery already
        # evaluated its endpoint fields: reuse them without a second kernel
        # pass. On skipped/partial full recovery retain the independent compact
        # fallback, which can still recover fields when corner output fails.
        if !get(data, "stress_recovery_skipped", false) && length(fields) == length(model["CSHELLs"])
            field_cache = get!(results, "static_shell_fields_by_subcase") do
                Dict{Int,Dict{Int,NTuple{3,Float64}}}()
            end
            get!(field_cache, static_sid, fields)
            if haskey(data, "recovery_diagnostics")
                get!(results, "static_recovery_diagnostics_by_subcase", Dict{Int,Any}())[static_sid] =
                    deepcopy(data["recovery_diagnostics"])
            end
            br = get(results, "buckling", nothing)
            if br isa Solver.BucklingResult && !isempty(br.subcases) &&
               last(br.subcases).static_subcase_id == static_sid
                results["static_shell_fields"] = field_cache[static_sid]
            end
        end
        data
    end
end

"""Recover export-only shell fields once per preload, in its material context."""
function _sol105_static_fields!(results, static_sid::Int)
    states = get(results, "static_states", nothing)
    if states === nothing
        fields = get(results, "static_shell_fields", nothing)
        return fields === nothing ? Dict{Int,NTuple{3,Float64}}() : fields
    end
    haskey(states, static_sid) || error("SOL105 has no static preload state $static_sid")
    cache = get!(results, "static_shell_fields_by_subcase") do
        Dict{Int,Dict{Int,NTuple{3,Float64}}}()
    end
    return get!(cache, static_sid) do
        state = states[static_sid]
        model = hasproperty(state, :model) ? state.model : results["model"]
        started = time_ns()
        recovery_diagnostics = Dict{String,Any}()
        fields = _with_active_temperature_material(model, state.temp_load_id) do
            # Binary-only output needs the same thermal strain and load scale
            # as full preload recovery. Material activation alone does not
            # establish the selected nodal temperature field.
            recovery = hasproperty(state, :recovery) ? state.recovery : nothing
            scale = recovery !== nothing && hasproperty(recovery, :load_scale) ? recovery.load_scale : 1.0
            Solver._with_solver_thermal_state(model, state.temp_load_id, scale) do
                _recover_sol105_static_fields(model, state.id_map, state.X,
                    state.node_R, state.u_static, state.snorm_normals; recovery_diagnostics=recovery_diagnostics)
            end
        end
        if !isempty(recovery_diagnostics)
            get!(results, "static_recovery_diagnostics_by_subcase", Dict{Int,Any}())[static_sid] = recovery_diagnostics
        end
        results["timings"]["sol105_static_field_recovery"] =
            get(results["timings"], "sol105_static_field_recovery", 0.0) +
            (time_ns() - started) * 1e-9
        br = get(results, "buckling", nothing)
        if br isa Solver.BucklingResult && !isempty(br.subcases) &&
           last(br.subcases).static_subcase_id == static_sid
            results["static_shell_fields"] = fields
        end
        fields
    end
end

# ============================================================================
# SOL 105: Linear Buckling
# ============================================================================
function _sol105_positive_case_id(raw, field_name::AbstractString, buckling_sid::Integer)
    parsed = if raw isa Integer
        typemin(Int) <= raw <= typemax(Int) ? Int(raw) : nothing
    elseif raw isa Real && isfinite(raw) && isinteger(raw) && typemin(Int) <= raw <= typemax(Int)
        Int(raw)
    else
        tryparse(Int, strip(string(raw)))
    end
    if isnothing(parsed) || parsed <= 0
        error("SOL 105 buckling subcase $buckling_sid has invalid $field_name=$(repr(raw)); expected a positive integer")
    end
    return Int(parsed)
end

function _sol105_select_buckling_subcases(cc, sorted_sids)
    subcases = get(cc, "SUBCASES", Dict())
    isempty(sorted_sids) && error("SOL 105 requires at least one SUBCASE")

    selected = Tuple{Int,Int}[]
    for sid in sorted_sids
        sub = subcases[sid]
        statsub_raw = get(sub, "STATSUB", nothing)
        local_method = get(sub, "METHOD", nothing)

        # A global METHOD applies to a selected buckling subcase, but must not
        # turn every static/preload subcase into an eigenvalue subcase. Select
        # standard STATSUB cases, plus the historical local-METHOD form used by
        # older JFEM decks that omitted STATSUB.
        if !isnothing(statsub_raw)
            stat_sid = _sol105_positive_case_id(statsub_raw, "STATSUB", sid)
            haskey(subcases, stat_sid) || error(
                "SOL 105 buckling subcase $sid references missing STATSUB=$stat_sid")
            push!(selected, (sid, stat_sid))
        elseif !isnothing(local_method)
            push!(selected, (sid, 0))
        end
    end

    isempty(selected) && error(
        "SOL 105 has no buckling subcase: add STATSUB to the buckling SUBCASE " *
        "(a global METHOD alone does not identify one), or use an explicit local METHOD for a legacy deck")

    selected_sids = Set(first.(selected))
    static_load_sids = [
        sid for sid in sorted_sids
        if !(sid in selected_sids) && !isnothing(get(subcases[sid], "LOAD", nothing))
    ]

    resolved = Tuple{Int,Int}[]
    for (buck_sid, stat_sid) in selected
        if stat_sid != 0
            push!(resolved, (buck_sid, stat_sid))
            continue
        end

        # Compatibility for explicit local-METHOD decks without STATSUB:
        # prefer a distinct preload subcase carrying LOAD, then a LOAD on the
        # eigen subcase itself, then the first distinct subcase (thermal-only
        # preloads need not carry LOAD), matching the old permissive behavior.
        inferred_static = if !isempty(static_load_sids)
            first(static_load_sids)
        elseif !isnothing(get(subcases[buck_sid], "LOAD", nothing))
            buck_sid
        else
            other_index = findfirst(sid -> sid != buck_sid, sorted_sids)
            isnothing(other_index) ? buck_sid : sorted_sids[other_index]
        end
        push!(resolved, (buck_sid, inferred_static))
    end
    return resolved
end

@inline function _sol105_request_lookup(entries, method_id::Integer)
    haskey(entries, string(method_id)) && return entries[string(method_id)]
    haskey(entries, method_id) && return entries[method_id]
    return nothing
end

function _sol105_request_bool(entry, key::AbstractString, fallback::Bool)
    value = get(entry, key, fallback)
    value isa Bool && return value
    parsed = tryparse(Bool, lowercase(strip(string(value))))
    return something(parsed, fallback)
end

function _sol105_request_count(entry, source::AbstractString, method_id::Integer)
    raw = get(entry, "ND", nothing)
    field_name = uppercase(source) == "EIGB" ? "NEP" : "ND"
    if !(raw isa Real) || !isfinite(raw) || !isinteger(raw) || raw <= 0 || raw > typemax(Int)
        error("$source SID=$method_id has invalid requested eigenvalue count $field_name=$(repr(raw)); expected a positive integer")
    end
    return Int(raw)
end

function _resolve_sol105_spc(cc, sub)
    # STATSUB selects a prestress state; it does not select its constraints.
    # Parsed subcases already contain the global SPC default. The fallback
    # also handles callers that construct Case Control dictionaries directly.
    return get(sub, "SPC", get(cc, "SPC", nothing))
end

function _resolve_sol105_eigen_request(model, cc, sub, buckling_sid::Integer)
    method_raw = let local_method = get(sub, "METHOD", nothing)
        isnothing(local_method) ? get(cc, "METHOD", nothing) : local_method
    end
    isnothing(method_raw) && error(
        "SOL 105 buckling subcase $buckling_sid has no METHOD; define METHOD locally or globally")
    method_id = _sol105_positive_case_id(method_raw, "METHOD", buckling_sid)

    eigrl = _sol105_request_lookup(get(model, "EIGRLs", Dict()), method_id)
    eigb = _sol105_request_lookup(get(model, "EIGBs", Dict()), method_id)
    entry, source = if !isnothing(eigrl)
        eigrl, "EIGRL"
    elseif !isnothing(eigb)
        eigb, "EIGB"
    else
        error("SOL 105 buckling subcase $buckling_sid METHOD=$method_id does not reference an EIGRL or EIGB Bulk Data entry")
    end
    if source == "EIGB"
        eigb_request = Solver._resolve_eigb_request(entry, method_id)
        counts = Int[]
        eigb_request.upper > 0.0 && eigb_request.ndp !== nothing && push!(counts, eigb_request.ndp)
        eigb_request.lower < 0.0 && eigb_request.ndn !== nothing && push!(counts, eigb_request.ndn)
        nd = isempty(counts) ? 1 : Base.checked_add(first(counts), length(counts) == 2 ? last(counts) : 0)
        return (method_id=method_id, source=source, algorithm=eigb_request.algorithm,
            entry=entry, nd=nd,
            v1=eigb_request.lower_specified ? eigb_request.lower : 0.0,
            v2=eigb_request.upper_specified ? eigb_request.upper : 0.0,
            v1_specified=eigb_request.lower_specified,
            v2_specified=eigb_request.upper_specified,
            nd_specified=!isempty(counts), eigb_request=eigb_request)
    end

    v1 = Float64(get(entry, "V1", get(entry, "L1", 0.0)))
    v2 = Float64(get(entry, "V2", get(entry, "L2", 0.0)))
    # Older JSON models predate the explicit presence flags. Their exact blank
    # state cannot be recovered; retain the legacy nonzero-bound inference and
    # treat their stored ND as explicit.
    v1_specified = _sol105_request_bool(entry, "V1_SPECIFIED", v1 != 0.0)
    v2_specified = _sol105_request_bool(entry, "V2_SPECIFIED", v2 != 0.0)
    nd_specified = _sol105_request_bool(entry, "ND_SPECIFIED", haskey(entry, "ND"))
    nd = if nd_specified
        _sol105_request_count(entry, source, method_id)
    else
        # Reference EIGRL: all-blank and V1-only forms request the lowest
        # qualifying root. A specified V2 makes this an all-roots-in-range
        # request; solve_buckling uses nd_specified=false as that marker and
        # needs only a positive numeric seed count here.
        1
    end

    return (
        method_id=method_id,
        source=source,
        algorithm=source == "EIGB" ? uppercase(string(get(entry, "METHOD", ""))) : "LANCZOS",
        entry=entry,
        nd=nd,
        v1=v1,
        v2=v2,
        v1_specified=v1_specified,
        v2_specified=v2_specified,
        nd_specified=nd_specified,
        eigb_request=nothing,
    )
end

function _solve_sol105(model, cc, K, K_eig, id_map, X, ndof, node_R,
                       max_elem_stiff, rbe3_map, snorm_normals, orig_diag,
                       sorted_sids, sol105_snorm_angle, mesh;
                       options::Union{Solver.SOL105Options,Nothing}=nothing,
                       geometric_stiffness_builder=nothing)
    # Phase C1 (architectural-cleanup 2026-05-24): accept a typed
    # SOL105Options object. When `nothing`, build from ENV — exactly
    # reproduces pre-cleanup behavior for legacy scripts that don't yet
    # construct an options object explicitly.
    opts = options === nothing ? Solver.from_env() : options
    output_options = _sol105_output_options(model)
    println("\n>>> SOL 105 Linear Buckling Analysis")

    buckling_subcases = _sol105_select_buckling_subcases(cc, sorted_sids)

    static_cache = Dict{Int, Any}()
    static_states = Dict{Int,Any}()
    static_recovery_states = Dict{Int,Any}()
    energy_shear_maps = Dict{Int,Any}()
    kg_cache = Dict{Tuple{Int,Union{Int,Nothing}},Any}()
    eigen_assembly_cache = Dict{Tuple{Int,Union{Int,Nothing}},Any}()
    # Custom builders may depend on buckling-subcase identity. Diagnostic CSV
    # output also needs one assembly per subcase to preserve its rows.
    reuse_kg = geometric_stiffness_builder === nothing &&
        isempty(strip(get(ENV, "JFEM_KG_DIAG_EID_CSV", ""))) &&
        Solver.solver_env_bool("JFEM_SOL105_REUSE_PRELOAD_KG", true)
    sol105_kg_cache_hits = 0
    sol105_kg_cache_misses = 0
    static_linear_solve_cache = ndof >= Solver.linear_solve_cache_min_ndof() ? Solver.create_linear_solve_cache() : nothing
    eigen_solve_cache = ndof >= Solver.eigen_solve_cache_min_ndof() ? Solver.create_eigen_solve_cache() : nothing
    # Per-deck Kg CSC pattern cache (values-only reassembly, env-flagged in
    # the assembler): the triplet pattern is identical across a deck's
    # buckling subcases, only the values change.
    kg_csc_cache = Dict{Any,Any}()
    sol105_static_wall_seconds = 0.0
    sol105_kg_wall_seconds = 0.0
    sol105_buckling_wall_seconds = 0.0
    sol105_static_cache_hits = 0
    sol105_static_cache_misses = 0
    sol105_eigen_seeded_from_static = 0
    all_eigenvalues = Float64[]
    # Retain one matrix reference per subcase. The old column-by-column vector
    # copies multiplied mode storage before the final legacy matrix was built.
    all_mode_shape_blocks = Matrix{Float64}[]
    all_mode_metadata = Vector{Dict{String,Any}}()
    buckling_case_diagnostics = Any[]
    # Phase A1 (architectural-cleanup 2026-05-24): structured per-subcase
    # results. Container of Solver.BucklingSubcaseResult, one per buckling
    # subcase. Each carries the per-subcase Kg / K_eig / u_static / fixed_dofs
    # so off-line MAC / Rayleigh-quotient parity doesn't have to spin up
    # per-subcase BDFs to recover them.
    subcase_results = Solver.BucklingSubcaseResult[]
    last_Kg = spzeros(ndof, ndof)
    last_u_static = zeros(ndof)
    last_fixed_dofs = Set{Int}()
    last_K = K
    last_K_eig = K_eig
    last_rbe3_map = rbe3_map

    for (buck_sid, stat_sid) in buckling_subcases
        sub_buck = cc["SUBCASES"][buck_sid]
        sub_static = cc["SUBCASES"][stat_sid]
        static_mpc_id = _subcase_mpc_selection(cc, sub_static)
        buckling_mpc_id = _subcase_mpc_selection(cc, sub_buck)
        static_model = _model_for_mpc_selection(model, static_mpc_id)
        eigen_model = _model_for_mpc_selection(model, buckling_mpc_id)
        load_id = get(sub_static, "LOAD", nothing)
        spc_id_static = get(sub_static, "SPC", nothing)
        temp_load_id_static = Solver._subcase_temp_load_sid(sub_static, cc)
        needs_temp_reassembly = !isnothing(temp_load_id_static) && _model_has_temperature_dependent_mat1(model)
        static_membrane_incomp_default = Solver.sol105_static_membrane_incomp_enabled()
        static_membrane_incomp_for_load = static_membrane_incomp_default
        # Low-level callers may supply their own assembled K without the
        # orchestration marker. Retain that assembly for their preload, as
        # before; the public dispatcher always records the seed selection.
        needs_static_reassembly = needs_temp_reassembly ||
            static_mpc_id !== get(model, "_active_mpc_id", static_mpc_id)
        static_wall_seconds = 0.0

        if !haskey(static_cache, stat_sid)
            recovery_state = Ref{Any}(nothing)
            sol105_static_cache_misses += 1
            println(">>> Solving static reference subcase $stat_sid (LOAD=$load_id, SPC=$spc_id_static)")
            K_static = K
            K_eig_static = K_eig
            id_map_static = id_map
            X_static = X
            ndof_static = ndof
            node_R_static = node_R
            max_elem_stiff_static = max_elem_stiff
            rbe3_map_static = rbe3_map
            snorm_normals_static = snorm_normals
            orig_diag_static = orig_diag

            run_static = function ()
                if needs_static_reassembly
                    K_static, id_map_static, X_static, ndof_static, node_R_static, max_elem_stiff_static, rbe3_map_static, snorm_normals_static, orig_diag_static =
                        Solver.assemble_stiffness(
                            static_model;
                            snorm_angle_override=sol105_snorm_angle,
                            membrane_incomp=static_membrane_incomp_for_load,
                            sol105_context=true,
                        )
                    K_eig_static = K_static
                end
                _, _, _, u_static_analysis, fixed_dofs_static = Solver.solve_case(
                    K_static, ndof_static, static_model, id_map_static, X_static, load_id, spc_id_static, node_R_static;
                    max_elem_stiff=max_elem_stiff_static, rbe3_map=rbe3_map_static, snorm_normals=snorm_normals_static, orig_diag=orig_diag_static,
                    temp_load_id=temp_load_id_static, linear_cache=static_linear_solve_cache,
                    build_results=false, recovery_state=recovery_state)
                return u_static_analysis, fixed_dofs_static
            end

            t_static_ref = time_ns()
            u_static_analysis, fixed_dofs_static =
                !isnothing(temp_load_id_static) ?
                    _with_active_temperature_material(static_model, temp_load_id_static, run_static) :
                    run_static()

            let pch_path = strip(get(ENV, "JFEM_SOL105_STATIC_U_PCH_OVERRIDE", ""))
                if !isempty(pch_path) && isfile(pch_path)
                    n_over = 0
                    gid = 0
                    open(pch_path) do io
                        for ln in eachline(io)
                            startswith(ln, "\$") && continue
                            f = split(ln)
                            isempty(f) && continue
                            if length(f) >= 5 && f[2] == "G"
                                g = tryparse(Int, f[1])
                                if g !== nothing && haskey(id_map_static, g)
                                    gid = g
                                    b = (id_map_static[g] - 1) * 6
                                    for d in 1:3
                                        v = tryparse(Float64, replace(f[2+d], r"[dD]" => "e"))
                                        v === nothing || (u_static_analysis[b+d] = v; n_over += 1)
                                    end
                                else
                                    gid = 0
                                end
                            elseif length(f) >= 4 && f[1] == "-CONT-" && gid != 0 &&
                                   !haskey(ENV, "JFEM_SOL105_STATIC_U_PCH_TRANSONLY")
                                b = (id_map_static[gid] - 1) * 6
                                for d in 1:3
                                    v = tryparse(Float64, replace(f[1+d], r"[dD]" => "e"))
                                    v === nothing || (u_static_analysis[b+3+d] = v; n_over += 1)
                                end
                            end
                        end
                    end
                    println(">>> SOL105 static-u PCH override: $n_over dof values from $pch_path")
                end
            end

            if Solver.sol105_load_aware_kernel_enabled()
                _with_active_temperature_material(static_model, temp_load_id_static) do
                    shear_map = Solver.classify_shear_dominant_elements(
                        static_model, id_map_static, X_static, node_R_static,
                        u_static_analysis, snorm_normals_static)
                    n_shear = count(values(shear_map))
                    if n_shear > 0
                        energy_shear_maps[stat_sid] = shear_map
                        println(">>> Load-aware static: $n_shear shear-dominated non-flat element(s) → MacNeal kernel; re-solving static")
                        K_la, id_map_la, X_la, ndof_la, node_R_la, max_elem_stiff_la, rbe3_map_la, snorm_normals_la, orig_diag_la =
                            Solver.assemble_stiffness(static_model;
                                snorm_angle_override=sol105_snorm_angle,
                                membrane_incomp=static_membrane_incomp_for_load,
                                sol105_context=true,
                                elem_shear_dominant=shear_map)
                        _, _, _, u_la, fixed_la = Solver.solve_case(
                            K_la, ndof_la, static_model, id_map_la, X_la, load_id, spc_id_static, node_R_la;
                            max_elem_stiff=max_elem_stiff_la, rbe3_map=rbe3_map_la,
                            snorm_normals=snorm_normals_la, orig_diag=orig_diag_la,
                            temp_load_id=temp_load_id_static, linear_cache=nothing,
                            build_results=false, recovery_state=recovery_state)
                        u_static_analysis = u_la
                        fixed_dofs_static = fixed_la
                        K_static = K_la
                        K_eig_static = K_la
                        id_map_static = id_map_la; X_static = X_la; ndof_static = ndof_la
                        node_R_static = node_R_la; max_elem_stiff_static = max_elem_stiff_la
                        rbe3_map_static = rbe3_map_la; snorm_normals_static = snorm_normals_la
                        orig_diag_static = orig_diag_la
                    end
                end
            end

            static_wall_seconds = (time_ns() - t_static_ref) * 1e-9
            sol105_static_wall_seconds += static_wall_seconds
            static_cache[stat_sid] = (
                u_static_analysis, fixed_dofs_static,
                K_static, K_eig_static,
                id_map_static, X_static, ndof_static, node_R_static,
                max_elem_stiff_static, rbe3_map_static, snorm_normals_static, orig_diag_static,
            )
            static_recovery_states[stat_sid] = recovery_state[]
        else
            sol105_static_cache_hits += 1
        end
        u_static, fixed_dofs_static,
        K_static, K_eig_static,
        id_map_static, X_static, ndof_static, node_R_static,
        max_elem_stiff_static, rbe3_map_static, snorm_normals_static, orig_diag_static = static_cache[stat_sid]

        last_u_static = u_static
        last_fixed_dofs = fixed_dofs_static
        last_K = K_static
        last_K_eig = K_eig_static
        get!(static_states, stat_sid) do
            (model=static_model, id_map=id_map_static, X=X_static, node_R=node_R_static,
             snorm_normals=snorm_normals_static, u_static=u_static,
             K=K_static, K_eig=K_eig_static, fixed_dofs=fixed_dofs_static,
             temp_load_id=temp_load_id_static, recovery=static_recovery_states[stat_sid],
             assembly_options=geometric_stiffness_builder === nothing ? (snorm_angle_override=sol105_snorm_angle,
                membrane_incomp=static_membrane_incomp_for_load,sol105_context=true,
                elem_shear_dominant=get(energy_shear_maps,stat_sid,nothing)) : nothing)
        end

        # The recovered preload remains in physical GRID/CD coordinates.
        # Only the perturbation operator is pulled back through its selected
        # MPC map. Applying that map to the static solve would constrain the
        # prescribed preload and can also make its SPCD entries dependent.
        K_eigen = K_eig_static
        rbe3_map_eigen = rbe3_map_static
        max_elem_stiff_eigen = max_elem_stiff_static
        orig_diag_eigen = orig_diag_static
        kg_key = (stat_sid, buckling_mpc_id)
        if buckling_mpc_id !== static_mpc_id
            eigen_assembly = get!(eigen_assembly_cache, kg_key) do
                _with_active_temperature_material(eigen_model, temp_load_id_static) do
                    Solver.assemble_stiffness(eigen_model;
                        snorm_angle_override=sol105_snorm_angle,
                        membrane_incomp=static_membrane_incomp_for_load,
                        sol105_context=true,
                        elem_shear_dominant=get(energy_shear_maps,stat_sid,nothing))
                end
            end
            K_eigen, id_map_eigen, X_eigen, ndof_eigen, node_R_eigen,
            max_elem_stiff_eigen, rbe3_map_eigen, _, orig_diag_eigen = eigen_assembly
            id_map_eigen == id_map_static && X_eigen == X_static &&
                ndof_eigen == ndof_static && node_R_eigen == node_R_static ||
                error("SOL105 MPC selections changed the physical GRID coordinate layout")
        end
        last_K_eig = K_eigen
        last_rbe3_map = rbe3_map_eigen

        t_kg = time_ns()
        kg_phase_timings = Dict{String,Any}()
        kg_cache_hit = reuse_kg && haskey(kg_cache, kg_key)
        Kg =
            if kg_cache_hit
                sol105_kg_cache_hits += 1
                println(">>> Reusing Geometric Stiffness for buckling subcase $buck_sid (STATSUB=$stat_sid)")
                kg_cache[kg_key]
            elseif geometric_stiffness_builder !== nothing
                _with_active_temperature_material(eigen_model, temp_load_id_static) do
                    geometric_stiffness_builder(
                        eigen_model, id_map_static, X_static, node_R_static, ndof_static,
                        u_static, snorm_normals_static, rbe3_map_eigen;
                        snorm_angle_override=sol105_snorm_angle,
                        buckling_subcase=buck_sid,
                        static_load_id=load_id,
                        timings=kg_phase_timings)
                end
            elseif !isnothing(temp_load_id_static)
                _with_active_temperature_material(eigen_model, temp_load_id_static) do
                    Solver.assemble_geometric_stiffness(
                        eigen_model, id_map_static, X_static, node_R_static, ndof_static, u_static, snorm_normals_static, rbe3_map_eigen;
                        snorm_angle_override=sol105_snorm_angle,
                        buckling_subcase=buck_sid,
                        static_load_id=load_id,
                        timings=kg_phase_timings,
                        csc_cache=kg_csc_cache)
                end
            else
                Solver.assemble_geometric_stiffness(
                    eigen_model, id_map_static, X_static, node_R_static, ndof_static, u_static, snorm_normals_static, rbe3_map_eigen;
                    snorm_angle_override=sol105_snorm_angle,
                    buckling_subcase=buck_sid,
                    static_load_id=load_id,
                    timings=kg_phase_timings,
                    csc_cache=kg_csc_cache)
            end
        if !kg_cache_hit
            sol105_kg_cache_misses += 1
            reuse_kg && (kg_cache[kg_key] = Kg)
        end
        kg_phase_timings["preload_cache_hit"] = kg_cache_hit
        kg_wall_seconds = (time_ns() - t_kg) * 1e-9
        sol105_kg_wall_seconds += kg_wall_seconds
        last_Kg = Kg

        eigen_request = _resolve_sol105_eigen_request(model, cc, sub_buck, buck_sid)
        method_id = eigen_request.method_id
        num_modes = eigen_request.nd
        eigrl_v1 = eigen_request.v1
        eigrl_v2 = eigen_request.v2
        eigrl_v1_specified = eigen_request.v1_specified
        eigrl_v2_specified = eigen_request.v2_specified
        eigrl_nd_specified = eigen_request.nd_specified

        # Apply the eigen-subcase selection independently of the preload. An
        # omitted SPC with no global selection leaves the eigenproblem without
        # that SPC set, even when its preload was constrained.
        spc_id_buck = _resolve_sol105_spc(cc, sub_buck)
        eigrl_has_range = eigrl_v1_specified || eigrl_v2_specified
        if Solver.seed_eigen_solve_cache_from_linear!(
            eigen_solve_cache, static_linear_solve_cache,
            K_eigen, ndof_static, eigen_model, spc_id_buck, rbe3_map_eigen)
            sol105_eigen_seeded_from_static += 1
            println(">>> Reusing static K factorization for buckling eigen solve")
        end
        request_label = eigen_request.eigb_request !== nothing ?
            "EIGB $(eigen_request.algorithm), independent positive/negative counts" :
            !eigrl_nd_specified && eigrl_v2_specified ?
            "all roots in the requested range" :
            "$num_modes mode$(num_modes == 1 ? "" : "s")"
        println(">>> Solving Buckling Subcase $buck_sid ($request_label)")
        t_buck = time_ns()
        eigenvalues, mode_shapes, buckling_diag = Solver.solve_buckling(K_eigen, Kg, ndof_static, eigen_model, id_map_static, X_static, spc_id_buck, node_R_static, num_modes;
            rbe3_map=rbe3_map_eigen, max_elem_stiff=max_elem_stiff_eigen, orig_diag=orig_diag_eigen,
            eigrl_v1=eigrl_v1, eigrl_v2=eigrl_v2,
            eigrl_v1_specified=eigrl_v1_specified,
            eigrl_v2_specified=eigrl_v2_specified,
            eigrl_nd_specified=eigrl_nd_specified,
            eigb_request=eigen_request.eigb_request,
            eigen_cache=eigen_solve_cache,
            buckling_subcase=buck_sid,
            static_subcase=stat_sid,
            sol105_options=opts,
            return_diagnostics=true)
        buck_wall_seconds = (time_ns() - t_buck) * 1e-9
        sol105_buckling_wall_seconds += buck_wall_seconds
        push!(buckling_case_diagnostics, Dict(
            "buckling_subcase" => buck_sid,
            "static_subcase" => stat_sid,
            "static_spc_id" => spc_id_static,
            "buckling_spc_id" => spc_id_buck,
            "static_mpc_id" => static_mpc_id,
            "buckling_mpc_id" => buckling_mpc_id,
            "num_modes_requested" => num_modes,
            "eigenvalue_extraction_type" => eigen_request.source,
            "eigenvalue_extraction_method" => eigen_request.algorithm,
            "method_id" => method_id,
            "eigrl_v1" => eigrl_v1,
            "eigrl_v2" => eigrl_v2,
            "eigrl_v1_specified" => eigrl_v1_specified,
            "eigrl_v2_specified" => eigrl_v2_specified,
            "eigrl_nd_specified" => eigrl_nd_specified,
            "eigrl_has_range" => eigrl_has_range,
            "eigenvalues" => collect(eigenvalues),
            "wall_seconds" => buck_wall_seconds,
            "phase_timings" => Dict{String,Any}(
                "static_reference_solve" => static_wall_seconds,
                "kg_assembly" => kg_wall_seconds,
                "buckling_eigensolve" => buck_wall_seconds,
            ),
            "kg_timings" => kg_phase_timings,
            "details" => buckling_diag,
        ))

        append!(all_eigenvalues, eigenvalues)
        push!(all_mode_shape_blocks, mode_shapes)
        for i in 1:size(mode_shapes, 2)
            push!(all_mode_metadata, Dict{String,Any}(
                "buckling_subcase_id" => buck_sid,
                "static_subcase_id" => stat_sid,
                "subcase_mode_index" => i,
                "global_mode_source_index" => length(all_mode_metadata) + 1,
            ))
        end

        # No pre-filter vectors are expanded: keep both structured raw fields
        # aligned with reported pairs. Candidate-only values and verdicts stay
        # explicitly named in diagnostics, where they cannot masquerade as pairs.
        n_reported = length(eigenvalues)
        reported_eigs = Vector{Float64}(eigenvalues)
        buckling_diag["candidate_eigenvalues"] = get(buckling_diag, "raw_eigenvalues", reported_eigs)
        buckling_diag["candidate_filter_decisions"] = get(buckling_diag, "filter_decisions", fill(:kept, n_reported))
        buckling_diag["raw_fields_are_reported_mirror"] = true
        push!(subcase_results, Solver.BucklingSubcaseResult(
            buck_sid,
            stat_sid,
            reported_eigs,
            mode_shapes,
            reported_eigs,
            mode_shapes,                       # reported mirror; share storage until true raw expansion exists
            fill(:kept, n_reported),
            K_eigen,
            Kg,
            Vector{Float64}(u_static),
            Set{Int}(fixed_dofs_static),
            (
                v1=Float64(eigrl_v1),
                v2=Float64(eigrl_v2),
                nd=Int(num_modes), # compatibility value; use nd_specified for input semantics
                v1_specified=Bool(eigrl_v1_specified),
                v2_specified=Bool(eigrl_v2_specified),
                nd_specified=Bool(eigrl_nd_specified),
                source=String(eigen_request.source),
                method_id=Int(method_id),
                request_all_in_range=Bool(eigen_request.eigb_request === nothing ?
                    !eigrl_nd_specified && eigrl_v2_specified : eigen_request.eigb_request.request_all_in_range),
            ),
            string(get(buckling_diag, "solver_backend", "")),
            Dict{String,Float64}(
                "static_reference_solve" => Float64(static_wall_seconds),
                "kg_assembly"            => Float64(kg_wall_seconds),
                "buckling_eigensolve"    => Float64(buck_wall_seconds),
            ),
            begin
                # Phase C1: include the resolved SOL105Options in the
                # per-subcase details dict so reports / HDF5 export carry the
                # exact knob state used to produce this result. Reproducibility
                # footer — does not change behavior.
                d = buckling_diag isa Dict{String,Any} ? buckling_diag :
                    Dict{String,Any}(string(k)=>v for (k,v) in buckling_diag)
                d["sol105_options"] = Solver.sol105_options_metadata(opts,model;
                    shared_stiffness=(K_eigen === K_static))
                d["static_mpc_id"] = static_mpc_id
                d["buckling_mpc_id"] = buckling_mpc_id
                d["eigenvalue_extraction"] = Dict{String,Any}(
                    "type" => eigen_request.source,
                    "algorithm" => eigen_request.algorithm,
                    "method_id" => method_id,
                    "v1_specified" => eigrl_v1_specified,
                    "v2_specified" => eigrl_v2_specified,
                    "nd_specified" => eigrl_nd_specified,
                )
                if eigen_request.eigb_request !== nothing
                    merge!(d["eigenvalue_extraction"], Dict(
                        string(k)=>v for (k,v) in pairs(eigen_request.eigb_request)))
                    d["eigenvalue_extraction"]["count_contract"] = "independent_NDP_NDN"
                end
                d
            end,
        ))
    end

    if isempty(all_eigenvalues)
        eigenvalues = Float64[]
        mode_shapes = zeros(ndof, 0)
        mode_metadata = Dict{String,Any}[]
    else
        # The structured per-subcase results preserve subcase-local order, but
        # the legacy flat SOL105 list should expose the critical load factor
        # first across all buckling subcases.
        flat_order = sortperm(all_eigenvalues; by = lam ->
            isfinite(lam) ? (lam > 0.0 ? 0 : 1, lam > 0.0 ? lam : abs(lam)) : (2, Inf))
        eigenvalues = all_eigenvalues[flat_order]
        # Scatter directly into the final order, avoiding hcat followed by a
        # second full ndof-by-mode copy. Reuse the block for a sorted single case.
        if length(all_mode_shape_blocks) == 1 && issorted(flat_order)
            mode_shapes = only(all_mode_shape_blocks)
        else
            mode_shapes = Matrix{Float64}(undef, ndof, length(flat_order))
            destinations = invperm(flat_order)
            offset = 0
            for block in all_mode_shape_blocks
                for j in axes(block, 2)
                    copyto!(view(mode_shapes, :, destinations[offset+j]), view(block, :, j))
                end
                offset += size(block, 2)
            end
        end
        mode_metadata = length(all_mode_metadata) == length(flat_order) ?
            all_mode_metadata[flat_order] :
            all_mode_metadata
    end

    # Console output
    println("\n>>> ============================================")
    println(">>> SOL 105 BUCKLING RESULTS")
    println(">>> ============================================")
    if !isempty(eigenvalues)
        @printf("    %-6s  %-20s\n", "Mode", "Lambda (Load Factor)")
        @printf("    %-6s  %-20s\n", "----", "--------------------")
        for (i, lam) in enumerate(eigenvalues)
            @printf("    %-6d  %20.6f\n", i, lam)
        end
    else
        println("    No valid buckling modes found.")
    end
    println(">>> ============================================")

    eigenvalues_only = Solver.solver_env_bool("JFEM_SOL105_EIGENVALUES_ONLY", false)
    store_public_mode_shapes = !output_options["compact"] && !eigenvalues_only &&
        Solver.solver_env_bool("JFEM_SOL105_STORE_PUBLIC_MODE_SHAPES", true)
    mode_shapes_out = store_public_mode_shapes ?
        _mode_shapes_to_list(mode_shapes, id_map) : Any[]

    return Dict(
        "sol_type" => 105,
        "eigenvalues" => collect(eigenvalues),
        "mode_shapes" => mode_shapes_out,
        "mode_metadata" => mode_metadata,
        "output_options" => output_options,
        "solver_diagnostics" => buckling_case_diagnostics,
        "mode_shape_storage" => Dict{String,Any}(
            "public_list_stored" => store_public_mode_shapes,
            "eigenvalues_only" => eigenvalues_only,
            "raw_matrix_stored" => true,
        ),
        # Phase A1 structured per-subcase result. Preferred API for off-line
        # MAC / Rayleigh-quotient parity, substitution probes, and exports.
        # Legacy flat keys below remain populated (last subcase only for
        # K_eig/Kg/u_static/fixed_dofs) for backwards compat.
        "buckling" => Solver.BucklingResult(subcase_results),
        "mesh" => mesh,
        "model" => model,
        "id_map" => id_map,
        "node_coords" => X,
        "_raw_mode_shapes" => mode_shapes,
        "K" => last_K,
        "K_eig" => last_K_eig,
        "Kg" => last_Kg,
        "ndof" => ndof,
        "node_R" => node_R,
        "rbe3_map" => last_rbe3_map,
        "u_static" => last_u_static,
        # Static preload element fields for the v5 .jfem STATIC block:
        # eid => (von_mises, equiv_strain, strain_energy_density).
        "static_states" => static_states,
        "static_shell_fields" => nothing, # materialized by _sol105_static_fields!
        "static_shell_fields_by_subcase" => Dict{Int,Dict{Int,NTuple{3,Float64}}}(),
        "fixed_dofs" => last_fixed_dofs,
        "cache_diagnostics" => Dict{String,Any}(
            "static_cache_hits" => sol105_static_cache_hits,
            "static_cache_misses" => sol105_static_cache_misses,
            "kg_cache_enabled" => reuse_kg,
            "kg_cache_hits" => sol105_kg_cache_hits,
            "kg_cache_misses" => sol105_kg_cache_misses,
            "linear_solve_cache_enabled" => static_linear_solve_cache !== nothing,
            "eigen_solve_cache_enabled" => eigen_solve_cache !== nothing,
            "eigen_seeded_from_static_linear_cache" => sol105_eigen_seeded_from_static,
        ),
        "timings" => Dict{String,Any}(
            "sol105_static_reference_solve" => sol105_static_wall_seconds,
            "sol105_kg_assembly" => sol105_kg_wall_seconds,
            "sol105_buckling_eigensolve" => sol105_buckling_wall_seconds,
        ),
    )
end

# ============================================================================
# Helper: build mesh output dict
# ============================================================================
function _build_mesh_output(model, id_map, X)
    node_ids = sort(collect(keys(id_map)))
    nodes = []
    for nid in node_ids
        idx = id_map[nid]
        push!(nodes, Dict("id" => nid, "x" => X[idx,1], "y" => X[idx,2], "z" => X[idx,3]))
    end

    quads = []; trias = []
    for (id, el) in model["CSHELLs"]
        if !haskey(el, "NODES"); continue; end
        nids = el["NODES"]
        if !all(n -> haskey(id_map, n), nids); continue; end
        d = Dict("eid" => _solver_entry_public_id(id, el), "pid" => get(el, "PID", 0), "nodes" => nids)
        length(nids) == 4 ? push!(quads, d) : push!(trias, d)
    end

    bars = []
    for (id, bar) in model["CBARs"]
        if !haskey(bar, "GA"); continue; end
        push!(bars, Dict("eid" => _solver_entry_public_id(id, bar), "pid" => get(bar, "PID", 0), "ga" => bar["GA"], "gb" => bar["GB"]))
    end
    for (id, bar) in get(model, "CBEAMs", Dict())
        if !haskey(bar, "GA"); continue; end
        push!(bars, Dict("eid" => _solver_entry_public_id(id, bar), "pid" => get(bar, "PID", 0), "ga" => bar["GA"], "gb" => bar["GB"]))
    end

    rods = []
    for (id, rod) in model["CRODs"]
        if !haskey(rod, "GA"); continue; end
        push!(rods, Dict("eid" => _solver_entry_public_id(id, rod), "pid" => get(rod, "PID", 0), "ga" => rod["GA"], "gb" => rod["GB"]))
    end
    for (id, rod) in get(model, "CONRODs", Dict())
        if !haskey(rod, "GA"); continue; end
        push!(rods, Dict("eid" => _solver_entry_public_id(id, rod), "ga" => rod["GA"], "gb" => rod["GB"]))
    end

    solids = []
    for (id, el) in get(model, "CSOLIDs", Dict())
        if !haskey(el, "NODES"); continue; end
        nids = el["NODES"]
        if !all(n -> haskey(id_map, n), nids); continue; end
        push!(solids, Dict("eid" => _solver_entry_public_id(id, el), "pid" => get(el, "PID", 0), "nodes" => nids, "type" => get(el, "TYPE", "")))
    end

    return Dict("nodes" => nodes, "quads" => quads, "trias" => trias, "bars" => bars, "rods" => rods, "solids" => solids)
end

# ============================================================================
# Helper: convert mode shapes matrix to per-node list format
# ============================================================================
function _mode_shapes_to_list(mode_shapes, id_map)
    if size(mode_shapes, 2) == 0; return []; end
    sorted_nodes = sort(collect(keys(id_map)))
    modes = []
    for m in 1:size(mode_shapes, 2)
        mode_data = []
        for nid in sorted_nodes
            idx = id_map[nid]; base = (idx-1)*6
            push!(mode_data, Dict(
                "grid_id" => nid,
                "t1" => mode_shapes[base+1, m], "t2" => mode_shapes[base+2, m], "t3" => mode_shapes[base+3, m],
                "r1" => mode_shapes[base+4, m], "r2" => mode_shapes[base+5, m], "r3" => mode_shapes[base+6, m],
            ))
        end
        push!(modes, mode_data)
    end
    return modes
end

# The ordinary solver returns Float64 matrices with integer GRID maps. Keep
# the public mutable Vector{Any}/Dict{String,Real} representation, but avoid
# the heterogeneous Pair constructor's repeated type widening and allocation
# for every node in every mode. Other caller types retain the generic path.
function _mode_shapes_to_list(mode_shapes::AbstractMatrix{Float64}, id_map::AbstractDict{Int,Int})
    sorted_nodes = sort!(collect(keys(id_map)))
    modes = Vector{Any}(undef, size(mode_shapes, 2))
    for m in 1:size(mode_shapes, 2)
        mode_data = Vector{Any}(undef, length(sorted_nodes))
        for (i, nid) in enumerate(sorted_nodes)
            base = 6 * (id_map[nid] - 1)
            entry = Dict{String,Real}()
            sizehint!(entry, 7)
            entry["grid_id"] = nid
            entry["t1"] = mode_shapes[base+1, m]
            entry["t2"] = mode_shapes[base+2, m]
            entry["t3"] = mode_shapes[base+3, m]
            entry["r1"] = mode_shapes[base+4, m]
            entry["r2"] = mode_shapes[base+5, m]
            entry["r3"] = mode_shapes[base+6, m]
            mode_data[i] = entry
        end
        modes[m] = mode_data
    end
    return modes
end

# ============================================================================
# Helper: print SOL 103 results to console
# ============================================================================
function _sol103_global_translation_vector(id_map, node_R, ndof::Integer, dir::Integer)
    r = zeros(Float64, ndof)
    for (_, idx) in id_map
        base = (idx - 1) * 6
        base + 3 <= ndof || continue
        # R' * e_dir is exactly the corresponding row of R. Avoid a tiny
        # allocated vector for every GRID in each rigid-translation direction.
        R = node_R[idx]
        @inbounds for j in 1:3
            r[base + j] = R[dir, j]
        end
    end
    return r
end

function _sol103_global_to_analysis_modes(mode_shapes_global, id_map, node_R)
    mode_shapes_analysis = copy(mode_shapes_global)
    for (_, idx) in id_map
        base = (idx - 1) * 6
        base + 6 <= size(mode_shapes_global, 1) || continue
        R = node_R[idx]
        # The initial copy already represents BASIC coordinates. Most GRID
        # frames are BASIC, so leave those values alone without arithmetic.
        all(R[i,j] == (i == j ? 1.0 : 0.0) for i in 1:3, j in 1:3) && continue
        @inbounds for m in axes(mode_shapes_global, 2), offset in (0, 3)
            x = mode_shapes_global[base + offset + 1, m]
            y = mode_shapes_global[base + offset + 2, m]
            z = mode_shapes_global[base + offset + 3, m]
            for j in 1:3
                mode_shapes_analysis[base + offset + j, m] =
                    R[1,j] * x + R[2,j] * y + R[3,j] * z
            end
        end
    end
    return mode_shapes_analysis
end

function _sol103_total_translational_mass(M, id_map, node_R, ndof::Integer)
    total_mass = zeros(3)
    rigid_translations = Vector{Vector{Float64}}(undef, 3)
    for dir in 1:3
        r = _sol103_global_translation_vector(id_map, node_R, ndof, dir)
        rigid_translations[dir] = r
        total_mass[dir] = dot(r, M * r)
    end
    return total_mass, rigid_translations
end

function _sol103_modal_mass_matrices(
        model, id_map, X, node_R, ndof::Integer,
        constraint_map, modal_mass_builder)
    physical_mass = modal_mass_builder === nothing ?
        Solver.assemble_modal_mass(model, id_map, X, node_R, ndof) :
        modal_mass_builder(model, id_map, X, node_R, ndof)
    eigensolve_mass = Solver._apply_constraint_congruence(
        physical_mass, constraint_map; expected_ndof=ndof)
    if constraint_map !== nothing && !isempty(constraint_map)
        source = modal_mass_builder === nothing ? "Native" : "Custom"
        Solver.log_msg("[SOLVER] $source SOL103 mass MPC congruence applied to $(length(constraint_map)) dependent DOFs")
    end
    return (eigensolve=eigensolve_mass, physical=physical_mass)
end

function _sol103_modal_mass_metrics(
        physical_mass, mode_shapes_analysis, frequencies,
        id_map, node_R, ndof::Integer)
    total_mass, rigid_translations =
        _sol103_total_translational_mass(
            physical_mass, id_map, node_R, ndof)
    modal_effective_mass = Any[]
    Mphi = zeros(Float64, size(physical_mass, 1))
    for i in eachindex(frequencies)
        phi = view(mode_shapes_analysis, :, i)
        mul!(Mphi, physical_mass, phi)
        gen_mass = dot(phi, Mphi)
        meff = zeros(3)
        for dir in 1:3
            L_eff = dot(rigid_translations[dir], Mphi)
            meff[dir] = gen_mass > 1e-30 ? L_eff^2 / gen_mass : 0.0
        end
        push!(modal_effective_mass, Dict(
            "mode" => i,
            "freq" => frequencies[i],
            "generalized_mass" => gen_mass,
            "meff_x" => meff[1],
            "meff_y" => meff[2],
            "meff_z" => meff[3],
        ))
    end
    return total_mass, modal_effective_mass
end

function _sol103_total_translational_mass(M, id_map)
    node_count = isempty(id_map) ? 0 : maximum(values(id_map))
    node_R = [Matrix{Float64}(I, 3, 3) for _ in 1:node_count]
    total_mass, _ = _sol103_total_translational_mass(M, id_map, node_R, size(M, 1))
    return total_mass
end

function _print_sol103_results(eigenvalues, frequencies, total_mass, wtmass, modal_effective_mass)
    println("\n>>> ============================================")
    println(">>> MASS SUMMARY")
    println(">>> ============================================")
    @printf("    Total Mass (X): %20.6e\n", total_mass[1])
    @printf("    Total Mass (Y): %20.6e\n", total_mass[2])
    @printf("    Total Mass (Z): %20.6e\n", total_mass[3])
    if wtmass != 1.0
        @printf("    WTMASS applied:  %g\n", wtmass)
        @printf("    Weight (X):     %20.6e\n", total_mass[1] / wtmass)
    end
    println(">>> ============================================")

    println("\n>>> ============================================")
    println(">>> SOL 103 NORMAL MODES RESULTS")
    println(">>> ============================================")
    if !isempty(frequencies)
        @printf("    %-6s  %-20s  %-20s\n", "Mode", "Frequency (Hz)", "Eigenvalue (rad²/s²)")
        @printf("    %-6s  %-20s  %-20s\n", "----", "--------------", "--------------------")
        for (i, (f, lam)) in enumerate(zip(frequencies, eigenvalues))
            @printf("    %-6d  %20.6f  %20.6e\n", i, f, lam)
        end

        println("\n>>> MODAL EFFECTIVE MASS")
        @printf("    %-6s  %-12s  %-14s  %-14s  %-14s\n", "Mode", "Freq (Hz)", "Meff-X", "Meff-Y", "Meff-Z")
        @printf("    %-6s  %-12s  %-14s  %-14s  %-14s\n", "----", "---------", "------", "------", "------")
        sum_meff = [0.0, 0.0, 0.0]
        for m in modal_effective_mass
            sum_meff[1] += m["meff_x"]; sum_meff[2] += m["meff_y"]; sum_meff[3] += m["meff_z"]
            @printf("    %-6d  %12.4f  %14.6e  %14.6e  %14.6e\n", m["mode"], m["freq"], m["meff_x"], m["meff_y"], m["meff_z"])
        end
        @printf("    %-6s  %-12s  %14.6e  %14.6e  %14.6e\n", "SUM", "", sum_meff[1], sum_meff[2], sum_meff[3])
        pct = [total_mass[d] > 0 ? sum_meff[d]/total_mass[d]*100 : 0.0 for d in 1:3]
        @printf("    %-6s  %-12s  %13.1f%%  %13.1f%%  %13.1f%%\n", "%Tot", "", pct[1], pct[2], pct[3])
    else
        println("    No valid normal modes found.")
    end
    println(">>> ============================================")
end

function _ensure_full_solver_extensions!()
    if isdefined(@__MODULE__, :Solver) && isdefined(Solver, :load_full_solver_extensions!)
        Solver.load_full_solver_extensions!()
    end
    return nothing
end

function _ensure_export_extensions!()
    if !isdefined(@__MODULE__, :build_jfem_element_tables)
        isdefined(@__MODULE__, :WriteVTK) || (@eval using WriteVTK)
        isdefined(@__MODULE__, :HDF5) || (@eval using HDF5)
        Base.include(@__MODULE__, joinpath(@__DIR__, "Export.jl"))
    end
    return nothing
end

# ============================================================================
# Adjoint Sensitivity Analysis (optional post-solve step)
# ============================================================================

"""
    solve_adjoint(results::Dict, adjoint_config_path::String) -> Dict

Run adjoint sensitivity analysis on SOL 101 results.
Reads response/design-variable definitions from `adjoint_config_path` (JSON),
solves the adjoint equation for each response, and returns a Dict of sensitivities.

Call this after solve_model() for SOL 101:

    results = solve_model(model)
    adj = solve_adjoint(results, "adjoint_config.json")
    export_adjoint_json(adj, "output/model.ADJOINT.JSON")
"""
function solve_adjoint(results::Dict, adjoint_config_path::String)
    _ensure_full_solver_extensions!()
    return Base.invokelatest(Solver.solve_adjoint, results, adjoint_config_path)
end

"""
    solve_adjoint_buckling(results::Dict, adjoint_config_path::String) -> Dict

Run adjoint sensitivity analysis on SOL 105 buckling results.
Computes dλ/dx for each eigenvalue and design variable.
"""
function solve_adjoint_buckling(results::Dict, adjoint_config_path::String)
    _ensure_full_solver_extensions!()
    return Base.invokelatest(Solver.solve_adjoint_buckling, results, adjoint_config_path)
end

"""
    optimize_thickness(model::Dict; objective=:min_compliance, vol_frac=0.5, ...) -> Dict

Run per-element thickness optimization on the model.
Supports `:min_compliance` (SOL 101) and `:max_buckling` (SOL 105).
See `Solver.optimize_thickness` for the full keyword argument list,
including JSON checkpointing, restart, structured iteration histories,
and optional thickness derivative backend selection.
"""
function optimize_thickness(model::Dict; kwargs...)
    _ensure_full_solver_extensions!()
    return Base.invokelatest(Solver.optimize_thickness, model, solve_model; kwargs...)
end

"""
    optimize_sizing(model::Dict; objective=:min_compliance, design_variables=[:shell_thickness], ...) -> Dict

Run generalized sizing optimization on the model.
Supports `:shell_thickness`, `:bar_area`, or both, with the same
checkpoint/restart/history workflow as `optimize_thickness`.
"""
function optimize_sizing(model::Dict; kwargs...)
    _ensure_full_solver_extensions!()
    return Base.invokelatest(Solver.optimize_sizing, model, solve_model; kwargs...)
end

"""
    export_adjoint_json(adjoint_results::Dict, output_path::String)

Write adjoint sensitivity results to a JSON file.
"""
function export_adjoint_json(adjoint_results::Dict, output_path::String)
    _ensure_full_solver_extensions!()
    Base.invokelatest(Solver.export_adjoint_json, adjoint_results, output_path)
end

# ============================================================================
# Stage 3: Results Dict → Files
# ============================================================================

"""
    export_results(results::Dict, filename::String, output_dir::String;
                   export_json::Bool=false,
                   export_vtk::Bool=false,
                   export_hdf5::Bool=false,
                   export_jfem_binary::Bool=true)

Export JFEM binary by default.
Set `export_json=true`, `export_vtk=true`, and/or `export_hdf5=true`
to request additional output formats.
This is the Stage 3 entry point — called by the application after solve_model().
"""
function _export_results_impl(results::Dict, filename::String, output_dir::String;
                              export_json::Bool=false,
                              export_vtk::Bool=false,
                              export_hdf5::Bool=false,
                              export_jfem_binary::Bool=true,
                              export_report::Bool=true,
                              timings=nothing)
    _export_ensure_dir!(output_dir)

    sol_type = results["sol_type"]
    if sol_type == 105
        options = get(results,"output_options",_sol105_output_options(results["model"]))
        results["output_options"] = options
        if options["compact"]
            # This explicit output code selects one compact result file even
            # when the caller's default format is the heavy binary output.
            export_sol105_json(filename,output_dir,results)
            export_report && export_markdown_report(results,filename,output_dir;timings=timings)
            return
        end
        # Energy has no representation in the legacy fixed binary slots.
        # Requesting either quantity also emits its typed JSON result fields.
        export_json |= options["energy_density"] || options["deformation_energy"]
    end
    if sol_type == 200
        if export_json
            export_optimization_json(filename, output_dir, results)
        end
        if export_hdf5
            println(">>> Compact Reference-like HDF5 export is not implemented for SOL 200 optimization; skipping HDF5.")
        end
        if export_report
            export_markdown_report(results, filename, output_dir; timings=timings)
        end
        if haskey(results, "forward_results")
            final_filename = occursin(".bdf", lowercase(filename)) ?
                replace(filename, r"(?i)\.bdf$" => "_OPT_FINAL.bdf") :
                filename * "_OPT_FINAL.bdf"
            export_results(results["forward_results"], final_filename, output_dir;
                export_json=export_json,
                export_vtk=export_vtk,
                export_hdf5=export_hdf5,
                export_jfem_binary=export_jfem_binary,
                export_report=export_report)
        end
        return
    end

    model = results["model"]
    id_map = results["id_map"]
    X = results["node_coords"]

    jfem_node_ids = Int[]
    jfem_quads = Any[]
    jfem_trias = Any[]
    jfem_bars = Any[]
    jfem_rods = Any[]
    jfem_tetras = Any[]
    jfem_hexas = Any[]
    jfem_pentas = Any[]
    jfem_celas = Any[]
    jfem_rbe2s = Any[]
    jfem_rbe3s = Any[]
    if export_jfem_binary
        jfem_node_ids, jfem_quads, jfem_trias, jfem_bars, jfem_rods, jfem_tetras, jfem_hexas, jfem_pentas =
            build_jfem_element_tables(model, id_map)
        jfem_celas, jfem_rbe2s, jfem_rbe3s = build_jfem_constraint_tables(model, id_map)
    end

    if sol_type == 101 || sol_type == 106
        _export_sol101(results, filename, output_dir, model, id_map, X,
            jfem_node_ids, jfem_quads, jfem_trias, jfem_bars, jfem_rods,
            jfem_tetras, jfem_hexas, jfem_pentas,
            jfem_celas, jfem_rbe2s, jfem_rbe3s;
            export_json=export_json,
            export_vtk=export_vtk,
            export_hdf5=export_hdf5,
            export_jfem_binary=export_jfem_binary)
    elseif sol_type == 103
        mode_shapes = results["_raw_mode_shapes"]
        frequencies = results["frequencies"]
        eigenvalues = results["eigenvalues"]
        if export_vtk
            export_buckling_vtk(filename, output_dir, model, id_map, X, frequencies, mode_shapes)
        end
        if export_json && export_jfem_binary
            export_modal_metadata_json(filename, output_dir, results)
        elseif export_json
            export_buckling_json(filename, output_dir, eigenvalues, mode_shapes, id_map;
                frequencies=frequencies,
                mass_summary=get(results, "mass_summary", nothing),
                modal_effective_mass=get(results, "modal_effective_mass", nothing),
                buckling_subcases=get(results, "subcases", nothing),
                mode_metadata=[Dict("sid" => sc["sid"], "subcase_mode_index" => i)
                    for sc in results["subcases"] for i in eachindex(sc["eigenvalues"])],
                analysis_type="SOL103_MODES", diagnostics=get(results, "solver_diagnostics", nothing),
                backend_metadata=_export_backend_metadata(results))
        end
        if export_hdf5
            getfield(@__MODULE__, :export_reference_hdf5)(filename, output_dir, results)
        end
        if export_jfem_binary
            export_jfem_buckling(filename, output_dir, id_map, X,
                jfem_node_ids, jfem_quads, jfem_trias, jfem_bars, jfem_rods,
                jfem_tetras, jfem_hexas, jfem_pentas,
                frequencies, mode_shapes;
                jfem_celas=jfem_celas, jfem_rbe2s=jfem_rbe2s, jfem_rbe3s=jfem_rbe3s, K_global=nothing)
        end
    elseif sol_type == 105
        if export_vtk
            export_sol105_vtk(filename, output_dir, results)
        end
        if export_json
            export_sol105_json(filename, output_dir, results)
        end
        if export_hdf5
            getfield(@__MODULE__, :export_reference_hdf5)(filename, output_dir, results)
        end
        if export_jfem_binary
            export_sol105_jfem(filename, output_dir, results,
                jfem_node_ids, jfem_quads, jfem_trias, jfem_bars, jfem_rods,
                jfem_tetras, jfem_hexas, jfem_pentas;
                jfem_celas=jfem_celas, jfem_rbe2s=jfem_rbe2s, jfem_rbe3s=jfem_rbe3s)
        end
    end

    if export_report
        export_markdown_report(results, filename, output_dir; timings=timings)
    end
end

function export_results(results::Dict, filename::String, output_dir::String;
                        export_json::Bool=false,
                        export_vtk::Bool=false,
                        export_hdf5::Bool=false,
                        export_jfem_binary::Bool=true,
                        export_report::Bool=true,
                        timings=nothing)
    _ensure_export_extensions!()
    return Base.invokelatest(_export_results_impl, results, filename, output_dir;
        export_json=export_json,
        export_vtk=export_vtk,
        export_hdf5=export_hdf5,
        export_jfem_binary=export_jfem_binary,
        export_report=export_report,
        timings=timings)
end

function _export_sol101(results, filename, output_dir, model, id_map, X,
                        jfem_node_ids, jfem_quads, jfem_trias, jfem_bars, jfem_rods,
                        jfem_tetras, jfem_hexas, jfem_pentas,
                        jfem_celas, jfem_rbe2s, jfem_rbe3s;
                        export_json::Bool=false,
                        export_vtk::Bool=false,
                        export_hdf5::Bool=false,
                        export_jfem_binary::Bool=true)
    is_nonlinear = get(results, "sol_type", 101) == 106
    needs_aggregated_results = export_json
    global_results =
        if needs_aggregated_results
            payload = Dict(
                "analysis_type" => is_nonlinear ? "SOL106_NONLINEAR_STATIC" : "SOL101_STATIC",
                "displacements" => [], "spc_forces" => [],
                "forces" => Dict("cbar"=>[], "quad4"=>[], "tria3"=>[], "crod"=>[], "conrod"=>[], "celas1"=>[]),
                "forces_bilin" => Dict("quad4"=>[], "tria3"=>[]),
                "stresses" => Dict("cbar"=>[], "quad4"=>[], "tria3"=>[], "crod"=>[], "conrod"=>[], "celas1"=>[], "ctetra"=>[], "chexa"=>[], "cpenta"=>[]),
                "strains" => Dict("cbar"=>[], "quad4"=>[], "tria3"=>[], "crod"=>[], "conrod"=>[], "celas1"=>[], "ctetra"=>[], "chexa"=>[], "cpenta"=>[]),
                "solver_diagnostics" => Any[],
            )
            if is_nonlinear
                payload["nonlinear_diagnostics"] = Any[]
                payload["nonlinear_solver_summary"] = get(results, "solver_diagnostics", Any[])
            end
            _export_attach_backend_metadata!(payload, results)
            payload
        else
            nothing
        end
    jfem_subcases_data = []
    if export_jfem_binary
        unavailable = Dict(sc["sid"] => _export_missing_shell_result_eids(sc, jfem_quads, jfem_trias)
            for sc in results["subcases"])
        filter!(pair -> !isempty(last(pair)), unavailable)
        if !isempty(unavailable)
            existing_binary = joinpath(output_dir, _export_base_name(filename) * ".jfem")
            isfile(_export_fs_path(existing_binary)) && throw(ArgumentError(
                "Static JFEM binary fields are unavailable, but an older binary already exists at $existing_binary. Use a fresh output directory or archive the old file before exporting this result."))
            @warn "Static JFEM binary export skipped because its fixed shell slots cannot represent unavailable force/stress fields. Other requested formats remain available." unavailable_shell_eids_by_subcase=unavailable
            _export_write_json(joinpath(output_dir, _export_base_name(filename) * ".BINARY_UNAVAILABLE.JSON"),
                Dict("binary_written" => false, "reason" => "unavailable_shell_force_or_stress_fields",
                    "unavailable_shell_eids_by_subcase" => unavailable), 2)
            export_jfem_binary = false
        end
    end

    for sc in results["subcases"]
        sid = sc["sid"]
        u = sc["raw_displacement"]
        stresses = sc["element_vonmises"]
        cc = model["CASE_CONTROL"]
        sub_cc = haskey(cc["SUBCASES"], sid) ? cc["SUBCASES"][sid] : Dict()

        if needs_aggregated_results
            append_requested_subcase_results!(global_results, sc, sub_cc)
            push!(global_results["solver_diagnostics"], Dict("sid" => sid, "details" => get(sc, "solver_diagnostics", Dict{String,Any}())))
            if is_nonlinear
                push!(global_results["nonlinear_diagnostics"], Dict(
                    "sid" => sid,
                    "details" => get(sc, "nonlinear_diagnostics", Dict{String,Any}()),
                ))
            end
        end

        if export_jfem_binary
            # Build JFEM subcase data only when binary export is requested.
            spc_id = get(sub_cc, "SPC", nothing)
            load_id = get(sub_cc, "LOAD", nothing)

            sc_data = collect_jfem_subcase_data(u, sc, id_map, jfem_node_ids,
                jfem_quads, jfem_trias, jfem_bars, jfem_rods,
                jfem_tetras, jfem_hexas, jfem_pentas;
                model=model, spc_id=spc_id, load_id=load_id)
            push!(jfem_subcases_data, (sid=sid, disp=sc_data.disp, shell=sc_data.shell,
                bar=sc_data.bar, rod=sc_data.rod, solid=sc_data.solid, spc=sc_data.spc,
                forces=sc_data.forces, moments=sc_data.moments))
        end

        if export_vtk
            export_vtk_subcase(filename, output_dir, sid, model, id_map, X, u, stresses;
                               shell_stresses=get(sc, "stresses", nothing))
        end
    end

    if export_json
        getfield(@__MODULE__, :export_json)(filename, output_dir, global_results)
    end
    if export_hdf5
        getfield(@__MODULE__, :export_reference_hdf5)(filename, output_dir, results)
    end
    if is_nonlinear
        if export_json
            export_nonlinear_json(filename, output_dir, results["subcases"];
                diagnostics=get(results, "solver_diagnostics", nothing),
                backend_metadata=_export_backend_metadata(results))
        end
    end
    if export_jfem_binary
        getfield(@__MODULE__, :export_jfem_binary)(filename, output_dir, id_map, X,
            jfem_node_ids, jfem_quads, jfem_trias, jfem_bars, jfem_rods,
            jfem_tetras, jfem_hexas, jfem_pentas,
            jfem_subcases_data;
            jfem_celas=jfem_celas, jfem_rbe2s=jfem_rbe2s, jfem_rbe3s=jfem_rbe3s)
    end
end
