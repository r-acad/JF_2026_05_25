# Shared section, nodal transforms and prestress for quadratic shells.
# A section is expressed in the element's central orthonormal basis. Angles
# for a quadrilateral follow its first parametric direction.
function _quadratic_material_angle(el, xyz, R, cords)
    ex, ey, ez = ntuple(i -> SVector{3,Float64}(R[:,i]), 3)
    mcid = shell_material_coordinate_id(el)
    theta = deg2rad(Float64(get(el,"THETA",0.0)))
    if mcid >= 0
        edge = SVector{3,Float64}(xyz[2,:] - xyz[1,:])
        u = normalize(edge - dot(edge,ez)*ez)
        v = cross(ez,u)
        if mcid == 0
            theta = shell_material_basic_rotation(u,v,ez)
        else
            haskey(cords,string(mcid)) || throw(ArgumentError("Missing shell material coordinate system $mcid"))
            theta = shell_material_rotation_from_coord(u,v,ez,cords[string(mcid)])
        end
    end
    if size(xyz,1) == 8
        xi = (xyz[2,:]-xyz[1,:]) + (xyz[3,:]-xyz[4,:])
        theta += atan(dot(xi,ey),dot(xi,ex))
    end
    return theta
end

function _quadratic_rotate(C, theta)
    (C === nothing || iszero(theta)) && return C
    s,c = sincos(theta)
    T = [c*c s*s c*s; s*s c*c -c*s; -2c*s 2c*s c*c-s*s]
    return T' * C * T
end

function _quadratic_shell_section(el, model, id_vec, node_coords)
    nids = el["NODES"]
    n = length(nids)
    n in (6,8) || return nothing
    get(el,"TYPE","") == (n == 8 ? "CQUAD8" : "CTRIA6") || return nothing
    prop = get(model["PSHELLs"],string(el["PID"]),nothing)
    prop === nothing && return nothing
    t = Float64(get(prop,"T",0.0))
    t > 0 || return nothing
    idx = [get(id_vec,id,0) for id in nids]
    any(iszero,idx) && return nothing
    xyz = Float64[node_coords[i,j] for i in idx, j in 1:3]
    if n == 8
        FEM.quad8_shell_supported(xyz) || return nothing
        R,_ = FEM.quad8_shell_axes(xyz)
    else
        FEM.tria6_shell_straight(xyz) || return nothing
        R,_ = FEM.tria6_shell_axes(xyz)
    end
    theta = _quadratic_material_angle(el, xyz, R, model["CORDs"])
    if get(prop,"TYPE","") == "PCOMP_CLT" && haskey(prop,"Cm")
        A = _quadratic_rotate(prop["Cm"],theta)
        B = _quadratic_rotate(get(prop,"Bmb",nothing),theta)
        D = _quadratic_rotate(prop["Cb"],theta)
        s,c = sincos(theta)
        Q = [c -s; s c]
        shear = Q * prop["Cs"] * Q'
    else
        haskey(prop,"BEND_RATIO") || return nothing
        function material(key)
            mid = Int(get(prop,key,0))
            mid == 0 && return nothing
            haskey(model["MATs"],string(mid)) || return missing
            return _effective_mat1_for_nodes(model,string(mid),nids)
        end
        m1,m2,m3,m4 = material("MID"),material("MID2"),material("MID3"),material("MID4")
        any(ismissing,(m1,m2,m3,m4)) && return nothing
        m1 === nothing && m2 === nothing && return nothing
        A = m1 === nothing ? nothing : t .* pshell_plane_stress_matrix(m1,theta)
        B = m4 === nothing ? nothing : pshell_mid4_bmb_matrix(m4,t,theta)
        D = m2 === nothing ? nothing : pshell_bending_constitutive_matrix(m2,t,prop["BEND_RATIO"],theta)
        shear = Inf
        if D !== nothing && m3 !== nothing
            Cs,_ = shell_transverse_shear_matrix(m3,t,get(prop,"TS_T",5/6),theta)
            shear = Cs[1,1] == Cs[2,2] && iszero(Cs[1,2]) ? Cs[1,1] : Cs
        end
    end
    return (; xyz, membrane=A, bending=D, coupling=B, shear)
end

function _quadratic_shell_stiffness(section)
    (; xyz,membrane,bending,coupling,shear) = section
    if size(xyz,1) == 8
        return FEM.stiffness_quad8_shell(xyz; membrane,bending,coupling,shear,
            bending_reference=bending === nothing ? 0.0 : bending[1,1])
    end
    return FEM.stiffness_tria6_shell(xyz; membrane,bending,coupling,shear)
end

