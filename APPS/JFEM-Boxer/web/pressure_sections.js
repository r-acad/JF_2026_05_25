// Intersect the displayed PLOAD patches, preserving corner pressures and jumps.
// Configuration uses BASIC XYZ. All line buffers use Boxer's cyclic YZX axes.
(function(root,factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.WingPressureSections = api;
})(globalThis,function() {
  "use strict";
  const add = (a,b) => [a[0]+b[0],a[1]+b[1],a[2]+b[2]];
  const sub = (a,b) => [a[0]-b[0],a[1]-b[1],a[2]-b[2]];
  const mul = (a,t) => [a[0]*t,a[1]*t,a[2]*t];
  const dot = (a,b) => a[0]*b[0]+a[1]*b[1]+a[2]*b[2];
  const cross = (a,b) => [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
  const length = a => Math.hypot(a[0],a[1],a[2]);
  const unit = a => { const len = length(a); return a.map(x => x/len); };
  const mix = (a,b,t) => (1-t)*a+t*b;
  const lerp = (a,b,t) => [mix(a[0],b[0],t),mix(a[1],b[1],t),mix(a[2],b[2],t)];
  const scene = a => [a[1],a[2],a[0]];
  const finite3 = a => a?.length===3 && a.every(Number.isFinite);
  const buffer = () => ({points:[],pressures:[]});

  function settings(config) {
    const {normal,origin,count,step,scale,planes,diagram} = {
      normal:[0,1,0],origin:[0,0,0],count:1,step:1,scale:1,planes:false,diagram:true,...config
    };
    if (!finite3(normal) || !(length(normal)>0) || !Number.isFinite(length(normal)))
      throw new Error("Enter a nonzero plane normal in global XYZ.");
    if (!finite3(origin)) throw new Error("Enter three finite origin coordinates.");
    if (!Number.isInteger(count) || count<1 || count>200) throw new Error("Enter a whole number of planes from 1 to 200.");
    if (!Number.isFinite(step) || !step || !Number.isFinite((count-1)*step))
      throw new Error("Enter a finite, nonzero step.");
    if (!Number.isFinite(scale) || scale<.01 || scale>100) throw new Error("Use an offset scale from 0.01 to 100.");
    return {normal:unit(scene(normal)),origin:scene(origin),count,step,scale,planes,diagram};
  }

  // Barycentric intersection of a linear triangle. Count a vertex only
  // once and discard a tangent touch that does not define a line segment.
  function triangle(d,emit) {
    const uv = [[0,0],[1,0],[0,1]], hits = [];
    for (let i=0;i<3;i++) {
      const j = (i+1)%3;
      if (d[i]===0) hits.push(uv[i]);
      else if (d[i]*d[j]<0) {
        const t = d[i]/(d[i]-d[j]);
        hits.push([mix(uv[i][0],uv[j][0],t),mix(uv[i][1],uv[j][1],t)]);
      }
    }
    if (hits.length===2) emit(hits[0],hits[1]);
  }

  // The signed plane distance on a bilinear quad is itself bilinear.
  // Partition u at the roots on v=0 and v=1. Each interval contains at
  // most one branch, v(u) = f(u,0)/(f(u,0)-f(u,1)). This also resolves
  // saddles without imposing a diagonal or smoothing across an element.
  function quad(d,eps,emit) {
    const breaks = [0,1];
    if (d[0]*d[1]<0) breaks.push(d[0]/(d[0]-d[1]));
    if (d[3]*d[2]<0) breaks.push(d[3]/(d[3]-d[2]));
    breaks.sort((a,b)=>a-b);
    const solve = (a,b) => Math.abs(a-b)<=eps ? null : a/(a-b);
    const atU = u => solve(mix(d[0],d[1],u),mix(d[3],d[2],u));
    const atV = v => solve(mix(d[0],d[3],v),mix(d[1],d[2],v));
    function midpoint(a,b) {
      let u = (a[0]+b[0])/2, v = (a[1]+b[1])/2;
      if (Math.abs(b[0]-a[0])>=Math.abs(b[1]-a[1])) v = atU(u) ?? v;
      else u = atV(v) ?? u;
      return [u,v];
    }
    for (let i=0;i<breaks.length;i++) {
      const u = breaks[i];
      if (i && u-breaks[i-1]<1e-13) continue;
      // A common root is a complete line parallel to the v axis.
      if (Math.abs(mix(d[0],d[1],u))<=eps && Math.abs(mix(d[3],d[2],u))<=eps)
        emit([u,0],[u,1]);
      let j=i+1;
      while (j<breaks.length && breaks[j]-u<1e-13) j++;
      if (j===breaks.length) break;
      const end = breaks[j], v = atU((u+end)/2);
      if (v===null || v<0 || v>1) continue;
      const clamp = t => Math.max(0,Math.min(1,t));
      emit([u,clamp(atU(u) ?? v)],[end,clamp(atU(end) ?? v)],midpoint);
    }
  }

  function cut(positions,faces,config={},options={}) {
    const {normal:n,origin,count,step,scale,planes,diagram} = settings(config);
    const result = {count:0, trace:buffer(), diagram:buffer(), ordinates:buffer(), planes:buffer(),
                    min:Infinity, max:-Infinity, coincident:0};
    const diag = options.diag>0 ? options.diag : 1;
    const eps = Math.min(Math.abs(step)/8, diag*(positions instanceof Float32Array ? 4e-8 : 1e-11));
    const hits = new Set(), shared = new Set(), joints = new Map();
    let peak = options.peak;
    if (peak==null) {
      peak = 0;
      for (const {row} of faces) for (const p of row.pressures) peak = Math.max(peak,Math.abs(p));
    }
    const gain = diagram && peak>0 ? .06*diag*scale/peak : 0;
    const station = x => dot(sub(x,origin),n);
    const planar = x => sub(x,mul(n,dot(x,n)));
    const ex = unit(planar(Math.abs(n[2])<.9 ? [0,0,1] : [1,0,0]));
    const ey = cross(n,ex);
    let xmin=Infinity,xmax=-Infinity,ymin=Infinity,ymax=-Infinity;
    function segment(buf,a,b,pa,pb) {
      buf.points.push(...a,...b);
      if (pa!==undefined) buf.pressures.push(pa,pb);
    }
    function append(a,b) {
      segment(result.trace,a.x,b.x,a.p,b.p);
      if (gain && (a.tip!==a.x || b.tip!==b.x))
        segment(result.diagram,a.tip,b.tip,a.p,b.p);
      result.min = Math.min(result.min,a.p,b.p);
      result.max = Math.max(result.max,a.p,b.p);
    }
    const dist = [0,0,0,0];
    for (const {row} of faces) {
      const {nodes,pressures:p} = row, size = nodes.length;
      const shift = options.offsetElement?.(row.eid);
      let low=Infinity,high=-Infinity;
      for (let j=0;j<size;j++) {
        const i = 3*nodes[j], x = positions[i]+(shift?.[0]||0)-origin[0],
              y = positions[i+1]+(shift?.[1]||0)-origin[1], z = positions[i+2]+(shift?.[2]||0)-origin[2];
        const d = dist[j] = x*n[0]+y*n[1]+z*n[2];
        low = Math.min(low,d);
        high = Math.max(high,d);
        if (planes) {
          const u = x*ex[0]+y*ex[1]+z*ex[2], v = x*ey[0]+y*ey[1]+z*ey[2];
          xmin=Math.min(xmin,u); xmax=Math.max(xmax,u);
          ymin=Math.min(ymin,v); ymax=Math.max(ymax,v);
        }
      }
      // Visit only stations that span this face, even on large wing meshes.
      const first = Math.max(0,Math.ceil((step>0 ? low-eps : high+eps)/step));
      const last = Math.min(count-1,Math.floor((step>0 ? high+eps : low-eps)/step));
      if (first>last) continue;
      const corners = Array.from(nodes,id => {
        const at = id*3, x = [positions[at],positions[at+1],positions[at+2]];
        return shift ? add(x,shift) : x;
      });
      const base = corners[0], du = sub(corners[1],base), dv = sub(corners[size-1],base);
      const twist = size===4 ? sub(sub(corners[2],corners[1]),dv) : [0,0,0];
      for (let k=first;k<=last;k++) {
        const plane = k*step;
        const d = dist.slice(0,size).map(value => Math.abs(value-plane)<=eps ? 0 : value-plane);
        const inPlane = x => add(x,mul(n,plane-station(x)));
        const coplanar = d.every(v=>v===0);
        if (coplanar) result.coincident++;
        function sample(uv) {
          const [u,v] = uv;
          const x = inPlane(add(base,add(mul(du,u),add(mul(dv,v),mul(twist,u*v)))));
          const value = size===4 ? mix(mix(p[0],p[1],u),mix(p[3],p[2],u),v)
                                 : (1-u-v)*p[0]+u*p[1]+v*p[2];
          let tip = x;
          if (gain && !coplanar && value!==0) {
            const normal = cross(add(du,mul(twist,v)),add(dv,mul(twist,u)));
            const across = planar(normal), norm = length(across);
            if (norm>1e-12*length(normal)) tip = add(x,mul(across,gain*value/norm));
          }
          return {x,tip,p:value,uv};
        }
        // Join adjacent diagram tips at a shared mesh edge, leaving each
        // pressure value intact. A jump is a step at the same skin location.
        // Never bridge openings, exploded parts or unrelated folded branches.
        function endpoint(s,other) {
          if (!gain || coplanar) return;
          const [u,v] = s.uv, tol = 1e-10;
          const weights = size===3 ? [1-u-v,u,v] : [(1-u)*(1-v),u*(1-v),u*v,(1-u)*v];
          const ids = nodes.filter((_,i)=>weights[i]>tol);
          if (!ids.length || ids.length>2) return;
          const key = k+"/"+ids.sort((a,b)=>a-b).join("/");
          const side = unit(sub(other.x,s.x));
          const old = joints.get(key);
          if (old===undefined) joints.set(key,{s,side,eid:row.eid});
          else if (old && (old.eid==null || old.eid!==row.eid) &&
              length(sub(old.s.x,s.x))<=2*eps && dot(old.side,side)<-.7) {
            if (length(sub(old.s.tip,s.tip))>eps)
              segment(result.diagram,old.s.tip,s.tip,old.s.p,s.p);
            joints.set(key,null);
          }
        }
        function emit(start,end,midpoint) {
          const a = sample(start), b = sample(end);
          if (length(sub(a.x,b.x))<=eps) return;
          // Adjacent faces may share an entire on-plane edge. Keep distinct
          // pressure jumps and the two directions of a folded skin.
          if (d.filter(t=>t===0).length>=2) {
            const i = corners.findIndex(x=>length(sub(x,a.x))<=2*eps);
            const j = corners.findIndex(x=>length(sub(x,b.x))<=2*eps);
            if (i!==-1 && j!==-1) {
              const key = [k,...[i,j].sort((l,r)=>nodes[l]-nodes[r]).flatMap(q => [
                nodes[q],p[q],...(diagram ? (q===i ? a : b).tip : [])
              ])].join("/");
              if (shared.has(key)) return;
              shared.add(key);
            }
          }
          hits.add(k);
          endpoint(a,b);
          endpoint(b,a);
          if (a.tip!==a.x) segment(result.ordinates,a.x,a.tip);
          if (b.tip!==b.x) segment(result.ordinates,b.x,b.tip);
          function refine(l,r,depth) {
            // Trace curved bilinear intersections and preserve interior
            // pressure extrema, even if the two endpoint values coincide.
            if (depth<7 && (midpoint || Math.abs(l.p-r.p)>.2*peak)) {
              const m = sample(midpoint ? midpoint(l.uv,r.uv) :
                [(l.uv[0]+r.uv[0])/2,(l.uv[1]+r.uv[1])/2]);
              if (Math.abs(l.p-r.p)>.2*peak || Math.abs(m.p-(l.p+r.p)/2)>.001*peak ||
                  length(sub(m.x,lerp(l.x,r.x,.5)))>diag*.0001 ||
                  length(sub(m.tip,lerp(l.tip,r.tip,.5)))>diag*.0001) {
                refine(l,m,depth+1);
                refine(m,r,depth+1);
                return;
              }
            }
            append(l,r);
          }
          refine(a,b,0);
        }
        if (coplanar) {
          // A whole coincident patch has no unique section normal. Show its
          // perimeter at the surface without inventing an offset direction.
          const uv = size===4 ? [[0,0],[1,0],[1,1],[0,1]] : [[0,0],[1,0],[0,1]];
          for (let j=0;j<size;j++) emit(uv[j],uv[(j+1)%size]);
        } else if (size===3) triangle(d,emit);
        else quad(d,eps,emit);
      }
    }
    result.count = hits.size;
    if (planes && xmin<=xmax) {
      const pad = .025*diag + gain*peak;
      for (let i=0;i<count;i++) {
        const o = add(origin,mul(n,i*step));
        const point = (u,v) => add(o,add(mul(ex,u),mul(ey,v)));
        const box = [point(xmin-pad,ymin-pad),point(xmax+pad,ymin-pad),
          point(xmax+pad,ymax+pad),point(xmin-pad,ymax+pad)];
        for (let j=0;j<4;j++) segment(result.planes,box[j],box[(j+1)%4]);
      }
    }
    return result;
  }

  // Keep the four line buffers separate from the FE and arrow layers.
  // Mesh storage is reused when deformation preserves the section topology.
  function create({state,lineMesh,currentPositions,getData,recolorMesh,updateViewportLegends,eng,markStudyViewModified}) {
    const get = id => document.getElementById(id);
    const show = get("show-pload-cuts"), diagram = get("show-pload-cut-diagram"), planes = get("show-pload-cut-planes");
    const status = get("pload-cut-status");
    const fields = ["nx","ny","nz","x","y","z","count","step","scale"].map(key=>get("pload-cut-"+key));
    const meshes = new Map();
    const snapshot = () => ({meshes:[...meshes.values()],count:hitCount});
    let hitCount = 0;

    function clear() {
      for (const mesh of meshes.values()) mesh.dispose(false,true);
      meshes.clear();
      hitCount = 0;
      status.textContent = "";
    }
    function reset() {
      for (const el of fields) el.value = el.defaultValue;
      for (const el of [diagram,planes]) el.checked = el.defaultChecked;
    }
    function draw(kind,buffer,color,alpha) {
      let mesh = meshes.get(kind);
      const n = buffer.points.length/3;
      if (mesh && mesh.getTotalVertices()!==n) {
        mesh.dispose(false,true);
        meshes.delete(kind);
        mesh = null;
      }
      if (!n) return;
      const points = Float32Array.from(buffer.points);
      if (mesh) {
        mesh.updateVerticesData(BABYLON.VertexBuffer.PositionKind,points,true,false);
      } else {
        mesh = lineMesh("PLOAD_CUT_"+kind,points,Int32Array.from({length:n},(_,i)=>i),color,alpha,false,!!buffer.pressures.length);
        mesh.renderingGroupId = 2;
        mesh.material.depthFunction = BABYLON.Constants.ALWAYS;
        mesh.material.disableDepthWrite = true;
        meshes.set(kind,mesh);
      }
      mesh.metadata = {kind};
      if (buffer.pressures.length) {
        mesh.metadata.pressures = buffer.pressures;
        recolorMesh(mesh);
      }
    }
    function report(text,warning=false) {
      if (status.textContent!==text) status.textContent = text;
      status.classList.toggle("model-warning",warning);
    }
    function config() {
      const [nx,ny,nz,x,y,z,count,step,scale] = fields.map(el=>el.valueAsNumber);
      return {normal:[nx,ny,nz],origin:[x,y,z],count,step,scale,planes:planes.checked,diagram:diagram.checked};
    }
    function update(positions) {
      const data = getData();
      if (!show.checked || !positions || !data?.faces.length) {
        if (meshes.size || status.textContent) clear();
        return;
      }
      const cfg = config();
      let paths;
      try {
        paths = cut(positions,data.faces,cfg,{diag:state.diag,
          peak:Math.max(Math.abs(data.min),Math.abs(data.max)),
          offsetElement:eid=>state.panelExplosion?.offsetElement(eid)});
      } catch (error) {
        clear();
        report(error.message,true);
        return;
      }
      draw("planes",paths.planes,"#79acc6",.55);
      draw("ordinates",paths.ordinates,"#91adbf",.55);
      draw("trace",paths.trace,"#ffffff",1);
      draw("diagram",paths.diagram,"#ffffff",1);
      hitCount = paths.count;
      if (!hitCount) {
        report("No loaded faces intersect these planes. Check the origin, normal and step.",true);
        return;
      }
      const range = eng(paths.min,5) + (paths.max===paths.min ? "" : " to "+eng(paths.max,5));
      report("Loaded sections "+hitCount+" / "+cfg.count+" · Pressure "+range+"."+
        (paths.coincident ? " Coplanar faces show their perimeters only." : ""));
    }
    function changed() {
      update(currentPositions());
      if (!show.checked) {
        // Invalid settings also prevent Study restore when lines are off.
        try { settings(config()); } catch (error) { report(error.message,true); }
      }
      updateViewportLegends();
      markStudyViewModified();
    }
    for (const el of [show,diagram,planes]) el.onchange = changed;
    for (const el of fields) el.oninput = changed;
    get("pload-cut-reset").onclick = () => { reset(); changed(); };
    return {
      update,clear,snapshot,
      reset:() => { reset(); show.checked=false; },
      visible:() => hitCount>0,
      recolor:() => { for (const mesh of meshes.values()) if (mesh.metadata.pressures) recolorMesh(mesh); }
    };
  }
  return {cut,settings,create};
});
