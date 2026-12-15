# Additional mechanical card formats for inspection. These display records
# never replace the solver's load vector.
function global_beam_row(native,model,index,X,card,raw,factor)
    eid=Int(card["EID"])
    bar=get(model["CBARs"],string(eid),get(model["CBEAMs"],string(eid),nothing))
    bar===nothing && throw(ArgumentError("missing CBAR or CBEAM $eid"))
    ia,ib=index[bar["GA"]],index[bar["GB"]]
    Vec=native.Solver.SVector{3,Float64}
    ga,gb=Vec(X[ia,:]),Vec(X[ib,:])
    _,_,_,a,b=native.Solver.bar_offsets_and_endpoints(bar,ga,gb;model,id_map=index,node_coords=X)
    axis=b-a
    L=norm(axis)
    L>0 && isfinite(L) || throw(ArgumentError("zero or invalid beam length"))
    # The solver's numeric LOAD_TYPE loses the trailing E and the distinction
    # between blank X2 (a point) and X2=1. Read the original fields if present.
    kind=uppercase(strip(string(raw===nothing ? card["LOAD_TYPE"] : raw[5])))
    if kind in ("1","2","3","4","5","6")
        kind=("FXE","FYE","FZE","MXE","MYE","MZE")[parse(Int,kind)]
    end
    occursin(r"^[FM][XYZ]E?$",kind) || throw(ArgumentError("unknown load direction $kind"))
    axis_id=findfirst(==(kind[2]),('X','Y','Z'))
    direction=if endswith(kind,"E")
        axes=native.Solver.beam_section_axes(bar,ga,axis,index,X;model)
        collect(axes[axis_id])
    else
        Float64[i==axis_id for i in 1:3]
    end
    scale=uppercase(strip(card["SCALE"]))
    scale in ("LE","FR","LEPR","FRPR") || throw(ArgumentError("unknown SCALE $scale"))
    units=startswith(scale,"FR") ? L : 1.
    x1=units*card["X1"]
    missing_end=raw!==nothing && (length(raw)<9 || isempty(strip(string(raw[9]))))
    x2=missing_end ? x1 : units*card["X2"]
    0<=x1<=x2<=L*(1+1e-10) || throw(ArgumentError("invalid load span on beam $eid"))
    u=axis/L
    start=collect(a+x1*u)
    stop=collect(a+x2*u)
    center=0.5 .* (start .+ stop)
    width=x2-x1
    projection=width>0 && endswith(scale,"PR") ? norm(cross(u,direction)) : 1.
    va=(factor*projection*card["P1"]) .* direction
    vb=(factor*projection*card["P2"]) .* direction
    all(isfinite,va) && all(isfinite,vb) || throw(ArgumentError("nonfinite beam intensity"))
    force=startswith(kind,"F")
    value=iszero(width) ? va : (width/2) .* (va .+ vb)
    # First moment of a linear density about its interval midpoint. This
    # remains a finite couple for equal and opposite intensities.
    couple=force ? (width/12) .* cross(stop-start,vb-va) : value
    row=Dict{String,Any}("type"=>"PLOAD1","sid"=>Int(card["SID"]),"eid"=>eid,
        "gid"=>nothing,"node_index"=>nothing,"nodes"=>[ia-1,ib-1],
        "weights"=>[1-(x1+x2)/(2L),(x1+x2)/(2L)],"position"=>center,
        "force"=>force ? value : zeros(3),"moment"=>couple)
    if width>0
        row["line"]=Dict("a"=>start,"b"=>stop,"fa"=>force ? va : zeros(3),
            "fb"=>force ? vb : zeros(3),"ma"=>force ? zeros(3) : va,"mb"=>force ? zeros(3) : vb)
    end
    row
end

function global_accel_position(cord,x)
    cord===nothing && return x
    v=hcat(cord["U"],cord["V"],cord["W"])'*(x-cord["Origin"])
    kind=get(cord,"TYPE","RECTANGULAR")
    if kind=="CYLINDRICAL"
        return (hypot(v[1],v[2]),atand(v[2],v[1]),v[3])
    elseif kind=="SPHERICAL"
        return (norm(v),atand(hypot(v[1],v[2]),v[3]),atand(v[2],v[1]))
    end
    v
end

