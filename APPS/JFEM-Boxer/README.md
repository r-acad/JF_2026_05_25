> **Before first launch:** run `setup.cmd` (Windows), `bash setup.sh` (Linux), or `bash setup.command` (macOS) at the repository root. This installs shared packages and automatically reuses/builds an image when resources permit. Low memory or an image-build failure selects ordinary Julia loading with the same app features.

# JFEM-Boxer

Read the [illustrated Boxer user guide](../../Reference_documentation/00_Getting_Started/jfem_2026_fgen_user_guide.pdf), the [reserve-factor calculation methods](../../Reference_documentation/06_JFEM-Boxer/Structures/JFEM_Boxer_Reserve_Factor_Methods_2026-12-08_v1.1.pdf), or the [RF adjoint sensitivities and minimum-mass sizing guide](../../Reference_documentation/06_JFEM-Boxer/Structures/JFEM_Boxer_RF_Adjoint_Sensitivities_and_Mass_Optimization_2026-12-08_v1.0.pdf).

This folder (`APPS/JFEM-Boxer`) is the authoritative application source.
Develop and run Boxer here, using the repository root Julia project and optional shared
sysimage. Launch from `Windows/JFEM-Boxer.cmd`, `Linux/JFEM-Boxer.sh` or
`Mac/JFEM-Boxer.command`. No separate generator checkout or source synchronization is required.

JFEM-Boxer is the finite-element generator and browser interface included
with OpenJFEM. It generates shell/bar lifting surfaces, aerodynamic lattices and
load cases, writes REFERENCE decks, launches the solver in this repository and
displays structural results and property sensitivities.

Open the [CASA C-212 course Study](examples/CASA_212/CASA_212.wingfem.json) through **Project > Open**. It contains the wing, structural properties and two maneuver cases used in the workshop. Create the FEM and run the analyses locally.

The current example adds six lateral stays to the movable fittings of the
flaps and aileron. Each rigid RBE2 constrains the three translations at a
fitting relative to a cap on the same movable surface. The hinge axis remains
free to rotate. These ideal ties add no mass or compliance. To reproduce
the earlier workshop configuration, disable the six movable-side stays
(`movable_lateral_stay`) in a separate Study and keep the box-side stays.
Previously saved Studies retain their settings.

The [Python sizing example](../../utils/python_client/README.md) demonstrates
repeated property updates through a warm JFEM process.
The solver log names the active numerical stage and reports elapsed time,
modal extraction work, convergence and verification. Quiet native calls produce
periodic activity notices. After a solver source change, setup or first use may
compile Julia methods; the running solver worker retains them for later cases.
For normal-mode runs with binary and JSON output, keep the `.jfem` file beside
its `.BUCKLING.JSON` metadata when moving results. Boxer reads the mode vectors
directly from that binary instead of storing a duplicate in JSON. JSON-only
exports remain self-contained.
The [illustrated RF methods report](../../Reference_documentation/06_JFEM-Boxer/Structures/JFEM_Boxer_Reserve_Factor_Methods_2026-12-08_v1.0.pdf)
explains internal-load recovery, strength and buckling calculations, load
policy, mathematical assumptions and worked examples.

Starting a new Study offers **Save**, **Don't save** and **Cancel** when the
current definition has unsaved changes. Cancelling or failing a save keeps
the current Study open. Aerodynamic analysis settings, controls and sweep
definitions count as Study edits and turn the Project status orange; camera
and display preferences keep their existing separate status.

Real-valued numeric edits use at most three decimal places and five significant
figures. Engineering notation keeps small dimensions, section inertias and
stiffnesses usable: for example, `70.85e-3` m and `100e-6` m⁴. The limit applies
when an edit is committed, including an active field when saving a Study.
Imported coordinate datasets, such as airfoil coordinates and mesh arrays,
and computed result arrays retain their source precision; entity identifiers
remain exact. Coordinate labels and committed edits for eta, x/c and z/c use at
most four significant figures, with simple decimals such as `0.337` rather than
`337e-3`. Untouched loaded and snapped station values retain their exact stored
precision despite their shorter display. Other untouched loaded numeric values
are not quantized by the edit policy. Numeric arrows
retain the field's configured increment, including valid values between those
increments.

New shell minimum gauges are **1.5 mm** for the main-box and leading-edge
skins, spar/rib webs, movable-surface shells and attachment ribs. Shell-stringer
flange/web thicknesses and aerodynamic shell export use the same default.
In **Properties / Mass**, non-structural shell densities use kg/m²
and bar densities use kg/m. **Movable shells** covers the movable skins, webs,
ribs and hinge lugs; its added mass and inertia are included in the generated
model and maneuver body loads.

The 3D viewport draws crisp mesh edges with a consistent screen width in solid
and translucent views. Antialiasing smooths their boundaries without reducing
them to faint hairlines on high-DPI displays. Edges retain depth testing, model
colors, picking and deformation; hidden lines do not show through solid parts.
WebGPU remains preferred, with WebGL as fallback.

The authored wing loft, airfoil sections and movable-surface preview update
after valid geometric edits independently of FEM generation. A short geometry
status distinguishes the current preview from retained FE geometry/results.
Incomplete FE material, property or load fields do not block loft editing.
Invalid geometric drafts retain the last valid preview with a message.

Opening a saved Study restores its definition, images and view without
generating a FEM or repeating full geometry and load-case checks. Basic file
and parameter checks remain; full physical checks run when creating the FEM
or starting analysis. The welcome message disappears when the Study is loaded,
even before its geometry preview or FEM is ready.

**Live mesh** controls FEM generation only. Its saved preference is restored
without generating a FEM during loading; with it enabled, subsequent valid
edits update the FEM. With it off, edits retain the last generated nodes,
elements, loads and results. Press **Create FEM** when ready. Explicit
deck-writing/analysis actions still prepare the model they require. Imported
decks and archived results retain their source geometry. The live preview adds
no stiffness, masses or FE connectivity.

Movable-surface meshing adds spanwise FE rows when needed so that each spanwise
element edge is no longer than the shortest local structural control chord it
spans (front spar to control edge). The check uses actual 3D distances, including
sweep, twist and oblique attachment ribs. Requested refinement can make the mesh
finer; physical ribs, attachment planes and geometry anchors stay fixed. Recreate
existing movable FEMs to apply this limit, then rerun their analyses.

Main-box and leading-edge meshing distributes optional spanwise divisions
between physical ribs and loft stations. A local spar or stringer kink splits
only the affected shell edges instead of adding a narrow strip across the wing.
Connected skins, webs and caps share the inserted nodes. The mesh retains
physical rib and kink positions, including closely spaced ones.
At a tilted rib, a panel cut on one edge can use a quad and a triangle. Matching
cuts on opposite edges can use two quads sharing the crease. Smooth vertical-shift
stations still control the loft and its span rows without adding local triangles.

In **Structure / Ribs**, crosses mark the front and rear spar perturbation
points. Every displayed rib is labeled R1, R2, etc.; masters also show their M number.
Labels overlay the midpoint of their rib segment and follow its direction,
remaining attached when the drawing is resized or zoomed.
**Rib to align** lists intermediate masters only. Secondary ribs follow their
masters, and root/final closures are fixed. Select a master and a spar point:
**Snap rib** turns orange when ready. A successful snap turns the button and
aligned master green. The master remains linked to that point: editing its eta
or offset, inserting other points, or reordering the point table moves the rib
to maintain alignment. Stable point identities and links are saved in Studies
and TOML, and green linked ribs remain green after reloading. Deleting the
target releases the link and retains the rib's last position. **Unlink** does
the same explicitly; a manual rib drag also releases the link. The linked rear
eta is read-only and calculated from the target and chosen direction.
For an angled rib, alignment uses its intersection with the selected spar;
the rib datum eta can therefore differ from the spar point eta. Review the
result and regenerate the FEM after adjusting these physical boundaries.

**Structure / Ribs** provides a global **Default rib normal reference**. **Vertical**
contains BASIC Z and the selected plan-view direction. **Normal to chords
plane** uses a horizontal sheet rotated about BASIC X by **Chords plane
inclination**, default 0 degrees. A positive angle raises the outboard side;
enter the wing dihedral to align ribs with straight inclined covers.
**Normal to local midplane** uses the tangent to the average upper/lower cover
surface at the rear-spar datum, including camber, twist, dihedral and vertical
shift. This lets ribs follow a curved or shifted loft. Each intermediate master
can inherit the global reference or override its plane and inclination.
The datum passes through the rear-spar mid-surface;
upper and lower spar intersections can therefore have different span locations.
Secondary plane tilt blends between adjacent masters. This formulation changes
oblique rib intersections and matched-case body forces; older results are
marked historical until the FEM is recreated and analysis rerun. Root and final closures
retain their fixed vertical planes. Skin, spar and rib meshes share the actual
intersection nodes. The 2D drawing remains a reference plan; create the FEM to
inspect the resulting 3D planes. Excessive angles or crossed intersections are
reported as geometry errors.

New Studies use a fuel **Fill efficiency factor** of **0.9**. Existing saved
values remain unchanged. Category fields such as critical load case, failure
mode and property ID use distinct discrete colors, with matching legend swatches;
they do not interpolate a numerical color scale between IDs.

Poorly shaped but valid shells remain visible in the generated FEM. Open
**Review mesh** in the top bar to see affected components and rib bays, element
IDs, measured angles/edge ratios, and a deduplicated list of suggested edits.
The editor buttons take you to the relevant geometry form without changing
values. For example, align a near-rib spar point with the rib if they should
coincide, or separate those features and refine the long element direction.
Quality warnings allow inspection, deck export and analysis; they are not a
mesh-convergence assessment or a guarantee of solution accuracy.

The shape guidance is an edge ratio no greater than 15 and corners between
10 and 170 degrees. Collapsed, inverted or inconsistent geometry still stops
generation with a corrective message. The last valid mesh remains visible,
marked out of date. Opening such a Study loads its parameters and reference
images for correction without retaining another Study's results. Geometry
points are never silently moved to satisfy quality guidance.

The forms follow the modelling workflow: **Geometry** and **Structure** define
the lifting surface; **Materials**, **Properties** and **Constraints** define
its FE model; **Loads → Cases** defines the conditions to solve. Shared VLM
settings and load plots are in the same Loads menu. The independent full-wing
solver has its own top-level **Aerodynamics** tab next to **Loads**.
**Analysis → FE Analysis**
shows the controls relevant to the selected solution. Results-file and deck
export settings are expandable below the solution controls; file commands
remain in **Project**.

**Model > Engines** defines engines attached to the generated wing. Click
**Add engine**, then choose the engine from the selector to edit its name,
enabled state, center of gravity in BASIC X/Y/Z metres, mass in kg and full
beam length in metres. Edit its elastic moduli E and G (GPa), area A (m²),
bending moments of area I1/I2 and torsional constant J (m⁴). I1 is about BASIC Z
(bending in XY); I2 is about BASIC Y (bending in XZ). Initial stiffness
values are illustrative and should be replaced with the intended equivalent
engine section. The beam is centered at the CG and aligned with BASIC X
(flight direction). A new engine is attached automatically: both attachment
ribs are set to **Automatic**, which is the rib in line with the engine, that
is, the interior physical rib whose front-spar point is nearest the engine's
BASIC Y. The choice follows the engine when its Y position or the rib layout
changes, and after Create FEM the list names the rib in use. To attach
elsewhere, select a numbered rib for the front mount, and a numbered rib and
local airfoil x/c for the aft mount. In a Study file Automatic is rib number 0,
and it is also what an engine gets when its attachment ribs are left out.
Both mounts may use the same rib. The selectors follow the current draft rib layout even before
creating FEM. If no valid catalog is available, enter the physical rib number
directly and correct the layout before generating the model. Definitions are
saved with the Study.

On a generated wing, editing only the engines immediately previews the CG,
beam, attachment lines and optional aerodynamic tube on the existing mesh.
This also works with **Live mesh** on. **Create FEM**, writing the reference
deck or running the analysis updates the engine elements, masses and loads
using the same wing grid. Changes to wing geometry still require a new mesh.
The preview leaves the previous analysis unchanged.

The front RBE3 connects the **beam midpoint / CG** directly to the
**upper front-spar-cap** nodes at the immediately adjacent physical ribs,
one inboard and one outboard of the front attachment rib. Intermediate mesh
nodes and the nominal cap node are excluded.
The aft RBE3 connects the **aft beam end** to the corresponding two
**lower front-spar-cap** stations around the aft attachment rib, plus a
patch of one, three or five lower nodes on that rib. The nearest node to the
requested x/c is always included. Inspect shows the requested and actual x/c.
A target outside the box snaps to the nearest boundary node.

**Aft cap length (m)** sets the full length of each of the two lower cap
contacts along BASIC Y. Zero retains point contact at the adjacent ribs.
For example, 0.20 spans 100 mm inboard and outboard of each centre. Each
contact must fit between the ribs on either side of its centre, so this
option needs at least two physical ribs on each side of the aft attachment rib.
It works with rigid and elastic mounts. Editing the length updates the engine
preview on the existing mesh.

Boxer integrates linear bar shape functions over the contact interval.
The endpoints of any partially covered bar participate even when a GRID
lies outside the interval. Each cap contact and the central lower rib patch
contribute one unit of RBE3 weight. An RBE3 also transfers moments, so
individual force fractions can differ from these interpolation weights.
Use the actual fitting dimensions and compare several meshes when assessing
local stresses. The contact length adds no fitting material or stiffness.

Inspect the aft RBE3 for its **inboard and outboard pad variance ratios**.
Each compares the spread of the supporting node weights along BASIC Y
with the variance of a uniform contact of length L, equal to L²/12.
A ratio of 1.15 means the nodal variance is 15% above the continuous
value. Refine both sides of that contact and check how the stresses change.
This ratio measures spatial resolution only.

This is a **flexible beam with concentrated engine mass**: one CONM2 at the CG carries the mass
and uniform slender-beam inertia, `Iyy = Izz = mass * length² / 12`, `Ixx = 0`.
Two elastic CBAR segments join the CG to the beam ends. Their zero-density
material avoids duplicating the CG mass. The CG and aft end connect to the
wing RBE3s directly for rigid mounts or through six-direction CBUSH elements
for elastic mounts. The forward beam end is free. There are no
intermediate rigid mounting arms. RBE3s use cap-node translations; collinear
or nearly collinear patches also use the cap rotation needed to recover
rotation about the cap line without adding other attachment nodes.
The attachment idealisation adds no pylon material mass or flexible pylon
shells. Beam cylinder radius is only a display
size; engine beams are red. Use Inspect → RBE3 elements to pick either engine
attachment, or inspect by element ID. Engine mass is
included in modal analysis even when acceleration loads are disabled. In
Loads, **Include structural inertia** applies the case's signed acceleration
and load multiplier to each engine CG. Weight summaries and load plots show
the engine contribution separately; bay mass aggregation does not duplicate
or relocate the engine mass.

Set **Aerodynamic diameter (m)** under **Model > Engines** to include the
engine in the vortex-lattice solution. The default **0** leaves it out of
the aerodynamic mesh. A positive value gives the distance between opposite
corners of a regular octagon. Eight flat faces run along BASIC X between
the beam endpoints. Each face uses the case's chordwise panel count along
the engine length. Both ends are open. Keep the tube clear of the wing,
other tubes and the symmetry plane.

The wing and tubes share one flow solution. The full-wing study mirrors each
engine across the wing root and reports forces and moments at each engine CG
in **Coefficients**. Overall coefficients use the usual wing references.
Spanwise lift distributions and quarter-chord arrows describe the wing alone.
For FEM load cases, choose **Vortex lattice** and use **Create FEM** or run
the analysis after an engine edit. The aerodynamic resultant and its moment about the CG act at
the existing engine center node. The same load multiplier applies to the
wing and tube. Prescribed lift distributions leave the tube unloaded.

This is an inviscid thin-sheet model. It excludes inlet suction, jet flow,
propeller slipstream and viscous drag. Enter thrust separately.

When engines are defined, **Loads > Cases > Engine thrust** provides a signed
force in **N for each engine**, separately for each load case. Positive thrust
acts forward along **BASIC -X** at the engine CG; negative thrust acts aft.
The case's **Load multiplier** scales it once. Thrust is independent of
**Include structural inertia**, so an engine can apply thrust with inertia
loads switched off. Disabled engines retain their inputs but apply no thrust.
Engine mass is unchanged by the thrust setting.

An additional case without its own thrust schedule inherits the complete
schedule from case 1. Editing an engine creates a separate schedule for that
case; **Use case 1 thrust** restores inheritance. Engines omitted from an
explicit schedule have zero thrust, and an explicit empty schedule means all
engines are off. Engine renames update the assignments; removing an engine
removes its thrust assignments with a notification.

SOL101 and SOL106 apply thrust as a fixed BASIC-direction force. SOL105
includes it in the static preload, which is scaled by the buckling factor
along with the other preload forces. SOL103 normal modes does not use applied
forces. Regenerate the FEM and rerun the analysis after changing thrust.
The load-routing log lists each engine's input thrust, multiplier and applied
CG force. Load plots include engine thrust and inertia in the engine curve.

