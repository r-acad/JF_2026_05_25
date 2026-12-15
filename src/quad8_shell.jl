# Eight-node shell (CQUAD8) stiffness on a bilinear midsurface.
#
# Integration on flat parallelograms uses the following local operators.
#
# * element axes: x bisects the two natural directions and is turned back by
#   45 degrees (the doubly bisected frame of CQUAD8);
# * membrane: every term at 2 x 2 Gauss points, plus one quarter of the extra
#   stiffness the direct strain along x gains with three Gauss points along
#   eta, and the direct strain along y with three points along xi;
# * bending: every term at 2 x 2, plus the extra stiffness of 2 x 3 and 3 x 2
#   points evaluated with the twisting term taken four times;
# * transverse shear: strains sampled at the 2 x 2 points; the flexibility of
#   the samples is 1/(G ts) per unit area plus a part inversely proportional
#   to the bending stiffness, diagonal in the patterns (constant, linear in
#   xi, linear in eta, bilinear) of each strain component;
# * no stiffness about the normal.
#
# Tapered and warped surfaces use the corresponding local tangent operators.

const _Q8S_G2 = ((-1/sqrt(3), 1/sqrt(3)), (1.0, 1.0))
const _Q8S_G3 = ((-sqrt(0.6), 0.0, sqrt(0.6)), (5/9, 8/9, 5/9))

"""
    quad8_shell_parallelogram(xyz; tolerance=1e-6) -> Bool

True when the eight nodes (8×3, CQUAD8 order) lie on a flat parallelogram with
each midside node at the middle of its side, within `tolerance` of the longest
side.
"""
function quad8_shell_parallelogram(xyz::AbstractMatrix; tolerance::Float64=1e-6)
    size(xyz) == (8, 3) || return false
    p(k) = SVector(xyz[k, 1], xyz[k, 2], xyz[k, 3])
    scale = max(norm(p(2) - p(1)), norm(p(4) - p(1)))
    scale > 0 || return false
    limit = tolerance*scale
    norm(p(1) + p(3) - p(2) - p(4)) <= limit || return false
    for (m, a, b) in ((5, 1, 2), (6, 2, 3), (7, 3, 4), (8, 4, 1))
        norm(p(m) - (p(a) + p(b))/2) <= limit || return false
    end
    normal = cross(p(2) - p(1), p(4) - p(1))
    return norm(normal) > 1e-12*scale^2
end

"""
    quad8_shell_axes(xyz) -> (R, centre)

Centre axes of a CQUAD8 as the columns of `R`: the bisector of the two
natural directions at the centre turned by -45 degrees gives x, the normal
at the centre gives z.
"""
function quad8_shell_axes(xyz::AbstractMatrix)
    p(k) = SVector(xyz[k, 1], xyz[k, 2], xyz[k, 3])
    gxi = (p(2) + p(3) - p(1) - p(4))/4
    geta = (p(3) + p(4) - p(1) - p(2))/4
    ez = normalize(cross(gxi, geta))
    a = normalize(normalize(gxi) + normalize(geta))
    b = cross(ez, a)
    ex = (a - b)/sqrt(2); ey = (a + b)/sqrt(2)
    centre = (p(1) + p(2) + p(3) + p(4))/4
    return hcat(ex, ey, ez), centre
end

"""
    quad8_shell_supported(xyz; tolerance=1e-6)

The native surface has straight edges and centred midsides. The projected
Jacobian of a bilinear surface is affine, so positivity at all four corners
rules out folds over the whole patch. Curved edges require another check.
"""
function quad8_shell_supported(xyz::AbstractMatrix; tolerance::Float64=1e-6)
    size(xyz) == (8, 3) && all(isfinite, xyz) || return false
    p(i) = SVector(xyz[i, 1], xyz[i, 2], xyz[i, 3])
    scale = maximum(norm(p(mod1(i+1, 4)) - p(i)) for i in 1:4)
    scale > 0 || return false
    n = cross(p(3)-p(1), p(4)-p(2))
    norm(n) > 1e-12*scale^2 || return false
    n = normalize(n)
    for i in 1:4
        a, b = p(i), p(mod1(i+1, 4))
        norm(p(i+4) - (a+b)/2) <= tolerance*scale || return false
        dot(n, cross(b-a, p(mod1(i-1, 4))-a)) > 1e-12*scale^2 || return false
    end
    return true
end

const _Q8S_NODES = ((-1.,-1.),(1.,-1.),(1.,1.),(-1.,1.),(0.,-1.),(1.,0.),(0.,1.),(-1.,0.))

# Bilinear surface derivatives in terms of edge vectors, avoiding absolute
# position in the interpolation of the normals.
function _q8s_surface(xyz)
    p(i) = SVector(xyz[i, 1], xyz[i, 2], xyz[i, 3])
    gr = ((p(2)-p(1)) + (p(3)-p(4)))/4
    gs = ((p(4)-p(1)) + (p(3)-p(2)))/4
    twist = ((p(3)-p(4)) - (p(2)-p(1)))/4
    directors = ntuple(8) do i
        r, s = _Q8S_NODES[i]
        normalize(cross(gr + s*twist, gs + r*twist))
    end
    angle = (atan(norm(cross(gr,gs)), dot(gr,gs)) - pi/2)/2
    return (;gr, gs, twist, directors, angle)
