# OpenJFEM

JFEM is a Julia finite-element solver for static, modal, buckling and nonlinear
structural analysis. The repository includes **JFEM-Boxer**, **PANDEATOR** and a
browser **results viewer**.

## Install and launch

Use **Julia 1.13 or newer**. All 1.13 patch releases are accepted. Keep the
bundled manifest even when a different Julia version wrote it.

Download the [public JFEM repository](https://github.com/flt-acdesign/OpenJFEM_2026_12_08) with **Code / Download ZIP** and extract it.
**Run setup at the repository root before launching any app.** Choose your operating system:

| Operating system | Instructions and launchers |
| --- | --- |
| Windows | Run [`setup.cmd`](setup.cmd), then see [Windows](<__Start here!__/Windows/README.md>) |
| Linux | Run `bash setup.sh`, then see [Linux](<__Start here!__/Linux/README.md>) |
| macOS | Run `bash setup.command`, then see [Mac](<__Start here!__/Mac/README.md>) |

The single root setup installs the shared packages and automatically reuses or
builds a compatible shared Julia image. **Setup checks available memory first.**
If memory is insufficient or the image build fails, setup reports the reason and
continues successfully without the image. Boxer, PANDEATOR, the solver and their
workers provide the same features through ordinary Julia loading.
Each app also has its own `Windows/`, `Linux/` and `Mac/` launcher folders
under [`APPS/`](APPS/README.md). Only the shared setup launchers live at the repository root. Run setup again after a Julia or dependency update to check the packages.

Setup automatically retries temporary download failures and can switch to a
working Julia server. If setup exits with an error, [repair the package installation](<__Start here!__/README.md#package-downloads>)
before launching Boxer. Completed downloads are reused.

If there is no compatible image, setup chooses a build using **available**
memory after the package checks. With at least 16 GiB it can run the full
solver and application training. With 10 to under 16 GiB it can build a compact
image on one thread and prepare Boxer's package cache separately. With less headroom it keeps
ordinary Julia loading. These thresholds apply to image creation only.
Windows commit headroom and Linux container limits can also affect the choice.

Keep the console open during setup. A full build can take an hour or longer.
The first calculation may compile additional code, especially with a compact
image or normal package loading. See [shared image options](utils/julia_tools/README.md#shared-image-workloads)
for manual profile selection, diagnostics and the explicit `--no-sysimage` option.

| Application | Purpose |
| --- | --- |
| **JFEM-Boxer** | Build lifting-surface models, define loads, run FE and sensitivity analyses, and inspect results. |
| **PANDEATOR** | Generate and analyse stiffened panels. |
| **Results viewer** | Open existing `.jfem` results without a server. |
| **JFEM solver** | Run a Reference deck or a supported Abaqus input directly. |

![JFEM-Boxer displaying a lifting-surface model](<utils/images/fgen-model.png>)

**Project / Read Abaqus** in Boxer opens local `.inp` or `.inp.gz` meshes
and supported static/modal analyses. Inspect named sets and diagnostics, or
explicitly add material, constraints and loads to a mesh-only solid model.
See [Abaqus import and its supported subset](APPS/JFEM-Boxer/README.md#read-an-abaqus-input)
for the workflow and a [JuliaFEM/FEModels](https://github.com/JuliaFEM/FEModels)
example. Boxer renders solid surfaces and preserves all ten nodes of quadratic
tetrahedra, including when opening current `.jfem` result files.

**Read Nastran / Folder fragments** collects loose input fragments recursively
with a reviewed file list and conflict checks. Boxer's **Utils** tab can cut
linear shell/beam models, move and repeat sections, review coincident nodes,
and save an edited deck or portable Study. See the
[FE editing workflow](APPS/JFEM-Boxer/README.md#cut-and-stretch-an-fe-model-in-utils).

Supporting decks, images, automation helpers and solver regression tests are grouped
in [`utils/`](utils/README.md). Generated Julia images in `sysimage/` stay local;
images are reused or built locally when resources permit.

## Guides and solver reference

- [Illustrated installation PDF](<__Start here!__/jfem_2026_installation_guide.pdf>)
- [JFEM-Boxer user guide](Reference_documentation/00_Getting_Started/jfem_2026_fgen_user_guide.pdf) — installation, Study files, SOL101, reserve factors and sizing.
- [Reserve Factor Calculation Methods in JFEM-Boxer](Reference_documentation/06_JFEM-Boxer/Structures/JFEM_Boxer_Reserve_Factor_Methods_2026-12-08_v1.1.pdf) — load policy, strength, local buckling and worked examples.
- [Adjoint sensitivities of reserve factors and minimum-mass optimization](Reference_documentation/06_JFEM-Boxer/Structures/JFEM_Boxer_RF_Adjoint_Sensitivities_and_Mass_Optimization_2026-12-08_v1.0.pdf) — equilibrium derivatives, multicase RF constraints and independent final verification.
- [Solver commands, exports and automation](<utils/julia_tools/README.md>)
- [Solver capabilities](general_description.md), [apps](APPS/README.md) and [documentation index](Reference_documentation/README.md)

## Selecting the CQUADR formulation

The default backend (`reference_parity`) uses the projected CQUADR formulation
with independent drilling rotations. A CQUADR can share a model with ordinary
CQUAD4 elements without changing their formulation.

To use the TACS four-node shell formulation, select the TACS backend for the
model. In Julia you can run the same input through both backends with

```julia
using OpenJFEM
model = OpenJFEM.bdf_to_model("panel.bdf")
baseline = OpenJFEM.solve_model(OpenJFEM.ReferenceParityBackend(), model)
tacs = OpenJFEM.solve_model(OpenJFEM.TACSFormulationBackend(), model)
```

For `OpenJFEM.solve_model(model)`, the `model["backend"]` setting takes
precedence over the `JFEM_BACKEND` environment variable. Accepted names
include `reference_parity` and `tacs_formulation`. Check `results["backend"]`
and `results["formulation"]["cquadr"]` to identify the selected formulation.
The TACS backend retains its own restrictions on supported models and loads.

## Validation

The [illustrated validation collection](validation/README.md) contains 28 case
folders with models, recorded results, case cards and explicit tolerances.
The [NAFEMS report](validation/NAFEMS/NAFEMS_REPORT.pdf) covers nine linear elastic tests.
The default check compares 53 quantities and identifies coarse-mesh failures
and historical regression targets. See the [results summary](validation/VALIDATION_SUMMARY.md)
and [automated tests](utils/test/README.md) to verify a checkout.

## Contribute

Contributions are not accepted yet. The project is evolving quickly and is
still immature; interfaces and workflows may change. See
[the contribution policy](CONTRIBUTING.md).
