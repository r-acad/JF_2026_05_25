# NAFEMS LE1 · Elliptic membrane

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Quarter annulus between ellipses with semi-axes (2, 1) and (3.25, 2.75) m. Thickness 0.1 m. E = 210 GPa, Poisson ratio 0.30.

Plane stress. Suppress transverse motion and rotations. Set ux = 0 on x = 0 and uy = 0 on y = 0. Apply 10 MPa outward traction to the outer arc. Split the exact resultant of each straight boundary edge between its nodes.

## Observation

At D = (2, 0), extrapolate the first two membrane stresses along the radial mesh line to the inner edge. The local second axis tends to global Y on this symmetry line.

Curvature and the high stress gradient around the opening require local refinement. The finite first strip approximates the symmetry line.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 2048 | 92.55876 | 92.7 | -0.152% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 128 | 89.34989 | 92.7 | -3.614% | PASS |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 512 | 92.03515 | 92.7 | -0.717% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 4](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=5). The target is from the NAFEMS reference block for LE1, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
