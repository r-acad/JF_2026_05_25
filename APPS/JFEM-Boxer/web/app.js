globalThis.WingCoordinates?.install(document);
/* =========================================================================
   JFEM-Boxer web app
   -------------------------------------------------------------------------
   Parameters arrive from Julia as JSON together with the schema that drives
   this form. Live mesh and Create FEM post the parameters back as JSON;
   the generated mesh comes back as MsgPack with
   the coordinates and the connectivity carried in binary blobs, which are
   reinterpreted as typed arrays and handed straight to Babylon.js.

   Run in JFEM writes the deck, starts the solver, streams its console output
   while it works, and when it finishes pulls the results back and draws them
   as a deformed shape with a contour.
   ========================================================================= */
"use strict";

/* --- layer appearance ---------------------------------------------------- */

const GROUP_STYLE = {
  UPPER_SKIN:     { color: "#4a90d9", alpha: 0.55 },
  LOWER_SKIN:     { color: "#2a6aa8", alpha: 0.55 },
  UPPER_SKIN_RUNOUTS: { color: "#4a90d9", alpha: 0.55 },
  LOWER_SKIN_RUNOUTS: { color: "#2a6aa8", alpha: 0.55 },
  FRONT_SPAR_WEB: { color: "#e2761b", alpha: 0.95 },
  INTERNAL_SPAR_WEB: { color: "#cc671d", alpha: 0.95 },
  REAR_SPAR_WEB:  { color: "#b05a10", alpha: 0.95 },
  RIB_WEBS:       { color: "#3fa65a", alpha: 0.95 },
  RIB_STIFFENERS: { color: "#a9e4ef" },
  LE_UPPER_SKIN:  { color: "#6eafe6", alpha: 0.55 },
  LE_LOWER_SKIN:  { color: "#397eb8", alpha: 0.55 },
  LE_RIB_WEBS:    { color: "#62bc7c", alpha: 0.95 },
  LE_RIB_NOSE:    { color: "#62bc7c", alpha: 0.95 },
  STRINGERS:      { color: "#ffdf00" },
  STRINGER_WEBS:  { color: "#ffdf00", alpha: 0.95 },
  STRINGER_FLANGES: { color: "#e9b840", alpha: 0.95 },
  STRINGER_RUNOUTS: { color: "#ffdf00" },
  SPAR_CAPS:      { color: "#ff8c00" },
};

for(const [name,color]of Object.entries({MOVABLE_UPPER_SKIN:"#36bdd2",MOVABLE_LOWER_SKIN:"#2998b2",MOVABLE_HINGE_WEB:"#de75b0",MOVABLE_SPAR_WEB:"#ba77d9",MOVABLE_RIB_WEBS:"#ed92b9",MOVABLE_HINGE_LUGS:"#f4a340"}))for(const suffix of ["","_TRIAS"])GROUP_STYLE[name+suffix]={color,alpha:.85};

for(const name of ["UPPER_SKIN","LOWER_SKIN","FRONT_SPAR_WEB","REAR_SPAR_WEB","INTERNAL_SPAR_WEB","LE_UPPER_SKIN","LE_LOWER_SKIN"]) GROUP_STYLE[name+"_KINKS"] = GROUP_STYLE[name];

// Bars render last, but obey structural depth unless the user explicitly
// enables "Show bars through surfaces".
const BAR_RENDER_GROUP = 3;
const FOREGROUND_BARS = new Set(["STRINGERS", "STRINGER_RUNOUTS", "SPAR_CAPS", "RIB_STIFFENERS"]);
const isForegroundBar = group => !!group && FOREGROUND_BARS.has(group.base_group || group.name);

const EXTRA_STYLE = {
  NODES:        { color: "#ecf4ff", label: "Structural nodes" },
  AERO_SURFACE: { color: "#8fa0b3", alpha: 0.12, label: "Deformed Aerodynamic loft" },
  MESH_EDGES:   { color: "#33465a", alpha: .9, label: "Element edges" },
  RBE3:         { color: "#f4b8d6", label: "RBE3 for Loads" },
  RBE3_NODES:   { color: "#e45ad4", label: "Aerodynamic load reference nodes" },
  FUEL_RBE3:    { color: "#f4b8d6", label: "Fuel RBE3 spiders · 123456" },
  FUEL_RBE3_NODES: {color: "#146b3a", label: "Fuel / structural mass reference nodes"},
  SPC:          { color: "#ff4d6d", label: "Constraints (SPC)" },
  SUPPORT_FORCES: { color: "#b8cadb", label: "Constraint forces (XYZ)" },
  SUPPORT_MOMENTS: { color: "#b8cadb", label: "Constraint moments (XYZ)" },
  AERO_LOADS:   { color: "#b8cadb", label: "Applied force components · aero, structure and fuel" },
  AERO_MOMENTS: { color: "#b8cadb", label: "Applied moment components (Nm)" },
  VLM_MESH:     { color: "#b5cbdf", label: "Vortex lattice mesh" },
  VLM_PRESSURE: { color: "#e9b04d", label: "VLM pressure jump" },
  VLM_FORCES:   { color: "#e45ad4", label: "VLM normal pressure forces" },
  FUEL_TANK:    { color: "#50dfa3", label: "Fuel tank volume (undeformed)" },
  SHELL_AXES:   { color: "#ef5f6b", label: "Shell local x axes" },
  MATERIAL_AXES:{ color: "#ef5f6b", label: "Shell material axes" },
  BAR_AXES:     { color: "#4cc38a", label: "Bar local x/y/z axes" },
};

// A new FEM shows the aerodynamic loft, translucent while no displacement shape is displayed, and its span cuts.
const DEFAULT_HIDDEN = new Set(["NODES", "UNDEFORMED", "AIRFOIL_SECTIONS", "REFERENCE_AERO", "VLM_MESH", "VLM_PRESSURE", "VLM_FORCES", "SHELL_AXES", "MATERIAL_AXES", "BAR_AXES", "COORDINATE_SYSTEMS"]);

/* A mode is animated at a fixed, comfortable rate rather than its real
   frequency, which would be a blur above the first few modes. */
const ANIMATION_HZ = 0.5;

/* --- application state --------------------------------------------------- */

const state = {
  schema: [],
  values: {},
  inputFile: "",
  importedDeck: null,
  diskResults: null,
  data: null,
  engine: null,
  scene: null,
  camera: null,
  root: null,
  layers: new Map(),   // name -> { meshes, visible, color, count, label }
  layerRowControls: new Map(),
  edgeVisibilityKey: null,
  bbox: null,
  diag: 1,
  busy: false,
  // geometry that follows a result
  baseline: null,      // Float32Array, undeformed Babylon positions of all nodes
  deformed: null,      // Float32Array, scratch for the deformed positions
  deformable: [],      // { mesh, map, buf }  map null means one vertex per node
  markers: [],         // { mesh, node }
  shellMeshes: [],     // meshes that can carry a contour
  barMeshes: [],
  // results
  results: null,
  activeMode: -1,
  contourIdx: 0,
  contourPreference: null,
  phase: 0,
  realScale: false,
  solverProgress: null,
  jobId: null,
  polling: false,
  logCursor: 0,
  modelDirty: false,
  studyDirty: true,
  newStudyPending: false,
  studyRevision: 0,
  studyEpoch: 0,
  analysisEpoch: 0,
  autosave: null,
  autosaveBusy: false,
  studyViewRevision: 0,
  studyRestoring: false,
  studyNotes: {text:"",history:[]},
  studyCommentOpen: false,
  studyCommentDraft: null,
  studyCreatedAt: null,
  studySavedAt: null,
  recentStudies: null,
  studyRecentId: null,
  modelSignature: null,
  jobSignature: null,
  selectedElement: null,
  selectedCoordinate: null,
  selectedNode: null,
  selectionMesh: null,
  inspectionHighlight: null,
  geometryTools: null,
  nodeIds: null,
  elements: new Map(),
  viewPlanes: null,
  supportGlyphs: null,
  aeroDisplay: null,
  geometryPreview: null, geometryModelSignature:null, geometryPreviewFitOnLoad:true,
  loftCuts: null,
  temporaryHide: { geometry: null, fe: null }, temporaryHideChanging: false,
  layerGroupControls: new Map(),
  layerGroupCollapsed: new Map(),
  deckUrl: null,
  lastDeck: null,
  deckLoadPromise: null,
  deckRevision: 0,
  loadCases: [],
  editingCase: null,
  activeCase: 1,
  resultCases: null,
  resultVariantPreference: "",
  comparisonMeshes: [],
  vlm: null,
  loadPlots: null,
  potatoPlots: null,
  aerodynamicStudy: null,
  sensitivity: null, sensitivityBusy: false, sensitivityJob: null, sensitivityTimer: null, sensitivitySignature: null, sensitivityActivity: null,
  sensitivityResult: null, sensitivityMeta: null, sensitivityMap: null,
  panelIndex: null, panelView: null, propertyDisplay: null, rfField: null,
  rfFieldIntent: null, // Display request only; never retains old RF values during a run.
  weightsView: null,
  fuelIsolation: null,
  lastTransfer: { bytes: 0, seconds: 0 },
  loadLayerVisibility: new Map(),
  autoMeshEnabled: true,
  autoMeshReady: false, // enabled only after the real input form has loaded
  autoMeshPending: false,
  autoMeshDueAt: 0,
  lastEditedSignature: null,
  autoMeshTimer: null,
  meshRequestInFlight: false,
  solverStarting: false,
  loadingInput: false,
  pollTimer: null,
  workspaceBusy: false,
  studyFile: null,
  studyFileHandle: null,
  tomlFile: null,
  lastFileSave: null,
  parameterLocks: null,
  planformEditor: null,
  sparEditor: null,
  leadingEdgeGaps: null,
};
if (typeof WingParameterLocks !== "undefined") state.parameterLocks = WingParameterLocks.create({ document, getSchema: () => state.schema });
if (typeof WingProjectMenu !== "undefined") WingProjectMenu.install(document);

/* --- logging ------------------------------------------------------------- */

const logEl = document.getElementById("log");
const LIVE_LOG_LINES = 1200, LIVE_LOG_BATCH = 120, LIVE_LOG_LINE_CHARS = 8192;
const liveLog = { queue: [], timer: null, discarded: 0, follow: true };

function log(msg, cls) {
  logBatch([{ text: msg, kind: cls }]);
}

function logBatch(messages) {
  const time = new Date().toLocaleTimeString();
  for (const item of messages) {
    const text = String(typeof item === "string" ? item : item.text);
    liveLog.queue.push({ text: text.length > LIVE_LOG_LINE_CHARS ? text.slice(0, LIVE_LOG_LINE_CHARS) + " … [full line in disk log]" : text,
      kind: typeof item === "string" ? "info" : item.kind || "info", time });
  }
  if (liveLog.queue.length > LIVE_LOG_LINES) {
    liveLog.discarded += liveLog.queue.length - LIVE_LOG_LINES;
    liveLog.queue.splice(0, liveLog.queue.length - LIVE_LOG_LINES);
  }
  if (liveLog.timer === null) liveLog.timer = setTimeout(flushLog, 16);
}

function flushLog() {
  liveLog.timer = null;
  const visible = !logEl.getClientRects || logEl.getClientRects().length > 0;
  // At most one scroll measurement per batch. Never force layout per line.
  const follow = !visible ? liveLog.follow : logEl.scrollHeight - logEl.scrollTop - logEl.clientHeight < 32;
  const fragment = document.createDocumentFragment();
  const lines = liveLog.queue.splice(0, LIVE_LOG_BATCH);
  for (const item of lines) {
    const line = document.createElement("div"), stamp = document.createElement("span"), span = document.createElement("span");
    stamp.className = "t"; stamp.textContent = item.time + "  ";
    span.className = item.kind; span.textContent = item.text;
    line.appendChild(stamp); line.appendChild(span); fragment.appendChild(line);
  }
  const oldTop = logEl.scrollTop;
  const pruneCount = Math.max(0, logEl.childElementCount + lines.length - LIVE_LOG_LINES);
  const first = logEl.firstElementChild, lastPruned = pruneCount ? logEl.children[Math.min(pruneCount, logEl.childElementCount)-1] : null;
  const removedHeight = visible && !follow && first && lastPruned ? lastPruned.offsetTop + lastPruned.offsetHeight - first.offsetTop : 0;
  logEl.appendChild(fragment);
  while (logEl.childElementCount > LIVE_LOG_LINES) { logEl.firstElementChild.remove(); liveLog.discarded++; }
  if (visible && follow) logEl.scrollTop = logEl.scrollHeight;
  else if (visible && !follow) logEl.scrollTop = Math.max(0, oldTop - removedHeight);
  const note = document.getElementById("log-retention");
  if (note) note.textContent = liveLog.discarded ? "Live view limited to the latest " + LIVE_LOG_LINES + " lines. " + liveLog.discarded.toLocaleString() + " older lines hidden; the complete solver log is preserved on disk." : "Live output is batched to keep the interface responsive. The complete solver log is preserved on disk.";
  if (liveLog.queue.length) liveLog.timer = setTimeout(flushLog, 16);
}

if (logEl.addEventListener) logEl.addEventListener("scroll", () => {
  if (logEl.getClientRects().length) liveLog.follow = logEl.scrollHeight - logEl.scrollTop - logEl.clientHeight < 32;
}, { passive: true });
document.getElementById("btn-clear-log").onclick = () => {
  if (liveLog.timer !== null) clearTimeout(liveLog.timer);
  liveLog.timer = null; liveLog.queue = []; liveLog.discarded = 0; liveLog.follow = true;
  logEl.innerHTML = "";
  const note = document.getElementById("log-retention"); if (note) note.textContent = "Live display cleared. The full solver log remains on disk.";
};

function solverActivity(running, progress = null, options = {}) {
  const detail=progress?.description&&progress.stage_state==='started'?
    [progress.description,progress.next_step].filter(Boolean).join(' '):null;
  const presentation=activity()?.phase(detail?{...progress,detail}:progress||{stage:"startup"},options);
  if (running && !state.solverActivityToken) {
    const started=options.sensitivity?state.sensitivityActivityStarted:state.runActivityStarted;
    state.solverActivityStarted=Number.isFinite(started)?started:performance.now();
    state.solverActivityToken = activity()?.begin(presentation?.label||"Starting JFEM", {...presentation,started:state.solverActivityStarted});
  }
  if (running && presentation && state.solverActivityToken) activity()?.update(state.solverActivityToken,presentation);
  if (!running && state.solverActivityToken) { activity()?.end(state.solverActivityToken); state.solverActivityToken = null; }
  if (progress) state.solverProgress = progress;
  else if (running) state.solverProgress = null;
  updateLoadClock(running, state.solverProgress);
  const indicator = document.getElementById("jfem-running"), tab = document.getElementById("tab-log");
  if (indicator) { indicator.hidden = !running; indicator.textContent = options.sensitivity?"JFEM sensitivity is running":"JFEM is running"; }
  if (tab) {
    tab.classList.toggle("jfem-running", running);
    tab.setAttribute("aria-label", running ? "Log — JFEM is running" : "Log");
  }
  const status = document.getElementById("solver-progress");
  if (status && progress) {
    status.textContent = WingRunTimings.progressText(progress,options.outcome);
    status.hidden = false;
  } else if (status && running) { status.textContent = "Starting solver…"; status.hidden = false; }
  const runBadge = document.getElementById("run-badge");
  if (runBadge) runBadge.classList.toggle("jfem-running", running);
}

function updateLoadClock(running, progress) {
  const clock = document.getElementById("load-clock");
  if (!clock) return;
  clock.hidden = String(progress?.solution) !== "106";
  if (clock.hidden) return;
  const accepted = Math.min(100, Math.max(0, Number(progress.accepted_percent) || 0));
  const target = Math.min(100, Math.max(accepted, Number(progress.target_percent) || 0));
  const face = document.getElementById("load-clock-face");
  face.style.setProperty("--accepted-angle", accepted * 3.6 + "deg");
  face.style.setProperty("--target-angle", target * 3.6 + "deg");
  face.setAttribute("aria-valuenow", String(accepted));
  face.setAttribute("aria-valuetext", "Accepted load " + accepted.toFixed(2) + " percent; current target " + target.toFixed(2) + " percent");
  document.getElementById("load-clock-value").textContent = target.toFixed(1) + "%";
  document.getElementById("load-clock-title").textContent = "SOL106 · Case " + (progress.case_id || state.activeCase) + (running ? " · solving" : " · finished");
  document.getElementById("load-clock-accepted").textContent = "Accepted " + accepted.toFixed(2) + "%";
  document.getElementById("load-clock-detail").textContent = (running && progress.iteration ? "Iteration " + progress.iteration + " · " : "") + "Gold: target · green: accepted";
}

function badge(text, cls) {
  const b = document.getElementById("run-badge");
  if (!text) { b.hidden = true; return; }
  b.hidden = false;
  b.textContent = text;
  b.className = "badge" + (cls ? " " + cls : "");
}

/* --- binary helpers ------------------------------------------------------ */

// The blobs are written little-endian by Julia. Every mainstream platform is
// little-endian, but check once and swap if not so the viewer stays correct.
const LITTLE_ENDIAN = (() => {
  const b = new ArrayBuffer(2);
  new DataView(b).setInt16(0, 1, true);
  return new Int16Array(b)[0] === 1;
})();

function alignedBuffer(u8) {
  if (!ArrayBuffer.isView(u8) || u8.BYTES_PER_ELEMENT !== 1 || u8.byteLength % 4 !== 0)
    throw new Error("Invalid model/result buffer: expected binary 32-bit data. Reload the app and restart the server after updating; no geometry or results have been decoded from this malformed payload.");
  return (u8.byteOffset % 4 === 0)
    ? { buf: u8.buffer, off: u8.byteOffset }
    : { buf: u8.slice().buffer, off: 0 };
}

function swap32(u8) {
  const out = u8.slice();
  for (let i = 0; i < out.length; i += 4) {
    const a = out[i], b = out[i + 1];
    out[i] = out[i + 3]; out[i + 1] = out[i + 2];
    out[i + 2] = b; out[i + 3] = a;
  }
  return out;
}

function asF32(u8) {
  const src = LITTLE_ENDIAN ? u8 : swap32(u8);
  const { buf, off } = alignedBuffer(src);
  return new Float32Array(buf, off, src.byteLength / 4);
}

function asI32(u8) {
  const src = LITTLE_ENDIAN ? u8 : swap32(u8);
  const { buf, off } = alignedBuffer(src);
  return new Int32Array(buf, off, src.byteLength / 4);
}

/* --- number formatting --------------------------------------------------- */

function eng(x, digits) {
  if (typeof WingNumbers !== "undefined") return WingNumbers.format(x, digits === undefined ? 4 : digits);
  // Standalone viewer harnesses can load app.js without the optional widgets.
  if (!Number.isFinite(x)) return "—";
  const d = digits === undefined ? 4 : digits;
  if (x === 0) return "0";
  const a = Math.abs(x);
  if (a >= 1e5 || a < 1e-3) return x.toExponential(a >= 100 ? 2 : Math.max(d - 1, 1));
  const places = Math.max(d - 1 - Math.floor(Math.log10(a)), 0);
  return String(Number(x.toFixed(a >= 100 ? Math.min(2, places) : places)));
}

// Backend summary cells contain quantities with units. Format their standalone
// decimal tokens without touching entity IDs, raw logs, decks or stored data.
function reportValue(value) {
  if (typeof value === "number") return eng(value,6);
  return String(value).replace(/(?<![\w.])[+-]?\d+\.\d+(?:e[+-]?\d+)?(?![\w.])/gi,
    token => Math.abs(Number(token)) >= 100 ? eng(Number(token),9) : token);
}

/* --- form ---------------------------------------------------------------- */

const CASE_FIELDS = [
  ["method", "Load method", "loads.method"],
  ["match_aircraft_lift", "Match lift to aircraft mass and load factor", "loads.match_aircraft_lift"],
  ["aircraft_mass", "Complete aircraft mass (kg)", "loads.aircraft_mass"],
  ["maneuver_factor", "Aircraft load factor n (g)", "loads.maneuver_factor"],
  ["lift_total", "Half lifting-surface lift (N)", "loads.lift_total", "analytic"],
  ["distribution", "Lift distribution", "loads.distribution", "analytic"],
  ["speed", "Air speed (m/s)", "aero.speed", "vortex_lattice"],
  ["density", "Air density (kg/m³)", "aero.density", "vortex_lattice"],
  ["atmosphere", "Atmosphere", "aero.atmosphere"],
  ["altitude", "Geometric altitude (m)", "aero.altitude"],
  ["altitude_unit", "Altitude unit", "aero.altitude_unit"],
  ["speed_unit", "True airspeed unit", "aero.speed_unit"],
  ["speed_of_sound", "Speed of sound (m/s)", "aero.speed_of_sound"],
  ["alpha", "Angle of attack (deg)", "aero.alpha", "vortex_lattice"],
  ["torque_y", "Added y torque (N m)", "loads.torque_y"],
  ["load_factor", "Physical case scale", "loads.load_factor"],
  ["follower_forces", "Follower forces (SOL101 / SOL106)", "loads.follower_forces"],
  ["fuel_percent", "Fuel status (%)", "loads.fuel_percent"],
  ["structure_inertia", "Include structural inertia", "loads.structure_inertia"],
  ["fuel_accel_x", "Inertia acceleration x (g)", "loads.fuel_accel_x"],
  ["fuel_accel_y", "Inertia acceleration y (g)", "loads.fuel_accel_y"],
  ["fuel_accel_z", "Inertia acceleration z (g)", "loads.fuel_accel_z"],
  ["engine_thrust", "Engine thrust", "loads.engine_thrust"],
];
const CASE_GLOBAL_KEYS = new Set(["loads.label", ...CASE_FIELDS.map((field) => field[2])]);
const CHOICE_LABELS = {
  auto: "Automatic (solver default)", legacy_geometric: "Geometric stiffness · consistent residual", formal_shell_green_lagrange: "Shell energy · Green–Lagrange", formal_shell_von_karman: "Shell energy · von Kármán",
  rear_spar:"Local rear spar",front_spar:"Local front spar",global_y:"Angle from Y axis",
  beam: "Beams · PBARL T or blade sections", shell: "Shells · web and attached flange", surface_normal: "Normal to the local skin", coordinate_axis: "Along a coordinate-system axis", x: "X axis", y: "Y axis", z: "Z axis",
  inboard: "Inboard", outboard: "Outboard", flight_direction: "Line of flight", front_spar_angle: "Angle to local front spar", rear_spar_angle: "Angle to local rear spar",
  vertical: "Vertical", normal_to_chords_plane: "Normal to chords plane", normal_to_midplane: "Normal to local midplane", inherit: "Use global rib reference",
  analytic: "Prescribed lift", vortex_lattice: "Aerodynamic (VLM)",
  elliptical: "Elliptical", schrenk: "Schrenk (ellipse + chord)", chord: "Proportional to chord", uniform: "Uniform",
  distributed: "Distributed element mass (default)", bay_concentrated: "Bay-concentrated mass and inertia",
  "101": "101 · Linear static", "103": "103 · Normal modes", "105": "105 · Buckling",
  "106": "106 + 101 · Nonlinear comparison",
};
const HELP_TOPICS = {
  "Airfoils": { title:"Airfoil sections and spanwise interpolation", paragraphs:[
    "Choose the root, tip and optional intermediate sections at eta = y / half-span. Use a NACA code, the UIUC catalogue, or a local XFoil coordinate file. File coordinates are embedded in the Study so the saved section remains available offline. Airfoil plots show the original section surfaces, mid-camber line and dimensions; target loft thickness and twist are set separately in Geometry / Loft.",
    "Between adjacent stations eta_i and eta_j, set t = (eta - eta_i) / (eta_j - eta_i). At every fixed x/c, blend the normalized upper and lower ordinates separately: z/c = (1 - w) (z_i/c) + w (z_j/c). Linear uses w = t. Cosine uses w = (1 - cos(pi t)) / 2. Both exactly reproduce the station sections and remain between the two section ordinates.",
    "Linear has constant blend rate dw/deta = 1 / (eta_j - eta_i) within an interval and may change slope at a station. Cosine has dw/deta = pi sin(pi t) / (2 (eta_j - eta_i)): the blend starts and ends with zero slope and changes fastest midway. This smooths the normalized section transition at stations; it does not guarantee zero slope or curvature of the final 3D surface. Local chord scaling, twist, sweep, dihedral and planform transformations are applied after the section blend."
  ]},
  "Loft": {title:"Loft thickness, twist and vertical shift",paragraphs:[
    "Target t/c is optional. Enter stations using eta from 0 at the root to 1 at the tip and a chordwise thickness ratio, for example 0.12 for 12%. At each eta the source airfoils are blended first. Their upper/lower half-thickness is scaled to reach the interpolated maximum t/c while the mid-camber line stays fixed. The same outer surface is used by the structural mesh and aerodynamic geometry; this is not the shell material thickness.",
    "Twist stations specify geometric pitch in degrees about the Twist axis x/c. Positive is nose up and negative is washout. Without stations, the legacy Tip twist varies linearly from zero at the root. With a station table, the table replaces that law and can include nonzero root twist.",
    "Vertical shift translates each complete section along BASIC +Z, normal to the lifting surface's reference XY plane. Enter a signed percentage of the projected semi-span: shift in metres = semi-span times percentage / 100. For a 10 m semi-span, 2% adds 0.2 m. This is added to dihedral after section thickness and twist, without changing chord or section thickness. Both structural and aerodynamic geometry follow it. An empty schedule adds zero shift.",
    "Each schedule has its own interpolation. Between eta_i and eta_j let s=(eta-eta_i)/(eta_j-eta_i); the value is (1-w)value_i+w value_j. Linear uses w=s. Cosine uses w=(1-cos(pi*s))/2 and has zero interpolation slope at each station. Outside the entered station range the nearest endpoint value is held constant; one station defines a constant schedule over the full span. Leave target t/c disabled to retain the original airfoil thickness."
  ]},
  "Ribs": { title:"Master rib layout", paragraphs:[
    "Root and final ribs are fixed masters in flight direction. With no intermediate masters, the root rib pitch generates the original layout. Add a master at its rear-spar ETA and set its outgoing pitch to the next master. The generator fits a whole number of evenly spaced rear-spar arc-length bays and interpolates the rib directions between masters.",
    "Choose flight direction or an angle from the rear-spar segment immediately inboard of that master, toward the nose. 90 degrees is perpendicular. Drag a rear-spar anchor to move a master; drag its line or front handle to rotate it. Use the table for exact values. Invalid drafts stay editable; the generator rejects ribs that cross or leave the surface.",
    "The global rib plane reference can be Vertical, Normal to chords plane, or Normal to local midplane. Chords plane inclination rotates the XY reference sheet about BASIC +X; zero is horizontal and positive raises +Y. Enter the wing dihedral for straight inclined covers. The local option uses the tangent to the mean upper/lower cover surface at the rear spar, including camber, twist and shift. Masters can inherit or override the reference; secondary normals interpolate. Root and final boundary closures stay vertical.",
    "The drawing previews the untwisted reference geometry while editing and shows generated rib projections once the mesh is current. Lock mesh protects the layout. Study and TOML saves retain the master table. Leading Edge provides separate directions for individual rib extensions."
  ]},
  "Leading edge": { title:"Leading-edge ribs", paragraphs:[
    "The global orientation is the default for every leading-edge rib. Add an override by physical rib number for individual directions. Front-spar angles use the local segment at each attachment, toward the nose; 90 degrees is perpendicular. At a kink, select Inboard or Outboard globally or for that individual rib.",
    "A rib that misses the aerodynamic surface uses flight direction automatically. Its requested setting stays saved so later geometry edits can restore it. Red geometry and red result outlines identify fallbacks; the form and log report the affected ribs. Crossing or folded ribs still require editing. Leading-edge bays and bounds use the physical rib numbers from Structure > Ribs."
  ]},
  "Weights": { title: "Component masses and fuel", paragraphs: [
    "This tab reports the modeled half lifting surface from its root to the final structural rib, in kilograms and newtons. Dry structure includes both skins, spar and rib webs, T stringers, square spar caps and fixed-area runout connectors. Each skin total includes its runout triangles.",
    "Shell mass is the projected FE midsurface area times its PSHELL thickness and MAT1 density. Quad area follows the native JFEM shell-mass plane, so warped quads do not depend on the viewer triangulation. Bar mass uses the PBARL or PBAR area times its effective CBAR length and the same material density. Equal end offsets preserve this length. Overlapping modeled members are counted as their FE properties specify.",
    "Enable and bound the tank in Fuel tank, set density here, and define Fuel status (0–100%) in each load case. The default 800 kg/m³ is an editable assumption. Each bay fills upward to its own horizontal global-Z level. Its CONM2 stores mass, CG offset and inertia and connects through a separate six-DOF fuel RBE3. Fill efficiency factor uniformly reduces usable capacity to account for structure, equipment and unusable space; it scales volume, mass, inertia and loads without changing the fill height or centroid at a given Fuel status.",
    "RBE3 constraints, local reference geometry and the displayed aerodynamic/VLM meshes have no material mass. If optional aero-shell FE cards are exported, their mass appears separately in Exported FE deck. They remain unconnected to the structure. Weight in newtons uses standard gravity 9.80665 m/s²; this is a report, not an applied gravity load.",
  ] },
  "Fuel tank": { title: "Fuel tank volume", paragraphs: [
    "Show fuel tank volume draws the undeformed green envelope. Isolate tank hides surrounding layers; Restore model layers brings them back. The fuel overlay is suspended while FE result colors are active so the contour colors stay accurate.",
    "Enable the tank and select its first and last physical ribs. Rib 1 is the root; last rib 0 follows the current final rib automatically. Display > Axes & labels > Rib and stringer labels identifies the ribs in the viewport. The tank fills the box between front/rear spars and upper/lower skins. Dry / vent bays uses physical bay numbers or ranges such as 2,4-6; bay b is between ribs b and b+1. Dry bays contribute no fuel volume, mass, inertia, attachments or loads, while structural elements remain.",
    "Fill efficiency factor (0–1) multiplies geometric volume to give usable fuel capacity. Case Fuel status then selects the percentage of that capacity. Summary reports usable and gross volumes in cubic metres and litres; Mass properties reports each bay. Cases defines global acceleration in g; default −Z at 1g applies fuel weight, scaled by the case load multiplier. Set acceleration to zero for mass and inertia only. Different fuel states use separate analysis decks, including separate normal-mode solutions.",
  ] },
  "Load plots": { title: "Spanwise load distributions", paragraphs: [
    "Choose a load case to see four vertically stacked graphs. Maximize gives them the full workspace width; move over a graph to read its sample values. These plots update when the mesh and applied loads are regenerated, without requiring a structural solve.",
    "The first graph is section lift coefficient times chord, in metres: strip lift divided by dynamic pressure and projected strip width. It includes the load multiplier. Prescribed-lift cases use the selected case's speed and density to report an equivalent coefficient; they are not VLM solutions.",
    "Shear, bending and torque show separate aerodynamic, structural-inertia, fuel-inertia and total contributions. Distributed loads is the default: physical spanwise distributions conserve the deck force/moment totals. Exact FE point loads retains the discrete GRID/RBE3 station jumps for comparison. No spline smoothing is used. Positive directions are global +z, right-hand +x and right-hand +y; the balancing internal cut action has opposite sign. Moments use the RBE3 reference chord line.",
  ] },
  "Material": { title: "Material properties", paragraphs: [
    "Enter Young's modulus in GPa, for example 71 for aluminium with E = 71000000000 Pa. The interface converts it to Pa for calculations, input-file storage and MAT1 export. Density remains kg/m3; Poisson's ratio is dimensionless.",
  ] },
  workflow: { title: "Build, load and solve", paragraphs: [
    "1. Use Geometry and Model to define the lifting surface and mesh. Create FEM is in Mesh, or beside Live mesh when automatic updates are disabled. Model → Properties groups Skins, Stringers, Ribs, Spars and Leading Edge. Materials defines the library; each component selects its material or shell sandwich construction in Properties. Ribs provides web thickness and vertical T stiffeners per physical rib. Spars provides square spar caps and optional web thickness per bay. Summary groups Mass properties and General. Constraints default to the main-box root perimeter in DOFs 1,2,3; Custom constraints select other rib intersections and DOFs.",
    "Planform shows a live drawing beside its definition. The dashed outline is the base trapezoid; the solid outline follows the aerodynamic leading- and trailing-edge perturbation points. Add points in either table, edit their eta and ?x/c, or drag them on the drawing. Eta runs from root 0 to tip 1. ?x/c is an offset from the selected nominal edge: 0 is unchanged, +0.2 moves aft by 20% of the local base chord and -0.2 moves forward by 20%. Straight segments join the points; unedited endpoints stay on the base outline. The normalized coordinates stay fixed when you change the base trapezoid. Edge points change the shared aerodynamic and structural outer surface, including skin/nose geometry, spar heights and fuel volume. Spar reference paths retain their separate base-trapezoid coordinates. Plan View in the top bar opens a separate browser tab with dimensions, spars and physical ribs; move that tab to another monitor to watch live changes. Drag or use the wheel to move or zoom the drawing and background together. Hold Ctrl (Cmd on Mac) to adjust only the background image. Fit view restores the overall view while keeping image alignment. Study and TOML saves retain the embedded image, its alignment and the view placement.",
    "Spars has a separate live drawing and point tables for the front and rear spars. Spar points use eta and ?x/c offsets from their scalar Front spar or Rear spar locations, independently of aerodynamic edges. Zero follows the nominal spar, and positive/negative values shift aft/forward by that fraction of the base chord. Legacy absolute xc records load without moving the geometry. Points at eta 0 or 1 replace the normal endpoint; other unspecified endpoints use the Front spar and Rear spar values. Both spars must stay inside the refined surface over the modeled box, with the front ahead of the rear. Spar kinks change the structural box, caps, runouts and tank boundaries. Spar reference paths use the base trapezoid, while the structural skin, nose and spar heights follow the refined airfoil loft. Extra kink mesh rows do not add physical ribs.",
    "The closing rib pitch defaults to zero for constant spacing. A positive value varies spacing linearly about the centre of the root pattern. Enter continuous root numbers such as 2,4-6 to replace those stringer pairs with spar webs and caps. Spanwise stringer directions use the chosen local rear spar, local front spar or BASIC +Y normal to the symmetry plane. Zero follows that spar or +Y; positive angles turn aft. Rear-spar point eta stations define the angle intervals independently of the selected reference. Each positive-eta point supplies the angle for its incoming interval, and the last value continues to the tip. Front-spar reference includes its local kinks. Stringers remain continuous at direction changes. The root point has no incoming interval; its angle is used only if it is the sole point.",
    "Structure groups Spars, Ribs and Leading Edge in separate forms. Leading Edge contains Pylon / leading-edge gaps. Enter excluded physical bay numbers or ranges, for example 2,4-6, or check numbered bays. Bay b spans ribs b and b+1. Exclusions outside the selected leading-edge rib range remain saved but are ignored; excluding all selected bays produces no leading-edge mesh. The Mesh lock protects the gap definition.",
    "Lock Planform protects the base lifting-surface geometry, aerodynamic edge points and airfoils; Lock Mesh protects spar points, box layout, subdivisions and RBE3/constraint parameters. Use both locks to keep geometry and meshing inputs fixed while editing material or property tables. Blank property-table cells inherit the minimum gauges. Local dimensions cannot be below those minima. Study and TOML saves retain all panel, rib and spar-bay overrides; Studies also retain the editing locks.",
    "2. Open Cases under Loads. Name each case and choose Prescribed lift, or Aerodynamic (VLM) to compute loads from speed, density and angle of attack. Add or duplicate cases to compare conditions. VLM controls the shared aerodynamic mesh.",
    "3. Open Loads / Visualization for Mesh, Pressure (Pa) and Cp views and transferred forces/moments. Buckling results include the corresponding SOL101 preload as a separate analysis. Choose Linear static (101), Buckling (105), or Nonlinear comparison (106 + 101) in Analysis and press Run in JFEM; all included cases are solved. Results, the written Deck and the Log each have their own tab. Normal modes (103) use no applied loads.",
    "Save Study and Load Study in the top header use a portable .wingfem.json file containing parameters, load cases, embedded 3D references, display options and camera/panel settings. Synchronized FEM results are compressed into the Study together with their mesh and element recovery. Loading restores these results for display, RF assessment and property resizing. A Study saved before analysis opens its geometry preview. Load Study offers recent projects and Browse. Open latest disk file reads the current file, and Open stored copy restores its last saved or loaded snapshot.",
    "Display → Geometry groups aerodynamic surfaces, all airfoil sections, tank volume, undeformed/deformed overlays and rib planes with their visibility and appearance controls. Display → Reference Geometry loads and positions external STL, OBJ and GLB overlays. Display → Properties contains both panel explosion and property explosion. Axes & labels contains shell x directions, bar axes, node IDs and element IDs. Beam sections switches between lines and full 3D sections. Left-click the model to center without changing view direction; Inspect and measurement modes use the click for their tool instead. Middle-click a node to center precisely, drag to orbit, right-drag to pan and wheel to zoom. Top points global +X downwards. Manual Save Study and Save Study as offer a change comment; a successful save appends changed comments with their date and time. Open existing study offers Show comments before loading a model.",
    "Drag the boundary beside the options pane to change its width. Focus the boundary and use Left/Right arrows for fine adjustment, Shift for larger steps, or Home/End for the limits. The 2D geometry and structure tabs, Deck and Log offer Maximize and Restore. In 2D drawings, right-drag to pan; left-drag empty space to window zoom. Geometry handles retain their editing gestures. Wheel to zoom; hold Alt for fine adjustment. Ctrl/Cmd with right-drag or the wheel moves or scales only the reference image. Image settings controls its scale and opacity. White background toggles the drawing sheet; Export SVG downloads the visible drawing with its embedded image. Study and TOML retain all 2D drawing images, alignment, grids, snapping and dimensions. Enable Snap to points and/or lines when measuring. After selecting two distance anchors or three angle anchors, move the mouse to place the annotation and click once more to finish; Escape cancels the unfinished dimension.",
    "Save TOML as saves parameters, load cases, linked 3D reference paths and embedded 2D drawing images, view settings and dimensions. Use Save Study to include portable 3D references, display preferences and synchronized FEM results. Save Study updates its linked file. The first save and Save Study as open a filename and folder picker where supported. Orange means unsaved changes and green means saved. If the browser picker is blocked or unavailable, a system Save dialog chooses the folder. If neither picker is available, you may choose a browser download. The header shows the system-selected path, while browser pickers disclose the filename.",
    "Live mesh automatically rebuilds after geometry, mesh, material, section, constraint or load edits. Turn it off for manual updates with Create FEM, which moves immediately to its left in the top bar. The header's Server input menu shows the configured server path: Overwrite server input explicitly replaces that file; Reload server input restores its parameters. Study/TOML imports never overwrite it. TOML reference paths resolve relative to this server input folder; use a Study when moving embedded geometry between folders or computers.",
    "Translucent uses per-pixel depth ordering on supported WebGL 2 graphics devices, including imported shell batches. Up to ten transparent depth layers are retained per pixel; deeper interiors may be omitted in dense or grazing views, and coincident faces remain ambiguous. Isolate components or use Solid to inspect them. Unsupported devices use approximate mesh sorting and report the fallback in the Log.",
  ] },
  "Mesh": { title: "Structural mesh", paragraphs: [
    "Elements per rib bay controls the spanwise shell subdivisions. Elements between stringers refines the skins and main ribs between their physical stringer and spar boundaries.",
    "Vertical elements: spars, ribs and leading edge sets one shared count from the lower skin to the upper skin. It refines both spar webs, the main ribs, leading-edge rib extensions and vertical rib stiffeners. Leading-edge ribs share every front-spar height node, so changing this value keeps their interface congruent. Enter a positive whole number; the default is 3.",
    "Leading-edge skin elements, nose to spar controls the structural skin and rib columns between the nose and front spar. A value of 8 gives 8 elements on each skin in every spanwise mesh interval. It is independent of the vertical count and is used when Create leading-edge structure is enabled in Geometry > Leading Edge.",
    "Aero chord points samples each upper/lower surface of the displayed full-chord wetted loft and its optional aero-shell export. Increasing it smooths that representation without refining structural shells or the VLM calculation. VLM Panels per chord and Panels per semi-span control the aerodynamic solve separately.",
  ] },
  "Load cases": { title: "Define load cases", paragraphs: [
    "Each named case is a separate loading condition on the same structural model. Select a case to edit it. Add creates a new case using case 1 as a starting point; Duplicate copies the selected case. All values in new cases are independent.",
    "Prescribed lift: enter the total lift on this half lifting surface and choose its spanwise distribution. Aerodynamic (VLM): enter air speed, density and angle of attack; the solver uses the lifting-surface camber, sweep, twist and dihedral to compute lift and induced drag.",
    "Aircraft lift target: optionally match half-wing lift to complete-aircraft mass × 9.80665 × maneuver load factor n / 2. Prescribed loading replaces its total lift; VLM solves angle of attack at the entered speed and atmosphere. This assumes symmetric flight and main-wing lift carrying the full aircraft demand. The separate Load multiplier still applies once afterward. Fuel fill and inertia accelerations remain explicit case inputs.",
    "Added y torque is a total couple about global y, distributed to the RBE3 centers. Positive follows the right-hand rule. Physical case scale defaults to 1. It scales the forces and moments used in the LIMIT solve. A negative scale reverses them. The maneuver load factor sets the aircraft acceleration. Under Analysis / Compute RFs, the LIMIT to ULTIMATE strength factor defaults to 1.5 and the buckling policy factor defaults to 1.",
    "Aerodynamic forces and moments act at their assigned main-box or movable-surface RBE3 centers. Beyond either structural tip, massless RBE3 references transfer the load to its terminal rib. Prescribed spanwise lift and added torque remain main-box inputs; VLM panel forces are assigned by the control footprint. Fuel and structural inertia act at mid-bay mass RBE3 centers. A transferred force carries its lever-arm moment so the complete force and moment resultant is preserved. Display > Loads&Constraints > Applied moments shows these couples; inspect the RBE3 or its reference GRID for signed source contributions. The Log reports transfer checks and the terminal moment breakdown.",
    "To enable follower forces: open Cases, select the case under Case to edit, and check Follower forces (SOL101 / SOL106). Repeat for other cases as needed. In Analysis choose Linear static (101) or Nonlinear comparison (106 + 101), then Run in JFEM. The checkbox and status below it show the selected case's setting; study and TOML files preserve it.",
    "SOL106 rotates each station's FORCE direction with its rotation vector; SOL101 retains the first-order load stiffness about zero rotation. Mass inertia forces and all applied moments remain fixed in global axes. VLM pressures are generated once on the undeformed lifting surface. Turning Follower forces off keeps all loads fixed. Normal modes (103) ignores applied loads, and follower forces are not supported for Buckling (105).",
    "The first case is always included. Extra cases can be excluded without deleting their values. Imported inputs may inherit fields from case 1: these show the effective value and a From case 1 note until edited.",
    "Live mesh applies edits to the loads and their display automatically. Create FEM also updates on demand. Run in JFEM solves all included cases in Linear static, Nonlinear comparison or Buckling analysis. The Display and Results case selectors inspect generated cases; this editor defines their inputs.",
  ] },
  "VLM settings": { title: "What VLM settings control", paragraphs: [
    "Magenta arrows at VLM quad centers show signed panel-normal pressure force: pressure jump times panel area. Tangential and induced-drag components remain in the full resultant transferred to the RBE3s. Arrow length multiplier changes only drawn size, using a common metres-per-newton scale across cases. Load plots provides the spanwise distributions.",
    "The VLM tab defines a shared aerodynamic lattice for every case whose load method is Aerodynamic (VLM). Define the flight conditions in the Cases tab. Prescribed-lift cases do not use this lattice.",
    "Span and chord panels control the aerodynamic resolution, independently of the structural shell mesh. The vortex lattice lies on the lifting-surface camber surface. Increase the resolution and compare loads to check convergence.",
    "Once the model updates, use Aerodynamic view below: choose a load case, then Mesh, Pressure (Pa) or Cp. Hide VLM removes the lattice and contour. The force/moment switches show loads transferred to RBE3 centers. The same controls remain available in Display. Fully solid skins can hide the camber sheet; use Translucent or hide a skin to see internal panels.",
    "Pressure and Cp are lower-minus-upper jumps, not separate upper/lower surface pressures. Cp divides the pressure difference by dynamic pressure.",
    "VortexLattice.jl models steady attached flow and induced drag, with a Prandtl?Glauert transformation for subsonic compressibility through Mach 0.5. It does not model shocks, stall, viscous drag or aeroelastic feedback. Forces and moments transfer to rib RBE3 centers preserving total force and moment.",
  ] },
  "Beam sections": { title: "Stringers and spar caps", paragraphs: [
    "The two section cards show proportional cross sections as you edit the dimensions, including dimension arrows, centroid, area, skin contact and local axes. Inputs and drawing labels use millimetres. Invalid dimensions clear the preview until corrected.",
    "Choose beams or shells in Structure → Stringers. Beams use PBARL T sections, or a rectangular PBARL BAR for a zero-width flange, preserving the blade height and thickness. Shells use separate web and combined skin/flange properties. Set flange width to zero for a blade alone. The flange adds its specified thickness to the thinnest skin touching either side of its footprint, replacing the skin there. Different materials or composite layers produce a combined PCOMP. Structure → Stringers also offers inward flange offsets. Define flange width, total height, added flange thickness and web thickness in millimetres. Spar caps use solid square beam sections, defined by side length in millimetres.",
    "Shell flanges share the skin reference surface as a thin-shell idealization. Blade depth is total height minus flange thickness, or the full height when the flange width is zero. Choose an inward local surface normal or an axis of a selected coordinate system for blade direction. Mesh → Elements through stringer blade height controls the number of shell rows through that depth. Shell stringers are rendered with Shell elements; the Bars 3D control applies to beams.",
    "For beam stringers the flange outer face lies at the skin and the profile extends into the box with the same offsets used in the deck. Runout connectors retain their fixed 5 mm² area. Skin local x follows the stringers; rib shell x stays horizontal in the rib plane, signed toward global +X, including angled leading-edge ribs. The element connectivity may have a different first-edge direction.",
  ] },
  "Materials": {title:"Materials and component assignments",paragraphs:[
    "Material 1 retains the original material fields. Add or edit further isotropic materials below; E is entered in GPa and stored in Pa. Poisson ratio must satisfy 0 ≤ ν < 0.5; the native MAT1 path does not support negative auxetic values. The example core values are editable starting points, not product data. An isotropic core does not describe orthotropic honeycomb behavior.",
    "Choose materials in each Properties sub-tab. Shells may use a monolithic layer or a symmetric face/core/face sandwich. Face thickness is the thickness of each face. Per-rib or spar-bay overrides specify total laminate thickness and change only the core thickness. Beam sections use the selected isotropic material.",
    "Sandwich decks use explicit PCOMP layers. Recovered face stresses are evaluated at the outer ply midpoints; they are not exact outer-surface stresses or failure indices.",
  ]},
  "Rib properties": {title:"Rib webs and vertical T stiffeners",paragraphs:[
    "Set the main-box rib web minimum gauge in mm. Increase individual rib properties by number. Blank cells inherit the current minimum gauges. Global inputs and the override table use mm. Rib layout and orientations remain in Structure → Ribs.",
    "Vertical stiffeners use PBARL T sections and share nodes with the rib web from lower to upper skin at physical stringer columns. Refining the skin mesh does not add stiffeners. Their flange lies in the rib plane, with the web projecting into the outboard bay (inboard at the final rib). Override dimensions or turn stiffeners off for individual ribs. Display → Full 3D sections shows their orientation."
  ]},
  "Spar properties": {title:"Spar webs and caps",paragraphs:[
    "The initial web minimum gauge is 1.5 mm. Optional bay overrides at or above it set the front and rear spar independently, in mm. Bay b spans physical ribs b and b+1. Blank cells inherit the default, including after you change that default.",
    "Square spar caps use PBARL BAR dimensions and run along the skin intersections. This tab changes properties; edit spar paths in Structure → Spars. Study and TOML saves retain the per-bay overrides."
  ]},
  "Analysis": { title: "Choose an analysis", paragraphs: [
    "Static (101) computes displacement, stress and element forces for every included load case. Normal modes (103) computes the unloaded natural frequencies and shapes. Buckling (105) uses each case as a separate preload and computes its buckling factors.",
    "Nonlinear comparison (106 + 101) runs a linear SOL101 baseline and an experimental geometric nonlinear SOL106 analysis for each included load case, using identical mesh, constraints and load definitions. Materials remain elastic. Forces are fixed unless Follower forces is enabled for the case: SOL106 then rotates forces with each RBE3 station and SOL101 uses their first-order small-rotation linearization. Applied moments retain their global directions. The VLM is not recalculated during deformation; this is not a coupled aeroelastic solution.",
    "In Results choose the physical load case and analysis, then enable Show both solutions to overlay their deformed shapes at the same magnification. Real scale sets static translations and rotations to exactly 1:1. The selected analysis supplies contour colors and inspected results. If full load fails, a red warning identifies the last accepted nonlinear state and its comparison at the same load. Fixed-load SOL101 results scale exactly; follower SOL101 is solved again at that load. A failed attempt is never displayed as a converged state.",
    "Run in JFEM writes the deck and solves it. Write deck opens the REFERENCE file in the Deck tab, where Maximize fills the workspace for reading. Save Study, Load Study and the TOML file actions stay in the top header; explicit server-file actions are in its Server input menu. Use Results to inspect solved conditions and Log to follow progress.",
  ] },
};

function openHelp(topic, title) {
  const content = typeof topic === "string" ? HELP_TOPICS[topic] : topic;
  if (!content) return;
  document.getElementById("help-title").textContent = title || content.title;
  const host = document.getElementById("help-content"); host.innerHTML = "";
  for (const text of content.paragraphs || []) {
    const p = document.createElement("p"); p.textContent = text; host.appendChild(p);
  }
  const dialog = document.getElementById("help-dialog");
  if (dialog.showModal) { if (!dialog.open) dialog.showModal(); }
  else { dialog.hidden = false; dialog.setAttribute("open", ""); }
}

function helpButton(title, topic) {
  const button = document.createElement("button");
  button.type = "button"; button.className = "help-icon"; button.textContent = "?";
  const content=typeof topic === "string" ? HELP_TOPICS[topic] : topic;
  button.title = (content?.paragraphs || []).filter(Boolean).join("\n\n") || "Open the detailed explanation and usage guidance.";
  button.setAttribute("aria-label", "Help: " + title);
  button.onclick = (event) => {
    if (event) { event.preventDefault(); event.stopPropagation(); }
    openHelp(topic);
  };
  return button;
}

// The persisted/API material modulus remains SI for existing input files and
// REFERENCE. Only the editable field is expressed in GPa.
function parameterDisplayValue(key, value) {
  if(typeof WingParameterUnits!=='undefined')return WingParameterUnits.toDisplay(key,value);
  return key === "material.E" ? Number(value) / 1e9 : value;
}

function parameterModelValue(key, value) {
  if(typeof WingParameterUnits!=='undefined')return WingParameterUnits.toModel(key,value);
  return key === "material.E" ? Number((value * 1e9).toPrecision(15)) : value;
}

function readParameterInput(input,key) {
  if(typeof WingParameterUnits!=='undefined')return WingParameterUnits.readModel(input,key);
  return parameterModelValue(key,globalThis.WingNumericInputs?.value(input)??Number(input.value));
}

const JSON_TABLE_KINDS = new Set(["stringerangles","planformpoints","masterribs","riborientations","airfoilstations","loftstations","movablesurfaces","movablestructure","movableattachments","engines","enginethrust","supportsets","ribproperties","sparproperties","panelproperties","componentproperties","materials","shellmaterials","barmaterials","materialallowables"]);
// One saved launcher string supports any combination of the optional files.
// The results reader always needs s, including when all six switches are off.
function outputFormatControls(spec, values) {
  const panel = document.createElement("fieldset");
  panel.id = "row-" + spec.key;
  panel.className = "analysis-output-formats";
  const legend = document.createElement("legend");
  legend.textContent = spec.label;
  const input = document.createElement("input");
  input.type = "hidden";
  input.id = "p-" + spec.key;
  input.value = values[spec.key] || spec.default || "jrs";
  panel.append(legend, input);
  const formats = [
    ["h", "HDF5", ".h5"], ["v", "VTK", ".vtu"],
    ["j", "JFEM binary", ".jfem"], ["r", "Markdown report", ".md"],
    ["m", "Model JSON", ".json"], ["c", "Card inventory", ".json"]
  ];
  for (const [flag, name, suffix] of formats) {
    const row = document.createElement("div");
    row.setAttribute("role", "radiogroup");
    row.setAttribute("aria-label", name);
    row.dataset.format = flag;
    const title = document.createElement("span"), extension = document.createElement("small");
    extension.textContent = suffix;
    title.append(name, " ", extension);
    row.append(title);
    for (const choice of ["On", "Off"]) {
      const label = document.createElement("label"), radio = document.createElement("input");
      radio.type = "radio";
      radio.name = "analysis-format-" + flag;
      radio.value = choice.toLowerCase();
      radio.checked = input.value.includes(flag) === (choice === "On");
      radio.addEventListener("change", () => {
        if (!radio.checked) return;
        const selected = new Set(input.value);
        if (choice === "On") selected.add(flag); else selected.delete(flag);
        input.value = [..."jrsvhmc"].filter(code => code === "s" || selected.has(code)).join("");
        // A loaded Study can share this object with the last solved model.
        state.values = {...state.values, [spec.key]: input.value};
        markStudyModified();
      });
      label.append(radio, choice);
      row.append(label);
    }
    panel.append(row);
  }
  const note = document.createElement("p"), compact = document.createElement("p");
  note.className = compact.className = "pick-note";
  note.textContent = "Boxer always writes results JSON for the viewer.";
  compact.id = "analysis-compact-formats";
  compact.textContent = "Compact SOL 105 skips HDF5, VTK and JFEM binary. Turn off compact output to restore your selections.";
  compact.hidden = true;
  panel.append(note, compact);
  return panel;
}

function parameterRow(spec, values) {
  if (spec.key === "jfem.output_formats") return outputFormatControls(spec, values);
  const unitText = typeof WingParameterUnits!=='undefined'?WingParameterUnits.displayUnit(spec.key,spec.unit):spec.key === "material.E" ? "GPa" : spec.unit;
  const rawHelp = spec.help || (spec.key === "material.E" ? "Elastic tensile/compressive stiffness, entered in GPa: 71 GPa = 71000000000 Pa. Calculations and saved inputs use Pa." : "");
  const helpText = typeof WingParameterUnits!=='undefined'?WingParameterUnits.displayHelp(spec.key,rawHelp):rawHelp;
  const row = document.createElement("div"); row.className = "row"; row.id = "row-" + spec.key;
  const labelWrap = document.createElement("div"); labelWrap.className = "field-label";
  const label = document.createElement("label"); label.htmlFor = "p-" + spec.key; label.textContent = spec.label;
  if (unitText) { const unit = document.createElement("span"); unit.className = "unit"; unit.textContent = unitText; label.appendChild(unit); }
  labelWrap.appendChild(label);
  if (helpText) labelWrap.appendChild(helpButton(spec.label, { title: spec.label, paragraphs: [helpText] }));
  row.appendChild(labelWrap);
  const input = document.createElement(spec.kind === "choice" ? "select" : "input");
  if (JSON_TABLE_KINDS.has(spec.kind)) { input.type = "hidden"; input.value = JSON.stringify(values[spec.key] || []); row.hidden = true; }
  else if (spec.kind === "bool") { input.type = "checkbox"; input.checked = !!values[spec.key]; }
  else if (spec.kind === "choice") {
    for (const c of spec.choices) { const option = document.createElement("option"); option.value = c; option.textContent = CHOICE_LABELS[c] || c; input.appendChild(option); }
    input.value = String(values[spec.key]);
  } else {
    input.type = spec.kind === "string" ? "text" : "number";
    input.step = spec.kind === "int" ? "1" : /(?:^|[._])(?:eta|xc|pitch)$/.test(spec.key) || spec.unit === "x/c" ? "0.1" : "any";
    if(typeof WingParameterUnits!=='undefined')input.step=WingParameterUnits.displayStep(spec.key,input.step);
    if (["mesh.elements_spar_height","mesh.elements_stringer_height"].includes(spec.key)) input.min = "1";
    if (["stringers.axis_cid","jfem.timeout_minutes"].includes(spec.key)) input.min = "0";
    if (spec.key === "leading_edge.chord_elements") { input.min = "2"; input.max = "100"; }
    if (spec.key === "fuel.fill_efficiency") { input.min = "0"; input.max = "1"; }
    if (spec.key.startsWith("assessment.")) { input.min = "0"; input.step = "0.001"; }
    if(typeof WingParameterUnits!=='undefined')WingParameterUnits.writeModel(input,spec.key,values[spec.key]);
    else input.value = String(parameterDisplayValue(spec.key, values[spec.key]));
  }
  input.id = "p-" + spec.key; input.title = helpText || "";
  input.addEventListener("input", () => { parameterEdited(spec.key,{minimumDraft:globalThis.WingMinimumGaugeInputs?.isMinimumKey(spec.key)===true}); if (["output.solution","output.n_modes","output.buckling_max_factor","output.buckling_compact","output.include_aero_shells","nonlinear.method"].includes(spec.key)) updateCaseAnalysisNote(); });
  input.addEventListener("change", () => { commitMinimumGaugeEdit(spec.key); parameterEdited(spec.key); if (["output.solution","output.n_modes","output.buckling_max_factor","output.buckling_compact","output.include_aero_shells","nonlinear.method"].includes(spec.key)) updateCaseAnalysisNote(); });
  if (spec.key === "jfem.output_dir") {
    const controls = document.createElement("div");
    controls.className = "output-folder-controls";
    const browse = document.createElement("button");
    browse.type = "button";
    browse.textContent = "Browse…";
    browse.setAttribute("aria-label", "Choose results folder");
    browse.onclick = async () => {
      browse.disabled = true;
      try {
        const selection = await pickModelPath({mode:"folder",path:input.value});
        if (selection.cancelled) return;
        if (!selection.path) {
          input.focus();
          log(selection.reason || "Enter the results folder path.", "warn");
          return;
        }
        input.value = selection.path;
        input.dispatchEvent(new Event("input", {bubbles:true}));
        input.dispatchEvent(new Event("change", {bubbles:true}));
      } catch (error) {
        log(error.message, "warn");
        input.focus();
      } finally {
        browse.disabled = false;
      }
    };
    controls.append(input, browse);
    row.appendChild(controls);
  } else {
    row.appendChild(input);
  }
  return row;
}

const WORKSPACE_TABS = [
  ["Geometry", "planform", "Planform"], ["Geometry", "airfoils", "Airfoils"], ["Geometry", "loft", "Loft"], ["Geometry", "movablesurfaces", "Movable surfaces"], ["Geometry", "box", "Spars"], ["Geometry", "ribs", "Ribs"],
  ["Geometry", "stringerlayout", "Stringers"], ["Geometry", "leadingedge", "Leading Edge"], ["Geometry", "movablestructure", "Movable surfaces"], ["Geometry", "fuel", "Fuel tank"],
  ["Model", "mesh", "Structural Mesh"], ["Model", "engines", "Engines"], ["Model", "material", "Materials"], ["Model", "shells", "Skin"],
  ["Model", "sections", "Stringers"], ["Model", "ribproperties", "Ribs"], ["Model", "sparproperties", "Spars"], ["Model", "leproperties", "Leading Edge"], ["Model", "nonstructural", "Mass"], ["Model", "supports", "Constraints"],
  ["Summary", "weights", "Mass properties"], ["Summary", "summary", "General"],
  ["Loads", "cases", "Cases"], ["Loads", "vlmmesh", "VLM settings"], ["Loads", "aerostudy", "Aerodynamics"], ["Loads", "loadplots", "Load plots"], ["Loads", "potato", "Potato"],
  ["Solve", "analysis", "FE Analysis"], ["Solve", "computerfs", "Compute RFs"], ["Solve", "sensitivity", "Sensitivity"], ["Solve", "optimization", "Optimization"], ["Solve", "results", "FE Results"], ["Solve", "stressreport", "Stress Report"], ["Solve", "sensitivityresults", "Sensitivity"], ["Solve", "deck", "Deck"], ["Solve", "log", "Log"],
  ["View", "display", "Entities"], ["View", "displayfilter", "Filter"], ["View", "displaygeometry", "Geometry"], ["View", "displayaerodynamics", "Aerodynamics"], ["View", "displayreference", "Reference Geometry"], ["View", "displayloads", "Loads&Constraints"], ["View", "displayproperties", "Properties"], ["View", "displayappearance", "Appearance"], ["View", "displaylabels", "Axes & labels"], ["View", "displayenvironment", "Environment"], ["View", "displaymass", "Mass properties"], ["View", "inspect", "Inspect"],
  ["Utils", "feedit", "Edit FE model"],
  ["Utils", "ploads", "Global Loads"],
];
const WORKSPACE_GROUP_TAB = {
  "Planform": "planform", "Airfoils": "airfoils", "Loft": "loft", "Movable surfaces": "movablesurfaces", "Movable structures": "movablestructure", "Torsion box": "box", "Ribs": "ribs", "Fuel tank": "fuel", "Mesh": "mesh", "Material": "material",
  "Shell properties": "shells", "Beam sections": "sections", "RBE3 and supports": "supports", "Weights": "weights", "Leading edge": "leadingedge",
  "Rib properties": "ribproperties", "Spar properties": "sparproperties", "Leading-edge properties": "leproperties", "Materials": "material", "Stringer layout":"stringerlayout",
  "Load cases": "cases", "VLM settings": "vlmmesh", "Sensitivity":"sensitivity", "Analysis": "analysis", "Sizing load policy":"computerfs", "JFEM solver": "analysis",
  "Mass":"nonstructural", "Non-structural mass":"nonstructural", "Engines":"engines",
};
const WORKSPACE_CARD_TAB = { "hud-left": "display", "model-card": "summary", "results-card": "results",
  "pick-card": "inspect", "log-wrap": "log", "deck-panel": "deck", "reference-panel": "displayreference" };
const workspaceUI = { activeTab: "planform", previousTab: "planform", maximizedTab: null, preferredWidth: 360 };
const DRAWING_TABS = new Set(["planform", "airfoils", "movablesurfaces", "box", "ribs", "stringerlayout", "leadingedge", "fuel", "sections", "ribproperties", "sparproperties"]);
const PROPERTY_TABS = new Set(["shells", "sections", "ribproperties", "sparproperties", "leproperties", "nonstructural"]);
const SUMMARY_TABS = new Set(["weights", "summary"]);
const GENERATED_MODEL_TABS = new Set(["planform","airfoils","loft","movablesurfaces","box","ribs","stringerlayout","leadingedge","movablestructure","fuel","mesh","engines","shells","sections","ribproperties","sparproperties","leproperties","nonstructural","vlmmesh"]);
const WORKSPACE_MENUS = {
  geometrymenu:{tabs:new Set(["planform","airfoils","loft","movablesurfaces"]),current:"planform",label:"Geometry"},
  structure:{tabs:new Set(["box","ribs","stringerlayout","leadingedge","movablestructure"]),current:"box",label:"Structure"},
  aerodynamics:{tabs:new Set(["cases","vlmmesh","loadplots","potato"]),current:"cases",label:"Loads"},
  properties:{tabs:PROPERTY_TABS,current:"shells",label:"Properties"},
  overview:{tabs:SUMMARY_TABS,current:"weights",label:"Summary"},
  analysismenu:{tabs:new Set(["analysis","computerfs","sensitivity","optimization"]),current:"analysis",label:"Analysis"},
  resultsmenu:{tabs:new Set(["results","stressreport","sensitivityresults"]),current:"results",label:"Results"},
  utilsmenu:{tabs:new Set(["feedit","ploads"]),current:"feedit",label:"Utils"},
  displaymenu:{tabs:new Set(["display","displayfilter","displaygeometry","displayaerodynamics","displayreference","displayloads","displayproperties","displayappearance","displaylabels","displayenvironment","displaymass"]),current:"display",label:"Display"},
};
const WORKSPACE_MAIN_TABS = WORKSPACE_TABS.filter(([,id]) => !["cases","airfoils","loft","movablesurfaces","movablestructure","sections","ribproperties","sparproperties","leproperties","nonstructural","summary","ribs","stringerlayout","leadingedge","loadplots","potato","computerfs","sensitivity","optimization","sensitivityresults","stressreport","displayfilter","displaygeometry","displayaerodynamics","displayreference","displayloads","displayproperties","displayappearance","displaylabels","displayenvironment","displaymass","ploads"].includes(id)).map(tab => tab[1] === "feedit" ? ["Utils","utilsmenu","Utils"] : tab[1] === "planform" ? ["Geometry","geometrymenu","Geometry"] : tab[1] === "box" ? ["Geometry","structure","Structure"] : tab[1] === "vlmmesh" ? ["Loads","aerodynamics","Loads"] : tab[1] === "shells" ? ["Model", "properties", "Properties"] : tab[1] === "weights" ? ["Summary","overview","Summary"] : tab[1] === "analysis" ? ["Solve","analysismenu","Analysis"] : tab[1] === "results" ? ["Solve","resultsmenu","Results"] : tab[1] === "display" ? ["View","displaymenu","Display"] : tab);
const parentTab = id => Object.keys(WORKSPACE_MENUS).find(key=>WORKSPACE_MENUS[key].tabs.has(id));

function leaveInspection(){
  state.geometryTools?.cancel();clearInspection();
  activateWorkspaceTab(workspaceUI.previousTab&&workspaceUI.previousTab!=="inspect"?workspaceUI.previousTab:"display");
}

function closeWorkspaceMenu(id, focus = false) {
  const menu = document.getElementById(id + "-menu"), button = document.getElementById("tab-" + id);
  if (menu) menu.hidden = true;
  button?.setAttribute("aria-expanded", "false");
  if (focus) button?.focus();
}

function openWorkspaceMenu(id) {
  const menu = document.getElementById(id + "-menu"), button = document.getElementById("tab-" + id);
  if (!menu || !button) return;
  if (!menu.hidden) { closeWorkspaceMenu(id, true); return; }
  for (const other of Object.keys(WORKSPACE_MENUS)) if(other!==id)closeWorkspaceMenu(other);
  const rect = button.getBoundingClientRect();
  menu.hidden = false;
  menu.style.left = Math.max(4, Math.min(rect.left, window.innerWidth - menu.offsetWidth - 4)) + "px";
  menu.style.top = rect.bottom + "px";
  button.setAttribute("aria-expanded", "true");
  document.getElementById("tab-" + WORKSPACE_MENUS[id].current)?.focus();
}

function activateWorkspaceTab(id, options = {}) {
  if(id==="reference")id="displayreference";
  if(id==="vlm")id="displayloads"; // Preserve navigation in older Studies and links.
  if (id === "planview") id = "planform"; // Legacy Studies: never open a popup on restore.
  if (WORKSPACE_MENUS[id]) id = WORKSPACE_MENUS[id].current;
  if (state.importedDeck && GENERATED_MODEL_TABS.has(id)) id = "display";
  if (id === "leproperties" && !leadingEdgePropertiesAvailable()) id = "leadingedge";
  if (id === "sensitivityresults" && !sensitivityResultsAvailable()) id = "results";
  if (id === "results" && state.sensitivityMap) clearSensitivityMap();
  if (id === "results" && state.rfField) clearReserveFactorField();
  if (id === "results" && state.propertyDisplay?.enabled) {state.propertyDisplay.setEnabled(false);applyContour();}
  if (id === "results" && state.data) {
    // Panel/tank inspection can be entered after the baseline was loaded.
    // These temporary isolation modes must not lock the shell switches or
    // keep the physical solution hidden when returning to FE Results.
    if (state.panelView) setPanelDisplay(false);
    restoreFuelIsolation();
    document.getElementById("results-card").hidden = !state.results;
    applyContour(); applyDeformation();
  }
  const tab = WORKSPACE_TABS.find((item) => item[1] === id);
  if (!tab) return false;
  if (workspaceUI.activeTab !== id) workspaceUI.previousTab = workspaceUI.activeTab;
  if(id!=='feedit')cancelFEEditPicking();
  workspaceUI.activeTab = id;
  state.pressureDisplay?.setPanelActive(id==="ploads");
  const parent = parentTab(id);
  if (parent) WORKSPACE_MENUS[parent].current = id;
  for (const panel of document.querySelectorAll("[data-workspace-panel]")) panel.hidden = panel.dataset.workspacePanel !== id || panel.hasAttribute("data-imported-only") && !state.importedDeck;
  for (const button of document.querySelectorAll("[data-workspace-tab]")) {
    const selected = button.dataset.workspaceTab === id || button.dataset.workspaceTab === parent;
    const submenu = button.getAttribute("role") === "menuitemradio";
    button.setAttribute(submenu ? "aria-checked" : "aria-selected", String(selected)); button.tabIndex = submenu ? -1 : selected ? 0 : -1;
    button.classList.toggle("active", selected);
  }
  for (const key of Object.keys(WORKSPACE_MENUS)) closeWorkspaceMenu(key);
  const title = document.getElementById("workspace-title"); if (title) title.textContent = (parent ? WORKSPACE_MENUS[parent].label + " / " : "") + tab[2];
  const pane = document.getElementById("sidebar");
  if (pane && pane.classList.contains("panel-collapsed")) {
    const toggle = pane.querySelector(".panel-toggle"); if (toggle) toggle.click();
  }
  if (workspaceUI.maximizedTab && id !== workspaceUI.maximizedTab) setWorkspaceMaximized(null);
  syncDrawingMaximizeButton();
  syncWorkspaceHeading();
  const selected = document.getElementById("tab-" + (parent || id));
  if (selected && selected.scrollIntoView) selected.scrollIntoView({ block: "nearest", inline: "nearest" });
  if (options.focus && selected && selected.focus) selected.focus();
  if (id === "deck") {
    if (state.lastDeck) { document.getElementById("deck-panel").hidden = false; refreshDeckMetadata(); }
    // A completed Write/Run or startup restore already owns this snapshot.
    // Reopening its tab must not transfer and rebuild a potentially huge deck.
    if (!options.skipDeckLoad && !state.lastDeck) loadLastDeck();
  }
  if (id === "log" && liveLog.follow) logEl.scrollTop = logEl.scrollHeight;
  if (id === "sensitivity") state.sensitivity?.refreshContext();
  if (id === "optimization") state.optimization?.open();
  if (id === "material" || id === "computerfs") refreshMaterialAllowableEditor();
  if (id === "stressreport") refreshStressReport(true);
  if (id === "feedit") installFEEdit().refresh();
  if (["loadplots","potato"].includes(id)) refreshLoadPlots();
  if(id==='aerostudy'){installAerodynamicStudy();state.aerodynamicStudy?.sync();if(!workspaceUI.maximizedTab)setWorkspaceMaximized('aerostudy');}
  if (id === "stringerlayout") state.stringerLayout?.refresh();
  if (["displaygeometry","displayreference","displayenvironment"].includes(id)) {state.geometryDisplay?.rebuild();syncGeometryControls();}
  if (state.data) applyAeroOverlayStyles();
  if(id==="displayaerodynamics")state.aeroWakeOverlay?.sync();
  state.viewportTools?.syncInspection?.();
  if (state.engine) state.engine.resize();
  return true;
}

function installWorkspaceNavigation() {
  const host = document.getElementById("workspace-tablist"); if (!host) return;
  host.innerHTML = "";
  let groupName = "", cluster = null, buttons = null;
  for (const [group, id, label] of WORKSPACE_MAIN_TABS) {
    if (group !== groupName) {
      groupName = group;
      cluster = document.createElement("div"); cluster.className = "tab-cluster"; cluster.setAttribute("role", "presentation");
      const caption = document.createElement("span"); caption.className = "tab-cluster-label"; caption.textContent = group; caption.setAttribute("aria-hidden", "true");
      buttons = document.createElement("div"); buttons.className = "tab-cluster-buttons"; buttons.setAttribute("role", "presentation");
      cluster.append(caption, buttons); host.appendChild(cluster);
    }
    const button = document.createElement("button"); button.id = "tab-" + id; button.className = "workspace-tab"; button.type = "button";
    button.setAttribute("role", "tab"); button.setAttribute("data-workspace-tab", id);
    const parameterGroup = Object.keys(WORKSPACE_GROUP_TAB).find((name) => WORKSPACE_GROUP_TAB[name] === id);
    button.setAttribute("aria-controls", parameterGroup ? "group-" + parameterGroup.toLowerCase().replace(/[^a-z0-9]+/g, "-") : "panel-" + id);
    button.setAttribute("aria-label", group + ": " + label); button.textContent = label;
    if (WORKSPACE_MENUS[id]) { button.setAttribute("aria-haspopup", "menu"); button.setAttribute("aria-expanded", "false"); button.textContent = label + " ▾"; }
    button.onclick = () => WORKSPACE_MENUS[id] ? openWorkspaceMenu(id) : id === "inspect" && workspaceUI.activeTab === "inspect" ? leaveInspection() : activateWorkspaceTab(id);
    button.onkeydown = (event) => {
      if (WORKSPACE_MENUS[id] && event.key === "ArrowDown") { event.preventDefault(); openWorkspaceMenu(id); return; }
      const index = WORKSPACE_MAIN_TABS.findIndex((item) => item[1] === id);
      const target = event.key === "ArrowRight" ? (index + 1) % WORKSPACE_MAIN_TABS.length : event.key === "ArrowLeft" ? (index + WORKSPACE_MAIN_TABS.length - 1) % WORKSPACE_MAIN_TABS.length : event.key === "Home" ? 0 : event.key === "End" ? WORKSPACE_MAIN_TABS.length - 1 : -1;
      if (target >= 0) { event.preventDefault(); activateWorkspaceTab(WORKSPACE_MAIN_TABS[target][1], { focus: true }); }
    };
    buttons.appendChild(button);
  }
  for (const [menuId, definition] of Object.entries(WORKSPACE_MENUS)) {
  document.getElementById(menuId + "-menu")?.remove();
  const menu = document.createElement("div"); menu.id = menuId + "-menu"; menu.className = "properties-menu"; menu.hidden = true; menu.setAttribute("role", "menu"); menu.setAttribute("aria-label", definition.label);
  document.getElementById("tab-" + menuId).setAttribute("aria-controls",menu.id);
  for (const [,id,label] of WORKSPACE_TABS.filter(([,id]) => definition.tabs.has(id))) {
    const button = document.createElement("button"); button.id = "tab-" + id; button.type = "button"; button.textContent = label; button.dataset.workspaceTab = id;
    button.setAttribute("role", "menuitemradio"); button.onclick = () => activateWorkspaceTab(id, {focus:true});
    button.onkeydown = event => {
      if (event.key === "Escape") { event.preventDefault(); closeWorkspaceMenu(menuId,true); }
      else if (["ArrowUp","ArrowDown","Home","End"].includes(event.key)) { event.preventDefault(); const items = [...menu.children].filter(item=>!item.disabled), at = items.indexOf(button); items[event.key === "Home" ? 0 : event.key === "End" ? items.length - 1 : (at + (event.key === "ArrowDown" ? 1 : items.length - 1)) % items.length]?.focus(); }
      else if (event.key === "Tab") closeWorkspaceMenu(menuId,true);
    };
    menu.appendChild(button);
  }
  document.body.appendChild(menu);
  document.addEventListener("pointerdown", event => { if (!menu.contains(event.target) && !document.getElementById("tab-" + menuId)?.contains(event.target)) closeWorkspaceMenu(menuId); });
  window.addEventListener("resize", () => closeWorkspaceMenu(menuId));
  }
  for (const button of document.querySelectorAll("[data-workspace-target]")) button.onclick = () => activateWorkspaceTab(button.dataset.workspaceTarget);
  activateWorkspaceTab(workspaceUI.activeTab);
  updateAnalysisValidity();
}

function paneWidthBounds() {
  const body = document.getElementById("workspace-body");
  const available = body && body.clientWidth || window.innerWidth || 1024;
  const minimum = Math.min(260, Math.max(160, Math.floor(available * 0.45)));
  const viewportMinimum = Math.min(300, Math.max(160, available * 0.4));
  return { minimum, maximum: Math.max(minimum, Math.min(680, Math.floor(available - viewportMinimum - 7))) };
}

function schedulePaneViewportResize() {
  if(state.paneResizeFrame!=null)return;
  state.paneResizeFrame=requestAnimationFrame(()=>{state.paneResizeFrame=null;state.engine?.resize();});
}

function setPaneWidth(width, remember = true) {
  const { minimum, maximum } = paneWidthBounds();
  const finite = Number.isFinite(width) ? width : 360;
  const clamped = Math.round(Math.max(minimum, Math.min(maximum, finite)));
  if (remember) workspaceUI.preferredWidth = clamped;
  const app = document.getElementById("app");
  const value=clamped+"px",changed=app.style?.getPropertyValue("--pane-width")!==value;
  if (changed && app.style && app.style.setProperty) app.style.setProperty("--pane-width", value);
  const resizer = document.getElementById("pane-resizer");
  if (resizer) {
    resizer.setAttribute("aria-valuemin", String(minimum)); resizer.setAttribute("aria-valuemax", String(maximum));
    resizer.setAttribute("aria-valuenow", String(clamped)); resizer.setAttribute("aria-valuetext", clamped + " pixels");
  }
  if(changed)schedulePaneViewportResize();
  return clamped;
}

function installPaneResize() {
  const resizer = document.getElementById("pane-resizer");
  if (!resizer || !resizer.getBoundingClientRect) return;
  try { const saved = Number(window.localStorage.getItem("WingFEGen.paneWidth")); if (saved > 0) workspaceUI.preferredWidth = saved; } catch (_) { /* storage can be disabled */ }
  const persist = () => { try { window.localStorage.setItem("WingFEGen.paneWidth", String(workspaceUI.preferredWidth)); } catch (_) {} };
  let pointer = null,frame=null,nextWidth=null,bodyLeft=0;
  const apply=()=>{frame=null;if(nextWidth!==null){setPaneWidth(nextWidth);nextWidth=null;}};
  const stop = (event) => {
    if (pointer === null || event && event.pointerId !== pointer) return;
    if(frame!==null){cancelAnimationFrame(frame);frame=null;}apply();
    pointer = null; document.getElementById("app").classList.remove("pane-resizing"); persist();
  };
  resizer.addEventListener("pointerdown", (event) => {
    if (event.button !== 0 || workspaceUI.maximizedTab) return;
    event.preventDefault(); pointer = event.pointerId; resizer.setPointerCapture(pointer); resizer.focus();
    bodyLeft=document.getElementById("workspace-body").getBoundingClientRect().left;
    document.getElementById("app").classList.add("pane-resizing");
  });
  resizer.addEventListener("pointermove", (event) => {
    if (event.pointerId !== pointer) return;
    nextWidth=event.clientX-bodyLeft-3.5;
    if(frame===null)frame=requestAnimationFrame(apply);
  });
  resizer.addEventListener("pointerup", stop); resizer.addEventListener("pointercancel", stop);
  resizer.addEventListener("lostpointercapture", stop);
  resizer.addEventListener("dblclick", () => { setPaneWidth(360); persist(); });
  resizer.addEventListener("keydown", (event) => {
    const { minimum, maximum } = paneWidthBounds(); const current = Number(resizer.getAttribute("aria-valuenow"));
    const step = event.shiftKey ? 40 : 10;
    const width = event.key === "ArrowLeft" ? current - step : event.key === "ArrowRight" ? current + step : event.key === "Home" ? minimum : event.key === "End" ? maximum : null;
    if (width === null) return;
    event.preventDefault(); event.stopPropagation(); setPaneWidth(width); persist();
  });
  window.addEventListener("resize", () => setPaneWidth(workspaceUI.preferredWidth, false));
  setPaneWidth(workspaceUI.preferredWidth, false);
}

function buildForm(schema, values) {
  state.pendingMinimumGaugeKeys?.clear();
  state.pendingMaterialMinimums?.clear();
  state.geometryPreview?.reset();
  // Drawing state belongs to the Study, not the meshing inputs. Keep it across
  // form reconstruction, including lazy airfoil previews and removed SVG nodes.
  const drawings = typeof WingSVGViewport !== "undefined" ? WingSVGViewport.captureAll() : {};
  if (typeof WingSVGViewport !== "undefined") { WingSVGViewport.destroyAll(); WingSVGViewport.restoreAll(drawings); }
  if (typeof WingPlanformView !== "undefined" && WingPlanformView.migratePointParams) values = WingPlanformView.migratePointParams(values);
  state.airfoilEditor?.destroy?.(); state.airfoilEditor = null;
  state.loftEditor?.destroy?.(); state.loftEditor = null;
  state.movableEditor?.destroy?.(); state.movableEditor = null;
  state.movableStructureEditor?.destroy?.(); state.movableStructureEditor = null;
  state.enginesEditor?.destroy?.(); state.enginesEditor = null;
  state.engineThrustNotice = '';
  state.supportEditor?.destroy?.(); state.supportEditor = null;
  state.stringerLayout?.destroy?.(); state.stringerLayout = null;
  state.materialsEditor?.destroy?.(); state.materialsEditor = null;
  state.allowablesEditor?.destroy(); state.allowablesEditor=null;
  for(const editor of state.componentEditors || [])editor.destroy(); state.componentEditors=[];
  state.planformEditor?.destroy?.();
  const planformMethod = state.planformInputs?.capture();
  state.planformInputs?.destroy?.();
  state.planformInputs = null;
  state.sparEditor?.destroy?.();
  state.leadingEdgeGaps?.destroy?.();
  state.ribEditor?.destroy?.(); state.ribEditor = null;
  state.leadingEdgeRibEditor?.destroy?.(); state.leadingEdgeRibEditor = null;
  state.fuelTankView?.destroy?.();
  state.fuelTankView = null;
  state.planformEditor = null;
  state.sparEditor = null;
  state.leadingEdgeGaps = null;
  state.loadCases = JSON.parse(JSON.stringify(values["loads.cases"] || []));
  if (!state.loadCases.some((item) => Number(item.id) === Number(state.editingCase))) state.editingCase = 1;
  document.getElementById("analysis-deck-fields")?.remove();
  const host = document.getElementById("form"); host.innerHTML = "";
  const baseInputs = document.createElement("div"); baseInputs.hidden = true; baseInputs.id = "base-load-inputs";
  const runtimeOptions = document.getElementById("analysis-runtime-options");
  runtimeOptions?.replaceChildren();
  const policyOptions = document.getElementById("analysis-policy-options");
  policyOptions?.replaceChildren();
  document.getElementById("rf-fixity-options")?.replaceChildren();
  const byGroup = new Map();
  for (const spec of schema) {
    if (spec.key.startsWith("sensitivity.")) continue;
    if (CASE_GLOBAL_KEYS.has(spec.key)) { baseInputs.appendChild(parameterRow(spec, values)); continue; }
    const name = spec.kind === "loadcases" ? "Load cases" : spec.group === "Aerodynamics" ? "VLM settings" : spec.group === "Output" ? "Analysis" : spec.group === "Properties" ? "Shell properties" : spec.group;
    if (!byGroup.has(name)) byGroup.set(name, []);
    byGroup.get(name).push(spec);
  }
  host.appendChild(baseInputs);
  const order = ["Planform", "Airfoils", "Loft", "Movable surfaces", "Torsion box", "Ribs", "Leading edge", "Movable structures", "Fuel tank", "Mesh", "Engines", "Material", "Materials", "Shell properties", "Beam sections", "Rib properties", "Spar properties", "Leading-edge properties", "Mass", "Non-structural mass", "RBE3 and supports", "Weights", "Load cases", "VLM settings", "Analysis", "Sizing load policy", "JFEM solver"];
  const groups = [...byGroup.keys()].sort((a, b) => (order.indexOf(a) < 0 ? 100 : order.indexOf(a)) - (order.indexOf(b) < 0 ? 100 : order.indexOf(b)));
  for (const name of groups) {
    const specs = byGroup.get(name), det = document.createElement("section"); det.className = "group parameter-section workspace-panel";
    det.id = "group-" + name.toLowerCase().replace(/[^a-z0-9]+/g, "-");
    const tabId = WORKSPACE_GROUP_TAB[name] || "analysis";
    det.setAttribute("data-workspace-panel", tabId); det.setAttribute("role", "tabpanel"); det.setAttribute("aria-labelledby", "tab-" + tabId);
    const tabButton = document.getElementById("tab-" + tabId);
    if (tabButton && name !== "JFEM solver") tabButton.setAttribute("aria-controls", det.id);
    const sum = document.createElement("div"); sum.className = "parameter-heading"; const text = document.createElement("h2"); text.textContent = ({"Mesh":"Structural Mesh","Torsion box":"Spars","Shell properties":"Skin","Beam sections":"Stringers","Rib properties":"Rib properties","Spar properties":"Spar properties","Stringer layout":"Stringers","RBE3 and supports":"RBE3 and constraints"})[name] || name;
    sum.append(text);
    const groupHelp=HELP_TOPICS[name] || {title:text.textContent,paragraphs:specs.filter(spec=>spec.help?.trim()&&spec.help.trim()!==spec.label).map(spec=>spec.label+": "+spec.help)};
    if(groupHelp.paragraphs.length)sum.append(helpButton(text.textContent,groupHelp));
    det.appendChild(sum);
    if (name === "Analysis") {
      const note = document.createElement("p"); note.id = "analysis-solution-note"; note.className = "group-note"; det.appendChild(note);
    }
    if (name === "Sizing load policy") {
      const note=document.createElement("p");note.id="sizing-load-policy-note";note.className="group-note";
      note.textContent="The solved aerodynamic and inertial cases define LIMIT loads, including their case multipliers. Strength compares material allowables with ULTIMATE demand = LIMIT demand × strength safety factor. Buckling compares critical load with LIMIT demand × buckling policy factor. These shared assessment factors update RFs without changing the applied loads. Review older case multipliers that were used to convert limit loads to ultimate; that conversion now belongs here.";
      det.append(note);
      const warning=state.values?.["assessment.migration_note"];
      if(warning){const legacy=document.createElement("p");legacy.id="sizing-load-policy-legacy";legacy.className="group-note";legacy.textContent=warning;det.append(legacy);}
    }
    if (name === "Mass") {
      const note=document.createElement("p");note.className="group-note";
      note.textContent="Choose how structural and added non-structural mass enter the FE mass matrix. Distributed is the default. Bay concentration is an approximation for global modes; local dynamics can differ. Fuel retains its separate mass definition. Recreate the FEM after changing this setting.";
      det.appendChild(note);
    }
    if (name === "Non-structural mass") {
      const note=document.createElement("p");note.className="group-note";
      note.textContent="Add mass using actual shell area (kg/m²) or bar length (kg/m). Each value applies to every rib bay of its named component. Zero adds no mass. The structural mass representation above determines whether this mass stays on the elements or transfers to bay masses. These additions affect mass, modal results and enabled structural inertia loads, without changing stiffness. Summary → Mass properties reports the added mass.";
      det.appendChild(note);
    }
    if (name === "VLM settings" || name === "Beam sections") {
      const note = document.createElement("p"); note.className = "group-note";
      note.textContent = name === "VLM settings" ? "Shared aerodynamic mesh. Choose Aerodynamic (VLM) and set flight conditions in the Cases tab." : "Set minimum section dimensions in mm. Local property overrides may increase these gauges but cannot reduce them. Choose beam or shell stringers in Structure → Stringers. A zero minimum flange width permits blades without flanges. Spar caps are in Properties → Spars.";
      det.appendChild(note);
    }
    for (const spec of specs) {
      if (spec.kind === "loadcases") { const editor = document.createElement("div"); editor.id = "load-cases-editor"; det.appendChild(editor); }
      else {const row=parameterRow(spec, values);if(spec.key==="fuel.fill_fraction")row.hidden=true;
        if (runtimeOptions && ["jfem.timeout_minutes","jfem.output_formats"].includes(spec.key)) runtimeOptions.appendChild(row);
        else det.appendChild(row);
      }
    }
    if (name === "Analysis") {
      const note = document.createElement("div"); note.id = "analysis-eigrl-note"; note.className = "group-note"; note.hidden = true; det.appendChild(note);
    }
    if(name==="Sizing load policy"&&policyOptions)policyOptions.appendChild(det);else host.appendChild(det);
    if (["Beam sections","Spar properties"].includes(name) && typeof WingSectionEditor !== "undefined") WingSectionEditor.install(det);
    if(name==="Rib properties" && typeof WingSectionEditor!=="undefined") WingSectionEditor.install(det,{definitions:[["T","Default rib T stiffener",["rib_stiffener_flange_width","rib_stiffener_height","rib_stiffener_flange_thickness","rib_stiffener_web_thickness"],"rib-stiffener-editor","rib-stiffener-section",true]]});
    if(["Rib properties","Spar properties"].includes(name) && typeof WingComponentProperties!=="undefined") {
      const editor=WingComponentProperties.install(det,{kind:name==="Rib properties"?"ribs":"spar_bays",onEdit:parameterEdited,readRibs:currentSupportRibs});if(editor)state.componentEditors.push(editor);
    }
    if (name === "Airfoils" && typeof WingAirfoils !== "undefined") state.airfoilEditor = WingAirfoils.install(det, { onEdit: parameterEdited, onHelp: openHelp, isLocked: () => state.parameterLocks?.isLocked("airfoil.root") || false });
    if (name === "Loft" && typeof WingLoft !== "undefined") state.loftEditor = WingLoft.install(det, { onEdit: parameterEdited, onPreview:()=>{ensureGeometryPreview();state.geometryPreview?.request(0);}, onHelp: openHelp, isLocked: () => state.parameterLocks?.isLocked("loft.twist_stations") || false });
    if (name === "Movable surfaces" && typeof WingMovableSurfaces !== "undefined") state.movableEditor = WingMovableSurfaces.install(det, {
      onEdit:parameterEdited,onHelp:openHelp,isLocked:()=>state.parameterLocks?.isLocked("movable_surfaces.items")||false,
      readValues:()=>{const keys=state.schema.filter(s=>/^(planform|airfoil|loft)\./.test(s.key)).map(s=>s.key),values=readEditorParams(keys),context=readSurfacePreviewParams(WingDimensionedPlanView);delete context._rib_geometry;return {...Object.fromEntries(keys.map(k=>[k,values[k]])),...context};},
      requestPreview:async params=>{const response=await postParams("/api/movable_surfaces",params),data=await response.json();if(!response.ok)throw Error(data.error||"Cannot prepare movable-surface geometry");return data;},
      onPreview:renderMovableSurfaces,
    });
    if (name === "Movable structures" && typeof WingMovableStructure !== "undefined") state.movableStructureEditor = WingMovableStructure.install(det, {
      onEdit:parameterEdited,onHelp:openHelp,isLocked:()=>state.parameterLocks?.isLocked("movable_structure.surfaces")||false,
      readGeometry:()=>WingMovableSurfaces.normalize(JSON.parse(document.getElementById("p-movable_surfaces.items")?.value||"[]")),
      readRibs:currentSupportRibs,readModel:()=>state.data?.movable_structure,
      readMaterials:()=>[{id:1,name:document.getElementById("p-material.name")?.value||"Default material"},...JSON.parse(document.getElementById("p-materials.library")?.value||"[]")],
    });
    if (name === "RBE3 and supports" && typeof WingSupports !== "undefined") state.supportEditor = WingSupports.install(det, {
      onEdit:parameterEdited,readRibs:currentSupportRibs,isLocked:()=>state.parameterLocks?.isLocked("supports.items") || false,
    });
    if (name === "Engines" && typeof WingEngines !== "undefined") state.enginesEditor = WingEngines.install(det, {
      onEdit:parameterEdited,onHelp:openHelp,readRibs:currentSupportRibs,readModel:()=>state.enginePreview||state.data?.engine_structure,isLocked:()=>state.parameterLocks?.isLocked("engines.items")||false,
      onRename:(oldName,newName)=>updateEngineThrustAssignments(oldName,newName),
      onRemove:name=>updateEngineThrustAssignments(name,null),
      createFEM:()=>{const button=document.getElementById("btn-create");if(!button||button.disabled)throw Error("Finish the current operation before creating the FEM.");button.click();},
    });
    if (name === "Fuel tank" && typeof WingFuelTankView !== "undefined") state.fuelTankView = WingFuelTankView.install(det, {
      readValues: () => readSurfacePreviewParams(WingFuelTankView),
      isAvailable: () => !state.importedDeck,
      onCreate: () => { const input=document.getElementById("p-fuel.enabled"); if(input&&!input.disabled&&!state.importedDeck){input.checked=true;input.dispatchEvent(new Event("change",{bubbles:true}));} },
    });
    if (name === "Planform" && typeof WingPlanformView !== "undefined") state.planformEditor = WingPlanformView.install(det, {
      readValues: readPlanformParams, onEdit: parameterEdited,
      openDimensionedView: typeof WingPlanViewWindow !== "undefined" ? () => state.planView?.open() : undefined,
      isLocked: () => state.parameterLocks?.isLocked("planform.area") || false,
    });
    if (name === "Planform" && typeof WingPlanformInputs !== "undefined") {
      state.planformInputs = WingPlanformInputs.install(det, {readValues:readPlanformParams,onEdit:parameterEdited,isLocked:()=>state.parameterLocks?.isLocked("planform.area") || false});
      if (planformMethod) state.planformInputs?.restore(planformMethod);
      const drawing = det.querySelector(".planform-editor-sticky");
      if (drawing && state.planformInputs) {
        const base = document.createElement("div"); base.className = "planform-base-inputs";
        base.appendChild(det.querySelector(".planform-input-method"));
        for (const spec of specs.filter(spec => spec.kind !== "planformpoints")) {
          const row = document.getElementById("row-" + spec.key); if (row) base.appendChild(row);
        }
        drawing.after(base);
        const hint = det.querySelector(".planform-editor-help");
        if (hint) hint.innerHTML = hint.innerHTML.replace("Define the trapezoid below, then refine either edge with points.", "Refine either edge of the base trapezoid with points.");
      }
    }
    if (name === "Torsion box" && typeof WingSparView !== "undefined") state.sparEditor = WingSparView.install(det, {
      readValues: () => readPointEditorParams(WingSparView), onEdit: parameterEdited,
      isLocked: () => state.parameterLocks?.isLocked("box.front_spar_xc") || false,
    });
    if (name === "Leading edge" && typeof WingLeadingEdgeGaps !== "undefined") state.leadingEdgeGaps = WingLeadingEdgeGaps.install(det, {
      readValues: () => readEditorParams(WingLeadingEdgeGaps.PARAM_KEYS), onEdit: parameterEdited,
      isLocked: () => state.parameterLocks?.isLocked("leading_edge.disabled_bays") || false,
    });
    if (name === "Ribs" && typeof WingRibLayout !== "undefined") state.ribEditor = WingRibLayout.install(det, {
      readValues:()=>readPointEditorParams(WingRibLayout),onEdit:parameterEdited,
      onPointIdentity:(key,eta,id)=>{if(!state.sparEditor?.assignPointIdentity(key,eta,id))throw Error("The spar point changed during snapping. Select it again.");},
      readGenerated:()=>state.modelDirty ? null : state.data?.rib_layout,
      isLocked:()=>state.parameterLocks?.isLocked("ribs.masters") || false,
    });
    if(name === "Ribs" && state.ribEditor) { const row=document.getElementById("row-box.rib_pitch");if(row)row.hidden=true; }
    if (name === "Leading edge" && typeof WingRibLayout !== "undefined") state.leadingEdgeRibEditor = WingRibLayout.installLeadingEdge(det, {
      readValues:()=>readPointEditorParams(WingRibLayout),onEdit:parameterEdited,
      readGenerated:()=>state.modelDirty ? null : state.data?.rib_layout,
      isLocked:()=>state.parameterLocks?.isLocked("leading_edge.rib_orientations") || false,
    });
    if(name === "Leading edge") {
      const note=document.createElement("p");note.id="leading-edge-fallback-note";note.className="rib-fallback-warning";note.hidden=true;note.setAttribute("role","status");det.appendChild(note);
    }
    state.parameterLocks?.install(det, name);
  }
  if (typeof WingMaterialsEditor !== "undefined") state.materialsEditor = WingMaterialsEditor.install({document,onEdit:parameterEdited,presets:state.materialPresets||[],
    onMinimumDraft:component=>parameterEdited('materials.shells',{minimumDraft:true,minimumComponent:component}),
    onMinimumCancel:component=>{state.pendingMaterialMinimums?.delete(component);},
    onMinimumCommit:component=>{if(commitMaterialMinimumEdit(component))parameterEdited('materials.shells');}});
  buildLoadCaseEditor();
  installSensitivity();
  installOptimization();
  installPropertyDisplay();
  installAerodynamicStudy();
  state.sensitivity?.restore(values["sensitivity.settings"] || "");
  updateCaseAnalysisNote();
  // A schema can omit a whole tool group (for example a focused fixture).
  // Keep the tab accessible and explain its empty state instead of leaving a
  // blank pane or an aria-controls link to an element that does not exist.
  for (const [, id, label] of WORKSPACE_TABS) {
    let panels = Array.from(document.querySelectorAll("[data-workspace-panel]")).filter((panel) => panel.dataset.workspacePanel === id);
    if (!panels.length && Object.values(WORKSPACE_GROUP_TAB).includes(id)) {
      const panel = document.createElement("section"); panel.id = "panel-" + id; panel.className = "workspace-panel workspace-empty";
      panel.setAttribute("data-workspace-panel", id); panel.setAttribute("role", "tabpanel"); panel.setAttribute("aria-labelledby", "tab-" + id);
      const heading = document.createElement("h2"); heading.textContent = label;
      const note = document.createElement("p"); note.textContent = "No parameters are available for this tool in the current input schema.";
      panel.append(heading, note); host.appendChild(panel); panels = [panel];
    }
    const button = document.getElementById("tab-" + id); if (button && panels.length) button.setAttribute("aria-controls", panels.map((panel) => panel.id).join(" "));
  }
  state.parameterLocks?.formBuilt();
  syncWorkspaceHeading();
  installStringerLayout();
  syncStringerModelControls();
  syncLeadingEdgePropertiesTab();
  syncLeadingEdgeOrientation();
  refreshSurfaceEditors();
  installDimensionedPlanView();
  installPanelTables();
  installDrawingWorkbenches();
  if(typeof WingUILayout!=="undefined"){WingUILayout.generated(document);WingUILayout.staticPanels(document);}
  for (const [id, menu] of Object.entries(WORKSPACE_MENUS)) {
    const button = document.getElementById("tab-" + id);
    if (button) button.setAttribute("aria-controls", [...document.querySelectorAll("[data-workspace-panel]")].filter(panel => menu.tabs.has(panel.dataset.workspacePanel)).map(panel => panel.id).join(" "));
  }
  activateWorkspaceTab(workspaceUI.activeTab);
  ensureGeometryPreview();state.geometryPreview?.request();
}

function installDrawingWorkbenches() {
  // Keep the same live controls and listeners. CSS places the drawing beside
  // independently scrolling parameters when the user maximizes the pane.
  for (const [id,selector] of [["group-movable-surfaces",".movable-preview"],["group-planform",".planform-editor-sticky"],["group-torsion-box",".planform-editor-sticky"],["group-ribs",".rl-preview"],["group-stringer-layout",".sl-preview"],["group-fuel-tank",".fuel-tank-view"]]) {
    const group=document.getElementById(id), drawing=group?.querySelector(selector);
    if (!drawing || group.querySelector(".drawing-workbench")) continue;
    const bench=document.createElement("div"),stage=document.createElement("div"),parameters=document.createElement("div");
    bench.className="drawing-workbench";stage.className="drawing-stage";parameters.className="drawing-parameters";
    stage.append(drawing);
    for (const child of Array.from(group.children)) if (!child.classList.contains("parameter-heading") && !child.classList.contains("fuel-tank-create")) parameters.append(child);
    bench.append(stage,parameters);group.append(bench);
  }
}

function baseCaseValue(key) {
  const spec = state.schema.find((item) => item.key === key);
  const input = document.getElementById("p-" + key);
  if (spec && spec.kind === "bool") return input ? input.checked : !!state.values[key];
  const raw = spec && input ? input.value : state.values[key];
  if (spec && JSON_TABLE_KINDS.has(spec.kind)) return typeof raw === 'string' ? JSON.parse(raw || '[]') : raw || [];
  if (spec && (spec.kind === "float" || spec.kind === "int")) return raw === "" ? "" : Number(raw);
  return raw;
}

function effectiveCase(c) {
  const fields = Object.fromEntries(CASE_FIELDS.map(([field, , key]) => [field, c && c[field] !== undefined ? c[field] : baseCaseValue(key)]));
  return { ...fields, engine_thrust:JSON.parse(JSON.stringify(fields.engine_thrust || [])), id: c ? Number(c.id) : 1, label: c ? c.label : baseCaseValue("loads.label") || "Load case 1", enabled: !c || c.enabled !== false };
}

function updateEngineThrustAssignments(oldName,newName) {
  if(typeof WingEngineThrust==='undefined')return;
  const input=document.getElementById('p-loads.engine_thrust');
  const base=baseCaseValue('loads.engine_thrust')||[];
  const transform=rows=>newName===null ? rows.filter(row=>row.engine!==oldName) : WingEngineThrust.renamed(rows,oldName,newName);
  // Calculate every update before applying any, so a conflicting saved name
  // cannot partially rename thrust in just some of the load cases.
  const updatedBase=transform(base),updates=state.loadCases.map(row=>row.engine_thrust===undefined?undefined:transform(row.engine_thrust));
  const count=base.filter(row=>row.engine===oldName).length+state.loadCases.reduce((n,row)=>n+(row.engine_thrust||[]).filter(item=>item.engine===oldName).length,0);
  if(input)input.value=JSON.stringify(updatedBase);
  for(const [index,row]of state.loadCases.entries())if(updates[index]!==undefined)row.engine_thrust=updates[index];
  if(count){
    state.engineThrustNotice=newName===null ? 'Removed '+oldName+' and its thrust assignments from '+count+' explicit load-case schedule(s).' : 'Thrust assignments now follow the renamed engine: '+oldName+' → '+newName+'.';
    log(state.engineThrustNotice,'warn');
  }
  buildLoadCaseEditor();
}

function updateEigenvalueExplanation(solution) {
  const note = document.getElementById("analysis-eigrl-note"); if (!note) return;
  note.hidden = !["103","105"].includes(solution); if (note.hidden) return;
  const count = document.getElementById("p-output.n_modes")?.value.trim() || "(enter a count)";
  const upper = document.getElementById("p-output.buckling_max_factor")?.value.trim() || "(enter a limit)";
  const heading = document.createElement("strong"); heading.textContent = "EIGRL eigenvalue request";
  const fields = document.createElement("p"), code = document.createElement("code");
  code.textContent = solution === "105" ? "EIGRL | SID=1 | V1=1e-6 | V2="+upper+" | ND="+count :
    "EIGRL | SID=1 | V1=blank | V2=blank | ND="+count+" | NORM=MASS";
  fields.appendChild(code);
  const meaning = document.createElement("p");
  meaning.textContent = "SID identifies the extraction request selected by METHOD=1. ND is the requested number of roots. " + (solution === "105" ?
    "V1 and V2 bound positive dimensionless buckling load factors, not frequencies in Hz. Each factor multiplies that case's static preload; fewer than ND roots may lie in this interval." :
    "SOL103 requests normal modes with no explicit lower or upper frequency bounds. NORM=MASS requests mass-normalized eigenvectors.");
  const details=document.createElement('details'),summary=document.createElement('summary');
  details.className='ui-form-help';summary.textContent='How to interpret the eigenvalue request';details.append(summary,meaning);
  note.replaceChildren(heading,fields,details);
  if (solution === "105") {
    const compact = document.createElement("p"); compact.textContent = "The deck uses 8-character fields without separators. 1.0000-6 means 1e-6 (0.000001); for example, 1.0000-650.00000 separates as 1.0000-6 | 50.00000."; details.appendChild(compact);
  }
}

function updateCaseAnalysisNote() {
  const solution = document.getElementById("p-output.solution")?.value || "101";
  const note = document.getElementById("case-analysis-note");
  if (note) note.textContent = solution === "103"
    ? "Normal modes (103) uses the model stiffness and mass without applied forces."+(document.getElementById('p-fuel.enabled')?.checked?" Different fuel percentages receive separate modal solutions, selectable in Results.":"")
    : solution === "106"
      ? "Run in JFEM solves each included case twice: Linear SOL101 and Nonlinear SOL106. In Results, choose an analysis or show both shapes together."
      : "Live mesh applies case edits automatically. Run in JFEM solves all included cases; choose Results to inspect them.";
  for (const spec of state.schema || []) {
    const row = document.getElementById("row-" + spec.key); if (!row) continue;
    if (spec.key.startsWith("nonlinear.")) row.hidden = solution !== "106";
    else if (spec.key === "output.n_modes") row.hidden = !["103", "105"].includes(solution);
    else if (spec.key === "output.buckling_max_factor") row.hidden = solution !== "105";
    else if (["output.buckling_deformation_energy","output.buckling_energy_density","output.buckling_compact"].includes(spec.key)) {
      row.hidden=solution!=="105"||spec.key==="output.buckling_energy_density";
      if(spec.key!=="output.buckling_compact")document.getElementById("p-"+spec.key).disabled=document.getElementById("p-output.buckling_compact")?.checked===true;
    }
  }
  const explanation = document.getElementById("analysis-solution-note");
  if (explanation) {
    explanation.hidden = solution !== "106";
    const method=document.getElementById('p-nonlinear.method')?.value||state.values['nonlinear.method']||'auto';
    const methodNote=method==='legacy_geometric'?'Geometric-stiffness equilibrium is selected explicitly. RF derivatives use its full consistent residual Jacobian for supported elastic elements; contact and history-dependent material behaviour require separate derivative support.':method==='auto'?'Automatic preserves the solver’s normal formulation selection. For the verified geometric-stiffness RF derivative path, select Geometric stiffness · consistent residual explicitly; an unsupported automatically selected formulation is not silently changed.':'The selected shell-energy formulation is used explicitly. RF derivatives are unavailable where that formulation or its elements/recovery are unsupported; a linear or geometric-stiffness analysis is not silently substituted.';
    explanation.textContent = "Runs SOL101 and SOL106 for every included case. Experimental geometric nonlinear with elastic material. Forces are fixed unless Follower forces is enabled in Cases. Both shapes use a common deformation scale and load level. "+methodNote;
  }
  updateEigenvalueExplanation(solution);
  updateFollowerGuidance();
  if(typeof WingUILayout!=="undefined")WingUILayout.sync(document);
}

function updateFollowerGuidance() {
  const input = document.getElementById("case-follower_forces");
  const note = document.getElementById("case-follower-status");
  if (!input || !note) return;
  const supported = (state.schema || []).some((spec) => spec.key === "loads.follower_forces" && spec.kind === "bool");
  input.disabled = !supported;
  const solution = document.getElementById("p-output.solution")?.value || "101";
  const enabled = input.checked;
  note.classList.toggle("case-setting-warning", !supported || (enabled && ["103", "105"].includes(solution)));
  note.textContent = !supported
    ? "Follower forces unavailable from this server. Restart the generator and refresh this page to enable the option."
    : (enabled ? "ON for this case. " : "OFF for this case. Check the box above to enable. ") +
      (solution === "103" ? "Normal modes (103) ignores loads; choose Linear static (101) or Nonlinear comparison (106 + 101) in Analysis."
        : solution === "105" ? (enabled ? "Buckling (105) does not support follower forces. Choose Linear static (101) or Nonlinear comparison (106 + 101) in Analysis, or turn this option off." : "Buckling (105) uses fixed loads. Choose Linear static (101) or Nonlinear comparison (106 + 101) before enabling follower forces.")
          : enabled ? (solution === "106" ? "Run in JFEM will rotate forces in SOL106 and use first-order follower forces in its SOL101 comparison." : "Run in JFEM will use first-order follower forces in SOL101.")
            : "Forces retain their global directions during deformation.");
}

function syncCaseLiftBalance(){
  const output=document.getElementById('case-lift-balance');
  if(!output)return;
  const loadCase=modelCases().find(item=>Number(item.id)===Number(state.editingCase));
  const balance=loadCase?.loads?.routing_diagnostics?.vertical_balance;
  output.hidden=state.modelDirty||!balance;
  if(output.hidden){output.textContent='';return;}
  const heading=document.createElement('strong');heading.textContent='Generated LIMIT loads';
  output.replaceChildren(heading);
  const rootOnly=state.data?.model_params?.['supports.mode']==='root';
  for(const [label,value] of [
    ['Full-aircraft aerodynamic lift ('+balance.lift_axis+')',balance.full_aircraft_lift_N],
    ['Half-wing aerodynamic Fz',balance.half_wing_aero_Fz_N],
    ['Dry-wing inertia Fz',balance.structure_Fz_N],['Fuel inertia Fz',balance.fuel_Fz_N],
    ['Engine Fz',balance.engine_Fz_N],[rootOnly?'Net half-wing Fz (root shear)':'Net half-wing Fz',balance.net_Fz_N]
  ]){
    const name=document.createElement('span'),amount=document.createElement('span');
    name.textContent=label;amount.textContent=eng(value,6)+' N';output.append(name,amount);
  }
  output.title='Undeformed BASIC Z forces, positive upward. For a wing supported only at the root, the support reaction has the opposite sign to net half-wing Fz.';
}

function buildLoadCaseEditor() {
  const host = document.getElementById("load-cases-editor"); if (!host) return;
  host.innerHTML = "";
  const c = state.loadCases.find((item) => Number(item.id) === Number(state.editingCase)) || null;
  state.editingCase = c ? Number(c.id) : 1;
  const current = effectiveCase(c);
  const changed = (key) => parameterEdited(c ? "loads.cases" : key || "loads.label");
  const pickerLabel = document.createElement("label"); pickerLabel.className = "case-picker-label"; pickerLabel.htmlFor = "case-edit-select"; pickerLabel.textContent = "Case to edit";
  const picker = document.createElement("select"); picker.id = "case-edit-select"; picker.setAttribute("aria-label", "Case to edit");
  for (const item of [null, ...state.loadCases]) {
    const info = effectiveCase(item), option = document.createElement("option"); option.value = String(info.id);
    option.textContent = info.id + " · " + info.label + (info.enabled ? "" : " (excluded)"); picker.appendChild(option);
  }
  picker.value = String(current.id); picker.onchange = () => { state.editingCase = Number(picker.value); buildLoadCaseEditor(); };
  host.append(pickerLabel, picker);
  const toolbar = document.createElement("div"); toolbar.className = "case-actions";
  const nextId = () => Math.max(1, ...state.loadCases.map((item) => Number(item.id) || 1)) + 1;
  const newCase = (source, label) => {
    const id = nextId(); state.loadCases.push({ ...effectiveCase(source), id, label: label || "Load case " + id, enabled: true });
    state.editingCase = id; parameterEdited("loads.cases"); buildLoadCaseEditor();
  };
  const add = document.createElement("button"); add.id = "btn-add-load-case"; add.className = "mini"; add.textContent = "+ Add"; add.title = "Add a case using case 1 as a starting point";
  add.disabled = state.loadCases.length >= 64; add.onclick = () => newCase(null);
  const duplicate = document.createElement("button"); duplicate.id = "btn-duplicate-load-case"; duplicate.className = "mini"; duplicate.textContent = "Duplicate";
  duplicate.disabled = add.disabled; duplicate.onclick = () => newCase(c, effectiveCase(c).label + " copy");
  const remove = document.createElement("button"); remove.id = "btn-delete-load-case"; remove.className = "mini danger"; remove.textContent = "Delete"; remove.disabled = !c;
  remove.title = c ? "Delete this case" : "Case 1 is always kept";
  remove.onclick = () => { if (!c) return; state.loadCases = state.loadCases.filter((item) => item !== c); state.editingCase = 1; parameterEdited("loads.cases"); buildLoadCaseEditor(); };
  toolbar.append(add, duplicate, remove); host.appendChild(toolbar);
  const nameLabel = document.createElement("label"); nameLabel.className = "case-name"; nameLabel.textContent = "Case name";
  const name = document.createElement("input"); name.id = "case-name"; name.type = "text"; name.value = current.label; name.setAttribute("aria-label", "Load case name");
  name.oninput = () => {
    if (c) c.label = name.value; else { const base = document.getElementById("p-loads.label"); if (base) base.value = name.value; }
    const selected = Array.from(picker.children).find((option) => Number(option.value) === current.id);
    if (selected) selected.textContent = current.id + " · " + name.value + (c && c.enabled === false ? " (excluded)" : "");
    changed("loads.label");
  };
  nameLabel.appendChild(name); host.appendChild(nameLabel);
  if (c) {
    const row = document.createElement("label"); row.className = "layer case-enabled";
    const enabled = document.createElement("input"); enabled.id = "case-enabled"; enabled.type = "checkbox"; enabled.checked = current.enabled;
    enabled.onchange = () => { c.enabled = enabled.checked; changed(); buildLoadCaseEditor(); };
    const label = document.createElement("span"); label.textContent = "Include in analysis"; row.append(enabled, label); host.appendChild(row);
  } else { const note = document.createElement("p"); note.className = "case-caption"; note.textContent = "Case 1 · always included in analysis"; host.appendChild(note); }
  const refreshLiftTarget = () => {
    const info=effectiveCase(c),output=document.getElementById("case-aircraft-lift-target");
    if(!output)return;
    if(info.match_aircraft_lift){const z=document.getElementById('case-fuel_accel_z'),enabled=document.getElementById('case-structure_inertia');if(z)z.value=String(-Number(info.maneuver_factor));if(enabled)enabled.checked=true;}
    const target=Number(info.aircraft_mass)*9.80665*Number(info.maneuver_factor)/2;
    if(info.match_aircraft_lift&&(!(Number(info.aircraft_mass)>0)||info.maneuver_factor===""||!Number.isFinite(target))){output.textContent="Enter a positive complete-aircraft mass and a finite maneuver load factor to define the lift target.";return;}
    output.textContent=info.match_aircraft_lift
      ? "Full-aircraft target nW = "+eng(2*target,6)+" N. Half-wing aerodynamic lift = "+eng(target,6)+" N"+(Number(info.load_factor)===1?".":", scaled LIMIT target = "+eng(target*Number(info.load_factor),6)+" N.")+" "+(info.method==="vortex_lattice"?"VLM solves the angle of attack at the specified flight condition.":"This target replaces the prescribed lift below.")
      : "Lift matching is off. Prescribed lift or the entered VLM flight condition determines the aerodynamic load.";
  };
  for (const [key, label, globalKey, method] of CASE_FIELDS) {
    if(key==='engine_thrust')continue;
    if (typeof WingFlightConditions !== "undefined" && WingFlightConditions.FIELDS.includes(key)) continue;
    if (method && method !== (current.method || "analytic")) continue;
    const spec = state.schema.find((item) => item.key === globalKey);
    const row = document.createElement("div"); row.className = "case-field"; row.id = "case-row-" + key;
    const caption = document.createElement("div"); caption.className = "field-label";
    const text = document.createElement("label"); text.textContent = label; text.htmlFor = "case-" + key; caption.appendChild(text);
    if (spec && spec.help) caption.appendChild(helpButton(label, { title: label, paragraphs: [spec.help] }));
    if (c && c[key] === undefined) { const inherited = document.createElement("small"); inherited.className = "case-inherited"; inherited.textContent = "From case 1"; caption.appendChild(inherited); }
    const choices = key === "method" ? ["analytic", "vortex_lattice"] : key === "distribution" ? (spec && spec.choices || ["elliptical", "schrenk", "chord", "uniform"]) : null;
    const boolean = key === "follower_forces" || key === "structure_inertia" || key === "match_aircraft_lift";
    const input = document.createElement(choices ? "select" : "input"); input.id = "case-" + key; input.setAttribute("aria-label", label);
    if (choices) for (const value of choices) { const option = document.createElement("option"); option.value = value; option.textContent = CHOICE_LABELS[value] || value; input.appendChild(option); }
    else if (boolean) { input.type = "checkbox"; input.checked = !!current[key]; }
    else { input.type = "number"; input.step = "any"; if (["speed","density","fuel_percent"].includes(key)) input.min = "0"; if(key==="fuel_percent")input.max="100"; }
    if (!boolean) input.value = current[key] === undefined ? (key === "method" ? "analytic" : "") : String(current[key]);
    if(key==="aircraft_mass")input.min="0.000001";
    if(key==="lift_total"&&current.match_aircraft_lift){input.disabled=true;row.title="Calculated from complete aircraft mass and maneuver load factor while lift matching is enabled. The entered lift is retained for use when matching is switched off.";}
    if(key==="alpha"&&current.match_aircraft_lift){text.textContent="Angle of attack solved by lift match (deg)";input.disabled=true;const solved=modelCases().find(item=>Number(item.id)===Number(c?.id||1))?.loads?.summary?.alpha_deg;if(!state.modelDirty&&Number.isFinite(solved))input.value=String(Number(solved.toPrecision(5)));row.title="JFEM-Boxer solves the angle of attack to match the requested aircraft mass and load factor. The entered angle is retained as the initial numerical guess.";input.setAttribute("aria-label",text.textContent);}
    if(current.match_aircraft_lift&&['structure_inertia','fuel_accel_z'].includes(key)){input.disabled=true;if(key==='structure_inertia')input.checked=true;else input.value=String(-Number(current.maneuver_factor));row.title="Matched lift automatically includes wing/engine inertia and applies -n g in BASIC Z to structure, engines and actual fuel mass. Manual settings are retained for matching off.";}
    const update = () => {
      const value = boolean ? input.checked : choices || input.value === "" ? input.value : Number(input.value);
      if (c) c[key] = value; else { const base = document.getElementById("p-" + globalKey); if (base) { if (boolean) base.checked = value; else base.value = String(value); } }
      const inherited = caption.querySelector(".case-inherited"); if (inherited) inherited.hidden = true;
      row.classList.remove("invalid"); changed(globalKey); refreshLiftTarget();
    };
    if (choices || boolean) input.onchange = () => { update(); if (key === "method" || key === "match_aircraft_lift") buildLoadCaseEditor(); if (key === "follower_forces") updateFollowerGuidance(); };
    else input.oninput = update;
    row.append(caption, input); host.appendChild(row);
    if(key==="maneuver_factor"){
      const preview=document.createElement("output");preview.id="case-aircraft-lift-target";preview.className="case-lift-target";preview.setAttribute("aria-live","polite");host.append(preview);
      if(current.match_aircraft_lift){
        const balance=document.createElement("output");balance.id="case-lift-balance";balance.className="case-lift-target";host.append(balance);
      }
      const hint=document.createElement("p");hint.className="case-method-note";hint.textContent="Aircraft mass includes the complete aircraft at this loading status (structure, fuel, payload and other masses). Matching assigns half of n × mass × g to this half-wing, assuming symmetric flight and that the main wing carries the full lift demand. Matching sets structural and fuel Z acceleration to −n g. Fuel fill follows the case setting. The physical case scale applies to LIMIT loads. Analysis → Compute RFs controls the LIMIT to ULTIMATE strength factor.";host.append(hint);
    }
    if (key === "load_factor") {
      const hint = document.createElement("p"); hint.className = "case-method-note"; hint.id = "case-load-multiplier-note";
      hint.textContent = "Default 1 preserves the physical LIMIT load case. This scales aerodynamic forces, moments, engine thrust and enabled inertia together. It is not the strength safety factor or the aircraft maneuver factor. Set separate strength and buckling factors in Analysis / Compute RFs. Older saved multipliers are retained; review any previously used ultimate-only conversion.";
      input.setAttribute("aria-describedby", hint.id); host.appendChild(hint);
    }
    if(key==="structure_inertia") {
      const hint=document.createElement("p");hint.className="case-method-note";hint.textContent="Apply the same signed acceleration to structural shell/bar mass and fuel. New definitions enable this; older files keep their previous fuel-only loads until you check this option. Structural mass is not multiplied by fuel fill percentage.";host.append(hint);
    }
    if(key==="fuel_percent") {
      const hint=document.createElement("p");hint.className="case-method-note";hint.textContent="Percentage of usable capacity after the tank Fill efficiency factor. Each bay fills upward by this percentage of its geometric height-volume relation; efficiency scales volume, mass and inertia uniformly. Each bay receives a CONM2 mass with its own CG and inertia, connected by a six-DOF RBE3. Different fuel states use separate solver decks.";host.append(hint);
    }
    if(key==="fuel_accel_z") {
      const hint=document.createElement("p");hint.className="case-method-note";hint.textContent="Fuel weight: default (0, 0, −1) g acts downward. The physical case scale also multiplies this acceleration (−1g with the default multiplier of 1). Set all accelerations to zero for mass and inertia only. Fuel forces remain fixed in global axes, independently of aerodynamic follower forces.";host.append(hint);
    }
    if (key === "follower_forces") {
      row.classList.add("case-follower-field");
      const status = document.createElement("p"); status.id = "case-follower-status"; status.className = "case-setting-status"; status.setAttribute("role", "status"); host.appendChild(status);
      const hint = document.createElement("p"); hint.className = "case-method-note";
      hint.id = "case-follower-help"; input.setAttribute("aria-describedby", "case-follower-status case-follower-help");
      hint.textContent = "SOL106 rotates forces with the RBE3 station. SOL101 uses their first-order small-rotation linearization. Applied moments keep their global directions; VLM is not recalculated during deformation. Used by the native JFEM solver.";
      host.appendChild(hint);
    }
    if (key === "method") {
      const note = document.createElement("p"); note.className = "case-method-note";
      note.textContent = current.method === "vortex_lattice" ? "Computes loads from these flight conditions using the lifting-surface camber surface. Set the shared resolution in Loads / VLM settings." : "Distributes the prescribed half lifting-surface lift to the RBE3 centers; no aerodynamic solve is needed.";
      host.appendChild(note);
      if (typeof WingFlightConditions !== "undefined") WingFlightConditions.mount({host,
        read: () => effectiveCase(c),
        write: patch => {
          for (const [field, value] of Object.entries(patch)) {
            const global = CASE_FIELDS.find(item => item[0] === field)?.[2];
            if (!global) continue;
            if (c) c[field] = value;
            else { const input = document.getElementById("p-" + global); if (input) input.value = String(value); }
          }
          changed(c ? "loads.cases" : "aero.speed");
        },
      });
    }
  }
  const note = document.createElement("p"); note.id = "case-analysis-note"; note.className = "case-workflow"; host.appendChild(note); updateCaseAnalysisNote();
  refreshLiftTarget();syncCaseLiftBalance();
  if(typeof WingUILayout!=="undefined")WingUILayout.cases(document);
  if(typeof WingEngineThrust!=='undefined' && document.getElementById('p-loads.engine_thrust')) {
    const engines=state.enginesEditor?.readDrafts?.()?.['engines.items']??JSON.parse(document.getElementById('p-engines.items')?.value||'[]');
    WingEngineThrust.mount({host,engines,read:()=>effectiveCase(c).engine_thrust,
      write:rows=>{if(c)c.engine_thrust=rows;else document.getElementById('p-loads.engine_thrust').value=JSON.stringify(rows);changed('loads.engine_thrust');},
      inherited:!!c&&c.engine_thrust===undefined,
      onInherit:c?()=>{delete c.engine_thrust;changed('loads.cases');buildLoadCaseEditor();}:null,
      isLocked:()=>state.parameterLocks?.isLocked(c?'loads.cases':'loads.engine_thrust')||false,
      notice:state.engineThrustNotice||''});
    host.append(note);
  }
}

// Output naming and solver location do not alter the FE model or its loads.
function affectsModel(key,params) {
  if(key.startsWith("movable_surfaces.")) {
    const rows=params?.["movable_structure.surfaces"]??JSON.parse(document.getElementById("p-movable_structure.surfaces")?.value||"[]");
    return rows.some(row=>row.enabled);
  }
  return !key.startsWith("sensitivity.") && !key.startsWith("assessment.") && !["output.title", "output.reference_file", "jfem.repo", "jfem.output_dir",
           "jfem.output_formats", "jfem.timeout_minutes", "materials.allowables", "stringers.euler_fixity_coefficient", "stringers.skin_fixity_coefficient",
           "properties.spar_web_buckling_fixity", "properties.rib_web_buckling_fixity", "properties.spar_cap_euler_fixity", "properties.rib_stiffener_euler_fixity"].includes(key);
}

function readPlanformParams() {
  return readPointEditorParams(WingPlanformView);
}

function readPointEditorParams(editorModule) {
  return readEditorParams(planContextKeys(editorModule));
}

function planContextKeys(module){return [...new Set([...module.PARAM_KEYS,...(typeof WingDimensionedPlanView!=="undefined"?WingDimensionedPlanView.PARAM_KEYS:[]),...(typeof WingSparView!=="undefined"?WingSparView.PARAM_KEYS:[]),"movable_surfaces.items"])];}

function readEditorParams(keys) {
  const params = {...state.values};
  for (const key of keys) {
    const el = document.getElementById("p-" + key);
    if (!el) continue;
    const spec = state.schema.find(item => item.key === key);
    params[key] = JSON_TABLE_KINDS.has(spec?.kind) ? JSON.parse(el.value || "[]") : spec?.kind === "bool" ? el.checked : spec?.kind === "string" || spec?.kind === "choice" ? el.value : el.value.trim() === "" ? NaN : readParameterInput(el,key);
  }
  return params;
}

function refreshSurfaceEditors() {
  if (!state.sparEditor) return;
  state.planformEditor?.refresh();
  state.sparEditor.refresh();
  const data = state.sparEditor.validate();
  state.planformEditor?.setContextError?.(!data.valid && data.error.includes("modeled box") ? data.error : "");
}

function planformPointSignature(value, key = "", params) {
  try {
    const points = typeof value === "string" ? JSON.parse(value) : value || [];
    if (!Array.isArray(points)) return JSON.stringify(points);
    const context = params || readEditorParams([...(typeof WingPlanformView !== "undefined" ? WingPlanformView.PARAM_KEYS : []), "box.front_spar_xc", "box.rear_spar_xc", "box.stringer_angle"]);
    let rows = typeof WingPlanformView !== "undefined" && WingPlanformView.normalizePointRows ?
      WingPlanformView.normalizePointRows(points, key, context) : points;
    // An incoming-angle constraint makes the previous offset a derived value.
    // Julia and JavaScript may differ in its final floating-point bits. Evaluate
    // both source and current rows with this same construction before comparing
    // them, while retaining every independent station, offset and angle exactly.
    if (typeof WingPlanformView !== "undefined" && WingPlanformView.constrainPointRows)
      rows = WingPlanformView.constrainPointRows(rows, key, context);
    return JSON.stringify(rows.map(point => key === "box.rear_spar_points" ?
      [point.eta, point.dxc ?? point.xc, point.stringer_angle === undefined ? 0 : point.stringer_angle,point.incoming_angle_deg??null] :
      [point.eta, point.dxc ?? point.xc,point.incoming_angle_deg??null]).sort((a, b) => a[0] - b[0]));
  } catch (_) { return typeof value === "string" ? value : JSON.stringify(value); }
}

function currentSupportRibs() {
  if(state.importedDeck)return [];
  const generated=state.data?.annotations?.ribs||[];
  const draftRibs=()=>{
    if(typeof WingRibLayout==='undefined')return [];
    const layout=WingRibLayout.physical(readEditorParams(WingRibLayout.PARAM_KEYS));
    return layout.valid?Array.from({length:layout.ribCount},(_,i)=>({index:i+1,eta:layout.at(i+1).eta,preview:true})):[];
  };
  if(!generated.length){try{return draftRibs();}catch(_){return [];}}
  if(state.modelDirty && typeof WingRibLayout!=="undefined") {
    try { const current=readEditorParams(WingRibLayout.PARAM_KEYS),previous=state.data.model_params;
      const ordered=value=>Array.isArray(value)?value.map(ordered):value&&typeof value==="object"?Object.fromEntries(Object.keys(value).sort().map(key=>[key,ordered(value[key])])):value;
      const pointKeys=new Set(["planform.leading_edge_points","planform.trailing_edge_points","box.front_spar_points","box.rear_spar_points"]);
      const signature=(params,key)=>{
        // The point editors expose zero-offset root/tip endpoints even when
        // a legacy deck stores []. Those equivalent controls do not invalidate
        // the physical rib catalog after an unrelated structure edit.
        if(pointKeys.has(key)&&typeof WingPlanformView!=="undefined") {
          const normalized=WingPlanformView.normalizePointRows(params[key]||[],key,params);
          return planformPointSignature(WingPlanformView.endpointRows(normalized,key,params),key,params);
        }
        return JSON.stringify(ordered(params[key]));
      };
      if(WingRibLayout.PARAM_KEYS.some(key=>signature(current,key)!==signature(previous,key)))return draftRibs();
    } catch(_) { return []; }
  }
  return generated;
}

function formSignature(params) {
  if(state.diskResults)return state.diskResults.signature;
  if(state.importedDeck)return WingImportedAnalysis.signature(state.importedDeck);
  return JSON.stringify(state.schema.filter((s) => affectsModel(s.key,params)).map((s) => {
    if(s.kind==='enginethrust') {
      const value=params?params[s.key]||[]:baseCaseValue(s.key)||[];
      return[s.key,typeof WingEngineThrust!=='undefined'?WingEngineThrust.canonical(value):value];
    }
    if(s.kind==="engines") {
      const value=params?params[s.key]||[]:state.enginesEditor?.readDrafts?.()?.[s.key]??JSON.parse(document.getElementById("p-"+s.key)?.value||"[]");
      return[s.key,typeof WingEngines!=="undefined"?WingEngines.canonical(value):value];
    }
    if (["movablestructure","movableattachments","movablesurfaces"].includes(s.kind)) {
      let value=params?params[s.key]||[]:JSON.parse(document.getElementById("p-"+s.key)?.value||"[]");
      // Older Studies omit newly introduced defaults. Compare their effective
      // definition with normalized solver inputs, without changing saved data.
      if(s.kind==="movablestructure"&&typeof WingMovableStructure!=="undefined")
        value=value.map(row=>({...WingMovableStructure.defaults,...row}));
      if(s.kind==="movableattachments"&&typeof WingMovableStructure!=="undefined")
        value=WingMovableStructure.orderAttachments(value.map(row=>({...WingMovableStructure.attachmentDefaults,...row})));
      if(s.kind==="movablesurfaces") {
        const structures=params?.["movable_structure.surfaces"]??JSON.parse(document.getElementById("p-movable_structure.surfaces")?.value||"[]");
        const active=new Map(structures.filter(row=>row.enabled!==false).map(row=>[row.surface,row]));
        value=value.map(row=>({...row,front_spar_start:row.front_spar_start??row.hinge_start,front_spar_end:row.front_spar_end??row.hinge_end,hinge_z_start:row.hinge_z_start??0,hinge_z_end:row.hinge_z_end??0,clearance_inboard_m:row.clearance_inboard_m??0,clearance_outboard_m:row.clearance_outboard_m??0}));
        value=value.filter(row=>active.has(row.name)).map(row=>Object.fromEntries(Object.entries(row).filter(([key])=>
          key!=="color"&&(key!=="deflection"||active.get(row.name).mesh_deflected))));
      }
      return[s.key,value.map(row=>Object.keys(row).sort().map(key=>[key,row[key]]))];
    }
    if (["materials","shellmaterials","barmaterials"].includes(s.kind)) {
      const rows=params ? params[s.key]||[] : state.materialsEditor?.readDrafts()?.[s.key] ?? JSON.parse(document.getElementById("p-"+s.key).value||"[]");
      const canonical=value=>Array.isArray(value)?value.map(canonical):value&&typeof value==="object"?Object.fromEntries(Object.keys(value).sort().map(key=>[key,canonical(value[key])])):value;
      return [s.key,canonical([...rows].sort((a,b)=>String(a.component??a.id).localeCompare(String(b.component??b.id))))];
    }
    if(["panelproperties","componentproperties"].includes(s.kind)){
      const value=params?params[s.key]||[]:JSON.parse(document.getElementById("p-"+s.key).value||"[]");
      const rows=typeof value==="string"?JSON.parse(value):value;
      const canonical=v=>Array.isArray(v)?v.map(canonical):v&&typeof v==="object"?Object.fromEntries(Object.keys(v).sort().map(key=>[key,canonical(v[key])])):v;
      return[s.key,canonical([...rows].sort((a,b)=>a.key.localeCompare(b.key)))];
    }
    if(["ribproperties","sparproperties"].includes(s.kind)) {
      const draft=Object.assign({},...(state.componentEditors||[]).map(editor=>editor.readDrafts()));
      const rows=params ? params[s.key]||[] : draft[s.key]??JSON.parse(document.getElementById("p-"+s.key).value||"[]");
      const order=s.kind==="ribproperties"?"rib":"bay";
      return[s.key,[...rows].sort((a,b)=>a[order]-b[order]).map(row=>Object.keys(row).sort().map(key=>[key,row[key]]))];
    }
    if(s.kind === "supportsets") {
      const rows=params ? params[s.key] || [] : state.supportEditor?.readDrafts?.()?.[s.key] ?? JSON.parse(document.getElementById("p-"+s.key).value || "[]");
      return[s.key,rows.map(row=>[row.rib,row.target,String(row.dofs)])];
    }
    if(s.kind === "airfoilstations" || s.kind === "loftstations") {
      const editor=s.kind === "loftstations" ? state.loftEditor : state.airfoilEditor;
      const rows=params ? params[s.key] || [] : editor?.readDrafts?.()?.[s.key] ?? JSON.parse(document.getElementById("p-"+s.key).value || "[]");
      const canonical=value=>Array.isArray(value)?value.map(canonical):value && typeof value === "object" ? Object.fromEntries(Object.keys(value).sort().map(key=>[key,canonical(value[key])])) : value;
      return[s.key,canonical([...rows].sort((a,b)=>a.eta-b.eta))];
    }
    if (s.kind === "planformpoints") {
      const editor=s.key.startsWith("box.") ? state.sparEditor : state.planformEditor;
      const value=params ? params[s.key] : editor?.readDrafts?.()?.[s.key] ?? document.getElementById("p-"+s.key).value;
      return[s.key,planformPointSignature(value,s.key,params)];
    }
    if (["masterribs","riborientations"].includes(s.kind)) {
      const editor=s.kind==="masterribs" ? state.ribEditor : state.leadingEdgeRibEditor;
      const drafts=!params && editor?.readDrafts?.();
      const value=params ? params[s.key] || [] : drafts?.[s.key] ?? JSON.parse(document.getElementById("p-"+s.key).value || "[]");
      const order=s.kind==="masterribs" ? "eta" : "rib";
      // A linked rear ETA is solved from the point identity and direction;
      // tiny JS/Julia intersection rounding is not a new model definition.
      const canonical=v=>v&&typeof v==='object'?Object.fromEntries(Object.keys(v).sort().map(k=>[k,canonical(v[k])])):v;
      return [s.key,Array.isArray(value) ? [...value].sort((a,b)=>a[order]-b[order]).map(row=>Object.keys(row).sort().map(key=>[key,key==='eta'&&row.spar_link?'linked':canonical(row[key])])) : value];
    }
    if (s.kind === "loadcases") {
      const cases = params ? params[s.key] || [] : state.loadCases;
      return [s.key, cases.map((raw, index) => {
        const id = Number(raw.id === undefined ? index + 2 : raw.id);
        const row = { ...raw, id, label: String(raw.label === undefined ? "Load case " + id : raw.label).trim(), enabled: raw.enabled === undefined ? true : raw.enabled };
        if(typeof WingEngineThrust!=='undefined')row.engine_thrust=WingEngineThrust.canonical(raw.engine_thrust??(params?params['loads.engine_thrust']:baseCaseValue('loads.engine_thrust'))??[]);
        for (const key of ["lift_total", "aircraft_mass", "maneuver_factor", "load_factor", "torque_y", "speed", "density", "alpha", "fuel_percent", "fuel_accel_x", "fuel_accel_y", "fuel_accel_z"])
          if (row[key] !== undefined) row[key] = Number(row[key]);
        return Object.keys(row).sort().map((key) => [key, row[key]]);
      })];
    }
    if(s.kind==='stringerangles')return[s.key,params?params[s.key]||[]:JSON.parse(document.getElementById('p-'+s.key).value||'[]')];
    if (params) return [s.key, String(params[s.key])];
    const el = document.getElementById("p-" + s.key);
    const value = s.kind === "bool" ? el.checked : el.value.trim();
    const number = (s.kind === "float" || s.kind === "int") && value !== "" ? (globalThis.WingNumericInputs?.value(el)??Number(value)) : NaN;
    return [s.key, String(Number.isFinite(number) ? readParameterInput(el,s.key) : value)];
  }));
}

function syncLeadingEdgeOrientation() {
  const method = document.getElementById("p-leading_edge.rib_orientation");
  const row = document.getElementById("row-leading_edge.rib_angle");
  if (row) row.hidden = !method || method.value === "flight_direction";
  if (!method || !row) return;
  let note = document.getElementById("leading-edge-orientation-note");
  if (!note) { note=document.createElement("p"); note.id="leading-edge-orientation-note"; note.className="pick-note"; row.after(note); }
  note.textContent = method.value === "rear_spar_angle" ?
    "Angle in plan view, measured from the local rear-spar segment at the rear datum of each rib, from its outboard direction toward the nose. At a spar kink, choose the inboard or outboard segment. 90° is perpendicular. Rib and bay numbers follow Structure > Ribs. Individual overrides take precedence. A direction that misses the aerodynamic surface falls back to flight direction and is marked red." :
    method.value === "front_spar_angle" ?
    "Angle in plan view, measured from the local front-spar segment at each rib attachment, from its outboard direction toward the nose. At a spar kink, choose the inboard or outboard segment. 90° is perpendicular. Rib and bay numbers follow Structure > Ribs. Individual overrides take precedence. A direction that misses the aerodynamic surface falls back to flight direction and is marked red." :
    "Line of flight extends forward from each main rib?s front-spar section. Individual rib overrides take precedence.";
  method.setAttribute("aria-describedby",note.id);
}

function syncStringerModelControls() {
  const model=document.getElementById("p-stringers.model"),shell=model?.value==="shell",orientation=document.getElementById("p-stringers.orientation");
  for(const key of ["stringers.shell_offsets","mesh.elements_stringer_height"]) {const row=document.getElementById("row-"+key);if(row)row.hidden=!shell;}
  const orientationRow=document.getElementById("row-stringers.orientation");if(orientationRow)orientationRow.hidden=false;
  for(const key of ["stringers.axis_cid","stringers.axis"]) {const row=document.getElementById("row-"+key);if(row)row.hidden=orientation?.value!=="coordinate_axis";}
  const width=document.getElementById("p-properties.stringer_flange_width"),flange=document.getElementById("row-properties.stringer_flange_thickness");
  if(width)width.min="0";
  if(flange)flange.hidden=width?.value.trim()!==""&&Number(width.value)===0;
  document.getElementById("group-beam-sections")?.dispatchEvent(new Event("stringer-model-change"));
  const host=document.getElementById("group-stringer-layout");if(!host||!model)return;
  let note=document.getElementById("stringer-model-note");if(!note){note=document.createElement("p");note.id="stringer-model-note";note.className="group-note";host.append(note);}
  note.textContent=shell?"Each attached flange replaces the skin within its footprint: combined thickness = the thinnest adjacent skin + the added flange thickness. Composite layers or different materials are combined in a PCOMP. Enable inward flange offsets to retain the original skin outer face while adding the flange inside the box. A zero flange width creates blades only. Mesh → Elements through stringer blade height sets the web subdivisions. Blade direction follows the inward surface normal or the selected coordinate axis (0 = global BASIC). An axis tangent to the skin is rejected. Changing dimensions or orientation requires regenerating the mesh.":"Beam stringers use PBARL T for a positive flange width, or rectangular PBARL BAR for a zero-width flange. A blade keeps its full height and web thickness: no flange or extra material is added. Its centroid is offset inward by half its height. The web direction follows the normal or selected coordinate axis. Dimensions and the inactive flange thickness are retained when switching between shells and beams. Set cross-section dimensions in Properties → Stringers. Rectangular blades support axial stress and Euler/free-web checks, plus a conservative rectangular-section equivalent-stress envelope when complete force recovery and supported section/loading provenance are available.";
}

// This status describes the entire requested analysis, not just the selected
// case. A partial SOL106 checkpoint remains viewable but never reports green.
function analysisValidity() {
  const invalid = reason => ({current:false,reason});
  if(state.diskResults)return {current:!!state.resultCases?.size,reason:"Stored .jfem results are displayed with their archived mesh. Solver input and convergence history are not embedded in this format."};
  if (state.polling || state.solverStarting) return invalid("Analysis is running; waiting for matching completed results.");
  if (state.modelDirty || resultsHavePendingDrafts() || !state.importedDeck&&document.querySelector?.(".planform-input-method.invalid")) return invalid("The model definition has changed or is incomplete. Run JFEM for matching results.");
  if (!state.resultCases?.size) return invalid("No analysis results are available. Run JFEM for this model.");
  if (!state.modelSignature || state.jobSignature !== state.modelSignature) return invalid("Existing results do not match the current model definition. Run JFEM again.");
  const solution = state.importedDeck ? WingImportedAnalysis.solution(state.importedDeck) : document.getElementById("p-output.solution")?.value || state.values["output.solution"] || "101";
  const cases = state.importedDeck ? WingImportedAnalysis.cases(state.importedDeck) :
    String(solution) === "103" && state.resultCases.size<=1 ? [{id:1}] : (state.data?.load_cases?.length ? state.data.load_cases.filter(c => c.enabled !== false) : [{id:1}]);
  for (const c of cases) {
    const record = state.resultCases.get(Number(c.id));
    const variants = String(solution) === "106" && !state.importedDeck ? [record?.variants?.get("sol101"),record?.variants?.get("sol106")] : [record];
    if (variants.some(r => !r || r.available === false || !r.matches || r.signature&&r.signature!==state.modelSignature || (!r.static && !r.modes?.length && !r.compactBuckling)))
      return invalid("Matching results are missing for one or more load cases or analyses. Run JFEM again.");
    if (variants.some(r => r.historical))
      return invalid("Historical results retain an earlier structural-property, aerodynamic or load formulation. Run JFEM again for the current formulation.");
    if (variants.some(r => /failed|cancelled|canceled|timeout|stopped/i.test(r.status || "") || r.convergence &&
      (r.convergence.partial || r.convergence.converged !== true || r.convergence.full_load !== true)))
      return invalid("An analysis is incomplete or did not converge at full load. Available converged states can still be inspected.");
  }
  return {current:true,reason:"Completed results match the current model and all requested load cases."};
}

function sensitivityResultsAvailable() {
  return Number(state.sensitivityResult?.case_id ?? state.sensitivityResult?.request?.case_id ?? 1)===Number(state.activeCase)&&
    !!state.sensitivityResult?.rows?.some(row=>Number.isFinite(row.derivative)&&!['failed','unavailable','error'].includes(String(row.status||'').toLowerCase()));
}

function physicalResultsAvailable() {
  const usable=result=>!!result&&result.available!==false&&!!(result.static||result.modes?.length||result.contours?.length||result.compactBuckling);
  if(usable(state.results))return true;
  const result=state.resultCases?.get(Number(state.activeCase));
  if(usable(result))return true;
  for(const variant of result?.variants?.values()||[])if(usable(variant))return true;
  return false;
}

function resultsHavePendingDrafts(){return !!(state.panelTables?.hasDrafts?.()||state.rfPropertyDrafts||state.pendingMinimumGaugeKeys?.size||state.pendingMaterialMinimums?.size);}
function assertReserveFactorDraftFinished(){if(state.rfPropertyDrafts)throw Error('Apply or cancel the reserve-factor property edit before saving or running the model.');}

function sensitivityResultValidity() {
  const result=state.sensitivityResult;
  const current=sensitivityResultsAvailable()&&!state.sensitivityBusy&&!state.modelDirty&&!resultsHavePendingDrafts()&&
    (state.importedDeck||!document.querySelector?.(".planform-input-method.invalid"))&&
    state.sensitivityMeta?.signature===state.modelSignature&&state.sensitivityMeta?.compatibility?.is_current===true&&
    (state.sensitivityMeta?.meshIdentity===undefined||state.sensitivityMeta.meshIdentity===state.meshIdentity)&&
    state.sensitivity?.isSetupCurrent?.()!==false&&
    result.status!=="partial"&&result.status!=="baseline_only"&&
    !["failed","cancelled","canceled"].includes(state.sensitivityMeta?.terminalState||result.status)&&
    (!Array.isArray(result.request?.variables)||result.rows.length===result.request.variables.length)&&
    result.rows.every(row=>row.status!=="failed"&&Number.isFinite(row.derivative));
  return {current,reason:current?"Completed sensitivity results match this model."+(result.baseline_analysis?.available?" The original solved baseline is available in FE Results.":""):
    state.sensitivity?.isSetupCurrent?.()===false?"Sensitivity setup changed. Retained values describe the recorded response and properties; the physical FE baseline is still available.":
    sensitivityResultsAvailable()?"Retained sensitivity results belong to an earlier or incomplete analysis. Their table remains available; stale values cannot be mapped onto the current model.":"Run Analysis / Sensitivity to enable Sensitivity results."};
}

function refreshSensitivityDisplayButtons() {
  const kind=state.sensitivityMap?.contour?.kind;
  for(const [id,active] of [["sensitivity-field",kind==="sensitivity_field"],["sensitivity-visualize",!!kind&&kind!=="sensitivity_field"],
    ["sensitivity-map-show",!!kind&&(document.getElementById("sensitivity-map-mode")?.value==="field"?kind==="sensitivity_field":kind!=="sensitivity_field")]]) {
    const button=document.getElementById(id);if(!button)continue;
    button.dataset.sensitivityDisplay=active?"active":"ready";
    button.setAttribute("aria-pressed",String(active));
  }
}

function updateAnalysisValidity() {
  refreshDeckMetadata();
  if(resultsHavePendingDrafts()&&state.sensitivityMap)clearSensitivityMap();
  const status = analysisValidity(),sensitivity=sensitivityResultValidity();
  const feAvailable=physicalResultsAvailable(),sensitivityAvailable=sensitivityResultsAvailable();
  const rfContext=typeof WingStressReportData!=='undefined'?stressReportContext({regions:false}):null;
  const stressCases=rfContext?WingStressReportData.caseList(rfContext):null;
  if(rfContext)syncRFControls(rfContext,stressCases);
  const retainedStress=state.stressReport?.report,retainedAvailable=retainedStress?.source?.studyEpoch===state.studyEpoch&&retainedStress?.includedCases?.length>0;
  const stressAvailable=!!(stressCases?.included.length||stressCases?.excluded.some(c=>c.relevant)||retainedAvailable);
  const anyCurrent=status.current||sensitivity.current||!!stressCases?.complete;
  const combined={current:anyCurrent,reason:!feAvailable&&!sensitivityAvailable&&!stressAvailable?"No FE or sensitivity results are available for case "+state.activeCase+". Select a solved case or run an analysis.":status.current?status.reason:sensitivity.current?sensitivity.reason:stressCases?.complete?"Current SOL101/SOL106 cases are available in Stress Report.":status.reason};
  const selected=state.results;
  const feCurrent=!!selected&&!state.modelDirty&&!resultsHavePendingDrafts()&&selected.matches&&selected.available!==false&&!selected.historical&&
    !/failed|cancelled|canceled|timeout|stopped/i.test(selected.status||"")&&
    (!selected.convergence||selected.convergence.converged===true&&selected.convergence.full_load===true&&!selected.convergence.partial)&&
    (!selected.signature||selected.signature===state.modelSignature)&&!!(selected.static||selected.modes?.length||selected.compactBuckling);
  const feStatus={current:status.current||feCurrent,reason:feCurrent?"The selected physical solution matches this model. "+(status.current?status.reason:"Other cases or the requested analysis may still need Run in JFEM."):status.reason};
  for (const id of ["tab-resultsmenu","tab-results","tab-sensitivityresults","tab-stressreport","btn-jfem"]) {
    const el = document.getElementById(id); if (!el) continue;
    const shown=id==="btn-jfem"?status:id==="tab-stressreport"?{current:!!stressCases?.complete,reason:"Property stress envelopes and reserve factors across SOL101/SOL106 cases. Coverage is shown in the report."}:id==="tab-sensitivityresults"?sensitivity:id==="tab-results"?feStatus:combined;
    const available=id==="tab-stressreport"?stressAvailable:id==="tab-sensitivityresults"?sensitivityAvailable:id==="tab-resultsmenu"?feAvailable||sensitivityAvailable||stressAvailable:feAvailable;
    el.setAttribute("data-analysis-current",String(available&&shown.current));
    el.setAttribute("data-analysis-state",!available?"empty":shown.current?"current":"stale");
    el.title = (id === "btn-jfem" ? "Run the selected analysis for every enabled load case. " : "") + (!available?"No "+(id==="tab-sensitivityresults"?"sensitivity ":id==="tab-results"?"FE ":"")+"results are available for case "+state.activeCase+".":shown.reason);
    el.setAttribute("aria-label",(id === "btn-jfem" ? "Run in JFEM" : id==="tab-stressreport"?"Stress Report":id==="tab-results"?"FE Results":id==="tab-sensitivityresults"?"Sensitivity results":"Results") + (!available?" — no results available":shown.current ? " — results current" : " — analysis required"));
  }
  const sensitivityTab=document.getElementById("tab-sensitivityresults");
  if(sensitivityTab){sensitivityTab.disabled=!sensitivityResultsAvailable();sensitivityTab.setAttribute("aria-disabled",String(sensitivityTab.disabled));}
  const stressTab=document.getElementById('tab-stressreport');
  if(stressTab){stressTab.disabled=!stressAvailable;stressTab.setAttribute('aria-disabled',String(!stressAvailable));}
  const note = document.getElementById("analysis-validity");
  if (note) { note.textContent = status.reason; note.setAttribute("data-analysis-current",String(status.current));note.setAttribute("data-analysis-state",!feAvailable?"empty":status.current?"current":"stale"); }
  const warning=document.getElementById("fe-results-validity");
  if(warning){
    const stale=!!selected&&(state.modelDirty||resultsHavePendingDrafts()||selected.signature&&selected.signature!==state.modelSignature||!selected.matches||selected.historical);
    warning.hidden=!stale;
    warning.textContent=stale?(selected.historical?"Historical baseline: the saved load convention differs from the current model. ":"The model has changed since this analysis. ")+
      (selected.matches?"Showing the retained solution on its matching mesh; these values are not results for the edited definition.":"Mesh coordinates or connectivity differ. Retained summaries and reports remain available; deformation and contours are disabled."):"";
  }
  syncResultsViewportWarning();
  const empty=document.querySelector?.("#panel-results .results-empty");if(empty)empty.hidden=!!selected;
  refreshSensitivityDisplayButtons();
  state.propertyDisplay?.refresh();
  if(state.propertyDisplay?.enabled)updateViewportLegends();
  syncMaterialAssessmentNote();
  if(!state.rfSizingPending&&!state.meshRequestInFlight&&!state.buildingScene)state.stressReport?.syncValidity({studyEpoch:state.studyEpoch,cases:state.resultCases,meshIdentity:state.meshIdentity,signature:state.rfSectionUpdate?.signature||state.modelSignature,modelDirty:state.modelDirty,pendingDrafts:resultsHavePendingDrafts(),running:state.polling||state.solverStarting});
  if(state.rfSectionsPending&&!resultsHavePendingDrafts()){
    state.rfSectionsPending=false;queueMicrotask(requestSizingSections);
  }
  syncManualMeshAction();
  return status;
}

function setModelDirty(dirty) {
  state.modelDirty = dirty;
  syncCaseLiftBalance();
  if (dirty && state.sensitivityMap) clearSensitivityMap();
  refreshSensitivityMapCard();
  if(!state.rfSizingPending){
  state.ribEditor?.refresh();
  state.stringerLayout?.refresh();
  state.leadingEdgeRibEditor?.refresh();
  state.planView?.refresh();
  state.fuelTankView?.refresh();
  state.movableEditor?.refresh();
  syncLeadingEdgeFallbackNotice();
  }
  updateAnalysisValidity();
  if(!state.rfSizingPending){
  if (typeof refreshWeights === "function") refreshWeights();
  refreshFuelMassProperties();
  refreshLoadPlots();
  state.sensitivity?.refreshContext();
  if(workspaceUI.activeTab==="optimization")state.optimization?.refresh();
  }
  const btn = document.getElementById("btn-create");
  btn.classList.toggle("stale", dirty);
  btn.title = dirty ? "Parameters changed. Create FEM to rebuild the model." : "Create the finite element model";
  btn.setAttribute("aria-label", dirty ? "Create FEM — parameters changed" : "Create FEM");
  syncManualMeshAction();
}

function syncLeadingEdgeFallbackNotice() {
  const note=document.getElementById("leading-edge-fallback-note");if(!note)return;
  const ribs=(state.data?.leading_edge?.ribs || []).filter(r=>r.fallback);
  note.hidden=!ribs.length;
  note.textContent=ribs.length ? "Displayed FEM: leading-edge rib"+(ribs.length>1?"s ":" ")+ribs.map(r=>r.rib).join(", ")+" use flight direction because the requested direction missed the aerodynamic surface. Marked red in geometry and outlined red in results."+(state.modelDirty?" Recreate FEM to check the edited definition.":"") : "";
  note.title=ribs.map(r=>"Rib "+r.rib+": "+r.reason).join("\n");
}

function applyMinimumGaugeUpdate(update){
  for(const[patchKey,rows]of Object.entries(update.patches)){
    const input=document.getElementById('p-'+patchKey);if(input)input.value=JSON.stringify(rows);
  }
  if(update.changes.length){
    for(const editor of state.componentEditors||[])editor.syncFromCanonical?.();
    if(update.patches['materials.shells'])state.materialsEditor?.syncMinimumGauges?.();
    log('Raised '+update.changes.length+' local property dimensions to the edited minimum gauge. Larger overrides were preserved.','good');
  }
}
function commitMinimumGaugeEdit(key){
  if(!globalThis.WingMinimumGaugeInputs?.isMinimumKey(key)||state.importedDeck||state.parameterLocks?.isLocked(key))return;
  state.pendingMinimumGaugeKeys?.delete(key);
  applyMinimumGaugeUpdate(WingMinimumGaugeInputs.reconcileMinimumEdit(readEditorParams([key,'materials.shells','properties.panels','properties.ribs','properties.spar_bays','properties.components']),key));
}
function commitMaterialMinimumEdit(component){
  if(!globalThis.WingMinimumGaugeInputs||state.importedDeck||state.parameterLocks?.isLocked('materials.shells'))return false;
  const key=WingMinimumGaugeInputs.shellMinimumKey(component);if(!key)return false;
  const parameters={...readEditorParams([key,'materials.shells','properties.panels','properties.ribs','properties.spar_bays','properties.components']),...state.materialsEditor?.readDrafts()};
  const update=WingMinimumGaugeInputs.reconcileMaterialMinimumEdit(parameters,component);
  if(!update.patches['materials.shells'])return false;
  applyMinimumGaugeUpdate(update);state.pendingMaterialMinimums?.delete(component);return true;
}
function parameterEdited(key,{minimumDraft=false,minimumComponent=null}={}) {
  if(key.startsWith("assessment.")){
    const input=document.getElementById("p-"+key),value=input?.value.trim()?Number(input.value):NaN;
    const valid=Number.isFinite(value)&&value>0;
    document.getElementById("row-"+key)?.classList.toggle("invalid",!valid);
    if(valid)state.values[key]=value;
    if(key==='assessment.strength_safety_factor'&&state.results)refreshResultBasis();
    state.rfInspectionCache=null;
    markStudyModified();refreshMaterialAssessmentControls();syncAnalysisControls();
    const compactHost=document.getElementById("buckling-compact-results");
    if(compactHost&&typeof WingBucklingOutputs!=="undefined")WingBucklingOutputs.render(compactHost,state.results,{format:value=>eng(value,6),assessmentPolicy:readAssessmentPolicy()});
    return;
  }
  if(/^(planform|airfoil|loft|movable_surfaces|engines)\./.test(key))state.aerodynamicStudy?.sync();
  if(state.importedDeck && key==="jfem.timeout_minutes") {
    const input=document.getElementById("p-"+key);
    if(!input?.checkValidity()||input.value.trim()==="")return;
    state.values[key]=Number(input.value);
  }
  if(state.importedDeck && !["sensitivity.settings","jfem.timeout_minutes"].includes(key))return;
  if (state.parameterLocks?.guard(key)) return;
  // Capture the solved sections before the first sizing draft. A committed
  // minimum can also raise several smaller local overrides atomically.
  if(!state.stressReport&&!state.modelDirty&&state.resultCases?.size&&isSizingPropertyKey(key))refreshStressReport(true,{primeOnly:true});
  if(minimumDraft){
    if(minimumComponent)(state.pendingMaterialMinimums??=new Set()).add(minimumComponent);
    else (state.pendingMinimumGaugeKeys??=new Set()).add(key);
    // This draft was deliberately not evaluated. Its later commit must not
    // be deduplicated against the last completed section update.
    state.lastEditedSignature=null;
    state.rfSizingPending=!!state.resultCases?.size;
    state.rfSectionGeneration=(state.rfSectionGeneration||0)+1;
    if(state.rfSectionActivity)activity()?.end(state.rfSectionActivity);state.rfSectionActivity=null;
    markStudyModified();setModelDirty(true);state.autoMeshPending=false;cancelAutoMeshTimer();
    meshStatus('Finish editing the minimum gauge to update local properties and reserve factors.','pending');
    return;
  }
  if(/^(planform|airfoil|loft|movable_surfaces)\./.test(key)) {ensureGeometryPreview();state.geometryPreview?.request(key.startsWith('loft.')||key==='planform.twist_tip'||key==='planform.twist_axis_xc'?0:180);}
  if (key === "leading_edge.enabled") syncLeadingEdgePropertiesTab();
  if (key.startsWith("stringers.")||key==="properties.stringer_flange_width") syncStringerModelControls();
  if(key.startsWith("airfoil."))state.airfoilEditor?.refresh?.();
  if(key.startsWith("loft.")||key==="planform.twist_tip")state.loftEditor?.refresh?.();
  markStudyModified();
  if(["stringers.euler_fixity_coefficient","stringers.skin_fixity_coefficient","properties.spar_web_buckling_fixity","properties.rib_web_buckling_fixity","properties.spar_cap_euler_fixity","properties.rib_stiffener_euler_fixity"].includes(key)){
    refreshStressReport();syncRFControls();
    return;
  }
  if(workspaceUI.activeTab==="material"&&(key.startsWith("material.")||key==="materials.library"))refreshMaterialAllowableEditor();
  if (/^(planform|airfoil|loft|box|ribs|leading_edge)\./.test(key)) state.movableEditor?.refresh();
  if(key.startsWith("movable_surfaces.")||key.startsWith("materials.")) state.movableStructureEditor?.refresh();
  if (!affectsModel(key)) {if(key.startsWith("movable_surfaces.")){refreshSurfaceEditors();state.ribEditor?.refresh();state.leadingEdgeRibEditor?.refresh();state.stringerLayout?.refresh();state.planView?.refresh();state.fuelTankView?.refresh();}return;}
  const signature = formSignature(), wasDirty = state.modelDirty;
  const sizingEdit=!!state.resultCases?.size&&isSizingPropertyKey(key);
  // A later blur can repeat the input event after the estimate has finished.
  // Leave the completed field alone when the definition hasn't changed.
  if(!wasDirty||signature!==state.lastEditedSignature){
    state.rfSizingPending=sizingEdit&&signature!==state.modelSignature;
    if(!state.rfSizingPending){
      state.rfSectionGeneration=(state.rfSectionGeneration||0)+1;
      state.rfSectionsPending=false;
      state.rfSectionUpdate=null;
    }
  }
  // Never show paths from the previous generated mesh as the current preview.
  state.modelDirty = !state.data || signature !== state.modelSignature;
  if(key==='engines.items'||state.enginePreview)refreshEnginePreview(signature);
  if (/^(planform|airfoil|loft|box|ribs|leading_edge|mesh|engines)\./.test(key)) state.enginesEditor?.refresh();
  if(key==='engines.items')buildLoadCaseEditor();
  if (!sizingEdit&&/^(planform|box|ribs|stringers|leading_edge|mesh|properties|movable_surfaces)\./.test(key)) state.stringerLayout?.refresh();
  state.panelTables?.refresh();
  if (key === "leading_edge.rib_orientation") syncLeadingEdgeOrientation();
  if (/^(planform|airfoil|loft|box|ribs|leading_edge|movable_surfaces)\./.test(key)) {state.ribEditor?.refresh();state.leadingEdgeRibEditor?.refresh();}
  if (key.startsWith("planform.")) state.planformInputs?.refresh();
  if (/^(airfoil|planform)\./.test(key)) state.loftEditor?.refresh();
  if (/^(planform|airfoil|loft|box|ribs|leading_edge|movable_surfaces)\./.test(key)) refreshSurfaceEditors();
  if (/^(planform|box|ribs|leading_edge)\./.test(key)) state.leadingEdgeGaps?.refresh();
  if (/^(planform|airfoil|loft|box|ribs|fuel|leading_edge|movable_surfaces)\./.test(key)) state.planView?.refresh();
  if (/^(planform|airfoil|loft|box|ribs|fuel|leading_edge|movable_surfaces)\./.test(key)) state.fuelTankView?.refresh();
  if (state.data && signature === state.modelSignature) {
    state.lastEditedSignature = signature;
    state.autoMeshPending = false;
    cancelAutoMeshTimer();
    setModelDirty(false);
    meshStatus(state.polling ? "JFEM is running" : "Model is up to date", state.polling ? "running" : "current");
    return;
  }
  // Number fields emit input while typing and change again on blur. The
  // second event must neither repeat a completed mesh nor reset its debounce.
  if (wasDirty && signature === state.lastEditedSignature) return;
  state.lastEditedSignature = signature;
  setModelDirty(true);
  if (state.results) log("Parameters changed; the previous results are retained and marked out of date.", "warn");
  const airfoilSelection = typeof WingAirfoils !== "undefined" ? WingAirfoils.selectionMessage?.(document) : "";
  if (airfoilSelection) {
    state.autoMeshPending = false; cancelAutoMeshTimer();
    meshStatus(airfoilSelection, "pending");
    const errorPanel = document.getElementById("model-error"); if (errorPanel) errorPanel.hidden = true;
    return;
  }
  const loftError=typeof WingLoft !== "undefined" ? WingLoft.validationMessage?.(document) : "";
  if(loftError){state.autoMeshPending=false;cancelAutoMeshTimer();meshStatus(loftError,"pending");return;}
  if(state.resultCases?.size&&isSizingPropertyKey(key)){
    state.autoMeshPending=false;cancelAutoMeshTimer();
    requestSizingSections();
    return;
  }
  if(state.enginePreview){
    state.autoMeshPending=false;cancelAutoMeshTimer();
    meshStatus(state.enginePreview.message||'Engine preview on existing wing. Create FEM or run to update loads and masses.',state.enginePreview.message?'pending':'stale');
    return;
  }
  requestAutoMesh();
}

function refreshEnginePreview(signature) {
  state.enginePreview?.dispose?.();state.enginePreview=null;
  if(state.importedDeck||state.diskResults||!state.data?.engine_structure?.mount_ribs||!state.baseline||
      !WingEngines.engineEditOnly(state.modelSignature,signature))return;
  const selected=state.elements.get(state.selectedElement);
  if(selected?.group?.name?.startsWith('ENGINE_')||state.data.engine_structure.engines.some(row=>row.beam_nodes.includes(state.selectedNode)))clearInspection();
  try{
    state.enginePreview=WingEngines.renderPreview(BABYLON,state,state.enginesEditor.readDrafts()['engines.items'],markerRadius());
  }catch(error){
    state.enginePreview={message:'Waiting for valid engine inputs. '+error.message};
  }
}

const AUTO_MESH_DELAY_MS = 500;

function meshStatus(message, kind = "") {
  const el = document.getElementById("mesh-status");
  if (!el) return;
  el.textContent = message;
  el.title = message;
  el.setAttribute("data-state", kind);
  const errorPanel = document.getElementById("model-error"), errorText = document.getElementById("model-error-text");
  const reviewButton=document.getElementById("model-error-review");if(reviewButton)reviewButton.hidden=true;
  if (errorPanel && errorText) {
    if (["error", "invalid"].includes(kind)) {
      document.getElementById("model-error-title").textContent="Model update failed";errorPanel.dataset.kind="model";
      errorText.textContent = message; errorPanel.hidden = false;
      el.textContent = "Cannot update model · see full error below";
    } else if (["current", "building", "running"].includes(kind)) errorPanel.hidden = true;
  }
}

document.getElementById("model-error-close").onclick=()=>{
  document.getElementById("model-error").hidden=true;
  activity()?.dismiss?.();
};

function showMeshQualityProblem(problem) {
  const retained = state.data
    ? "The previous mesh is still displayed. It has not been updated to these inputs; correct the geometry and create the FEM again before solving."
    : "No FEM was created. Correct the geometry and create the FEM again before solving.";
  meshStatus((problem.message || problem.error || "The requested mesh has unacceptable elements.") + "\n\n" + retained, "invalid");
  document.getElementById("model-error-title").textContent = "Mesh quality needs attention";
  document.getElementById("model-error").dataset.kind = "mesh-quality";
  document.getElementById("mesh-status").textContent = "Mesh quality blocked · revise geometry";
  setModelDirty(true);
}

let meshQualityReview;
function updateMeshQualityReview(data) {
  if(typeof WingMeshQualityReview==="undefined")return;
  if(!meshQualityReview)meshQualityReview=WingMeshQualityReview.connect({
    document,isStale:()=>state.modelDirty,
    onLocate:point=>{
      const key=point.key||"";
      const tab=point.kind==="review_movable_rib_bay"?"movablestructure":point.kind==="review_rib_bay"?"ribs":point.kind==="review_refinement"?"mesh":key.startsWith("box.")?"box":key.startsWith("loft.")?"loft":"planform";
      activateWorkspaceTab(tab);
      if(point.surface){
        const picker=document.getElementById("movable-structure-edit");
        const option=[...(picker?.options||[])].find(item=>item.textContent===point.surface||item.textContent===point.surface+" (disabled)");
        if(option){picker.value=option.value;picker.dispatchEvent(new Event("change",{bubbles:true}));picker.focus();}
      }
      const input=[...document.querySelectorAll("input[aria-label]")].find(el=>el.getAttribute("aria-label")===point.label+" eta");
      const target=input||document.getElementById("p-"+key)?.closest("fieldset");
      target?.scrollIntoView({block:"center",behavior:"smooth"});input?.focus({preventScroll:true});
    }
  });
  meshQualityReview.update(data);
}

function logMeshQuality(data) {
  const quality=data?.mesh_quality;
  if(quality?.warning_element_count)log("Mesh generated with "+quality.warning_element_count+" element-shape warnings in "+quality.warning_region_count+" regions. Use Review mesh for locations and suggested edits. Geometry has not been moved.","warn");
}

function offerPanelOverrideReview(conflict, signature) {
  const button=document.getElementById("model-error-review"),epoch=state.studyEpoch;
  if(!button||typeof WingPanelOverrideReview==="undefined")return;
  button.hidden=false;
  button.onclick=()=>WingPanelOverrideReview.open(conflict,{
    isCurrent:()=>state.studyEpoch===epoch&&formSignature()===signature&&!state.meshRequestInFlight&&!state.workspaceBusy,
    onApply:rows=>{
      document.getElementById("p-properties.panels").value=JSON.stringify(rows);
      parameterEdited("properties.panels");
      return createFEM({preserveView:true});
    }
  }).catch(error=>log("Panel assignment review: "+error.message,"err"));
}

function showOperationError(title,message) {
  const reviewButton=document.getElementById("model-error-review");if(reviewButton)reviewButton.hidden=true;
  const panel=document.getElementById("model-error");panel.dataset.kind="operation";document.getElementById("model-error-title").textContent=title;
  document.getElementById("model-error-text").textContent=message;panel.hidden=false;
  activity()?.announce(title,{state:"error",detail:message});
}

function readSurfacePreviewParams(module) {
  const values = readPointEditorParams(module);
  // Keep embedded images and unrelated model state out of live geometry messages.
  const keys=planContextKeys(module),params = Object.fromEntries(keys.map(key => [key, values[key]]));
  for (const [editor, api] of [[state.planformEditor, typeof WingPlanformView !== "undefined" && WingPlanformView], [state.sparEditor, typeof WingSparView !== "undefined" && WingSparView]]) {
    const drafts = editor?.readDrafts();
    if (drafts) for (const key of api.POINT_KEYS) params[key] = drafts[key];
  }
  for (const [editor,key] of [[state.ribEditor,"ribs.masters"],[state.leadingEdgeRibEditor,"leading_edge.rib_orientations"]]) {
    const drafts=editor?.readDrafts(); if(drafts && keys.includes(key)) params[key]=drafts[key];
  }
  params._rib_geometry=state.modelDirty ? null : state.data?.rib_layout || null;
  return params;
}

function installDimensionedPlanView() {
  if (typeof WingPlanViewWindow === "undefined") return;
  if (!state.planView) state.planView = WingPlanViewWindow.connect({
    readValues: () => state.importedDeck ? {_unavailable:"The current Study is an imported Reference deck. Its original GRID coordinates are shown in the 3D viewport; a generated lifting-surface planform does not apply."} : readSurfacePreviewParams(WingDimensionedPlanView),
    onChange() { state.values["view.plan_view"] = JSON.stringify(state.planView.capture()); markStudyViewModified(); },
    onError(message) { meshStatus(message, "error"); },
  });
  state.planView.refresh();
}

function installPropertyDisplay(){
  if(state.propertyDisplay||typeof WingPropertyDisplay==="undefined")return;
  state.propertyDisplay=WingPropertyDisplay.create(document.getElementById("property-display-controls"),{
    data:()=>state.data,stale:()=>state.modelDirty||resultsHavePendingDrafts(),
    onChange:settings=>{
      if(settings.enabled){if(state.panelView)setPanelDisplay(false,false);clearSensitivityMap();clearReserveFactorField();activateWorkspaceTab("displayproperties");}
      applyContour();updateAnalysisValidity();markStudyViewModified();
    }
  });
}

function installPanelTables(){
  if(typeof WingPanelTables==='undefined')return;
  if(!state.panelTables)state.panelTables=WingPanelTables.connect({
    readSnapshot:()=>({parameters:collectParams({allowReserveFactorDraft:true}),panels:state.data?.stiffened_panels?.panels||[],
      ribs:state.data?.annotations?.ribs||[],readOnly:!!state.importedDeck,
      layout_token:state.data?.stiffened_panels?.layout_token,modelDirty:state.modelDirty,
      busy:state.workspaceBusy||state.loadingInput,updating:state.meshRequestInFlight}),
    onEdit:(key,rows)=>{const input=document.getElementById('p-'+key);if(!input)throw Error('Restart JFEM-Boxer and refresh to load the panel-property schema.');input.value=JSON.stringify(rows);parameterEdited(key);},
    onDraftChange:pending=>{
      if(pending){markStudyModified();cancelAutoMeshTimer();}
      else if(state.autoMeshPending){state.autoMeshDueAt=performance.now()+AUTO_MESH_DELAY_MS;scheduleAutoMesh();}
      updateAnalysisValidity();state.sensitivity?.refreshContext();updateFileStatus();
    },
    onError:message=>log('Panel table: '+message,'warn'),
  });
  state.panelTables.installButtons(document);
}

// The detached RF table edits the live Study through the same canonical
// panel/component overrides as Properties. Never apply to an older mesh.
function isSizingPropertyKey(key){return /^(properties|material|materials)\./.test(key)||['leading_edge.t_skin','leading_edge.t_rib'].includes(key);}
function reserveFactorTopologySignature(signature){
  if(!signature)return null;
  try{return JSON.stringify(JSON.parse(signature).filter(([key])=>!isSizingPropertyKey(key)&&/^(planform|airfoil|loft|box|ribs|mesh|stringers|leading_edge|movable_surfaces|movable_structure|engines)\./.test(key)));}
  catch(_){return null;}
}
// Fixed-load sizing may regenerate sections without launching an FE solve.
// Geometry, loads and constraints must still be the analysed definition.
function reserveFactorSizingSignature(signature){
  try{return JSON.stringify(JSON.parse(signature).filter(([key])=>!isSizingPropertyKey(key)));}
  catch(_){return null;}
}
function reserveFactorSizingUpdatePending(){
  const source=state.stressReport?.sourceContext;
  if(!source||!state.stressReport?.report?.includedCases?.length||!state.modelDirty||state.importedDeck||state.diskResults||source.studyEpoch!==state.studyEpoch||!source.generated)return false;
  const baseline=reserveFactorSizingSignature(source.signature);
  return !!baseline&&baseline===reserveFactorSizingSignature(formSignature());
}
function reserveFactorSourceEditable(source,snapshot){
  if(!source)return false;
  if(source.studyEpoch!==state.studyEpoch)throw Error('These results belong to another Study. Open the current Study report before editing.');
  if(!source.topologySignature||source.topologySignature!==reserveFactorTopologySignature(formSignature())||source.layoutToken!==snapshot.layout_token)
    throw Error('The geometry or rib/stringer layout changed since these results. The old RF table remains available; edit the current Properties forms or rerun analysis before editing from these cells.');
  return true;
}
function reserveFactorPropertyContext(){
  return{parameters:collectParams({allowReserveFactorDraft:true}),data:state.data,groups:state.data?.groups||[],
    panels:state.data?.stiffened_panels?.panels||[],ribs:state.data?.annotations?.ribs||[],
    layout_token:state.data?.stiffened_panels?.layout_token,readOnly:!!state.importedDeck,
    busy:!!(state.workspaceBusy||state.loadingInput||state.busy||state.exportBusy||state.polling||state.solverStarting||state.sensitivityBusy),
    updating:!!state.meshRequestInFlight};
}
function readAvailablePropertyRFReport(){
  const controller=state.stressReport,source=controller?.sourceContext,context=controller?.assessmentContext;
  if(!controller?.report||!source||!context||source.studyEpoch!==state.studyEpoch||source.meshIdentity!==state.meshIdentity)return{};
  try{
    const current=formSignature(),sameDefinition=state.importedDeck?
      !state.modelDirty&&source.signature===state.modelSignature:
      reserveFactorSizingSignature(source.signature)===reserveFactorSizingSignature(current);
    if(!sameDefinition)return{};
    // Inspect always prefers the complete current envelope. A mode-only
    // table must not hide other failures already assessed for this property.
    const request=controller.getFieldRequest?.()||{},candidates=[controller.minimumReport,controller.report,state.rfField?.contour?.report]
      .filter(Boolean).sort((a,b)=>Number(a.failureMode!=='minimum_rf')-Number(b.failureMode!=='minimum_rf'));
    for(const report of candidates){
      if(!report?.rows?.length)continue;
      if(WingStressReportData.currentContext(report,{...context,...request,failureMode:report.failureMode}))
        return{report,sourceContext:source};
    }
  }catch(_){/* Invalid or incompatible edits show an unassessed property table. */}
  return{};
}
function physicalRFDetail(contour,eid){
  const picked=state.rfPickedPart;
  return picked?.eid===eid&&contour?.detailsByPart?.has(picked.scopeKey)?contour.detailsByPart.get(picked.scopeKey):contour?.detailsById?.get(eid);
}
function quickPropertyInspection(eid){
  if(reserveFactorDraftCurrent())return{contour:state.rfField.contour,detail:physicalRFDetail(state.rfField.contour,eid),sourceContext:state.rfDraftField.context};
  const available=readAvailablePropertyRFReport(),active=state.rfField?.contour;
  let contour=active?.report===available.report&&active?.detailsById?active:null;
  if(!contour&&available.report&&typeof WingRFFieldData!=='undefined'){
    const context=state.stressReport.assessmentContext,request=state.stressReport.getFieldRequest(),report=available.report;
    const key=JSON.stringify([request,report.failureMode]);
    const cached=state.rfInspectionCache;
    if(cached?.report===report&&cached.context===context&&cached.key===key)contour=cached.contour;
    else{
      // Project the existing assessment only. project() never invokes an RF
      // calculation, unlike build() which may calculate a missing report.
      const fieldRequest={...request,kind:report.failureMode==='minimum_rf'?'minimum_rf':'failure_rf',failureMode:report.failureMode};
      contour=WingRFFieldData.project({...context,...fieldRequest},report,fieldRequest);
      state.rfInspectionCache={report,context,key,contour};
    }
  }
  return contour?{contour,detail:physicalRFDetail(contour,eid),sourceContext:available.sourceContext}:
    {reason:'No current reserve-factor assessment is available here. Double-click the property to edit it, or compute reserve factors in Solve / Analysis / Compute RFs.'};
}
function openReserveFactorPropertyEditor(pid,doc=document,hooks={}){
  if(typeof WingRFPropertyEditor==='undefined')throw Error('Refresh JFEM-Boxer to load the property editor.');
  state.rfPropertyEditor?.close();
  const snapshot=reserveFactorPropertyContext(),signature=formSignature(),meshIdentity=state.meshIdentity;
  const mappedSource=reserveFactorSourceEditable(hooks.sourceContext,snapshot);
  const quickTopology=reserveFactorTopologySignature(state.modelSignature);
  const quickCompatible=hooks.skipAssessment&&!state.importedDeck&&quickTopology!==null&&
    quickTopology===reserveFactorTopologySignature(signature);
  if(!mappedSource&&!quickCompatible&&state.modelDirty&&(state.rfPropertyEditSignature!==signature||state.rfPropertyEditMeshIdentity!==meshIdentity))
    throw Error('The model definition has changed. Create FEM before editing a property from these results.');
  const descriptor=WingRFPropertyEditor.resolve(snapshot,pid);
  if(!descriptor.editable)throw Error(descriptor.reason);
  const pickedElementId=Number(hooks.pickedElementId??(Number(state.elements.get(state.selectedElement)?.group?.pid)===Number(pid)?state.selectedElement:NaN));
  const available=readAvailablePropertyRFReport(),existingReport=available.report?.failureMode==='minimum_rf'?
    available.report:hooks.assessmentReport||available.report;
  // Opening a property editor reuses the assessed field. In particular, do
  // not replace the clicked EID by the first element of its property region.
  const assessment=existingReport?{contour:{report:existingReport},detail:Number.isSafeInteger(pickedElementId)?
    (physicalRFDetail(state.rfField?.contour,pickedElementId)||physicalRFDetail(state.rfInspectionCache?.contour,pickedElementId)):null}:null;
  descriptor.assessment=assessment?.contour?WingRFPropertyEditor.assessmentSummary(assessment.contour.report,pid):
    {available:false,reason:assessment?.reason||'No reserve factors are available for this property.',failures:[]};
  const pickedScope=hooks.scopeKey||(state.rfPickedPart?.eid===pickedElementId?state.rfPickedPart.scopeKey:undefined);
  const pickedPoint=hooks.point||(state.rfPickedPart?.eid===pickedElementId?state.rfPickedPart.point:undefined);
  const assembly=typeof WingRFAssemblyEditor!=='undefined'?WingRFAssemblyEditor.related(snapshot,pid,assessment?.contour?.report,
    {eid:pickedElementId,scopeKey:pickedScope,point:pickedPoint,panelKey:hooks.panelKey,detail:assessment?.detail}):null;
  // The physical plate may be plain skin even when its property bookkeeping
  // belongs to a stringer. Carry that focused label and scope to a one-card editor.
  const focusedDescriptor=assembly?.descriptors.find(d=>d.pid===Number(pid));
  if(focusedDescriptor)Object.assign(descriptor,focusedDescriptor);
  for(const related of assembly?.descriptors||[])if(state.parameterLocks?.isLocked(related.parameter))
    throw Error('Unlock the Properties form before editing this stiffened region.');
  if(state.parameterLocks?.isLocked(descriptor.parameter))throw Error('Unlock the Properties form before editing this property.');
  let handle,closed=false,applied=false,priorRFField=state.rfField,priorRFContext=state.stressReport?.assessmentContext;
  const draftFieldOwner={};
  const previewEvaluator=typeof WingRFCompute!=='undefined'?WingRFCompute.create():null,
    previewBase=state.stressReport?.sourceContext,previewContext=state.stressReport?.assessmentContext,
    previewRequest=state.stressReport?.getFieldRequest?.()||{},analysisEpoch=state.analysisEpoch;
  // The cached assessment is bound to its request, not just the mesh context.
  // Omitting mode/case/envelope controls forces incremental evaluators to
  // reject this prior and rebuild every physical criterion while typing.
  const previewPrior=previewContext?{...previewContext,...previewRequest,failureMode:existingReport?.failureMode}:null;
  const current=()=>!closed&&state.studyEpoch===previewBase?.studyEpoch&&state.analysisEpoch===analysisEpoch&&
    state.meshIdentity===meshIdentity&&formSignature()===signature&&!state.polling&&!state.solverStarting;
  function restoreDraftField(){
    if(state.rfDraftField?.owner===draftFieldOwner)state.rfDraftField=null;
    if(state.rfField?.draftOwner!==draftFieldOwner)return;
    if(current()){
      const request=state.rfField.request,report=priorRFField?.contour.report,input={...priorRFContext,...request,failureMode:report?.failureMode};
      // Preserve visibility, palette and categorical choices made in the
      // opener while the draft was displayed, but restore accepted RF values.
      if(report&&WingStressReportData.currentContext(report,input)){
        try{displayReserveFactorContour(request,WingRFFieldData.project(input,report,request),{refresh:true});return;}catch(_){}
      }
      state.rfField=priorRFField;applyContour();syncReserveFactorVisibility();state.stressReport?.syncFieldState();syncResultsViewportWarning();
    }else clearReserveFactorField();
  }
  const editor=assembly?.scope||assembly?.descriptors.length>1?WingRFAssemblyEditor:WingRFPropertyEditor;
  handle=editor.open({document:doc,descriptor,bundle:assembly,
    assessmentFocus:assembly?.assessmentFocus,
    onPreview:existingReport&&previewBase&&previewPrior?async({edits,signal,onProgress})=>{
      if(!current())throw Error('The Study or analysis changed. Reopen the editor to estimate its current properties.');
      const prepared=WingRFAssemblyEditor.prepare(snapshot,edits),parameters={...snapshot.parameters};
      for(const patch of prepared.patches)parameters[patch.parameter]=patch.rows;
      const draftSignature=formSignature(parameters),abort=()=>previewEvaluator?.cancel();signal?.addEventListener('abort',abort,{once:true});
      try{
        onProgress?.({phase:'sections',message:'Updating section properties without remeshing…'});
        const response=await fetch('/api/rf_sections',{method:'POST',headers:{'Content-Type':'application/json'},
          body:JSON.stringify({parameters,baseline:state.data.model_params}),signal});
        if(!response.ok)throw Error(await readError(response));const data=await response.json();
        if(signal?.aborted)throw new DOMException('This property estimate was superseded.','AbortError');
        if(!current())throw Error('The Study or analysis changed. Reopen the editor to estimate its current properties.');
        if(!data.fixed_geometry||data.stiffened_panels.layout_token!==snapshot.layout_token)throw Error('The draft sections do not match this FEM.');
        const groupKey=g=>[g.name,g.kind,g.pid].join('|'),properties=new Map(data.groups.map(g=>[groupKey(g),g.properties])),copies=new Map();
        const elements=new Map([...state.elements].map(([id,e])=>{
          if(!copies.has(e.group))copies.set(e.group,{...e.group,properties:properties.get(groupKey(e.group))||e.group.properties});
          return[id,{...e,group:copies.get(e.group)}];
        }));
        const draft={...stressReportContext(),signature:draftSignature,definitionSignature:draftSignature,
          pendingDrafts:false,modelDirty:true,sectionBaselineSignature:previewBase.signature,elements,
          panels:data.stiffened_panels.panels,componentGroups:state.data.groups.map(g=>({...g,properties:properties.get(groupKey(g))||g.properties})),
          eulerColumns:data.stiffened_panels.euler_columns,stringerBlades:data.stiffened_panels.blade_columns,
          skinBucklingPanels:data.stiffened_panels.skin_buckling_panels,componentBuckling:data.component_buckling};
        draft.sectionUpdateCertificate=WingRFSizingEstimate.certifySections(draft);
        onProgress?.({phase:'recovery',message:'Recovering edited-section stresses at fixed internal loads…'});
        const estimate=WingRFSizingEstimate.project(previewBase,draft);if(!estimate.estimated)throw Error(estimate.reason||'The draft cannot be estimated at fixed loads.');
        onProgress?.({phase:'planning',message:'Recovered '+estimate.recoveredElementRecords+' edited element/case records. Selecting their dependent failure checks…'});
        const input={...estimate.context,...previewRequest,failureMode:existingReport.failureMode};
        if(typeof WingRFPanelScope!=='undefined')input.materialRegions=WingRFPanelScope.index(input).materialRegions;
        const report=previewEvaluator?
          await previewEvaluator.evaluate(input,existingReport,previewPrior,{onProgress,activity:false}):WingRFIncremental.build(input,existingReport,previewPrior);
        if(signal?.aborted)throw new DOMException('This property estimate was superseded.','AbortError');
        if(!current())throw Error('The Study or analysis changed. Reopen the editor to estimate its current properties.');
        report.estimated=true;
        const activeField=state.rfField;
        if(activeField){
          const request=activeField.request,input={...estimate.context,...request,failureMode:report.failureMode};
          // Reuse the fully merged local report for the current field quantity.
          // A field/case change in the opener must never borrow another report.
          if(WingStressReportData.currentContext(report,input)){
            try{const contour=WingRFFieldData.project(input,report,request);
              if(!contour.stale){if(activeField.draftOwner!==draftFieldOwner){priorRFField=activeField;priorRFContext=state.stressReport?.assessmentContext;}
                state.rfDraftField={owner:draftFieldOwner,context:estimate.context,baseSignature:signature,studyEpoch:state.studyEpoch,analysisEpoch,meshIdentity};
                displayReserveFactorContour(request,contour,{refresh:true,draftOwner:draftFieldOwner});}
            }catch(_){/* A different active RF quantity keeps its accepted field. */}
          }
        }
        return{report,assessmentInput:input,recoveredElementRecords:estimate.recoveredElementRecords};
      }catch(error){if(!signal?.aborted)restoreDraftField();throw error;}
      finally{signal?.removeEventListener('abort',abort);}
    }:undefined,
    onDraftChange:detail=>{
      if(!applied&&(detail.invalid||!detail.hasDrafts))restoreDraftField();
      const changed=!!state.rfPropertyDrafts!==!!detail.hasDrafts;
      state.rfPropertyDrafts=!!detail.hasDrafts;state.rfPropertyDraftBaseSignature=detail.hasDrafts?signature:null;hooks.onDraftChange?.(detail);
      if(detail.hasDrafts)cancelAutoMeshTimer();
      if(changed){updateAnalysisValidity();state.sensitivity?.refreshContext();updateFileStatus();state.autosave?.changed();}
    },
    onApply:({values,layoutToken,edits})=>{
      if(state.meshIdentity!==meshIdentity||formSignature()!==signature||state.data?.stiffened_panels?.layout_token!==layoutToken)
        throw Error('The Study or mesh changed while this editor was open. Cancel, refresh the table and edit the current property.');
      const prepared=edits?WingRFAssemblyEditor.prepare(reserveFactorPropertyContext(),edits):
        {patches:[WingRFPropertyEditor.prepare(reserveFactorPropertyContext(),pid,values)],propertyIds:[pid]};
      const writes=prepared.patches.map(patch=>{
        if(state.parameterLocks?.isLocked(patch.parameter))throw Error('Unlock the Properties form before applying this edit.');
        const input=document.getElementById('p-'+patch.parameter);
        if(!input)throw Error('Refresh JFEM-Boxer to load the property schema.');
        return{...patch,input};
      });
      for(const patch of writes)patch.input.value=JSON.stringify(patch.rows);
      for(const patch of writes)parameterEdited(patch.parameter);
      for(const editor of state.componentEditors||[])editor.refresh?.();
      state.rfPropertyEditSignature=formSignature();state.rfPropertyEditMeshIdentity=meshIdentity;
      applied=true;
      log('Updated '+prepared.propertyIds.map(id=>'P'+id).join(', ')+' from the reserve-factor editor. Updating estimated reserve factors at fixed element loads; rerun analysis to include redistribution.','warn');
    },
    onClose:()=>{
      if(!applied)restoreDraftField();
      else if(state.rfDraftField?.owner===draftFieldOwner)state.rfDraftField=null;
      closed=true;previewEvaluator?.destroy();state.rfPropertyDrafts=false;state.rfPropertyDraftBaseSignature=null;if(state.rfPropertyEditor===handle)state.rfPropertyEditor=null;
      hooks.onDraftChange?.({pid,hasDrafts:false,belowMinimumFields:[]});
      if(state.autoMeshPending){state.autoMeshDueAt=performance.now()+AUTO_MESH_DELAY_MS;scheduleAutoMesh();}
      updateAnalysisValidity();state.sensitivity?.refreshContext();updateFileStatus();state.autosave?.changed();
    }});
  if(!closed)state.rfPropertyEditor=handle;
  return handle;
}

function leadingEdgePropertiesAvailable() {
  return !state.importedDeck && !!(document.getElementById("p-leading_edge.enabled")?.checked ?? state.values?.["leading_edge.enabled"]);
}
function syncLeadingEdgePropertiesTab() {
  const available=leadingEdgePropertiesAvailable(),button=document.getElementById("tab-leproperties");
  if(button){button.disabled=!available;button.setAttribute("aria-disabled",String(!available));button.title=available?"Properties of the defined leading-edge structure":"Define the leading edge in Structure → Leading Edge first.";}
  if(!available&&WORKSPACE_MENUS.properties.current==="leproperties")WORKSPACE_MENUS.properties.current="shells";
}
function installStringerLayout() {
  const host=document.getElementById("group-stringer-layout");if(!host||typeof WingStringerLayout==="undefined")return;
  state.stringerLayout=WingStringerLayout.install(host,{
    readValues:()=>readSurfacePreviewParams(WingStringerLayout),
    readGenerated:()=>state.modelDirty||state.importedDeck||!state.data?.annotations?null:{annotations:state.data.annotations,rib_layout:state.data.rib_layout,xyz:asF32(state.data.nodes.xyz)},
    read:()=>state.sparEditor?.readDrafts()?.["box.rear_spar_points"]||JSON.parse(document.getElementById("p-box.rear_spar_points")?.value||"[]"),
    isLocked:()=>!!state.parameterLocks?.isLocked("box.stringer_angle"),
    onEdit:rows=>{state.sparEditor?.editExtraFields("box.rear_spar_points",rows);},
    onEditAngles:angles=>{const input=document.getElementById('p-box.stringer_segment_angles');input.value=JSON.stringify(angles);parameterEdited('box.stringer_segment_angles');},
  });
}

function restorePlanViewMetadata(value) {
  const saved = typeof value === "string" ? (value.trim() ? JSON.parse(value) : undefined) : value;
  state.planView?.restore(saved);
}

function restoreDrawingsMetadata(value){
  if(typeof WingSVGViewport!=="undefined")WingSVGViewport.restoreAll(typeof value==="string"?(value.trim()?JSON.parse(value):{}):value||{});
}

function cancelAutoMeshTimer() {
  if (state.autoMeshTimer !== null) clearTimeout(state.autoMeshTimer);
  state.autoMeshTimer = null;
}

function requestAutoMesh(delay = AUTO_MESH_DELAY_MS) {
  state.autoMeshPending = true;
  state.autoMeshDueAt = performance.now() + delay;
  scheduleAutoMesh();
}

// One request owns the model at a time. Changes during a request remain
// pending; unlocking schedules only the latest form state after its debounce.
function scheduleAutoMesh() {
  if(state.importedDeck)return;
  cancelAutoMeshTimer();
  if(state.enginePreview&&state.modelDirty&&WingEngines.engineEditOnly(state.modelSignature,formSignature())){
    state.autoMeshPending=false;
    return;
  }
  if (!state.autoMeshPending || !state.autoMeshReady) return;
  if (state.studyRestoring || state.workspaceBusy) return;
  if (!state.autoMeshEnabled) {
    meshStatus("Model changed · press Create FEM", "stale");
    return;
  }
  if (resultsHavePendingDrafts()) {
    meshStatus("Apply or cancel the property edits to update the mesh", "pending");
    return;
  }
  if (state.polling || state.solverStarting || state.sensitivityBusy) {
    meshStatus("Model update queued until JFEM finishes", "pending");
    return;
  }
  if (state.busy || state.exportBusy || state.loadingInput || state.meshRequestInFlight) {
    meshStatus("Model update queued", "pending");
    return;
  }
  meshStatus("Model update scheduled…", "pending");
  const delay = Math.max(0, state.autoMeshDueAt - performance.now());
  state.autoMeshTimer = setTimeout(() => {
    state.autoMeshTimer = null;
    if (!state.autoMeshPending || !state.autoMeshEnabled) return;
    if (state.busy || state.exportBusy || state.loadingInput || state.meshRequestInFlight || state.polling || state.solverStarting || state.sensitivityBusy || resultsHavePendingDrafts()) {
      scheduleAutoMesh();
      return;
    }
    createFEM({ automatic: true });
  }, delay);
}

function autoMeshChanged() {
  state.autoMeshEnabled = document.getElementById("auto-mesh").checked;
  syncManualMeshAction();
  cancelAutoMeshTimer();
  if (state.autoMeshEnabled && (state.modelDirty || !state.data)) requestAutoMesh(0);
  else if (!state.autoMeshEnabled && state.modelDirty) meshStatus("Model changed · press Create FEM", "stale");
  else meshStatus(state.data ? "Model is up to date" : "Press Create FEM", "current");
}

function syncManualMeshAction() {
  const enabled=document.getElementById("auto-mesh")?.checked !== false;
  const button=document.getElementById("btn-create"),analyze=document.getElementById("btn-analyze-fem"),slot=document.getElementById("manual-mesh-action"),home=document.getElementById("mesh-create-slot");
  let action=state.propertyAnalysisAction;
  if(action?.epoch!==state.studyEpoch)state.propertyAnalysisAction=action=null;
  const external=!!(state.importedDeck||state.diskResults),ready=state.autoMeshReady&&!state.loadingInput&&!state.workspaceBusy&&!state.buildingScene;
  if(ready&&!external){
    const current=propertyAnalysisSignature();
    if(current!==null){
      if(!action)state.propertyAnalysisAction=action={epoch:state.studyEpoch,baseline:propertyAnalysisSignature({...state.values,...state.data?.model_params}),running:false,retry:false};
      action.pending=current!==action.baseline||action.retry;
    }
  }
  const pending=!external&&!!action?.pending,suppressed=!!action?.running||!!action?.launchedSignature&&action.launchedSignature===state.modelSignature&&!state.modelDirty;
  const currentMesh=!state.data?.geometry_only&&Number(state.data?.nodes?.count)>0&&
    state.data?.groups?.some(group=>Number(group.count)>0)&&!!state.modelSignature&&!state.modelDirty;
  const destination=!enabled||pending||action?.running?slot:home;
  if(analyze){analyze.hidden=!pending||suppressed;analyze.disabled=external||!ready||state.busy||state.exportBusy||state.meshRequestInFlight||state.polling||state.solverStarting||state.sensitivityBusy||state.rfSensitivityBusy||resultsHavePendingDrafts();}
  if(button)button.hidden=external||suppressed||currentMesh;
  state.enginesEditor?.setCreateAction?.({hidden:button?.hidden!==false,disabled:button?.disabled!==false});
  if(destination?.appendChild){
    if(button&&button.parentElement!==destination)destination.appendChild(button);
    if(analyze&&(analyze.parentElement!==destination||analyze.nextElementSibling!==button))destination.insertBefore(analyze,button||null);
  }
  if(slot)slot.hidden=destination!==slot||(!button||button.hidden)&&(!analyze||analyze.hidden);
}

function propertyAnalysisSignature(parameters){
  const movable={
    'movable_structure.surfaces':['surface','skin_material','web_material','rib_material','upper_thickness','lower_thickness','web_thickness','rib_thickness'],
    'movable_structure.attachments':['surface','lug_material','lug_thickness','translation_stiffness','tilt_stiffness','hinge_stiffness','actuator_stiffness']
  };
  const keys=state.schema.filter(spec=>(isSizingPropertyKey(spec.key)&&affectsModel(spec.key))||/^(nonstructural|mass)\./.test(spec.key)||movable[spec.key]).map(spec=>spec.key);
  if(!parameters&&keys.some(key=>!document.getElementById('p-'+key)))return null;
  try{
    const values=parameters||readEditorParams(keys),canonical=value=>Array.isArray(value)?value.map(canonical):value&&typeof value==='object'?
      Object.fromEntries(Object.keys(value).filter(key=>key!=='layout_token').sort().map(key=>[key,canonical(value[key])])):value;
    return JSON.stringify(keys.map(key=>[key,canonical(movable[key]?(values[key]||[]).map(row=>Object.fromEntries(movable[key].map(field=>[field,row[field]]))):values[key])]));
  }catch{return null;}
}

async function analyzeEditedFEM(){
  const action=state.propertyAnalysisAction;
  if(!action?.pending||action.running||document.getElementById('btn-analyze-fem')?.disabled)return false;
  try{assertReserveFactorDraftFinished();collectParams();}catch(error){showOperationError('Cannot start analysis',error.message);return false;}
  const form=document.getElementById('form'),wasInert=form?.inert;action.running=true;action.failedJob=null;syncManualMeshAction();if(form)form.inert=true;
  let launched=false;
  try{launched=await runJfem()===true;return launched;}
  finally{
    if(form)form.inert=wasInert;
    if(state.propertyAnalysisAction===action&&action.epoch===state.studyEpoch){
      action.running=false;action.retry=!launched||action.failedJob===state.jobId;
      if(launched&&!action.retry){action.baseline=propertyAnalysisSignature();action.pending=false;action.launchedSignature=state.jobSignature;action.launchedJob=state.jobId;}
      syncManualMeshAction();
    }
  }
}

function readRunTimeout() {
  const input=document.getElementById("p-jfem.timeout_minutes");
  const value=input ? (input.value.trim()==="" ? NaN : Number(input.value)) : Number(state.values["jfem.timeout_minutes"]??0);
  if(!Number.isInteger(value)||value<0)throw Error("Run timeout must be a nonnegative number of minutes; use 0 for unlimited.");
  return value;
}

function readAllowableMaterials(){
  if(state.importedDeck||state.diskResults)return state.data?.materials?.library||WingMaterialAllowables.materialsFromGroups(state.data?.groups);
  let library=[];try{library=JSON.parse(document.getElementById('p-materials.library')?.value||JSON.stringify(state.values?.['materials.library']||[]));}catch{}
  return[{id:1,type:'MAT1',name:document.getElementById('p-material.name')?.value??state.values?.['material.name']??'Material 1'},...library.map(mat=>({...mat,type:'MAT1'}))];
}

function readMaterialAllowables(){
  const input=document.getElementById('p-materials.allowables');
  const raw=input?(input.value||'[]'):JSON.stringify(state.values?.['materials.allowables']||[]);
  const materials=readAllowableMaterials(),sourceUnits=!!(state.importedDeck||state.diskResults);
  const catalogue=JSON.stringify([sourceUnits,materials.map(({id,type,name})=>[id,type,name])]);
  if(state.allowableRowsCache?.raw===raw&&state.allowableRowsCache.catalogue===catalogue)return state.allowableRowsCache.rows;
  try{
    const rows=WingMaterialAllowables.withDefaults(materials,JSON.parse(raw),{sourceUnits}),saved=JSON.stringify(rows);
    if(input&&saved!==raw)input.value=saved;
    state.values['materials.allowables']=rows;
    state.allowableRowsCache={raw:saved,catalogue,rows};return rows;
  }catch{return[];}
}

function refreshMaterialAllowableEditor(){
  if(typeof WingMaterialAllowables==='undefined')return;
  const materialLibrary=state.importedDeck?null:state.materialsEditor;
  const standalone=document.getElementById('panel-material-allowables');
  if(standalone)standalone.hidden=!state.importedDeck||workspaceUI.activeTab!=='material';
  const host=document.getElementById('rf-material-allowables');if(!host)return;
  if(state.allowablesEditor&&(state.allowablesEditor.library!==materialLibrary||state.allowablesEditor.definitionHost!==(state.importedDeck?standalone:null))){state.allowablesEditor.destroy();state.allowablesEditor=null;}
  if(!state.allowablesEditor)state.allowablesEditor=WingMaterialAllowables.editor({document,host,materialLibrary,separateSelector:true,definitionHost:state.importedDeck?standalone:null,showDefinition:!!state.importedDeck,
    readMaterials:readAllowableMaterials,readRows:readMaterialAllowables,sourceUnits:()=>!!(state.importedDeck||state.diskResults),
    onChange:rows=>{
      state.values['materials.allowables']=rows;
      const input=document.getElementById('p-materials.allowables');if(input)input.value=JSON.stringify(rows);
      markStudyModified();refreshMaterialAssessmentControls();
    }});
  else state.allowablesEditor.refresh();
}

function currentMaterialAssessment(){
  const r=state.results;
  if(typeof WingMaterialAllowables==='undefined'||!r||!r.matches||r.available===false||!r.static||state.activeMode>=0||state.modelDirty||resultsHavePendingDrafts()||r.historical||
    /failed|cancelled|canceled|timeout|stopped/i.test(r.status||'')||
    (r.convergence&&!(r.convergence.converged===true&&r.convergence.full_load===true&&!r.convergence.partial))||
    (r.signature&&r.signature!==state.modelSignature)||(r.meshIdentity&&r.meshIdentity!==state.meshIdentity))return null;
  if(!state.rfAssessedStamp||!rfAssessmentCurrent(stressReportContext({regions:false})))return null;
  const rows=readMaterialAllowables();if(!rows.length)return null;
  const policy=readAssessmentPolicy(),policyStamp=JSON.stringify(policy);
  if(r.allowableCache?.rows===rows&&r.allowableCache.meshIdentity===state.meshIdentity&&r.allowableCache.policyStamp===policyStamp)return r.allowableCache.assessment;
  try{const assessment=WingMaterialAllowables.build(state.elements,r.elementResults,rows,{assessmentPolicy:policy,nonlinear:WingStressReportData.analysisNumber(r)===106,analysis:r.analysis});r.allowableCache={rows,meshIdentity:state.meshIdentity,policyStamp,assessment};return assessment;}catch{return null;}
}

function allowableDisplayValue(value,unit){
  return unit==='strain'?eng(value,5)+' strain':eng(value*(state.importedDeck?1:1e-6),5)+(state.importedDeck?' source stress units':' MPa');
}

function syncMaterialAssessmentNote(){
  const selector=document.getElementById('contour-select');if(!selector)return;
  let note=document.getElementById('allowables-result-note');
  if(!note){note=document.createElement('div');note.id='allowables-result-note';note.setAttribute('role','status');selector.closest('label')?.after(note);if(!note.isConnected)selector.after(note);}
  const rows=readMaterialAllowables(),assessment=currentMaterialAssessment();
  note.hidden=!rows.length;note.dataset.exceeded=String((assessment?.worst?.utilization||0)>1);
  if(!rows.length)return;
  const text=document.createElement('p');
  text.textContent=assessment?assessment.contour.note+(assessment.worst?' Maximum '+WingMaterialAllowables.format(assessment.worst.utilization)+' at EID '+assessment.worst.eid+', MID '+assessment.worst.material_id+(assessment.worst.ply?', ply '+assessment.worst.ply:'')+'.':''):state.activeMode>=0?'Material checks are unavailable for normalized mode shapes. Select a physical static solution or static preload.':'Compute reserve factors in Solve / Analysis / Compute RFs using current static results with recovered stresses or ply strains.';
  note.replaceChildren(text);
  if(assessment?.reasons.size){const details=document.createElement('details'),summary=document.createElement('summary');summary.textContent='Unassessed elements';details.append(summary);for(const[reason,count]of assessment.reasons){const p=document.createElement('p');p.textContent=count+': '+reason;details.append(p);}note.append(details);}
}

function refreshMaterialAssessmentControls(){
  const r=state.results;if(r)delete r.allowableCache;
  const selector=document.getElementById('contour-select');
  if(selector&&r){
    const previous=selector.selectedOptions[0]?.textContent,options=contourOptions();selector.replaceChildren();
    options.forEach((option,index)=>{const el=document.createElement('option');el.value=String(index);el.textContent=option.name;selector.append(el);});
    const found=options.findIndex(option=>option.name===previous);state.contourIdx=found>=0?found:0;selector.value=String(state.contourIdx);
    applyContour();if(state.selectedElement!==null)showElement(state.selectedElement);
  }
  syncMaterialAssessmentNote();
  refreshStressReport();syncRFControls();
}

function readBucklingFixity(key){
  const input=document.getElementById('p-'+key);
  return input?(input.value.trim()===''?NaN:Number(input.value)):(state.values?.[key]??1);
}

function readAssessmentPolicy(){
  const read=(key,fallback)=>{const input=document.getElementById('p-'+key);return input?(input.value.trim()===''?NaN:Number(input.value)):(state.values?.[key]??fallback);};
  const defaults=WingAssessmentLoadPolicy.DEFAULTS;
  return{strengthSafetyFactor:read('assessment.strength_safety_factor',defaults.strengthSafetyFactor),bucklingPolicyFactor:read('assessment.buckling_policy_factor',defaults.bucklingPolicyFactor)};
}

function assessmentPolicyWarnings(){
  const warning=state.values?.['assessment.migration_note'];
  return typeof warning==='string'&&warning?[warning]:[];
}

function assessmentPolicyParameters(){
  const policy=WingAssessmentLoadPolicy.read({assessmentPolicy:readAssessmentPolicy()}),warning=assessmentPolicyWarnings()[0];
  return{'assessment.strength_safety_factor':policy.strengthSafetyFactor,'assessment.buckling_policy_factor':policy.bucklingPolicyFactor,
    ...(warning?{'assessment.migration_note':warning}:{})};
}

// Auto RF controls assessments after a solve. A displayed RF field also
// requests continuous sizing estimates, but only for its own solved model.
function activeSizingField(){
  const request=state.rfAssessmentRequest,source=state.stressReport?.sourceContext;
  return !!state.rfField&&!!request&&request.cases===state.resultCases&&
    request.epoch===state.analysisEpoch&&request.study===state.studyEpoch&&
    !state.polling&&!state.solverStarting&&source?.meshIdentity===state.meshIdentity&&
    reserveFactorSizingUpdatePending();
}

async function requestSizingSections(){
  // Apply callbacks run before their editor releases the draft. The final
  // validity update flushes this request once every edited value is committed.
  if(!document.getElementById('auto-reserve-factors')?.checked&&!activeSizingField()){
    state.rfSizingPending=false;state.rfSectionsPending=false;syncRFControls();
    meshStatus('Properties changed. Rerun analysis to update the FE results.', 'stale');
    return;
  }
  meshStatus('Updating RF estimates at fixed element loads. Rerun analysis to verify load redistribution.', 'stale');
  if(resultsHavePendingDrafts()){state.rfSectionsPending=true;return;}
  state.rfSectionsPending=false;
  const generation=(state.rfSectionGeneration||0)+1;state.rfSectionGeneration=generation;
  const signature=formSignature(),meshIdentity=state.meshIdentity,studyEpoch=state.studyEpoch,analysisEpoch=state.analysisEpoch;
  const current=()=>generation===state.rfSectionGeneration&&studyEpoch===state.studyEpoch&&
    meshIdentity===state.meshIdentity&&analysisEpoch===state.analysisEpoch&&signature===formSignature();
  state.rfSectionUpdate=null;
  if(state.rfSectionActivity)activity()?.end(state.rfSectionActivity);
  let sectionActivity=state.rfSectionActivity=activity()?.begin('Updating edited properties',{category:'numerical',blocking:false,detail:'Preparing the edited sections and their dependent reserve-factor checks…'});
  try{
    const parameters=collectParams();
    const response=await postParams('/api/rf_sections',{parameters,baseline:state.data.model_params});
    if(!response.ok)throw Error(await readError(response));
    const data=await response.json();
    if(!current())return;
    if(resultsHavePendingDrafts()){state.rfSectionsPending=true;return;}
    if(!data.fixed_geometry||data.stiffened_panels.layout_token!==state.data.stiffened_panels.layout_token)throw Error('The property estimate does not match the displayed FEM.');
    const key=g=>[g.name,g.kind,g.pid].join('|'),groups=new Map(data.groups.map(g=>[key(g),g.properties])),copies=new Map();
    const elements=new Map([...state.elements].map(([id,e])=>{
      if(!copies.has(e.group)){const properties=groups.get(key(e.group));copies.set(e.group,properties?{...e.group,properties}:e.group);}
      return[id,{...e,group:copies.get(e.group)}];
    }));
    state.rfSectionUpdate={signature,meshIdentity,studyEpoch,elements,panels:data.stiffened_panels,componentBuckling:data.component_buckling,
      groups:state.data.groups.map(g=>({...g,properties:groups.get(key(g))||g.properties}))};
    state.rfSectionUpdate.certificate=WingRFSizingEstimate.certifySections(stressReportContext());
    if(sectionActivity)activity()?.end(sectionActivity);if(state.rfSectionActivity===sectionActivity)state.rfSectionActivity=null;sectionActivity=null;
    state.rfSizingPending=false;
    const report=await refreshStressReport(true);
    if(!current())return;
    if(resultsHavePendingDrafts()){state.rfSectionsPending=true;return;}
    if(!report?.estimated||report.stale||state.stressReport?.assessmentContext?.definitionSignature!==signature)
      throw Error(state.stressReport?.error||report?.staleMessage||'The edited sections could not be assessed.');
    updateAnalysisValidity();
    if(state.selectedElement!=null)showElement(state.selectedElement);
    syncResultsViewportWarning();
    meshStatus('Model and results are not in sync. RF estimates updated at fixed internal loads; rerun analysis to confirm.', 'stale');
  }catch(error){
    if(current()){
      state.rfSizingPending=false;
      const message='Fixed-load RF estimate unavailable. '+error.message+' Rerun analysis.';
      meshStatus(message,'stale');log(message,'warn');updateAnalysisValidity();
    }
  }finally{if(sectionActivity)activity()?.end(sectionActivity);if(state.rfSectionActivity===sectionActivity)state.rfSectionActivity=null;}
}

const emptyRFMetadata=Object.freeze([]);
function stressReportContext({regions=true}={}){
  const cases=modelCases(),solution=Number(state.importedDeck?WingImportedAnalysis.solution(state.importedDeck):document.getElementById('p-output.solution')?.value||state.values?.['output.solution']);
  const context={nodePositions:state.baseline,scopeNodePositions:state.data?.nodes?.xyz?asF32(state.data.nodes.xyz):null,nodeIds:state.nodeIds,definitionSignature:formSignature(),studyEpoch:state.studyEpoch,analysisEpoch:state.analysisEpoch,layoutToken:state.data?.stiffened_panels?.layout_token,topologySignature:reserveFactorTopologySignature(state.modelSignature),elements:state.elements,cases:state.resultCases,allowables:readMaterialAllowables(),sourceUnits:!!state.importedDeck,
    assessmentPolicy:readAssessmentPolicy(),assessmentPolicyWarnings:assessmentPolicyWarnings(),
    panels:state.data?.stiffened_panels?.panels||emptyRFMetadata,componentGroups:state.data?.groups||emptyRFMetadata,generated:!!state.data&&!state.importedDeck&&!state.data.imported_deck,
    eulerColumns:state.data?.stiffened_panels?.euler_columns,
    stringerBlades:state.data?.stiffened_panels?.blade_columns,
    skinBucklingPanels:state.data?.stiffened_panels?.skin_buckling_panels,
    componentBuckling:state.data?.component_buckling,
    attachmentChecks:state.data?.attachment_checks||emptyRFMetadata,
    componentFixities:Object.fromEntries(Object.entries({spar_web_buckling:'properties.spar_web_buckling_fixity',rib_web_buckling:'properties.rib_web_buckling_fixity',spar_cap_buckling:'properties.spar_cap_euler_fixity',rib_stiffener_buckling:'properties.rib_stiffener_euler_fixity'}).map(([mode,key])=>[mode,readBucklingFixity(key)])),
    eulerFixityCoefficient:readBucklingFixity('stringers.euler_fixity_coefficient'),
    skinFixityCoefficient:readBucklingFixity('stringers.skin_fixity_coefficient'),
    signature:state.modelSignature,meshIdentity:state.meshIdentity,modelDirty:!!state.modelDirty,pendingDrafts:resultsHavePendingDrafts(),localPropertyDrafts:!!state.rfPropertyDrafts,localPropertyDraftSignature:state.rfPropertyDraftBaseSignature,running:!!(state.polling||state.solverStarting),
    caseLabels:new Map(cases.map(c=>[Number(c.id),c.label||'Load case '+c.id])),
    expectedCases:cases.map(c=>({...c,solution:c.solution||solution})).filter(c=>[101,106].includes(Number(c.solution))).map(c=>({id:c.id,label:c.label,solution:c.solution,enabled:c.enabled}))};
  const update=state.rfSectionUpdate;
  if(update&&update.signature===context.definitionSignature&&update.meshIdentity===state.meshIdentity&&update.studyEpoch===state.studyEpoch){
    Object.assign(context,{signature:update.signature,sectionBaselineSignature:state.modelSignature,sectionUpdateCertificate:update.certificate,
      elements:update.elements,panels:update.panels.panels,componentGroups:update.groups,eulerColumns:update.panels.euler_columns,
      stringerBlades:update.panels.blade_columns,skinBucklingPanels:update.panels.skin_buckling_panels,componentBuckling:update.componentBuckling});
  }
  if(regions&&typeof WingRFPanelScope!=='undefined'&&context.generated)context.materialRegions=WingRFPanelScope.index(context).materialRegions;
  return context;
}

function rfAssessmentStamp(context){
  return [context.analysisEpoch,...WingStressReportSnapshot.stamp(context)];
}
function rfRequestMatches(context){
  const request=state.rfAssessmentRequest;
  return !!request && !context.running && !context.modelDirty && !context.pendingDrafts &&
    WingStressReportSnapshot.same(request.stamp,rfAssessmentStamp(context));
}
function rfComputationAllowed(context){
  if(rfRequestMatches(context))return true;
  // An opted-in solve may continue to update its property estimates. Restores
  // and new solves must first acquire their own recovery, even in auto mode.
  const request=state.rfAssessmentRequest;
  return (!!document.getElementById('auto-reserve-factors')?.checked ||
    (!!context.sectionUpdateCertificate&&activeSizingField())) && !!request &&
    !context.running && request.cases===context.cases && request.epoch===context.analysisEpoch &&
    request.study===context.studyEpoch;
}
function rfAssessmentCurrent(context){
  return !!state.rfAssessedStamp && !context.running && !context.modelDirty && !context.pendingDrafts &&
    WingStressReportSnapshot.same(state.rfAssessedStamp,rfAssessmentStamp(context));
}
function rfInputError(context){
  try{
    WingAssessmentLoadPolicy.read(context);
    if(context.generated && [context.eulerFixityCoefficient,context.skinFixityCoefficient,...Object.values(context.componentFixities)].some(value=>!Number.isFinite(value)||value<=0))
      return 'Enter a positive value for each buckling fixity.';
    WingMaterialAllowables.validate(context.allowables);
    return '';
  }catch(error){return error.message;}
}
function syncRFControls(context=stressReportContext({regions:false}),cases=WingStressReportData.caseList(context)){
  const button=document.getElementById('btn-compute-rfs'),tab=document.getElementById('tab-computerfs');
  if(!button||!tab)return;
  const eligible=cases.included.length>0,hasStatic=eligible||cases.excluded.some(c=>c.relevant);
  const inputError=rfInputError(context);
  const pending=!!state.stressReport?.pending, current=eligible&&!inputError&&rfAssessmentCurrent(context);
  const issue=state.stressReport?.error;
  const coverage=state.stressReport?.minimumReport?.complete===false?' Coverage is incomplete.':'';
  const status=pending||state.rfSizingPending?'Computing reserve factors…':
    reserveFactorEstimateCurrent()?'Showing estimated RFs at fixed element loads. Rerun the FEM analysis to check load redistribution.'+coverage:
    current?'Reserve factors are current.'+coverage+' See Results / Stress Report.':
    !hasStatic?'Run a SOL101 or a full-load SOL106 analysis to compute reserve factors.':
    !eligible?'Static results are out of sync. Run the FEM analysis for the current model.':
    inputError?inputError:
    issue&&rfRequestMatches(context)?issue:'Reserve factors need computing for the current analysis and assessment inputs.';
  tab.dataset.rfState=current?'current':hasStatic?'stale':'empty';
  tab.title=status;tab.setAttribute('aria-label','Compute RFs. '+status);
  const menu=document.getElementById('tab-analysismenu');
  if(menu)menu.dataset.rfState=tab.dataset.rfState;
  document.getElementById('compute-rfs-status').textContent=status;
  button.disabled=!eligible||!!inputError||pending||current||!!(state.meshRequestInFlight||state.loadingInput||state.workspaceBusy);
}
async function computeReserveFactors(){
  const context=stressReportContext({regions:false});
  if(!WingStressReportData.caseList(context).included.length)return;
  try{
    const inputError=rfInputError(context);
    if(inputError)throw Error(inputError);
    state.rfAssessmentRequest={stamp:rfAssessmentStamp(context),cases:context.cases,study:context.studyEpoch,epoch:context.analysisEpoch};
    state.stressReport?.invalidate();
    const pending=refreshStressReport(true);
    syncRFControls();
    await pending;
    if(rfAssessmentCurrent(stressReportContext({regions:false})))refreshMaterialAssessmentControls();
  }catch(error){log('Cannot compute reserve factors: '+error.message,'err');}
  finally{syncRFControls();}
}
function refreshStressReport(forceInstall=false,{primeOnly=false}={}){
  if(typeof WingStressReport==='undefined'||(!forceInstall&&workspaceUI.activeTab!=='stressreport'&&!state.stressReport))return;
  if(!state.stressReport && !state.rfAssessmentRequest && workspaceUI.activeTab!=='stressreport')return;
  if(!state.stressReport)state.stressReport=WingStressReport.install({document,host:document.getElementById('panel-stressreport'),readContext:stressReportContext,allowCompute:rfComputationAllowed,
    onAssessed:context=>{state.rfAssessedStamp=rfAssessmentStamp(context);},
    onShowField:showReserveFactorField,onClearField:clearReserveFactorField,readFieldState:reserveFactorFieldState,
    onFieldRequestChange:request=>{const intent=state.rfFieldIntent;if(intent?.studyEpoch===state.studyEpoch&&intent.analysisEpoch===state.analysisEpoch)intent.request={...request};},
    onRefresh:()=>{syncRFControls();state.rfQuickEdit?.refresh(true);if(state.selectedElement!=null&&!state.buildingScene)showElement(state.selectedElement);resumeReserveFactorField();},onEditProperty:openReserveFactorPropertyEditor,
    onEditLoadPolicy:()=>{activateWorkspaceTab('computerfs');const input=document.getElementById('p-assessment.strength_safety_factor');input?.scrollIntoView({block:'center'});input?.focus();}});
  if(!state.rfSensitivity&&typeof WingRFSensitivity!=='undefined')state.rfSensitivity=WingRFSensitivity.install({document,host:document.getElementById('panel-stressreport'),
    readParams:()=>collectParams(),readContext:rfSizingContext,
    post:(url,payload)=>postParams(url,payload),download:(text,name,mime)=>WingWorkspace.downloadText(text,name,mime,document),
    onBusy:on=>{state.rfSensitivityBusy=on;setBusy(on);},
    onAnalysisStart:({operation})=>beginAnalysisResults(operation==='optimize'?'minimum-mass sizing':'RF sensitivities',{source:'rf'}),
    onLog:(message,event={})=>log(message,({error:'err',warning:'warn',success:'good',preparation:'preparation'})[event.level]||'info'),
    onApplyDesign:applyOptimizedDesign});
  state.rfSensitivity?.refresh();
  if(primeOnly && state.rfAssessmentRequest){state.stressReport.prime();return;}
  if(state.rfSizingPending)return;
  return state.stressReport.refresh();
}

function rfSizingContext(){
  const context=sensitivityOperationContext();
  try{
    const rf=stressReportContext({regions:false});
    return{...context,definitionSignature:formSignature(),studyEpoch:state.studyEpoch,analysisEpoch:state.analysisEpoch,
      assessmentSignature:JSON.stringify([rf.assessmentPolicy,rf.allowables,rf.componentFixities,rf.eulerFixityCoefficient,rf.skinFixityCoefficient])};
  }catch(error){return{...context,dirty:true,dirtyReason:error.message,studyEpoch:state.studyEpoch,analysisEpoch:state.analysisEpoch};}
}

async function applyOptimizedDesign(parameters,result,catalog=state.rfSensitivity?.catalog){
  if(state.importedDeck)throw Error('Optimized dimensions require the generated-model property editor.');
  const keys=WingRFSensitivity.parameterKeys(result,catalog),dimensions={};
  for(const key of keys){
    if(!Object.hasOwn(parameters,key))throw Error('The sizing result is missing its physical parameter '+key+'.');
    dimensions[key]=parameters[key];
  }
  state.values={...collectParams(),...dimensions};
  buildForm(state.schema,state.values);
  state.rfSectionUpdate=null;state.rfSizingPending=false;state.lastEditedSignature=formSignature();
  setModelDirty(true);markStudyModified();cancelAutoMeshTimer();state.autoMeshPending=false;
  const targetSignature=formSignature(),studyEpoch=state.studyEpoch,targetAssessment=rfSizingContext().assessmentSignature;
  log('Applying optimized dimensions and regenerating the FEM for property display.','preparation');
  const built=await createFEM({preserveView:true});
  if(!built||state.modelDirty){
    const error=Error('Optimized dimensions were applied to the Study, but the FEM could not be refreshed. Review the mesh message and retry.');
    const current=rfSizingContext();
    if(studyEpoch===state.studyEpoch&&formSignature()===targetSignature&&current.assessmentSignature===targetAssessment){
      error.optimizedDimensionsApplied=true;error.definitionSignature=targetSignature;error.assessmentSignature=targetAssessment;
    }
    throw error;
  }
  if(studyEpoch!==state.studyEpoch||formSignature()!==targetSignature||rfSizingContext().assessmentSignature!==targetAssessment)
    throw Error('The Study changed while optimized properties were being regenerated. Review the current definition before applying the sizing result again.');
  installPropertyDisplay();
  if(state.panelView)setPanelDisplay(false,false);
  clearSensitivityMap();clearReserveFactorField();restoreBaseline();
  if(state.propertyDisplay){
    const settings=state.propertyDisplay.capture();
    const catalogVariables=new Map((catalog?.variables||[]).map(v=>[String(v.id),v]));
    const variables=(result.variables||[]).flatMap(v=>v.members?.length?
      v.members.map(member=>typeof member==='string'?catalogVariables.get(member):member).filter(Boolean):[v]);
    const hasShell=variables.some(v=>String(v.field_key||'').startsWith('shell.')||/skin/i.test(v.label||v.id||''));
    const hasBeam=variables.some(v=>String(v.field_key||'').startsWith('section.')||/stringer|cap|stiffener/i.test(v.label||v.id||''));
    const shellFields=['shell_thickness','face_thickness','core_thickness','areal_mass','mean_density'];
    const beamFields=['beam_area','beam_I1','beam_I2','beam_J','beam_height','beam_width','beam_flange','beam_web'];
    const keepField=(hasShell&&shellFields.includes(settings.field))||(hasBeam&&beamFields.includes(settings.field));
    state.propertyDisplay.restore({...settings,enabled:true,field:keepField?settings.field:hasShell||!hasBeam?'shell_thickness':'beam_area'});
    if(!state.propertyDisplay.contour()?.count)state.propertyDisplay.restore({...settings,enabled:true,field:'shell_thickness',materialRole:'single'});
  }
  applyContour();updateAnalysisValidity();
  meshStatus('Optimized dimensions applied. Updated FEM properties are shown in color.','current');
  log('Optimized properties are applied and the regenerated property color field is visible.','good');
  const context=rfSizingContext();
  return{applied:true,definitionSignature:targetSignature,assessmentSignature:context.assessmentSignature};
}

function syncResultsViewportWarning(){
  const note=document.getElementById('stale-results-viewport-warning');if(!note)return;
  const message=note.querySelector('span'),analyze=document.getElementById('stale-analyze-fem');
  analyze.hidden=true;
  if(reserveFactorDraftCurrent()){
    note.hidden=false;note.dataset.rfEstimate='true';message.textContent='Draft RF estimate at fixed element loads. Apply to keep these properties and rerun analysis to verify load redistribution.';return;
  }
  if(retainReserveFactorDisplay()){
    note.hidden=false;note.dataset.rfEstimate='true';
    message.textContent='Updating RFs; the last displayed assessment remains visible until the new assessment is ready.';
    return;
  }
  const estimated=state.rfField?.contour.estimated&&!state.rfField.contour.stale,warning=document.getElementById('fe-results-validity');
  note.dataset.rfEstimate=String(!!estimated);
  note.hidden=!estimated&&(!warning||warning.hidden||!state.results?.matches||!!state.sensitivityMap);
  analyze.hidden=note.hidden||!!estimated;
  analyze.disabled=!!(state.diskResults||state.workspaceBusy||state.loadingInput||state.buildingScene||state.busy||state.exportBusy||state.meshRequestInFlight||state.polling||state.solverStarting||state.sensitivityBusy||state.rfSensitivityBusy||resultsHavePendingDrafts());
  analyze.title=state.diskResults?'Open the original Study or deck to run an analysis.':'Run the selected analysis on the current model.';
  message.textContent=note.hidden?'':estimated?'Estimated RFs at fixed element loads. Rerun analysis to confirm load redistribution.':'Previous analysis \u2014 model definition has changed. Results are retained for comparison.';
}

function reserveFactorFieldState(){
  const intent=state.rfFieldIntent,pending=!!intent&&intent.studyEpoch===state.studyEpoch&&intent.analysisEpoch===state.analysisEpoch;
  return{active:!!state.rfField,pending,draft:reserveFactorDraftCurrent(),onlyBelowOne:!!(state.rfField?.request?.onlyBelowOne||pending&&intent.request.onlyBelowOne),
    message:state.rfField?.message||(pending?'The selected RF field will return when the current model and analysis have matching reserve factors. Clear field cancels this display request.':'')};
}

function reserveFactorDraftCurrent(){
  const draft=state.rfDraftField;
  if(!draft||state.rfField?.draftOwner!==draft.owner||!state.rfPropertyDrafts||state.polling||state.solverStarting||
    draft.studyEpoch!==state.studyEpoch||draft.analysisEpoch!==state.analysisEpoch||draft.meshIdentity!==state.meshIdentity)return false;
  try{return formSignature()===draft.baseSignature&&WingRFSizingEstimate.isEstimateContext(draft.context)&&
    WingStressReportData.currentContext(state.rfField.contour.report,{...draft.context,...state.rfField.request,failureMode:state.rfField.contour.report.failureMode});}catch(_){return false;}
}
function reserveFactorEstimateCurrent(contour=state.rfField?.contour){
  if(contour===state.rfField?.contour&&reserveFactorDraftCurrent())return true;
  const context=state.stressReport?.assessmentContext;
  return !!contour?.estimated&&!contour.stale&&context?.definitionSignature===state.lastEditedSignature&&
    context.studyEpoch===state.studyEpoch&&context.meshIdentity===state.meshIdentity&&
    WingRFSizingEstimate.isEstimateContext(context)&&
    WingStressReportData.currentContext(contour.report,{...context,...state.rfField.request,failureMode:contour.report.failureMode});
}

const RF_EMPTY_ELEMENT_IDS=new Set();
function retainReserveFactorDisplay(){
  if(!state.rfField||typeof WingRFFieldVisibility==='undefined')return false;
  const source=state.stressReport?.sourceContext;
  const pending=!!(state.rfSizingPending||state.stressReport?.pending||resultsHavePendingDrafts());
  return WingRFFieldVisibility.retainDuringUpdate({field:state.rfField,source,
    current:{generated:!!state.data&&!state.importedDeck&&!state.data.imported_deck,sourceUnits:!!state.importedDeck,
      studyEpoch:state.studyEpoch,meshIdentity:state.meshIdentity,layoutToken:state.data?.stiffened_panels?.layout_token,
      running:!!(state.polling||state.solverStarting)},pending,
    compatible:!state.modelDirty?formSignature()===state.modelSignature:reserveFactorSizingUpdatePending()});
}
function syncReserveFactorVisibility(){
  document.getElementById('tab-inspect')?.classList.toggle('rf-inspect-attention',!!state.rfField);
  if(!state.rfMovableStyle)state.rfMovableStyle=WingRFFieldVisibility.createMovableStyle({state});
  state.rfMovableStyle.sync(state.rfField?.contour);
  state.ribBayFilter?.refresh();
  const field=state.rfField,enabled=!!field?.request.onlyBelowOne;
  const display=field?rawContourValues():null,physical=!!display?.panelScopeIndex&&!display.stale;
  if(!enabled&&!state.ribBayFilter?.active&&!physical){
    state.rfPhysicalSourceMask=null;state.rfPhysicalView=null;state.rfPhysicalRenderer?.dispose();
    const wasActive=state.rfVisibility?.active;state.rfVisibility?.sync(null);
    if(wasActive){state.edgeVisibilityKey=null;applyBeamStyle();syncMeshEdges();state.annotations?.invalidate();}
    syncRFPanelOutlines();
    return;
  }
  if(!state.rfVisibility)state.rfVisibility=WingRFFieldVisibility.create({state,syncImported:mesh=>WingImportedRender.sync(mesh,state.layers)});
  const stale=enabled&&!retainReserveFactorDisplay()&&(field.contour.stale||(state.modelDirty&&!reserveFactorEstimateCurrent(field.contour))||state.polling||state.solverStarting||resultsHavePendingDrafts());
  const failing=enabled?(stale?RF_EMPTY_ELEMENT_IDS:field.contour.failingElementIds||RF_EMPTY_ELEMENT_IDS):null;
  let allowed=state.ribBayFilter?.combine(failing)||failing;
  if(physical&&!allowed)allowed=new Set(state.elements.keys());
  const sourceAllowed=physical?new Set([...allowed].filter(eid=>!display.scopedShellElementIds.has(eid))):allowed;
  state.rfPhysicalSourceMask=physical?sourceAllowed:null;
  const changed=state.rfVisibility.allowed!==sourceAllowed;
  state.rfVisibility.sync(sourceAllowed,{logicalAllowed:allowed,keepContext:!enabled&&!state.ribBayFilter?.active,
    ribBay:!!state.ribBayFilter?.active&&!enabled,nodes:state.ribBayFilter?.nodes});
  if(changed){state.edgeVisibilityKey=null;syncMeshEdges();state.annotations?.invalidate();}
  syncRFPanelOutlines();
}

function clearRFPanelOutlines(){
  for(const mesh of state.rfPanelOutlines?.meshes||[])mesh.dispose(false,true);
  state.rfPanelOutlines=null;
}

function syncPhysicalRFGeometry(positions=currentPositions()){
  const contour=state.rfField?rawContourValues():null;
  if(!contour?.panelScopeIndex||contour.stale||!positions||!state.root||typeof WingRFPanelRender==='undefined'){
    state.rfPhysicalRenderer?.dispose();state.rfPhysicalView=null;return;
  }
  state.rfPhysicalRenderer??=WingRFPanelRender.create({B:BABYLON,state,shellMaterial,lineMesh});
  state.rfPhysicalView=state.rfPhysicalRenderer.sync({contour,positions,onlyBelowOne:!!state.rfField.request.onlyBelowOne,
    selectedScopeKey:workspaceUI.activeTab==='inspect'&&state.selectedElement===state.rfPickedPart?.eid?state.rfPickedPart.scopeKey:undefined,selectedElement:state.selectedElement,
    allowed:state.rfVisibleElementIds,visible:element=>state.layers.get(element.group.name)?.visible!==false,
    explosion:state.panelExplosion?.active?state.panelExplosion:null,thickness:document.getElementById('shell-geometry')?.value==='thickness',
    edgesOn:!!state.layers.get('MESH_EDGES')?.visible,edgeColor:state.layers.get('MESH_EDGES')?.color});
}

function syncRFPanelOutlines({positions=currentPositions(),force=false}={}){
  if(state.rfField?.contour?.panelScopeIndex){clearRFPanelOutlines();syncPhysicalRFGeometry(positions);return;}
  state.rfPhysicalRenderer?.dispose();state.rfPhysicalView=null;
  if(!state.rfField||!state.data||!positions||!state.root||typeof WingRFPanelBoundaries==='undefined'){
    clearRFPanelOutlines();return;
  }
  const payload=state.data.stiffened_panels;
  const panels=payload?.panels||[],plainPanels=payload?.skin_buckling_panels||[];
  if(!panels.length&&!plainPanels.length){clearRFPanelOutlines();return;}
  const visible=element=>state.layers.get(element.group.name)?.visible!==false;
  const layerKey=state.data.groups.filter(group=>['quad','tria','bar'].includes(group.kind))
    .map(group=>group.name+'='+Number(state.layers.get(group.name)?.visible!==false)).join('|');
  const allowed=state.rfVisibleElementIds;
  const maskKey=allowed?[...allowed].join(','):'all';
  const thickness=document.getElementById('shell-geometry')?.value==='thickness';
  const splitProperties=!!state.panelExplosion?.active&&state.panelExplosion.by==='property';
  const poseKey=JSON.stringify([thickness,state.panelExplosion?.capture()]);
  let outlines=state.rfPanelOutlines;
  const changed=!outlines||outlines.data!==state.data||outlines.layerKey!==layerKey||outlines.maskKey!==maskKey||outlines.splitProperties!==splitProperties;
  if(!changed&&!force&&outlines.poseKey===poseKey)return;
  if(changed){
    const groups=WingRFPanelBoundaries.collect({panels,plainPanels,elements:state.elements,allowed,visible,splitProperties});
    outlines=state.rfPanelOutlines={data:state.data,layerKey,maskKey,splitProperties,groups,meshes:outlines?.meshes||[]};
  }
  outlines.poseKey=poseKey;
  // Shared panel borders are drawn once. Exploded parts retain their own
  // displaced edges because deduplication uses the final display coordinates.
  const points=[],seen=new Set();
  for(const group of outlines.groups){
    const buffer=WingRFPanelBoundaries.positions(group,{elements:state.elements,nodes:positions,
      explosion:state.panelExplosion,thickness});
    for(let i=0;i<buffer.length;i+=6){
      const a=Array.from(buffer.subarray(i,i+3)),b=Array.from(buffer.subarray(i+3,i+6));
      const ak=a.join(','),bk=b.join(','),key=ak<bk?ak+'|'+bk:bk+'|'+ak;
      if(ak!==bk&&!seen.has(key)){seen.add(key);points.push(...a,...b);}
    }
  }
  const vertices=Float32Array.from(points);
  let mesh=outlines.meshes[0];
  if(!vertices.length){for(const old of outlines.meshes)old.dispose(false,true);outlines.meshes=[];return;}
  if(mesh&&!mesh.isDisposed()&&mesh.getTotalVertices()===vertices.length/3)
    mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind,vertices,true,false);
  else{
    for(const old of outlines.meshes)old.dispose(false,true);
    mesh=lineMesh('RF_PANEL_OUTLINES',vertices,Int32Array.from({length:vertices.length/3},(_,i)=>i),'#103b73',1,false);
    mesh.metadata={wingViewHelper:true,rfPanelOutline:true,strokeWidthPx:3.5};
    mesh.doNotSerialize=true;mesh.isPickable=false;mesh.renderingGroupId=1;
    mesh.material.disableDepthWrite=true;mesh.material.zOffset=0;mesh.material.zOffsetUnits=0;
    outlines.meshes=[mesh];
  }
  mesh.metadata.panelKeys=outlines.groups.map(group=>group.key);
}

function unavailableReserveFactorField(contour,reason){
  return{...contour,byId:new Map(),colorById:new Map(),detailsById:new Map(),unavailableById:new Map(),failingElementIds:RF_EMPTY_ELEMENT_IDS,available:0,complete:false,stale:true,
    coverage:{available:0,total:contour.total,unavailable:contour.total},
    categories:[],min:0,max:contour.categorical?0:2,actualMin:null,actualMax:null,note:reason};
}

// Regeneration and analysis discard rendered data, but retain the user's field
// choice. Reapply it only after the current mesh/results have been assessed.
function rememberReserveFactorField({analysisEpoch=state.analysisEpoch,waitForAnalysis=false}={}){
  const retained=state.rfFieldIntent?.studyEpoch===state.studyEpoch?state.rfFieldIntent:null;
  const request=state.rfField?.request||retained?.request;
  if(!request){state.rfFieldIntent=null;return null;}
  return state.rfFieldIntent={request:{...request},studyEpoch:state.studyEpoch,analysisEpoch,waitForAnalysis,restoring:false};
}

function internalReserveFactorRestore(){
  return !!state.rfFieldIntent&&(state.buildingScene||state.meshRequestInFlight||state.solverStarting||state.polling);
}

async function resumeReserveFactorField(){
  const intent=state.rfFieldIntent;
  if(!intent)return false;
  if(intent.studyEpoch!==state.studyEpoch||intent.analysisEpoch!==state.analysisEpoch){state.rfFieldIntent=null;return false;}
  const ready=()=>state.rfFieldIntent===intent&&intent.studyEpoch===state.studyEpoch&&intent.analysisEpoch===state.analysisEpoch&&
    !intent.waitForAnalysis&&!state.rfField&&!!state.data&&!state.modelDirty&&!state.studyRestoring&&!state.loadingInput&&
    !state.workspaceBusy&&!state.buildingScene&&!state.meshRequestInFlight&&!state.solverStarting&&!state.polling;
  if(intent.restoring||!ready()||!state.resultCases?.size)return false;
  intent.restoring=true;
  try{
    const report=await state.stressReport?.refresh();
    if(!ready()||!report||report.stale||!report.includedCases?.length)return false;
    state.rfFieldIntent=null;
    showReserveFactorField(intent.request,{refresh:true});
    return true;
  }catch(error){
    if(state.rfFieldIntent===intent){state.rfFieldIntent=null;log('The requested RF field could not be restored: '+error.message,'warn');}
    return false;
  }finally{intent.restoring=false;}
}

function showReserveFactorField(request,{blockedReason='',refresh=false}={}){
  if(reserveFactorDraftCurrent()){
    const draft=state.rfDraftField,report=state.rfField.contour.report,input={...draft.context,...request,failureMode:report.failureMode};
    if(WingStressReportData.currentContext(report,input)){
      try{return displayReserveFactorContour(request,WingRFFieldData.project(input,report,request),{refresh:true,draftOwner:draft.owner});}
      catch(_){/* A different assessment waits for an accepted matching report. */}
    }
    return reserveFactorFieldState();
  }
  if(retainReserveFactorDisplay())return reserveFactorFieldState();
  if(state.rfSizingPending&&state.rfField)return reserveFactorFieldState();
  if(!state.data)return{active:false,message:'Create or import a model first.'};
  const failureMode=request.kind==='failure_rf'?request.failureMode:'minimum_rf';
  // Case/mode category switches and palette edits reuse the assessed report.
  // The data layer still verifies its complete input/result provenance.
  const candidates=[state.stressReport?.report,state.stressReport?.minimumReport,state.rfField?.contour.report];
  let contour;
  try{
    if(blockedReason&&state.rfField)contour=unavailableReserveFactorField(state.rfField.contour,blockedReason);
    else{
      const context={...(state.stressReport?.assessmentContext||stressReportContext()),...request,failureMode};
      const cached=candidates.find(report=>report?.failureMode===failureMode&&WingStressReportData.currentContext(report,context));
      if(!cached)throw Error('A current assessment is required to show this field.');
      contour=WingRFFieldData.project(context,cached,request);
    }
  }
  catch(error){
    if(state.rfField){state.rfField.contour=unavailableReserveFactorField(state.rfField.contour,error.message);state.rfField.message=error.message;applyContour();}
    throw error;
  }
  if(blockedReason)contour=unavailableReserveFactorField(contour,blockedReason);
  return displayReserveFactorContour(request,contour,{refresh,blockedReason});
}

// Display an already assessed report without launching any numerical work.
// Modal sizing uses this same path so colours and failing-only indices are
// replaced together, rather than leaving the old accepted frame on screen.
function displayReserveFactorContour(request,contour,{refresh=false,blockedReason='',draftOwner=null}={}){
  state.rfFieldIntent=null;
  const previous=state.rfField?.previous;
  if(!draftOwner)state.rfDraftField=null;
  contour.caseLabel=(draftOwner?'Draft estimate at fixed loads \u00b7 ':contour.estimated?'Estimated at fixed loads \u00b7 ':'')+(request.caseId==='all'?'All eligible load cases':'Load case '+request.caseId)+' · undeformed model';
  if(!previous){
    clearSensitivityMap();
    state.propertyDisplay?.setEnabled(false);
    if(state.panelView)setPanelDisplay(false);
    restoreFuelIsolation();
  }
  const message=(blockedReason||contour.stale)?blockedReason||contour.note:
    (draftOwner?'Draft estimate at fixed element loads. Apply to keep these properties and rerun analysis for redistributed loads. ':contour.estimated?'Estimated at fixed element loads. Rerun analysis for redistributed loads. ':'')+contour.name+' · '+contour.available+' / '+contour.total+' elements assessed; '+(request.onlyBelowOne?
      contour.failingElementIds.size+' assessed elements have RF < 1. Other elements are hidden; entity visibility still applies.':'gray = unassessed or inapplicable; unassessed movable shells are wireframe.');
  state.rfField={request:{...request},contour,message,...(draftOwner?{draftOwner}:{}),previous:previous||{animate:document.getElementById('animate').checked,resultsHidden:document.getElementById('results-card').hidden}};
  const localUpdate=!!previous&&refresh&&contour.estimated&&!!contour.report.incremental;
  if(!localUpdate)state.movableEditor?.redraw3D();
  document.getElementById('animate').checked=false;document.getElementById('results-card').hidden=true;
  if(!localUpdate){restoreBaseline();applyDeformation();}
  applyContour();if(!localUpdate)syncResultOverlays();
  syncReserveFactorVisibility();
  state.stressReport?.syncFieldState();syncResultsViewportWarning();
  return reserveFactorFieldState();
}

function clearReserveFactorField({render=true,preserveIntent=false}={}){
  if(!preserveIntent)state.rfFieldIntent=null;
  state.rfDraftField=null;
  clearRFPanelOutlines();
  state.rfPhysicalRenderer?.dispose();state.rfPhysicalView=null;state.rfPhysicalSourceMask=null;state.rfPickedPart=null;
  const field=state.rfField;if(!field)return{active:false,message:'RF field cleared.'};
  state.rfField=null;
  state.movableEditor?.redraw3D();
  syncReserveFactorVisibility();
  document.getElementById('animate').checked=field.previous.animate;
  document.getElementById('results-card').hidden=field.previous.resultsHidden;
  state.stressReport?.syncFieldState();
  if(render&&state.data){applyDeformation();applyContour();syncResultOverlays();}
  syncResultsViewportWarning();
  return{active:false,message:'RF field cleared.'};
}

function commitStudyNumericEdits() {
  globalThis.WingNumericInputs?.commitAll(document);
  for(const key of [...state.pendingMinimumGaugeKeys||[]]){commitMinimumGaugeEdit(key);parameterEdited(key);}
  for(const component of [...state.pendingMaterialMinimums||[]])if(commitMaterialMinimumEdit(component))parameterEdited('materials.shells');
  state.aerodynamicStudy?.commitEdits();
}

function collectParams({includeView = false, allowReserveFactorDraft = false} = {}) {
  // Saving commits any field still being edited, while live preview reads do
  // not interrupt typing or quantize untouched imported/computed values.
  if(includeView)commitStudyNumericEdits();
  if(!allowReserveFactorDraft)assertReserveFactorDraftFinished();
  readMaterialAllowables();
  state.allowablesEditor?.assertValid();
  if (state.importedDeck) return {
    model_kind: "reference", ...assessmentPolicyParameters(),
    "materials.allowables": readMaterialAllowables(),
    "jfem.timeout_minutes": readRunTimeout(),
    "jfem.output_formats": state.values?.["jfem.output_formats"] || "jrs",
    imported_deck: {
      token: state.importedDeck.token, signature: state.importedDeck.signature,
      analysis: WingImportedAnalysis.options(state.importedDeck.source?.analysis)
    }
  };
  if(state.data?.imported_deck)throw Error('Imported deck identity is unavailable. Read the deck or reopen its Study; a generated lifting surface will not be substituted.');
  state.panelTables?.assertValidDraft?.();
  state.parameterLocks?.enforce();
  state.planformInputs?.assertValidDraft();
  state.airfoilEditor?.assertValidDraft?.();
  state.loftEditor?.assertValidDraft?.();
  state.movableEditor?.assertValidDraft?.();
  state.movableStructureEditor?.assertValidDraft?.();
  state.enginesEditor?.assertValidDraft?.();
  state.supportEditor?.assertValidDraft?.();
  state.materialsEditor?.assertValidDraft?.();
  for(const editor of state.componentEditors||[])editor.assertValidDraft();
  const airfoilSelection = typeof WingAirfoils !== "undefined" ? WingAirfoils.selectionMessage?.(document) : "";
  if (airfoilSelection) throw new Error(airfoilSelection);
  state.planformEditor?.assertValidDraft?.();
  state.sparEditor?.assertValidDraft?.();
  state.leadingEdgeGaps?.assertValidDraft?.();
  state.ribEditor?.assertValidDraft?.();
  state.leadingEdgeRibEditor?.assertValidDraft?.();
  const out = {};
  const bad = [];
  for (const spec of state.schema) {
    if (spec.key === "sensitivity.settings") {out[spec.key]=state.sensitivity?.serialize() || state.values[spec.key] || "";continue;}
    if (spec.kind === "loadcases") {
      for (const c of state.loadCases) {
        if (!String(c.label === undefined ? "Load case " + c.id : c.label).trim()) bad.push("case " + c.id + " name");
        for (const [field, label, globalKey] of CASE_FIELDS) {
          if(field==='engine_thrust')continue;
          if (state.schema.find(item => item.key === globalKey)?.kind === "choice" || c[field] === undefined) continue;
          if (["follower_forces","structure_inertia"].includes(field) ? typeof c[field] !== "boolean" : c[field] === "" || !Number.isFinite(Number(c[field]))) {
            bad.push("case " + c.id + " " + label);
            if (Number(state.editingCase) === Number(c.id)) {
              const row = document.getElementById("case-row-" + field); if (row) row.classList.add("invalid");
            }
          }
        }
      }
      out[spec.key] = JSON.parse(JSON.stringify(state.loadCases)); continue;
    }
    const el = document.getElementById("p-" + spec.key);
    const row = document.getElementById("row-" + spec.key);
    if (!el) continue;
    row.classList.remove("invalid");
    let v;
    if (JSON_TABLE_KINDS.has(spec.kind)) {
      try { v = JSON.parse(el.value || "[]"); if (!Array.isArray(v)) throw new Error(); }
      catch (_) { throw new Error(spec.label + ": expected a table of parameter rows."); }
    } else if (spec.kind === "bool") {
      v = el.checked;
    } else if (spec.kind === "int" || spec.kind === "float") {
      const text = el.value.trim();
      v = readParameterInput(el,spec.key);
      if (text === "" || !Number.isFinite(v) || (spec.kind === "int" && !Number.isInteger(v)) || spec.key.startsWith("assessment.")&&v<=0) {
        row.classList.add("invalid");
        if (Number(state.editingCase) === 1) {
          const field = CASE_FIELDS.find((item) => item[2] === spec.key);
          if (field) { const visibleRow = document.getElementById("case-row-" + field[0]); if (visibleRow) visibleRow.classList.add("invalid"); }
        }
        bad.push(spec.label);
        continue;
      }
    } else {
      v = el.value.trim();
      const airfoilField = /^airfoil\.(root|tip)(_profile)?$/.exec(spec.key);
      const airfoilSource = airfoilField && document.getElementById("p-airfoil." + airfoilField[1] + "_source")?.value;
      const inactiveAirfoilField = airfoilField && (airfoilField[2] ? airfoilSource === "naca" : ["uiuc","file"].includes(airfoilSource));
      if (v === "" && !["jfem.repo", "box.internal_spars", "mesh.span_refinement", "leading_edge.disabled_bays", "fuel.disabled_bays"].includes(spec.key) && !inactiveAirfoilField) {
        row.classList.add("invalid");
        bad.push(spec.label);
        continue;
      }
    }
    out[spec.key] = v;
  }
  if (bad.length) {
    throw new Error("these fields need a value: " + bad.join(", "));
  }
  Object.assign(out,assessmentPolicyParameters());
  if(typeof WingEngineThrust!=='undefined' && state.schema.some(spec=>spec.kind==='enginethrust')) {
    out['loads.engine_thrust']=WingEngineThrust.normalize(out['loads.engine_thrust']||[],out['engines.items']||[]);
    for(const row of out['loads.cases']||[])if(row.engine_thrust!==undefined)
      row.engine_thrust=WingEngineThrust.normalize(row.engine_thrust,out['engines.items']||[]);
  }
  if (typeof WingPlanformView !== "undefined" && state.schema.some(spec => WingPlanformView.POINT_KEYS?.includes(spec.key))) {
    const planform = WingPlanformView.derive(out);
    if (!planform.valid) throw new Error("Planform: " + planform.error);
  }
  if (typeof WingSparView !== "undefined" && state.schema.some(spec => WingSparView.POINT_KEYS.includes(spec.key))) {
    const spars = WingSparView.derive(out);
    if (!spars.valid) throw new Error("Spars: " + spars.error);
  }
  out["references.items"] = state.reference ? state.reference.serialize() : state.values["references.items"] || [];
  if(includeView)out["view.drawings"]=typeof WingSVGViewport!=="undefined"?JSON.stringify(WingSVGViewport.captureAll()):state.values["view.drawings"]||"";
  if (includeView) out["view.plan_view"] = state.planView ? JSON.stringify(state.planView.capture()) : state.values["view.plan_view"] || "";
  return out;
}

/* --- server calls -------------------------------------------------------- */

const activity = () => globalThis.WingActivity;
const paintActivity = () => activity()?.yieldFrame() || Promise.resolve();
async function decodePayload(buffer) {
  await paintActivity();
  const expand=data=>data?.imported_buffers&&typeof WingImportedRender!=="undefined"?WingImportedRender.expand(data):data;
  if (typeof Worker === "undefined" || buffer.byteLength < 1024 * 1024)
    return expand(MessagePack.decode(new Uint8Array(buffer)));
  const worker = new Worker("decode-worker.js");
  try {
    return await new Promise((resolve, reject) => {
      worker.onmessage = ({data}) => {try{data.error ? reject(new Error(data.error)) : resolve(expand(data.data));}catch(error){reject(error);}};
      worker.onerror = event => reject(new Error(event.message || "Payload decoder failed"));
      worker.postMessage(buffer, [buffer]);
    });
  } finally { worker.terminate(); }
}

async function buildModelResponsive(data, options = {}, token) {
  if (!activity()) return buildModel(data, options);
  const started=performance.now();let painted=started,lastLogged="",groupCount=0;
  const body = document.getElementById("workspace-body"), wasInert = body?.inert;
  const wasBuilding=state.buildingScene;
  if (body) body.inert = true;
  state.buildingScene = true;
  try {
    for (const detail of buildModelSteps(data, options)) {
      const group=detail.startsWith("Drawing ")&&!detail.includes("fuel tank"),elapsed=performance.now()-painted;
      if(group)groupCount++;
      // Buffer/property batches are prepared off screen. Updating and painting
      // the progress DOM for every small property group needlessly slows large
      // imported decks; only publish progress at the responsive frame boundary.
      if(!group||elapsed>=12)activity().update(token, {detail:group?"Preparing geometry batch "+groupCount+" · "+data.groups.length+" property groups retained. The complete model will appear together.":detail});
      const concise=detail.replace(/ p\d+/g,"");
      if(!detail.startsWith("Drawing ")&&concise!==lastLogged){log("Viewport +"+((performance.now()-started)/1000).toFixed(2)+" s: "+concise);lastLogged=concise;}
      if(elapsed>=12){await paintActivity();painted=performance.now();}
    }
  } finally { state.buildingScene = wasBuilding; if (body) body.inert = wasInert; }
  state.lastViewportBuild={milliseconds:performance.now()-started,groups:data.groups.length,nodes:data.nodes.count,atomic:true};
  log("Viewport ready in "+((performance.now()-started)/1000).toFixed(2)+" s.","good");
  logModelDetails(data);
}

function logModelDetails(data){
  const geometryWarnings=data.geometry_warnings||[],notice=document.getElementById("model-geometry-notice");
  if(notice){notice.hidden=!geometryWarnings.length;document.getElementById("model-geometry-notice-text").textContent=geometryWarnings.map(w=>w.message).join("\n");}
  for(const warning of geometryWarnings)log("Geometry: "+warning.message,"warn");
  if(data.disk_signature){log('Archived FEM: '+data.title+'; native IDs and source-unit values retained. The original input deck is not embedded in this binary.');return;}
  const groups=data.groups||[],count=kind=>groups.filter(g=>kind.includes(g.kind)).reduce((n,g)=>n+g.count,0);
  if(data.imported_deck){
    log("Imported FEM: "+count(["quad","tria"])+" displayed shells, "+count(["bar"])+" displayed bars, "+(data.rbe3?.count||0)+" source RBE3s. Original deck cards and case control remain authoritative.");
    for(const item of data.load_cases||[]){
      const spc=item.spc,loads=item.loads;
      log("Native subcase "+item.id+" · "+item.label+"; SPC "+(spc?.selected_spc_id??item.case_control?.SPC??"none")+
        ": "+(spc?.count??"unknown")+" GRID nodes / "+(spc?.constrained_dofs??"unknown")+" constrained DOFs; "+
        (loads?.force_stations?.length||0)+" force and "+(loads?.moment_stations?.length||0)+" moment application nodes.");
      for(const warning of [...(item.warnings||[]),...(spc?.warnings||[])])log("Subcase "+item.id+": "+warning,"warn");
    }
    for(const card of data.imported_deck.unprocessed_cards||[])log("Source card "+card.name+" ("+card.count+"): "+(card.message||card.status)+". The original card is retained in the deck.","warn");
    return;
  }
  log("FEM: "+count(["quad","tria"])+" shells, "+count(["bar"])+" bars; "+(data.rbe3?.count||0)+" rib-plane aerodynamic RBE3s and "+(data.fuel_rbe3?.count||0)+" mid-bay mass RBE3s.");
  const panels=data.stiffened_panels;
  if(panels)log("Stiffened panels: "+(panels.panels?.length||0)+"; each owns shell and normal-stringer properties. Runout bars retain their fixed properties.");
  for(const item of data.load_cases||[]){
    log("Load case "+item.id+" · "+item.label+": "+(item.loads?.method||"defined loads")+(item.fuel?.enabled?"; fuel "+eng(item.fuel.mass_kg??0,4)+" kg":"")+".");
    const match=item.loads?.summary?.lift_matching;
    if(match?.enabled)log("Case "+item.id+" aircraft lift match: mass "+eng(match.aircraft_mass_kg,6)+" kg; n = "+eng(match.maneuver_factor,5)+"; half-wing target "+eng(match.target_unscaled_half_lift_N,6)+" N; after load multiplier "+eng(match.target_scaled_half_lift_N,6)+" N"+(Number.isFinite(match.alpha_solved_deg)?"; solved angle of attack "+eng(match.alpha_solved_deg,6)+" deg; residual "+eng(match.residual_N,4)+" N":"")+".");
    for(const line of item.loads?.routing_diagnostics?.log_lines||[])log("Case "+item.id+": "+line);
  }
  for(const check of data.checks||[])if(check.ok===false||check[2]===false)log("Mesh check: "+JSON.stringify(check),"warn");
}

async function loadInput(options={}) {
  if (state.workspaceBusy || state.exportBusy || state.loadingInput || state.meshRequestInFlight || state.polling || state.solverStarting || state.sensitivityBusy) return false;
  state.loadingInput = true;
  const token = activity()?.begin("Reading model definition", {detail:"The first request may compile Julia code. Please wait…"});
  cancelAutoMeshTimer();
  setBusy(state.busy);
  try {
  const res = await fetch("/api/input", { cache: "no-store" });
  const data = await res.json();
  if (!data.ok) throw new Error(data.error || "could not read the input file");
  state.schema = data.schema;
  state.materialPresets = data.material_presets || [];
  state.defaults = data.defaults || state.defaults;
  state.values = data.values;
  state.inputFile = data.input_file;
  state.studyFile = null; state.studyFileHandle = null; state.tomlFile = fileBasename(data.input_file); updateFileStatus();
  document.getElementById("input-file").textContent =
    data.input_file + "   [" + data.units + "]";
  buildForm(data.schema, data.values);
  restorePlanViewMetadata(data.values["view.plan_view"]);
  restoreDrawingsMetadata(data.values["view.drawings"]);
  if (!options.deferReferences && state.reference && state.reference.restore) await state.reference.restore(data.values["references.items"] || []);
  for (const note of data.values.section_migration_notes || []) log(note, "warn");
  state.autoMeshReady = !options.deferModel;
  state.autoMeshPending = false;
  if (!state.data || formSignature() !== state.modelSignature) {
    parameterEdited("reload");
    if(!options.deferModel)requestAutoMesh(0);
  } else {
    setModelDirty(false);
    meshStatus("Model is up to date", "current");
  }
  log("input file loaded, " + data.schema.length + " parameters", "good");
  return true;
  } finally {
    state.loadingInput = false;
    activity()?.end(token);
    setBusy(state.busy);
  }
}

async function postParams(url, params, token) {
  const id = token ? Date.now().toString(36) + "-" + Math.random().toString(36).slice(2) : null;
  let timer, stopped = false, controller,lastSequence=0;
  const operation=url.split("/").at(-1).replaceAll("_"," ");
  function reportActivity(data){
    if(data.stage)activity()?.update(token,{detail:data.stage});
    for(const event of data.events||[])if(event.sequence>lastSequence){
      log(operation+" +"+Number(event.elapsed_seconds).toFixed(2)+" s: "+event.stage);lastSequence=event.sequence;
    }
  }
  async function poll() {
    if (stopped) return;
    controller = new AbortController();
    try {
      const response = await fetch("/api/activity?id=" + id, {cache:"no-store", signal:controller.signal});
      if (response.ok) {
        const data = await response.json();
        if (!stopped)reportActivity(data);
      }
    } catch (_) { /* elapsed clock still works with an older/busy server */ }
    finally { if (!stopped) timer = setTimeout(poll, 500); }
  }
  if (id) timer = setTimeout(poll, 500);
  try {
    const response=await fetch(url, {
      method: "POST",
      headers: { "Content-Type": "application/json", ...(id ? {"X-Wing-Activity":id} : {}) },
      body: JSON.stringify(params),
    });
    stopped=true;clearTimeout(timer);controller?.abort();
    // A CPU-heavy stage may finish between polls. Fetch its bounded history so
    // the Log still documents every stage, including quick operations.
    if(id)try{const final=await fetch("/api/activity?id="+id,{cache:"no-store",signal:AbortSignal.timeout(2500)});if(final.ok)reportActivity(await final.json());}catch{}
    return response;
  } finally { stopped = true; clearTimeout(timer); controller?.abort(); }
}

async function readError(res) {
  const limit = 8192, sourceLimit = 65536;
  const bounded = value => {
    const text = String(value ?? "").replace(/[\u0000-\u0008\u000b\u000c\u000e-\u001f]/g, "").trim();
    const suffix = "\n… [response detail truncated]";
    return text.length > limit ? text.slice(0, limit - suffix.length) + suffix : text;
  };
  const status = bounded(Number.isFinite(res?.status) ? "HTTP " + res.status + (res.statusText ? " " + res.statusText : "") : "Request failed");
  const describe = (value, depth = 0) => {
    if (value === null || value === undefined) return "";
    if (typeof value !== "object") return bounded(value);
    if (depth >= 6) return bounded(JSON.stringify(value));
    if (Array.isArray(value)) return bounded(value.map(item => describe(item, depth + 1)).filter(Boolean).join("\n"));
    const parts = [];
    for (const key of ["error", "message", "detail", "details", "reason", "description", "cause"]) {
      if (Object.hasOwn(value, key)) {
        const text = describe(value[key], depth + 1);
        if (text && !parts.includes(text)) parts.push(text);
      }
    }
    if (Object.hasOwn(value, "code")) {
      const code = describe(value.code, depth + 1);
      if (code) parts.push("Code: " + code);
    }
    return bounded(parts.length ? parts.join("\n") : JSON.stringify(value, null, 2));
  };
  try {
    // Read once so non-JSON server/proxy failures retain their useful body.
    // The json-only path also supports callers that provide a response adapter.
    if (typeof res.text !== "function") return describe(await res.json()) || status;
    const raw = await res.text();
    if (!raw.trim()) return status;
    if (raw.length <= sourceLimit) {
      try { return describe(JSON.parse(raw)) || status; } catch (_) { /* plain text */ }
    }
    return bounded(raw) || status;
  } catch (_) {
    return status;
  }
}

function setBusy(on) {
  state.busy = on;
  updateAnalysisValidity();
  const disabled = on || state.sensitivityBusy || state.rfSensitivityBusy || state.workspaceBusy || state.exportBusy || state.polling || state.solverStarting || state.loadingInput || state.meshRequestInFlight;
  for (const id of ["btn-create", "btn-analyze-fem", "btn-reference", "btn-save", "btn-reload",
                    "btn-jfem", "btn-save-model", "btn-save-model-as", "btn-load-model", "btn-save-toml", "btn-load-toml", "btn-view-toml", "btn-new-study", "btn-read-reference", "btn-read-abaqus", "btn-read-results"]) {
    const button = document.getElementById(id); if (button) button.disabled = disabled;
  }
  const autosaveControl=document.getElementById("auto-save");if(autosaveControl)autosaveControl.disabled=disabled||!state.autoMeshReady;
  syncManualMeshAction();
  state.sensitivity?.refreshContext();
  if(workspaceUI.activeTab==="optimization")state.optimization?.refresh();
  state.panelTables?.refresh();
  state.solidcraftExport?.refresh();
  syncImportedModelMode(disabled);
  if(state.autosaveBusy)for(const id of ["btn-save-model","btn-save-model-as","btn-load-model","btn-save-toml","btn-load-toml","btn-new-study","btn-read-reference","btn-read-abaqus","btn-save","btn-reload"]){const button=document.getElementById(id);if(button)button.disabled=true;}
  if (!disabled) scheduleAutoMesh();
}

async function createFEM(options = {}) {
  if(state.diskResults)return false;
  if(state.importedDeck)return !!state.data;
  const automatic = options.automatic === true;
  if(automatic&&!state.autoMeshEnabled)return false;
  if (state.workspaceBusy || state.exportBusy || state.busy || state.loadingInput || state.meshRequestInFlight || state.polling || state.sensitivityBusy ||
      (state.solverStarting && !options.forSolver)) return false;
  cancelAutoMeshTimer();
  state.autoMeshPending = false;
  let params;
  try {
    params = collectParams();
  } catch (e) {
    meshStatus("Waiting for valid input: " + e.message, "invalid");
    if (!automatic) log(e.message, "err");
    return false;
  }
  const sizingView=reserveFactorSizingUpdatePending()?{request:state.rfField?.request?{...state.rfField.request}:null,element:state.selectedElement}:null;
  if(state.rfField)rememberReserveFactorField();
  const meshStudyEpoch=state.studyEpoch,meshAnalysisEpoch=state.analysisEpoch;
  const currentRequest=()=>meshStudyEpoch===state.studyEpoch&&meshAnalysisEpoch===state.analysisEpoch;
  state.meshRequestInFlight = true;
  setBusy(true);
  let signature = formSignature(params);
  log("generating the mesh…");
  meshStatus(options.forSizing ? "Updating sizing sections and estimated RFs" : automatic ? "Updating model…" : "Creating FEM…", "building");
  const t0 = performance.now();
  const token = activity()?.begin(options.forSizing?"Updating sizing estimate":"Creating FEM", {detail:options.forSizing?"Regenerating sections for reserve factors at fixed element loads":"Building the structural mesh and load-case previews…"+(!state.data?" First use may compile Julia methods.":"")});
  try {
    const res = await postParams("/api/generate", params, token);
    if(!currentRequest())return false;
    if (!res.ok) {
      const problem = await res.clone().json().catch(()=>null);
      const error = problem?.code==="panel_override_conflict" ? problem.message||problem.error : await readError(res);
      if (formSignature() === signature) {
        if(problem?.code==="mesh_quality")showMeshQualityProblem(problem);
        else meshStatus("Cannot update model: " + error, "invalid");
        log("generation failed: " + error, "err");
        if(problem?.code==="panel_override_conflict")offerPanelOverrideReview(problem,signature);
      }
      return false;
    }
    const buf = await res.arrayBuffer();
    const byteLength = buf.byteLength;
    activity()?.update(token, {detail:"Decoding mesh data…"});
    const data = await decodePayload(buf);
    if(!currentRequest())return false;
    const dt = (performance.now() - t0) / 1000;
    if (!currentRequest()||formSignature() !== signature) {
      if(!currentRequest())return false;
      const stale = formSignature() !== state.modelSignature;
      setModelDirty(stale);
      if (stale && !state.autoMeshPending) requestAutoMesh(0);
      if (!stale) meshStatus("Model is up to date", "current");
      if (!automatic) log("Newer parameter edits are queued; the previous mesh is still displayed.", "warn");
      return false;
    }
    if(automatic&&!state.autoMeshEnabled){state.autoMeshPending=false;meshStatus("Auto is off - press Create FEM", "stale");return false;}
    // The server can authenticate and retain compatible panel assignments.
    // Adopt it only after checking for newer edits, so table edits and Study
    // saves use the same physical panel identity as the generated mesh.
    const canonicalPanels = data.model_params?.["properties.panels"];
    const panelInput = document.getElementById("p-properties.panels");
    if (panelInput && Array.isArray(canonicalPanels) &&
        JSON.stringify(canonicalPanels) !== JSON.stringify(params["properties.panels"])) {
      params["properties.panels"] = canonicalPanels;
      panelInput.value = JSON.stringify(canonicalPanels);
      signature = formSignature(params);
      markStudyModified();
    }
    state.values = params;
    state.data = data;
    // Manual regeneration preserves the view just like Live mesh. An initial
    // model still fits because there is no previous baseline to preserve.
    await buildModelResponsive(data, { preserveView: options.preserveView !== false }, token);
    if(!currentRequest())return false;
    state.modelSignature = signature;
    state.geometryModelSignature=WingGeometryPreview.signature(readAuthoredGeometry());state.geometryPreview?.reconcile();
    // A pending profile/reference callback can edit inputs while the scene yields,
    // even though the form is inert. Never erase the queued newer definition.
    if (formSignature() !== signature) {
      setModelDirty(true);
      requestAutoMesh(0);
      meshStatus("Newer parameter edits queued; displayed mesh needs updating", "stale");
      return false;
    }
    setModelDirty(false);
    state.autoMeshPending = false;
    meshStatus("Model is up to date", "current");
    if(data.stiffened_panels?.override_migration?.message) {
      log(data.stiffened_panels.override_migration.message,"good");
    }
    if(sizingView){
      refreshStressReport();
      if(sizingView.request)showReserveFactorField(sizingView.request,{blockedReason:(!state.stressReport?.report||state.stressReport.report.stale)?'The edited model cannot be estimated from the retained loads. See Stress Report.':''});
      if(sizingView.element!==null&&state.elements.has(sizingView.element))showElement(sizingView.element);
    }else if(state.resultCases?.size&&!options.forSolver){
      // Rebind the retained assessment to the rebuilt viewport geometry.
      refreshStressReport();
    }
    showStats(data, byteLength, (performance.now() - t0) / 1000);
    logMeshQuality(data);
    log("mesh received: " + data.nodes.count + " nodes, " +
        totalElements(data) + " elements, " +
        (byteLength / 1024).toFixed(1) + " kB of MsgPack in " +
        dt.toFixed(2) + " s", "good");
    if (data.checks_pass) {
      log("all congruency checks passed", "good");
    } else {
      log("CONGRUENCY CHECKS FAILED, see the model panel", "err");
    }
    for(const rib of data.leading_edge?.ribs || []) if(rib.fallback) log("Leading-edge rib "+rib.rib+": "+rib.reason,"warn");
    return true;
  } catch (e) {
    if (currentRequest()&&formSignature() === signature) {
      meshStatus("Cannot update model: " + e.message, "invalid");
      log("generation failed: " + e.message, "err");
      console.error(e);
    }
    return false;
  } finally {
    activity()?.end(token);
    state.meshRequestInFlight = false;
    setBusy(false);
    if(currentRequest())resumeReserveFactorField();
    if(sizingView&&state.selectedElement!==null&&state.elements.has(state.selectedElement))showElement(state.selectedElement);
  }
}

async function writeReference() {
  if (state.busy) return;
  let params;
  try {
    params = collectParams();
  } catch (e) {
    log(e.message, "err");
    return;
  }
  setBusy(true);
  const token = activity()?.begin("Writing REFERENCE deck");
  log("writing the REFERENCE deck…");
  try {
    const res = await postParams("/api/reference", params, token);
    if (!res.ok) {
      log("write failed: " + (await readError(res)), "err");
      return;
    }
    const j = await res.json();
    showDeck(j.deck_text, j.path, j.deck_metadata);
    logMeshQuality(j);
    if(j.note)log(j.note,"warn");
    for(const file of j.files||[])log("Case "+file.case_id+" · "+file.label+" · fuel "+eng(file.fuel_percent)+"%: "+file.path,"good");
    log("wrote " + j.path, "good");
    log("  " + j.solution + ", " + j.lines + " lines, " +
        (j.bytes / 1024).toFixed(1) + " kB");
    if (!j.checks_pass) log("  note: congruency checks did not pass", "warn");
  } catch (e) {
    log("write failed: " + e.message, "err");
  } finally {
    activity()?.end(token);
    setBusy(false);
  }
}

async function saveInput() {
  if (!workspaceOperationAvailable()) return;
  let params;
  try {
    params = collectParams({includeView:true});
  } catch (e) {
    log(e.message, "err");
    return;
  }
  setBusy(true);
  const token = activity()?.begin("Saving input definition");
  try {
    const res = await postParams("/api/save_input", params);
    if (!res.ok) {
      log("save failed: " + (await readError(res)), "err");
      return;
    }
    const j = await res.json();
    if (state.reference && state.reference.markSaved) state.reference.markSaved(params["references.items"]);
    state.tomlFile=fileBasename(j.path);state.lastFileSave={method:"server",name:j.path};updateFileStatus();
    log("input file saved to " + j.path, "good");
  } catch (e) {
    log("save failed: " + e.message, "err");
  } finally {
    activity()?.end(token);
    setBusy(false);
  }
}

async function reloadInput() {
  return loadModelDefinition({name:fileBasename(state.inputFile)},{serverInput:true});
}

/* Geometry exports snapshot the created model, independent of current edits. */
function exportFECoordinates(view) {
  if (!view) return null;
  const out = new Float32Array(view.length);
  for (let i = 0; i < view.length; i += 3) { out[i] = view[i + 2]; out[i + 1] = view[i]; out[i + 2] = view[i + 1]; }
  return out;
}

async function saveViewportSVG(){
  if(!state.data)throw Error("Create the model before saving its view.");
  return workspaceOperation(async token=>{
    state.svgExportSnapshot=true;
    try{
      const collapsed=WingLegends.capture().collapsed;
      const legends=WingLegends.entries(document.getElementById("viewport-legends")).filter(entry=>!collapsed["viewport-legends:"+entry.kind]).map(entry=>{
        const scope=entry.paletteKey||entry.kind,stops=WingColorScales.stops(WingLegends.getPalette(scope),entry.min,entry.max).map(({position,color})=>({offset:position,color:WingColorScales.hex(color)}));
        const constantColor=WingColorScales.hex(fieldColor(entry.min,entry.min,entry.max,scope)||cmap(.5,scope));
        return{title:entry.title,units:entry.displayUnit||entry.unit,min:entry.min*(entry.displayFactor||1),max:entry.max*(entry.displayFactor||1),stops:entry.max>entry.min?stops:[{offset:0,color:constantColor},{offset:1,color:constantColor}],subtitle:entry.caseLabel,
          ...(entry.categories?{categories:entry.categories}: {})};
      });
      const result=await WingViewportSVG.exportScene(state.scene,state.camera,state.engine,{title:state.data.title||"JFEM-Boxer viewport",legends,
        onProgress:(fraction,message)=>activity()?.update(token,{detail:Math.round(100*fraction)+"% · "+message})});
      const name=WingWorkspace.filename(state.values["output.title"]).replace(/\.wingfem\.json$/,"-view.svg");
      WingWorkspace.downloadText(result.text,name,"image/svg+xml",document);
      log("Saved viewport projection: "+name+". Flat-color vectors; metallic reflections and textures are simplified.","good");
      for(const warning of result.warnings||[])log("SVG: "+warning,"warn");
      return result;
    }finally{state.svgExportSnapshot=false;}
  },"Saving viewport SVG");
}

async function exportGeometry(format) {
  if (state.exportBusy) return false;
  const status = document.getElementById("export-status");
  if (!state.data || typeof WingGeometryExport === "undefined") {
    if (status) status.textContent = "Create a model before exporting geometry.";
    return false;
  }
  const displayed = document.getElementById("export-state").value === "displayed";
  const radiusText = document.getElementById("export-line-radius").value.trim(), radius = radiusText ? Number(radiusText) : state.diag * .0003;
  if (!(radius > 0 && Number.isFinite(radius))) { status.textContent = "Line radius must be a positive number in metres."; return false; }
  state.exportBusy = true;
  setBusy(state.busy);
  const buttons = ["export-stl", "export-glb"].map(id => document.getElementById(id)); buttons.forEach(button => button.disabled = true);
  const token = window.WingActivity?.begin("Export " + format.toUpperCase(), { detail: "Preparing geometry", blocking: false });
  const progress = (fraction, text) => {
    const detail = Math.round(100 * fraction) + "% · " + text;
    status.textContent = detail;
    if (token) window.WingActivity?.update(token, { detail });
  };
  try {
    const data = state.data, shape = activeShape(), options = {
      scope: document.getElementById("export-scope").value, displayed,
      references: document.getElementById("export-references").checked, lineRadius: radius,
    };
    const snapshot = {
      data, diag: state.diag, nodeRadius: nodeRadius(), markerRadius: markerRadius(), constraintMarkerRadius: constraintMarkerRadius(), activeCase: state.activeCase,
      visibility: Object.fromEntries(Array.from(state.layers, ([name, layer]) => [name, layer.visible && layer.meshes.some(mesh => mesh.isEnabled())])),
      colors: Object.fromEntries((data.groups||[]).map(g => [g.name,(GROUP_STYLE[g.base_group||g.name]||{color:"#9aa6b2"}).color])),
      positions: displayed ? exportFECoordinates(currentPositions()) : null,
      rotations: displayed && shape?.rotation ? exportFECoordinates(shape.rotation) : null,
      rotationScale: displayed ? amplitude() * (animating() ? Math.sin(state.phase) : 1) : 0,
      aeroPositions: displayed ? exportFECoordinates(state.deformable.find(item => item.aero)?.buf) : null,
      analysis: resultAnalysisLabel(state.results),
      appliedLoadStations: displayed ? appliedResultLoads()?.stations : null,
      vlmForceMultiplier: Number(document.getElementById("vlm-force-scale").value) || 1,
      supportForceMultiplier: Number(document.getElementById("support-force-scale").value) || 1,
      supportForceDiameter: supportForceDiameter(),
      supportComponents: {force:supportReactionComponents("force"),moment:supportReactionComponents("moment")},
      reactions: state.activeMode < 0 && state.results?.matches && state.results.available !== false && state.results.reactions ? {
        nodes: state.results.reactions.nodes.slice(), forces: state.results.reactions.forces.slice(), moments:state.results.reactions.moments?.slice(),
      } : null,
      deformation: displayed ? { analysis: resultAnalysisLabel(state.results), case_id: state.activeCase, load_scale: state.results?.loadScale ?? 1, mode: state.activeMode >= 0 ? state.activeMode + 1 : null, scale: amplitude(), phase: animating() ? Math.sin(state.phase) : 1, active_shape: !!shape } : null,
    };
    const stale = state.modelDirty;
    if (window.WingActivity?.yieldFrame) await window.WingActivity.yieldFrame();
    snapshot.references = options.references ? await WingGeometryExport.referenceSnapshot(state.reference?.entries, options.scope === "visible", progress) : [];
    const geometry = await WingGeometryExport.collect(snapshot, options, progress);
    const blob = await WingGeometryExport[format](geometry, progress);
    const name = String(data.title || "wing-model").replace(/[^A-Za-z0-9_.-]+/g, "_").replace(/^_+|_+$/g, "").slice(0, 100) || "wing-model";
    const filename = name + (displayed ? "_displayed" : "") + "." + format;
    const url = URL.createObjectURL(blob), link = document.createElement("a"); link.href = url; link.download = filename;
    document.body.appendChild(link); link.click(); link.remove(); setTimeout(() => URL.revokeObjectURL(url), 30000);
    const triangles = geometry.parts.reduce((n, part) => n + part.positions.length / 9, 0);
    status.textContent = "Downloaded " + filename + " · " + triangles.toLocaleString() + " triangles · " + (blob.size / 1048576).toFixed(2) + " MB." +
      (stale ? " Exported the last created model; current parameter edits are not included." : "");
    log(status.textContent, "good");
    if (token) window.WingActivity?.end(token, { message: "Geometry export complete" });
    return { geometry, blob, filename };
  } catch (error) {
    status.textContent = "Export failed: " + error.message; log(status.textContent, "err");
    if (token) window.WingActivity?.end(token, { error: true, message: status.textContent });
    return false;
  } finally { state.exportBusy = false; buttons.forEach(button => button.disabled = false); setBusy(state.busy); }
}

function geometryExportHelp() {
  openHelp({ title: "Geometry export", paragraphs: [
    "All model entities exports every generated shell, full beam section, structural GRID, constraint marker, RBE3 spider and reference node, aerodynamic loft, fuel envelope and each load case's VLM panels, panel-force arrows and applied force/moment glyphs. Available constraint reactions for the selected static solution are included. Hidden layers are included. Imported reference geometry is included unless you clear its checkbox.",
    "Visible layers exports the enabled model layers and the selected load case. Beams always use their physical section dimensions and orientation, even when the viewport uses lines. Undeformed is the default; Displayed deformation captures the selected solution, magnification and current animation phase. Fuel and VLM remain at their original geometry, as in the viewer.",
    "STL stores triangulated surfaces in FE global XYZ and metres. Shell thickness is not extruded. Spiders and force/moment glyphs become small tubes using Line radius; nodes and constraints use the display marker sizes, with Line radius as their minimum. STL has no colors or IDs and the combined model is not a watertight manufacturing solid.",
    "GLB keeps component colors, separate groups, properties and triangle-to-element/GRID IDs in glTF extras. FE XYZ mesh coordinates are stored in metres; a proper root rotation supplies standard glTF Y-up placement without mirroring. Reference transforms are included. Labels, local-axis helpers, duplicate wireframes, selection halos and comparison ghosts are excluded. Result colors are not exported.",
    "STL and GLB exports use the last created model. If parameters are waiting for a rebuild, the download status says so.",
    "Create in SolidCraft uses the current Study definition to build named closed CAD bodies through the local MCP bridge. It works before FEM generation and offers structural members, symmetry mirroring and movable-surface hinge deflections. A new SolidCraft window shows the model, and the saved native document path is displayed below the button."
  ] });
}

/* Study/TOML files are separate from the explicitly overwritten server input. */
function fileBasename(path) { return String(path || "").split(/[\\/]/).pop(); }
// The panel title bar already names the open tool ("Geometry / Planform"). When the first
// heading of the open panel repeats that name, its help and lock buttons move into the title
// bar and the heading row is not shown, so the name appears once and the form starts higher.
// A heading with a different name stays where it is.
function syncWorkspaceHeading() {
  const slot = document.getElementById("workspace-title-tools"), title = document.getElementById("workspace-title");
  if (!slot || !title) return;
  const merged = workspaceUI.mergedHeading;
  if (merged) {
    if (merged.heading.isConnected) for (const node of merged.nodes) if (node.parentElement === slot) merged.heading.append(node);
    merged.heading.classList.remove("title-merged");
  }
  workspaceUI.mergedHeading = null; slot.replaceChildren();
  const name = title.textContent.split(" / ").pop().trim().toLowerCase();
  if (!name) return;
  for (const panel of document.querySelectorAll('#workspace-content [data-workspace-panel="' + workspaceUI.activeTab + '"]')) {
    if (panel.hidden) continue;
    const heading = panel.querySelector(":scope > .parameter-heading");
    if (!heading || heading.hidden) continue;
    if ((heading.querySelector("h2")?.textContent || "").trim().toLowerCase() !== name) return;
    const nodes = Array.from(heading.children).filter((node) => node.tagName !== "H2");
    slot.append(...nodes); heading.classList.add("title-merged");
    workspaceUI.mergedHeading = { heading, nodes };
    return;
  }
}
function markStudyModified() {
  if (state.loadingInput || state.studyRestoring) return;
  state.studyRevision++;
  if (!state.studyDirty) {state.studyDirty = true; updateFileStatus();}
  state.autosave?.changed();
}
// View preferences are included when a Study is explicitly saved, but only
// definition edits (geometry, properties, loads, notes, etc.) dirty its indicator.
function markStudyViewModified() {
  if (state.loadingInput || state.studyRestoring || state.temporaryHideChanging) return;
  state.studyViewRevision++;
}
function markStudySaved(revision = state.studyRevision) {
  state.studyDirty = revision !== state.studyRevision || resultsHavePendingDrafts(); updateFileStatus();
  state.autosave?.changed();
}
function updateFileStatus() {
  const status=document.getElementById("study-file-status"),saved=document.getElementById("file-save-status"),server=document.getElementById("server-input-path");
  const saveButton=document.getElementById("btn-save-model");
  if (saveButton) {
    const dirty=state.studyDirty || resultsHavePendingDrafts();
    saveButton.dataset.saved=String(!dirty);
    saveButton.title=(dirty ? "Unsaved definition changes. " : "Study definition saved. ")+(state.studyFileHandle ? "Save to "+state.studyFile+". Use Save Study as… to choose another file." : "Choose a filename and folder for this Study. If the browser picker is unavailable, a system Save dialog lets you choose the folder.")+" Camera and display changes do not change this indicator; saving still includes their current settings.";
    saveButton.setAttribute("aria-description",dirty ? "Unsaved changes" : "Study saved");
  }
  if(state.diskResults){if(status)status.textContent="Stored results: "+state.diskResults.name+" · read-only";if(saveButton){delete saveButton.dataset.saved;saveButton.title="A .jfem binary contains archived results. Open its source deck or Study to edit and save the model.";}return;}
  if (status) {
    status.textContent="Study: "+(state.studyFile || "unsaved")+" · TOML: "+(state.tomlFile || "none selected")+(state.studyDirty ? " · Unsaved changes" : " · Saved");
    status.setAttribute("data-saved",String(!state.studyDirty));
    status.title = state.studyDirty ? "The Study definition has unsaved changes. Saving TOML does not save the complete Study." : "The Study definition was loaded or saved successfully. Camera and display changes do not affect this status; Save Study includes their current settings.";
  }
  if (server) server.textContent=state.inputFile || "Reading server input path…";
  if (saved && state.lastFileSave) {
    const file=state.lastFileSave;
    saved.textContent=file.method==="native" ? "Last save: "+file.path : file.method==="browser" ? "Last save: browser recovery copy "+file.name : file.method==="picker" ? "Last save: selected file "+file.name : file.method==="server" ?
      "Last save: server input "+file.name : "Last save: download requested for "+file.name;
    saved.title=file.method==="native" ? file.path : file.method==="browser" ? "Saved persistently in this browser, available in Open existing study. This does not update a disk file. Use Save Study to export a portable file." : file.method==="picker" ? "The browser reports the filename, not the full folder path." :
      file.method==="server" ? file.name : "Your browser download settings choose the folder. Enable ‘Ask where to save each file’ to select a location.";
  }
}
function recordFileSave(destination,kind,revision = state.studyRevision) {
  state.lastFileSave={method:destination.method,name:destination.name,path:destination.path||destination.handle?.path};
  if (kind==="study") state.studyFile=destination.name; else state.tomlFile=destination.name;
  if (kind==="study") markStudySaved(revision);
  updateFileStatus();
  if (destination.method==="download") log((destination.guidance || "Download requested.")+" Browser download settings choose the folder; enable ‘Ask where to save each file’ to choose a location.","warn");
}
function workspaceOperationAvailable() {
  return !state.autosaveBusy && !state.workspaceBusy && !state.exportBusy && !state.busy && !state.loadingInput && !state.meshRequestInFlight &&
    !state.polling && !state.solverStarting && !state.sensitivityBusy && !state.reference?.loading && !state.reference?.saving &&
    !state.reference?.isInteracting();
}

function sensitivityOperationContext() {
  const pendingDrafts=resultsHavePendingDrafts();
  let invalidDefinition=false,definitionChanged=false;
  try{definitionChanged=!!state.data&&formSignature()!==state.modelSignature;}catch(_){invalidDefinition=true;}
  const dirty=!!state.modelDirty||pendingDrafts||definitionChanged||invalidDefinition;
  const blockedReason=state.diskResults?'Stored .jfem results do not contain the solver input needed for sensitivities. Open the original deck or Study.':state.importedDeck?.source_format==='abaqus'?'Sensitivity analysis is not available for Abaqus input files yet. Static and modal analyses are available through FE Analysis.':state.sensitivityBusy?'A sensitivity analysis is running. Wait for it to finish, or use Stop sensitivity.':
    state.polling||state.solverStarting?'JFEM is running or starting. Wait for the analysis to finish before starting sensitivity.':
    state.meshRequestInFlight?'Creating FEM. Sensitivity properties will refresh when the mesh is ready.':
    state.loadingInput||state.workspaceBusy?'A Study or model file operation is in progress. Wait for it to finish.':
    state.autosaveBusy?'Autosave is writing the Study. Property editing remains available; this operation resumes when saving finishes.':
    state.exportBusy?'A model export is in progress. Wait for the export to finish.':
    state.reference?.loading||state.reference?.saving?'Reference geometry is loading or saving. Wait for it to finish.':
    state.reference?.isInteracting()?'Finish moving the reference geometry before starting sensitivity.':
    state.busy?'A model operation is in progress. Wait for it to finish.':'';
  return{ready:!!state.data,dirty,pendingDrafts,signature:state.modelSignature,meshIdentity:state.meshIdentity,catalogVisible:workspaceUI.activeTab==='sensitivity',
    blocked:!!blockedReason,blockedReason,working:!!(state.sensitivityBusy||state.polling||state.solverStarting||state.meshRequestInFlight||state.loadingInput||state.workspaceBusy||state.exportBusy||state.reference?.loading||state.reference?.saving||state.busy),
    dirtyReason:pendingDrafts?'Property-table edits are not applied yet. Finish or discard the highlighted drafts, then create the FEM.':
      invalidDefinition?'Some model fields are incomplete or invalid. Correct them before creating the FEM.':''};
}

function installOptimization(){
  if(state.optimization||typeof WingOptimization==='undefined')return;
  document.getElementById('btn-max-optimization').onclick=()=>
    setWorkspaceMaximized(workspaceUI.maximizedTab==='optimization'?null:'optimization');
  state.optimization=WingOptimization.install({
    document,context:()=>({...rfSizingContext(),unavailable:state.importedDeck||state.diskResults?
      'Optimization requires a generated Boxer Study with editable physical dimensions. Open that Study to continue.':''}),
    readParams:()=>collectParams(),
    rebuild:()=>createFEM({preserveView:true}),
    request:async(action,body,id)=>{
      const path='/api/optimization/'+action;
      const response=body?await postParams(path,body):await fetch(path+'?id='+encodeURIComponent(id),{cache:'no-store'});
      if(!response.ok)throw Object.assign(Error(await readError(response)),{status:response.status});
      return response.json();
    },
    onBusy:on=>{state.rfSensitivityBusy=on;setBusy(on);},
    onStart:()=>beginAnalysisResults('structural optimization',{source:'optimization'}),
    onApply:applyOptimizedDesign,onLog:log,onEdit:markStudyModified,
    inspected:key=>key==='grid'?state.nodeIds?.[state.selectedNode]:state.selectedElement,
    openLog:()=>activateWorkspaceTab('log')
  });
}

function installSensitivity() {
  if(state.sensitivity || typeof WingSensitivity==="undefined")return;
  state.sensitivity=WingSensitivity.create(document.getElementById("sensitivity-editor"),{
    context:sensitivityOperationContext,
    cases:()=>modelCases(),
    onEdit:text=>{state.values["sensitivity.settings"]=text;markStudyModified();refreshSensitivityMapCard();updateAnalysisValidity();},
    inspected:target=>target==="node_id"&&state.selectedNode!==null ? Number(state.nodeIds[state.selectedNode]) : target==="element_id" ? state.selectedElement : null,
    onInspect:()=>{state.geometryTools?.cancel();if(workspaceUI.maximizedTab)setWorkspaceMaximized(null);},
    catalog:async()=>{
      const context=sensitivityOperationContext();
      if(context.blocked||context.dirty||!context.ready)throw Error(context.blockedReason||context.dirtyReason||"Create the current FEM before reading sensitivity properties.");
      const parameters=collectParams(),signature=state.modelSignature,meshIdentity=state.meshIdentity,token=activity()?.begin("Reading sensitivity properties");setBusy(true);
      try{const response=await postParams("/api/sensitivity/catalog",{parameters},token);if(!response.ok)throw Error(await readError(response));return{...await response.json(),imported:!!state.importedDeck,model_signature:signature,mesh_identity:meshIdentity};}
      finally{activity()?.end(token);setBusy(false);}
    },
    rebuild:()=>createFEM({preserveView:true}),
    listRuns:()=>savedSensitivityRequest("list",{}),
    loadRun:async id=>{
      const signature=state.modelSignature,analysisEpoch=state.analysisEpoch;
      const data=await savedSensitivityRequest("load",{run_id:id});
      if(analysisEpoch!==state.analysisEpoch)throw Error('A new analysis superseded this saved sensitivity result.');
      acceptSensitivityResult(data.result,signature,{...data,run_id:id});
      await autoLoadSensitivityBaseline(data.result,{...data,run_id:id});
      return {...data,signature,matches:!!data.compatibility?.is_current,historical:!data.compatibility?.is_current};
    },
    onVisualize:showSensitivityMap,
    onResultChanged:()=>{refreshSensitivityMapCard();updateAnalysisValidity();},
    onShowBaseline:showSensitivityBaseline,
    onDownloadBaseline:downloadSensitivityBaseline,
    onClearVisualization:clearSensitivityMap,
    run:startSensitivity,
    cancel:async()=>{if(!state.sensitivityJob)return;const response=await fetch("/api/sensitivity/stop?job="+encodeURIComponent(state.sensitivityJob),{method:"POST"});if(!response.ok)throw Error(await readError(response));await pollSensitivity();},
    download:text=>WingWorkspace.downloadText(text,"sensitivity-results.csv","text/csv;charset=utf-8",document),
  });
  if(typeof WingSensitivityTables!=="undefined"){
    state.sensitivityTables=WingSensitivityTables.connect({readSnapshot:()=>{
      const current=!!state.data&&!state.modelDirty&&!resultsHavePendingDrafts()&&state.sensitivityMeta?.signature===state.modelSignature;
      const setupChanged=state.sensitivity?.isSetupCurrent?.()===false;
      const compatibility={...state.sensitivityMeta?.compatibility,...(!current?{is_current:false,topology_match:false,map_allowed:false}:{})};
      if(setupChanged){compatibility.is_current=false;compatibility.reasons=[...(compatibility.reasons||[]),"Sensitivity selection or response changed. Run sensitivity to calculate the newly selected local properties; this table retains the recorded run."];}
      return{result:state.sensitivityResult,scope:state.sensitivityMeta?.scope,sourcePath:state.sensitivityMeta?.source_path,
        compatibility,
        panels:current?state.data?.stiffened_panels?.panels||[]:[]};
    },onError:message=>log(message,"error")});
    state.sensitivityTables.installButton(document.getElementById("sensitivity-csv").parentElement);
    const button=document.createElement("button");button.id="sensitivity-open-data-table";button.type="button";button.className="mini panel-table-open";button.textContent="Open sensitivity table ↗";
    button.onclick=()=>state.sensitivityTables.open();document.getElementById("sensitivity-map-actions").append(button);
  }
  document.getElementById("sensitivity-map-show").onclick=()=>showSensitivityMapSelection();
  document.getElementById("sensitivity-map-choose-run").onclick=()=>{
    activateWorkspaceTab("sensitivity");
    const saved=document.querySelector("#sensitivity-editor .sensitivity-saved");
    if(saved){saved.open=true;saved.scrollIntoView({block:"start"});document.getElementById("sensitivity-saved-select")?.focus();}
  };
  for(const id of ["sensitivity-map-property","sensitivity-map-change","sensitivity-map-metric","sensitivity-map-mode","sensitivity-field-family","sensitivity-field-quantity","sensitivity-visible-range"]){
    document.getElementById(id).onchange=()=>{refreshSensitivityMapCard();if(state.sensitivityMap)showSensitivityMapSelection();};
  }
  document.getElementById("btn-max-sensitivity").onclick=()=>setWorkspaceMaximized(workspaceUI.maximizedTab==="sensitivity"?null:"sensitivity");
  document.getElementById("btn-help-sensitivity").onclick=()=>openHelp({title:"Sensitivity analysis",paragraphs:[
    "Create the FEM, choose Analysis / Sensitivity, and read its properties. Wildcard examples (replace these words with your own): P* or P_ matches names starting with P; *skin* matches names containing skin; *bar*lower* matches bar followed by lower. Text is a literal filter; Regex accepts a case-insensitive regular expression, for example upper.*thickness|spar. Add matches retains selections from earlier filters; Remove matches removes only matching selected variables. Clear filter leaves selections unchanged. Invalid expressions are shown beside the filter. Select an enabled case, a scalar objective and active property variables. Use Inspect to find node or element IDs. Shell components follow displayed local axes; z1/z2 recover toward negative/positive local z (outer ply midpoints for sandwich shells).",
    "When Run sensitivity is unavailable, its inline message explains the reason and provides a recovery action where possible. Finish property-table drafts before updating the FEM. A previously read property list refreshes automatically when you return to Sensitivity after a mesh rebuild; selected variables are kept. This refresh never starts an analysis. A changed model response arriving late is discarded. Missing properties require explicit removal from the selection. An unavailable idle action uses a blocked cursor; a progress cursor means an operation is actually running.",
    "The default is an analytic discrete adjoint. One baseline analysis supplies the state; one shared transpose adjoint supplies static-response derivatives for all selected variables. Modal eigenvalues use the baseline mode directly; buckling includes an adjoint for the static preload. No perturbed forward solutions are used.",
    "Analytic mode differentiates the actual native element formulas using exact chain rules and automatic differentiation, including stiffness, mass, inertia loads, T-section offsets and explicit stress recovery. It uses no property perturbations or finite-difference step. Each property still needs its affected element derivatives and contractions. Unsupported formulations fail explicitly. The separate legacy operator-difference option retains property steps and an optional half-step comparison for checking earlier calculations.",
    "Choose Analysis independently of the scalar response: SOL101 offers displacement and stress, SOL103 modal eigenvalues, SOL105 buckling factors with fixed-direction preload, and SOL106 displacement at the converged full-load nonlinear state. The current model catalogue controls which analyses, responses and load cases are eligible and explains unavailable choices. Nonlinear stress derivatives are not supported. This sensitivity choice is saved in the Study and does not change the ordinary FE Analysis selection. Repeated eigenvalues and nondifferentiable response branches are reported explicitly. Connectivity and property IDs remain fixed; inactive property defaults are excluded from the catalog.",
    "Completed results include a ranked chart and first-order response estimates for a proposed percentage change in each property. Open saved runs to inspect earlier analyses without rerunning them. Show sensitivity field opens a Results contour of df/dp or normalized p/f times df/dp for a property family. Elements governed by the same property share its derivative; overlapping variables and unavailable derivatives remain gray. The separate property-effect preview shows the first-order response change for one property. These are derivatives of the selected scalar response, not newly solved element stresses. Skins and Stringers open separate panel tables with stringers as rows, rib bays as columns and matching P numbers. Blank cells inherit defaults. Select Panel skins or Panel stringers variables to compute independent panel derivatives, including inherited values; these take precedence over shared-default derivatives in the field. Show baseline case displays the retained original solution as an ordinary Results analysis variant; downloads include its deck and physical result fields, never operator samples. Historical results remain readable, but mapping requires matching geometry and property definitions. Setup is saved in Study and TOML. Save results CSV exports the derivative table. Existing ordinary analysis results remain available."
  ]});
}

async function savedSensitivityRequest(action,extra) {
  if(!workspaceOperationAvailable())throw Error("Finish the active operation before opening saved sensitivity results.");
  const model=state.data,signature=state.modelSignature,parameters=collectParams(),token=activity()?.begin(action==="list"?"Finding saved sensitivity runs":"Opening sensitivity results");
  try{
    const response=await postParams("/api/sensitivity/saved/"+action,{parameters,...extra},token);if(!response.ok)throw Error(await readError(response));
    const data=await response.json();
    // These lightweight requests do not lock the Study. Never install an old
    // model's saved results while a replacement deck is loading or afterwards.
    if(state.data!==model||state.modelSignature!==signature||state.workspaceBusy)throw Error("The model changed while saved sensitivity data were being read. The obsolete response was discarded.");
    return data;
  }
  finally{activity()?.end(token);}
}

function acceptSensitivityResult(result,signature,metadata={}) {
  clearSensitivityMap();
  const same=!!state.data&&!state.modelDirty&&signature===state.modelSignature;
  const caseId=Number(result.case_id??result.request?.case_id),currentVersion=state.data?.load_cases?.find(c=>Number(c.id)===caseId)?.loads?.load_application_version||state.data?.loads?.load_application_version;
  const versionMatch=typeof result.load_application_version==="string"&&!!result.load_application_version&&result.load_application_version===currentVersion;
  state.sensitivityResult=result;
  state.sensitivityMeta={...metadata,signature,meshIdentity:signature===state.modelSignature?state.meshIdentity:null,scope:metadata.scope||result.scope,compatibility:metadata.compatibility||result.compatibility||
    {map_allowed:same,model_match:same,topology_match:same,load_application_match:versionMatch,is_current:same&&versionMatch,reasons:versionMatch?[]:["This run uses an earlier structural-property or load formulation; rerun sensitivity for the current model."]}};
  const select=document.getElementById("sensitivity-map-property");select.replaceChildren();
  for(const item of WingSensitivityResults.rankEffects(result,1)){
    const option=document.createElement("option");option.value=item.row.id;option.textContent=item.label;select.append(option);
  }
  document.getElementById("sensitivity-map-change").value="1";
  document.getElementById("sensitivity-map-mode").value="field";
  const families=document.getElementById("sensitivity-field-family");families.replaceChildren();
  for(const field of WingSensitivityMap.fields(result,state.sensitivityMeta.scope)){
    const option=document.createElement("option");option.value=field.key;option.textContent=field.label;families.append(option);
  }
  refreshSensitivityMapCard();
  updateAnalysisValidity();
}

function sensitivityMappingAllowed(){return !!state.sensitivityResult&&!!state.data&&!state.modelDirty&&!resultsHavePendingDrafts()&&
  state.sensitivityMeta?.signature===state.modelSignature&&(state.sensitivityMeta?.meshIdentity===undefined||state.sensitivityMeta.meshIdentity===state.meshIdentity)&&!!state.sensitivityMeta?.compatibility?.map_allowed;}

function refreshSensitivityMapCard(){
  state.sensitivityTables?.refresh();
  const result=state.sensitivityResult,controls=document.getElementById("sensitivity-map-controls");if(!controls)return;
  controls.hidden=!result;
  const status=document.getElementById("sensitivity-map-status");if(!result){status.textContent="";return;}
  const base=WingSensitivityResults.baseline(result),row=result.rows?.find(r=>r.id===document.getElementById("sensitivity-map-property").value);
  const change=Number(document.getElementById("sensitivity-map-change").value),effect=WingSensitivityResults.rowEffect(result,row,change);
  const historical=!state.sensitivityMeta?.compatibility?.is_current||state.modelDirty||resultsHavePendingDrafts()||state.sensitivityMeta?.signature!==state.modelSignature;
  const fieldMode=document.getElementById("sensitivity-map-mode").value==="field";
  for(const id of ["sensitivity-property-row","sensitivity-change-row","sensitivity-metric-row"])document.getElementById(id).hidden=fieldMode;
  for(const id of ["sensitivity-field-row","sensitivity-field-quantity-row","sensitivity-visible-row"])document.getElementById(id).hidden=!fieldMode;
  document.getElementById("sensitivity-map-summary").textContent=(historical?"Historical run · ":"")+(result.case_label||"Case "+(result.case_id||result.request?.case_id||""))+" · "+WingSensitivityResults.objectiveLabel(result)+" · baseline "+WingResultDisplay.stressText(base.value,base.unit||"",WingSensitivityResults.format);
  const estimate=document.getElementById("sensitivity-map-estimate");
  estimate.textContent=effect.valid?"Predicted response change: "+WingResultDisplay.stressText(effect.deltaResponse,effect.responseUnit,WingSensitivityResults.format)+(effect.percentOfBaseline!==null?" ("+WingSensitivityResults.format(effect.percentOfBaseline)+"%)":"")+" · predicted response: "+WingResultDisplay.stressText(effect.predictedResponse,effect.responseUnit,WingSensitivityResults.format)+" · first-order estimate.":effect.reason;
  let fieldError="";
  if(fieldMode){try{const c=selectedSensitivityField();estimate.textContent=c.field.rows.length+" property derivatives mapped onto "+c.byId.size+" elements. "+c.note;}catch(error){fieldError=error.message;estimate.textContent=fieldError;}}
  const show=document.getElementById("sensitivity-map-show");show.textContent=fieldMode?"Show sensitivity field":"Show property effect on model";
  show.disabled=!sensitivityMappingAllowed()||(fieldMode?!!fieldError:!effect.valid||!state.sensitivityMeta?.scope?.variables?.[row?.id]?.eids?.length);
  const reasons=state.sensitivityMeta?.compatibility?.reasons||[];
  const setupChanged=state.sensitivity?.isSetupCurrent?.()===false;
  status.textContent=(!sensitivityMappingAllowed()?"Mapping unavailable: open the matching Study, create its FEM, and reopen the saved run. ":"")+
    (historical&&!reasons.length?"Historical result; review the recorded model and load convention. ":"")+reasons.join(" ")+
    (setupChanged?" Sensitivity setup changed. These values and colors describe the recorded response above, not the newly selected objective or variables. The physical FE baseline remains valid.":"");
  status.classList.toggle("sensitivity-error",historical||!sensitivityMappingAllowed());
  status.classList.toggle("model-warning",setupChanged);
  refreshSensitivityDisplayButtons();
}

function showSensitivityMapSelection(){
  if(document.getElementById("sensitivity-map-mode").value==="field")return showSensitivityField();
  const row=state.sensitivityResult?.rows?.find(r=>r.id===document.getElementById("sensitivity-map-property").value);
  return showSensitivityMap(state.sensitivityResult,row,{changePercent:Number(document.getElementById("sensitivity-map-change").value),metric:document.getElementById("sensitivity-map-metric").value});
}

function selectedSensitivityField(){return WingSensitivityMap.buildField(state.sensitivityResult,state.sensitivityMeta?.scope,
  document.getElementById("sensitivity-field-family").value,document.getElementById("sensitivity-field-quantity").value);}

function updateSensitivityVisibleRange(contour){
  if(contour?.kind!=="sensitivity_field")return;
  const visibleOnly=document.getElementById("sensitivity-visible-range")?.checked;
  const values=[];
  for(const [eid,value]of contour.byId){
    const element=state.elements.get(eid);
    if(visibleOnly&&(!element||!state.layers.get(element.group.name)?.visible))continue;
    values.push(value);
  }
  const {min,max,count}=WingSensitivityMap.valueRange(values);
  contour.min=min;contour.max=max;contour.visibleCount=count;
  contour.baseNote??=contour.note;
  contour.note=contour.baseNote+(visibleOnly?" Color range uses "+count+" visible elements.":"");
}

function showSensitivityField(){
  if(!sensitivityMappingAllowed())throw Error("Create the matching FEM and reopen the sensitivity run before displaying a field.");
  const contour=selectedSensitivityField();displaySensitivityContour(contour);
}

function showSensitivityMap(result,row,options={}){
  if(result!==state.sensitivityResult||!row||!sensitivityMappingAllowed())throw Error("Open the matching Study and create its FEM, then reopen the saved run before mapping property effects.");
  if(options.mode==="field"){
    document.getElementById("sensitivity-map-mode").value="field";
    const field=WingSensitivityMap.fields(result,state.sensitivityMeta.scope).find(field=>field.rows.some(r=>r.id===row.id));
    if(field)document.getElementById("sensitivity-field-family").value=field.key;
    return showSensitivityField();
  }
  document.getElementById("sensitivity-map-mode").value="preview";
  const change=options.changePercent??1,metric=options.metric||document.getElementById("sensitivity-map-metric").value;
  const contour=WingSensitivityMap.build(result,row,state.sensitivityMeta.scope,change,metric);
  document.getElementById("sensitivity-map-property").value=row.id;document.getElementById("sensitivity-map-change").value=change;
  document.getElementById("sensitivity-map-metric").value=metric;
  displaySensitivityContour(contour);
}

function displaySensitivityContour(contour){
  clearReserveFactorField();
  state.propertyDisplay?.setEnabled(false);
  if(state.panelView)setPanelDisplay(false);
  restoreFuelIsolation();
  if(!state.sensitivityMeta.compatibility.is_current&&!contour.caseLabel?.startsWith("Historical · "))contour.caseLabel="Historical · "+contour.caseLabel;
  const previous=state.sensitivityMap?.previous||{animate:document.getElementById("animate").checked,
    resultsHidden:document.getElementById("results-card").hidden,overlays:new Map()};
  state.sensitivityMap={contour,previous};
  restoreHistoricalBaselineOverlays();
  refreshAppliedLoadLayers();
  document.getElementById("animate").checked=false;document.getElementById("results-card").hidden=true;
  const entering=workspaceUI.activeTab!=="sensitivityresults";
  restoreBaseline();applyContour();syncResultOverlays();suppressSensitivityOverlays();refreshSensitivityMapCard();activateWorkspaceTab("sensitivityresults");
  if(entering)document.getElementById("sensitivity-map-card").scrollIntoView({block:"start"});
}

function suppressSensitivityOverlays(){
  const map=state.sensitivityMap;if(!map)return;
  // Reactions belong to an ordinary solution. VLM contours and applied loads
  // describe the explicitly selected undeformed load case and remain usable.
  let changed=false;
  for(const name of ["SUPPORT_FORCES","SUPPORT_MOMENTS","FUEL_INERTIA"]){
    const layer=state.layers.get(name);if(!layer)continue;
    if(!map.previous.overlays.has(name))map.previous.overlays.set(name,{visible:layer.visible,meshes:new Map(layer.meshes.map(mesh=>[mesh,mesh.isEnabled()]))});
    changed=changed||layer.visible;layer.visible=false;
    for(const mesh of layer.meshes)if(mesh.isEnabled())mesh.setEnabled(false);
    const checkbox=document.getElementById("layer-"+name);if(checkbox)checkbox.checked=false;
  }
  if(changed)updateViewportLegends();
}

function clearSensitivityMap(){
  const map=state.sensitivityMap;if(!map)return;
  state.sensitivityMap=null;
  document.getElementById("animate").checked=map.previous.animate;
  document.getElementById("results-card").hidden=map.previous.resultsHidden;
  for(const [name,previous]of map.previous.overlays){
    const layer=state.layers.get(name);if(!layer)continue;layer.visible=previous.visible;
    for(const mesh of layer.meshes)mesh.setEnabled(previous.meshes.get(mesh)??previous.visible);
    const checkbox=document.getElementById("layer-"+name);if(checkbox)checkbox.checked=previous.visible;
  }
  if(state.data){refreshAppliedLoadLayers();applyContour();applyVlmContour();applyDeformation();syncResultOverlays();syncLayerGroupControls();}
  refreshSensitivityMapCard();
}

function sensitivityRunHandle(result,context={}){
  const metadata=result===state.sensitivityResult?{...state.sensitivityMeta,...context}:context;
  if(metadata.run_id)return{run_id:metadata.run_id};
  if(metadata.job)return{job:metadata.job};
  const path=metadata.source_path||metadata.sourcePath||result?.source_path;
  const id=path?.replaceAll("\\","/").split("/").at(-2);
  if(id&&/^sensitivity_[A-Za-z0-9_]+$/.test(id))return{run_id:id};
  throw Error("Reopen the saved sensitivity run to locate its baseline files.");
}

async function showSensitivityBaseline(result,context,options={}){
  if(!workspaceOperationAvailable()||state.modelDirty||resultsHavePendingDrafts()||!state.data)throw Error("Create the matching FEM and finish the current operation first.");
  const signature=state.modelSignature,analysisEpoch=state.analysisEpoch,parameters=collectParams(),handle=sensitivityRunHandle(result,context);
  const token=activity()?.begin("Loading sensitivity baseline",{detail:"Reading the original solved load case, without another solve"});setBusy(true);
  try{
    const response=await postParams("/api/sensitivity/baseline",{parameters,...handle},token);if(!response.ok)throw Error(await readError(response));
    const payload=await decodePayload(await response.arrayBuffer());
    if(analysisEpoch!==state.analysisEpoch)throw Error('A new analysis superseded this sensitivity baseline.');
    if(state.modelDirty||state.modelSignature!==signature||payload.node_count!==state.data.nodes.count||payload.compatibility?.map_allowed!==true)throw Error("The sensitivity baseline does not match the displayed FEM.");
    clearSensitivityMap();clearReserveFactorField();if(state.panelView)setPanelDisplay(false);restoreFuelIsolation();
    state.resultCases??=new Map();let selected;
    for(const c of payload.load_cases||[]){
      const baseline=decodeResultCase(c,payload,signature);if(!baseline.matches)throw Error("Baseline parameters no longer match the Study.");
      const id=Number(c.physical_case_id??c.id),old=state.resultCases.get(id);
      const variants=new Map(old?.variants||[]);
      if(old&&!old.variants){const key=old.variantId||String(old.analysis).match(/SOL\d+/i)?.[0]?.toLowerCase()||"ordinary";variants.set(key,{...old,variantId:key});}
      for(const variant of c.variants?.length?c.variants:[c]){
        const decoded=variant===c?baseline:decodeResultCase(variant,payload,signature);
        if(!decoded.matches)throw Error("Baseline variant parameters no longer match the Study.");
        variants.set(decoded.variantId,decoded);
      }
      state.resultCases.set(id,{...(old||baseline),variants,defaultVariant:old?.defaultVariant||variants.keys().next().value});
      selected={id,variant:c.default_variant||baseline.variantId};
    }
    if(!selected)throw Error("The sensitivity run contains no solved baseline cases.");
    state.resultVariantPreference=selected.variant;selectLoadCase(selected.id);if(options.activate!==false)activateWorkspaceTab("results");
    state.jobSignature=signature;state.studyCheckpointCache=null;markStudyModified();refreshStressReport(true);
    log((payload.historical?"Historical ":"")+"Sensitivity baseline loaded as an analysis variant for load case "+selected.id+". Ordinary analyses remain available.",payload.historical?"warn":"good");
  }finally{activity()?.end(token);setBusy(false);}
}

async function autoLoadSensitivityBaseline(result,context){
  if(!result?.baseline_analysis?.available||!state.sensitivityMeta?.compatibility?.is_current||!sensitivityMappingAllowed())return false;
  try{await showSensitivityBaseline(result,context,{activate:false});return true;}
  catch(error){log("Sensitivity results are ready, but their baseline could not be opened automatically: "+error.message+". Use Show baseline case to retry.","warn");return false;}
}

async function downloadSensitivityBaseline(kind,result,context){
  if(!workspaceOperationAvailable())throw Error("Finish the current operation first.");
  const handle=sensitivityRunHandle(result,context),token=activity()?.begin("Exporting sensitivity baseline");
  try{
    const response=await postParams("/api/sensitivity/baseline/download",{parameters:collectParams(),...handle,file:kind},token);
    if(!response.ok)throw Error(await readError(response));
    const blob=await response.blob(),url=URL.createObjectURL(blob),link=document.createElement("a");
    const ext=kind==="deck"?"bdf":kind==="native"?"json":"msgpack";
    link.href=url;link.download=(handle.run_id||handle.job)+"_baseline."+ext;document.body.append(link);link.click();link.remove();setTimeout(()=>URL.revokeObjectURL(url),10000);
    log("Sensitivity baseline "+kind+" download requested; operator perturbations are excluded.","good");
  }finally{activity()?.end(token);}
}

async function startSensitivity(settings) {
  const context=sensitivityOperationContext();
  if(context.blocked||context.dirty||!context.ready)throw Error(context.blockedReason||context.dirtyReason||"Create the current FEM before starting sensitivity.");
  const parameters=collectParams();beginAnalysisResults('sensitivity',{source:'sensitivity'});state.sensitivityAnalysisEpoch=state.analysisEpoch;state.sensitivitySignature=state.modelSignature;state.sensitivityBusy=true;state.sensitivity?.setBusy(true);cancelAutoMeshTimer();setBusy(false);
  state.sensitivityActivityStarted=performance.now();
  const token=activity()?.begin("Preparing sensitivity analysis",{detail:"Validating the case, objective and property perturbations…"});
  try{
    const response=await postParams("/api/sensitivity/run",{parameters,settings},token);if(!response.ok)throw Error(await readError(response));const data=await response.json();
    state.sensitivityJob=data.job;state.sensitivityLogTail="";solverActivity(true,null,{sensitivity:true});state.sensitivity?.progress({message:"JFEM sensitivity is starting; first use may compile the solver"});
    log("Sensitivity "+data.job+" started. Output: "+data.outdir);pollSensitivity();
  }catch(error){state.sensitivityBusy=false;state.sensitivity?.setBusy(false);setBusy(false);throw error;}
  finally{activity()?.end(token);}
}

function acceptSensitivityBaselineOnly(status,signature,job){
  const meta=status.baseline_analysis;if(!meta?.available)return;
  const result={status:"baseline_only",case_id:meta.case_id,case_label:meta.case_label,solution:meta.solution,
    objective:status.request?.objective||{},baseline:{value:null,unit:""},rows:[],baseline_analysis:meta,
    load_application_version:meta.load_application_version,method:"discrete_adjoint",
    warnings:["The physical baseline was solved and retained. The derivative calculation did not complete; no sensitivity values are available."]};
  acceptSensitivityResult(result,signature,{job});state.sensitivity?.complete(result,signature,state.sensitivityMeta);
}

async function pollSensitivity() {
  clearTimeout(state.sensitivityTimer);state.sensitivityTimer=null;const id=state.sensitivityJob;if(!id||!state.sensitivityBusy)return;
  try{
    const response=await fetch("/api/sensitivity/status?job="+encodeURIComponent(id),{cache:"no-store",signal:AbortSignal.timeout(15000)});if(!response.ok)throw Error(await readError(response));const status=await response.json();if(state.sensitivityJob!==id||!state.sensitivityBusy)return;
    state.sensitivity?.error("");state.sensitivity?.progress(status);
    const detail=status.progress?.detail||status.message;
    solverActivity(!["done","partial","failed","cancelled"].includes(status.state),status.progress||{message:detail},{sensitivity:true});
    const indicator=document.getElementById("jfem-running");if(indicator)indicator.textContent="JFEM sensitivity is running";
    const nativeStatus=document.getElementById("solver-progress");if(nativeStatus){nativeStatus.hidden=false;nativeStatus.textContent=detail;}
    if(status.log&&status.log!==state.sensitivityLogTail){const previous=state.sensitivityLogTail||"",overlap=previous?status.log.indexOf(previous):0;
      const fresh=previous&&overlap>=0?status.log.slice(overlap+previous.length):status.log;for(const line of fresh.split(/\r?\n/).filter(Boolean).slice(-150))log(line);state.sensitivityLogTail=status.log;}
    if(["done","partial","failed","cancelled"].includes(status.state)){
      state.sensitivityBusy=false;state.sensitivity?.setBusy(false);state.sensitivity?.progress(status);solverActivity(false);
      const current=state.sensitivityAnalysisEpoch===state.analysisEpoch;
      if(current&&status.result){acceptSensitivityResult(status.result,state.sensitivitySignature,{job:id,terminalState:status.state});state.sensitivity?.complete(status.result,state.sensitivitySignature,state.sensitivityMeta);}
      else if(current)acceptSensitivityBaselineOnly(status,state.sensitivitySignature,id);
      if(status.state==="failed")state.sensitivity?.error(typeof status.error==="string"?status.error:status.error?.message||status.message||"Sensitivity failed. See Log.");
      log("Sensitivity "+status.state+": "+status.message+". Files: "+status.outdir,status.state==="done"?"good":status.state==="cancelled"?"warn":"err");setBusy(false);
      for(const entry of WingRunTimings.entries(status,{label:"Sensitivity"}))log(entry.text,entry.kind);
      if(current)await autoLoadSensitivityBaseline(state.sensitivityResult,{job:id});
      activity()?.announce("Sensitivity "+status.state,{started:state.sensitivityActivityStarted??performance.now(),state:status.state==="done"?"completed":status.state==="failed"?"error":"cancelled",detail:status.message||"See Log for the completed phases and timings."});return;
    }
  }catch(error){if(state.sensitivityJob===id){state.sensitivity?.error("Cannot read sensitivity progress: "+error.message+". Retrying; the worker may still be running.");solverActivity(true,{stage:"unknown",stage_category:"preparation",message:"Connection interrupted; the active sensitivity phase is unknown. Retrying."},{sensitivity:true});}}
  if(state.sensitivityBusy&&state.sensitivityJob===id)state.sensitivityTimer=setTimeout(pollSensitivity,1000);
}

async function workspaceOperation(action, label = "Preparing Study file") {
  cancelFEEditPicking();
  if (!workspaceOperationAvailable()) { log("Wait for the active mesh, solver or reference operation before using Study/TOML files.", "warn"); return false; }
  state.workspaceBusy = true;
  cancelAutoMeshTimer(); setBusy(true);
  const app = document.getElementById("app"), canvas = document.getElementById("render");
  app.inert = true; state.camera.detachControl();
  const token = activity()?.begin(label);
  try { const panel=document.getElementById("model-error");if(panel.dataset.kind==="operation")panel.hidden=true;await paintActivity(); return await action(token); }
  catch (error) { log(label + ": " + error.message, "err"); showOperationError(label === "Saving viewport SVG" ? "SVG export failed" : label + " failed",error.message); return false; }
  finally {
    activity()?.end(token);
    app.inert = false; state.camera.attachControl(canvas, true);
    state.workspaceBusy = false; setBusy(false);
  }
}

async function requestStudySave({saveAs=false} = {}) {
  if(state.diskResults){showOperationError("Stored results are read-only","Open the original deck or Study to edit and save a model. The selected .jfem file is already stored on disk.");return false;}
  if (!workspaceOperationAvailable() || state.studyCommentOpen) return false;
  const input=document.getElementById("study-note"),note=input?.value || "",epoch=state.studyEpoch;
  const draft=state.studyCommentDraft?.epoch===epoch?state.studyCommentDraft.text:note!==state.studyNotes?.text?note:"";
  const retain=text=>{state.studyCommentDraft=text.trim()?{epoch,text}:null;};
  state.studyCommentOpen=true;state.autosave?.changed();
  try {
    const saved=await WingStudyComments.promptSave({document,notes:state.studyNotes,draft,saveAs,location:WingWorkspace.studyLocation({name:state.studyFile,handle:state.studyFileHandle}),onCancel:retain,onSave:(text,{preferNative=false}={})=>{
      retain(text);
      // A manual comment belongs to this save attempt. Do not expose it to
      // Autosave or replace the Summary note until the write succeeds.
      return saveModelDefinition({saveAs,preferNative,noteText:text.trim()?text:note});
    }});
    if(saved && state.studyCommentDraft?.epoch===epoch)state.studyCommentDraft=null;
    return saved;
  } finally { state.studyCommentOpen=false;state.autosave?.changed(); }
}

async function previewStudyComments(file,context={}) {
  state.studyCommentOpen=true;state.autosave?.changed();
  try {return await WingStudyComments.previewFile(file,{document,...context});}
  finally {state.studyCommentOpen=false;state.autosave?.changed();}
}

async function saveModelDefinition({saveAs=false,noteText,preferNative=false} = {}) {
  if (!workspaceOperationAvailable()) return false;
  commitStudyNumericEdits();
  try { state.panelTables?.assertValidDraft?.(); assertReserveFactorDraftFinished(); assessmentPolicyParameters(); }
  catch(error) { showOperationError("Study not saved",error.message);log(error.message,"warn");return false; }
  const title=state.importedDeck ? fileBasename(state.importedDeck.source.name).replace(/\.(bdf|dat|nas)$/i,"") : state.values["output.title"];
  const name=state.studyFile || WingWorkspace.filename(title);
  const requested=WingWorkspace.requestStudyDestination(name,{handle:state.studyFileHandle,saveAs,preferNative},window);
  return workspaceOperation(async token => {
    const destination=await requested;
    if (destination.cancelled) return false;
    if (destination.error) throw destination.error;
    activity()?.update(token, {label:"Saving Study", detail:"Embedding reference geometry, background images and display settings…"});
    meshStatus("Saving Study…", "building");
    state.allowablesEditor?.assertValid();
    const params = state.importedDeck ? {...state.values,...assessmentPolicyParameters(),"materials.allowables":readMaterialAllowables(),"sensitivity.settings":state.sensitivity?.serialize()||""} : collectParams(); params["references.items"] = [];
    let validated={parameters:params};
    // Imported GRID/cards are authoritative. Dormant wing-form metadata must
    // not require a valid generated wing just to save the original source.
    // snapshot still validates the source, view and portable reference data;
    // serialize above validates the current sensitivity setup independently.
    if(!state.importedDeck){
      const response = await postParams("/api/validate_workspace", params);
      if (response.status === 404) throw new Error("Portable model files need the updated server. Restart JFEM-Boxer and refresh.");
      if (!response.ok) throw new Error(await readError(response));
      validated = await response.json();
    }
    const view = WingWorkspace.captureView(document, state, workspaceUI);
    const savedRevision = state.studyRevision;
    const savedStudyEpoch=state.studyEpoch,savedAnalysisEpoch=state.analysisEpoch;
    const savedAt=new Date().toISOString(),notes=WingWorkspace.notesForSave(state.studyNotes,noteText===undefined?document.getElementById("study-note")?.value || "":noteText,savedAt);
    const femResults=await captureStudyResults(validated.parameters,token);
    const data = await WingWorkspace.snapshot(validated.parameters, state.reference, view,{notes,savedAt,createdAt:state.studyCreatedAt,modelSource:state.importedDeck?.source,identification:state.studyWatermark?.capture(),femResults});
    if(savedStudyEpoch!==state.studyEpoch||savedAnalysisEpoch!==state.analysisEpoch||savedRevision!==state.studyRevision)
      throw Error('The Study or analysis changed while saving. Save the current Study again.');
    const text = JSON.stringify(data,null,2);
    await WingWorkspace.writeDestination(destination,text,"application/json",document);
    state.studyFileHandle=destination.handle || null;
    state.studyNotes=data.notes;state.studyCreatedAt=data.created_at;state.studySavedAt=data.saved_at;syncStudyNotes();
    recordFileSave(destination,"study",savedRevision);
    await rememberStudy({name:destination.name,text,handle:destination.handle,id:saveAs ? null : state.studyRecentId,source:"saved"});
    const action=["picker","native"].includes(destination.method) ? "Saved " : "Download requested: ";
    meshStatus(action + destination.name, state.modelDirty ? "stale" : "current");
    const imageCount=Object.values(data.view.drawings||{}).filter(drawing=>drawing.image).length+(data.view.planView?.image?1:0);
    log(action + "Study " + destination.name + " with " + data.references.length + " embedded references and " + imageCount + " background image(s). "+(femResults?"Synchronized FEM results and element recovery are included.":"The saved Study contains its editable definition and display settings."), "good");
    return data;
  });
}

async function captureStudyResults(parameters,token) {
  if(!state.data||!state.resultCases?.size||state.diskResults||state.modelDirty||
      resultsHavePendingDrafts()||state.polling||state.solverStarting)return undefined;
  const signature=formSignature(parameters);
  if(signature!==state.modelSignature||state.jobSignature!==signature)return undefined;
  const records=[...state.resultCases.values()].flatMap(record=>record.variants?.size?[...record.variants.values()]:[record]);
  const available=records.filter(record=>record.available!==false);
  if(!available.length||available.some(record=>!record.matches||record.historical||
      record.signature!==signature||record.meshIdentity!==state.meshIdentity))return undefined;
  const cached=state.studyCheckpointCache;
  if(cached?.mesh===state.data&&cached.signature===signature&&
      cached.records.length===records.length&&cached.records.every((record,index)=>record===records[index]))return cached.checkpoint;
  const epoch=state.studyEpoch,analysisEpoch=state.analysisEpoch,revision=state.studyRevision,mesh=state.data,cases=state.resultCases;
  const current=()=>epoch===state.studyEpoch&&analysisEpoch===state.analysisEpoch&&revision===state.studyRevision&&
    mesh===state.data&&cases===state.resultCases&&formSignature()===signature&&!state.modelDirty&&!resultsHavePendingDrafts();
  activity()?.update(token,{detail:'Saving synchronized FEM geometry, all result cases and element recovery…'});
  await paintActivity();
  const results=WingStudyResults.wireResults(cases,{loadCaseIndependent:state.resultsLoadCaseIndependent});
  const response=await postParams('/api/study_checkpoint/create',{
    parameters,mesh_base64:WingWorkspace.bytesToBase64(MessagePack.encode(mesh)),
    results_base64:WingWorkspace.bytesToBase64(MessagePack.encode(results)),imported_source:state.importedDeck?.source
  },token);
  if(!response.ok)throw Error(await readError(response));
  const result=await response.json();
  if(!result.ok||!result.checkpoint)throw Error('The FEM-results checkpoint could not be created.');
  const checkpoint=WingStudyResults.normalize(result.checkpoint);
  if(!current())throw Error('The Study or analysis changed while its results were being saved. Save the current Study again.');
  state.studyCheckpointCache={mesh,signature,records,checkpoint};
  return checkpoint;
}

async function autosaveStudy(stamp) {
  // This never uses workspaceOperation: background saves must not make the
  // editor inert or reject queued property-table edits.
  const epoch=state.studyEpoch,revision=state.studyRevision,analysisEpoch=state.analysisEpoch,handle=state.studyFileHandle;
  const name=state.studyFile||WingWorkspace.filename(state.importedDeck?fileBasename(state.importedDeck.source.name):state.values["output.title"]);
  const current=()=>epoch===state.studyEpoch&&revision===state.studyRevision&&analysisEpoch===state.analysisEpoch&&document.getElementById("auto-save").checked;
  if(stamp.epoch!==epoch||stamp.revision!==revision)return false;
  const disk=WingWorkspace.writableHandle(handle);
  if(!disk&&typeof window.showSaveFilePicker==="function"&&window.isSecureContext!==false)
    throw Error("Autosave needs a linked file. Use Project → Save Study to choose it, or turn Autosave off and on to choose now.");
  if(disk&&typeof handle.queryPermission==="function"&&await handle.queryPermission({mode:"readwrite"})!=="granted")
    throw Error("Autosave needs write access. Click Save Study to grant it, then re-enable Autosave. Your changes remain unsaved.");
  if(!current())return false;
  state.panelTables?.assertValidDraft?.();
  assertReserveFactorDraftFinished();
  // Freeze parameters, view, notes and source before any server/file awaits.
  state.allowablesEditor?.assertValid();
  const parameters=JSON.parse(JSON.stringify(state.importedDeck?{...state.values,...assessmentPolicyParameters(),"materials.allowables":readMaterialAllowables(),"sensitivity.settings":state.sensitivity?.serialize()||""}:collectParams()));parameters["references.items"]=[];
  const view=WingWorkspace.captureView(document,state,workspaceUI),savedAt=new Date().toISOString();
  const notes=WingWorkspace.notesForSave(state.studyNotes,document.getElementById("study-note")?.value||"",savedAt),createdAt=state.studyCreatedAt,source=state.importedDeck?.source,identification=state.studyWatermark?.capture();
  let validated=parameters;
  if(!source){const response=await postParams("/api/validate_workspace",parameters);if(!response.ok)throw Error(await readError(response));validated=(await response.json()).parameters;}
  if(!current())return false;
  const femResults=await captureStudyResults(validated);
  const data=await WingWorkspace.snapshot(validated,state.reference,view,{notes,savedAt,createdAt,modelSource:source,identification,femResults});
  if(!current())return false;
  const text=JSON.stringify(data,null,2),destination={method:WingWorkspace.nativeHandle(handle)?"native":disk?"picker":"browser",name,handle};
  if(disk)await WingWorkspace.writeDestination(destination,text,"application/json",document);
  const recent=await state.recentStudies?.record({name,text,handle,id:state.studyRecentId,source:"saved"});
  if(!disk&&!recent?.persisted)throw Error("Autosave could not store a persistent browser copy. Use Save Study to choose a file for your changes; the Project indicator remains orange.");
  if(epoch!==state.studyEpoch)return false;
  if(recent?.id)state.studyRecentId=recent.id;
  state.studyNotes=data.notes;state.studyCreatedAt=data.created_at;state.studySavedAt=data.saved_at;
  if(revision===state.studyRevision)syncStudyNotes();
  recordFileSave(destination,"study",revision);
  log("Autosaved Study "+name+(disk?" to its linked file.":" as a browser recovery copy; the disk file is unchanged."),"good");
  return true;
}

function installAutosave(){
  if(state.autosave||typeof WingAutosave==="undefined")return;
  const control=document.getElementById("auto-save"),label=document.getElementById("autosave-label"),status=document.getElementById("autosave-status");
  state.autosave=WingAutosave.create({
    read:()=>({enabled:control.checked,dirty:state.studyDirty||resultsHavePendingDrafts(),revision:state.studyRevision,epoch:state.studyEpoch,
      blocked:!state.autoMeshReady?"Autosave waits for a Study.":state.studyRestoring||state.loadingInput||state.workspaceBusy||state.studyCommentOpen||state.newStudyPending?"Autosave waits for the Study operation.":
        resultsHavePendingDrafts()?"Autosave waits for unfinished property-table edits.":
        state.loftEditor?.isInteracting()?"Autosave waits for the loft control-point edit.":
        state.reference?.loading||state.reference?.saving||state.reference?.isInteracting()?"Autosave waits for reference editing.":
        state.meshRequestInFlight||state.busy||state.exportBusy||state.polling||state.solverStarting||state.sensitivityBusy?"Autosave waits for the active model or analysis operation.":""}),
    save:autosaveStudy,
    onState:value=>{
      const changed=state.autosaveBusy!==value.saving;state.autosaveBusy=value.saving;
      status.textContent=value.message;status.dataset.status=label.dataset.status=value.status;
      label.title=value.message+". Saves geometry, properties, loads, notes and design-variable selections after edits settle. Camera and display changes alone do not save. Without disk-write support, a persistent browser recovery copy is used.";
      if(changed)setBusy(state.busy);
    },
    onError:error=>log("Autosave paused: "+error.message,"warn"),
  });
  control.onchange=async()=>{
    markStudyViewModified();
    if(control.checked&&!WingWorkspace.writableHandle(state.studyFileHandle)){
      const saved=await saveModelDefinition();if(!saved)control.checked=false;
    }
    state.autosave.changed();
  };
}

function restoreWorkspaceView(view) {
  WingWorkspace.migrateReactionControls(view);
  state.optimization?.restore(view.optimization);
  state.temporaryHide = { geometry: null, fe: null };
  state.geometryDisplay?.reset();
  state.ribBayFilter?.restore(view.ribBayFilter);
  state.geometryAppearance=typeof WingGeometryDisplay!=="undefined"?WingGeometryDisplay.normalize(view.geometryAppearance):{};
  state.layerGroupCollapsed=new Map(Object.entries(view.layerGroups||{}));
  if(state.panelView)setPanelDisplay(false,false);
  state.propertyDisplay?.restore(view.propertyDisplay);
  if(typeof WingLegends!=="undefined")WingLegends.restore(view.legends,{legacyPalette:view.controls["result-palette"]});
  state.sceneLighting?.restore(view.lighting);
  state.panelExplosion?.restore(view.panelExplosion);syncPanelExplosionControls();
  if (typeof WingSVGViewport !== "undefined") WingSVGViewport.restoreAll(view.drawings || {});
  state.viewportTools?.restore(view.viewportTools);
  state.planformInputs?.restore(view.planformInputs);
  restorePlanViewMetadata(view.planView);
  state.parameterLocks?.restore(view.parameterLocks || {});
  state.realScale = view.realScale === true;
  document.getElementById("show-rib-datums").checked = view.controls["show-rib-datums"] === true;
  document.getElementById("rib-datum-size").value = view.controls["rib-datum-size"] ?? "1";
  for (const id of ["show-ground-plane", "show-symmetry-plane"]) {
    const control = document.getElementById(id); if (control) control.checked = view.controls[id] === true;
  }
  for (const [id, fallback] of [["ground-plane-z", "0"], ["ground-grid-spacing", "5"]]) {
    const control = document.getElementById(id); if (control) control.value = view.controls[id] ?? fallback;
  }
  WingWorkspace.applyControls(document, view.controls);
  document.getElementById("result-palette").value=WingLegends.getPalette("fe");
  refreshFuelMassProperties();
  state.resultVariantPreference = view.resultVariant || "";
  state.contourPreference = view.contourPreference || null;
  state.autoMeshEnabled = document.getElementById("auto-mesh").checked;
  selectLoadCase(view.activeCase);
  state.loadPlots?.restore(view.loadPlots);
  state.potatoPlots?.restore(view.potato);
  installAerodynamicStudy();state.aerodynamicStudy?.restore(view.aerodynamics);
  syncManualMeshAction();
  // Case changes rebuild load layers; restore their visibility afterwards.
  state.loadLayerVisibility = new Map(Object.entries(view.loadLayers || {}));
  batchLayerVisibility(()=>{
    for (const [name, visible] of state.loadLayerVisibility) setLayerVisible(name, visible);
    for (const [name, visible] of Object.entries(view.layers)) setLayerVisible(name, visible);
    for (const name of state.layers.keys()) if(name.endsWith("_KINKS") && view.layers[name]===undefined && typeof view.layers[name.slice(0,-6)]==="boolean") setLayerVisible(name,view.layers[name.slice(0,-6)]);
  });
  WingWorkspace.applyControls(document, view.controls);
  document.getElementById("result-palette").value=WingLegends.getPalette("fe");
  applySurfaceMode(); applyBeamStyle(); updateMarkerRadii(); applyVlmContour(); syncResultOverlays(); updateScaleText();
  if(state.layers.has("FUEL_TANK"))setLayerVisible("FUEL_TANK",document.getElementById("show-fuel-tank").checked);
  syncPhysicalLabelControls();
  syncCoordinateControls();
  syncAxesControls();
  rebuildSupportForces(); applyContour(); applyDeformation();refreshPanelExplosion();
  setPanelDisplay(document.getElementById("show-panels").checked);
  if (typeof rebuildVlmForceArrows === "function") rebuildVlmForceArrows();
  if (state.baseline) state.pressureDisplay?.rebuild();
  if (typeof applyBackgroundColor === "function") applyBackgroundColor(view.controls["background-color"], false);
  if (typeof inspectFilterChanged === "function") inspectFilterChanged();
  if (typeof syncVlmControls === "function") syncVlmControls();
  if (typeof syncAeroOverlayControl === "function") syncAeroOverlayControl();
  syncViewPlanes();
  syncRibDatums();
  state.editingCase = view.editingCase || 1; buildLoadCaseEditor();
  setWorkspaceMaximized(null); setPaneWidth(view.workspace.width);
  const restoredTab=view.workspace.activeTab==="reference"?"displayreference":view.workspace.activeTab==="vlm"?"displayloads":view.workspace.activeTab;
  activateWorkspaceTab(WORKSPACE_TABS.some((tab) => tab[1] === restoredTab) ? restoredTab : "planform");
  if (view.workspace.maximizedTab && WORKSPACE_TABS.some((tab) => tab[1] === view.workspace.maximizedTab)) setWorkspaceMaximized(view.workspace.maximizedTab);
  const pane = document.getElementById("sidebar");
  if (pane.classList.contains("panel-collapsed") !== view.workspace.collapsed) pane.querySelector(".panel-toggle")?.click();
  for (const [id, collapsed] of Object.entries(view.workspace.panels || {})) {
    if (id === "sidebar") continue;
    const panel = document.getElementById(id);
    if (panel && panel.classList.contains("panel-collapsed") !== collapsed) panel.querySelector(".panel-toggle")?.click();
  }
  const camera = state.camera, saved = view.camera;
  for (const key of ["mode","fov","minZ","maxZ","orthoLeft","orthoRight","orthoTop","orthoBottom","lowerRadiusLimit","upperRadiusLimit"])
    if (saved[key] !== undefined) camera[key] = saved[key];
  camera.setTarget(BABYLON.Vector3.FromArray(saved.target));
  camera.alpha = saved.alpha; camera.beta = saved.beta; camera.radius = saved.radius;
  for (const key of ["inertialAlphaOffset","inertialBetaOffset","inertialRadiusOffset","inertialPanningX","inertialPanningY"]) camera[key] = 0;
  camera.getViewMatrix(true); state.annotations?.invalidate();
  state.viewportTools?.refresh(true);
  state.geometryTools?.refreshSelection();
}

async function linkedReferenceItems(records) {
  const items=[];
  for (const metadata of records || []) {
    const response=await fetch("/api/reference_asset?asset="+encodeURIComponent(metadata.asset_path),{cache:"no-store"});
    if (!response.ok) throw new Error("TOML reference is unavailable: "+metadata.source_name+". Reference paths use the server input folder. Load a Study to restore embedded geometry.");
    items.push({file:new File([await response.arrayBuffer()],metadata.source_name),metadata});
  }
  return items;
}

function showTomlPreview(){
  if(!state.tomlPreview)state.tomlPreview=WingTomlPreview.create({
    readCurrent:async()=>{
      const params=collectParams({includeView:true}),unlinked=(state.reference?.entries||[]).filter(entry=>!entry.assetPath).length;
      params["references.items"]=state.reference?.serialize()||[];
      const response=await postParams("/api/export_toml",params);if(!response.ok)throw Error(await readError(response));
      const result=await response.json();return{text:result.text,name:"Current definition · "+(state.tomlFile||"not saved as TOML"),
        note:"Read-only snapshot including current edits; the disk file is unchanged."+(unlinked?" "+unlinked+" uncached references are omitted from this preview; Save TOML caches and includes them, or Save Study embeds them.":"")};
    },
    readServer:async()=>{const response=await fetch("/api/input_text");if(!response.ok)throw Error(await readError(response));const result=await response.json();return{text:result.text,name:result.path,note:"Exact server input file from disk, including comments. Current unsaved Study edits are not included. No reload or write performed."};},
  });state.tomlPreview.open();
}

async function saveTomlAs() {
  if (!workspaceOperationAvailable()) return false;
  const name=state.tomlFile || WingWorkspace.filename(state.values["output.title"]).replace(/\.wingfem\.json$/,".toml");
  const requested=WingWorkspace.requestSaveDestination("toml",name,window);
  return workspaceOperation(async token=>{
    const destination=await requested;
    if (destination.cancelled) return false;
    if (destination.error) throw destination.error;
    activity()?.update(token,{detail:"Validating current parameters and load cases…"});
    const params=collectParams({includeView:true});
    const references=await state.reference.prepareTomlRecords();
    params["references.items"]=references.records;
    const response=await postParams("/api/export_toml",params);
    if (!response.ok) throw new Error(await readError(response));
    const result=await response.json();
    await WingWorkspace.writeDestination(destination,result.text,"application/toml",document);
    references.commit();
    recordFileSave(destination,"toml");
    const action=["picker","native"].includes(destination.method) ? "Saved " : "Download requested: ";
    meshStatus(action+destination.name,state.modelDirty ? "stale" : "current");
    log(action+destination.name+". TOML contains all model parameters, cases, "+references.records.length+" linked references and all 2D view images, snap settings and dimensions. Reference assets use this server's cache; use Save Study for embedded portable geometry, all display settings and notes. The server input is unchanged.","good");
    return result;
  },"Saving TOML as");
}

async function loadModelDefinition(file, options = {}) {
  if (!file) return false;
  return workspaceOperation(async token => {
    state.studyRestoring = true;
    try {
    const parametersOnly=options.toml || options.newStudy || options.serverInput;
    activity()?.update(token, {label:(options.importDeck ? (options.importRequest?.format==="abaqus"?"Reading Abaqus":"Reading Nastran") : options.newStudy ? "Creating new Study" : parametersOnly ? "Loading TOML" : "Loading Study")+" · "+file.name, detail:options.importDeck ? "Reading the main deck and resolving INCLUDE files automatically…" : options.newStudy ? "Applying a clean set of model defaults…" : parametersOnly ? "Reading model parameters and linked geometry…" : "Restoring the saved definition, images and view…"});
    meshStatus("Preparing "+file.name+"…", "building");
    let definition,items,input,studyText;
    if (parametersOnly) {
      let parameters;
      if (options.newStudy) {
        if (!state.defaults) throw new Error("New Study requires the updated server. Restart JFEM-Boxer and refresh.");
        parameters=JSON.parse(JSON.stringify(state.defaults));
      } else if (options.serverInput) {
        const response=await fetch("/api/input",{cache:"no-store"});
        if (!response.ok) throw new Error(await readError(response));
        input=await response.json();
        if (!input.ok) throw new Error(input.error || "Could not read server input");
        parameters=input.values;
      } else {
        const response=await postParams("/api/import_toml",{text:await file.text()});
        if (!response.ok) throw new Error(await readError(response));
        parameters=(await response.json()).parameters;
      }
      const view=options.newStudy ? WingWorkspace.newModelView(document) : WingWorkspace.captureView(document,state,workspaceUI);
      view.planView=parameters["view.plan_view"] ? JSON.parse(parameters["view.plan_view"]) : undefined;
      view.drawings=parameters["view.drawings"] ? JSON.parse(parameters["view.drawings"]) : {};
      view.parameterLocks={planform:false,mesh:false};
      view.activeCase=1;view.editingCase=1;view.reference={selectedIndex:-1,mode:"off"};
      view.contourPreference=null;
      if (options.newStudy) view.workspace.activeTab="planform";
      definition={parameters,view};items=await linkedReferenceItems(parameters["references.items"]);
    } else if(options.importDeck) {
      // Do not export/reimport the previous Study just to open another deck.
      // Besides retaining its filters, that used to validate unrelated old
      // display state and copy all embedded references before reading a BDF.
      const parameters=JSON.parse(JSON.stringify(state.defaults||state.values));
      parameters["references.items"]=[];parameters["sensitivity.settings"]="";
      parameters["materials.allowables"]=[];
      definition={parameters,view:WingWorkspace.newModelView(document),notes:{text:"",history:[]}};
      items=[];
    } else { studyText=await file.text(); ({data:definition,items}=WingWorkspace.parse(studyText));definition.view=WingWorkspace.completeView(definition.view,document); }
    let staged = null, previous = null, commitStarted = false, restoredResults=null,restoreToken=null;
    const wasBuilding=state.buildingScene;
    try {
      staged = await state.reference.stagePortable(items, definition.view.reference, {linked:parametersOnly});
      const importRequest=options.importRequest || definition.model_source;
      if(definition.fem_results){
        activity()?.update(token,{detail:'Restoring saved FEM results and the editable model…'});
        const restoredResponse=await postParams('/api/study_checkpoint/restore',{
          parameters:definition.parameters,checkpoint:definition.fem_results,imported_source:definition.model_source
        },token);
        if(!restoredResponse.ok)throw Error(await readError(restoredResponse));
        restoredResults=await decodePayload(await restoredResponse.arrayBuffer());
        restoreToken=restoredResults.restore_token;
        if(!restoreToken||!restoredResults.mesh?.nodes||!restoredResults.results)
          throw Error('The saved FEM results could not be restored completely.');
      }
      // Definitions without results retain the lightweight geometry load path.
      const restoreOnly=(!parametersOnly||options.newStudy)&&!importRequest;
      const geometryOnly=!restoredResults&&!importRequest&&(restoreOnly||definition.view.controls?.["auto-mesh"]!==true);
      const importPolicy=importRequest?WingAssessmentLoadPolicy.read(definition.parameters):null;
      if(importPolicy){
        const hadPolicy=['assessment.strength_safety_factor','assessment.buckling_policy_factor'].every(key=>Object.hasOwn(definition.parameters,key));
        Object.assign(definition.parameters,{'assessment.strength_safety_factor':importPolicy.strengthSafetyFactor,'assessment.buckling_policy_factor':importPolicy.bucklingPolicyFactor});
        if(!options.importDeck&&!hadPolicy&&!definition.parameters['assessment.migration_note'])definition.parameters['assessment.migration_note']='This older imported Study did not record its sizing load policy. Confirm that its analyzed source preload represents LIMIT loads rather than an existing ULTIMATE conversion before applying the separate strength safety factor. The source deck loads have been preserved.';
      }
      const response = restoredResults?null:await postParams(importRequest ? "/api/import_reference" : restoreOnly ? "/api/restore_workspace" : geometryOnly ? "/api/validate_workspace" : "/api/prepare_workspace", importRequest ? {...importRequest,"assessment.strength_safety_factor":importPolicy.strengthSafetyFactor,"assessment.buckling_policy_factor":importPolicy.bucklingPolicyFactor,"assessment.migration_note":definition.parameters['assessment.migration_note']||'',"materials.allowables":options.importDeck?[]:definition.parameters["materials.allowables"]||[]} : definition.parameters, token);
      if (response?.status === 404) throw new Error("Portable model files need the updated server. Restart JFEM-Boxer and refresh.");
      // A Study with a poor mesh must remain editable. Load its validated
      // definition without a FEM; never publish the rejected geometry or
      // attach the previous Study's mesh/results to the new parameters.
      let qualityProblem=null, repairedParameters=null;
      if(geometryOnly&&response.ok)repairedParameters=(await response.json()).parameters;
      if (response&&!response.ok) {
        const problem=await response.clone().json().catch(()=>null);
        if (!importRequest && problem?.code==="mesh_quality") {
          const validated=await postParams("/api/validate_workspace",definition.parameters,token);
          if (!validated.ok) throw new Error(await readError(validated));
          repairedParameters=(await validated.json()).parameters;
          qualityProblem=problem;
        } else throw new Error(await readError(response));
      }
      const transferStarted=performance.now();
      if(importRequest)activity()?.update(token,{detail:"Receiving the complete deck geometry. The previous model stays visible until the new model is ready."});
      const buffer = restoredResults||qualityProblem||geometryOnly ? null : await response.arrayBuffer(), byteLength = buffer?.byteLength||0, decodeStarted=performance.now();
      if(importRequest)activity()?.update(token,{detail:"Decoding "+(byteLength/1048576).toFixed(1)+" MiB of model data before preparing the complete view…"});
      const data = restoredResults?restoredResults.mesh:qualityProblem||geometryOnly ? null : await decodePayload(buffer);
      if(importRequest&&response?.headers.get("X-Wing-Import-Timings"))data.import_timings=JSON.parse(response.headers.get("X-Wing-Import-Timings"));
      if(importRequest)log("Imported model transfer: "+((decodeStarted-transferStarted)/1000).toFixed(2)+" s; browser decoding: "+((performance.now()-decodeStarted)/1000).toFixed(2)+" s; "+(byteLength/1048576).toFixed(1)+" MiB. Preparing the complete viewport next.");
      if (!qualityProblem && !geometryOnly && (!data.ok || !data.nodes || !data.groups)) throw new Error("The prepared model is incomplete.");
      if(options.importDeck){
        definition.model_source=WingReferenceImport.source(data.model_source || options.importRequest);
        definition.view.activeCase=definition.view.editingCase=Number(data.load_cases?.[0]?.id)||1;
      }
      // Keep one authoritative reference to the portable source; it is not
      // geometry data and need not travel through renderer/export snapshots.
      if(data)delete data.model_source;
      previous = { studyEpoch:state.studyEpoch,propertyAnalysisAction:state.propertyAnalysisAction,checkpointCache:state.studyCheckpointCache,jobId:state.jobId,jobSignature:state.jobSignature,independent:state.resultsLoadCaseIndependent,identification:state.studyWatermark?.capture(), diskResults:state.diskResults, importedDeck:state.importedDeck, data:state.data, values:state.values, signature:state.modelSignature, lastEditedSignature:state.lastEditedSignature, dirty:state.modelDirty,
        pending:state.autoMeshPending, resultCases:state.resultCases, results:state.results,
        activeMode:state.activeMode, contourIdx:state.contourIdx, transfer:state.lastTransfer,
        selectedElement:state.selectedElement, selectedNode:state.selectedNode, fuelIsolation:state.fuelIsolation,
        loadCases:JSON.parse(JSON.stringify(state.loadCases)), view:WingWorkspace.captureView(document,state,workspaceUI),
        fields:state.schema.filter((spec)=>spec.kind!=="loadcases").map((spec)=>{
          const element=document.getElementById("p-"+spec.key); return [spec.key, element?.value, element?.checked];
        }) };
      commitStarted = true;
      state.studyEpoch++;
      state.rfFieldIntent=null;
      // Retain the previous complete canvas until geometry, visibility, cases
      // and camera have all been committed. Never publish an intermediate
      // mesh, including during recovery from a failed import.
      state.buildingScene=true;
      state.diskResults=null;
      state.rfSensitivity?.destroy();state.rfSensitivity=null;
      state.stressReport?.destroy();state.stressReport=null;state.rfAssessmentRequest=null;state.rfAssessedStamp=null;
      document.getElementById("panel-stressreport").replaceChildren();
      state.importedDeck=definition.model_source ? {...data.imported_deck,source:definition.model_source} : null;
      if(state.importedDeck && (!state.importedDeck.token||!state.importedDeck.signature))throw Error("The imported deck response is missing its session identity.");
      state.values = qualityProblem||geometryOnly ? repairedParameters : state.importedDeck ? definition.parameters : data.model_params;
      state.geometryPreviewFitOnLoad=!!parametersOnly;state.geometryModelSignature=null;
      if(qualityProblem||geometryOnly){
        clearResults();disposeModel();state.data=null;state.lastTransfer=null;state.nodeIds=[];state.bbox=null;
        state.meshIdentity=null;state.fuelIsolation=null;state.panelIndex=WingStiffenedPanels.index(null);
        state.propertyDisplay?.refresh(null);document.getElementById("show-panels").disabled=true;
        document.getElementById("stats").textContent=qualityProblem?"No FEM: correct the mesh-quality issues and create the FEM.":"Geometry preview only. Create FEM to generate nodes and elements.";
      }
      if(options.newStudy)activity()?.update(token,{detail:"Preparing input forms and the geometry preview…"});
      buildForm(state.schema, state.values);
      WingWorkspace.applyControls(document, definition.view.controls);
      state.data = data;
      if(data)await buildModelResponsive(data, {preserveView:false, resetIsolation:true}, token);
      state.modelSignature = data?formSignature(state.values):null; state.lastEditedSignature = state.modelSignature;
      state.geometryModelSignature=data&&!state.importedDeck?WingGeometryPreview.signature(readAuthoredGeometry()):null;
      state.autoMeshPending = false; setModelDirty(!!qualityProblem||geometryOnly);
      if(restoredResults){
        state.jobId=null;state.jobSignature=state.modelSignature;
        state.resultsLoadCaseIndependent=restoredResults.results.load_case_independent===true;
        state.resultCases=decodeResultCases(restoredResults.results,state.modelSignature);
        const restoredCases=[...state.resultCases.values()].flatMap(record=>record.variants?.size?[...record.variants.values()]:[record]);
        if(!restoredCases.some(record=>record.available!==false)||restoredCases.some(record=>record.available!==false&&(!record.matches||record.historical)))
          throw Error('The saved FEM results do not match this Study and its mesh. '+restoredCases.flatMap(record=>record.validationIssues).join(' '));
      }
      if(data)showStats(data, byteLength, 0);
      restoreWorkspaceView(definition.view);
      // Restoring saved controls is not a user edit. In particular, retain Auto
      // for subsequent edits without letting it rebuild the just-opened Study.
      state.autoMeshPending=false;cancelAutoMeshTimer();
      staged.commit();
      if (parametersOnly) {
        state.values["references.items"]=state.reference.serialize();
        state.modelSignature=data?formSignature(state.values):null;state.lastEditedSignature=state.modelSignature;
        state.autoMeshPending=false;setModelDirty(!!qualityProblem||geometryOnly);if(data)fitView();
      }
      if(restoreToken){
        const committed=await postParams('/api/study_checkpoint/commit',{token:restoreToken},token);
        if(!committed.ok)throw Error(await readError(committed));
        restoreToken=null;
      }
      staged.finalize();
      document.getElementById("splash").classList.add("hidden");
      ensureGeometryPreview();state.geometryPreview?.request(0);
      state.rfPropertyEditor?.close();state.panelTables?.resetDrafts?.();
      state.studyNotes=parametersOnly ? {text:"",history:[]} : definition.notes;
      state.studyWatermark?.restore(parametersOnly ? options.identification||null : definition.identification);
      state.studyCreatedAt=parametersOnly ? null : definition.created_at || null;
      state.studySavedAt=parametersOnly ? null : definition.saved_at || definition.created_at || null;
      syncStudyNotes();
      if (input) {state.inputFile=input.input_file;state.defaults=input.defaults || state.defaults;}
      state.studyFile=parametersOnly || options.importDeck ? null : file.name;
      state.studyFileHandle=parametersOnly ? null : options.handle || null;
      state.tomlFile=parametersOnly && !options.newStudy ? file.name : null;
      state.studyDirty = !!parametersOnly || !!options.importDeck;
      state.studyRecentId = parametersOnly ? null : options.recentId || null;
      updateFileStatus();
      state.autosave?.changed();
      if(qualityProblem){
        showMeshQualityProblem(qualityProblem);
        log("Loaded "+file.name+" for geometry correction, without a FEM. "+qualityProblem.message,"warn");
      }else if(geometryOnly){
        meshStatus("Geometry loaded - press Create FEM when ready", "stale");
        document.getElementById("stats").textContent="Geometry preview only. Create FEM to generate nodes and elements.";
        log("Loaded "+file.name+" geometry without generating a FEM. "+(restoreOnly?"Full model checks run when creating the FEM or starting analysis. The saved Auto setting applies to subsequent edits.":"Auto is off."),"good");
      }else{
        meshStatus("Loaded " + file.name, "current");
        logMeshQuality(data);
        log((options.newStudy ? "Created new Study" : "Loaded "+file.name)+": " + data.nodes.count + " nodes, " + items.length + (parametersOnly ? " linked references." : " embedded references.")+
          (restoredResults?" Saved FEM results are ready for display, RF assessment and resizing.":" Run analysis for fresh results."), "good");
      }
      if(options.importDeck){
        resetImportedModelMenus();
        state.studyNotes={text:"",history:[]};state.studySavedAt=null;state.studyCreatedAt=null;syncStudyNotes();
        selectLoadCase(data.load_cases?.[0]?.id||1);fitView();activateWorkspaceTab("analysis");
        workspaceUI.previousTab="analysis";
        log("New deck view reset: fitted isometric camera, default entity visibility, expanded menus and fresh analysis/sensitivity selections. Previous references and results are not attached to this model.","good");
      }
      if(restoredResults)refreshStressReport(true);
      if (!parametersOnly && !options.importDeck && !options.recent) await rememberStudy({name:file.name,text:studyText,source:"loaded"});
      return true;
    } catch (error) {
      if(restoreToken){
        await postParams('/api/study_checkpoint/discard',{token:restoreToken}).catch(()=>{});
        restoreToken=null;
      }
      staged?.rollback();
      if (commitStarted && previous) {
        state.studyEpoch=previous.studyEpoch;
        state.propertyAnalysisAction=previous.propertyAnalysisAction;
        state.studyWatermark?.restore(previous.identification);
        state.diskResults=previous.diskResults;
        state.importedDeck=previous.importedDeck;
        state.values = previous.values; state.data = previous.data;
        buildForm(state.schema, previous.values); state.loadCases = previous.loadCases;
        for (const [key,value,checked] of previous.fields) { const el=document.getElementById("p-"+key); if (el) { el.value=value; el.checked=checked; } }
        WingWorkspace.applyControls(document,previous.view.controls);
        if (previous.data) buildModel(previous.data,{preserveView:true}); else disposeModel();
        state.resultCases = previous.resultCases; state.results = previous.results;
        state.jobId=previous.jobId;state.jobSignature=previous.jobSignature;
        state.resultsLoadCaseIndependent=previous.independent;state.studyCheckpointCache=previous.checkpointCache;
        state.modelSignature = previous.signature; state.lastEditedSignature = previous.lastEditedSignature; state.autoMeshPending = previous.pending;
        state.lastTransfer = previous.transfer; restoreWorkspaceView(previous.view);
        state.fuelIsolation = previous.fuelIsolation; syncFuelControls();
        if (state.results) { state.contourIdx=previous.contourIdx; selectMode(previous.activeMode); applyContour(); }
        if (previous.selectedElement !== null) showElement(previous.selectedElement);
        if (previous.selectedNode !== null) showNode(previous.selectedNode);
        setModelDirty(previous.dirty);
      }
      throw error;
    } finally { state.buildingScene=wasBuilding; }
    } finally { state.studyRestoring = false; }
  },options.importDeck ? (options.importRequest?.format==="abaqus"?"Reading Abaqus":"Reading Nastran") : "Preparing Study file");
}

async function newStudy(options={}) {
  if(state.newStudyPending||!workspaceOperationAvailable()||state.studyCommentOpen)return false;
  state.newStudyPending=true;
  state.autosave?.changed();
  try{
    // The initial startup choice has no current Study to replace.
    if(state.autoMeshReady&&(state.studyDirty||resultsHavePendingDrafts())){
      const choice=await WingStartupStudy.confirmNewStudy({document,name:state.studyFile});
      if(choice===null)return false;
      if(choice==='save'){
        const saved=await requestStudySave();
        if(!saved||state.studyDirty||resultsHavePendingDrafts())return false;
      }
    }
    const identification=Object.hasOwn(options,'identification')?options.identification:await WingStartupStudy.identify({document});
    if(identification===null)return false;
    return await loadModelDefinition({name:"New Study"},{newStudy:true,identification});
  }finally{state.newStudyPending=false;state.autosave?.changed();}
}
function loadTomlDefinition(file) { return loadModelDefinition(file,{toml:true}); }

function resetImportedModelMenus() {
  // This runs only after successful import/commit. Ordinary remeshing and
  // loading a saved Study keep their deliberate view and historical results.
  state.jobId=null;state.jobSignature=null;state.resultsLoadCaseIndependent=false;
  state.sensitivityResult=null;state.sensitivityMeta=null;state.sensitivitySignature=null;state.sensitivityJob=null;
  state.sensitivity?.resetModel(state.activeCase);
  state.sensitivityTables?.refresh();
  for(const [id,menu]of Object.entries(WORKSPACE_MENUS)){menu.current=menu.tabs.values().next().value;closeWorkspaceMenu(id);}
  refreshSensitivityMapCard();updateAnalysisValidity();
}

async function loadReferenceSource(raw) {
  if(!workspaceOperationAvailable())throw Error("Finish the active mesh, solver or Study operation before reading another deck.");
  const request=raw?.mode==='folder' ? {...raw,format:'reference'} : typeof raw?.path==='string' ? {path:raw.path,...(raw.format?{format:raw.format}:{}),...(raw.completion?{completion:raw.completion}:{})} : WingReferenceImport.source(raw);
  const loaded=await loadModelDefinition({name:fileBasename(request.path || request.name)},{importDeck:true,importRequest:request});
  if(!loaded)throw Error(document.getElementById("model-error-text")?.textContent || "The deck could not be read. See Log for details.");
  return true;
}

/* FE surgery freezes a generated FEM into an explicit, portable deck. Its
 * original parametric Study and source files are never written by these tools. */
function installFEEdit(){
  if(state.feEdit)return state.feEdit;
  state.feEditViewport=WingFEEditViewport.create({BABYLON,scene:state.scene,read:()=>state});
  state.feEdit=WingFEEdit.install(document.getElementById('panel-feedit'),{
    readContext:()=>({available:state.autoMeshReady&&!state.diskResults,
      sourceName:state.importedDeck?.source?.name||state.studyFile||state.values['output.title']||'Boxer model',
      modelKey:String(state.studyEpoch)+'/'+(state.modelSignature||state.importedDeck?.signature||'definition')+(state.modelDirty?'/draft-'+state.studyRevision:''),
      busy:!!(state.workspaceBusy||state.polling||state.solverStarting||state.sensitivityBusy||state.meshRequestInFlight),
      unitsLabel:state.importedDeck?'source deck length units':'m'}),
    request:async(action,payload={})=>{
      let failure=null;
      const result=await workspaceOperation(async token=>{
        try{
          const body={...payload,action};
          if(action==='initialize'){body.params=collectParams();if(state.importedDeck?.source)body.model_source=state.importedDeck.source;}
          activity()?.update(token,{detail:action==='initialize'?'Preparing an editable deck copy; the displayed model is retained.':'Checking FE connectivity and the edited deck before replacing the model.'});
          const response=await postParams('/api/fe_edit',body,token);
          if(!response.ok)throw Error(await readError(response));const data=await response.json();
          if(!data.ok)throw Error(data.error||'FE edit failed');
          if(data.session_id)state.feEditIdentity={session_id:data.session_id,revision:data.revision};
          if(data.mesh_msgpack_base64){
            const bytes=WingWorkspace.base64ToBytes(data.mesh_msgpack_base64),mesh=await decodePayload(bytes.buffer.slice(bytes.byteOffset,bytes.byteOffset+bytes.byteLength));
            await adoptFEEditModel(data,mesh,token);
          }
          delete data.mesh_msgpack_base64;
          return data;
        }catch(error){failure=error;throw error;}
      },'FE Utils · '+action);
      if(!result)throw failure||Error('Finish the active model or solver operation before using FE Utils.');
      return result;
    },
    onPreview:showFEEditPreview,onCommit:()=>{},onPickNodes:pickFEEditNodes,onPickPart:pickFEEditPart,
    onExport:async data=>{
      if(!workspaceOperationAvailable())throw Error('Finish the active model or solver operation before saving the edited deck.');
      const name=fileBasename(data.name||data.source?.name||'edited_model.bdf').replace(/\.(dat|nas|inp)$/i,'.bdf');
      // Start the native destination from the click, allowing arbitrary folders.
      const destination=WingWorkspace.requestStudyDestination(name,{saveAs:true,preferNative:true},window);
      let failure=null;
      const saved=await workspaceOperation(async()=>{
        try{
          const chosen=await destination;if(chosen.cancelled)return false;
          await WingWorkspace.writeDestination(chosen,data.deck_text??data.source?.text,'text/plain',document);
          log('Saved edited FE deck: '+(chosen.path||chosen.name)+'. Save Study separately to keep the portable source with view settings.','good');return true;
        }catch(error){failure=error;throw error;}
      },'Saving edited FE deck');
      if(failure)throw failure;return saved;
    },
  });
  return state.feEdit;
}

function cancelFEEditPicking(){state.feEditPicking?.finish({cancelled:true});}

function showFEEditPreview(spec){
  state.feEditPreviewMetrics??={requests:0,cacheHits:0,coalesced:0};
  if(!spec||spec.clear){
    clearTimeout(state.feEditPreviewTimer);state.feEditPreviewAbort?.abort();state.feEditPreviewVersion=(state.feEditPreviewVersion||0)+1;
    state.feEditPreviewKey=null;state.feEditPreviewCutData=null;state.feEditPreviewRequestKey=null;state.feEditPreviewSpec=spec;state.feEditViewport?.show(spec);return;
  }
  const identity=state.feEditIdentity?{...state.feEditIdentity}:null,meshIdentity=state.meshIdentity;
  const key=identity&&spec.plane?JSON.stringify([identity.session_id,identity.revision,meshIdentity,spec.plane,spec.second_plane,spec.selection?.kind]):null;
  const same=key!==null&&state.feEditPreviewKey===key;
  if(same&&state.feEditPreviewCutData){state.feEditPreviewMetrics.cacheHits++;spec={...spec,...state.feEditPreviewCutData};}
  state.feEditPreviewSpec=spec;state.feEditViewport?.show(spec);
  if(!key)return;
  if(Array.isArray(spec.cut_segments)){
    clearTimeout(state.feEditPreviewTimer);state.feEditPreviewAbort?.abort();state.feEditPreviewRequestKey=null;
    state.feEditPreviewVersion=(state.feEditPreviewVersion||0)+1;
    state.feEditPreviewKey=key;state.feEditPreviewCutData={cut_segments:spec.cut_segments,second_cut_segments:spec.second_cut_segments,cut_warnings:spec.cut_warnings,second_cut_warnings:spec.second_cut_warnings};return;
  }
  if(same&&state.feEditPreviewRequestKey===key){state.feEditPreviewMetrics.coalesced++;return;}
  clearTimeout(state.feEditPreviewTimer);state.feEditPreviewAbort?.abort();
  state.feEditPreviewKey=key;state.feEditPreviewCutData=null;state.feEditPreviewRequestKey=key;state.feEditPreviewVersion=(state.feEditPreviewVersion||0)+1;
  const version=state.feEditPreviewVersion;
  state.feEditPreviewTimer=setTimeout(async()=>{
    const controller=new AbortController();state.feEditPreviewAbort=controller;
    try{
      state.feEditPreviewMetrics.requests++;
      const response=await fetch('/api/fe_edit',{method:'POST',headers:{'Content-Type':'application/json'},signal:controller.signal,
        body:JSON.stringify({action:'cut_preview',...identity,plane:spec.plane,selection:spec.selection})});
      if(!response.ok)return;const data=await response.json();
      if(version!==state.feEditPreviewVersion||state.feEditPreviewKey!==key||state.meshIdentity!==meshIdentity||state.feEditIdentity?.session_id!==identity.session_id||state.feEditIdentity?.revision!==identity.revision)return;
      state.feEditPreviewCutData={cut_segments:data.cut_segments,second_cut_segments:data.second_cut_segments,cut_warnings:data.cut_warnings,second_cut_warnings:data.second_cut_warnings};
      // A part may have been picked while this read was pending. Retain the
      // newest selection instead of restoring the request's older overlay.
      state.feEditPreviewSpec={...state.feEditPreviewSpec,...state.feEditPreviewCutData};
      state.feEditViewport?.show(state.feEditPreviewSpec);
    }catch(error){if(error.name!=='AbortError')log('Cut preview: '+error.message,'warn');}
    finally{if(state.feEditPreviewRequestKey===key)state.feEditPreviewRequestKey=null;}
  },160);
}

function pickFEEditPart({signal,onProgress,plane}={}){return pickFEEditNodes({kind:'part',count:1,signal,onProgress,plane});}

function pickFEEditNodes({kind,count,signal,onProgress,plane}={}){
  cancelFEEditPicking();
  if(!state.data||!state.feEditIdentity||!workspaceOperationAvailable())return Promise.reject(Error('Start an editable copy and finish the current operation before picking GRID nodes.'));
  if(![1,2].includes(count))return Promise.reject(Error('Pick one plane GRID or two translation GRID nodes.'));
  if(signal?.aborted)return Promise.resolve({cancelled:true});
  state.geometryTools?.cancel();clearInspection();
  state.feEditViewport?.showPickedNodes([]);
  const canvas=document.getElementById('render'),cursor=canvas.style.cursor,identity={...state.feEditIdentity},meshIdentity=state.meshIdentity;
  return new Promise((resolve,reject)=>{
    const abort=()=>record.finish({cancelled:true}),keyboard=event=>{if(event.key==='Escape'){event.preventDefault();abort();}};
    const record={kind,count,nodes:[],pending:false,identity,meshIdentity,onProgress,plane,
      finish(result,error){
        if(state.feEditPicking!==record)return;
        state.feEditPicking=null;canvas.style.cursor=cursor;canvas.removeAttribute('data-fe-node-picking');
        if(result?.cancelled||error)state.feEditViewport?.showPickedNodes([]);
        signal?.removeEventListener('abort',abort);document.removeEventListener('keydown',keyboard,true);
        error?reject(error):resolve(result);
      }};
    state.feEditPicking=record;canvas.style.cursor='crosshair';canvas.dataset.feNodePicking=kind;
    signal?.addEventListener('abort',abort,{once:true});document.addEventListener('keydown',keyboard,true);
    onProgress?.({nodes:[],message:kind==='part'?'Click an element of the part to move.':count===1?'Click a GRID for the plane point.':'Click the first GRID (A); the vector will be B minus A.'});
  });
}

async function acceptFEEditNodePick(x,y){
  const record=state.feEditPicking;if(!record||record.pending)return;
  if(state.geometryTools?.active){record.finish({cancelled:true});return;}
  // FE Utils needs only the geometry hit. Inspection starts RF recovery and
  // changes the ordinary selection even when its card is later hidden.
  const id=record.kind==='part'?pickElement(x,y,{filter:'all',inspect:false,select:false}):pickNode(x,y,{inspect:false,select:false});
  if(id==null){record.onProgress?.({nodes:record.nodes,message:record.kind==='part'?'Click a visible structural element in the part to move.':'No visible GRID was found near that click. Click a mesh node.'});return;}
  if(record.kind==='part'&&!['quad','tria','bar','solid'].includes(state.elements.get(Number(id))?.group?.kind)){
    record.onProgress?.({message:'Click a shell, beam or solid element of the required part; rigid connectors do not select a structural part.'});return;
  }
  if(record.nodes.some(n=>n.id===Number(id))){record.onProgress?.({nodes:record.nodes,message:'Choose a different GRID for the second endpoint.'});return;}
  record.pending=true;
  try{
    const body=record.kind==='part'?{action:'part_at_element',...record.identity,element_id:Number(id),plane:record.plane}:{action:'node_coordinates',...record.identity,node_ids:[Number(id)]};
    const response=await fetch('/api/fe_edit',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body)});
    if(!response.ok)throw Error(await readError(response));const data=await response.json();
    if(state.feEditPicking!==record)return;
    if(state.meshIdentity!==record.meshIdentity||state.feEditIdentity?.session_id!==record.identity.session_id||state.feEditIdentity?.revision!==record.identity.revision)throw Error('The FE model changed during picking. Pick the nodes again on the current model.');
    if(record.kind==='part'){
      const ids=data.element_ids||data.part?.element_ids;
      if(!ids?.length)throw Error(data.warning||'No structural part was found for the selected element.');
      state.feEditViewport?.show({...state.feEditPreviewSpec,selected_element_ids:ids});
      record.finish({element_ids:ids,part:data.part});return;
    }
    const node=data.nodes?.find(n=>Number(n.id)===Number(id));
    if(!node||node.xyz?.length!==3||!node.xyz.every(Number.isFinite))throw Error('The working deck did not return valid GRID coordinates.');
    record.nodes.push({id:Number(node.id),xyz:[...node.xyz]});
    record.onProgress?.({nodes:record.nodes,message:record.nodes.length<record.count?'GRID A selected. Click GRID B to define B minus A.':'GRID selection complete.'});
    state.feEditViewport?.showPickedNodes(record.nodes);
    if(record.nodes.length===record.count)record.finish({nodes:record.nodes});
  }catch(error){record.finish(null,error);}
  finally{record.pending=false;}
}

async function adoptFEEditModel(response,mesh,token){
  if(!mesh?.ok||!mesh.nodes||!mesh.groups||!mesh.imported_deck?.token||!response.source)throw Error('The edited model is missing its validated mesh or source identity.');
  const previous={data:state.data,deck:state.importedDeck,values:state.values,signature:state.modelSignature,results:state.results,cases:state.resultCases,view:WingWorkspace.captureView(document,state,workspaceUI)};
  try{
    state.diskResults=null;state.importedDeck={...mesh.imported_deck,source:WingReferenceImport.source(response.source)};
    state.values={...state.values,...assessmentPolicyParameters(),'materials.allowables':readMaterialAllowables()};
    state.data=mesh;delete mesh.model_source;
    state.autoMeshPending=false;cancelAutoMeshTimer();
    await buildModelResponsive(mesh,{preserveView:true,resetIsolation:true},token);
    state.modelSignature=formSignature();state.lastEditedSignature=state.modelSignature;
    state.jobId=null;state.jobSignature=null;state.sensitivityResult=null;state.sensitivityMeta=null;state.sensitivitySignature=null;
    state.sensitivity?.resetModel(state.activeCase);state.sensitivityTables?.refresh();
    restoreWorkspaceView(previous.view);activateWorkspaceTab('feedit');
    state.rfSensitivity?.destroy();state.rfSensitivity=null;
    state.stressReport?.destroy();state.stressReport=null;state.rfAssessmentRequest=null;state.rfAssessedStamp=null;document.getElementById('panel-stressreport').replaceChildren();
    state.rfPropertyEditor?.close();state.panelTables?.resetDrafts?.();
    setModelDirty(false);markStudyModified();syncImportedModelMode();updateAnalysisValidity();
    showStats(mesh,0,0);showDeck(response.source.flattened||response.source.text,response.source.name,{}, {open:false});
    meshStatus('Edited FEM · save the deck or Study; rerun analysis for results','current');
    log('FE Utils: '+mesh.nodes.count+' GRID nodes. The edited deck is now authoritative. Original files are unchanged; previous analysis results were cleared.','good');
  }catch(error){
    state.data=previous.data;state.importedDeck=previous.deck;state.values=previous.values;state.modelSignature=previous.signature;
    if(previous.data)await buildModelResponsive(previous.data,{preserveView:true,resetIsolation:true},token);
    state.results=previous.results;state.resultCases=previous.cases;restoreWorkspaceView(previous.view);throw error;
  }
}

function syncModelNavigation(){
  const imported=!!state.importedDeck;
  const materials=document.getElementById('tab-material');
  if(materials){materials.setAttribute('aria-controls',imported?'panel-material-allowables':'group-materials');materials.title=imported?'Set assessment allowables for source materials. Elastic properties remain defined by the imported deck.':'Edit material properties and optional stress or strain allowables.';}
  for(const id of GENERATED_MODEL_TABS){
    const button=document.getElementById('tab-'+id);if(!button)continue;
    if(imported){if(!button.dataset.modelUnavailable)button.dataset.availableTitle=button.title;button.dataset.modelUnavailable='true';button.disabled=true;button.title='This form defines a Boxer-generated lifting surface. For this imported model, use Display, Loads / Cases, Constraints or Analysis.';}
    else if(button.dataset.modelUnavailable){button.disabled=false;button.title=button.dataset.availableTitle||'';delete button.dataset.modelUnavailable;delete button.dataset.availableTitle;}
  }
  for(const[id,menu]of Object.entries(WORKSPACE_MENUS)){
    const button=document.getElementById('tab-'+id);if(!button||!Array.from(menu.tabs).every(tab=>GENERATED_MODEL_TABS.has(tab)))continue;
    button.disabled=imported;button.title=imported?'Available for Boxer-generated lifting surfaces. Imported model properties are in Display / Properties.':menu.label;
  }
  if(!imported)syncLeadingEdgePropertiesTab();
}

function syncImportedModelMode(disabled=false) {
  const imported=state.importedDeck,info=document.getElementById("imported-deck-info");
  syncLeadingEdgePropertiesTab();
  state.fuelTankView?.refresh();
  syncModelNavigation();
  info.hidden=!imported;document.getElementById("form").hidden=!!imported;
  for(const field of document.querySelectorAll("[data-generated-only]"))field.hidden=!!imported;
  for(const panel of document.querySelectorAll('[data-imported-only]'))panel.hidden=!imported||panel.dataset.workspacePanel!==workspaceUI.activeTab;
  if(!state.importedCases&&typeof WingImportedCases!=='undefined')state.importedCases=WingImportedCases.create({
    casesHost:document.getElementById('imported-cases'),supportsHost:document.getElementById('imported-supports'),
    read:()=>({deck:state.importedDeck,data:state.data,caseId:state.activeCase}),selectCase:selectLoadCase,
    inspectNode:grid=>{const index=state.nodeIds?.indexOf(Number(grid));if(index>=0){activateWorkspaceTab('inspect');document.getElementById('inspect-entity').value='nodes';inspectFilterChanged();showNode(index);}},
    showSupports:()=>{setLayerVisible('SPC',true);buildLayerPanel();},
    showLoads:()=>{setLayerVisible('AERO_LOADS',true);setLayerVisible('AERO_MOMENTS',true);buildLayerPanel();},
  });
  state.importedCases?.refresh();
  if(!state.importedAnalysis)state.importedAnalysis=WingImportedAnalysis.create({host:document.getElementById('imported-analysis'),read:()=>state.importedDeck,onChange:analysis=>{
    state.importedDeck.source.analysis=analysis;state.modelSignature=formSignature();state.modelDirty=false;
    state.sensitivity?.refreshContext?.();markStudyModified();updateAnalysisValidity();
    log('Imported analysis changed to SOL'+WingImportedAnalysis.solution(state.importedDeck)+'. Run JFEM explicitly to calculate new results.');
  }});
  state.importedAnalysis.refresh(disabled||!!state.diskResults);
  const formats = document.getElementById("row-jfem.output_formats");
  if (formats) {
    formats.hidden = !!state.diskResults;
    formats.disabled = disabled || !!state.diskResults;
  }
  if(["material","computerfs"].includes(workspaceUI.activeTab))refreshMaterialAllowableEditor();
  document.getElementById('imported-analysis').hidden=!!state.diskResults||!WingImportedAnalysis.isExternalDeck(state.importedDeck);
  document.getElementById("auto-mesh").disabled=!!imported||disabled;
  for(const id of ["btn-create","btn-save","btn-save-toml","btn-view-toml","btn-open-plan-view"]){
    const button=document.getElementById(id);if(!button)continue;
    if(!button.dataset.generatedTitle)button.dataset.generatedTitle=button.title||"";
    button.disabled=!!imported||disabled;button.title=imported?"This action applies to generated lifting surfaces. The imported deck is authoritative; use Write deck or Save Study to export it.":button.dataset.generatedTitle;
  }
  const planButton=document.getElementById("btn-open-plan-view");
  if(planButton){planButton.disabled=!!imported||disabled||!state.autoMeshReady;planButton.dataset.available=String(!imported&&!!state.autoMeshReady);if(imported)planButton.title="Plan view requires a generated lifting-surface definition; an imported Reference deck has no planform drawing.";}
  const analysisNote=document.querySelector('#panel-analysis-actions > .pick-note');
  if(analysisNote){analysisNote.dataset.generatedNote??=analysisNote.textContent;analysisNote.textContent=imported?'Choose the imported-deck solution below. Source geometry, properties, loads and constraints are retained. Solver progress is shown in Log.':analysisNote.dataset.generatedNote;}
  if(imported){
    document.getElementById("imported-deck-title").textContent=state.diskResults?imported.name+" · archived JFEM results · read-only":imported.name+" · "+(imported.solution_label||"SOL"+imported.solution)+" · "+(imported.cases?.length||0)+" cases · imported "+(imported.source_format==="abaqus"?"Abaqus":"Reference");
    const warnings=document.getElementById("imported-deck-warnings");warnings.replaceChildren();
    for(const warning of imported.warnings||[]){const item=document.createElement("li");item.textContent=warning;warnings.append(item);}
  }
  if(state.diskResults){for(const id of ['btn-jfem','btn-reference','btn-save-model','btn-save-model-as','auto-save','btn-study-notes']){const button=document.getElementById(id);if(button){button.disabled=true;button.title='Stored .jfem results are read-only. Open the original deck or Study to solve or edit.';}}if(analysisNote)analysisNote.textContent='Archived results: use Results, Display and Inspect. Open the original deck or Study to run a new analysis or sensitivities.';}
  else document.getElementById('btn-study-notes').disabled=disabled;
  if(imported?.source_format==='abaqus'&&imported.analysis_ready===false){const run=document.getElementById('btn-jfem');run.disabled=true;run.title='This is a mesh without a complete supported analysis. Read Abaqus again and enable the explicit analysis setup, or provide materials, sections, constraints and steps in the source input.';if(analysisNote)analysisNote.textContent=run.title;}
}

async function loadDiskResults(file,{choose}={}) {
  if(!file)return false;
  return workspaceOperation(async token=>{
    const prepared=await WingDiskResults.read(file,{choose,onProgress:detail=>activity()?.update(token,{detail})});
    if(!prepared)return false;
    const {mesh,results}=prepared,previous={identification:state.studyWatermark?.capture(),diskResults:state.diskResults,importedDeck:state.importedDeck,data:state.data,values:state.values,allowableInput:document.getElementById("p-materials.allowables")?.value,signature:state.modelSignature,jobSignature:state.jobSignature,resultCases:state.resultCases,results:state.results,activeCase:state.activeCase,view:WingWorkspace.captureView(document,state,workspaceUI)};
    const wasBuilding=state.buildingScene;state.buildingScene=true;
    try{
      const view=WingWorkspace.newModelView(document);WingWorkspace.applyControls(document,view.controls);
      state.diskResults={name:file.name,signature:prepared.signature};state.importedDeck={...mesh.imported_deck,source:{kind:'results',name:file.name,analysis:{solution:'source'}}};
      state.values=JSON.parse(JSON.stringify(state.defaults||state.values));state.values['materials.allowables']=[];
      const allowableInput=document.getElementById('p-materials.allowables');if(allowableInput)allowableInput.value='[]';state.allowablesEditor?.destroy();state.allowablesEditor=null;
      mesh.model_params=state.values;state.data=mesh;
      state.modelSignature=state.jobSignature=prepared.signature;state.lastEditedSignature=prepared.signature;state.autoMeshPending=false;
      await buildModelResponsive(mesh,{preserveView:false,resetIsolation:true},token);
      resetImportedModelMenus();state.jobSignature=prepared.signature;state.resultVariantPreference='';
      state.resultCases=new Map(results.load_cases.map(c=>{const r=decodeResultCase(c,results,prepared.signature);if(c.variants?.length){r.variants=new Map(c.variants.map(v=>[v.id,decodeResultCase(v,results,prepared.signature)]));r.defaultVariant=c.default_variant;}return[Number(c.id),r];}));
      state.resultsLoadCaseIndependent=false;state.modelDirty=false;state.activeCase=mesh.load_cases[0].id;
      state.studyFile=null;state.studyFileHandle=null;state.studyRecentId=null;state.studyDirty=false;state.studyEpoch++;state.rfFieldIntent=null;
      state.studyNotes={text:'',history:[]};state.studyCreatedAt=state.studySavedAt=null;state.studyWatermark?.restore(null);syncStudyNotes();
      showDeck('$ Archived JFEM results: '+file.name+'\n$ The original input deck is not embedded in this binary. Open the source Study or deck to inspect the solver input.\n',file.name,{disk_results:true},{open:false});
      document.getElementById('auto-save').checked=false;state.autosave?.changed();
      // References belong to a Study and must never remain attached to an
      // unrelated archived mesh. A staged empty set is reversible on error.
      const references=await state.reference?.stagePortable([],view.reference);references?.commit();references?.finalize();
      state.rfPropertyEditor?.close();state.panelTables?.resetDrafts?.();setModelDirty(false);selectLoadCase(state.activeCase);fitView();
      updateFileStatus();showStats(mesh,file.size,0);activateWorkspaceTab('results');
      log('Opened '+file.name+': '+mesh.nodes.count+' GRID nodes; '+results.load_cases.length+' result case(s). '+mesh.imported_deck.warnings.join(' '),'good');
      meshStatus('Stored results: '+file.name,'current');refreshStressReport(true);return true;
    }catch(error){state.studyWatermark?.restore(previous.identification);const input=document.getElementById('p-materials.allowables');if(input&&previous.allowableInput!==undefined)input.value=previous.allowableInput;state.allowablesEditor?.destroy();state.allowablesEditor=null;state.diskResults=previous.diskResults;state.importedDeck=previous.importedDeck;state.data=previous.data;state.values=previous.values;state.modelSignature=previous.signature;state.jobSignature=previous.jobSignature;if(previous.data)buildModel(previous.data,{preserveView:true,resetIsolation:true});else disposeModel();state.resultCases=previous.resultCases;state.results=previous.results;state.activeCase=previous.activeCase;restoreWorkspaceView(previous.view);if(state.results)showResults();throw error;
    }finally{state.buildingScene=wasBuilding;}
  },'Opening JFEM results');
}

function syncStudyNotes() {
  const input=document.getElementById("study-note"),history=document.getElementById("study-note-history"),status=document.getElementById("study-notes-saved");
  if(input)input.value=state.studyNotes?.text || "";
  if(status)status.textContent=(state.studySavedAt ? "Study saved "+new Date(state.studySavedAt).toLocaleString()+". " : "")+"Save Study records changed notes with their save time. Notes and history belong to the Study file; TOML stores model parameters.";
  if(history){history.replaceChildren();for(const entry of [...(state.studyNotes?.history || [])].reverse()){const item=document.createElement("li"),time=document.createElement("time");time.dateTime=entry.saved_at;time.textContent=new Date(entry.saved_at).toLocaleString();item.append(time,document.createTextNode(entry.text));history.append(item);}}
}

async function rememberStudy(record) {
  try {
    const info = await state.recentStudies?.record(record);
    if (info?.id) state.studyRecentId = info.id;
  } catch (error) { log("Study saved/loaded, but its recent entry could not be stored: " + error.message, "warn"); }
}

/* --- running JFEM -------------------------------------------------------- */

async function probeJfem() {
  try {
    const res = await fetch("/api/jfem_probe", { cache: "no-store" });
    const j = await res.json();
    if (j.found) {
      log("JFEM solver found at " + j.repo, "good");
    } else {
      log("The integrated JFEM installation is incomplete. Run setup.cmd, setup.sh or setup.command " +
          "at the repository root first, then reopen JFEM-Boxer.", "warn");
    }
    return j.found;
  } catch (e) {
    return false;
  }
}

async function runJfem() {
  if(state.diskResults){showOperationError('Stored results are read-only','Open the original deck or Study to run JFEM.');return;}
  if (state.busy || state.exportBusy || state.polling || state.solverStarting || state.sensitivityBusy || state.rfSensitivityBusy || state.loadingInput || state.meshRequestInFlight) {
    const pending=state.polling||state.solverStarting?'an FE analysis':state.meshRequestInFlight?'a mesh update':
      state.sensitivityBusy||state.rfSensitivityBusy?'a sensitivity run':state.exportBusy?'an export':state.loadingInput?'input loading':'another operation';
    log("JFEM could not start while "+pending+" is in progress.","warn");
    return;
  }
  try{assertReserveFactorDraftFinished();collectParams();}catch(error){
    log("JFEM input check failed. "+error.message,"err");
    showOperationError('Cannot start analysis',error.message);return;
  }
  cancelAutoMeshTimer();
  state.autoMeshPending = false;
  state.solverStarting = true;
  beginAnalysisResults('JFEM analysis',{source:'jfem'});
  state.jobAnalysisEpoch=state.analysisEpoch;
  state.jfemCompletion=null;
  const logDownload = document.getElementById("log-download");
  if(logDownload)logDownload.hidden=true;
  const preparationStarted=performance.now();
  state.runActivityStarted=preparationStarted;
  const token = activity()?.begin("Preparing JFEM analysis", {detail:state.importedDeck?'Using the imported model and writing its analysis input…':"Building the model and writing solver inputs…"});
  let launched = false;
  try {
  // The results are indexed onto the current mesh, so regenerate first and
  // make sure what is on screen is what gets solved.
  if(state.data?.imported_deck&&!state.importedDeck)throw Error('Imported source identity is missing. Reopen the saved Study or read the deck again; wing generation has been prevented.');
  const built = state.importedDeck ? !!state.data : await createFEM({ forSolver: true, preserveView: true });
  if(state.importedDeck)log('Imported deck route: '+state.importedDeck.name+' · SOL'+WingImportedAnalysis.solution(state.importedDeck)+' · original geometry is reused; no wing meshing or aerodynamic calculation.');
  if (!built) throw Error(state.importedDeck ? "The imported model is unavailable. Reopen the deck or its saved Study." :
    "Model generation did not finish. Check the mesh messages above. No solver job was submitted.");
  if (state.modelDirty) {
    log("The parameters changed during generation; update the model before running JFEM.", "warn");
    return;
  }

  let params;
  try {
    params = collectParams();
  } catch (e) {
    log(e.message, "err");
    return;
  }

  setBusy(true);
  clearSensitivityMap();
  state.jobSignature = state.modelSignature;
  const solution = state.importedDeck ? WingImportedAnalysis.solution(state.importedDeck) : params["output.solution"];
  log("Preparing SOL" + solution + " input and checking the solver environment…");
  try {
    const res = await postParams("/api/run_jfem", params, token);
    if (!res.ok) {
      log("could not start the run: " + (await readError(res)), "err");
      setBusy(false);
      return;
    }
    const j = await res.json();
    if (j.deck_text !== undefined) showDeck(j.deck_text, j.deck, j.deck_metadata);
    logMeshQuality(j);
    state.jobId = j.job;
    if(state.propertyAnalysisAction?.running)state.propertyAnalysisAction.launchedJob=j.job;
    if (logDownload) { logDownload.href = "/api/jfem_log?job=" + encodeURIComponent(j.job); logDownload.hidden = false; }
    state.logCursor = 0;
    log("deck written: " + j.deck + " (" + j.deck_lines + " lines, " +
        j.solution + ")");
    log("solver: " + j.repo);
    log("Submitted " + j.job + " to the Julia solver." + (j.out_dir ? " Output folder " + j.out_dir : ""));
    log("Julia may spend several minutes compiling a solution the first time you use it. If a step runs quietly, you'll see an elapsed-time update every 15 seconds.");
    document.getElementById("btn-stop-jfem").hidden = false;
    state.polling = true;
    log("Analysis input/model/deck preparation before launch: "+((performance.now()-preparationStarted)/1000).toFixed(2)+" s (separate from solver-process timings).","preparation");
    solverActivity(true);
    state.solverStarting = false;
    launched = true;
    meshStatus(state.autoMeshPending ? "Model update queued until JFEM finishes" : "JFEM is running", "running");
    pollJfem();
    return true;
  } catch (e) {
    log("could not start the run: " + e.message, "err");
    setBusy(false);
  }
  } catch (e) {
    log("Could not prepare the JFEM analysis: " + (e.message || String(e)), "err");
    activity()?.announce("JFEM preparation failed", {state:"error", detail:e.message || String(e)});
  } finally {
    activity()?.end(token);
    state.solverStarting = false;
    if (!launched) {
      state.jfemCompletion={epoch:state.jobAnalysisEpoch,outcome:"failed"};
      solverActivity(false); setBusy(false);
    }
  }
}

async function pollJfem() {
  if (!state.jobId || !state.polling) return;
  const jobId = state.jobId;
  let terminal = false;
  state.pollTimer = null;
  try {
    const res = await fetch("/api/jfem_status?job=" + encodeURIComponent(jobId) +
                            "&from=" + state.logCursor, { cache: "no-store" });
    if (state.jobId !== jobId || !state.polling) return;
    if (!res.ok) {
      throw new Error(await readError(res));
    }
    const j = await res.json();
    if (state.jobId !== jobId || !state.polling) return;
    state.logCursor = Number.isFinite(j.next_line) ? j.next_line : j.total_lines;
    if (j.omitted_lines > 0) log(j.omitted_lines.toLocaleString() + " older solver lines skipped in the live view; full output remains in " + j.log_path, "warn");
    // Keep transport JSON in the downloadable disk log. The console shows
    // readable stages. Running operator counts already have [MODES] messages.
    const readableLines=(j.lines || []).map(ln => ln.trim()).filter(Boolean).flatMap(raw=>{
      const prefix=raw.match(/^\[Case \d+, SOL\d+\] /)?.[0]||'';
      const line=raw.slice(prefix.length);
      if(line.startsWith('[JFEM_PROGRESS] ')){
        try{
          const event=JSON.parse(line.slice('[JFEM_PROGRESS] '.length));
          // Current workers also emit a plain-language [Phase] line. Keep
          // the legacy labels for older workers and completion timings.
          if(event.resumed||event.state==='started'&&typeof event.description==='string'&&event.description)return[];
          if(typeof event.label!=='string')return[raw];
          const duration=Number.isFinite(event.elapsed_seconds)&&event.state!=='started'?' · '+Math.round(event.elapsed_seconds)+' s':'';
          const wall=Number.isFinite(event.timing?.wall_seconds)?event.timing.wall_seconds:event.elapsed_seconds;
          const aggregateCompiler=Number.isFinite(wall)&&event.timing?.compilation_seconds>wall;
          const compilation=Number.isFinite(event.timing?.compilation_seconds)?
            aggregateCompiler?' (aggregate compiler work across threads '+Math.round(event.timing.compilation_seconds)+' s; numerical wall time cannot be separated)':
              ' (Julia compilation '+Math.round(event.timing.compilation_seconds)+' s)':'';
          return[prefix+'[Stage] '+event.label+' · '+event.state+duration+compilation];
        }catch{return[raw];}
      }
      if(line.startsWith('[JFEM_MODAL_PROGRESS] ')){
        try{
          const m=JSON.parse(line.slice('[JFEM_MODAL_PROGRESS] '.length));
          if(m.state==='running')return[];
          if(typeof m.label!=='string'||typeof m.state!=='string')return[raw];
          const details=['[SOL103] '+m.label,m.state];
          if(Number.isFinite(m.requested))details.push(m.requested+' requested');
          if(Number.isFinite(m.converged))details.push(m.converged+' converged');
          if(Number.isFinite(m.iteration))details.push(m.iteration+' iterations');
          if(Number.isFinite(m.residual))details.push((m.residual_kind==='original_pencil'||m.phase==='recovery'?'original':'transformed')+' residual '+m.residual.toExponential(3));
          if(Number.isFinite(m.elapsed_seconds)&&m.state!=='started')details.push(m.elapsed_seconds.toFixed(2)+' s');
          return[prefix+details.join(' · ')];
        }catch{return[raw];}
      }
      if(line.startsWith('[JFEM_TIMINGS] '))return[];
      return[raw];
    });
    logBatch(readableLines.map(t => ({ text: "  " + t,
      kind: /\[(?:check|warning|cancelled)\]|retrying with a smaller load step/i.test(t) ? "warn" :
        /error|failed|\[failure\]|exception|stacktrace/i.test(t) ? "err" :
        /warning/i.test(t) ? "warn" : /\[phase\]/i.test(t)?"preparation":
        /accepted applied load|\[completed\]/i.test(t) ? "good" : "info" })));
    badge((j.state === "running" ? "JFEM is running" : "JFEM " + j.state) + "  " + j.seconds.toFixed(0) + " s elapsed",
          j.state === "running" ? "run" : (j.state === "done" ? "" : "bad"));
    solverActivity(j.state === "running", j.progress,{outcome:j.state});

    if (j.state === "running" || j.has_more || j.log_done === false) {
      // Drain bounded batches without freezing a frame or racing the result
      // request. The terminal batch must be shown before loading results.
      state.pollTimer = setTimeout(pollJfem, j.has_more ? 150 : 700);
      return;
    }
    terminal = true;
    for(const entry of WingRunTimings.entries(j))log(entry.text,entry.kind);
    if(state.jobAnalysisEpoch!==state.analysisEpoch){
      log('JFEM '+j.state+'. Its display was superseded by a newer analysis.','info');
      finishRun(true,'superseded');return;
    }
    if (j.state !== "done") {
      log("JFEM " + j.state + ": " + (j.message || "see the log above"), j.state === "failed" ? "err" : "warn");
      const lastStage=j.progress?.failed_stage||j.progress?.modal?.label||j.progress?.stage_message||j.progress?.stage;
      if(lastStage)log("Last reported step for " + jobId + " · " + lastStage, "warn");
      if(j.state === "failed" && j.exit_code)log("Solver return code " + j.exit_code, "err");
      if(j.state==='failed'&&j.progress?.check_hint)log("What to check next · "+j.progress.check_hint,"warn");
      log("Open the full solver log for the original diagnostic and call stack. File " + j.log_path);
      for (const run of j.runs || []) {
        log(run.case_label + " · SOL" + run.solution + ": " + run.state + (run.message ? " — " + run.message : ""), run.state === "done" ? "good" : "warn");
      }
      if (!j.results_available) { finishRun(false, j.state, j.message || "No completed results are available. See the solver output above."); return; }
    }
    log(j.state==="done"?"Reading the solver output and matching results to the displayed model.":
      "Reading the available results. Check each case's status and accepted load before using them.","preparation");
    const loaded = await loadJfemResults();
    if(state.jobAnalysisEpoch!==state.analysisEpoch){finishRun(true,'superseded');return;}
    if (loaded !== false && (!state.rfFieldIntent || !document.getElementById('auto-reserve-factors')?.checked) && typeof activateWorkspaceTab === "function") activateWorkspaceTab("results");
    finishRun(loaded !== false, loaded === false && j.state === "done" ? "results_error" : j.state, loaded === false ? state.resultReadError : j.message);
  } catch (e) {
    if (state.jobId !== jobId || !state.polling) return;
    if (terminal) {
      log("The solver finished, but its results could not be read: " + e.message, "err");
      finishRun(false, "results_error", e.message || String(e));
      return;
    }
    // A disconnected status request does not prove the solver has stopped.
    // Keep model updates queued until the server confirms a terminal state.
    log("Waiting to reconnect to JFEM: " + e.message, "warn");
    meshStatus("Waiting for JFEM status; model updates remain queued", "pending");
    solverActivity(true,{stage:"unknown",stage_category:"preparation",message:"Connection interrupted; the active solver phase is unknown. Retrying."});
    state.pollTimer = setTimeout(pollJfem, 2000);
  }
}

function finishRun(ok, outcome = "", detail = "") {
  state.jfemCompletion={epoch:state.jobAnalysisEpoch,outcome:outcome||(ok?"done":"failed")};
  if (state.pollTimer !== null) clearTimeout(state.pollTimer);
  state.pollTimer = null;
  state.polling = false;
  const propertyAction=state.propertyAnalysisAction;
  if(!ok&&propertyAction?.epoch===state.studyEpoch&&propertyAction.launchedJob===state.jobId){propertyAction.launchedSignature=null;propertyAction.failedJob=state.jobId;propertyAction.retry=true;propertyAction.pending=true;}
  solverActivity(false);
  const title=outcome==='superseded'?'JFEM completed':ok&&(!outcome||outcome==="done")?"JFEM results ready":outcome==="cancelled"?"JFEM cancelled":outcome==="partial"?"JFEM partial results":outcome==="results_error"?"JFEM results could not be displayed":"JFEM failed";
  if(!ok)log(title+": "+(detail||"No usable results were returned. See the solver output above."), outcome==="cancelled"?"warn":"err");
  activity()?.announce(title,{
    started:state.solverActivityStarted??performance.now(),
    state:ok&&(!outcome||outcome==="done")?"completed":outcome==="cancelled"||outcome==="partial"?"cancelled":"error",
    detail:detail||"See Log for numerical execution, compilation, preparation and result-reading timings."});
  meshStatus(state.modelDirty ? "Model changes are waiting" : "Model is up to date", state.modelDirty ? "stale" : "current");
  const fieldIntent=state.rfFieldIntent;
  if(ok&&outcome!=='superseded'&&state.jobAnalysisEpoch===state.analysisEpoch&&fieldIntent?.analysisEpoch===state.analysisEpoch)
    fieldIntent.waitForAnalysis=false;
  setBusy(false);
  if(ok&&(!outcome||outcome==='done')&&state.jobAnalysisEpoch===state.analysisEpoch&&
     document.getElementById('auto-reserve-factors')?.checked&&
     Array.from(state.resultCases?.values()||[]).some(result=>WingStressReportData.analysisNumber(result)===101))
    void computeReserveFactors();
  resumeReserveFactorField();
  document.getElementById("btn-stop-jfem").hidden = true;
  if(outcome==='superseded')badge('');
  else if (outcome && outcome !== "done") badge((outcome==="results_error"?title:"JFEM " + outcome) + (ok ? " · available results shown" : ""), "bad");
  else if (!ok) badge("JFEM failed", "bad");
}

async function stopJfem() {
  if (!state.jobId) return;
  try {
    await fetch("/api/jfem_stop?job=" + encodeURIComponent(state.jobId),
                { method: "POST" });
    log("asked the solver to stop", "warn");
  } catch (e) {
    log("could not stop the run: " + e.message, "err");
  }
}

async function loadJfemResults() {
  state.resultReadError = "";
  const jobId=state.jobId,analysisEpoch=state.analysisEpoch;
  const readStarted=performance.now();
  const token = activity()?.begin("Loading analysis results", {detail:"Reading solver output and building contours…"});
  try {
  const res = await fetch("/api/jfem_results?job=" + encodeURIComponent(jobId),
                          { cache: "no-store" });
  if (!res.ok) {
    state.resultReadError = "Could not read the results: " + (await readError(res));
    log(state.resultReadError, "err");
    return false;
  }
  const buf = await res.arrayBuffer();
  const byteLength = buf.byteLength;
  const receivedAt=performance.now();activity()?.update(token,{detail:"Decoding the received result payload…"});
  const r = await decodePayload(buf);
  const decodedAt=performance.now();activity()?.update(token,{detail:"Preparing result contours and display…"});
  await paintActivity();
  if(jobId!==state.jobId||analysisEpoch!==state.analysisEpoch)return false;

  const n = state.data ? state.data.nodes.count : 0;
  if (r.node_count !== n) {
    log("the results hold " + r.node_count + " nodes but the displayed mesh " +
        "has " + n + "; showing the numbers only", "warn");
  }

  state.resultsLoadCaseIndependent = r.load_case_independent===true;
  state.resultCases = decodeResultCases(r,state.jobSignature);
  // A SOL105 source may open on its static preload subcase; only its STATSUB
  // eigen subcases have completed result records in the native response.
  selectLoadCase(state.importedDeck&&!state.resultCases.has(state.activeCase) ? state.resultCases.keys().next().value : state.activeCase);
  const usable=[];
  for(const [caseId,record] of state.resultCases) {
    for(const result of record.variants?.values() || [record]) {
      const reasons=[...result.validationIssues];
      if(result.available===false)reasons.push(result.message||"The solver did not produce results for this analysis.");
      else if(!result.static&&!result.modes.length&&!result.compactBuckling)reasons.push("No static displacement, eigenmode or compact buckling result was returned.");
      if(reasons.length)log("Case "+caseId+(result.variantId?" · "+result.variantId:"")+": results unavailable — "+reasons.join(" "),"warn");
      else {
        usable.push(result);
        log(solverResultSummary(caseId,result),result.convergence?.partial||result.historical?'warn':'good');
      }
    }
  }
  if(!usable.length) {
    state.resultReadError="The solver output contains no results compatible with the displayed model. See the case-specific reasons above.";
    log(state.resultReadError,"err");
    return false;
  }
  if(state.rfFieldIntent&&!WingStressReportData.caseList({...stressReportContext(),running:false}).included.length){
    state.rfFieldIntent=null;state.stressReport?.syncFieldState();
    log('RF display was not resumed: this analysis has no eligible current SOL101 or full-load SOL106 strength results. Its FE results are shown instead.','info');
  }
  if(!state.polling)refreshStressReport(true);
  const results = usable.includes(state.results) ? state.results : usable[0];

  log("Matched "+usable.length+" result set"+(usable.length===1?"":"s")+" to the displayed model ("+(byteLength/1024).toFixed(0)+" kB).");
  if(results.outDir)log("Solver output folder · " + results.outDir);
  log("Results phases: requesting/receiving "+((receivedAt-readStarted)/1000).toFixed(2)+" s; decoding "+((decodedAt-receivedAt)/1000).toFixed(2)+" s; contour/display preparation "+((performance.now()-decodedAt)/1000).toFixed(2)+" s.","preparation");
  log("Results reading, decoding and display preparation: "+((performance.now()-readStarted)/1000).toFixed(2)+" s (separate from solution time).","preparation");
  markStudyModified();
  return true;
  } finally { activity()?.end(token); }
}

function solverResultSummary(caseId,result) {
  const number=value=>Number(value.toPrecision(5)).toString();
  const analysis=String(result.analysis||'').replaceAll('_',' ');
  const parts=['Case '+caseId+(analysis?' · '+analysis:'')];
  if(result.historical)parts.push('Historical results. Rerun to use the current model formulation.');
  if(result.convergence?.partial){
    const scale=result.convergence.exported_load_scale;
    parts.push('Partial solution'+(Number.isFinite(scale)?' at '+number(100*scale)+'% of the requested load':'')+'.');
  }
  if(result.modeKind==='frequency'){
    const first=result.modes[0];
    parts.push('Loaded '+result.modes.length+' vibration mode'+(result.modes.length===1?'':'s')+'.');
    if(Number.isFinite(first?.freq))parts.push('Mode '+first.mode+' has a frequency of '+number(first.freq)+' Hz.');
  }else if(result.modeKind==='buckling'){
    const first=result.modes[0]||result.bucklingRoots[0],factor=first?.loadFactor??first?.load_factor;
    if(Number.isFinite(factor))parts.push('The first reported buckling factor is '+number(factor)+' times the reference load.');
    if(result.compactBuckling)parts.push('Compact output contains load factors without mode shapes.');
  }else if(Number.isFinite(result.static?.maxDisp)){
    parts.push('Maximum nodal displacement is '+number(result.static.maxDisp)+' in the model’s length units.');
  }
  return parts.join(' ');
}

function decodeResultCases(payload,signature) {
  const cases=payload.load_cases?.length?payload.load_cases:[{...payload,id:1}];
  return new Map(cases.map(item=>{
    const record=decodeResultCase(item,payload,signature);
    if(item.variants?.length){
      record.variants=new Map(item.variants.map(variant=>[variant.id,decodeResultCase(variant,payload,signature)]));
      record.defaultVariant=item.default_variant||(record.variants.has('sol106')?'sol106':'sol101');
      if(record.variants.get('sol106')?.convergence?.partial&&record.variants.get('sol106')?.available)
        document.getElementById('compare-results').checked=true;
    }
    return[Number(item.id),record];
  }));
}

function decodeResultCase(payload,r,signature) {
  const n=state.data?.nodes.count||0;
  const resultNodes=payload.node_count??r.node_count;
  const vector=(bytes,label)=>{
    const values=asF32(bytes);
    if(values.length!==3*resultNodes||!values.every(Number.isFinite))
      throw Error("Invalid "+label+" in analysis results: expected "+(3*resultNodes)+" finite components, received "+values.length+". The result was not applied to the model.");
    return values;
  };
  // Both the response envelope and case must belong to this source. Checking
  // only one lets mixed/imported cases inherit the current generated signature.
  const importedSignatures=[r.imported_signature,payload.imported_signature].filter(value=>value!==undefined);
  const importedAnalyses=[r.imported_analysis,payload.imported_analysis].filter(value=>value!==undefined);
  const sourceMatches=state.diskResults ? r.disk_signature===state.diskResults.signature&&payload.disk_signature===state.diskResults.signature : state.importedDeck ? importedSignatures.length>0&&importedSignatures.every(value=>value===state.importedDeck.signature)&&(importedAnalyses.length?importedAnalyses:[undefined]).every(value=>WingImportedAnalysis.matches(value,state.importedDeck)) :
    importedSignatures.length===0&&[r.source_model_params||r.model_params,payload.source_model_params||payload.model_params].filter(Boolean).every(params=>formSignature(params)===state.modelSignature);
  // Case-effective parameters include load/fuel overrides. Their immutable
  // source parameters identify the Study that produced them; older payloads
  // retain the stricter original model_params check.
  const validationIssues=[];
  if(r.node_count!==n||resultNodes!==n)validationIssues.push("Result node count ("+resultNodes+"; envelope "+r.node_count+") differs from the displayed mesh ("+n+").");
  if(signature!==state.modelSignature)validationIssues.push("The model changed after this analysis was started; rerun the current model.");
  if(!sourceMatches)validationIssues.push(state.importedDeck?"The result belongs to a different imported deck or analysis configuration.":"The result source parameters do not match the current Study.");
  const expectedLoadVersion=state.data?.loads?.load_application_version;
  const resultLoadVersions=[r.load_application_version,payload.load_application_version].filter(value=>value!==undefined);
  // Fixed section constants can change without changing user parameters or
  // node coordinates. The generated formulation token guards both those
  // properties/inertia loads and the aerodynamic load convention. Geometry
  // still permits historical viewing; imported decks retain their own identity.
  const historicalLoads=!state.importedDeck&&!!expectedLoadVersion&&
    (!resultLoadVersions.length||resultLoadVersions.some(value=>value!==expectedLoadVersion));
  const results = {
    analysis: payload.analysis_type || r.analysis_type,
    signature,
    meshIdentity:signature===state.modelSignature?state.meshIdentity:null,
    variantId: payload.variant_id || (["sol101","sol103","sol105","sol106"].includes(payload.id) ? payload.id : null),
    source:payload.source||r.source, historical:payload.historical===true||r.historical===true||historicalLoads,
    loadApplicationVersion:payload.load_application_version??r.load_application_version??null,
    variantLabel: payload.label || "",
    available: payload.available !== false,
    status: payload.status || "complete",
    message: (payload.message || "")+(historicalLoads?" Historical model formulation: rerun the analysis to use the current structural properties, aerodynamic model and loads.":""),
    convergence: payload.convergence || null,
    loadScale: payload.load_scale ?? payload.convergence?.exported_load_scale ?? 1,
    followerLoading: payload.follower_loading || null,
    comparisonMethod: payload.comparison_method || null,
    reactions: payload.reactions && payload.reactions.available !== false && payload.available !== false ? {
      nodes: asI32(payload.reactions.nodes), forces: asF32(payload.reactions.forces),
      moments: payload.reactions.moments ? asF32(payload.reactions.moments) : null,
    } : null,
    reactionNote: payload.reactions?.reason || payload.reactions?.note || "",
    modeKind: payload.mode_kind || r.mode_kind || "none",
    compactBuckling:payload.compact_buckling===true,
    bucklingRoots:payload.buckling_roots||[],
    outputOptions:payload.output_options||null,
    elementEnergy:payload.element_energy||null,
    summary: payload.summary || [],
    report: payload.report_md || (payload.available === false ? payload.message || "No completed results are available for this analysis." : r.report_md || ""),
    outDir: payload.out_dir || r.out_dir,
    modes: [],
    static: null,
    contours: [],
    matches: validationIssues.length===0,
    validationIssues,
    elementResults: payload.available === false ? {} : payload.element_results || {},
    modelParams: payload.model_params || r.model_params || state.values,
  };

  for (const m of results.available ? payload.modes || [] : []) {
    results.modes.push({
      mode: m.mode,
      freq: m.freq_hz,
      loadFactor: m.load_factor,
      eigenvalue: m.eigenvalue,
      peakTranslation:m.peak_translation||null,
      elementEnergy:m.element_energy||null,
      energyContours:(m.energy_contours||[]).map(decodeEnergyContour),
      maxDisp: m.max_disp,
      meffX: m.meff_x, meffY: m.meff_y, meffZ: m.meff_z,
      shape: vector(m.shape,"mode "+m.mode+" translations"),
      // Rotations are axial vectors; the cyclic, right-handed model-to-view
      // permutation applies to them exactly as it does to translations.
      rotation: m.rotation ? permute(vector(m.rotation,"mode "+m.mode+" rotations")) : null,
    });
  }
  if (payload.static && results.available) {
    results.static = {
      disp: vector(payload.static.disp,"static translations"),
      rotation: payload.static.rotation ? permute(vector(payload.static.rotation,"static rotations")) : null,
      maxDisp: payload.static.max_disp,
    };
  }
  for (const c of results.available ? payload.contours || [] : []) {
    results.contours.push({
      name: c.name, unit: c.unit, min: c.min, max: c.max, domain: c.domain, note: c.note,
      values: asF32(c.values),
      location: c.location || "node",
      ids: c.ids ? asI32(c.ids) : null,
    });
  }

  for (const c of results.contours) {
    if (c.location === "element" && c.ids) c.byId = new Map(Array.from(c.ids, (id, i) => [id, c.values[i]]));
  }
  results.baseContours=results.contours.slice();
  results.preloadEnergyContours=(payload.preload_energy_contours||[]).map(decodeEnergyContour);
  if(typeof WingStudyResults!=='undefined')WingStudyResults.remember(results,payload,r);
  return results;
  }

function decodeEnergyContour(c){
  const values=asF32(c.values),ids=asI32(c.ids);
  return {...c,values,ids,byId:new Map(Array.from(ids,(id,i)=>[id,values[i]]))};
}

/* --- Babylon scene ------------------------------------------------------- */

function viewportDisplayActions() {
  const change=(id,value)=>{const control=document.getElementById(id);if(!control)return;if(control.type==="checkbox")control.checked=value;else control.value=value;control.dispatchEvent(new Event("change",{bubbles:true}));};
  return [
    {id:"reference",icon:'<path d="m4 7 8-4 8 4v10l-8 4-8-4zm0 0 8 4 8-4M12 11v10"/>',
      read:()=>{const items=state.reference?.entries||[],on=items.some(entry=>entry.visible);return{label:"Reference",active:on,disabled:!items.length,title:!items.length?"Load a 3D reference in Display / Reference Geometry":on?"Hide all reference geometry":"Show all reference geometry"};},
      toggle:()=>state.reference?.setAllVisible(!state.reference.entries.some(entry=>entry.visible))},
    entityFamilyAction("geometry","Geometry","geometric","Geometry",'<path d="M2 14c5-7 13-9 20-7-3 5-10 9-20 7zM8 9.5v5M13 7.5v6M18 6.8v4"/>'),
    entityFamilyAction("fe","FE model","FE","Entities",'<path d="M3 6h18v12H3zM9 6v12M15 6v12M3 12h18"/><circle cx="9" cy="12" r="1.3"/><circle cx="15" cy="12" r="1.3"/>'),
    {id:"surfaces",icon:'<path d="m3 7 9-4 9 4-9 4zM3 7v10l9 4 9-4V7M12 11v10M5 9l14 7M5 13l10 5"/>',
      read:()=>{const solid=document.getElementById("surface-mode").value==="solid";return{label:solid?"Solid":"Translucent",active:solid,title:solid?"Structural surfaces are solid. Click for translucent surfaces.":"Structural surfaces are translucent. Click for solid surfaces."};},
      toggle:()=>change("surface-mode",document.getElementById("surface-mode").value==="solid"?"translucent":"solid")},
    {id:"beams",icon:'<path d="M5 3h14v4h-5v10h5v4H5v-4h5V7H5z"/>',
      read:()=>{const sections=document.getElementById("beam-style").value==="sections";return{label:sections?"Bars 3D":"Bars lines",active:sections,title:sections?"Explicit sections, or area-equivalent squares/circular rod approximations when the shape is unknown. Display only; I/J are unchanged. Click for lines.":"Bar centerlines. Click for explicit or area-equivalent 3D sections."};},
      toggle:()=>change("beam-style",document.getElementById("beam-style").value==="sections"?"lines":"sections")},
    ...[["ground","show-ground-plane","Ground",'<path d="m2 15 10-8 10 8-10 7zM6 12l12 6M10 9l12 6M6 18 16 10M10 21l10-8"/>'],["symmetry","show-symmetry-plane","Symmetry",'<path d="M12 2v20M3 7l6-3v16l-6-3zm18 0-6-3v16l6-3z"/>']].map(([id,control,label,icon])=>({id,icon,read:()=>({label,active:document.getElementById(control)?.checked===true,title:(document.getElementById(control)?.checked?"Hide ":"Show ")+label.toLowerCase()+" plane"}),toggle:()=>change(control,!document.getElementById(control).checked)})),
  ];
}

function initScene(initializedEngine = null) {
  const canvas = document.getElementById("render");
  state.engine = initializedEngine || new BABYLON.Engine(canvas, true, {
    preserveDrawingBuffer: true,
    stencil: true,
  });
  const scene = new BABYLON.Scene(state.engine);
  state.scene = scene;
  // The model uses x aft, y span, z up; Babylon is shown with y up, so the
  // axes are cycled on the way in. A cyclic permutation keeps the system
  // right handed, which keeps the element normals consistent.
  scene.useRightHandedSystem = true;
  let background = document.getElementById("background-color")?.value || "#0e131a";
  try { background = localStorage.getItem("wingfegen-background") || background; } catch (_) {}
  applyBackgroundColor(background, false);
  // Later VLM/helpers passes still obey opaque structural depth. Babylon
  // clears each rendering group's depth by default, which made rear geometry
  // appear through Solid skins even though their material was fully opaque.
  scene.setRenderingAutoClearDepthStencil(1, false);
  scene.setRenderingAutoClearDepthStencil(2, false);
  applyBarDepthPolicy();
  if(typeof WingTransparency!=="undefined")state.transparency=WingTransparency.create({
    BABYLON,scene,
    throughMeshes:()=>document.getElementById("show-bars-through")?.checked?state.barMeshes:[],
    onUnsupported:()=>log("This graphics device uses approximate transparency sorting; overlapping surfaces may change order while rotating. Solid display remains available.","warn"),
  });

  state.camera = new BABYLON.ArcRotateCamera(
    "cam", -Math.PI / 3, Math.PI / 3, 12, BABYLON.Vector3.Zero(), scene);
  state.camera.attachControl(canvas, true);
  state.camera.wheelDeltaPercentage = 0.02;
  // Retain native sensitivity for touch/control-key gestures. Right-button
  // mouse pan below instead keeps the picked point exactly under the cursor.
  state.camera.panningSensibility = 400 / 1.5;
  state.camera.useInputToRestoreState = false;
  // Middle click centers a node; middle+right, then releasing right while
  // holding middle, arms the CATIA zoom drag without panning or orbiting.
  state.camera.inputs.attached.pointers.buttons = [0, 2];
  state.catiaZoom?.destroy();
  state.catiaZoom=WingViewportTools.installCatiaZoom({canvas,camera:state.camera,onChange:()=>{state.viewportTools?.refresh();markStudyViewModified();}});
  state.cursorPan?.destroy();
  state.cursorPan=WingViewportTools.installCursorPan({canvas,scene,camera:state.camera,beforeRay:()=>state.viewportTools?.refresh(),onChange:()=>{state.annotations?.invalidate();markStudyViewModified();}});
  canvas.title="Left drag: orbit · Right drag: pan · Wheel: zoom · CATIA zoom: press middle + right, release right, then move up/down while holding middle · Middle click: center a node";
  state.camera.minZ = 0.01;
  state.camera.lowerRadiusLimit = 0.05;
  state.camera.lowerBetaLimit = 0.001;
  state.lineQuality = WingLineQuality.create({BABYLON,scene,camera:state.camera});
  let cameraStamp = "";
  state.camera.onViewMatrixChangedObservable.add(() => {
    const c = state.camera, stamp = [c.alpha,c.beta,c.radius,...c.target.asArray(),c.mode,c.orthoLeft,c.orthoRight,c.orthoTop,c.orthoBottom].join(",");
    const changed = cameraStamp && cameraStamp !== stamp; cameraStamp = stamp;
    if (changed && !state.busy && !state.buildingScene) markStudyViewModified();
  });
  if (typeof WingViewportTools !== "undefined") state.viewportTools = WingViewportTools.create({
    scene,camera:state.camera,engine:state.engine,host:document.getElementById("viewport-tools"),
    onView:(_name,alpha,beta)=>setView(alpha,beta),onChange:markStudyViewModified,
    onSaveSVG:saveViewportSVG,onExportError:error=>log("SVG export: "+error.message,"err"),
    displayActions: viewportDisplayActions(),
    translucency:{
      read:()=>({value:document.getElementById("surface-translucency").value,visible:document.getElementById("surface-mode").value==="translucent"}),
      change:value=>{const input=document.getElementById("surface-translucency");input.value=value;input.dispatchEvent(new Event("input",{bubbles:true}));},
    },
    ground: {
      read:()=>{const input=document.getElementById("ground-plane-z");return{value:input.value,error:input.validationMessage,visible:document.getElementById("show-ground-plane").checked,units:state.importedDeck?'source':'m'};},
      change:(value,commit)=>{const input=document.getElementById("ground-plane-z");input.value=value;input.dispatchEvent(new Event(commit?"change":"input",{bubbles:true}));},
    },
    measurement: {panel:document.getElementById("measure-tool"),start:()=>state.geometryTools?.restart(),cancel:()=>state.geometryTools?.cancel()},
    inspection: {
      read: () => { const select=document.getElementById("inspect-entity");return {active:workspaceUI.activeTab==="inspect",value:select.value,options:Array.from(select.options,option=>({value:option.value,label:option.textContent,disabled:option.disabled}))}; },
      activate: () => activateWorkspaceTab("inspect"),
      deactivate: leaveInspection,
      select: value => { document.getElementById("inspect-entity").value=value;inspectFilterChanged();markStudyViewModified(); },
    },
  });

  if (typeof WingSceneLighting !== "undefined") state.sceneLighting = WingSceneLighting.create({
    BABYLON,scene,host:document.getElementById("scene-lighting-controls"),onChange:markStudyViewModified,
  });

  state.root = new BABYLON.TransformNode("model", scene);
  if (typeof WingGeometryTools !== "undefined") state.geometryTools = WingGeometryTools.create(BABYLON, {
    scene, camera: state.camera, engine: state.engine, canvas, getState: () => state,
    getPositions: currentPositions, visibleNodes: visibleNodeIndices, markerRadius,
    decodeFloat: asF32, groupIds, sections: typeof WingSections !== "undefined" ? WingSections : null,
    format: eng, onHelp: openHelp, clearSelection: clearInspection,
  });
  if (typeof WingAnnotations !== "undefined") {
    state.annotations = WingAnnotations.create({ scene, camera: state.camera, engine: state.engine, canvas,
      getState: () => state, getPositions: currentPositions, getDisplacementPeak });
  }
  if (typeof WingReference !== "undefined") {
    let referenceDefinition="[]";
    state.reference = WingReference.create({
      scene, camera: state.camera, engine: state.engine,
      host: document.getElementById("reference-panel"),
      onLog: (text, kind) => log(text, kind),
      onHelp: (title, paragraphs) => openHelp({ title, paragraphs }),
      onChange: reference => {
        const definition=JSON.stringify(reference.entries.map(entry=>[entry.id,entry.name,entry.units,entry.axis,reference.getTransform(entry)]));
        if(definition!==referenceDefinition){referenceDefinition=definition;markStudyModified();}else markStudyViewModified();
        state.viewportTools?.syncDisplay();
        state.geometryDisplay?.syncReferences();
        state.loftCuts?.refreshReferences?.();
        syncLoftCuts();
      },
    });
  }
  installGeometryControls();
  installPicking(canvas);
  state.ribBayFilter=WingRibBayFilter.create({state,document,onChange:()=>{
    syncReserveFactorVisibility();syncRibDatums();updateSelection();state.annotations?.invalidate();markStudyViewModified();
  }});
  state.ribBayFilter.refresh(true);

  scene.onBeforeRenderObservable.add(() => {
    syncCameraClipping();
    enforcePanelIsolation();
    syncHistoricalBaselineOverlays();
    suppressSensitivityOverlays();
    syncReserveFactorVisibility();
    state.inspectionHighlight?.refresh();
    if (!state.results || state.activeMode < -1) return;
    if (!activeShape()) return;
    if (animating()) {
      state.phase += (state.engine.getDeltaTime() / 1000) * 2 * Math.PI * ANIMATION_HZ;
      applyDeformation();
      syncReserveFactorVisibility();
    }
  });

  state.engine.runRenderLoop(() => { if (!state.buildingScene) scene.render(); });
  window.addEventListener("resize", () => state.engine.resize());
  // Wrapped header notices change the canvas height without a window resize.
  // Resize the render buffer only; keep the camera and displayed model intact.
  if (typeof ResizeObserver === "function") {
    state.headerResizeObserver?.disconnect();
    state.headerResizeObserver = new ResizeObserver(schedulePaneViewportResize);
    state.headerResizeObserver.observe(document.getElementById("workspace-header"));
    // Keep the fixed-load warning readable when the viewport toolbar wraps.
    const tools=document.getElementById("viewport-tools"),notices=document.getElementById("result-notices");
    state.toolsResizeObserver?.disconnect();
    state.toolsResizeObserver=new ResizeObserver(()=>{
      notices.style.top=Math.max(12,tools.offsetTop+tools.offsetHeight+6)+'px';
    });
    state.toolsResizeObserver.observe(tools);
  }
}

/** Model (x aft, y span, z up) to Babylon (x span, y up, z aft). */
function permute(xyz) {
  const n = xyz.length / 3;
  const out = new Float32Array(xyz.length);
  for (let i = 0; i < n; i++) {
    out[3 * i] = xyz[3 * i + 1];
    out[3 * i + 1] = xyz[3 * i + 2];
    out[3 * i + 2] = xyz[3 * i];
  }
  return out;
}

function vec(xyz, i) {
  return new BABYLON.Vector3(xyz[3 * i], xyz[3 * i + 1], xyz[3 * i + 2]);
}

function color3(hex) {
  return BABYLON.Color3.FromHexString(hex);
}

/** Lit surfaces retain palette RGB while their normals supply face contrast. */
function setSurfaceLighting(material, color) {
  material.disableLighting = false;
  material.diffuseColor = color.scale(.96);
  material.emissiveColor = color.scale(.045);
  material.specularColor = new BABYLON.Color3(.065, .065, .065);
  material.specularPower = 48;
  material.maxSimultaneousLights = 6;
}

function shellMaterial(name, hex, alpha) {
  const m = new BABYLON.StandardMaterial(name, state.scene);
  setSurfaceLighting(m, color3(hex));
  m.backFaceCulling = false;
  m.twoSidedLighting = true;
  m.alpha = alpha === undefined ? 1 : alpha;
  m.transparencyMode = m.alpha < 1 ? BABYLON.Material.MATERIAL_ALPHABLEND : BABYLON.Material.MATERIAL_OPAQUE;
  m.separateCullingPass = m.alpha < 1 && !state.transparency?.enabled;
  m.disableDepthWrite = false;
  return m;
}

function renderMovableSurfaces(data, visible = true) {
  const existed=state.layers.has('MOVABLE_PREVIEW');
  state.movablePreview?.dispose(); state.movablePreview = null;
  state.layers.delete('MOVABLE_PREVIEW');state.layers.delete('MOVABLE_PREVIEW_HINGES');
  if (!data || !state.scene || !state.root || state.importedDeck || state.diskResults) {
    if(existed&&!state.buildingScene)buildLayerPanel();return;
  }
  // Geometry preview remains available for structurally meshed controls too.
  // The chosen preview angle does not move the analysed FE mesh or its results.
  const hingesVisible=document.getElementById('show-movable-hinges')?.checked!==false;
  state.movablePreview = WingMovableSurfaces.createDisplay({BABYLON,scene:state.scene,parent:state.root,data,visible,hingesVisible,
    style:state.rfField?'wireframe':document.getElementById("movable-preview-style")?.value||"translucent"});
  if(state.movablePreview.surfaceMeshes.length){
    for(const[name,label,meshes,on,color]of[
      ['MOVABLE_PREVIEW','Movable surfaces · geometry preview',state.movablePreview.surfaceMeshes,visible,'#29b6d1'],
      ['MOVABLE_PREVIEW_HINGES','Movable hinge lines',state.movablePreview.hingeMeshes,hingesVisible,'#859cb5']])
      state.layers.set(name,{label,color,count:meshes.length+' surfaces',meshes,visible:on});
  }
  if(existed!==state.layers.has('MOVABLE_PREVIEW')&&!state.buildingScene)buildLayerPanel();else syncLayerGroupControls();
}

function disposeModel(preserveView=false) {
  state.enginePreview?.dispose?.();state.enginePreview=null;
  state.pressureDisplay?.reset(preserveView);
  state.rfQuickEdit?.destroy();state.rfQuickEdit=null;
  cancelFEEditPicking();
  showFEEditPreview({clear:true});
  state.rfVisibility?.restore();
  state.ribBayFilter?.invalidate();
  meshQualityReview?.clear();
  state.rfInspectionCache=null;
  state.rfSectionUpdate=null;state.rfSizingPending=false;state.rfSectionsPending=false;state.rfSectionGeneration=(state.rfSectionGeneration||0)+1;
  if(state.rfSectionActivity)activity()?.end(state.rfSectionActivity);state.rfSectionActivity=null;
  clearReserveFactorField({render:false,preserveIntent:true});
  state.movablePreview?.dispose(); state.movablePreview = null;
  state.loftCuts?.dispose(); state.loftCuts = null;
  state.fuelMassDisplay?.dispose(); state.fuelMassDisplay = null;
  state.structuralMassDisplay?.dispose(); state.structuralMassDisplay = null;
  state.ribDatums?.setVisible(false);
  state.supportGlyphs?.dispose(); state.supportGlyphs = null;
  state.constraintFallbackGlow?.dispose(); state.constraintFallbackGlow = null;
  state.aeroDisplay?.dispose(); state.aeroDisplay = null;
  // Connection collections can share a layer name (e.g. hinge RBE2/CBUSH).
  // Dispose renderer-owned records too: a replaced layer must not orphan its
  // actuator cylinders when another Study replaces the model.
  for (const record of [...state.deformable, ...state.markers]) {
    const mesh=record.mesh;
    if (mesh && !mesh.isDisposed()) mesh.dispose(false, true);
  }
  state.geometryTools?.resetModel();
  state.geometryDisplay?.reset();
  disposeComparisonOverlay();
  for (const layer of state.layers.values()) {
    // Reverse order so instances go before the mesh they were cloned from.
    for (const mesh of layer.meshes.slice().reverse()) {
      if (!mesh.isDisposed()) mesh.dispose(false, true);
    }
  }
  state.layers.clear();
  state.inspectionHighlight?.dispose(); state.inspectionHighlight = null;
  if (state.selectionMesh) state.selectionMesh.dispose(false, true);
  state.selectionMesh = null;
  state.selectedElement = null;
  state.selectedNode = null;
  state.selectedCoordinate = null;
  state.elements.clear();
  document.getElementById("pick-card").hidden = true;
  state.deformable = [];
  state.markers = [];
  state.shellMeshes = [];
  state.barMeshes = [];
  state.baseline = null;
  state.deformed = null;
  state.scene.meshes.slice().forEach((m) => {
    if (m.name.startsWith("axis-")) m.dispose();
  });
}

function addLayer(name, label, color, count, meshes) {
  const existing=state.layers.get(name);
  if(existing){
    existing.meshes.push(...meshes);
    for(const mesh of meshes)mesh.setEnabled(existing.visible);
    return;
  }
  const vis = !DEFAULT_HIDDEN.has(name);
  state.layers.set(name, {
    label: label, color: color, count: count, meshes: meshes, visible: vis,
  });
  for (const m of meshes) m.setEnabled(vis);
}

function shellMesh(name, positions, conn, nodesPerElement, hex, alpha, deformable, group) {
  const ne = conn.length / nodesPerElement;
  // Every FE element owns its vertices. A CQUAD4 still has one constant
  // element result on both triangles, and adjacent elements never share it.
  const local = !!deformable;
  const vertexMap = local ? conn.slice() : null;
  const points = local ? new Float32Array(conn.length * 3) : positions.slice();
  if (local) {
    for (let v = 0; v < conn.length; v++) points.set(positions.subarray(3 * conn[v], 3 * conn[v] + 3), 3 * v);
  }
  const indicesPerElement = nodesPerElement === 3 ? 3 : 6;
  const idx = new Int32Array(ne * indicesPerElement);
  for (let e = 0; e < ne; e++) {
    const n = nodesPerElement * e, t = indicesPerElement * e;
    const a = local ? n : conn[n], b = local ? n + 1 : conn[n + 1], c = local ? n + 2 : conn[n + 2];
    idx[t] = a; idx[t + 1] = b; idx[t + 2] = c;
    if (nodesPerElement === 4) {
      idx[t + 3] = a; idx[t + 4] = c; idx[t + 5] = local ? n + 3 : conn[n + 3];
    }
  }
  const mesh = new BABYLON.Mesh(name, state.scene);
  const vd = new BABYLON.VertexData();
  vd.positions = points;
  vd.indices = idx;
  const normals = new Float32Array(points.length);
  BABYLON.VertexData.ComputeNormals(points, idx, normals, { useRightHandedSystem: state.scene.useRightHandedSystem });
  vd.normals = normals;
  // White vertex colours leave the material colour showing; a contour
  // overwrites them and the material is set to white so the colours show true.
  const colors = new Float32Array((points.length / 3) * 4).fill(1);
  vd.colors = colors;
  vd.applyToMesh(mesh, true);      // updatable: the shape follows the results
  // Color buffers carry RGB contours; material.alpha alone controls opacity.
  mesh.hasVertexAlpha = false;
  mesh.material = shellMaterial(name + "-mat", hex, alpha);
  // Shell flanges intentionally share the skin reference surface. Give their
  // displayed fragments a small depth bias so equal-depth faces do not flicker
  // as the camera rotates; FE vertices, picking and export stay unchanged.
  if(group?.base_group==="STRINGER_FLANGES")mesh.material.zOffset=-0.5;
  // These indices use the right-hand normal convention, rather than the
  // inward winding of Babylon's built-in primitive builders in an RH scene.
  mesh.sideOrientation = state.scene.useRightHandedSystem ? BABYLON.Material.CounterClockWiseSideOrientation : BABYLON.Material.ClockWiseSideOrientation;
  mesh.baseColorHex = hex;
  mesh.translucentAlpha = alpha === undefined ? 0.55 : alpha;
  mesh.nodeMap = vertexMap;
  mesh.nodesPerElement = nodesPerElement;
  mesh.surfaceNormals = normals;
  mesh.surfaceIndices = idx;
  mesh.elementIds = group ? groupIds(group) : null;
  mesh.parent = state.root;
  mesh.isPickable = !!group;
  if (group) mesh.metadata = { feGroup: group, facesPerElement: nodesPerElement - 2 };
  if (deformable) {
    state.deformable.push({ mesh: mesh, map: vertexMap, buf: vd.positions });
    state.shellMeshes.push(mesh);
  }
  return mesh;
}

function lineMesh(name, positions, pairs, hex, alpha, deformable, colorable) {
  if (!pairs.length) return null;
  // Allocate typed buffers directly. CreateLineSystem materializes two
  // Vector3 objects per edge and millions of temporary JS arrays on a deck.
  const mesh = new BABYLON.LinesMesh(name,state.scene,null,undefined,false,!!colorable,false);
  const vd=new BABYLON.VertexData(),points=new Float32Array(pairs.length*3),indices=new Int32Array(pairs.length);
  for(let i=0;i<pairs.length;i++){const k=3*pairs[i];points[3*i]=positions[k];points[3*i+1]=positions[k+1];points[3*i+2]=positions[k+2];indices[i]=i;}
  vd.positions=points;vd.indices=indices;
  if (colorable) {
    const color=color3(hex),colors=new Float32Array(pairs.length*4);
    for(let i=0;i<pairs.length;i++)colors.set([color.r,color.g,color.b,1],i*4);
    vd.colors=colors;
  }
  vd.applyToMesh(mesh,true);
  mesh.color = colorable ? BABYLON.Color3.White() : color3(hex);
  mesh.baseColorHex = hex;
  // A LinesMesh blends as soon as its alpha drops below one.
  if (alpha !== undefined) mesh.alpha = alpha;
  mesh.parent = state.root;
  mesh.isPickable = false;
  // Only FE-coordinate line buffers use GRID indices. Aerodynamic lattices
  // and axis arrows have their own point numbering and must not be mistaken
  // for structural nodes by the rib-bay renderer.
  if(positions===state.baseline||positions===state.deformed)mesh.filterNodeMap = pairs;
  if (deformable) {
    // CreateLineSystem lays vertices out line by line, two per line, so the
    // node index of vertex v is simply pairs[v].
    state.deformable.push({
      mesh: mesh, map: pairs, buf: new Float32Array(pairs.length * 3),
    });
  }
  return mesh;
}

function barSectionMesh(group, positions, conn, hex, reference) {
  if (typeof WingSections === "undefined") return null;
  const section = WingSections.displaySection(group.properties?.section,/C(?:ON)?ROD/.test(group.name));
  if (!section) return null;
  const orientation = group.orient ? permute(asF32(group.orient)) :
    group.axes && group.axes.y ? permute(asF32(group.axes.y)) : null;
  if (!orientation) return null;
  let mesh;
  try {
    mesh = WingSections.createMesh(BABYLON, {
      name: group.name + (reference ? "-reference-sections" : "-sections"),
      scene: state.scene, positions, conn, orientations: orientation, section,
    });
  } catch (error) {
    if (!/Degenerate CBAR frame in section display/.test(error.message)) throw error;
    // A failed display frame must not discard already built skins or block
    // analysis. Keep this group's original centerlines and section metadata;
    // the native solver still validates the unchanged source coordinates.
    if (!reference) log("Section display for " + group.name + " uses beam lines: " + error.message +
      ". No FE coordinates or properties were changed; inspect this beam group if solver validation also reports a problem.", "warn");
    return null;
  }
  mesh.material = shellMaterial(mesh.name + "-mat", "#ffffff", reference ? 0.25 : 1);
  // PBARL sections are closed solids with outward normals. Unlike an open
  // shell midsurface their underside must not flip toward the viewing eye.
  mesh.material.twoSidedLighting = false;
  mesh.sideOrientation = BABYLON.Material.CounterClockWiseSideOrientation;
  mesh.baseColorHex = hex;
  mesh.parent = state.root;
  mesh.elementIds = groupIds(group);
  mesh.isPickable = !reference;
  mesh.metadata = reference ? null : { feGroup: group, faceElements: mesh.sectionGeometry.faceElements };
  mesh.renderingGroupId = reference ? 1 : BAR_RENDER_GROUP;
  if (reference) {
    setSurfaceLighting(mesh.material, color3(hex));
  } else {
    state.deformable.push({ mesh, barSection: true });
    state.barMeshes.push(mesh);
  }
  return mesh;
}

/** Select a bar representation without changing the structural layer switch. */
function applyBeamStyle() {
  const control = document.getElementById("beam-style");
  const sections = control && control.value === "sections";
  if(control)control.title="Explicit PBARL shapes are preserved. Unknown sections use area-equivalent squares, or circular approximations for rods; I/J and the analysis are unchanged.";
  const visited=new Set();let created=false;
  for (const layer of state.layers.values()) {
    for (const mesh of layer.meshes) {
      if(visited.has(mesh))continue;visited.add(mesh);
      if(mesh.importedRanges)WingImportedRender.sync(mesh,state.layers);
      if (!mesh.barRepresentation) continue;
      const visible=mesh.importedRanges?mesh.isEnabled():layer.visible;
      if(sections&&visible&&mesh.createSolid){const make=mesh.createSolid;mesh.createSolid=null;const solid=make();mesh.hasSectionShape=!!solid;created=created||!!solid;}
      const active = mesh.barRepresentation === "sections" ? sections : !sections || !mesh.hasSectionShape;
      mesh.setEnabled(visible && active);
    }
  }
  syncComparisonVisibility();
  applyShellGeometry(true);
  if(created)applyContour();
  state.viewportTools?.syncDisplay();
  syncSpringStyle();
}

function syncSpringStyle() {
  const input=document.getElementById("celas-radius"),caption=document.getElementById("celas-radius-label");
  if(caption)caption.textContent=state.importedDeck?"Radius (source units)":"Radius (m)";
  if(input){input.disabled=!document.getElementById("show-celas-cylinders").checked;try{WingModelEntities.springRadius(input.value);input.setCustomValidity("");}catch(error){input.setCustomValidity(error.message);if(!input.disabled)return;}}
  if (!state.scene || !state.data || typeof WingModelEntities === "undefined") return;
  WingModelEntities.syncSpringStyle({state,positions:currentPositions(),
    enabled:!!document.getElementById("show-celas-cylinders")?.checked,radius:input?.value??.01});
}

function importedRepresentation(mesh,group) {
  if(!mesh||!group.sourceRanges)return;
  mesh.importedRanges=group.sourceRanges.map(range=>({...range}));
  mesh.importedIndicesPerElement=mesh.sectionGeometry?.verticesPerElement||mesh.shellThicknessGeometry?.verticesPerElement||(group.kind==="quad"?6:group.kind==="tria"?3:2);
}

function prepareBarSolid(line,peers,group,positions,conn,color,reference) {
  if(!line||typeof WingSections==="undefined")return;
  const section=WingSections.displaySection(group.properties?.section,/C(?:ON)?ROD/.test(group.name));
  if(!section)return;
  line.hasSectionShape=true;
  line.createSolid=()=>{
    const solid=barSectionMesh(group,positions,conn,reference?document.getElementById("undeformed-color").value:color,reference);if(!solid)return null;
    importedRepresentation(solid,reference?{}:group);peers.push(solid);
    if(!reference){const shape=activeShape();WingSections.updateMesh(BABYLON,solid,currentPositions(),shape?.rotation,amplitude()*(animating()?Math.sin(state.phase):1));applyExplodedVertices(solid);state.panelExplosion?.applyMesh(solid);}
    return solid;
  };
}

function prepareShellThickness(surface,peers,group,positions,conn,stride,color,alpha) {
  surface.shellRepresentation="midsurface";
  const bounds=globalThis.WingShellThickness?.boundsForGroup(group);
  surface.hasPhysicalThickness=!!bounds;
  if(!bounds)return;
  surface.createThickness=()=>{
    const mesh=WingShellThickness.createMesh(BABYLON,{name:group.name+"-thickness",scene:state.scene,positions,conn,nodesPerElement:stride,bounds});
    mesh.material=shellMaterial(mesh.name+"-mat",color,alpha);mesh.material.twoSidedLighting=false;
    if(group.base_group==="STRINGER_FLANGES")mesh.material.zOffset=-0.5;
    mesh.sideOrientation=BABYLON.Material.CounterClockWiseSideOrientation;
    mesh.parent=state.root;mesh.isPickable=true;mesh.elementIds=groupIds(group);mesh.baseColorHex=color;mesh.translucentAlpha=alpha;
    mesh.nodesPerElement=mesh.shellThicknessGeometry.verticesPerElement;mesh.contourNodeMap=conn;mesh.contourNodesPerElement=stride;
    mesh.shellRepresentation="thickness";mesh.metadata={feGroup:group,faceElements:mesh.shellThicknessGeometry.faceElements};
    mesh.fallbackElements=surface.fallbackElements;importedRepresentation(mesh,group);
    peers.push(mesh);state.shellMeshes.push(mesh);state.deformable.push({mesh,shellThickness:true});
    WingShellThickness.updateMesh(BABYLON,mesh,currentPositions());applyExplodedVertices(mesh);state.panelExplosion?.applyMesh(mesh);return mesh;
  };
}

function applyShellGeometry(fromBeamStyle=false) {
  const thick=document.getElementById("shell-geometry")?.value==="thickness",visited=new Set();let created=false;
  for(const layer of state.layers.values())for(const mesh of layer.meshes){
    if(visited.has(mesh)||!mesh.shellRepresentation)continue;visited.add(mesh);
    if(mesh.importedRanges)WingImportedRender.sync(mesh,state.layers);
    const visible=mesh.importedRanges?mesh.isEnabled():layer.visible;
    if(thick&&visible&&mesh.createThickness){const make=mesh.createThickness;mesh.createThickness=null;created=!!make()||created;}
    const selected=mesh.shellRepresentation==="thickness"?thick:!thick||!mesh.hasPhysicalThickness;
    mesh.setEnabled(visible&&selected);
  }
  const note=document.getElementById("shell-geometry-note");
  if(note){const unavailable=thick?(state.data?.groups||[]).filter(g=>["quad","tria"].includes(g.kind)&&(!(g.properties?.thickness_m>0)||!Number.isFinite(g.properties?.thickness_m)||g.properties?.thickness_display_supported===false)).reduce((n,g)=>n+g.count,0):0;
    note.textContent="Display geometry only: midsurfaces retain the FE reference plane; physical thickness uses each property’s T and the laminate Z0 where available. Nodal coordinates, properties and analysis are unchanged."+(state.importedDeck?" Imported shell element offsets and corner-thickness overrides are not represented.":"")+(unavailable?" "+unavailable+" shells remain midsurfaces because thickness display data are unavailable.":"");}
  if(created||!fromBeamStyle){applySurfaceMode();applyContour();}
  state.annotations?.invalidate();
}

function markerMesh(name, positions, nodes, hex, radius) {
  if (!nodes.length) return null;
  // Dense imported load grids can have tens of thousands of references.
  // Keep one updatable vertex per GRID instead of a scene object per sphere.
  if (state.data?.imported_deck && (name === "NODES" || name === "RBE3_NODES") && nodes.length >= 4096) {
    const map = Int32Array.from(nodes), buf = new Float32Array(3 * map.length);
    for (let i = 0; i < map.length; i++) {
      const start = 3 * map[i];
      buf.set(positions.subarray(start, start + 3), 3 * i);
    }
    const mesh = new BABYLON.Mesh(name, state.scene);
    mesh.parent = state.root;
    mesh.isPickable = false;
    mesh.isUnIndexed = true;
    mesh.setVerticesData(BABYLON.VertexBuffer.PositionKind, buf, true);
    const mat = new BABYLON.StandardMaterial(name + "-points", state.scene);
    mat.disableLighting = true;
    mat.emissiveColor = color3(hex);
    mat.pointsCloud = true;
    mat.pointSize = 2;
    mesh.material = mat;
    state.deformable.push({mesh, map, buf});
    state.markers.push({mesh, kind: name, nodes: map});
    return [mesh];
  }
  const mat = new BABYLON.StandardMaterial(name + "-mat", state.scene);
  mat.diffuseColor = color3(hex);
  mat.emissiveColor = color3(hex).scale(0.55);
  mat.specularColor = new BABYLON.Color3(0.1, 0.1, 0.1);
  const proto = BABYLON.MeshBuilder.CreateSphere(
    name, { diameter: 2 * radius, segments: 6 }, state.scene);
  proto.material = mat;
  proto.parent = state.root;
  proto.isPickable = false;
  proto.position = vec(positions, nodes[0]);
  state.markers.push({ mesh: proto, node: nodes[0], kind: name, originalRadius: radius });
  const all = [proto];
  for (let i = 1; i < nodes.length; i++) {
    const inst = proto.createInstance(name + "-" + i);
    inst.position = vec(positions, nodes[i]);
    inst.parent = state.root;
    inst.isPickable = false;
    state.markers.push({ mesh: inst, node: nodes[i], kind: name, originalRadius: radius });
    all.push(inst);
  }
  return all;
}

/** Unique element edges of every shell group, for the FE wireframe. */
function shellEdgePairs(groups,allowed=null) {
  const seen = new Set();
  const pairs = [];
  for (const g of groups) {
    if(g.kind==="solid"&&!allowed){
      const edges=asI32(g.edge_conn);for(let i=0;i<edges.length;i+=2){const a=edges[i],b=edges[i+1],key=a<b?a+":"+b:b+":"+a;if(!seen.has(key)){seen.add(key);pairs.push(a,b);}}continue;
    }
    if (g.kind !== "quad" && g.kind !== "tria" && g.kind !== "solid") continue;
    const stride = g.n_per_elem || (g.kind === "quad" ? 4 : 3),ids=allowed?groupIds(g):null;
    // Solid render groups contain external triangular faces, not volume
    // connectivity. Keep their recorded perimeter edges: a tessellation
    // diagonal is not a physical edge of a quadrilateral solid face.
    let perimeter=null;
    if(g.kind==="solid"){perimeter=new Set();const edges=asI32(g.edge_conn);for(let i=0;i<edges.length;i+=2){const a=edges[i],b=edges[i+1];perimeter.add(a<b?a+":"+b:b+":"+a);}}
    const conn = asI32(g.conn);
    for (let e = 0; e < conn.length / stride; e++) {
      if(allowed&&!allowed.has(ids[e]))continue;
      for (let t = 0; t < stride; t++) {
        const a = conn[stride * e + t];
        const b = conn[stride * e + ((t + 1) % stride)];
        const key = a < b ? a + ":" + b : b + ":" + a;
        if(perimeter&&!perimeter.has(key))continue;
        if (seen.has(key)) continue;
        seen.add(key);
        pairs.push(a, b);
      }
    }
  }
  return new Int32Array(pairs);
}

function addAxes(diag) {
  const L = 0.12 * diag;
  state.globalAxes=[];
  // Drawn in model axes, then permuted like everything else.
  const defs = [
    ["axis-x", [L, 0, 0], "#ef5f6b"],   // x aft
    ["axis-y", [0, L, 0], "#4cc38a"],   // y span
    ["axis-z", [0, 0, L], "#56a8f5"],   // z up
  ];
  for (const [name, v, hex] of defs) {
    const p = permute(new Float32Array([0, 0, 0, v[0], v[1], v[2]]));
    const m = BABYLON.MeshBuilder.CreateLines(
      name, { points: [vec(p, 0), vec(p, 1)] }, state.scene);
    m.color = color3(hex);
    m.isPickable = false;
    state.globalAxes.push({kind:'global-axis',id:name,text:name.slice(-1),point:Array.from(p.subarray(3,6)),color:hex});
  }
}

function buildModel(data, options = {}) {
  for (const unused of buildModelSteps(data, options)) { /* synchronous path for restoration/tests */ }
}

function resultMeshIdentity(data) {
  return JSON.stringify([Array.from(asI32(data.nodes.ids)),Array.from(asF32(data.nodes.xyz)),
    data.groups.map(g=>[g.kind,g.pid,Array.from(asI32(g.eids)),Array.from(asI32(g.conn))])]);
}

function* buildModelSteps(data, options = {}) {
  // Babylon material setters scan the scene's submeshes for invalidation.
  // Repeating that for every property during construction is quadratic even
  // though the meshes have never been drawn. Invalidate once when all buffers
  // and appearance settings are ready; restore the prior mode on failure too.
  const wasMaterialBatch=state.scene.blockMaterialDirtyMechanism;
  state.scene.blockMaterialDirtyMechanism=true;
  try {
  yield "Preparing viewport geometry…";
  if(data.imported_buffers)WingImportedRender.expand(data);
  const restorePanels=document.getElementById("show-panels").checked;
  if(state.panelView)setPanelDisplay(false,false);
  if (!options.preserveView || options.resetIsolation) state.fuelIsolation = null;
  if (!options.preserveView) state.temporaryHide = { geometry: null, fe: null };
  if (state.fuelIsolation && !data.fuel?.enabled) {
    const saved = state.fuelIsolation; state.fuelIsolation = null;
    for (const [name, visible] of saved) setLayerVisible(name, visible);
  }
  const savedView = options.preserveView && state.baseline ? {
    layers: new Map(Array.from(state.layers, ([name, layer]) => [name, layer.visible])),
    activeCase: state.activeCase,
  } : null;
  const retainedResults=!options.resetIsolation&&state.resultCases?.size?{
    cases:state.resultCases,caseId:state.activeCase,variant:state.resultVariantPreference,independent:state.resultsLoadCaseIndependent}:null;
  disposeModel(!!savedView);
  clearResults({preserveRFIntent:true});
  state.meshIdentity=resultMeshIdentity(data);
  state.propertyDisplay?.refresh(data);
  state.activeCase = Number(data.load_cases?.[0]?.id)||1;
  document.getElementById("axes-note").hidden = true;
  document.getElementById("splash").classList.add("hidden");

  const positions = permute(asF32(data.nodes.xyz));
  state.nodeIds = asI32(data.nodes.ids);
  state.baseline = positions;
  state.deformed = new Float32Array(positions.length);
  const bb = WingImportedRender.bounds(data);
  const diag = Math.hypot(bb.max[0] - bb.min[0],
                          bb.max[1] - bb.min[1],
                          bb.max[2] - bb.min[2]) || 1;
  state.bbox = bb;
  state.diag = diag;
  state.panelIndex=WingStiffenedPanels.index(data);
  const panelToggle=document.getElementById("show-panels");panelToggle.disabled=!state.panelIndex.panels.length;
  syncPhysicalLabelControls(data);
  if(typeof WingUILayout!=="undefined")WingUILayout.sync(document);
  document.getElementById("stiffened-panel-note").textContent=state.panelIndex.panels.length?
    state.panelIndex.panels.length+" panels; each P label matches the panel property tables. Each color joins a normal stringer segment with its skin. Shell and beam visibility is controlled by Panels while it is on; all other entity controls remain available. "+(data.stiffened_panels.coverage?.unassigned_shells||0)+" shells have no normal stringer and remain outside the panels.":"No stiffened panels: this mesh has no normal stringer segments between ribs.";
  updateViewPlanes(data);

  // Structural element groups.
  const fallbackByElement=new Map();
  for(const rib of data.leading_edge?.ribs || []) if(rib.fallback) for(const eid of rib.eids || []) fallbackByElement.set(eid,rib);
  const renderGroups=data.imported_deck&&typeof WingImportedRender!=="undefined"?WingImportedRender.batches(data.groups,asI32,asF32):data.groups;
  for (const g of renderGroups) {
    yield "Drawing " + g.name.toLowerCase().replaceAll("_", " ") + "…";
    const style = GROUP_STYLE[g.base_group || g.name] || { color: "#9aa6b2", alpha: 0.9 };
    const conn = asI32(g.conn);
    const ids = groupIds(g);
    const stride = g.n_per_elem || (g.kind === "tria" ? 3 : g.kind === "quad" ? 4 : 2);
    let rangeIndex=0;
    for (let e = 0; e < ids.length; e++) {
      while(g.sourceRanges&&e>=g.sourceRanges[rangeIndex].start+g.sourceRanges[rangeIndex].count)rangeIndex++;
      state.elements.set(ids[e], { id: ids[e], group: g.sourceRanges?.[rangeIndex].group||g, nodes: conn.slice(e * stride, (e + 1) * stride), leadingEdgeFallback:fallbackByElement.get(ids[e]) });
    }
    const family=state.importedDeck?0:Math.floor(g.pid/1000000),physical=g.pid%1000000;
    const panelRole=({STRINGER_WEBS:"stringer web",STRINGER_FLANGES:"stringer flange"})[g.base_group]||(g.kind==="bar"?"stringer":"skin");
    const label = g.display_label || (g.panel_id!=null ? (state.panelIndex.byId.get(g.panel_id)?.label||"Panel "+g.panel_id)+" · "+panelRole : family ? (g.base_group||g.name).replace(/_/g," ").toLowerCase()+" · "+(family<=2?"R ":"bay ")+physical : g.name.replace(/_/g, " ").toLowerCase());
    if (g.kind === "quad" || g.kind === "tria") {
      const stride = g.n_per_elem || (g.kind === "tria" ? 3 : 4);
      const mesh = shellMesh(g.name, positions, conn, stride,
                             style.color, style.alpha, true, g);
      mesh.fallbackElements=ids.map(id=>fallbackByElement.has(id)?1:0);
      const warnings=[];
      for(let e=0;e<ids.length;e++) if(mesh.fallbackElements[e]) for(let k=0;k<stride;k++) warnings.push(conn[e*stride+k],conn[e*stride+(k+1)%stride]);
      const warning=lineMesh(g.name+"-flight-fallback",positions,Int32Array.from(warnings),"#ff323d",1,true);
      if(warning){
        warning.metadata={wingViewHelper:true,leadingEdgeFallback:true,feGroup:g};
        warning.renderingGroupId=2;
        warning.material.depthFunction=BABYLON.Constants.ALWAYS;
        warning.material.disableDepthWrite=true;
      }
      const peers=[mesh,warning].filter(Boolean);
      prepareShellThickness(mesh,peers,g,positions,conn,stride,style.color,style.alpha);
      addLayer(g.name, label, style.color,
               g.count + (stride === 3 ? " triangles" : " quads"), peers);
    } else {
      const mesh = lineMesh(g.name, positions, conn, style.color, undefined, true, true);
      if (mesh) {
        mesh.isPickable = true;
        mesh.intersectionThreshold = 0.004 * diag;
        mesh.metadata = { feGroup: g, facesPerElement: 1 };
        mesh.elementIds = ids;
        mesh.barRepresentation = "lines";
        mesh.hasSectionShape = false;
        state.barMeshes.push(mesh);
      }
      if (mesh && isForegroundBar(g)) mesh.renderingGroupId = BAR_RENDER_GROUP;
      const peers=[mesh].filter(Boolean);prepareBarSolid(mesh,peers,g,positions,conn,style.color,false);
      addLayer(g.name, label, style.color, g.count + " bars",peers);
    }
    if(g.sourceRanges){
      const batch=state.layers.get(g.name);state.layers.delete(g.name);
      for(const mesh of batch.meshes)importedRepresentation(mesh,g);
      for(const range of g.sourceRanges)addLayer(range.group.name,range.group.name.replaceAll("_"," ").toLowerCase(),style.color,range.count+(g.kind==="bar"?" bars":" shells"),batch.meshes);
    }
  }

  // Element edges of the shells, drawn as the FE wireframe.
  state.solidRenderGroups=data.solid_boundary&&typeof WingSolidBoundary!=="undefined"?WingSolidBoundary.groups(data.solid_boundary,asI32):[];
  if(state.solidRenderGroups.length){
    yield "Drawing external solid faces…";
    const solidGroups=state.solidRenderGroups;
    const solidGroupByPID=new Map(solidGroups.map(group=>[group.pid,group]));
    for(const group of solidGroups){
      const mesh=shellMesh(group.name,positions,asI32(group.conn),3,"#c9a2dc",1,true,group);
      mesh.translucentAlpha=.55;
      addLayer(group.name,"Solid faces - property "+group.pid,"#c9a2dc",group.elements.length+" solids",[mesh]);
    }
    // Retain internal volume elements: display culling must never discard
    // original IDs, complete connectivity or inspectable properties.
    for(const element of data.solid_boundary.elements){
      const group=solidGroupByPID.get(element.pid)||{name:"IMPORTED_SOLIDS_P"+element.pid,kind:"solid",pid:element.pid};
      const own={...group,properties:element.properties,card_types:{[element.eid]:element.source_type||element.type}};
      state.elements.set(element.eid,{id:element.eid,group:own,solidType:element.type,nodes:Int32Array.from(element.nodes)});
    }
  }
  yield "Building mesh edges and undeformed overlay…";
  const shellEdges=shellEdgePairs(data.groups),solidEdges=data.solid_boundary?asI32(data.solid_boundary.edges.conn):new Int32Array(0);
  const edges=new Int32Array(shellEdges.length+solidEdges.length);edges.set(shellEdges);edges.set(solidEdges,shellEdges.length);
  const referenceColor=document.getElementById("undeformed-color").value;
  const ghost = lineMesh("UNDEFORMED", positions, edges, referenceColor, 0.42, false);
  const referenceMeshes = ghost ? [ghost] : [];
  for (const g of renderGroups) {
    if (g.kind !== "bar") continue;
    const conn = asI32(g.conn);
    const lines = lineMesh(g.name + "-reference", positions, conn, referenceColor, 0.42, false);
    if (lines) { lines.barRepresentation = "lines"; lines.hasSectionShape = false; referenceMeshes.push(lines); }
    prepareBarSolid(lines,referenceMeshes,g,positions,conn,referenceColor,true);
  }
  addLayer("UNDEFORMED", "Undeformed model", referenceColor, "reference", referenceMeshes);
  addLayer("NODES", EXTRA_STYLE.NODES.label, EXTRA_STYLE.NODES.color, data.nodes.n_structural + " nodes", []);
  const edgeMesh = lineMesh("MESH_EDGES", positions, edges,
                            EXTRA_STYLE.MESH_EDGES.color, EXTRA_STYLE.MESH_EDGES.alpha, true);
  // WebGPU requires zero depth bias for line topology; nonzero bias rejects the frame.
  if(edgeMesh){edgeMesh.renderingGroupId=1;edgeMesh.material.zOffset=0;edgeMesh.material.zOffsetUnits=0;}
  addLayer("MESH_EDGES", EXTRA_STYLE.MESH_EDGES.label,
           EXTRA_STYLE.MESH_EDGES.color, (edges.length / 2) + " edges",
           edgeMesh ? [edgeMesh] : []);
  state.edgeVisibilityKey=null;

  // RBE3 spiders and their reference nodes.
  yield "Building load attachments and constraint markers…";
  const attachmentLoads = WingGeometryExport.loadsByNode(WingGeometryExport.loadStations(data.loads));
  for(const [attachments,layerName,nodeLayerName] of [[data.rbe3,"RBE3","RBE3_NODES"],[data.fuel_rbe3,"FUEL_RBE3","FUEL_RBE3_NODES"]]) {
    if(!attachments?.count)continue;
    const lines = asI32(attachments.lines);
    const spider = lineMesh(layerName, positions, lines,
                            EXTRA_STYLE[layerName].color, 0.85, true);
    if (spider && attachments.elements && attachments.eids) {
      const ids = asI32(attachments.eids);
      const gridIndex = new Map(Array.from(state.nodeIds, (id, i) => [id, i]));
      const faceElements = [];
      attachments.elements.forEach((sp, index) => {
        const nodes = [sp.ref, ...sp.connected_grids.map((id) => gridIndex.get(id))];
        const applied = attachmentLoads.get(sp.ref);
        const properties = { ...sp };
        if (applied) {
          properties.applied_force_N = applied.force;
          if(applied.source_forces_N)properties.source_forces_N=applied.source_forces_N;
          properties.applied_moment_Nm = applied.moment;
          if(applied.source_moments_Nm)properties.source_moments_Nm=applied.source_moments_Nm;
          if(data.loads?.moment_routing_note)properties.moment_routing_note=data.loads.moment_routing_note;
        }
        const group = { name: layerName, kind: "rbe3", properties };
        state.elements.set(sp.eid, { id: sp.eid, group, nodes: Int32Array.from(nodes) });
        for (let i = 1; i < nodes.length; i++) faceElements.push(index);
      });
      spider.metadata = { feGroup: { name: layerName, kind: "rbe3" }, faceElements, facesPerElement: 1 };
      spider.elementIds = ids;
      spider.isPickable = true;
      spider.intersectionThreshold = 0.003 * diag;
    }
    addLayer(layerName, EXTRA_STYLE[layerName].label, EXTRA_STYLE[layerName].color,
             attachments.count + " elements", spider ? [spider] : []);
    const refs = Array.from(asI32(attachments.refs));
    // Imported RBE3s have no inferred aerodynamic/mass role. Keep their
    // generic marker color; generated attachment families have known roles.
    const nodeStyle = data.imported_deck && layerName === "RBE3"
      ? { color: "#f8cee2", label: "RBE3 reference nodes" }
      : EXTRA_STYLE[nodeLayerName];
    const marks = markerMesh(nodeLayerName, positions, refs,
                             nodeStyle.color, Math.max(markerRadius(), diag * 1e-8));
    addLayer(nodeLayerName, nodeStyle.label,
             nodeStyle.color, refs.length + " nodes",
             marks || []);
  }

  if(typeof WingModelEntities!=='undefined'){
    WingModelEntities.renderConnections({data,state,positions,lineMesh,markerMesh,markerRadius,addLayer,diag});
    const systems=data.coordinate_systems?.systems||[];
    if(systems.length)addLayer('COORDINATE_SYSTEMS','Coordinate systems · global positions',WingModelEntities.COLORS.coordinate,
      systems.length+' frames',[]);
    rebuildCoordinateControls();
  }

  // A standalone GRID/FORCE include has no structural geometry. Give it
  // a visible first view without changing saved views or load toggles.
  if (data.imported_deck && !savedView && !data.groups.length && !data.solid_boundary?.triangles?.count &&
      !data.imported_connections?.length && !data.rbe3?.count) setLayerVisible("NODES", true);

  // Generated supports or the imported subcase's effective SPC selection.
  refreshSupportLayer(data,positions);

  // Aerodynamic surface. It has its own node set, so Julia sends structural
  yield "Building aerodynamic surfaces…";
  // attachment nodes and weights that let it follow a deformed shape.
  if (data.aero.count > 0) {
    const apos = permute(asF32(data.aero.xyz));
    const aconn = asI32(data.aero.conn);
    const mesh = shellMesh("AERO_SURFACE", apos, aconn, 4,
                          EXTRA_STYLE.AERO_SURFACE.color,
                          EXTRA_STYLE.AERO_SURFACE.alpha, false);
    if (data.aero.map && data.aero.weights) {
      state.deformable.push({
        mesh: mesh,
        aero: true,
        map: asI32(data.aero.map),
        weights: asF32(data.aero.weights),
        nodesPerPoint: data.aero.n_per_node || 4,
        rotationLever: data.aero.rotation_lever_m ? permute(asF32(data.aero.rotation_lever_m)) : null,
        referencePointMask: data.aero.reference_point_mask ? asI32(data.aero.reference_point_mask) : null,
        base: apos,
        buf: apos.slice(),
      });
    }
    addLayer("AERO_SURFACE", EXTRA_STYLE.AERO_SURFACE.label,
             EXTRA_STYLE.AERO_SURFACE.color, data.aero.count + " quads",
             [mesh]);
    const reference = shellMesh("REFERENCE_AERO", apos, aconn, 4, "#c5d1df", 0.14, false);
    reference.material.wireframe = false;
    addLayer("REFERENCE_AERO", "Undeformed aero · translucent", "#c5d1df", "reference", [reference]);
    if(typeof WingLoftCuts!=="undefined")state.loftCuts=WingLoftCuts.create({BABYLON,scene:state.scene,parent:state.root,data,mesh,basePositions:apos,
      getReferenceMeshes:()=>state.reference?.sectionMeshes?.()||[],getReferenceRevision:()=>state.reference?.geometryRevision||0});
  }

  if(typeof WingAeroDisplay !== "undefined") {
    state.aeroDisplay=WingAeroDisplay.create({scene:state.scene,parent:state.root,data});
    for(const mesh of state.layers.get("AERO_SURFACE")?.meshes||[])state.aeroDisplay.attach(mesh,{quads:asI32(data.aero.conn),nLoop:data.aero.n_loop});
    if(state.aeroDisplay.count) addLayer("AIRFOIL_SECTIONS","Defined airfoils · wireframes",WingAeroDisplay.SECTION_COLOR,
      state.aeroDisplay.count+" sections",state.aeroDisplay.meshes);
  }
  state.movableEditor?.redraw3D();
  state.movableStructureEditor?.refresh();
  state.enginesEditor?.refresh();
  state.panelExplosion ??= WingPanelExplode.create();
  state.panelExplosion.configure(state.panelIndex,state.elements,state.baseline,data.rib_layout);
  syncPanelExplosionControls();
  addAxes(diag);
  if(data.fuel?.enabled&&data.fuel.surface?.count)yield "Drawing fuel tank…";
  addFuelTank(data.fuel);
  if(typeof WingMassProperties!=="undefined") {
    state.fuelMassDisplay=WingMassProperties.create({BABYLON,scene:state.scene,parent:state.root,data});
    state.structuralMassDisplay=WingMassProperties.create({BABYLON,scene:state.scene,parent:state.root,kind:"structural",color:"#75b88d"});
  }
  refreshFuelMassProperties();
  syncRibDatums(data);
  // Axis arrows and full beam solids are optional display geometry. Register
  // their controls now and build their buffers only when the user shows them.
  registerElementAxes(data.groups);
  yield "Drawing applied loads…";
  refreshLoadLayers();
  buildCaseSelectors();
  yield "Finalizing display and reports…";
  buildLayerPanel();
  applySurfaceMode();
  applyContour();
  applyBeamStyle();
  updateMarkerRadii();
  syncResultOverlays();
  if (savedView) {
    if (savedView.activeCase !== state.activeCase) selectLoadCase(savedView.activeCase);
    batchLayerVisibility(()=>{for (const [name, visible] of savedView.layers) setLayerVisible(name, visible);});
    // Building meshes never changes the camera; omit fitView so ongoing
    // orbit/pan/zoom gestures and a user-selected node center stay untouched.
    if (state.camera) state.camera.maxZ = Math.max(state.camera.maxZ, state.diag * 100);
  } else fitView();
  enforceFuelIsolation();
  refreshWeights(data);
  state.supportEditor?.refresh?.();
  for(const editor of state.componentEditors||[])editor.refresh();
  syncLeadingEdgeFallbackNotice();
  state.panelTables?.refresh();
  if(retainedResults){
    state.resultCases=retainedResults.cases;state.resultsLoadCaseIndependent=retainedResults.independent;
    state.resultVariantPreference=retainedResults.variant;
    for(const record of state.resultCases.values())for(const result of [record,...(record.variants?.values()||[])])
      result.matches=!!result.meshIdentity&&result.meshIdentity===state.meshIdentity;
    selectLoadCase(retainedResults.caseId);
  }
  if(restorePanels&&state.panelIndex.panels.length)setPanelDisplay(true);
  refreshPanelExplosion();
  state.ribBayFilter?.refresh(true);syncRibDatums(data);syncReserveFactorVisibility();
  updateMeshQualityReview(data);
  } finally { state.scene.blockMaterialDirtyMechanism=wasMaterialBatch; }
}

function syncPanelExplosionControls(){
  const settings=state.panelExplosion?.capture()||WingPanelExplode.normalize();
  const available=!!state.panelIndex?.panels.length,fieldset=document.getElementById("panel-explosion-controls");
  fieldset.disabled=!available;fieldset.hidden=!available;
  document.getElementById("explode-panels").checked=settings.enabled&&settings.by!=="property";
  document.getElementById("explode-panels").disabled=!state.panelIndex?.panels.length;
  document.getElementById("explode-origin").value=settings.origin;
  document.getElementById("explode-distance").value=settings.distance;
  const slider=document.getElementById("explode-slider"),limit=Math.min(10000,Math.max(1,(state.diag||20)*.5,settings.distance));
  slider.max=limit;slider.step="any";slider.value=settings.distance;slider.disabled=!state.panelIndex?.panels.length;
  slider.setAttribute("aria-valuetext",eng(settings.distance,4)+" metres");
  const propertyCount=state.panelExplosion?.propertyCount||0,propertyControls=document.getElementById("property-explosion-controls"),origin=document.getElementById("property-explode-origin");
  propertyControls.disabled=!propertyCount;
  document.getElementById("explode-properties").checked=settings.enabled&&settings.by==="property";
  document.getElementById("explode-properties").disabled=!propertyCount;
  const hasRibs=!!state.panelExplosion?.hasRibOrigins;
  origin.querySelector('option[value="midspan"]').textContent=state.importedDeck?"Bounding-box center (global axes)":"Bounding-box midspan center";
  for(const option of origin.options)option.disabled=["ribbay","rib"].includes(option.value)&&!hasRibs;
  origin.value=!hasRibs&&["ribbay","rib"].includes(settings.origin)?"centroid":settings.origin;
  document.getElementById("property-explode-distance").value=settings.distance;
  const propertySlider=document.getElementById("property-explode-slider");propertySlider.max=limit;propertySlider.step="any";propertySlider.value=settings.distance;propertySlider.disabled=!propertyCount;
  propertySlider.setAttribute("aria-valuetext",eng(settings.distance,4)+(state.importedDeck?" source units":" metres"));
  document.getElementById("property-explode-distance-label").textContent=state.importedDeck?"Distance (source units)":"Distance (m)";
  document.getElementById("property-explode-note").textContent=propertyCount?propertyCount+" rigid PID components. Uses the same distance and origin as panel explosion; enabling either grouping turns the other off. "+(state.importedDeck?"Centroid averages unique structural GRID positions; bounding-box center uses the midpoint of global bounds without assuming a wing span axis. ":"")+(hasRibs?"A PID spanning several bays uses the bay nearest its centroid; the inboard rib supplies the corresponding rib origin.":"This model has no adjacent rib metadata. Rib origins are unavailable; structural GRID centroid is used for a saved rib-origin choice."):"Create or import shells, beams or PELAS springs with property IDs to enable this view.";
}
function syncUndeformedColor(){
  const hex=document.getElementById("undeformed-color").value,layer=state.layers.get("UNDEFORMED");
  if(!/^#[0-9a-f]{6}$/i.test(hex)||!layer)return;
  layer.color=hex;
  for(const mesh of layer.meshes){mesh.baseColorHex=hex;if(mesh instanceof BABYLON.LinesMesh)mesh.color=color3(hex);else if(mesh.material)setSurfaceLighting(mesh.material,color3(hex));}
  const swatch=document.getElementById("layer-UNDEFORMED")?.closest("label")?.querySelector(".swatch");if(swatch)swatch.style.background=hex;
}
function applyPanelMeshOffsets(){
  if(!state.panelExplosion)return;
  for(const mesh of [...state.shellMeshes,...state.barMeshes,...(state.layers.get("MESH_EDGES")?.meshes||[])])state.panelExplosion.applyMesh(mesh);
  for(const {mesh} of state.deformable)if(mesh.metadata?.leadingEdgeFallback)state.panelExplosion.applyMesh(mesh);
}
function applyExplodedVertices(mesh,buffer=mesh.getVerticesData(BABYLON.VertexBuffer.PositionKind)){
  if(buffer&&state.panelExplosion?.applyVertices(mesh,buffer))mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind,buffer,true,false);
}
function refreshPanelExplosion(){
  if(!state.baseline)return;
  syncMeshEdges();
  if(activeShape())applyDeformation();else restoreBaseline();
  state.annotations?.invalidate();
}
function editPanelExplosion(by="panel"){
  const property=by==="property",prefix=property?"property-explode-":"explode-",toggle=document.getElementById(property?"explode-properties":"explode-panels");
  if(property?!state.panelExplosion?.propertyCount:!state.panelIndex?.panels.length)return;
  const error=document.getElementById(prefix+"error");
  try{
    state.panelExplosion ??= WingPanelExplode.create();
    const text=document.getElementById(prefix+"distance").value.trim();
    state.panelExplosion.restore({enabled:toggle.checked,origin:document.getElementById(prefix+"origin").value,distance:text===""?NaN:Number(text),by});
    if(property&&toggle.checked&&state.panelView)setPanelDisplay(false,false);
    syncPanelExplosionControls();refreshPanelExplosion();error.hidden=true;markStudyViewModified();
  }catch(problem){error.textContent=problem.message;error.hidden=false;}
}
for(const id of ["explode-panels","explode-origin","explode-distance"])document.getElementById(id).addEventListener("change",()=>editPanelExplosion());
for(const id of ["explode-properties","property-explode-origin","property-explode-distance"])document.getElementById(id).addEventListener("change",()=>editPanelExplosion("property"));
let pendingPanelExplosion=null,pendingExplosionMode="panel";
for(const by of ["panel","property"]){const property=by==="property",prefix=property?"property-explode-":"explode-";
 document.getElementById(prefix+"slider").oninput=event=>{
  document.getElementById(prefix+"distance").value=event.target.value;document.getElementById(property?"explode-properties":"explode-panels").checked=true;pendingExplosionMode=by;
  if(pendingPanelExplosion===null)pendingPanelExplosion=requestAnimationFrame(()=>{pendingPanelExplosion=null;editPanelExplosion(pendingExplosionMode);});
 };
}

function setPanelDisplay(enabled,redraw=true){
  enabled=!!enabled&&!!state.panelIndex?.panels.length;
  if(enabled&&!state.panelView){
    // Restore the underlying model before taking another isolation snapshot.
    // Otherwise a tank-only view becomes the saved state and hides skins again
    // when panel coloring is later replaced by sensitivity or FE results.
    restoreFuelIsolation();
    state.propertyDisplay?.setEnabled(false);
    clearSensitivityMap();
    clearReserveFactorField();
    const previous=new Map();
    for(const group of state.data?.groups||[]){
      if(!["quad","tria","bar"].includes(group.kind))continue;
      const name=group.name,layer=state.layers.get(name);if(!layer)continue;previous.set(name,layer.visible);
      const on=group.panel_id!=null;
      layer.visible=on;for(const mesh of layer.meshes)mesh.setEnabled(on);
      const checkbox=document.getElementById("layer-"+name);if(checkbox)checkbox.checked=on;
    }
    state.panelView={previous,contour:WingStiffenedPanels.contour(state.panelIndex)};
  }else if(!enabled&&state.panelView){
    const {previous}=state.panelView;state.panelView=null;
    for(const [name,visible]of previous){const layer=state.layers.get(name);if(!layer)continue;layer.visible=visible;for(const mesh of layer.meshes)mesh.setEnabled(visible);const cb=document.getElementById("layer-"+name);if(cb)cb.checked=visible;}
  }
  document.getElementById("show-panels").checked=enabled;
  // A structural layer can contain both line and full-section meshes.
  // Restoring its switch must still respect the selected beam representation.
  applyBeamStyle();syncMeshEdges();syncLayerGroupControls();
  if(redraw&&state.data){syncResultOverlays();applyContour();syncLayerGroupControls();state.annotations?.invalidate();}
}

function syncPhysicalLabelControls(data=state.data){
  const valid=entry=>[entry.anchor_nodes,entry.leading_edge_anchor_nodes,entry.leading_edge_nose_anchor_nodes,entry.runout_anchor_nodes].some(nodes=>Array.isArray(nodes)&&nodes.length);
  const counts={ribs:(data?.annotations?.ribs||[]).filter(valid).length,stringers:(data?.annotations?.stringers||[]).filter(valid).length};
  for(const family of ["ribs","stringers"]){const control=document.getElementById("mesh-labels-"+family);control.disabled=!counts[family];control.title=counts[family]?"Toggle the model's physical "+family+" labels.":"This model has no "+family+" label metadata.";}
  const panels=document.getElementById("show-panel-ids");panels.disabled=!state.panelIndex?.panels.length;panels.title=panels.disabled?"This model has no stiffened-panel IDs.":"Show or hide P IDs independently of panel isolation and explosion.";
  const note=document.getElementById("physical-labels-status");if(note)note.textContent=!data?"Create or import a model with rib/stringer metadata to show these labels.":counts.ribs||counts.stringers?counts.ribs+" rib labels and "+counts.stringers+" stringer labels available. Hidden element layers can hide their labels.":"This model has no physical rib or stringer label metadata. GRID and element IDs remain available in Display / Entities.";
}

function enforcePanelIsolation(){
  if(!state.panelView)return;
  const panelGroups=new Set((state.data?.groups||[]).filter(g=>g.panel_id!=null).map(g=>g.name));
  const sections=document.getElementById("beam-style").value==="sections";
  const thick=document.getElementById("shell-geometry")?.value==="thickness";
  for(const name of state.panelView.previous.keys()){
    const layer=state.layers.get(name);if(!layer)continue;
    const on=panelGroups.has(name);layer.visible=on;
    for(const mesh of layer.meshes){
      const bar=!mesh.barRepresentation||mesh.barRepresentation===(sections?"sections":"lines")||mesh.barRepresentation==="lines"&&!mesh.hasSectionShape;
      const shell=!mesh.shellRepresentation||(mesh.shellRepresentation==="thickness"?thick:!thick||!mesh.hasPhysicalThickness);
      if(mesh.isEnabled()!==!!(on&&bar&&shell))mesh.setEnabled(on&&bar&&shell);
    }
    const checkbox=document.getElementById("layer-"+name);if(checkbox)checkbox.checked=on;
  }
}

function panelControlsLayer(name){return!!state.panelView?.previous.has(name);}

// Only draw edges belonging to visible shells, retaining opaque depth so
// hidden ribs/lower surfaces do not bleed through an isolated skin.
function syncMeshEdges(){
  const layer=state.layers.get("MESH_EDGES");if(!layer||!state.data||state.edgeUpdateBatch)return;
  const groups=[...state.data.groups.filter(g=>(g.kind==="quad"||g.kind==="tria")&&state.layers.get(g.name)?.visible),...(state.solidRenderGroups||[]).filter(g=>state.layers.get(g.name)?.visible)];
  const key=groups.map(g=>g.name).join("|")+"/explode:"+(state.panelExplosion?.active?state.panelExplosion.by:"off");
  if(key!==state.edgeVisibilityKey){
    const disposed=new Set(layer.meshes);for(const mesh of disposed)mesh.dispose(false,true);
    state.deformable=state.deformable.filter(item=>!disposed.has(item.mesh));
    const edgeAllowed=state.rfPhysicalSourceMask||state.rfVisibleElementIds;
    const property=state.panelExplosion?.by==="property",batches=new Map();for(const group of groups){const id=state.panelExplosion?.active?(property?group.pid:group.panel_id)??null:null;if(!batches.has(id))batches.set(id,[]);batches.get(id).push(group);}
    layer.meshes=[];let count=0;
    if(property&&state.panelExplosion.active){
      // Keep imported models with thousands of PIDs batched. Duplicate an
      // edge only across properties, then offset each property's own copy.
      const chunks=[...batches].map(([pid,members])=>({pid,edges:shellEdgePairs(members,edgeAllowed)})),size=chunks.reduce((n,c)=>n+c.edges.length,0),pairs=new Int32Array(size),ranges=[];let start=0;
      for(const chunk of chunks){pairs.set(chunk.edges,start);ranges.push({pid:chunk.pid,start,count:chunk.edges.length});start+=chunk.edges.length;}
      const mesh=lineMesh("MESH_EDGES-PROPERTIES",currentPositions(),pairs,layer.color,EXTRA_STYLE.MESH_EDGES.alpha,true);if(mesh){mesh.renderingGroupId=1;mesh.material.zOffset=0;mesh.material.zOffsetUnits=0;mesh.explodedVertexRanges=ranges;applyExplodedVertices(mesh);layer.meshes.push(mesh);}count=size/2;
    }else for(const [id,members]of batches){const edges=shellEdgePairs(members,edgeAllowed),mesh=lineMesh("MESH_EDGES"+(id==null?"":"-P"+id),currentPositions(),edges,layer.color,EXTRA_STYLE.MESH_EDGES.alpha,true);count+=edges.length/2;
      if(mesh){mesh.renderingGroupId=1;mesh.material.zOffset=0;mesh.material.zOffsetUnits=0;if(property)mesh.explodedPropertyId=id;else mesh.explodedPanelId=id;state.panelExplosion?.applyMesh(mesh,id);layer.meshes.push(mesh);}}
    layer.count=count+" edges";state.edgeVisibilityKey=key;
  }
  for(const mesh of layer.meshes)mesh.setEnabled(layer.visible);
}

function refreshWeights(data = state.data) {
  const host = document.getElementById("weights-report");
  if (!host || typeof WingWeights === "undefined") return;
  if(state.importedDeck){const note=document.createElement("p");note.className="pick-note";note.textContent="Component mass accounting is not available for imported decks. Original material densities, section properties and mass cards remain authoritative in the solver; inspect the source deck and solver report.";host.replaceChildren(note);return;}
  if (!state.weightsView) state.weightsView = WingWeights.create(host,selectLoadCase);
  const cases=data?.load_cases || [],selected=cases.find(c=>Number(c.id)===state.activeCase);
  state.weightsView.update(selected?.weights || data?.weights, state.modelDirty,cases,state.activeCase);
}

function refreshFuelMassProperties() {
  refreshStructuralMassProperties();
  const display=state.fuelMassDisplay;
  if(!display)return;
  const fuel=state.data?.load_cases?.find(c=>Number(c.id)===state.activeCase)?.fuel || {bays:[]};
  const input=document.getElementById("fuel-inertia-scale"),requestedScale=Number(input?.value??1);
  const note=document.getElementById("fuel-mass-status");
  const invalidScale=!Number.isFinite(requestedScale)||requestedScale<.01||requestedScale>100;
  const scale=invalidScale ? state.fuelMassScale || 1 : requestedScale;
  state.fuelMassScale=scale;
  const enabled=document.getElementById("show-fuel-inertia")?.checked===true;
  const result=display.update({fuel,enabled,scale,showCG:document.getElementById("show-fuel-cg")?.checked===true,
    markerRadius:Math.max(markerRadius(),state.diag*1e-8)});
  WingMassProperties.renderDetails?.(document.getElementById("fuel-mass-details"),result);
  let layer=state.layers.get("FUEL_INERTIA");
  if(!layer){layer={label:"Fuel inertia · undeformed",color:WingMassProperties.COLOR,count:"",meshes:display.meshes,visible:enabled};state.layers.set("FUEL_INERTIA",layer);}
  layer.meshes=display.meshes;layer.visible=enabled;layer.count=result.bays.filter(b=>b.mass>0).length+" masses";
  const checkbox=document.getElementById("layer-FUEL_INERTIA");if(checkbox)checkbox.checked=enabled;
  if(note)note.textContent=invalidScale ? "Radius scale must be between 0.01 and 100; retaining the last valid size." : result.errors.length ? result.errors.map(e=>"Bay "+e.bay+": "+e.message).join("; ") :
    fuel.bays?.length ? "Case "+state.activeCase+": "+eng(fuel.mass_kg)+" kg, "+layer.count+(state.modelDirty?" · regenerate for changed inputs.":".") : state.data?.fuel?.enabled && state.data.fuel.active_bay_count===0 ? "All selected fuel bays are dry; no fuel masses are generated." : "Enable a fuel tank and create FEM to calculate fuel masses.";
}

function refreshStructuralMassProperties(){
  const display=state.structuralMassDisplay;if(!display)return;
  const bays=state.data?.weights?.structural_inertia||[],input=document.getElementById('show-structural-inertia'),scaleInput=document.getElementById('structural-inertia-scale');
  input.disabled=!bays.length;scaleInput.disabled=!bays.length;
  const scale=Number(scaleInput.value),valid=Number.isFinite(scale)&&scale>=.01&&scale<=100;
  const enabled=input.checked&&bays.length>0,result=display.update({fuel:{bays},enabled,scale:valid?scale:1,showCG:true,markerRadius:Math.max(markerRadius(),state.diag*1e-8)});
  let layer=state.layers.get('STRUCTURAL_INERTIA');if(!layer){layer={label:'Structural mass ellipsoids - undeformed',color:'#75b88d',count:'',meshes:[],visible:false};state.layers.set('STRUCTURAL_INERTIA',layer);}
  layer.meshes=display.meshes;layer.visible=!!enabled;layer.count=bays.length+' rib bays';
  const checkbox=document.getElementById('layer-STRUCTURAL_INERTIA');if(checkbox)checkbox.checked=!!enabled;
  const status=document.getElementById('structural-mass-status');
  status.textContent=!valid?'Radius scale must be between 0.01 and 100.':result.errors.length?result.errors.map(e=>e.message).join('; '):bays.length?bays.length+' structural rib bays; '+eng(bays.reduce((sum,b)=>sum+b.mass_kg,0))+' kg. Green markers are bay references; orange markers show the true centers of gravity.':state.importedDeck?'Structural mass integration is unavailable for imported models; original mass cards and solver masses are unchanged.':'Create FEM to calculate structural mass properties.';
  status.title=result.bays.map(b=>b.label).join('\n\n');
}

function modelEntityGroups() {
  const structural = state.data?.groups || [];
  const definitions = [
    ["shells", "Shell elements", structural.filter(g => g.kind === "quad" || g.kind === "tria").map(g => g.name)],
    ["beams", "Beam elements", structural.filter(g => g.kind === "bar").map(g => g.name)],
    ["nodes", "Nodes", ["NODES"]],
    ["solids", "Solid elements", Array.from(state.layers.keys()).filter(name=>name.startsWith("IMPORTED_SOLIDS_P"))],
    ["connections", "Connections", ["RBE3", "RBE3_NODES", "FUEL_RBE3", "FUEL_RBE3_NODES", ...(state.data?.imported_connections||[]).filter(group=>!group.point_mass).map(group=>group.name)]],
    ["constraints", "Constraints", ["SPC"]],
    ["aerodynamics", "Aerodynamic geometry", ["AERO_SURFACE", "AIRFOIL_SECTIONS", "REFERENCE_AERO", "MOVABLE_PREVIEW", "MOVABLE_PREVIEW_HINGES"]],
    ["vlm", "Aerodynamic lattice and pressures", ["VLM_MESH", "VLM_PRESSURE"]],
    ["loads", "Applied forces and moments", ["AERO_LOADS", "AERO_MOMENTS", "VLM_FORCES"]],
    ["masses", "Mass properties", ["FUEL_INERTIA","STRUCTURAL_INERTIA",...(state.data?.imported_connections||[]).filter(group=>group.point_mass).map(group=>group.name)]],
    ["overlays", "Context and result overlays", ["FUEL_TANK", "UNDEFORMED"]],
    ["aids", "Mesh and element axes", ["MESH_EDGES", "SHELL_AXES", "MATERIAL_AXES", "BAR_AXES"]],
    ["coordinates", "Coordinate systems", ["COORDINATE_SYSTEMS"]],
  ];
  const seen = new Set(definitions.flatMap(item => item[2]));
  seen.add("SUPPORT_FORCES"); seen.add("SUPPORT_MOMENTS"); // Dedicated synchronized reaction controls own these result layers.
  definitions.push(["other", "Other model entities", Array.from(state.layers.keys()).filter(name => !seen.has(name) && !name.startsWith("PLOAD_"))]);
  return definitions.map(([id, label, names]) => ({ id, label, names: names.filter(name => state.layers.has(name)) })).filter(group => group.names.length);
}

function modelEntityLayerAvailable(name) {
  return !["UNDEFORMED", "REFERENCE_AERO"].includes(name) || !!activeShape();
}

// Temporary hide. The icon bar has one button for the geometric entities and one for the FE entities:
// a click hides those shown now and remembers them, the next click brings them back. Reference geometry,
// ground and symmetry have their own buttons. A saved Study keeps the remembered choice.
const GEOMETRY_ENTITY_LAYERS = new Set(["AERO_SURFACE", "AIRFOIL_SECTIONS", "REFERENCE_AERO", "MOVABLE_PREVIEW", "MOVABLE_PREVIEW_HINGES", "FUEL_TANK"]);
const GEOMETRY_ENTITY_CONTROLS = ["show-loft-cuts", "show-reference-loft-cuts", "show-rib-datums"];
function entityFamilyShown(family) {
  const geometry = family === "geometry";
  const layers = Array.from(state.layers).filter(([name, layer]) => layer.visible && !name.startsWith("PLOAD_") && GEOMETRY_ENTITY_LAYERS.has(name) === geometry).map(([name]) => name);
  const controls = geometry ? GEOMETRY_ENTITY_CONTROLS.filter(id => { const control = document.getElementById(id); return !!control?.checked && !control.disabled && !control.closest("fieldset:disabled"); }) : [];
  return { layers, controls, panels: !geometry && !!state.panelView };
}
function setEntityFamilyVisible(layers, controls, on) {
  for (const id of controls) { const control = document.getElementById(id); if (control) control.checked = on; }
  if (controls.length) { syncLoftCuts(); syncRibDatums(); }
  setModelEntitiesVisible(layers.filter(name => state.layers.has(name)), on);
}
function toggleEntityFamily(family) {
  const held = state.temporaryHide[family];
  let shown = entityFamilyShown(family);
  if (!shown.layers.length && !shown.controls.length && !held) return;
  state.temporaryHideChanging = true;
  try {
    if (shown.layers.length || shown.controls.length) {
      // Panels own the shell and beam switches: leave that display first, and come back to it later.
      if (shown.panels) { setPanelDisplay(false, false); shown = { ...entityFamilyShown(family), panels: true }; }
      state.temporaryHide[family] = { layers: new Set([...(held?.layers || []), ...shown.layers]), controls: new Set([...(held?.controls || []), ...shown.controls]), panels: shown.panels || !!held?.panels };
      setEntityFamilyVisible(shown.layers, shown.controls, false);
    } else {
      state.temporaryHide[family] = null;
      setEntityFamilyVisible([...held.layers], [...held.controls], true);
      if (held.panels) setPanelDisplay(true);
    }
  } finally { state.temporaryHideChanging = false; }
  state.viewportTools?.syncDisplay();
}
function entityFamilyAction(family, label, noun, panel, icon) {
  return { id: family, icon,
    read: () => {
      const shown = entityFamilyShown(family), any = shown.layers.length + shown.controls.length > 0, held = state.temporaryHide[family], count = held ? held.layers.size + held.controls.size : 0;
      return { label: any || !held ? label : label + " off", active: any, disabled: !any && !held,
        title: any ? "Hide the " + noun + " entities shown now. Click again to bring them back." : held ? "Show again the " + count + " " + noun + (count === 1 ? " entity" : " entities") + " hidden with this button" : "No " + noun + " entities are shown. Choose them in Display / " + panel + "." };
    },
    toggle: () => toggleEntityFamily(family) };
}

function appliedMomentHint() {
  return "Global X red, Y green, Z blue; each curved arrow shows one signed component by the right-hand rule. " + (Array.isArray(activeLoads()?.moment_stations)
    ? "Aerodynamic moments act at rib-plane RBE3s; fuel and structural inertia moments act at mid-bay mass RBE3s. Moments include the lever arm of relocated forces. Inspect either reference GRID for signed totals and source contributions in Nm."
    : "Applied moment couples in global axes. Inspect an RBE3 or its reference GRID for signed components in Nm.");
}

function syncLayerGroupControls() {
  const panelLockNote="Panels controls shell and beam visibility. Turn Panels off to choose these components.";
  for (const [groupId,{ checkbox, count, names, rows }] of state.layerGroupControls) {
    const available = names.filter(modelEntityLayerAvailable);
    const enabled = available.filter(name => state.layers.get(name)?.visible).length;
    const locked=!!state.panelView&&["shells","beams"].includes(groupId);
    checkbox.disabled = locked||!available.length;checkbox.title=locked?panelLockNote:"";
    const fieldset=document.getElementById("entity-group-"+groupId);if(fieldset){fieldset.dataset.panelLocked=String(locked);fieldset.title=locked?panelLockNote:"";}
    checkbox.checked = !!available.length && enabled === available.length;
    checkbox.indeterminate = enabled > 0 && enabled < available.length;
    checkbox.setAttribute("aria-checked", checkbox.indeterminate ? "mixed" : String(checkbox.checked));
    count.textContent = rows ? rows.filter(row=>row.names.some(name=>state.layers.get(name)?.visible)).length+"/"+rows.length : enabled+"/"+available.length;
    for (const name of names) {
      const rowControl = document.getElementById("layer-" + name);
      if (rowControl) {
        rowControl.disabled = locked||!modelEntityLayerAvailable(name);
        rowControl.title = locked?panelLockNote:rowControl.disabled ? "Available when a deformed result is displayed" : name === "AERO_MOMENTS" ? appliedMomentHint() : "";
      }
    }
  }
  for(const {checkbox,names}of state.layerRowControls.values()){
    const available=names.filter(modelEntityLayerAvailable),enabled=available.filter(name=>state.layers.get(name)?.visible).length;
    const locked=names.some(panelControlsLayer);
    checkbox.disabled=locked||!available.length;checkbox.title=locked?panelLockNote:!available.length?"Available when a deformed result is displayed":"";checkbox.checked=!!available.length&&enabled===available.length;
    checkbox.indeterminate=enabled>0&&enabled<available.length;
    checkbox.setAttribute("aria-checked",checkbox.indeterminate?"mixed":String(checkbox.checked));
  }
  for (const id of ["entities-show-all", "entities-hide-all"]) {
    const button = document.getElementById(id); if (button) button.disabled = !state.layers.size;
  }
  syncGeometryControls();
  if (!state.layerVisibilityBatch) state.viewportTools?.syncDisplay();
}

function setModelEntitiesVisible(names, on) {
  // A new explicit group choice ends the temporary tank-isolation mode.
  state.fuelIsolation = null;
  batchLayerVisibility(()=>{for (const name of names) if (!name.startsWith("PLOAD_")) setLayerVisible(name, on);});
  if(state.sensitivityMap?.contour.kind==="sensitivity_field")applyContour();
  syncFuelControls(); syncLayerGroupControls();applyAeroOverlayStyles();updateViewportLegends();
  state.annotations?.invalidate();
}

function componentLayerRows(group){
  if(!["shells","beams"].includes(group.id))return group.names.map(name=>({key:name,names:[name],label:state.layers.get(name).label,color:state.layers.get(name).color,count:state.layers.get(name).count}));
  const families=new Map(),byName=new Map(state.data.groups.map(g=>[g.name,g]));
  for(const name of group.names){
    const g=byName.get(name),family=(g?.base_group||name).replace(/_KINKS$/,"").replace(/^(UPPER_SKIN|LOWER_SKIN)_RUNOUTS$/,"$1");
    if(!families.has(family))families.set(family,{key:family,names:[],label:({UPPER_SKIN:"Upper skin",LOWER_SKIN:"Lower skin",STRINGERS:"Stringers"})[family]||family.replaceAll("_"," ").toLowerCase(),color:state.layers.get(name).color,total:0});
    const row=families.get(family);row.names.push(name);row.total+=g?.count||0;
  }
  return [...families.values()].map(row=>({...row,count:row.total+(group.id==="beams"?" bars":" shells")}));
}

function buildLayerPanel() {
  const loftCutControls=document.getElementById("loft-cut-controls");loftCutControls?.remove();
  const aeroAppearance=document.getElementById("aerodynamic-appearance");aeroAppearance?.remove();
  const aeroShapes=document.getElementById("aerodynamic-shape-controls");aeroShapes?.remove();
  const vlmControls=document.getElementById("vlm-controls");vlmControls?.remove();
  const host = document.getElementById("layers"); host.innerHTML = "";
  const geometryHost=document.getElementById("geometry-layers");geometryHost?.replaceChildren();
  const loadsHost=document.getElementById("load-constraint-layers");loadsHost?.replaceChildren();
  state.layerGroupControls.clear();
  state.layerRowControls.clear();
  for (const group of modelEntityGroups()) {
    const fieldset = document.createElement("fieldset"); fieldset.className = "entity-group"; fieldset.id = "entity-group-" + group.id;
    const legend = document.createElement("legend"), label = document.createElement("label"), checkbox = document.createElement("input");
    checkbox.type = "checkbox"; checkbox.id = "entity-group-toggle-" + group.id; checkbox.setAttribute("aria-label", "Show " + group.label.toLowerCase());
    checkbox.onchange = () => setModelEntitiesVisible(group.names, checkbox.checked);
    const title = document.createElement("span"); title.textContent = group.label;
    const count = document.createElement("span"); count.className = "entity-group-count";
    const toggle=document.createElement("button"),body=document.createElement("div");
    toggle.type="button";toggle.className="entity-list-toggle mini";toggle.id="entity-list-toggle-"+group.id;
    body.id="entity-list-"+group.id;body.className="entity-list-body";toggle.setAttribute("aria-controls",body.id);
    const collapse=value=>{body.hidden=value;toggle.textContent=value?"+":"−";toggle.setAttribute("aria-expanded",String(!value));toggle.setAttribute("aria-label",(value?"Expand ":"Collapse ")+group.label.toLowerCase()+" list");};
    collapse(state.layerGroupCollapsed.get(group.id)===true);
    toggle.onclick=()=>{state.layerGroupCollapsed.set(group.id,!body.hidden);collapse(!body.hidden);markStudyViewModified();};
    label.append(checkbox, title, count);legend.append(toggle,label);fieldset.append(legend,body);
    // Current and reference lofts each have one canonical visibility control.
    const rows=componentLayerRows(group).filter(item=>!["AERO_SURFACE","REFERENCE_AERO"].includes(item.key));
    state.layerGroupControls.set(group.id, { checkbox, count, names: group.names, rows:group.id==="aerodynamics"?null:rows,collapse });
    const pageSize=200;let page=0,filtered=rows;
    const list=document.createElement("div"),pager=document.createElement("div");
    const search=document.createElement("input"),previous=document.createElement("button"),next=document.createElement("button"),pageInfo=document.createElement("span");
    if(rows.length>pageSize){search.type="search";search.placeholder="Find property or entity…";search.setAttribute("aria-label","Filter "+group.label);previous.textContent="Previous";next.textContent="Next";previous.type=next.type="button";pager.append(search,previous,pageInfo,next);pager.className="entity-list-pager";body.append(pager);}
    body.append(list);
    const renderRows=()=>{
    for(const key of state.layerRowControls.keys())if(key.startsWith(group.id+":"))state.layerRowControls.delete(key);
    list.replaceChildren();
    page=Math.max(0,Math.min(page,Math.ceil(filtered.length/pageSize)-1));
    for (const item of filtered.slice(page*pageSize,(page+1)*pageSize)) {
      const name=item.names[0],layer=state.layers.get(name),row=document.createElement("label");row.className="layer";
      row.dataset.component=item.key;
      if(name === "AERO_MOMENTS")row.title=appliedMomentHint();
      const cb = document.createElement("input");cb.type="checkbox";cb.checked=layer.visible;cb.id="layer-"+(item.names.length===1?name:"component-"+item.key);
      cb.onchange=()=>setModelEntitiesVisible(item.names,cb.checked);
      state.layerRowControls.set(group.id+":"+item.key,{checkbox:cb,names:item.names});
      const sw = document.createElement("span"); sw.className = "swatch";
      sw.style.background=group.id==="loads"&&name!=="VLM_FORCES"?"linear-gradient(90deg, #ef5f6b 0% 33.33%, #4cc38a 33.33% 66.66%, #56a8f5 66.66% 100%)":item.color;
      if(group.id==="loads")sw.title=name==="VLM_FORCES"?"Magenta: signed panel-normal pressure force":"Global X red, Y green, Z blue";
      const text = document.createElement("span"); text.className = "layer-name"; text.textContent = item.label;
      const count = document.createElement("span"); count.className = "count"; count.textContent = item.count;
      row.append(cb, sw, text, count); list.appendChild(row);
    }
    previous.disabled=page===0;next.disabled=(page+1)*pageSize>=filtered.length;pageInfo.textContent=filtered.length?`${page*pageSize+1}–${Math.min((page+1)*pageSize,filtered.length)} / ${filtered.length}`:"No matches";
    };
    previous.onclick=()=>{page--;renderRows();syncLayerGroupControls();};next.onclick=()=>{page++;renderRows();syncLayerGroupControls();};
    search.oninput=()=>{const query=search.value.toLowerCase().trim();filtered=rows.filter(row=>row.label.toLowerCase().includes(query));page=0;renderRows();syncLayerGroupControls();};
    renderRows();
    if(group.id==="aerodynamics"){
      if(aeroShapes)body.appendChild(aeroShapes);
      if(aeroAppearance)body.appendChild(aeroAppearance);
      if(loftCutControls)body.appendChild(loftCutControls);
    }
    if(group.id==="vlm" && vlmControls)body.appendChild(vlmControls);
    (["loads","constraints","vlm"].includes(group.id)&&loadsHost?loadsHost:["aerodynamics","overlays"].includes(group.id)&&geometryHost?geometryHost:host).appendChild(fieldset);
  }
  if(aeroShapes && !aeroShapes.parentElement)(geometryHost||host).appendChild(aeroShapes);
  if(aeroAppearance && !aeroAppearance.parentElement)(geometryHost||host).appendChild(aeroAppearance);
  if(loftCutControls && !loftCutControls.parentElement)(geometryHost||host).appendChild(loftCutControls);
  if(vlmControls && !vlmControls.parentElement)(loadsHost||host).appendChild(vlmControls);
  for(const [id,collapsed]of [["btn-collapse-layer-groups",true],["btn-expand-layer-groups",false]]){const button=document.getElementById(id);if(button)button.onclick=()=>{for(const [key,control]of state.layerGroupControls){state.layerGroupCollapsed.set(key,collapsed);control.collapse(collapsed);}markStudyViewModified();};}
  syncLayerGroupControls(); syncAxesControls(); syncAeroOverlayControl(); syncFuelControls();
  state.geometryDisplay?.rebuild();
}

function installGeometryControls(){
  const panel=document.getElementById("panel-displaygeometry");if(!panel||typeof WingGeometryDisplay==="undefined")return;
  const context=document.getElementById("geometry-context"),results=document.getElementById("geometry-results");
  const markers=document.getElementById("load-constraint-markers"),reactions=document.getElementById("load-constraint-reactions");
  for(const id of ["marker-radius","show-celas-cylinders","celas-radius","show-rbe3-dofs","show-celas-labels"]){const row=document.getElementById(id)?.closest("label");if(row){const note=row.nextElementSibling;markers.append(row);if(["marker-radius","celas-radius"].includes(id)&&note?.tagName==="P")markers.append(note);}}
  for(const id of ["show-support-forces","show-support-force-values","show-support-moments","show-support-moment-values"]){const row=document.getElementById(id)?.closest("label");if(row)reactions.append(row);}
  const reactionComponents=document.getElementById("support-reaction-components");if(reactionComponents)reactions.append(reactionComponents);
  for(const id of ["support-force-scale","support-force-diameter"]){const row=document.getElementById(id)?.closest("label");if(row)reactions.append(row);}
  const reactionDiameterNote=document.getElementById("support-reaction-diameter-note");if(reactionDiameterNote)reactions.append(reactionDiameterNote);
  const reactionNote=document.getElementById("support-force-note");if(reactionNote)reactions.append(reactionNote);
  const rib=document.createElement("fieldset"),legend=document.createElement("legend");legend.textContent="Rib datum planes";rib.append(legend);
  for(const id of ["show-rib-datums","rib-datum-size"]){const row=document.getElementById(id)?.closest("label");if(row)rib.append(row);}
  const note=document.getElementById("rib-datum-status");if(note)rib.append(note);context.append(rib);
  for(const id of ["show-undeformed","undeformed-color"]){const row=document.getElementById(id)?.closest("label");if(row)results.append(row);}
  const aeroShapes=document.getElementById("aerodynamic-shape-controls"),aeroReferenceAppearance=document.getElementById("aerodynamic-reference-appearance");
  for(const id of ["show-deformed-aero","show-reference-aero"]){const row=document.getElementById(id)?.closest("label");if(row)aeroShapes.insertBefore(row,aeroReferenceAppearance);}
  const referenceAero=document.getElementById("show-reference-aero")?.closest("label");
  if(referenceAero){referenceAero.querySelector("span").textContent="Undeformed aero reference";referenceAero.title="Original aerodynamic surface alongside the active deformed shape. Its finish is set below.";}
  const aeroToggle=document.getElementById("show-aero-overlay")?.closest("label");
  if(aeroToggle){const note=aeroToggle.nextElementSibling;aeroShapes.insertBefore(aeroToggle,aeroReferenceAppearance);aeroToggle.hidden=true;if(note?.tagName==="P")aeroShapes.insertBefore(note,aeroReferenceAppearance);}
  document.getElementById("geometry-references").appendChild(document.getElementById("reference-panel"));
  document.getElementById("geometry-show-structure").onchange=event=>setModelEntitiesVisible(structuralLayerNames(),event.target.checked);
  state.geometryDisplay=WingGeometryDisplay.create({state,document,BABYLON,onChange:markStudyViewModified,setLayerVisible,available:modelEntityLayerAvailable});
  state.geometryDisplay.rebuild();
}

function structuralLayerNames(){return [...(state.data?.groups||[]).filter(g=>["quad","tria","bar"].includes(g.kind)).map(g=>g.name),...Array.from(state.layers.keys()).filter(name=>name.startsWith("IMPORTED_SOLIDS_P"))];}

function syncGeometryControls(){
  const checkbox=document.getElementById("geometry-show-structure");if(!checkbox)return;
  for(const[id,name]of [["show-undeformed","UNDEFORMED"],["show-reference-aero","REFERENCE_AERO"],["undeformed-color","UNDEFORMED"]]){const control=document.getElementById(id);if(control){control.disabled=!state.layers.has(name)||!modelEntityLayerAvailable(name);control.title=control.disabled?"Available when an FE displacement or mode shape is displayed":"";}}
  const referenceAero=document.getElementById("show-reference-aero");if(referenceAero)referenceAero.closest("label").hidden=referenceAero.disabled;
  const names=structuralLayerNames(),shown=names.filter(n=>state.layers.get(n)?.visible).length;
  checkbox.disabled=!names.length||!!state.panelView;checkbox.checked=!!names.length&&shown===names.length;checkbox.indeterminate=shown>0&&shown<names.length;
  checkbox.title=state.panelView?"Panels controls shell and beam visibility. Turn Panels off to choose these components.":"Current physical or deformed structural shape; FE Results controls deformation scale.";
  state.geometryDisplay?.apply();
}

function updateViewPlanes(data = state.data) {
  if (!state.scene || !data || typeof WingViewPlanes === "undefined") return;
  if (!state.viewPlanes) state.viewPlanes = WingViewPlanes.create({ scene: state.scene });
  const bounds=WingImportedRender.bounds(data,!!state.layers.get("NODES")?.visible);
  state.viewPlanes.update(bounds===data.bbox?data:{...data,bbox:bounds}, groundViewSettings() || undefined); syncViewPlanes();
}

function groundViewSettings(report = false) {
  const settings = {}; let valid = true;
  for (const [id, key, fallback] of [["ground-plane-z", "z", 0], ["ground-grid-spacing", "spacing", 5]]) {
    const control = document.getElementById(id), text = control ? control.value.trim() : String(fallback), value = Number(text);
    const error = !text || !Number.isFinite(value) || key === "spacing" && value <= 0;
    const message = error ? (key === "z" ? "Ground z must be a finite number of metres." : "Grid spacing must be a finite number greater than zero.") : "";
    control?.setCustomValidity?.(message);
    if (error && report) control?.reportValidity?.();
    valid = valid && !error; settings[key] = value;
  }
  return valid ? settings : null;
}

function syncViewPlanes(report = false) {
  document.getElementById("ground-height-field").hidden=!document.getElementById("show-ground-plane").checked;
  const settings = groundViewSettings(report === true), previous = state.viewPlanes?.layout;
  if (settings && previous && (settings.z !== previous.z || settings.spacing !== previous.spacing)) state.viewPlanes.configure(settings);
  state.viewPlanes?.setVisible(document.getElementById("show-ground-plane")?.checked, document.getElementById("show-symmetry-plane")?.checked);
  state.geometryDisplay?.apply();
  state.viewportTools?.syncDisplay();
  const note = document.getElementById("view-planes-note");
  const plane = state.viewPlanes?.layout;
  const units=state.data?.imported_deck?"source units":"m";
  if (note && plane) note.textContent = "Ground: global z = " + eng(plane.z, 5) + " "+units+", with " + eng(plane.spacing, 5) + " "+units+" tiles and grid lines. Symmetry: global y = " +
    eng(plane.root[1], 5) + " "+units+". "+(state.data?.imported_deck?"Imported deck coordinates are retained without unit conversion. ":"")+"Ground is a background guide; symmetry is translucent. These display settings do not remesh or change the FE model, picking, mass or export.";
}

function syncAeroOverlayControl() {
  syncLoftCuts();
  const control = document.getElementById("show-aero-overlay"), layer = state.layers.get("AERO_SURFACE");
  if (control) { control.disabled = !layer; control.checked = !!layer?.visible; }
  const resultToggle=document.getElementById("show-deformed-aero");if(resultToggle){resultToggle.disabled=!layer;resultToggle.checked=!!layer?.visible;}
  const style=document.getElementById("aero-deformed-style"),note=document.getElementById("aero-display-note");
  const effective=aeroSurfaceStyle(),finish={steel:"metallic",solid:"solid",wireframe:"wireframe",translucent:"translucent"}[effective];
  const label=document.getElementById("deformed-aero-label");if(label)label.textContent=(activeShape()?"Deformed aero":"Undeformed aero")+" · "+finish;
  if(style)style.disabled=!layer || !state.aeroDisplay;
  for(const id of ["aero-surface-color","show-aero-curvature"]){const input=document.getElementById(id);if(input)input.disabled=!layer||!state.aeroDisplay;}
  if(note)note.textContent="Airfoil wires show the defined, undeformed sections at their exact span positions. "+(state.sensitivityMap?"Sensitivity colors describe property derivatives; the aero loft is undeformed. Open FE Results to see the primal deformed shape. ":activeShape()?"The loft follows the selected FE result and deformation scale. ":"The loft is undeformed because no displacement shape is displayed. ")+(style?.value==="auto"?"Auto uses wireframe over colored structural results and panels, metallic for other deformed views, and translucent otherwise.":"The selected finish is used directly; metallic surfaces may cover underlying structural colors.");
  if(note&&!layer)note.textContent=state.data?.imported_deck?"This imported deck has no aerodynamic loft. Its shell elements remain available in Display and Results.":"Create FEM to display the aerodynamic loft and defined airfoil sections.";
}

function syncLoftCuts(report=false) {
  const controls=document.getElementById("loft-cut-controls"),count=document.getElementById("loft-cut-count"),show=document.getElementById("show-loft-cuts"),note=document.getElementById("loft-cut-note");
  const references=document.getElementById("show-reference-loft-cuts"),referenceColor=document.getElementById("reference-loft-cut-color");
  if(!controls||!count||!show)return;
  const available=!!state.loftCuts?.available,n=Number(count.value),valid=count.value.trim()!==""&&Number.isInteger(n)&&n>=1&&n<=200;
  controls.disabled=!available;
  const referenceAvailable=available&&!!state.loftCuts?.referenceAvailable;
  if(references)references.disabled=!referenceAvailable;
  if(referenceColor)referenceColor.disabled=!referenceAvailable;
  count.setCustomValidity(valid?"":"Use a whole number of cuts from 1 to 200.");
  if(!valid){state.loftCuts?.configure({visible:false,referenceVisible:false});if(report)count.reportValidity();return;}
  state.loftCuts?.configure({visible:show.checked&&available,count:n,color:document.getElementById("loft-cut-color").value,
    referenceVisible:!!references?.checked&&referenceAvailable,referenceColor:referenceColor?.value||"#ff40d8"});
  if(note)note.textContent=available?"Intersections of the displayed loft with "+n+" internal, equally spaced span planes at η = i / "+(n+1)+". They follow the displayed deformation, remain visible when the loft surface is hidden, and do not alter the mesh or solver. Planes retain their undeformed span positions.":state.data?.imported_deck?"This imported model has no aerodynamic loft to intersect.":"Create a model with an aerodynamic loft to show its spanwise intersections.";
  if(note&&available)note.textContent+=referenceAvailable?" Reference intersections use exactly the same planes and the current reference placement/scale, including hidden reference surfaces.":" Load reference geometry to compare its intersections at these same span positions.";
}

function syncAxesControls() {
  for (const [id, name] of [["show-shell-axes", "SHELL_AXES"], ["show-material-axes", "MATERIAL_AXES"], ["show-bar-axes", "BAR_AXES"]]) {
    const control = document.getElementById(id); if (!control) continue;
    const layer = state.layers.get(name); control.disabled = !layer; control.checked = !!(layer && layer.visible);
  }
  const labels=document.getElementById('show-material-axis-labels');
  if(labels){labels.disabled=!state.layers.has('MATERIAL_AXES');if(labels.checked&&!labels.disabled)ensureMaterialAxisLabels();}
}

// Restoration paths finish with contour/aero appearance synchronization.
// Restore hundreds of property switches with one shared edge/form update,
// not one for every property. Nested batches retain edge-update suspension.
function batchLayerVisibility(action) {
  const wasBatch=state.layerVisibilityBatch,wasEdges=state.edgeUpdateBatch;
  state.layerVisibilityBatch=true;state.edgeUpdateBatch=true;
  try{return action();}
  finally{
    state.layerVisibilityBatch=wasBatch;state.edgeUpdateBatch=wasEdges;
    if(!wasBatch){
      applyBeamStyle();applySurfaceMode();syncMeshEdges();syncLayerGroupControls();syncAeroOverlayControl();syncVlmControls();
      if(state.selectedElement!==null||state.selectedNode!==null)updateSelection();
      state.annotations?.invalidate();
    }
  }
}

function setLayerVisible(name, on) {
  on = !!on;
  if(panelControlsLayer(name)){if(!state.edgeUpdateBatch)syncLayerGroupControls();return;}
  if (on && !modelEntityLayerAvailable(name)) on = false;
  if (name === "VLM_PRESSURE" && state.vlm) {
    const field = document.getElementById("vlm-field");
    if (on && (!field.value || field.value === "none")) { field.value = state.vlm.pressure ? "pressure" : "cp"; applyVlmContour(); return; }
    if (!on && field.value !== "none") { field.value = "none"; applyVlmContour(); return; }
  }
  if (["AERO_LOADS", "AERO_MOMENTS", "VLM_MESH", "VLM_FORCES"].includes(name) || name.startsWith("PLOAD_")) state.loadLayerVisibility.set(name, on);
  const layer = state.layers.get(name);
  if (!layer) return;
  if(name==='MATERIAL_AXES'&&on&&!layer.meshes.length)buildMaterialAxes();
  if(['SHELL_AXES','BAR_AXES'].includes(name)&&on&&!layer.meshes.length){
    addElementAxes(state.data?.groups||[],name);
    if(activeShape())applyDeformation();
  }
  if (layer.visible !== on && !state.busy && !state.buildingScene) markStudyViewModified();
  if(name==='COORDINATE_SYSTEMS'&&on&&!layer.meshes.length){
    layer.meshes=WingModelEntities.coordinateMeshes(BABYLON,{scene:state.scene,parent:state.root,payload:state.data?.coordinate_systems,diag:state.diag});
  }
  if (name === "NODES" && on && !layer.meshes.length && state.baseline) {
    const nodes = Array.from({ length: state.data.nodes.n_structural }, (_, i) => i);
    layer.meshes = markerMesh("NODES", currentPositions(), nodes, EXTRA_STYLE.NODES.color,
                              Math.max(nodeRadius(), state.diag * 1e-8)) || [];
    updateMarkerRadii();
  }
  layer.visible = on;
  if(name==='MOVABLE_PREVIEW'||name==='MOVABLE_PREVIEW_HINGES'){
    const control=document.getElementById(name==='MOVABLE_PREVIEW'?'show-movable-preview':'show-movable-hinges');if(control)control.checked=on;
  }
  if(name==="NODES"&&state.importedDeck)updateViewPlanes();
  if(!["FUEL_INERTIA","STRUCTURAL_INERTIA"].includes(name))for (const m of layer.meshes) m.setEnabled(on);
  if(name.startsWith("ENGINE_")||name==="NODES")state.enginePreview?.sync?.();
  if (name.startsWith("PLOAD_")) {
    state.pressureDisplay?.sync();
    if (on) state.pressureDisplay?.update(currentPositions(),[name]);
    if (!state.layerVisibilityBatch) updateViewportLegends();
  }
  if(name==="FUEL_INERTIA") {document.getElementById("show-fuel-inertia").checked=on;refreshFuelMassProperties();}
  if(name==="STRUCTURAL_INERTIA") {document.getElementById("show-structural-inertia").checked=on;refreshStructuralMassProperties();}
  if(!state.layerVisibilityBatch)applyBeamStyle();
  if(on&&!state.layerVisibilityBatch&&layer.meshes.some(mesh=>mesh.shellRepresentation))applySurfaceMode();
  const cb = document.getElementById("layer-" + name);
  if (cb) cb.checked = on;
  if (name === "SHELL_AXES" || name === "BAR_AXES") document.getElementById("axes-note").hidden =
    !["SHELL_AXES", "BAR_AXES"].some((key) => state.layers.get(key) && state.layers.get(key).visible);
  if (["SHELL_AXES","BAR_AXES","MATERIAL_AXES"].includes(name)) syncAxesControls();
  if (name === "UNDEFORMED") document.getElementById("show-undeformed").checked = on;
  if (name === "REFERENCE_AERO") document.getElementById("show-reference-aero").checked = on;
  if (name === "AERO_SURFACE"&&!state.layerVisibilityBatch) {applyAeroOverlayStyles();updateViewportLegends();}
  if (name === "FUEL_TANK") syncFuelControls();
  if (name === "SUPPORT_FORCES" || name === "SUPPORT_MOMENTS") {document.getElementById(name === "SUPPORT_FORCES" ? "show-support-forces" : "show-support-moments").checked = on;syncSupportForceControls();}
  if (!state.layerVisibilityBatch&&(state.selectedElement !== null || state.selectedNode !== null)) updateSelection();
  if (!state.layerVisibilityBatch&&["VLM_MESH", "VLM_PRESSURE", "VLM_FORCES", "AERO_LOADS", "AERO_MOMENTS"].includes(name)) syncVlmControls();
  if(!state.layerVisibilityBatch)syncComparisonVisibility();
  syncMeshEdges();
  if(!state.edgeUpdateBatch){syncLayerGroupControls();if(state.sensitivityMap?.contour.kind==="sensitivity_field")applyContour();else if(layer.meshes.some(mesh=>["quad","tria"].includes(mesh.metadata?.feGroup?.kind)))applyAeroOverlayStyles();}
  state.annotations?.invalidate();
}

/* --- results display ----------------------------------------------------- */

function currentResultVariants() {
  return state.resultCases?.get(state.activeCase)?.variants || new Map();
}

function resultAnalysisLabel(result) {
  const label = result?.source === "sensitivity_baseline" ? (result.historical?"Historical ":"")+(result.variantLabel||"Sensitivity baseline "+result.analysis) : result?.source === "buckling_preload" ? "SOL101 preload" : result?.variantId === "sol101" ? "Linear SOL101" : result?.variantId === "sol106" ? "Nonlinear SOL106" : result?.variantId === "sol105" ? "SOL105 buckling" : result?.analysis || "Analysis";
  return label + (result?.available !== false && Number.isFinite(result?.loadScale) && result.loadScale < 1 ? " · " + (100 * result.loadScale).toFixed(2) + "% load" : "");
}

function syncNonlinearWarning() {
  const nonlinear = currentResultVariants().get("sol106");
  const failed = nonlinear && nonlinear.convergence?.converged === false;
  const partial = failed && nonlinear.available !== false && nonlinear.static && nonlinear.convergence?.partial;
  const text = !failed ? "" : partial ? "SOL106 DID NOT CONVERGE AT FULL LOAD. Showing the last converged state at " +
    (100 * nonlinear.loadScale).toFixed(2) + "% load. " +
    (currentResultVariants().get("sol101")?.available === false ? "The matching SOL101 solution is unavailable. " :
      currentResultVariants().get("sol101")?.comparisonMethod === "matched_load_rerun" ? "SOL101 was solved again at this load, including follower load stiffness. " : "The SOL101 solution is scaled to the same load. ") + "The failed increment is excluded." :
    "SOL106 DID NOT CONVERGE. No verified converged nonlinear state is available. Any displayed linear result is identified separately.";
  for (const id of ["nonlinear-warning", "nonlinear-viewport-warning"]) {
    const host = document.getElementById(id); if (host) { host.hidden = !text; host.textContent = text; }
  }
}

function selectResultAnalysis(id) {
  clearReserveFactorField();
  clearSensitivityMap();
  const result = currentResultVariants().get(id);
  if (!result) return;
  const selectedContour = contourValues()?.name || "None";
  restoreBaseline();
  state.resultVariantPreference = id;
  state.results = result; state.activeMode = -1; state.contourIdx = 0;
  document.getElementById("report-text").textContent = result.report;
  showResults();
  const index = contourOptions().findIndex(c => c.name === selectedContour);
  state.contourIdx = index >= 0 ? index : 0;
  document.getElementById("contour-select").value = String(state.contourIdx);
  applyContour();
  if (state.selectedElement !== null) showElement(state.selectedElement);
  if (state.selectedNode !== null) showNode(state.selectedNode);
}

function syncAnalysisControls() {
  updateAnalysisValidity();
  syncNonlinearWarning();
  syncResultVariants();
}

function syncResultVariants(){
  const variants = currentResultVariants(), host = document.getElementById("result-comparison");
  if (!host) return;
  host.hidden = !variants.size;
  const select = document.getElementById("result-analysis-select"); select.innerHTML = "";
  for (const [id, result] of variants) {
    const option = document.createElement("option"); option.value = id;
    option.textContent = resultAnalysisLabel(result) + (result.available === false ? " — " + result.status : "");
    select.appendChild(option);
  }
  select.value = state.results?.variantId || "";
  const available = Array.from(variants.values()).filter(r => r.available !== false && r.matches && r.static && !r.modes.length);
  const compare = document.getElementById("compare-results");
  compare.disabled = available.length < 2 || !!state.results?.modes.length;
  compare.title = compare.disabled ? "Select the analysis above. Simultaneous comparison requires two static solutions; eigenmode amplitudes are normalized independently." : "Compare the static solutions at the same physical displacement scale.";
  const modalVariants=Array.from(variants.values()).some(r=>r.modes.length||r.compactBuckling);
  compare.closest("label").hidden=modalVariants&&available.length<2;
  document.getElementById("result-comparison-note").textContent=modalVariants ? (variants.has("sol105")?"Select SOL101 preload for the physical static response and SOL105 buckling for normalized eigenmodes. ":"Select an analysis to view its available static response or normalized eigenmodes. ")+"The selected analysis supplies contours and inspected results; eigenmode amplitudes are independent of the static displacement scale." : "The selected analysis supplies contours and inspected results. The other shape appears as a colored wireframe through surfaces. Both use the same physical magnification. SOL106 is experimental geometric nonlinear analysis.";
  const rows = Array.from(variants.values()).map(r => {
    const cv = r.convergence;
    const status = r.available === false ? r.status + (r.message ? ": " + r.message : "") :
      cv ? (cv.converged && cv.full_load ? "Converged at full load" : "Load factor " + eng(cv.exported_load_scale ?? cv.final_load_scale, 4)) : "Complete";
    const details = cv ? [Number.isFinite(cv.accepted_steps) ? cv.accepted_steps + " accepted steps" : "",
      Number.isFinite(cv.exported_relative_residual ?? cv.final_relative_residual) ? (cv.partial ? "accepted-state relative residual " : "relative residual ") + eng(cv.exported_relative_residual ?? cv.final_relative_residual, 4) : "",
      cv.termination_reason || ""].filter(Boolean).join("; ") : "";
    return "<tr><th scope=\"row\">" + esc(resultAnalysisLabel(r)) + "</th><td>" +
      (r.available === false ? "Unavailable" : r.compactBuckling ? (r.bucklingRoots.length ? "First buckling factor: " + eng(r.bucklingRoots[0].load_factor,5) : "No roots within the requested range") : r.modeKind === "buckling" && r.modes.length ? "First buckling factor: " + eng(r.modes[0].loadFactor,5) : r.static ? "Peak displacement: " + eng(r.static.maxDisp*resultDisplayFactor(r), 6) + (state.diskResults?" source length units":" m") : r.modes.length ? "First frequency: " + eng(r.modes[0].freq,5) + " Hz" : "Unavailable") +
      "<small>" + esc(status) + (details ? "<br>" + esc(details) : "") + "</small></td></tr>";
  });
  const linear = variants.get("sol101"), nonlinear = variants.get("sol106");
  if (linear?.available !== false && nonlinear?.available !== false && linear?.static?.maxDisp > 0 && nonlinear?.static) {
    rows.push("<tr><th scope=\"row\">Peak ratio NL / linear</th><td>" + eng(nonlinear.static.maxDisp / linear.static.maxDisp, 5) + "</td></tr>");
  }
  document.getElementById("comparison-summary").innerHTML = "<table><caption>Analysis outcomes · current load case</caption>" + rows.join("") + "</table>";
}

function comparisonResult() {
  if (!document.getElementById("compare-results")?.checked || !activeShape() || state.results?.modes.length) return null;
  return Array.from(currentResultVariants().values()).find(r => r !== state.results && r.available !== false && r.matches && r.static && !r.modes.length) || null;
}

function disposeComparisonOverlay() {
  for (const item of state.comparisonMeshes) item.mesh.dispose(false, true);
  state.comparisonMeshes = [];
  const key = document.getElementById("comparison-key"); if (key) key.hidden = true;
}

function rebuildComparisonOverlay() {
  disposeComparisonOverlay();
  if(state.panelView)return;
  const result = comparisonResult();
  if (!result || !state.baseline) return;
  const hex = result.variantId === "sol101" ? "#59ddff" : "#ed87ff";
  let sectionBuffer;
  const groups=state.importedDeck?WingImportedRender.batches(state.data.groups,asI32,asF32):state.data.groups;
  for (const group of groups) {
    // Keep one stable edge segment range per element in batched overlays so
    // hiding a PID never changes the numbering of neighbouring elements.
    let pairs;
    if(group.kind==="bar")pairs=asI32(group.conn);
    else if(group.sourceRanges){
      const conn=asI32(group.conn),stride=group.kind==="quad"?4:3;
      pairs=new Int32Array(group.count*stride*2);
      for(let e=0;e<group.count;e++)for(let k=0;k<stride;k++){
        pairs[(e*stride+k)*2]=conn[e*stride+k];pairs[(e*stride+k)*2+1]=conn[e*stride+(k+1)%stride];
      }
    }else pairs=shellEdgePairs([group]);
    const mesh = lineMesh("COMPARE_" + group.name, state.baseline, pairs, hex, 1, false);
    if (!mesh) continue;
    if(group.sourceRanges){mesh.importedRanges=group.sourceRanges.map(range=>({...range}));mesh.importedIndicesPerElement=group.kind==="bar"?2:group.kind==="quad"?8:6;}
    // Explicit comparison overlay: the legend identifies its wireframe as
    // visible through surfaces, while ordinary model layers retain depth.
    mesh.renderingGroupId = BAR_RENDER_GROUP;
    mesh.material.depthFunction = BABYLON.Constants.ALWAYS;
    mesh.material.disableDepthWrite = true;
    const section = group.kind === "bar" ? barSectionMesh(group, state.baseline, pairs, hex, true) : null;
    state.comparisonMeshes.push({ mesh, group: group.name, pairs, buf: new Float32Array(pairs.length * 3), result,
      representation: section ? "lines" : null });
    if (section) {
      section.name = "COMPARE_" + group.name + "-sections";
      section.material.wireframe = true;
      section.material.alpha = 1;
      section.material.transparencyMode = BABYLON.Material.MATERIAL_OPAQUE;
      section.material.disableLighting = true;
      section.material.emissiveColor = color3(hex);
      section.material.depthFunction = BABYLON.Constants.ALWAYS;
      section.material.disableDepthWrite = true;
      section.renderingGroupId = BAR_RENDER_GROUP;
      state.comparisonMeshes.push({mesh: section, group:group.name, result, representation:"sections", barSection:true,
        buf: sectionBuffer||(sectionBuffer=new Float32Array(state.baseline.length))});
    }
  }
  const key = document.getElementById("comparison-key");
  if (key) {
    key.hidden = false;
    key.innerHTML = "<b>" + esc(resultAnalysisLabel(state.results)) + "</b>: filled / active contour<br>" +
      '<span class="comparison-swatch" style="background:' + hex + '"></span>' + esc(resultAnalysisLabel(result)) +
      ": wireframe through surfaces<br><small>Same deformation magnification · current load case</small>";
  }
  updateComparisonPositions(amplitude() * (animating() ? Math.sin(state.phase) : 1));
  syncComparisonVisibility();
}

function updateComparisonPositions(amp) {
  const base = state.baseline;
  if (!base) return;
  const sectionPositions=new Map();
  for (const {mesh, pairs, buf, result} of state.comparisonMeshes) {
    const displayed=WingResultDisplay.staticShape(result.static,resultDisplayFactor(result));
    const shape = displayed.shape;
    if (mesh.sectionGeometry) {
      let positions=sectionPositions.get(result);
      if(!positions){positions=buf;sectionPositions.set(result,positions);
        for (let n = 0; n < base.length; n += 3) {
          positions[n] = base[n] + amp * shape[n + 1]; positions[n + 1] = base[n + 1] + amp * shape[n + 2]; positions[n + 2] = base[n + 2] + amp * shape[n];
        }
      }
      WingSections.updateMesh(BABYLON, mesh, positions, displayed.rotation, amp);
      continue;
    }
    for (let i = 0; i < pairs.length; i++) {
      const n = 3 * pairs[i], v = 3 * i;
      buf[v] = base[n] + amp * shape[n + 1];
      buf[v + 1] = base[n + 1] + amp * shape[n + 2];
      buf[v + 2] = base[n + 2] + amp * shape[n];
    }
    mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind, buf, true, false);
  }
}

function syncComparisonVisibility() {
  const representation = document.getElementById("beam-style")?.value || "lines";
  const available = !state.sensitivityMap && !!comparisonResult();
  for (const item of state.comparisonMeshes) {
    if(item.mesh.importedRanges)WingImportedRender.sync(item.mesh,state.layers);
    const visible=item.mesh.importedRanges?item.mesh.isEnabled():!!state.layers.get(item.group)?.visible;
    item.mesh.setEnabled(visible && available && (!item.representation || item.representation === representation));
  }
}

function hasStaticDisplacement(result) {
  return !!result?.static && result.matches && result.available !== false &&
    [101,106].includes(WingStressReportData.analysisNumber(result));
}
function getDisplacementPeak() {
  const r = state.results;
  if (state.activeMode >= 0 || state.sensitivityMap || state.rfField || !hasStaticDisplacement(r)) return null;
  const peak = WingResultDisplay.peakTranslation(r.static.disp);
  if (!peak || peak.index >= state.nodeIds.length) return null;
  const unit = state.diskResults || state.importedDeck ? "source units" : "m";
  const value = peak.maximum * resultDisplayFactor(r);
  const id = state.nodeIds[peak.index];
  return { index:peak.index, id, value, lines:["Max |u| " + eng(value,6) + " " + unit, "GRID " + id] };
}
function staticResultBasisAvailable(result){
  if(!result?.static||result.available===false||result.historical||Math.abs((result.loadScale??1)-1)>1e-12)return false;
  const sol=WingStressReportData.analysisNumber(result);
  return sol===101||sol===106&&result.convergence?.full_load===true&&result.convergence.converged===true&&!result.convergence.partial;
}
function resultDisplayFactor(result=state.results){
  if(document.getElementById('result-basis').value!=='ultimate'||!staticResultBasisAvailable(result))return 1;
  const factor=readAssessmentPolicy().strengthSafetyFactor;
  return Number.isFinite(factor)&&factor>0?factor:1;
}
function resultBasisLabel(result=state.results){
  if(!staticResultBasisAvailable(result))return 'Solved state';
  const ultimate=document.getElementById('result-basis').value==='ultimate';
  const estimate=WingStressReportData.analysisNumber(result)===106||result.followerLoading?.enabled;
  return ultimate?'ULTIMATE'+(estimate?' (proportional estimate)':''):'LIMIT';
}
function syncResultBasis(){
  const select=document.getElementById('result-basis'),factor=readAssessmentPolicy().strengthSafetyFactor;
  const valid=Number.isFinite(factor)&&factor>0,available=staticResultBasisAvailable(state.results);
  document.getElementById('result-basis-control').hidden=!available;
  select.options[1].disabled=!valid;
  if(!valid)select.value='limit';
  const note=document.getElementById('result-basis-note');note.hidden=!available;
  note.textContent=!valid?'Enter a positive strength factor in Sizing load policy to view ULTIMATE demand.':
    select.value==='ultimate'?resultBasisLabel()+' stress and deformation = '+eng(factor,6)+' × LIMIT. Other recovered fields show the solved state.'+(WingStressReportData.analysisNumber(state.results)===106||state.results?.followerLoading?.enabled?' Equilibrium at ULTIMATE load requires a separate analysis.':''):'Showing the solved LIMIT stress and deformation.';
}
function renderResultSummary(){
  const r=state.results,factor=resultDisplayFactor();
  document.getElementById('results-summary').innerHTML='<table>'+r.summary.map(([key,value])=>{
    const stress=/^(Max von Mises|Bar axial range)$/i.test(key);
    const displacement=/max displacement/i.test(key);
    let display=WingResultDisplay.stressSummary(value,x=>eng(x,6),stress?factor:1);
    if(displacement&&r.static)display=eng(r.static.maxDisp*factor,6)+(state.diskResults?' source length units':' m');
    const label=staticResultBasisAvailable(r)&&(stress||displacement)?key+' · '+resultBasisLabel():key;
    return '<tr><td>'+esc(String(label))+'</td><td>'+esc(reportValue(display))+'</td></tr>';
  }).join('')+'</table>';
}
function refreshResultBasis(){
  syncResultBasis();
  if(!state.results)return;
  renderResultSummary();applyContour();applyDeformation();updateScaleText();syncResultOverlays();
  syncResultVariants();
  if(state.selectedElement!=null)showElement(state.selectedElement);
  if(state.selectedNode!=null)showNode(state.selectedNode);
}
function activeShape() {
  if(state.sensitivityMap||state.rfField)return null;
  const r = state.results;
  if (!r || !r.matches || r.available === false) return null;
  if (state.activeMode >= 0 && r.modes[state.activeMode]) {
    return r.modes[state.activeMode];
  }
  if (r.static) return WingResultDisplay.staticShape(r.static,resultDisplayFactor(r));
  return null;
}

function animating() {
  return !state.svgExportSnapshot && document.getElementById("animate").checked;
}

function scaleFactor() {
  const v = parseFloat(document.getElementById("deform-scale").value);
  return Math.pow(10, Number.isFinite(v) ? v : 0);
}

/** Amplitude that puts the peak deflection at a tenth of the model size. */
function amplitude() {
  const a = activeShape();
  if (!a) return 0;
  if (state.realScale && state.activeMode < 0) return 1;
  // Eigenvectors have an independent normalization; the physical preload must
  // never set their display amplitude when both analyses are available.
  const paired = state.activeMode >= 0 ? [] : Array.from(currentResultVariants().values()).filter(r => r.available !== false && r.matches && r.static);
  const maxDisp = paired.length ? Math.max(...paired.map(r => (r.static.maxDisp || 0)*resultDisplayFactor(r))) : a.maxDisp;
  // Pure beam torsion can have zero grid translation. Keep its physical
  // rotation visible, with the same user-controlled scale multiplier.
  if (!(maxDisp > 0)) return [a.rotation, ...paired.map(r => r.static.rotation)].some(rotation =>
    rotation?.some(v => Number.isFinite(v) && v !== 0)) ? scaleFactor() : 0;
  return (0.10 * state.diag / maxDisp) * scaleFactor();
}

function applyDeformation() {
  const a = activeShape();
  const base = state.baseline;
  if (!a || !base) return;
  const dp = state.deformed;
  const shape = a.shape;
  const amp = amplitude() * (animating() ? Math.sin(state.phase) : 1);
  const n = base.length / 3;
  for (let i = 0; i < n; i++) {
    // The shape is in model axes, so it is permuted like the geometry.
    dp[3 * i] = base[3 * i] + amp * shape[3 * i + 1];
    dp[3 * i + 1] = base[3 * i + 1] + amp * shape[3 * i + 2];
    dp[3 * i + 2] = base[3 * i + 2] + amp * shape[3 * i];
  }
  pushPositions(dp, a.rotation, amp);
  updateComparisonPositions(amp);
}

function restoreBaseline() {
  if (!state.baseline) return;
  pushPositions(state.baseline);
}

function updateSurfaceNormals(mesh, positions) {
  if (!mesh.surfaceNormals) return;
  BABYLON.VertexData.ComputeNormals(positions, mesh.surfaceIndices, mesh.surfaceNormals,
    { useRightHandedSystem: state.scene.useRightHandedSystem });
  mesh.updateVerticesData(BABYLON.VertexBuffer.NormalKind, mesh.surfaceNormals);
}

function pushPositions(dp, rotations, rotationScale = 1) {
  state.geometryTools?.setPose(dp, rotations, rotationScale);
  const base = state.baseline;
  for (const d of state.deformable) {
    if (d.actuator) {
      WingModelEntities.updateActuatorMesh(BABYLON,d,dp,rotations,rotationScale,state.panelExplosion);
    } else if (d.engineBeam) {
      WingModelEntities.updateEngineBeamMesh(BABYLON,d,dp,state.panelExplosion);
    } else if (d.shellThickness) {
      WingShellThickness.updateMesh(BABYLON,d.mesh,dp);
      applyExplodedVertices(d.mesh);
    } else if (d.barSection) {
      WingSections.updateMesh(BABYLON, d.mesh, dp, rotations, rotationScale);
      applyExplodedVertices(d.mesh);
    } else if (d.axisCenters) {
      for (const frame of d.axisCenters) {
        const origin = frame.origin.clone();
        const explosion=state.panelExplosion?.offsetElement(frame.eid)||[0,0,0];origin.addInPlaceFromFloats(...explosion);
        for (const node of frame.nodes) {
          origin.x += (dp[3 * node] - base[3 * node]) / frame.nodes.length;
          origin.y += (dp[3 * node + 1] - base[3 * node + 1]) / frame.nodes.length;
          origin.z += (dp[3 * node + 2] - base[3 * node + 2]) / frame.nodes.length;
        }
        for (let i = frame.start; i < frame.start + frame.count; i++) {
          d.buf[3 * i] = origin.x + d.offsets[3 * i];
          d.buf[3 * i + 1] = origin.y + d.offsets[3 * i + 1];
          d.buf[3 * i + 2] = origin.z + d.offsets[3 * i + 2];
        }
      }
      d.mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind, d.buf, true, false);
    } else if (d.aero) {
      // Aero stations may lie between structural rows. Blend their supplied
      // attachment weights (four or eight corners); their sum is one.
      const map = d.map, w = d.weights, ab = d.base, buf = d.buf;
      const na = buf.length / 3, stride = d.nodesPerPoint || 4;
      for (let a = 0; a < na; a++) {
        let dx = 0, dy = 0, dz = 0;
        for (let k = 0; k < stride; k++) {
          const s = map[stride * a + k];
          const wk = w[stride * a + k];
          dx += wk * (dp[3 * s] - base[3 * s]);
          dy += wk * (dp[3 * s + 1] - base[3 * s + 1]);
          dz += wk * (dp[3 * s + 2] - base[3 * s + 2]);
          // Beyond a shortened box, continue the terminal rib's small-angle
          // rigid motion along the physical aerodynamic wing.
          if (rotations && d.rotationLever) {
            const perReference = d.referencePointMask?.[a] === 1;
            const lx = perReference ? ab[3*a]-base[3*s] : d.rotationLever[3*a];
            const ly = perReference ? ab[3*a+1]-base[3*s+1] : d.rotationLever[3*a+1];
            const lz = perReference ? ab[3*a+2]-base[3*s+2] : d.rotationLever[3*a+2];
            const rx = rotations[3 * s], ry = rotations[3 * s + 1], rz = rotations[3 * s + 2];
            dx += wk * rotationScale * (ry * lz - rz * ly);
            dy += wk * rotationScale * (rz * lx - rx * lz);
            dz += wk * rotationScale * (rx * ly - ry * lx);
          }
        }
        buf[3 * a] = ab[3 * a] + dx;
        buf[3 * a + 1] = ab[3 * a + 1] + dy;
        buf[3 * a + 2] = ab[3 * a + 2] + dz;
      }
      d.mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind, buf, true, false);
      state.aeroDisplay?.updateNormals(d.mesh);
      state.loftCuts?.update();
    } else if (d.map === null) {
      d.mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind, dp, true, false);
      updateSurfaceNormals(d.mesh, dp);
    } else {
      const buf = d.buf;
      const map = d.map;
      for (let v = 0; v < map.length; v++) {
        const n = map[v];
        buf[3 * v] = dp[3 * n] + (d.offsets ? d.offsets[3 * v] : 0);
        buf[3 * v + 1] = dp[3 * n + 1] + (d.offsets ? d.offsets[3 * v + 1] : 0);
        buf[3 * v + 2] = dp[3 * n + 2] + (d.offsets ? d.offsets[3 * v + 2] : 0);
      }
      state.panelExplosion?.applyVertices(d.mesh,buf);
      d.mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind, buf, true, false);
      updateSurfaceNormals(d.mesh, buf);
    }
  }
  for (const m of state.markers) {
    if (m.nodes) continue; // Point batches were updated in the deformable pass.
    const n = m.node;
    const offset=state.panelExplosion?.by==="property"?state.panelExplosion.offsetElement(m.mesh.metadata?.elementId):[0,0,0];
    m.mesh.position.set(dp[3 * n]+offset[0], dp[3 * n + 1]+offset[1], dp[3 * n + 2]+offset[2]);
  }
  state.supportGlyphs?.update({positions:dp});
  state.pressureDisplay?.update(dp);
  updateVlmPose(dp, rotations, rotationScale);
  applyPanelMeshOffsets();
  if(state.rfField)syncRFPanelOutlines({positions:dp,force:true});
  updateSelection(dp);
  if(document.getElementById("show-aero-curvature")?.checked&&(!animating()||!state.aeroLegendTime||performance.now()-state.aeroLegendTime>250)){
    state.aeroLegendTime=performance.now();updateViewportLegends();
  }
}

const COLOR_SCALES = WingColorScales.scales;
const CMAP = COLOR_SCALES.spectrum;
let propertyPaletteDefault = "spectrum";
function contourPaletteKey(contour) {
  if(contour?.kind==="properties"){
    propertyPaletteDefault=contour.defaultPalette||"viridis";
    return "properties";
  }
  return contour?.kind?.startsWith("sensitivity") ? "sensitivity" : "fe";
}
function selectedColorScale(scope="fe") {
  return COLOR_SCALES[WingLegends.getPalette(scope)] || CMAP;
}
function fieldColor(value,min,max,scope="fe") {return WingColorScales.valueColor(WingLegends.getPalette(scope),value,min,max);}

function cmap(t,scope="fe") {
  const scale = selectedColorScale(scope);
  const x = Math.max(0, Math.min(1, t));
  for (let i = 1; i < scale.length; i++) {
    if (x <= scale[i][0]) {
      const [t0, c0] = scale[i - 1];
      const [t1, c1] = scale[i];
      const w = (x - t0) / (t1 - t0);
      return [c0[0] + w * (c1[0] - c0[0]),
              c0[1] + w * (c1[1] - c0[1]),
              c0[2] + w * (c1[2] - c0[2])];
    }
  }
  return scale[scale.length - 1][1];
}

function contourOptions() {
  const r = state.results;
  const opts = [{ kind: "none", name: "None" }];
  if (!r || !r.matches) return opts;
  if (activeShape()) {
    // A mode shape is mass normalised, so its magnitude has no units; a static
    // or prebuckling shape is a real deflection in metres.
    const isShape = state.activeMode >= 0 && r.modeKind !== "none";
    opts.push({
      kind: "disp",
      name: "Displacement magnitude",
      unit: isShape ? "normalised" : state.diskResults ? "source length units" : "m",
    });
  }
  r.contours.forEach((c, i) => {
    opts.push({ kind: "data", idx: i, name: c.name, unit: c.unit });
  });
  const assessment=currentMaterialAssessment();
  if(assessment?.assessed)opts.push({kind:"allowable",name:"Material allowable utilization",unit:"ratio"});
  return opts;
}

/** Element values remain keyed by true REFERENCE EID, never by a shared node. */
function contourValues() {
  const c=rawContourValues();
  if(!c||c.kind==="panels"||c.kind==="reserve_factor_field")return c;
  if(c.kind==="properties"){
    const stale=state.modelDirty||resultsHavePendingDrafts(),note=c.note+(stale?" Definition changed: showing the last generated FEM.":"");
    const shape=activeShape(),caseLabel=shape?(state.importedDeck?"Imported properties":"Generated properties")+" · geometry: "+resultCaseLabel()+" · deformation ×"+eng(amplitude(),5)+(animating()?" (animated peak)":""):c.caseLabel+" · undeformed";
    if(c.categories)return{...c,note,caseLabel};
    const limitKey=JSON.stringify(["properties",c.field,c.materialRole]);
    return{...c,note,caseLabel,limitKey,...WingLegends.resolveLimits(limitKey,c.min,c.max)};
  }
  updateSensitivityVisibleRange(c);
  const limitKey=JSON.stringify(["fe",c.kind||"data",c.name,c.unit||""]);
  return {...c,limitKey,...WingLegends.resolveLimits(limitKey,c.min,c.max)};
}

function rawContourValues() {
  if(state.rfField){
    const contour=state.rfField.contour;
    if(retainReserveFactorDisplay())return contour;
    // Do not let a delayed form refresh leave stale RF colors on screen.
    return !contour.stale&&((state.modelDirty&&!reserveFactorEstimateCurrent(contour))||state.polling||state.solverStarting||resultsHavePendingDrafts())?
      unavailableReserveFactorField(contour,'Current completed results are required; the model is being edited or analyzed.'):contour;
  }
  if(state.propertyDisplay?.enabled)return state.propertyDisplay.contour();
  if(state.sensitivityMap)return state.sensitivityMap.contour;
  if(state.panelView)return state.panelView.contour;
  const opts = contourOptions();
  const opt = opts[Math.min(state.contourIdx, opts.length - 1)];
  if (!opt || opt.kind === "none") return null;
  if (opt.kind === "allowable") return currentMaterialAssessment()?.contour||null;
  if (opt.kind === "data") {
    const c = state.results.contours[opt.idx];
    if(/stress|von mises/i.test(c.name)||/^(?:GPa|MPa|kPa|Pa)$/.test(c.unit)){
      const displayed=WingResultDisplay.stressContour(c,resultDisplayFactor());
      return {...displayed,caseLabel:resultCaseLabel()+' · '+resultBasisLabel()};
    }
    return c;
  }
  const a = activeShape();
  if (!a) return null;
  const n = a.shape.length / 3;
  const v = new Float32Array(n);
  let mx = 0;
  for (let i = 0; i < n; i++) {
    const m = Math.hypot(a.shape[3 * i], a.shape[3 * i + 1], a.shape[3 * i + 2]);
    v[i] = m;
    if (m > mx) mx = m;
  }
  return { values: v, min: 0, max: mx, unit: opt.unit, name: opt.name, location: "node", caseLabel:staticResultBasisAvailable(state.results)?resultCaseLabel()+' · '+resultBasisLabel():resultCaseLabel() };
}

function elementContourValue(c, mesh, e) {
  if (c.location === "element") return c.byId ? c.byId.get(mesh.elementIds[e]) : undefined;
  // Nodal displacement is reduced only within this element, for a full,
  // constant fill. Stress/force data never take this nodal path.
  let sum = 0;
  const nodes = mesh.metadata?.feGroup?.kind==="solid" ? state.elements.get(mesh.elementIds[e])?.nodes : mesh.contourNodeMap ? mesh.contourNodeMap.slice(e*mesh.contourNodesPerElement,(e+1)*mesh.contourNodesPerElement) : mesh.nodeMap ? mesh.nodeMap.slice(e * mesh.nodesPerElement, (e + 1) * mesh.nodesPerElement) :
    state.elements.get(mesh.elementIds[e])?.nodes || mesh.sectionGeometry?.conn.slice(2*e,2*e+2);
  if (!nodes?.length) return undefined;
  for (const node of nodes) {
    if (!Number.isFinite(c.values[node])) return undefined;
    sum += c.values[node];
  }
  return sum / nodes.length;
}

function beamContourApplies(c) {
  return !!c && (c.location === "node" || c.domain === "bar" || c.domain === "all" || /^Bar\b/.test(c.name || "") ||
    !!c.byId && state.barMeshes.some(mesh => mesh.elementIds.some(id => c.byId.has(id))));
}

function contourRGB(c, value, eid) {
  if(c.kind==="reserve_factor_field")return c.colorById.get(eid)||c.categories?.find(category=>category.value===value)?.color||[.32,.36,.41];
  if(c.kind==="panels")return c.colors.get(value)||[.32,.36,.41];
  if(c.categories&&Number.isFinite(value)){
    // An ID/category is nominal: neighboring IDs must not look like nearby
    // numerical values on the current continuous field scale.
    const index=c.categories.findIndex(category=>category.value===value);
    return index>=0?WingColorScales.categoryColor(index):[.32,.36,.41];
  }
  return Number.isFinite(value) ? fieldColor(value,c.min,c.max,contourPaletteKey(c)) : [0.32,0.36,0.41];
}

function contourGradient(min, max,scope="fe") {
  return WingColorScales.gradient(WingLegends.getPalette(scope),min,max);
}

function propertyLegendCategories(c){
  if(c.kind==="reserve_factor_field"&&!c.categorical)return undefined;
  return c.categories?.map(category=>({...category,color:"#"+contourRGB(c,category.value).map(v=>Math.round(255*v).toString(16).padStart(2,"0")).join("")}));
}

function reserveFactorFieldLegend(c){
  const gradient='linear-gradient(to right, '+WingReserveFactorTableData.colorStops({min:0,max:2},c.palette).map(stop=>stop.color+' '+(stop.position*100)+'%').join(', ')+')';
  return{kind:'reserve-factor',paletteEditable:false,title:c.name,unit:c.unit,min:c.min,max:c.max,categories:propertyLegendCategories(c),caseLabel:c.caseLabel,gradient,
    formatNumber:WingReserveFactorTableData.formatRF,note:c.stale?c.note:[c.estimated?'Fixed-load estimate; rerun analysis to include redistribution':'',c.available+' / '+c.total+' elements assessed',state.rfField?.request.onlyBelowOne?'Only assessed RF < 1 shown; RF ≥ 1 and unassessed elements hidden':'Gray = unassessed; unassessed movable shells are wireframe',
      c.categorical?'Category colors identify the governing check': 'RF colors: 0–2; saturated above 2 · Yellow = RF > 1 at minimum gauge',
      !c.categorical&&Number.isFinite(c.actualMin)?'RF range (display cap 999) '+WingReserveFactorTableData.formatRF(c.actualMin)+'–'+WingReserveFactorTableData.formatRF(c.actualMax):'',
      c.report?.rows.some(row=>row.approximation)?'Includes explicit 100-term plate approximations; inspect for details':'',
      'Inspect an element for the RF, case, scope and assessment details'].filter(Boolean).join(' · ')};
}

function resultCaseLabel() {
  if (state.results?.modeKind === "frequency") return "SOL103 · Mode " + (state.results.modes[state.activeMode]?.mode || state.activeMode+1) + " · all load cases";
  const current = modelCases().find(c=>Number(c.id)===state.activeCase);
  const analysis = state.results?.variantId ? resultAnalysisLabel(state.results) + " · " : "";
  return analysis + "Case " + state.activeCase + (current?.label ? " · " + current.label : "");
}

function contourDisplayUnits(c){
  // VLM pressure has its own legend; FE stress and stress responses use MPa.
  const display=WingResultDisplay.stressUnit(c.unit);
  return{displayUnit:display.unit,displayFactor:display.factor};
}

function updateViewportLegends() {
  if (typeof WingLegends === "undefined") return;
  const entries=[], c=contourValues();
  if(c?.kind==="reserve_factor_field")entries.push(reserveFactorFieldLegend(c));
  else if (c&&c.kind!=="panels") entries.push({kind:c.kind==="properties"?"properties":"fe",paletteKey:contourPaletteKey(c),paletteEditable:!c.categories,categories:propertyLegendCategories(c),formatNumber:c.kind?.startsWith("sensitivity")?WingSensitivityResults.format:undefined,limitKey:c.limitKey,title:c.name,unit:c.unit,...contourDisplayUnits(c),min:c.min,max:c.max,caseLabel:c.caseLabel||resultCaseLabel(),
    gradient:contourGradient(c.min,c.max,contourPaletteKey(c)),note:[c.kind?.startsWith("sensitivity")?"Undeformed model · full element values":c.location==="node"?"Element mean displacement · no cross-element averaging":
      beamContourApplies(c)?"Full elements · gray = unavailable":"Full elements · gray = unavailable; beams keep group colors",
      typeof c.note==="string"?c.note:"",aeroSurfaceStyle()==="wireframe"&&aeroContourProtection()&&state.layers.get("AERO_SURFACE")?.visible?"Aero loft uses wireframe to reveal shell contours":""].filter(Boolean).join(" · ")});
  if (state.pressureDisplay) entries.push(...state.pressureDisplay.legends());
  const field=document.getElementById("vlm-field")?.value,values=state.vlm?.[field];
  if (state.layers.get("VLM_PRESSURE")?.visible && values) {
    const {min,max,limitKey}=vlmColorRange(field,values);
    const current=modelCases().find(c=>Number(c.id)===state.activeCase);
    entries.push({kind:"vlm",limitKey,title:field==="pressure"?"VLM pressure jump":"VLM Cp jump",unit:field==="pressure"?"Pa":"dimensionless",min,max,
      caseLabel:"Case "+state.activeCase+(current?.label?" · "+current.label:""),gradient:contourGradient(min,max,"vlm"),note:"Lower minus upper · prescribed pressure; lattice follows displayed shape"});
  }
  if(document.getElementById("show-aero-curvature")?.checked&&state.layers.get("AERO_SURFACE")?.visible){
    const mesh=state.layers.get("AERO_SURFACE").meshes.find(mesh=>!mesh.metadata?.aeroWireframe),field=mesh&&state.aeroDisplay?.curvature(mesh);
    if(field){const{min,max}=aeroCurvatureRange(field),deformed=!!activeShape();entries.push({kind:"aero-curvature",paletteKey:"aero-curvature",limitKey:"aero:gaussian-curvature",title:"Aerodynamic Gaussian curvature",unit:"m⁻²",min,max,
      caseLabel:deformed?resultCaseLabel()+" · deformation ×"+eng(amplitude(),5)+(animating()?" (animated)":""):"Undeformed aerodynamic surface",
      gradient:contourGradient(min,max,"aero-curvature"),note:"Discrete angle defect / dual area · "+field.available+" valid vertices · gray = open or sharp edge / degenerate geometry. Curvature follows displayed magnification; use real scale for physical values."});}
  }
  WingLegends.render(document.getElementById("viewport-legends"),entries);
}

function applyContour() {
  const c = contourValues();
  if (c && state.fuelIsolation) {
    const previous = state.fuelIsolation;
    state.fuelIsolation = null;
    for (const [name, visible] of previous) setLayerVisible(name, visible);
    syncFuelControls();
  }
  const legend = document.getElementById(c?.kind==="properties"?"property-legend":"contour-legend");
  WingLegends.render(document.getElementById(c?.kind==="properties"?"contour-legend":"property-legend"),[]);
  const barContour = beamContourApplies(c);
  for (const mesh of state.barMeshes) {
    const base = color3(mesh.baseColorHex);
    const stride = mesh.sectionGeometry ? mesh.sectionGeometry.verticesPerElement : 2;
    const colors = new Float32Array(mesh.elementIds.length * stride * 4);
    mesh.elementIds.forEach((id, index) => {
      const value = barContour ? elementContourValue(c, mesh, index) : undefined;
      const rgb = barContour ? contourRGB(c,value,id) : [base.r, base.g, base.b];
      for (let vertex = 0; vertex < stride; vertex++) colors.set([...rgb, 1], 4 * stride * index + 4 * vertex);
    });
    mesh.updateVerticesData(BABYLON.VertexBuffer.ColorKind, colors);
    if (mesh.sectionGeometry) {
      setSurfaceLighting(mesh.material, BABYLON.Color3.White());
    }
  }
  for (const mesh of state.shellMeshes) {
    const nv = mesh.getTotalVertices();
    const colors = new Float32Array(nv * 4);
    if (!c) {
      colors.fill(1);
      setSurfaceLighting(mesh.material, color3(mesh.baseColorHex));
      if(mesh.fallbackElements?.some(Boolean)) {
        const base=color3(mesh.baseColorHex);
        for(let e=0;e<mesh.fallbackElements.length;e++) {
          const rgb=mesh.fallbackElements[e] ? [1,.08,.12] : [base.r,base.g,base.b];
          for(let k=0;k<mesh.nodesPerElement;k++) colors.set([...rgb,1],4*(e*mesh.nodesPerElement+k));
        }
        setSurfaceLighting(mesh.material, BABYLON.Color3.White());
      }
    } else {
      for (let e = 0; e < nv / mesh.nodesPerElement; e++) {
        const value = elementContourValue(c, mesh, e);
        const rgb = contourRGB(c,value,mesh.elementIds[e]);
        for (let k = 0; k < mesh.nodesPerElement; k++) {
          const i = e * mesh.nodesPerElement + k;
          colors[4 * i] = rgb[0]; colors[4 * i + 1] = rgb[1];
          colors[4 * i + 2] = rgb[2]; colors[4 * i + 3] = 1;
        }
      }
      setSurfaceLighting(mesh.material, BABYLON.Color3.White());
    }
    mesh.setVerticesData(BABYLON.VertexBuffer.ColorKind, colors, true);
  }

  applyAeroOverlayStyles();
  syncFuelResultOverlay(c);
  syncReserveFactorVisibility();
  if (!c||c.kind==="panels") {
    legend.className = "empty";
    WingLegends.render(legend,[]);
    updateViewportLegends();
    return;
  }
  legend.className = "";
  if(c.kind==="reserve_factor_field")WingLegends.render(legend,[reserveFactorFieldLegend(c)]);
  else WingLegends.render(legend,[{kind:c.kind==="properties"?"properties":"fe",paletteKey:contourPaletteKey(c),paletteEditable:!c.categories,categories:propertyLegendCategories(c),formatNumber:c.kind?.startsWith("sensitivity")?WingSensitivityResults.format:undefined,limitKey:c.limitKey,title:c.name,unit:c.unit,...contourDisplayUnits(c),min:c.min,max:c.max,caseLabel:c.caseLabel||resultCaseLabel(),gradient:contourGradient(c.min,c.max,contourPaletteKey(c)),
    note:["Full elements · no averaging across elements",c.location==="node"?"Element mean displacement":"Gray = unavailable",barContour?"Bar contour replaces stringer/cap colors.":"No applicable beam values; beams retain group colors.",typeof c.note==="string"?c.note:""].filter(Boolean).join(" · ")}]);
  updateViewportLegends();
  // Repainting a field must never start a second RF assessment through Inspect.
  if (state.selectedElement !== null) showElement(state.selectedElement);
  if (state.selectedNode !== null) showNode(state.selectedNode);
}

function resultModelParams() {
  return state.results && state.results.modelParams || state.data && state.data.model_params || state.values;
}

/** Use the solved model snapshot, not a possibly edited parameter form. */
function loadFactorApplied() {
  if(state.importedDeck)return 1; // Native eigenvalues multiply the deck preload.
  const v = parseFloat(resultModelParams()["loads.load_factor"]);
  return Number.isFinite(v) ? v : 1;
}

function bucklingLoadLabel(multiplier) {
  const value=WingResultDisplay.buckling(multiplier,loadFactorApplied(),!!state.importedDeck);
  return eng(value.factor,3)+" × "+value.basis;
}

function selectMode(i) {
  clearReserveFactorField({preserveIntent:internalReserveFactorRestore()});
  clearSensitivityMap();
  const r = state.results;
  if (!r) return;
  if (i >= r.modes.length) i = r.modes.length - 1;
  if (i < 0 && !r.static) i = 0;
  const previous=contourOptions()[state.contourIdx];
  state.activeMode = i;
  r.contours=[...(r.baseContours||r.contours),...(i>=0?r.modes[i]?.energyContours||[]:r.preloadEnergyContours||[])];
  if(r.preloadEnergyContours?.length||r.modes.some(mode=>mode.energyContours?.length)||readMaterialAllowables().length){
    const options=contourOptions(),selector=document.getElementById("contour-select");selector.replaceChildren();
    options.forEach((option,index)=>{const item=document.createElement("option");item.value=String(index);item.textContent=option.name;selector.append(item);});
    const selected=options.findIndex(option=>option.kind===previous?.kind&&option.name===previous?.name);
    state.contourIdx=selected>=0?selected:Math.min(state.contourIdx,options.length-1);selector.value=String(state.contourIdx);
  }
  updateScaleText();
  syncMaterialAssessmentNote();
  rebuildSupportForces();
  state.phase = Math.PI / 2;        // start at the peak, not at zero
  for (const el of document.querySelectorAll(".mode")) {
    el.classList.remove("active");
  }
  const row = document.getElementById("mode-" + i);
  if (row) row.classList.add("active");
  applyContour();
  applyDeformation();
  if (i < 0) {
    log("prebuckling static shape, peak " + eng(r.static.maxDisp, 4) + (state.diskResults?" source length units":" m"));
  } else if (r.modes[i]) {
    const m = r.modes[i];
    log(r.modeKind === "buckling"
        ? "buckling root " + m.mode + " at load factor " + eng(m.loadFactor, 5) +
          " (" + bucklingLoadLabel(m.loadFactor) + ")"
        : "mode " + m.mode + " at " + eng(m.freq, 5) + " Hz");
  }
}

function stepMode(delta) {
  const r = state.results;
  if (!r || !r.modes.length) return;
  const lo = r.static ? -1 : 0;
  selectMode(Math.max(lo, Math.min(state.activeMode + delta, r.modes.length - 1)));
}

function showResults() {
  clearReserveFactorField({preserveIntent:internalReserveFactorRestore()});
  clearSensitivityMap();
  const r = state.results;
  const card = document.getElementById("results-card");
  card.hidden = false;
  syncAnalysisControls();
  refreshAppliedLoadLayers();
  rebuildSupportForces();
  buildLayerPanel();

  syncResultBasis();renderResultSummary();

  const haveShape = r.available !== false && r.matches && (r.modes.length > 0 || r.static);
  document.getElementById("max-displacement-control").hidden = !hasStaticDisplacement(r);
  document.getElementById("result-controls").hidden = !haveShape;
  document.getElementById("mode-list-wrap").hidden = r.modes.length === 0;
  let compactHost=document.getElementById("buckling-compact-results");
  if(!compactHost){compactHost=document.createElement("div");compactHost.id="buckling-compact-results";document.getElementById("results-summary").after(compactHost);}
  if(typeof WingBucklingOutputs!=="undefined")WingBucklingOutputs.render(compactHost,r,{format:value=>eng(value,6),assessmentPolicy:readAssessmentPolicy()});

  if (r.modes.length) {
    const buckling = r.modeKind === "buckling";
    const modeTitle=document.getElementById("mode-list-title");
    modeTitle.textContent=buckling?"Buckling roots ⓘ":"Modes";
    modeTitle.title=buckling?WingResultDisplay.bucklingHelp():"Natural frequencies and normalized vibration mode shapes.";
    modeTitle.tabIndex=0;
    const host = document.getElementById("mode-list");
    host.innerHTML = "";

    // A buckling run also carries its prebuckling static shape; offer it as
    // the first row so both can be looked at.
    if (r.static) {
      const row = document.createElement("div");
      row.className = "mode";
      row.id = "mode--1";
      row.onclick = () => selectMode(-1);
      row.innerHTML = '<span class="n">0</span><span>Static preload</span>' +
        '<span class="meff">' + eng(r.static.maxDisp, 3) + (state.diskResults?" source units":" m")+"</span>";
      row.title = state.importedDeck ? "Prebuckling deflection under the original deck preload" : "Prebuckling deflection under the combined case preload, including inertial loads";
      host.appendChild(row);
    }

    r.modes.forEach((m, i) => {
      const row = document.createElement("div");
      row.className = "mode";
      row.id = "mode-" + i;
      row.onclick = () => selectMode(i);
      const value = buckling ? "&lambda; = " + eng(m.loadFactor, 5)
                             : eng(m.freq, 5) + " Hz";
      const right = buckling ? bucklingLoadLabel(m.loadFactor)
                             : "Mz " + eng(m.meffZ, 3);
      row.innerHTML = '<span class="n">' + m.mode + "</span>" +
        "<span>" + value + "</span>" +
        '<span class="meff">' + right + "</span>";
      row.title = buckling
        ? "Buckling root " + m.mode + "\nλ = "+eng(m.loadFactor,6)+"; case load multiplier = "+eng(loadFactorApplied(),6)+"\n"+
          WingResultDisplay.buckling(m.loadFactor,loadFactorApplied(),!!state.importedDeck).explanation
        : "mode " + m.mode + "\neigenvalue " + eng(m.eigenvalue, 6) +
          "\nmodal effective mass  x " + eng(m.meffX, 4) +
          "  y " + eng(m.meffY, 4) + "  z " + eng(m.meffZ, 4);
      if(buckling){
        const peak=r.matches?WingResultDisplay.peakProperties(m.shape,state.nodeIds,state.elements):{nodes:[]},description=r.matches?WingResultDisplay.peakDescription(peak):"Maximum GRID properties unavailable: result mesh does not match";
        const detail=document.createElement('span');detail.className='mode-peak';detail.textContent=description;row.appendChild(detail);
        row.title+='\n'+description+'\nPIDs belong to elements directly incident to each maximum-translation GRID. Ties use a relative tolerance of 1e-6. Mode amplitude is normalized.';
      }
      host.appendChild(row);
    });
  }

  if (!haveShape) {
    state.activeMode = -1; state.contourIdx = 0;
    applyContour(); restoreBaseline(); syncResultOverlays();
    if(r.compactBuckling)log(r.message||"Compact buckling results loaded; mode vectors were intentionally omitted.","good");
    else if (r.available !== false) log("the results do not match the displayed mesh, so no deformed shape is drawn", "warn");
    return;
  }

  // Choose the active shape before listing the contours, because the
  // displacement contour only exists once there is a shape to measure.
  state.activeMode = r.modes.length ? 0 : -1;
  state.phase = Math.PI / 2;
  document.getElementById("animate").checked = r.modes.length > 0;

  const sel = document.getElementById("contour-select");
  const opts = contourOptions();
  sel.innerHTML = "";
  opts.forEach((o, i) => {
    const el = document.createElement("option");
    el.value = String(i);
    el.textContent = o.name;
    sel.appendChild(el);
  });
  // Static runs open on von Mises when it is there, modes on displacement.
  const vmIdx = opts.findIndex((o) => o.kind === "data");
  state.contourIdx = (r.analysis.startsWith("SOL101") && vmIdx > 0) ? vmIdx : 1;
  state.contourIdx = Math.min(state.contourIdx, opts.length - 1);
  const preferred=state.contourPreference;
  const preferredIndex=preferred ? opts.findIndex(option=>option.kind===preferred.kind&&option.name===preferred.name) : -1;
  if(preferredIndex>=0)state.contourIdx=preferredIndex;
  if(!preferred)state.contourPreference={kind:opts[state.contourIdx].kind,name:opts[state.contourIdx].name};
  sel.value = String(state.contourIdx);

  if (r.modes.length) {
    selectMode(0);
  } else {
    rebuildSupportForces();
    applyContour();
    applyDeformation();
  }
  updateScaleText();
  syncMaterialAssessmentNote();
  syncResultOverlays();
}

function beginAnalysisResults(kind,{source}={}) {
  const intent=source==='jfem'?rememberReserveFactorField({analysisEpoch:state.analysisEpoch+1,waitForAnalysis:true}):null;
  if(!intent)state.rfFieldIntent=null;
  state.analysisEpoch++;
  state.rfAssessmentRequest=null;state.rfAssessedStamp=null;
  const reason='Starting '+kind+'. Current results will appear when this analysis provides them.';
  state.rfSectionGeneration=(state.rfSectionGeneration||0)+1;
  if(state.rfSectionActivity)activity()?.end(state.rfSectionActivity);state.rfSectionActivity=null;
  state.rfSectionUpdate=null;state.rfSizingPending=false;
  state.rfInspectionCache=null;
  state.stressReport?.clearResults({reason});
  clearResults({preserveRFIntent:!!intent});
  state.rfPropertyEditor?.clearAssessment?.(reason);
  state.rfQuickEdit?.clearResults({reason});
  state.sensitivityResult=null;state.sensitivityMeta=null;
  state.sensitivity?.clearResults();state.sensitivityTables?.refresh();refreshSensitivityMapCard();
  if(source!=='rf')state.rfSensitivity?.clearResults({reason});
  if(source!=='optimization')state.optimization?.clearResults();
  if(source!=='aerodynamics')state.aerodynamicStudy?.clearResults();
  const downloadedLog=document.getElementById('log-download');if(downloadedLog)downloadedLog.hidden=true;
  log(reason,'preparation');
  return state.analysisEpoch;
}

function clearResults({preserveRFIntent=false}={}) {
  clearReserveFactorField({preserveIntent:preserveRFIntent});
  clearSensitivityMap();
  disposeComparisonOverlay();
  state.results = null;
  state.resultCases = null;
  state.studyCheckpointCache=null;
  state.resultsLoadCaseIndependent=false;
  refreshAppliedLoadLayers();
  rebuildSupportForces();
  buildLayerPanel();
  state.activeMode = -1;
  state.contourIdx = 0;
  document.getElementById("results-card").hidden = true;
  document.getElementById("report-text").textContent = "";
  applyContour();
  restoreBaseline();
  syncResultOverlays();
  syncAnalysisControls();
  if (state.selectedElement !== null) showElement(state.selectedElement);
  if (state.selectedNode !== null) showNode(state.selectedNode);
  badge("");
  if (!state.polling) { const clock = document.getElementById("load-clock"); if (clock) clock.hidden = true; }
}

function updateScaleText() {
  const f = scaleFactor();
  const physical = state.realScale && state.activeMode < 0;
  document.getElementById("deform-scale-txt").textContent =
    physical ? "1:1" : (f >= 10 ? f.toFixed(0) : f.toFixed(f < 1 ? 2 : 1)) + "×";
  const realButton = document.getElementById("btn-real-scale");
  if (realButton) {
    realButton.setAttribute("aria-pressed", String(physical));
    realButton.disabled = !activeShape() || state.activeMode >= 0;
    realButton.title = state.activeMode >= 0 ? "Eigenmodes are normalized shapes without a physical displacement scale." : "Actual static translations and rotations; magnification exactly one.";
  }
  const note = document.getElementById("comparison-scale");
  if (note) note.textContent = activeShape() ?
    "Physical magnification: ×" + eng(amplitude(), 5) + (Array.from(currentResultVariants().values()).filter(r=>r.static&&!r.modes.length).length>1 ? ". Both static analyses use this same scale." : ".") : "";
  if(state.propertyDisplay?.enabled)applyContour();
}

function setRealScale(on) {
  if (on && (!activeShape() || state.activeMode >= 0)) return;
  state.realScale = on;
  if (on) { document.getElementById("animate").checked = false; state.phase = Math.PI / 2; }
  updateScaleText(); applyDeformation();
}

/* --- statistics panel ---------------------------------------------------- */

function totalElements(data) {
  let n = 0;
  for (const g of data.groups) n += g.count;
  return n + data.rbe3.count;
}

function showStats(data, bytes, seconds) {
  updateMeshQualityReview(data);
  state.lastTransfer = { bytes, seconds };
  const fuelHost = document.getElementById("fuel-volume-summary");
  if (fuelHost) {
    const fuel = data.fuel;
    fuelHost.textContent = fuel?.enabled ? "Ribs " + fuel.start_rib + " to " + fuel.end_rib + ": " + eng(fuel.volume_m3, 6) +
      " m³ (" + eng(fuel.volume_litres, 6) + " L), usable half lifting-surface capacity. Fill efficiency "+eng(fuel.fill_efficiency??1,4)+"; gross envelope "+eng(fuel.gross_volume_m3??fuel.volume_m3,6)+" m³."+(fuel.active_bay_count!==undefined ? " "+fuel.active_bay_count+" wet bays; "+(fuel.excluded_bays?.length||0)+" dry/vent bays excluded." : "")+" See Summary for the volume basis." :
      "Enable the tank to compute its capacity when the mesh updates.";
  }
  const host = document.getElementById("stats");
  const rows = [];
  rows.push(['<td class="section" colspan="2">Geometry and mesh</td>']);
  for (const [k, v] of data.info) {
    rows.push(["<td>" + esc(k) + "</td><td>" + esc(reportValue(v)) + "</td>"]);
  }
  if (activeLoads() && activeLoads().summary && !state.importedDeck) {
    const loads = activeLoads().summary;
    rows.push(['<td class="section" colspan="2">Aerodynamic loads</td>']);
    for (const [label, key, unit] of [["Method", "method", ""], ["Lift", "lift_N", " N"], ["Angle of attack", "alpha_deg", " deg"],
      ["Lift coefficient", "CL", ""], ["Induced drag coefficient", "CDi", ""], ["Dynamic pressure", "q_Pa", " Pa"]]) {
      if (loads[key] === undefined) continue;
      const value = typeof loads[key] === "number" ? eng(loads[key], 4) : String(loads[key]);
      rows.push(["<td>" + label + "</td><td>" + esc(value + unit) + "</td>"]);
    }
  }
  if(data.mesh_quality?.warning_element_count) {
    rows.push(['<td class="section" colspan="2">Element shape</td>']);
    rows.push(['<td>Quality warnings</td><td>'+data.mesh_quality.warning_element_count+' elements in '+data.mesh_quality.warning_region_count+' regions. Use Review mesh in the top bar for corrective actions.</td>']);
  }
  rows.push(['<td class="section" colspan="2">Congruency checks</td>']);
  for (const [name, detail, ok] of data.checks) {
    const cls = ok ? "check-ok" : "check-bad";
    rows.push(['<td class="' + cls + '">' + (ok ? "✓ " : "✗ ") +
               esc(name) + '</td><td class="' + cls + '">' +
               esc(reportValue(detail)) + "</td>"]);
  }
  rows.push(['<td class="section" colspan="2">Transfer</td>']);
  rows.push(["<td>MsgPack payload</td><td>" +
             (bytes / 1024).toFixed(1) + " kB</td>"]);
  if (data.generate_seconds !== undefined) {
    rows.push(["<td>Julia generation</td><td>" +
               eng(data.generate_seconds,6) + " s</td>"]);
  }
  rows.push(["<td>Round trip</td><td>" + seconds.toFixed(2) + " s</td>"]);

  host.innerHTML = "<table>" +
    rows.map((r) => "<tr>" + r[0] + "</tr>").join("") + "</table>";
}

function esc(s) {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

/* --- camera -------------------------------------------------------------- */

function modelCentre() {
  const bb = state.geometryPreview?.bbox || (state.data?WingImportedRender.bounds(state.data,!!state.layers.get("NODES")?.visible):state.bbox);
  if (!bb) return { target: BABYLON.Vector3.Zero(), diag: 10 };
  // Centre in Babylon axes, remembering the permutation.
  const cx = 0.5 * (bb.min[1] + bb.max[1]);
  const cy = 0.5 * (bb.min[2] + bb.max[2]);
  const cz = 0.5 * (bb.min[0] + bb.max[0]);
  const diag = Math.hypot(bb.max[0] - bb.min[0],
                          bb.max[1] - bb.min[1],
                          bb.max[2] - bb.min[2]) || 10;
  return { target: new BABYLON.Vector3(cx, cy, cz), diag: diag };
}

function syncCameraClipping() {
  const camera = state.camera, preview = state.geometryPreview?.bbox, model = state.data ? state.bbox : null;
  // The live loft exists before FEM bounds, and can move beyond a retained FEM.
  // Keep the whole visible geometry/model union inside the depth range.
  const bb = preview ? {min:preview.min.map((v,i)=>Math.min(v,model?.min[i]??v)),max:preview.max.map((v,i)=>Math.max(v,model?.max[i]??v))} : model;
  const diag = bb ? Math.hypot(...bb.max.map((v,i)=>v-bb.min[i])) || state.diag : state.diag;
  if (!camera || !(diag > 0)) return;
  // Fixed metre-sized clip planes destroy depth precision for imported decks
  // expressed in millimetres. Scale with the model and reduce near distance
  // during a close zoom; neither FE coordinates nor source units are changed.
  const radius = Math.max(camera.radius || diag, diag * 1e-8);
  const near = Math.max(diag * 1e-8, Math.min(diag * .001, radius * .01));
  const offset = bb ? Math.hypot(camera.target.x-(bb.min[1]+bb.max[1])/2,camera.target.y-(bb.min[2]+bb.max[2])/2,camera.target.z-(bb.min[0]+bb.max[0])/2) : 0;
  const far = Math.max(diag * 10, radius + offset + diag * 3);
  if (camera.minZ !== near) camera.minZ = near;
  if (camera.maxZ !== far) camera.maxZ = far;
  const canvas=document.getElementById("render"),height=Math.max(1,canvas?.clientHeight||state.engine.getRenderHeight());
  let worldHeight=camera.mode===BABYLON.Camera.ORTHOGRAPHIC_CAMERA?Math.abs(camera.orthoTop-camera.orthoBottom):2*radius*Math.tan(camera.fov/2);
  if(camera.mode!==BABYLON.Camera.ORTHOGRAPHIC_CAMERA&&camera.fovMode===BABYLON.Camera.FOVMODE_HORIZONTAL_FIXED)worldHeight/=Math.max(.01,(canvas?.clientWidth||state.engine.getRenderWidth())/height);
  // ArcRotate accumulates pan in world units, including its inertial tail.
  // Target approximately 0.65 screen pixels per pointer pixel at every scale.
  if(Number.isFinite(worldHeight)&&worldHeight>0)camera.panningSensibility=height/(worldHeight*.65*1.5*Math.max(.001,1-camera.panningInertia));
  camera.lowerRadiusLimit=Math.max(diag*1e-6,1e-10);
}

function fitView() {
  const { target, diag } = modelCentre();
  const camera = state.camera;
  const engine = state.engine;
  const canvas = document.getElementById("render");
  const canvasRect = canvas.getBoundingClientRect ? canvas.getBoundingClientRect() : null;
  const width = canvasRect && canvasRect.width || engine.getRenderWidth();
  const height = canvasRect && canvasRect.height || engine.getRenderHeight();
  const aspect = width / Math.max(height, 1);
  let vertical = camera.fov / 2;
  let horizontal = Math.atan(Math.tan(vertical) * aspect);
  if (camera.fovMode === BABYLON.Camera.FOVMODE_HORIZONTAL_FIXED) {
    horizontal = camera.fov / 2;
    vertical = Math.atan(Math.tan(horizontal) / aspect);
  }
  // Tabs and the control pane are outside the canvas. Its measured dimensions
  // already account for them; reserving their width again would shrink the fit.
  const angle = Math.max(0.02, Math.min(horizontal, vertical));
  // Fit a sphere enclosing the entire bbox. This is valid at every orbit
  // angle and respects both camera FOV conventions and viewport aspect.
  const radius = 0.56 * diag / Math.sin(angle);
  camera.setTarget(target,false,true,true);
  camera.radius = radius;
  camera.upperRadiusLimit = Math.max(12 * diag, radius * 2);
  syncCameraClipping();
  state.viewportTools?.fit();
}

function setView(alpha, beta) {
  for (const key of ["inertialAlphaOffset","inertialBetaOffset","inertialRadiusOffset","inertialPanningX","inertialPanningY"]) state.camera[key] = 0;
  fitView();
  state.camera.alpha = alpha;
  state.camera.beta = beta;
  markStudyViewModified();
}

function syncRibDatums(data = state.data) {
  const sizeInput = document.getElementById("rib-datum-size"), note = document.getElementById("rib-datum-status");
  const side = Number(sizeInput.value), valid = sizeInput.value.trim() !== "" && Number.isFinite(side) && side > 0;
  sizeInput.setAttribute("aria-invalid",String(!valid));
  if (!valid) { if(note)note.textContent="Enter a positive square side length in metres."; state.ribDatums?.setVisible(false); return; }
  if (!state.scene || !data || typeof WingRibDatums === "undefined") return;
  if (!state.ribDatums) state.ribDatums=WingRibDatums.create({scene:state.scene});
  const datumData=state.ribBayFilter?.active?{...data,annotations:{...data.annotations,ribs:(data.annotations?.ribs||[]).filter(r=>state.ribBayFilter.includesRib(r.index))}}:data;
  state.ribDatums.update(datumData,side);
  state.ribDatums.setVisible(document.getElementById("show-rib-datums").checked);
  state.geometryDisplay?.apply();
  const count=(data.annotations?.ribs || []).filter(rib=>rib.datum_origin).length;
  if(note)note.textContent=count ? count+" undeformed rib datums. Orange: master ribs; blue: secondary ribs. Side length in metres." : "Create FEM with the updated generator to locate the rib datum planes.";
}

document.getElementById("btn-fit").onclick = fitView;
document.getElementById("btn-iso").onclick =
  () => setView(-Math.PI / 4, Math.acos(1 / Math.sqrt(3)));
document.getElementById("btn-front").onclick =
  () => setView(-Math.PI / 2, Math.PI / 2);   // looking aft along global +X
document.getElementById("btn-top").onclick =
  () => setView(Math.PI / 2, 0.001);          // global +X points down in the right-handed scene

/* --- display controls and picking --------------------------------------- */

function groupIds(group) {
  return group.eids ? asI32(group.eids) : Int32Array.from({ length: group.count }, (_, i) => group.eid_first + i);
}

function modelCases() {
  return state.data && state.data.load_cases && state.data.load_cases.length
    ? state.data.load_cases : [{ id: 1, label: "Load case 1", loads: state.data && state.data.loads }];
}

function activeLoads() {
  const selected = modelCases().find((c) => Number(c.id) === state.activeCase);
  return selected && selected.loads || null;
}

function refreshSupportLayer(data=state.data,positions=currentPositions()) {
  if(!data?.spc||!state.scene)return;
  const previous=state.layers.get('SPC'),visible=previous?.visible??true;
  const selected=data.imported_deck&&WingImportedCases.supports(data,state.activeCase);
  // All support consumers (node inspection, reactions, export) use the same
  // active mask; individual subcase masks remain immutable in load_cases.
  if(selected)data.spc=selected;
  state.supportGlyphs?.dispose();state.supportGlyphs=null;
  state.constraintFallbackGlow?.dispose();state.constraintFallbackGlow=null;
  for(const mesh of previous?.meshes||[])if(!mesh.isDisposed())mesh.dispose(false,true);
  const nodes=Array.from(asI32(data.spc.nodes));let meshes;
  if(typeof WingSupportGlyphs!=='undefined'&&!state.diskResults){
    state.supportGlyphs=WingSupportGlyphs.create({scene:state.scene,positions,data,radius:constraintMarkerRadius()});
    state.supportGlyphs.setGlow(document.getElementById('show-constraint-glow')?.checked);
    meshes=state.supportGlyphs.meshes;for(const mesh of meshes)mesh.parent=state.root;
  }else {
    meshes=markerMesh('SPC',positions,nodes,EXTRA_STYLE.SPC.color,Math.max(constraintMarkerRadius(),state.diag*1e-8));
    if(typeof WingSupportGlyphs!=='undefined')state.constraintFallbackGlow=WingSupportGlyphs.glowController({scene:state.scene,meshes:meshes||[]});
    state.constraintFallbackGlow?.setEnabled(document.getElementById('show-constraint-glow')?.checked);
  }
  addLayer('SPC',EXTRA_STYLE.SPC.label,EXTRA_STYLE.SPC.color,nodes.length+' nodes'+(state.supportGlyphs?' · '+state.supportGlyphs.counts.total+' DOFs':''),meshes||[]);
  setLayerVisible('SPC',visible);
}

// Contours and force glyphs describe the selected physical solution. The VLM
// geometry follows its displayed shape; pressure coefficients and load plots
// remain the prescribed aerodynamic solution (no aeroelastic recalculation).
function appliedResultLoads() {
  const source = activeLoads(), result = state.results;
  const loads=source?{...source,stations:WingGeometryExport.loadStations(source)}:null;
  if (!loads || state.sensitivityMap || !result?.matches || result.available === false || !result.static) return loads;
  const scale = Number.isFinite(result.loadScale) ? result.loadScale : 1;
  const actual = new Map((result.followerLoading?.forces || []).map(row => [Number(row.grid_id), row]));
  const stations=(loads.stations||[]).slice(),imported=loads.method==="imported";
  const finiteVector=v=>v?.length===3&&v.every(Number.isFinite);
  if(imported&&actual.size){
    // Exactly cancelling source contributions can have no undeformed glyph.
    // Keep those nodes: their follower correction need not remain zero.
    const present=new Set(stations.filter(s=>!s.routed_moment).map(s=>Number(state.nodeIds[s.node_index])));
    const missing=new Set([...actual.keys()].filter(gid=>!present.has(gid)));
    for(let i=0;missing.size&&i<state.nodeIds.length;i++)if(missing.delete(Number(state.nodeIds[i])))
      stations.push({node_index:i,gid:Number(state.nodeIds[i]),target_kind:"imported_grid",source:"imported loads",routed_force:true,force:[0,0,0],moment:[0,0,0]});
  }
  return {...loads, stations:stations.map(station => {
    const row=actual.get(Number(state.nodeIds[station.node_index]));
    let force=station.source === "aerodynamic" && station.follower_forces !== false ? row?.force_basic : null;
    // Imported equivalent nodal loads also contain fixed pressures, body loads
    // and unmarked FORCE cards. Replace only the follower contribution.
    if(imported&&!station.routed_moment&&finiteVector(row?.force_basic)&&finiteVector(row?.reference_force_basic))
      force=station.force.map((v,i)=>v*scale+row.force_basic[i]-row.reference_force_basic[i]);
    return {...station, force:force?.length === 3 && force.every(Number.isFinite) ? force : station.force.map(v => v*scale),
      moment:(station.moment || [0,0,0]).map(v => v*scale),
      source_forces_N:station.source_forces_N?Object.fromEntries(Object.entries(station.source_forces_N).map(([key,vector])=>[key,force?.length===3&&key==="aerodynamic"?force:vector.map(v=>v*scale)])):undefined,
      source_moments_Nm:station.source_moments_Nm?Object.fromEntries(Object.entries(station.source_moments_Nm).map(([key,vector])=>[key,vector.map(v=>v*scale)])):undefined};
  })};
}

function refreshAppliedLoadLayers() {
  if (!state.scene || !state.baseline) return;
  for (const name of ["AERO_LOADS", "AERO_MOMENTS"]) {
    const layer = state.layers.get(name);
    if (!layer) continue;
    state.loadLayerVisibility.set(name, layer.visible);
    const removed = new Set(layer.meshes);
    state.deformable = state.deformable.filter(d => !removed.has(d.mesh));
    layer.meshes.forEach(mesh => mesh.dispose(false,true));
    state.layers.delete(name);
  }
  const loads = appliedResultLoads();
  const attachmentLoads = WingGeometryExport.loadsByNode(loads?.stations);
  for (const element of state.elements.values()) {
    if (element.group.kind !== "rbe3") continue;
    const properties = element.group.properties;
    if(element.group.name==="FUEL_RBE3") {
      const bay=modelCases().find(c=>Number(c.id)===state.activeCase)?.fuel?.bays?.find(b=>Number(b.rbe3_eid)===element.id);
      if(bay)Object.assign(properties,{fuel_mass_kg:bay.mass_kg,fuel_volume_m3:bay.filled_volume_m3,center_of_gravity_m:bay.center_of_gravity_m,inertia_kg_m2:bay.inertia_kg_m2,conm2_eid:bay.conm2_eid});
    }
    delete properties.applied_force_N; delete properties.applied_moment_Nm; delete properties.applied_load_basis;
    delete properties.source_moments_Nm; delete properties.source_forces_N; delete properties.moment_routing_note;
    const station = attachmentLoads.get(Number(element.nodes[0]));
    if (station) {
      properties.applied_force_N = station.force; properties.applied_moment_Nm = station.moment;
      if(station.source_forces_N)properties.source_forces_N=station.source_forces_N;
      if(station.source_moments_Nm)properties.source_moments_Nm=station.source_moments_Nm;
      if(loads.moment_routing_note)properties.moment_routing_note=loads.moment_routing_note;
      properties.applied_load_basis = !state.sensitivityMap && state.results?.matches && state.results.available !== false && state.results.static
        ? resultAnalysisLabel(state.results) + (state.results.followerLoading?.enabled ? " · actual follower force; fixed global moment" : " · fixed global loads") : "Prescribed undeformed loads";
    }
  }
  addAeroLoads(loads); addAeroMoments(loads);
  for (const name of ["AERO_LOADS", "AERO_MOMENTS"])
    if (state.loadLayerVisibility.has(name)) setLayerVisible(name, state.loadLayerVisibility.get(name));
  updateVlmPose(currentPositions(), activeShape()?.rotation,
    activeShape() ? amplitude() * (animating() ? Math.sin(state.phase) : 1) : 0);
}

function readAuthoredGeometry(){
      if(state.importedDeck||state.diskResults)throw Error('Open a generated wing Study to define aerodynamic geometry. Imported FE decks do not define a wing loft.');
      const keys=state.schema.filter(s=>/^(planform|airfoil|loft)\./.test(s.key)||s.key==='movable_surfaces.items').map(s=>s.key);
      const values=readEditorParams(keys);
      // Point editors also return their reference context. Only their own
      // tables may override the live form; cached context would otherwise
      // replace current loft interpolation, thickness or twist inputs.
      for(const [editor,ownedKeys] of [[state.planformEditor,['planform.leading_edge_points','planform.trailing_edge_points']],
          [state.airfoilEditor,['airfoil.stations']],[state.loftEditor,['loft.thickness_stations','loft.twist_stations','loft.vertical_shift_stations']],
          [state.movableEditor,['movable_surfaces.items']]]){
        const draft=editor?.readDrafts?.();if(draft&&typeof draft==='object'&&!Array.isArray(draft))for(const key of ownedKeys)if(Object.hasOwn(draft,key))values[key]=draft[key];
      }
      const selected=Object.fromEntries(keys.filter(k=>values[k]!==undefined).map(k=>[k,values[k]]));
      return selected;

}
function ensureGeometryPreview(){
  if(state.geometryPreview||typeof WingGeometryPreview==='undefined'||!state.scene||!state.schema?.length)return;
  state.geometryPreview=WingGeometryPreview.create({state,
    read:()=>state.importedDeck||state.diskResults?null:readAuthoredGeometry(),
    request:async params=>{const response=await postParams('/api/geometry_preview',params);if(!response.ok)throw Error(await readError(response));return decodePayload(await response.arrayBuffer());},
    onStatus:text=>{const label=document.getElementById('geometry-preview-status');if(label){label.textContent=text;label.title=text;label.hidden=!text;}},
    onFirst:()=>{if(state.geometryPreviewFitOnLoad)fitView();},
    restore:()=>{if(state.scene)applyAeroOverlayStyles();}
  });
}

function installAerodynamicStudy(){
  if(state.aerodynamicStudy||typeof WingAerodynamicStudy==='undefined')return;
  const host=document.getElementById('aerodynamic-study');if(!host||!state.schema?.length)return;
  state.aerodynamicStudy=WingAerodynamicStudy.install(host,{
    readGeometry:()=>{
      const values=readAuthoredGeometry();
      const engines=state.enginesEditor?.readDrafts?.()?.['engines.items']??readEditorParams(['engines.items'])['engines.items']??[];
      const tubes=WingEngines.aerodynamicGeometry(engines);
      if(tubes.length)values['engines.items']=tubes;
      return values;
    },
    readFlight:()=>effectiveCase(state.loadCases?.find(c=>Number(c.id)===Number(state.editingCase))||null),
    onChange:markStudyViewModified,
    onDefinitionChange:markStudyModified,
    onAnalysisStart:()=>beginAnalysisResults('aerodynamic analysis',{source:'aerodynamics'}),
    onResultChanged:(selected,metadata)=>{
      if(!state.aeroWakeOverlay&&state.scene&&typeof WingAeroWakeOverlay!=="undefined")state.aeroWakeOverlay=WingAeroWakeOverlay.create({state,linesForCase:WingAerodynamicStudy.wakeLines,onChange:markStudyViewModified});
      state.aeroWakeOverlay?.update(selected,metadata);
    }
  });
}

function refreshLoadPlots() {
  if (typeof WingLoadPlots === "undefined") return;
  const host = document.getElementById("load-plots");
  if (!host) return;
  if (!state.loadPlots) state.loadPlots = WingLoadPlots.create(host, selectLoadCase, markStudyViewModified);
  state.loadPlots.update(state.data ? modelCases() : [], state.activeCase, state.modelDirty);
  const potato=document.getElementById("potato-plots");
  if(potato&&typeof WingPotatoPlots!=="undefined"){
    state.potatoPlots??=WingPotatoPlots.create(potato,markStudyViewModified);
    state.potatoPlots.update(state.data?modelCases():[],state.modelDirty);
  const alpha=document.getElementById('case-alpha');
  if(alpha?.disabled&&document.getElementById('case-match_aircraft_lift')?.checked&&!state.modelDirty){const solved=modelCases().find(c=>Number(c.id)===Number(state.editingCase||1))?.loads?.summary?.alpha_deg;if(Number.isFinite(solved))alpha.value=String(Number(solved.toPrecision(5)));}
  }
}

function syncFuelControls() {
  const layer = state.layers.get("FUEL_TANK"), control = document.getElementById("show-fuel-tank");
  if (control) { control.disabled = !layer; if(layer)control.checked = layer.visible; }
  const button = document.getElementById("btn-isolate-fuel");
  if (button) { button.disabled = !layer; button.textContent = state.fuelIsolation ? "Restore model layers" : "Isolate tank"; }
  syncFuelResultOverlay();
}

function syncFuelResultOverlay(contour = contourValues()) {
  const layer = state.layers.get("FUEL_TANK"), note = document.getElementById("fuel-display-note");
  const withResults = !!(layer?.visible && contour && contour.kind!=="panels");
  if (layer) for (const mesh of layer.meshes) mesh.setEnabled(layer.visible);
  if (note) note.textContent = withResults ? "The translucent tank envelope is shown at its undeformed position alongside result colors. Hide it for an unobstructed contour view." : !layer ? state.data?.imported_deck ? "This imported model has no fuel-tank volume metadata." : state.data?.fuel?.enabled ? state.data.fuel.active_bay_count===0 ? "The defined tank has no wet volume: all selected bays are dry / vent bays." : "Tank surface geometry is unavailable. Create the FEM to update its volume display." : "Enable Calculate fuel volume and create the FEM to display the defined tank." : layer.visible ? "Defined tank volume is visible; opaque skins can obscure it. Use Isolate tank to inspect the envelope." : "Tank display is hidden by your visibility selection.";
}

function addFuelTank(fuel) {
  const surface = fuel?.enabled && fuel.surface;
  if (surface?.count) {
    const mesh = shellMesh("FUEL_TANK", permute(asF32(surface.xyz)), asI32(surface.conn), 3,
      EXTRA_STYLE.FUEL_TANK.color, .42, false);
    mesh.renderingGroupId = 1; mesh.isPickable = false;
    // The capacity envelope meets the shell midsurfaces. A small depth bias
    // avoids flicker on their common boundary; opaque skins still hide its back.
    mesh.material.zOffset = -1;
    // Outline the physical tank envelope without exposing its triangle diagonals.
    mesh.enableEdgesRendering(.98);mesh.edgesWidth=2;mesh.edgesColor=BABYLON.Color4.FromHexString("#149b69ff");
    addLayer("FUEL_TANK", EXTRA_STYLE.FUEL_TANK.label, EXTRA_STYLE.FUEL_TANK.color,
      eng(fuel.volume_litres, 5) + " L", [mesh]);
    setLayerVisible("FUEL_TANK",document.getElementById("show-fuel-tank").checked);
  }
  syncFuelControls();
}

function restoreFuelIsolation() {
  const saved=state.fuelIsolation;if(!saved)return false;
  state.fuelIsolation=null;const batching=state.edgeUpdateBatch;state.edgeUpdateBatch=true;
  try{for(const [name,visible]of saved)setLayerVisible(name,visible);}
  finally{state.edgeUpdateBatch=batching;if(!batching){syncMeshEdges();syncLayerGroupControls();}}
  syncFuelControls();return true;
}

function isolateFuelTank() {
  if (!state.layers.has("FUEL_TANK")) return;
  if (state.fuelIsolation) {
    restoreFuelIsolation();
  } else {
    // Only one temporary isolation may own structural visibility at a time.
    if(state.panelView)setPanelDisplay(false);
    state.propertyDisplay?.setEnabled(false);
    clearSensitivityMap();
    clearReserveFactorField();
    state.fuelIsolation = new Map(Array.from(state.layers, ([name, layer]) => [name, layer.visible]).filter(([name]) => !name.startsWith("PLOAD_")));
    state.contourIdx = 0;
    document.getElementById("contour-select").value = "0";
    applyContour();
    enforceFuelIsolation();
  }
  syncFuelControls();
}

function enforceFuelIsolation() {
  if (!state.fuelIsolation) return;
  for (const name of state.layers.keys()) if (!name.startsWith("PLOAD_")) setLayerVisible(name, name === "FUEL_TANK");
}

function rebuildVlmForceArrows() {
  const input = document.getElementById("vlm-force-scale"), note = document.getElementById("vlm-force-scale-note");
  const multiplier = input ? Number(input.value) : 1;
  if (!(multiplier >= .01 && multiplier <= 100)) {
    input?.setCustomValidity?.("Choose an arrow multiplier from 0.01 to 100.");
    if (note) note.textContent = "Choose an arrow multiplier from 0.01 to 100; existing arrows are retained.";
    return;
  }
  input?.setCustomValidity?.("");
  const previous = state.layers.get("VLM_FORCES");
  const visible = previous?.visible ?? state.loadLayerVisibility.get("VLM_FORCES") ?? false;
  previous?.meshes.forEach(mesh => mesh.dispose(false, true));
  state.layers.delete("VLM_FORCES");
  const vlm = activeLoads()?.vlm;
  if (!vlm?.xyz || !vlm.conn || !state.scene) {
    if (note) note.textContent = "Panel arrows are available for Aerodynamic (VLM) cases after mesh creation.";
    syncVlmControls(); return;
  }
  let maxForce=0;
  for(const c of modelCases())maxForce=Math.max(maxForce,WingLoadGlyphs.panelNormalForces(c.loads?.vlm).peak);
  const normalLoads=WingLoadGlyphs.panelNormalForces(vlm),scale=maxForce>0?state.diag*.1*multiplier/maxForce:0,points=[],glyphs=[];
  for(const record of normalLoads.records){
    const vertices=WingLoadGlyphs.vectorArrow(record.force,{scale,diag:state.diag});if(!vertices.length)continue;
    const first_vertex=points.length/3;
    for(const p of vertices)points.push(record.position[1]+p[1],record.position[2]+p[2],record.position[0]+p[0]);
    glyphs.push({...record,first_vertex,vertex_count:vertices.length,scale});
  }
  const mesh=lineMesh("VLM_FORCES",Float32Array.from(points),Int32Array.from({length:points.length/3},(_,i)=>i),EXTRA_STYLE.VLM_FORCES.color,1,false);
  if(mesh){mesh.renderingGroupId=2;mesh.metadata={forceScale:scale,multiplier,panelCount:vlm.count,glyphs,force_basis:"signed panel-normal pressure force",invalidPanels:normalLoads.invalid};
    const centers=Float32Array.from(glyphs.flatMap(g=>[g.position[1],g.position[2],g.position[0]]));
    mesh.vlmPose={bindings:WingVlmDeformation.attach(centers,activeLoads()?.stations,state.baseline,
      {etas:glyphs.map(g=>activeLoads()?.panels?.[g.panel_id-1]?.eta),bindings:vlm.load_bindings?glyphs.map(g=>vlm.load_bindings[g.panel_id-1]):null}),buf:Float32Array.from(points)};}
  addLayer("VLM_FORCES",EXTRA_STYLE.VLM_FORCES.label,EXTRA_STYLE.VLM_FORCES.color,glyphs.length+" normal arrows",mesh?[mesh]:[]);
  setLayerVisible("VLM_FORCES",visible);
  updateVlmPose(currentPositions(),activeShape()?.rotation,activeShape()?amplitude()*(animating()?Math.sin(state.phase):1):0);
  if(note)note.textContent=(maxForce>0?eng(scale,5)+" m/N; common scale across cases. Magenta arrows show signed panel-normal pressure force. Origins follow the displayed shape; follower directions use the actual solved rotations, not exaggerated display rotations. Fixed loads keep their global directions. The full force remains applied at the RBE3s; no aerodynamic recomputation is performed.":"All panel-normal forces are zero; no arrows are drawn.")+
    (normalLoads.invalid.length?" "+normalLoads.invalid.length+" invalid panel geometries/loads were omitted.":"");
}

/** Reuse the existing VLM meshes; deformation never rebuilds the model or
 * allocates one draw call per aerodynamic panel. Geometry is display-scaled,
 * force directions/magnitudes describe the accepted physical result. */
function updateVlmPose(positions=state.baseline,rotations=null,rotationScale=0) {
  if(!positions||!state.baseline||typeof WingVlmDeformation==='undefined')return;
  const pose=state.vlm?.pose;
  if(pose){
    for(let i=0;i<pose.bindings.length;i++)pose.buf.set(WingVlmDeformation.point(pose.bindings[i],state.baseline,positions,rotations,rotationScale),3*i);
    for(const item of pose.meshes){const mesh=item.mesh;if(!mesh||mesh.isDisposed())continue;
      const buf=item.map?item.buf:pose.buf;
      if(item.map)for(let i=0;i<item.map.length;i++)buf.set(pose.buf.subarray(3*item.map[i],3*item.map[i]+3),3*i);
      mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind,buf,true,false);updateSurfaceNormals(mesh,buf);}
  }
  const result=!state.sensitivityMap&&state.activeMode<0&&state.results?.matches&&state.results.available!==false&&state.results.static?state.results:null;
  const loading=result?.followerLoading,followers=loading?.enabled?new Map((loading.forces||[]).map(row=>[Number(row.grid_id),row.rotation_basic])):null;
  const scale=Number.isFinite(result?.loadScale)?result.loadScale:1;
  for(const mesh of state.layers.get('VLM_FORCES')?.meshes||[]){
    const data=mesh.vlmPose;if(!data)continue;
    const glyphs=mesh.metadata.glyphs;
    for(let i=0;i<glyphs.length;i++){
      const glyph=glyphs[i],binding=data.bindings[i],center=WingVlmDeformation.point(binding,state.baseline,positions,rotations,rotationScale);
      const force=WingVlmDeformation.force(glyph.force,binding,{scale,followers,linear:loading?.mode==='first_order'});
      const vertices=WingLoadGlyphs.vectorArrow(force,{scale:mesh.metadata.forceScale,diag:state.diag});
      for(let j=0;j<glyph.vertex_count;j++){const p=vertices[j]||[0,0,0];data.buf.set([center[0]+p[1],center[1]+p[2],center[2]+p[0]],3*(glyph.first_vertex+j));}
      glyph.display_force=force;glyph.display_position=[center[2],center[0],center[1]];
    }
    mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind,data.buf,true,false);
    mesh.metadata.force_basis=followers?'Prescribed panel-normal force rotated with solved rib reference rotations':'Prescribed panel-normal force in fixed global axes';
    mesh.metadata.physical_load_scale=scale;
  }
}

function buildCaseSelectors() {
  const cases = modelCases();
  for (const id of ["load-case-select", "result-case-select", "vlm-case-select", "geometry-case-select", "mass-case-select", "summary-case-select", "inspect-case-select", "pload-case-select"]) {
    const select = document.getElementById(id); select.innerHTML = "";
    for (const c of cases) {
      const option = document.createElement("option"); option.value = String(c.id);
      option.textContent = c.id + " · " + c.label; select.appendChild(option);
    }
    select.value = String(state.activeCase);
    select.disabled = cases.length < 2;
  }
  document.getElementById("result-case-control").hidden = cases.length < 2;
  state.importedCases?.refresh();
  syncVlmControls();
  refreshLoadPlots();
}

function selectLoadCase(id,{preserveSensitivity=false}={}) {
  const sensitivityContour=preserveSensitivity?state.sensitivityMap?.contour:null;
  restoreHistoricalBaselineOverlays();
  clearSensitivityMap();
  if (!modelCases().some((c) => Number(c.id) === Number(id))) id = modelCases()[0]?.id||1;
  restoreBaseline();
  state.activeCase = Number(id);
  if(state.data?.imported_deck)refreshSupportLayer(state.data,state.baseline);
  const commonModes = state.resultCases && state.resultCases.get(1);
  const record = state.resultCases && (state.resultCases.get(state.activeCase) ||
    (state.resultsLoadCaseIndependent && commonModes && commonModes.modeKind === "frequency" ? commonModes : null));
  state.results = record?.variants ? record.variants.get(state.resultVariantPreference || record.defaultVariant) || record.variants.values().next().value : record;
  state.activeMode = -1; state.contourIdx = 0;
  refreshLoadLayers();
  refreshWeights();
  refreshFuelMassProperties();
  buildCaseSelectors(); buildLayerPanel(); applySurfaceMode();
  if (state.results) {
    document.getElementById("report-text").textContent = state.results.report;
    showResults();
  } else {
    document.getElementById("results-card").hidden = true;
    applyContour(); syncResultOverlays();
    syncAnalysisControls();
  }
  if (state.data) showStats(state.data, state.lastTransfer.bytes, state.lastTransfer.seconds);
  if (state.selectedElement !== null) showElement(state.selectedElement);
  if (state.selectedNode !== null) showNode(state.selectedNode);
  if(sensitivityContour)displaySensitivityContour(sensitivityContour);
}

function refreshLoadLayers() {
  const visibility = state.loadLayerVisibility;
  for (const name of ["AERO_LOADS", "AERO_MOMENTS", "VLM_MESH", "VLM_PRESSURE", "VLM_FORCES"]) {
    const layer = state.layers.get(name);
    if (!layer) continue;
    if (name !== "VLM_PRESSURE") visibility.set(name, layer.visible);
    const removed = new Set(layer.meshes);
    state.deformable = state.deformable.filter((d) => !removed.has(d.mesh));
    layer.meshes.forEach((mesh) => mesh.dispose(false, true));
    state.layers.delete(name);
  }
  const loads = activeLoads();
  state.pressureDisplay?.refresh(loads);
  refreshAppliedLoadLayers(); addVlm(loads && loads.vlm);
  rebuildVlmForceArrows();
  for (const [name, visible] of visibility) setLayerVisible(name, visible);
  applyVlmContour();
  enforceFuelIsolation();
}

function arrowVertices(vector) {
  const length = vector.length();
  if (!(length > 0)) return [];
  const direction = vector.normalizeToNew();
  const side = BABYLON.Vector3.Cross(direction, Math.abs(direction.y) < 0.9 ? BABYLON.Axis.Y : BABYLON.Axis.X).normalize();
  const head = Math.min(length * 0.25, state.diag * 0.014);
  const back = vector.subtract(direction.scale(head));
  return [BABYLON.Vector3.Zero(), vector, vector, back.add(side.scale(head * 0.45)), vector, back.subtract(side.scale(head * 0.45))];
}

function registerElementAxes(groups) {
  state.materialAxisLabels=[];
  const count=(kind)=>groups.filter(g=>(g.kind==='bar')===(kind==='bar')&&g.axes).reduce((n,g)=>n+g.count,0);
  for(const[kind,name]of[['shell','SHELL_AXES'],['bar','BAR_AXES']]){
    const total=count(kind);if(total)addLayer(name,EXTRA_STYLE[name].label,EXTRA_STYLE[name].color,total+' frames',[]);
  }
  const materials=groups.filter(g=>['quad','tria'].includes(g.kind)&&g.axes&&(!state.data?.imported_deck||g.material_orientation)).reduce((n,g)=>n+g.count,0);
  if(materials)addLayer('MATERIAL_AXES',EXTRA_STYLE.MATERIAL_AXES.label,EXTRA_STYLE.MATERIAL_AXES.color,materials+' frames',[]);
}

function addElementAxes(groups,only=null) {
  for(const unused of elementAxesSteps(groups,only)) { /* synchronous callers */ }
}

function* elementAxesSteps(groups,only=null) {
  state.materialAxisLabels??=[];
  const materialCount=groups.filter(g=>['quad','tria'].includes(g.kind)&&g.axes&&(!state.data?.imported_deck||g.material_orientation)).reduce((n,g)=>n+g.count,0);
  if(materialCount)addLayer('MATERIAL_AXES',EXTRA_STYLE.MATERIAL_AXES.label,EXTRA_STYLE.MATERIAL_AXES.color,materialCount+' frames',[]);
  for (const [kind, name] of [["shell", "SHELL_AXES"], ["bar", "BAR_AXES"]]) {
    if(only&&only!==name||state.layers.get(name)?.meshes.length)continue;
    const meshes = []; let count = 0;
    for (const axis of (kind === "bar" ? ["x", "y", "z"] : ["x"])) {
      yield "Preparing "+kind+" local "+axis+" axes…";
      const points = [], offsets = [], centers = [];
      for (const g of groups) {
        if ((g.kind === "bar") !== (kind === "bar") || !g.axes || !g.axes[axis]) continue;
        const directions = permute(asF32(g.axes[axis])), origins = permute(asF32(g.axes.centers)), ids=groupIds(g);
        const conn = asI32(g.conn), stride = g.n_per_elem || (g.kind === "quad" ? 4 : g.kind === "tria" ? 3 : 2);
        for (let e = 0; e < g.count; e++) {
          const nodes = conn.slice(e * stride, (e + 1) * stride);
          const origin = vec(origins, e);
          let size = Infinity;
          for (let n = 0; n < nodes.length - 1; n++) size = Math.min(size, BABYLON.Vector3.Distance(vec(state.baseline, nodes[n]), vec(state.baseline, nodes[n + 1])));
          const direction = vec(directions, e).normalize().scale(Math.min(size * 0.28, state.diag * 0.025));
          const vertices = arrowVertices(direction), start = points.length / 3;
          for (const v of vertices) { points.push(origin.x + v.x, origin.y + v.y, origin.z + v.z); offsets.push(v.x, v.y, v.z); }
          centers.push({ nodes, start, count: vertices.length, origin, eid:ids[e] });
          if (axis === "x") count++;
        }
      }
      const mesh = lineMesh(name + "-" + axis, Float32Array.from(points), Int32Array.from({ length: points.length / 3 }, (_, i) => i),
        { x: "#ef5f6b", y: "#4cc38a", z: "#56a8f5" }[axis], 1, false);
      if (mesh) {
        mesh.renderingGroupId = 2; meshes.push(mesh);
        state.deformable.push({ mesh, axisCenters: centers, offsets: Float32Array.from(offsets), buf: Float32Array.from(points) });
      }
    }
    if (meshes.length) addLayer(name, EXTRA_STYLE[name].label, EXTRA_STYLE[name].color, count + " frames", meshes);
  }
}

function ensureMaterialAxisLabels(){
  if(state.materialAxisLabels?.length)return;
  state.materialAxisLabels=[];
  for(const g of state.data?.groups||[]){
    if(!['quad','tria'].includes(g.kind)||!g.axes||state.data.imported_deck&&!g.material_orientation)continue;
    const ids=groupIds(g),conn=asI32(g.conn),stride=g.n_per_elem||(g.kind==='quad'?4:3);
    const cids=g.material_orientation?asI32(g.material_orientation.mcid):null,specified=g.material_orientation?.mcid_specified?asI32(g.material_orientation.mcid_specified):null,angles=g.material_orientation?asF32(g.material_orientation.theta):null;
    for(let e=0;e<g.count;e++)state.materialAxisLabels.push({id:ids[e],nodes:conn.slice(e*stride,(e+1)*stride),
      text:'E '+ids[e]+' · '+(!state.data.imported_deck?'MCID '+ids[e]:cids[e]>0||cids[e]===0&&specified?.[e]===1?'MCID '+cids[e]+(cids[e]===0?' · BASIC':''):'θ '+Number(angles[e].toPrecision(5))+'° · element G1–G2')});
  }
}

function buildMaterialAxes(){
  const layer=state.layers.get('MATERIAL_AXES');if(!layer||layer.meshes.length)return;
  const coordinateSystems=new Map((state.data.coordinate_systems?.systems||[]).map(c=>[c.id,c]));
  const frames=(state.data.groups||[]).map(g=>[g,WingMaterialAxes.axes(state,g,{asF32,asI32,groupIds,coordinateSystems})]).filter(([,a])=>a);
  ensureMaterialAxisLabels();
  for(const axis of ['x','y']){
    const points=[],offsets=[],centers=[];
    for(const [g,axes]of frames){
      const dirs=permute(axes[axis] instanceof Float32Array?axes[axis]:asF32(axes[axis])),origins=permute(asF32(axes.centers)),lengths=asF32(axes.lengths),conn=asI32(g.conn),ids=groupIds(g),stride=g.n_per_elem||(g.kind==='quad'?4:3);
      for(let e=0;e<g.count;e++){
        const origin=vec(origins,e),direction=vec(dirs,e);if(direction.lengthSquared()<.5)continue;
        const nodes=conn.slice(e*stride,(e+1)*stride),vertices=arrowVertices(direction.scale(Math.min(lengths[e]*.28,state.diag*.025))),start=points.length/3;
        for(const v of vertices){points.push(origin.x+v.x,origin.y+v.y,origin.z+v.z);offsets.push(v.x,v.y,v.z);}
        centers.push({nodes,start,count:vertices.length,origin,eid:ids[e]});
      }
    }
    const mesh=lineMesh('MATERIAL_AXES-'+axis,Float32Array.from(points),Int32Array.from({length:points.length/3},(_,i)=>i),axis==='x'?'#ef5f6b':'#4cc38a',1,false);
    if(mesh){mesh.renderingGroupId=2;layer.meshes.push(mesh);state.deformable.push({mesh,axisCenters:centers,offsets:Float32Array.from(offsets),buf:Float32Array.from(points)});}
  }
  applyDeformation();
}

function addVlm(vlm) {
  state.vlm = null;
  document.getElementById("vlm-controls").hidden = !vlm || !vlm.count;
  if (!vlm || !vlm.count) return;
  const original = permute(asF32(vlm.xyz)), conn = asI32(vlm.conn), points = new Float32Array(conn.length * 3), pairs = [];
  for (let i = 0; i < conn.length; i++) points.set(original.subarray(3 * conn[i], 3 * conn[i] + 3), 3 * i);
  for (let e = 0; e < vlm.count; e++) for (let n = 0; n < 4; n++) pairs.push(4 * e + n, 4 * e + (n + 1) % 4);
  const edges = lineMesh("VLM_MESH", points, Int32Array.from(pairs), EXTRA_STYLE.VLM_MESH.color, 1, false);
  if (edges) edges.renderingGroupId = 2;
  addLayer("VLM_MESH", EXTRA_STYLE.VLM_MESH.label, EXTRA_STYLE.VLM_MESH.color, vlm.count + " panels", edges ? [edges] : []);
  const mesh = shellMesh("VLM_PRESSURE", points, Int32Array.from({ length: conn.length }, (_, i) => i), 4, "#ffffff", 0.85, false);
  mesh.renderingGroupId = 1;
  mesh.material.disableLighting = true; mesh.material.emissiveColor = BABYLON.Color3.White();
  addLayer("VLM_PRESSURE", EXTRA_STYLE.VLM_PRESSURE.label, EXTRA_STYLE.VLM_PRESSURE.color, vlm.count + " panels", [mesh]);
  // Physical y = root y + eta * half-span. Use the original panel station
  // metadata to recover this affine relation, including nonzero root offsets.
  // An oblique rib reference center is not generally at its nominal eta.
  const stations=(activeLoads()?.panels||[]).filter(p=>Number.isFinite(p.eta)&&Number.isFinite(p.position?.[1])).sort((a,b)=>a.eta-b.eta),first=stations[0],last=stations.at(-1);
  const halfSpan=last&&last.eta>first.eta?(last.position[1]-first.position[1])/(last.eta-first.eta):NaN,rootY=first?first.position[1]-first.eta*halfSpan:NaN;
  const etas=halfSpan>0?Array.from({length:points.length/3},(_,i)=>(points[3*i]-rootY)/halfSpan):null;
  state.vlm = { mesh, pressure: vlm.pressure ? asF32(vlm.pressure) : null, cp: vlm.cp ? asF32(vlm.cp) : null, count: vlm.count,
    pose:{meshes:[{mesh:edges,map:Int32Array.from(pairs),buf:new Float32Array(pairs.length*3)},{mesh}],buf:new Float32Array(points),bindings:WingVlmDeformation.attach(points,activeLoads()?.stations,state.baseline,{etas,bindings:vlm.vertex_bindings?Array.from(conn,i=>vlm.vertex_bindings[i]):null})} };
  updateVlmPose(currentPositions(),activeShape()?.rotation,activeShape()?amplitude()*(animating()?Math.sin(state.phase):1):0);
}

function vlmColorRange(field,values){
  let min=Infinity,max=-Infinity;for(const value of values||[])if(Number.isFinite(value)){min=Math.min(min,value);max=Math.max(max,value);}
  const limitKey=JSON.stringify(["vlm",field]);
  return{limitKey,...WingLegends.resolveLimits(limitKey,min,max)};
}

function applyVlmContour() {
  const host = document.getElementById("vlm-legend"); WingLegends.render(host,[]);
  if (!state.vlm) { syncVlmControls(); return; }
  const field = document.getElementById("vlm-field").value || "none";
  const values = state.vlm[field];
  setLayerVisible("VLM_PRESSURE", field !== "none" && !!values);
  if (field === "none" || !values) { syncVlmControls(); return; }
  const {min,max,limitKey}=vlmColorRange(field,values);
  if (!Number.isFinite(min)||!Number.isFinite(max)) { syncVlmControls(); return; }
  const colors = new Float32Array(state.vlm.count * 16);
  for (let e = 0; e < state.vlm.count; e++) {
    const rgb = Number.isFinite(values[e]) ? fieldColor(values[e],min,max,"vlm") : [0.32, 0.32, 0.32];
    for (let n = 0; n < 4; n++) colors.set([...rgb, 1], 16 * e + 4 * n);
  }
  state.vlm.mesh.updateVerticesData(BABYLON.VertexBuffer.ColorKind, colors, false, false);
  const current=modelCases().find(c=>Number(c.id)===state.activeCase);
  WingLegends.render(host,[{kind:"vlm",limitKey,title:field==="pressure"?"VLM pressure jump":"VLM Cp jump",unit:field==="pressure"?"Pa":"dimensionless",min,max,
    caseLabel:"Case "+state.activeCase+(current?.label?" · "+current.label:""),gradient:contourGradient(min,max,"vlm"),note:"Lower minus upper · prescribed pressure; lattice follows displayed shape"}]);
  syncVlmControls();
}

function syncVlmControls() {
  const field = document.getElementById("vlm-field")?.value || "none";
  const visible = !!state.layers.get("VLM_MESH")?.visible;
  const pressureVisible = !!state.layers.get("VLM_PRESSURE")?.visible;
  for (const [suffix, value] of [["mesh", "none"], ["pressure", "pressure"], ["cp", "cp"]]) {
    const button = document.getElementById("btn-vlm-" + suffix); if (!button) continue;
    button.disabled = !state.vlm || value !== "none" && !state.vlm[value];
    button.setAttribute("aria-pressed", String(value === "none" ? visible && !pressureVisible : pressureVisible && field === value));
  }
  const hide = document.getElementById("btn-vlm-hide"); if (hide) hide.disabled = !state.vlm;
  for (const [id, layerName] of [["vlm-show-forces", "AERO_LOADS"], ["vlm-show-moments", "AERO_MOMENTS"], ["show-vlm-panel-forces", "VLM_FORCES"]]) {
    const control = document.getElementById(id), layer = state.layers.get(layerName); if (!control) continue;
    control.checked = !!layer?.visible; control.disabled = !layer;
  }
  const hasLoads=["AERO_LOADS","AERO_MOMENTS","VLM_FORCES"].some(name=>state.layers.has(name));
  for(const id of ["vlm-force-scale","btn-vlm-force-smaller","btn-vlm-force-larger"])document.getElementById(id).disabled=!hasLoads;
  const legend = document.getElementById("vlm-view-legend");
  if (legend) WingLegends.render(legend,pressureVisible?WingLegends.entries(document.getElementById("vlm-legend")):[]);
  const status = document.getElementById("vlm-view-status");
  const warning = document.getElementById("vlm-model-warning");
  if (warning) {
    const warnings = activeLoads()?.summary?.warnings || [];
    warning.textContent = Array.isArray(warnings) ? warnings.join("\n") : String(warnings);
    warning.hidden = !warning.textContent;
  }
  if (status) {
    const summary = activeLoads()?.summary;
    status.textContent = !state.data ? "Create or import a model to display its loads and constraints." : !state.vlm ?
      state.data.imported_deck ? "This imported deck has no VLM lattice. Available applied loads, connections and constraints appear above." :
      "This case uses prescribed lift. Choose an Aerodynamic (VLM) case, or define one in Cases." :
      state.vlm.count + " panels" + (summary?.lift_N === undefined ? "" : " · Lift " + eng(summary.lift_N, 5) + " N") +
      (summary?.CL === undefined ? "" : " \u00b7 CL " + eng(summary.CL, 4)) + (summary?.lift_matching?.enabled ? " \u00b7 matched at " + eng(summary.alpha_deg,5) + " deg" : "");
  }
  updateViewportLegends();
}

function setVlmView(field) {
  if (!state.vlm) return;
  document.getElementById("vlm-field").value = field === "hide" ? "none" : field;
  setLayerVisible("VLM_MESH", field !== "hide");
  applyVlmContour();
  syncVlmControls();
}

function applyBackgroundColor(hex, remember = true) {
  if (!/^#[0-9a-f]{6}$/i.test(hex)) return false;
  const control = document.getElementById("background-color"); if (control) control.value = hex;
  const rgb = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16) / 255);
  if (state.scene) state.scene.clearColor = new BABYLON.Color4(...rgb, 1);
  const viewport = document.getElementById("viewport"); if (viewport) viewport.style.background = hex;
  document.dispatchEvent(new CustomEvent("wing-background-change", {detail:{color:hex}}));
  if (remember) try { localStorage.setItem("wingfegen-background", hex); } catch (_) {}
  return true;
}

/** Batch signed global components by axis, retaining node maps for deformation. */
function loadComponentMeshes(name, records, {kind="force", scale=1, peak=1, multiplier=1, positions=state.baseline, renderingGroup=2, metadata={},solid=false,diameter=0,components=null}={}) {
  const batches=WingLoadGlyphs.AXES.map((axis,component)=>({axis,component,points:[],offsets:[],nodes:[],glyphs:[],records:[]}));
  for(const station of records){
    const center=station.position ? new BABYLON.Vector3(station.position[1],station.position[2],station.position[0]) : vec(positions,station.node_index);
    for(const glyph of WingLoadGlyphs.components(station[kind],{kind,scale,peak,multiplier,diag:state.diag})){
      if(components&&components[glyph.component]===false)continue;
      const batch=batches[glyph.component],first=batch.points.length/3;
      const shape=solid&&kind==="force"?WingSupportGlyphs.forceArrow(glyph,{diameter,diag:state.diag}):null;
      const geometryVertices=shape?Array.from({length:shape.positions.length/3},(_,i)=>Array.from(shape.positions.subarray(3*i,3*i+3))):glyph.vertices;
      for(const vertex of geometryVertices){const offset=[vertex[1],vertex[2],vertex[0]];batch.points.push(center.x+offset[0],center.y+offset[1],center.z+offset[2]);batch.offsets.push(...offset);batch.nodes.push(station.node_index);}
      const {vertices,...description}=glyph;
      batch.glyphs.push({...description,node_index:station.node_index,panel_id:station.panel_id,first_vertex:first,vertex_count:shape?shape.positions.length/3:glyph.vertices.length,...(shape?{label_vertex:first+shape.labelVertex,stem_diameter:shape.stemDiameter,solid:true}:{})});batch.records.push(station);
    }
  }
  const meshes=[];
  for(const batch of batches){
    if(!batch.points.length)continue;
    const points=Float32Array.from(batch.points),indices=Int32Array.from({length:points.length/3},(_,i)=>i),mesh=solid&&kind==="force"?shellMesh(name+"_"+batch.axis,points,indices,3,WingLoadGlyphs.COLORS[batch.component],1,false):lineMesh(name+"_"+batch.axis,points,indices,WingLoadGlyphs.COLORS[batch.component],1,false);
    mesh.renderingGroupId=renderingGroup;mesh.metadata={...metadata,axis:batch.axis,component:batch.component,glyphs:batch.glyphs,applied_loads:batch.records};
    if(batch.nodes.every(Number.isInteger))state.deformable.push({mesh,map:Int32Array.from(batch.nodes),offsets:Float32Array.from(batch.offsets),buf:points});
    meshes.push(mesh);
  }
  return meshes;
}

function addAeroLoads(loads) {
  if(!loads?.stations?.length)return;
  let peak=0;for(const station of loads.stations)peak=Math.max(peak,Math.hypot(...station.force));
  if(!(peak>0))return;
  const meshes=loadComponentMeshes("AERO_LOADS",loads.stations,{scale:.09*state.diag/peak,renderingGroup:1});
  const count=meshes.reduce((n,m)=>n+m.metadata.glyphs.length,0);
  addLayer("AERO_LOADS",loads.method==="imported"?"Equivalent nodal forces":EXTRA_STYLE.AERO_LOADS.label,EXTRA_STYLE.AERO_LOADS.color,count+" components",meshes);
}

function supportReactionData(){
  const result=state.results;
  return !state.sensitivityMap&&result?.matches&&result.available!==false&&result.static&&state.activeMode<0&&state.baseline?result.reactions:null;
}

function supportReactionComponents(kind){return["x","y","z"].map(axis=>document.getElementById("show-support-"+(kind==="force"?"f":"m")+axis)?.checked!==false);}
function supportForceDiameter(){const value=Number(document.getElementById("support-force-diameter")?.value);return Number.isFinite(value)&&value>=0?value:0;}

function syncSupportForceControls(){
  const reactions=supportReactionData(),available=!!reactions;
  const result=state.results,note=document.getElementById("support-force-note");
  if(!available&&note)note.textContent=state.sensitivityMap?"Open FE Results or Show baseline case to display physical constraint reactions.":state.activeMode>=0?(result?.modeKind==="buckling"?"Select the SOL101 preload analysis or static preload shape to display physical constraint reactions. Buckling eigenmodes have arbitrary normalization.":"Modal shapes have arbitrary normalization; physical static constraint reactions are not available for this eigenmode."):result?.reactionNote||"No constraint reactions are available for this result.";
  for(const [kind,layer,components,units] of [["force","SUPPORT_FORCES","Fx, Fy, Fz","N"],["moment","SUPPORT_MOMENTS","Mx, My, Mz","N·m"]]){
    const id="show-support-"+kind+"s",valuesId="show-support-"+kind+"-values",canonical=document.getElementById(id),values=document.getElementById(valuesId);
    if(!canonical||!values)continue;
    const present=available&&!!reactions[kind+"s"],shown=present&&!!state.layers.get(layer)?.visible;
    for(const axis of ["x","y","z"]){const component=document.getElementById("show-support-"+(kind==="force"?"f":"m")+axis);if(component)component.disabled=!present;}
    const reason=available&&!present?"Constraint "+kind+"s were not recovered for this result.":note?.textContent||"No constraint reactions are available for this result.";
    for(const target of [id,"results-"+id]){const input=document.getElementById(target);if(input){input.checked=canonical.checked;input.disabled=!present;input.title=present?"Show or hide constraint "+kind+" components independently of the other reactions, in global XYZ axes.":reason;}}
    const labelHelp=shown?"Show signed "+components+" ("+units+") beside the constraint "+kind+" arrows, in global XYZ axes.":present?"Enable Display constraint "+kind+"s to show their value labels.":reason;
    for(const target of [valuesId,"results-"+valuesId]){const input=document.getElementById(target);if(input){input.checked=values.checked;input.disabled=!shown;input.title=labelHelp;const row=input.closest("label");row.hidden=false;row.title=labelHelp;}}
  }
  document.getElementById("support-force-scale").disabled=!available;
  const diameter=document.getElementById("support-force-diameter");if(diameter)diameter.disabled=!available||!reactions?.forces;
  const resultNote=document.getElementById("results-support-force-note");
  if(resultNote)resultNote.textContent=available?resultAnalysisLabel(result)+": forces and moments at constrained nodes, in global XYZ axes.":note?.textContent||"";
}

/** Native SPC reactions in BASIC axes, scoped to the solved preload by the server. */
function rebuildSupportForces() {
  state.annotations?.invalidate();
  for(const name of ["SUPPORT_FORCES","SUPPORT_MOMENTS"]){const old=state.layers.get(name);
    if(old){const removed=new Set(old.meshes);state.deformable=state.deformable.filter(d=>!removed.has(d.mesh));old.meshes.forEach(mesh=>mesh.dispose(false,true));state.layers.delete(name);}}
  const note=document.getElementById("support-force-note");
  const result=state.results,reactions=supportReactionData();
  if(!reactions){syncSupportForceControls();return;}
  const records=[];let peak=0,momentPeak=0;
  for(let i=0;i<reactions.nodes.length;i++){
    const node_index=reactions.nodes[i],force=Array.from(reactions.forces.subarray(3*i,3*i+3)),moment=reactions.moments?Array.from(reactions.moments.subarray(3*i,3*i+3)):[0,0,0];
    // A buckling case may select different SPC nodes from its STATSUB preload.
    // Do not filter physical preload reactions through the current menu's mask.
    if(!Number.isInteger(node_index)||node_index<0||3*node_index+2>=state.baseline.length||force.length!==3||!force.every(Number.isFinite)||moment.length!==3||!moment.every(Number.isFinite))continue;
    peak=Math.max(peak,Math.hypot(...force));momentPeak=Math.max(momentPeak,...moment.map(Math.abs));records.push({node_index,force,moment});
  }
  const requested=Number(document.getElementById("support-force-scale")?.value),multiplier=Number.isFinite(requested)&&requested>0?Math.min(100,Math.max(.01,requested)):1;
  const scale=peak>0?.09*state.diag*multiplier/peak:0;
  for(const [name,kind] of [["SUPPORT_FORCES","force"],["SUPPORT_MOMENTS","moment"]]){
    if(!reactions[kind+"s"])continue;
    const meshes=loadComponentMeshes(name,records,{kind,scale,peak:momentPeak,multiplier,positions:currentPositions(),solid:kind==="force",diameter:supportForceDiameter(),components:supportReactionComponents(kind)}),count=meshes.reduce((n,m)=>n+m.metadata.glyphs.length,0);
    addLayer(name,EXTRA_STYLE[name].label,EXTRA_STYLE[name].color,count+" components",meshes);
    setLayerVisible(name,document.getElementById("show-support-"+kind+"s")?.checked!==false);
  }
  if(note)note.textContent=resultAnalysisLabel(result)+": constraint forces use solid arrows; constraint moments use right-hand arcs. Global X red, Y green, Z blue. Peak force "+eng(peak,5)+" N; arrow scale "+eng(scale,4)+" m/N. Peak moment component "+eng(momentPeak,5)+" Nm. Component filters and glyph size affect only the display; inspect a constrained GRID for all signed values.";
  syncSupportForceControls();
}

function addAeroMoments(loads) {
  if(!loads?.stations?.length)return;
  let peak=0;for(const station of loads.stations)for(const value of station.moment||[])peak=Math.max(peak,Math.abs(value));
  if(!(peak>0))return;
  const meshes=loadComponentMeshes("AERO_MOMENTS",loads.stations,{kind:"moment",peak,metadata:{moment_routing_note:loads.moment_routing_note}});
  const count=meshes.reduce((n,m)=>n+m.metadata.glyphs.length,0);
  addLayer("AERO_MOMENTS",loads.method==="imported"?"Equivalent nodal moments":EXTRA_STYLE.AERO_MOMENTS.label,EXTRA_STYLE.AERO_MOMENTS.color,count+" components",meshes);
}

function positiveRadius(id) {
  const value = Number(document.getElementById(id).value);
  return Number.isFinite(value) && value >= 0 ? value : 0;
}
function nodeRadius() { return positiveRadius("node-radius"); }
function markerRadius() { return positiveRadius("marker-radius"); }
function constraintMarkerRadius() {
  const value=Number(document.getElementById('constraint-marker-size')?.value);
  return markerRadius()*(Number.isFinite(value)?Math.max(.1,Math.min(10,value)):1);
}

function currentPositions() {
  return activeShape() ? state.deformed : state.baseline;
}

function updateMarkerRadii() {
  refreshFuelMassProperties();
  state.geometryTools?.updateRadii();
  syncSpringStyle();
  state.supportGlyphs?.update({positions:currentPositions(),radius:constraintMarkerRadius()});
  state.supportGlyphs?.setGlow(document.getElementById('show-constraint-glow')?.checked);
  state.constraintFallbackGlow?.setEnabled(document.getElementById('show-constraint-glow')?.checked);
  for (const marker of state.markers) {
    const radius = marker.kind === "NODES" ? nodeRadius() : marker.kind === 'SPC' ? constraintMarkerRadius() : markerRadius();
    if (marker.nodes) {
      marker.mesh.material.pointSize = Math.max(2, 2 * radius * state.engine.getRenderHeight() / state.diag);
      continue;
    }
    marker.mesh.scaling.setAll(radius / marker.originalRadius);
  }
}

function applySurfaceMode() {
  const update=()=>{
  const solid = document.getElementById("surface-mode").value === "solid";
  state.transparency?.setEnabled(!solid);
  const translucency=Number(document.getElementById("surface-translucency").value),structuralAlpha=1-Math.max(0,Math.min(100,Number.isFinite(translucency)?translucency:45))/100;
  document.getElementById("surface-translucency-control").hidden=solid;
  const visited=new Set();
  for (const [name, layer] of state.layers) {
    if (name === "REFERENCE_AERO") continue;
    // The loft is a context overlay. Making it opaque hides skin elements
    // (especially runout triangles) wherever the two surfaces overlap.
    const opaque = solid && name !== "AERO_SURFACE" && name !== "FUEL_TANK";
    for (const mesh of layer.meshes) {
      if(visited.has(mesh))continue;visited.add(mesh);
      if (mesh.translucentAlpha === undefined) continue;
      if(["quad","tria"].includes(mesh.metadata?.feGroup?.kind))mesh.material.wireframe=false;
      mesh.hasVertexAlpha = false;
      mesh.material.alpha = opaque ? 1 : mesh.metadata?.feGroup&&["quad","tria","solid"].includes(mesh.metadata.feGroup.kind)?structuralAlpha:mesh.translucentAlpha;
      mesh.material.transparencyMode = mesh.material.alpha===1 ? BABYLON.Material.MATERIAL_OPAQUE : BABYLON.Material.MATERIAL_ALPHABLEND;
      mesh.material.separateCullingPass = !opaque && !state.transparency?.enabled;
      mesh.material.disableDepthWrite = false;
    }
  }
  applyBarDepthPolicy();
  applyAeroOverlayStyles();
  state.annotations?.invalidate();
  state.viewportTools?.syncDisplay();
  };
  // Alpha and OIT changes only change appearance. Batch shader invalidation
  // so a many-property deck does not rescan all meshes for every material.
  return typeof WingTransparency!=="undefined"?WingTransparency.batchMaterials(state.scene,update):update();
}

function applyBarDepthPolicy() {
  const through = !!document.getElementById("show-bars-through")?.checked;
  state.scene?.setRenderingAutoClearDepthStencil(BAR_RENDER_GROUP, through, true, true);
  state.annotations?.invalidate();
}

function aeroContourProtection(){
  const options=contourOptions(),selected=options[Math.min(state.contourIdx,options.length-1)];
  const hasContour=!!state.rfField||!!state.propertyDisplay?.enabled||!!state.sensitivityMap||!!state.panelView||!!selected&&selected.kind!=="none"||workspaceUI.activeTab==="results"&&!!activeShape();
  return hasContour && (state.data?.groups||[]).some(group=>["quad","tria"].includes(group.kind)&&state.layers.get(group.name)?.visible);
}
function aeroSurfaceStyle(){
  const style=document.getElementById("aero-deformed-style")?.value||"auto";
  return style==="auto"||style==="steel"?(document.getElementById("show-aero-curvature")?.checked?"solid":aeroContourProtection()?"wireframe":activeShape()?"steel":"translucent"):style==="metallic"?"steel":style;
}
function aeroCurvatureRange(field){return WingLegends.resolveLimits("aero:gaussian-curvature",field.min,field.max);}
function applyAeroOverlayStyles() {
  const deformed=!!activeShape(),style=aeroSurfaceStyle(),layer=state.layers.get("AERO_SURFACE");
  for (const mesh of (layer?.meshes || []).filter(mesh=>!mesh.metadata?.aeroWireframe)) {
    state.aeroDisplay?.apply(mesh,{deformed,style,visible:layer.visible,
      color:document.getElementById("aero-surface-color")?.value||"#b8cee4",curvature:!!document.getElementById("show-aero-curvature")?.checked,
      colorAt:(t,value,bounds)=>fieldColor(value,bounds.min,bounds.max,"aero-curvature"),range:aeroCurvatureRange});
    const wire=state.aeroDisplay?.wireFor(mesh);if(wire&&!layer.meshes.includes(wire))layer.meshes.push(wire);
  }
  for (const mesh of state.layers.get("REFERENCE_AERO")?.meshes || []) {
    mesh.material.wireframe=false; mesh.material.alpha=mesh.translucentAlpha;
    mesh.material.transparencyMode=BABYLON.Material.MATERIAL_ALPHABLEND;
  }
  state.geometryDisplay?.apply();
  syncAeroOverlayControl();
}

function syncResultOverlays() {
  syncMaterialAssessmentNote();
  syncUndeformedColor();
  const deformed = !!activeShape();
  applyAeroOverlayStyles();
  for (const [name, id] of [["UNDEFORMED", "show-undeformed"], ["REFERENCE_AERO", "show-reference-aero"]]) {
    const layer = state.layers.get(name);
    if (!layer) continue;
    const on = deformed && document.getElementById(id).checked;
    layer.visible = on;
    layer.meshes.forEach((mesh) => mesh.setEnabled(on));
    const cb = document.getElementById("layer-" + name);
    if (cb) cb.checked = on;
  }
  const aero = state.layers.get("AERO_SURFACE");
  if (aero && deformed) {
    const on = document.getElementById("show-deformed-aero").checked;
    aero.visible = on;
    aero.meshes.forEach((mesh) => mesh.setEnabled(on));
    const cb = document.getElementById("layer-AERO_SURFACE");
    if (cb) cb.checked = on;
  }
  applyAeroOverlayStyles();
  syncAeroOverlayControl();
  enforcePanelIsolation();
  syncMeshEdges();
  applyBeamStyle();
  rebuildComparisonOverlay();
  syncLayerGroupControls();
  syncHistoricalBaselineOverlays();
  syncSupportForceControls();
}

function restoreHistoricalBaselineOverlays(){
  for(const [name,on]of state.historicalBaselineOverlays||[]){const layer=state.layers.get(name);if(!layer)continue;layer.visible=on;for(const mesh of layer.meshes)mesh.setEnabled(on);}
  state.historicalBaselineOverlays=null;
}

function syncHistoricalBaselineOverlays(){
  if(state.sensitivityMap)return;
  if(state.results?.source!=="sensitivity_baseline"||!state.results.historical){if(state.historicalBaselineOverlays){restoreHistoricalBaselineOverlays();syncLayerGroupControls();}return;}
  state.historicalBaselineOverlays??=new Map();
  let changed=false;
  for(const name of ["AERO_LOADS","AERO_MOMENTS","VLM_FORCES","VLM_PRESSURE"]){
    const layer=state.layers.get(name);if(!layer)continue;
    if(!state.historicalBaselineOverlays.has(name))state.historicalBaselineOverlays.set(name,layer.visible);
    changed=changed||layer.visible;layer.visible=false;for(const mesh of layer.meshes)if(mesh.isEnabled())mesh.setEnabled(false);
    const checkbox=document.getElementById("layer-"+name);if(checkbox)checkbox.checked=false;
  }
  if(changed){syncLayerGroupControls();updateViewportLegends();}
}

function installPanels() {
  for (const id of ["sidebar", "hud-left", "model-card", "results-card", "pick-card", "log-wrap", "deck-panel"]) {
    const panel = document.getElementById(id);
    if (!panel) continue;
    const title = panel.querySelector(".hud-title");
    if (!title) continue;
    const toggle = document.createElement("button");
    const panelName = id === "sidebar" ? "options pane" : title.textContent.trim().split("\n")[0];
    toggle.className = "mini panel-toggle";
    toggle.textContent = "−";
    toggle.title = "Hide panel";
    toggle.setAttribute("aria-label", "Hide " + panelName);
    toggle.setAttribute("aria-expanded", "true");
    toggle.setAttribute("aria-controls", id);
    toggle.onclick = () => {
      const collapsed = panel.classList.toggle("panel-collapsed");
      toggle.textContent = collapsed ? "+" : "−";
      toggle.title = collapsed ? "Show panel" : "Hide panel";
      toggle.setAttribute("aria-label", (collapsed ? "Show " : "Hide ") + panelName);
      toggle.setAttribute("aria-expanded", String(!collapsed));
      if (id === "sidebar") {
        document.getElementById("app").classList.toggle("sidebar-collapsed", collapsed);
        if (collapsed) setWorkspaceMaximized(null);
        if (state.engine) state.engine.resize();
      }
    };
    title.prepend(toggle);
  }
}

function expandPanel(id) {
  const panel = document.getElementById(id);
  if (!panel) return;
  panel.hidden = false;
  if (panel.classList.contains("panel-collapsed")) panel.querySelector(".panel-toggle").click();
  if (WORKSPACE_CARD_TAB[id]) activateWorkspaceTab(WORKSPACE_CARD_TAB[id]);
}

function setLogMaximized(on) {
  setWorkspaceMaximized(on ? "log" : null);
}

function syncDrawingMaximizeButton() {
  const button = document.getElementById("btn-max-drawing");
  if (!button) return;
  const aero = workspaceUI.activeTab === "aerostudy", info = document.getElementById("btn-aero-information");
  if (info) info.hidden = !aero;
  button.parentElement.dataset.aerodynamics = String(aero);
  // Keep one maximize action in the pane header, including tables and forms.
  // Existing specialized buttons retain their listeners and stable IDs.
  const specialized = ["log","deck","loadplots","potato","aerostudy","sensitivity","optimization"];
  for(const id of specialized){const action=document.getElementById("btn-max-"+id);if(action){button.parentElement.append(action);action.hidden=workspaceUI.activeTab!==id;}}
  button.hidden = specialized.includes(workspaceUI.activeTab);
  const on = workspaceUI.maximizedTab === workspaceUI.activeTab;
  button.textContent = on ? "Restore" : "Maximize";
  button.title = on ? "Restore the pane beside the 3D model" : "Maximize this form and its drawings or tables";
  button.setAttribute("aria-label", button.title);
  button.setAttribute("aria-pressed", String(on));
}

function setWorkspaceMaximized(tab) {
  const selected = tab===workspaceUI.activeTab && WORKSPACE_TABS.some(([,id])=>id===tab) && !(state.importedDeck&&GENERATED_MODEL_TABS.has(tab)) ? tab : null;
  workspaceUI.maximizedTab = selected;
  const app = document.getElementById("app"); app.classList.toggle("workspace-maximized", !!selected);
  app.setAttribute("data-maximized-pane", selected || "");
  app.classList.toggle("drawing-maximized", DRAWING_TABS.has(selected));
  for (const [id, panelId] of [["log", "log-wrap"], ["deck", "deck-panel"], ["loadplots", "panel-loadplots"], ["potato", "panel-potato"], ["aerostudy", "panel-aerostudy"], ["sensitivity", "panel-sensitivity"], ["optimization","panel-optimization"]]) {
    const on = id === selected, panel = document.getElementById(panelId), button = document.getElementById("btn-max-" + id);
    if (panel) panel.classList.toggle("maximized", on);
    if (button) {
      button.textContent = on ? "Restore" : "Maximize";
      button.title = (on ? "Restore " : "Maximize ") + id; button.setAttribute("aria-label", button.title);
      button.setAttribute("aria-pressed", String(on));
    }
  }
  syncDrawingMaximizeButton();
  if (state.engine) state.engine.resize();
}

function showDeck(text, path, metadata = {}, options = {}) {
  if (typeof text !== "string") {
    log("The deck was written, but its text was not returned by the server.", "warn");
    return;
  }
  state.lastDeck = { ...(metadata || {}), deck_text: text, path: path || "REFERENCE deck" };
  state.deckRevision++;
  const cases=state.lastDeck.case_decks||[],select=document.getElementById("deck-case-select");
  document.getElementById("deck-case-control").hidden=!cases.length;
  select.replaceChildren();
  for(const item of cases){const option=document.createElement("option");option.value=String(item.case_id);option.textContent=item.case_id+" · "+item.label+" · "+eng(item.fuel_percent)+"% fuel";select.append(option);}
  select.onchange=()=>showDeckCase(Number(select.value));
  showDeckCase(cases[0]?.case_id);
  document.getElementById("deck-panel").hidden = workspaceUI.activeTab!=="deck";
  refreshDeckMetadata();
  if (options.open === true) {
    activateWorkspaceTab("deck", { skipDeckLoad: true });
    const panel = document.getElementById("deck-panel");
    if (panel.classList.contains("panel-collapsed")) panel.querySelector(".panel-toggle")?.click();
  }
}

function showDeckCase(id) {
  const deck=state.lastDeck;if(!deck)return;
  const selected=(deck.case_decks||[]).find(item=>Number(item.case_id)===Number(id))||deck;
  state.deckSelectedCase=selected===deck?null:selected.case_id;
  const text=selected.deck_text,path=selected.path;
  const host=document.getElementById("deck-text");
  let changed;
  if(typeof WingDeckView!=="undefined"){
    state.deckView??=WingDeckView.create(host,{search:{input:document.getElementById("deck-search-input"),button:document.getElementById("deck-search-first"),matchCase:document.getElementById("deck-search-case"),status:document.getElementById("deck-search-status")}});changed=state.deckView.setText(text);
  }else if(host.textContent!==text){host.textContent=text;changed=true;}
  document.getElementById("deck-path").textContent=path||"REFERENCE deck";
  if(changed||!state.deckUrl){
    if(state.deckUrl)URL.revokeObjectURL(state.deckUrl);
    state.deckUrl=URL.createObjectURL(new Blob([text],{type:"text/plain;charset=utf-8"}));
  }
  const download=document.getElementById("deck-download");download.href=state.deckUrl;download.download=(path||"wing.bdf").split(/[\\/]/).pop();
}

function refreshDeckMetadata() {
  const deck = state.lastDeck, host = document.getElementById("deck-metadata"), status = document.getElementById("deck-status");
  if (!deck || !host || !status) {const tab=document.getElementById("tab-deck");tab?.classList.remove("deck-current");tab?.classList.add("deck-stale");return;}
  document.getElementById('deck-download').hidden=!!deck.disk_results;
  if(deck.disk_results){host.textContent=state.diskResults?.name||'Archived results';status.textContent='The input deck is not embedded in .jfem binary results. Open the source Study or deck to inspect it.';status.classList.remove('deck-stale');return;}
  host.textContent = [deck.solution, deck.created_at ? "Created " + new Date(deck.created_at).toLocaleString() : "",
    deck.source, deck.input_path ? "Input: " + deck.input_path : ""].filter(Boolean).join(" · ");
  const importedSnapshot=deck.imported_signature!==undefined||deck.source==="Imported Reference source";
  let differs = !!state.importedDeck!==importedSnapshot||!importedSnapshot&&!deck.model_params;
  if(state.importedDeck&&importedSnapshot)differs=deck.imported_signature!==state.importedDeck.signature||!WingImportedAnalysis.matches(deck.imported_analysis,state.importedDeck);
  else if (!state.importedDeck&&!importedSnapshot&&deck.model_params) {
    try { differs = formSignature(deck.model_params) !== formSignature(); } catch (_) { differs = true; }
  }
  const pathKey = path => String(path || "").replace(/\\/g, "/").toLowerCase();
  const otherInput = !importedSnapshot&&!deck.model_params&&!!(deck.input_path && state.inputFile && pathKey(deck.input_path) !== pathKey(state.inputFile));
  status.textContent = "Saved deck snapshot" + (differs || otherInput ? " — " + [differs ? importedSnapshot ? "source deck differs or its identity cannot be verified" : "current model parameters differ" : "", otherInput ? "created from a different input file" : ""].filter(Boolean).join("; ") + "." : ". Later parameter edits do not change this text.");
  status.classList.toggle("deck-stale", differs || otherInput);
  const tab=document.getElementById("tab-deck");
  tab?.classList.toggle("deck-current",!differs&&!otherInput);tab?.classList.toggle("deck-stale",differs||otherInput);
  tab?.setAttribute("title",differs||otherInput?"Deck is out of sync with the current model":"Deck is in sync with the current model");
}

async function loadLastDeck() {
  if(state.diskResults)return;
  if (state.deckLoadPromise) return state.deckLoadPromise;
  const revision = state.deckRevision;
  state.deckLoadPromise = Promise.resolve().then(async () => {
    try {
      const response = await fetch("/api/last_deck", { cache: "no-store" });
      if (!response.ok) throw new Error(await readError(response));
      const payload = await response.json();
      // A completed Write/Run response received while this GET was pending
      // takes precedence over the older snapshot response.
      if (revision !== state.deckRevision) return;
      if (payload.available && payload.deck) showDeck(payload.deck.deck_text, payload.deck.path, payload.deck, { open: false });
    } catch (error) {
      if (!state.lastDeck) {
        const status = document.getElementById("deck-empty-status");
        if (status) status.textContent = "The last saved deck could not be loaded: " + error.message + ". Open the Deck tab to retry.";
      }
    } finally { state.deckLoadPromise = null; }
  });
  return state.deckLoadPromise;
}

function resultTable(value) {
  if (!value || typeof value !== "object") return esc(String(value));
  let rows = "", nested = "";
  for (const [key, item] of Object.entries(value)) {
    if(Array.isArray(item)&&item.some(record=>record&&typeof record==='object'&&!Array.isArray(record))){
      nested+='<details open><summary>'+esc(key.replace(/_/g,' '))+'</summary>'+item.map((record,i)=>'<details open><summary>Group '+(i+1)+'</summary>'+resultTable(record)+'</details>').join('')+'</details>';
    } else if (item && typeof item === "object" && !Array.isArray(item)) {
      nested += "<details open><summary>" + esc(key.replace(/_/g, " ")) + "</summary>" + resultTable(item) + "</details>";
    } else {
      const identifier = /\bIDs?\b|\bGRIDs?\b|\bcomponents\b|(?:^|_)(?:id|grid|grids|refgrid|refc|comps|components)(?:$|_)/i.test(key);
      const valueLabel = value => typeof value === "number" && !identifier ? eng(value,6) : String(value);
      const formatted = Array.isArray(item) ? item.map(valueLabel).join(", ") : valueLabel(item);
      rows += "<tr><td>" + esc(key.replace(/_/g, " ")) + "</td><td>" + esc(formatted) + "</td></tr>";
    }
  }
  return (rows ? "<table>" + rows + "</table>" : "") + nested;
}

function inspectReserveFactorTable(contour,detail,eid){
  return detail?.available?{
    'Reserve factor':WingReserveFactorTableData.formatRF(detail.reserveFactor),
    'Critical load case':detail.caseLabel||'No demand',
    'Failure mode':detail.modeLabel||'No demand',
    'Physical scope':detail.scope,
    ...(detail.propertyScope?{'Applied to':detail.propertyScope}:{}),
    ...(detail.approximation?{'Plate approximation':detail.governingApproximation?'Governing RF uses a 100-term truncated basis; convergence was not achieved.':'Includes 100-term truncated-basis checks; the governing RF may be converged. See assessment notes.'}:{}),
    'Minimum gauge':detail.minimumGauge?.known?(detail.minimumGauge.atMinimum?'All relevant dimensions at minimum':'Above minimum'):'Unknown',
    ...(contour.estimated?{'Assessment':'Fixed-load sizing estimate. Rerun analysis to verify load redistribution and equilibrium.'}:{}),
    ...(detail.noDemand?{'Interpretation':'RF 99 is a no-demand sentinel, not a calculated margin.'}:{}),
    ...(detail.notes?.length?{'Assessment notes':detail.notes.join(' ')}:{}),
  }:{Status:contour.stale?contour.note:detail?.reason||contour.unavailableById.get(eid)||'No applicable complete assessment.',
    ...(!contour.stale&&detail?.notes?.length?{'Assessment details':detail.notes.join(' ')}:{})};
}

function showElement(eid) {
  const element = state.elements.get(eid);
  if (!element) return;
  state.selectedElement = eid;
  state.selectedCoordinate = null;
  state.selectedNode = null;
  const g = element.group;
  const kind = g.card_types?.[eid] || (g.kind === "quad" ? "CQUAD4" : g.kind === "tria" ? "CTRIA3" : g.kind === "rbe3" ? "RBE3" : "CBAR");
  let html = resultTable({ "Element ID": eid, Type: kind, Group: g.name,
    "Property ID": g.pid ?? element.properties?.pid ?? g.properties?.pid ?? "—",
    "GRID IDs": Array.from(element.nodes, (i) => state.nodeIds[i]) });
  if(element.leadingEdgeFallback) html+='<p class="rib-fallback-warning" role="note">Leading-edge rib '+esc(String(element.leadingEdgeFallback.rib))+': flight direction fallback. '+esc(element.leadingEdgeFallback.reason)+'</p>';
  const assessable=['quad','tria','bar','solid'].includes(g.kind);
  const rfInspection=assessable?quickPropertyInspection(eid):null,inspectionContour=rfInspection?.contour;
  if(inspectionContour){
    const request=state.stressReport.getFieldRequest(),scope=request.caseId==='all'?'All eligible load cases':'Load case '+request.caseId;
    html+='<details id="inspect-rf-assessment" open><summary>'+esc(inspectionContour.name)+'</summary><p class="pick-note">'+esc(scope)+(inspectionContour.estimated?' · Fixed-load estimate':'')+'</p>'+resultTable(inspectReserveFactorTable(inspectionContour,rfInspection.detail,eid))+'</details>';
  }else if(rfInspection?.reason)html+='<p id="inspect-rf-assessment" class="pick-note">Reserve factors unavailable: '+esc(rfInspection.reason)+'</p>';
  if(assessable&&state.rfField&&state.rfField.contour.failureMode!=='minimum_rf'){
    const c=contourValues();
    html+='<details open><summary>Displayed field · '+esc(c.name)+'</summary><p class="pick-note">'+esc(c.caseLabel)+'</p>'+resultTable(inspectReserveFactorTable(c,c.detailsById.get(eid),eid))+'</details>';
  }
  let propertyEditReason='',propertyEditable=false;
  if(Number(g.pid)>0&&typeof WingRFPropertyEditor!=='undefined'){
    try{
      const snapshot=reserveFactorPropertyContext(),descriptor=WingRFPropertyEditor.resolve(snapshot,Number(g.pid));
      if(!descriptor.editable)propertyEditReason=descriptor.reason;
      else if(state.parameterLocks?.isLocked(descriptor.parameter))propertyEditReason='Unlock the Properties form before editing this property.';
      else{if(rfInspection?.sourceContext)reserveFactorSourceEditable(rfInspection.sourceContext,snapshot);propertyEditable=true;}
    }catch(error){propertyEditReason=error?.message||String(error);}
    html+='<div class="pick-property-edit"><button type="button" class="mini primary" id="inspect-edit-property"'+(propertyEditable?'':' disabled')+' title="'+esc(propertyEditReason||'Edit this element\'s property. Estimated reserve factors update at fixed analysis loads; rerun the analysis to verify the design.')+'">Edit property P'+esc(String(g.pid))+'</button><p id="inspect-property-edit-status" class="pick-note" role="status">'+esc(propertyEditReason)+'</p></div>';
  }
  if(['quad','tria','bar','solid'].includes(g.kind))html+=state.rfField?.contour?.panelScopeIndex?
    '<p class="pick-note">Cyan outline: inspected panel. White outline: selected element fragment.</p>':
    '<p class="pick-highlight-key"><span><i class="pick-highlight-selected"></i>Cyan glow: picked element</span>'+(Number(g.pid)>0?'<span><i class="pick-highlight-property"></i>Amber: same property P'+esc(String(g.pid))+'</span>':'')+'</p>';
  const sizingProperties=state.rfField?.contour?.panelScopeIndex?.elements.get(eid)?.group?.properties;
  const properties = { ...(sizingProperties || element.properties || g.properties || {}) };
  if (properties.section) {
    properties.section = { ...properties.section };
    // The render polygon duplicates the physical section dimensions and is
    // implementation data rather than a useful picked-element property.
    delete properties.section.polygon_yz_m;
  }
  html += "<details open><summary>"+(sizingProperties&&state.rfField?.contour.estimated?'Edited section properties':'Properties')+" (" + (state.diskResults ? "source deck units" : "SI") + ")</summary>" + resultTable(properties) + "</details>";
  if(g.kind==="bar"){
    const displaySection=WingSections.displaySection(g.properties?.section,/C(?:ON)?ROD/.test(g.name));
    if(displaySection?.equivalent)html+='<p class="pick-note">'+esc(displaySection.display_note)+'</p>';
  }
  if(state.propertyDisplay?.enabled){
    const c=state.propertyDisplay.contour(),value=c.byId.get(eid),label=c.categories?.find(category=>category.value===value)?.label;
    html+='<details open><summary>Displayed property</summary><p>'+esc(c.name)+': '+esc(label??(Number.isFinite(value)?eng(value,6)+' '+c.unit:'Not applicable / unavailable'))+'</p></details>';
  }
  const panel=state.panelIndex?.byElement.get(eid);
  if(panel)html+='<details open><summary>Stiffened panel</summary>'+resultTable({Panel:panel.label,ID:panel.id,Skin:panel.skin,"Rib bay":panel.rib_bay,"Skin PID":panel.shell_pid,...(panel.stringer_model==="shell"?{"Stringer web PID":panel.stringer_web_pid,"Stringer flange PID":panel.stringer_flange_pid??"None (blade only)"}:{"Stringer PID":panel.stringer_pid}),"Skin shell elements":panel.shell_eids.length,"Stringer elements":panel.stringer_eids.length,"Start":panel.start_kind,"End":panel.end_kind})+'</details>';
  if(state.sensitivityMap){
    const contour=state.sensitivityMap.contour,affected=contour.byId.has(eid),effect=contour.effect;
    const row=contour.rowsById?.get(eid);
    const detail=contour.kind==="sensitivity_field"?(row?WingSensitivityResults.propertyLabel(row)+": "+WingResultDisplay.stressText(contour.byId.get(eid),contour.unit,WingSensitivityResults.format)+". Derivative belongs to the attached property; shared elements repeat its value.":"No unambiguous derivative for the selected property family."):
      affected?WingSensitivityResults.propertyLabel(contour.row)+": "+WingSensitivityResults.format(effect.changePercent)+"% property change predicts "+WingResultDisplay.stressText(effect.deltaResponse,effect.responseUnit,WingSensitivityResults.format)+" change in the selected response. This shared effect is not an element-local derivative.":"This element is not governed by the selected property.";
    html+='<details open><summary>Sensitivity</summary><p class="pick-note">'+esc(contour.caseLabel)+"</p><p>"+esc(detail)+"</p></details>";
  }
  if (g.orient && g.kind === "bar") {
    const orient = asF32(g.orient), index = Array.from(groupIds(g)).indexOf(eid);
    html += resultTable({ "Orientation vector": Array.from(orient.slice(3 * index, 3 * index + 3)) });
  }
  const results = state.results && state.results.matches ? (state.results.elementResults || {})[String(eid)] : null;
  if (results) {
    const sourceUnit=results.stress_units||(!state.importedDeck&&!state.diskResults?"Pa":"");
    const displayUnit=WingResultDisplay.stressUnit(sourceUnit).unit||"source stress units";
    html += "<details open><summary>Element results (stress: "+esc(displayUnit)+")</summary><p class=\"pick-note\">" + esc(resultCaseLabel()) + " · "+esc(resultBasisLabel())+" stress. Other quantities show the solved state in their recorded units. Files and CSV retain their recorded units.</p>" + resultTable(WingResultDisplay.stressRecord(results,{sourceUnit,factor:resultDisplayFactor()})) + "</details>";
  } else {
    html += '<p class="pick-note">No element stress/force results available for this element.</p>';
  }
  const allowable=currentMaterialAssessment()?.details.get(eid);
  if(allowable){
    const shown=allowable.reason?{Status:allowable.reason}: {Criterion:allowable.criterion,Material:allowable.material_id,...(allowable.ply?{Ply:allowable.ply}:{}),Face:allowable.face,...(allowable.component?{Component:allowable.component}:{}),"LIMIT demand":allowableDisplayValue(allowable.limit_demand??allowable.demand,allowable.unit),"ULTIMATE strength demand":allowableDisplayValue(allowable.ultimate_demand??allowable.demand,allowable.unit),"Strength safety factor":allowable.assessment_factor??1.5,Allowable:allowableDisplayValue(allowable.allowable,allowable.unit),Utilization:allowable.utilization,"Reserve factor":allowable.reserve_factor??"Unbounded (zero demand)","Margin (reserve factor - 1)":allowable.margin??"Unbounded (zero demand)",Status:allowable.utilization>1?"Limit exceeded":"Within the specified limit"};
    html+='<details open><summary>Material allowable check</summary>'+resultTable(shown)+'</details>';
  }
  const shape = activeShape();
  if (shape) {
    const displacements = {};
    for (const i of element.nodes) displacements["GRID " + state.nodeIds[i]] = Array.from(shape.shape.slice(3 * i, 3 * i + 3), x => eng(x, 5)).join(", ");
    html += "<details><summary>Nodal translations x, y, z (" + (state.activeMode >= 0 ? "normalized mode" : "m") + ")</summary>" + resultTable(displacements) + "</details>";
  }
  document.getElementById("pick-content").innerHTML = html;
  const editProperty=document.getElementById('inspect-edit-property');
  if(editProperty&&propertyEditable)editProperty.onclick=()=>{
    try{openReserveFactorPropertyEditor(Number(g.pid),document,{pickedElementId:eid,assessmentReport:rfInspection?.contour?.report,sourceContext:rfInspection?.sourceContext,onDraftChange:detail=>{
      if(!detail.hasDrafts)queueMicrotask(()=>{if(state.selectedElement===eid&&state.elements.has(eid))showElement(eid);});
    }});}
    catch(error){const status=document.getElementById('inspect-property-edit-status');if(status)status.textContent=error?.message||String(error);}
  };
  document.getElementById("pick-card").hidden = false;
  updateSelection();
}

function updateSelection(positions) {
  state.geometryTools?.refreshSelection(positions);
  if (state.annotations) state.annotations.invalidate();
  if(state.rfField?.contour?.panelScopeIndex&&state.selectedNode===null){
    state.inspectionHighlight?.dispose();state.inspectionHighlight=null;
    state.selectionMesh?.dispose(false,true);state.selectionMesh=null;
    syncPhysicalRFGeometry(positions||currentPositions());return;
  }
  if(state.selectedElement!==null&&typeof WingInspectHighlight!=='undefined')state.inspectionHighlight??=WingInspectHighlight.create({BABYLON,scene:state.scene,state});
  state.inspectionHighlight?.refresh(true);
  if (state.selectedNode !== null && state.baseline) {
    const index = state.selectedNode, dp = positions || currentPositions();
    if (!state.selectionMesh || !state.selectionMesh.metadata?.nodeSelection) {
      if (state.selectionMesh) state.selectionMesh.dispose(false, true);
      state.selectionMesh = BABYLON.MeshBuilder.CreateSphere("picked-node", { diameter: 1, segments: 12 }, state.scene);
      const material = new BABYLON.StandardMaterial("picked-node-material", state.scene);
      material.diffuseColor = color3("#ffe478"); material.emissiveColor = color3("#ffe478");
      material.alpha=.32;material.disableDepthWrite=true;
      state.selectionMesh.material = material; state.selectionMesh.metadata = { nodeSelection: true };
      state.selectionMesh.isPickable = false; state.selectionMesh.renderingGroupId = 2;
    }
    state.selectionMesh.position.copyFrom(vec(dp, index));
    state.selectionMesh.scaling.setAll(Math.max(nodeRadius() * 2.8, state.diag * .006));
    state.selectionMesh.setEnabled(visibleNodeIndices().has(index));
    return;
  }
  const element = state.elements.get(state.selectedElement);
  if (!element || !state.baseline) return;
  if(state.inspectionHighlight&&['quad','tria','bar','solid'].includes(element.group.kind)){
    if(state.selectionMesh)state.selectionMesh.dispose(false,true);
    state.selectionMesh=null;
    return;
  }
  const dp = positions || currentPositions();
  const nodes = element.nodes;
  const pairs = [];
  if(element.group.kind==="solid"){
    element.edgeNodes ||= asI32(WingSolidBoundary.prepare([{eid:element.id,pid:element.group.pid||0,type:element.solidType,nodes:Array.from(nodes)}],state.nodeIds.length).edges.conn);
    pairs.push(...element.edgeNodes);
  } else if (element.group.kind === "rbe3" || element.group.kind === "connection") {
    for (let i = 1; i < nodes.length; i++) pairs.push(nodes[0], nodes[i]);
  } else {
    for (let i = 0; i < (nodes.length === 2 ? 1 : nodes.length); i++) pairs.push(nodes[i], nodes[(i + 1) % nodes.length]);
  }
  if (!state.selectionMesh || state.selectionMesh.metadata !== state.selectedElement) {
    if (state.selectionMesh) state.selectionMesh.dispose(false, true);
    state.selectionMesh = lineMesh("picked-element", dp, new Int32Array(pairs), "#ffffff", 1, false);
    if (!state.selectionMesh) return;
    state.selectionMesh.metadata = state.selectedElement;
    state.selectionMesh.renderingGroupId = 2;
  } else {
    const points = new Float32Array(pairs.length * 3);
    pairs.forEach((node, i) => points.set(dp.subarray(3 * node, 3 * node + 3), 3 * i));
    state.selectionMesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind, points, true);
  }
  const layer = state.layers.get(element.group.name);
  state.selectionMesh.position.copyFromFloats(...(state.panelExplosion?.offsetElement(element.id)||[0,0,0]));
  state.selectionMesh.setEnabled((!layer || layer.visible)&&(!state.rfVisibleElementIds||state.rfVisibleElementIds.has(element.id)));
}

function inspectionMatches(group, filter = document.getElementById("inspect-entity")?.value || "all") {
  if (filter === "all") return true;
  if (filter === "shells") return group.kind === "quad" || group.kind === "tria";
  if (filter === "stringer") return group.kind === "bar" && group.name.startsWith("STRINGER");
  if (filter === "cap") return group.kind === "bar" && group.name === "SPAR_CAPS";
  if (filter === "connection") return group.kind === "connection" || group.kind === "rbe3";
  return group.kind === filter;
}

function rebuildCoordinateControls(){
  const control=document.getElementById('show-coordinate-labels'),select=document.getElementById('coordinate-select'),systems=state.data?.coordinate_systems?.systems||[];
  if(control){control.disabled=!systems.length;control.onchange=()=>{if(control.checked)setLayerVisible('COORDINATE_SYSTEMS',true);syncCoordinateControls();state.annotations?.invalidate();};}
  if(select){
    select.replaceChildren(new Option('Choose a coordinate system…',''));
    const frames=new Map(systems.map(frame=>[Number(frame.id),frame]));
    for(const frame of systems)select.add(new Option('CID '+frame.id+' · '+WingModelEntities.coordinateDescription(frame,frames),String(frame.id)));
    select.onchange=()=>{if(select.value!=='')showCoordinate(Number(select.value));};
  }
  if(control?.checked&&systems.length)setLayerVisible('COORDINATE_SYSTEMS',true);
  syncCoordinateControls();
}

function syncCoordinateControls(){
  const host=document.getElementById('coordinate-inspection'),control=document.getElementById('show-coordinate-labels');
  if(host)host.hidden=!control?.checked;
}

function showCoordinate(cid){
  const frame=state.data?.coordinate_systems?.systems?.find(frame=>frame.id===cid);if(!frame)return false;
  setLayerVisible('COORDINATE_SYSTEMS',true);
  clearInspection();state.selectedCoordinate=cid;
  const select=document.getElementById('coordinate-select');if(select)select.value=String(cid);
  document.getElementById('pick-content').innerHTML=resultTable({'Coordinate ID':cid,Type:WingModelEntities.typeLabel(frame.type),'Source card':frame.card,
    'Defined relative to':WingModelEntities.coordinateReference(frame,new Map(state.data.coordinate_systems.systems.map(row=>[Number(row.id),row]))),
    'Origin (global BASIC)':frame.origin,'Defining x axis (BASIC)':frame.x,'Defining y axis (BASIC)':frame.y,'Defining z axis (BASIC)':frame.z})+
    '<details open><summary>Source definition</summary>'+resultTable(frame.properties||{})+'</details><p class="pick-note">'+esc(state.data.coordinate_systems.note||'')+'</p>';
  document.getElementById('pick-card').hidden=false;state.annotations?.invalidate();return true;
}

function modelVectorAt(values, index) {
  return [values[3 * index + 2], values[3 * index], values[3 * index + 1]];
}

function visibleNodeIndices() {
  const nodes = new Set();
  for (const element of state.elements.values()) if (state.layers.get(element.group.name)?.visible&&(!state.rfVisibleElementIds||state.rfVisibleElementIds.has(element.id)))
    for (const node of element.nodes) nodes.add(node);
  const bayNodes=state.ribBayFilter?.active&&!state.rfField?.request?.onlyBelowOne?state.ribBayFilter.nodes:null;
  if(state.rfVisibleElementIds&&!bayNodes)return nodes;
  for (const marker of state.markers) if (state.layers.get(marker.kind)?.visible) {
    if (marker.kind === "NODES") continue; // Added below, including batched GRIDs.
    for (const node of marker.nodes || [marker.node]) if (!bayNodes || bayNodes.has(node)) nodes.add(node);
  }
  if(state.layers.get("SPC")?.visible)for(const node of state.supportGlyphs?.nodes || [])if(!bayNodes||bayNodes.has(node))nodes.add(node);
  if (state.layers.get("NODES")?.visible) for (let i = 0; i < state.data.nodes.n_structural; i++) if(!bayNodes||bayNodes.has(i))nodes.add(i);
  return nodes;
}

function inspectionDepthTest() {
  if (typeof WingAnnotations === "undefined") return () => false;
  const width = state.engine.getRenderWidth(), height = state.engine.getRenderHeight();
  const viewport = state.camera.viewport.toGlobal(width, height), transform = state.scene.getTransformMatrix();
  let index;
  return (point, kind, id) => {
    if (!index) index = WingAnnotations.buildOcclusionIndex(BABYLON, WingAnnotations.opaqueOccluders(state.scene),
      state.camera, transform, viewport, width, height, width, height, state.diag);
    const p = BABYLON.Vector3.Project(new BABYLON.Vector3(...point), BABYLON.Matrix.IdentityReadOnly, transform, viewport);
    return index.isOccluded({ point, kind, id }, p);
  };
}

function showNode(index) {
  if (!state.baseline || index < 0 || index >= state.nodeIds.length) return false;
  state.selectedElement = null; state.selectedNode = index;state.selectedCoordinate=null;
  const connected = Array.from(state.elements, ([id, e]) => e.nodes.includes(index) ? id : null).filter(id => id !== null);
  const supported = asI32(state.data.spc.nodes).includes(index);
  let html = resultTable({ "Node ID": state.nodeIds[index], Type: "GRID",
    [state.importedDeck ? "Coordinates x, y, z (source units)" : "Coordinates x, y, z (m)"]: modelVectorAt(state.baseline, index),
    "SPC components": supported ? String(state.data.spc.node_components?.[Array.from(asI32(state.data.spc.nodes)).indexOf(index)] || state.data.spc.components || "123").split("").join(", ") : "None",
    "Connected element IDs": connected });
  if(state.importedDeck&&supported){const assignment=state.data.spc.assignments?.find(row=>row.node===index);if(assignment)html+='<details open><summary>Boundary conditions · subcase '+esc(String(state.activeCase))+'</summary>'+resultTable({
    'SPC set':state.data.spc.selected_spc_id??'None','Source sets':assignment.source_sets||[],
    'GRID displacement coordinates (CD)':assignment.coordinate_id??0,'Prescribed values by DOF':assignment.values||{},'Source constraints':assignment.sources||[],
  })+'</details>';}
  const applied = WingGeometryExport.loadsByNode(appliedResultLoads()?.stations).get(index);
  if(applied){
    const values={"Applied force Fx, Fy, Fz (N, global)":applied.force,"Applied moment Mx, My, Mz (Nm, global)":applied.moment};
    if(applied.source_moments_Nm)values["Moment sources (Nm, global)"]=applied.source_moments_Nm;
    if(applied.source_forces_N)values["Force sources (N, global)"]=applied.source_forces_N;
    html+="<details open><summary>Applied loads</summary>"+resultTable(values)+"</details>";
  }
  const shape = activeShape();
  if (shape) {
    const unit = state.activeMode >= 0 ? "normalized mode" : "m";
    const values = { ["Translation x, y, z (" + unit + ") · "+resultBasisLabel()]: Array.from(shape.shape.slice(3 * index, 3 * index + 3)) };
    if (shape.rotation) values["Rotation x, y, z (" + (state.activeMode >= 0 ? "normalized mode" : "rad") + ")"] = modelVectorAt(shape.rotation, index);
    const reactions = state.activeMode < 0 ? state.results?.reactions : null;
    const reactionIndex = supported && reactions ? reactions.nodes.indexOf(index) : -1;
    if (reactionIndex >= 0) {
      values["Constraint force Fx, Fy, Fz (N, global)"] = Array.from(reactions.forces.slice(3 * reactionIndex, 3 * reactionIndex + 3));
      if (reactions.moments) values["Constraint moment Mx, My, Mz (N m, global)"] = Array.from(reactions.moments.slice(3 * reactionIndex, 3 * reactionIndex + 3));
    }
    html += "<details open><summary>Nodal results</summary><p class=\"pick-note\">" + esc(resultCaseLabel()) + "</p>" + resultTable(values) + "</details>";
  } else html += '<p class="pick-note">No matching nodal results are available.</p>';
  document.getElementById("pick-content").innerHTML = html;
  document.getElementById("pick-card").hidden = false;
  updateSelection(); return true;
}

function clearInspection() {
  state.selectedElement = null; state.selectedNode = null;state.selectedCoordinate=null;
  state.inspectionHighlight?.dispose(); state.inspectionHighlight = null;
  if (state.selectionMesh) state.selectionMesh.dispose(false, true);
  state.selectionMesh = null;
  document.getElementById("pick-card").hidden = true;
  document.getElementById("inspect-status").textContent = "Left-click a matching visible entity, or enter its ID.";
  state.annotations?.invalidate();
  state.geometryTools?.refreshSelection();
  if(state.rfField?.contour?.panelScopeIndex)syncPhysicalRFGeometry();
}

function inspectFilterChanged() {
  const filter = document.getElementById("inspect-entity")?.value || "all";
  const element = state.elements.get(state.selectedElement);
  if (state.selectedCoordinate!=null&&filter!=="coordinate" || state.selectedNode !== null && filter !== "nodes" || element && !inspectionMatches(element.group, filter)) {
    clearInspection();
  }
  document.getElementById("inspect-status").textContent = "Left-click a matching visible entity, or enter its ID. Hidden entities can be inspected by ID.";
  state.viewportTools?.syncInspection?.();
}

function inspectById() {
  const id = Number(document.getElementById("inspect-id").value), filter = document.getElementById("inspect-entity").value;
  let found = false;
  if (Number.isInteger(id) && (id > 0 || filter==='coordinate'&&id===0)) {
    if (filter === 'coordinate') found=showCoordinate(id);
    else if (filter === "nodes") found = showNode(state.nodeIds ? state.nodeIds.indexOf(id) : -1);
    else { const element = state.elements.get(id); if (element && inspectionMatches(element.group, filter)) { showElement(id); found = true; } }
  }
  document.getElementById("inspect-status").textContent = found ? "Inspecting " + (filter === "nodes" ? "GRID " : filter==='coordinate'?'coordinate ':'element ') + id : "No matching entity with that ID in the current model.";
}

function pickNode(x, y, {inspect=true,select=true}={}) {
  const positions = currentPositions(); if (!positions) return null;
  const viewport = state.camera.viewport.toGlobal(state.engine.getRenderWidth(), state.engine.getRenderHeight());
  const transform = state.scene.getTransformMatrix(), scaling = state.engine.getHardwareScalingLevel();
  const candidates = [], occluded = inspectionDepthTest();
  for (const index of visibleNodeIndices()) {
    const point = vec(positions, index), p = BABYLON.Vector3.Project(point, BABYLON.Matrix.IdentityReadOnly, transform, viewport);
    const distance = (p.x - x / scaling) ** 2 + (p.y - y / scaling) ** 2;
    if (p.z >= 0 && p.z <= 1 && distance <= (14 / scaling) ** 2) candidates.push({ index, point: point.asArray(), distance, depth: p.z });
  }
  candidates.sort((a,b) => Math.abs(a.distance-b.distance) < .01 ? a.depth-b.depth : a.distance-b.distance);
  const hit = candidates.find(c => !occluded(c.point, "node", state.nodeIds[c.index]));
  if (!hit) return null;
  if(select){showNode(hit.index);if(inspect)expandPanel("pick-card");else document.getElementById("pick-card").hidden=true;}return state.nodeIds[hit.index];
}

function pickElement(x, y, {filter=document.getElementById("inspect-entity")?.value||"all",inspect=true,select=true}={}) {
  if (filter === "nodes") return pickNode(x, y,{inspect,select});
  if(filter==='coordinate'){
    const pick=state.scene.pick(x,y,mesh=>mesh.isEnabled()&&mesh.isVisible&&mesh.isPickable&&mesh.metadata?.coordinateIds);
    const cid=WingModelEntities.pickedCoordinateId(pick);if(cid===undefined)return null;
    if(select){showCoordinate(cid);expandPanel('pick-card');}return cid;
  }
  const eligible = (mesh) => mesh.isEnabled() && mesh.isVisible && mesh.isPickable && mesh.metadata?.feGroup && inspectionMatches(mesh.metadata.feGroup,filter);
  const foreground = !!document.getElementById("show-bars-through")?.checked;
  const occluded = inspectionDepthTest();
  // Give visible coplanar bars a pick target on their skin edge. Hidden bars
  // are rejected unless the user explicitly enabled their through view.
  let pick = state.scene.pick(x, y, (mesh) => eligible(mesh) && isForegroundBar(mesh.metadata.feGroup));
  if (pick?.hit && pick.pickedPoint && !foreground) {
    if (occluded(pick.pickedPoint.asArray(), "element", WingModelEntities.pickedElementId(pick))) pick = null;
  }
  if (!pick || !pick.hit) pick = state.scene.pick(x, y, eligible);
  if (!pick || !pick.hit) return null;
  const mesh = pick.pickedMesh;
  const metadata = mesh.metadata;
  const eid = WingModelEntities.pickedElementId(pick);
  if (pick.pickedPoint && !(foreground && isForegroundBar(metadata.feGroup)) &&
      occluded(pick.pickedPoint.asArray(), "element", eid)) return null;
  if(eid!==undefined){
    const owner=metadata.faceElements?metadata.faceElements[pick.faceId]:Math.floor(pick.faceId/(metadata.facesPerElement||1)),
      key=metadata.rfPanelPartKeys?.[owner],scenePoint=pick.pickedPoint?.asArray(),offset=state.panelExplosion?.active?state.panelExplosion.offsetElement(eid):[0,0,0],
      point=scenePoint?[scenePoint[2]-offset[2],scenePoint[0]-offset[0],scenePoint[1]-offset[1]]:undefined,
      candidates=state.rfField?.contour?.panelScopeIndex?.byElement.get(eid),partKey=key||(candidates?.length===1?candidates[0].key:undefined);
    state.rfPickedPart={eid,scopeKey:partKey,point};
  }
  if (eid !== undefined && select) {
    showElement(eid);if(inspect)expandPanel("pick-card");else document.getElementById("pick-card").hidden=true;
    const card = document.getElementById("pick-card");
    if (inspect&&card.scrollIntoView) card.scrollIntoView({ block: "nearest" });
  }
  return eid;
}

function centerOnNode(x, y) {
  const positions = currentPositions();
  if (!positions) return null;
  const viewport = state.camera.viewport.toGlobal(state.engine.getRenderWidth(), state.engine.getRenderHeight());
  const transform = state.scene.getTransformMatrix();
  // Work in rendered pixels, accounting for high-DPI hardware scaling.
  const scaling = state.engine.getHardwareScalingLevel();
  const px = x / scaling, py = y / scaling;
  const tolerance = 14 / scaling;
  let best = -1, distance = tolerance * tolerance, depth = Infinity;
  for (let i = 0; i < positions.length / 3; i++) {
    const p = BABYLON.Vector3.Project(vec(positions, i), BABYLON.Matrix.IdentityReadOnly, transform, viewport);
    if (p.z < 0 || p.z > 1) continue;
    const d = (p.x - px) ** 2 + (p.y - py) ** 2;
    if (d < distance - 0.01 || (Math.abs(d - distance) < 0.01 && p.z < depth)) {
      best = i; distance = d; depth = p.z;
    }
  }
  if (best >= 0) {
    centerCamera(vec(positions, best));
    log("Centered on GRID " + state.nodeIds[best]);
    return state.nodeIds[best];
  }
  return null;
}

function centerCamera(point) {
  if (typeof WingViewportTools !== "undefined") WingViewportTools.center(state.camera, point);
  else { const {alpha,beta,radius}=state.camera;state.camera.setTarget(point,false,true,true);Object.assign(state.camera,{alpha,beta,radius}); }
  state.annotations?.invalidate();markStudyViewModified();
}

function centerOnSurface(x,y) {
  const pick=state.scene.pick(x,y,mesh=>mesh.isEnabled()&&mesh.isVisible&&mesh.isPickable&&!mesh.metadata?.wingViewHelper);
  if (!pick?.hit||!pick.pickedPoint) return false;
  centerCamera(pick.pickedPoint);return true;
}

function installPicking(canvas) {
  let down = null,sensitivityPickUntil=0;
  canvas.addEventListener("catiazoomstart",()=>{down=null;});
  canvas.addEventListener("pointerdown", (event) => {
    if(event.isPrimary===false){down=null;return;}
    if (state.reference && state.reference.isInteracting()) { down = null; return; }
    if (event.button === 0 || event.button === 1) {
      const c=state.camera;WingViewportTools.stopMotion(c);
      down = { x:event.clientX,y:event.clientY,button:event.button,id:event.pointerId,alpha:c.alpha,beta:c.beta,radius:c.radius,target:c.target.clone() };
    }
    if (event.button === 1) event.preventDefault();
  },true);
  canvas.addEventListener("pointermove",event=>{
    if(down&&down.id===event.pointerId&&Math.hypot(event.clientX-down.x,event.clientY-down.y)>=5)down.dragged=true;
  },true);
  canvas.addEventListener("pointerup", (event) => {
    if (state.reference && state.reference.isInteracting()) { down = null; return; }
    if (!down || down.button !== event.button || down.id !== event.pointerId) { down = null; return; }
    const click = !down.dragged && Math.hypot(event.clientX - down.x, event.clientY - down.y) < 5;
    const start=down;
    down = null;
    if (!click) return;
    // A sub-threshold move is a click, not an orbit. Restore its initial
    // frame even in Inspect/Measure, and discard residual orbit inertia.
    WingViewportTools.stopMotion(state.camera);
    state.camera.setTarget(start.target,false,true,true);
    Object.assign(state.camera,{alpha:start.alpha,beta:start.beta,radius:start.radius});
    state.camera.getViewMatrix(true);
    const rect = canvas.getBoundingClientRect();
    const x = event.clientX - rect.left, y = event.clientY - rect.top;
    if(event.button===0&&workspaceUI.activeTab==='sensitivity'&&!state.sensitivity?.pickTarget()&&performance.now()<sensitivityPickUntil)return;
    if (event.button === 1) { event.preventDefault(); centerOnNode(x, y); }
    else if(state.feEditPicking)acceptFEEditNodePick(x,y);
    else if (state.geometryTools?.active) state.geometryTools.pick(x, y);
    else if(state.data&&workspaceUI.activeTab==='sensitivity'&&state.sensitivity?.pickTarget()){
      const target=state.sensitivity.pickTarget(),id=pickElement(x,y,{filter:target.filter,inspect:false});
      if(state.sensitivity.acceptPick(id))sensitivityPickUntil=performance.now()+500;
    }
    else if (state.data && workspaceUI.activeTab === "inspect") pickElement(x, y);
    else centerOnSurface(x,y);
  });
  canvas.addEventListener("pointercancel", () => { down = null; });
  canvas.addEventListener("dblclick", event => {
    if(workspaceUI.activeTab==='inspect'&&typeof WingRFPropertyPick!=='undefined'){
      state.rfQuickEdit??=WingRFPropertyPick.create({canvas,readContext:reserveFactorPropertyContext,
        readReport:readAvailablePropertyRFReport,
        readState:()=>({activeTab:workspaceUI.activeTab,hasModel:!!state.data,
          busy:!!(state.workspaceBusy||state.busy||state.polling||state.solverStarting||state.meshRequestInFlight||state.loadingInput||state.exportBusy||state.sensitivityBusy),
          exclusivePick:!!(state.feEditPicking||state.geometryTools?.active||state.reference?.isInteracting())}),
        pick:(x,y)=>{
          if(['nodes','coordinate'].includes(document.getElementById('inspect-entity')?.value))return null;
          const eid=pickElement(x,y,{select:false,inspect:false}),element=state.elements.get(eid);
          return element?{eid,pid:element.group.pid,kind:element.group.kind,name:element.group.name,
            scopeKey:state.rfPickedPart?.eid===eid?state.rfPickedPart.scopeKey:undefined,point:state.rfPickedPart?.eid===eid?state.rfPickedPart.point:undefined}:null;
        },onEditProperty:openReserveFactorPropertyEditor,
        onInspect:({eid})=>{showElement(eid);expandPanel('pick-card');},onError:message=>log(message,'warn')});
      if(state.rfQuickEdit.handleDoubleClick(event)){down=null;return;}
    }
    if(workspaceUI.activeTab==='sensitivity'&&(state.sensitivity?.pickTarget()||performance.now()<sensitivityPickUntil))return;
    if(event.button!==0 || !state.data || state.workspaceBusy || state.feEditPicking || state.geometryTools?.active || state.reference?.isInteracting())return;
    const rect=canvas.getBoundingClientRect(),x=event.clientX-rect.left,y=event.clientY-rect.top;
    const hit=state.scene.pick(x,y,mesh=>mesh.isEnabled()&&mesh.isVisible&&mesh.isPickable&&!mesh.metadata?.wingViewHelper);
    if(hit?.hit)return;
    event.preventDefault();down=null;WingViewportTools.stopMotion(state.camera);
    const {alpha,beta}=state.camera;fitView();Object.assign(state.camera,{alpha,beta});
    state.annotations?.invalidate();markStudyViewModified();
  });
  canvas.addEventListener("auxclick", (event) => { if (event.button === 1) event.preventDefault(); });
}

/* --- wiring -------------------------------------------------------------- */

installPanels();
document.getElementById("show-panels").onchange=event=>{setPanelDisplay(event.target.checked);markStudyViewModified();};
document.getElementById("show-panel-ids").onchange=()=>{state.annotations?.invalidate();markStudyViewModified();};
document.getElementById("show-max-displacement").onchange=()=>{state.annotations?.invalidate();markStudyViewModified();};
installWorkspaceNavigation();
installPaneResize();
document.getElementById("btn-study-notes").onclick=()=>{activateWorkspaceTab("summary");document.getElementById("study-note").focus();document.getElementById("study-notes-panel").scrollIntoView({block:"nearest"});};
document.getElementById("study-note").addEventListener("input",markStudyModified);
for (const eventName of ["input","change"]) document.addEventListener(eventName,event=>{
  const id=event.target?.id || "";
  if (event.target?.disabled) return;
  if ((typeof WingWorkspace!=="undefined" && WingWorkspace.CONTROL_IDS.includes(id)) || id.startsWith("layer-") || id==="planform-input-method" || id.startsWith("planform-dimension-")) markStudyViewModified();
  if (id==="planform-input-method" || id.startsWith("planform-dimension-")) updateAnalysisValidity();
});
document.addEventListener("click",event=>{if(event.target?.closest?.("#lock-planform,#lock-mesh"))markStudyViewModified();});
document.addEventListener("svgviewchange", () => markStudyViewModified());
document.getElementById("btn-max-drawing").onclick = () => {
  setWorkspaceMaximized(workspaceUI.maximizedTab === workspaceUI.activeTab ? null : workspaceUI.activeTab);
  markStudyViewModified();
};
document.getElementById("btn-open-plan-view").onclick = () => { installDimensionedPlanView(); state.planView?.open(); };
document.getElementById("btn-quick-help").onclick = () => openHelp("workflow");
document.getElementById("btn-close-help").onclick = () => {
  const dialog = document.getElementById("help-dialog");
  if (dialog.close) dialog.close(); else dialog.hidden = true;
};
document.getElementById("help-dialog").onclick = (event) => {
  if (event.target === document.getElementById("help-dialog")) document.getElementById("btn-close-help").click();
};
document.getElementById("btn-max-log").onclick = () => {
  expandPanel("log-wrap");
  setLogMaximized(!document.getElementById("log-wrap").classList.contains("maximized"));
};
document.getElementById("btn-max-deck").onclick = () => {
  expandPanel("deck-panel");
  setWorkspaceMaximized(workspaceUI.maximizedTab === "deck" ? null : "deck");
};
document.getElementById("btn-max-aerostudy").onclick = () => setWorkspaceMaximized(workspaceUI.maximizedTab === "aerostudy" ? null : "aerostudy");
document.getElementById("btn-max-potato").onclick = () => setWorkspaceMaximized(workspaceUI.maximizedTab === "potato" ? null : "potato");
document.getElementById("btn-max-loadplots").onclick = () => setWorkspaceMaximized(workspaceUI.maximizedTab === "loadplots" ? null : "loadplots");
document.getElementById("btn-help-loadplots").onclick = () => openHelp("Load plots");
document.getElementById("show-fuel-tank").onchange = event => setLayerVisible("FUEL_TANK", event.target.checked);
document.getElementById("btn-isolate-fuel").onclick = isolateFuelTank;
if (typeof WingPressureLoads !== "undefined") state.pressureDisplay = WingPressureLoads.create({state, addLayer, setLayerVisible, shellMesh, lineMesh, currentPositions,
  fieldColor, contourGradient, updateViewportLegends, eng, markStudyViewModified});
document.getElementById("show-vlm-panel-forces").onchange = event => setLayerVisible("VLM_FORCES", event.target.checked);
document.getElementById("vlm-force-scale").oninput = rebuildVlmForceArrows;
for (const [id, factor] of [["smaller", .5], ["larger", 2]]) document.getElementById("btn-vlm-force-" + id).onclick = () => {
  const input = document.getElementById("vlm-force-scale"), current = Number(input.value);
  input.value = Number(Math.min(100, Math.max(.01, (Number.isFinite(current) && current > 0 ? current : 1) * factor)).toPrecision(6));
  rebuildVlmForceArrows();
};
document.getElementById("btn-close-deck").onclick = () => {
  document.getElementById("deck-panel").hidden = true;
  activateWorkspaceTab(workspaceUI.previousTab === "deck" ? "analysis" : workspaceUI.previousTab);
};
document.getElementById("surface-mode").onchange = () => {
  if (document.getElementById("surface-mode").value === "solid") document.getElementById("show-bars-through").checked = false;
  applySurfaceMode();
};
document.getElementById("show-bars-through").onchange = applyBarDepthPolicy;
document.getElementById("surface-translucency").oninput = ()=>{applySurfaceMode();markStudyViewModified();};
document.getElementById("show-aero-overlay").onchange = (event) => setLayerVisible("AERO_SURFACE", event.target.checked);
document.getElementById("aero-deformed-style").onchange = () => {
  setLayerVisible("AERO_SURFACE",true);
  applyAeroOverlayStyles();syncAeroOverlayControl();updateViewportLegends();state.annotations?.invalidate();markStudyViewModified();
};
document.getElementById("aero-surface-color").oninput=()=>{applyAeroOverlayStyles();markStudyViewModified();};
document.getElementById("show-aero-curvature").onchange=event=>{
  if(event.target.checked)setLayerVisible("AERO_SURFACE",true);
  applyAeroOverlayStyles();updateViewportLegends();markStudyViewModified();
};
document.getElementById("show-shell-axes").onchange = (event) => setLayerVisible("SHELL_AXES", event.target.checked);
document.getElementById("show-material-axes").onchange = event => setLayerVisible("MATERIAL_AXES",event.target.checked);
document.getElementById("show-material-axis-labels").onchange = () => {ensureMaterialAxisLabels();state.annotations?.invalidate();};
document.getElementById("show-bar-axes").onchange = (event) => setLayerVisible("BAR_AXES", event.target.checked);
document.getElementById("background-color").oninput = (event) => applyBackgroundColor(event.target.value);
async function pickModelPath(raw){
  const response=await fetch('/api/import_reference/pick',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(raw)});
  if(!response.ok)throw Error(await readError(response));
  return response.json();
}
function setStudyInformation(open,focus=false){
  const panel=document.getElementById("study-information"),button=document.getElementById("btn-study-information");
  panel.hidden=!open;button.setAttribute("aria-expanded",String(open));
  if(focus)(open?document.getElementById("btn-close-study-information"):button).focus();
}
document.getElementById("btn-study-information").onclick=()=>setStudyInformation(document.getElementById("study-information").hidden,true);
document.getElementById("btn-close-study-information").onclick=()=>setStudyInformation(false,true);
document.addEventListener("pointerdown",event=>{if(!event.target.closest?.("#study-information,#btn-study-information"))setStudyInformation(false);});
document.addEventListener("keydown",event=>{if(event.key==="Escape"&&!document.getElementById("study-information").hidden){event.preventDefault();setStudyInformation(false,true);}});
document.getElementById("inspect-entity").onchange = inspectFilterChanged;
document.getElementById("btn-inspect-id").onclick = inspectById;
document.getElementById("inspect-id").addEventListener("keydown", event => { if (event.key === "Enter") inspectById(); });
document.getElementById("vlm-case-select").onchange = (event) => {selectLoadCase(event.target.value,{preserveSensitivity:true});activateWorkspaceTab("vlm");};
for (const [id, field] of [["mesh", "none"], ["pressure", "pressure"], ["cp", "cp"], ["hide", "hide"]])
  document.getElementById("btn-vlm-" + id).onclick = () => setVlmView(field);
document.getElementById("vlm-show-forces").onchange = (event) => setLayerVisible("AERO_LOADS", event.target.checked);
document.getElementById("vlm-show-moments").onchange = (event) => setLayerVisible("AERO_MOMENTS", event.target.checked);
document.getElementById("beam-style").onchange = applyBeamStyle;
document.getElementById("show-celas-cylinders").onchange = () => { syncSpringStyle(); markStudyViewModified(); };
document.getElementById("celas-radius").onchange = event => { syncSpringStyle();if(!event.target.checkValidity())event.target.reportValidity();markStudyViewModified(); };
document.getElementById("show-rbe3-dofs").onchange = () => { state.annotations?.invalidate?.(); markStudyViewModified(); };
document.getElementById("show-celas-labels").onchange = () => { state.annotations?.invalidate?.(); markStudyViewModified(); };
document.getElementById("show-actuator-stiffness").onchange = () => { state.annotations?.invalidate?.(); markStudyViewModified(); };
document.getElementById("undeformed-color").oninput = () => { syncUndeformedColor(); markStudyViewModified(); };
document.getElementById("shell-geometry").onchange = ()=>{applyShellGeometry();markStudyViewModified();};
for(const id of ["load-case-select", "result-case-select", "geometry-case-select", "mass-case-select", "summary-case-select", "inspect-case-select", "pload-case-select"])
  document.getElementById(id).onchange = (e) => selectLoadCase(e.target.value);
document.getElementById("result-analysis-select").onchange = (e) => selectResultAnalysis(e.target.value);
document.getElementById('result-basis').onchange = ()=>{refreshResultBasis();markStudyViewModified();};
document.getElementById("compare-results").onchange = () => { rebuildComparisonOverlay(); applyDeformation(); updateScaleText(); };
document.getElementById("vlm-field").onchange = () => {
  if (state.vlm) setLayerVisible("VLM_MESH", true);
  applyVlmContour();
};
document.getElementById("node-radius").oninput = updateMarkerRadii;
document.getElementById("marker-radius").oninput = updateMarkerRadii;
document.getElementById("constraint-marker-size").oninput = updateMarkerRadii;
document.getElementById("show-constraint-glow").onchange = () => {const on=document.getElementById('show-constraint-glow').checked;state.supportGlyphs?.setGlow(on);state.constraintFallbackGlow?.setEnabled(on);markStudyViewModified();};
document.getElementById("show-global-axis-labels").onchange = () => {state.annotations?.invalidate();markStudyViewModified();};
document.getElementById("entities-show-all").onclick = () => setModelEntitiesVisible(Array.from(state.layers.keys()), true);
document.getElementById("entities-hide-all").onclick = () => setModelEntitiesVisible(Array.from(state.layers.keys()), false);
document.getElementById("show-ground-plane").onchange = syncViewPlanes;
document.getElementById("show-rib-datums").onchange = () => { syncRibDatums(); state.viewportTools?.syncDisplay(); };
document.getElementById("rib-datum-size").oninput = () => syncRibDatums();
document.getElementById("show-symmetry-plane").onchange = syncViewPlanes;
for (const id of ["ground-plane-z", "ground-grid-spacing"]) {
  document.getElementById(id).oninput = () => syncViewPlanes();
  document.getElementById(id).onchange = () => syncViewPlanes(true);
}
document.getElementById("show-undeformed").onchange = syncResultOverlays;
document.getElementById("show-reference-aero").onchange = syncResultOverlays;
document.getElementById("show-deformed-aero").onchange = event => setLayerVisible("AERO_SURFACE",event.target.checked);
document.getElementById("show-loft-cuts").onchange = () => { syncLoftCuts(); state.viewportTools?.syncDisplay(); };
document.getElementById("model-geometry-notice-close").onclick=()=>{document.getElementById("model-geometry-notice").hidden=true;};
document.getElementById("loft-cut-count").oninput = () => syncLoftCuts();
document.getElementById("loft-cut-count").onchange = () => syncLoftCuts(true);
document.getElementById("loft-cut-color").oninput = () => syncLoftCuts();
document.getElementById("show-reference-loft-cuts").onchange = () => { syncLoftCuts(); state.viewportTools?.syncDisplay(); };
document.getElementById("reference-loft-cut-color").oninput = () => syncLoftCuts();

document.getElementById("btn-create").onclick = createFEM;
document.getElementById("btn-analyze-fem").onclick = analyzeEditedFEM;
document.getElementById("stale-analyze-fem").onclick = runJfem;
document.getElementById("auto-mesh").onchange = autoMeshChanged;
document.getElementById("btn-jfem").onclick = runJfem;
for(const id of ["show-fuel-inertia","show-fuel-cg","fuel-inertia-scale","show-structural-inertia","structural-inertia-scale"]){
  document.getElementById(id).addEventListener("change",()=>{refreshFuelMassProperties();syncLayerGroupControls();markStudyViewModified();});
}
document.getElementById("fuel-mass-show").onclick=()=>{document.getElementById("show-fuel-inertia").checked=true;refreshFuelMassProperties();syncLayerGroupControls();markStudyViewModified();};
document.getElementById("fuel-mass-hide").onclick=()=>{document.getElementById("show-fuel-inertia").checked=false;refreshFuelMassProperties();syncLayerGroupControls();markStudyViewModified();};
document.getElementById("fuel-mass-report").onclick=()=>activateWorkspaceTab("weights");
document.getElementById("btn-stop-jfem").onclick = stopJfem;
document.getElementById("btn-reference").onclick = writeReference;
document.getElementById("btn-save").onclick = saveInput;
document.getElementById("btn-reload").onclick = reloadInput;
if (typeof WingGeometryExport !== "undefined") {
  document.getElementById("export-stl").onclick = () => exportGeometry("stl");
  document.getElementById("export-glb").onclick = () => exportGeometry("glb");
  document.getElementById("export-help").onclick = geometryExportHelp;
}
if (typeof WingSolidCraftExport !== "undefined") {
  state.solidcraftExport = WingSolidCraftExport.create({
    studyEpoch: () => state.studyEpoch,
    document, getParameters: () => collectParams(), activity: activity(), log,
    isImported: () => !!(state.importedDeck || state.diskResults),
    isAvailable: () => state.autoMeshReady && !state.loadingInput && !state.workspaceBusy && state.schema.length > 0,
  });
}
if (typeof WingWorkspace !== "undefined") {
  if (typeof WingRecentStudies !== "undefined") state.recentStudies = WingRecentStudies.create({
    document,
    onPreview:previewStudyComments,
    onOpen:(file,context={})=>loadModelDefinition(file,{recent:true,recentId:context.id,handle:context.source==="snapshot" ? null : context.handle || null}),
    onBrowse:()=>{if(workspaceOperationAvailable())document.getElementById("model-file").click();},
    onError:message=>log(typeof message === "string" ? message : message.message,"warn"),
    onRecorded:info=>{if(info?.id)state.studyRecentId=info.id;},
  });
  const autoRF=document.getElementById('auto-reserve-factors');
  try{autoRF.checked=localStorage.getItem('boxer.autoReserveFactors')==='true';}catch{}
  autoRF.onchange=()=>{try{localStorage.setItem('boxer.autoReserveFactors',String(autoRF.checked));}catch{}};
  document.getElementById('btn-compute-rfs').onclick=computeReserveFactors;
  installAutosave();
  document.getElementById("btn-save-model").onclick = ()=>requestStudySave();
  document.getElementById("btn-save-model-as").onclick = ()=>requestStudySave({saveAs:true});
  document.getElementById("btn-load-model").onclick = () => {
    if (!workspaceOperationAvailable()) return;
    if (state.recentStudies) state.recentStudies.open();
    else document.getElementById("model-file").click();
  };
  document.getElementById("model-file").onchange = async (event) => {
    const file = event.target.files[0]; event.target.value = "";
    const complete=state.startupFileComplete;state.startupFileComplete=null;
    const loaded=await previewStudyComments(file) && await loadModelDefinition(file);complete?.(loaded===true);
  };
  document.getElementById("model-file").addEventListener("cancel",()=>{state.startupChoiceCancelled=true;state.startupFileComplete?.(false);state.startupFileComplete=null;});
  document.getElementById("btn-save-toml").onclick=saveTomlAs;
  document.getElementById("btn-view-toml").onclick=showTomlPreview;
  document.getElementById("btn-load-toml").onclick=()=>{if(workspaceOperationAvailable())document.getElementById("toml-file").click();};
  document.getElementById("toml-file").onchange=async event=>{const file=event.target.files[0];event.target.value="";await loadTomlDefinition(file);};
  document.getElementById("btn-new-study").onclick=newStudy;
  state.referenceImport=WingReferenceImport.create({onImport:loadReferenceSource,scanFolder:async raw=>{
    const response=await fetch('/api/import_reference/folder/scan',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(raw)});
    if(!response.ok)throw Error(await readError(response));return response.json();
  },pickFile:pickModelPath,pickFolder:raw=>pickModelPath({...raw,mode:'folder'}),prepareImporter:async start=>{
    const response=await fetch("/api/import_reference/prepare",{method:start?"POST":"GET",cache:"no-store"});
    if(!response.ok)throw Error(await readError(response));const data=await response.json();
    if(data.stage&&data.stage!==state.importerPreparationStage){state.importerPreparationStage=data.stage;log("Importer preparation +"+Number(data.seconds||0).toFixed(2)+" s: "+data.stage);}
    return data;
  }});
  document.getElementById("btn-read-reference").onclick=()=>state.referenceImport.open();
  document.getElementById("btn-read-abaqus").onclick=()=>state.referenceImport.open({format:"abaqus"});
}
state.summaryExport=WingSummaryExport.create({document,getContext:()=>{
  const current=state.data?.load_cases?.find(item=>Number(item.id)===state.activeCase);
  return {model:state.data?.title||state.importedDeck?.name||state.values["output.title"]||"JFEM-Boxer",
    source:state.studyFile||state.importedDeck?.name||state.inputFile,
    caseLabel:current?"Case "+current.id+(current.label?" · "+current.label:""):"",stale:state.modelDirty};
}});
document.getElementById("btn-clear-results").onclick = clearResults;
document.getElementById('btn-read-results').onclick=()=>{if(workspaceOperationAvailable())document.getElementById('results-file').click();};
document.getElementById('results-file').onchange=async event=>{const file=event.target.files[0];event.target.value='';const complete=state.startupResultsComplete;state.startupResultsComplete=null;const loaded=await loadDiskResults(file);complete?.(loaded===true);};
document.getElementById('results-file').addEventListener('cancel',()=>{state.startupChoiceCancelled=true;state.startupResultsComplete?.(false);state.startupResultsComplete=null;});
document.getElementById("btn-mode-prev").onclick = () => stepMode(-1);
document.getElementById("btn-mode-next").onclick = () => stepMode(1);

document.getElementById("deform-scale").oninput = () => {
  state.realScale = false;
  updateScaleText();
  applyDeformation();
};
document.getElementById("btn-real-scale").onclick = () => setRealScale(true);
document.getElementById("btn-auto-scale").onclick = () => { document.getElementById("deform-scale").value = "0"; setRealScale(false); };
document.getElementById("result-palette").title="Color scale for FE results. Sensitivity and aerodynamic results have independent palette buttons on their legends.";
document.getElementById("result-palette").onchange = event => WingLegends.setPalette("fe",event.target.value);
WingLegends.configure({getPalette:scope=>scope==="pload"?"signed":scope==="sensitivity"||scope==="aero-curvature"?"coolwarm":scope==="properties"?propertyPaletteDefault:"spectrum",
  onLimitsChange:()=>{applyContour();applyVlmContour();state.pressureDisplay?.recolor();applyAeroOverlayStyles();updateViewportLegends();},
  setPalette:(value,scope)=>{if(scope==="fe")document.getElementById("result-palette").value=value;if(scope==="aero-curvature"){applyAeroOverlayStyles();updateViewportLegends();}else if(scope==="vlm")applyVlmContour();else if(scope==="pload"){state.pressureDisplay.recolor();updateViewportLegends();}else applyContour();},onChange:markStudyViewModified,
  palettes:Array.from(document.getElementById("result-palette").options).map(option=>({value:option.value,label:option.textContent,
    gradient:entry=>WingColorScales.gradient(option.value,entry.min??-1,entry.max??1)}))});
document.getElementById("show-support-forces").onchange = event => setLayerVisible("SUPPORT_FORCES", event.target.checked);
document.getElementById("show-support-moments").onchange = event => setLayerVisible("SUPPORT_MOMENTS", event.target.checked);
for(const id of ["show-support-force-values","show-support-moment-values"])document.getElementById(id).onchange=()=>{syncSupportForceControls();state.annotations?.invalidate();markStudyViewModified();};
for(const id of ["show-support-forces","show-support-force-values","show-support-moments","show-support-moment-values"])document.getElementById("results-"+id).onchange=event=>{const control=document.getElementById(id);control.checked=event.target.checked;control.dispatchEvent(new Event("change",{bubbles:true}));};
document.getElementById("support-force-scale").oninput = () => { rebuildSupportForces(); buildLayerPanel(); };
document.getElementById("support-force-diameter").oninput=event=>{const input=event.target,value=Number(input.value);input.setCustomValidity(input.value.trim()!==""&&Number.isFinite(value)&&value>=0?"":"Enter a finite non-negative diameter, or 0 for automatic size.");if(!input.checkValidity())return;rebuildSupportForces();markStudyViewModified();};
for(const id of ["show-support-fx","show-support-fy","show-support-fz","show-support-mx","show-support-my","show-support-mz"])document.getElementById(id).onchange=()=>{rebuildSupportForces();markStudyViewModified();};
document.getElementById("animate").onchange = () => {
  state.phase = Math.PI / 2;
  applyDeformation();
  if(state.propertyDisplay?.enabled)applyContour();
};
document.getElementById("contour-select").onchange = (e) => {
  clearReserveFactorField();
  state.propertyDisplay?.setEnabled(false);
  clearSensitivityMap();
  state.contourIdx = parseInt(e.target.value, 10);
  const selected=contourOptions()[state.contourIdx];
  state.contourPreference=selected ? {kind:selected.kind,name:selected.name} : null;
  applyContour();
};

window.addEventListener("keydown", (e) => {
  if (state.workspaceBusy || !state.autoMeshReady) return;
  if (document.querySelector("dialog[open]")) return;
  if (["INPUT","SELECT","TEXTAREA"].includes(e.target.tagName) || e.target.isContentEditable) return;
  if (e.key === "f") fitView();
  if (e.key === "g") createFEM();
  if (e.key === "j") runJfem();
  if (e.key === "ArrowDown" || e.key === "]") stepMode(1);
  if (e.key === "ArrowUp" || e.key === "[") stepMode(-1);
});

function showStartupStudyNotice(notice) {
  if(!notice?.message)return;
  // Loading progress belongs in the bottom-right activity panel. A second,
  // persistent notification can otherwise outlive the actual load operation.
  if(notice.status!=="failed"){
    document.getElementById("startup-study-notice")?.remove();
    if(notice.status!=="loading")log(notice.message,"good");
    return;
  }
  let panel=document.getElementById("startup-study-notice");
  if(!panel){panel=document.createElement("div");panel.id="startup-study-notice";panel.className="startup-study-notice";panel.setAttribute("role","status");document.body.append(panel);}
  panel.replaceChildren(document.createTextNode(notice.message));panel.dataset.status=notice.status;
  const close=document.createElement("button");close.type="button";close.textContent="×";close.setAttribute("aria-label","Dismiss Study restore notice");close.onclick=()=>panel.remove();panel.append(close);
  if(notice.status!=="loading")log(notice.message,notice.status==="failed"?"err":"warn");
}

function navigateBoxerAssistant(target){
  const id=WingBoxerAppControl.resolveNavigation(target,WORKSPACE_TABS,WORKSPACE_MENUS);
  if(activateWorkspaceTab(id)===false)throw Error('The requested Boxer view is unavailable.');
  return workspaceUI.activeTab;
}

function installBoxerAssistant(){
  if(state.boxerAssistant||typeof WingBoxerAppControl==='undefined'||typeof WingBoxerCommands==='undefined')return state.boxerAssistant;
  state.boxerAssistant=WingBoxerAppControl.create({document,state,log,getSchema:()=>state.schema,
    getWorkspace:()=>({active_tab:workspaceUI.activeTab,title:document.getElementById('workspace-title')?.textContent||''}),
    readParameters:()=>collectParams(),buildForm,parameterEdited,
    hasDrafts:resultsHavePendingDrafts,newStudy,requestStudySave,loadModelDefinition,loadReferenceSource,
    createFEM,runJfem,stopJfem,installAerodynamicStudy,
    navigate:navigateBoxerAssistant,fitView:()=>document.getElementById('btn-fit').click(),
    showElement,showNode,inspectFilterChanged,
    nativeFile:handle=>WingWorkspace.nativeFile(handle,window),
    confirmReplacement:()=>{
      const pending=WingStartupStudy.confirmNewStudy({document,name:state.studyFile});
      const paragraph=document.querySelector('[data-unsaved-study="true"] p');
      if(paragraph)paragraph.textContent=(state.studyFile||'The current Study')+' has unsaved changes. Save them before opening another Study?';
      return pending;
    },
  });
  window.WingBoxerAssistant=state.boxerAssistant;
  return state.boxerAssistant;
}

(async function start() {
  if(typeof WingFormHelp!=="undefined")WingFormHelp.install(document);
  const startup = activity()?.startup;
  try {
  await paintActivity();
  if (typeof BABYLON === "undefined") {
    throw new Error("Babylon.js did not load from web/vendor/babylon.js");
  }
  if (typeof MessagePack === "undefined") {
    throw new Error("the MsgPack decoder did not load from web/vendor/msgpack.min.js");
  }
  activity()?.update(startup, {detail:"Initializing the 3D viewport…"});
  await paintActivity();
  const graphics=await JFEMGraphics.create({canvas:document.getElementById("render"),vendorBase:"vendor/",requireFullPrecisionTransparency:true,
    onStatus:status=>{JFEMGraphics.statusElement()(status);activity()?.update(startup,{detail:status.message+(status.backend==='starting'?'':status.detail?' · '+status.detail:'')});}});
  initScene(graphics.engine);
  if(typeof WingStudyWatermark!=='undefined')state.studyWatermark=WingStudyWatermark.create({document,host:document.getElementById('study-watermark-controls'),onChange:({textChanged})=>{if(textChanged)markStudyModified();else markStudyViewModified();state.planView?.refresh();}});
  log("Babylon.js " + BABYLON.Engine.Version + " ready · " + graphics.backend +
    (graphics.fallbackReason?" fallback: "+graphics.fallbackReason:""),graphics.fallbackReason?"warn":"good");
  await loadInput({deferModel:true,deferReferences:true});
  installBoxerAssistant();
  activity()?.end(startup);if(activity())activity().startup=null;
  meshStatus("Choose a Study to start", "pending");
  let loaded=false,choiceMessage="";
  while(!loaded){
    let openRequest,newIdentification;
    const choice=await WingStartupStudy.choose({recentStudies:state.recentStudies,message:choiceMessage,onChoose:(value,identification)=>{
      if(value==='new')newIdentification=identification;
      // Keep the native file dialog inside the originating user gesture.
      state.startupChoiceCancelled=false;
      if(value==="open")openRequest=state.recentStudies?.choose()||new Promise(resolve=>{state.startupFileComplete=resolve;document.getElementById("model-file").click();});
      if(value==="reference")openRequest=state.referenceImport.open();
      if(value==="abaqus")openRequest=state.referenceImport.open({format:"abaqus"});
      if(value==="results")openRequest=new Promise(resolve=>{state.startupResultsComplete=resolve;document.getElementById('results-file').click();});
    }});
    choiceMessage="";
    if(choice==="new")loaded=await newStudy({identification:newIdentification})===true;
    else if(choice==="open"){loaded=await openRequest;if(!loaded)state.startupChoiceCancelled=true;}
    else if(choice==="reference"){loaded=await openRequest;if(!loaded)state.startupChoiceCancelled=true;}
    else if(choice==="abaqus"){loaded=await openRequest;if(!loaded)state.startupChoiceCancelled=true;}
    else if(choice==="results"){loaded=await openRequest;if(!loaded)state.startupChoiceCancelled=true;}
    else {
      const restored=await state.recentStudies?.restoreLatest({automatic:false,retry:true,onNotice:showStartupStudyNotice});
      loaded=restored?.status==="restored";
      if(!loaded)choiceMessage=restored?.message || "The last Study is unavailable. Choose another file or start a new Study.";
    }
    if(!loaded&&!state.startupChoiceCancelled&&!choiceMessage)choiceMessage=document.getElementById("model-error-text")?.textContent || "The Study could not be loaded. Choose another file or start a new Study.";
  }
  state.autoMeshReady=true;
  state.boxerAssistant?.refresh();
  state.solidcraftExport?.refresh();
  const planButton=document.getElementById("btn-open-plan-view");planButton.disabled=!!state.importedDeck;planButton.dataset.available=String(!state.importedDeck);
  document.getElementById("auto-save").disabled=!!state.diskResults;
  state.autosave?.changed();
  log("Study loaded; JFEM-Boxer is ready.", "good");
  probeJfem();
  loadLastDeck();
  } catch (e) {
    log("Startup failed: " + e.message, "err");
    meshStatus("Startup failed — see Log, then refresh to retry", "invalid");
  } finally {
    activity()?.end(startup);
    if (activity()) activity().startup = null;
  }
})();
