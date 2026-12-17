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
  // The handles live beside the canvas, so capturing one pointer does not
  // start a camera orbit or a model pick. The drag plane is fixed at the
  // selected point's depth in both perspective and orthographic views.
  function axisHandles({get,state,points,preview,finish}) {
    const canvas=get("render"), host=get("viewport");
    const scenePoint=p=>new BABYLON.Vector3(p[1],p[2],p[0]);
    const basic=p=>[p.z,p.x,p.y];
    let observer=null, drag=null;
    function onPlane(x,y,plane) {
      const {engine,scene,camera}=state;
      const scale=engine.getHardwareScalingLevel();
      const ray=scene.createPickingRay(x*scale*engine.getRenderWidth(),y*scale*engine.getRenderHeight(),
        BABYLON.Matrix.IdentityReadOnly,camera);
      const distance=ray.intersectsPlane(plane);
      return distance==null ? null : ray.origin.add(ray.direction.scale(distance));
    }
    function hit(event,plane) {
      const box=canvas.getBoundingClientRect();
      if (!box.width || !box.height) return null;
      return onPlane((event.clientX-box.left)/box.width,(event.clientY-box.top)/box.height,plane);
    }
    function viewPlane(point) {
      return BABYLON.Plane.FromPositionAndNormal(point,state.camera.getForwardRay().direction);
    }
    function inView() {
      const plane=viewPlane(state.camera.target);
      const positions=[onPlane(.3,.5,plane),onPlane(.7,.5,plane)];
      if (positions.every(Boolean)) return positions.map(basic);
    }
    function cancel() { end(false); }
    function escape(event) {
      if (event.key==="Escape") {event.preventDefault();event.stopPropagation();cancel();}
    }
    function end(accept,notify=true) {
      if (!drag) return;
      const {button,id,index,initial,moved}=drag;
      drag=null;
      window.removeEventListener("keydown",escape,true);
      window.removeEventListener("blur",cancel);
      if (button.hasPointerCapture(id)) button.releasePointerCapture(id);
      if (moved && !accept) points[index].forEach((el,i)=>el.value=initial[i]);
      if (moved && notify) finish(accept);
    }
    const buttons=points.map((fields,index)=>{
      const letter=index===0?"A":"B", button=document.createElement("button");
      button.type="button"; button.id="global-axis-handle-"+letter.toLowerCase();
      button.hidden=true; button.className="global-axis-handle"; button.textContent=letter;
      button.title="Drag point "+letter+" in the view plane. Press Enter to edit coordinates or Esc to cancel a drag.";
      button.setAttribute("aria-label","Load axis point "+letter);
      button.onclick=event=>{if (event.detail===0) fields[0].focus();};
      button.onpointerdown=event=>{
        if (event.button!==0 || drag || event.isPrimary===false) return;
        const start=scenePoint(fields.map(el=>el.valueAsNumber));
        WingViewportTools.stopMotion(state.camera);
        const plane=viewPlane(start), anchor=hit(event,plane);
        if (!anchor) return;
        event.preventDefault();
        button.setPointerCapture(event.pointerId);
        drag={id:event.pointerId,index,button,plane,start,anchor,initial:fields.map(el=>el.value)};
        window.addEventListener("keydown",escape,true);
        window.addEventListener("blur",cancel);
      };
      button.onpointermove=event=>{
        if (event.pointerId!==drag?.id || drag.button!==button) return;
        const current=hit(event,drag.plane);
        if (!current) return;
        const next=basic(drag.start.add(current.subtract(drag.anchor)));
        if (!finite3(next)) return;
        fields.forEach((el,i)=>el.value=Number(next[i].toPrecision(15)));
        drag.moved=true;
        preview();
      };
      button.onpointerup=event=>{if (event.pointerId===drag?.id) end(true);};
      button.onpointercancel=button.onlostpointercapture=event=>{if (event.pointerId===drag?.id) cancel();};
      host.append(button);
      return button;
    });
    function position() {
      if (get("panel-ploads").hidden || !canvas.clientWidth) return;
      const {engine,camera,scene}=state, width=engine.getRenderWidth(), height=engine.getRenderHeight();
      const viewport=camera.viewport.toGlobal(width,height);
      const left=canvas.offsetLeft, top=canvas.offsetTop;
      const projected=points.map(fields=>{
        const point=fields.map(el=>el.valueAsNumber);
        if (!finite3(point)) return null;
        const p=BABYLON.Vector3.Project(scenePoint(point),BABYLON.Matrix.IdentityReadOnly,scene.getTransformMatrix(),viewport);
        if (!(p.z>=0 && p.z<=1 && p.x>=0 && p.x<=width && p.y>=0 && p.y<=height)) return null;
        return [p.x*canvas.clientWidth/width,p.y*canvas.clientHeight/height];
      });
      // If the user looks down the axis, keep both endpoints reachable.
      const [a,b]=projected;
      if (a && b && Math.hypot(a[0]-b[0],a[1]-b[1])<26) {
        const dx=a[0]<b[0]?-14:14;
        a[0]+=dx; b[0]-=dx;
      }
      buttons.forEach((button,i)=>{
        const p=projected[i];
        button.hidden=!p && drag?.button!==button;
        if (!p) return;
        button.style.left=left+p[0]+"px";
        button.style.top=top+p[1]+"px";
      });
    }
    function enable(on) {
      if (on) {
        observer ??= state.scene.onAfterRenderObservable.add(position);
        position();
      } else {
        end(false,false);
        buttons.forEach(button=>button.hidden=true);
        if (observer) state.scene.onAfterRenderObservable.remove(observer);
        observer=null;
      }
    }
    return {enable,position,inView};
  }
  function createAxis({get,state,lineMesh,eng,markStudyViewModified}) {
    const details=get("global-axis-panel"), show=get("show-global-axis"), status=get("global-axis-status");
    const coords=prefix=>axes.map(i=>get(prefix+i));
    const axis=coords("global-axis-"), origin=coords("global-origin-"), count=get("global-stations");
    const mode=get("global-axis-mode"), end=coords("global-end-");
    const twoPoints=()=>mode.value==="points";
    const plots=WingGlobalForcePlots.create(get("global-force-plots"),{eng,onChange:markStudyViewModified});
    const numbers=inputs=>inputs.map(el=>el.valueAsNumber);
    const assign=(fields,p)=>fields.forEach((el,i)=>el.value=Number.isFinite(p[i])?p[i]:el.defaultValue);
    const delta=()=>numbers(end).map((x,i)=>x-origin[i].valueAsNumber);
    const handles=axisHandles({get,state,points:[origin,end],preview,finish:accept=>accept?changed():render()});
    function inputsForMode() {
      const points=twoPoints();
      origin.forEach((el,i)=>{
        el.previousElementSibling.textContent=(points?"Point A ":"Origin ")+axes[i].toUpperCase();
        axis[i].parentElement.hidden=points;
        end[i].parentElement.hidden=!points;
      });
      get("global-axis-edit").hidden=!points;
    }
    let active=null, values=null, mesh=null;
    function clearAxis() {
      mesh?.dispose(false,true);
      mesh=null;
    }
    function drawAxis(current=values) {
      clearAxis();
      if (!show.checked || !current) return;
      const {axis:n,origin:o,min,max}=current;
      const len=Math.max(max,twoPoints()?Math.hypot(...delta()):0)-min || .2*state.diag;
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
    // A pressure integration may include thousands of clipped elements.
    // Preview the line immediately and perform one integration on release.
    function preview() {
      const direction=delta(), length=Math.hypot(...direction);
      details.classList.add("axis-dragging");
      status.textContent="Release to recalculate the diagrams. Esc cancels the drag.";
      drawAxis(length>0 && Number.isFinite(length) ? {
        origin:numbers(origin),axis:direction.map(x=>x/length),min:0,max:length
      } : null);
      handles.position();
    }
    function render() {
      details.classList.remove("axis-dragging");
      inputsForMode();
      handles.enable(active && twoPoints() && details.open && show.checked);
      if (!active || !(details.open || show.checked)) { clearAxis();return; }
      if (!values) {
        try {
          const direction=twoPoints()?delta():numbers(axis);
          if (twoPoints() && (!finite3(direction) || !Math.hypot(...direction)))
            throw new Error("Enter distinct axis points A and B with finite coordinates.");
          values=WingGlobalForceAxis.integrate({...active,positions:state.baseline,axis:direction,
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
      if (!active) {plots.clear();status.textContent="";}
      render();
    }
    function changed() {values=null;render();markStudyViewModified();}
    function defaults() {
      mode.value="vector";
      for (const el of [...axis,...origin,...end,count]) el.value=el.defaultValue;
      inputsForMode();
    }
    mode.onchange=()=>{
      // The Study records both coordinate sets. Never leave a half-edited,
      // invalid number in a hidden field after switching definitions.
      for (const el of twoPoints()?axis:end) if (!Number.isFinite(el.valueAsNumber)) el.value=el.defaultValue;
      if (twoPoints()) {
        let n=numbers(axis);
        if (!finite3(n) || !Math.hypot(...n)) n=[0,1,0];
        // A unit vector is subpixel on many millimetre models.
        const length=Math.hypot(...n), size=state.diag || 1;
        const scale=length<size*.08 || length>size ? size*.35/length : 1;
        assign(end,numbers(origin).map((x,i)=>x+scale*n[i]));
        show.checked=true;
      } else assign(axis,delta());
      changed();
    };
    get("global-axis-place").onclick=()=>{
      const points=handles.inView();
      if (!points) return;
      assign(origin,points[0]); assign(end,points[1]);
      show.checked=true;
      changed();
    };
    for (const el of [...axis,...origin,...end,count]) el.oninput=changed;
    show.onchange=()=>{render();markStudyViewModified();};
    details.ontoggle=render;
    get("global-axis-reset").onclick=()=>{defaults();changed();};
    get("global-origin-copy").onclick=()=>{
      const direction=delta();
      axes.forEach((letter,i)=>origin[i].value=get("pload-ref-"+letter).value);
      if (twoPoints() && finite3(direction)) assign(end,numbers(origin).map((x,i)=>x+direction[i]));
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
