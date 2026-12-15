# NAFEMS LE5 · Z-section cantilever

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

A 10 m Z-section has a 2 m horizontal web, two opposing 1 m legs and a uniform 0.1 m wall. X is the cantilever axis. E = 210 GPa, Poisson ratio 0.30.

Clamp every degree of freedom on the x = 0 section. Connect the three shell strips along common fold lines. At x = 10 m, distribute opposite 0.6 MN vertical forces over the two flange edges. Their resultant is zero and their couple is +1.2 MN m about X.

## Observation

At x = 2.5 m on the lower free edge, average across the two axial neighbours and extrapolate the first two flange rows to the edge. Average the two fibres to recover membrane stress.

The connected shell midsurfaces idealize the corners. The finite wall thickness and stress recovery at the free edge can affect this torsional warping stress.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 5120 | -111.1879 | -108.0 | -2.952% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 320 | -111.5061 | -108.0 | -3.246% | PASS |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 1280 | -111.2994 | -108.0 | -3.055% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 15](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=16). The target is from the NAFEMS reference block for LE5, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
