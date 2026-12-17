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
      // Avoid normalizing roundoff into a full-size arrow after cancellation.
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

  // The closest point on the central axis satisfies (P - R) · F = 0.
  // P - R = F × M_R / |F|². Only the moment parallel to F remains at P.
  // Scale by the strongest component first to avoid squaring extreme loads.
  function equivalentApplication({force, moment, reference}) {
    const scale = Math.max(...force.map(Math.abs));
    if (!scale) return {kind:moment.some(v=>v!==0) ? "couple" : "zero", point:null, residual:moment};
    const u = force.map(v=>v/scale);
    const denominator = u[0]*u[0]+u[1]*u[1]+u[2]*u[2];
    const point = cross(u,moment).map((v,i)=>reference[i]+(v/denominator)/scale);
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
    const usePoint = get("show-global-application-point");
    let application = null;
    const displayed = () => application?.point ?
      {reference:application.point, force:totals.force, moment:application.residual} : totals;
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
        radio.title = (name==="Off" ? "Hide " : "Show ")+quantity+" at the displayed resultant point. Other axes and total arrows stay unchanged.";
        radio.onchange = () => {
          if (!radio.checked) return;
          setting.value = radio.value;
          drawComponents();
          sync();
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
    function legend() {
      if (!data?.faces.length || !(state.layers.get(contour)?.visible || sections.visible())) return null;
      const {min, max} = limits();
      return {kind:"pload", title:"PLOAD · surface pressure", unit:"force / area", limitKey, min, max,
        caseLabel:data.setId == null ? "Case " + state.activeCase : "Pressure set " + data.setId,
        gradient:contourGradient(min, max, "pload"), note:sections.visible() ? "Signed section pressures in source deck units" : "Signed corner values in source deck units"};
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
      recolor();
    }
    function setEntries(s, entries) {
      s.entries = entries;
      s.peak = 0;
      for (const e of entries) s.peak = Math.max(s.peak,Math.hypot(...e.vector));
    }
    function totalEntries() {
      if (!totals) return;
      application = usePoint.checked ? equivalentApplication(totals) : null;
      const {reference:center, force:f, moment:m} = displayed();
      setEntries(resultant,[{center,vector:f}]);
      setEntries(moment,[{center,vector:m}]);
    }
    const arrowScale = s => s.peak ? s.size * state.diag * s.multiplier / s.peak : 0;
    function arrowPoints(vector, scale, doubleHead) {
      const arrow = WingLoadGlyphs.vectorArrow(vector, {scale,diag:state.diag});
      if (doubleHead && arrow.length) {
        const shift = arrow[1].map(x => .18*x);
        for (const v of arrow.slice(2)) arrow.push(xyz.map(i => v[i]-shift[i]));
      }
      return arrow;
    }
    function arrowMesh(name, points, color) {
      const mesh = lineMesh(name, points, Int32Array.from({length:points.length/3}, (_,i)=>i), color, 1, false);
      mesh.renderingGroupId = 2;
      mesh.material.depthFunction = BABYLON.Constants.ALWAYS;
      mesh.material.disableDepthWrite = true;
      return mesh;
    }
    function clearComponents() {
      for (const mesh of componentMeshes) mesh.dispose(false,true);
      componentMeshes.length = componentLabels.length = 0;
    }
    function drawComponents() {
      clearComponents();
      if (!totals) return;
      const system = displayed();
      if (application?.point) {
        // The point stays visible with all arrows switched off.
        const center = scenePoint(application.point), d = .012*state.diag, lines = [];
        for (const i of xyz) {
          const a = center.slice(), b = center.slice();
          a[i] -= d; b[i] += d;
          lines.push(...a,...b);
        }
        componentMeshes.push(arrowMesh("GLOBAL_APPLICATION_POINT",Float32Array.from(lines),"#ffda79"));
      }
      // Like the resultant, the origin is fixed in the undeformed model.
      for (const entry of components(system,axisModes.map(el=>el.value))) {
        const {axis,kind,color,vector,value} = entry;
        const isMoment = kind==="moment";
        const arrow = arrowPoints(vector,arrowScale(isMoment ? moment : resultant),isMoment);
        if (!arrow.length) continue;
        const points = arrow.map(v=>scenePoint(v.map((x,i)=>x+system.reference[i])));
        const name = "GLOBAL_"+kind.toUpperCase()+"_"+axis.toUpperCase();
        const mesh = arrowMesh(name,Float32Array.from(points.flat()),color);
        componentMeshes.push(mesh);
        componentLabels.push({kind:"pload",id:name,quantity:kind+"-component",component:true,point:points[1],color,
          text:(isMoment ? "M" : "F")+axis+(isMoment && application?.point ? "(P)" : "")+" = "+eng(value,5)});
      }
    }
    function makeVectors(layer, s) {
      if (!s.peak) return;
      const scale = arrowScale(s), glyphs = [], offsets = [];
      for (const e of s.entries) {
        const arrow = arrowPoints(e.vector,scale,s === moment || s === couple);
        if (!arrow.length) continue;
        glyphs.push({...e, first_vertex:offsets.length/3, vertex_count:arrow.length});
        for (const p of arrow) offsets.push(p[1],p[2],p[0]);
      }
      if (!glyphs.length) return;
      const points = Float32Array.from(offsets);
      const mesh = arrowMesh(s.name,points,s.color);
      mesh.metadata = {glyphs, multiplier:s.multiplier, points, offsets:points.slice()};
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
      return (componentValues.checked && componentLabels.length>0) ||
        seriesList.some(s => s.value.checked && s.entries.length);
    }
    function labels(positions) {
      const items = componentValues.checked ? componentLabels.slice() : [];
      for (const s of seriesList) {
        if (!s.value.checked) continue;
        const scale = s.check.checked ? arrowScale(s) : 0;
        for (const [i,e] of s.entries.entries()) {
          const point = anchor(e,positions);
          if (scale) for (const j of xyz) point[j] += scale*e.vector[(j+1)%3];
          const components = () => "(" + e.vector.map(v => eng(v,5)).join(", ") + ")";
          const text = s === pressure ? "p " + eng(e.pressure,5) :
            (s === force ? "F " + e.id : s === couple ? "M " + e.id : s === resultant ? "ΣF" : application?.point ? "M(P)" : "ΣM") + " " + components();
          items.push({kind:"pload",id:s.quantity+i,point,text,color:s.color,quantity:s.quantity});
        }
      }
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
      state.annotations?.invalidate();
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
      get("global-moment-caption").textContent = application?.point ? "Moment at P" : "Total moment";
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
          "The application point is outside the numerical range. Arrows stay at the reference.";
        return;
      }
      message.textContent = "The yellow cross marks P, the point on the line of action closest to the reference. Total and component arrows start at P. "+
        (kind==="force" ? "No free moment remains." : "The free moment is parallel to the force.");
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
      const setId = loads?.pressure_unselected && selector.value ? Number(selector.value) : null;
      selection = WingGlobalForces.select(loads,setId,typeInput.value);
      typeInput.value = selection.type;
      WingGlobalForces.renderTypes(get("global-load-types"),selection,type=>{
        typeInput.value=type;
        selectionChanged();
      });
      const {rows,loads:actions,warnings}=selection;
      // A new Study can select a load case before any FE mesh exists.
      data = field(rows, (state.baseline?.length ?? 0)/3, setId);
      const count = data.faces.length, active = !!(count || actions.length);
      if (data.invalid) warnings.push(data.invalid + " invalid pressure faces omitted.");
      panel.hidden = !active;
      get("global-type-panel").hidden = !selection.groups.size;
      get("pload-cuts").hidden = !count;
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
        label:(setId==null ? "Case "+state.activeCase : "SID "+setId)+" · "+WingGlobalForces.typeLabel(selection.type)});
    }
    function selectionChanged() {
      rebuild();
      updateViewportLegends();
      markStudyViewModified();
    }
    function refresh(source) {
      loads = source;
      const previous = selector.value;
      const sets = WingGlobalForces.sourceSets(source);
      selector.replaceChildren();
      for (const sid of sets) selector.add(new Option("SID " + sid, sid));
      if (sets.includes(Number(previous))) selector.value = previous;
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
        usePoint.checked = false;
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
    usePoint.onchange = () => {
      totalEntries();
      showApplication();
      redraw(resultant,moment);
    };
    componentValues.onchange = () => { state.annotations?.invalidate(); markStudyViewModified(); };
    get("global-breakdown").ontoggle = showTotals;
    for (const s of seriesList) {
      s.value.onchange = () => { state.annotations?.invalidate(); markStudyViewModified(); };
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
    return {refresh, reset, rebuild, update, legend, recolor, sync, labels, hasLabels, summary:()=>totals, sections:sections.snapshot, axis:diagrams.values};
  }
  return {create, field, resultants, momentAbout, components, equivalentApplication};
});
