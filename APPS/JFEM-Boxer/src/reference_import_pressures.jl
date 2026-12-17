# PLOAD display uses source faces and pressures, never equivalent nodal loads.
# Keep this path independent of solve availability: an unsupported analysis can
# still have well-defined pressure cards that the user needs to inspect.
const PRESSURE_SOLID_FACES=Dict(
    4=>((1,2,3),(1,2,4),(2,3,4),(3,1,4)),
    6=>((1,2,3),(4,5,6),(1,2,5,4),(2,3,6,5),(3,1,4,6)),
    8=>((1,2,3,4),(5,6,7,8),(1,2,6,5),(2,3,7,6),(3,4,8,7),(4,1,5,8)))

function pressure_face_key(nodes)
    a=sort(collect(nodes))
    (a[1],a[2],a[3],length(a)==4 ? a[4] : -1)
end

# PLOAD defines an oriented GRID polygon, not an element reference. Attach an
# EID for reporting only when exactly one element owns that set of corners.
function pressure_grid_owners(model,scales,unselected)
    owners=Dict{NTuple{4,Int},Union{Nothing,Int}}()
    for card in get(model,"PLOADs",())
        unselected || haskey(scales,Int(card["SID"])) || continue
        owners[pressure_face_key(card["NODES"])]=0
    end
    isempty(owners) && return owners
    function register(eid,nodes)
        key=pressure_face_key(nodes)
        haskey(owners,key) || return
        owners[key]=owners[key]===0 ? eid : nothing
    end
    for el in values(model["CSHELLs"])
        grids=el["NODES"]
        length(grids) in (3,4,6,8) || continue
        register(Int(el["ID"]),length(grids)>4 ? grids[1:length(grids)÷2] : grids)
    end
    for el in values(model["CSOLIDs"])
        grids=el["NODES"]
        for f in get(PRESSURE_SOLID_FACES,length(grids)==10 ? 4 : length(grids),())
            register(Int(el["ID"]),map(i->grids[i],f))
        end
    end
    owners
end

function imported_solid_pressure_face(card, nodes)
    g1=Int(get(card,"G1",0)); g3=Int(get(card,"G3",0))
    n=length(nodes)
    g1 in nodes || throw(ArgumentError("G1 must be a corner of the loaded face"))
    if n==4
        g3 in nodes && g1!=g3 || throw(ArgumentError("CTETRA needs the opposite corner G4"))
        return Int[g for g in nodes if g!=g3]
    elseif n==6 && g3==0
        return g1 in nodes[1:3] ? nodes[1:3] : nodes[4:6]
    elseif n in (6,8)
        # Native CPENTA and CHEXA side faces use a diagonal pair, not an edge.
        for face in PRESSURE_SOLID_FACES[n]
            length(face)==4 || continue
            i=findfirst(k->nodes[k]==g1,face)
            i===nothing && continue
            nodes[face[mod1(i+2,4)]]==g3 && return Int[nodes[k] for k in face]
        end
        throw(ArgumentError("G1/G3 must be diagonally opposite face corners"))
    end
    throw(ArgumentError("unsupported solid with $n nodes"))
end

# Gauss-Legendre on [0,1]. Two points per coordinate integrate both force
# and first moment exactly on straight T3 and planar bilinear Q4 patches.
# Warped area and fixed-direction tractions also need the non-polynomial |J|.
const PRESSURE_GAUSS2=((0.5-sqrt(1/12),0.5),(0.5+sqrt(1/12),0.5))
const PRESSURE_GAUSS8=Tuple(((1+sign*r)/2,w/2) for (r,w) in (
    (0.1834346424956498,0.3626837833783620), (0.5255324099163290,0.3137066458778873),
    (0.7966664774136267,0.2223810344533745), (0.9602898564975363,0.1012285362903763))
    for sign in (-1,1))

