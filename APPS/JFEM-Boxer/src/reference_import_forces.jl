# Inspect applied mechanical loads in the undeformed BASIC frame. Keep the
# native equivalent nodal arrows independent. In particular, adding those
# arrows to pressure integrals would count the same tractions twice.
const IMPORT_POINT_LOADS=("FORCE","MOMENT","FORCE1","FORCE2","MOMENT1","MOMENT2")
const IMPORT_BODY_LOADS=("GRAV","RFORCE","ACCEL1")
const IMPORT_LOAD_KEYS=("FORCEs","MOMENTs","FORCE1s","FORCE2s","MOMENT1s","MOMENT2s",
    "GRAVs","RFORCEs","ACCEL1s","ACCELs","PLOADs","PLOAD1s","PLOAD4s","SPCDs","LOAD_COMBOS")

imported_raw_load_sid(c)=length(c)>=3 ? tryparse(Int,strip(string(c[3]))) : nothing

# The native model omits some static cards entirely. Keep just their known
# SID and type. SPCD is retained separately by the native constraint inspector.
function imported_static_omissions(model,cards)
    excluded=Dict{Int,Vector{String}}()
    function register(sid,kind)
        kinds=get!(Vector{String},excluded,sid)
        kind in kinds || push!(kinds,kind)
    end
    for kind in ("PLOADX1","PLOADB3","PLOADX","RFORCE1","DEFORM","FORCEAX","MOMAX","PRESAX")
        for card in get(cards,kind,())
            sid=imported_raw_load_sid(card)
            sid===nothing || register(sid,kind)
        end
    end
    for card in get(model,"SPCDs",())
        register(Int(card["SID"]),"SPCD")
    end
    excluded
end

# These selectors are per subcase, even when two cases share the same LOAD
# and its cached external records. Keep each case's warnings independent.
function imported_force_case_warnings!(loads,control)
    warnings=loads["external_warnings"]=copy(loads["external_warnings"])
    for key in ("DLOAD","LOADSET")
        sid=imported_case_selector(control,key)
        sid!==nothing && sid>0 && push!(warnings,"$key=$sid excluded. Global Forces covers static mechanical load sets only.")
    end
    for key in ("TEMP","TEMPERATURE")
        sid=imported_case_selector(control,key)
        sid===nothing && continue
        sid>0 && push!(warnings,"$key=$sid excluded. Thermal equivalent loads are computed during analysis.")
        break
    end
end

# A LOAD tree can reference thousands of sets. Index ownership once instead
# of scanning every surface traction again for every referenced child SID.
function imported_external_catalog(model,excluded)
    counts=Dict{Int,Int}()
    lines=Any[]
    for key in IMPORT_LOAD_KEYS, card in get(model,key,())
        sid=Int(card["SID"])
        counts[sid]=get(counts,sid,0)+1
        key=="PLOAD4s" && get(card,"SORL","")=="LINE" && push!(lines,card)
    end
    for card in get(model,"_display_sload",())
        sid=imported_raw_load_sid(card)
        sid===nothing || (counts[sid]=get(counts,sid,0)+1)
    end
    (;counts,lines,excluded)
end

# LINE distinguishes omitted pressures from explicit zeros. Retain the four
# field-presence bits in parser order, including expanded THRU ranges.
function imported_line_masks!(model,cards)
    masks=NTuple{4,Bool}[]
    for c in get(cards,"PLOAD4",())
        length(c)>=15 && uppercase(strip(string(c[15])))=="LINE" || continue
        mask=ntuple(i->c[4+i]!==nothing && !isempty(strip(string(c[4+i]))),4)
        copies=1
        if uppercase(strip(string(c[9])))=="THRU"
            first_id=tryparse(Int,string(c[4]))
            last_id=tryparse(Int,string(c[10]))
            (first_id===nothing || last_id===nothing) && continue
            copies=last_id-first_id+1
        end
        for _ in 1:copies
            push!(masks,mask)
        end
    end
    isempty(masks) || (model["_display_line_masks"]=masks)
    nothing
end

function imported_external_grid(kind,sid,gid,i,X,force,moment)
    all(isfinite,force) && all(isfinite,moment) || throw(ArgumentError("nonfinite load at GRID $gid"))
    Dict{String,Any}("type"=>kind,"sid"=>sid,"gid"=>gid,"node_index"=>i-1,
        "position"=>X[i,:],"force"=>force,"moment"=>moment)
end

