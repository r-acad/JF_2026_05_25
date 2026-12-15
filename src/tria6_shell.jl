# Straight six-node triangle. All strains are in the tangent frame, with x
# along G1-G2. The transverse shear approximation is linear over the triangle.

"""Check for a nondegenerate triangle with nodes 4, 5, 6 centred on sides 12, 23, 31."""
function tria6_shell_straight(xyz::AbstractMatrix; tolerance::Real=1e-6)
    size(xyz) == (6, 3) && all(isfinite, xyz) || return false
    p(i) = SVector(xyz[i, 1], xyz[i, 2], xyz[i, 3])
    a = p(2) - p(1)
    b = p(3) - p(1)
    scale = max(norm(a), norm(b), norm(b - a))
    norm(cross(a, b)) > 1e-12 * scale^2 || return false
    for (i, j, m) in ((1, 2, 4), (2, 3, 5), (3, 1, 6))
        norm((p(m) - p(i)) - (p(j) - p(i)) / 2) <= tolerance * scale || return false
    end
    true
end

"""Return axes as columns and the centroid of the three corner nodes."""
function tria6_shell_axes(xyz::AbstractMatrix)
    p(i) = SVector(xyz[i, 1], xyz[i, 2], xyz[i, 3])
    a = p(2) - p(1)
    b = p(3) - p(1)
    ex = normalize(a)
    ez = normalize(cross(a, b))
    hcat(ex, cross(ez, ex), ez), p(1) + (a + b) / 3
end

