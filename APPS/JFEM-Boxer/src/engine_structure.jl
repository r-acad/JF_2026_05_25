# Engine inertia is kept separate from the wing's distributed structural mass.
# The engine has an explicitly editable elastic beam and a separate CG mass.
# Rib number 0 means "the rib in line with the engine": the interior physical rib whose
# attachment point is nearest the engine's BASIC Y, the engine axis lying along BASIC X.
const ENGINE_RIB_AUTOMATIC=0
const ENGINE_MOUNT_DEFAULTS=Dict{String,Any}(
    "aft_patch_nodes"=>1,"aft_cap_length_m"=>0.,"mount_model"=>"rigid","mount_k_translation"=>1e8,"mount_k_rotation"=>1e6,
    "mount_mass_kg"=>0.,"mount_force_allowable_N"=>1e5,"mount_moment_allowable_Nm"=>2e4)
const ENGINE_MOUNT_POSITIVE=("mount_k_translation","mount_k_rotation","mount_force_allowable_N","mount_moment_allowable_Nm")
const ENGINE_DEFAULTS=Dict{String,Any}("name"=>"Engine 1","enabled"=>true,
    "x"=>0.,"y"=>1.,"z"=>-1.,"mass"=>1000.,"length"=>3.,"aerodynamic_diameter"=>0.,
    "front_rib"=>ENGINE_RIB_AUTOMATIC,"aft_rib"=>ENGINE_RIB_AUTOMATIC,"aft_xc"=>.55,
    "E"=>70e9,"G"=>26e9,"A"=>.01,"I1"=>1e-4,"I2"=>1e-4,"J"=>2e-4,ENGINE_MOUNT_DEFAULTS...)
const ENGINE_MODEL_NOTE="Two massless CBAR halves run along BASIC X. One CONM2 carries the bare engine mass at the CG with slender-line inertia Iy=Iz=mL^2/12 and Ix=0. The front and aft RBE3s distribute loads from the CG and aft beam end to the upper and lower front-spar caps at the two neighboring physical ribs. An automatic rib is the interior rib closest to the engine BASIC Y. The aft patch also includes one, three or five lower nodes on the selected rib sharing one unit of weight. A nonzero aft cap length in BASIC Y distributes each adjacent lower cap's unit weight over a centred pad. A near-collinear patch includes a cap rotation. Rigid mounts use direct interpolation. Elastic mounts add a six-direction BASIC CBUSH at each station and split any extra mount mass between the wing-side reference GRIDs. Replace example stiffnesses and allowables with verified engine and mount data."

function normalize_engines(value)
    value isa AbstractVector&&length(value)<=100||throw(ArgumentError("engines.items must be a table of at most 100 engines"))
    result=Dict{String,Any}[];names=Set{String}()
    for raw in value
        raw isa AbstractDict||throw(ArgumentError("Each engine must be a set of named fields"))
        unknown=sort!([String(k) for k in keys(raw) if !(k in keys(ENGINE_DEFAULTS))])
        isempty(unknown)||throw(ArgumentError("Engine definition contains unknown fields: "*join(unknown,", ")*". An engine has only: "*join(sort!(collect(keys(ENGINE_DEFAULTS));by=lowercase),", ")*". Thrust is not an engine field: it is entered for each load case"))
        row=merge(ENGINE_DEFAULTS,raw);name=row["name"]
        name isa AbstractString&&!isempty(strip(name))&&length(name)<=80||throw(ArgumentError("Each engine needs a name of 1 to 80 characters"))
        name=strip(name);name in names&&throw(ArgumentError("Engine name $name is repeated"));push!(names,name);row["name"]=name
        row["enabled"] isa Bool||throw(ArgumentError("$name: enabled must be on or off"))
        for key in ("x","y","z","mass","length","aerodynamic_diameter","aft_xc","E","G","A","I1","I2","J")
            v=row[key];v isa Real&&!(v isa Bool)&&isfinite(v)||throw(ArgumentError("$name: $key must be finite"));row[key]=Float64(v)
        end
        for key in ("mass","length","E","G","A","I1","I2","J");row[key]>0||throw(ArgumentError("$name: $key must be positive"));end
        row["aerodynamic_diameter"]>=0||throw(ArgumentError("$name: aerodynamic diameter must be nonnegative"))
        0<=row["aft_xc"]<=1||throw(ArgumentError("$name: aft attachment x/c must be between 0 and 1"))
        for key in ("front_rib","aft_rib");row[key]=material_integer(row[key],"$name $key";minimum=ENGINE_RIB_AUTOMATIC);end
        row["aft_patch_nodes"]=material_integer(row["aft_patch_nodes"],"$name aft_patch_nodes")
        row["aft_patch_nodes"] in (1,3,5)||throw(ArgumentError("$name: choose 1, 3 or 5 aft rib nodes"))
        pad=row["aft_cap_length_m"]
        pad isa Real&&!(pad isa Bool)&&isfinite(pad)&&pad>=0&&isfinite(Float64(pad))||
            throw(ArgumentError("$name: aft cap contact length must be finite and nonnegative"))
        row["aft_cap_length_m"]=Float64(pad)
        row["mount_model"] isa AbstractString&&row["mount_model"] in ("rigid","elastic")||
            throw(ArgumentError("$name: select rigid or elastic engine mounts"))
        for key in ENGINE_MOUNT_POSITIVE
            row[key]=material_positive(row[key],"$name $key")
        end
        mass=row["mount_mass_kg"]
        mass isa Real&&!(mass isa Bool)&&isfinite(mass)&&mass>=0||
            throw(ArgumentError("$name: total mount mass must be finite and nonnegative"))
        row["mount_model"]=="elastic"||iszero(mass)||
            throw(ArgumentError("$name: select elastic mounts or enter zero additional mount mass"))
        row["mount_mass_kg"]=Float64(mass)
        push!(result,row)
    end
    result