function imported_point_record(native,model,index,X,kind,card,factor)
    # FORCE1/2 and MOMENT1/2 are retained by the native parser for diagnostics
    # with their original G, magnitude and reference GRID fields.
    function grid(field,k)
        raw=get(card,field,get(get(card,"FIELDS",()),k,nothing))
        id=raw isa Integer ? Int(raw) : tryparse(Int,strip(string(raw)))
        id!==nothing && haskey(index,id) || throw(ArgumentError("invalid or missing GRID $raw for $field"))
        id
    end
    gid=haskey(card,"GID") ? grid("GID",1) : grid("G",1)
    i=index[gid]
    if kind in ("FORCE","MOMENT")
        # N1..3 multiply the magnitude directly, even for a non-unit vector.
        direction=native.Solver.get_coord_transform(model,Int(get(card,"CID",0)),card["Dir"];position=view(X,i,:))
    else
        ref(j)=X[index[grid("G$j",j+2)],:]
        d=ref(2)-ref(1)
        endswith(kind,"2") && (d=cross(d,ref(4)-ref(3)))
        norm(d)>0 || throw(ArgumentError("coincident or parallel reference GRIDs give no direction"))
        direction=normalize(d)
    end
    v=direction .* Float64(card["Mag"]) .* factor
    force,moment=startswith(kind,"FORCE") ? (v,zeros(3)) : (zeros(3),v)
    imported_external_grid(kind,Int(card["SID"]),gid,i,X,force,moment)
end

function imported_line_records(native,model,index,X,card,mask,factor)
    eid=Int(card["EID"])
    shell=get(model["CSHELLs"],string(eid),nothing)
    shell===nothing && throw(ArgumentError("no matching shell"))
    ids=shell["NODES"]; n=length(ids)
    n in (3,4) || throw(ArgumentError("requires a three- or four-corner linear shell"))
    points=[X[index[id],:] for id in ids]
    frame=shell_geometric_frame(Tuple.(points))
    norm3(frame[3])>0 || throw(ArgumentError("degenerate shell"))
    p=get(card,"PCORNER",fill(Float64(card["P"]),4))
    mode=get(card,"LDIR","")
    given=haskey(card,"N") && norm(card["N"])>0
    given && !isempty(mode) && throw(ArgumentError("specify either N1..3 or LDIR"))
    n==3 && mask[4] && throw(ArgumentError("P4 supplied for a triangular shell"))
    uniform=count(mask)==1
    rows=Dict{String,Any}[]
    for i in 1:n
        j=mod1(i+1,n)
        mask[i] && (uniform || mask[j]) || continue
        a,b=points[i],points[j]
        edge=b-a; L=norm(edge)
        L>0 || throw(ArgumentError("degenerate edge $i"))
        center=a+edge/2
        dir=if given
            normalize(native.Solver.get_coord_transform(model,Int(get(card,"CID",0)),card["N"];position=center))
        elseif mode=="TANG"
            edge/L
        elseif mode in ("","NORM")
            normalize(cross(edge,collect(frame[3])))
        else
            collect(frame[findfirst(==(mode),("X","Y","Z"))])
        end
        # The free couple at the midpoint exactly preserves the first moment
        # of a linear edge load, even for opposite end tractions with zero sum.
        fa=(factor*p[i]).*dir
        fb=uniform ? fa : (factor*p[j]).*dir
        force=(L/2).*(fa+fb)
        moment=(L/12).*cross(edge,fb-fa)
        all(isfinite,force) && all(isfinite,moment) || throw(ArgumentError("nonfinite edge load"))
        line=Dict("a"=>a,"b"=>b,"fa"=>fa,"fb"=>fb,"ma"=>zeros(3),"mb"=>zeros(3))
        push!(rows,Dict{String,Any}("type"=>"PLOAD4 LINE","sid"=>Int(card["SID"]),"eid"=>eid,
            "nodes"=>[index[ids[i]]-1,index[ids[j]]-1],"weights"=>[.5,.5],
            "gid"=>nothing,"node_index"=>nothing,"position"=>center,"force"=>force,"moment"=>moment,"line"=>line))
    end
    isempty(rows) && throw(ArgumentError("specify one corner pressure or adjacent end pressures"))
    rows
end

