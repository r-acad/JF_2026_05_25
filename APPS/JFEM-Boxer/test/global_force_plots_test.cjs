const assert=require("node:assert/strict");
const plots=require("../web/global_force_plots.js");
const data={origin:[10,-2,13],axis:[0,0,1],samples:[
  {s:-2,position:[10,-2,11],force:[-3,4,0],bending:[-5,12,0],torsion:-7,moment:[-5,12,-7],side:"inclusive"},
  {s:1,position:[10,-2,14],force:[-3,4,0],bending:[7,21,0],torsion:-7,moment:[7,21,-7],side:"inclusive"},
  {s:1,position:[10,-2,14],force:[0,0,0],bending:[0,0,0],torsion:0,moment:[0,0,0],side:"outboard"}
]};
const before=JSON.stringify(data),p=data.samples[0];
assert.equal(plots.value(p,"force"),5);
assert.equal(plots.value(p,"bending"),13);
assert.equal(plots.value(p,"torsion"),-7);
assert.equal(plots.value(p,"force","shear",[0,1,0]),3);
assert.equal(plots.value(p,"force","shear",data.axis),5);
assert.equal(plots.value({force:[3,4,0]},"force","shear",[.6,.8,0]),0);
assert.equal(plots.value({force:[3,1e15,4]},"force","shear",[0,-1,0]),5);
const oblique=[0,Math.SQRT1_2,Math.SQRT1_2];
assert(Math.abs(plots.value(p,"force","shear",oblique)-Math.sqrt(17))<1e-13);
for(const key of ["force","bending"]){
  assert.deepEqual(["x","y","z"].map(axis=>plots.value(p,key,axis)),p[key]);
}

for(const values of [[0],[1,1],[-32,-11],[-3,4,0],[-8.23e-12,9.3e-13],[2e10,1.1e10]]){
  const {min,max,ticks}=plots.scale(values);
  assert(values.every(v=>min<=v && max>=v));
  assert(min<max && ticks.includes(0));
  assert(ticks.every((v,i)=>Number.isFinite(v) && (!i||v>ticks[i-1])));
  assert(ticks.length<=7);
}

// The two sides of a jump are selectable at exactly the same axial station.
const points=[{x:10,y:15},{x:60,y:120},{x:60,y:10}];
assert.equal(plots.nearest(points,5,120),0);
assert.equal(plots.nearest(points,57,90),1);
assert.equal(plots.nearest(points,60,8),2);
const [headers,...rows]=plots.csv(data).trim().split("\r\n").map(line=>line.split(","));
assert.equal(rows.length,data.samples.length);
assert(rows.every(row=>row.length===headers.length));
assert.deepEqual(rows.map(row=>row.slice(0,2)),[["-2","inclusive"],["1","inclusive"],["1","outboard"]]);
assert.deepEqual(rows[0].slice(2).map(Number),[...p.position,...p.force,5,...p.moment,...p.bending,13,-7,...data.axis,...data.origin]);
assert.equal(JSON.stringify(data),before);
console.log("PASS global load diagrams, transverse shear, signed components, zero baseline, repeated stations and full CSV");
