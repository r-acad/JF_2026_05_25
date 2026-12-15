# NAFEMS linear elastic benchmarks

[Illustrated report](NAFEMS_REPORT.pdf) · [Results and sources](NAFEMS_REPORT.md) · [All 33 measurements](nafems_comparison.csv) · [Reference values](references/nafems_le.csv)

Each case includes the model, a two-page case card, the recorded JFEM results and the exact measurement definition. Open a case to inspect its mesh refinements and source pages. Open `results/static.jfem` in JFEM-Boxer to view the primary solution.

| Case | Model | Quick access |
| --- | --- | --- |
| [LE1](cases/NAFEMS_LE01/README.md) | Elliptic membrane | [Card](cases/NAFEMS_LE01/case_card.pdf) · [Deck](cases/NAFEMS_LE01/model.bdf) |
| [LE2](cases/NAFEMS_LE02/README.md) | Cylindrical bending patch | [Card](cases/NAFEMS_LE02/case_card.pdf) · [Deck](cases/NAFEMS_LE02/model.bdf) |
| [LE3](cases/NAFEMS_LE03/README.md) | Closed hemispherical shell | [Card](cases/NAFEMS_LE03/case_card.pdf) · [Deck](cases/NAFEMS_LE03/model.bdf) |
| [LE5](cases/NAFEMS_LE05/README.md) | Z-section cantilever | [Card](cases/NAFEMS_LE05/case_card.pdf) · [Deck](cases/NAFEMS_LE05/model.bdf) |
| [LE6](cases/NAFEMS_LE06/README.md) | Skew plate under pressure | [Card](cases/NAFEMS_LE06/case_card.pdf) · [Deck](cases/NAFEMS_LE06/model.bdf) |
| [LE7](cases/NAFEMS_LE07/README.md) | Cylinder with spherical head | [Card](cases/NAFEMS_LE07/case_card.pdf) · [Deck](cases/NAFEMS_LE07/model.bdf) |
| [LE8](cases/NAFEMS_LE08/README.md) | Re-entrant pressure head | [Card](cases/NAFEMS_LE08/case_card.pdf) · [Deck](cases/NAFEMS_LE08/model.bdf) |
| [LE10](cases/NAFEMS_LE10/README.md) | Thick elliptic plate | [Card](cases/NAFEMS_LE10/case_card.pdf) · [Deck](cases/NAFEMS_LE10/model.bdf) |
| [LE11](cases/NAFEMS_LE11/README.md) | Thermal expansion of a tapered solid | [Card](cases/NAFEMS_LE11/case_card.pdf) · [Deck](cases/NAFEMS_LE11/model.bdf) |

## Reproduce the results

Run from the repository root with the usual JFEM environment. Omit `--include-supplemental` for the nine primary models. The complete series adds 18 mesh refinements and six alternative solid models for LE7 and LE8.

```text
julia --project=. --startup-file=no validation/run_public_suite.jl --family nafems --include-supplemental --output-dir validation/local_runs/nafems
```

To generate fresh inputs or rebuild the report from retained results, use separate output directories. The [deck generator](generate_nafems_cases.py) requires NumPy. The [report builder](build_nafems_report.py) also uses Matplotlib, ReportLab and pypdf.

```text
python validation/NAFEMS/generate_nafems_cases.py --output-dir build/nafems_inputs
python validation/NAFEMS/build_nafems_report.py --output-dir build/nafems_report
```

## Interpretation and provenance

The [method notes](NAFEMS_REPORT.md) explain the signed differences, the 5% JFEM screening band and the four supplementary results outside it. Each `case.json` identifies the published source, page, assumptions and stress or displacement recovery. The input decks and figures were created independently.

The case receipts preserve the original build information. The two Python scripts now show their new paths in their usage examples. The [collection manifest](../artifact_manifest.json) records the current file hashes.

[All validation cases](../README.md) · [Gallery](../index.html) · [Suite manifest](../public_suite.yaml)