# Recover the assumed strains used by the quadratic quadrilateral. Bilinear
# interpolation of the 2x2 samples misses P2 because both points are its
# roots. Restore the mixed-rule components before forming the resultants.
function _quad8_prestress_field(section,u)
    xyz = section.xyz
    surf = FEM._q8s_surface(xyz)
    g = FEM._Q8S_G2[1]
    forces = zeros(3,2,2)
    extra = zeros(6,2,2)
    function resultant(p,em,eb)
        N = zeros(3)
        section.membrane === nothing || (N .+= section.membrane * em)
        section.coupling === nothing || (N .+= section.coupling * eb)
        T,_ = FEM._q8s_transform(p.axis_delta)
        return T' * N
    end
    # Interpolate force resultants in the local bisected surface axes.
    for (i,r) in enumerate(g), (j,s) in enumerate(g)
        p = FEM._q8s_kinematics(xyz,r,s,surf)
        m,b,_ = FEM._q8s_strains(p)
        forces[:,i,j] .= resultant(p,m*u,b*u)
    end
    FEM._q8s_quadratic_modes(xyz,surf) do row,i,dm,db,_
        extra[row,row,i] = dot(dm,u)
        extra[4:6,row,i] .= db*u
    end
    function sample(r,s)
        p = FEM._q8s_kinematics(xyz,r,s,surf)
        L(t) = ((1-sqrt(3)*t)/2,(1+sqrt(3)*t)/2)
        P2(t) = (3t^2-1)/2
        lr,ls = L(r),L(s)
        strain,N = zeros(6),zeros(3)
        for i in 1:2
            for j in 1:2
                @views N .+= (lr[i]*ls[j]) .* forces[:,i,j]
            end
            @views strain .+= (lr[i]*P2(s)) .* extra[:,1,i] .+ (ls[i]*P2(r)) .* extra[:,2,i]
        end
        # Express the two direct quadratic strains in the sample axes,
        # then rotate into the section axes for the constitutive law.
        T,_ = FEM._q8s_transform(p.axis_delta)
        N .+= resultant(p,T*strain[1:3],T*strain[4:6])
        # Normalize strip work by the area projected onto the bisectors.
        # The measures coincide for orthogonal and equal-length tangents.
        hx,hy = FEM._q8s_strips(p)
        return p, (hx*hy/(p.jac[1]*p.jac[4])) .* N
    end
    return sample
end

# Initial-stress work integrates all three translational displacement
# gradients. Positive membrane tension stiffens the element. In particular,
# bending-extension coupling participates in the membrane resultant.
function _quadratic_shell_geometric(section,u)
    (; xyz,membrane,coupling) = section
    n = size(xyz,1)
    K = zeros(6n,6n)
    membrane === nothing && coupling === nothing && return K
    quad = n == 8 ? _quad8_prestress_field(section,u) : nothing
    tri = n == 6 ? FEM._t6s_geometry(xyz) : nothing
    for (r,s,w) in FEM._higher_order_shell_rule(n; reduced_triangle=true)
        if n == 8
            p,N = quad(r,s)
        else
            p = FEM._t6s_kinematics(tri,r,s)
            N = zeros(3)
            membrane === nothing || (N .+= membrane * (p.Bm*u))
            coupling === nothing || (N .+= coupling * (p.Bb*u))
        end
        for j in 1:n
            fx = N[1]*p.dx[j] + N[3]*p.dy[j]
            fy = N[3]*p.dx[j] + N[2]*p.dy[j]
            for i in 1:n
                v = w*p.detJ*(p.dx[i]*fx + p.dy[i]*fy)
                for d in 1:3
                    K[6(i-1)+d,6(j-1)+d] += v
                end
            end
        end
    end
    return Symmetric(K)
end

# Use identical GRID transforms and connectivity in the elastic and initial
# stress matrices. Node rotations map analysis components into BASIC.
function _assemble_quadratic_shell!(I,J,V,el,section,id_map,node_R;
                                    displacement=nothing,element_capture=nothing)
    ids = [id_map[g] for g in el["NODES"]]
    nd = 6length(ids)
    T = zeros(nd,nd)
    dofs = [6(i-1)+d for i in ids for d in 1:6]
    for (k,i) in enumerate(ids), block in (0,3)
        j = 6(k-1)+block
        T[j+1:j+3,j+1:j+3] .= node_R[i]
    end
    K = displacement === nothing ? _quadratic_shell_stiffness(section) :
        _quadratic_shell_geometric(section,T*displacement[dofs])
    Ke = T' * K * T
    for c in 1:nd, r in 1:nd
        v = Ke[r,c]
        iszero(v) && continue
        push!(I,dofs[r]); push!(J,dofs[c]); push!(V,v)
    end
    element_capture === nothing || element_capture(Int(el["ID"]),el["PID"],dofs,Ke)
    return nothing
end

# Partition once per assembly. If the element cannot use a native section
# (e.g. off-centre midsides), both matrices use the same subtriangles.
function _partition_shells(cshells, model, id_vec, node_coords)
    regular = collect(values(cshells))
    quadratic = Any[]
    cquadr = similar(regular,0)
    any(el -> length(el["NODES"]) in (6,8) || get(el,"TYPE","") == "CQUADR", regular) ||
        return regular,quadratic,cquadr
    use_q8 = solver_env_bool("JFEM_CQUAD8_NATIVE",true)
    ids8 = ((1,5,8),(5,2,6),(6,3,7),(7,4,8),(5,6,8),(6,7,8))
    ids6 = ((1,4,6),(4,2,5),(6,5,3),(4,5,6))
    pieces = Any[]
    for el in regular
        nodes = el["NODES"]
        n = length(nodes)
        if get(el,"TYPE","") == "CQUADR"
            push!(cquadr,el)
            continue
        end
        if !(n in (6,8))
            push!(pieces,el)
            continue
        end
        section = n == 8 && !use_q8 ? nothing : _quadratic_shell_section(el,model,id_vec,node_coords)
        if section !== nothing
            push!(quadratic,(el,section))
            continue
        end
        for ids in (n == 8 ? ids8 : ids6)
            push!(pieces, Dict{String,Any}(
                "ID"=>el["ID"], "PID"=>el["PID"], "TYPE"=>"CTRIA3",
                "NODES"=>[nodes[i] for i in ids], "THETA"=>get(el,"THETA",0.0),
                "MCID"=>get(el,"MCID",0), "MCID_SPECIFIED"=>get(el,"MCID_SPECIFIED",false)))
        end
    end
    return pieces,quadratic,cquadr
end
