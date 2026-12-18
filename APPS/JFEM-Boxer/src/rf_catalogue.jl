# Discrete RF sizing on a fixed mesh. Keep the original bounds throughout a
# search. Recomputing the default upper bound after changing a gauge would
# silently change the feasible set at every accepted step.
const RF_CATALOGUE_FIELDS = Dict(
    "sheet_or_plate"=>("thickness",), "square_cap"=>("side",),
    "runout_connector"=>("side",), "blade"=>("height","web_thickness"),
    "t_stringer"=>("flange_width","height","flange_thickness","web_thickness"))
const RF_CATALOGUE_ATOL = 1e-11 # metres, for matching decimal catalogue values

struct RFCatalogueEntry
    id::String
    family::String
    values::Dict{String,Float64}
    rule::String
    source::String
end

struct RFCatalogueLocation
    path::String
    family::String
    indices::Vector{Int}
    choices::Vector{String}
    initial::String
end

# One CSV record per line. A quoted source can contain commas or
# escaped double quotes. Reject broken quoting and extra columns explicitly.
function rf_catalogue_fields(line)
    cells=String[]
    record=line*","
    i=firstindex(record)
    for m in eachmatch(r"(?:\"((?:[^\"]|\"\")*)\"|([^,\"]*)),",record)
        m.offset==i || throw(ArgumentError("Malformed CSV quoting in catalogue"))
        value=m[1]===nothing ? m[2] : replace(m[1],"\"\""=>"\"")
        push!(cells,strip(value))
        i+=ncodeunits(m.match)
    end
    i==ncodeunits(record)+1 || throw(ArgumentError("Malformed CSV record in catalogue"))
    cells
end

function rf_catalogue_rows(file::AbstractString)
    bytes=read(file)
    sha=bytes2hex(SHA.sha256(bytes))
    lines=readlines(IOBuffer(bytes))
    isempty(lines) && throw(ArgumentError("Empty catalogue file"))
    header=rf_catalogue_fields(chopprefix(first(lines),'\ufeff'))
    allunique(header) || throw(ArgumentError("Duplicate catalogue column"))
    rows=Dict{String,String}[]
    for (i,line) in enumerate(lines)
        (i==1 || isempty(strip(line))) && continue
        row=rf_catalogue_fields(line)
        length(row)==length(header) || throw(ArgumentError("Wrong number of catalogue fields on line $i"))
        push!(rows,Dict(zip(header,row)))
    end
    rows,sha
end

function rf_catalogue_rows(rows::AbstractVector)
    all(row->row isa AbstractDict,rows) || throw(ArgumentError("Expected a list of catalogue rows"))
    rows,bytes2hex(SHA.sha256(JSON.json(sensitivity_canonical(rows))))
end

function rf_catalogue_entries(input)
    rows,sha256=rf_catalogue_rows(input)
    isempty(rows) && throw(ArgumentError("The catalogue contains no entries"))
    entries=Dict{String,RFCatalogueEntry}()
    families=Dict{String,Vector{String}}()
    dimensions=("thickness","height","web_thickness","side","flange_width","flange_thickness")
    columns=("catalogue","entry_id","family","material_scope","rule","source",
             (key*"_mm" for key in dimensions)...)
    function required(row,key)
        v=get(row,key,nothing)
        v isa AbstractString && !isempty(strip(v)) || throw(ArgumentError("Missing catalogue field $key"))
        String(strip(v))
    end
    revision=required(first(rows),"catalogue")
    scope=required(first(rows),"material_scope")
    for row in rows
        id=required(row,"entry_id")
        all(key->key in columns,keys(row)) || throw(ArgumentError("Unexpected column at entry $id. Dimensions must use the named millimetre columns."))
        required(row,"catalogue")==revision || throw(ArgumentError("Mixed catalogue revisions at entry $id"))
        required(row,"material_scope")==scope || throw(ArgumentError("Mixed catalogue materials at entry $id"))
        haskey(entries,id) && throw(ArgumentError("Duplicate catalogue ID $id"))
        family=required(row,"family")
        haskey(RF_CATALOGUE_FIELDS,family) || throw(ArgumentError("Unsupported family $family for $id"))
        rule=required(row,"rule")
        rule==(family=="runout_connector" ? "fixed" : "choose_one") ||
            throw(ArgumentError("Invalid selection rule for $family entry $id"))
        values=Dict{String,Float64}()
        for key in dimensions
            value=get(row,key*"_mm","")
            if key in RF_CATALOGUE_FIELDS[family]
                v=value isa Real && !(value isa Bool) ? Float64(value) : tryparse(Float64,string(value))
                v!==nothing && isfinite(v) && v>0 || throw(ArgumentError("Entry $id needs a positive finite $key in mm"))
                values[key]=v/1000
            elseif value!==nothing && !isempty(strip(string(value)))
                throw(ArgumentError("Unexpected $key for $family entry $id"))
            end
        end
        if family=="t_stringer"
            dims=Tuple(values[key] for key in RF_CATALOGUE_FIELDS[family])
            validate_t_section_dimensions(dims,"Entry $id")
        end
        options=get!(families,family,String[])
        for other in options
            rule=="fixed" && throw(ArgumentError("A fixed runout must have exactly one entry"))
            all(k->abs(values[k]-entries[other].values[k])<=2RF_CATALOGUE_ATOL,keys(values)) &&
                throw(ArgumentError("Entries $other and $id are indistinguishable in $family"))
        end
        source=get(row,"source","")
        source isa AbstractString || throw(ArgumentError("Expected text in the source field at $id"))
        entries[id]=RFCatalogueEntry(id,family,values,rule,source)
        push!(options,id)
    end
    (;revision,sha256,scope,entries,families)
