# Reference CQUADR uses a separate membrane, bending and geometric
# operator. Only the nodal transformations and section data are shared
# with the other four-node shell implementation.
@inline function _uses_reference_cquadr(model)
    root = parentmodule(@__MODULE__)
    selected = get(model,"backend",nothing)
    selected === root.JFEM_BACKEND_DEFAULT && return true
    selected === root.JFEM_BACKEND_TACS && return false
    return root.backend_from_model(model) isa root.ReferenceParityBackend
end

function _cquadr_context(model,el,id_map,X,node_R)
    ids = [id_map[g] for g in el["NODES"]]
    length(ids) == 4 || throw(ArgumentError("CQUADR requires four corner nodes"))
    points = ntuple(i -> SVector{3,Float64}(X[ids[i],:]),4)
    lc,v1,v2,v3 = _shell_quad_local_geometry(points...)
    return (; node_indices=ids, local_coords=lc, v1, v2, v3,
        element_id=Int(get(el,"ID",0)), property=model["PSHELLs"][string(el["PID"])],
        transform=_shell_quad_transform(ids,v1,v2,v3,node_R), dofs=_shell_node_dofs(ids))
end

function _cquadr_section(model,el,ctx,X)
    angle = _shell_section_angle(model,el,ctx,X; edge_reference=true)
    return _shell_section_tensors(model,ctx.property,el; material_angle=angle)
end

