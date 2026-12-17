'use strict';
const assert = require('node:assert/strict');
const {merge,apply} = require('../web/pressure_offset.js');
const {field,resultants} = require('../web/pressure_loads.js');
const {integrate} = require('../web/global_force_axis.js');
const {cut} = require('../web/pressure_sections.js');
const close = (v,expected) => v.forEach((value,i) =>
  assert(Math.abs(value-expected[i])<2e-12,JSON.stringify([v,expected])));
const z = [0,0,1], zero = [0,0,0];
const flat = {
  type:'PLOAD2',sid:11,eid:7,nodes:[0,1,2,3],pressures:[3,3,3,3],direction:z,
  geometry:[[0,0,0],[1,0,0],[1,1,0],[0,1,0]],
  area:1,center:[.5,.5,0],force:[0,0,3],moment_center:zero,moment:[1.5,-1.5,0]
};
// The second set is reversed in both winding and pressure direction.
// The combined field is p=3-2x. Subtracting 2 yields a pure couple.
const reversed = {
  ...flat,type:'PLOAD4',sid:12,nodes:[0,3,2,1],direction:[0,0,-1],pressures:[0,0,2,2],
  force:[0,0,-1],moment_center:[0,1/6,0],moment:[-.5,2/3,0]
};
const source = [flat,reversed], snapshot = JSON.stringify(source);
const combined = merge(source);
assert.equal(combined.length,1);
assert.equal(combined[0].sid,null);
assert.equal(combined[0].type,'Combined');
assert.deepEqual(combined[0].pressures,[3,1,1,3]);
assert.equal(apply(source,0),source);
assert.throws(()=>apply(source,NaN));
const shifted = apply(combined,2);
const {faces,min,max} = field(shifted,4);
assert.deepEqual([min,max,faces[0].mean],[-1,1,0]);
const totals = resultants(faces,[40,-50,60]);
close(totals.force,zero);
close(totals.moment,[0,1/6,0]);
const stations = integrate({faces,count:3}).samples;
close(stations[0].moment,totals.moment);
close(stations[1].moment,[0,1/12,0]);
const coords = Float32Array.from(flat.geometry.flatMap(([x,y,z])=>[y,z,x]));
const section = cut(coords,faces,{}, {diag:2});
assert.equal(Math.max(...section.trace.pressures),1);
assert.equal(Math.min(...section.trace.pressures),-1);
assert.equal(JSON.stringify(source),snapshot);
assert.deepEqual(apply([flat],3)[0].force,zero);
assert.deepEqual(apply([flat],-2)[0].force,[0,0,5]);

// On x=(r,s,rs), unit normal pressure has an in-plane resultant and
// a nonzero couple about the area centroid. Compare against a full
// quadrature of the shifted pressures, independent of stored resultants.
const cross = (a,b) => [a[1]*b[2]-a[2]*b[1],a[2]*b[0]-a[0]*b[2],a[0]*b[1]-a[1]*b[0]];
const center = [.5251560400538704,.5251560400538704,.2745572005724967];
const local = (f,m) => cross(center,f).map((v,i)=>m[i]-v);
const force = [-8/3,-31/12,9/2], moment = [15/4,-265/72,1/12], unit = [-.5,-.5,1.];
const warped = {
  ...flat,center,area:1.2807892752734047,force,moment,moment_center:local(force,moment),
  geometry:[[0,0,0],[1,0,0],[1,1,1],[0,1,0]],pressures:[1,3,10,4],local_normal:true,
  unit_force:unit,unit_moment_center:local(unit,[2/3,-2/3,0])
};
const corrected = apply([warped],2)[0];
const root = integrate({faces:[{row:{...corrected,force:null}}],count:2}).samples[0];
close(corrected.force,root.force);
close(corrected.moment,root.moment);
const fixed = {...warped,local_normal:false,prescribed:true,force:[0,0,6.050460066773014],
               moment_center:[.1,-.2,0]};
const directed = apply([fixed],2)[0];
close(directed.force,[0,0,6.050460066773014-2*fixed.area]);
close(directed.moment_center,fixed.moment_center);
assert.equal(merge([warped,fixed]).length,2);
assert.equal(merge([flat,{...flat,eid:8}]).length,2);
assert.equal(merge([flat,{...flat,direction:[0,1,0]}]).length,2);
assert.equal(merge([flat,{...flat,shape_nodes:[0,1,2,3,4,5,6,7]}]).length,2);
const cancelled = {...flat,pressures:[-3,-3,-3,-3]};
assert.deepEqual(merge([flat,cancelled])[0].force,zero);
assert.equal(merge([flat,cancelled,{...flat,direction:[0,1,0]}]).length,1);
console.log('Pressure offsets passed for merged sets, force and couple, sections, cuts, warped normals and prescribed traction.');