**Loads > Cases > Distribution** includes **Schrenk (ellipse + chord)** for
prescribed lift. It averages an equal-area elliptical distribution and the actual
planform chord distribution, including edge perturbations. Both are normalized
to the prescribed semi-span lift before the load multiplier is applied. This is
a preliminary load approximation for untwisted wings, not a twist-sensitive VLM
solution. See [Schrenk, NACA-TM-948](https://ntrs.nasa.gov/citations/19930094469).

**Loads > Potato** plots one point per selected case in three root-load diagrams:
bending moment versus torque, shear force versus bending moment, and shear force
versus torque. Bending is vertical in the first plot; shear is vertical in the
other two. The quantities are the signed applied root resultants, including the
load multiplier and enabled inertia/engine loads: BASIC X bending moment, BASIC Y
torque and BASIC Z shear. They use the same root reference as Load plots; they
are applied-load diagrams, rather than recovered support-reaction diagrams.
All cases are initially selected. Use the colored case legend, **Select all** or
**Clear** to choose cases, and **Point labels** to show case names or numerical
horizontal/vertical values. Selection and labels are saved with the Study.
Create the FEM after changing load definitions to refresh the plotted values.

The top-level **Aerodynamics** tab is an independent full-wing VLM workspace.
It opens maximized, with **Restore** available in the pane header. It reads Planform,
Airfoils, Loft and geometric Movable surfaces; it requires no FE model,
structural properties, supports, load cases or mesh generation. Both halves of
the symmetric wing geometry are solved explicitly, allowing asymmetric flow
and control commands. Imported FE decks do not supply a wing loft.

The 3D view fills the available workspace. **Analysis setup**, **Display**,
**Coefficients**, **Derivatives**, **Distributions**, **Sweep plots** and
**Exports** open forms in a pane to the left of the 3D render, like the FEM
workspace. The pane and canvas sit alongside each other; scrolling the form
never scrolls the canvas away. Analysis setup opens when creating or opening a
Study. Use the form's **Maximize** button for more room
and **Restore** to return it to the left pane. Click the same form button again,
or **Close**, to recover the full 3D view. **Esc** within a maximized form restores
it; otherwise it closes the pane. Case
selection and mesh/run actions remain accessible above the canvas. The detached
browser tab uses the same layout and controls.
The main workspace uses one **Aerodynamics** header, with its information
button immediately beside it, leaving more height for the canvas and forms.

The aerodynamic frame conventions follow De Marco and Coiro, *Elementi di
Dinamica e simulazione di volo*, Quaderno 1, *Terne di riferimento* (2017.a),
sections 1.7-1.13, especially Fig. 1.16, Fig. 1.22, Fig. 1.26 and Eq. (1.15).
The source reference remains private; it is not redistributed with Boxer.

| Frame | Axes and role |
| --- | --- |
| Construction C / BASIC | X aft, Y right, Z up; geometric coordinates, FE forces, dimensional panel/resultant forces and cross-product moments. |
| Body B | X forward, Y right, Z down; p/q/r and signed body CX/CY/CZ. |
| Aerodynamic A | X along the projection of aircraft velocity into the body symmetry plane; Y equals body Y; Z lies in the symmetry plane and points down. Follows current alpha. |
| Wind W' | X along aircraft air-relative velocity, Z equals A's Z; Y completes the frame. This is the solver's `wind` result key. |
| Stability S | A body-fixed frame aligned at the selected **Stability reference alpha0 (deg)**, held fixed through sweeps and derivative stencils. Default alpha0 is zero; set it to the desired reference/trim alpha. |

The document distinguishes W-prime from its **trajectory wind W**, whose
lateral axis is horizontal and whose vertical plane follows the Earth-relative
trajectory. Boxer does not compute that W frame: Earth attitude/trajectory and
ambient wind are not defined by this wing-only analysis. Its American wind
frame is named explicitly to avoid conflating the two.

The construction-to-body vector conversion is `Q = diag(-1, 1, -1)`.
For column vectors in C, define

```text
R_alpha = [ cos(alpha)  0  sin(alpha)
             0         1  0
            -sin(alpha) 0  cos(alpha) ]
R_beta  = [ cos(beta) -sin(beta) 0
            sin(beta)  cos(beta) 0
             0          0       1 ]
B = Q * C
A = Q * R_alpha * C
W-prime = Q * R_beta * R_alpha * C
S = Q * R_alpha0 * C
```

Forces and moments are rotated as **dimensional vectors before normalization**.
This ordering matters at nonzero sideslip and when span and MAC differ. In
B/A/S, `coefficients[frame].force` holds signed `[CX, CY, CZ]`. In W-prime,
`force` retains conventional positive `[CDi_near, CY, CL]`; its actual signed
components are `[-CDi_near, CY, -CL]`. Every frame additionally exports
`force_components`, dimensional `force_N`, dimensional `moment_Nm` and its
frame name. Moment coefficients always refer to the displayed frame axes and
use `q*S*[b, MAC, b]`. Panel `force_wind_N` contains signed W-prime components;
`wind_loads_N` separately contains positive drag/right-side/lift load entries.

Incidence is referenced to **-X_C** (`mu_x = 0`), not to a twisted root chord;
local loft twist remains geometric. Positive alpha puts aircraft velocity below
body X; positive beta means relative wind arriving from the pilot's right.
The upstream arrow shows incoming **-V**, opposite aircraft velocity V. Its
angle arcs use the equally reversed reference **-X_B**, giving the same alpha
and beta. **Reference axes frame** highlights B, C, A, Wind W' or S in the viewer.
All five frames are drawn together. Expand **Axes: show/hide each direction**
to independently toggle each of the 15 X/Y/Z arrows. The right and left wings
are labelled; +Y_B points to the right wing. The aerodynamic scene uses the
same right-handed rendering convention as the structural scene.
Axes are parallel to the book's frames but translated to the selected
moment/body-rate reference. Enter the actual CG to obtain moments/rates about
G; a wing-only model cannot infer the aircraft CG. Body rates are angular
velocity components, not Euler-angle time derivatives. Positive p rolls right
wing down, q pitches nose up and r yaws nose right.

European command signs follow Fig. 1.26 and pp. 28-29: a conventional
horizontal elevator/flap moves trailing-edge down for a positive command;
a positive paired aileron command moves right down/left up, normally giving a
negative roll increment. A positive rudder command moves the trailing edge
left on **both** physical fins, normally giving negative yaw for an aft fin.
The aerodynamic adapter accounts for mirrored hinge orientation. Rudders
require a hinge with a vertical component; use Other for nonconventional
surfaces. Aerodynamic commands are distinct from authored geometric hinge
rotation angles. Review old rudder studies and rerun after this correction.

1. Set alpha, beta, true airspeed in m/s, and roll/pitch/yaw rates in deg/s.
   Choose ISA 1976 with geometric altitude, or manual density and sound speed.
   Positive beta has freestream velocity towards BASIC -Y. Rate signs are
   positive roll right wing down, pitch nose up and yaw nose right. This is a
   quasi-steady snapshot, rather than an unsteady maneuver or wake simulation.
2. Review the moment/body-rate reference in BASIC metres. Blank coordinates
   follow the root quarter-chord point; actual coordinates appear with results.
3. Set base chord and semispan counts, uniform/cosine spacing, and minimum
   control chord resolution. Geometry and control boundaries are retained.
   Control zones receive 25% more chordwise cells than the base zoning,
   rounded up with at least one extra cell. Span rows still refine as needed
   to preserve the panel aspect limit. **Geometry refinement limits** set maximum
   strip twist, panel warp and normal error. Requested counts are minima because
   geometric refinement can add panels. There is no application-imposed panel
   budget or hard full-wing panel ceiling; old saved `max_panels` values are
   accepted for compatibility and ignored.
   Chordwise **Cosine** uses the exact distribution
   `x/c = (1 - cos(pi*t))/2` in each fixed/control chord zone. Span rows follow
   3D arc length, retain exact loft slope breaks and grade near tips/bends.
   Cosine span spacing also concentrates rows at both ends of each geometric
   patch, including control ends and winglet transitions. This uses bounded
   cosine grading to retain finite edge cells; uniform chord grids use gentler
   grading so their lower aspect limit remains achievable. With uniform chord
   spacing, extra control cells also refine adjacent chord zones so incompatible
   cell widths cannot cause repeated span subdivision.
   Every panel must satisfy physical **3D span/chord <= 1.5**, checked using
   the longest span edge and shortest chord edge. Uniform chord spacing also
   enforces the lower bound **0.7** using the shortest span/longest chord edge.
   With true cosine spacing, **0.7 is advisory**: its very small edge cells and
   wide central cells cannot both meet that lower bound in a tensor lattice.
   Neighboring fixed-wing patches share chordwise mesh lines, including where
   a control starts or ends. These lines follow the authored control cuts and
   bridge inactive gaps, so different local cosine grids cannot leave cracks
   or overlaps in the fixed wing. Shared subdivisions remain consistent when
   control derivatives regenerate the geometry. The underlying vortex vertices
   are also joined at these interfaces: a shorter sheet's physical trailing
   edge takes precedence over its neighbor's quarter-cell offset, while the
   physical panels and collocation points stay unchanged.
   Physical gaps use separate fixed/control sheets; a continuous sealed hinge
   remains one sheet. Refinement continues until the quality criteria are met;
   invalid or nonconverging geometry still produces a diagnostic. Actual ratio
   extrema appear in the summary and per-panel bounds in JSON/panel CSV.
4. Geometric controls appear automatically with **Geometry kinematics** selected.
   This uses the geometry's authored deflection, full 3D hinge endpoints and
   height offsets, plus airfoil camber, twist and loft; both halves match the
   geometry preview. Before analysis, Boxer checks the deflected lifting sheets
   for intersections. An invalid mesh remains available for inspection with a
   closable geometry warning; analysis stops before the aerodynamic solve and
   identifies the intersecting surfaces. Correct the interference before
   changing wake iteration settings.
   **Inboard material clearance (m)** and **Outboard material clearance (m)**
   shorten the moving material within its original cutout. Their default is
   zero. The authored Start/End eta values continue to define the fixed-wing
   cutout, spar interpolation and hinge endpoints. The same material extent
   is used by the 2D/3D previews, control FE shells and aerodynamic mesh.
   Existing attachment stations are preserved; an attachment left outside the
   remaining material produces a diagnostic instead of moving to another rib.
   Change geometry parameters to edit the motion. Choose
   **Analysis override** to enter European aerodynamic commands with symmetric,
   antisymmetric or independent pairing (ailerons default to antisymmetric).
   Turning a control off analyzes zero motion without editing geometry/FE inputs.
   Sweeping a control explicitly uses the analysis override convention.
5. **Compute derivatives** is off initially. Enable it when stability or
   control derivatives are needed; existing Studies retain their explicit
   choice. It adds finite-difference evaluations for every condition. The
   work estimate beside **Exports** shows the number of conditions and
   the upper bound on extra evaluations; mesh previews skip derivatives.
6. **Preview VLM mesh** builds only the full-wing camber lattice. **Run
   aerodynamics** solves a single condition or a Cartesian sweep of the selected
   variables: alpha, beta, rates, speed, altitude or control commands. Enter
   **Start**, **End** and **Step** for each variable; use a negative Step for a
   decreasing range. If Step does not divide the range exactly, include the
   first point beyond End: 0 to 10 by 3 gives 0, 3, 6, 9, 12. Existing saved
   count-based sweeps retain their original values. There is no application-imposed condition
   count or retained-panel budget. Each sweep variable must be unique.

Derivative-enabled sweeps display a warning with the estimated extra work before
starting. Choose **Cancel**, **Disable derivatives and run**, or **Run with
derivatives**. Disabling the option also marks the Study as changed. Preview
does not compute derivatives. Run, Preview and the separate-tab controls share
the Aerodynamics header beside its help button.

The aerodynamic process stays running between previews and analyses, retaining
compiled Julia methods. The first request after installation or a source change
can still compile; subsequent requests reuse the running process. Cancellation,
worker failure or source changes replace it. The shared verified sysimage is
used when current. Tables and plots are built when their panes are opened.
Full solved panel data remain available for contours, comparisons and exports.

**Wake calculation** adds a computed **Relaxed free wake** option alongside
**Straight wake**. Selecting it selects and locks **Incompressible** flow.
**Run aerodynamics** alternates a circulation-coupled boundary solve and
under-relaxed wake-shape updates until the residual reaches the requested
**Wake convergence tolerance**. Each wake strip carries the current trailing
edge circulation; the curved wake changes the loads, rather than being a
display-only sketch. **Wake iteration method** defaults to safeguarded Anderson
acceleration; **Plain under-relaxation** remains available for comparison.
Acceleration uses recent shape residuals and bounds each update. Invalid or
poor trial steps are halved and retried down to numerical coordinate resolution.
Accepted shortened steps retain their valid history. A fallback to the plain
or local midpoint-defect direction restarts that history. An already valid
unchanged shape receives a circulation-confirmation iteration. The requested
relaxation factor and physical convergence tolerance remain in use. The method
follows the fixed-point approach of
[Walker and Ni (2011)](https://doi.org/10.1137/10078356X).
Each sweep condition converges independently. Preview
shows the initial straight wake and explicitly labels it as unsolved.

Set **Computed wake length (spans)**, **Wake rows**, **Maximum wake iterations**,
**Wake relaxation factor** and **Vortex core radius / MAC**. These affect the
calculation; the display-length control only clips visible curves. Defaults
are 3 spans, 16 rows, 100 iterations, relaxation 0.25, core 0.02 MAC and residual
tolerance 0.002. **Use smoother starting wake** selects 0.5 span, 16 rows,
300 iterations, relaxation 0.1, core 0.12 MAC and Anderson acceleration at
tolerance 0.002. These are
starting settings, not a conservative-load estimate or a convergence guarantee.
Saved settings are starting values; use the current run's convergence report.
Rerun studies calculated with the former mixed AIC/convection kernels before
comparing their loads with the consistent finite-core formulation.
For a tightly rolled wake, Anderson mode may add stations between the
requested rows and solve the transverse roll-up implicitly. The calculation
retains every original station, the specified wake length and the core
radius. Automatic subdivision is limited to four times the requested row
count. The wake summary gives the actual row count. Frozen derivatives use
the same refined geometry. Each convergence check uses the full coupled
three-dimensional field. Choose plain relaxation to keep the specified grid.

Refine wing mesh, wake length, rows, core and tolerance before using results.
Wake rows, wake vertices and retained sweep results have no application-imposed
size ceiling. Available RAM, GPU/browser capacity and calculation time determine
the practical model size. The VLM solve uses dense influence matrices, so larger
panel counts increase memory and solve cost substantially. Numerical validity,
mesh-quality and the user-selected wake convergence criteria remain enforced.

The progress overlay reports iteration/residual; a green wake summary reports
convergence and actual settings. If a study reaches the iteration limit with a
finite, clearance-checked wake, Boxer shows the last iterate for inspection.
**NOT CONVERGED** means the loads and coefficients are diagnostic only.
The case retains its history and wake geometry, skips derivatives and records
`wake_converged=false` in the coefficient CSV. Check the residual, tolerance
and worst filament before changing the resolution or iteration limit. Invalid
geometry and failed steps still stop the calculation.

The residual is the maximum of segment/velocity
unit-direction difference, displacement scaled by computed wake length,
relative circulation change and the body boundary-equation residual scaled by
airspeed. Shared trailing-edge streamlines remain joined.
Clearance initialization and subsequent updates use the same tolerance when
identifying shared trailing-edge vertices, including vertices that differ only
by floating-point roundoff. Failure messages identify the physical left/right
wing or control surface, the affected filament's eta and its patch's eta range,
alongside the numerical patch, row and residual diagnostics.
The aerodynamic worker uses available Julia threads for independent wake-column
convection. Diagnostics reduce in a fixed order, and results record the Julia
and BLAS thread counts for reproducibility.
The circulation matrix, wake convection and force recovery use the same
Rosenhead finite-segment velocity law with consistent source-edge radii.
Wake filaments use **Vortex core radius / MAC**. Bound edges use a smaller
numerical radius capped by the wake radius, 5% of the nearest incident
collocation-point distance and half the edge length. Shared edges have one
radius, preserving cancellation and avoiding broad smoothing of fine body
panels. The actual bound-radius range is recorded with the wake results.
Force evaluation excludes the host bound segment's self-induction.
Invalid trial updates are reduced and retried while retaining the last valid
wake; a small accepted update alone cannot satisfy the convergence criterion.
The distant continuation is straight and semi-infinite. This is a **steady relaxed wake**, with no
transient history, wake shedding in time or unsteady circulation-force terms.

Relaxed wakes report **Trefftz induced drag** and **inviscid span efficiency**
using the computed terminal cross-section where the wake joins its straight
semi-infinite continuation. The discrete wake-sheet integral uses current
trailing-edge circulation, crossflow induced by all projected wake filaments,
and both spanwise/vertical strip geometry. Its normalization is the same `q S`
as the other coefficients; efficiency is `CL^2 / (pi AR CDi_Trefftz)`, with
full reference area and projected span. Values above one are retained for
nonplanar configurations or finite-resolution results; this is not a viscous
Oswald factor or a total-drag efficiency.

This **terminal-wake estimate** follows computational approach 5 in
[Kroo and Smith, The Computation of Induced Drag with Nonplanar and Deformed
Wakes](https://ntrs.nasa.gov/api/citations/19910014792/downloads/19910014792.pdf),
contained in the 1991 NASA/Stanford report (PDF pp. 7 and 10). It evaluates the
modelled straight far continuation after finite initial roll-up. It does not
claim that the free wake has been resolved to infinity. The Trefftz midpoint
kernel is the classical zero-core sheet kernel; the convection-core setting
influences drag through the computed shape and circulation. Refining wake
length, spacing and core dependence remains necessary.

Tables, coefficient/derivative sweep plots and CSV/HTML/Markdown exports now
include these values. Coefficient reports add a **Trefftz evaluation** table;
JSON includes validity, evaluation method, terminal/earlier-cut geometry
summaries and sensitivity measures. The **terminal-shape relative change**
compares the terminal estimate to a hypothetical straight continuation from
an earlier section, retaining the same circulation. It is a cutoff-shape
sensitivity diagnostic, not an independent wake-length/grid-convergence test
or an accuracy bound. A change above 5% produces a refinement notice. A
near-field/far-field relative difference above 20% is also reported. Both
measures normalize by the larger magnitude of the compared drag estimates.

Collapsed projected loaded strips, coincident midpoint/filament singularities,
and nonpositive/nonfinite loaded-cut estimates leave Trefftz drag/efficiency
unavailable with an explicit reason; solved aerodynamic loads are retained.
Zero loading gives zero induced drag and undefined efficiency. The near-field
induced drag remains a separate value. Wake convergence alone establishes
neither drag accuracy nor independence of its terminal cutoff.

Flight, control, density and geometry input edits **do not regenerate** the
retained aerodynamic model or rerun the solver. The displayed mesh and
loads stay on the completed result snapshot until **Preview VLM mesh**
or **Run aerodynamics** is pressed. The **Alpha/Beta** sliders and number fields
update only the axes, wind vector and angle sectors immediately; the view labels
this as a pending-input preview while retaining the completed contours. Edits
and form layout changes also preserve the camera. Each action has an independent synchronization indicator:

- **Orange**: missing or out of date for the current analysis/geometry inputs.
- **Blue**: that action is running.
- **Green**: its completed output matches the current inputs.

A completed analysis also validates its mesh, making both buttons green. A
mesh preview does not calculate coefficients, so it leaves Run orange.
Display changes such as axes, background, contours or camera do not dirty the
analysis. Cancellation retains earlier completed results. The angle glyphs
use the selected case until alpha/beta are edited; selecting another completed
case or finishing a job returns the glyphs to that case.

The VLM and geometry preview share one rigid control-motion transform about the
actual swept 3D hinge line. The moving camber sheet starts at the control's
front boundary, which may differ from the hinge x/c. Hinge-height offsets and
boundary/hinge differences can produce physical gaps between separate fixed
and control sheets. Strict sheet intersections are reported in the preview and
must be corrected before analysis. Relaxed-wake regularization uses the
source-edge radii described above for all surface interactions.
It remains a thin-sheet inviscid model: no viscous slot flow, gap sealing or
hinge-leakage correction is computed. Deflections are limited to ±45°; large
incidence, deflection or rates produce validity warnings. Prandtl–Glauert
applies through Mach 0.5; incompressible analysis is also available. The model
assumes attached flow and a rigid loft. Wakes are straight or steadily relaxed
as selected in Wake calculation. It does not calculate
stall, viscous/profile drag, shocks or aeroelastic feedback.

The **i** button beside **Aerodynamics** contains the analysis conventions,
navigation help and detached-tab instructions. Progress, completion, error and
stale-result notices float over the upper-right corner of the 3D render without
moving the compact header or form. Each notice has an **×** close button. Closing progress does
not cancel the job; use **Cancel** to stop it. Dismissing an out-of-sync notice
keeps the orange action buttons and stale warnings in exports. Expand the
floating **Analysis details** card for the selected condition's summary and
wake diagnostics. In Flight condition, true airspeed is below Analysis and
beta is below alpha. The axis visibility menu is beside **Alpha / beta angles**.

**Open aerodynamics tab** moves this live workspace into a dedicated browser
tab with a purple wing-and-wind icon, distinct from the main Boxer icon.
The original form becomes gray and inactive. Settings,
visibility, selected results and camera state stay shared; close the detached
tab or click **Return to main tab** to continue in the original form. Both
tab-transfer buttons are gray. Keep the
main Boxer tab open while using it. There is no second independent analysis.

The viewer provides mesh/control coloring, **ΔCp (lower minus upper)**, pressure
difference in Pa, panel force magnitude and BASIC components, circulation and
local speed ratio. These are panel-average pressure jumps across the thin
camber sheet; separate upper/lower absolute pressures are unavailable. Signed
contours use zero-centered automatic limits. Below the color bar, set the
minimum and maximum with sliders or numeric inputs, or choose **Automatic
limits** to restore the data range. Choose the same palettes as the FEM viewer:
Spectrum, Viridis, Inferno, Coolwarm, Grayscale or Signed. Values outside the
chosen limits use the end colors. Each field retains its own manual limits;
the palette and limits are saved with the Study and survive tab transfers.
Color changes update the existing mesh immediately, without remeshing or
running the analysis. SVG exports use the displayed limits and palette;
numerical values and CSV results are unchanged. Enable **Load arrows** and choose
**Arrow magnitude**: **Panel force (N)** shows integrated panel loads;
**Pressure (F/A, Pa)** divides each force vector by that panel's physical area.
Pressure arrows retain exactly the force direction and avoid the dependence of
force-arrow length on panel area. Each condition uses one common length scale
across all VLM surfaces; the longest arrow represents the maximum magnitude
shown in the expandable arrow legend. Every native VLM surface has a distinct,
stable color, independent of the contour palette. The legend identifies its
surface number, side and geometric region. Zero loads and invalid pressure
areas have no arrows. Arrow mode/show-hide changes retain the mesh, camera and
solved data, require no analysis, and save with the Study. SVG exports include
the same arrows, surface colors, units and legend.

Enable a common automatic contour color scale across the sweep. Click a panel to center on its picked surface point and
inspect its values. Centering preserves camera orientation and zoom. Left-drag
rotates both over the model and on the background, using the same camera
controls as the FEM view. Right-drag pans at full cursor speed; Ctrl-left drag
uses the FEM pan gesture. Middle-click centers the nearest panel corner.
For CATIA-style zoom, hold middle and right, release right while keeping
middle held, then drag up/down to zoom in/out; release middle to finish.
Choose **Window zoom**, then drag a
rectangle over the area to enlarge.
The rectangle uses a crosshair and returns to orbit mode after release. Press
**Esc** to cancel. Double-click the empty canvas background to fit the complete
wing, or use **Fit wing**. A double-click starting on the wing centers without
fitting the whole model.
Use the mouse wheel to zoom around the current view center, as in the FEM
view: wheel up zooms in and wheel down zooms out. No modifier key is required.
Canvas wheel events leave the page stationary and do not trigger browser page
zoom. Pinch zoom remains disabled. Top, Side and Isometric views operate
independently of the FE viewer.

For a solved sweep, select **Case A**, enable **Difference A - B**, and choose
**Subtract case B**. Contours and load arrows then show A minus B on case A's
geometry, without rerunning either analysis. Force components are subtracted
in construction C; the force-magnitude contour is the magnitude of that
vector difference. Pressure arrows use `F_A / area_A - F_B / area_B`, which
also handles different panel areas. Scalar pressure, Cp, circulation and speed
ratio contours subtract each case's recorded scalar values. Cp retains each
case's own dynamic-pressure normalization; scalar pressure retains its panel
normal. The subtraction does not create a new aerodynamic solution.

Panels are paired by their surface and grid identities and span/chord stations,
not array order. Corresponding deflected-control panels can be compared on A's
geometry. Different panel counts, topology or adaptive spacing are rejected
with a message rather than interpolated. Tables, spanwise/sweep plots, axes and
wake overlays continue to describe case A. The 3D SVG and panel CSV exports
identify and export the displayed difference; complete JSON and coefficient
reports retain the original solved cases. Turn off **Difference A - B** to
return to a single-case display.

**Reference axes** draws the selected frame (Body B by default), with X red,
Y green and Z blue, at the displayed moment/body-rate reference. **Alpha / beta angles** places
the wind vector and angular dimensions upstream of that origin. The wind
arrow approaches the reference point; the angle glyph has its own upstream
vertex. It shows the freestream direction and angular dimensions with extension rays and arrowed
arcs. Alpha is defined from body X to aircraft velocity projected into the body XZ plane; the incoming-wind glyph reverses both vectors. The incoming-wind beta arc runs from the projected -V to full -V, toward
-Y_C for positive beta; aircraft V has positive +Y_B sideslip.
Translucent sectors fill both angular planes. Each label leader terminates
exactly at its arc midpoint, including after label collision adjustment.
Signed labels update with the selected result case or live alpha/beta input. Zero angles retain their
labels without a fabricated arc. The helpers follow the camera projection,
remain readable over the model and can be hidden independently. Their display
does not alter the solved flow. The initial Isometric view exposes both planes.

**Wake filaments** in the aerodynamic viewport shows or hides the wake
geometry. The choice is saved with the Study and retained
in SVG exports. It displays actual solved curved streamlines for relaxed
wakes, or finite straight rays along freestream for straight wakes and mesh
previews. **Wake length (spans)** controls only display extent, at least 0.1 spans;
curved lines stop at their computed length and are never extended artificially.
**Fit wing + wake** fits the wing and the displayed wake together. Visibility,
fit and display length do not rerun the analysis. The current curves and wake
convergence context are retained in **Export view SVG**. Complete JSON includes
all wake sheets and iteration history; coefficient reports/CSV identify wake
model and convergence, and derivative CSV identifies the wake policy.

Choose **Span strips at 25% chord** for **Load arrow placement** to combine all
chordwise forces, including movable surfaces, into spanwise resultant arrows
at 25% of the wing chord. **Pitching moment at 25% chord** adds gold indicators along
construction X: upwind for nose down, downwind for nose up. Forces and moments
have separate scales, in N and N·m. These are display resultants and do not
change the VLM calculation. The same options work with **Difference A − B**;
moments are transported to case A's quarter chord before subtraction.

Different native strip spacings are combined on their common span boundaries,
assuming uniform force and moment per eta within each native strip. Total force
and moment are conserved. Additional quarter-chord positions interpolate the
native reference line; moment recovery uses the actual force-segment moments,
not a panel-centroid approximation. Older saved results need a new aerodynamic
run to supply this strip geometry. **Analysis details** sits beside the case
comparison selectors and expands there.

In the structural workspace, **Display > Filter** isolates one physical rib
bay: select rib N to show the elements between it and rib N+1, including both
boundary ribs and members crossing the bay. Selection uses the generated rib
planes, including inclined ribs, rather than a global span-coordinate cutoff.
The filter changes visibility only; the FE mesh, analysis and result values
are untouched. Non-FE context surfaces are temporarily hidden. Use **Show all
rib bays** to recover the full model with its existing entity visibility
settings. Models without generated rib metadata cannot use
this filter. The selection is saved with the Study.

In the structural workspace, **Display > Aerodynamics > Show wake filaments
in FE view** overlays the selected completed aerodynamic case's wake on the
FE 3D view. **Wake length (spans)** controls its displayed length, with a minimum
of 0.1 spans and no application-imposed upper limit. The option is disabled until a solved case supplies either straight
wake origins/direction or converged relaxed-wake sheets; a mesh preview alone
does not enable it. Selecting another aerodynamic case updates the overlay.
The overlay remains in the undeformed aerodynamic construction geometry and
does not follow FE displacement scaling or add structural loads. Retained
out-of-date aerodynamic results are marked as such. Opening or creating a
Study clears the previous aerodynamic results and disables the overlay until
an analysis supplies new wake data.

The top-bar **Background** color selector applies to both structural and
aerodynamic 3D views, including the aerodynamic SVG background. Axes/angle
labels adapt their contrast for light backgrounds.

The **Coefficients** button opens one row per condition, including rates and actual
control commands. Select a row to inspect its mesh and results. Choose Body B, Aerodynamic A, Wind W' or fixed Stability S. Expand **Show all coefficients - all cases and frames**
to see all 24 frame components, Trefftz drag and span efficiency in one table.
The selected-condition table also compares all frames and full-wing
dimensional forces and moments. Force coefficients use
`q S`; moment coefficients use `q S b`, `q S MAC`, `q S b`. Cl/Cm/Cn follow
standard dynamics signs, while dimensional moment components use the geometric
BASIC cross-product convention. Near-field and Trefftz-plane induced drag are
reported separately; neither includes profile drag. Span efficiency is
`CL² / (π AR CDi_Trefftz)` when positive induced drag is available.
Frame/rate conventions follow the pinned VortexLattice engine's
[reference documentation](https://flow.byu.edu/VortexLattice.jl/dev/library/).

Spanwise plots show lift, induced drag and side force per projected span,
local force coefficients, mean ΔCp, mean ring circulation and moments about the
common reference per span. **Export spanwise SVG** saves all eleven
selected-condition spanwise plots in one standalone vector sheet, alongside
individual SVG/CSV buttons. Chordwise ΔCp profiles can be selected by strip.
For sweeps, choose **Sweep plot horizontal variable** from the completed
analysis and **Sweep coefficient frame** (Body, Wind, Stability or All). Each
frame has six force/moment components; All shows all 24 components, plus
Trefftz drag and span efficiency. Near-field induced drag is the W-prime
CDi entry; B/A/S retain signed CX/CY/CZ components. The induced-drag polar is also retained.
Each curve fixes the other sweep variables, so a Cartesian sweep is displayed
as distinct, labeled slices. Plots always use the completed result's variables,
including retained controls that have since been edited or removed.

All aerodynamic 2D charts include emphasized **x=0** and **y=0** reference
lines; their ranges expand to include zero. Hover a curve or data point to
see the curve/case, an actual sample's **(x, y)** pair and labelled quantities.
The nearest sample is highlighted even when the pointer is between samples;
no interpolated value is presented as a computed result. Points can also be
focused by keyboard. Standalone SVG/HTML charts retain point-value titles.

Every plot has **Export SVG** and **Export CSV**. SVG is a standalone vector
graphic with title, axes, units, legends, result context and any stale warning.
CSV retains raw plotted values, curve identity and case IDs when available.
**Export all sweep plots HTML** contains every coefficient against every sweep
variable, regardless of the current frame/variable selection, with analysis
settings and a printable layout. **Export all sweep data CSV** provides those
same curves and the polar in one table. Both exports work independently of
Boxer; missing values are omitted rather than replaced by zero. Sweep display
choices and reference-helper visibility are saved with the Study.

The aerodynamic 3D toolbar also provides **Export view SVG** for mesh previews
and solved contours. It exports projected vector panels, visible mesh edges,
panel-force arrows, displayed wake lines, the current reference axes/angle dimensions and the contour
legend, using the current camera and selected condition. Case/reference context
is embedded, and retained results carry a stale warning. Faces outside the
camera clipping range are omitted; depth sorting approximates occlusion for
the vector projection. The SVG contains vector geometry, not a screenshot.

Export complete geometry, settings and all case results as JSON, coefficient
tables as CSV, or the selected case's panel data as CSV. **Export coefficients
HTML** and **Export coefficients MD** produce complete reports covering every
case and all four coefficient frames, regardless of the frame selected on
screen. The reports include flight conditions, applied control commands,
references, dimensional resultants and assumptions. HTML opens and prints
independently of Boxer or a network connection; Markdown works in text and
documentation tools. Retained out-of-date results carry an explicit warning in
both report formats. **Open coefficients tab** displays these complete tables
in a separate browser tab titled **JFEM Aero | Coefficients**, identified by an
amber table icon. Boxer itself uses a cyan wing icon. The report tab retains a
snapshot of the results at opening; open a new report after rerunning the
analysis. Its icon is embedded, as it is in HTML exports. Study files retain
analysis/display settings; large result arrays are exported separately.
Changing relevant geometry or analysis settings retains the old result with a
visible out-of-date notice. FE property changes do not invalidate this separate
analysis. Restoring another Study clears its old aerodynamic mesh/results.

The **Derivatives** button opens the selected condition's derivative table
in American wind, Body, Aerodynamic A, Stability or All frames. Choose a condition in **Coefficients**
to update it. For every frame, the app differentiates all six force/moment
coefficients, near-field induced drag where applicable, Trefftz drag and span
efficiency when defined. It calculates derivatives with respect to:

- alpha and beta, per **radian**;
- nondimensional body rates `p_hat = p*b/(2V)`, `q_hat = q*MAC/(2V)` and
  `r_hat = r*b/(2V)` (p/q/r in these expressions are rad/s);
- true speed, per m/s, and geometric altitude, per metre;
- each **enabled** control command, per radian, following its symmetric,
  antisymmetric or independent pairing. Independent controls also have a
  separate left-command derivative.

Rate derivative inputs remain Body B p/q/r even when the output frame is S
or W-prime; selecting an output frame does not rotate the rate input basis.
For example, an S-table p derivative is d(Cl_S)/d(p_B*b/(2V)).

The method uses central two-point finite differences on the base panel
**topology**, recomputing physical flow/PG force recovery. For controls, nodes
follow the shared 3D geometry hinges while retaining that topology. Geometry-source
control derivatives perturb the common authored angle on both halves; override
derivatives follow the selected command/pairing convention. Nominal angular
and normalized-rate steps are 0.001 rad / 0.001; speed step is 0.1% (at least
0.001 m/s) and altitude step 1 m. The table/report includes the actual stencil
width. At angle/rate/control/altitude or Mach bounds a valid one-sided stencil
is labelled. Other dimensional inputs and the moment/rate reference remain
fixed; for example, a speed derivative at nonzero dimensional rates also
changes their normalized rate. Manual-atmosphere altitude derivatives are zero.
These numerical slopes are local, mesh-dependent **quasi-steady** derivatives;
alpha-dot, beta-dot, acceleration/frequency and unsteady-wake derivatives are
outside this model. Check mesh/step convergence for design decisions.

For relaxed wakes, **Wake derivatives** selects **Freeze converged wake
geometry** (default) or **Re-relax each perturbation**. Frozen derivatives hold
the finite wake coordinates in construction C, move attachment with a perturbed
control and keep the infinite continuation aligned with freestream; circulation
is still solved for the perturbation. Re-relaxed derivatives independently
converge each perturbation at `min(user tolerance, 1e-5)` to keep the residual
below the angular stencil scale, using the user iteration cap. Increase that
cap if needed. Trefftz drag and efficiency derivatives use that same selected
policy and terminal-cut geometry; their reliability also depends on the cutoff
sensitivity. These are different sensitivities; reports explicitly identify
the choice. Fully relaxed derivatives cost substantially more. Neither option
computes time-dependent wake derivatives or unsteady flight dynamics.

**Derivative sweeps** plots every derivative against any completed sweep
variable, with separate curves fixing the remaining sweep variables. Select
the derivative variable and coefficient frame; every plot has SVG/CSV export.
**Open derivatives tab** opens a separate browser report with its own icon,
all cases/frames and all derivative sweep plots. **Export derivatives HTML**
saves that complete portable report, **Export derivatives MD** saves the full
tables and analysis context, and **Export derivatives CSV** retains numeric
values and stencil details. **Export all derivative sweep data CSV** includes
every plotted variable/frame/derivative combination. Missing values are
omitted from plots and labelled in tables; stale snapshots are identified in
all SVG/HTML/MD exports. Complete JSON also contains derivative arrays.

Each job runs in its own Julia process with a floating progress message over
the 3D canvas, current mesh/solve/derivative stage, elapsed time and **Cancel**.
The overlay does not push the form down or change the canvas position. Progress is
visible during Julia startup as well as meshing and dense solves. Earlier
completed results remain usable while work continues. No guessed percentage
is shown during the dense solve. Cancellation
retains earlier completed results. These aerodynamic forces are unscaled
full-wing results, independent of structural maneuver multipliers and inertia.
The existing **Cases** VLM route continues its conservative half-wing FE load
transfer and lift matching; this workspace does not silently replace those loads.

New Studies enable **Match lift to aircraft mass and load factor**. Older inputs
without that setting retain their entered lift or incidence. With matching enabled, angle of attack
is gray and read-only. Create FEM solves it and displays the resulting angle
for that case; the original entered angle remains the initial guess. The target
is `mass * 9.80665 * maneuver factor / 2` for the modeled half wing, followed by
the separate Load multiplier. An unreachable target produces an explicit error
within the aerodynamic model's supported angle and attached-flow limits.

Creating a deck keeps the current workspace tab in focus. The **Deck** tab is
green when its recorded model parameters match the form and gray when absent,
out of date, or lacking a verifiable parameter signature. Open it explicitly
to inspect the deck; regenerate it after edits to restore its current status.

**Project > Read Nastran** opens BDF/DAT/NAS inputs and resolves their INCLUDE
files. The desktop file chooser opens while parser preparation continues in
the background. Cancel closes the picker. You can
also paste a full path in the importer. Abaqus remains a separate Project action.

The viewport icon bar has two buttons to clear the view for a moment without
losing what was chosen for display. **Geometry** hides the geometric entities
that are shown (aerodynamic loft, airfoil sections, undeformed aero reference,
movable-surface preview, fuel tank, loft intersections and rib datum planes);
**FE model** hides the FE entities that are shown (shells, beams, nodes,
connections, constraints, loads, masses, mesh edges, axes and result
overlays). The button then reads **Geometry off** or **FE model off**; press it
again to bring back exactly the entities it hid. The two are independent, and
entities switched on in Display while a family is hidden are kept as well. A
Study saved meanwhile stores the chosen entities, not the temporary state.
Reference geometry, ground and symmetry keep their own buttons.

The viewport icon bar includes **Measure**. Pick two points for their straight-line
distance, or choose **Distance along an axis** and a coordinate system and X/Y/Z
axis. The tool shows both the absolute projected distance and its signed component,
with a projected segment and witness line. BASIC uses global axes; cylindrical
and spherical system choices use their defining Cartesian axes, as labelled.
Enable **Snap to visible FE nodes** for grid-to-grid measurements. Measurements
are snapshots of the currently displayed geometry, in metres for generated
models and source units for imported decks; restart after changing deformation
or placement. Fuel-tank envelopes include outlines of their boundaries and
creases, leaving triangulation diagonals hidden.

**Analysis of imported model** appears only after loading an external FE input
file. Generated geometry forms are disabled while that model is active; use
Display and Inspect to examine it, Loads → Cases for source cases, and Analysis
to solve it. Opening a generated Study restores its editing forms. Archived
`.jfem` results provide visualization without an imported-source analysis form.

Use the single **Maximize / Restore** action in the pane header to enlarge any
form or drawing. These size controls use a neutral grey background in both
states, including the Deck, Log, Sensitivity, Load plots and TOML preview.
Detailed explanations and less frequent settings are under
expandable headings; warnings and current status remain visible. The same
controls and values are saved regardless of whether their section is expanded.
Expanded image, grid and snap settings stay inside the drawing pane. Maximized
Loft schedules, movable attachments and load-case groups use columns; ordinary
numeric forms keep a readable width. Duplicate group-help actions are consolidated.
Hover over an input for its meaning, units and effect, or focus it with the
keyboard to show the same explanation. F1 opens field help; Escape dismisses it.
Newly added rows receive the same contextual help as existing rows.
Fuel density is in **Fuel tank**. Display → Environment groups each plane's
visibility, finish, color and position; choose **Customize lighting** for
individual light intensities and directions.

**Properties → Skin / Stringers / Spars / Ribs / Leading edge** defines the
initial section dimensions as **minimum gauges**. Local property overrides may
increase these dimensions, but an edit below the corresponding minimum is
rejected with an explanation; the generator never silently changes the requested
section. An empty local override inherits its minimum. You may deliberately
edit a family minimum in Properties. Committing a higher family minimum raises
existing smaller local dimensions to that floor and reports the changes; larger
sized overrides are preserved. Lowering the minimum does not shrink local
properties. Reconciliation waits until the edit is committed, so a partial
engineering-notation number cannot accidentally resize the structure. This
changes the model and requires updated FE results. For sandwich skins, both the active face/core minima and total
thickness minimum apply. Zero-width shell stringers omit the flange when the
minimum flange width is zero. Disabled stiffeners do not impose dormant bounds.
Movable-surface structures likewise define four minimum skin/web/rib thicknesses;
their current bay properties directly inherit the corresponding surface minimum.

New Studies start with **1.5 mm** shell minimum gauges (the global inputs use
metres: `0.0015`). Explicit gauges
saved in an existing Study or TOML remain in effect when it is opened.

**Materials → Material library** groups each material definition with its
optional allowables. Select a material once to edit both its properties and limits.
Choose **Stress** for isotropic MAT1 materials: the largest recovered von Mises
stress is divided by the specified allowable. Generated-model inputs use MPa
and save Pa; imported-model inputs use the deck's stress units. Choose **Strain**
for laminates made entirely from one orthotropic MAT8 material: enter a tensile
principal-strain limit and a positive compressive principal-strain limit.
Both are dimensionless (`0.005` means `0.5%`). All plies must use the same
material ID; their orientations may differ. Laminates mixing material IDs or
isotropic and orthotropic plies are unassessed for this strain criterion.
Generated **2024 aluminium** materials start with a **300 MPa von Mises limit**.
This is an editable design default, not a certified allowable for every temper,
product form or temperature. Existing explicit limits are preserved. Select
**Not assessed** to disable the check; that choice is saved with the Study.
Other materials and imported files with undeclared stress units receive no
automatic allowable. An empty or incomplete explicit limit is not assessed.
The generated material library remains isotropic; imported MAT8 materials expose
their strain criteria without changing their source elastic properties.

In **Results**, select **Material allowable utilization** to color assessed
elements. A ratio above 1 exceeds the limit. **Inspect** reports the governing
material, ply, face and component, the demand, allowable, reserve ratio `1/U`
and margin `1/U - 1`. Every laminate ply and both ply faces must have valid
criteria and recovery for the element to be assessed. Missing elements remain
gray and the Results note explains the coverage. Comparisons use recovered
element sample locations, not extrapolated corner maxima or interlaminar
stresses. At each ply face the two in-plane principal strains are
`εmax/min = (ε1 + ε2)/2 ± sqrt(((ε1 − ε2)/2)^2 + (γ12/2)^2)`, where
`γ12` is engineering shear strain, twice the strain tensor's off-diagonal.
Positive `εmax` is compared with the tensile limit; the magnitude of negative
`εmin` is compared with the compressive limit. The largest ratio across all
plies and both faces governs. This is a principal-strain limit check, not a
directional ply-failure or progressive-damage model. Earlier Studies containing
five directional strain limits remain loadable, but those limits are never
converted: enter the two principal-strain limits explicitly before assessment.

### LIMIT loads, ULTIMATE strength and buckling policy

Open **Solve / Analysis > Compute RFs** to set the strength and buckling factors,
buckling fixities and material allowables. Press **Compute Reserve Factors** to
assess the current static results. The tab turns red when recovered results
need a new assessment, including after an assessment input changes. The same
FE solution can be reused for these edits. View the factors and tables in
**Results > Stress Report**.

**Auto Reserve Factors**, beside **Autosave**, starts an assessment after each
successful SOL101 run when enabled. It defaults to off and is remembered in
the browser. Once you display an RF map, compatible property edits update it
even with this switch off. Assessment inputs are saved with the Study.

The aerodynamic and enabled structural, engine and fuel inertia loads define
the **LIMIT** case. **Physical case scale** defaults to **1** and scales the whole
physical case once, including forces and moments. It is separate from the
maneuver load factor and both assessment factors.

- **LIMIT to ULTIMATE strength factor**, default **1.5**: ULTIMATE demand is this factor
  times recovered LIMIT stress or strain. Material strength RF is allowable
  divided by ULTIMATE demand. For example, 100 MPa at LIMIT with a 300 MPa
  allowable gives RF = 300 / (1.5 × 100) = 2.
- **Buckling policy factor**, default **1**: buckling RF is critical load
  divided by (policy factor × LIMIT demand). This applies to stringer columns
  and blades, skin panels, spar/rib webs, spar caps and rib stiffeners. If a
  component buckles at LIMIT its RF is 1; buckling at 1.5 × LIMIT gives RF 1.5.
  With policy 1.2, that second example gives RF 1.5 / 1.2 = 1.25. The strength
  safety factor does not enter these checks. The physical stresses and forces
  displayed alongside an RF remain on the LIMIT basis.

In **FE Results**, select **LIMIT** or **ULTIMATE** for static stress contours,
translations and rotations. The summary, inspected stresses and deformed shape
use the selected basis. ULTIMATE applies the shared strength factor once.
SOL106 and follower-load ULTIMATE views show proportional estimates. Equilibrium
at the ultimate loading requires a separate solution. Partial results retain
their solved load fraction. The solver report records the original analysis.

For SOL101 and SOL106, **Results / FE Results / Deformed shape / Label maximum
displacement** marks the GRID with the largest translation magnitude. The
marker follows the animated or magnified shape. The value follows the selected
LIMIT or ULTIMATE basis and ignores visual magnification. An exact tie uses the
first GRID in mesh order. Zero translation has no marker. The option starts
enabled and the Study remembers your choice.

SOL105 retains its raw eigenvalue λ, which multiplies the complete analyzed
LIMIT preload. Results also shows **Buckling-policy RF = λ / policy factor**;
the policy does not change the eigensolver, root ordering or raw sensitivities.

For linear SOL101 this proportional demand scaling is exact. For SOL106,
factoring the recovered LIMIT stress/strain or internal forces is an explicitly
identified engineering estimate: nonlinear redistribution is not recalculated
at ULTIMATE load, and the RF is not a predicted nonlinear failure multiplier.

Existing saved case multipliers are preserved. Older files may already use
1.5 to convert LIMIT to ULTIMATE; review those cases and remove that conversion
from the case multiplier before using the new strength safety factor. The
program does not silently reinterpret authored loading. Imported decks and
result archives use their complete analyzed preload as the LIMIT reference;
the source loading must be defined consistently with that convention.

Checks apply to current SOL101, converged full-load SOL106 and SOL105 static
preload results. Eigenmode amplitudes are arbitrary and are not assessed. For
nonlinear results the reserve ratio is a demand ratio, not a predicted load
multiplier. Beams lacking a recovered equivalent stress are unassessed; axial
stress alone is not substituted for von Mises stress. Editing allowables updates
the comparison without rerunning the FE solution. Criteria are retained by
Study/TOML, while a newly imported model or result archive clears unrelated limits.
Old outputs without complete ply-face recovery must be rerun. Boxer-generated
and explicitly configured imported analyses request strain output; when preserving
an imported source analysis, its authored output requests remain authoritative.
If they suppress strain output, choose an explicit solution in **Analysis of
imported model** and rerun to obtain laminate strain checks.

**Results → Stress Report** uses one **Assessment** selector for the tables and
the 3D model. For Von Mises, choose **LIMIT stress values** or **RF values**;
this switches the table presentation, without running another analysis.
other assessments present their reserve-factor table. It includes current SOL101 and converged, full-load
SOL106 physical solutions; modal solutions and SOL105, including its static
preload, are outside this report. Choose all eligible load cases or a particular
case. In a generated SOL106 comparison, the full-load linear SOL101 comparison
is identified separately. The largest property statistic across the selected
cases is the envelope, with the governing case shown alongside it.

The RF assessment and **Show only RF < 1** filter are shared between the 3D
view and the Reserve factors table. Selecting a failure mode or Minimum RF in
either updates the other; critical-case and failure-mode displays use Minimum RF.
The detached filtered property list initially shows all groups; an explicit group
filter explains how many properties it hides. Different assessments can have
different failing sets: a property may pass von Mises yet fail buckling. Missing
coverage remains **Unassessed** and is not converted into a passing reserve factor.
Edit material allowables in **Solve / Analysis > Compute RFs**.

Under **3D model fields**, choose **Reserve factor for selected assessment**,
**Critical load case (minimum RF)**, or **Critical failure mode (minimum RF)**,
then click **Show field**. The two categorical views select Minimum RF above.
The field uses the load-case scope and stress
envelope selected above; the table's text filter does not exclude model regions.
Changing display settings refreshes the active field. After editing allowables
or fixities, recompute RFs to update the field. **Clear field** restores ordinary result viewing. The RF field uses the
undeformed model because an envelope can be governed by different cases in
different regions. It works with shell surfaces, beam lines and 3D sections.
Movable-surface shells can receive material stress/strain checks when their
recovery and allowables are available. Dedicated movable panel and member
buckling checks are not yet implemented. Unassessed movable shells appear as
wireframe in RF fields; the aerodynamic movable preview also becomes wireframe
so it cannot conceal those fields. Clearing the field restores normal rendering.
In **Display → Aerodynamic geometry**, toggle **Movable surfaces** and
**Movable hinge lines** independently. These control geometry previews, not
the structural mesh or its analysis settings.

The **Color scale** control is shared by the RF table and numerical 3D field,
with fixed RF limits 0 and 2 and
minimum-gauge yellow where verified. Critical cases and failure modes use
named category colors. Gray means unassessed or inapplicable. Inspect an element
to see its RF, governing case, failure mode, physical scope and missing-check
reason. Property envelopes color the whole property; individual physical
column/panel checks color only their recorded constituent elements. Overlapping
checks use the lowest RF, but an incomplete applicable overlap remains gray.
Property edits can update these fields with the fixed-load sizing estimate
described below. Changes to geometry, loads or constraints withhold outdated
fields until a compatible completed analysis is available.

**Only elements with RF < 1** in the Stress Report's 3D field controls isolates
fully assessed elements below the selected criterion's threshold. For critical
case or failure-mode colors, the filter uses the governing minimum RF. RF = 1
and unavailable assessments are excluded. Existing entity visibility still
applies; clearing the field restores the previous display. The separate
**Only RF < 1** table filter also applies to CSV, Markdown and HTML exports.

For a blanket sizing change, increase a component's minimum thickness or section
dimension under **Properties**. Committing the input raises every smaller local
dimension in that component to the new minimum. Larger local dimensions and
material assignments remain. Sandwich face/core minimum edits also reconcile
smaller local layers and legacy rib/spar totals. Lowering a minimum does not
reduce previously sized properties. The new RFs use the last solved internal
loads until you regenerate and rerun the FE analysis.

In **Inspect**, double-click a shell or bar region in the 3D model to open its
RF table and property editor directly. The table focuses the picked property
even if the normal RF table has other filters. It reuses the selected available
assessment; unavailable RFs appear in grey. Opening this view does not launch an
FE solve or RF calculation. Generated properties remain editable before an
assessment; imported properties retain their read-only source-file explanation.

Each generated-property cell has **Edit property**. The dialog edits the actual
local skin, stringer, spar, rib or leading-edge override in mm. A stiffened
region shows its **skin and stringer sections together**. A failing Euler-column
check also exposes the actual adjacent skin properties included in that column;
its RF describes the complete stringer-plus-skin section between ribs, so a
skin-only thickness change may not resolve the failure. Review the displayed
critical modes and edit either or both sections, then **Apply properties** to
commit all valid changes together. A shell stringer's web and flange
remain one physical section and update together. Values below an enforced
minimum gauge turn the input and source cell red and cannot be applied. Cancel
leaves the Study unchanged. Apply marks the model and previous results out of
date. Boxer refreshes section metadata on the retained FEM, then updates the
RF tables and active RF field using a **fixed-load sizing estimate**. Only checks
affected by the edited property are recalculated, including any shared physical
skin/column checks; unrelated assessment rows are reused. Numeric assessment
runs in a background worker. While typing in the editor, a spinning indicator
shows section preparation and the affected RF/case checks being evaluated.
Draft estimates use the same retained internal loads as Apply. Each completed
estimate updates the active 3D RF field and its colors. With **RF < 1 only**,
a newly passing region disappears together with its edges and inspection glow.
The model stays visible while the next estimate is pending. **Cancel** restores
the accepted RF values using the current display options. **Apply** keeps the
estimated field visible through the committed section update. Automatic redraws
reuse the draft field and its local assessment, and the main report accepts the
updated sections on Apply. Geometry,
loads, constraints or Study changes still prevent using incompatible old RFs.
This works with Live mesh off. Property edits do not regenerate the FEM or run
another equilibrium solution, even when Live mesh is on. Continue editing, then
explicitly create the FEM and rerun analysis to synchronize it. Element
forces and shell membrane/bending resultants stay at their last solved values;
stress is recovered for the edited sections, and buckling capacity is recomputed
from the edited section or plate properties. Successive edits always use the
original solved forces, rather than compounding previous estimates.
The estimate requires unchanged structural node positions, connectivity, loads and
constraints. Thickness, beam-section and material edits can satisfy this;
changing a shell stringer's height or flange width moves its mesh and requires
a new analysis.

A compression panel contains one stringer between adjacent ribs and half of
the skin bay on each side. Inspect identifies the physical region from the
picked element; changing its governing failure mode does not select a different
panel. The editor lists the minimum RF for every applicable check across the
selected cases, including checks that already pass. Stringers are numbered
from the front spar toward the rear spar.

The RF field and Inspect editor use one physical sizing panel. Its single RF
table combines local skin/stringer strength, its own column and blade checks,
and the applicable skin-plate checks. Only that panel's section inputs appear
below the table. A physical panel opens directly in the main window.
Property edits refresh the RF colors and **Only RF < 1** filter when the
estimates become available. A passing panel disappears independently of a
failing neighbor, even when they use the same property ID.

To work through the failing regions, leave **Only RF < 1** on and apply each
edit in turn. The map keeps its last colors and visible regions until the next
estimate is ready. Each estimate uses all applied property changes and the
internal loads from the last FE solution. Rerun **Analyze FEM** after sizing
to check how the stiffness changes redistribute the loads.

The skin is divided at the midpoint between stringers or between a stringer
and spar. Display polygons can split an FE face; the original nodes, elements
and solver connectivity remain unchanged. Material strength uses the recovered
samples belonging to the selected region. Skin buckling retains the actual
full plate between its physical supports: display partition lines introduce
no artificial restraints. Editing a property also updates other regions that
use that property. The separate property tables retain full-property envelopes.
The **Inspect** label pulses yellow while an RF field is displayed; reduced
motion uses steady yellow.

The 3D RF view frames these physical regions with dark-blue 3.5-pixel lines.
Internal FE mesh edges are excluded from the panel frames. The frames follow
entity visibility, RF < 1 filtering, property-sizing refreshes and exploded
views. In Inspect, cyan identifies the selected panel and white identifies the
selected element fragment.

After editing properties, a red **Analyze FEM** button appears immediately to
the left of **Create FEM**. It updates the FEM and runs the selected JFEM
analysis. Both buttons hide as the analysis launches. Further edits reveal the
appropriate actions again, and an unsuccessful operation restores the retry
controls.

**Create FEM** is hidden while the physical mesh matches the Study. A geometry
preview keeps the action available until a physical FEM is created. Reanalysis
retains the requested RF field, palette, case selection, RF filter, camera and
layer visibility. Previous analysis values clear when the run starts, and the
field returns automatically after the current results and RF assessment arrive.
**Clear field** cancels that pending display request. An analysis with modal or
buckling results opens its applicable FE results.

A plain skin plate beside a spar contains no internal stringer. Selecting that
physical region opens its skin and, when present, spar-cap properties. Its RF
table contains the skin strength/plate checks and the cap's own strength and
stability checks. Neighboring stringer-column and blade checks belong to their
respective compression panels.

**P13** is the shared square-bar property for stringer run-out connectors.
Its editor changes the side and material for every actual P13 connector.
**Properties / Stringers** contains the minimum runout side. Existing Studies
inherit the original 5 mm² square section with a side of approximately 2.236 mm.

An amber notice identifies estimated values in the app and table exports. This
is a preliminary indication for manual sizing: changing stiffness redistributes
forces in the real structure, and changing mass can change inertia loads. Rerun
the FE analysis to confirm the design. Changed geometry, loads or constraints
cannot produce a trustworthy estimate; the previous report stays available with
its mismatch notice instead. Unsupported recovery and missing applicable failure
checks remain unassessed. A visible calculation message appears before the first RF assessment, while internal loads are recovered and the applicable failure checks are evaluated. A new Study clears the retained assessment, and matching
new analysis results replace both the baseline and the sizing estimate.

Cell and 3D colors update with the estimated RF. With **Only RF < 1** enabled,
a physical panel that reaches RF 1 or higher disappears from the field;
the property table filters its full-property RF. Turn off the corresponding
filter to inspect or edit passing regions again. **Inspect**
also shows the selected element's minimum RF and governing failure mode and
provides **Edit property**, using the same dialog and update behavior.
The blue **Edit property** button opens the local property editor. The picked
property's critical RF, failure mode and load case appear above the dimensions,
along with every assessed RF below 1 and its physical scope. Incomplete checks
remain identified, and fixed-load estimates are labelled.
The picked
element has a cyan glow, and the other visible elements with the same property
have an amber highlight. These inspection overlays follow the displayed shape
and explosion settings and respect hidden layers and the RF filter.

RF calculation and draft resizing show an animated progress glyph and elapsed
clock alongside the current phase. Edited-section preparation, native RF
assessment and the RF optimization workflow also report elapsed time. Progress
indicators close on completion, cancellation, errors and Study replacement.
Reduced-motion preferences use a static glyph while the elapsed clock updates.

Unfinished edits pause remeshing and saving. A changed mesh or locked form cannot
receive an old draft. Imported properties must be edited in their source file;
shared defaults, run-out connectors and movable-surface definitions retain their
existing Properties or Structure editors.

**Open reserve factor table ↗** opens a separate, resizable table window with
two independent selectors. Generated models open on **Skins** in the **Rib / bay
matrix** when verified skin locations are available. **Layout** chooses a
property list or rib/bay matrix.
**Components** filters skins, stringers, spars, ribs or other properties. The
matrix is available for a selected component with verified physical locations.
All-component and imported selections use the property list. Shared properties
appear once with their actual scope. The window follows the Stress Report's
case selection, failure mode, envelope method and material limits. Both the
main report and the separate table offer the sensitivity color palettes.
Each Boxer window reuses one table tab across remeshing and Study changes.
Completed FE recovery, property edits and changes to the sizing policy update the assessment. Inspection, case selection, switching failure modes and filtering reuse the assessed cases. Property edits refresh an existing table in the background. Inspect opens its
property editor in the Study window. Use **Open reserve factor table ↗** to
open or return to the detached table.
The default RF palette maps 0–1 to red and 1–2 to blue, with a visible change
of hue immediately across 1; exactly 1 is neutral. Colors saturate at 2,
and RF values above 2 use dark-orange numbers on a light backing for contrast.
Missing or incomplete assessments remain uncolored. Export the displayed data
to CSV, Markdown or self-contained HTML.

Choose **Assessment → Minimum RF** to envelope all applicable criteria over
the selected SOL101/SOL106 cases: material stress or laminate principal strain,
Euler stringer-column buckling, free-web instability, skin-panel buckling,
spar/rib web buckling and spar-cap/rib-stiffener column buckling.
The table retains one row per actual property ID. A physical column or panel
assessment contributes to each property whose elements actually belong to it;
the details identify that shared physical scope. This does not create a separate
local stress estimate for each contributing property. The detached table's
**Cell content** selector offers **RF value**, **Critical case** and
**Failure mode**; the latter two also display the governing numerical RF.

A complete RF above 1 has a **yellow background** when the relevant property
dimensions are all at their minimum gauges. In a standalone physical column or
panel assessment, all its participating properties must be at their minima;
in the combined property table, the test concerns that row's property. A larger
dimension prevents the minimum-gauge marker. Unknown bounds and imported
properties never acquire inferred minima. This highlighting overrides the chosen
palette; values above 2 retain dark-orange numbers.

If an applicable criterion lacks recovery, material limits, membership or a
supported assessment, the complete minimum RF remains unavailable. Details
retain the lowest available ratio and explain missing checks. Imported models
have an explicitly identified material-only envelope. A no-demand **99** marker
never governs over a finite calculated RF, even if that finite RF exceeds 99;
99 is shown only when every applicable assessed criterion has no demand.
Older generated Studies need a model refresh to obtain property bounds and
physical membership; existing below-minimum overrides must be corrected first.

Choose the property statistic:

- **Maximum:** the largest recovered element von Mises stress in the region.
- **Average:** the arithmetic mean of the element peak stresses, with equal
  weight for each element, independent of element area or volume.
- **Average below percentile:** compute the chosen percentile of element
  peak stresses in each property and case, discard stresses above that cutoff,
  and average the retained values. At 95%, the highest approximately 5% are
  discarded; small regions and tied values need not discard exactly 5%.
  Ties at the cutoff are retained, allowing only machine-roundoff differences
  (16 relative machine epsilons). The cutoff uses linear
  interpolation at rank `(n - 1) × percentile / 100` in the sorted sample list.

Each element contributes its largest explicitly recovered von Mises value
across its faces or integration points. Both PSHELL faces are required. The
**Absolute maximum** column always retains the peak and its EID and case,
including when the selected average excludes it. Coverage details show the
retained/discarded counts and cutoff. Stresses use MPa for generated SI models;
an imported deck's undeclared unit system remains labeled **source stress units**.

For **Assessment → Von Mises stress**, the reserve factor is the material's
allowable stress divided by the product of the chosen limit-load property
envelope and the strength safety factor. Values below 1 exceed the specified allowable. A missing
case withholds reserve factors across the selected case envelope; incomplete
element recovery withholds the affected property's factor. Missing material
limits, mixed-material PSHELLs, laminates and beams without recovered equivalent
stress are explicitly unassessed. Zero demand has no finite reserve factor.

For constant isotropic **PBARL T** beams, JFEM recovers a documented
**finite-thickness nominal T-section envelope** from the complete axial, shear,
torque and end-moment resultants. It combines the largest total axial-plus-
bending normal stress at the actual polygon vertices with finite `VQ/(I b)`
shear components, including the flange's vertical shear. Free-warping torsion
uses compatible rectangular flange/web limbs with their finite-rectangle
Saint-Venant torsion constants. The limb shear bound uses their summed rigidity
and includes the nominal centroid/shear-centre transfer couple.

The normal and shear maxima need not occur at the same point. Their combination
is conservative within this nominal engineering beam model, rather than a
rigorous pointwise 3D T-junction bound. Sharp-junction concentrations, restrained
warping and transverse normal stresses are excluded. Positive nonoverlapping
dimensions and consistent section properties are required; the former 0.10
wall-ratio rejection no longer applies. Varying sections, distributed element
loads and incomplete resultants retain explicit unavailable reasons. Recovery
tooltips identify the model and its assumptions wherever it contributes to RF.

Boxer's native RF assessment can reprocess legacy thin-wall generated records
containing all required force resultants and consistent section dimensions
without another FE solve. It preserves the source records. Legacy imported results
require a fresh solve to establish section and loading provenance. The method
does not change element stiffness, solved displacements or buckling eigenvalues.
Its shear-flow and open-section torsion assumptions follow the
[Mississippi State structural-analysis notes](https://www.ae.msstate.edu/tupas/SA2/chA14.7_text.html)
and [finite rectangular torsion notes](https://www.ae.msstate.edu/tupas/SA2/chA6.4_text.html).

Constant isotropic **PBARL BAR** sections, including generated square spar caps
and runout connectors, also receive a material-stress RF from complete beam
resultants. The **solid rectangular-section envelope** takes the largest
axial-plus-bending normal stress at both ends and all four corners. Its shear
bound adds `1.5 * (abs(V1) + abs(V2)) / A` to `5 * abs(T) / (a * b^2)`, with
`a >= b` the rectangle sides, and combines the bounds as
`sqrt(normal^2 + 3 * shear^2)`. The torsion coefficient 0.20 is conservative
against the rectangular Saint-Venant coefficients (approximately 0.208 to 1/3)
in the [Mississippi State rectangular-torsion reference](https://www.ae.msstate.edu/tupas/SA2/chA6.4_text.html).
This is an envelope, not a pointwise 3D stress solution; it excludes restrained
warping and local concentrations. Actual dimensions, consistent area/inertias,
complete forces, a constant MAT1 section and no distributed/interior element
loading are required. Unsupported or incomplete records stay unassessed.
Generated spar caps additionally retain the existing physical rib-to-rib Euler
column check in Minimum RF; no empirical crippling strength is assumed.

Laminate principal-strain checks are available in FE Results and in the combined
Minimum RF assessment, and as a separate 3D RF field; percentile trimming applies only to the material-stress
criterion. For SOL106 this ratio
compares demand with a limit; it does not predict the nonlinear failure load.

Use **Maximize** for wide tables, filter by property/name/material, and export
CSV, Markdown or HTML. Exports contain all filtered properties, the selected
method and coverage notes. Values are presented with at most five significant
digits. Editing allowables updates the report without rerunning the solver.

Choose **Assessment → Euler column buckling** for a stringer and its
associated skin between two ribs. This is a separate capacity check from
the material-stress reserve factor. It uses actual generated beam or shell
stringer sections, plus half the physical skin width to the neighboring
stringer or spar on each side, including local skin thickness and section
offsets. A combined skin-and-flange shell contributes once. The report and
separate table identify each physical stringer/rib bay and the governing case.

Near a swept root or final rib, a normal section can miss the finite spar path.
Its terminal tangent may continue solely to locate the half-width skin partition.
Only actual FE shell intersections contribute stiffness and recovered loads;
the complete tributary strip must still be covered by the physical mesh. No
skin, cap stiffness or load is extrapolated beyond the model. Genuine missing
membership and undefined runout end restraints remain unassessed.

In **Solve / Analysis > Compute RFs**, set **Euler fixity coefficient** `c`:

- `1`: pinned at both ends (default).
- `4`: fixed at both ends.
- Approximately `2.046`: one fixed and one pinned end.
- `0.25`: one fixed and one free end.

The convention is `Pcr = c × π² × (EI)min / L²`; equivalently the effective
length factor is `K = 1 / sqrt(c)`. `L` is the full rib-to-rib stringer path
length. This input changes the assessment, not the FE constraints or the
solution, and can be edited without rerunning the solver.

Missing fixity coefficients in older Studies default to **1** for stringer,
skin, spar and rib checks. Explicit zero, negative or unfinished inputs are
invalid; they are not replaced by the default.

At each mesh cross-section, signed stringer axial force and projected shell
membrane resultants are added over the tributary section. Consecutive elements
along the span are not added together. Compression gives
`RF = Pcr / (buckling_policy_factor × Ncompression_LIMIT)`;
the smallest ratio across the section cuts and selected SOL101/SOL106 cases
governs. Stress averaging and percentile trimming do not apply to this mode.
If all selected cases and section cuts have complete recovery and none is in
compression, the displayed RF is **99**, a no-compression marker rather than
a calculated failure multiplier. Missing, stale or incomplete data never receive 99.

The weakest principal bending rigidity is calculated about the elastic section
centroid, retaining the current material stiffnesses. For MAT1/MAT8 laminates,
the rotated laminate membrane/bending law is condensed to its axial extension
and bending terms. Coupling and eccentricity are retained when the strip
stiffnesses are assembled into the combined column section; a single isotropic
modulus is not substituted. Transverse and shear laminate resultants are free
in this strip approximation. The constitutive basis is described in
[NASA RP-1351, *Basic mechanics of laminated composite plates*](https://ntrs.nasa.gov/citations/19950009349).
This is an elementary elastic column estimate. Using local section stiffness with the full bay length
is an approximation for tapered, curved or varying sections. It does not assess
local skin buckling, stringer crippling, torsional buckling or nonlinear collapse.
Run-out fragments without two rib end restraints are explicitly unassessed.
Their known sections and associated skin membership are retained; only the
properties actually involved inherit that incomplete check. A missing run-out
end restraint does not invalidate unrelated rib-to-rib regions. Regenerate an
older mesh to replace its incomplete membership metadata.
For SOL106 the ratio compares recovered compression with an elastic capacity;
it is not a prediction of the nonlinear failure load.

Choose **Assessment → Stringer blade instability** to assess local buckling
of the free web of a generated PBARL T stringer or rectangular PBARL BAR blade. The table shows critical stress,
average compressive stress, RF, governing case and the web dimensions. It uses
the conventional long-outstand-plate expression

`σcr = 0.425 × π² E / [12(1 − ν²)] × (tw / hw)²`,

where `tw` is the current web thickness and `hw = H − tf` is the clear blade
height from the attached flange to the free tip; a flange-free blade uses its
full height `hw = H`. The attached longitudinal edge
is treated as simply supported and the opposite edge is free; no extra flange
rotational restraint or finite-length benefit is credited. This coefficient
and the plate equation are documented in
[FHWA-HIF-19-063, equation (29), printed page 86](https://rosap.ntl.bts.gov/view/dot/42925/dot_42925_DS1.pdf#page=102).
The Euler fixity coefficient does not affect this separate local check.

For each eligible SOL101 or converged full-load SOL106 case, the arithmetic
mean of the signed axial bar stresses in that physical rib-bay/stringer segment
is calculated. If both end axial stresses are recovered, their mean first
defines the element value. Every element has equal weight; this is an element
average, not a length-weighted average. Tension is positive. The compressive
demand is `max(0, −mean stress)`; neither von Mises stress nor the largest bending
fiber stress replaces it. Thus tensile and compressive samples can cancel in
the requested average, and this does not assess localized peak compression.

`RF = σcr / (buckling_policy_factor × average LIMIT compression)`;
the smallest RF across the selected load cases
governs. If section dimensions or materials vary within a segment, its lowest
local critical stress is used. Complete coverage with no average compression
gives **99**, even if an individual element is compressive. Missing stresses,
incomplete cases and stale results remain unassessed. Critical and demand
stresses are displayed in MPa. The detached RF grid and exports retain the
physical location, governing case and averaging definition.

This is an elastic, uniform-compression free-web assessment for isotropic beam
stringers, without yielding, postbuckling or crippling corrections. Shell-mode
stringers do not have the requested bar-stress recovery and are explicitly
unassessed by this method. Normal T-stringer portions ending at a run-out can
be assessed locally; the small fixed-area run-out connector bars are excluded.

Choose **Assessment → Skin panel buckling** for the skin compartments between
two ribs and adjacent stringers or spar caps. These are the full skin strips
between support lines, not the half-skin regions used in the stringer-column
check. For example, three stringers define four skin strips between the spars.
The length and width are the averages of the opposite actual 3D boundary-path
lengths; nominal rib/stringer pitches are not substituted.

For every eligible load case, recovered shell membrane resultants are rotated
into a common panel frame: x from the inboard to outboard rib midpoint,
projected into the mean skin plane, and y perpendicular to x in that plane.
The table reports area-weighted mean `σx`, `σy` and `τxy` in **MPa**, with tension
positive. Through-thickness mean stress is the membrane resultant divided by
the actual local thickness. This also applies to laminates, where averaging
outer-face stresses would not generally give the membrane mean. Buckling uses
the area-weighted resultants themselves, preserving thickness variations.

The equivalent rectangular thin plate uses a double-sine displacement series
`w = Σ amn sin(mπx/L) sin(nπy/W)`. Its bending energy and the work of the averaged
membrane loads define `c Kb a = RF Kg a`; the smallest positive multiplier is
the panel RF. This combines biaxial compression and shear in one calculation
and retains the stabilizing effect of tension. Both symmetric and antisymmetric
mode families are included. The energy approach is described in
[NACA TN 1222](https://ntrs.nasa.gov/citations/19930082111) and
[NACA TN 1223](https://ntrs.nasa.gov/citations/19930082113); the double-sine Ritz
approach also accommodates anisotropic laminate bending stiffness, as described
in [this laminate buckling study](https://doi.org/10.1016/0020-7403(90)90063-O).

If the initial basis does not converge, an additional nested refinement follows
the compressive principal-load direction. This matters when strong tension and
shear produce an oblique, short-wavelength buckle: a basis sized from panel
aspect ratio alone can miss it. Both mode directions are increased, both parity
families are retained, and two successive RF changes must remain within 0.5%.
Isotropic or specially orthotropic bending uses exact diagonal normalization to
keep the larger check efficient. Details show the actual recovery coverage,
basis size and refinement change. If refinement still fails to converge, Boxer
selects 100 physical sine terms guided by the unresolved buckling mode and
re-solves that truncated problem. The result is explicitly marked **100-term
approximation**, not converged. A truncated Ritz basis can overestimate capacity.
Missing forces and invalid panel definitions are not replaced by estimated RFs.
The need for
additional Ritz terms under combined tension and shear is also discussed in
[Sathiyaseelan and Baskar's plate study](https://doi.org/10.12989/sem.2012.42.6.867).

For a uniform isotropic panel under longitudinal compression alone, this reduces
to `σcr = c k π² E / [12(1−ν²)] × (t/W)²`, with
`k = min_m (m W/L + L/(m W))²` over positive integer half-wave counts `m`.
The long-plate limit is `k = 4`. The combined-load calculation uses the full
eigenproblem instead of assigning this uniaxial coefficient to shear or biaxial
loading.

Current isotropic and laminate section stiffnesses are transformed into the
panel frame and area-averaged. For membrane/bending-coupled sections the effective
matrix is `D* = D − Bᵀ A⁻¹ B`, a membrane-free bending approximation. The method
retains bending/twisting coupling. It approximates a curved, tapered or skewed
panel by a flat rectangle with averaged geometry and loading; it is not a local
mesh eigenanalysis or a postbuckling/collapse prediction. Thin-plate kinematics
neglect transverse-shear deformation. Sandwich face wrinkling and core instability
require separate checks, especially for thick skins with soft cores.

**Solve / Analysis > Compute RFs > Skin buckling fixity coefficient** sets `c` independently
of the Euler stringer coefficient. The default **1** means simply supported
plate edges. A larger value scales the capacity to represent a justified
restraint allowance; it does not impose exact clamped edges or change FE
constraints. Editing it refreshes the RF table without another FE solve.

The lowest RF across current SOL101 and converged full-load SOL106 cases governs.
The table and exports retain signed mean stresses, measured dimensions, fixity,
governing case and recovery/convergence information. Complete cases with no
destabilizing averaged membrane loading show **99**. Missing recovery and
unsupported panel boundaries remain unassessed. An unconverged case with a
resolved positive root in the 100-term truncation supplies an approximate RF,
including when that case is selected alone. If no positive root is resolved,
the app explains that limitation; a valid lower bound can still certify that
the case cannot govern an otherwise converged envelope. RFs above **999** display
as **999** in tables, fields, inspection and exports. Uncapped values continue
to determine the governing case and failure mode. This display cap is separate
from the no-demand sentinel of 99.

This envelope rule also applies to the native RF service. A retained plate
basis can have only negative roots under a nearly tensile, oblique load state;
that does not prove zero buckling demand. The individual case stays unresolved.
Only complete physical recovery and an all-mode lower bound strictly above
another converged case of the same panel can certify it as non-governing. The
table preserves the actual governing RF, labels the certificate, and leaves
the unresolved case eigenvalue blank. Missing forces or invalid panel geometry
cannot receive this certificate.

For **spars and ribs**, the Assessment selector also provides **Spar-web
buckling**, **Rib-web buckling**, **Spar cap column buckling**, **Rib stiffener
column buckling** and **Rib-stiffener blade instability**. Open the reserve-factor
table and select the corresponding structural group to inspect each physical
region, its governing case, dimensions, demand and capacity. These checks also
contribute to **Minimum RF** for every property actually involved. Material
strength remains a separate applicable check: a buckling ratio alone does not
establish a complete minimum RF. In particular, a beam record containing only
axial and normal fibre stresses does not supply the explicitly recovered
equivalent stress required by the material von Mises assessment.

**Web panels.** Spar panels are bounded by adjacent ribs and the upper/lower
skin lines. Rib panels are bounded by actual through-height stiffeners, or by
the spars when no intervening stiffener exists. Additional mesh divisions do
not become fictitious supports. Opposite boundary paths determine the average
length and height of an equivalent rectangle. The model records each element's
location in that rectangle and its stress transformation.

The web check uses the same simply supported double-sine thin-plate bending
model as the skin check, but retains the **spatial membrane field**: each shell
cell contributes its own signed, transformed membrane resultants. Exact
sine/cosine integrals over the mapped cells give the geometric matrix. This
retains biaxial compression, signed shear and stabilizing tension; opposite
tensile and compressive regions under bending do not disappear through whole-web
averaging. The displayed MPa values are area-weighted means for interpretation,
not the loads substituted into the spatial buckling calculation. The use of a
Fourier/Ritz energy method for spatial loads is described in
[*A generalized analytical approach to the buckling of
simply supported rectangular plates under arbitrary loads*](https://doi.org/10.1016/j.engstruct.2007.07.025).
Classical compression, bending, shear and combined-load plate cases are covered
in [NACA TN 3781](https://ntrs.nasa.gov/citations/19930084505).

Current isotropic/laminate bending laws are transformed and area-averaged,
including the membrane-free `D*` approximation described above. Two successive
basis refinements must change RF by no more than 0.5% before reporting an
individual case's numerical RF. An unresolved case can be excluded from the
governing envelope only when a conservative energy bound proves its critical
factor exceeds another case's converged factor. Its own RF remains unavailable,
and the details retain the bound and the reason it cannot govern. This shortcut
does not apply to missing recovery, missing cases or invalid geometry. If no
converged case governs and no such proof is possible, the envelope remains
unassessed. The FE mesh must resolve the stress gradient: one centroidal result
through the web height cannot reveal missing sub-element tension/compression.
Curved/skewed geometry is still an equivalent rectangular-plate approximation,
not a local FE eigenanalysis. Holes, overlapping cells, incomplete boundaries
and missing recovery are not assigned a fabricated RF.

**Caps and rib stiffeners.** The Euler check uses the actual member path
between ribs for a spar cap, or between skins for a rib stiffener. It uses the
current PBARL section's weakest centroidal bending rigidity and recovered axial
force at the section cuts. Only the member contributes stiffness and force;
no tributary skin/web stiffness or intermediate elastic bracing is credited.
`Pcr = c π² (EI)min / L²`; the lowest local capacity-to-compression ratio across
the member and selected cases governs. The classical elastic-column basis is
described in [MIT's beam buckling notes](https://www.ocw.mit.edu/courses/2-002-mechanics-and-materials-ii-spring-2004/bc25a56b5a91ad29ca5c7419616686f7_lec2.pdf).
This is a bare-member engineering estimate; it does not assess lateral-torsional
buckling or crippling. Rib T-stiffeners additionally use the free-web formula
above, with the signed arithmetic mean of their recovered axial bar stresses.

**Solve / Analysis > Compute RFs** contains the spar-web, spar-cap, rib-web and
rib-stiffener fixity coefficients.
All default to **1**. Web coefficients scale the plate capacity; column
coefficients follow the Euler convention above. Recompute RFs after editing them to update the report using the existing FE solution. The rib-stiffener
free-web check has no additional fixity multiplier. Complete cases without
destabilizing web loading or member compression show the **99** marker;
incomplete or unsupported assessments remain unavailable. For SOL106, all these
ratios compare recovered full-load demand with elastic capacities, rather than
predicting a nonlinear collapse load. Imported models require verified component
support topology before these generated-component checks can be used.

FE stress legends, element inspection and stress-based sensitivity display
adapters use **MPa** when the source stress units are known. Stored solver values
and raw result exports retain their recorded units. Imported results with no
declared unit system remain labeled with source units. The default palette for
**Shells · Total thickness (mm)** is **Blue–green–red**; an explicitly chosen
property palette is preserved.

Use **Project → Open JFEM results…** (also available on the opening screen)
to choose a `.jfem` result file from any folder with the normal system file
browser. Boxer reads the mesh and all stored result states in the background,
then displays the complete model together. The original deck is not required.
Use the Results case selector for static subcases and the mode list for
eigenmodes. Version 5 and 7 buckling files also expose their static preload as a
separate analysis. Eigenvalue files without an analysis identifier do not distinguish SOL103
from SOL105; choose the analysis that produced the file when prompted.

Archived results are a read-only view. They retain GRID/EID/PID IDs, shell
thicknesses, bar/rod areas, displacements, rotations and exported field slots.
Bars without a stored section shape use an area-equivalent display section;
solids have inspectable full volume connectivity and shaded exterior faces.
Shared interior faces are hidden. Quadratic tetrahedra retain all ten nodes,
including midside nodes in their face tessellation. The binary does
not embed full material/coordinate definitions, the original solver input,
constraint reactions, units or convergence history. Values keep their source
unit system; unrequested static field slots can contain zero placeholders.
The original shell/bar property card type is unknown; the inspector labels
these as archived properties and retains their IDs and geometric thickness or
area. Reconstructed element axes are geometric; material axes and their
coordinate labels remain unavailable. Static binaries do not distinguish
SOL101 from SOL106 and are labeled as static archives.
Open the corresponding Study or source deck to edit, solve or calculate
sensitivities. Opening another result file replaces the archived view and
resets case selections; an invalid file leaves the previous view available.

The shared readers accept `.jfem` versions 1-7. Version 6 adds the actual node
count to each tetrahedron record, preserving both four-node and ten-node
tetrahedra; version 7 also carries an available buckling static preload.
Older archives remain readable. These format extensions retain geometry and
stored results; they do not add missing original material or analysis definitions.

Try the ready-to-open results in the [illustrated benchmark collection](../../validation/README.md).

Start with the [illustrated installation guide](<../../__Start here!__/jfem_2026_installation_guide.pdf>)
or the [OS-specific setup instructions](<../../__Start here!__/README.md>).

![JFEM-Boxer displaying a generated lifting-surface model](<../../utils/images/fgen-model.png>)

**Geometry** groups **Planform**, **Airfoils**, **Loft** and **Movable surfaces**. In Airfoils, each root,
tip or intermediate section can use a NACA code, the catalogue, or **XFoil file**.
Browse to a local coordinate file; its normalized coordinates and filename are
embedded in the Study and TOML definition, so reopening does not need the
original file or a network connection. The [XFoil coordinate formats](https://web.mit.edu/drela/Public/web/xfoil/xfoil_doc.txt)
describe a contour from the trailing edge around the leading edge and back to
the trailing edge, with an optional name line. These are geometry coordinates,
not polar or pressure-coefficient output.

Selecting a UIUC catalogue entry first displays a **Preview**, without replacing
the current airfoil. Choose **Use selected profile** to apply it, or **Cancel
selection** / **Esc** to keep the original airfoil and source. **Browse** reopens
the chooser. A failed or abandoned download leaves the existing coordinates intact.

In **Loft**, add optional **Target t/c** stations: `0.12` means a maximum
chordwise thickness of 12% of local chord. The generator scales the blended
section's half-thickness about its unchanged mid-camber line. This changes the
shared aerodynamic/structural outer geometry, rather than the shell property
thickness. Clear the schedule to keep the selected airfoils' original thickness.
The separate **Twist** schedule accepts multiple eta/angle pairs in degrees,
including nonzero root twist. Clear it to restore the original zero-root to
**Tip twist** law. The twist schedule, its interpolation, twist axis and fallback
Tip twist value are grouped in the same **Twist distribution** box.

The **Vertical shift** schedule accepts eta and **Vertical shift (% semi-span)**
pairs. For projected semi-span `s`, the translation is
`delta_z(eta) = s * shift_percent(eta) / 100`: with `s = 10 m`, `+2%` raises a
section by `0.2 m`. Positive values translate along BASIC +Z, normal to the
planform XY plane; negative values lower the section. The translation is added
after thickness, twist and dihedral, without changing the section's thickness
or twist. Clear the schedule for zero translation.

Each schedule independently selects **Linear**, `w=t`, or **Cosine**,
`w=(1-cos(πt))/2`, between adjacent eta stations, where
`t=(eta-eta_i)/(eta_j-eta_i)` and `value=(1-w)value_i+w value_j`.
Cosine gives zero interpolation slope at the anchors. Outside the entered
range, the nearest value is held constant; one station defines a constant
schedule. Airfoil shape interpolation remains a separate choice in Airfoils.
The same interpolation and endpoint rules apply to vertical shift. Newly added
Loft stations use four significant figures and appear immediately in eta order;
eta labels and committed edits use four significant figures; untouched loaded
or snapped stations retain their exact stored coordinates.
Other schedule values retain their entered precision.

In **Movable surfaces**, use **Add movable surface** to define a flap, aileron,
slat, elevator, rudder, tab or other named surface. Set its leading/trailing
edge, start/end semi-span fractions (eta), front-spar x/c and hinge x/c at each
end, preview deflection in degrees and color. The front spar bounds the control
structure; the separate hinge line defines its rotation axis. Both chordwise
positions interpolate between the span limits. Older Studies inherit their
front-spar positions from the previous hinge inputs, retaining their geometry.
**Inboard hinge z/t** and **Outboard hinge z/t** position the hinge endpoints
relative to the local airfoil midpoint at the entered hinge x/c. A value of 0
uses the midpoint, +0.5 the upper surface, -0.5 the lower surface, and -2 a
point two local thicknesses below the midpoint. This direction follows the
airfoil section's twist; the physical hinge remains a straight line between
its two endpoints. Existing Studies default both ratios to zero.
Adjacent surfaces may share an endpoint; overlapping footprints
are rejected. Each newly added surface starts at the outermost existing
surface end and extends outboard, leaving earlier gaps unchanged. If no span
remains, shorten the outermost surface before adding another.

The plan drawing uses translucent fills for the lifting-surface outline and
control footprints so the reference image remains visible; dashed lines identify
the hinges. **3D preview finish** selects **Translucent** (default), **Solid**,
**Wireframe** or **Metallic** for all movable-surface geometry previews, retaining
the individual surface colors. The choice is saved with the Study and does not
change materials or structural properties. The preview remains available for
structurally meshed surfaces and accepts any finite signed angle in degrees.
It does not rotate an existing FE mesh or solved displacement field; use
**Mesh at preview deflection** and regenerate to change the structural model.
The 3D preview rotates the trimmed
loft about the straight axis joining the two
hinge endpoints, including their z/t offsets. Positive deflection lowers a horizontal trailing
edge. Use the question-mark help for the sign convention and curved-loft limits.
Definitions save with the Study and TOML and respect the Planform editing lock.
Surfaces without an enabled structure are **geometry previews** and do not
change FE results. Use **Structure → Movable surfaces** to add their shell
structure and attachments. Editing geometry then invalidates the corresponding
FEM, just as changes to the main box do.

In **Structure → Movable surfaces**, select a geometry and click **Add structure**.
Use the surface selector to edit one existing structure and its attachments at
a time. Switching the selector preserves the other structures' entries.
Attachments are listed and saved in ascending eta order. Selecting a rib or
committing an eta edit reorders the existing rows without losing their settings.
Set skin, web and rib materials from the Materials library, their thicknesses,
rib bays and mesh subdivisions. The generated monolithic shell structure has
upper/lower skins, a front-spar web, optional secondary spar and end/internal
ribs sharing nodes. Each component has separate properties per movable rib bay.
**Secondary spar fraction** is measured from the front spar toward the outer edge;
zero omits it. **Mesh at preview deflection** uses the geometry angle in the
actual FE mesh; otherwise the structure is generated in its neutral position.
**Structural end eta** can stop the structure before the aerodynamic surface
ends; zero retains the full surface span.

Movable-surface mesh divisions follow their own ribs and secondary spar.
Subdivisions are spaced within each physical interval, so an almost coincident
secondary spar does not add a narrow strip beside a regular mesh line. Refining
the main wing no longer inserts unrelated rows into the control skins. Physical
geometry stations remain represented. If required features are too close, or
attachment obliquity would collapse or invert a skin cell, generation identifies
the affected surface and the geometry or mesh setting to adjust.

Select the movable surface to edit from the dropdown in either Geometry or
Structure; the other surfaces retain their settings. Each attachment specifies
a main-box rib directly, or a requested eta that snaps to the closest eligible
rib. The rib and eta controls stay synchronized. Select the front/rear main-box
spar for the lug. New attachments use **Triangular shell lugs**: shell fans extend from the
two box edges to separate, coincident nodes on the true hinge line. Choose their
material and **TE rib thickness (m)**. This thickness applies to the attachment
triangles on both boxes and to the movable-surface rib at that attachment.
The movable rib retains its selected rib material; other movable ribs retain
the surface's ordinary rib thickness. Two attachments on the same surface may
not occupy the same rib. For flaps, each lug lies in a plane in the line
of flight (constant BASIC Y). For other types it lies normal to the true 3D
hinge line. The plane passes through the selected main-box rib's spar midpoint;
its intersection with a swept hinge can have a different eta from that rib.
Where the plane cuts between existing spar nodes, interpolation constraints
connect the lug to the actual spar edges. The application rejects missing or
ambiguous intersections rather than creating detached triangles.
The closest available interior movable rib moves to the attachment plane,
instead of retaining it and inserting a second nearby rib. End closures remain
fixed. **Maximum rib-pitch ratio** limits the gap to a multiple of the original
nominal pitch (default 1.5); larger gaps receive intermediate ribs. Attachment
ribs are masters, and the adjacent skins and webs share their mesh nodes.

When the interpolated hinge z/t setting is **-0.5 or higher**, the movable lug
attaches to the **front spar**, including hinges close to or behind that spar.
An underside lug is used only when z/t is below -0.5 and the actual straight
hinge line is below the local lower airfoil contour. Its plane is normal to the
hinge, including for flaps. The underside fitting follows the existing lower
rib edges from the front spar through the secondary spar; it cannot end on an isolated skin cell.
The hinge position is preserved, and a fitting that would cross the section is
rejected with an explanation. At a hinge coincident with a front-spar node,
the existing node is used directly instead of generating zero-area triangles.
Attachment triangles connect directly through the relative hinge. **Main-box
lateral stay** is enabled by default; **Movable lateral stay** is optional
and off by default. Each rigid RBE2 arm links its triangle's hinge tip to an
upper spar-cap node at the next outboard physical rib: the rear cap of the box,
or the front cap of the movable. Only dependent translations **123** are tied.
No dependent rotations are added, and the relative hinge rotation stays free.
If no outboard rib exists, disable that stay or move the attachment inboard.
The axial actuator retains its real spar-cap endpoints and force lever arm.

Manual **Create FEM** and the **G** shortcut preserve the current 3D camera,
including its target, orientation, zoom and projection. The first model is
fitted automatically; use **Fit** to frame the complete model again.

For these physical lugs, **Restrained hinge** joins local translations 1/2/3 and
rotations 5/6 with an RBE2, leaving relative rotation 4 about the hinge free.
One coordinate system per surface has x along the hinge, from inboard to outboard;
the hinge GRIDs use that system. These are relative constraints between the
boxes, not SPCs grounding the aircraft. Select **Actuator on this rib** to add a
finite-length CBUSH from the main wing box's upper rear spar cap to the movable
surface's upper front spar cap at the attachment rib. Its local x-axis follows
the member and only axial K1 is nonzero. Enter stiffness in **N/m**: axial force
equals stiffness times relative axial displacement. The default 10,000,000 N/m
is example data and must be replaced with the actuator's stiffness. Hinge
rotational restraint follows from this force and the actual lever arm, rather
than an added torsional spring. **Rigid attachment** joins all six relative DOFs.
Without an actuator or rigid attachment, a free hinge can prevent static
equilibrium under hinge torque and introduce a rigid-body mode. Boxer explains
this before SOL101, SOL105 or SOL106 runs, including sensitivity runs. The free
hinge geometry, deck export and SOL103 mode calculation remain available. An
actuator passing through the hinge axis has no first-order lever arm; static
preflight also identifies this dead-center geometry.

Keep the usual automatic handling of unused shell rotations enabled. Interior
rib nodes can have a free drilling rotation when drilling stabilization is zero;
this is separate from the physical hinge rotation and axial actuator restraint.

**Idealized fittings** retain the earlier massless RBE3/RBE2 distribution and
finite six-direction CBUSH: translation stiffness in N/m, tilt stiffness about
local y/z in Nm/rad, and hinge stiffness about x in Nm/rad. Existing Studies
retain that fitting type and behavior. An enabled actuator adds the separate
axial cap-to-cap member. Old hinge stiffness in Nm/rad is never reinterpreted as
axial stiffness in N/m. All stiffnesses are per attachment.
Inspect the fittings, lugs and coordinate systems in Display or Inspect.
Study and TOML files retain all these settings.

Actuator CBUSH elements appear as gold cylinders with the **Connections** display
layer. Each cylinder joins the actual two spar-cap nodes and follows both nodes
when deformation is displayed. In **Display → Axes&Labels**, enable **Actuator
stiffness labels** to identify the CBUSH and its axial stiffness in N/m.

Click **Create FEM** after edits. The added structure contributes mass and
stiffness to FE analyses and enabled structural inertia loads. Use **Distributed**
structural mass to retain its hinge dynamics. Its footprint must remain outside
the adjacent main-box spar; turn off the existing Leading Edge structure before
meshing a leading-edge movable surface. VLM panel forces are assigned to the
main box or modeled control according to their span and chord positions, with
force-arm moments retained. A panel crossing a component boundary belongs to
the component at its force application point; refine the VLM mesh where this
boundary resolution matters. The FE load-case VLM still solves the original common camber loft;
this transfer does not recompute pressure for control deflection or perform an
aeroelastic iteration. Prescribed spanwise lift has no chordwise pressure data
and remains applied to the main box rather than inventing a control load split.

Where the main or movable structural box ends before its aerodynamic surface,
massless RBE3 reference grids extend the load and displacement mapping to the
remaining span. They distribute forces and moments to the terminal rib and
recover aerodynamic motion from the solved reference translations and rotations.
They do not add structural stiffness, skin or mass to the overhang.

All 2D drawings provide exact **View zoom (%)** entry. Hold **Alt** while using
the wheel for one tenth of the normal zoom step; combine it with **Ctrl/Cmd**
for fine image-only scaling. To register a reference image, choose **Pin image
point**, pick a point on the image, then its matching point in the drawing.
With **Snap geometry** enabled, the second point snaps to visible geometry,
including rib datums; the first point remains a freely chosen image landmark.
The image moves to align those two points immediately. Subsequent zooms keep this match fixed until you clear the pin or move the image
independently. **Filled figures** switches the dimensioned plan view between
filled areas and outlines. Image alignment, pins, zoom and fill visibility are
saved with the Study's drawing settings.

Use **right-button drag** to pan any 2D drawing, including the detached
**Dimensioned plan view**. Drag with the left button around the region to enlarge; window zoom is
available immediately without choosing a tool. Middle-drag does not pan.
Geometry handles retain their editing gestures; **Window zoom** also allows
selection over these handles. Hold **Ctrl/Cmd** while right-dragging to move
only the reference image. The window uses the mouse-down and mouse-up
positions as its opposite corners, in any drag direction. On release, the
complete selected area is centered and fitted without stretching. A different
selection aspect ratio leaves extra space along one axis; it does not move the
selection corners while dragging. Very small, horizontal or vertical selections
do nothing. Press **Esc** to cancel window zoom. Panning remains available
while other drawing tools are selected.

**Structure / Spars**, **Ribs**, **Stringers** and **Leading edge**, together with
**Geometry / Movable surfaces**, use the same untwisted plan background:
refined lifting-surface outline, base trapezoid, structural box and spar paths,
with the active form's rib, stringer or movable-surface overlay. This keeps the
geometry reference consistent while editing different components.
Planform, Spars, Ribs, Stringers, Fuel Tank, Movable Surfaces and the dimensioned plan share their reference
image and its alignment in physical coordinates by default. Loading an image
offers all plan views or the current view only; applying to all also replaces
any individual-view image. A shared image's placement, scale, aspect ratio,
opacity and pin follow it between views, while cameras remain independent.
Airfoil and section images remain independent. The Study embeds the shared
image once and retains any per-view exceptions. Existing distinct view images
remain separate until explicitly shared. **Maximize** gives Spars,
Ribs and Stringers a large drawing beside an independently scrolling parameter
column. The rib editor retains
its draggable position and angle handles. The stringer drawing shows pitch,
segment angles and approximate run-outs before generating the FEM. A reference
run-out ends the normal stringer at the preceding physical rib datum and shows
its connector to the spar immediately outboard. When the current FEM is
available, it shows the actual upper/lower attachment paths and connectors;
after geometry edits it returns to the labeled reference preview until the FEM
is rebuilt. Large layouts sample only the drawing, preserving the complete
model. Right-button pan, exact zoom, window zoom, grid, dimensions and SVG
export work in all three views. Rib-station labels are 1.5 times the preceding size,
with each rib label still centered and aligned on its rib segment.

Image settings use compact horizontal rows across the 2D editors and dimensioned
plan. Controls wrap to the available pane width; buttons keep their content width
so opening settings leaves more room for the drawing. Grid and snap settings use
the same layout.

In **Image settings** (or **Image tools** in the dimensioned plan), **Hide image** /
**Show image** toggles the reference without removing it or changing its opacity,
scale, alignment or pin. Visibility is saved in Studies and TOML; shared plan
images follow the selected image scope. A hidden image stays hidden in SVG export.
During left-button window zoom, the cursor changes to a crosshair; releasing or
cancelling the drag restores the normal cursor.

**Image zoom (%)** changes only the reference image; 100% fits it to the initial drawing
area. The field shows two decimals, and its arrows (or the up and down keys) change it
by 1 %. With the wheel, **Ctrl** (Cmd on a Mac) scales only the image and
**Ctrl+Shift** scales it ten times finer, for the last adjustment. **Window zoom image** enlarges the selected image region while keeping
geometry fixed. An unpinned selection is centered; a pinned image scales about
its registered point to retain the match. **Width / height** sets the displayed
image aspect ratio by stretching its horizontal axis about its center or pin.
**Original ratio** restores the image file's proportions. These controls never
change model geometry. Image proportions, alignment and pins are retained in
Studies, TOML and SVG exports.

In the Planform and Spars point editors, **Add point** rounds the generated
values to four significant figures and immediately orders the rows by eta.
Changing eta also reorders rows. Labels and committed edits for **eta**, **x/c**
and **z/c** use at most **four significant figures** with ordinary decimal
notation where practical. A shorter display never moves an untouched saved or
snapped station: its original coordinates remain in generation, Study/TOML and
deck signatures. **Snap to rib** retains the exact computed target station.
Derived Cartesian FE coordinates, loads and material constants retain their
calculation precision. Recreate the FEM and rerun after changing the definition.

The Planform and Spars point tables show explicit root and tip rows. Their eta
values stay locked at **0** and **1** during numeric, keyboard and mouse edits;
their chordwise offsets remain editable. Interior handles retain their entered
positions. An interior point close to the tip does not replace the tip endpoint.
If a very short end segment returns sharply to that endpoint, Boxer reports a
nonfatal **Geometry warning** with its span gap, chordwise return and edge angle.
Inspect the feature and move the handle to the endpoint only if that was your
intent; the generator does not alter intentional geometry automatically.

At a point, **Fix incoming angle** constrains the preceding segment's angle in
the untwisted BASIC XY plane. Zero is parallel to +Y and positive angles turn
aft toward +X. Boxer keeps the selected point and both eta values fixed and
adjusts the **previous point's chordwise offset** to satisfy the angle. Adjacent
constraints are solved from tip toward root. Clearing the constraint retains
the resulting geometry and makes the segment freely editable again. In a narrow
parameter pane, the compact **Fix angle** checkbox and degree input appear below
the eta and offset fields; wider forms keep them in a separate table column.

In **Structure / Stringers**, **Stringer angle reference** selects the local
**rear spar** (default), local **front spar**, or **Angle from Y axis**. In the
Y-axis mode, enter one independent angle for every box segment between the root,
intermediate master ribs and final closure. Zero is parallel to BASIC +Y;
positive angles sweep aft toward +X. The table follows the root-to-tip master
order and identifies each segment by its physical rib numbers and eta values.
Rib numbers update when the rib pitch changes. Paths remain continuous across
boundaries. Missing angle entries use
**Default stringer angle**. Changing master positions moves the corresponding
boundaries. Spar-relative modes retain the rear-spar point angle intervals and
include front-spar kinks when that spar is selected.

The serialized reference name `global_y` remains supported. In that mode,
rear-spar point angles no longer define the schedule; review the master-segment
angle table when opening an older study that used nonuniform rear-point angles.
Creating the FEM and rerunning analysis is required after direction changes.

### Refining the span mesh near a fitting

In **Mesh**, set the global **Elements per rib bay** first. Then set **Local span subdivisions** to a comma-separated list such as `5-7=4,10=8`. With a global setting of 2, this requests four elements in bays 5, 6 and 7, eight in bay 10 and two elsewhere. Bay 1 starts at physical rib 1. Counts are totals, must be at least the global count and may reach 1,000. Clear the field to restore the uniform setting. A bay may occur only once. Mandatory geometry stations can add further rows.

The structural subdivisions leave physical rib numbers and the requested VLM resolution unchanged. Check fitting locations, loads, member lengths and property assignments when comparing meshes. The first mesh edge in a stringer runout bay carries the short connector, so a change in that bay can change the physical model.

The Julia catalogue option `spectral_budget` can now reach 2,048 for close plate checks. The extra dense matrix work runs only for plates still inconclusive at the previous level. Use the higher budgets selectively on machines with sufficient memory. An inconclusive result means the numerical bounds span the RF target.

### T-stringers in the sizing catalogue

The Julia catalogue API accepts the family `t_stringer` with `rule` set to `choose_one`. In addition to the common identification and material fields, provide `flange_width_mm`, `height_mm`, `flange_thickness_mm` and `web_thickness_mm`. Leave `side_mm` and `thickness_mm` empty on these rows. The height includes the flange. The flange must be wider than the web, and the total height must exceed the flange thickness.

The catalogue selects the four dimensions together and orders neighboring sections by area. The area is flange width times flange thickness plus web thickness times the remaining height. The mass increment uses the full area change. Existing minimum gauges still apply. A lighter catalogue entry is eligible only when every dimension satisfies its bounds.

### Control stays and engine mounting hardware

The original rigid attachment settings remain the default. Choose tube stays in the movable structure editor or elastic mounts in the engine editor to examine compliance. Replace all example stiffnesses, dimensions, densities and allowables with data for your installation before using the results for sizing.

- A lateral tube is a pin-ended axial CROD with the entered wall thickness and outer diameter. Its tension-positive force is `N = EA ΔL/L`. The two utilizations are `strength factor × |N| / (A × allowable)` and `buckling factor × max(−N, 0) L² / (π² EI)`. The latter assumes an effective length equal to the full pin spacing. A tensile stay has zero buckling demand.
- Each elastic engine connection has three translational and three rotational springs in BASIC axes. Enter stiffness in N/m and N m/rad **per connection**. Each mount has separate force and moment checks. Multiply the norm of the three force or moment components by the strength factor and divide by its corresponding allowable. The aft attachment can spread the rib contribution over one, three or five nodes while retaining the same total interpolation weight.
- Enter the **total** added mounting mass for one engine. Each wing-side attachment receives half of it. Engine mass and thrust continue to act at the engine CG. Tube mass is distributed along the member. Both hardware masses count once in dry mass and in inertia loads when enabled. The physical inertia report includes the tube cross-section, while CROD represents a line in the solver.

The static result summary reports attachment loads and reserve factors. In the Stress Report, **Minimum RF** includes a separate attachment table. Hardware has no shell or beam property row and is excluded from the property exports and 3D RF contours. A missing endpoint displacement leaves that check unavailable.

The minimum-mass search checks the hardware in every selected static case and differentiates the change in demand with wing properties. It holds the hardware properties fixed. These small-displacement checks omit connection failure, bearing, local tube buckling, force–moment interaction and nonlinear joint behavior.

### Variable pitch and internal spars

In **Structure / Stringers**, set **Root stringer pitch** in metres.
**Closing rib pitch** defaults to zero, which keeps the root pitch along the
box. Enter a positive pitch to change the projected spacing linearly with
span from the root to **End ETA**. The centre of the pattern follows the
chosen direction schedule. The root spacing sets the number of paths.

Select a path in the plan view to see its root number. S1 is the first
stringer aft of the front spar. Enter numbers or ranges in **Stringers to
turn into spars**. For example, a rectangular box 0.6 m wide with five root
lines can use this TOML configuration inside its existing `[box]` section.

```toml
stringer_pitch = 0.10
stringer_pitch_end = 0.08
internal_spars = "2,4"
```

This creates four spars in total. The two orange internal lines have a
full-height web and upper and lower caps using the default spar properties.
Those lines replace the normal beam or shell stringers and the intersecting
rib stiffeners. Adjacent skin panels end at each web. The same members are
included in the native SolidCraft export. If a selected line runs out, change
the pitch or direction or select a continuous line. Review any local panel
overrides and regenerate the FEM before solving.

In the spar property tables, **Internal spars**, **Internal upper** and
**Internal lower** control web thickness and the two square cap sides by
rib bay. All promoted spars in that bay share each dimension. The front
and rear spars retain separate controls. For reserve-factor sizing, select
the local dimensions and review their family minimum gauges first.
**Inner iterations** sets the interval between scheduled multiplier updates
during RF optimization. The default is 5. If the design oscillates near a
binding constraint, try a longer interval such as 16. Check the final
reserve factors against your target before accepting a design.

### Rib pitch and master rib direction

Rib and stringer pitch spinners advance by **0.1 m**; smaller exact values may
still be typed. **Add master rib** appends a station halfway between the last
master and **End ETA**, rounded to four significant figures where there is room.
It does not insert the new master into an earlier interval. Its outgoing pitch
starts from the root pitch and remains independently editable.

**Direction** of a master rib is **Flight**, **Front spar** or **Rear spar**.
With a spar, **Angle** is measured in plan view from the outboard direction of
that spar toward the nose; 90 degrees is perpendicular to it. **Rear spar**
uses the rear-spar segment immediately inboard of the master. **Front spar**
uses the front-spar segment that the rib meets, so the rib arrives at the
front spar at the stated angle; where the spars are parallel both give the
same rib. Dragging a rib in the drawing keeps its reference spar. The
leading-edge ribs offer the same three directions, globally and for each
override rib; there **Rear spar** uses the rear-spar segment at the rear datum
of the same physical rib.

Local panel properties are retained whenever their physical skin or stringer
membership is unchanged, even when an adjacent runout changes. If an edit moves
a stringer endpoint, changes a skin boundary, or changes the rib/stringer count,
**Review affected panel assignments** identifies the affected regions and values.
You can keep all assignments and return, download them, or explicitly retain
compatible assignments and rebuild with shared defaults only for the affected
parts. Skin and stringer assignments are checked separately. A small dimension
change can cross a pitch threshold and change the stringer count; the review
shows both counts rather than treating this as an invalid geometry. No local
assignments are discarded automatically.

On Windows, double-click **JFEM-Boxer.cmd** in `__Start here!__/Windows` or
`APPS/JFEM-Boxer/Windows`. Setup installs shared packages and automatically reuses/builds the shared
image when resources permit. If memory is insufficient or its build fails,
setup continues and the app uses ordinary Julia loading. The Julia entry point is **JFEM-Boxer.jl**. Existing `.wingfem.json`
studies and internal parameter keys remain readable.

**Structure / Stringers / Stringer elements** selects **Beam (PBARL)** or
**Shell** webs with an attached flange. In **Properties / Stringers**,
set **Stringer flange width** to **0** for a blade without a flange; panel-table
overrides can do the same for individual panels. Positive flange widths refine
the skin at their edges and share its nodes. Each flange footprint replaces the
skin faces there with one combined property: **thinnest adjacent skin thickness +
specified added flange thickness**. The thinnest skin is selected from either
side of that flange, within the same skin and rib bay. Equal-thickness ties use
the lowest property ID. Skin outside the footprint remains unchanged.
Web and combined flange have separate properties for each panel. Matching
monolithic materials use a PSHELL when centered; different materials, composite
layers or inward offsets use a combined PCOMP. The skin is included once in
stiffness and mass. No normal
stringer beam is retained in shell mode; small run-out connectors remain beams.

Switching a blade-only shell stringer to Beam preserves its zero flange width
and emits a rectangular **PBARL BAR**, with the same blade height, web thickness,
section area and moments of area. It does not invent a flange. Positive-width
flanged sections use **PBARL T** and require a positive flange thickness. This
also applies to local panel overrides. The centroid remains inside the skin;
switching representation requires a new FEM and analysis. Rectangular BAR
sections retain axial-stress, Euler-column and blade-instability assessment,
and receive the solid rectangular-section equivalent-stress envelope described
above when complete, supported force recovery is available.

In **Properties / Stringers**, the added-flange material initially follows the
stringer material, including panel overrides. Clear **Use stringer material**
to assign a separate monolithic material or sandwich. For a sandwich flange,
**Stringer flange thickness** remains its total added thickness; the core is
that total minus twice the face thickness. Panel thickness overrides use the
same rule. The combined PCOMP places added-flange layers inside and the selected
skin layers outside, preserving their individual materials and thicknesses.

For shell and beam stringers, **Blade direction** follows the inward skin normal or a
selected coordinate-system **X**, **Y** or **Z** axis. ID **0** means global BASIC;
a positive ID selects a generated skin, spar or rib frame visible under
**Display / Axes & labels**. The inward sign is selected on each skin. An axis
tangent to the skin is rejected. Coordinate IDs follow the current mesh, so
check the selected frame after changing its discretization.

**Mesh / Elements through stringer blade height** sets the nominal blade layers.
Bay height changes may introduce extra layers to keep shared boundaries
conforming. Spanwise refinement follows **Elements per rib bay**. Flange
edges add chordwise columns; **Elements between stringers** subdivides
the remaining gap between their footprints. The shell
idealization centers the combined flange section on the skin reference nodes by
default. **Structure / Stringers / Offset attached flanges inward** keeps the
original selected skin outer face and places the added material inside the box.
It uses the PCOMP reference plane (Z0), retaining bending coupling and mass
eccentricity, without moving the nodes. **Display / Appearance / Shell thickness**
shows these physical bounds. Web depth is overall height minus added flange
thickness (the full height for a blade without a flange).
With distributed structural mass, combined PCOMP flanges automatically request
consistent mass (`PARAM,COUPMASS,1`) so modal analysis retains the laminate's
through-thickness mass eccentricity and rotary inertia. The optional rib-bay
concentrated-mass model continues to use its aggregated mass and inertia.
Rib attachment is through the skin/flange footprint; blade interiors
crossing rib webs are not welded to them. Overlapping flange footprints are
rejected. Shell stringer mass is distributed through these plates, and added
stringer mass in kg/m is applied once through the web.

Shell-stringer sensitivity variables include web thickness and materials.
Flange width, overall height and flange thickness change the mesh geometry and
are excluded from the fixed-mesh property adjoint. They remain editable model
inputs and require regenerating the mesh and rerunning an analysis.
Combined PCOMP flange sections, including inward-offset sections, require
**Operator differences** for supported linear sensitivity analyses; the exact
adjoint does not yet support their laminate coupling and reports this explicitly.
When adjacent skins have the same minimum thickness, a variable changing only
one of those skins has no unique derivative of the minimum. Such local variables
are omitted from the catalogue; shared variables moving all tied skins together
remain available. Strictly thinner skins retain their dependent flange properties
in the sensitivity calculation.

**Display constraint forces** shows solid reaction arrows; **Display constraint
moments** independently shows right-hand moment arcs. Each has its own label toggle:
signed force components in N or moment components in N·m. These controls are available
in FE Results and Display / Loads&Constraints, including static preload results.
Each label toggle becomes available while its corresponding arrows are visible.
Studies saved before this split retain their previous combined display choice.

Right-click and drag on the model to pan: the point under the cursor stays under
it throughout the drag. Dragging empty space uses a plane through the camera
target. This works in both perspective and parallel views and preserves the
middle/right-button CATIA zoom gesture.

Load cases support true airspeed in m/s, knots or Mach and altitude in metres,
feet or flight levels. ISA 1976 provides pressure, temperature, density and
sound speed. FL300 means pressure altitude 30,000 ft. Existing studies with
manually specified atmosphere data retain that setting until ISA is selected.

**Analysis / Sensitivity / Inspect** lets you pick the response GRID or element
without leaving the sensitivity form. Saved runs let you reopen earlier results
without solving again; the run directory must still exist and model identity is checked.

**Display / Mass properties** offers one combined structural mass ellipsoid per
physical rib bay, anchored at the bay center, and separate fuel inertia
ellipsoids. Structural mass, its true center of gravity and its inertia are
aggregated across the bay's skins, webs, caps and stiffeners; an interior rib
contributes half to each adjacent bay. **Environment** includes ground Shadows and Self
shadows; both are display settings. **Entities** separates Connections from Constraints.

Project provides **Read Reference** for bulk-data decks and **Read Abaqus**
for `.inp` and `.inp.gz` files. Both use the existing imported-model workflow.
Restart the application after updating; reimport external decks when reopening an older imported Study.

**Display / Axes & labels** greys out rib and stringer labels when the model has
no physical layout metadata. **Coordinate IDs and types** also enables the
coordinate glyph layer. Coincident origins share a compact label; the coordinate
selector identifies every CID, its type and parent frame separately. These
reference labels remain visible when their origins lie inside opaque structure.
Panel isolation has an independent **Panel IDs** toggle saved with the Study.
A newly defined wet fuel tank is shown by default; an explicit hide is retained.
Dry/vent bay inputs accept physical bay numbers and ranges such as `2,4-6`:
bay `b` lies between ribs `Rb` and `R(b+1)` and contains no fuel capacity or mass.

Airfoil previews dimension the maximum thickness and camber, relative to chord,
and their `x/c` locations. The midcamber curve averages upper/lower ordinates at
fixed `x/c`; extrema use the actual sampled piecewise-linear surfaces. Between
stations, `t=(eta-eta_i)/(eta_j-eta_i)` and each surface ordinate is blended with
`w=t` (Linear) or `w=(1-cos(pi*t))/2` (Cosine). Cosine gives zero blend slope at
each station; chord, twist and planform transformations follow the section blend.

Detached tables in **Properties / Spars**, **Ribs** and **Leading Edge** edit
webs, caps, stiffeners, skins and leading-edge ribs by physical rib or bay.
They support materials, applicable section dimensions, sandwich layers and
inherited defaults. Edits save with the Study/TOML and mark results stale;
analysis starts only when requested. The skin/stringer panel tables remain
available with the same dark-blue button style.

**Properties / Mass** selects the structural mass representation:

- **Distributed shell and bar mass** is the default and retains element mass
  for detailed local and global vibration modes.
- **Concentrated mass per rib bay** places one structural CONM2 at each bay's
  center GRID, coupled to its bounding ribs through an RBE3. It retains the
  bay's total mass, true center-of-gravity offset and central inertia, while
  removing distributed structural density and non-structural mass from the
  exported element cards to avoid counting them twice. This is a reduced mass
  description for global modes; local panel and stiffener vibration needs the
  distributed option. Fuel remains a separate mass at the bay reference.

The choice is saved with the Study and marks previous results stale. Run the
analysis explicitly after updating the model. The ellipsoids show bay totals
with either solver representation; changing their visibility changes no physics.

The same form assigns non-structural kg/m² to upper/lower skins, spar/rib
webs and leading-edge skins/ribs, and kg/m to stringers, spar caps, rib stiffeners
and run-outs. Each structural-group value applies across bays and contributes
to dry mass, inertia loads, exported properties and solver mass. Values default
to zero and save with the Study. This form is for generated models; imported
decks retain their own non-structural mass, including PCOMP values read from
BDF or raw JSON. These values are not currently sensitivity design variables.

**Displayed load case** selectors in Geometry, Mass properties, Inspect,
Summary, Loads and FE Results stay synchronized. They switch the displayed
loads, fuel state and available results without solving or changing the Study
definition. Sensitivity results retain their recorded analysis case; choose a
different saved sensitivity run to view derivatives for another case.

**Summary / General** and **Summary / Mass properties** have **Export summary**
buttons for **CSV**, **Markdown (.md)** and **HTML**. Select the displayed load
case before exporting. The files capture the current summary tables and text,
including units, model/source identification, load case, export time and any
stale-data indication. CSV opens in a spreadsheet; Markdown works in text and
documentation tools; the styled HTML file opens or prints independently in a
browser without Boxer or a network connection. Exports are disabled until a
model provides summary tables. Downloads use the browser's selected download
folder; enable its **Ask where to save each file** setting to choose a folder.

These summaries explicitly list the included leading-edge and control-surface
structure. Component mass properties include their skins, webs, ribs and hinge
fittings, with material and non-structural mass. The CG and inertia tables show
each structural component, the dry structure and the loaded model with engines
and the selected case's fuel. Inertia tensors use BASIC axes about each listed
CG. The component subtotals reconcile with the dry and loaded mass totals.

**Undeformed aero** and the deformed aerodynamic loft controls are grouped
together in **Display / Geometry / Aerodynamic geometry**.
Each geometry entity groups its visibility and appearance controls together.
A new FEM shows the aerodynamic loft, which is undeformed and translucent while
no displacement shape is displayed, together with its loft intersections.
Switch either off here; the choice is kept when the FEM is created again and
is saved with the Study.
Choose **Show loft intersections**, select **Color** (cyan by default), and set **Number of cuts** (1–200)
to slice the displayed aerodynamic loft at equally spaced internal span planes.
For N cuts their positions are `eta = i/(N+1)`, for `i=1…N`; root and tip are
excluded. The intersections use the rendered loft triangles, follow the active
deformation and magnification, and can remain visible with the loft surface
hidden. The planes retain their undeformed span positions. Changing the count
does not remesh or rerun the solver. Imported models without an aerodynamic
loft have these controls disabled. Visibility, count and color are saved in the Study.

Each physical rib bay now has separate front/rear spar-web properties and four
separate spar-cap properties (front/rear, upper/lower). Rib webs and stiffeners
are separate by rib; leading-edge skins are separate by bay and leading-edge
ribs by rib. These local properties exist even without overrides and inherit
their shared defaults. They provide independent component sensitivity variables.
Regenerate the FEM and rerun analyses to use the new property IDs.

In **Analysis / Sensitivity**, component family selections expand into their
independent bay/rib variables, including overridden properties. Reading model
properties converts older shared-component selections and saves the local IDs
with the Study. Individual locations can be deselected. **Run sensitivity**
computes a separate derivative for each selected location; no analysis runs
automatically. Material variables keep their shared scope. Historical tables
retain their recorded shared results until a new analysis is explicitly run;
one shared derivative is never copied or divided among bays.

Sensitivity data offers a **red-negative / blue-positive** palette, with
unit-specific scales fitted to the displayed values. Numbers use at most five
significant digits; CSV retains full precision. Units sit beside the scales.

**Display / Axes & labels** includes RBE3 component, weight and UM markers.
**Global axis tip labels · x / y / z** labels the BASIC reference directions.
Under **Display / Loads&Constraints**, **Glow all constraints** adds a halo
to visible constraint markers; opaque model surfaces still occlude them.
**Constraint size ×** scales those markers independently of loads and other
symbols. Green y and blue z constraints use distinct saturated colors.
These display settings are saved in the Study. **Inspect / RBE3 elements**
includes aerodynamic, engine and imported RBE3 connections. Archived results
that omit RBE3 weights or local constraint frames identify that information
as unavailable.

**CELAS properties and coordinate axes** labels visible springs with their
element ID, PELAS property or directly specified stiffness, and each endpoint's
DOF and GRID displacement coordinate system (CD, type and parent). Scalar or
grounded endpoints have no spatial axis; stiffness values use source deck units.
**Display / Appearance** can draw CELAS components as symbolic cylinders,
colored x red, y green and z blue in each endpoint's coordinate system.
The adjacent **Radius** input sizes these display symbols independently of
other markers: metres for generated models, unconverted source length units
for imported decks. The default is 0.01; the setting is retained in Studies
and changes no spring stiffness or physical dimensions.
The **Loads** dropdown contains Visualization, VLM settings and Load plots.

**Loads → Load plots** provides taller graphs that grow when the form is
maximized. **Light mode** switches the graphs, axes and controls to a light
background with contrasting curves; the display choice is saved with the Study.
Each graph identifies its own visible curves with a colored legend and a short
quantity definition. Resultant curves distinguish **Aerodynamic**, **Structural
inertia**, **Fuel inertia** and **Total**. Total remains the algebraic sum of all
applied contributions, including curves hidden by the display selector. Vertical
shear is the global-Z force outboard of the cut; bending and torque are the
outboard-load moments about global X and Y at the cut reference. Positive
moments follow the right-hand rule. The lift graph identifies the applied
section lift and the dashed equal-lift ellipse separately.

Each graph has an **Export SVG** button. Its vector file includes the selected
case, title, axes, units, visible curve legends and definitions, using the
current light or dark theme. Lift exports also include the aerodynamic
coefficients and equal-lift ellipse. Exports remain editable and sharp at any
size, and flag data from an older mesh when parameters have changed.
**Vertical grid** shows or hides spanwise grid lines in every graph. Enter
**Spacing (m)** to place lines at multiples of that distance along global y;
leave it blank for automatic spacing. These choices are saved with the Study
and included in SVG exports. A warning replaces the vertical grid if a spacing
would require more than 400 lines; increase it or return to Auto.

In **Loads → Load plots**, **Section lift coefficient × chord · cₗ c [m]**
overlays a dashed elliptical reference with the same signed total lift as the
selected case. Both traces are strip averages: the ellipse is integrated over
each actual strip, including nonuniform VLM spacing, rather than sampled at
its centre. Negative lift reverses the reference; zero net lift gives a zero
reference. The load multiplier scales both curves. The reference uses the full
aerodynamic semi-span, even where the structural box stops before the tip.

For VLM cases, the plot also shows the full-wing lift coefficient `CL`, induced
drag coefficient `CDi`, aspect ratio `AR = span² / area`, and **inviscid span
efficiency** `e = CL² / (π AR CDi)`. `CDi` comes from the VLM far-wake calculation;
these aerodynamic coefficients precede the structural load multiplier. The
efficiency is the inviscid counterpart of the Oswald factor, without a fitted
viscous/profile-drag correction. An ideal planar elliptical loading has `e = 1`;
nonplanar configurations are not artificially capped at 1. See
[NASA's induced-drag explanation](https://www1.grc.nasa.gov/beginners-guide-to-aeronautics/induced-drag-coefficient/).
Prescribed-load cases still show the equal-lift reference, but do not invent a
drag coefficient or efficiency. Undefined ratios, including zero lift with
zero induced drag, remain unavailable.

SOL105 results include the actual **SOL101 preload** as a separate analysis
alongside buckling modes. Export recovers requested stress, force and reaction
fields from the retained static state without repeating the equilibrium solve.
Older outputs may contain only preload displacements. Eigenmode amplitudes
remain normalized independently of static deformation.

The complete application source and browser libraries are in this directory.
Run setup once to prepare the shared Julia environment, then open the app launcher.

## Install and start

Read the [illustrated JFEM-Boxer user's guide](../../Reference_documentation/00_Getting_Started/jfem_2026_fgen_user_guide.pdf)
for the complete workflow with screenshots.

Install **Julia 1.13 or newer**, download and extract this repository, then open a terminal in the folder containing `Project.toml`.

```sh
julia --project=. utils/julia_tools/install_julia_packages.jl
julia --project=. APPS/JFEM-Boxer/JFEM-Boxer.jl
```

The single shared setup is at the repository root (`setup.cmd`, `setup.sh`, `setup.command`).
The installer prepares
one root environment and verifies JFEM, JFEM-Boxer, PANDEATOR and the static viewer.
Normal setup automatically reuses a compatible image or builds one after checking
available RAM. It preserves memory headroom during the build. If resources are
insufficient or image construction fails, setup reports the reason and continues
without it. No manual image-build decision is needed. A build can take an hour
or longer, so keep the console open. With the fallback, first-use compilation
can occur when the app starts or a new calculation is requested; the running app
and workers retain compiled methods. All apps use the same package versions,
source tree and features in either mode.

Boxer listens only on `127.0.0.1` and starts with port 8080. If that port is
busy or reserved, it tries up to 20 neighboring ports and then asks the
operating system for an available port. Use `--port 0` for automatic selection
from the start. If the browser does not open, use the actual web app URL
printed in the terminal.
Keep its terminal open while using it. Stop the server with Ctrl+C in that terminal.

After central setup, use this app's operating-system folders:

- Windows: `Windows/JFEM-Boxer.cmd`.
- Linux: `sh Linux/JFEM-Boxer.sh`.
- macOS: `Mac/JFEM-Boxer.command`.

The repository may be cloned to a different folder name, including a path with
spaces. JFEM-Boxer uses the enclosing OpenJFEM source and the repository root
Project/Manifest. Keep the complete checkout together.

Useful command-line options, from the repository root:

```sh
julia --project=. APPS/JFEM-Boxer/JFEM-Boxer.jl --port 8090 --no-browser
julia --project=. APPS/JFEM-Boxer/JFEM-Boxer.jl --reference
julia --project=. APPS/JFEM-Boxer/JFEM-Boxer.jl /path/to/my_wing.toml
```

Without a specified input, the first start creates a writable
`input/wing_input.toml` from the built-in parameter defaults.
Later starts retain that input. Generated decks, caches and solver jobs go under `output/` by default.
Relative output paths are resolved from this application directory.

Internet access is needed for initial Julia dependency installation. The normal
viewer uses bundled JavaScript. NACA profiles work locally; downloading a new
UIUC database profile or importing remote resources requires access to its
source. Previously embedded airfoil and reference data travel with a saved Study.
See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for vendored components and
optional external-resource details.

## First study

For a new Study, **Short text** accepts an optional name, assignment ID or
classification such as `CONFIDENTIAL`. Enable its watermark immediately or
change the text and visibility later in **Display / Axes & labels**. The
identifier is saved with the Study and appears in 2D/3D views and SVG exports.
The Save study form shows the linked filename and, when available, its full
path with a **Copy** action. Use the system Save dialog to select a file with
an accessible full path; browser file pickers expose only the filename.

New shell minimum gauges start at **1.5 mm**. Saved Studies keep their
explicit property values and local sizing overrides.

1. In **Study Options**, choose **Start new study**, **Load last study**,
   **Open existing study**, or **Read Reference file**.
   **Open existing study** shows the same newest-first catalogue as
   **Project / Load Study**, with all studies previously saved or opened at
   this browser address. Open a linked disk file or its identified stored copy,
   or use **Browse for a Study** to select another file. Closing the catalogue
   returns to Study Options; cancelling Browse leaves the list available.
2. Define the planform, airfoils, spars, ribs and optional leading-edge mesh.
   Planform edge perturbations refine the aerodynamic outline; spar perturbations
   define the structural spar paths independently.
   **Structure / Stringers** sets root and closing pitch, internal spars,
   path directions and the normalized **Run-out threshold**.
3. Use **Model / Structural Mesh** to create or refine the FEM. Geometry previews
   update with Live mesh either on or off. Live mesh rebuilds the FEM after valid
   edits; with it off, press **Create FEM** explicitly. Geometry and mesh locks
   help retain the layout while assigning properties.
   **Vertical elements: spars, ribs and leading edge** is a shared positive
   integer (default 3). Refinement retains common nodes at the front-spar and
   leading-edge interfaces; it does not create disconnected coincident meshes.
   **Leading-edge skin elements, nose to spar** independently sets the chordwise
   shell divisions on each leading-edge skin (2–100, default 8), using the saved
   `leading_edge.chord_elements` key. Spanwise rows still follow Elements per rib
   bay. **Aero chord points** samples the displayed wetted loft and optional
   disconnected aero-shell export; it does not refine structural skins or VLM.
   Leading-edge rib angles are measured from the **local front-spar segment at
   each attachment**, or, with **Rear spar**, from the local rear-spar segment
   at the rear datum of the same rib, toward the nose; 90 degrees is
   perpendicular. The **Override rib** table lists the physical rib number of
   each override. If an
   attachment is exactly at a spar kink, **Spar segment at a kink** chooses the
   inboard or outboard tangent. Individual rib overrides can inherit that choice
   or choose their own side. Root/tip attachments use their only adjacent segment.
   The Spars drawing includes the physical rib datum lines. **Snap to rib** beside
   a perturbation point moves its eta onto the nearest available rib datum while
   preserving delta x/c; it also handles oblique rib datums. This is a one-time
   edit, not a persistent geometric constraint. Eta and x/c field arrows use 0.1
   increments; coordinate labels and committed eta/x/c edits use four significant
   figures. Snapping retains the exact computed station.
4. Define materials, skins, stringers, ribs, spars and leading-edge properties
   under **Model / Properties**. Detached panel tables assign local overrides;
   blank entries inherit the shared values. Rows are stringers, columns are rib
   bays, and P-numbers match the panel display. Geometry and mesh-density edits
   retain these overrides while physical rib/stringer/runout membership stays
   unchanged. Older saved studies migrate their panel identity when opened;
   a genuinely changed panel layout requires reviewing or resetting overrides.
   All property tables color the active field using its actual effective range
   and units, with a choice of palettes. Material fields use named swatches;
   inactive sandwich fields and disabled stiffeners stay neutral. The Leading
   Edge properties tab is enabled after defining a leading edge.
5. Define constraints and cases. Cases include aerodynamic settings, load multiplier,
   fuel state and inertia options. Aerodynamic loads use rib-plane RBE3s; mass
   loads use rib-bay-center references. The default multiplier of 1.5 converts
   specified limit aerodynamic loads to ultimate loads.
6. Use **Analysis / FE Analysis / Run in JFEM**. Open **Results / FE Results** for displacements, shell/bar
   stresses and forces, modes, buckling or linear/nonlinear comparisons.
7. **Save Study** stores the complete model definition, display settings,
   selected portable reference data and synchronized FEM results.
   **Save TOML** exports the text definition.
   The first save chooses a destination; subsequent saves update that linked
   file. **Save Study as…** selects another filename and folder. The Save Study
   button is orange for unsaved definition changes and green after saving.
   Camera, palette and display edits leave its status unchanged; an explicit
   save still captures their current settings. If the browser picker is unavailable
   or blocked, a system Save dialog lets you choose any accessible folder. If no
   system dialog is available or it fails, the app explicitly offers a browser
   download; canceling that offer leaves the Study unsaved. Browser downloads
   use the browser's download settings, so enable **Ask where to save each file**
   to choose a folder. Windows system dialogs are called directly through Julia
   and the Windows Common Item Dialog: no unsigned PowerShell script is executed,
   and no execution-policy changes are needed.

**Autosave**, to the left of **Live mesh**, saves significant definition edits
after they settle, including geometry, properties, loads, notes and selected
design variables. Enabling it makes an initial save to the linked Study file,
choosing a destination if needed. Subsequent background saves keep property
editing available and combine rapid edits. Camera and display changes alone do
not trigger saves. Autosave reuses the browser or system-selected file without
reopening the dialog. System file links last for the running app-server session;
after restarting it, use **Save Study as** to select the file again. If you chose
a download because neither picker was available, Autosave keeps a persistent
browser recovery copy and never downloads repeatedly. Write or storage errors
leave Project orange and explain what remains unsaved.

**Save Study**, **Save Study as** and each Autosave include the embedded shared
2D background image and any local image exceptions, together with their
placement, scale, aspect ratio, opacity, pin and drawing settings. Reopening
the Study restores them without requiring the original image files. Image or
camera edits alone do not trigger Autosave; use Save Study to capture those
changes immediately.

Saving a Study with synchronized FEM results embeds a compressed checkpoint
containing its mesh, load cases, analysis variants, displacement and reaction
buffers, contours and element forces, stresses and strains. Reopening that
Study restores the editable FEM and results, including the data needed for RF
assessment and fixed-load resizing. This works through Save Study, Save Study
as, Autosave and browser recovery copies. Completed analyses mark the Study
as needing a save. A Study saved after geometry, properties or loads have
changed contains the current definition, and a fresh solve supplies matching
results. Existing Studies with no result checkpoint open their geometry preview.

Component minimum gauges, thicknesses and linear section dimensions are
entered in **mm**, including skin, spar and rib webs, spar caps, stringers,
stiffeners, leading-edge shells and movable-surface shells and attachment ribs.
Study and TOML files retain SI metres, so existing saved dimensions load at
their original size. Overall wing geometry and locations continue to use the
units shown beside each input.

The **Deck** tab caches the current deck and lays out large text in contained
blocks, so reopening or resizing does not relayout every line. The complete text
remains searchable, selectable and downloadable. New Write deck or solver output
replaces the cache; pane dragging coalesces viewport resizing to animation frames.
**Find first** (or Enter in the search box) highlights the first literal match
in the displayed case deck, scrolls to it and reports its line/column. Search
ignores case unless **Match case** is checked. Escape clears the highlight.
Large-deck search changes only the matching text chunks; copying/downloading
still gives the original deck text.

The **Project** dropdown groups New Study, Study/TOML reading and saving,
Read Reference, Read Abaqus input, Write deck, geometry export and
configured-input operations.
**Export geometry…** opens the STL/GLB and SolidCraft options. Save Study retains its orange
or green saved-state indicator inside the menu. The Project button is orange
for unsaved definition changes and green when the definition is saved;
navigation and display changes do not affect it.

To create a native CAD model, open **Project → Export geometry… → SolidCraft**
and click **Create in SolidCraft**. The export uses the current Study definition,
including edits made before creating a FEM. Select **Include structure** for
physical shell gauges, ribs, webs and beam sections, **Mirror across symmetry
plane** for the opposite wing half, and **Apply movable-surface deflections**
for the Study's geometric hinge rotations. The local native MCP bridge builds
named loft and extrusion bodies in an isolated construction session. It checks
every expected body for closure and positive volume, then saves a native `.sc`
document before opening it in a separate SolidCraft window. Reopening verifies
the complete body list, volumes, bounds and construction history. The export
displays a selectable full path with **Copy path** and shows the current component,
body count and elapsed time. **Cancel** stops the export. Failed or cancelled
construction opens no partial model. If opening the completed model fails or is
cancelled after saving, its path remains available for opening the `.sc` manually.

Rotating spar-web sections can expose a native stitching warning even when the
CAD command reports success. Boxer checks these members immediately and, when
needed, restores a verified component checkpoint before retrying native capping
with the same original sections. Their gauge, position and geometry are preserved.
For a stringer retry, Boxer translates all sections into a common local
frame and moves the finished solid back to its original position. This
reduces roundoff when capping thin sections far from the origin.
The complete exported model must still pass closure and positive-volume checks.

Install SolidCraft on the computer running the Boxer server. Executables are
detected from PATH, standard installation folders, or `SOLIDCRAFT_CLI` and
`SOLIDCRAFT_APP`. Expand **SolidCraft connection** to enter custom executable
paths. The bridge uses the shared Julia environment and its standard-library
Sockets dependency. Loft profiles sample the authored interpolation, with CAD
dimensions in millimetres and the source Study in metres. The saved CAD metadata
records source provenance, component definitions and any geometric approximation
notes. This export is available for generated wing Studies.

The translucent aerodynamic envelopes and the structural solids are separate
body groups. Envelope volumes overlap the structure. Shells use their total
section gauge, including combined skin/flange regions and their reference
offsets. Engine bodies represent the authored equivalent beam area. Actuator
barrel and rod bodies are schematic symbols at the defined attachment endpoints.

### Chat and MCP control

Click **Chat** in the top bar. The panel has a status line, its header buttons (**Key**,
**Clear**, **Export**, **Voice on**, **Options**, **Help**, close), the conversation, a **Mic** button, a text box and
**Send**. The assistant is Google Gemini, and the only thing it needs is a Gemini
API key. The first time, the conversation shows one message with one field,
**Gemini API key**, and one button, **Connect**. After that the panel connects by
itself whenever it is opened.

Without a key the chat still carries out simple requests such as **set aspect
ratio to 15** or **open Stress Report** with its built-in commands (described
below); one line above the text box says so. The chat uses the same form controls
and handlers as the menus, including their normal validation, minimum-gauge
behavior and unsaved-change prompts.

#### Connect Google Gemini and use voice

**What the key is.** A Gemini API key is a kind of password that lets this page
talk to Gemini on your behalf. It is one unbroken line of letters, digits, dashes
and underscores. Keys made before 2026 start with `AIza` and have 39 characters
(for example `AIzaSy……`, shown here with dots instead of the rest); keys made in
2026 or later can instead start with `AQ.` and be longer. Google does not publish
the format, so this description comes from the keys in use and from user reports;
Boxer accepts either kind and still tries a key of an unfamiliar shape. A key is
not your Google password, not your e-mail address, and not a Gemini or Google One
subscription.

**Get the key in six steps.** The **Help** button repeats them inside Boxer.

1. Open [Google AI Studio · API keys](https://aistudio.google.com/apikey) and sign
   in with your Google account. The first time, accept Google's terms.
2. You are on the **API keys** page. If you arrive elsewhere in AI Studio, press
   **Get API key**, or open **Dashboard** in the left panel and choose **API keys**.
3. Press **Create API key**. New accounts often already have a first key in the
   list; you can use that one and skip to step 5.
4. In the dialog choose a project, or let Google create one, and confirm. A
   project is only the folder Google files the key under.
5. Press the copy icon beside the key. Do not type it by hand.
6. In Boxer's Chat panel paste it into **Gemini API key** and press **Connect**.

The button and page names in steps 1 to 4 are those of Google's documentation on
2026-11-19; the signed-in page itself was not inspected.

**Cost and storage.** Creating a key costs nothing. Google offers free use within
daily limits to eligible accounts (age 18 or older, a supported country, a project
Google accepts); a Google account alone does not guarantee it, and on the free
tier Google may use what you send to improve its products. The key is stored only
in this browser on this computer (`localStorage`), so that you are not asked
again. It is never written into Study files and never sent to the Boxer program:
the page sends it straight to Google. **Key → Forget key** removes it.

**What Connect does.** The browser itself opens a connection to Google's Gemini
Live service (`wss://generativelanguage.googleapis.com/…BidiGenerateContent`) and
asks for the model `gemini-3.1-flash-live-preview`. If Google does not offer that
model to the key, Boxer asks for `gemini-3.8-live` and then for
`gemini-2.5-flash-native-audio-latest`. The Boxer program takes no part in it. While connecting, the status shows the seconds that have passed; if
Google has not answered after 15 seconds Boxer says so instead of waiting. Blanks,
quotes or a line break pasted with the key are removed. Something that is
certainly not a key (a project number, an OAuth client ID or secret, a web
address, an e-mail address) is named for what it is and not sent.

**Using it.** Type a request in your own words and press **Send**, or hold **Mic**,
speak, and release. Gemini answers by voice, the conversation shows the same
answer as text, and the request is carried out through Boxer's own menus and
inputs; every action is listed in the conversation, and a name that fits several
inputs is asked about, not guessed. **Stop** ends the request by closing the
session; the next message opens a new one, which is handed the last messages of
the conversation. If you edit the Study by hand while Gemini is working, its
pending action is refused.

**Gemini works by itself.** Asked to do something, Gemini carries it out in the
same reply and then reports what it did and which values it assumed. A missing
detail is filled with a sensible approximate value ("add two engines like those of
an A380", "make this wing look like a 787 wing", "make the skins a bit thicker");
the report names the assumption so that it can be corrected. When Boxer refuses a
table, the refusal carries what the Study holds for it, and Gemini corrects the
request without asking. Gemini still asks before it replaces, opens or deletes a
Study or starts an analysis that was not requested.

**When Gemini asks a question,** it waits for you. Buttons under the question give
the short answers: **Yes** and **No**, or the alternatives the question names, and
**Decide for me**, which tells Gemini to choose sensible approximate values itself
and carry on. The message box stays free for a written answer.

**The status line** under the conversation says what is happening at each moment:
the step Boxer is carrying out (for example *Setting "Sweep" in Boxer*), *Step done ·
waiting for Gemini to continue*, or *Gemini is writing its reply*, with the time
passed and **Stop**. To be asked first instead, untick "Gemini decides by itself" in the Key
view under "Advanced options".

**The record of the conversation.** Boxer keeps what was asked, what Gemini was
told (its working rules, the Study summary and every message) and what it answered,
each tool call with the result it was given, the entries Boxer wrote into the
conversation, and what happened to the connection. **Export** in the panel header
saves the record as a `.jsonl` file (one JSON entry on each line) for assessment.
The Boxer program also appends every conversation to
`output/chat_conversations/boxer_conversation_<date>_<time>_<id>.jsonl`. The record
stays on this computer, never contains a key (a key typed into a message is
replaced by `[key]`) and holds no sound. It can be switched off or deleted in the
Key view under "Advanced options", "Record of the conversation"; files already
written stay in the folder until they are deleted there.

**When the panel is left idle.** Google closes a Gemini session that has not been
used for about two minutes. Boxer leaves it closed and the header shows "Gemini ·
connects when you send a message"; the next message, or the next press of Mic,
opens a new session, which is handed the last messages of the conversation. Nothing
is connected while nothing is asked.

**Gemini's voice.** "Voice on" in the panel header switches Gemini's voice off, and
"Voice off" switches it on again; the choice is remembered in the browser and is the
same switch as "Speak replies aloud" under "Advanced options". With the voice off
nothing is played and the reply is shown as text only (the written copy is switched
on with it). Google's Live models answer by voice only and refuse a text-only
session, so a silent reply takes as long as a spoken one.

**Airfoils.** Boxer generates NACA 4- and 5-digit sections itself; every other
section is a table of coordinates. Asked for a section such as "a NACA 64A415 at the
root", "a supercritical tip, 12 % thick" or "the airfoils of a Boeing 737", Gemini
searches the UIUC airfoil database by file name (`find_airfoils`) and applies the
profile, or the nearest one of the same family, with `set_airfoil`, at the root, the
tip or an intermediate section. When the database holds the profile only in another
thickness, the section is scaled to the thickness asked for with the Loft thickness
table and keeps its camber; the other sections are listed in that table with the
thickness they have, so that only the requested section changes. Coordinates can
also be dictated or pasted ("x z" pairs from the trailing edge over the upper surface
to the nose and back, or the two surfaces one after the other); they pass the same
checks as a coordinate file and are stored in the Study as `typed_<name>.dat`. The
conversation states the profile that was set with its measured thickness and camber.
A name that is not a 4- or 5-digit code is not accepted in the airfoil code box,
because an invalid code there blocks every later change of the Study.

**Tables of points and what Boxer checks.** Gemini is told how the planform is
built (base trapezoid plus leading- and trailing-edge perturbation points, spar
points) and changes a table of points as a whole: "add a yehudi to the trailing
edge, 30 % more chord at the root, kink at 35 % of the semispan", "add a point at
15 % span, 20 % aft", "remove the point at 15 % span". The conversation shows the
new table. When Boxer refuses a change, its own reason is shown and passed to
Gemini (for example that the root and tip rows stay at eta 0 and 1). Boxer also
compares what Gemini says with what was actually carried out: if a reply announces
a change but no action ran, a **Boxer check** entry says that nothing changed and
Gemini is asked once to make the change.

**Looking up public data.** Ask Gemini to “look up the span”, “use internet data”, or “check that online”. Boxer sends the search phrase to Google and displays the returned sources. If Google’s text and voice search services cannot supply a grounded answer, Boxer can retrieve public Wikipedia excerpts and link to the articles. A request specifying Google uses Google alone. An explicit request to work offline skips the lookup. Gemini labels values supplied from memory as estimates. Review the cited material for the quantities and units you intend to use.

**Creating a native CAD model.** Ask Gemini to “create the model in SolidCraft”. It starts the same export as **Create in SolidCraft**, using the current Study and export settings. Chat can read the job’s progress, verified solid count, saved file path and any error. If opening the SolidCraft window fails after the file was saved, the export status retains the path.

**When Google drops a session.** Google ends a session by itself after some
minutes, and its voice service sometimes closes an accepted session in the middle
of a conversation, answers with nothing, or stops answering. Boxer then connects
again by itself. A request that had not changed anything yet is sent again, up to
twice; a request that had already carried out an action is never repeated, and
Boxer says how many actions were done so that you can check the result and send
what is missing.

**If it does not connect.** The message states what happened, shows Google's own
close code and words, and offers one action. **Copy details** copies a short
report (time, stage reached, close code and reason, model, the length and prefix
of the key but never the key) that you can send to us.

| Message | Meaning and what to do |
| --- | --- |
| Google did not accept this key (close code 1007) | The key was not copied completely or was deleted in AI Studio. Copy it again with the copy icon and paste it again. The rejected key is removed from the browser. |
| Google refused this key / permission denied (close code 1008) | The key exists but may not use Gemini, or its project needs verification. Create a new key with **Create API key**. |
| The key's allowance is used up | The free daily limit is reached. Wait; it resets at midnight Pacific time. |
| The browser could not reach Google (close code 1006) / Google did not answer | Check the internet connection. A firewall, VPN or ad blocker may be blocking Google; try another network. |
| Google did not accept the assistant model / anything else | Press **Copy details** and send us what it copies. |

Codes 1007 and 1008 with these reasons were recorded from Google's service on
2026-11-19 with an unknown key and with no key.

#### Without a key: built-in commands

Built-in commands understand everyday phrasings of five kinds of request:

| You want to | Examples |
| --- | --- |
| Change an input | **set aspect ratio to 15**, **make the aspect ratio = 15**, **use an aspect ratio of 15**, **put 2,5 mm as upper skin thickness**, **aspect ratio 15**, **I want the sweep to be 25 deg** |
| Change it relative to now | **increase the sweep by 2 deg**, **reduce upper skin thickness by 10%**, **double the rib pitch** |
| Switch an option | **hide wake filaments**, **turn wake filaments on** |
| Run a menu action or open a view | **create FEM**, **run the analysis**, **open Stress Report**, **go to the materials tab** |
| Read or find | **what is the aspect ratio?**, **find skin thickness inputs**, **show Study status** |

Verbs such as set, make, change, put and use are interchangeable, as are `=`,
`to`, `of` and `at`. A decimal comma is accepted (`0,3`). A value with a unit is
converted to the unit the input shows (`0.003 m` becomes `3 mm`, `0.5 rad` becomes
degrees); a unit that does not fit the input is refused with an explanation.
`1,200` is refused as ambiguous between 1.2 and 1200. Names may be partial
(**taper**), plural, abbreviated (**AR**), common synonyms (**rib spacing**,
**top skin gauge**) or slightly misspelled (**asect ratio**); when a misspelling is
corrected the reply says how the name was read. Several requests can be joined
with **and** or **;** when every part names something unambiguously.

Nothing is guessed. If a name fits several inputs or actions, the chat lists them
with the value already filled in and you choose. If nothing fits, the reply states
how the request was understood, lists the closest names, shows two requests that
work in the current Study and changes nothing.

#### Advanced options

**Key → Advanced options** is one folded section. Nothing in it is needed for
Gemini.

- **Which assistant answers.** *Gemini, directly from this browser* is the
  standard way described above. *Gemini through the Boxer program* sends text
  requests through Boxer's server to Google's `generateContent` service, with a
  choice of model and the **Record voice** / **Read last reply** controls; the key
  and messages then pass through the Boxer program on this computer. *Ollama on
  this computer* and *Other AI server* (OpenAI-compatible, for example LM Studio
  at `http://127.0.0.1:1234/v1`) use a model you run yourself; it must support
  tool calling. *Built-in commands only* never contacts an AI.
- **Gemini from this browser.** A model name to use in place of Boxer's own
  choice (leave it empty), the voice that reads replies, whether replies are
  spoken at all, and whether replies are also shown as text (on by default). If
  Google refuses the written copy, Boxer switches it off and connects without it.
- **Gemini through the Boxer program.** **Connect** lists the models the key may
  use, selects a current general model and tests it in two short steps: a plain
  request (12 seconds at most) and a request that carries Boxer's actions (20
  seconds at most). At most two models are tried. A model that does not answer is
  reported with the step that was silent; previously this could wait a full
  minute. A model you select yourself is tested alone and never replaced. Server
  defaults can be set with `BOXER_CHAT_PROVIDER`, `BOXER_CHAT_URL`,
  `BOXER_CHAT_MODEL` and `BOXER_CHAT_API_KEY`; `GEMINI_API_KEY` or
  `GOOGLE_API_KEY` are also read for Google. `BOXER_CHAT_TRANSCRIPTION_MODEL` and
  `BOXER_CHAT_SPEECH_MODEL` preset the two voice models of this mode.

A key typed for *Other AI server* is kept only in the page's memory. Keys are
never written to the Study or to the connection discovery file.

The assistant can be checked without opening Boxer. These use local stand-ins for
Google and never contact it:

```sh
node APPS/JFEM-Boxer/test/boxer_live_browser_test.cjs
node APPS/JFEM-Boxer/test/boxer_chat_language_test.cjs
node APPS/JFEM-Boxer/test/boxer_chat_browser_test.cjs
node APPS/JFEM-Boxer/test/boxer_google_voice_browser_test.cjs
julia --project=. APPS/JFEM-Boxer/test/boxer_chat_server_test.jl
julia --project=. APPS/JFEM-Boxer/test/boxer_google_test.jl
```

The browser checks need Playwright: `WINGFEGEN_PLAYWRIGHT_MODULE` names its module
directory, and `CHROME_BIN` selects an installed Chrome or Edge when Playwright's
own browser is not installed.

Two optional checks talk to the real Google service and are never part of the
tests. Without a key they only record how Google rejects an unknown key. With a
key in the named environment variable they make one real exchange, use a little
of the key's allowance and never print the key:

```sh
node APPS/JFEM-Boxer/test/boxer_live_real_check.cjs                 # the standard browser-direct path; key in BOXER_GEMINI_LIVE_KEY
julia --project=. APPS/JFEM-Boxer/test/boxer_google_live_check.jl   # Gemini through the Boxer program; key in BOXER_GOOGLE_LIVE_KEY
```

Actions appear with progress and elapsed time. **Stop** ends the current chat
request and prevents subsequent tool calls. A solver or export already started
continues until its existing **Stop** or **Cancel** action is requested. Chat reports
dispatch and analysis completion separately. File dialogs and existing confirmation
forms can still require your interaction. Fixed-load RF resizing remains an estimate
until the updated FEM is analyzed again.

If you replace the Study or edit its definition while an AI reply is pending,
stale actions stop and the chat asks for a new request. Camera changes remain
available. Opening a different Study and completing an existing dialog form a
workflow boundary; send the next request after that action finishes.

**What an assistant can do.** Gemini in the chat and a program connected through
MCP have the same tools, and through them everything Boxer offers:

| Tool | What it does |
| --- | --- |
| `get_state` | Study, progress of the analysis, results summary |
| `list_actions`, `invoke_action` | every menu action, view and button; an action lists the arguments it takes |
| `list_inputs`, `set_input` | every input of every form, in the units it shows |
| `get_parameters`, `update_parameters` | any value or whole table of the Study by key (load cases, engines, points, sections) |
| `navigate`, `inspect` | open a view; select an element, node or property |
| `read_view`, `read_reserve_factors` | the report, table or log that is shown; the calculated reserve factors |
| `find_airfoils`, `set_airfoil` | UIUC database search; NACA code, database profile or typed coordinates |
| `run_analysis` | start the structural analysis with a stated solution |

`run_analysis` takes the solution: 101 static, 103 normal modes, 105 buckling, 106
nonlinear static, and sets the Study's Solution to it before the run. A new Study is
set to 103, so the solution is never left to that setting: a request about load
cases, a load factor or g case, stresses, deflections or reserve factors runs 101,
and so does "run" after load cases were generated or changed. In the chat, a call
whose solution does not fit the words of the request is refused with the solution
to use. The MCP bridge adds `list_clients`, `get_operation` and `cancel_operation`;
Gemini adds `web_search`.

**Connecting Codex, Claude or another AI program (MCP).** Press **Options** in the
chat header. The view explains the bridge and gives the steps for each program,
with one Copy button each:

| Program | What the button copies | Where it goes |
| --- | --- | --- |
| Claude Desktop | the `mcpServers` JSON entry | Settings, Developer, Edit Config (`claude_desktop_config.json`), then restart |
| Claude Code | `claude mcp add --scope user jfem-boxer -- ...` | paste into a terminal; `/mcp` then lists it |
| Codex (OpenAI) | a `[mcp_servers.jfem-boxer]` block | the end of `.codex/config.toml` in the user folder, then restart |
| Others (Cursor, VS Code, Gemini CLI) | the same JSON | the program's MCP server settings, connection type stdio |

Keep the Boxer program running and its browser tab open: the AI program works
through that tab. The copied text selects the current Julia executable, this
repository's shared project, `BoxerMCP.jl` and the connection file
`output/.wingfegen/boxer_mcp.json`. It contains no bearer token. Boxer rewrites that
file at every start, so the setup is done once and keeps working after a restart;
copy again only after moving the Boxer folder or changing the Julia installation.
With two Boxer programs running, the AI program reaches the one started last. The
copied configuration starts `BoxerMCP.jl` directly;
Windows needs no additional MCP batch launcher. Optional manual launchers remain
at `Linux/JFEM-Boxer-MCP.sh` and `Mac/JFEM-Boxer-MCP.command`. They connect to an
already running Boxer server. The bridge accepts `--discovery FILE` for a specific
server; the default is `output/.wingfegen/boxer_mcp.json` in the app. A launcher
using that default follows the latest server and only needs reconnection after
Boxer restarts.
The bridge waits up to 300 seconds for an HTTP reply to accommodate first-use
Julia compilation. Adjust this with `--timeout SECONDS` or
`BOXER_MCP_TIMEOUT_SECONDS`. This is a connection wait and does not limit an
analysis run. Clients that request MCP progress receive elapsed-wait notices.
Commands are not automatically repeated after an uncertain timeout.

MCP tools discover the open browser clients, current Study, available actions and
input definitions, then invoke actions, edit inputs, navigate, inspect entities and
track or cancel queued operations. If several browser clients are open, select the
intended `client_id` explicitly. A queued operation's completion means the browser
handled that command; inspect the live Study state for solver, aerodynamic or export
completion. Existing form values use their displayed units, while structured
`update_parameters` edits use canonical model units, including metres for lengths.
Search input definitions before editing. Structured edits are validated together
and preserve the current mesh/results for the normal dirty-state and resizing workflow.
The curated **Read current view** action reads visible cached report text,
tables and logs without starting a calculation. **Read calculated reserve factors**
provides a structured, paginated view of the cached RF assessment.

The native bridge uses newline-delimited JSON-RPC over stdio. The local HTTP
endpoint is `/api/mcp`, with bearer authentication and protocol/session negotiation
for MCP versions 2025-11-25, 2025-06-18 and 2024-11-05. It accepts JSON responses
without a server-push event stream. Discovery files use fresh per-server tokens and
are removed when that server stops. Neither chat nor MCP accepts arbitrary Julia,
JavaScript or shell code. No separate Julia environment is needed.

Protocol and provider references are the
[MCP transport specification](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)
and [Ollama tool calling documentation](https://docs.ollama.com/capabilities/tool-calling).

**New Study** restores a clean definition and its geometry preview without
constructing or validating a FEM. Physical geometry and property checks run
when **Create FEM** or an analysis is requested, so a new definition can be
opened and edited without waiting for numerical mesh preparation.

Recent-study actions include explanatory tooltips. **Open latest disk file**
reads the linked file, including changes made outside this browser. **Open
stored copy** opens the last saved or loaded browser snapshot, useful when the
disk file is unavailable; it does not link that snapshot for disk overwriting.
**Relink file…** selects the file again after it moves or browser access is lost.

Manual **Save Study** and **Save Study as…** offer an optional change/intent
comment and show previous comments. Each successful save appends changed,
nonempty text with its timestamp; canceled or failed saves do not append it.
Autosave remains silent. **Show comments** in the recent-study list previews
the stored copy without loading it. Opening a selected file also previews that
file's comments before **Load Study**, so the current model can be kept intact.

An undefined **Fuel tank** has a grey tab label and a **Create Fuel Tank** button.
Click it to enable the full tank form. The **Dimensioned plan view** draws wet
tank bays and marks dry/vent bays along the actual rib and spar boundaries.

**Plan View** is blue when a generated lifting-surface drawing is available and
disabled for imported Reference decks. Panel isolation, explosion and panel-property
tables are unavailable when the model has no stiffened panels.

### Read an existing Reference deck

**Project / Read Reference** opens a complete `.bdf`, `.dat` or `.nas` deck
using the native JFEM parser. By default, **Browse** selects a file on the
JFEM-Boxer computer, or you can paste its full path. INCLUDE files are read
automatically relative to their containing files. The former 32 MiB import
limit is removed. Import progress shows elapsed time and the current stage;
errors remain fully visible in the import dialog.

For `.inp` and `.inp.gz` files, automatic detection looks at the first
non-comment record to distinguish Nastran cards from Abaqus keywords.
An explicit format choice persists when you browse for another file. The
reader accepts a UTF-8 byte order mark at the start of the main file and
at the start of each included file.

Opening another BDF starts with a fitted isometric view, default entity
visibility, expanded lists and fresh case/result/sensitivity selections. Filters,
external references and analysis results from the previous model are cleared
only after the new deck loads successfully. A failed import leaves the previous
model available. Opening a saved Study restores its saved display settings.

Use **Browse** to choose a deck or folder with the Windows, macOS or Linux
desktop chooser. On Linux, Boxer uses KDialog or Zenity when available.
The import form also accepts a local path. **Read deck** resolves INCLUDE
files relative to the selected model. Under **Solve → Analysis**, the
**Results folder** field lets you browse or enter an output directory.
Parser preparation
starts while you choose the file, with a stage and timer. The first import can
include Julia package loading and compilation; later imports reuse the parser.
The import-only worker loads the parsers, model definitions and viewer support
without starting the numerical solver or loading its analysis/export pipeline.
It stays warm for subsequent imports; **Run in JFEM** starts or reuses the
separate analysis worker when a solve is actually requested.
The Log reports source/INCLUDE reading, parser startup, native model creation,
viewport conversion and delivery separately. Preparation runs no analysis and
does not modify the current Study.

The previous complete model remains on screen while the new one is decoded
and prepared. Geometry, property visibility and camera are committed together;
an import error restores the previous view. Logs separate transfer, decoding
and viewport preparation. Large imported property groups use preallocated axis
buffers, and viewport material/visibility updates are batched to avoid repeated
whole-model work. These optimizations preserve element/property identities,
case-specific constraints and loads, and inspection data.

Large imported models retain their individual property groups for visibility and
inspection, while sharing bounded GPU geometry batches. Entity lists are paged
instead of creating thousands of controls at once. Binary arrays and repeated
material records share transport storage; native model data is restored only
when a later backend operation needs it. Import still includes building material
and composite constitutive data, preparing viewer geometry and caching the model.
These stages can exceed the time spent reading and parsing a large deck; the
stage timings in Log distinguish them from file I/O and from an analysis solve.
Fit view and context planes use the connected structural extent by default, so
distant orientation or unused GRIDs do not dwarf the model. Showing all GRID
markers includes their full source extent; no source nodes are removed.

The form needs only the main file on your computer; no model-folder selection
is required. Missing files and cyclic INCLUDE dependencies are reported.
A local import is saved as a self-contained expanded source in the Study, so
reopening does not depend on the original file locations. **Study Options**
also offers **Read Reference file** directly at startup.

**Loads / Cases** displays imported case-control settings, selected load sets,
equivalent nodal loads and the source-card inventory. **Model / Constraints**
displays the selected case's effective SPC constraints, prescribed values,
source sets and GRID displacement coordinate systems. Both selectors update
the viewport. Click a GRID in the tables to inspect its conditions and results.
Tables can be filtered and paged for large models. Constraint cones and rotation
boxes follow each GRID's displacement axes, including non-BASIC coordinates.

#### Global Loads

Open **Utils / Global Loads** (formerly **Global Forces**) or use the shortcut in
**Display / Loads&Constraints**. Choose a BDF load case. The **Load set**
selector offers three ways to inspect the model.

- **Active case** follows the selected subcase, including nested LOAD factors
  and SOL 105 static preloads. Changing case restores this mode.
- **SID** shows the original cards in one source set without LOAD combination
  factors. For a bulk deck without case selections, the first SID opens by default.
- **All load sets** superposes the original load cards across all sets once,
  including sets unused by any case. A SID reused by several cases still counts
  once. Treat this as a visual check when sets represent alternative conditions.

Select **All loads** to include every supported mechanical family in that
selection, or filter by card type. The filter applies to the viewport,
totals and diagrams. **Resultants by load type** compares contributions
about the same reference.

| Source cards | Contribution to the selected case |
| --- | --- |
| FORCE, FORCE1, FORCE2, MOMENT, MOMENT1, MOMENT2 | Point forces and couples in BASIC axes. Direction comes from the source coordinate system or the referenced GRIDs. |
| SLOAD | For a GRID, the force acts along the first translation axis of its displacement frame. A scalar point has no 3D direction. See the [SLOAD reference](https://damassets.autodesk.net/content/dam/autodesk/external-assets/support-articles/autodesk-inventor-nastran-2024-offline-help/Autodesk-Nastran-Solver-2024-Reference-Manual.pdf#page=604). |
| PLOAD, PLOAD2, surface PLOAD4 | Signed surface pressures, integrated by face. Coincident pressures are added once in the total. |
| PLOAD4 LINE | Edge tractions on linear triangular and quadrilateral shells. |
| PLOAD1 | Point and linearly distributed forces or couples on CBAR and CBEAM. Letter codes ending in E use the element frame. Other letter codes use BASIC axes. See the [PLOAD1 reference](https://help.autodesk.com/cloudhelp/2020/ITA/NINCAD-Reference/files/GUID-AFBA046E-264F-44B5-8256-3357349127C9.htm). |
| GRAV, ACCEL, ACCEL1, RFORCE | Equivalent forces and couples from the model's mass properties. Spatial ACCEL uses interpolation between table entries and holds the nearest endpoint outside the range. See the [MSC ACCEL reference](https://help-be.hexagonmi.com/bundle/MSC_Nastran_2021.1_Linear_Static_Analysis_User_Guide/raw/resource/enus/MSC_Nastran_2021.1_Linear_Static_Analysis_User_Guide.pdf?save_local=true#page=274). |

This is a static mechanical load inspection tool. No solve is needed.
Thermal strains, prescribed displacements, constraint reactions, scalar
points and transient or frequency-dependent excitations are outside the sum.
Review the warnings and the source inventory for skipped or unsupported
entries. Inspection support can exceed solver support. In particular, check
the native beam solver's local-axis convention before analysing PLOAD1.
The equivalent nodal overlay in Display is independent and never added to
the authored loads a second time.

Use **Line** and **Value** independently for each quantity. Each line starts
at its application point and extends along the signed vector. **Scale ×**
changes only its displayed length. The numbers use the deck's units and
global BASIC X, Y, Z axes.

| Quantity | Default display |
| --- | --- |
| Pressure | Gold lines show signed face means. The independent contour shows corner values and preserves jumps between faces. |
| Applied force | Cyan lines show individual forces and net pressure force per element. **Pressure forces by element** lists components and magnitudes by ID. |
| Applied moment | Orange lines show point couples, including equivalent couples for distributed line loads and offset masses. |
| Total force | The green line shows the sum of all selected forces at the moment reference. |
| Total moment | The violet line shows the right-hand moment vector about the reference in force times length units. |

**Color lines by value** uses the palette selected on any Global Loads
legend. Pressure lines share the signed pressure scale with the surface and
section plots. Force and moment magnitudes have independent limits. Select
**Component values** to read the signs of individual components.

Enter a constant in **Subtract pressure** to inspect **p − p₀**. The default
is zero. Coincident parallel pressures are combined before subtracting the
constant once per field. The adjustment updates the lines, contour, sections,
element forces, moments, equivalent point and integration diagrams. The
breakdown lists the adjustment separately from authored contributions.
Other load families, the input deck and the FE analysis stay unchanged.

Under **Global vector components**, select **Off**, **Force**, **Moment** or
**Both** independently for X (red), Y (green) and Z (blue). Each component
uses the scale of its corresponding total and starts at the moment reference.

Enter **Moment reference** coordinates in model length units. The XYZ triad
moves to this point. **Reset to origin** restores (0, 0, 0). Changing the
reference from O to R gives **M(R) = M(O) − (R − O) × F**. A zero vector
retains its numeric value.

The yellow cross marks the fixed point **P** on the central axis closest to
the global origin. **Show equivalent point** controls its visibility. For
a nonzero force, **P = (F × M(0)) / |F|²**. When the total moment vanishes
at P, it vanishes everywhere on the line through P parallel to F. If a
parallel free moment remains, Boxer reports it and marks the minimum-moment
point. With zero resultant force there is no unique point and the cross is hidden.

Integration uses the undeformed surface, local oriented area vectors and
interpolated corner pressures. Positive shell and GRID polygon pressures
follow their node ordering. Positive solid pressures point inward. A specified
direction is transformed into BASIC coordinates. The integration retains the
moment of varying pressure even when the net force is zero. GRID polygons
without a unique owning element appear under their grid IDs and contribute
once to the total. Display deformation moves the face and element anchors.
Hiding elements, filtering the table and scaling lines leave totals unchanged.

Expand **Force, shear, bending and torsion diagrams**. The axis has its own origin
**O** (default 0, 0, 0) and direction (default 0, 1, 0). **Use moment
reference** copies the current reference into O. Enter any nonzero direction
to define the positive unit vector **n**. Turn on **Show axis** to check
the direction and station zero in the viewport.

Alternatively select **Two points · A to B**. A is station zero and B sets the
positive direction. Enter XYZ coordinates or drag the A and B handles in the
viewport. A drag keeps the selected point at its current depth. Rotate the
view to change depth, release to update the diagrams or press Escape to cancel.
**Place both points in view** brings off-screen handles into the current view.
The two points must be distinct.

At station **s**, the cut passes through **P = O + s n**. The curves sum
external loads on the positive side of that cut. For each force **Fᵢ**
at **xᵢ** with applied couple **Cᵢ**, the moment contribution about P is
**Cᵢ + (xᵢ − P) × Fᵢ**. Crossed line loads and pressure faces are integrated
over the retained portion. Signed torsion is **T = n · M(P)**. The bending
vector is **B = M(P) − T n**. Reverse the direction to integrate from the
opposite end. The sign convention reports the applied loads on the retained
part. Balancing section reactions have the opposite sign.

Use **Stations** for 2–2001 equally spaced cuts (default 81). Extra samples
capture station zero, line endpoints and both sides of concentrated loads.
**Inclusive** includes loads on the plane and **outboard** excludes them.
Pick a magnitude or a signed BASIC component for force and bending.
Choose **Shear** in the force selector to plot the force magnitude
perpendicular to the unit integration axis, **|V| = |F × n|**. Move
the cursor across any curve or use the arrow keys to inspect all three
curves together. **Maximize** expands the charts. **Export CSV** saves all
station values, components and the axis definition in deck units.
**Light mode** switches just the diagrams to a white background.
**Export SVG** saves all three plots together. Use **SVG** on a single plot
to save it separately. The files retain the displayed components, selected
colors, case or load set, load type, axis and origin. Saved Studies restore
the plot selections, light mode, component lines, pressure offset and axis definition.

**Pressure sections** in **Utils / Global Loads** draws the pressure distribution
along parallel cuts through the loaded surfaces. Turn on **Show pressure
lines**, then enter the plane array in global coordinates.

| Setting | Default | Meaning |
| --- | --- | --- |
| Normal X, Y, Z | (0, 1, 0) | Direction perpendicular to each plane. Boxer normalizes this vector, so the default produces XZ sections. |
| Origin X, Y, Z | (0, 0, 0) | A point on the first plane, independent of the moment reference. |
| Planes | 1 | Number of sections including the first, from 1 to 200. |
| Step | 1 | Signed distance between planes in deck length units. A negative step reverses the sequence. |
| Offset × | 1 | Common magnification for the signed pressure diagrams. |

For example, on a wing spanning global Y from 0 to 4.8, set **Origin Y** to
0.3, **Planes** to 8 and **Step** to 0.6. This places sections at Y = 0.3,
0.9, …, 4.5. Turn on **Plane outlines** to check the placement. Hide the
FE model with the viewport toolbar to compare the profiles alone.

The colored trace follows each intersection. **Offset by pressure** adds a
second line in the same plane. It uses the signed pressure along the local
face normal projected into the plane and normalized. The line height uses
one scale across the array. Changing the palette or color limits affects
only the colors. The pressure legend is shared with the surface contour.

Sections follow the displayed shape and use the pressure patch's corner
geometry, linear on triangles and bilinear on quads. This approximates curved
midside geometry. A face lying entirely in a section plane shows its perimeter
only. Pressures on either side of an edge stay distinct. The cuts are display
overlays and preserve the original mesh, loads and resultants. Study files
retain the settings.

The inventory reports cards without a native interpretation; retaining every
source card does not imply that every Reference formulation is supported.
Linear static solves apply selected SPCD prescribed values before constraint
recovery, overriding SPC values without double-counting them. SOL106 currently
rejects nonzero prescribed SPC/SPCD motion with an explicit capability message;
it must not silently solve a different boundary condition.

Coordinate systems are available in **Display > Entities**, with optional
CID/type labels in **Axes & Labels**. Labels also identify the parent RID for
CORD2 definitions (including BASIC 0), or the defining G1/G2/G3 nodes for CORD1.
Their triads use resolved BASIC origins
and defining axes for rectangular, cylindrical and spherical systems.
Generated shell MCIDs retain their actual shared BASIC origin; element-centered
shell axes remain a separate display. **Inspect** also accepts coordinate IDs
(including 0), rigid connections, springs and concentrated masses. Miscellaneous
element families use distinct pink/magenta/violet colors, with pickable lines
and mass/zero-length-spring markers and retained source properties.

The imported source is authoritative: original GRID/EID/PID values,
subcases, constraints and loads are retained. **Analysis > FE Analysis > Imported deck analysis**
selects the original solution or SOL101, SOL103, SOL105 or SOL106. An analysis
override creates a separate run deck; it never modifies the stored source or
regenerates wing geometry. SOL105 adds a buckling companion for each static
case. Imported SOL106 runs only the selected nonlinear solution. Modes and
nonlinear convergence controls appear for the corresponding solution.

Concentrated FORCE loads can keep their source settings, use fixed directions,
or follow nodal rotation in SOL101/SOL106. SOL101 uses the first-order load
tangent; SOL106 updates directions during nonlinear iterations. MOMENT,
pressure and body loads stay fixed. Modal/buckling overrides reject retained
follower FORCE cards; choose fixed directions for those analyses. Source
geometry and analysis options both participate in result compatibility checks.
Study files preserve these options. **Run in JFEM** solves the selected deck;
**Results** displays its supported physical fields. **Inspect** and
**Display / Properties** show native shell/beam/material data where supported.
Cards without a viewport representation are reported and remain in the source;
solver support is still governed by JFEM. Displayed units assume consistent SI
input because Reference files do not declare a unit system.

**Bars 3D** preserves explicit section shapes. Where only an area is available,
it shows an equal-area square for bars/beams or a polygonal circular section for
rods. These are display approximations and do not infer section inertias.
**Display > Appearance > Shell geometry > Physical thickness** extrudes the
property thickness, including laminate Z0. Midsurface remains the default.
Imported element-level ZOFFS and corner thickness overrides are not represented
by this display. Filled shell state is restored when layers are re-enabled,
including after sensitivity and FE-result changes.

Imported Run preparation streams the deck bytes for checksums and reuses the
imported source without restoring the native graph in the GUI process. Log
separates preparation from worker parsing, assembly and solve. A first request
can still include Julia compilation; the solver worker independently reads and
assembles the chosen run deck.

Imported static sensitivities use analytic adjoints for supported PSHELL,
symmetric isotropic PCOMP, MAT1 and T/BAR/ROD PBARL variables. The catalog and
failed-row messages identify unsupported formulations and load-derivative
branches; no finite-difference fallback is used. Imported modal/buckling
sensitivity objectives are unavailable. Generated wing sensitivities retain
their existing modal/buckling support.

**Save Study** embeds the original deck and INCLUDE sources along with view
settings, references, notes and sensitivity setup. Reopening reparses those
sources; it does not depend on an old server token. **Write deck** produces a
self-contained deck with INCLUDE text expanded. Wing geometry/property forms
and TOML export are disabled for imported models. **New Study**, **Load TOML**
or loading a generated Study returns to the wing generator.

### Collect Nastran fragments from a folder

In **Read Nastran**, choose **Folder fragments**, select a directory and scan
it. Boxer lists plausible deck files recursively, including subfolders, before
you read the combined model. This is useful when a model was delivered as loose
bulk-data fragments and its INCLUDE hierarchy is missing or unclear.

Supported filename extensions include `.bdf`, `.dat`, `.nas`, `.bulk`, `.blk`,
`.fem`, `.pch`, `.inc`, `.include` and their gzip versions. Nastran `.inp` files
are accepted; Abaqus inputs are skipped. The scan does not search `.f06` or
`.op2` outputs. Dependencies with other extensions are included when a valid
INCLUDE names them.

Review the file list and, when needed, choose the file providing the executive
and case-control sections. Identical entity definitions can be consolidated;
conflicting GRID, element, property or material IDs require correction rather
than an arbitrary overwrite. Repeated load cards are not unique entity
definitions: review collection warnings and the resulting load cases carefully.
When paths in an old INCLUDE hierarchy cannot be resolved, explicitly enable
**Ignore unresolved INCLUDE paths** and rescan. Boxer then collects available
fragments inside the selected folder and reports every ignored dependency.
Review these warnings before analysis; the switch does not supply missing data.

The folder operation leaves source files untouched. **Save Study** embeds the
combined source, and the Utils workflow below can export an edited BDF.

### Cut and stretch an FE model in Utils

Open **Utils / Edit FE model** to edit an imported Nastran model or a Boxer-generated FEM.
Start an editable copy before cutting. This freezes the generated mesh into
an explicit deck: subsequent edits operate on nodes and elements, rather than
the wing's parametric definition. Keep the original Study if you also need its
geometry forms. Original disk files remain unchanged.

1. Define the cutting plane by its **point X/Y/Z**, **normal X/Y/Z**, and square
   **side length**. The normal defines the positive side. Values use the source
   deck's consistent length units; generated Boxer models use metres. Preview
   the plane and make it large enough to cross the complete fuselage section.
   **Pick plane point in 3D** uses a clicked GRID's stored BASIC coordinates.
   The point is the centre of the square, so a point picked on the fuselage
   perimeter may require a larger side length to cover the opposite wall.
   The plane is translucent; the yellow intersection line shows the first cut,
   and a pink line shows the second slice boundary. Neither changes the mesh.
2. Apply the cut. Linear shell and beam elements intersecting the plane are
   split with shared intersection nodes. Enable **Duplicate cut nodes** to
   separate the two sides, creating independent interfaces for a stretch.
   The connected parts appear in different colors immediately after a
   successful cut. Use **Pick part in 3D** and click the required component;
   its amber glow, label and element count confirm the selection.
3. Choose **Move selected region** or **Copy selected region**, enter the
   displacement vector or direction and distance, then press **Apply**.
   Copy keeps the original part at its current position. The action becomes
   available after selecting a part. To deliberately select a positive or
   negative half-space instead, use **Use plane / slice selection**; shared
   interfaces must be detached before moving just one side.
   **Pick vector from two GRIDs in 3D** uses `B - A`. Both endpoint IDs,
   coordinates and the original delta are shown. Edit X, Y or Z independently
   to zero an unwanted component before moving. **Cancel pick** or Escape
   keeps the previous inputs; picking uses stored, undeformed coordinates.
4. For a repeated fuselage section, make a second parallel cut, then select
   the **slice between two planes** and use the plane/slice selection. Open
   **Advanced · repeat copies** to specify more than one copy. Each repeat is
   offset by another multiple of the vector;
   its GRID and element IDs are new, while material/property IDs are shared.
5. Set **New-overlap tolerance** in the model's length units before moving or
   copying. Afterwards, Boxer highlights and lists only the new coincidences
   caused by that operation; preexisting and unrelated coincidences are
   excluded. Review each group, choose the surviving **Keep GRID** when several
   existing anchors coincide, then select the groups and press **Equivalence**.
   Only the chosen anchor and new affected nodes are joined; other existing
   anchors stay separate. This updates element connectivity and can be undone.
   Magenta markers and review notes identify affected nodes that cannot be
   grouped safely. Zero automatically mergeable groups can still require manual
   review; read the reported warnings before proceeding.
   A separate **Advanced · global node search** also finds preexisting
   coincidences. Review these independently, especially intentional joint nodes
   and opposite faces of a thin structure. Nothing is merged automatically.
6. Use **Undo** to reverse edits or **Reset** to return to the starting copy.
   Export the final **BDF**, or **Save Study** to embed the edited source with
   display settings and references. Reopen the saved model and rerun its FE
   analysis after editing; previous results no longer apply to its mesh.

When an RBE lies on the cut seam or spans the selected and stationary parts,
Boxer keeps that rigid connection on its **original nodes and coordinates**.
The selected structure receives separate attachment-node aliases, including
off-plane attachments when necessary, so it can move without pulling the
stationary structure or the retained rigid connection. Original nodal loads,
supports and rigid DOFs remain on the original nodes. Warnings identify the
retained connections, and BDF comments record the alias mapping. After adding
replacement slices, review coincident nodes and merge compatible interfaces
explicitly. Connections wholly within the moved part follow that part.

Affected CBAR/CBEAM orientations with an explicit GRID (`G0`) field are converted
automatically to explicit BASIC-coordinate vectors using the pre-edit geometry.
An external orientation GRID can therefore stay in place while the beam moves
or is copied. Stationary beams are also protected when their G0 moves with
another part. End-offset flags and values and end releases retain their
authored definitions; the original orientation GRID is not deleted. Degenerate
or numerically ambiguous orientation definitions require correction first.

The initial cutting support covers linear `CTRIA3`/`CQUAD4` shells and
`CBAR`/`CBEAM`/rod elements. Unsupported intersected elements or source-card
relationships are reported before committing an edit. A square that covers
only part of an intersected element must be enlarged; it is not a solid-model
Boolean cutting surface. Source loads, constraints and rigid links require
particular care when copying or separating sections; review all reported
warnings and the final supports and load cases before analysis.

### Read an Abaqus input

1. Choose **Project / Read Abaqus**, or **Read Abaqus input** on the opening
   screen. On Windows, select the local `.inp` or `.inp.gz` file in the normal
   system dialog. On other platforms, enter its full path on the Boxer server.
   Gzip inputs are decompressed automatically; `*INCLUDE, INPUT=...` files are
   resolved relative to each containing file.
2. Leave **Add the material, constraints and analysis below** unchecked to
   inspect a mesh without supplying missing physics. Readiness diagnostics
   explain missing or unsupported data. **Run in JFEM** is disabled until a
   supported, complete analysis has been defined.
3. Inspect named **Node sets**, **Element sets** and **Surfaces** under
   **Analysis / FE Analysis / Imported deck analysis**. Loads and constraints
   are shown for the selected source step. Solid picking identifies the original
   volume-element ID, property and complete connectivity; exterior faces are a
   display tessellation, not replacement solver elements.
4. For a solid mesh with no authored materials, sections, constraints or steps,
   enable the explicit setup. Enter Young modulus, Poisson ratio and density;
   select **ALL** or an element set covering the complete mesh. Enter the
   constrained node-set name and fixed translation components, where
   `1=X`, `2=Y`, `3=Z`. Multiple constraint sets use semicolons, for example
   `BLOCK_FIXED;CYLINDER_TO_BLOCK`.
5. Select **SOL101 (linear static)** with a force node set, total force and
   direction, or **SOL103 (normal modes)** with a positive density and requested
   mode count. Static completion normalizes the direction and distributes the
   total force equally among the selected nodes. The value is a resultant,
   not a force repeated at every node or a uniform face pressure. Choose
   **Read deck**, then run the completed analysis normally.

**Units and saved Studies.** The input reader performs no unit conversion.
Geometry, modulus, density and loads must form one consistent unit system;
Boxer's displayed unit labels assume SI. Defaults in the optional setup are
visible and are applied only after its checkbox is enabled. **Save Study**
embeds the captured source and the explicit completion choices. A run uses a
separate expanded `.inp`; a source filename ending in `.inp.gz` is not used
for already-decompressed run text. Reopening the Study repeats the same setup
without depending on the original file location.

**Example: JuliaFEM/FEModels.** Obtain the `block-and-cylinder` mesh from the
[upstream model collection](https://github.com/JuliaFEM/FEModels). It contains a
hexahedral block and a quadratic-tetrahedral cylinder as two disconnected
bodies, with named sets and surfaces but no material or analysis steps. A
simple deliberate setup constrains `BLOCK_FIXED;CYLINDER_TO_BLOCK` and applies
a total force to `CYLINDER_LOAD`. This independently clamps both bodies and
loads only the cylinder; the block is unloaded. No contact, tie or interface
load transfer is created between the bodies. Choose the boundary conditions
that represent your intended model before interpreting its results.

The tower archives in that repository use Git LFS. After cloning, run
`git lfs pull`, or download the actual original file through GitHub. A small
Git LFS pointer is not the mesh, even when its filename ends in `.inp` or
`.inp.gz`. The importer identifies these small text placeholders and explains
how to obtain the real object, rather than parsing or analyzing the pointer.

**Executable subset.** Flat meshes with isotropic `*ELASTIC` materials,
`*DENSITY`, solid/shell sections and the following elements are translated into
JFEM's native formulations:

| Input element | Native topology |
| --- | --- |
| `C3D4`, `C3D10` | Four-node or full ten-node tetrahedron |
| `C3D6`, `C3D8` | Six-node wedge or eight-node hexahedron |
| `S3`, `S4` | Three-node or four-node shell |

Small-displacement `*STATIC` maps to SOL101; unprestressed `*FREQUENCY` maps to
SOL103. The supported load subset includes nodal `*CLOAD`, global gravity and
supported planar element-face pressures. Named sets, boundary constraints and
source step labels are retained. The full quadratic tetrahedral stiffness,
consistent mass, stress recovery, geometric stiffness and all midside
connectivity are available in the native solver; the Abaqus translator still
limits executable procedures to the static/modal subset above.

Part/instance assemblies, contact/ties, nonlinear `NLGEOM`, plasticity,
prestressed frequency extraction, `*BUCKLE`, and other unsupported mechanics
produce explicit diagnostics and block analysis. Reduced-integration, hybrid
and modified element variants are not silently replaced with a different
formulation. Abaqus-input sensitivities and Reference-only solution/follower
controls are unavailable in this workflow. Use a supported source step or the
explicit mesh setup; importing an element name does not establish numerical
equivalence to every formulation bearing that name in another solver.

For the source format, see the official
[Abaqus node/set definitions](https://docs.software.vt.edu/abaqusv2025/English/SIMACAEMODRefMap/simamod-c-node.htm)
and [exporting a flat input without parts and assemblies](https://docs.software.vt.edu/abaqusv2025/English/SIMACAECAERefMap/simacae-c-dbsflatteninput.htm).
These describe the upstream format; JFEM implements the subset listed here.

## Display and editing

**Geometry / Loft** plots thickness, twist and vertical shift against eta.
Each curve includes the selected interpolation method. Without a schedule,
the plots show the blended airfoil thickness, original root-to-tip twist and
zero vertical shift. Add stations to obtain draggable control points. Drag
horizontally to change eta and vertically to change the value. Interior points
stay between their neighbours; exact root/tip eta anchors remain at 0/1.
Left/right arrows change eta (Alt for a finer step), and up/down change the
value. Escape cancels both changes. The authored 3D surface updates during
dragging and after interpolation or twist edits without creating a FEM; the
camera is retained. The edited schedule is saved with the Study.

Every left pane collapses with **−** and restores with **+**. Drawing panes
retain a separate Maximize action while expanded. **Collapse all trees / Expand all trees** changes the entity-list layout without
changing model visibility. Rib/stringer labels are under **Display / Axes & labels**;
rib datum planes are under **Display / Geometry**.
**Ribs** and **Stringers** are independent on/off checkboxes, like the datum
toggle. Enable both to show both label sets or clear both to hide them. Older
Studies using Off/Ribs/Stringers/Both are migrated without losing the choice.

**Display / Geometry** groups aerodynamic surfaces and VLM layers, individual
airfoil sections, fuel volume, undeformed/deformed overlays and rib datum
planes. **Display / Reference Geometry** contains external geometry import and
its placement, units, visibility, color, opacity and finish controls. Ground and
symmetry controls are under **Display / Environment**. Each geometric layer can be
shown or hidden. Appearance controls provide colors and, for surfaces, solid,
wireframe, translucent or metallic finishes with opacity where applicable.
Individual airfoil visibility is retained when toggling the whole airfoil layer.
Reference files retain their visibility, transform, opacity and wireframe controls.
These settings are saved with the Study without changing FE materials or results.
**Link XYZ scale** applies the same multiplicative change to all three scale
values when a numeric value or axis-scale handle changes. Equal scales remain
equal; existing unequal proportions are retained (for example, `2 / 3 / 4`
becomes `4 / 6 / 8` when X changes to `4`). Enabling the link alone does not
resize the reference. Disable it to scale individual axes. The setting is saved
separately for each reference, and **Lock placement** protects scale edits too.
**Display / Properties** contains both **Explode panels** and **Explode by property**;
enabling either switches off the other. Panel isolation and panel-ID labels are
in the stiffened-panel inspection section above them.
**Show loft intersections** draws the requested equally spaced sections using
the selected color. **Cut reference geometry** intersects loaded reference
surfaces at those same planes, using a separate **Reference color**. Both use
the baseline loft's BASIC Y span positions, so the sections can be compared
directly even when the aerodynamic loft is deformed. Reference cuts follow the
reference geometry's current placement and scale and remain available when its
source surfaces are hidden. Double-click a 2D drawing to fit its view without
changing the reference image's registration, scale or aspect ratio.
The **Ground plane / Finish** choices are solid, wireframe, translucent and
metallic. Metallic reflects the actual visible model across the chosen ground
height. The reflection follows visibility/deformation and uses a bounded render
target only while the metallic ground is shown. Translucent provides opacity.
The current aerodynamic loft has one control; a separate **Undeformed aero
reference** appears when a deformed result can be compared with the original.

In **Load cases / Aircraft lift target**, enter the complete aircraft mass in kg
and the maneuver load factor `n`. **Match lift to aircraft mass and load factor**
sets the half-wing demand to `mass × 9.80665 × n / 2`. Prescribed loading retains
the selected spanwise distribution but replaces its total lift. VLM solves the
angle of attack for this wind-axis lift using the entered speed, atmosphere and
loft, retaining the resulting pressures, forces and moments. Its entered angle
is the initial guess; the solved angle and residual appear in the log. Matching
off retains the original prescribed lift or VLM angle of attack.
The **Physical case scale** defaults to 1. The **LIMIT to ULTIMATE strength
factor** in Analysis supplies the strength conversion. After FEM generation,
the load-case panel shows full-aircraft aerodynamic lift, the half-wing
aerodynamic BASIC Fz, signed dry-wing, fuel and engine forces, and their net.
For a root-only support the balancing reaction has the opposite sign.
VLM wind-axis lift and BASIC Fz can differ at nonzero incidence.
This assumes symmetric flight with the main wing carrying all aircraft lift.
Matched cases automatically enable dry structural and engine inertia and set
the shared BASIC-Z structural/engine/fuel inertia acceleration to **-n g**.
Those two controls are read-only while matching is active; switching matching
off restores their manual values. The entered BASIC-X/Y components remain active,
and fuel fill still determines the actual fuel mass. The aircraft mass already
includes wing, engines and fuel: their inertia is applied as relief body forces,
without adding their mass again to the aerodynamic target. Thus, for a vertical
lift-only case, net half-wing root force is
`n g (aircraft mass / 2 - modeled dry mass - modeled engine mass - fuel mass)`,
before the common load multiplier. Prescribed torque, thrust and entered
nonvertical loads remain separate contributions. VLM searches
between −30° and +30° and reports failure if it cannot reach the target; existing
high-incidence warnings still apply because VLM does not predict stall.

**Display > Marker radius (m)** uses 0.1 m spinner increments; smaller
nonnegative marker sizes can still be typed.

**Materials / Material library** provides **Predefined alloy**
choices **Al7075-T6 DTD5014** and **Al2024-T3 DTD5070B** from the wingbox report.
**Add selected alloy** creates an editable copy with an unused material ID;
select that material in a component's assignment. The presets use respectively
76 and 73.1 GPa, and 2810 and 2780 kg/m³. Their tensile/shear/compression strengths,
`m` and `fn` remain in **Report material values** and are saved with the Study.
Poisson ratio 0.33 is an explicitly identified assumption. These source strengths
are distinct from the editable von Mises allowable; the existing AL2024 300 MPa
design default remains unchanged. `m` and `fn` are retained for reference and do
not activate a nonlinear material law.

Coordinate inspection identifies frame usage: **CP** locates GRIDs, **CD** defines
GRID displacement components, and **MCID** orients shell material directions.
Generated shells each have an explicit rectangular MCID frame at BASIC (0,0,0).
Their coincident origins are intentional and do not attach them to an RBE3 node
that happens to share that position. Show shell local axes to inspect directions
at the elements. Imported coordinate locations remain those of the source deck.

Hovering a **?** now shows the explanatory text; clicking opens the full help.
Parameter help describes purpose, units, applicable ranges and the effects of
refinement or physical changes, rather than repeating field names.

The viewport supports entity filters, inspection, node/element IDs, local axes,
solid/translucent surfaces, beam sections, reference STL/OBJ/GLB geometry,
measurement and geometry export. Fuel-tank volume and mass properties include
rib-bay contributions. Panel isolation assigns distinct colors and P-labels.
While isolation is active, it controls the shell/beam visibility switches;
loads, aerodynamic surfaces, constraints and other overlays remain independent.
**Display / Properties** colors the generated shell and beam properties and
material assignments without an analysis. Values include thickness, area,
section inertias and material E/nu/density, with units and a color scale. For a
sandwich, select its face or core material; no equivalent elastic modulus is
invented. This view uses the current generated FEM and warns about pending edits.
The **Ground** toolbar control includes a synchronized elevation input, shown
only while the ground is visible. Applied
forces and moments are drawn as signed global-axis components (X red, Y green,
Z blue); their lengths/radii retain the chosen display scaling.
VLM-panel arrows are magenta and show the signed normal pressure force at each
panel center. The full aerodynamic resultant is still applied at the rib RBE3s.
Structural faces and solid beam sections use lighting to distinguish orientation,
including when quantitative colors are shown; legends retain the selected palette.
**Display → Environment → Lighting** defaults to **Bright studio**, with six
neutral lights: ambient, main, opposite fill, camera fill, underside fill and
an edge/rim light. The underside stays readable while directional shading
distinguishes skins, webs and 3D beam sections. The six preset choices are Bright
studio, Soft studio, Technical contrast, All-angle inspection, Presentation and
Diffuse daylight. Each light intensity can also be adjusted independently.
Metallic surfaces use a brighter local studio reflection, including below the
model; no online image download is needed. Numerical palettes retain their RGB
values, and shadows remain optional. Element edges use a softer slate color
and partial opacity so dense meshes do not obscure the surface colors.
Saved copies of old unedited lighting presets adopt the improved defaults;
custom lighting remains unchanged. Select Bright studio to replace a saved
custom setup with the new default. Lighting and presets are saved with Studies.

**Display / Entities / Explode stiffened panels** moves each panel and its
normal stringer rigidly away from the structural-node centroid, midspan,
its own rib-bay center, or the corresponding inboard rib center. Rib origins
follow the actual rib centers, including sweep and twist; runout panels keep
their owning bay. For a panel in R3–R4, the corresponding rib is R3.
Choose the separation distance with the numeric input or manual slider;
uncheck Explode panels to reassemble. Panel edges,
labels, axes and picking follow the displayed panel; shared GRID markers,
loads, aerodynamic geometry and comparison overlays stay at their physical
positions. This changes neither the FEM nor any result. SVG captures the
exploded view; STL/GLB retain physical geometry. The settings travel with a Study.

**Structure / Stringers / Run-out threshold** defaults to 0.75 for
new studies. A run-out is triggered when either skin's projected x-clearance
to an outer spar falls below that fraction of the local pitch. The normal stringer
ends at the preceding physical rib datum of the bay containing the trigger;
its connector starts at that datum and joins the spar immediately outboard.
Both upper and lower stringers terminate together. Mesh rows and geometry
kinks are not extra rib supports. At a spar corner, each connector stays inside the strip between its destination spar and the nearest surviving stringer. Opposite-spar corners do not bend that connector; adjacent shells share its boundary nodes.

The ratio must be greater than zero and at most one. Legacy studies and TOML
definitions without this setting retain a clearance ratio of 1.0; they use
the same rib-datum termination rule when regenerated. Root stringer pitch is
unchanged. This changes the physical panel boundaries from earlier versions:
regenerate the FEM, reset obsolete panel overrides when requested, and rerun
analyses before using previous results.

Run-out connectors use a fixed **5 mm² square section**: side 2.2361 mm,
`I1 = I2 = 2.0833333e-12 m⁴`, and square torsional constant
`J = 3.515e-12 m⁴`. This replaces the former 1,000 mm² connector; recreate the
FEM and rerun analyses before treating older results as current.

VLM flight cases now support **Mach up to 0.5**, using a Prandtl-Glauert
wind-axis lattice transformation and physical Kutta-Joukowski force recovery.
For example, 120 m/s with a speed of sound of 340 m/s is valid. The model
assumes attached, subsonic small-disturbance flow and does not predict shocks,
stall or aeroelastic feedback. Displayed geometry and applied loads remain in
physical coordinates. The full guide documents the transformation and tests.
Previously saved generated results remain inspectable as historical values
when their geometry matches; rerun analyses before treating them as current.
Imported Reference results retain their independent source-based checks.

**Display / Environment / Lighting** includes an adjustable camera fill for
underside views. Neutral ambient light and a balanced directional key improve
underside visibility without washing out face contrast. The aerodynamic loft
offers Auto, Solid, Metallic, Wireframe and Translucent finishes, plus a surface
color. Metallic uses local studio reflections. Wireframe draws explicit quad
edges that remain visible against coincident skins. Auto uses wireframe
while shell contours are displayed; explicit finishes are always respected.
Sensitivity fields use the undeformed geometry; switch to the primal case in
FE Results for the deformed aero surface. Imported decks without an aero loft
explain why these controls are unavailable. Loading a sensitivity primal case
also exits temporary fuel isolation.

**Gaussian curvature** colors the displayed aerodynamic surface in **m⁻²**,
using discrete angle defects divided by mixed Voronoi area. Positive values
indicate locally dome-like curvature; negative values indicate saddle-like
curvature. Its scale has independent palette and limit controls. Open root/tip
boundaries, the sharp trailing edge and degenerate vertices have no reliable
smooth-surface estimate and remain grey. This display calculation uses the
chosen displacement scale and adds no stiffness or loads to the FEM.

The viewport toolbar switches bars between lines and 3D sections. Selecting
Translucent reveals a percentage slider; Fully solid restores opaque shells.
Supported WebGL 2 devices order translucent fragments by pixel depth, including
batched imported shells. Five dual passes retain up to ten depth layers per
pixel; deeper interiors can be omitted in dense or grazing views, and coincident
faces remain ambiguous. Isolate components or use Solid to inspect such regions.
Unsupported devices keep approximate mesh sorting and report the fallback in
the Log. Explicit **Show bars through surfaces** and measurement overlays stay
visible above the composed surfaces.
Surface-mode changes batch shader invalidation in one traversal instead of
rescanning the scene for each material. This reduces CPU switching cost on
models with many property groups; first-use shader compilation and depth-peeling
GPU work still depend on the device and visible geometry.
Ground elevation appears only when the ground is visible, with source units
identified for imported decks. Panning scales to the viewport and model size,
including millimetre-scale decks; ground bounds follow the imported geometry.
For CATIA-style zoom, press **middle + right mouse buttons**, then release
**right** while continuing to hold **middle**. Drag up to zoom in or down to
zoom out; releasing middle ends zoom. It works in perspective and parallel
views without recentering, rotating or panning the model. Wheel zoom remains
available.
Entity lists have independent collapse/expand buttons saved in the Study.
RBE3 lines are light pink. Aerodynamic-load reference nodes at rib planes are
magenta; fuel/structural-mass reference nodes at bay centers are dark green.
**Label constraint forces** and **Label constraint moments** independently add signed
component values at their visible reaction arrows, using the axis colors.
**Undeformed model color** changes the reference lines and beam sections without
changing result contours. The color and CELAS label option are saved with the
Study. Clicking **Inspect** again leaves inspection; its entity selector appears
only while Inspect is selected. The permanent lower-left mouse hint is removed;
the canvas tooltip retains the mouse controls.
Returning to **FE Results** exits temporary panel/fuel isolation and restores
the selected physical deformation. Saved sensitivity baselines retain their
binary displacement/rotation buffers through the server response. Malformed
buffers are rejected before they can corrupt the displayed geometry. Modal
section rendering tolerates very small rotations and exaggerated display
scales; an unavailable section shape falls back to its source beam line with
a diagnostic, leaving the analysis deck unchanged.

Planform and structural 2D editors support pan/zoom, background images, snapping,
distance/angle dimensions and SVG export. The dimensioned plan view and property
tables can open in separate browser tabs for another monitor. Detached property
and sensitivity tables include a shared light/dark theme switch.
Consecutive table edits are queued without starting an analysis. Live mesh waits
for unfinished cell edits, then rebuilds after they settle. Existing results stay
marked out of date until an explicitly requested analysis matches the definition;
fields are not mapped onto an incompatible rebuilt mesh.

Every active viewport quantitative color scale provides palette selection, hide/show and
manual minimum/maximum limits. **Automatic** restores the data-driven range.
Manual limits clip only the endpoint colors; numerical data are not changed.
Limits are independent for each quantity/unit. FE, sensitivity and VLM displays
have independent palettes, so changing one legend leaves the others unchanged.
The detached **Sensitivity data** table also has an independent Color scale
selector. Its legend and cell colors use the same fitted data limits; CSV values
remain unchanged. Text contrast adapts to the selected palette.
Unavailable result types have gray labels. Current results are green, while
retained results from an outdated definition retain their warning state. JFEM
activity indicators alternate blue and white (steady blue with reduced motion).
These settings are saved with the Study.

## Analyses and sensitivities

The GUI supports SOL101 static, SOL103 modal, SOL105 linear buckling and an
experimental SOL106 geometric nonlinear comparison. SOL106 also runs a linear
case for comparison and labels partial convergence and accepted load levels.
Follower-force options follow the solver's documented supported formulations.
For `LGDISP=1`, eligible planar isotropic shell models use the Green-Lagrange
membrane-energy residual and tangent automatically, with linear CBAR members.
Composite/offset shells and smoothed normals retain the existing experimental
path. Solver diagnostics identify the selected formulation and its scope;
this does not establish general finite-rotation shell behavior.
Automatic selection keeps geometric nonlinearity off when LGDISP is omitted or
disabled, and keeps CBAR-only systems linear even when it is enabled.
Boxer explicitly enables LGDISP in generated nonlinear models. Converting an
imported model to SOL106 also enables it when absent; an explicit imported
LGDISP setting is preserved for both FE analysis and sensitivity.
**Analysis / FE Analysis** contains the solver form. **Analysis / Sensitivity**
sets up derivatives. **Analysis / Optimization** changes selected structural
dimensions in trial models. The **Results** menu presents FE results and
completed sensitivity results.

#### Whole-model optimization

1. Open a generated wing Study and choose **Analysis / Optimization**. Use
   **Create FEM** if needed. Boxer reads the dimensions and their minimum
   gauges from the current FEM. Imported decks and stored results lack the
   editable physical dimension mapping required by this workflow.
2. Choose the objective and check the load cases that must share one design.
   The solution selected here leaves the ordinary FE Analysis setup unchanged.
3. Filter by part, dimension name or property ID. Select individual dimensions
   or **Select matches** across all pages. Edit their bounds in millimetres.
   Use **Selected only** to review them. A minimum gauge can prevent further
   thinning. Unselected dimensions, node positions and connectivity stay fixed.
4. Choose **Run optimization**. **Open log** shows which case is being solved,
   the iteration, structural mass, weight at 1 g and governing checks or bounds.
   The search defaults to 60 iterations and a 15% move limit. **Stop** cancels
   the job and leaves the original Study unchanged.
5. Review the independently checked design, the reason the search ended and
   the dimension changes. A verified candidate at the iteration limit can
   still be short of an optimum. **Apply optimized properties** regenerates the
   model. Run FE Analysis to inspect the new fields and save the Study to keep
   the changes. A Study saves the setup separately from calculated results.

| Objective | What the optimizer compares across the selected cases |
| --- | --- |
| Minimum structural mass | One mass for the whole structure, including fixed nonstructural mass. Every physical RF must exceed the margin policy. |
| Natural frequency | Maximize the lowest frequency in Hz for the chosen mode number under SOL103. Case fuel and other masses matter. |
| Buckling eigenvalue | Maximize the lowest load multiplier for the chosen SOL105 mode under the selected preloads. |
| Tip or node displacement | Minimize the largest translation magnitude or absolute X, Y or Z component with SOL101 or supported full-load SOL106. The tip is the upper front-spar cap on the last structural rib. Enter a GRID or use the inspected node for another location. |
| Shell or bar stress | Minimize the worst SOL101 shell von Mises stress at Z1 or Z2, or the largest absolute axial bar stress, at the selected element. |

Modes are selected by their current rank. A different mode shape can take
that rank during a design change. Response objectives use the dimension
bounds and have no automatic RF requirement. Check the RFs after sizing.

For mass sizing, **Margin policy** is the required minimum RF, default **1.0**.
For example, 1.15 requires an RF strictly above 1.15 in every selected case.
This setting is independent of the strength and buckling factors under
**Compute RFs**. Use SOL101 or an eligible full-load SOL106 case with
fixed-direction loads. Each trial solves the structural model again.

**Sizing algorithm** applies to minimum mass. The default **Augmented
Lagrangian** combines RF sensitivities in weighted adjoints. **Sequential
linear programming (SLP)** forms individual RF derivatives and solves a
bounded linear problem at each accepted design. The two methods are also
available in the RF sizing editor. No extra solver installation is needed.

SLP uses the worst RF percentage to limit derivative work. It retains cutoff
ties, binding and violated constraints and significant prices from the
previous linear problem. Every trial checks the full selected response set.
If a trial exposes a previously screened constraint, Boxer adds it and
recalculates the step. The move limit shrinks when prediction and analysis
disagree. A new conservative plate bound restarts the local model at the
accepted design. Before a budget or stalled stop discards a better feasible
incumbent, SLP returns to that wing and reassesses it.

Check the limiting component and maneuver, the independently verified
minimum RF and the convergence diagnostics. A feasible result can still
have a large projected gradient or complementarity residual. A small
stationarity residual cannot establish a global optimum. With SLP and
all RF checks selected, a nominal final pass triggers an additional check
of Ritz plates at or above 98% of the allowed utilization. Boxer increases
each basis order by 50%, keeps the larger utilization and reports any
new failures. Exact sine-mode solutions and conservative bounds retain
their original treatment.

In **Analysis → Optimization**, **Ritz repair limit** defaults to **3**
for whole-model SLP sizing. Choose **0** for an audit only, or 1 to 6
for automatic repairs. The iteration limit applies to each search round.
If a larger basis exposes a failure or the change in utilization multiplied
by the margin policy exceeds the tolerance, Boxer repeats the sizing
with the enlarged basis for the affected checks. It adds a fixed allowance
to each affected search inequality equal to the largest such increase
seen for that check, capped at 0.05. Each round solves all selected cases
again. The requested RF and the physical RFs shown in the results stay
independent of this allowance. Stationarity refers to the tightened search.

The results show each round's mass, minimum RF before and after refinement,
and new failures. The overall mass change uses the original search baseline.
Unresolved refinement, including a check requiring more than 2,500 modes,
blocks **Apply**. Read `final_verification/ritz_repair.json` for the
rounds and retained orders, and `final_verification/ritz_audit.json`
for the last audit. Prior checks remain under `ritz_verification_0`,
`ritz_verification_1` and so on. This test samples basis sensitivity and
cannot certify mesh convergence or provide a physical safety margin.
Sizing a selected subset in the RF editor does not run this whole-model check.

For Julia requests, use `options["optimizer"]="slp"` or `"al"`.
Set `options["ritz_max_repairs"]` for whole-model SLP. To resume, supply
`sizing_checkpoint.json` as the request's `restart` object with the
original model, variables, bounds and cases. Use a new output directory.
The checkpoint carries the optimizer tag. Older untagged checkpoints use
the augmented Lagrangian. Resume with the saved algorithm and parameters.

**Aerodynamic loads during sizing** controls when the wing shape feeds back
into the aerodynamic calculation. A is the default for new and existing
Studies. B, C and D require generated wings with vortex-lattice loads in
every selected case.

| Strategy | When Boxer updates the loads | Gradient used for sizing |
| --- | --- | --- |
| A · Prescribed loads | Once per case on the original wing | Structural adjoint |
| B · Periodic VLM updates | At the initial design, after a batch of accepted steps, before accepting convergence and at final verification | Structural adjoint with the current loads held fixed |
| C · VLM at every design | At every new design, including line-search trials and final verification | Structural adjoint with the current loads held fixed |
| D · Coupled VLM adjoint | As in C | Coupled adjoint including changes in the aerodynamic loads |

For B, **Accepted steps between updates** defaults to 5. Rejected trials
do not consume a step. An update discards the optimizer's curvature history.
B and C give approximate gradients. Their stationarity checks apply to
frozen aerodynamic loads. All three coupled strategies independently solve
each case from the reference wing before reporting the final RFs.

At each update, Boxer moves the VLM grid using FE translations and small
rotations at the load references. It transfers the new panel forces and
moments back to those references and repeats the structural solve. **Match
lift to aircraft mass and load factor** solves for incidence at every new
shape. Otherwise the specified angle of attack stays fixed. Lift matching
uses the prescribed aircraft mass and does not trim aircraft pitching moment.
The continuous wing sheet follows the structure. Engine aerodynamic surfaces
retain their original geometry. The steady symmetric VLM assumes attached flow.

**Aeroelastic equilibrium settings** defaults to 30 iterations per case and
a relative search tolerance of 0.0001 for both motion and station loads.
The independent final check uses 1e-8 with the same iteration limit to
resolve small margins near the required RF. Boxer
compares unrelaxed changes in both interface vectors, using root chord to
scale rotations and moments. A failed trial can trigger a shorter step.
An unconverged final case cannot be applied. Review **Final VLM equilibrium
by case** for the residuals, lift, angle and warnings. The run directory
stores the iteration histories in each refreshed design's `aeroelastic.json`.

D uses [JFEMAeroAdjoint](../../packages/JFEMAeroAdjoint/README.md) to
differentiate the VLM equations at the incidence and wing shape that supplied
the accepted structural loads. The derivative includes the moving grid,
circulation, compressibility correction, panel forces and changing moment
arms. With lift matching enabled the angle of attack changes to maintain
the prescribed lift. A trim limit or a vanishing lift slope stops the
gradient calculation with a diagnostic.

The coupled transpose solve accounts for the feedback of those loads through
the SOL101 or SOL106 tangent. Each active case reuses one aerodynamic matrix
factorization across the station derivatives. The structural work still
includes one factored solve per active motion component. A fine aerodynamic
mesh can be expensive. Check convergence with respect to both the mesh and
the coupling tolerance before interpreting small differences in optimum mass.

The optimization metadata records the Julia and VLM versions for B through D.
For D, open **Aerodynamic derivatives** in the results to see the derivative
package version, number of load Jacobians, number of aerodynamic
factorizations used to form them, and largest relative error when
reproducing the accepted station loads. These counts exclude the forward
equilibrium and lift searches.

#### Discrete RF sizing from Julia

The programmatic catalogue search works on groups of physical properties.
It supports direct neighborhood comparison and adjoint-guided selection.
Use a generated single-material wing with local monolithic plates, square
caps and rectangular blades. Provide one CSV row per stock item with
`catalogue`, `entry_id`, `material_scope`, `family`, `rule` and the applicable
dimensions in millimetres. Leave unrelated dimension cells blank.

| Family | Dimensions | Rule |
| --- | --- | --- |
| `sheet_or_plate` | `thickness_mm` | `choose_one` |
| `square_cap` | `side_mm` | `choose_one` |
| `blade` | `height_mm` and `web_thickness_mm` together | `choose_one` |
| `runout_connector` | `side_mm` | `fixed` |

Start Julia at the repository root with `--project=.`. Use a new or empty
run directory to keep old solver results out of the analysis. Given a generated
model `m`, a matching catalogue, and the IDs of a group of similar plates,
the following call searches that group with both load cases.

```julia
import WingFEGen as W, OpenJFEM as N
b = W.rf_bind_catalogue(m, "stock.csv")
zones = Dict("upper" => plate_ids)
stock = W.rf_catalogue_choices(b, plate_ids)
result = W.rf_catalogue_sizing(b, zones, "study_run";
    native=N, solve=path -> N.solve_model(N.bdf_to_model(path)),
    case_ids=[1, 2], minimum_rf=1.0, equilibrate=true,
    allowed=Dict("upper" => stock), max_evaluations=100)
```

Every starting dimension must match an allowed entry. Groups must be
disjoint. If a group's starting entries differ, supply an `initial` dictionary
with one common entry per group. Unselected properties remain fixed.
Use `equilibrate=true` for repeated VLM coupling and omit it for prescribed
loads. The same physical checks must be available at every candidate.
For a fixed conservative plate policy pass the relevant response IDs in
`bound_ids`. An unresolved check elsewhere stops the search.

The optional `strengthened_bounds=true` setting applies only to those fixed
plate IDs. It compares two lower bounds on bending energy and keeps the
stronger one. The second uses the integrated Hessian of a simply supported
rectangular plate. It requires a constant equivalent bending matrix over
that plate. The membrane loads may still vary between cells. This can
reduce excess conservatism without changing the physical Ritz result.
Leave the setting off to reproduce the original engineering-curvature
bound. Both the individual checks and adjoint screens record the setting.
Use the same IDs and setting throughout a comparison.

Set `ritz_refinements=3` to check a fixed catalogue assignment on up to
three larger plate bases during each evaluation, including the independent
final replay. The default `0` keeps the original single-basis assessment.
Boxer increases each order by 50% on near-limit Ritz plates and retains
the largest observed utilization. If the change times the required RF
still exceeds `ritz_tolerance` (default `1e-4`) or a basis exceeds
2,500 modes, sizing stops with the evidence in `ritz_levels.json`.
Unlike the continuous repair loop, this check holds the stock selection
fixed. The discrete search chooses any replacement sections.

Set `spectral_budget=1024` in the Julia catalogue API to require a separate
all-mode check on every skin, spar and rib plate at final verification.
The default is `0` (off). A positive budget limits the number of retained
sine modes per plate. The check starts with up to eight, then increases
the basis on undecided plates. The independently recovered fields and
original RF policy are preserved. No proposal gradient changes.

The audit saves `final_verification/spectral_plates.json`. A finite Ritz
mode can demonstrate failure. An upper bound on utilization can establish
a pass for every wavelength of the equivalent simply supported rectangle.
The bound keeps signed membrane loads in each cell. It can use the fact
that a plate slope is a gradient to tighten a decision near the target.
The RF endpoints describe an interval. An endpoint close to the required
RF may come from testing that particular threshold. A null endpoint means
there is no finite reciprocal of the corresponding zero utilization.
An unresolved interval blocks acceptance of an otherwise feasible design.
Inspect its response ID and any available higher-fidelity geometry or
support data. These tests use double precision and a constant equivalent
bending law. They cannot establish the fidelity of the underlying model.

For a single native plate response, use
`WingFEGen.rf_spectral_plate_audit(row; budget=256, minimum_rf=1.0)`.
For a complete set from the same equilibrium, use
`WingFEGen.rf_spectral_plate_sweep(rows; budget=1024, minimum_rf=1.0)`.
Both functions require the in-memory physical response data.

The default direct search compares all single-zone moves and, unless
`pairs=false`, two-zone moves. An infeasible start prioritizes lowering peak utilization.
Feasible moves must satisfy the strict RF threshold on every selected case.
For adjoint-guided proposals, add `guided=true, active_percentile=10.0`
to the call. With `equilibrate=true` these use the coupled aerodynamic
transpose. Each candidate replaces complete sections. Mass increments
include changes in blade area and the square of the cap side. Predicted
RF changes only rank proposals. A fresh FE evaluation decides acceptance.

The guided search ranks one- and two-zone changes in order of mass.
Bounds on the best attainable utilization and mass let it skip groups
of pairs that cannot win the linearized comparison. It retains the
original tie order without storing a list of all pairs. The worst-case
pair count still grows quadratically. By default it can stop at
`no_predicted_improvement`.
Use `certify=true` to continue checking the remaining neighbors subject
to the design budget. A full verification of the returned design and a
complete neighborhood sweep answer different questions.

Read `catalogue_search.json` for the evaluation history and the separate
`feasible`, `complete` and `verified` flags. A completed search certifies
only the specified neighborhood. The independent final analysis is outside
the budget and compares every utilization against the original evaluation.
Each design directory contains `catalogue_check.json` with the individual
checks and, for coupled runs, `aeroelastic.json` with convergence histories.
See [the executable example](test/rf_catalogue_sizing_test.jl).

Boxer warns if an elastic span edge retains less than 10% of its original
spanwise spacing. This is a mesh sensitivity warning. If two span rows
cross, Boxer stops the load update and reports the row
numbers, chord position, original spacing and relative spanwise motion.
Check the lateral restraint of the affected component and the adjacent
wing structure. A change in the requested span count can move a row very
close to a fixed planform station. Compare several spacings and review the
physical displacement before relying on a converged result.

Internal full-precision decks include the OpenJFEM extension
`PARAM,JFLOAD64,1`. It keeps FORCE and MOMENT magnitudes and components in
double precision when the solver reads them back. This preserves the small
load changes used for sensitivities. The usual reference-compatible rounding
applies when this parameter is absent or zero.

**Apply optimized properties** changes the Study dimensions only. A
subsequent standalone **FE Analysis** uses the Study's prescribed loads.
Use the optimization verification results for the coupled RF assessment.

**Worst RFs for adjoints (%)** defaults to **10**. Boxer ranks physical checks
across the selected cases from lowest RF up and rounds the requested count up.
It also keeps cutoff ties, binding and violated constraints, and checks with
nonzero optimization weights. Setting 100 includes every demanded check.
Every trial and the independent final FE solve still check all RFs. Missing
coverage or an RF at or below the policy prevents applying the candidate. The
convergence tolerance cannot relax that policy.

For individual RF sensitivities and sizing, open **Results / Stress Report / RF sensitivities and structural
sizing**. Select physical failure checks and continuous dimensions to compute
the RF/utilization Jacobian, a Jacobian-vector product, a mode-cluster-aware
directional derivative or a weighted adjoint gradient. The same section offers
bounded minimum-mass sizing, a before/after dimension table, native matrix
exports and an independent final RF verification. Completed sizing applies
the final assessed dimensions, regenerates the FEM and displays the updated
property color field. The Study is marked unsaved. These are full
equilibrium derivatives, separate from the immediate fixed-force estimates
used while editing properties. RF support covers generated fixed-geometry
SOL101 and eligible elastic SOL106 geometric-stiffness states with supported
structural inertia. Nonlinear formulation and coverage restrictions are
identified explicitly. Follow the [RF sensitivity and sizing instructions](SENSITIVITY_METHOD.md#reserve-factor-derivatives-and-structural-sizing).

Launching a new FE, aerodynamic, sensitivity or sizing analysis clears previous
result fields, tables and deformed shapes. Results from the current run appear
as they become available. **Assessment** starts at **Minimum RF**.

Under **Analysis / Sensitivity**, choose **Analysis** independently of the response,
then select an eligible load case and the design variables. SOL101 offers
displacement/shell/bar stress, SOL103 modal eigenvalues, SOL105 buckling factors,
and SOL106 displacement at the converged full-load nonlinear state. For
Boxer-generated wings, the legacy geometric SOL106 derivative includes the
change in prestress in the fixed engine CBARs and axial tube stays. These
members retain their dimensions during differentiation. The preflight
checks the attachment inventory and rejects unknown rod definitions.
Use fixed-direction loads for these structural sensitivities. The current
model catalogue controls availability and explains disabled analyses, responses
and load cases. SOL106 stress derivatives are not supported. The sensitivity
analysis choice does not change the ordinary FE Analysis choice or the source
solution of an imported deck. Panel-local variables and shared
defaults are distinct variables; the interface shows their actual scope.
Study files save the selected design-variable IDs and response setup. On
reopening, Sensitivity automatically reads the current property catalogue and
restores the checked variables when the model is ready. An explicitly empty
selection stays empty; unavailable saved IDs are reported until removed by the
user. An unavailable saved analysis or case remains visible and blocked until
corrected explicitly. Older studies infer SOL103 from modal objectives, SOL105
from buckling objectives, and SOL101 from displacement/stress objectives.
Restoring or changing a selection does not start an analysis; press **Run
sensitivity** explicitly. Completed historical requests remain unchanged.
Use **Add component variables** to add independent spar-web/cap, rib and
leading-edge variables to an existing selection. Newly available variables are
not silently added to a saved selection. Shared-default derivatives describe all
their attached components together; separate rib/bay derivatives require selecting
the local variables and explicitly running sensitivity again. Component grids
show unselected physical locations as **Not selected**, rather than copying a
shared derivative into every location.
The property filter defaults to **Wildcards**. Examples: `P*` (or `P_`) selects names
beginning with P, `*skin*` finds "skin" anywhere, and `*bar*lower*` finds "bar"
followed by "lower" within a name, group or ID. Other characters are literal;
a trailing underscore is a name-prefix shortcut. **Text** and **Regex** modes
remain available for literal phrases and regular expressions. **Add matches**
adds matching variables without clearing earlier selections, so successive
patterns build a selection. Invalid expressions show an error without changing
it. After a mesh update, an existing catalog refreshes to the new definition;
the Run button explains any remaining blocker and offers the relevant recovery
action. Refreshing properties or editing a selection never starts a solve.
There is no fixed variable-count limit: **Add matches** includes every match in
the current model, including entries outside the visible scrolling window.
Study files and saved sensitivity results retain the complete selection. Large
lists render only the nearby rows; the range shown above the list describes
the displayed rows, not a limit on selection or calculation. To extend a Study
previously stopped at 4,096 variables, refresh model properties and click
**Add matches** with the desired filter (clear the filter to select everything).
The **? Help** button beside the filter explains regex syntax, examples,
additive selection and the difference between clearing a filter and selection.

The default is an **analytic discrete adjoint**. For a static scalar response it
uses one forward solve and one shared adjoint solve, followed by exact chain-rule
element derivatives and contractions. Explicit formulas and automatic
differentiation of native kernels replace property finite differences. The
legacy operator-difference method remains an explicit comparison option.
Read [SENSITIVITY_METHOD.md](SENSITIVITY_METHOD.md) for equations, work counts,
supported formulations and limitations.

Results include signed and normalized derivatives, residual checks, analytic
derivative/solve counts and timings (step comparisons in legacy mode). **Open data table** opens
component grids and complete/shared-property lists with CSV export. Choose
upper/lower skins and stringers, spar webs, spar caps, rib webs, rib stiffeners,
leading-edge skins or leading-edge ribs. Local derivatives are arranged by
component and rib/bay; shared default/material derivatives appear once in a
separate list with their full scope. They are not divided into artificial local
sensitivities. Groups reflect the recorded run; uncomputed values are explicit.
Color fields
automatically fit the actual finite minimum and maximum of the relevant data.
The component table uses its selected group, property family, quantity and filter;
raw derivatives with different units have separate scales. All-negative or
all-positive values no longer create an unused opposite half of the scale.
The viewport uses mapped properties and, when enabled, only visible elements.
Explicit manual viewport limits still take precedence. Uniform values have a
single-valued scale; missing derivatives stay gray and are excluded from bounds.

Sensitivity color fields
display the derivative of the selected scalar response with respect to the
property attached to each element, not a new local stress solution. A shared
property repeats its one derivative on its member elements. Local panel
derivatives take precedence over shared defaults in the corresponding field.
Sensitivity table numbers use a selectable signed scale with a neutral zero
where zero is within the actual range. Raw derivatives have separate ranges for each unit; normalized values
share a dimensionless range. Limits follow the displayed rows and filter.
Failed/unavailable values remain uncolored, and CSV keeps full precision.

Sensitivity and import workers reuse the selected solver's precompiled package
instead of loading a fresh copy of its source module. Progress and timing files
separate package loading, baseline parsing, analysis, compilation and export.
Installation or source changes can still require a one-time cache rebuild, and
first-use compilation can remain within the generator/solver process. No
stiffness, solve tolerance or derivative formula is changed by this optimization.
Native imports use a separate reusable parser process and avoid parsing the
same deck twice. Its reduced compilation optimization affects import only;
analysis workers retain their normal solver settings. First import still
includes package startup/compilation; subsequent imports reuse that work.

**Results / Sensitivity** becomes available after a sensitivity analysis. Its
**Show sensitivity field** button is orange until the field is displayed, then
green. The primal solution is also available in **Results / FE Results** without
another solve. **Show baseline case** selects that original solved case;
the retained baseline deck and native/portable result files can be
downloaded. Existing solved cases remain available. Completed sensitivity runs
can be reopened without solving. Historical/stale compatibility is checked before
mapping values onto a current mesh.

VLM mesh, pressure/Cp, panel-force vectors and applied RBE3 loads can be displayed
with sensitivities. Each legend names its case. The aerodynamic view represents
the prescribed undeformed lattice, not a newly computed aeroelastic solution.

## Portable Reference export

The in-process API can write 16-column large fields when additional coordinate
and property precision is needed with traditional Reference line-length limits:

```julia
include("APPS/JFEM-Boxer/src/WingFEGen.jl")
using .WingFEGen
model = build_model(default_params())
write_reference(model, "wing_large.bdf"; large_field=true)
```

The default eight-column export remains available. Large-field cards use paired
`*` continuation lines. Generated CBAR entries leave the default convention
field blank, preserving BASIC-frame bar offsets. SOL105 explicitly applies
the selected SPC set to both
the static preload and its buckling subcase. Exact Float64 free-field output
used for native sensitivities remains separate from this portable format.

## Analysis output formats

In **Analysis → FE Analysis → Output formats**, choose **On** or **Off** for
each file type. A run can write several formats together. The same choices
apply to generated models and imported decks. Boxer always writes the results
JSON it needs for the Results view. Changing these settings affects the next
run and leaves the current mesh and results intact.

| Optional file | Default | Contents |
| --- | --- | --- |
| HDF5 (`.h5`) | Off | Results for post-processing |
| VTK (`.vtu`) | Off | Mesh and result fields for visualization |
| JFEM binary (`.jfem`) | On | Native viewer file |
| Markdown report (`.REPORT.md`) | On | Human-readable analysis report |
| Model JSON | Off | Parsed model, saved as the input filename plus `.json` |
| Card inventory (`.CARDS.JSON`) | Off | Input card counts and processing details |

Each run has its own output folder. Compact SOL 105 skips HDF5, VTK and
JFEM binary because it omits the full fields. Disabling compact output
restores those selections. Studies and generated-model TOML files keep the
existing `jfem.output_formats` setting. The default `jrs` enables the binary,
report and results JSON. The other flags are `h` for HDF5, `v` for VTK,
`m` for model JSON and `c` for card inventory.

## Analysis timings and buckling preload results

Generated-model results are displayed only when their source definition and
mesh are compatible with the current Study. Angle-constrained point offsets
are derived from the independent geometry inputs; their canonical representation
prevents harmless browser/Julia floating-point roundoff from rejecting an
otherwise unchanged analysis. Geometry, angle, load, material, property and
constraint edits still require compatible updated results. This check does not
accept results from a different model or bypass mesh identity checks.

**Analysis → FE Analysis → Run timeout (0 = unlimited)** sets an optional
elapsed-time limit in minutes, saved with the Study. The default, **0**, allows
FE and sensitivity analyses to finish without a time limit; **Stop** remains
available. A positive value limits each FE run, including startup/compilation,
or the whole sensitivity study. SOL101/SOL106 comparison children each get
their own limit. There is no separate two-hour sensitivity cap. The control
also applies to imported models. Existing studies retain their saved timeout;
set it to 0 to remove that limit.

The first FE or sensitivity analysis starts a Julia solver worker. Later analyses reuse that
process, its loaded packages and compiled methods. The worker uses the same
root `Project.toml` and `Manifest.toml` as the app, with the same optional
verified shared image. App and workers run without one.
First-use code can still compile during an analysis. Only one solver request runs
at a time; every request gets a fresh model, immutable deck snapshot, output
directory, result files and log. Per-request `JFEM_*` flags and CLI output
options are applied independently.

Sensitivity no longer starts a separate Julia process for each calculation.
Repeated runs can reuse both the baseline solver and derivative specializations.
The timing log distinguishes compilation from execution; the first run after
installation, a source update or worker restart can take longer. The shared
image-build workload covers imported properties and generated skin, T-stringer
and material derivatives; uncommon model features may still compile on first use.

You can run **SOL103** first, including on an installation without a custom
sysimage. The first run of a solution may take several minutes while Julia
compiles code. **Log** shows queue entry, the deck and output folder, timeout,
Julia version, image, thread counts, worker PID and session. During a quiet
step the server reports elapsed time about every 15 seconds. These messages
confirm that the server is monitoring the job. They do not measure numerical
convergence. Modal milestones include available iteration counts, converged
candidates and residuals. After the solver returns, Boxer checks the output
type and any required companion file before loading the results.

If a run fails, check **Log** for the last solver step, worker exit details,
exception and output verification messages. Download the full log for support.
An explicit timeout includes waiting for the worker and Julia compilation.
Each run's `solver_worker.json`
records its runtime, project, manifest hash, request index and start/finish
times; `run_manifest.json` also identifies the worker. `jfem_run.log` remains
the full downloadable log, including progress and timings. The unmodified
per-request console log is `solver_stdout.log`. The process keeps its original
`solver_bootstrap.log` in the run that started it. Boxer copies new diagnostics
from that stream to the active job's log, including when reusing the worker.

A failed analysis normally leaves the worker available. Cancelling or timing
out an active analysis stops its worker; the next run starts a fresh process.
Cancelling a queued request leaves the active request alone. A crashed worker
is replaced on the next run, and closing the app stops its owned worker and
rejects further submissions. Source, manifest or initialization-only runtime
setting changes also cause a fresh worker. The lightweight import worker keeps
its separate lifecycle; FE and sensitivity requests share the solver queue.

The focused regression runs with
`julia --project=. APPS/JFEM-Boxer/test/solver_worker_test.jl OUTPUT --native`
from the repository root. It checks real SOL101/103/105/106 reuse, load and
output isolation, recovery after errors, cancellation, crash/restart, timeout
and application shutdown. Use a separate output folder.

**Analysis / FE Analysis** explains the current EIGRL fields beside the modal
and buckling controls. The compact example
`EIGRL          11.0000-650.00000      10` consists of eight-character fields:
`EIGRL | SID=1 | V1=1e-6 | V2=50 | ND=10`. `METHOD=1` selects request 1;
`ND` requests ten roots. For SOL105 the bounds are dimensionless multipliers
of the selected static preload, not frequencies in Hz, and the interval may
contain fewer than ten roots. `1.0000-6` is compact notation for 0.000001.
Generated SOL103 requests leave the frequency bounds blank and use mass
normalization. Imported decks retain their source extraction settings unless
an analysis override is selected; inspect **Deck** for their exact values.

The completion message reports numerical solution time with Julia compilation
excluded. The Log and result summary separately show compilation within analysis
stages, deck/model preparation, export, and startup/package-loading overhead.
The solver writes the underlying per-stage measurements to `<deck>.TIMINGS.JSON`.
Assembly, constraints, equilibrium/eigenvalue solves and numerical recovery count
as solution work; result-file reading and viewport preparation are timed separately.
Older solver runs without measurements report unavailable solution time rather
than substituting their total elapsed time.

Every SOL105 calculation uses a static equilibrium preload. Its actual recovered
displacements and requested fields are available through **SOL101 preload** in
Results, without another static solve. When an imported source deck lists a
separate static subcase, selecting that original case also shows its preload.
Legacy local-METHOD decks use the solver's recorded preload ownership, even when
the source has no explicit STATSUB. Static fields suppressed by case-control
output requests remain suppressed; the retained preload displacement is still
available for visualizing the reference shape.

In **Analysis → FE Analysis**, the SOL105 **Export element strain energy and
density (ESE)** option writes `ESE(PLOT) = ALL` in Case Control. This standard
request includes both quantities for each static preload and buckling mode.
Imported decks may use `ESE = NONE` to disable a subcase, or `ESE(PLOT) = n`
to select the element IDs in Case Control `SET n`. Global requests apply to
subcases unless overridden. The source settings remain unchanged unless the
imported-analysis output override is enabled. The resulting energy and density
fields are available in the results JSON and field-view contours. Their units
are J and J/m³ for N-m inputs; modal values depend on arbitrary eigenvector
amplitude, so they are not physical critical-load energies. Compact eigenvalue
output suppresses these fields. See the [output request examples](../../utils/julia_tools/README.md)
for element-set syntax and supported request qualifiers.

Buckling modes use their own normalized display amplitude; changing the static
preload magnitude does not change the displayed mode size.

**Constraint reactions** provides independent force and moment displays for ordinary SOL101,
accepted SOL106 states, and their sensitivity baselines. SOL105 sensitivity
baselines retain a separate **SOL101 preload** variant; its reactions also follow
the buckling static-preload shape. Reaction arrows and numeric labels follow the
displayed constrained nodes, while the arrow multiplier changes only glyph size.
Normalized eigenmodes do not inherit physical preload reactions. Missing or
suppressed SPCFORCES output is explained beside the disabled controls.

In **Display / Loads&Constraints / Constraint reactions**, select the global
**Fx, Fy, Fz, Mx, My, Mz** components independently. **Force stem diameter** controls
the width of the solid force arrows; use **0** for automatic sizing. Its units are
metres for generated models, or the source model's length units for imported
models. **Arrow length multiplier** controls length separately. Component filters
also filter the numeric labels and visible-only geometry exports; they do not
change the calculated reactions. These display settings are saved in the Study.

## Portable checks

Startup prints the Julia version, thread count, package names and versions,
package timings, source-loading phases and local-listener readiness. A separate
progress process keeps elapsed-time messages visible during first-use Julia
compilation. No FEM or analysis is run while loading the application.

From the repository root:

```sh
julia --project=. APPS/JFEM-Boxer/test/portable_smoke_test.jl
julia --project=. APPS/JFEM-Boxer/test/reference_large_field_test.jl
julia --project=. APPS/JFEM-Boxer/test/portable_smoke_test.jl --native
```

The SOL105 preload regression compares its fields with an independent SOL101
solution and checks that exporting the preload does not solve equilibrium again.
Its saved synthetic results can also exercise the browser case selectors:

```sh
julia --project=. APPS/JFEM-Boxer/test/sol105_preload_results_test.jl <preload-output-dir>
julia --project=. APPS/JFEM-Boxer/test/export_sol105_preload_browser_fixtures.jl <preload-output-dir> <browser-fixture-dir>
node APPS/JFEM-Boxer/test/sol105_imported_case_selection_browser_test.cjs <browser-fixture-dir>
```

The optional browser check requires Playwright and its Chromium browser
(`npx playwright install chromium` after installing the Playwright package).
`WING_PLAYWRIGHT_MODULE` can specify the module path. By default it uses
Playwright's bundled browser; set `CHROME_PATH` only to use an explicit browser
executable. It reads the saved solver results and starts no new analysis.

The analytic CBAR derivative regression also checks coupled mass and section
offset derivatives against assembled native operators. Pass two scratch folders
for its synthetic input decks and numerical outputs:

```sh
julia --project=. APPS/JFEM-Boxer/test/sensitivity_analytic_beams_test.jl <scratch-input-dir> <scratch-output-dir>
```

The ordinary smoke test checks the factory model, mesh/deck generation,
aerodynamics, source discovery and browser assets without user data. The native
option additionally exercises a small solver case and adjoint worker, so it takes
longer on first use. Test-generated data are temporary or in an explicitly
selected output directory. Portable browser/data unit checks use Node.js only
when running those developer checks; Node is not a runtime prerequisite.

```sh
node APPS/JFEM-Boxer/test/portable_frontend_test.cjs
node APPS/JFEM-Boxer/test/study_files_test.cjs
node APPS/JFEM-Boxer/test/result_palettes_test.cjs
node APPS/JFEM-Boxer/test/property_display_test.cjs
node APPS/JFEM-Boxer/test/load_glyphs_test.cjs
node APPS/JFEM-Boxer/test/sensitivity_filter_test.cjs
node APPS/JFEM-Boxer/test/sensitivity_component_selection_test.cjs
node APPS/JFEM-Boxer/test/jfem_timing_test.cjs
node APPS/JFEM-Boxer/test/sensitivity_component_availability_test.cjs
node APPS/JFEM-Boxer/test/sensitivity_component_tables_test.cjs
node APPS/JFEM-Boxer/test/import_and_table_colors_test.cjs
node APPS/JFEM-Boxer/test/panel_explode_test.cjs
node APPS/JFEM-Boxer/test/scene_lighting_test.cjs
node APPS/JFEM-Boxer/test/support_glyphs_test.cjs
node APPS/JFEM-Boxer/test/reference_import_large_test.cjs
node APPS/JFEM-Boxer/test/abaqus_import_test.cjs
node APPS/JFEM-Boxer/test/solid_geometry_test.cjs
node APPS/JFEM-Boxer/test/solid_binary_test.cjs
node APPS/JFEM-Boxer/test/sections_viewer_test.cjs
node APPS/JFEM-Boxer/test/imported_analysis_test.cjs
node APPS/JFEM-Boxer/test/imported_follower_display_test.cjs
julia --project=. APPS/JFEM-Boxer/test/startup_progress_test.jl
julia --project=. APPS/JFEM-Boxer/test/job_log_progress_test.jl
julia --project=. APPS/JFEM-Boxer/test/imported_analysis_overlay_test.jl
julia --project=. APPS/JFEM-Boxer/test/shell_display_payload_test.jl
julia --project=. APPS/JFEM-Boxer/test/portable_paths_test.jl
julia --project=. APPS/JFEM-Boxer/test/sensitivity_component_selection_test.jl /path/to/test-output
julia --project=. APPS/JFEM-Boxer/test/payload_roundtrip_test.jl
julia --project=. APPS/JFEM-Boxer/test/reference_source_test.jl
julia --project=. APPS/JFEM-Boxer/test/reference_import_smoke_test.jl
julia --project=. APPS/JFEM-Boxer/test/abaqus_import_test.jl
julia --project=. APPS/JFEM-Boxer/test/abaqus_import_worker_test.jl
julia --project=. APPS/JFEM-Boxer/test/reference_case_metadata_test.jl
julia --project=. APPS/JFEM-Boxer/test/model_entities_payload_test.jl
julia --project=. APPS/JFEM-Boxer/test/follower_metadata_test.jl
julia --project=. APPS/JFEM-Boxer/test/imported_analysis_test.jl
```

The importer readiness check also uses Playwright's bundled Chromium by default:

```sh
node APPS/JFEM-Boxer/test/reference_ready_browser_test.cjs
node APPS/JFEM-Boxer/test/abaqus_import_browser_test.cjs
```

For this check, `WINGFEGEN_PLAYWRIGHT_MODULE` overrides the module path and
`CHROME_BIN` selects an explicit browser executable. No solver is started.

Analysis-selector and Study-persistence checks use synthetic capability metadata
and do not start a solver:

```sh
node APPS/JFEM-Boxer/test/sensitivity_setup_persistence_test.cjs
node APPS/JFEM-Boxer/test/sensitivity_variant_persistence_test.cjs
node APPS/JFEM-Boxer/test/sensitivity_solution_selection_browser_test.cjs <evidence-dir> playwright
```

The browser check uses bundled Chromium unless `CHROME_PATH` names an explicit
browser executable. Its second argument may be an installed Playwright module
directory. It covers all four analyses, imported case eligibility, nonlinear
displacement restrictions, saved settings, stale catalogue responses and
immutable historical requests.

Constraint-reaction presentation can reuse the completed synthetic preload
fixture without additional solver calls:

```sh
julia --project=. APPS/JFEM-Boxer/test/sensitivity_baseline_reactions_test.jl <preload-test-output> <reaction-evidence-dir>
node APPS/JFEM-Boxer/test/sensitivity_reactions_browser_test.cjs <reaction-evidence-dir> playwright
```

`<preload-test-output>` is the output directory of
`sol105_preload_results_test.jl`, containing `SOL105.bdf` and its `results/`
native JSON. The check exports a separate presentation fixture and verifies
ordinary and sensitivity preload reactions, normalized-mode exclusions,
deformed glyph positions, visibility controls and explicit unavailable states.
The browser uses bundled Chromium or the explicit `CHROME_PATH` override.
For an additional check of an already completed generated SOL106 baseline, append
its saved study TOML and baseline run directory to the Julia command. The exporter
rebuilds only that model and reads its existing `baseline_native.json`; the same
browser command then also checks the actual nonlinear reactions, deformed
positions, numeric labels and signed nodal inspection values. No new solve is run.

Component-table routing can be reproduced with the included synthetic fixture
producer. Its derivatives are deliberately synthetic and verify display routing,
selection, and persistence only:

```sh
julia --project=. APPS/JFEM-Boxer/test/component_sensitivity_table_fixture.jl <table-fixture-dir>
node APPS/JFEM-Boxer/test/sensitivity_component_availability_test.cjs <table-fixture-dir>/table_fixture.json
node APPS/JFEM-Boxer/test/sensitivity_component_selection_browser_test.cjs <evidence-dir> playwright <table-fixture-dir>/table_fixture.json
```

The separate numerical-table integration check consumes an **already completed**
SOL101 analytic-adjoint run. It does not generate derivatives or start a solve:

```sh
node APPS/JFEM-Boxer/test/sensitivity_component_numeric_table_test.cjs <numeric-fixture.json> <evidence-dir>
```

The JSON contract is `{ "catalog": ..., "result": ..., "rib_count": R }`.
`catalog` must come from `sensitivity_catalog` for the exact saved baseline
model, `result` is the unchanged saved numerical result, and `R` is that model's
rib count. The qualifying fixture has at least three ribs, all 11 component
parts, single-thickness web/leading-edge shell families, square spar caps, and
four-dimension T rib stiffeners. Its request and returned rows contain exactly
all catalogue variables with a `component_key`, one successful finite derivative
per physical PID. The result records `method="analytic_discrete_adjoint"`, one
forward solve, one adjoint solve, zero perturbed forward solves, and zero
finite-difference samples. At least two front-web bay derivatives must differ.

To package a qualifying saved run, start `julia --project=.` at the
repository root and run the following, replacing the three example filenames.
This rebuilds only the saved baseline model and retains the result values:

```julia
include("APPS/JFEM-Boxer/src/WingFEGen.jl")
using .WingFEGen, JSON
model = build_model(read_input("saved_baseline.toml"))
result = JSON.parsefile("saved_result.json")
@assert result["baseline_model_signature"] == WingFEGen.sensitivity_model_signature(model)
fixture = Dict("catalog" => WingFEGen.sensitivity_catalog(model),
               "result" => result, "rib_count" => length(model.grid.ribs))
write("numeric-fixture.json", JSON.json(fixture))
```

The synthetic routing fixture cannot substitute for this numerical fixture.
Keep saved runs, fixtures, generated CSVs, and screenshots in a scratch directory
outside the repository.

The solver's separate curated validation suite is described in the repository
[validation guide](../../validation/README.md).

The root-load plots, coordinate policy and incremental RF path have focused
checks runnable from the repository root:

```text
node APPS/JFEM-Boxer/test/potato_plots_test.cjs
node APPS/JFEM-Boxer/test/coordinate_inputs_test.cjs
node APPS/JFEM-Boxer/test/rf_incremental_test.cjs
node APPS/JFEM-Boxer/test/rf_sizing_estimate_test.cjs
julia --project=. APPS/JFEM-Boxer/test/rectangular_beam_rf_test.jl
node APPS/JFEM-Boxer/test/rf_compute_worker_browser_test.cjs <evidence-dir> <playwright-module>
```

The worker browser check uses explicit synthetic recovery to verify transport,
full/scoped numerical agreement, freshness and cancellation. It needs Playwright
and Chrome (`CHROME_PATH` can select the executable), but no running Boxer server
or solver. Native solver recovery remains a separate validation step.

## Source layout

The independent aerodynamic regression checks run from the repository root:

```text
julia --startup-file=no --project=. APPS/JFEM-Boxer/test/aerodynamic_study_test.jl
node APPS/JFEM-Boxer/test/aerodynamic_study_data_test.cjs
node APPS/JFEM-Boxer/test/aerodynamic_reference_plots_test.cjs
```

The browser acceptance test needs a dedicated Boxer server, Chrome and a
Playwright module. It changes the test browser's definition, runs actual VLM
jobs and writes screenshots and exports to the chosen private output folder:

```text
node APPS/JFEM-Boxer/test/aerodynamic_study_browser_test.cjs http://127.0.0.1:PORT PRIVATE_OUTPUT_FOLDER PLAYWRIGHT_MODULE
```

| Path | Purpose |
| --- | --- |
| `src/` | Geometry, mesh, properties, loads, solver integration, sensitivities and HTTP server |
| `web/` | Browser UI, rendering and detached editors |
| `web/vendor/` | Bundled browser dependencies and their license notices |
| `examples/CASA_212/CASA_212.wingfem.json` | CASA C-212 workshop Study |
| `test/` | Selected self-contained checks |
| Root `setup.cmd` / `setup.sh` / `setup.command`; app OS launchers | Shared dependency/image setup, then local startup |
| Root `Project.toml`, `Manifest.toml` | Shared solver/app dependency environment |

Original application source is covered by the repository [LICENSE](../../LICENSE).
Third-party libraries retain their own licenses; see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Results availability is evaluated for the selected load case. With no physical
or sensitivity results for that case, its Results labels are gray; retained
results that no longer match the definition remain marked as stale.

For static result display, load-glyph origins, the VLM lattice and VLM force
centers follow the deformed structural shape. Participating aerodynamic FORCE
vectors use SOL101's first-order or SOL106's finite-rotation follower law.
Display magnification affects geometry but never the physical force direction.
Inertial loads and MOMENT directions remain fixed in global axes. Prescribed
VLM pressure is not recomputed as an aeroelastic solution.

### Desktop file selection

For a model with INCLUDE files, choose its root deck in the system file chooser. In Folder fragments mode, Browse selects a directory. Windows uses Explorer, macOS uses the system chooser, and Linux opens KDialog or Zenity when installed. Without a desktop chooser, use the built-in folder browser or enter the full deck path. Cancel leaves the open project unchanged.
