# Hardware properties are fixed for a wing catalogue search. Their demands
# still depend on every wing variable through the equilibrium displacement.
attachment_modes(a)=a["kind"]=="tube" ? ("stay_strength","stay_buckling") : ("mount_force","mount_moment")

function rf_attachment_response(input,item,a,mode;derivatives=true)
    eid=a["eid"];scope="$mode:$eid";id="$scope:$(item["case_key"])"
    policy=rf_policy(input)
    factor=mode=="stay_buckling" ? policy.buckling : policy.strength
    meta=Dict{String,Any}("membership_pids"=>[a["pid"]],"membership_eids"=>[eid],
        "assessment_factor"=>factor,"label"=>a["label"])
    try
        result=item["result"]
        b=RFNativeInputs(item["case_id"],rf_get(result,"elementResults",rf_get(result,"element_results",Dict())))
        for j in (mode=="mount_moment" ? (4:6) : (1:3))
            rf_feature!(b,eid,"attachment",[j])
        end
        if a["kind"]=="tube"
            k=a["E"]*a["area_m2"]/a["length_m"]
            axial=x->k*sum(a["axis"][i]*x[i] for i in 1:3)
            buckling=mode=="stay_buckling"
            limit=buckling ? pi^2*a["E"]*a["I_m4"]/a["length_m"]^2 : a["allowable_Pa"]*a["area_m2"]
            demand=axial(b.feature_values)
            kernel=x->factor*(buckling ? max(-axial(x),zero(eltype(x))) : abs(axial(x)))/limit
        else
            rotation=mode=="mount_moment"
            k=a[rotation ? "mount_k_rotation" : "mount_k_translation"]
            limit=a[rotation ? "mount_moment_allowable_Nm" : "mount_force_allowable_N"]
            demand=k*sqrt(sum(abs2,b.feature_values))
            kernel=x->factor*k*sqrt(sum(abs2,x))/limit
        end
        rf_positive(limit)||throw(ArgumentError("Invalid attachment capacity"))
        meta["details"]=Dict("limit"=>limit,"demand"=>demand,"units"=>mode=="mount_moment" ? "N m" : "N")
        # At zero the exact one-sided derivative of these positively homogeneous
        # criteria is the criterion applied to the increment.
        row=rf_response(b,id,mode,scope,kernel;derivatives,metadata=meta,
            gradient=iszero(demand) ? zeros(3) : nothing)
        if iszero(demand)
            derivatives&&(row["derivative_status"]="piecewise_smooth")
            row["gradient_class"]="zero_demand_selected_clarke"
            row["directional_status"]="exact_one_sided"
            row["_directional"]=kernel
        end
        row
    catch err
        err isa InterruptException && rethrow()
        rf_unavailable(id,mode,scope,item["case_id"],sprint(showerror,err);metadata=meta)
    end
end

# Use original double-precision BASIC components, never Float32 display buffers.
function attachment_results!(records,summary,m,d)
    checks=attachment_checks(m)
    isempty(checks)&&return
    disps=Dict(r["grid_id"]=>r for r in get(d,"displacements",()) if haskey(r,"grid_id"))
    input=m.params
    item=Dict("case_id"=>1,"case_key"=>"1","result"=>Dict("elementResults"=>records))
    for a in checks
        i,j=a["grids"]
        keys=a["kind"]=="tube" ? ("t1","t2","t3") : ("t1","t2","t3","r1","r2","r3")
        if !all(n->haskey(disps,n)&&all(k->rf_number(get(disps[n],k,nothing)),keys),(i,j))
            push!(summary,Any[a["label"],"RF unavailable. Missing endpoint displacements."])
            continue
        end
        record=get!(records,string(a["eid"]),Dict{String,Any}())
        record["attachment"]=[disps[j][k]-disps[i][k] for k in keys]
        stats=String[]
        for mode in attachment_modes(a)
            row=rf_attachment_response(input,item,a,mode;derivatives=false)
            label=replace(mode,"_"=>" ")
            if row["status"]=="ok"
                details=row["details"]
                rf=iszero(row["utilization"]) ? "no demand" : eng(row["raw_RF"])
                push!(stats,"$label $(eng(details["demand"])) $(details["units"]), RF $rf")
            else
                push!(stats,"$label RF unavailable")
            end
        end
        push!(summary,Any[a["label"],join(stats," | ")])
    end
end

function rf_attachment_influence(context,d)
    a=only(filter(x->x["eid"]==d.eid,attachment_checks(context.wing)))
    j=only(d.path)
    j isa Integer&&1<=j<=(a["kind"]=="tube" ? 3 : 6)||throw(ArgumentError("Invalid attachment DOF"))
    op=context.op
    i1,i2=(op.id_map[n] for n in a["grids"])
    block=(j<=3 ? 0 : 3).+(1:3)
    dofs=vcat(6(i1-1).+block,6(i2-1).+block)
    component=mod1(j,3)
    influence=vcat(-op.node_R[i1][component,:],op.node_R[i2][component,:])
    state=context.expanded[dofs]
    value=sum(influence.*state)
    target=(kind=:attachment,el=Dict("PID"=>a["pid"]),eid=d.eid,dofs=dofs)
    (;value,offset=0.,influence,dofs,target,descriptor=d,
        roundoff_bound=rf_affine_roundoff_bound(0.,influence,state),replay_absolute_error=0.,
        replay_tolerance=rf_affine_replay_tolerance(value,value,0.,influence,state),replay_error=0.)
end
