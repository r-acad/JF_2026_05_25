// Surface pressure is independent of the equivalent nodal loads and VLM fields.
// Positions in the viewport are Y,Z,X. Pressure directions arrive in BASIC X,Y,Z.
(function(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.WingPressureLoads = api;
})(globalThis, function() {
  "use strict";
  const contour = "PLOAD_CONTOUR", limitKey = "pload:pressure";
  const xyz = [0,1,2];
  const finite3 = v => v?.length === 3 && v.every(Number.isFinite);
  const scenePoint = v => [v[1],v[2],v[0]];
  const axisNames = ["x","y","z"], axisColors = ["#ff8787","#68e49a","#72baff"];
  const cross = (a,b) => [a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0]];

  function field(rows, nodeCount, setId=null) {
    const faces = [];
    let min = Infinity, max = -Infinity, peak = 0, invalid = 0;
    for (const row of rows) {
      if (setId != null && Number(row.sid) !== setId) continue;
      const {nodes, pressures, direction} = row;
      if (![3,4].includes(nodes?.length) || pressures?.length !== nodes.length ||
          !nodes.every(i => Number.isInteger(i) && i >= 0 && i < nodeCount) ||
          !pressures.every(Number.isFinite) ||
          direction?.length !== 3 || !direction.every(Number.isFinite) || !(Math.hypot(...direction) > 0)) {
        invalid++;
        continue;
      }
      let mean = 0, absolute = 0;
      for (const value of pressures) {
        min = Math.min(min, value);
        max = Math.max(max, value);
        mean += value / pressures.length;
        absolute += Math.abs(value) / pressures.length;
      }
      if (Math.abs(mean) <= 4*Number.EPSILON*absolute) mean = 0;
      peak = Math.max(peak, Math.abs(mean));
      faces.push({row, mean});
    }
    return {faces, min, max, peak, invalid, setId};
  }

  // Neumaier summation retains small residuals in balanced pressure systems.
  function accumulator() {
    const s = [0,0,0], c = [0,0,0], absolute = [0,0,0];
    return {
      add(v) {
        for (const i of xyz) {
          absolute[i] += Math.abs(v[i]);
          const t = s[i] + v[i];
          c[i] += Math.abs(s[i]) >= Math.abs(v[i]) ? (s[i]-t)+v[i] : (v[i]-t)+s[i];
          s[i] = t;
        }
      },
      // Avoid normalizing roundoff into a full-size line after cancellation.
      value: () => xyz.map(i => Math.abs(s[i]+c[i]) <= 8*Number.EPSILON*absolute[i] ? 0 : s[i]+c[i])
    };
  }

  // A nonuniform pressure may exert a couple even when its net force vanishes.
  // Translate the integrated moment at each face centre, avoiding subtraction
  // of large global moments for a model far from the BASIC origin.
  function momentAbout(faces, reference, actions=[]) {
    const moment = accumulator();
    for (const {row} of faces) {
      moment.add(row.moment_center);
      const arm = xyz.map(i => {
        const d = row.center[i]-reference[i];
        return Math.abs(d) <= 2*Number.EPSILON*Math.max(Math.abs(row.center[i]),Math.abs(reference[i])) ? 0 : d;
      });
      moment.add(cross(arm, row.force));
    }
    for (const action of actions) {
      moment.add(action.moment);
      moment.add(cross(xyz.map(i=>action.position[i]-reference[i]),action.force));
    }
    return moment.value();
  }

  function resultants(faces, reference=[0,0,0], nodeIds=[], actions=[]) {
    if (!faces.length && !actions.length) return null;
    const groups = new Map(), total = accumulator();
    for (const {row} of faces) {
      if (!finite3(row.force) || !finite3(row.center) || !finite3(row.moment_center) ||
          !(row.area > 0) || !Number.isFinite(row.area)) return null;
      const key = row.eid ?? "Face " + row.nodes.map(i => nodeIds[i] ?? i+1).sort((a,b)=>a-b).join("/");
      let item = groups.get(key);
      if (!item) {
        item = {eid:row.eid, id:key, nodes:row.nodes, center:row.center, area:row.area, force:row.force};
        groups.set(key,item);
      } else {
        // Several loaded faces or prescribed directions can belong to one EID.
        if (!item.sum) { item.sum = accumulator(); item.sum.add(item.force); }
        item.sum.add(row.force);
        item.nodes = [...new Set([...item.nodes,...row.nodes])];
        item.area += row.area;
        item.center = xyz.map(i => item.center[i]+(row.center[i]-item.center[i])*(row.area/item.area));
      }
    }
    const elements = [...groups.values()];
    for (const e of elements) {
      if (e.sum) { e.force = e.sum.value(); delete e.sum; }
      total.add(e.force);
    }
    elements.sort((a,b) => (a.eid ?? Infinity)-(b.eid ?? Infinity));
    for (const action of actions) total.add(action.force);
    return {elements, force:total.value(), moment:momentAbout(faces,reference,actions), reference};
  }

  // A force defines a line of action, not one unique point. Fix P at the
  // closest point of the central axis to BASIC (0,0,0). A free couple
  // parallel to the force cannot be eliminated by moving the reference.
  function equivalentApplication({force, moment, reference=[0,0,0]}) {
    if (reference.some(v=>v!==0)) {
      const arm = cross(reference,force);
      moment = moment.map((x,i)=>x+arm[i]);
    }
    const scale = Math.max(...force.map(Math.abs));
    if (!scale) return {kind:moment.some(v=>v!==0) ? "couple" : "zero", point:null, residual:moment};
    const u = force.map(v=>v/scale);
    const denominator = u[0]*u[0]+u[1]*u[1]+u[2]*u[2];
    const point = cross(u,moment).map(v=>v===0 ? 0 : (v/denominator)/scale);
    const terms = u.map((v,i)=>v*moment[i]);
    const dot = terms[0]+terms[1]+terms[2];
    const roundoff = 8*Number.EPSILON*terms.reduce((s,v)=>s+Math.abs(v),0);
    const projection = Math.abs(dot)<=roundoff ? 0 : dot/denominator;
    const residual = u.map(v=>v && projection ? v*projection : 0);
    if (!finite3(point) || !finite3(residual))
      return {kind:"unavailable", point:null, residual:moment};
    return {kind:projection ? "wrench" : "force", point, residual};
  }

  // Keep the sign and the scale of the full resultant when hiding axes.
  // These are projections in the FE model's BASIC frame, independent of the
  // integration axis used in the station diagrams.
  function components(totals, modes) {
    const entries = [];
    for (const i of xyz) {
      for (const kind of ["force","moment"]) {
        if (modes[i] !== "both" && modes[i] !== kind) continue;
        const value = totals[kind][i];
        if (!value) continue;
        const vector = [0,0,0];
        vector[i] = value;
        entries.push({kind,axis:axisNames[i],color:axisColors[i],value,vector});
      }
    }
    return entries;
  }

  function create({state, addLayer, setLayerVisible, shellMesh, lineMesh, currentPositions,
                   fieldColor, contourGradient, updateViewportLegends, eng, markStudyViewModified}) {
    const get = id => document.getElementById(id);
    const panel = get("panel-pload"), selector = get("pload-set-select");
    const status = get("pload-status"), warning = get("pload-warning"), filter = get("pload-element-filter");
    const typeInput = get("global-load-type");
    const diagrams = WingGlobalForces.createAxis({get,state,lineMesh,eng,markStudyViewModified});
    let selection=null;
    const inputs = ["x","y","z"].map(axis => get("pload-ref-"+axis));
    function series(name, quantity, checkbox, value, scale, color, size, title) {
      return {name, quantity, check:get("show-pload-"+checkbox), value:get("show-pload-"+value),
        scale:get("pload-"+scale+"-scale"), color, size, title, multiplier:1, entries:[], peak:0};
    }
    const pressure = series("PLOAD_VECTORS","pressure","vectors","values","vector","#ffcf42",.08,"Pressure");
    const force = series("PLOAD_FORCES","force","forces","force-values","force","#56dfff",.12,"Applied force");
    const couple = series("PLOAD_COUPLES","couple","couples","couple-values","couple","#ffaa73",.105,"Applied moment");
    const resultant = series("PLOAD_RESULTANT","resultant","resultant","resultant-values","resultant","#66ee93",.2,"Total force");
    const moment = series("PLOAD_MOMENT","moment","moment","moment-values","moment","#d7a2ff",.17,"Total moment");
    const seriesList = [resultant,moment,force,couple,pressure];
    const showPoint = get("show-global-application-point"), showAxes = get("show-global-reference-axes");
    const colorLines = get("show-global-line-colors"), offsetInput = get("pload-offset");
    let application = null, panelActive = !get("panel-ploads").hidden;
    const guideMeshes = [], guideLabels = [];
    const componentValues = get("show-global-component-values");
    const componentMeshes = [], componentLabels = [];
    const axisModes = axisNames.map((axis,i) => {
      const setting = get("global-vector-"+axis);
      const group = document.createElement("div"), title = document.createElement("strong");
      title.textContent = axis.toUpperCase();
      group.setAttribute("role","radiogroup");
      group.setAttribute("aria-label","Global "+title.textContent+" vectors");
      group.style.setProperty("--axis-color",axisColors[i]);
      group.append(title);
      for (const name of ["Off","Force","Moment","Both"]) {
        const label = document.createElement("label"), radio = document.createElement("input");
        radio.name = setting.id;
        radio.type = "radio";
        radio.value = name.toLowerCase();
        radio.id = setting.id+"-"+radio.value;
        const letters = "F"+axis+" and M"+axis;
        const quantity = name==="Force" ? "F"+axis : name==="Moment" ? "M"+axis : letters;
        radio.title = (name==="Off" ? "Hide " : "Show ")+quantity+" at the moment reference. Other components stay unchanged.";
        radio.onchange = () => {
          if (!radio.checked) return;
          setting.value = radio.value;
          drawComponents();
          sync();
          updateViewportLegends();
          markStudyViewModified();
        };
        label.append(radio,document.createTextNode(name));
        group.append(label);
      }
      get("global-vector-choices").append(group);
      return setting;
    });
    const controls = new Map(seriesList.map(s => [s.name,s.check]));
    controls.set(contour,get("show-pload-contour"));
    let data = null, totals = null, loads = null, page = 0, filtered = [];
    const pageSize = 50;
    const importHint = status.textContent;
    const validInput = el => el.validity.valid && Number.isFinite(el.valueAsNumber);
    const readReference = () => inputs.map(el => validInput(el) ? el.valueAsNumber : 0);

    const sections = WingPressureSections.create({state,lineMesh,currentPositions,getData:()=>data,
      recolorMesh,updateViewportLegends,eng,markStudyViewModified});

    function limits() {
      return WingLegends.resolveLimits(limitKey, data.min, data.max);
    }
    const lineKind = s => s===pressure ? "pressure" : (s===moment || s===couple ? "moment" : "force");
    function lineRange(kind) {
      if (kind==="pressure") return limits();
      let peak=0;
      for (const s of seriesList) if (lineKind(s)===kind && s.check.checked) peak=Math.max(peak,s.peak);
      for (const m of componentMeshes) if (m.metadata?.lineKind===kind) peak=Math.max(peak,m.metadata.magnitude);
      return WingLegends.resolveLimits("pload:"+kind,0,peak);
    }
    function legends() {
      if (!data) return [];
      const list=[], caseLabel=data.label;
      if (data.faces.length && (state.layers.get(contour)?.visible || sections.visible() ||
          (colorLines.checked && pressure.check.checked && pressure.peak))) {
        const {min,max}=limits();
        list.push({kind:"pload",title:"PLOAD · pressure",unit:"force / area",limitKey,min,max,caseLabel,
          gradient:contourGradient(min,max,"pload"),note:sections.visible() ? "Signed section pressures in source deck units" :
            "Signed pressures in deck units · lines use face means"});
      }
      if (colorLines.checked) for (const kind of ["force","moment"]) {
        if (!seriesList.some(s=>lineKind(s)===kind && s.check.checked && s.peak) &&
            !componentMeshes.some(m=>m.metadata.lineKind===kind)) continue;
        const {min,max}=lineRange(kind);
        list.push({kind:"pload-"+kind,paletteKey:"pload",limitKey:"pload:"+kind,min,max,caseLabel,
          title:kind==="force" ? "Force magnitude" : "Moment magnitude",unit:kind==="force" ? "force" : "force × length",
          gradient:contourGradient(min,max,"pload")});
      }
      return list;
    }
    function recolorLines() {
      if (!colorLines.checked || !data) return;
      const ranges=new Map();
      function paint(mesh) {
        const {lineKind:kind,glyphs,magnitude}=mesh.metadata;
        if (!ranges.has(kind)) ranges.set(kind,lineRange(kind));
        const {min,max}=ranges.get(kind);
        const key=WingLegends.getPalette("pload")+"|"+min+"|"+max;
        if (mesh.metadata.scaleKey===key) return;
        const colors=new Float32Array(mesh.getTotalVertices()*4);
        const set=(i,v)=>{
          const rgb=fieldColor(v,min,max,"pload");
          colors.set(rgb,i); colors[i+3]=1;
          colors.set(rgb,i+4); colors[i+7]=1;
        };
        if (glyphs) for (const g of glyphs) set(4*g.first_vertex,g.pressure ?? Math.hypot(...g.vector));
        else set(0,magnitude);
        mesh.updateVerticesData(BABYLON.VertexBuffer.ColorKind,colors);
        mesh.metadata.scaleKey=key;
      }
      for (const s of seriesList) if (s.check.checked)
        for (const mesh of state.layers.get(s.name)?.meshes || []) paint(mesh);
      for (const mesh of componentMeshes) paint(mesh);
    }
    function recolorMesh(mesh) {
      const {min, max} = limits(), {pressures} = mesh.metadata;
      const colors = new Float32Array(4 * pressures.length);
      for (let i=0; i<pressures.length; i++) {
        colors.set(fieldColor(pressures[i], min, max, "pload"), 4*i);
        colors[4*i+3] = 1;
      }
      mesh.updateVerticesData(BABYLON.VertexBuffer.ColorKind, colors);
    }
    function recolor() {
      recolorLines();
      if (!data?.faces.length) return;
      for (const mesh of state.layers.get(contour)?.meshes || []) recolorMesh(mesh);
      sections.recolor();
    }
    function makeContour(layer) {
      // Separate vertices per face preserve jumps across a shared edge.
      for (const count of [3,4]) {
        const batch = data.faces.filter(f => f.row.nodes.length === count);
        if (!batch.length) continue;
        const nodes = new Int32Array(batch.length * count), pressures = new Float64Array(nodes.length);
        for (let i=0; i<batch.length; i++) {
          const row = batch[i].row;
          nodes.set(row.nodes, i*count);
          pressures.set(row.pressures,i*count);
        }
        const points = new Float32Array(nodes.length*3);
        const mesh = shellMesh(contour, points, Int32Array.from(nodes, (_,i)=>i), count, "#ffffff", 1, false);
        mesh.material.zOffset = -2;
        mesh.material.zOffsetUnits = -2;
        mesh.metadata = {nodes, pressures, batch, points};
        layer.meshes.push(mesh);
      }
      for (const mesh of layer.meshes) recolorMesh(mesh);
    }
    function setEntries(s, entries) {
      s.entries = entries;
      s.peak = 0;
      for (const e of entries) s.peak = Math.max(s.peak,Math.hypot(...e.vector));
    }
    function totalEntries() {
      if (!totals) return;
      setEntries(resultant,[{center:totals.reference,vector:totals.force}]);
      setEntries(moment,[{center:totals.reference,vector:totals.moment}]);
    }
    const lineScale = s => s.peak ? s.size * state.diag * s.multiplier / s.peak : 0;
    function overlay(name, points, color, colorable=false) {
      const mesh = lineMesh(name, points, Int32Array.from({length:points.length/3}, (_,i)=>i), color, 1, false, colorable);
      mesh.renderingGroupId = 2;
      mesh.material.depthFunction = BABYLON.Constants.ALWAYS;
      mesh.material.disableDepthWrite = true;
      return mesh;
    }
    function clearComponents() {
      for (const mesh of [...componentMeshes,...guideMeshes]) mesh.dispose(false,true);
      componentMeshes.length = componentLabels.length = guideMeshes.length = guideLabels.length = 0;
    }
    function syncGuides() {
      const visible=panelActive || componentMeshes.length>0 || seriesList.some(s=>s.check.checked || s.value.checked) ||
        controls.get(contour).checked || sections.visible();
      for (const mesh of guideMeshes) mesh.setEnabled(visible);
      state.annotations?.invalidate();
    }
    function drawComponents() {
      clearComponents();
      if (!totals) return;
      const origin=scenePoint(totals.reference);
      if (showAxes.checked) {
        for (const i of xyz) {
          const end=origin.slice(), axis=axisNames[i].toUpperCase();
          end[(i+2)%3]+=.065*state.diag;
          const name="GLOBAL_REFERENCE_"+axis;
          guideMeshes.push(overlay(name,Float32Array.from([...origin,...end]),axisColors[i]));
          guideLabels.push({kind:"pload",id:name,quantity:"reference",point:end,color:axisColors[i],text:axis});
        }
      }
      // Only the moment reference moves with the XYZ inputs.
      if (showPoint.checked && application?.point) {
        const center=scenePoint(application.point), d=.012*state.diag, lines=[];
        for (const i of xyz) {
          const a=center.slice(), b=center.slice();
          a[i]-=d; b[i]+=d; lines.push(...a,...b);
        }
        guideMeshes.push(overlay("GLOBAL_APPLICATION_POINT",Float32Array.from(lines),"#ffda79"));
      }
      for (const entry of components(totals,axisModes.map(el=>el.value))) {
        const {axis,kind,color,vector,value}=entry, isMoment=kind==="moment";
        const scale=lineScale(isMoment ? moment : resultant);
        const tip=scenePoint(vector.map((x,i)=>totals.reference[i]+scale*x));
        const name="GLOBAL_"+kind.toUpperCase()+"_"+axis.toUpperCase();
        const mesh=overlay(name,Float32Array.from([...origin,...tip]),color,colorLines.checked);
        mesh.metadata={lineKind:kind,magnitude:Math.abs(value)};
        componentMeshes.push(mesh);
        componentLabels.push({kind:"pload",id:name,quantity:kind+"-component",component:true,point:tip,color,
          text:(isMoment ? "M" : "F")+axis+" = "+eng(value,5)});
      }
    }
    function makeVectors(layer, s) {
      if (!s.peak) return;
      const scale=lineScale(s), glyphs=[];
      // Two vertices per load, including moments. The first is fixed to the
      // point of application and the second follows the signed vector.
      const offsets=new Float32Array(6*s.entries.length);
      for (const e of s.entries) {
        const [x,y,z]=e.vector;
        if (!(x || y || z)) continue;
        const i=glyphs.length*6;
        offsets[i+3]=y*scale; offsets[i+4]=z*scale; offsets[i+5]=x*scale;
        glyphs.push({...e,first_vertex:i/3,vertex_count:2});
      }
      if (!glyphs.length) return;
      const points=offsets.slice(0,6*glyphs.length);
      const mesh=overlay(s.name,points,s.color,colorLines.checked);
      mesh.metadata={glyphs,multiplier:s.multiplier,points,offsets,lineKind:lineKind(s)};
      layer.meshes.push(mesh);
    }
    // Move the physical centre by the displayed displacement only. The global
    // moment reference (no nodes) always stays at its specified coordinates.
    function anchor(e, positions) {
      const point = scenePoint(e.center);
      if (e.nodes) {
        const delta = state.panelExplosion?.offsetElement(e.eid);
        for (const j of xyz) {
          point[j] += delta?.[j] || 0;
          for (let i=0;i<e.nodes.length;i++) {
            const at=3*e.nodes[i]+j;
            point[j] += (positions[at]-state.baseline[at]) * (e.weights?.[i] ?? 1/e.nodes.length);
          }
        }
      }
      return point;
    }
    function hasLabels() {
      return !!(guideLabels.length && guideMeshes[0]?.isEnabled()) || (componentValues.checked && componentLabels.length>0) ||
        seriesList.some(s => s.value.checked && s.entries.length);
    }
    function labels(positions) {
      const items = componentValues.checked ? componentLabels.slice() : [];
      for (const s of seriesList) {
        if (!s.value.checked) continue;
        const scale = s.check.checked ? lineScale(s) : 0;
        for (const [i,e] of s.entries.entries()) {
          const point = anchor(e,positions);
          if (scale) for (const j of xyz) point[j] += scale*e.vector[(j+1)%3];
          const components = () => "(" + e.vector.map(v => eng(v,5)).join(", ") + ")";
          const text = s === pressure ? "p " + eng(e.pressure,5) :
            (s === force ? "F " + e.id : s === couple ? "M " + e.id : s === resultant ? "ΣF" : "ΣM") + " " + components();
          items.push({kind:"pload",id:s.quantity+i,point,text,color:s.color,quantity:s.quantity});
        }
      }
      if (guideLabels.length && guideMeshes[0]?.isEnabled()) items.push(...guideLabels);
      return items;
    }
    function update(positions, only=null) {
      if (!data || !positions) return;
      if (!only) {
        const hadSections = sections.visible();
        sections.update(positions);
        if (hadSections!==sections.visible()) updateViewportLegends();
      }
      for (const name of controls.keys()) {
        if (only && !only.includes(name)) continue;
        const layer = state.layers.get(name);
        if (!layer?.visible) continue;
        for (const mesh of layer.meshes) {
          const {points, offsets, glyphs, batch} = mesh.metadata;
          if (batch) {
            let i = 0;
            for (const {row} of batch) {
              const delta = state.panelExplosion?.offsetElement(row.eid);
              for (const node of row.nodes) for (let j=0; j<3; j++)
                points[i++] = positions[3*node+j] + (delta?.[j] || 0);
            }
            BABYLON.VertexData.ComputeNormals(points, mesh.surfaceIndices, mesh.surfaceNormals,
              {useRightHandedSystem:state.scene.useRightHandedSystem});
            mesh.updateVerticesData(BABYLON.VertexBuffer.NormalKind, mesh.surfaceNormals);
          } else {
            for (const g of glyphs) {
              const point = anchor(g,positions);
              for (let j=0; j<3; j++) {
                for (let v=g.first_vertex; v<g.first_vertex+g.vertex_count; v++)
                  points[3*v+j] = point[j] + offsets[3*v+j];
              }
            }
          }
          mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind, points, true, false);
        }
      }
    }

    function sync() {
      get("global-components").hidden = !totals;
      for (const setting of axisModes) get(setting.id+"-"+setting.value).checked=true;
      const selected = kind => totals && axisModes.some(el => el.value===kind || el.value==="both");
      for (const [name, control] of controls) {
        const layer = state.layers.get(name);
        control.disabled = !layer;
        control.checked = !!layer?.visible;
        if (!layer?.visible || layer.meshes.length) continue;
        if (name === contour) makeContour(layer);
        else makeVectors(layer,seriesList.find(s => s.name === name));
      }
      for (const s of seriesList) {
        s.value.disabled = !s.entries.length;
        s.scale.disabled = !s.check.checked && !(s===resultant && selected("force")) && !(s===moment && selected("moment"));
      }
      get("global-color-note").hidden=!colorLines.checked;
      recolorLines();
      syncGuides();
    }
    function clear() {
      clearComponents();
      sections.clear();
      diagrams.refresh(null);
      for (const name of controls.keys()) {
        for (const m of state.layers.get(name)?.meshes || []) m.dispose(false,true);
        state.layers.delete(name);
      }
      for (const s of seriesList) setEntries(s,[]);
      data = totals = application = null;
    }
    function redraw(...changed) {
      if (changed.includes(resultant) || changed.includes(moment)) drawComponents();
      for (const s of changed)
        state.layers.get(s.name)?.meshes.splice(0).forEach(m=>m.dispose(false,true));
      sync();
      update(currentPositions(),changed.map(s => s.name));
      updateViewportLegends();
      markStudyViewModified();
    }
    function tableRow(body,id,numbers,digits) {
      const row = body.insertRow();
      row.insertCell().textContent = id;
      for (const n of numbers) {
        const cell = row.insertCell();
        cell.textContent = eng(n,digits);
        cell.title = String(n);
      }
    }
    function showApplication() {
      get("global-application").hidden = !application;
      showPoint.disabled = !application?.point;
      const table = get("global-application-table"), body = table.tBodies[0];
      body.replaceChildren();
      table.hidden = !application?.point;
      const message = get("global-application-status");
      message.textContent = "";
      if (!application) return;
      const {point,residual,kind} = application;
      if (!point) {
        message.textContent = kind==="couple" ? "Pure couple. The net force is zero, so there is no application point. The moment stays at the reference." :
          kind==="zero" ? "The force and moment both vanish. There is no unique application point." :
          "The application point is outside the numerical range. Vectors stay at the reference.";
        return;
      }
      message.textContent = (showPoint.checked ? "The yellow cross marks P. " : "")+
        (kind==="force" ? "P is the zero-moment point closest to the global origin." :
          "No point cancels the entire moment. P is the point on the central axis closest to the global origin. The remaining moment is parallel to the force.");
      for (const i of xyz) tableRow(body,"XYZ"[i],[point[i],residual[i]],7);
    }
    function showTotals() {
      showApplication();
      const body = get("pload-summary").tBodies[0];
      body.replaceChildren();
      const breakdown = get("global-by-type").tBodies[0];
      breakdown.replaceChildren();
      if (!totals) return;
      if (get("global-breakdown").open) {
        for (const {type,rows,loads} of selection.groups.values()) {
          const faces=field(rows,state.baseline.length/3).faces;
          const values=resultants(faces,totals.reference,state.nodeIds,loads);
          if (values) tableRow(breakdown,type,[...values.force,...values.moment],5);
        }
        // Keep authored contributions intact. A datum applies once to each
        // combined field even when several card families share that face.
        if (selection.allFaces?.length) {
          const faces=WingPressureOffset.apply(selection.allFaces,data.offset);
          const correction=faces.map((row,i)=>{
            const raw=selection.allFaces[i];
            const delta=k=>row[k] && raw[k] && xyz.map(j=>row[k][j]-raw[k][j]);
            return {row:{...row,force:delta("force"),moment_center:delta("moment_center")}};
          });
          const values=resultants(correction,totals.reference,state.nodeIds);
          if (values) tableRow(breakdown,"Pressure offset",[...values.force,...values.moment],5);
        }
      }
      const {force:f,moment:m} = totals;
      for (const i of xyz) tableRow(body,"XYZ"[i],[f[i],m[i]],6);
      tableRow(body,"|·|",[Math.hypot(...f),Math.hypot(...m)],6);
    }
    function showPage() {
      const body = get("pload-elements").tBodies[0];
      body.replaceChildren();
      for (const e of filtered.slice(page*pageSize,(page+1)*pageSize))
        tableRow(body,e.id,[...e.force,Math.hypot(...e.force)],5);
      const pages = Math.ceil(filtered.length/pageSize);
      get("pload-page").textContent = pages ? (page+1)+" / "+pages : "No match";
      get("pload-previous").disabled = page === 0;
      get("pload-next").disabled = page+1 >= pages;
      body.closest(".pload-scroll").scrollTop = 0;
    }
    function filterElements() {
      const key = filter.value.trim().toLowerCase();
      const elements = totals?.elements || [];
      filtered = key ? elements.filter(e => String(e.id).toLowerCase().includes(key)) : elements;
      get("pload-element-count").textContent = "("+elements.length+")";
      page = 0;
      showPage();
    }
    function changeReference() {
      if (!totals || !inputs.every(validInput)) return;
      totals.reference = readReference();
      totals.moment = momentAbout(data.faces,totals.reference,selection.loads);
      totalEntries();
      showTotals();
      redraw(resultant,moment);
    }
    function rebuild() {
      clear();
      const raw=selector.value==="all" || /^\d+$/.test(selector.value);
      const setId=raw && selector.value!=="all" ? Number(selector.value) : null;
      const source=raw ? state.data?.source_loads || loads : loads;
      selection = WingGlobalForces.select(source,setId,typeInput.value);
      typeInput.value = selection.type;
      WingGlobalForces.renderTypes(get("global-load-types"),selection,type=>{
        typeInput.value=type;
        selectionChanged();
      });
      const {rows,loads:actions,warnings}=selection;
      // A new Study can select a load case before any FE mesh exists.
      const offset=validInput(offsetInput) ? offsetInput.valueAsNumber : 0;
      const allSets=raw && setId==null;
      // The importer has already merged coincident faces per SID / case.
      // Merge again across SIDs, or after filtering the original card rows.
      const filteredCards=source?.pressure_by_type && selection.groups.get(selection.type)?.rows.length;
      const combined=allSets || filteredCards ? WingPressureOffset.merge(rows) : rows;
      data = field(WingPressureOffset.apply(combined,offset), (state.baseline?.length ?? 0)/3, setId);
      data.offset=offset;
      data.label=allSets ? "All load sets" : raw ? "SID "+setId : "Case "+state.activeCase;
      if (offset && selection.groups.size>1) {
        if (selection.type==="ALL" || selection.type==="PRESSURE") selection.allFaces=combined;
        else {
          const all=(source?.pressure_faces || []).filter(r=>setId==null || r.sid===setId);
          selection.allFaces=allSets ? WingPressureOffset.merge(all) : all;
        }
      }
      const count = data.faces.length, active = !!(count || actions.length);
      if (data.invalid) warnings.push(data.invalid + " invalid pressure faces omitted.");
      panel.hidden = !active;
      get("global-type-panel").hidden = !selection.groups.size;
      get("global-pressure-options").hidden = get("pload-cuts").hidden = !count;
      if (active) {
        totals = resultants(data.faces, readReference(), state.nodeIds,actions);
        setEntries(pressure,data.faces.map(({row,mean}) => ({
          eid:row.eid, nodes:row.nodes, pressure:mean, vector:row.direction.map(x => x*mean),
          center:finite3(row.center) ? row.center : xyz.map(i =>
            row.nodes.reduce((v,n) => v+state.baseline[3*n+(i+2)%3],0)/row.nodes.length)
        })));
        if (totals) {
          const forces=totals.elements.map(e=>({...e,vector:e.force})), couples=[];
          for (const action of actions) {
            const nodes=Number.isInteger(action.node_index) ? [action.node_index] : action.nodes;
            const glyph={id:action.gid!=null ? "G"+action.gid : "E"+action.eid, eid:action.eid,
              nodes,weights:action.weights,center:action.position,type:action.type};
            if (action.force.some(x=>x!==0)) forces.push({...glyph,vector:action.force});
            if (action.moment.some(x=>x!==0)) couples.push({...glyph,vector:action.moment});
          }
          setEntries(force,forces);
          setEntries(couple,couples);
          // Integrate about zero directly. Transport from a distant, editable
          // reference would lose precision or move P along its line.
          const moment0=totals.reference.every(x=>x===0) ? totals.moment : momentAbout(data.faces,[0,0,0],actions);
          application=equivalentApplication({force:totals.force,moment:moment0});
          totalEntries();
          if (totals.elements.some(e => e.eid == null))
            warnings.push("Faces without a unique element ID are listed by grid and included in the totals.");
        } else warnings.push("Reimport the BDF to calculate forces and moments for these pressures.");
        const label = count + (count === 1 ? " face" : " faces");
        for (const s of seriesList) {
          s.multiplier = validInput(s.scale) ? s.scale.valueAsNumber : 1;
          if (s.entries.length) addLayer(s.name,s.title,s.color,String(s.entries.length),[]);
        }
        if (count) addLayer(contour,"PLOAD pressure","#5070c4",label,[]);
        for (const name of controls.keys()) {
          const layer = state.layers.get(name);
          if (layer) layer.visible = !!state.loadLayerVisibility.get(name);
        }
        const parts=[];
        if (actions.length) parts.push(actions.length+(actions.length===1 ? " applied load" : " applied loads"));
        if (count) parts.push(label+" · pressure "+eng(data.min,5)+(data.max===data.min ? "" : " to "+eng(data.max,5)));
        if (allSets || (raw && state.data?.source_loads)) parts.unshift(data.label+" · unscaled source cards");
        if (count && offset) parts.push("pressure offset "+eng(offset,5));
        status.textContent=parts.join(" · ");
      } else {
        status.textContent = state.data?.imported_deck ? "No resolved mechanical loads for this selection." : importHint;
      }
      for (const id of ["pload-ref","pload-totals","global-axis-panel"]) get(id).hidden = !totals;
      get("global-breakdown").hidden = !totals || selection.groups.size<2;
      get("pload-element-details").hidden = !totals?.elements.length;
      warning.hidden = !warnings.length;
      warning.textContent = warnings.join(" ");
      showTotals();
      filterElements();
      drawComponents();
      sync();
      if (active) update(currentPositions());
      if (totals) diagrams.refresh({loads:actions,faces:data.faces,
        label:data.label+" · "+WingGlobalForces.typeLabel(selection.type)+(count && offset ? " · pressure offset "+eng(offset,5) : "")});
    }
    function selectionChanged() {
      rebuild();
      updateViewportLegends();
      markStudyViewModified();
    }
    function refresh(source) {
      const previous=selector.value;
      const changeCase=loads && loads!==source;
      loads=source;
      const catalog=state.data?.source_loads || source;
      const sets=WingGlobalForces.sourceSets(catalog);
      selector.replaceChildren();
      if (sets.length && !source?.pressure_unselected) selector.add(new Option("Active case","case"));
      if (sets.length) selector.add(new Option("All load sets","all"));
      for (const sid of sets) selector.add(new Option("SID " + sid, sid));
      if (source?.pressure_unselected && sets.length) selector.value=String(sets[0]);
      if (!changeCase && [...selector.options].some(o=>o.value===previous)) selector.value=previous;
      get("pload-set-row").hidden = !sets.length;
      rebuild();
    }
    function reset(preserve=false) {
      clear();
      loads = null;
      panel.hidden = true;
      status.textContent = importHint;
      get("global-type-panel").hidden = get("pload-set-row").hidden = warning.hidden = true;
      selection=null;
      if (!preserve) {
        sections.reset();
        diagrams.reset();
        showPoint.checked = showAxes.checked = true;
        colorLines.checked = false;
        offsetInput.value = "0";
        for (const setting of axisModes) setting.value = "off";
        componentValues.checked = false;
        typeInput.value="ALL";
        selector.replaceChildren();
        for (const name of controls.keys()) state.loadLayerVisibility.delete(name);
        for (const input of inputs) input.value = "0";
        for (const s of seriesList) { s.value.checked = false; s.scale.value = "1"; }
        filter.value = "";
      }
      showTotals();
      filterElements();
      sync();
    }
    for (const [name, control] of controls) control.onchange = () => setLayerVisible(name, control.checked);
    selector.onchange = selectionChanged;
    colorLines.onchange = () => redraw(...seriesList);
    showAxes.onchange = showPoint.onchange = () => {
      showApplication();
      drawComponents();
      sync();
      markStudyViewModified();
    };
    offsetInput.oninput = () => { if (validInput(offsetInput)) selectionChanged(); };
    offsetInput.onblur = () => { if (!validInput(offsetInput)) offsetInput.value=String(data?.offset ?? 0); };
    get("pload-offset-reset").onclick = () => { offsetInput.value="0"; selectionChanged(); };
    componentValues.onchange = () => { state.annotations?.invalidate(); markStudyViewModified(); };
    get("global-breakdown").ontoggle = showTotals;
    for (const s of seriesList) {
      s.value.onchange = () => { syncGuides(); markStudyViewModified(); };
      s.scale.oninput = () => {
        if (!validInput(s.scale)) return;
        s.multiplier = s.scale.valueAsNumber;
        redraw(s);
      };
      s.scale.onblur = () => { if (!validInput(s.scale)) s.scale.value = String(s.multiplier); };
    }
    inputs.forEach((input,i) => {
      input.oninput = changeReference;
      input.onblur = () => { if (!validInput(input)) input.value = String(totals?.reference[i] ?? 0); };
    });
    get("pload-reset-reference").onclick = () => {
      for (const input of inputs) input.value = "0";
      changeReference();
    };
    filter.oninput = filterElements;
    get("pload-previous").onclick = () => { page--; showPage(); };
    get("pload-next").onclick = () => { page++; showPage(); };
    function setPanelActive(value) { panelActive=value; syncGuides(); }
    return {refresh, reset, rebuild, update, legends, recolor, sync, labels, hasLabels, setPanelActive,
      summary:()=>totals, sections:sections.snapshot, axis:diagrams.values};
  }
  return {create, field, resultants, momentAbout, components, equivalentApplication};
});
