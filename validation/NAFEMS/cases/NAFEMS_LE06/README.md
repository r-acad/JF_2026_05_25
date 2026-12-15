# NAFEMS LE6 · Skew plate under pressure

[Two-page case card](case_card.pdf) · [Input deck](model.bdf) · [Native result](results/static.jfem) · [All measured values](results/comparison.csv)

Rhombus with 1 m sides, acute angle 30 degrees and thickness 10 mm. The median intersection is point E. E = 210 GPa, Poisson ratio 0.30.

Support all edges in Z. Anchor X and Y at A and Y at B. Leave bending rotations free. Apply 700 Pa normal pressure towards negative Z, integrated over the actual skew area of 0.5 square metres.

## Observation

Average the largest in-plane principal stress on the negative fibre of the four adjacent element centroids at the centre E.

The skew angle and proximity of singular corner reactions can affect convergence. The intermediate mesh is closer to the target than the fine mesh.

| Model | Elements | JFEM (MPa) | Target | Signed gap | 5% check |
| --- | ---: | ---: | ---: | ---: | --- |
| [fine](model.bdf) · [result](results/static.jfem) | 1024 | 0.8110658 | 0.802 | +1.130% | PASS |
| [coarse](convergence/coarse/model.bdf) · [result](convergence/coarse/results/static.jfem) | 64 | 0.7616656 | 0.802 | -5.029% | FAIL |
| [medium](convergence/medium/model.bdf) · [result](convergence/medium/results/static.jfem) | 256 | 0.7969455 | 0.802 | -0.630% | PASS |

The gap is (JFEM - target) / |target|. The 5% band is a project screen. The default suite uses the fine primary model. The [observation](observation.json) records the exact grid or stress stencil. Each additional deck has its own observation file.

## Source and reproduction

[ESRD, Inc. (2018). Benchmarks Guide. The Standard NAFEMS Benchmarks: Linear Elastic Tests, printed p. 19](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=20). The target is from the NAFEMS reference block for LE6, cited through the 2018 guide. Independent JFEM implementation. Original structured meshes, numerical integration and recovery. No third-party model, figures or result files included. Project-authored material under repository AGPL-3.0. Publisher rights in the source documents remain unchanged.

From the repository root, run the complete linear elastic series with

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

[Run receipts](results/run_receipts.json) · [Source checksums](results/solver_source_sha256.json) · [Collection report](../../NAFEMS_REPORT.md)
