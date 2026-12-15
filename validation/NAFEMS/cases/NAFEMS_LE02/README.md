# NAFEMS LE2 · Cylindrical bending patch

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Cylindrical patch of radius 1 m, angle 30 degrees, axial length 0.5 m and thickness 10 mm. E = 210 GPa, Poisson ratio 0.30.

Clamp one straight generator. Both curved edges have axial symmetry conditions. The cylinder axis is global Z. Apply 1000 N m per metre about Z to the opposite generator. Endpoint nodes receive half the interior share.

## Observation

The expected stress is uniform. Average the positive-fibre, local circumferential normal stress over all shell centroids. The section check is 6 M / t^2.

This is a constant bending patch test. Agreement here does not establish accuracy under a stress gradient.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 256 | 60 | 60.0 | +0.000% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 16 | 60 | 60.0 | +0.000% | PASS |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 64 | 60 | 60.0 | +0.000% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 8](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=9). The target is from the NAFEMS reference block for LE2, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
