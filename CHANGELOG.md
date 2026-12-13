# Changelog

## [Unreleased]

### Applications and installation

- Boxer can vary stringer pitch between the root and closing rib. Selected continuous stringer pairs become full internal spar webs and caps in the FEM, sizing data and SolidCraft model.
- SolidCraft retries thin stringer lofts in local coordinates. Boxer checks closure and volume before accepting each retry.
- SOL101 and grouped sizing reuse the production shell stiffness and recovery operators for supported warped CQUAD4 thickness adjoints. Explicit full-response finite differences remain available for verification.
- Boxer sizes internal webs and upper and lower caps independently of the outer spars. Each dimension is shared by the internal spars in one rib bay. The RF sizing form now exposes the inner iteration count.
- Accelerated free wakes can subdivide long rows and use an implicit roll-up update. The convergence check still evaluates the full three-dimensional velocity field.
- Relaxed-wake studies show the last valid iterate with a warning at the iteration limit. Derivatives require convergence.
- The shared Boxer warmup uses the small test wing's own aerodynamic loads, avoiding an infeasible aircraft lift target.

- Boxer chat accepts natural-language web lookups, returns source links and reports search failures. It can start a native SolidCraft export and read its status and file path. The CAD bridge supports the current and earlier SolidCraft command interfaces. Canonical load inputs resolve directly, and a solve waits for rejected load edits in the same chat request to be corrected.

- Shared setup installs dependencies for the Julia solver, Boxer, PANDEATOR and the results viewer. Launchers support normal Julia loading when a shared image cannot be built or reused.
- Boxer initializes a new local input from built-in parameters. The CASA C-212 tutorial Study is included under `APPS/JFEM-Boxer/examples/CASA_212/`.
- Desktop file selection supports the Windows Common Item Dialog, the macOS chooser and Linux desktop file choosers. Folder imports retain relative INCLUDE resolution.

### Structural analysis

- SOL101 results can be inspected before computing reserve factors. Use **Solve → Analysis → Compute RFs** for a manual assessment or enable **Auto Reserve Factors**. A red tab identifies missing or stale results.
- Tilted ribs at spar breaks retain the required intersections while avoiding unnecessary triangle strips on adjacent bays.
- Supported static sizing objectives include fixed concentrated masses and unvaried shell and beam properties. Warped-shell displacement and grouped compliance sensitivities retain the physical finite-warp transformation.
- The documentation includes a CASA C-212 tutorial, the revised reserve-factor methods guide (v1.1) and the dedicated RF adjoint sensitivities and multicase mass-optimization manuscript (v1.0). The Boxer user guide now covers cross-platform startup, manual RF assessment and constrained sizing.