# Interpolate pressure from corners only. For a T6 or Q8, the remaining shape
# functions multiply the offset of each midside GRID from its edge midpoint.
@inline function pressure_basis(::Val{N},r,s) where N
    a,b=1-r,1-s
    if N==3 || N==6
        t=a-s
        p=(t,r,s); dr=(-1.,1.,0.); ds=(-1.,0.,1.)
        N==3 && return p,dr,ds
        return (p...,4t*r,4r*s,4s*t),(dr...,4(t-r),4s,-4s),(ds...,-4r,4r,4(t-s))
    end
    p=(a*b,r*b,r*s,a*s); dr=(-b,b,s,-s); ds=(-a,-r,r,a)
    N==4 && return p,dr,ds
    u,v=4r*a,4s*b; du,dv=4(a-r),4(b-s)
    (p...,u*b,v*r,u*s,v*a),(dr...,du*b,v,du*s,-v),(ds...,-u,dv*r,u,dv*a)
end

# Suppress cancellation noise before normalizing force vectors. Each
# component has its own integration scale, independent of the model units.
@inline function pressure_center_result(force,moment,absforce,absmoment,center)
    resultant=ntuple(i->abs(force[i])<=32eps()*absforce[i] ? 0. : force[i],3)
    local_moment=map(moment,cross3(center,resultant),absmoment) do mi,oi,scale
        m=mi-oi
        abs(m)<=32eps()*(scale+abs(oi)) ? 0. : m
    end
    resultant,local_moment
end

"""Integrate BASIC traction and moment about the origin on the undeformed face.

Use the actual oriented area vector at each quadrature point for normal loads.
For a prescribed BASIC direction, use that fixed vector times the local area.
Accumulate first moments relative to one GRID to retain small couples on models
located far from the origin. No FE force distribution or solve is involved.
"""
function pressure_integral(::Val{N},X,indices,pressures,fixed,planar) where N
    nc=N>4 ? N÷2 : N
    origin=ntuple(j->X[indices[1],j],3)
    points=ntuple(i->ntuple(j->X[indices[i],j]-origin[j],3),Val(N))
    coords=ntuple(Val(N)) do i
        i<=nc && return points[i]
        k=i-nc
        points[i] .- 0.5 .* (points[k] .+ points[mod1(k+1,nc)])
    end
    area=0.
    force=moment=firstmoment=absforce=absmoment=(0.,0.,0.)
    # For a warped or higher-order face, unit normal pressure need not
    # act through its area centroid. Accumulate its exact correction in
    # the same integration pass so the viewer can subtract a datum locally.
    local_normal=!planar && fixed===nothing
    unitforce=unitmoment=absunitforce=absunitmoment=(0.,0.,0.)
    rule=planar && N<=4 ? PRESSURE_GAUSS2 : PRESSURE_GAUSS8
    for (r,wr) in rule, (v,wv) in rule
        # Duffy map from the square to the reference triangle.
        scale=nc==3 ? 1-r : 1.
        w=wr*wv*scale
        shape,dr,ds=pressure_basis(Val(N),r,v*scale)
        x=xr=xs=(0.,0.,0.)
        for i in 1:N
            x=x .+ shape[i] .* coords[i]
            xr=xr .+ dr[i] .* coords[i]
            xs=xs .+ ds[i] .* coords[i]
        end
        normal=cross3(xr,xs)
        jac=norm3(normal)
        area+=w*jac
        firstmoment=firstmoment .+ (w*jac) .* x
        p=sum(shape[k]*pressures[k] for k in 1:nc)
        df=(w*p) .* (fixed===nothing ? normal : jac .* fixed)
        dm=cross3(x,df)
        force=force .+ df
        moment=moment .+ dm
        absforce=absforce .+ abs.(df)
        absmoment=absmoment .+ abs.(dm)
        if local_normal
            du=w .* normal
            mu=cross3(x,du)
            unitforce=unitforce .+ du
            unitmoment=unitmoment .+ mu
            absunitforce=absunitforce .+ abs.(du)
            absunitmoment=absunitmoment .+ abs.(mu)
        end
    end
    area>0 && isfinite(area) || throw(ArgumentError("invalid pressure face area"))
    center=firstmoment ./ area
    force,moment_center=pressure_center_result(force,moment,absforce,absmoment,center)
    unit=local_normal ? pressure_center_result(unitforce,unitmoment,absunitforce,absunitmoment,center) : nothing
    moment=moment .+ cross3(origin,force)
    all(isfinite,force) && all(isfinite,moment) && all(isfinite,center) ||
        throw(ArgumentError("nonfinite pressure resultant"))
    (;area,center=collect(origin .+ center),force=collect(force),
      moment=collect(moment),moment_center=collect(moment_center),unit)
