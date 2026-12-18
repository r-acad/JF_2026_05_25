# SPDX-License-Identifier: AGPL-3.0

# Assemble only the fields of the upstream steady solution needed for the
# derivative. VortexLattice updates the panels, normals, wake direction,
# no-penetration RHS and near-field loads on both real and dual inputs.
function _lattice_geometry(grids, area, mac, span, speed, alpha)
    T = promote_type(eltype(first(grids)), typeof(alpha))
    origin = zero(SVector{3,T})
    ref = VortexLattice.Reference(area, mac, span, origin, speed)
    fs = VortexLattice.Freestream(speed, alpha, zero(T), origin)
    xhat = VortexLattice.freestream_velocity(fs) / speed
    surfaces = map(grids) do grid
        panels = Matrix{VortexLattice.SurfacePanel{T}}(undef, size(grid,2)-1, size(grid,3)-1)
        # update_surface_panels! explicitly defaults to 1/2 span, 3/4 chord.
        VortexLattice.update_surface_panels!(panels, grid)
        panels
    end
    n = length(surfaces)
    wakes = [Matrix{VortexLattice.WakePanel{T}}(undef, 0, size(s,2)) for s in surfaces]
    flags = (; symmetric=fill(true,n), nwake=zeros(Int,n), surface_id=1:n,
             trailing_vortices=fill(true,n), wake_finite_core=fill(true,n), xhat,
             additional_velocity=nothing)
    w = Vector{T}(undef, sum(length, surfaces))
    VortexLattice.normal_velocity!(w, surfaces, wakes, ref, fs; Vcp=nothing, flags...)
    (; surfaces, wakes, ref, fs, flags, w)
end

function _lattice_factor(inputs)
    geometry = _lattice_geometry(inputs...)
    (; surfaces, w, flags) = geometry
    A = Matrix{Float64}(undef, length(w), length(w))
    VortexLattice.influence_coefficients!(A, surfaces;
        symmetric=flags.symmetric, surface_id=flags.surface_id,
        trailing_vortices=flags.trailing_vortices, xhat=flags.xhat)
    all(isfinite, A) && all(isfinite, w) ||
        error("The VLM influence matrix or normal velocity is non-finite. Check the aerodynamic mesh.")
    factor = lu!(A; check=false)
    issuccess(factor) || error("Singular VLM influence matrix. Check for coincident or degenerate panels.")
    Γ = factor \ w
    all(isfinite, Γ) || error("Non-finite VLM circulation")
    (; inputs, geometry, factor, Γ)
end

# For each seed j, A Γⱼ = wⱼ - Aⱼ Γ. Stream receiving rows through the
# upstream influence kernel, then contract each partial with Γ immediately.
# This retains the upstream edge-sharing and cross-surface core treatment
# without storing a dense panel-by-panel derivative for every seed.
function _circulation_tangent(geometry, base, cancelled,
                              ::Type{T}) where {Tag,N,T<:ForwardDiff.Dual{Tag,Float64,N}}
    (; surfaces, flags, w) = geometry
    n = length(w)
    rhs = [ForwardDiff.partials(w[i])[k] for i in 1:n, k in 1:N]
    width = maximum(length, surfaces)
    rows = min(width, 64, max(1, (8 * 1024^2) ÷ (width * sizeof(T))))
    block = Matrix{T}(undef, rows, width)
    offset = 0
    for (r, receiving) in enumerate(surfaces)
        for start in 1:rows:length(receiving)
            receivers = view(vec(receiving), start:min(start+rows-1, length(receiving)))
            firstcol = 0
            for (s, sending) in enumerate(surfaces)
                cancelled() && throw(InterruptException())
                A = view(block, 1:length(receivers), 1:length(sending))
                VortexLattice.influence_coefficients!(A, receivers, sending;
                    finite_core=(r != s), symmetric=true, trailing_vortices=true, xhat=flags.xhat)
                @inbounds for j in axes(A,2), i in axes(A,1)
                    partials = ForwardDiff.partials(A[i,j])
                    for k in 1:N
                        rhs[offset+start+i-1,k] -= partials[k] * base.Γ[firstcol+j]
                    end
                end
                firstcol += length(sending)
            end
        end
        offset += length(receiving)
    end
    cancelled() && throw(InterruptException())
    ldiv!(base.factor, rhs)
    all(isfinite, rhs) || error("Non-finite VLM circulation derivative")
    [T(base.Γ[i], ForwardDiff.Partials(ntuple(k -> rhs[i,k], Val(N)))) for i in 1:n]
end

function _lattice_fields(geometry, Γ)
    (; surfaces, wakes, ref, fs, flags, w) = geometry
    properties = [Matrix{VortexLattice.PanelProperties{eltype(Γ)}}(undef, size(s)) for s in surfaces]
    VortexLattice.near_field_forces!(properties, surfaces, wakes, ref, fs, Γ;
        dΓdt=nothing, Vh=nothing, Vv=nothing, wake_shedding_locations=nothing, flags...)
    (; surfaces, properties, Γ, w)
end

"""
    lattice_state(grids, area, mac, span, speed, alpha, cache)

Steady symmetric vortex-lattice solution in solver coordinates. Angle of
attack is in radians. A cache belongs to one linearization and must not be
shared concurrently. Dense real LU factors are reused for all ForwardDiff
chunks at the same state, including arbitrary simultaneous geometry and
incidence seeds. Reference dimensions and speed are fixed.
"""
function lattice_state(grids, area, mac, span, speed, alpha, cache)
    cancelled = get(cache, :cancelled, () -> false)
    cancelled() && throw(InterruptException())
    !isempty(grids) && all(g -> ndims(g)==3 && size(g,1)==3 && size(g,2)>1 && size(g,3)>1, grids) ||
        throw(ArgumentError("VLM grids must have three coordinates and at least one panel."))
    all(x -> isfinite(x) && x > 0, (area, mac, span, speed)) ||
        throw(ArgumentError("VLM reference area, chord, span and speed must be finite and positive."))
    inputs = (map(g -> ForwardDiff.value.(g), grids), area, mac, span, speed, ForwardDiff.value(alpha))
    base = get(cache, :lattice_base, nothing)
    if base === nothing || base.inputs != inputs
        base = _lattice_factor(inputs)
        cache[:lattice_base] = base
        cache[:factorizations] = get(cache, :factorizations, 0) + 1
    end
    cancelled() && throw(InterruptException())
    T = promote_type(eltype(first(grids)), typeof(alpha))
    if T <: ForwardDiff.Dual
        geometry = _lattice_geometry(grids, area, mac, span, speed, alpha)
        Γ = _circulation_tangent(geometry, base, cancelled, T)
        cancelled() && throw(InterruptException())
        return _lattice_fields(geometry, Γ)
    end
    _lattice_fields(base.geometry, base.Γ)
end