end

function rf_catalogue_variables(model,bounds)
    bounds isa AbstractDict || throw(ArgumentError("Supply bounds by sizing dimension ID"))
    variables=filter(v->v["sizing_variable"],rf_design_catalog(model;materialize=false)["variables"])
    isempty(variables) && throw(ArgumentError("No sizing dimensions are available"))
    byid=Dict(v["id"]=>v for v in variables)
    for (id,limits) in bounds
        haskey(byid,id) || throw(ArgumentError("Unknown catalogue dimension $id"))
        limits isa AbstractDict && all(k->k in ("min","max"),keys(limits)) ||
            throw(ArgumentError("Expected min and/or max bounds in metres for $id"))
        v=byid[id]
        lo=get(limits,"min",v["lower_bound"])
        hi=get(limits,"max",v["upper_bound"])
        all(x->x isa Real && !(x isa Bool) && isfinite(x),(lo,hi)) &&
            v["lower_bound"]<=lo<=hi || throw(ArgumentError("Invalid bounds or relaxed minimum gauge for $id"))
        v["lower_bound"]=v["min"]=Float64(lo)
        v["upper_bound"]=v["max"]=Float64(hi)
    end
    variables
end

"""Read physical dimensions from resolved PSHELL, PBARL or PBAR cards."""
function rf_catalogue_dimensions(property,family)
    pid=property["pid"]
    if family=="sheet_or_plate"
        get(property,"type","")=="PSHELL" || throw(ArgumentError("Expected a monolithic shell at P$pid"))
        return (property["thickness_m"],)
    end
    section=get(property,"section",nothing)
    if family=="t_stringer"
        section!==nothing && section["shape"]=="T" && length(section["dimensions_m"])==4 ||
            throw(ArgumentError("Expected a four-dimension T section at P$pid"))
        dims=Tuple(section["dimensions_m"])
        validate_t_section_dimensions(dims,"P$pid")
        return dims
    end
    section!==nothing && section["shape"]=="BAR" || throw(ArgumentError("Expected a rectangular section at P$pid"))
    width,height=section["dimensions_m"]
    if family=="blade"
        return (height,width)
    end
    width==height || throw(ArgumentError("Expected a square section at P$pid"))
    (width,)
end

function rf_catalogue_match(entries,choices,family,property)
    fields=RF_CATALOGUE_FIELDS[family]
    actual=rf_catalogue_dimensions(property,family)
    match=findfirst(id->all(abs(entries[id].values[k]-v)<=RF_CATALOGUE_ATOL for (k,v) in zip(fields,actual)),choices)
    match===nothing && throw(ArgumentError("P$(property["pid"]) has no admissible $family entry for dimensions $(1000 .* actual) mm"))
    choices[match]
end

