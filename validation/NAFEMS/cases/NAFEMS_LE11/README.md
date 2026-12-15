# NAFEMS LE11 · Thermal expansion of a tapered solid

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Quarter solid about Y. Spherical radii 1 and 1.4 m end at 45 and 30 degrees. The outer taper reaches radius 1 m at y = 1.39 m. The top lies at y = 1.79 m. E = 210 GPa, Poisson ratio 0.30. Isotropic thermal expansion 0.00023 per K.

Set ux = 0 at x = 0 and uz = 0 at z = 0. Set uy = 0 at both axial ends. The inner cylindrical radius is sqrt(0.5) m. Prescribe the nodal temperature rise sqrt(x^2 + z^2) + y in K for coordinates in m. Use thermal expansion 0.00023 per K and a zero reference temperature.

## Observation

At A = (1, 0, 0) m use global Y stress on the first axial and angular cells. Extrapolate radially from the two innermost centroid layers.

The element thermal loading uses mean nodal temperature. The result still changes with refinement. This verifies thermal strain under prescribed temperatures, not heat conduction.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 6144 | -102.5919 | -105.0 | +2.293% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 324 | -98.50487 | -105.0 | +6.186% | FAIL |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 1500 | -100.9693 | -105.0 | +3.839% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 32](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=33). The target is from the NAFEMS reference block for LE11, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
