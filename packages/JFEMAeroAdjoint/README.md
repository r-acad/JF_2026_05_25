# JFEMAeroAdjoint.jl

This package supplies the load Jacobian and coupled transpose solve used by
[Boxer Strategy D](../../APPS/JFEM-Boxer/README.md). It uses the shared
Julia project at the JFEM repository root. Run the normal root setup once.
The package is included by relative path.

## What is differentiated

The inputs are translations in metres and small rotations in radians at
the structural load references. A material point on the wing follows the
weighted motion of its reference grids. The panel ownership, weights,
structural reference points and planform dimensions stay fixed. The wing
and any stationary engine patches share a symmetric steady lattice with a
straight wake aligned to the flow.

For circulation `Γ`, influence matrix `A` and normal velocity `w`, the
tangent of `A Γ = w` satisfies

```text
A dΓ = dw − dA Γ
```

ForwardDiff evaluates geometry, velocity and force partials in blocks of
eight directions. Each block contracts rows of the influence derivatives
with the unperturbed circulation as they are computed. One real LU
factorization serves all directions at this equilibrium. The differentiated
recovery includes Prandtl–Glauert mapping, the three bound segments, their
individual moment arms and the deformed point of application.

For fixed incidence, the partial derivatives already give the load Jacobian.
For a prescribed half-wing lift, let `L` denote the unscaled lift at station
motion `q` and angle `α`. The incidence correction and final load derivative
for a station wrench vector `P` are

```text
dα/dq = −Lq / Lα
D     = Pq + Pα (dα/dq)
```

The target lift is independent of sizing. The physical case multiplier
applies to the station loads and pressures. A prescribed constant torque
affects the load value and has zero derivative.

## Calling from Julia

For a generated Boxer wing `m` and the converged FE/VLM case `case`, use
the motion vector, surface and loads from the **same** accepted solve.

```julia
import WingFEGen as W
s = case.aeroelastic.surface
q = case.aeroelastic.q
active = findall(i -> s.moving[cld(i, 6)], eachindex(q))
j = W.aeroelastic_load_linearization(case.wing, s, q, active;
    equilibrium_loads=case.loads, panels=true)
```

Each column follows the requested order in `active`. In `j.D` each
station in `s.refs` has three force rows in newtons followed by three
moment rows in newton metres, all in BASIC axes. `j.alpha_gradient` is in
radians per input unit. The optional Jacobians `j.pressure` (Pa) and
`j.circulation` (m²/s) follow the forward panel order. `j.wind_coefficients`
contains the symmetric near-field drag, side and lift coefficient derivatives
using Boxer's reference area and half-model convention. Far-field drag is
outside this interface.

The application adapter builds bindings for `JFEMAeroAdjoint.load_jacobian`
and checks that the primal station wrenches match the accepted loads.
`JFEMAeroAdjoint.coupled_transpose(K, factor, H, B, D)` returns a function
for repeated adjoint right-hand sides. With `K` the structural residual
tangent, `H'` mapping recipient loads to free DOFs, and `B` mapping free
DOFs to moving coordinates, it solves

```text
(K − H' D B)' λ = rhs
```

Each active case needs one structural backsolve per moving coordinate to
build the small Schur complement. Reuse it only within the same equilibrium.
Boxer checks the transpose residual for every nonzero weighted response.

## Scope and tests

This is a fixed-topology, static sizing derivative. It assumes subsonic
Boxer flight conditions, fixed engine geometry, prescribed aircraft mass
and fixed-direction structural loads. The trim must be interior with a
nonzero lift slope. Changes in panel ownership, free wakes and pitching
moment trim are outside the model. Use sequential evaluations per Julia
process because the upstream kernels use static threading internally.

Run the following checks from the shared project root. The final two
commands write FE cases to the supplied output directories.

```sh
julia --project=. packages/JFEMAeroAdjoint/test/runtests.jl
julia --project=. APPS/JFEM-Boxer/test/aeroelastic_load_jacobian_test.jl --c212
julia --project=. APPS/JFEM-Boxer/test/aeroelastic_adjoint_test.jl --vlm
julia --project=. APPS/JFEM-Boxer/test/aeroelastic_sizing_test.jl OUTPUT_DIR
julia --project=. APPS/JFEM-Boxer/test/aeroelastic_sizing_test.jl SIZING_DIR --sizing
```

## Licensing

The JFEM derivative and coupling implementation uses the
[GNU AGPL version 3](LICENSE). The upstream solver is an unchanged Julia
dependency, [VortexLattice.jl 0.2.3](https://github.com/byuflowlab/VortexLattice.jl/tree/v0.2.3),
with its [own MIT license](https://github.com/byuflowlab/VortexLattice.jl/blob/v0.2.3/LICENSE).
Keep the upstream copyright and license notice with any distributed copy.
