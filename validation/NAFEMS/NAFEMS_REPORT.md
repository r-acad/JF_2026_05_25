# NAFEMS linear elastic tests

14 December 2026 · JFEM SOL 101 · 9 tests · 33 runs

[Illustrated report and case cards](NAFEMS_REPORT.pdf) · [Every result](nafems_comparison.csv) · [Reference table](references/nafems_le.csv)

All nine primary models are within 5% of the targets printed in the guide.
Four are within 1%. The 5% band is a JFEM reporting choice made for this collection.
It is independent of the guide's discussion of numerical convergence. No certification is implied.
A signed gap is 100 × (computed − target) / |target|. The check uses its absolute value.

| Test and case | Reference | Fine JFEM | Unit | Gap | Printed page |
| --- | ---: | ---: | --- | ---: | ---: |
| [LE1 · Elliptic membrane](cases/NAFEMS_LE01/README.md) | 92.7 | 92.5588 | MPa | -0.152% | [4](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=5) |
| [LE2 · Cylindrical bending patch](cases/NAFEMS_LE02/README.md) | 60 | 60 | MPa | <0.001% | [8](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=9) |
| [LE3 · Closed hemispherical shell](cases/NAFEMS_LE03/README.md) | 185 | 185.376 | mm | +0.203% | [12](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=13) |
| [LE5 · Z-section cantilever](cases/NAFEMS_LE05/README.md) | -108 | -111.188 | MPa | -2.952% | [15](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=16) |
| [LE6 · Skew plate under pressure](cases/NAFEMS_LE06/README.md) | 0.802 | 0.811066 | MPa | +1.130% | [19](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=20) |
| [LE7 · Cylinder with spherical head](cases/NAFEMS_LE07/README.md) | 25.86 | 25.7969 | MPa | -0.244% | [23](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=24) |
| [LE8 · Re-entrant pressure head](cases/NAFEMS_LE08/README.md) | 94.55 | 91.172 | MPa | -3.573% | [26](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=27) |
| [LE10 · Thick elliptic plate](cases/NAFEMS_LE10/README.md) | -5.38 | -5.54764 | MPa | -3.116% | [29](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=30) |
| [LE11 · Thermal expansion of a tapered solid](cases/NAFEMS_LE11/README.md) | -105 | -102.592 | MPa | +2.293% | [32](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf#page=33) |

## Interpreting the results

The three mesh levels of each primary model give 27 comparisons. Six further runs
use solids for LE7 and LE8. There are 29 passes and four results outside the band.

| Supplementary run | Computed (MPa) | Reference (MPa) | Signed gap |
| --- | ---: | ---: | ---: |
| [NAFEMS_LE06 coarse](cases/NAFEMS_LE06/convergence/coarse/model.bdf) | 0.761666 | 0.802 | -5.029% |
| [NAFEMS_LE08 solid_fine](cases/NAFEMS_LE08/diagnostics/solid_fine/model.bdf) | 89.7168 | 94.55 | -5.112% |
| [NAFEMS_LE10 coarse](cases/NAFEMS_LE10/convergence/coarse/model.bdf) | -5.68288 | -5.38 | -5.630% |
| [NAFEMS_LE11 coarse](cases/NAFEMS_LE11/convergence/coarse/model.bdf) | -98.5049 | -105.0 | +6.186% |

LE7 and LE8 are shell-theory benchmarks according to the guide's notes on
printed pages 25 and 28. The primary models use 3D shell sectors. The alternate
solid sectors apply pressure on the inner surface. Both use symmetry and two
azimuthal cells, with end planes at ±(2/n) degrees as the mesh parameter n grows.
The LE8 solid converges away from the tabulated shell target over these three
meshes. Check the pressure radius, shell theory and location near the curvature
change before attributing the difference to an element formulation.

The shell and solid comparisons use signed, weighted centroid stresses.
Boundary probes extrapolate from neighbouring centroids. Each observation file
specifies the contributing elements, weights, face and component. For LE3 the
quarter model has a closed pole and the prescribed 2 kN loads. Its target is
stored as 0.185 m. No peak stress at a point force is evaluated.

## Provenance

The [2018 ESRD guide](https://www.esrd.com/wp-content/uploads/dlm_uploads/Benchmarks-Guide-Standard-NAFEMS-Benchmarks-Linear-Elastic-Tests.pdf) reproduces the reference values
attributed to *The Standard NAFEMS Benchmarks*, TNSB, Rev. 3, October 1990.
Only the NAFEMS reference block for each problem is used for acceptance.
The publisher's separate numerical solutions, models and diagrams are excluded.
The guide contains no LE4 or LE9 case definition. The source PDF fingerprint
and page numbers appear in each case descriptor.

These are independently generated input decks, with original JFEM figures,
recorded solver values and SHA-256 receipts. The 3D models use metres, newtons,
pascals and temperature increments in kelvins. For LE11 the inner spherical
endpoint uses the indicated 45 degrees and the outer arc ends at the dimensioned
height of 0.700 m. Differences between rounded drawing dimensions and exact
trigonometric coordinates are resolved in [the generator](generate_nafems_cases.py).

## Reproduce

From the repository root, use the standard Julia environment. This command
runs the entire 33-model series including the supplementary comparisons.

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

Omit `--include-supplemental` for the nine primary models. See the [suite
instructions](README.md) for regeneration of inputs, figures and cards.
