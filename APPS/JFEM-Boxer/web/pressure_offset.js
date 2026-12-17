// Display-only surface pressure adjustments. Never mutate the imported deck
// or its cached case rows, which can be shared by multiple subcases.
(function(root, factory) {
  const api = factory();
  if (typeof module === "object" && module.exports) module.exports = api;
  else root.WingPressureOffset = api;
})(globalThis, function() {
  "use strict";
  const xyz = [0,1,2], zero = [0,0,0];
  const vector = v => v?.length === 3 && v.every(Number.isFinite);
  const cross = (a,b) => [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
  const valid = row => [3,4].includes(row.nodes?.length) && row.pressures?.length === row.nodes.length &&
    row.pressures.every(Number.isFinite) && vector(row.direction) && row.direction.some(v=>v!==0);
  const balanced = row => row.pressures.every(p=>p===0);

  // Mirror the native reader's face grouping when the viewer combines raw
  // SIDs or filters the original contributions by card type. Parallel loads
  // on one face form a single field, so its datum is subtracted only once.
  function merge(rows) {
    if (rows.length < 2) return rows;
    const groups = new Map(), result = [], combined = new Set();
    for (const row of rows) {
      if (!valid(row)) { result.push(row); continue; }
      const key = (row.eid ?? "") + ":" + [...row.nodes].sort((a,b)=>a-b).join(",");
      let group = groups.get(key);
      if (!group) groups.set(key,group=[]);
      const i = group.find(i=>{
        const other = result[i];
        return !!row.local_normal === !!other.local_normal &&
          (row.shape_nodes || []).join(",") === (other.shape_nodes || []).join(",") &&
          Math.hypot(...cross(row.direction,other.direction)) <= 1e-12;
      });
      if (i===undefined) {
        group.push(result.length);
        result.push(row);
        continue;
      }
      let other = result[i];
      if (!combined.has(i)) {
        combined.add(i);
        other = result[i] = {...other,pressures:[...other.pressures]};
      }
      const sign = xyz.reduce((s,j)=>s+row.direction[j]*other.direction[j],0)<0 ? -1 : 1;
      other.nodes.forEach((id,j)=>other.pressures[j] += sign*row.pressures[row.nodes.indexOf(id)]);
      for (const k of ["force","moment_center","moment"])
        other[k] = vector(other[k]) && vector(row[k]) ? xyz.map(j=>other[k][j]+row[k][j]) : null;
      if (other.sid!==row.sid) other.sid = null;
      if (other.type!==row.type) other.type = "Combined";
    }
    // Keep a single cancelled direction only when no other direction on
    // this face has a nonzero field. Make exact cancellation exact in loads.
    const drop = new Set();
    for (const group of groups.values()) {
      if (group.length===1 && !combined.has(group[0])) continue;
      const active = group.some(i=>!balanced(result[i]));
      for (const i of group) if (balanced(result[i])) {
        if (active || i!==group[0]) drop.add(i);
        else result[i] = {...result[i], force:[...zero], moment_center:[...zero], moment:[...zero]};
      }
    }
    return drop.size ? result.filter((_,i)=>!drop.has(i)) : result;
  }

  function apply(rows,offset=0) {
    if (offset===0) return rows;
    if (!Number.isFinite(offset)) throw new RangeError("Enter a finite pressure offset.");
    return rows.map(row=>{
      if (!valid(row)) return row;
      const pressures = row.pressures.map(p=>p-offset);
      // Uniform fixed traction acts at the area centroid. A varying normal
      // on a warped Q4 or curved T6/Q8 requires the integrated unit wrench.
      const unit = row.local_normal ? row.unit_force : row.direction.map(v=>v*row.area);
      const couple = row.local_normal ? row.unit_moment_center : zero;
      if (![unit,couple,row.center,row.force,row.moment_center].every(vector))
        return {...row,pressures,force:null,moment_center:null,moment:null}; // Reimport older geometry.
      const uniform = row.pressures.every(v=>v===row.pressures[0]);
      function adjusted(original,coefficient) {
        return xyz.map(i=>{
          if (uniform) return pressures[0] && coefficient[i] ? pressures[0]*coefficient[i] : 0;
          const correction = offset*coefficient[i], value = original[i]-correction;
          return Math.abs(value)<=32*Number.EPSILON*(Math.abs(original[i])+Math.abs(correction)) ? 0 : value;
        });
      }
      const force = adjusted(row.force,unit), moment_center = adjusted(row.moment_center,couple);
      const moment = cross(row.center,force).map((v,i)=>v+moment_center[i]);
      return {...row,pressures,force,moment_center,moment};
    });
  }
  return {merge,apply};
});
