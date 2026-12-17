# Changelog

## [Unreleased]

### Boxer startup and maximum displacement

- Boxer now retries when a loopback port is busy or Windows denies the bind, including errors wrapped by the HTTP library. If the nearby ports are unavailable, Boxer lets the operating system choose a local port and opens the actual URL.
- SOL101 and SOL106 show the maximum translation magnitude and GRID on the 3D model by default. Toggle **Label maximum displacement** under **FE Results / Deformed shape**. The marker follows the displayed shape while its value stays independent of magnification.

### Boxer analysis output formats

- Choose HDF5, VTK, JFEM binary, Markdown report, model JSON and card inventory independently in Analysis for generated models and imported decks. Results JSON stays enabled for the viewer. Existing Studies and TOML settings retain their format choices.
- Compact SOL 105 shows which files it skips and preserves the full-output selections for later runs.

### Global Loads inspection

- Select an active load case, one source SID or all source sets in Boxer. Subtract a constant from surface pressures to update the displayed field, forces, moments and diagrams without altering the solver input.
- Load vectors now use straight lines with optional palette colors. XYZ axes track the moment reference while the yellow cross marks a fixed point on the resultant’s central axis. Any remaining free moment is reported.
- Define the integration axis by origin and direction or by two draggable points. Studies retain the new controls.

### Standalone Nastran Bulk Data imports

- JFEM and Boxer now read Bulk Data files that start directly with cards, including large-field GRID and FORCE records without a case-control header.
- Boxer shows nodes by default for point-only imports, batches large node and RBE3 marker sets, and reports missing GRID references when a load file depends on a separate structural deck.

### JFEM-Boxer whole-model optimization and solver logs

- **Analysis / Optimization** lets a generated Study optimize structural mass, modal frequency, buckling factor, tip or GRID displacement, or shell or bar stress. Select the load cases and bounded dimensions, review the verified proposal and apply the changes explicitly.
- Mass optimization checks every physical RF against **Margin policy** (default 1.0). The default 10% screen limits derivative work while retaining ties, binding and violated checks and nonzero multiplier contributions. Trials and final verification cover the full selected case set.
- The log explains solver phases, progress, case results and failure recovery while retaining detailed diagnostics. Optimization entries include iteration, mass, weight at 1 g, governing case and critical constraints or bounds.

### JFEM-Boxer engine preview and reserve factors

- Engine edits immediately redraw the beam, CG, mounts and optional aerodynamic tube on the generated wing, including with Live mesh enabled. Creating the FEM, writing the reference deck and starting an analysis reuse the wing grid for engine-only changes.
- An open RF map and its **Only RF < 1** filter now persist through successive property edits even with Auto Reserve Factors off. Boxer displays the last accepted colors while the next estimate is computed from the last solved internal loads. A new FE solution is still needed to verify load redistribution.

### JFEM-Boxer loads, import and solver diagnostics

- **Utils / Global Loads** can mark the closest point on the resultant's line of action to the moment reference. It shows the coordinates and the remaining free moment for the selected load case and load families. The Study retains this option.
- Beam-section meshing now refines missing boundary edges before returning a mesh. This restores import of decks with thin or unusual library sections. The reader also handles UTF-8 byte order marks in nested INCLUDE files, distinguishes Nastran and Abaqus `.inp` files by content and preserves a manual format selection.
- Fixed missing ForwardDiff and timing dependencies during source-only solver startup. Added regressions for running SOL103 first and repeating it after SOL101 without relying on a custom sysimage.
- The live and downloaded solver logs now cover queueing, startup, first-use compilation, modal milestones and output verification. They preserve worker diagnostics across reused sessions and report failed stages, timeouts, process exits, exceptions and result-reading failures.

### Shared Julia installation

- Setup, application launchers and Boxer workers accept Julia 1.13.0 and newer, including every 1.13 patch. Workers use the application's Julia version and check the selected manifest. Shared images still require a matching runtime receipt.
- Shared setup retries transient connection and server failures over HTTP/1.1. When the default public server fails, setup checks official regional servers and carries the working connection through verification. Explicit package servers, direct mode and offline mode are respected.
- Complete caches work without fetching a registry. Rerunning setup or using the existing opt-in automatic installation also repairs missing native artifacts after an interrupted download.
- Boxer now summarizes missing packages and points to the root setup command when package installation is incomplete.
- Setup can now build a compact shared image with 10 GiB available. Full training retains its 16 GiB threshold. Compatible images are reused, and custom training cases continue to request the full build.
- The installer checks Windows commit headroom and Linux container memory limits, logs build measurements, and keeps normal Julia loading available on low-memory machines.
- Compact setup builds the solver and web libraries first, then prepares and verifies Boxer's package cache against that image.
- JFEM now loads AlgebraicMultigrid when the iterative solver needs it, reducing startup and compact image compilation work for direct solves.
- The iterative preconditioner now receives the sparse matrix format expected by AlgebraicMultigrid, including for symmetric matrices stored as one triangle.

