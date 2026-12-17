/* Portable Studies can include synchronized FEM results;
 * every reference source file and its current placement travel with the model.
 */
(function (root, factory) {
  const api = factory(typeof module === 'object' && module.exports ? require('./reference_import.js') : root.WingReferenceImport,
    typeof module === 'object' && module.exports ? require('./study_watermark.js') : root.WingStudyWatermark,
    typeof module === 'object' && module.exports ? require('./study_results.js') : root.WingStudyResults);
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.WingWorkspace = api;
})(typeof globalThis !== "undefined" ? globalThis : this, function (reference,watermark,studyResults) {
  "use strict";
  const FORMAT = "wingfegen-workspace", VERSION = 1, MAX_BYTES = 256 * 1024 * 1024;
  const MAX_NOTE_LENGTH=20000,MAX_NOTE_ENTRIES=2000;
  const PANEL_IDS = ["sidebar","hud-left","model-card","results-card","pick-card","log-wrap","deck-panel"];
  const LAYER_GROUP_IDS = ["shells","beams","solids","nodes","connections","constraints","aerodynamics","vlm","loads","masses","overlays","aids","coordinates","other"];
  const DRAWING_KEYS = new Set(["shared-plan-reference","movable-surfaces-plan","planform","spars","master-ribs","stringer-layout","leading-edge-ribs","fuel-tank","stringer-section","spar-cap-section","rib-stiffener-section","rib-override-section","airfoil-root","airfoil-tip",...(["upper_skin","lower_skin","spar_web","rib_web","leading_edge_skin","leading_edge_rib","stringer_flange"].map(name=>"material-"+name))]);
  const CONTROL_IDS = ["show-movable-preview","show-movable-hinges","movable-preview-style","surface-mode","surface-translucency","shell-geometry","beam-style","show-bars-through","show-aero-overlay","aero-deformed-style","aero-surface-color","show-aero-curvature","show-loft-cuts","loft-cut-count","loft-cut-color","show-reference-loft-cuts","reference-loft-cut-color","background-color","inspect-entity",
    "show-fuel-inertia","show-fuel-cg","show-fuel-mass-labels","fuel-inertia-scale","show-structural-inertia","structural-inertia-scale","show-material-axes","show-material-axis-labels",
    "node-radius","marker-radius","constraint-marker-size","show-constraint-glow","show-global-axis-labels","celas-radius","show-ground-plane","show-symmetry-plane","ground-plane-z","ground-grid-spacing","show-shell-axes","show-bar-axes","show-node-ids","show-element-ids","show-coordinate-labels","show-rbe3-dofs","show-celas-cylinders","id-label-size",
    "mesh-labels-ribs","mesh-labels-stringers","show-rib-datums","rib-datum-size","vlm-field","pload-vector-scale","pload-set-select",
    "pload-force-scale","pload-resultant-scale","pload-moment-scale","pload-ref-x","pload-ref-y","pload-ref-z",
    "show-pload-values","show-pload-force-values","show-pload-resultant-values","show-pload-moment-values",
    "global-load-type","show-pload-couple-values","pload-couple-scale","global-origin-x","global-origin-y","global-origin-z",
    "global-axis-mode","global-end-x","global-end-y","global-end-z","pload-offset","show-global-line-colors","show-global-reference-axes",
    "global-axis-x","global-axis-y","global-axis-z","global-stations","show-global-axis","global-force-component","global-bending-component",
    "global-vector-x","global-vector-y","global-vector-z","show-global-component-values","global-plots-light","show-global-application-point",
    "show-pload-cuts","show-pload-cut-diagram","show-pload-cut-planes","pload-cut-nx","pload-cut-ny","pload-cut-nz",
    "pload-cut-x","pload-cut-y","pload-cut-z","pload-cut-count","pload-cut-step","pload-cut-scale",
    "show-aero-wakes","aero-wake-length","vlm-force-scale","show-vlm-panel-forces","show-fuel-tank","show-panels","show-panel-ids","result-palette","result-basis","show-support-forces","show-support-force-values","show-support-moments","show-support-moment-values","support-force-scale","support-force-diameter","show-support-fx","show-support-fy","show-support-fz","show-support-mx","show-support-my","show-support-mz",
    "deform-scale","animate","show-max-displacement","show-undeformed","undeformed-color","show-celas-labels","show-actuator-stiffness","show-reference-aero","show-deformed-aero","contour-select","compare-results","auto-mesh","auto-save","show-picked-axes","measure-snap-nodes"];
  const CHECK_IDS = new Set(CONTROL_IDS.filter((id) => id.startsWith("show-") || id.startsWith("mesh-labels-") || ["global-plots-light","animate","auto-mesh","auto-save","compare-results","measure-snap-nodes"].includes(id)));
  const LEGACY_LABEL_IDS = new Set(["mesh-labels-none","mesh-labels-both"]);
  const SELECTS = {"movable-preview-style":["translucent","solid","wireframe","metallic"],"surface-mode":["solid","translucent"],"shell-geometry":["midsurface","thickness"],"beam-style":["lines","sections"],"aero-deformed-style":["auto","wireframe","solid","steel","metallic","translucent"],
    "inspect-entity":["all","nodes","solid","shells","quad","tria","bar","stringer","cap","rbe3","connection","spring","conm2","coordinate"],"vlm-field":["none","pressure","cp"],
    "global-axis-mode":["vector","points"],
    "result-basis":["limit","ultimate"],
    "result-palette":["spectrum","viridis","inferno","coolwarm","grayscale","signed"]};
  const object = (value) => value && typeof value === "object" && !Array.isArray(value);
  function normalizeIdentification(value){
    if(watermark)return watermark.normalize(value);
    if(value==null||object(value)&&value.text===""&&value.visible===false)return{text:"",visible:false};
    throw Error("Study identification requires the updated viewer. Refresh JFEM-Boxer.");
  }
  function isoTime(value,label="save timestamp") {
    if(typeof value!=="string"||!/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value)||!Number.isFinite(Date.parse(value))||new Date(value).toISOString()!==value)
      throw new Error("Invalid "+label+": expected a UTC ISO timestamp.");
    return value;
  }
  function normalizeNotes(value) {
    if(value==null)return{text:"",history:[]};
    if(!object(value)||Object.keys(value).some(key=>!["text","history"].includes(key))||typeof value.text!=="string"||value.text.length>MAX_NOTE_LENGTH||!Array.isArray(value.history)||value.history.length>MAX_NOTE_ENTRIES)
      throw new Error("Invalid Study notes: use text up to "+MAX_NOTE_LENGTH+" characters and a valid saved history.");
    const history=value.history.map(entry=>{
      if(!object(entry)||Object.keys(entry).some(key=>!["text","saved_at"].includes(key))||typeof entry.text!=="string"||!entry.text.trim()||entry.text.length>MAX_NOTE_LENGTH)
        throw new Error("Invalid saved Study note.");
      return{text:entry.text,saved_at:isoTime(entry.saved_at,"note save timestamp")};
    });
    return{text:value.text,history};
  }
  function notesForSave(previous,text,savedAt=new Date().toISOString()) {
    const notes=normalizeNotes(previous);isoTime(savedAt);
    if(typeof text!=="string"||text.length>MAX_NOTE_LENGTH)throw new Error("Study notes must be text up to "+MAX_NOTE_LENGTH+" characters.");
    notes.text=text;
    if(text.trim()&&notes.history.at(-1)?.text!==text){if(notes.history.length>=MAX_NOTE_ENTRIES)throw new Error("Study note history exceeds "+MAX_NOTE_ENTRIES+" entries.");notes.history.push({text,saved_at:savedAt});}
    return notes;
  }
  function triple(value, name, positive = false) {
    if (!Array.isArray(value) || value.length !== 3 || !value.every(Number.isFinite) || positive && value.some((v)=>v<=0))
      throw new Error("Invalid " + name + ": expected three " + (positive ? "positive " : "") + "finite values.");
    return value.slice();
  }
  function bytesToBase64(bytes) {
    let text = "";
    for (let i=0;i<bytes.length;i+=32768) text += String.fromCharCode(...bytes.subarray(i,i+32768));
    return btoa(text);
  }
  function base64ToBytes(text) {
    const padding = typeof text === "string" ? text.indexOf("=") : -1;
    if (typeof text !== "string" || text.length > Math.ceil(MAX_BYTES/3)*4 || text.length%4 || /[^A-Za-z0-9+/=]/.test(text) ||
        padding >= 0 && !["=","=="].includes(text.slice(padding)))
      throw new Error("Invalid or oversized embedded reference data.");
    const binary = atob(text), bytes = new Uint8Array(binary.length);
    for (let i=0;i<binary.length;i++) bytes[i]=binary.charCodeAt(i);
    if (!bytes.length) throw new Error("An embedded reference file is empty.");
    return bytes;
  }
  function migrateReactionControls(view) {
    // Older Studies used the force-named controls for forces AND moments.
    // Only absent new settings inherit those values; explicit split choices win.
    const controls=view.controls||{},layers=view.layers||{};
    if(!Object.hasOwn(controls,"show-support-moments")){
      if(typeof controls["show-support-forces"]==="boolean")controls["show-support-moments"]=controls["show-support-forces"];
      else if(typeof layers.SUPPORT_FORCES==="boolean")controls["show-support-moments"]=layers.SUPPORT_FORCES;
      if(typeof layers.SUPPORT_FORCES==="boolean"&&!Object.hasOwn(layers,"SUPPORT_MOMENTS"))layers.SUPPORT_MOMENTS=layers.SUPPORT_FORCES;
    }
    if(!Object.hasOwn(controls,"show-support-moment-values")&&typeof controls["show-support-force-values"]==="boolean")controls["show-support-moment-values"]=controls["show-support-force-values"];
    // Earlier Studies showed every recovered component with automatic line size.
    for(const id of ["show-support-fx","show-support-fy","show-support-fz","show-support-mx","show-support-my","show-support-mz"])if(!Object.hasOwn(controls,id))controls[id]=true;
    if(!Object.hasOwn(controls,"support-force-diameter"))controls["support-force-diameter"]="0";
    return view;
  }
  function validateView(view) {
    if (!object(view) || !object(view.controls) || !object(view.layers) || !object(view.camera) || !object(view.workspace))
      throw new Error("The model file has incomplete display settings.");
    migrateReactionControls(view);
    for (const [id,value] of Object.entries(view.controls)) {
      if (!CONTROL_IDS.includes(id) && !LEGACY_LABEL_IDS.has(id)) throw new Error("Unsupported display setting: " + id);
      if (CHECK_IDS.has(id) || LEGACY_LABEL_IDS.has(id)) { if (typeof value !== "boolean") throw new Error("Invalid checkbox setting: "+id); }
      else if (typeof value !== "string" || value.length>100) throw new Error("Invalid display setting: "+id);
      if (SELECTS[id] && !SELECTS[id].includes(value)) throw new Error("Invalid display option: "+id);
      if (id === "loft-cut-color" && !/^#[0-9a-f]{6}$/i.test(value)) throw new Error("Invalid loft intersection color.");
      if (id === "reference-loft-cut-color" && !/^#[0-9a-f]{6}$/i.test(value)) throw new Error("Invalid reference intersection color.");
      if (id === "background-color" && !/^#[0-9a-f]{6}$/i.test(value)) throw new Error("Invalid background colour.");
      if (id === "aero-surface-color" && !/^#[0-9a-f]{6}$/i.test(value)) throw new Error("Invalid aerodynamic surface color.");
      if (id === "loft-cut-count" && (value.trim()==="" || !Number.isInteger(Number(value)) || Number(value)<1 || Number(value)>200)) throw new Error("Use a whole number of loft cuts from 1 to 200.");
      if (id === "undeformed-color" && !/^#[0-9a-f]{6}$/i.test(value)) throw new Error("Invalid undeformed model color.");
      if (id === "ground-plane-z" && (value.trim()==="" || !Number.isFinite(Number(value)))) throw new Error("Ground z must be a finite number of metres.");
      if (id === "ground-grid-spacing" && (value.trim()==="" || !Number.isFinite(Number(value)) || Number(value)<=0)) throw new Error("Ground grid spacing must be a finite number greater than zero.");
      if (id === "celas-radius" && (value.trim()==="" || !Number.isFinite(Number(value)) || Number(value)<1e-12 || Number(value)>1e12)) throw new Error("Spring radius must be between 1e-12 and 1e12 model units.");
      if (id === "rib-datum-size" && (value.trim()==="" || !Number.isFinite(Number(value)) || Number(value)<=0)) throw new Error("Rib datum square size must be a finite number greater than zero.");
      if (id === "constraint-marker-size" && (value.trim()==="" || !Number.isFinite(Number(value)) || Number(value)<.1 || Number(value)>10)) throw new Error("Constraint size must be between 0.1 and 10.");
      if (["node-radius","marker-radius","id-label-size","deform-scale"].includes(id) &&
          (value.trim()==="" || !Number.isFinite(Number(value)) || id !== "deform-scale" && Number(value)<0))
        throw new Error("Invalid display number: "+id);
      if (id === "aero-wake-length" && (value.trim()==="" || !Number.isFinite(Number(value)) || Number(value)<.1)) throw new Error("Wake display length must be finite and at least 0.1 spans.");
      if (id === "vlm-force-scale" && (!Number.isFinite(Number(value)) || Number(value)<0.01 || Number(value)>100)) throw new Error("VLM force scale must be between 0.01 and 100.");
      if (/^pload-(vector|force|couple|resultant|moment)-scale$/.test(id) && (!Number.isFinite(Number(value)) || Number(value)<0.01 || Number(value)>100)) throw new Error("Load line scale must be between 0.01 and 100.");
      if (/^pload-ref-[xyz]$/.test(id) && (!value.trim() || !Number.isFinite(Number(value)))) throw new Error("Invalid moment reference coordinate.");
      if (id==="global-load-type" && !/^[A-Z][A-Z0-9 ]{0,31}$/.test(value)) throw new Error("Invalid global load family.");
      if (id==="pload-offset" && (!value.trim() || !Number.isFinite(Number(value)))) throw new Error("Enter a finite pressure offset.");
      if (/^global-(origin|axis|end)-[xyz]$/.test(id) && (!value.trim() || !Number.isFinite(Number(value)))) throw new Error("Invalid global integration axis coordinate.");
      if (id==="global-stations" && (!Number.isInteger(Number(value)) || Number(value)<2 || Number(value)>2001)) throw new Error("Use 2 to 2001 axis stations.");
      if (/^global-vector-[xyz]$/.test(id) && !["off","force","moment","both"].includes(value)) throw new Error("Invalid global vector selection.");
      if (["global-force-component","global-bending-component"].includes(id) &&
          !["magnitude","x","y","z"].includes(value) && !(id==="global-force-component" && value==="shear")) throw new Error("Invalid diagram component.");
      if (id.startsWith("pload-cut-")) {
        const n = Number(value);
        if (!value.trim() || !Number.isFinite(n)) throw new Error("Use finite numbers for all pressure section settings.");
        if (id === "pload-cut-count" && (!Number.isInteger(n) || n < 1 || n > 200)) throw new Error("Use a whole number of pressure sections from 1 to 200.");
        if (id === "pload-cut-step" && n === 0) throw new Error("Pressure section step must be nonzero.");
        if (id === "pload-cut-scale" && (n < 0.01 || n > 100)) throw new Error("Pressure section offset scale must be between 0.01 and 100.");
      }
      if (id === "pload-set-select" && !["","all","case"].includes(value) && !/^\d+$/.test(value)) throw new Error("Invalid load set ID.");
      if (["fuel-inertia-scale","structural-inertia-scale"].includes(id) && (!Number.isFinite(Number(value)) || Number(value)<0.01 || Number(value)>100)) throw new Error("Mass inertia scale must be between 0.01 and 100.");
      if (id === "support-force-scale" && (!Number.isFinite(Number(value)) || Number(value)<0.01 || Number(value)>100)) throw new Error("Constraint-force scale must be between 0.01 and 100.");
      if (id === "support-force-diameter" && (value.trim()==="" || !Number.isFinite(Number(value)) || Number(value)<0)) throw new Error("Constraint-force stem diameter must be finite and non-negative; use 0 for automatic size.");
      if(id==="surface-translucency"&&(value.trim()===""||!Number.isFinite(Number(value))||Number(value)<0||Number(value)>100))throw new Error("Surface translucency must be between 0 and 100 percent.");
    }
    const axisLength = Math.hypot(...["x","y","z"].map(letter=>{
      const fallback=letter==="y" ? 1 : 0;
      return view.controls["global-axis-mode"]==="points"
        ? Number(view.controls["global-end-"+letter] ?? fallback)-Number(view.controls["global-origin-"+letter] ?? 0)
        : Number(view.controls["global-axis-"+letter] ?? fallback);
    }));
    if (!axisLength || !Number.isFinite(axisLength)) throw new Error("Global integration axis must be finite and nonzero.");
    const normal = ["x","y","z"].map(axis => Number(view.controls["pload-cut-n" + axis] ?? (axis === "y" ? 1 : 0)));
    if (normal.every(n => n === 0)) throw new Error("Pressure section normal must be nonzero.");
    if([...LEGACY_LABEL_IDS].some(id=>Object.hasOwn(view.controls,id))){
      const both=view.controls["mesh-labels-both"]===true,off=view.controls["mesh-labels-none"]===true;
      for(const id of ["mesh-labels-ribs","mesh-labels-stringers"])view.controls[id]=both||!off&&view.controls[id]===true;
      for(const id of LEGACY_LABEL_IDS)delete view.controls[id];
    }
    for (const [name,value] of Object.entries(view.layers)) if (!/^[A-Z_0-9]+$/.test(name) || typeof value!=="boolean") throw new Error("Invalid layer visibility.");
    if(view.layerGroups!==undefined&&(!object(view.layerGroups)||Object.entries(view.layerGroups).some(([key,value])=>!LAYER_GROUP_IDS.includes(key)||typeof value!=="boolean")))throw new Error("Invalid entity-list collapse settings.");
    if (view.loadLayers !== undefined && (!object(view.loadLayers) || Object.entries(view.loadLayers).some(([name,value])=>!["AERO_LOADS","AERO_MOMENTS","VLM_MESH","VLM_FORCES","PLOAD_VECTORS","PLOAD_CONTOUR","PLOAD_FORCES","PLOAD_COUPLES","PLOAD_RESULTANT","PLOAD_MOMENT"].includes(name)||typeof value!=="boolean"))) throw new Error("Invalid load-layer display preferences.");
    if(view.ribBayFilter!==undefined){
      const api=typeof WingRibBayFilter!=="undefined"?WingRibBayFilter:typeof require==="function"?require("./rib_bay_filter.js"):null;
      if(!api)throw new Error("Rib-bay filtering requires the updated viewer. Refresh JFEM-Boxer.");
      view.ribBayFilter=api.normalize(view.ribBayFilter);
    }
    const camera=view.camera;
    triple(camera.target,"camera target");
    for (const key of ["alpha","beta","radius"]) if (!Number.isFinite(camera[key])) throw new Error("Invalid camera "+key);
    if (camera.radius<=0) throw new Error("Camera radius must be positive.");
    for (const key of ["fov","minZ","maxZ","orthoLeft","orthoRight","orthoTop","orthoBottom","lowerRadiusLimit","upperRadiusLimit"])
      if (camera[key] !== undefined && !(camera[key] === null && !["fov","minZ","maxZ"].includes(key)) && !Number.isFinite(camera[key])) throw new Error("Invalid camera "+key);
    if (camera.fov !== undefined && !(camera.fov > 0 && camera.fov < Math.PI)) throw new Error("Camera field of view must be between 0 and pi radians.");
    if ((camera.minZ !== undefined || camera.maxZ !== undefined) && !(camera.minZ > 0 && camera.maxZ > camera.minZ)) throw new Error("Camera clip planes must satisfy 0 < near < far.");
    if (camera.lowerRadiusLimit != null && camera.lowerRadiusLimit < 0 || camera.upperRadiusLimit != null && camera.upperRadiusLimit <= 0 ||
        camera.lowerRadiusLimit != null && camera.upperRadiusLimit != null && camera.upperRadiusLimit < camera.lowerRadiusLimit) throw new Error("Invalid camera distance limits.");
    const ortho=[camera.orthoLeft,camera.orthoRight,camera.orthoBottom,camera.orthoTop];
    if (ortho.some(v=>v!=null) && !(ortho.every(Number.isFinite) && camera.orthoLeft < camera.orthoRight && camera.orthoBottom < camera.orthoTop)) throw new Error("Invalid orthographic camera bounds.");
    if (camera.mode !== undefined && ![0,1].includes(camera.mode)) throw new Error("Invalid camera projection mode.");
    const workspace=view.workspace;
    if (typeof workspace.activeTab!=="string" || workspace.activeTab.length>40 || !Number.isFinite(workspace.width) || workspace.width<=0 ||
        typeof workspace.collapsed!=="boolean" || workspace.maximizedTab!==undefined && workspace.maximizedTab!==null && typeof workspace.maximizedTab!=="string") throw new Error("Invalid workspace panel settings.");
    if (workspace.panels !== undefined && (!object(workspace.panels) || Object.entries(workspace.panels).some(([id,value])=>!PANEL_IDS.includes(id)||typeof value!=="boolean"))) throw new Error("Invalid panel visibility settings.");
    if (!Number.isInteger(view.activeCase) || view.activeCase<1) throw new Error("Invalid displayed load case.");
    if (view.editingCase!==undefined&&(!Number.isInteger(view.editingCase)||view.editingCase<1))throw new Error("Invalid edited load case.");
    if (view.resultVariant !== undefined && !["","sol101","sol103","sol105","sol106"].includes(view.resultVariant) &&
        !(typeof view.resultVariant==="string" && /^sensitivity_[A-Za-z0-9_-]{1,180}_sol(?:101|103|105|106)$/.test(view.resultVariant))) throw new Error("Invalid selected result analysis.");
    if (view.contourPreference != null && (!object(view.contourPreference) || Object.keys(view.contourPreference).some(key=>!["kind","name"].includes(key)) || !["none","disp","data"].includes(view.contourPreference.kind) || typeof view.contourPreference.name!=="string" || view.contourPreference.name.length>200)) throw new Error("Invalid selected result quantity.");
    if (view.realScale !== undefined && typeof view.realScale !== "boolean") throw new Error("Invalid deformation scale mode.");
    if (view.fuelTankVisible !== undefined && typeof view.fuelTankVisible !== "boolean") throw new Error("Invalid fuel-tank visibility preference.");
    if (view.parameterLocks !== undefined && (!object(view.parameterLocks) || Object.entries(view.parameterLocks).some(([key,value])=>!["planform","mesh"].includes(key)||typeof value!=="boolean"))) throw new Error("Invalid parameter lock settings.");
    if (view.reference && (!Number.isInteger(view.reference.selectedIndex) || view.reference.selectedIndex < -1 || !["move","rotate","scale","off"].includes(view.reference.mode))) throw new Error("Invalid reference selection settings.");
    if (view.planView !== undefined) {
      const api = typeof WingDimensionedPlanView !== "undefined" ? WingDimensionedPlanView :
        typeof require === "function" ? require("./dimensioned_plan_view.js") : null;
      if (!api) throw new Error("Plan-view images require the updated viewer. Refresh JFEM-Boxer.");
      view.planView = api.validateState(view.planView);
    }
    if (view.planformInputs !== undefined) {
      const settings=view.planformInputs;
      if(!object(settings)||Object.keys(settings).some(key=>key!=="method")||!["area","dimensions"].includes(settings.method)) throw new Error("Invalid planform input method.");
    }
    if (view.drawings !== undefined) {
      if (!object(view.drawings) || Object.keys(view.drawings).some(key => !DRAWING_KEYS.has(key) && !/^airfoil-station-[1-9][0-9]*$/.test(key))) throw new Error("Invalid 2D drawing settings.");
      const api = typeof WingSVGViewport !== "undefined" ? WingSVGViewport : typeof require === "function" ? require("./svg_viewport.js") : null;
      if (!api) throw new Error("2D drawing images require the updated viewer. Refresh JFEM-Boxer.");
      view.drawings = Object.fromEntries(Object.entries(view.drawings).map(([key,value]) => [key,api.validateState(value)]));
    }
    if (view.viewportTools !== undefined && (!object(view.viewportTools) || Object.keys(view.viewportTools).some(key=>key!=="collapsed") || typeof view.viewportTools.collapsed!=="boolean")) throw new Error("Invalid viewport toolbar settings.");
    if (view.panelExplosion !== undefined) {
      const api=typeof WingPanelExplode!=="undefined" ? WingPanelExplode : typeof require==="function" ? require("./panel_explode.js") : null;
      if(!api)throw new Error("Panel explosion settings cannot be validated.");
      view.panelExplosion=api.normalize(view.panelExplosion);
    }
    if (view.lighting !== undefined) {
      const api=typeof WingSceneLighting!=="undefined" ? WingSceneLighting : typeof require==="function" ? require("./scene_lighting.js") : null;
      if(!api)throw new Error("Lighting settings need the updated viewer.");
      view.lighting=api.normalize(view.lighting);
    }
    if(view.propertyDisplay!==undefined){const api=typeof WingPropertyDisplay!=="undefined"?WingPropertyDisplay:typeof require==="function"?require("./property_display.js"):null;
      if(!api)throw new Error("Property colors require the updated viewer.");view.propertyDisplay=api.validateState(view.propertyDisplay);}
    if(view.geometryAppearance!==undefined){const api=typeof WingGeometryDisplay!=="undefined"?WingGeometryDisplay:typeof require==="function"?require("./geometry_display.js"):null;
      if(!api)throw new Error("Geometry appearance requires the updated viewer.");view.geometryAppearance=api.normalize(view.geometryAppearance);}
    if(view.legends!==undefined){const api=typeof WingLegends!=="undefined"?WingLegends:typeof require==="function"?require("./viewport-legends.js"):null;
      if(!api)throw new Error("Color-scale settings require the updated viewer.");view.legends=api.validateState(view.legends);}
    if(view.loadPlots!==undefined){const api=typeof WingLoadPlots!=="undefined"?WingLoadPlots:typeof require==="function"?require("./load_plots.js"):null;
      if(!api)throw new Error("Load-plot settings require the updated viewer.");view.loadPlots=api.validateState(view.loadPlots);}
    if(view.aerodynamics!==undefined){const api=typeof WingAerodynamicStudy!=='undefined'?WingAerodynamicStudy:typeof require==='function'?require('./aerodynamic_study.js'):null;if(!api)throw Error('Aerodynamic settings require the updated viewer.');view.aerodynamics=api.validateState(view.aerodynamics);}
    if(view.potato!==undefined){const api=typeof WingPotatoPlots!=="undefined"?WingPotatoPlots:typeof require==="function"?require("./potato_plots.js"):null;if(!api)throw Error("Potato settings require the updated viewer.");view.potato=api.validateState(view.potato);}
    return view;
  }
  // Sparse older Studies must use current markup defaults for new controls,
  // never whatever happened to be selected in the previously open Study.
  function completeView(value,document) {
    const view=JSON.parse(JSON.stringify(value));validateView(view);
    const controls={};
    for(const id of CONTROL_IDS){const element=document?.getElementById(id);if(!element)continue;
      if(CHECK_IDS.has(id))controls[id]=element.defaultChecked===true;
      else if(element.tagName==="SELECT")controls[id]=Array.from(element.options).find(option=>option.defaultSelected)?.value||element.options[0]?.value||"";
      else controls[id]=element.defaultValue??element.getAttribute?.("value")??"";
    }
    Object.assign(controls,view.controls);
    // Older Studies saved an unchecked, disabled tank control even when no
    // tank existed. A saved physical layer is authoritative; otherwise show a
    // newly defined tank. The explicit preference survives an absent dry tank.
    controls["show-fuel-tank"]=view.fuelTankVisible??view.layers.FUEL_TANK??true;
    view.controls=controls;
    view.editingCase??=1;view.resultVariant??="";view.contourPreference??=null;view.realScale??=false;view.loadLayers??={};view.parameterLocks??={planform:false,mesh:false};
    view.reference??={selectedIndex:-1,mode:"off"};view.drawings??={};view.viewportTools??={collapsed:false};view.planformInputs??={method:"area"};view.legends??={collapsed:{}};
    view.panelExplosion??={enabled:false,origin:"centroid",distance:1};view.layerGroups??={};view.geometryAppearance??={};view.ribBayFilter??={enabled:false,rib:1};
    view.aerodynamics??={settings:{},field:"delta_cp",frame:"wind",vectors:false,wireframe:true,commonScale:true,selected:0};
    view.potato??={selected:null,labels:"none"};
    view.loadPlots??={mode:"distributed",visible:["aerodynamic","structure","fuel","total"]};
    view.camera.mode??=0;view.camera.fov??=.8;
    for(const key of ["orthoLeft","orthoRight","orthoTop","orthoBottom"])view.camera[key]??=null;
    view.workspace.maximizedTab??=null;view.workspace.panels={...Object.fromEntries(PANEL_IDS.map(id=>[id,false])),...view.workspace.panels};
    validateView(view);return view;
  }
  // A different source deck is a new model, not a portable snapshot of the
  // previously open one. Reuse markup defaults without copying its case IDs,
  // hidden entities, result filters, references or enlarged/collapsed panels.
  function newModelView(document) {
    return completeView({controls:{"contour-select":"0","auto-mesh":false},layers:{},activeCase:1,
      camera:{target:[0,0,0],alpha:-Math.PI/4,beta:Math.acos(1/Math.sqrt(3)),radius:12,mode:0},
      workspace:{activeTab:"analysis",width:360,collapsed:false}},document);
  }
  function parse(text) {
    let data; try { data=JSON.parse(text); } catch (_) { throw new Error("Choose a valid .wingfem.json Study file."); }
    return parseObject(data);
  }
  // Validate in-memory definitions without serializing and parsing large native
  // deck/include strings a second time during import or Save Study.
  function parseObject(data) {
    if (!object(data) || data.format!==FORMAT || data.version!==VERSION) throw new Error("Unsupported Study file format or version. Choose a JFEM-Boxer .wingfem.json file.");
    if (!object(data.parameters) || !Array.isArray(data.references)) throw new Error("Study parameters or embedded references are missing.");
    // Legacy panel property keys must retain their original runout boundaries.
    // New Studies receive the schema default (0.75) before being saved.
    if(data.parameters["mesh.stringer_runout_ratio"]===undefined)data.parameters["mesh.stringer_runout_ratio"]=1;
    data.notes=normalizeNotes(data.notes);
    data.identification=normalizeIdentification(data.identification);
    if(data.model_source!==undefined)data.model_source=reference.source(data.model_source);
    if(data.fem_results!==undefined){
      if(!studyResults)throw Error('Refresh JFEM-Boxer to load saved FEM results.');
      data.fem_results=studyResults.normalize(data.fem_results);
    }
    if(data.saved_at!==undefined)isoTime(data.saved_at);
    validateView(data.view);
    let total=0;
    const items=data.references.map((record)=>{
      if (!object(record) || typeof record.source_name!=="string" || !/\.(stl|obj|glb)$/i.test(record.source_name) || record.source_name.length>255)
        throw new Error("Invalid embedded reference filename.");
      if (!["m","mm","cm","inch"].includes(record.units) || !["fe","yup"].includes(record.axis)) throw new Error("Invalid reference units or axes: "+record.source_name);
      triple(record.position_m,"reference position"); triple(record.rotation_deg,"reference rotation"); triple(record.scale,"reference scale",true);
      if (typeof record.visible!=="boolean" || typeof record.wireframe!=="boolean" || !Number.isFinite(record.opacity) || record.opacity<0.03 || record.opacity>1) throw new Error("Invalid reference appearance: "+record.source_name);
      if (record.locked!==undefined && typeof record.locked!=="boolean") throw new Error("Invalid reference placement lock: "+record.source_name);
      if (record.scale_linked!==undefined && typeof record.scale_linked!=="boolean") throw new Error("Invalid reference scale link: "+record.source_name);
      const bytes=base64ToBytes(record.data_base64); total+=bytes.length;
      if (total>MAX_BYTES) throw new Error("Embedded references exceed the 256 MiB portable-file limit.");
      const {data_base64,...metadata}=record;
      return {file:new File([bytes],record.source_name),metadata:{...metadata,locked:record.locked===true,scale_linked:record.scale_linked===true}};
    });
    // Input-relative assets are replaced by the embedded portable references.
    data.parameters["references.items"]=[];
    return {data,items};
  }
  async function snapshot(parameters, references, view, options = {}) {
    // Freeze the definition before reading potentially large reference files.
    const params=JSON.parse(JSON.stringify(parameters));params["references.items"]=[];
    const display=JSON.parse(JSON.stringify(view)),savedAt=isoTime(options.savedAt||new Date().toISOString());
    const notes=normalizeNotes(options.notes);
    const assets=references ? await references.exportPortable() : [];
    const identification=normalizeIdentification(options.identification);
    const data={format:FORMAT,version:VERSION,created_at:options.createdAt||savedAt,saved_at:savedAt,notes,identification,parameters:params,
      references:assets.map(({metadata,bytes})=>({...metadata,data_base64:bytesToBase64(bytes)})),view:display};
    // Apply the same checks on export and import, including the total limit.
    if(options.modelSource)data.model_source=reference.source(options.modelSource);
    if(options.femResults)data.fem_results=studyResults.normalize(options.femResults);
    parseObject(data); return data;
  }
  function captureView(document,state,workspace) {
    const controls={};
    for (const id of CONTROL_IDS) { const el=document.getElementById(id); if (el) controls[id]=CHECK_IDS.has(id) ? el.checked : el.value; }
    // Property-effect previews temporarily change ordinary overlays and
    // animation. Their independent palette is saved in the legends state.
    const preview=state.sensitivityMap?.previous;
    if(preview){controls.animate=preview.animate;}
    // Entities hidden for a moment with the icon bar are saved as the user chose them.
    const hold=state.temporaryHide||{},held=new Set([...(hold.geometry?.layers||[]),...(hold.fe?.layers||[])]);
    for(const id of hold.geometry?.controls||[])if(id in controls)controls[id]=true;
    if(hold.fe?.panels&&"show-panels"in controls)controls["show-panels"]=true;
    const c=state.camera, camera={target:c.target.asArray(),alpha:c.alpha,beta:c.beta,radius:c.radius,mode:c.mode};
    for (const key of ["fov","minZ","maxZ","orthoLeft","orthoRight","orthoTop","orthoBottom","lowerRadiusLimit","upperRadiusLimit"]) camera[key]=c[key]===undefined?null:c[key];
    return {controls,layers:Object.fromEntries(Array.from(state.layers,([name,layer])=>[name,held.has(name)||(preview?.overlays?.get(name)?.visible??state.panelView?.previous.get(name)??layer.visible)])),
      loadLayers:Object.fromEntries(state.loadLayerVisibility || []),layerGroups:Object.fromEntries(state.layerGroupCollapsed||[]),camera,
      activeCase:Number(state.activeCase)||1,editingCase:Number(state.editingCase)||1,
      resultVariant:state.resultVariantPreference || state.results?.variantId || "",
      ...(state.optimization ? {optimization:state.optimization.capture()} : {}),
      contourPreference:state.contourPreference ? {kind:state.contourPreference.kind,name:state.contourPreference.name} : null,
      realScale:state.realScale === true,
      ribBayFilter:state.ribBayFilter?.capture()||{enabled:false,rib:1},
      fuelTankVisible:controls["show-fuel-tank"]!==false,
      parameterLocks:state.parameterLocks?.capture() || {planform:false,mesh:false},
      ...(state.planView ? {planView:state.planView.capture()} : {}),
      ...(typeof WingSVGViewport !== "undefined" ? {drawings:WingSVGViewport.captureAll()} : {}),
      ...(state.planformInputs ? {planformInputs:state.planformInputs.capture()} : {}),
      ...(state.viewportTools ? {viewportTools:state.viewportTools.capture()} : {}),
      ...(state.sceneLighting ? {lighting:state.sceneLighting.capture()} : {}),
      ...(state.panelExplosion ? {panelExplosion:state.panelExplosion.capture()} : {}),
      ...(state.propertyDisplay ? {propertyDisplay:state.propertyDisplay.capture()} : {}),
      geometryAppearance:JSON.parse(JSON.stringify(state.geometryAppearance||{})),
      ...(typeof WingLegends!=="undefined" ? {legends:WingLegends.capture()} : {}),
      aerodynamics:state.aerodynamicStudy?.capture()||{settings:{},field:"delta_cp",frame:"wind",vectors:false,wireframe:true,commonScale:true,selected:0},
      potato:state.potatoPlots?.capture()||{selected:null,labels:"none"},
      loadPlots:state.loadPlots?.capture()||{mode:"distributed",visible:["aerodynamic","structure","fuel","total"]},
      workspace:{activeTab:workspace.activeTab,width:workspace.preferredWidth,collapsed:document.getElementById("sidebar").classList.contains("panel-collapsed"),maximizedTab:workspace.maximizedTab||null,
        panels:Object.fromEntries(PANEL_IDS.filter(id=>document.getElementById(id)).map(id=>[id,document.getElementById(id).classList.contains("panel-collapsed")]))},
      reference:state.reference ? {selectedIndex:state.reference.entries.indexOf(state.reference.active),mode:state.reference.mode} : {selectedIndex:-1,mode:"off"}};
  }
  function applyControls(document,controls) {
    for (const [id,value] of Object.entries(controls)) {
      const el=document.getElementById(id); if (!el) continue;
      if (CHECK_IDS.has(id)) el.checked=value;
      else if(id==="aero-deformed-style"&&value==="steel")el.value="auto";
      else if (el.tagName!=="SELECT" || Array.from(el.options).some((o)=>o.value===value)) el.value=value;
    }
  }
  function filename(title) { return (String(title||"wing").replace(/[^a-z0-9_-]+/gi,"_").replace(/^_+|_+$/g,"")||"wing")+".wingfem.json"; }
  // Call this before the first await in the click handler: Chromium requires
  // transient user activation when opening its filename/folder dialog.
  function requestSaveDestination(kind, name, host = globalThis) {
    if (typeof host.showSaveFilePicker !== "function" || host.isSecureContext === false) return requestNativeDestination(name,host);
    let request;
    try {
      request=host.showSaveFilePicker({id:"wingfegen-"+kind,suggestedName:name,
        types:[{description:kind==="deck" ? "Nastran finite-element model" : kind==="study" ? "JFEM-Boxer Study" : "JFEM-Boxer TOML parameters",
          accept:kind==="deck" ? {"text/plain":[".bdf",".dat",".nas"]} : kind==="study" ? {"application/json":[".wingfem.json"]} : {"text/plain":[".toml"]}}]});
    } catch(error) { request=Promise.reject(error); }
    // Resolve cancellations/errors immediately to avoid an unhandled rejection
    // while the interface yields to paint its busy state.
    return Promise.resolve(request).then(handle=>({method:"picker",handle,name:handle.name}),error=>
      error?.name==="AbortError" ? {cancelled:true} : ["SecurityError","NotAllowedError"].includes(error?.name) ?
        requestNativeDestination(name,host) : {error});
  }
  async function nativeFileRequest(action,body,host=globalThis) {
    if(typeof host.fetch!=="function")return {available:false,reason:"The system file picker is unavailable."};
    const response=await host.fetch("/api/study/"+action,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)});
    if(response.status===404)return {available:false,reason:"The app server needs to be restarted to enable the system file picker."};
    const data=await response.json();
    if(!response.ok||data.ok===false)throw Error(data.error||"The system file operation failed.");
    return data;
  }
  async function requestNativeDestination(name,host,{browserFallback=false}={}) {
    const fallbackKind=/\.(bdf|dat|nas)$/i.test(name)?"deck":/\.toml$/i.test(name)?"toml":"study";
    try{
      const data=await nativeFileRequest("pick",{name},host);
      if(data.cancelled)return {cancelled:true};
      if(data.available!==false)return {method:"native",handle:data.handle,name:data.handle.name,path:data.handle.path};
      if(browserFallback&&typeof host.showSaveFilePicker==="function"&&host.isSecureContext!==false)return requestSaveDestination(fallbackKind,name,host);
      return requestDownloadFallback(name,data.reason||"Neither a browser nor a system Save dialog is available.",host);
    }catch(error){if(browserFallback&&typeof host.showSaveFilePicker==="function"&&host.isSecureContext!==false)return requestSaveDestination(fallbackKind,name,host);return requestDownloadFallback(name,"The system Save dialog is unavailable: "+(error?.message||String(error)),host);}
  }
  function requestDownloadFallback(name,reason,host){
    const accepted=typeof host.confirm==="function"&&host.confirm(reason+"\n\nDownload this file instead? Your browser download settings choose the folder. Enable 'Ask where to save each file' in the browser to select a location. Cancel keeps your changes unsaved.");
    return accepted?{method:"download",name,guidance:"You chose a browser download."}:{cancelled:true};
  }
  const nativeHandle=handle=>handle?.kind==="native-save"&&typeof handle.token==="string";
  const writableHandle=handle=>nativeHandle(handle)||typeof handle?.createWritable==="function";
  function studyLocation({name=null,handle=null,path=null}={}) {
    const fullPath=String(path||handle?.path||"").trim(),filename=String(name||handle?.name||"").trim();
    if(fullPath)return{value:fullPath,fullPath:true,description:"Current Study file on this computer."};
    if(filename)return{value:filename,fullPath:false,description:"Filename only: the browser does not expose its folder path. Use the system Save dialog to choose a destination with a full path."};
    return{value:"",fullPath:false,description:"This Study has not been saved to a file yet. Choose its name and folder when saving."};
  }
  async function nativeFile(handle,host=globalThis){
    const data=await nativeFileRequest("read",{token:handle.token},host);
    if(data.available===false)throw Error(data.reason);
    return new host.File([data.text],data.name,{type:"application/json",lastModified:data.lastModified});
  }
  function downloadText(text,name,type,document) {
    const blob=new Blob([text],{type}),url=URL.createObjectURL(blob),a=document.createElement("a");
    a.href=url;a.download=name;document.body.appendChild(a);a.click();a.remove();setTimeout(()=>URL.revokeObjectURL(url),1000);
  }
  // A normal Save keeps the linked destination. Save as always opens a new
  // chooser. Permission is requested synchronously while click activation is live.
  function requestStudyDestination(name, {handle=null,saveAs=false,preferNative=false} = {}, host=globalThis) {
    if(!saveAs&&nativeHandle(handle))return Promise.resolve({method:"native",handle,name:handle.name||name,path:handle.path});
    if(preferNative)return requestNativeDestination(name,host,{browserFallback:true});
    if (saveAs || !handle || typeof handle.createWritable!=="function") return requestSaveDestination("study",name,host);
    let request;
    try { request=typeof handle.requestPermission==="function" ? handle.requestPermission({mode:"readwrite"}) : "granted"; }
    catch(error) { request=Promise.reject(error); }
    return Promise.resolve(request).then(permission=>permission==="granted" ? {method:"picker",handle,name:handle.name||name} :
      {error:new Error("Write access to the linked Study was not granted. Use Save Study as… to choose another file.")},error=>({error}));
  }
  async function writeDestination(destination,text,type,document,host=globalThis) {
    if (destination.error) throw destination.error;
    if (destination.cancelled) return false;
    if (destination.method==="picker") {
      let writer;
      try { writer=await destination.handle.createWritable();await writer.write(text);await writer.close(); }
      catch(error) { try { await writer?.abort(); } catch(_) {} throw error; }
    } else if(destination.method==="native") {
      const data=await nativeFileRequest("write",{token:destination.handle.token,text},host);
      if(data.available===false)throw Error(data.reason);
    } else downloadText(text,destination.name,type,document);
    return destination;
  }
  function download(data,name,document) {
    downloadText(JSON.stringify(data,null,2),name,"application/json",document);
  }
  return {FORMAT,VERSION,CONTROL_IDS,LAYER_GROUP_IDS,MAX_NOTE_LENGTH,MAX_NOTE_ENTRIES,normalizeNotes,notesForSave,completeView,newModelView,parse,parseObject,snapshot,captureView,applyControls,validateView,migrateReactionControls,bytesToBase64,base64ToBytes,filename,download,requestSaveDestination,requestStudyDestination,writeDestination,downloadText,nativeHandle,writableHandle,studyLocation,nativeFile};
});