# CQUADR carries independent drilling rotations. Each edge has a quadratic
# in-plane displacement normal to its chord (Allman interpolation), with
# midside amplitude (theta_i-theta_j) * (-dy,dx) / 8. Transfer its mean
# symmetric gradient to the bilinear field. This gives the edge work under
# constant traction and preserves the section's membrane/bending coupling.
function _cquadr_projection(lc)
    edge_u = zeros(4,4)
    edge_v = zeros(4,4)
    mean = zeros(3,4)
    area = 0.0
    for i in 1:4
        j = mod1(i+1,4)
        dx,dy = lc[j,1]-lc[i,1],lc[j,2]-lc[i,2]
        area += (lc[i,1]*lc[j,2] - lc[i,2]*lc[j,1])/2
        edge_u[i,i] = -dy/8
        edge_u[i,j] =  dy/8
        edge_v[i,i] =  dx/8
        edge_v[i,j] = -dx/8
        # The edge bubble 1-r^2 has mean 2/3 over its chord.
        for k in (i,j)
            mean[1,k] += dy*edge_u[i,k]
            mean[2,k] -= dx*edge_v[i,k]
            mean[3,k] += dy*edge_v[i,k] - dx*edge_u[i,k]
        end
    end
    area > 0 || throw(ArgumentError("CQUADR requires a positive projected area."))
    mean .*= (2/3)/area
    P = Matrix{Float64}(I,24,24)
    for i in 1:4, j in 1:4
        x,y = lc[i,1],lc[i,2]
        P[6i-5,6j] = x*mean[1,j] + y*mean[3,j]/2
        P[6i-4,6j] = y*mean[2,j] + x*mean[3,j]/2
    end

    # Integrate the relative spin theta - (v,x - u,y)/2 using the full
    # edge field. The symmetric correction in P adds no spin.
    spin = zeros(4,24)
    gp = 1/sqrt(3.0)
    for (q,(r,s)) in enumerate(((-gp,-gp),(gp,-gp),(gp,gp),(-gp,gp)))
        dr,ds = FEM.shape_derivs_quad(r,s)
        hr,hs = FEM.quad4_hierarchical_edge_shape_derivs(r,s)
        grad = [dr'; ds']
        J = grad*lc
        jac = det(J)
        jac > 0 || throw(ArgumentError("CQUADR has a folded or degenerate projection."))
        G = J \ grad
        H = J \ [hr'; hs']
        N = ((1-r)*(1-s), (1+r)*(1-s), (1+r)*(1+s), (1-r)*(1+s))
        for i in 1:4
            spin[q,6i-5] = G[2,i]/2
            spin[q,6i-4] = -G[1,i]/2
            spin[q,6i] = N[i]/4
            for j in 1:4
                spin[q,6i] += (H[2,j]*edge_u[j,i]-H[1,j]*edge_v[j,i])/2
            end
        end
        spin[q,:] .*= sqrt(jac)
    end
    # The odd Gauss-point pairs span the two linear relative-spin modes.
    # A common dimensionless stabilization weight weakly relaxes these
    # modes. Keep both constant spin and alternating spin fully integrated.
    linear_weight = 0.9
    odd = (spin[1:2,:]-spin[3:4,:])/sqrt(2.)
    # The alternating corner drill can cancel its own interpolated curl
    # at all four points on an affine cell. Control that one zero-energy
    # mode with a weak hourglass penalty scaled by area and shear rigidity.
    alternating = zeros(24)
    alternating[6:6:24] .= (.25,-.25,.25,-.25)
    return P, spin'*spin - (1-linear_weight)*(odd'*odd) +
              (1e-3*area)*(alternating*alternating')
end

# Five equilibrium membrane stresses: three constants plus two linear
# normal stresses, with shear chosen to make each divergence vanish.
# Use physical coordinates measured in the center Jacobian basis. This
# also gives linear, equilibrated fields when the element is tapered.
function _cquadr_membrane(lc, Cm)
    dr,ds = FEM.shape_derivs_quad(0.,0.)
    G0 = inv([dr';ds']*lc)
    flexibility = zeros(eltype(Cm),5,5)
    work = zeros(5,24)
    compliance = inv(Cm)
    gp = 1/sqrt(3.)
    for r in (-gp,gp), s in (-gp,gp)
        dr,ds = FEM.shape_derivs_quad(r,s)
        hr,hs = FEM.quad4_hierarchical_edge_shape_derivs(r,s)
        J = [dr';ds']*lc
        jac = det(J)
        G = J \ [dr';ds']
        H = J \ [hr';hs']
        x,y = lc'*FEM.shape_values_quad(r,s)
        a = G0[1,2]*x + G0[2,2]*y
        b = G0[1,1]*x + G0[2,1]*y
        S = [1. 0. 0. a 0.; 0. 1. 0. 0. b; 0. 0. 1. -G0[1,2]*y -G0[2,1]*x]
        B = zeros(3,24)
        for i in 1:4
            B[1,6i-5] = B[3,6i-4] = G[1,i]
            B[2,6i-4] = B[3,6i-5] = G[2,i]
            j = mod1(i+1,4)
            u,v = (lc[i,2]-lc[j,2])/8, (lc[j,1]-lc[i,1])/8
            edge = (u*H[1,i], v*H[2,i], u*H[2,i]+v*H[1,i])
            for k in 1:3
                B[k,6i] += edge[k]
                B[k,6j] -= edge[k]
            end
        end
        flexibility .+= jac .* (S'*compliance*S)
        work .+= jac .* (S'*B)
    end
    return work'*(flexibility \ work)
end

function _cquadr_work_map(ctx, X; full_edge=false)
    P, spin = _cquadr_projection(ctx.local_coords)
    # A rigid rotation of a warped panel entails in-plane displacement due
    # to each corner's height above the mean plane. Use the same warp
    # map for elastic work and recovery of the initial membrane forces.
    warp = FEM.quad4_finite_warp_displacement_map(ctx.local_coords, X[ctx.node_indices,:])
    T = warp === nothing ? ctx.transform : warp * ctx.transform
    return full_edge ? T : P*T, spin
end

function _cquadr_operator(model::Dict, el::AbstractDict, id_map, X, node_R)
    ctx = _cquadr_context(model,el,id_map,X,node_R)
    Cm, Cb, Cs, h, Eref, Bmb = _cquadr_section(model,el,ctx,X)
    # Retain the full section formulation for singular and coupled
    # material laws. The independent membrane law requires invertible A.
    default_kernel = !FEM.fem_env_has("JFEM_Q4_KERNEL")
    hybrid = default_kernel && Bmb === nothing && isposdef(Symmetric(Cm))
    transform, spin = _cquadr_work_map(ctx, X; full_edge=hybrid)
    Ke_local = FEM.stiffness_quad4_matrices(
        ctx.local_coords, hybrid ? zero(Cm) : Cm, Cb, Cs, h, Eref;
        Bmb=Bmb,
        kernel_mode=default_kernel ? :cquadr : nothing,
        k6rot=hybrid || iszero(Cm) ? 0.0 : 1.0,
        membrane_incomp=!hybrid && !iszero(Cm),
        bending_incomp=false,
        shear_center_only=false,
        selective_shear=false,
        macneal_rigid_shear=false,
    )
    if iszero(Cm)
        # With MID1 blank there is no membrane energy. Retain only the
        # numerical K6ROT restraint relative to the center rigid spin,
        # using the bending material to set its shear scale.
        dr,ds = FEM.shape_derivs_quad(0.,0.)
        J = [dr';ds']*ctx.local_coords
        G = J \ [dr';ds']
        D = zeros(4,24)
        for i in 1:4, j in 1:4
            D[i,6j-5] = G[2,j]/2
            D[i,6j-4] = -G[1,j]/2
            D[i,6j] = i == j
        end
        k6 = solver_k6rot(get(model,"PARAM_K6ROT",1.0),get(model,"SOL",101)==103)
        Ke_local .+= (1e-6*k6*(12Cb[3,3]/h^2)*4det(J)) .* (D'*D)
    else
        hybrid && (Ke_local .+= _cquadr_membrane(ctx.local_coords,Cm))
        Ke_local .+= Cm[3,3] .* spin
    end
    Ke = transpose(transform) * Ke_local * transform
    Ke .= 0.5 .* (Ke .+ transpose(Ke))
    return Ke, ctx.dofs
end

# Resolve the linear direct-stress modes of a CQUADR at the four points
# used for initial-stress work. The projected mean includes the drilling
# contribution and any extension/bending coupling. Each strip adds its own
# varying normal strain. The membrane shear is constant on the element.
function _cquadr_prestress(xy, u, mean, Cm)
    r = [-1.,1.,1.,-1.]
    s = [-1.,-1.,1.,1.]
    D = [r'; s'] / 4
    J = D * xy
    jac = det(J)
    jac > 0 || throw(ArgumentError("CQUADR requires a positive projected area."))
    # Remove the affine part first. This preserves a constant physical
    # strain on trapezoids where the geometry itself has a mixed term.
    H = (r .* s) / 4
    H -= D' * (J' \ (xy' * H))
    hu = dot(H,view(u,1:6:24))
    hv = dot(H,view(u,2:6:24))
    tr,ts = D * view(u,6:6:24)
    # Linear terms of the displacement gradient in the center basis.
    # The r and s derivatives of the edge bubbles contribute rotations
    # normal to the corresponding tangents. Apply the full section law
    # before retaining the s term of Nxx and the r term of Nyy. Skew
    # and anisotropy can couple all three strain components into each.
    G = inv(J)
    grad_r = G * [-J[1,2]*tr J[1,1]*tr; hu hv]
    grad_s = G * [hu hv; -J[2,2]*ts J[2,1]*ts]
    normal(i,g) = Cm[i,1]*g[1,1] + Cm[i,2]*g[2,2] + Cm[i,3]*(g[1,2]+g[2,1])
    nx = normal(1,grad_s)
    ny = normal(2,grad_r)
    # The Jacobian of a bilinear map is affine. Subtract the area-weighted
    # first moments so that the mean resultant remains unchanged.
    xrs,yrs = xy' * ((r .* s)/4)
    mr = (J[1,1]*yrs-J[1,2]*xrs)/(3jac)
    ms = (J[2,2]*xrs-J[2,1]*yrs)/(3jac)
    return hcat(mean[1] .+ nx .* (s./sqrt(3) .- ms),
                mean[2] .+ ny .* (r./sqrt(3) .- mr), fill(mean[3],4))
end

# Resolve the membrane resultant in the element's two natural tangents
# a,b. Polarization gives ab' + ba' = ((a+b)(a+b)' - (a-b)(a-b)')/2.
# Each of the four directions carries transverse work only. Using both
# diagonals makes this linear in the preload and independent of which
# corner starts the connectivity. Their lengths must enter before
# normalization, including on a skew panel.
function _cquadr_geometric_stiffness(xy, resultants)
    Kg = zeros(eltype(resultants),24,24)
    gp = inv(sqrt(3.0))
    for (q,(r,s)) in enumerate(((-gp,-gp),(gp,-gp),(gp,gp),(-gp,gp)))
        dr,ds = FEM.shape_derivs_quad(r,s)
        grad = [dr';ds']
        J = grad * xy
        jac = det(J)
        jac > 0 || throw(ArgumentError("CQUADR has a folded or degenerate projection."))
        Ji = inv(J)
        G = Ji * grad
        xx,yy,xy_force = resultants[q,1],resultants[q,2],resultants[q,3]
        S = Ji' * [xx xy_force; xy_force yy] * Ji
        ax,ay,bx,by = J[1,1],J[1,2],J[2,1],J[2,2]
        for (x,y,f) in ((ax,ay,S[1,1]),(bx,by,S[2,2]),
                        (ax+bx,ay+by,S[1,2]/2),(ax-bx,ay-by,-S[1,2]/2))
            length2 = x*x + y*y
            scale = inv(sqrt(length2))
            for j in 1:4, i in 1:4
                FEM.add_geometric_principal_transverse_pair_direction!(
                    Kg,6(i-1),6(j-1),G[1,i],G[2,i],G[1,j],G[2,j],
                    jac,f*length2,x*scale,y*scale,1.,1.,1.)
            end
        end
    end
    return Kg
end

function _cquadr_geometric_operator(
    model::Dict,
    el::AbstractDict,
    id_map,
    X,
    node_R,
    u_global::AbstractVector,
)
    ctx = _cquadr_context(model,el,id_map,X,node_R)
    Cm, _, _, _, _, Bmb = _cquadr_section(model,el,ctx,X)
    transform, _ = _cquadr_work_map(ctx, X)
    u_local = transform * Float64.(u_global[ctx.dofs])
    Bm, Bb = _shell_quad_B_center(ctx.local_coords)
    eps0 = Bm * u_local
    kappa = Bb * u_local
    membrane_resultant = Cm * eps0
    Bmb !== nothing && (membrane_resultant .+= Bmb * kappa)
    stresses = _cquadr_prestress(ctx.local_coords,u_local,membrane_resultant,Cm)
    Kg_local = _cquadr_geometric_stiffness(ctx.local_coords,stresses)
    Kg = ctx.transform' * Kg_local * ctx.transform
    Kg .= 0.5 .* (Kg .+ transpose(Kg))
    return Kg, ctx.dofs, membrane_resultant
end

function _assemble_cquadr!(I,J,V,model,el,id_map,X,node_R;
                           displacement=nothing,element_capture=nothing)
    if displacement === nothing
        K,dofs = _cquadr_operator(model,el,id_map,X,node_R)
        element_capture === nothing || element_capture(Int(el["ID"]),el["PID"],dofs,K)
    else
        K,dofs,_ = _cquadr_geometric_operator(model,el,id_map,X,node_R,displacement)
    end
    for j in eachindex(dofs), i in eachindex(dofs)
        v = K[i,j]
        iszero(v) && continue
        push!(I,dofs[i]); push!(J,dofs[j]); push!(V,v)
    end
    return nothing
end