function imported_body_loads!(rows,warnings,native,model,index,X,scales,unselected,catalog)
    groups=Dict{Tuple{String,Int},Vector{Any}}()
    for kind in IMPORT_BODY_LOADS, card in get(model,kind*"s",())
        sid=Int(card["SID"])
        unselected || haskey(scales,sid) || continue
        push!(get!(Vector{Any},groups,(kind,sid)),card)
    end
    isempty(groups) && return
    # Shallow copy only the model dictionary. Share all geometry, mass data
    # and properties, clear other load families and apply LOAD factors once.
    isolated=copy(model)
    for key in IMPORT_LOAD_KEYS
        isolated[key]=Any[]
    end
    isolated["_disable_thermal_in_resolve_loads"]=true
    ids=Vector{Int}(undef,length(index))
    for (gid,i) in index
        ids[i]=gid
    end
    F=zeros(6length(ids))
    for ((kind,sid),cards) in sort!(collect(groups);by=first)
        factor=unselected ? 1.0 : scales[sid]
        if kind=="ACCEL1" && catalog.counts[sid]>1
            push!(warnings,"ACCEL1 SID=$sid shares a load set. Displayed separately. Use a unique SID for native analysis.")
        end
        # Retry individually on failure so a bad CID or acceleration cannot
        # hide a valid sibling with the same SID.
        function resolve(cards)
            fill!(F,0.)
            isolated[kind*"s"]=cards
            try
                native.Solver.resolve_loads(isolated,sid,factor,index,Dict{Int,Any}(),X,F)
                all(isfinite,F) || throw(ArgumentError("nonfinite nodal loads"))
            catch err
                err isa InterruptException && rethrow()
                if length(cards)>1
                    for card in cards
                        resolve([card])
                    end
                else
                    push!(warnings,"$kind SID=$sid skipped: "*sprint(showerror,err))
                end
                return
            finally
                isolated[kind*"s"]=Any[]
            end
            for (i,gid) in enumerate(ids)
                k=6i
                all(iszero,view(F,k-5:k)) && continue
                push!(rows,imported_external_grid(kind,sid,gid,i,X,F[k-5:k-3],F[k-2:k]))
            end
            all(iszero,F) && push!(warnings,"$kind SID=$sid produced zero nodal loads. Check mass, GRID selection and acceleration.")
        end
        resolve(cards)
    end
end

function imported_external_loads!(result,native,model,index,X,load,unselected,catalog)
    rows=result["external_loads"]=Dict{String,Any}[]
    warnings=result["external_warnings"]=String[]
    load===nothing && !unselected && return
    scales=try
        native.Solver._load_sid_scales(model,load)
    catch err
        err isa InterruptException && rethrow()
        push!(warnings,sprint(showerror,err))
        return
    end
    missing=0
    for sid in sort!(collect(keys(unselected ? catalog.excluded : scales)))
        if haskey(catalog.excluded,sid)
            for kind in catalog.excluded[sid]
                missing+=1
                missing<=5 || continue
                reason=kind=="SPCD" ? "Inspect prescribed displacements under constraints." :
                    "This load family is unsupported. Inspect the source deck."
                push!(warnings,"$kind SID=$sid excluded. $reason")
            end
        elseif !haskey(catalog.counts,sid)
            missing+=1
            missing<=5 && push!(warnings,"LOAD references SID=$sid without a recognized load. Check the source deck.")
        end
    end
    missing>5 && push!(warnings,"$(missing-5) more unsupported or unresolved load sets.")
    skipped=0;geometric=false
    for kind in IMPORT_POINT_LOADS, card in get(model,kind*"s",())
        sid=Int(card["SID"])
        factor=unselected ? 1.0 : get(scales,sid,0.0)
        iszero(factor) && continue
        try
            push!(rows,imported_point_record(native,model,index,X,kind,card,factor))
            geometric |= !(kind in ("FORCE","MOMENT"))
        catch err
            err isa InterruptException && rethrow()
            skipped+=1
            skipped<=5 && push!(warnings,"$kind SID=$sid skipped: "*sprint(showerror,err))
        end
    end
    geometric && push!(warnings,"FORCE1/2 and MOMENT1/2 use undeformed GRID directions for inspection. Native analysis does not support these cards.")
    displayed_line=false
    for (line_index,card) in enumerate(catalog.lines)
        sid=Int(card["SID"])
        factor=unselected ? 1.0 : get(scales,sid,0.0)
        iszero(factor) && continue
        try
            mask=get(get(model,"_display_line_masks",()),line_index,nothing)
            mask===nothing && throw(ArgumentError("original pressure fields unavailable. Reimport the BDF."))
            append!(rows,imported_line_records(native,model,index,X,card,mask,factor))
            displayed_line=true
        catch err
            err isa InterruptException && rethrow()
            skipped+=1
            skipped<=5 && push!(warnings,"PLOAD4 LINE SID=$sid EID=$(card["EID"]) skipped: "*sprint(showerror,err))
        end
    end
    skipped>5 && push!(warnings,"$(skipped-5) more point or line loads skipped.")
    displayed_line && push!(warnings,"PLOAD4 LINE uses shell edges for inspection. Native analysis does not integrate these as edge loads.")
    imported_body_loads!(rows,warnings,native,model,index,X,scales,unselected,catalog)
    nothing
end