function _t6s_geometry(xyz)
    tria6_shell_straight(xyz) ||
        throw(ArgumentError("CTRIA6 requires noncollinear corners and centred midside nodes"))
    R, _ = tria6_shell_axes(xyz)
    a = SVector{3}(xyz[2, :]) - SVector{3}(xyz[1, :])
    b = SVector{3}(xyz[3, :]) - SVector{3}(xyz[1, :])
    x2, x3, y3 = norm(a), dot(b, R[:, 1]), dot(b, R[:, 2])
    detJ = x2 * y3
    x = (SVector(0.0, 0.0), SVector(x2, 0.0), SVector(x3, y3))
    # Local gradients of the three area coordinates.
    g = (SVector(-y3, x3 - x2) / detJ, SVector(y3, -x3) / detJ, SVector(0.0, x2) / detJ)
    # The symmedian point has weights proportional to squared opposite
    # edge lengths. Each P maps into the line from this point to vertex i.
    w = ntuple(i -> dot(g[i], g[i]), 3)
    centre = (w[1]*x[1] + w[2]*x[2] + w[3]*x[3]) / sum(w)
    P = ntuple(i -> (x[i] - centre) * g[i]', 3)
    (; R, detJ, g, P)
end

"""
    _t6s_kinematics(xyz, r, s)

Evaluate the quadratic interpolation and tangent-frame strains at area
coordinates (r, s, 1-r-s). Bm and Bb act on the 36 global element DOFs.
Engineering curvature components are ry,x, -rx,y and ry,y - rx,x.
"""
_t6s_kinematics(xyz::AbstractMatrix, r, s) = _t6s_kinematics(_t6s_geometry(xyz), r, s)
function _t6s_kinematics(geom::NamedTuple, r, s)
    N, dr, ds = shape_tria6(Float64(r), Float64(s))
    g1, g2 = geom.g
    dx = g1[1] .* dr .+ g2[1] .* ds
    dy = g1[2] .* dr .+ g2[2] .* ds
    Bm = zeros(3, 36)
    Bb = zeros(3, 36)
    R = geom.R
    @inbounds for k in 1:6, i in 1:3
        c = 6(k - 1) + i
        Bm[1, c] = dx[k] * R[i, 1]
        Bm[2, c] = dy[k] * R[i, 2]
        Bm[3, c] = dy[k] * R[i, 1] + dx[k] * R[i, 2]
        Bb[1, c+3] = dx[k] * R[i, 2]
        Bb[2, c+3] = -dy[k] * R[i, 1]
        Bb[3, c+3] = dy[k] * R[i, 2] - dx[k] * R[i, 1]
    end
    (; N, dx, dy, detJ=geom.detJ, Bm, Bb, axes=R)
end

# The compatible slope of quadratic w is linear. Reduce beta = (ry, -rx)
# to the same order, retaining every linear beta exactly. For each vertex,
# split the quadratic correction along the symmedian and the opposite edge.
# The symmedian coefficient vanishes at L_i = 1/3 and the tangential
# coefficient at L_i = 1/4. The resulting field has six independent modes.
function _t6s_shear(geom, kin, r, s)
    L = (r, s, 1 - r - s)
    eye = @SMatrix [1.0 0.0; 0.0 1.0]
    corner = ntuple(3) do i
        P = geom.P[i]
        (L[i] - 1/3) * P + ((L[i] - 1/4) / sqrt(3.0)) * (eye - P)
    end
    # A linear field at node ij is the mean of the values at i and j.
    # Thus corner[i] + (mid[ij] + mid[ki])/2 must equal L[i] I.
    a, b, c = ntuple(i -> L[i] * eye - corner[i], 3)
    H = (corner..., a + b - c, b + c - a, c + a - b)
    Bs = zeros(2, 36)
    R = geom.R
    @inbounds for k in 1:6, i in 1:3
        j = 6(k - 1) + i
        Bs[1, j] = kin.dx[k] * R[i, 3]
        Bs[2, j] = kin.dy[k] * R[i, 3]
        Bs[1, j+3] = H[k][1, 1]*R[i, 2] - H[k][1, 2]*R[i, 1]
        Bs[2, j+3] = H[k][2, 1]*R[i, 2] - H[k][2, 2]*R[i, 1]
    end
    Bs
end

# Add the bending compliance of the element in series with the physical
# shear compliance. The area scaling gives a finite thin-plate limit as
# G ts grows relative to D / area. Keep transverse material coupling.
function _t6s_shear_stiffness(D, shear, area)
    D[1, 1] > 0 && D[2, 2] > 0 ||
        throw(ArgumentError("CTRIA6 needs positive directional bending rigidities"))
    if shear isa Real
        shear > 0 || throw(ArgumentError("CTRIA6 needs positive shear stiffness"))
        F = Matrix{Float64}(I, 2, 2) ./ shear
    else
        size(shear) == (2, 2) && isposdef(Symmetric(shear)) ||
            throw(ArgumentError("CTRIA6 needs a positive definite 2 by 2 shear matrix"))
        F = Matrix(inv(Symmetric(shear)))
    end
    F[1, 1] += 0.03 * area / D[1, 1]
    F[2, 2] += 0.03 * area / D[2, 2]
    inv(Symmetric(F))
end

"""
    stiffness_tria6_shell(xyz; membrane=nothing, bending=nothing, coupling=nothing, shear=Inf)

Elastic stiffness of a straight-sided CTRIA6 with six global DOFs per node.
Supply membrane, bending and extension-bending coupling matrices in the
element axes. Shear is a scalar or the 2 by 2 stiffness for (xz, yz), with
infinite stiffness for a plate without a transverse shear material.
Rotation about the normal carries no energy.
"""
function stiffness_tria6_shell(xyz::AbstractMatrix; membrane=nothing, bending=nothing,
                               coupling=nothing, shear=Inf)
    geom = _t6s_geometry(xyz)
    area = geom.detJ / 2
    S = bending === nothing ? nothing : _t6s_shear_stiffness(bending, shear, area)
    K = zeros(36, 36)
    # Linear membrane strains, curvatures, and assumed shears give a
    # quadratic energy density, integrated exactly at three interior points.
    for (r, s) in ((2/3, 1/6), (1/6, 2/3), (1/6, 1/6))
        kin = _t6s_kinematics(geom, r, s)
        Bm, Bb = kin.Bm, kin.Bb
        if membrane !== nothing
            K .+= Bm' * membrane * Bm
        end
        if coupling !== nothing
            cross_term = Bm' * coupling * Bb
            K .+= cross_term .+ cross_term'
        end
        if bending !== nothing
            Bs = _t6s_shear(geom, kin, r, s)
            K .+= Bb' * bending * Bb + Bs' * S * Bs
        end
    end
    (area / 6) .* (K .+ K')
end
