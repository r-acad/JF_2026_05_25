// Select one authored load family or the combined case. The legacy equivalent
// nodal force layer already includes pressures and must not enter this sum.
(function(root,factory){
  const api=factory();
  if (typeof module==="object" && module.exports) module.exports=api;
  else root.WingGlobalForces=api;
})(globalThis,function(){
  "use strict";
  const axes=["x","y","z"];
  const finite3=v=>v?.length===3 && v.every(Number.isFinite);
  const typeLabel=t=>t==="ALL"?"All loads":t==="PRESSURE"?"Surface pressures":t;

  function sourceSets(source) {
    if (!source?.pressure_unselected) return [];
    const sids=new Set();
    for (const list of [source.pressure_faces,source.external_loads])
      for (const row of list || []) if (Number.isInteger(row.sid)) sids.add(row.sid);
    return [...sids].sort((a,b)=>a-b);
  }
  function select(source,setId,requested) {
    const matches=r=>setId==null || r.sid===setId;
    const all=source?.pressure_faces || [];
    const surfaces=source?.pressure_by_type || all;
    const groups=new Map();
    function group(type) {
      if (!groups.has(type)) groups.set(type,{type,rows:[],loads:[]});
      return groups.get(type);
    }
    const warnings=[...new Set([...(source?.external_warnings||[]),...(source?.pressure_warnings||[])])];
    for (const row of surfaces) if (matches(row)) group(row.type).rows.push(row);
    const loads=[];
    let skipped=0;
    for (const item of source?.external_loads || []) {
      if (!matches(item)) continue;
      if (!finite3(item.position) || !finite3(item.force) || !finite3(item.moment)) { skipped++;continue; }
      group(item.type).loads.push(item);
      loads.push(item);
    }
    if (source?.method==="imported" && !Array.isArray(source.external_loads) &&
        (source.force_stations?.length || source.moment_stations?.length || all.length))
      warnings.push("Reimport this deck to include all supported mechanical loads.");
    if (groups.has("PLOAD1"))
      warnings.push("PLOAD1 uses BASIC directions unless the type ends in E. The native beam solver uses its own local-axis convention.");
    if (groups.has("ACCEL") || groups.has("SLOAD"))
      warnings.push([...groups.keys()].filter(t=>t==="SLOAD" || t==="ACCEL").join(" and ")+" included for inspection only. Check solver support before analysis.");
    if (skipped) warnings.push(skipped+" invalid external loads omitted.");
    const types=[...groups.keys()].sort();
    if (types.filter(t=>groups.get(t).rows.length).length>1 && loads.length) types.unshift("PRESSURE");
    types.unshift("ALL");
    const type=types.includes(requested) ? requested : "ALL";
    const selected=groups.get(type);
    return {type,types,groups,warnings,rows:selected ? selected.rows : all.filter(matches),
      loads:selected ? selected.loads : type==="PRESSURE" ? [] : loads};
  }

  function renderTypes(host,selection,change) {
    const existing=[...host.querySelectorAll("input")];
    const stable=existing.length===selection.types.length && existing.every((el,i)=>el.value===selection.types[i]);
    if (!stable) host.replaceChildren();
    selection.types.forEach((type,i)=>{
      const input=stable ? existing[i] : document.createElement("input");
      if (!stable) {
        const label=document.createElement("label");
        input.type="radio";
        input.name="global-load-family";
        input.value=type;
        input.title=type==="ALL" ? "Include every resolved mechanical load in this case or set." :
          "Limit the global totals, diagrams and load overlays to "+typeLabel(type)+".";
        input.onchange=()=>{ if (input.checked) change(type); };
        label.append(input,document.createTextNode(typeLabel(type)));
        host.append(label);
      }
      input.checked=selection.type===type;
    });
  }

  // MsgPack binary data can start at any byte boundary. Decode only once
  // per mesh, keeping the exact BASIC coordinates separate from GPU positions.
  const grids=new WeakMap();
  function gridCoordinates(bytes) {
    if (!bytes) return null;
    if (grids.has(bytes)) return grids.get(bytes);
    const view=new DataView(bytes.buffer,bytes.byteOffset,bytes.byteLength);
    const xyz=new Float64Array(bytes.byteLength/8);
    for(let i=0;i<xyz.length;i++) xyz[i]=view.getFloat64(8*i,true);
    grids.set(bytes,xyz);
    return xyz;
  }
  function createAxis({get,state,lineMesh,eng,markStudyViewModified}) {
    const details=get("global-axis-panel"), show=get("show-global-axis"), status=get("global-axis-status");
    const coords=prefix=>axes.map(i=>get(prefix+i));
    const axis=coords("global-axis-"), origin=coords("global-origin-"), count=get("global-stations");
    const plots=WingGlobalForcePlots.create(get("global-force-plots"),{eng,onChange:markStudyViewModified});
    const numbers=inputs=>inputs.map(el=>el.valueAsNumber);
    let active=null, values=null, mesh=null;
    function clearAxis() {
      mesh?.dispose(false,true);
      mesh=null;
    }
    function drawAxis() {
      clearAxis();
      if (!show.checked || !values) return;
      const {axis:n,origin:o,min,max}=values;
      const len=max-min || .2*state.diag;
      const start=o.map((x,i)=>x+min*n[i]);
      const points=WingLoadGlyphs.vectorArrow(n,{scale:len,diag:state.diag}).map(p=>p.map((x,i)=>start[i]+x));
      // Cross at the selected origin. The arrowhead indicates positive s.
      const d=.009*state.diag;
      for(let i=0;i<3;i++) {
        const a=[...o],b=[...o];
        a[i]-=d; b[i]+=d; points.push(a,b);
      }
      mesh=lineMesh("GLOBAL_INTEGRATION_AXIS",Float32Array.from(points.flatMap(p=>[p[1],p[2],p[0]])),
        Int32Array.from(points,(_,i)=>i),"#ff9b54",1,false);
      mesh.renderingGroupId=2;
      mesh.material.depthFunction=BABYLON.Constants.ALWAYS;
      mesh.material.disableDepthWrite=true;
    }
    function render() {
      if (!active || !(details.open || show.checked)) { clearAxis();return; }
      if (!values) {
        try {
          values=WingGlobalForceAxis.integrate({...active,positions:state.baseline,axis:numbers(axis),
            basicXYZ:gridCoordinates(state.data?.nodes?.force_xyz64),
            origin:numbers(origin),count:count.valueAsNumber});
          values.label=active.label;
        } catch(e) {
          clearAxis();plots.clear();
          status.textContent=e.message;
          status.classList.add("model-warning");
          return;
        }
      }
      status.classList.remove("model-warning");
      status.textContent="Station "+eng(values.min,5)+" to "+eng(values.max,5)+" · "+values.samples.length+" samples including load boundaries.";
      if (details.open) plots.render(values);
      drawAxis();
    }
    function refresh(next) {
      active=next;
      values=null;
      if (!active) {clearAxis();plots.clear();status.textContent="";}
      else render();
    }
    function changed() {values=null;render();markStudyViewModified();}
    function defaults() {
      for (const el of [...axis,...origin,count]) el.value=el.defaultValue;
    }
    for (const el of [...axis,...origin,count]) el.oninput=changed;
    show.onchange=()=>{render();markStudyViewModified();};
    details.ontoggle=render;
    get("global-axis-reset").onclick=()=>{defaults();changed();};
    get("global-origin-copy").onclick=()=>{
      axes.forEach((letter,i)=>origin[i].value=get("pload-ref-"+letter).value);
      changed();
    };
    return {refresh,values:()=>values,reset:()=>{
      defaults(); show.checked=false;
      get("global-plots-light").checked=false;
      for (const id of ["global-force-component","global-bending-component"]) get(id).value="magnitude";
    }};
  }
  return {sourceSets,select,renderTypes,createAxis,typeLabel,gridCoordinates};
});
