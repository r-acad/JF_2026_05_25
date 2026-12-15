// Applied loads retained on the positive side of a sequence of BASIC cuts.
// The viewport's YZX permutation is used only for the optional node buffer.
(function(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.WingGlobalForceAxis = api;
})(globalThis, function() {
  "use strict";
  const xyz = [0,1,2], zero = [0,0,0], eps = 32 * Number.EPSILON;
  const sub = (a,b) => [a[0]-b[0],a[1]-b[1],a[2]-b[2]];
  const move = (a,b,t) => [a[0]+t*b[0],a[1]+t*b[1],a[2]+t*b[2]];
  const dot = (a,b) => a[0]*b[0]+a[1]*b[1]+a[2]*b[2];
  const cross = (a,b) => [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
  const valid = a => a?.length === 3 && a.every(Number.isFinite);
  const six = () => [0,0,0,0,0,0];

  // Keep the moment at the current cut, never about a distant global point.
  // Compensated addition preserves residuals between nearly balancing loads.
  class Wrench {
    constructor() { this.sum = six(); this.error = six(); }
    add(i,x) {
      const a = this.sum[i], t = a+x;
      this.error[i] += Math.abs(a)>=Math.abs(x) ? (a-t)+x : (x-t)+a;
      this.sum[i] = t;
    }
    merge(other) {
      if (other) for (let i=0;i<6;i++) { this.add(i,other.sum[i]); this.add(i,other.error[i]); }
      return this;
    }
    apply(arm,f,m) {
      const torque = cross(arm,f);
      for (let i=0;i<3;i++) { this.add(i,f[i]); this.add(i+3,m[i]); this.add(i+3,torque[i]); }
    }
    vector(offset) { return xyz.map(i => this.sum[offset+i]+this.error[offset+i]); }
  }

  // Gauss-Legendre on [0,1]. A linear line density times its moment arm
  // is quadratic, hence two points integrate a clipped segment exactly.
  function rule(...pairs) {
    return pairs.flatMap(([x,w]) => [[(1-x)/2,w/2],[(1+x)/2,w/2]]);
  }
  const gl2 = rule([Math.sqrt(1/3),1]);
  const gl4 = rule([.3399810435848563,.6521451548625461],[.8611363115940526,.3478548451374539]);
  const gl8 = rule([.1834346424956498,.3626837833783620],[.5255324099163290,.3137066458778873],
                   [.7966664774136267,.2223810344533745],[.9602898564975363,.1012285362903763]);
  const gl16 = rule([.09501250983763744,.1894506104550685],[.2816035507792589,.1826034150449236],
                    [.4580167776572274,.1691565193950025],[.6178762444026437,.1495959888165767],
                    [.755404408355003,.1246289712555339],[.8656312023878318,.0951585116824928],
                    [.9445750230732326,.06225352393864789],[.9894009349916499,.02715245941175409]);
  function lineIntegral(line,start,end,arm,sum) {
    const {a,b,fa,fb,ma=zero,mb=zero} = line, ab = sub(b,a);
    const length = Math.hypot(...ab)*(end-start);
    for (const [t,w] of gl2) {
      const u = start+t*(end-start);
      const density = (p,q) => xyz.map(i => ((1-u)*p[i]+u*q[i])*length*w);
      sum.apply(move(arm,ab,u),density(fa,fb),density(ma,mb));
    }
  }

  // Isoparametric patch polynomial C(u) + v B(u) + v² A(u), matching
  // pressure_basis in reference_import_pressures.jl. Midside offsets bend
  // the geometry only. Pressure itself always interpolates the corners.
  function coefficients(x,n) {
    const [x0,x1,x2,x3] = x;
    const edge = i => x.length>n ? 4*x[n+i]-2*(x[i]+x[(i+1)%n]) : 0;
    const e0 = edge(0), e1 = edge(1), e2 = edge(2);
    const c = [x0,x1-x0+e0,-e0];
    if (n===3) return {c,b:[x2-x0+e2,e1-e0-e2,0],a:[-e2,0]};
    const e3 = edge(3);
    return {c,b:[x3-x0+e3,x2-x1-x3+x0-e0+e1+e2-e3,e0-e2],a:[-e3,e3-e1]};
  }
  const poly = (p,t) => p[0]+t*(p[1]+t*(p[2]??0));
  const derivative = p => p.slice(1).map((v,i)=>v*(i+1));
  function multiply(p,q) {
    const r = Array(p.length+q.length-1).fill(0);
    for (let i=0;i<p.length;i++) for (let j=0;j<q.length;j++) r[i+j] += p[i]*q[j];
    return r;
  }
  function combine(p,q,k) { return p.map((v,i) => v+k*(q[i]||0)); }
  function roots(a,b,c,upper,out) {
    const keep = x => { if (x>0 && x<upper) out.push(x); };
    if (a===0) { if (b!==0) keep(-c/b); return; }
    const d = b*b-4*a*c;
    if (d<0) return;
    const q = -.5*(b+(b<0 ? -1 : 1)*Math.sqrt(d));
    keep(q/a);
    if (q && d) keep(c/q);
  }
  // Isolate roots of a quartic between its derivative roots. Keeping the
  // latter as additional split points also covers double tangencies.
  function partitions(p) {
    while (p.length>1 && !p.at(-1)) p.pop();
    const result = [0,1];
    if (p.length<=3) roots(p[2]||0,p[1]||0,p[0],1,result);
    else {
      const value = t => p.reduceRight((s,c)=>s*t+c,0);
      const cuts = partitions(derivative(p));
      for (let i=1;i<cuts.length;i++) {
        let l = cuts[i-1], h = cuts[i], f = value(l);
        result.push(l);
        if (f*value(h)>=0) continue;
        for (let j=0;j<52;j++) {
          const m = (l+h)/2;
          if (f*value(m)>0) l=m; else h=m;
        }
        result.push((l+h)/2);
      }
    }
    return result.sort((a,b)=>a-b);
  }

  function edges({a,b,c},n) {
    // At u=0, u=1, v=0 and the upper boundary v=1 (or v=1-u).
    return [[c[0],b[0],a[0]],[poly(c,1),poly(b,1),poly(a,1)],c,
      n===3 ? [c[0]+b[0]+a[0],c[1]+b[1]-b[0]-2*a[0],c[2]-b[1]+a[0]]
            : [c[0]+b[0]+a[0],c[1]+b[1]+a[1],c[2]+b[2]]];
  }
  function curvedRange(projection,n) {
    const values = [];
    for (const [i,e] of edges(projection,n).entries()) {
      if (n===3 && i===1) continue;  // u=1 is a vertex of a triangle
      values.push(e[0],poly(e,1));
      const t = -e[1]/(2*e[2]);
      if (t>0 && t<1) values.push(poly(e,t));
    }
    // Interior extrema satisfy v=-B/(2A) and C'+B'v+A'v²=0.
    const {a,b,c} = projection;
    if (a[0] || a[1]) {
      const p = multiply(multiply(b,b),derivative(a));
      const q = multiply(multiply(a,b),derivative(b));
      const r = multiply(multiply(a,a),derivative(c));
      for (const u of partitions(combine(combine(p,q,-2),r,4))) {
        const v = -poly(b,u)/(2*poly(a,u));
        if (v>0 && v<(n===3?1-u:1)) values.push(poly(c,u)+.5*v*poly(b,u));
      }
    }
    return [Math.min(...values),Math.max(...values)];
  }

  function patch(row,points,n,projection) {
    const axes = xyz.map(i => coefficients(points.map(x=>x[i]-points[0][i]),n));
    const pressure = coefficients(row.pressures,n);
    const curved = points.length>n;
    const fixed = row.prescribed ?? (row.local_normal!=null ? !row.local_normal : !!row.direction);
    const direction = fixed && row.direction;
    if (fixed && !valid(direction)) throw new Error("Missing pressure direction.");
    const warped = n===4 && !!dot(sub(points[3],points[0]),cross(sub(points[1],points[0]),sub(points[2],points[0])));
    // The local normal times area is polynomial. A prescribed direction
    // requires the magnitude of the Jacobian, which is not polynomial.
    const inner = fixed && (warped || curved) ? gl16 : curved ? gl4 : gl2;
    const {a,b,c} = projection;
    const top = edges(projection,n)[3];

    // Slice in reference space, solving the actual projected plane equation
    // for v at each u. One cut through a curved face can retain two intervals.
    function integrate(s) {
      const breaks = [0,1], total = six();
      if (Number.isFinite(s)) for (const edge of [c,top]) roots(edge[2],edge[1],edge[0]-s,1,breaks);
      if (curved && Number.isFinite(s) && (a[0] || a[1])) {
        // Changes in the number of roots inside the patch.
        const d = combine(multiply(b,b),multiply(a,[c[0]-s,c[1],c[2]]),-4);
        breaks.push(...partitions(d));
      }
      breaks.sort((a,b)=>a-b);
      const x = [0,0,0], du = [0,0,0], dv = [0,0,0];
      function slice(u,w,out) {
        const upper = n===3 ? 1-u : 1;
        const av = poly(a,u), bv = poly(b,u), cv = poly(c,u)-s;
        const cuts = [0,upper];
        if (Number.isFinite(s)) roots(av,bv,cv,upper,cuts);
        if (cuts.length>2) cuts.sort((p,q)=>p-q);
        for (let k=1;k<cuts.length;k++) {
          const start = cuts[k-1], width = cuts[k]-start, mid = start+.5*width;
          if (cv+mid*(bv+mid*av)<0 || !width) continue;
          for (const [t,wt] of inner) {
            const v = start+t*width;
            for (let i=0;i<3;i++) {
              const {a,b,c} = axes[i];
              x[i] = poly(c,u)+v*(poly(b,u)+v*poly(a,u));
              du[i] = c[1]+2*u*c[2]+v*(b[1]+2*u*b[2]+v*a[1]);
              dv[i] = poly(b,u)+2*v*poly(a,u);
            }
            const df = cross(du,dv);
            const f = w*width*wt*(poly(pressure.c,u)+v*poly(pressure.b,u));
            const scale = direction ? f*Math.hypot(...df) : f;
            for (let i=0;i<3;i++) { df[i] = scale*(direction ? direction[i] : df[i]); out[i] += df[i]; }
            const dm = cross(x,df);
            for (let i=0;i<3;i++) out[i+3] += dm[i];
          }
        }
      }
      function quadrature(l,h,rule) {
        const out = six();
        for (const [t,w] of rule) {
          // A quadratic contact may have a square-root endpoint. Flatten
          // both ends of each such interval before the outer quadrature.
          if (curved) slice(l+(h-l)*t*t*(3-2*t),w*(h-l)*6*t*(1-t),out);
          else slice(l+(h-l)*t,w*(h-l),out);
        }
        return out;
      }
      function adaptive(l,h,coarse,depth) {
        const m = (l+h)/2, left = quadrature(l,m,gl8), right = quadrature(m,h,gl8);
        const refined = left.map((v,i)=>v+right[i]);
        const scale = [0,3].map(i => Math.max(...xyz.map(j=>Math.abs(left[i+j])+Math.abs(right[i+j])+Math.abs(coarse[i+j]))));
        if (depth && coarse.some((v,i)=>Math.abs(v-refined[i])>1e-10*scale[i<3?0:1])) {
          adaptive(l,m,left,depth-1);
          adaptive(m,h,right,depth-1);
        } else for (let i=0;i<6;i++) total[i] += refined[i];
      }
      for (let i=1;i<breaks.length;i++) {
        const l = breaks[i-1], h = breaks[i];
        if (h-l<eps) continue;
        if (curved || b[1] || (warped && fixed)) adaptive(l,h,quadrature(l,h,gl8),10);
        else {
          const value = quadrature(l,h,n===3 ? gl2 : gl4);
          for (let j=0;j<6;j++) total[j] += value[j];
        }
      }
      return [total.slice(0,3),total.slice(3)];
    }
    return integrate;
  }

  function integrate({loads=[],faces=[],positions,basicXYZ,origin=[0,0,0],axis=[0,1,0],count=81}={}) {
    if (!valid(origin)) throw new Error("Enter three finite axis origin coordinates.");
    const length = valid(axis) && Math.hypot(...axis);
    if (!length || !Number.isFinite(length)) throw new Error("Enter a nonzero global axis direction.");
    if (!Number.isInteger(count) || count<2 || count>2001) throw new Error("Use 2 to 2001 stations.");
    axis = xyz.map(i=>axis[i]/length);
    const project = x => dot(sub(x,origin),axis);
    const node = basicXYZ ? i => [basicXYZ[3*i],basicXYZ[3*i+1],basicXYZ[3*i+2]]
      : i => [positions[3*i+2],positions[3*i],positions[3*i+1]];
    const points = row => row.geometry || Array.from(row.shape_nodes || row.nodes,node);
    let min = 0, max = 0;
    function extend(a,b=a) {
      if (!Number.isFinite(a) || !Number.isFinite(b)) throw new Error("Invalid global station.");
      min = Math.min(min,a,b);
      max = Math.max(max,a,b);
    }
    const coordinates = basicXYZ || positions;
    if (coordinates) for (let i=0;i<coordinates.length/3;i++) extend(project(node(i)));
    const stations = [0];
    for (const load of loads) {
      if (load.line) {
        const {a,b,fa,fb,ma=zero,mb=zero} = load.line;
        if (![a,b,fa,fb,ma,mb].every(valid)) throw new Error("Invalid distributed line load.");
        const start = project(a), end = project(b);
        extend(start,end);
        stations.push(start,end);
      } else {
        if (![load.position,load.force??zero,load.moment??zero].every(valid)) throw new Error("Invalid point load.");
        const s = project(load.position);
        extend(s);
        stations.push(s);
      }
    }
    const bounds = new Float64Array(2*faces.length);
    for (let i=0;i<faces.length;i++) {
      const {row} = faces[i], x = points(row), n = row.pressures.length;
      if (![3,4].includes(n) || ![n,2*n].includes(x.length) || !x.every(valid) || !row.pressures.every(Number.isFinite))
        throw new Error("Invalid pressure patch.");
      let lo,hi;
      if (x.length===n) {
        const d = x.map(project);
        lo = Math.min(...d);
        hi = Math.max(...d);
      } else {
        const start = project(x[0]), d = x.map(p=>dot(sub(p,x[0]),axis));
        [lo,hi] = curvedRange(coefficients(d,n),n).map(v=>start+v);
      }
      bounds[2*i] = lo;
      bounds[2*i+1] = hi;
      extend(lo,hi);
    }
    if (!Number.isFinite(max-min)) throw new Error("The projected model span is too large.");
    const tol = eps*Math.max(Math.abs(min),Math.abs(max));
    for (let i=0;i<bounds.length;i+=2) if (bounds[i+1]-bounds[i]<=tol) stations.push(bounds[i]);
    for (let i=0;i<count;i++) stations.push(i===count-1 ? max : min+(max-min)*i/(count-1));
    stations.sort((a,b)=>a-b);
    const slots = [];
    for (const station of stations) {
      const s = Math.abs(station)<=tol ? 0 : station;
      if (!slots.length || s-slots.at(-1).s>tol) slots.push({s});
    }
    const position = s => move(origin,axis,s);
    const arm = (x,s) => move(sub(x,origin),axis,-s);
    // Bucket the whole wrench at the last cut that fully retains a load.
    // Only stations strictly inside its footprint require partial integration.
    function index(s) {
      let a = 0, b = slots.length;
      while (a+1<b) {
        const m = (a+b)>>1;
        if (slots[m].s<=s+tol) a=m; else b=m;
      }
      return a;
    }
    const bucket = (slot,kind) => slot[kind] ??= new Wrench();
    for (const load of loads) {
      const {line,position:x,force:f,moment:m} = load;
      if (!line) {
        const slot = slots[index(project(x))];
        bucket(slot,"point").apply(arm(x,slot.s),f??zero,m??zero);
        continue;
      }
      const a = project(line.a), b = project(line.b), lo = Math.min(a,b), hi = Math.max(a,b);
      const i = index(lo), slot = slots[i], full = bucket(slot,hi-lo<=tol?"point":"full");
      if ([x,f,m].every(valid)) full.apply(arm(x,slot.s),f,m);
      else lineIntegral(line,0,1,arm(line.a,slot.s),full);
      for (let j=i+1;j<slots.length && slots[j].s<hi-tol;j++) {
        const {s} = slots[j], t = (s-a)/(b-a);
        lineIntegral(line,a<b?t:0,a<b?1:t,arm(line.a,s),bucket(slots[j],"part"));
      }
    }
    for (let k=0;k<faces.length;k++) {
      const {row} = faces[k], lo = bounds[2*k], hi = bounds[2*k+1];
      const i = index(lo), slot = slots[i], full = bucket(slot,hi-lo<=tol?"point":"full");
      const exact = [row.center,row.force,row.moment_center].every(valid);
      if (exact) {
        full.apply(arm(row.center,slot.s),row.force,row.moment_center);
        if (i+1===slots.length || slots[i+1].s>=hi-tol) continue;
      }
      const x = points(row), n = row.pressures.length, start = project(x[0]);
      const clip = patch(row,x,n,coefficients(x.map(p=>dot(sub(p,x[0]),axis)),n));
      if (!exact) full.apply(arm(x[0],slot.s),...clip(-Infinity));
      for (let j=i+1;j<slots.length && slots[j].s<hi-tol;j++) {
        const {s} = slots[j];
        bucket(slots[j],"part").apply(arm(x[0],s),...clip(s-start));
      }
    }

    // Sweep from tip to root. The two samples at a concentrated load are
    // the limits on either side, with no arbitrary station perturbation.
    const sum = new Wrench(), samples = [];
    function emit(slot,side) {
      const current = slot.part ? new Wrench().merge(sum).merge(slot.part) : sum;
      const force = current.vector(0), moment = current.vector(3);
      const axial = dot(axis,moment);
      const torsion = Math.abs(axial)<=eps*xyz.reduce((v,i)=>v+Math.abs(axis[i]*moment[i]),0) ? 0 : axial;
      const bending = xyz.map(i=>{
        const v = moment[i]-torsion*axis[i];
        return Math.abs(v)<=eps*Math.abs(moment[i]) ? 0 : v;
      });
      samples.push({s:slot.s,position:position(slot.s),force,moment,bending,torsion,side,
        forceMagnitude:Math.hypot(...force),bendingMagnitude:Math.hypot(...bending)});
    }
    let last = slots.at(-1).s;
    for (let i=slots.length-1;i>=0;i--) {
      const slot = slots[i];
      for (const f of [sum.sum,sum.error]) {
        const shift = cross(axis,f);
        for (let j=0;j<3;j++) sum.add(j+3,(last-slot.s)*shift[j]);
      }
      last = slot.s;
      sum.merge(slot.full);
      if (slot.point) { emit(slot,"outboard"); sum.merge(slot.point); }
      emit(slot,"inclusive");
    }
    samples.reverse();
    return {axis,origin,samples,min,max};
  }

  return {integrate};
});
