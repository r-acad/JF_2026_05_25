# NAFEMS LE3 · Closed hemispherical shell

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Closed 90-degree spherical octant with radius 10 m and thickness 40 mm. Three projected quadrilateral patches meet at the octant diagonal. E = 68.25 GPa, Poisson ratio 0.30.

Apply reflection symmetry at x = 0 and y = 0. Set uz = 0 at the pole. The equator is free between the point loads. Apply +2 kN in X at (10, 0, 0) m and -2 kN in Y at (0, 10, 0) m on the modeled sector.

## Observation

Read the signed X displacement at A directly from GRID 1. The suite stores metres. The report displays millimetres.

The apex is closed. Point-load stresses are singular. This check compares only the prescribed displacement, not stresses at the loading points.

| Model | Elements | JFEM (m) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 768 | 0.1853764 | 0.185 | +0.203% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 48 | 0.1888743 | 0.185 | +2.094% | PASS |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 192 | 0.1857427 | 0.185 | +0.401% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 12](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=13). The target is from the NAFEMS reference block for LE3, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