end

function imported_pressure_face(native,model,index,X,card,factor,owners)
    sid=Int(card["SID"])
    eid=get(card,"EID",nothing)
    # The native parser expands both THRU formats. It normalizes PLOAD2 to
    # uniform PLOAD4 records without the PLOAD4 CID / SORL fields.
    kind=eid===nothing ? "PLOAD" : haskey(card,"SORL") ? "PLOAD4" : "PLOAD2"
    solid=nothing
    if eid===nothing
        grids=card["NODES"]
        owner=get(owners,pressure_face_key(grids),nothing)
        eid=owner===0 ? nothing : owner
    else
        shell=get(model["CSHELLs"],string(eid),nothing)
        if shell===nothing
            solid=get(model["CSOLIDs"],string(eid),nothing)
            solid===nothing && throw(ArgumentError("no matching shell or solid"))
            grids=imported_solid_pressure_face(card,solid["NODES"])
        else
            grids=shell["NODES"]
        end
    end
    indices=Int[index[g] for g in grids]
    # The pressure contour is defined on corners. Keep midside GRIDs in the
    # centroid for the coordinate transform, as in the native load resolver.
    n=length(indices)
    nc=n in (6,8) ? n÷2 : n
    nc in (3,4) || throw(ArgumentError("unsupported pressure face"))
    nodes=indices[1:nc]
    xyz=X[nodes,:]
    normal=nc==3 ? cross(xyz[2,:]-xyz[1,:],xyz[3,:]-xyz[1,:]) :
                    cross(xyz[3,:]-xyz[1,:],xyz[4,:]-xyz[2,:])
    norm(normal)>1e-30 || throw(ArgumentError("degenerate pressure face"))
    direction=normalize(normal)
    if solid!==nothing
        # A positive solid pressure points into the volume. Start the pressure
        # interpolation at G1 and orient the face toward the element centre.
        ids=Int[index[g] for g in solid["NODES"]]
        inside=vec(sum(X[ids,:];dims=1))/length(ids)
        if dot(direction,inside-vec(sum(xyz;dims=1))/nc)<0
            reverse!(nodes)
            direction=-direction
        end
        nodes=circshift(nodes,1-findfirst(==(index[card["G1"]]),nodes))
    end
    planar=n==3 || (n==4 && abs(dot(xyz[2,:]-xyz[1,:],direction))<=1.e-12*norm(xyz[2,:]-xyz[1,:]))
    prescribed=haskey(card,"N") && norm(card["N"])>1e-30
    if prescribed
        center=vec(sum(X[indices,:];dims=1))/n
        direction=normalize(native.Solver.get_coord_transform(model,Int(get(card,"CID",0)),
            normalize(card["N"]);position=center))
    end
    corners=get(card,"PCORNER",nothing)
    pressure=factor .* (corners===nothing ? fill(Float64(card["P"]),nc) : Float64.(corners[1:nc]))
    # Solid P2..Pn follow the outward normal from G1. Our integration nodes
    # wind inward to represent positive pressure, so reverse that tail too.
    solid!==nothing && corners!==nothing && reverse!(pressure,2,nc)
    all(isfinite,direction) && all(isfinite,pressure) || throw(ArgumentError("nonfinite pressure or direction"))
    result=pressure_integral(Val(n),X,n>4 ? indices : nodes,pressure,prescribed ? Tuple(direction) : nothing,planar)
    face=Dict{String,Any}("type"=>kind,"sid"=>sid,"eid"=>eid,"nodes"=>nodes.-1,
                     "prescribed"=>prescribed,
                     "pressures"=>pressure,"direction"=>direction,
                     "area"=>result.area,"center"=>result.center,"force"=>result.force,
                     "moment"=>result.moment,"moment_center"=>result.moment_center,
                     "local_normal"=>!planar && !prescribed)
    if result.unit!==nothing
        face["unit_force"]=collect(result.unit[1])
        face["unit_moment_center"]=collect(result.unit[2])
    end
    n>4 && (face["shape_nodes"]=indices.-1)
    face
end