### JFEM-Boxer Global Loads

- Renamed Utils / Global Forces to Global Loads. Choose force, moment, both or neither for each global axis independently of the resultant arrows. Signed component labels and selections are saved with the Study.
- The diagrams offer transverse shear magnitude, light mode and standalone SVG export for a single diagram or all three. Exports follow the current case, load type, axis, components and colors.
- Inspect all supported static mechanical loads or select an individual card type for each imported load case. The totals and per-type table use a common editable moment reference at the FE origin by default.
- Added applied force and moment vectors for FORCE, MOMENT, their GRID-defined variants, GRID SLOAD, PLOAD1, PLOAD4 LINE, GRAV, ACCEL, ACCEL1 and RFORCE. Inspection leaves analysis inputs unchanged. Warnings identify skipped loads and native analysis limitations.
- Plot cumulative force, bending and signed torsion along a user-defined axis and export the station data to CSV. The default axis starts at (0, 0, 0) and points along (0, 1, 0).
- PLOAD, PLOAD2 and surface PLOAD4 retain their independent contours, net element forces and parallel pressure sections. Pressure, applied loads and resultants have separate arrows, labels and scales. Study settings persist across sessions.

### Shell elements

- CQUADR now respects the selected backend. The default uses the projected shell formulation, while explicit TACS uses its four-node shell residual. Adding a CQUADR no longer switches an entire model to TACS.
- Straight-sided CTRIA6 and bilinear CQUAD8 panels with centred midside nodes now use quadratic stiffness and initial-stress operators for supported sections. This includes warped and tapered CQUAD8 panels and laminated sections with bending-extension coupling. Unsupported geometries keep the subtriangle fallback.
- CQUAD8 now reads the material orientation after the four corner thickness fields. Straight CTRIA6 uses three-point integration for coupled modal mass on the reference surface.
- The default CQUADR now accounts for edge motion from drilling rotations, panel warp, the laminate reference direction and variation of membrane forces across the element. Consistent inertia and distributed loads include the associated rotational work.
- CQUADR uses a clamped strip for differential bending and resolves initial-stress work along both natural tangents and both diagonals. Higher in-plane buckling modes on coarse skew panels remain sensitive to the formulation.

### Beam torsion and solid elements

- The finite-element beam section mesh now samples the warping field inside thin free ends of open sections. The added points respect the minimum angle at the adjoining sides. The legacy section equations are unchanged.
- The eight-node solid with reduced shear now uses six enhanced normal strain modes. Mixed terms couple transverse contraction using the local axis lengths. Stiffness, stress recovery and prestress use the same condensed field. Local stresses in skewed or distorted elements can change.

### C-212 tutorial

- Updated the [JFEM-Boxer tutorial](Reference_documentation/06_JFEM-Boxer/Tutorials/JFEM_Boxer_CASA_212_Tutorial_2026-12-14_v1.1.pdf) to v1.1. It compares both C-212 maneuvers with and without an engine vortex lattice, explains the bundled Study’s local skin edit and adds examples of internal spars and adjoint sizing.

### Linear elastic benchmarks

- Added the nine NAFEMS tests covered by the 2018 ESRD guide under [validation/NAFEMS](validation/NAFEMS/README.md). The 33 recorded SOL 101 runs include three mesh levels and alternative solid models for LE7 and LE8. Each case includes its input, native results, signed comparison, provenance and illustrated case card.
- The public validation runner now supports centroid stress observations. Use `--family nafems` for the nine primary cases and add `--include-supplemental` for all 33 runs. The report retains the four supplementary results outside the 5% project band.

### JFEM-Boxer engine aerodynamics

- A positive **Aerodynamic diameter (m)** adds an open, eight-sided engine tube to the wing vortex lattice. The tube uses the existing engine length and the diameter across opposite corners. Zero preserves the previous aerodynamic model.
- The full-wing study reports forces and moments for each engine. FEM vortex-lattice cases apply them at the engine CG, with thrust and inertia kept separate. Load plots include the concentrated tube loads.

### Solver performance

- SOL103 tries a smaller Lanczos block for large, restrained models requesting up to six low modes. It checks modal separation, residuals and inertia counts before accepting the result. An explicit `JFEM_SOL103_BLOCK_SIZE` takes precedence.
- SOL101 recovers large, ordinary shell result sets in parallel and preserves element order. Set `JFEM_THREADED_SHELL_RECOVERY=false` for serial recovery. Grouped warped-shell sizing shares one adjoint setup across compatible constraints.
- SOL106 obtains the formal membrane energy, force and tangent together by differentiating the translational degrees of freedom.
- Boxer reuses Fourier integrals and plate matrices during reserve-factor evaluation. Free-wake calculations process receiver columns together and reuse sparse assembly buffers.

### Applications and installation

- Boxer accepts a blank **Stringers to turn into spars** field when no internal spars are needed.
- The bundled C-212 example opens in Load Study with the current notes and view settings. The model parameters and 4 mm local skin edit are unchanged.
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