end

"""
    _q8s_kinematics(xyz, r, s)

Membrane, curvature and shear operators on the original 48 grid freedoms.
The local tangents are doubly bisected at the sample. The material axis
follows the first parametric tangent, so axis_delta is the additional
rotation from the centre section into this sample's axes, in radians.
"""
function _q8s_kinematics(xyz, r, s, surf=_q8s_surface(xyz))
    N, dr, ds = shape_quad8(Float64(r), Float64(s))
    gr = surf.gr + s*surf.twist
    gs = surf.gs + r*surf.twist
    normal = cross(gr, gs)
    detJ = norm(normal)
    detJ > 0 || throw(ArgumentError("singular CQUAD8 surface"))
    ez = normal / detJ
    a = normalize(normalize(gr) + normalize(gs))
    b = cross(ez, a)
    ex = (a-b)/sqrt(2)
    ey = (a+b)/sqrt(2)
    jac = (dot(gr, ex), dot(gr, ey), dot(gs, ex), dot(gs, ey))
    dx = (jac[4]*dr - jac[2]*ds)/detJ
    dy = (jac[1]*ds - jac[3]*dr)/detJ
    axis_delta = surf.angle - (atan(detJ, dot(gr,gs)) - pi/2)/2

    # Linearise x(r,s,z) = sum_i N_i (x_i + z*n_i). A director changes
    # by theta_i cross n_i. Use the same interpolated field d in shear and
    # its gradients in bending so that rigid rotations cancel identically.
    d = zero(ex); nx = zero(ex); ny = zero(ex)
    for i in 1:8
        ni = surf.directors[i]
        d += N[i]*ni
        nx += dx[i]*ni
        ny += dy[i]*ni
    end
    Bm, Bb, Bs = zeros(3,48), zeros(3,48), zeros(2,48)
    @inbounds for i in 1:8
        ax = cross(surf.directors[i], ex)
        ay = cross(surf.directors[i], ey)
        for k in 1:3
            j = 6(i-1)+k
            Bm[1,j] = dx[i]*ex[k]
            Bm[2,j] = dy[i]*ey[k]
            Bm[3,j] = dx[i]*ey[k] + dy[i]*ex[k]
            Bb[1,j] = dx[i]*nx[k]
            Bb[2,j] = dy[i]*ny[k]
            Bb[3,j] = dx[i]*ny[k] + dy[i]*nx[k]
            Bb[1,j+3] = dx[i]*ax[k]
            Bb[2,j+3] = dy[i]*ay[k]
            Bb[3,j+3] = dx[i]*ay[k] + dy[i]*ax[k]
            Bs[1,j] = dx[i]*d[k]
            Bs[2,j] = dy[i]*d[k]
            Bs[1,j+3] = N[i]*ax[k]
            Bs[2,j+3] = N[i]*ay[k]
        end
    end
    return (;N, dx, dy, detJ, jac, Bm, Bb, Bs, axes=hcat(ex,ey,ez), axis_delta)
end

# Rotate the sample strains into the centre section's material convention.
function _q8s_transform(angle)
    c, s = cos(angle), sin(angle)
    T = @SMatrix [c*c s*s c*s; s*s c*c -c*s; -2c*s 2c*s c*c-s*s]
    R = @SMatrix [c s; -s c]
    return T,R
end

function _q8s_strains(pt, angle=pt.axis_delta)
    T,R = _q8s_transform(angle)
    return T*pt.Bm, T*pt.Bb, R
end


# Orthogonal strips maximizing the sum of the squared projections of g_r
# on x and g_s on y. Their x axis is the principal direction of
# g_r*g_r' - g_s*g_s'. Widths are half spans in the parent coordinates.
function _q8s_strips(pt)
    a,b,c,d = pt.jac
    phi = atan(2*(a*b - c*d), a*a - b*b - c*c + d*d)/2
    sn,cs = sincos(phi)
    return a*cs + b*sn, d*cs - c*sn
end

