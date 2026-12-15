# NAFEMS LE10 · Thick elliptic plate

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Quarter of an elliptic plate with inner semi-axes (2, 1) m and outer semi-axes (3.25, 2.75) m. Thickness 0.6 m. E = 210 GPa, Poisson ratio 0.30.

Enforce symmetry on both radial faces. On the outer ellipse restrain ux and uy throughout the thickness and uz only on its mid-plane line. Integrate 1 MPa downwards on the top surface. The face load uses the area of each faceted quadrilateral.

## Observation

At (2, 0, 0.3) m extrapolate the first two radial centroid rows to the inner edge and the last two thickness rows to the loaded face. Use global Y stress.

The point lies at a loaded face and a free edge. Stress recovery and the through-thickness resolution remain important. The finest value still moves with refinement.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 4096 | -5.547638 | -5.38 | -3.116% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 512 | -5.68288 | -5.38 | -5.630% | FAIL |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 1728 | -5.600269 | -5.38 | -4.094% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 29](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=30). The target is from the NAFEMS reference block for LE10, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
