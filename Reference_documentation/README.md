# JFEM documentation

| Guide | Contents |
| --- | --- |
| [Illustrated installation (PDF)](<../__Start here!__/jfem_2026_installation_guide.pdf>) | Numbered setup and launch steps, with automatic image reuse/build and a source-mode fallback for low memory or build failures. |
| [JFEM-Boxer user's guide (PDF)](00_Getting_Started/jfem_2026_fgen_user_guide.pdf) | Illustrated workflow for studies, geometry, meshes, properties, loads, analyses, results, sensitivities and display controls. |
| [JFEM-Boxer reserve-factor calculation methods (PDF, v1.1)](06_JFEM-Boxer/Structures/JFEM_Boxer_Reserve_Factor_Methods_2026-12-08_v1.1.pdf) | LIMIT loads, independent strength and buckling policies, internal-load recovery, local checks and worked examples. |
| [Adjoint sensitivities of reserve factors and minimum-mass optimization (PDF, v1.0)](06_JFEM-Boxer/Structures/JFEM_Boxer_RF_Adjoint_Sensitivities_and_Mass_Optimization_2026-12-08_v1.0.pdf) | How Boxer differentiates a physical RF, sizes one design across selected cases and verifies the final dimensions. Includes two sizing examples. |
| [CASA C-212 tutorial v1.1 (PDF)](06_JFEM-Boxer/Tutorials/JFEM_Boxer_CASA_212_Tutorial_2026-12-14_v1.1.pdf) | Restore the baseline on page 25, compare engine aerodynamic loads on pages 123–129 and explore adjoint sizing on pages 208–210. |
| [Solver adjoint and SOL200 methods (PDF)](03_Formulation_and_Sensitivities/JFEM_AD_Adjoint_Optimization_SOL200_2026-12-08_v1.0.pdf) | Derivative equations, fixed-mass accounting and supported design responses. |
| [Boxer aerodynamics (PDF)](06_JFEM-Boxer/Aerodynamics/JFEM_Boxer_Aerodynamics_User_Guide_2026-12-08_v1.0.pdf) | Geometry, lifting surfaces, convergence and load recovery. |

An [installation walkthrough in Markdown](<../__Start here!__/README.md>)
provides copyable commands. The [app README](../APPS/JFEM-Boxer/README.md) and
[sensitivity method notes](../APPS/JFEM-Boxer/SENSITIVITY_METHOD.md) describe current
features and limitations.

Installation files and the printable guide are together in
[__Start here!__](<../__Start here!__/>). The JFEM-Boxer guide remains in
[Getting Started](00_Getting_Started/).
Further references are organized by topic:

- [User reference](01_User_Reference/)
- [Solver architecture](02_Solver_Architecture/)
- [Formulation and sensitivities](03_Formulation_and_Sensitivities/)
- [TACS backend](04_TACS_Backend/)
- [Exercises](07_Exercises/)

![JFEM-Boxer showing a generated lifting-surface model](<../utils/images/fgen-model.png>)

The [illustrated buckling assignment](07_Exercises/Linear_Finite_Elements_Buckling_exercises_AV_AC_DES_26.pdf)
includes the December 2026 setup and PANDEATOR launch instructions, followed by
the original exercise geometry, tasks and theory sheets.

The user's guide illustrates a synthetic model and the December reserve-factor controls. The December 2026 tutorial follows the bundled CASA C-212 study.