function _q8s_quadratic_modes(visit, xyz, surf)
    g2,g3 = _Q8S_G2,_Q8S_G3
    # Integrate the unresolved quadratic strain, not the difference of two
    # large element energies. For a line strain f at -sqrt(3/5), 0, sqrt(3/5)
    # the coefficient of P2 is 5/9 times its second difference. Since
    # integral(P2^2) = 2/5 this contributes 10/81 times the squared
    # difference. The affine case is the exact mixed-rule excess. This
    # projection also stays nonnegative when the surface metric varies.
    # Take second differences in a common in-plane frame. Following the
    # local fibre rotation here would penalize a constant physical strain
    # on a tapered plate. Project the centre x axis onto each tangent plane.
    frame, _ = quad8_shell_axes(xyz)
    ex0 = frame[:,1]
    dm = zeros(48)
    db = zeros(3,48)
    for row in 1:2, (sample,t) in enumerate(g2[1])
        fill!(dm, 0.0)
        fill!(db, 0.0)
        measure = 0.0
        for (i,u) in enumerate(g3[1])
            r, s = row == 1 ? (t,u) : (u,t)
            pt = _q8s_kinematics(xyz,r,s,surf)
            angle = atan(dot(ex0,pt.axes[:,2]), dot(ex0,pt.axes[:,1]))
            m,b,_ = _q8s_strains(pt,angle)
            factor = i == 2 ? -2.0 : 1.0
            @views dm .+= factor .* m[row,:]
            db .+= factor .* b
            measure += g3[2][i] * ((3u^2-1)/2)^2 * pt.detJ
        end
        # The direct membrane mode has half amplitude, the twist has
        # double amplitude. Use the same fields for energy and prestress.
        dm .*= 5/18
        db .*= 5/9
        @views db[3,:] .*= 2
        visit(row,sample,dm,db,measure)
    end
    return nothing
end

"""
    stiffness_quad8_shell(xyz; membrane, bending, shear, bending_reference, coupling)

CQUAD8 stiffness in the frame of the grid coordinates, with three translations
and three rotations per grid. The 3×3 section matrices A, D and B refer to the
centre element axes. Supply the transverse shear stiffness as a scalar or
a symmetric 2×2 matrix. Inf omits the physical shear flexibility.
"""
function stiffness_quad8_shell(xyz::AbstractMatrix; membrane=nothing, bending=nothing,
                               shear=Inf, bending_reference::Real=0.0, coupling=nothing)
    quad8_shell_supported(xyz) || throw(ArgumentError("CQUAD8 requires a nonfolded bilinear surface with centred midside nodes"))
    surf = _q8s_surface(xyz)
    A, B, D = membrane, coupling, bending
    B !== nothing && (A === nothing || D === nothing) &&
        throw(ArgumentError("CQUAD8 coupling requires membrane and bending laws"))
    K = zeros(48,48)
    g2 = _Q8S_G2
    F = zeros(8,8)
    S = zeros(8,48)
    Cs_inv = if D === nothing
        nothing
    elseif shear isa Real
        shear > 0 || throw(ArgumentError("nonpositive CQUAD8 shear stiffness"))
        inv(Float64(shear))*Matrix{Float64}(I,2,2)
    else
        size(shear) == (2,2) || throw(ArgumentError("expected 2×2 CQUAD8 shear stiffness"))
        inv(cholesky(Symmetric(Matrix{Float64}(shear))))
    end
    for (i,r) in enumerate(g2[1]), (j,s) in enumerate(g2[1])
        pt = _q8s_kinematics(xyz,r,s,surf)
        m, b, R = _q8s_strains(pt)
        A === nothing || (K .+= pt.detJ .* (m'*A*m))
        if B !== nothing
            cross_energy = m'*B*b
            K .+= pt.detJ .* (cross_energy + cross_energy')
        end
        if D !== nothing
            K .+= pt.detJ .* (b'*D*b)
            rows = (4(i-1)+2j-1):(4(i-1)+2j)
            S[rows,:] .= pt.Bs
            F[rows,rows] .= (R'*Cs_inv*R) ./ pt.detJ
        end
    end

    _q8s_quadratic_modes(xyz,surf) do row,_,dm,db,w
        A === nothing || (K .+= (w*A[row,row]) .* (dm*dm'))
        if D !== nothing
            K .+= w .* (db'*D*db)
            if B !== nothing
                cross_energy = dm * (B[row:row,:] * db)
                K .+= w .* (cross_energy + cross_energy')
            end
        end
    end
    if D !== nothing
        # The element-scale residual flexibility uses the centre metric.
        # The physical shear term above uses each sample's own measure.
        pt = _q8s_kinematics(xyz,0.,0.,surf)
        hx,hy = _q8s_strips(pt)
        rx = pt.detJ / hx^2
        ry = pt.detJ / hy^2
        sx = (12rx+1200ry, 9.6rx, 12rx+400ry, 12rx+120ry)
        sy = (12ry+1200rx, 12ry+400rx, 9.6ry, 12ry+120rx)
        patterns = ((1.,1.,1.,1.), (-1.,-1.,1.,1.), (-1.,1.,-1.,1.), (1.,-1.,-1.,1.))
        for (component,stiff) in ((1,sx),(2,sy))
            ref = component == 1 && bending_reference > 0 ? bending_reference : D[component,component]
            ref > 0 || throw(ArgumentError("nonpositive CQUAD8 directional bending rigidity"))
            for k in 1:4, a in 1:4, c in 1:4
                F[2(a-1)+component,2(c-1)+component] += patterns[k][a]*patterns[k][c]/(4stiff[k]*ref)
            end
        end
        K .+= S' * (cholesky(Symmetric(F)) \ S)
    end
    return (K+K')/2
end