# ACCEL prescribes a spatial scale table. Use the same unconstrained mass
# operator and CD rotations as ACCEL1 so offset masses also supply couples.
function global_accel_rows(native,model,index,X,card,factor,mass_cache)
    fields=card["FIELDS"]
    parse_number=native.ReferenceParser.parse_reference_number
    cid=Int(parse_number(fields[1],0))
    direction=Float64[parse_number(fields[j],0.) for j in 2:4]
    norm(direction)>0 || throw(ArgumentError("zero acceleration direction"))
    coordinate=findfirst(==(uppercase(strip(string(fields[5])))),("X","Y","Z"))
    coordinate===nothing && throw(ArgumentError("DIR must be X, Y or Z"))
    table=fields[8:end]
    last=findlast(x->!isempty(strip(string(x))),table)
    last!==nothing && last>=4 && iseven(last) || throw(ArgumentError("expected at least two LOC/VAL pairs"))
    pairs=Float64[parse_number(table[j],NaN) for j in 1:last]
    loc,values=pairs[1:2:end],pairs[2:2:end]
    all(isfinite,pairs) && all(>(0),diff(loc)) || throw(ArgumentError("invalid or unordered LOC/VAL pairs"))
    cord=cid==0 ? nothing : model["CORDs"][string(cid)]
    if mass_cache[]===nothing
        mass_cache[]=native.Solver._accel1_mass_context(model,index,X)
    end
    context=mass_cache[]
    acceleration=zeros(6length(index))
    for i in axes(X,1)
        pos=view(X,i,:)
        coord=global_accel_position(cord,pos)[coordinate]
        j=searchsortedlast(loc,coord)
        mag=j==0 ? values[1] : j==length(loc) ? values[end] :
            values[j]+(values[j+1]-values[j])*((coord-loc[j])/(loc[j+1]-loc[j]))
        vec=native.Solver.get_coord_transform(model,cid,direction;position=pos)
        acceleration[6i-5:6i-3]=context.rotations[i]'*(factor*mag .* vec)
    end
    F=context.mass*acceleration
    all(isfinite,F) || throw(ArgumentError("nonfinite equivalent mass load"))
    rows=Dict{String,Any}[]
    for (gid,i) in index
        all(iszero,view(F,6i-5:6i)) && continue
        r=context.rotations[i]
        push!(rows,Dict{String,Any}("type"=>"ACCEL","sid"=>Int(card["SID"]),"gid"=>gid,
            "node_index"=>i-1,"position"=>X[i,:],"force"=>r*F[6i-5:6i-3],"moment"=>r*F[6i-2:6i]))
    end
    rows
end

# SLOAD at a GRID acts in the T1 direction of the GRID's displacement
# coordinate system. A scalar point has neither a location nor an axis.
function global_sload_rows!(rows,warnings,native,model,index,X,scales,unselected)
    parse_number=native.ReferenceParser.parse_reference_number
    skipped=0
    for c in get(model,"_display_sload",())
        sid=tryparse(Int,strip(string(get(c,3,""))))
        sid===nothing && continue
        factor=unselected ? 1. : get(scales,sid,0.)
        iszero(factor) && continue
        for j in 4:2:8
            point=strip(string(get(c,j,"")))
            isempty(point) && continue
            try
                gid=tryparse(Int,point)
                haskey(index,gid) || throw(ArgumentError("no GRID position or T1 direction for point $point"))
                i=index[gid]
                cd=Int(get(model["GRIDs"][string(gid)],"CD",0))
                magnitude=strip(string(get(c,j+1,"")))
                value=isempty(magnitude) ? 0. : parse_number(magnitude,NaN)*factor
                force=native.Solver.get_coord_transform(model,cd,[value,0.,0.];position=view(X,i,:))
                push!(rows,imported_external_grid("SLOAD",sid,gid,i,X,force,zeros(3)))
            catch err
                err isa InterruptException && rethrow()
                skipped+=1
                skipped<=3 && push!(warnings,"SLOAD SID=$sid skipped. "*sprint(showerror,err))
            end
        end
    end
    skipped>3 && push!(warnings,"$(skipped-3) more SLOAD points skipped.")
end

function imported_global_beam_loads!(result,native,model,index,X,load,unselected)
    beams=get(model,"PLOAD1s",())
    accel=get(model,"ACCELs",())
    isempty(beams) && isempty(accel) && !haskey(model,"_display_sload") && return
    warnings=result["external_warnings"]
    rows=result["external_loads"]
    scales=try
        native.Solver._load_sid_scales(model,load)
    catch err
        err isa InterruptException && rethrow()
        push!(warnings,sprint(showerror,err))
        return
    end
    global_sload_rows!(rows,warnings,native,model,index,X,scales,unselected)
    raw=get(model,"_display_pload1",())
    if length(raw)!=length(beams)
        # Match the parser's skipped invalid IDs before pairing raw fields.
        parser=native.ReferenceParser
        raw=filter(c->all(j->parser.to_id(parser.parse_reference_number(get(c,j,"")))>0,3:4),raw)
    end
    mass_cache=Ref{Any}(nothing)
    for (kind,cards) in (("PLOAD1",beams),("ACCEL",accel))
        skipped=0
        for (i,card) in enumerate(cards)
            sid=Int(card["SID"])
            factor=unselected ? 1. : get(scales,sid,0.)
            iszero(factor) && continue
            try
                if kind=="PLOAD1"
                    original=i<=length(raw) ? raw[i] : nothing
                    push!(rows,global_beam_row(native,model,index,X,card,original,factor))
                else
                    append!(rows,global_accel_rows(native,model,index,X,card,factor,mass_cache))
                end
            catch err
                err isa InterruptException && rethrow()
                skipped+=1
                skipped<=3 && push!(warnings,"$kind SID=$sid skipped. "*sprint(showerror,err))
            end
        end
        skipped>3 && push!(warnings,"$(skipped-3) more $kind entries skipped.")
    end
end
