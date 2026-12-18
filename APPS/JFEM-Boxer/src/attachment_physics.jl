# Attachment hardware is outside the shell and beam property groups. Its mass
# stays on CROD and CONM2 even when the wing groups use bay-lumped inertia.
function attachment_checks(m)
    checks=Dict{String,Any}[]
    for s in movable_tube_stays(m)
        push!(checks,merge(Dict{String,Any}(s),Dict("kind"=>"tube",
            "grids"=>m.node_ids[Int.(s["nodes"])],"label"=>"$(s["side"]) lateral stay $(s["eid"])")))
    end
    for engine in engine_records(m), link in get(engine,"mounts",())
        eid=get(link,"bush_eid",nothing)
        isnothing(eid) && continue
        record=Dict{String,Any}("kind"=>"mount","eid"=>eid,"pid"=>engine["bush_pid"],
            "label"=>"$(engine["name"]) $(link["kind"]) mount",
            "grids"=>m.node_ids[[link["ref"],link["engine_node"]]])
        for key in ("mount_k_translation","mount_k_rotation","mount_force_allowable_N","mount_moment_allowable_Nm")
            record[key]=engine[key]
        end
        push!(checks,record)
    end
    checks
end

function attachment_mass_rows!(rows,m)
    tubes=movable_tube_stays(m)
    links=[a for e in engine_records(m) for a in get(e,"mounts",()) if a["mass_kg"]>0]
    for (id,label,parts,kind,note) in (
            ("lateral_stays","Lateral tube stays",tubes,"bar","Pin-ended tubes with material mass on CROD elements."),
            ("engine_mounts","Engine mounting hardware",links,"point_mass","Lumped at the wing-side points of the elastic mounts."))
        isempty(parts)&&continue
        mass=sum(a["mass_kg"] for a in parts)
        push!(rows,Dict{String,Any}("id"=>id,"label"=>label,"groups"=>String[],
            "count"=>length(parts),"kind"=>kind,"area_m2"=>0.,
            "length_m"=>sum(get(a,"length_m",0.) for a in parts),
            "volume_m3"=>sum(get(a,"area_m2",0.)*get(a,"length_m",0.) for a in parts),
            "mass_kg"=>mass,"weight_N"=>WEIGHT_GRAVITY*mass,"nonstructural_mass_kg"=>0.,
            "material_mass_kg"=>mass,"in_structure"=>true,"in_deck"=>true,"note"=>note))
    end
end

function attachment_mass_properties!(acc,m,origin)
    function add(id,mass,center,covariance)
        moments=(mass=mass,first=mass*center,second=mass*(center*center'+covariance))
        weight_add_moments!(acc[id],moments)
        weight_add_moments!(acc["structure"],moments)
    end
    position(n)=m.xyz[3n-2:3n].-origin
    for s in movable_tube_stays(m)
        i,j=s["nodes"]
        u=s["axis"]
        axial=u*u'
        transverse=[1. 0. 0.;0. 1. 0.;0. 0. 1.]-axial
        covariance=(s["length_m"]^2/12)*axial+(s["I_m4"]/s["area_m2"])*transverse
        add("lateral_stays",s["mass_kg"],(position(i)+position(j))/2,covariance)
    end
    for engine in engine_records(m), link in get(engine,"mounts",())
        link["mass_kg"]>0||continue
        add("engine_mounts",link["mass_kg"],position(link["ref"]),zeros(3,3))
    end
end
