# NAFEMS LE8 · Re-entrant pressure head

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Midsurface cylinder radius 0.25 m, straight length 0.5 m and thickness 10 mm. Head arcs of radii 0.0625 and 0.25 m meet tangentially. E = 210 GPa, Poisson ratio 0.30.

Use a narrow 3D sector with reflection at both radial cuts and the base. Constrain lateral motion at the pole. Apply 1 MPa internal pressure to the shell midsurface. The supplementary solid uses the inner faces.

## Observation

Read positive-fibre hoop stress 36 degrees past the crown on the small arc. Interpolate adjacent centroids by arc spacing. The solid extrapolates global Y stress to the outer surface near azimuth zero.

The observation is close to the curvature change at 36.87 degrees. Both models fall below the target. The finest solid misses the 5% band and remains an open discrepancy.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 752 | 91.17204 | 94.55 | -3.573% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 188 | 91.25386 | 94.55 | -3.486% | PASS |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 376 | 91.18898 | 94.55 | -3.555% | PASS |
| [solid_coarse](diagnostics/solid_coarse/model.bdf) · [result](diagnostics/solid_coarse/results/static.jfem) | 376 | 90.17056 | 94.55 | -4.632% | PASS |
| [solid_medium](diagnostics/solid_medium/model.bdf) · [result](diagnostics/solid_medium/results/static.jfem) | 1504 | 89.83351 | 94.55 | -4.988% | PASS |
| [solid_fine](diagnostics/solid_fine/model.bdf) · [result](diagnostics/solid_fine/results/static.jfem) | 6016 | 89.71676 | 94.55 | -5.112% | FAIL |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 26](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=27). The target is from the NAFEMS reference block for LE8, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