end

"""Case thrusts use engine names, never row positions, and retain signed newtons."""
function normalize_engine_thrust(value)
    value isa AbstractVector&&length(value)<=100||throw(ArgumentError("loads.engine_thrust must be a table of at most 100 engine thrusts"))
    result=Dict{String,Any}[];names=Set{String}()
    for raw in value
        raw isa AbstractDict&&all(k->k in ("engine","thrust_n"),keys(raw))||
            throw(ArgumentError("Each engine thrust must contain only engine and thrust_n"))
        name=get(raw,"engine",nothing);force=get(raw,"thrust_n",0.)
        name isa AbstractString&&!isempty(strip(name))&&length(name)<=80||
            throw(ArgumentError("Each engine thrust needs its engine name"))
        name=strip(name);name in names&&throw(ArgumentError("Thrust for engine $name is repeated"));push!(names,name)
        force isa Real&&!(force isa Bool)&&isfinite(force)||throw(ArgumentError("$name: thrust must be a finite signed value in N"))
        push!(result,Dict{String,Any}("engine"=>name,"thrust_n"=>Float64(force)))
    end
    sort!(result;by=row->row["engine"])
end

"""Retain disabled-engine inputs, but refuse to silently drop renamed/deleted loads."""
function engine_thrust_inputs(p)
    defined=Dict(row["name"]=>row["enabled"] for row in normalize_engines(get(p,"engines.items",Any[])))
    thrusts=normalize_engine_thrust(get(p,"loads.engine_thrust",Any[]))
    for row in thrusts
        haskey(defined,row["engine"])||iszero(row["thrust_n"])||throw(ArgumentError(
            "Engine thrust refers to missing engine $(repr(row["engine"])). Review this load case's engine thrust after renaming or deleting an engine; select the intended engine or clear its thrust."))
        isfinite(row["thrust_n"]*Float64(get(p,"loads.load_factor",1.)))||throw(ArgumentError(
            "$(row["engine"]): thrust times the load multiplier must be finite"))
    end
    Dict(row["engine"]=>row["thrust_n"] for row in thrusts if get(defined,row["engine"],false))
end

function validate_engine_structure(p)
    rows=filter(r->r["enabled"],normalize_engines(get(p,"engines.items",Any[])))
    isempty(rows)&&return nothing
    _,ribs,_=span_stations(make_wing(p),p)
    for r in rows,key in ("front_rib","aft_rib")
        if r[key]==ENGINE_RIB_AUTOMATIC
            length(ribs)>=3||throw(ArgumentError("$(r["name"]): an engine attachment needs an interior physical rib with one rib on each side; the wing has $(length(ribs)) physical ribs. Reduce the rib pitch."))
        else
            r[key]<=length(ribs)||throw(ArgumentError("$(r["name"]): $key R$(r[key]) does not exist; the wing has $(length(ribs)) physical ribs"))
        end
    end
    nothing
end

engine_structure_data(m)=m.engine_structure
engine_records(m)=get(engine_structure_data(m),"engines",Any[])
engine_element_ids(m)=Int[eid for r in engine_records(m) for eid in vcat(r["rbe3_eids"],r["arm_eids"],r["beam_eids"],
    [r["mass_eid"]],r["bush_eids"],r["mount_mass_eids"])]

function engine_free_node!(reg,point)
    n=add_free_node!(reg,point);delete!(reg.index,reg.keys[n])
    reg.keys[n]=(-6,-n,-6);reg.index[reg.keys[n]]=n
    n
end