"""Bind a single-material catalogue to every local RF sizing property.

Input is a CSV file or a vector of dictionaries. Supply material_scope only
to explicitly equate the catalogue's material label with the model's single
sizing material. Bounds override the original limits by dimension ID in
metres and cannot reduce minimum gauges. All initial dimensions must be
admissible. Non-sizing properties such as attachment fittings stay fixed.
"""
function rf_bind_catalogue(m,input;material_scope=nothing,bounds=Dict())
    is_imported_model(m) && throw(ArgumentError("Catalogue binding requires a generated Boxer model"))
    catalog=rf_catalogue_entries(input)
    model=rf_materialized_model(m)
    variables=rf_catalogue_variables(model,bounds)
    grouped=Dict{Int,Vector{Int}}()
    for (i,v) in enumerate(variables)
        length(v["pids"])==1 && v["scale"]==1 && v["unit"]=="m" &&
            first(v["path"]) in ("properties.components","properties.panels") ||
            throw(ArgumentError("Expected one physical property in metres for $(v["id"])"))
        push!(get!(grouped,only(v["pids"]),Int[]),i)
    end
    properties=Dict(p["pid"]=>p for p in model_property_definitions(model))
    material=get(properties[first(keys(grouped))],"material",nothing)
    material===nothing && throw(ArgumentError("Catalogue binding requires monolithic properties"))
    something(material_scope,material["name"])==catalog.scope ||
        throw(ArgumentError("Catalogue material $(catalog.scope) does not match $(material["name"])"))
    locations=Dict{Int,RFCatalogueLocation}()
    for (pid,indices) in grouped
        p=properties[pid]
        get(p,"material",nothing)==material || throw(ArgumentError("P$pid has a different material"))
        dims=variables[indices]
        path=first(dims)["path"][1:end-1]
        all(v->v["path"][1:end-1]==path,dims) || throw(ArgumentError("Mixed property paths for P$pid"))
        fields=last.(getindex.(dims,"path"))
        section=get(p,"section",nothing)
        family=pid==PID_STRINGER_RUNOUT ? "runout_connector" :
               section isa AbstractDict && get(section,"shape","")=="T" ? "t_stringer" :
               fields==["side"] ? "square_cap" : fields==["thickness"] ? "sheet_or_plate" : "blade"
        sort(fields)==sort(collect(RF_CATALOGUE_FIELDS[family])) ||
            throw(ArgumentError("Unsupported catalogue dimensions for P$pid ($fields)"))
        function admissible(id)
            all(dims) do v
                x=catalog.entries[id].values[last(v["path"])]
                v["lower_bound"]-1e-13 <= x <= v["upper_bound"]+1e-13
            end
        end
        choices=filter(admissible,get(catalog.families,family,String[]))
        isempty(choices) && throw(ArgumentError("No catalogue entry meets the $family bounds at P$pid"))
        initial=rf_catalogue_match(catalog.entries,choices,family,p)
        locations[pid]=RFCatalogueLocation(join(path,"#"),family,indices,choices,initial)
    end
    merge(catalog,(;model,material,variables,locations))
end

"""Validate all bound locations on a candidate model against the original bounds."""
function rf_catalogue_assignment(b,model=b.model)
    model.node_ids==b.model.node_ids && model.xyz==b.model.xyz &&
        length(model.groups)==length(b.model.groups) &&
        all(x.pid==y.pid && x.eids==y.eids && x.conn==y.conn for (x,y) in zip(model.groups,b.model.groups)) ||
        throw(ArgumentError("The candidate mesh no longer matches the catalogue binding"))
    properties=Dict(p["pid"]=>p for p in model_property_definitions(model))
    assignment=Dict{Int,String}()
    for (pid,loc) in b.locations
        p=get(properties,pid,nothing)
        p!==nothing && get(p,"material",nothing)==b.material ||
            throw(ArgumentError("Missing or incompatible material at P$pid"))
        assignment[pid]=rf_catalogue_match(b.entries,loc.choices,loc.family,p)
    end
    assignment
end

function rf_catalogue_location(b,pid)
    pid isa Integer && !(pid isa Bool) && haskey(b.locations,pid) ||
        throw(ArgumentError("Unknown catalogue property $pid"))
    b.locations[pid]
end

"""Intersect admissible entry IDs across a proposed manufacturing zone."""
function rf_catalogue_choices(b,pids)
    isempty(pids) && throw(ArgumentError("A catalogue zone needs at least one property"))
    options=copy(rf_catalogue_location(b,first(pids)).choices)
    for pid in Iterators.drop(pids,1)
        intersect!(options,rf_catalogue_location(b,pid).choices)
    end
    options
end
rf_catalogue_choices(b,pid::Integer)=copy(rf_catalogue_location(b,pid).choices)

function rf_catalogue_section_size(entry)
    v=entry.values
    if entry.family=="t_stringer"
        return v["flange_width"]*v["flange_thickness"]+(v["height"]-v["flange_thickness"])*v["web_thickness"]
    end
    entry.family in ("square_cap","runout_connector") ? v["side"]^2 : prod(values(v))
end

"""Adjacent whole entries by gauge or cross-sectional area, then ID."""
function rf_catalogue_neighbors(b,pid;entry=rf_catalogue_location(b,pid).initial)
    options=rf_catalogue_choices(b,pid)
    sort!(options;by=id->(rf_catalogue_section_size(b.entries[id]),id))
    index=findfirst(==(entry),options)
    index===nothing && throw(ArgumentError("Entry $entry is not available at P$pid"))
    [options[i] for i in (index-1,index+1) if i in eachindex(options)]
end

"""Apply a partial or complete PID to entry assignment to the bound baseline.

All dimensions of a blade or T are updated together. The original model and
catalogue are unchanged. Recheck RFs on the returned model before acceptance.
"""
function rf_catalogue_model(b,assignment::AbstractDict)
    parameters=deepcopy(b.model.params)
    for (pid,id) in assignment
        location=rf_catalogue_location(b,pid)
        id isa AbstractString && id in location.choices || throw(ArgumentError("Entry $id is not admissible at P$pid"))
        for index in location.indices
            v=b.variables[index]
            sensitivity_set!(parameters,v,b.entries[id].values[last(v["path"])])
        end
    end
    sensitivity_model(b.model,parameters)
end
