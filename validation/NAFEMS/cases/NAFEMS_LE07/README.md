# NAFEMS LE7 · Cylinder with spherical head

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Cylinder with a hemispherical head. Midsurface radius 1 m, straight length 1.5 m and wall thickness 25 mm. E = 210 GPa, Poisson ratio 0.30.

Model a narrow 3D sector. Use reflection planes on both radial cuts and at z = 0. Enforce regularity at the pole. Apply 1 MPa internal pressure to the shell midsurface. The supplementary solid uses pressure on its actual inner faces.

## Observation

Interpolate positive-fibre meridional stress at z = 1.4034 m on the cylinder. The outer radius is 1.0125 m. The solid uses axial stress extrapolated through its two outermost layers.

The target is a shell-theory value. The solid has a different pressure radius and supports a through-thickness stress. Its comparison is reported separately.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 544 | 25.79686 | 25.86 | -0.244% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 136 | 25.66053 | 25.86 | -0.771% | PASS |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 272 | 25.77053 | 25.86 | -0.346% | PASS |
| [solid_coarse](diagnostics/solid_coarse/model.bdf) · [result](diagnostics/solid_coarse/results/static.jfem) | 272 | 25.26916 | 25.86 | -2.285% | PASS |
| [solid_medium](diagnostics/solid_medium/model.bdf) · [result](diagnostics/solid_medium/results/static.jfem) | 1088 | 25.26208 | 25.86 | -2.312% | PASS |
| [solid_fine](diagnostics/solid_fine/model.bdf) · [result](diagnostics/solid_fine/results/static.jfem) | 4352 | 25.26569 | 25.86 | -2.298% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 23](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=24). The target is from the NAFEMS reference block for LE7, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