"""Choose only the supplemental rotation needed by a collinear RBE3 patch.

Translations on a straight cap line cannot identify rotation about that line.
The generated cap GRID displacement frames are BASIC (only separate movable
hinge GRIDs receive a CD), so the largest BASIC component of the line direction
completes its rank without adding other wing nodes or all three rotations.
"""
function engine_patch_rotation(reg,nodes,label,weights=nothing)
    length(nodes)>=2||throw(ArgumentError("$label needs at least two distinct wing nodes"))
    points=[reg.xyz[3n-2:3n] for n in nodes]
    center=isnothing(weights) ? sum(points)/length(points) : sum(weights[i]*p for (i,p) in enumerate(points))/sum(weights)
    offsets=[p-center for p in points];scale=maximum(norm3(v) for v in offsets)
    scale>1e-12||throw(ArgumentError("$label collapses to one position"))
    covariance=zeros(3,3)
    for (i,v) in enumerate(offsets)
        q=v/scale
        covariance.+=(isnothing(weights) ? 1. : weights[i]).*(q*q')
    end
    axes=LinearAlgebra.eigen(LinearAlgebra.Symmetric(covariance))
    # Dimensionless spread avoids a units-dependent collinearity test. Very
    # slight curvature is not used as an enormous artificial moment lever arm.
    spread=max(0.,axes.values[1]+axes.values[2])/axes.values[3]
    rotation=spread<=1e-6 ? argmax(abs.(axes.vectors[:,3]))+3 : 0
    rotation,spread
end

"""
The interior physical rib in line with the engine, for an attachment rib left automatic.

The engine axis lies along BASIC X, so the rib in line with it is the one whose attachment
point (the front-spar cap on the surface of this mount) has the BASIC Y nearest the engine's.
The first and last ribs are excluded because a mount uses the ribs on each side of its own.
Two equally near ribs give the inboard one.
"""
function engine_automatic_rib(g,row,upper)
    count=length(g.ribs)
    count>=3||throw(ArgumentError("$(row["name"]): an engine attachment needs an interior physical rib with one rib on each side; the wing has $count physical ribs. Reduce the rib pitch."))
    k=upper ? g.nh : 0
    distance(ri)=abs(grid_point(g,0,g.ribs[ri],k)[2]-row["y"])
    best=2
    for ri in 3:count-1
        distance(ri)<distance(best)&&(best=ri)
    end
    best
end

"""Replace an automatic attachment rib by its number in this FEM; report whether it was automatic."""
function engine_resolve_rib!(g,row,kind,upper)
    automatic=row[kind*"_rib"]==ENGINE_RIB_AUTOMATIC
    automatic&&(row[kind*"_rib"]=engine_automatic_rib(g,row,upper))
    automatic
end

"""Cap intersections at the immediately adjacent physical ribs, never FE rows."""
function engine_cap_nodes(reg,g,row,kind,upper)
    ri=row[kind*"_rib"];side=upper ? "upper" : "lower"
    1<ri<length(g.ribs)||throw(ArgumentError(
        "$(row["name"]): $kind attachment at R$ri needs one physical rib inboard and one outboard. Choose an interior rib: intermediate mesh nodes and the nominal-rib cap node are not substituted for adjacent ribs."))
    rows=Int[g.ribs[ri-1],g.ribs[ri+1]];k=upper ? g.nh : 0
    nodes=Int[get(reg.index,(0,jj,k),0) for jj in rows]
    all(>(0),nodes)&&length(unique(nodes))==2||throw(ArgumentError(
        "$(row["name"]): $kind attachment at R$ri cannot find distinct $side front-spar cap nodes at physical ribs R$(ri-1) and R$(ri+1). Check the spar mesh before defining this attachment."))
    nodes,rows
end

"""Project one uniform pad onto linear cap elements, conserving weight and first moment in BASIC Y."""
function engine_pad_weights(ys,center,len,label)
    half=len/2
    tol=64eps(Float64)*max(1.,abs(first(ys)),abs(ys[center]),abs(last(ys)),half)
    half>tol||throw(ArgumentError("$label: the pad is too short to resolve. Enter zero for point contact"))
    sign_y=sign(last(ys)-first(ys))
    y=sign_y.*(ys.-ys[center])
    all(>(tol),diff(y))||throw(ArgumentError("$label: the cap must progress monotonically in BASIC Y"))
    first(y)<=-half+tol && last(y)>=half-tol||throw(ArgumentError(
        "$label: the full pad must fit between the two neighboring ribs. Reduce aft cap contact length or move the mount away from the wing boundary"))
    w=zeros(length(y))
    for i in 1:length(y)-1
        a,b=y[i],y[i+1]
        lo=max(a,-half);hi=min(b,half)
        hi-lo>tol||continue
        # Exact integrals of the two linear shape functions over the overlap.
        frac=(hi-lo)/len
        w[i]+=frac*((b-hi)+(b-lo))/(2*(b-a))
        w[i+1]+=frac*((hi-a)+(lo-a))/(2*(b-a))
    end
    isapprox(sum(w),1.;atol=1.e-11,rtol=0.)||throw(ArgumentError("$label: cap grid cannot resolve the requested footprint"))
    w./sum(w)
end

"""Follow the actual lower cap bars, including knots added after structured meshing."""
function engine_cap_path(index,g,groups)
    next=Dict{Int,Int}()
    for gr in groups
        gr.kind==:bar&&startswith(gr.name,"SPAR_CAPS")||continue
        for i in eachindex(gr.eids)
            a,b=gr.conn[2i-1],gr.conn[2i]
            next[a]=b
        end
    end
    ns=[index[(0,first(g.ribs),0)]]
    stations=Int[1]
    for j in Iterators.drop(g.ribs,1)
        stop=index[(0,j,0)]
        while last(ns)!=stop
            n=get(next,last(ns),0)
            n>0&&length(ns)<=length(next)||throw(ArgumentError("Cannot trace the lower front-spar cap through the physical ribs"))
            push!(ns,n)
        end
        push!(stations,length(ns))
    end
    (;ns,stations)
end
engine_pad_range(path,r)=path.stations[max(1,r-1)]:path.stations[min(length(path.stations),r+1)]

function engine_pad_groups!(mount,reg,path,row)
    len=row["aft_cap_length_m"]
    cap=Int[];rows=Int[];wt=Dict{Int,Float64}()
    spread=Float64[]
    for (r,side) in zip(mount["cap_ribs"],("inboard_cap_nodes","outboard_cap_nodes"))
        js=engine_pad_range(path,r)
        ns=path.ns[js]
        y=[reg.xyz[3n-1] for n in ns]
        center=path.stations[r]-first(js)+1
        w=engine_pad_weights(y,center,len,"$(row["name"]) aft pad at R$r")
        # A linear interpolant of a quadratic lies above the exact curve.
        # Divide by L²/12 to expose coarse sampling even with exact centroids.
        push!(spread,12sum(w[i]*((y[i]-y[center])/len)^2 for i in eachindex(w)))
        support=Int[]
        for i in eachindex(w)
            w[i]>0||continue
            n=ns[i]
            push!(support,n)
            if !haskey(wt,n)
                push!(cap,n);push!(rows,reg.keys[n][2])
            end
            wt[n]=get(wt,n,0.)+w[i]
        end
        mount[side]=support
    end
    mount["cap_nodes"]=cap;mount["cap_span_indices"]=rows
    mount["pad_variance_ratios"]=spread
    # A supporting element can end on the central rib. Merge duplicate GRID
    # translations, keeping cap rotations independent of the rib's unit weight.
    capwt=[wt[n] for n in cap]
    rib=mount["rib_nodes"]
    for n in rib
        wt[n]=get(wt,n,0.)+1/length(rib)
    end
    mount["nodes"]=unique(vcat(cap,rib))
    mount["patch_note"]="Each aft cap contact spans $len m in BASIC Y, centred at its adjacent physical rib. Each pad and the selected lower rib patch contribute one unit of interpolation weight"
    [wt[n] for n in mount["nodes"]],capwt
end

function engine_mount_interpolation!(mount,reg,row,pad=nothing)
    weights=isnothing(pad) ? nothing : first(pad)
    rotation,spread=engine_patch_rotation(reg,mount["nodes"],"$(row["name"]) $(mount["kind"]) attachment at R$(mount["rib"])",weights)
    # Keep one unit of weight on each adjacent cap and one on the nominal
    # rib as a whole. A wider patch must not give that rib a larger vote.
    groups=Any[]
    if !isnothing(pad)
        for (n,w) in zip(mount["nodes"],weights)
            push!(groups,Dict{String,Any}("weight"=>w,"components"=>123,"nodes"=>[n]))
        end
        if rotation>0
            for (n,w) in zip(mount["cap_nodes"],last(pad))
                push!(groups,Dict{String,Any}("weight"=>w,"components"=>rotation,"nodes"=>[n]))
            end
        end
    elseif mount["kind"]=="aft"&&length(mount["rib_nodes"])>1
        push!(groups,Dict{String,Any}("weight"=>1.,"components"=>123,"nodes"=>copy(mount["cap_nodes"])))
        push!(groups,Dict{String,Any}("weight"=>1/length(mount["rib_nodes"]),"components"=>123,"nodes"=>copy(mount["rib_nodes"])))
    else
        push!(groups,Dict{String,Any}("weight"=>1.,"components"=>123,"nodes"=>copy(mount["nodes"])))
    end
    # Only cap nodes supply the missing rotation, also when the aft rib point
    # lies on that cap. The added lower-rib point keeps its translation role.
    isnothing(pad)&&rotation>0&&push!(groups,Dict{String,Any}("weight"=>1.,"components"=>rotation,"nodes"=>copy(mount["cap_nodes"])))
    mount["components"]=123;mount["rotation_component"]=rotation
    mount["transverse_spread_ratio"]=spread;mount["weight_groups"]=groups
    get(mount,"rib_automatic",false)&&(mount["patch_note"]="R$(mount["rib"]) chosen automatically as the rib in line with the engine (nearest its BASIC Y). "*mount["patch_note"])
    mount["patch_note"]*=rotation>0 ? "; translations plus BASIC rotation $(rotation-3) on the adjacent-rib cap supports to resolve a collinear/near-collinear cap line" : "; translations only"
    mount
end

function engine_front_mount!(reg,g,row)
    automatic=engine_resolve_rib!(g,row,"front",true)
    ri=row["front_rib"];j=g.ribs[ri];nodes,rows=engine_cap_nodes(reg,g,row,"front",true)
    mount=Dict{String,Any}("kind"=>"front","rib"=>ri,"rib_automatic"=>automatic,"eta"=>g.etas[j+1],
        "xc"=>g.upper_xcs[1,j+1],"actual_xc"=>g.upper_xcs[1,j+1],
        "position_m"=>collect(grid_point(g,0,j,g.nh)),"nodes"=>nodes,"cap_nodes"=>copy(nodes),
        "cap_span_indices"=>rows,"cap_ribs"=>[ri-1,ri+1],"inboard_cap_nodes"=>nodes[1:1],"outboard_cap_nodes"=>nodes[2:2],
        "patch_note"=>"Upper front-spar cap nodes at the immediately adjacent physical ribs R$(ri-1) and R$(ri+1); intermediate mesh nodes and the nominal-rib node are excluded")
    engine_mount_interpolation!(mount,reg,row)
end

function engine_lower_candidates(index,g,j)
    # Use an existing lower-skin node on the physical rib. Duplicate logical
    # stringer columns at a runout map to the same cap node; deduplicate them.
    candidates=Tuple{Int,Int,Float64}[];seen=Set{Int}()
    for i in 0:ni(g)
        side=g.collapsed[i+1,j+1];column=side<0 ? 0 : side>0 ? ni(g) : i
        node=get(index,(column,j,0),0)
        node>0&&!(node in seen)||continue
        push!(seen,node);push!(candidates,(node,column,g.lower_xcs[column+1,j+1]))
    end
    candidates
end

function engine_aft_mount!(reg,g,row,groups)
    automatic=engine_resolve_rib!(g,row,"aft",false)
    ri=row["aft_rib"];j=g.ribs[ri];xc=row["aft_xc"];cap_nodes,rows=engine_cap_nodes(reg,g,row,"aft",false)
    candidates=engine_lower_candidates(reg.index,g,j)
    isempty(candidates)&&throw(ArgumentError("$(row["name"]): aft attachment R$ri has no existing lower-surface rib nodes"))
    count=row["aft_patch_nodes"]
    length(candidates)>=count||throw(ArgumentError("$(row["name"]): aft attachment R$ri needs $count distinct lower rib nodes. Only $(length(candidates)) exist. Reduce the patch width or refine the chordwise mesh."))
    nearest=argmin([abs(c[3]-xc) for c in candidates])
    node,column,actual_xc=candidates[nearest]
    start=clamp(nearest-count÷2,1,length(candidates)-count+1)
    rib_nodes=Int[candidates[i][1] for i in start:start+count-1]
    nodes=vcat(cap_nodes,rib_nodes)
    mount=Dict{String,Any}("kind"=>"aft","rib"=>ri,"rib_automatic"=>automatic,"eta"=>g.etas[j+1],"xc"=>xc,"actual_xc"=>actual_xc,
        "position_m"=>reg.xyz[3node-2:3node],"nodes"=>nodes,"cap_nodes"=>copy(cap_nodes),
        "cap_span_indices"=>rows,"cap_ribs"=>[ri-1,ri+1],"inboard_cap_nodes"=>cap_nodes[1:1],"outboard_cap_nodes"=>cap_nodes[2:2],
        "rib_node"=>node,"rib_column"=>column,"rib_nodes"=>rib_nodes,
        "patch_note"=>"Lower front-spar cap nodes at the immediately adjacent physical ribs R$(ri-1) and R$(ri+1), plus the nominal rib's existing lower-surface node nearest the requested x/c; intermediate cap mesh nodes are excluded")
    if count>1
        mount["patch_note"]="Lower front-spar cap nodes at physical ribs R$(ri-1) and R$(ri+1), plus $count consecutive lower nodes on R$ri including the node nearest the requested x/c. The lower nodes on R$ri share one unit of translation weight"
    end
    pad=row["aft_cap_length_m"]>0 ? engine_pad_groups!(mount,reg,engine_cap_path(reg.index,g,groups),row) : nothing
    engine_mount_interpolation!(mount,reg,row,pad)
end

"""Connect the CG and aft end to wing interpolation references directly or through elastic mounts."""
function add_engine_structure!(reg,g,p,eid,groups)
    data=Dict{String,Any}("engines"=>Any[],"note"=>ENGINE_MODEL_NOTE,
        "first_eid"=>eid,"prior_nodes"=>length(reg.keys))
    used_materials=Set(material["id"] for material in material_definitions(p));next_mid=90_000_001
    for (index,row) in enumerate(normalize_engines(get(p,"engines.items",Any[])))
        row["enabled"]||continue
        front=engine_front_mount!(reg,g,row);aft=engine_aft_mount!(reg,g,row,groups)
        center=[row["x"],row["y"],row["z"]];cg=engine_free_node!(reg,center)
        a=engine_free_node!(reg,center+[-row["length"]/2,0.,0.]);b=engine_free_node!(reg,center+[row["length"]/2,0.,0.])
        elastic=row["mount_model"]=="elastic"
        for (mount,node) in ((front,cg),(aft,b))
            point=reg.xyz[3node-2:3node]
            mount["engine_node"]=node
            mount["ref"]=elastic ? engine_free_node!(reg,point) : node
            mount["reference_position_m"]=point
            mount["eid"]=eid;eid+=1
        end
        arm_eids=Int[]
        beam_eids=[eid,eid+1];mass_eid=eid+2;eid+=3
        bush_pid=elastic ? 39_100_000+index : nothing
        bush_eids=elastic ? [eid,eid+1] : Int[];eid+=length(bush_eids)
        mount_mass_eids=row["mount_mass_kg"]>0 ? [eid,eid+1] : Int[];eid+=length(mount_mass_eids)
        for (i,mount) in enumerate((front,aft))
            mount["bush_eid"]=elastic ? bush_eids[i] : nothing
            mount["mass_eid"]=isempty(mount_mass_eids) ? nothing : mount_mass_eids[i]
            mount["mass_kg"]=row["mount_mass_kg"]/2
        end
        while next_mid in used_materials;next_mid+=1;end
        mid=next_mid;push!(used_materials,mid);next_mid+=1
        inertia=row["mass"]*row["length"]^2/12
        isfinite(inertia)||throw(ArgumentError("$(row["name"]): engine mass/length overflowed the inertia calculation"))
        push!(data["engines"],Dict{String,Any}("name"=>row["name"],"cg_node"=>cg,
            "mass_kg"=>row["mass"],"length_m"=>row["length"],"center_of_gravity_m"=>center,
            "aerodynamic_diameter_m"=>row["aerodynamic_diameter"],
            "axis"=>[1.,0.,0.],"inertia_kg_m2"=>[[0.,0.,0.],[0.,inertia,0.],[0.,0.,inertia]],
            "conm2_inertia_kg_m2"=>[0.,0.,inertia,0.,0.,inertia],"mass_eid"=>mass_eid,
            "rbe3_eids"=>[front["eid"],aft["eid"]],"arm_eids"=>arm_eids,
            (key=>row[key] for key in keys(ENGINE_MOUNT_DEFAULTS))...,
            "bush_eids"=>bush_eids,"mount_mass_eids"=>mount_mass_eids,"bush_pid"=>bush_pid,
            "beam_eids"=>beam_eids,"beam_nodes"=>[a,cg,b],"mounts"=>[front,aft],
            "pid"=>39_000_000+index,"mid"=>mid,"E"=>row["E"],"G"=>row["G"],"A"=>row["A"],
            "I1"=>row["I1"],"I2"=>row["I2"],"J"=>row["J"],"orientation"=>[0.,1.,0.],
            "representation"=>"flexible_beam_lumped_cg_mass","note"=>ENGINE_MODEL_NOTE))
    end
    eid,data
end

function write_engine_structure(io,m)
    isempty(engine_records(m))&&return nothing
    banner!(io,"Engine elastic beams, CG masses and RBE3 attachment distribution")
    comment!(io,ENGINE_MODEL_NOTE)
    for r in engine_records(m)
        comment!(io,r["name"]*": mass "*string(r["mass_kg"])*" kg, length "*string(r["length_m"])*" m")
        for mount in r["mounts"]
            fields=Any[mount["eid"],nothing,m.node_ids[mount["ref"]],123456]
            for group in mount["weight_groups"]
                wt=group["weight"]
                if r["aft_cap_length_m"]>0 && mount["kind"]=="aft" &&
                   !get(io,:large_field,false) && !get(io,:full_precision,false) && .001<=wt<1
                    # Preserve a seventh decimal place in an eight-column
                    # pad weight. Keep the decimal point to mark a real.
                    s=Printf.@sprintf("%.7f",wt)
                    startswith(s,"0.")&&(wt=s[2:end])
                end
                append!(fields,Any[wt,group["components"],m.node_ids[group["nodes"]]...])
            end
            card!(io,"RBE3",fields)
        end
        card!(io,"MAT1",(r["mid"],r["E"],r["G"],nothing,0.))
        card!(io,"PBAR",(r["pid"],r["mid"],r["A"],r["I1"],r["I2"],r["J"],0.))
        for (eid,a,b) in zip(r["beam_eids"],r["beam_nodes"][1:2],r["beam_nodes"][2:3])
            card!(io,"CBAR",(eid,r["pid"],m.node_ids[a],m.node_ids[b],0.,1.,0.))
        end
        card!(io,"CONM2",Any[r["mass_eid"],m.node_ids[r["cg_node"]],0,r["mass_kg"],0.,0.,0.,nothing,r["conm2_inertia_kg_m2"]...])
        if r["mount_model"]=="elastic"
            kt=r["mount_k_translation"];kr=r["mount_k_rotation"]
            card!(io,"PBUSH",(r["bush_pid"],"K",kt,kt,kt,kr,kr,kr))
            for mount in r["mounts"]
                ref=m.node_ids[mount["ref"]]
                # Coincident endpoints require an explicit coordinate system.
                card!(io,"CBUSH",(mount["bush_eid"],r["bush_pid"],ref,m.node_ids[mount["engine_node"]],nothing,nothing,nothing,0))
                isnothing(mount["mass_eid"])||card!(io,"CONM2",(mount["mass_eid"],ref,0,mount["mass_kg"],0.,0.,0.))
            end
        end
    end
    nothing
end

function engine_connection_payload(m)
    collections=[Dict{String,Any}("name"=>name,"card"=>card,"point_mass"=>card=="CONM2","elements"=>Any[])
        for (name,card) in (("ENGINE_ATTACHMENTS","RBE3"),("ENGINE_BEAMS","CBAR"),("ENGINE_MASSES","CONM2"),("ENGINE_MOUNTS","CBUSH"))]
    add(i,eid,nodes,props)=push!(collections[i]["elements"],Dict("eid"=>eid,"type"=>collections[i]["card"],"nodes"=>nodes.-1,"properties"=>props))
    for r in engine_records(m)
        properties=Dict{String,Any}("Engine"=>r["name"],"Mass kg"=>r["mass_kg"],"Length m"=>r["length_m"],"Role"=>"Engine attachment")
        beam_properties=merge(properties,Dict("Role"=>"Elastic engine beam with concentrated CG mass",
            "PID"=>r["pid"],"MID"=>r["mid"],"E Pa"=>r["E"],"G Pa"=>r["G"],"Area m2"=>r["A"],"I1 m4"=>r["I1"],"I2 m4"=>r["I2"],"J m4"=>r["J"]))
        for mount in r["mounts"]
            ref_label=mount["kind"]=="front" ? "Engine CG" : "Aft beam end"
            if !isnothing(mount["bush_eid"])
                ref_label="Wing side at "*ref_label
                add(4,mount["bush_eid"],[mount["ref"],mount["engine_node"]],Dict(
                    "Engine"=>r["name"],"Role"=>"Elastic engine mount","Attachment"=>mount["kind"],"PID"=>r["bush_pid"],
                    "axis_system"=>0,"Translation N/m"=>r["mount_k_translation"],"Rotation Nm/rad"=>r["mount_k_rotation"],
                    "Force allowable N"=>r["mount_force_allowable_N"],"Moment allowable Nm"=>r["mount_moment_allowable_Nm"]))
            end
            if !isnothing(mount["mass_eid"])
                add(3,mount["mass_eid"],[mount["ref"]],Dict("Engine"=>r["name"],"Role"=>"Wing-side mount mass",
                    "Attachment"=>mount["kind"],"Mass kg"=>mount["mass_kg"]))
            end
            contact=Dict{String,Any}()
            if haskey(mount,"pad_variance_ratios")
                contact["Aft cap length (m)"]=r["aft_cap_length_m"]
                contact["Inboard pad variance ratio"],contact["Outboard pad variance ratio"]=mount["pad_variance_ratios"]
                contact["Pad resolution"]="Nodal variance divided by the uniform contact variance. Values close to 1 indicate finer spanwise sampling."
            end
            add(1,mount["eid"],vcat(mount["ref"],mount["nodes"]),merge(properties,contact,Dict("Attachment"=>mount["kind"],"Rib"=>mount["rib"],
                "Requested x/c"=>mount["xc"],"Actual x/c"=>mount["actual_xc"],"Reference"=>ref_label,"Adjacent cap ribs"=>mount["cap_ribs"],
                "Independent translation components"=>123,
                "reference_grid"=>m.node_ids[mount["ref"]],"reference_components"=>123456,
                "weight_groups"=>[Dict("wt"=>group["weight"],"comps"=>group["components"],"grids"=>m.node_ids[group["nodes"]]) for group in mount["weight_groups"]],
                "Supplemental rotation component"=>mount["rotation_component"],"Interpolation"=>mount["patch_note"])))
        end
        for (eid,a,b) in zip(r["beam_eids"],r["beam_nodes"][1:2],r["beam_nodes"][2:3])
            add(2,eid,[a,b],beam_properties)
        end
        add(3,r["mass_eid"],[r["cg_node"]],merge(properties,Dict("Role"=>"Engine concentrated CG mass","Inertia kg m2"=>r["inertia_kg_m2"])))
    end
    filter(c->!isempty(c["elements"]),collections)
end

# A physical rib may include runouts, sweep, twist or an inclined web.
# Send the exact eligible GRID indices and fractions, not interpolated points.
function engine_mount_index(m)
    ribs=Set(m.grid.ribs)
    Dict(key=>n for (n,key) in enumerate(m.node_keys)
        if key[2] in ribs && (key[3]==0 || key[1]==0&&key[3]==m.grid.nh))
end

function engine_mount_catalog(m)
    g=m.grid;index=engine_mount_index(m)
    path=engine_cap_path(index,g,m.groups)
    [Dict{String,Any}("upper"=>index[(0,j,g.nh)]-1,"lower"=>index[(0,j,0)]-1,
        "upper_y"=>grid_point(g,0,j,g.nh)[2],"lower_y"=>grid_point(g,0,j,0)[2],
        "lower_span"=>[(n-1,m.xyz[3n-1]) for n in path.ns[engine_pad_range(path,r)]],
        "candidates"=>[(node-1,xc) for (node,_,xc) in engine_lower_candidates(index,g,j)])
        for (r,j) in enumerate(g.ribs)]
end

function engine_mesh_compatible(m,p)
    m===nothing&&return false
    haskey(m.engine_structure,"first_eid")||return false
    # Renaming or deleting an engine also updates its thrust in every case.
    # Any other authored model change takes the ordinary generation path.
    without_thrust(rows)=[Dict(k=>v for (k,v) in row if k!="engine_thrust") for row in rows]
    for spec in SCHEMA
        key=spec.key
        key in ("engines.items","loads.engine_thrust")&&continue
        isequal(m.params[key],p[key])&&continue
        key=="loads.cases"&&isequal(without_thrust(m.params[key]),without_thrust(p[key]))&&continue
        return false
    end
    !isempty(m.params["engines.items"])||!isempty(p["engines.items"])||
        get(m.engine_structure,"after_removal",false)
end

"""Replace engine elements while retaining the generated wing, controls and aero mesh.

The generator numbers engines after wing/control nodes, before RBE3 and bay
references. Renumber only that tail when adding or removing engines. Existing
solved models may still refer to the old arrays, so never edit them in place.
"""
function build_or_update_engines(previous,p;progress=stage->nothing,summaries=true)
    m=previous
    engine_mesh_compatible(m,p)||return build_model(p;progress,summaries)
    validate_params(p)
    progress("Updating engine elements and attachments on the existing wing")
    g=m.grid;before=m.engine_structure["prior_nodes"];first_eid=m.engine_structure["first_eid"]
    reg=NodeRegistry(engine_mount_index(m),m.node_keys[1:before],m.xyz[1:3before])
    next_eid,engines=add_engine_structure!(reg,g,p,first_eid,m.groups)
    # Analyze first synchronizes the viewport and then requests a solver deck.
    # Keep the second request on the same grid after deleting the last engine.
    isempty(p["engines.items"])&&(engines["after_removal"]=true)
    nstruct=length(reg.keys);dn=nstruct-m.n_struct
    de=next_eid-first_eid-length(engine_element_ids(m))
    for i in m.n_struct+1:length(m.node_ids)
        role,_,k=m.node_keys[i]
        push!(reg.keys,(role,-(i+dn),k))
    end
    append!(reg.xyz,@view m.xyz[3*m.n_struct+1:end])
    spiders=[RBE3Spider(sp.eid+de,sp.ref+dn,sp.dep,sp.station,sp.eta) for sp in m.rbe3]
    bays=[FuelBaySpider(sp.eid+de,sp.mass_eid+de,sp.ref+dn,sp.dep,sp.start_rib,sp.end_rib) for sp in m.fuel_rbe3]
    # Beyond the last physical rib, loft points are mapped to virtual RBE3s.
    mapping=dn==0 ? m.aero_map : [n>m.n_struct ? n+dn : n for n in m.aero_map]
    updated=Model(Dict{String,Any}(p),m.wing,g,collect(eachindex(reg.keys)),reg.xyz,reg.keys,nstruct,
        m.groups,spiders,m.spc,m.aero_xyz,m.aero_quads,m.aero_nloop,mapping,m.aero_weights,
        Tuple{String,String}[],Tuple{String,String,Bool}[],m.le_rib_metadata,bays,m.movable_structure,engines,m.mesh_quality)
    register_panel_properties!(updated.params,g)
    register_shell_stringer_mass_geometry!(updated.params,m.groups,reg.xyz,g)
    append!(updated.info,model_info(updated,last(chord_stations(m.wing,p)),length(g.ribs)-1))
    if summaries
        get(p,"fuel.enabled",false)&&append!(updated.info,fuel_info(updated))
        append!(updated.info,weights_info(updated))
    end
    append!(updated.checks,mesh_checks(updated))
    updated
end

function engine_structure_payload(m)
    data=deepcopy(engine_structure_data(m));data["node_indices_zero_based"]=true
    if haskey(data,"first_eid")
        delete!(data,"first_eid");delete!(data,"prior_nodes");delete!(data,"after_removal")
        data["mount_ribs"]=engine_mount_catalog(m)
    end
    for r in get(data,"engines",Any[])
        r["cg_grid"]=m.node_ids[r["cg_node"]];r["cg_node"]-=1;r["beam_nodes"].-=1
        for mount in r["mounts"]
            mount["reference_grid"]=m.node_ids[mount["ref"]];mount["ref"]-=1
            mount["engine_grid"]=m.node_ids[mount["engine_node"]];mount["engine_node"]-=1
            for key in ("nodes","cap_nodes","inboard_cap_nodes","outboard_cap_nodes");mount[key].-=1;end
            haskey(mount,"rib_node")&&(mount["rib_node"]-=1)
            haskey(mount,"rib_nodes")&&(mount["rib_nodes"].-=1)
            for group in mount["weight_groups"];group["nodes"].-=1;end
        end
    end
    data
end