function imported_pressure_faces!(loads,native,model,index,X,load,unselected)
    faces=loads["pressure_faces"]=Dict{String,Any}[]
    warnings=loads["pressure_warnings"]=String[]
    loads["pressure_unselected"]=unselected
    cards=Iterators.flatten((get(model,"PLOAD4s",()),get(model,"PLOADs",())))
    isempty(cards) && return
    load===nothing && !unselected && return
    scales=try
        native.Solver._load_sid_scales(model,load)
    catch err
        push!(warnings,sprint(showerror,err))
        return
    end
    owners=pressure_grid_owners(model,scales,unselected)
    # Sum coincident parallel pressures in the same corner ordering. For a
    # bulk-only deck each raw SID remains individually selectable by the UI.
    seen=Dict{Tuple{Int,NTuple{4,Int}},Vector{Int}}()
    # Keep the original contributions for type filters only when combining
    # different families or SIDs would otherwise lose their provenance.
    originals=Dict{String,Any}[]
    merged=BitSet()
    mixed=false
    skipped=0;line_count=0
    for card in cards
        sid=Int(card["SID"])
        factor=unselected ? 1.0 : get(scales,sid,0.0)
        iszero(factor) && continue
        if get(card,"SORL","SURF")=="LINE"
            line_count+=1
            continue
        end
        face=try
            imported_pressure_face(native,model,index,X,card,factor,owners)
        catch err
            err isa InterruptException && rethrow()
            skipped+=1
            if skipped<=5
                location=haskey(card,"EID") ? " EID=$(card["EID"])" : ""
                push!(warnings,"Pressure SID=$sid$location skipped: "*sprint(showerror,err))
            end
            continue
        end
        push!(originals,face)
        key=(unselected ? sid : 0,pressure_face_key(face["nodes"]))
        group=get!(Vector{Int},seen,key)
        previous=findfirst(group) do i
            other=faces[i]
            # Parallel at the centre does not imply the same traction field
            # on a warped face. Also keep coincident, distinct elements apart.
            face["eid"]==other["eid"] &&
                get(face,"shape_nodes",nothing)==get(other,"shape_nodes",nothing) &&
                other["local_normal"]==face["local_normal"] &&
                norm3(cross3(other["direction"],face["direction"]))<=1.e-12
        end
        if previous===nothing
            push!(faces,face)
            push!(group,length(faces))
        else
            i=group[previous]
            if !(i in merged)
                faces[i]=deepcopy(faces[i])
                push!(merged,i)
            end
            other=faces[i]
            mixed |= other["type"]!=face["type"] || other["sid"]!=sid
            alignment=dot(other["direction"],face["direction"])
            order=Int[findfirst(==(i),face["nodes"]) for i in other["nodes"]]
            other["pressures"] .+= sign(alignment) .* face["pressures"][order]
            # Integration already accounts for the direction and winding.
            for key in ("force","moment","moment_center")
                other[key] .+= face[key]
            end
            other["sid"]==sid || (other["sid"]=nothing)
            other["type"]==face["type"] || (other["type"]="Combined")
        end
    end
    skipped>5 && push!(warnings,"$(skipped-5) more pressure faces skipped.")
    line_count>0 && push!(warnings,"PLOAD4 LINE entries ($line_count) are edge loads. Inspect them under Global Loads.")
    if any(group->length(group)>1 && count(i->!all(iszero,faces[i]["pressures"]),group)>1,values(seen))
        push!(warnings,"Coincident pressures with distinct owners or directions are drawn separately.")
    end
    # Keep one record for an element whose pressures cancel exactly, so the
    # user can distinguish a balanced pressure system from an unloaded case.
    # Drop a cancelled direction if the same face has another active one.
    keep=trues(length(faces))
    for group in values(seen), i in group
        face=faces[i]
        all(iszero,face["pressures"]) || continue
        keep[i]=!any(j->j!=i && faces[j]["eid"]==face["eid"] &&
                     (j<i || !all(iszero,faces[j]["pressures"])),group)
        for key in ("force","moment","moment_center")
            fill!(face[key],0.)
        end
    end
    if mixed || !all(keep)
        loads["pressure_by_type"]=originals
    end
    deleteat!(faces,.!keep)
    if !isempty(faces) && !loads["available"]
        reason=replace(loads["note"],"Load visualization unavailable: "=>"")
        push!(warnings,"Showing source pressures. Equivalent nodal loads unavailable. "*reason)
    end
    nothing
end
