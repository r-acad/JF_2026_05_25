'use strict';
const assert = require('node:assert/strict');
const {cut} = require('../web/pressure_sections.js');

// Author fixtures in BASIC XYZ, convert only at the two viewport boundaries.
const positions = nodes => Float32Array.from(nodes.flatMap(([x,y,z]) => [y,z,x]));
const face = (nodes, pressures, eid=51, direction=[0,0,1]) => ({row:{nodes, pressures, eid, direction}});
const eps = 2e-6;
function close(actual, expected) {
  assert.ok(Math.abs(actual-expected) < eps, `expected ${expected}, got ${actual}`);
}
function vertices({points, pressures}) {
  assert.equal(points.length % 3, 0);
  assert.ok(Array.from(points).every(Number.isFinite));
  if (pressures?.length) assert.equal(pressures.length, points.length / 3);
  return Array.from({length:points.length/3}, (_,i) =>
    [points[3*i+2], points[3*i], points[3*i+1], pressures?.[i]]);
}
function range(values, lo, hi) {
  close(Math.min(...values), lo);
  close(Math.max(...values), hi);
}

// Triangle in z=2. At y=0 the trace runs from (2,0,2) to (5,0,2) with
// p=2x+y-7, so the two ends of the diagram must be on opposite sides.
const xyz = positions([[2,-1,2],[6,-1,2],[2,3,2]]);
const triangle = [face([0,1,2], [-4,4,0])];
const before = JSON.stringify([xyz,triangle]);
function triangleHeight(config,diag) {
  const section = cut(xyz,triangle,config,{diag});
  assert.equal(section.count,1);
  assert.equal(section.planes.points.length,0);
  assert.ok(section.ordinates.points.length > 0);
  const trace = vertices(section.trace), diagram = vertices(section.diagram);
  assert.equal(trace.length % 2,0);
  range(trace.map(v=>v[0]),2,5);
  range(diagram.map(v=>v[3]),-3,3);
  for (const [x,y,z,p] of trace) {
    close(y,0); close(z,2); close(p,2*x-7);
  }
  const height = Math.max(...diagram.map(v=>v[2]-2));
  assert.ok(height > eps);
  for (const [x,y,z,p] of diagram) {
    close(y,0); close(p,2*x-7);
    close(z-2,height*p/3);
  }
  for (const [,y] of vertices(section.ordinates)) close(y,0);
  return height;
}
const height = triangleHeight({},8);
close(triangleHeight({scale:2},8),2*height);
close(triangleHeight({scale:1},16),2*height);
assert.equal(JSON.stringify([xyz,triangle]),before);

// On a vertical face reversing just the GRID order reverses the positive
// pressure side. The explicit load direction is parallel to the cut normal.
const vertical = positions([[0,-4,0],[0,-4,2],[3,-4,0]]);
for (const sign of [1,-1]) {
  const nodes = sign===1 ? [0,1,2] : [2,1,0];
  const slice = cut(vertical,[face(nodes,[2,2,2],51,[0,0,-1])],
    {normal:[0,0,1],origin:[0,0,.5]},{diag:4});
  assert.equal(slice.count,1);
  const curve = vertices(slice.diagram);
  range(curve.map(v=>v[0]),0,2.25);
  for (const [,y,z,p] of curve) {
    close(z,.5); close(p,2);
    assert.ok(sign*(y+4)>0, 'diagram follows face winding');
  }
}

// Intersect a unit quad with x+2y+2z=3.25, and p=1+2x+3y-8xy.
// This restriction is quadratic, so interpolating only the two trace ends
// (or assigning one value to each of two triangular halves) gives wrong p.
const quad = positions([[0,0,1.25],[1,0,1.25],[1,1,1.25],[0,1,1.25]]);
const faces = [face([0,1,2,3],[1,3,-2,4],51,[1,0,0])];
const oblique = {normal:[1,2,2],origin:[.25,.25,1.25],planes:true};
const section = cut(quad,faces,oblique,{diag:3});
assert.equal(section.count,1);
for (const part of [section.trace,section.diagram,section.ordinates,section.planes]) {
  assert.ok(part.points.length > 0);
  for (const [x,y,z] of vertices(part)) close(x+2*y+2*z,3.25);
}
const trace = vertices(section.trace);
range(trace.map(v=>v[0]),0,.75);
range(trace.map(v=>v[1]),0,.375);
assert.ok(trace.some(([x])=>x>eps && x<.75-eps), 'sample the bilinear field inside the cut');
for (const [x,y,z,p] of trace) {
  close(z,1.25);
  close(p,1+2*x+3*y-8*x*y);
}
// Projection of geometric +Z into the plane is parallel to (-2,-4,5).
// The unrelated prescribed load direction must not drive the offset.
const diagram = vertices(section.diagram);
const multiplier = (diagram[0][2]-1.25)/(5*diagram[0][3]);
assert.ok(multiplier > 0);
for (const [x,y,z,p] of diagram) {
  const d = (z-1.25)/5, u = x+2*d, v = y+4*d;
  close(d,multiplier*p);
  assert.ok(u >= -eps && u <= .75+eps && v >= -eps && v <= .375+eps);
  close(p,1+2*u+3*v-8*u*v);
}

// Non-unit normal and negative spacing. Two planes hit the model and each
// passes through two faces. The count is of hit stations, not line segments.
const split = [face([0,1,2],[1,1,1]),face([0,2,3],[-2,-2,-2],52)];
const descending = {origin:[5,1.25,-3],normal:[0,7,0],step:-.5,count:4,diagram:false,planes:true};
const multi = cut(quad,split,descending,{diag:3});
assert.equal(multi.count,2);
assert.equal(multi.diagram.points.length,0);
assert.equal(multi.ordinates.points.length,0);
const samples = vertices(multi.trace);
for (const station of [.25,.75]) {
  const hits = samples.filter(([,y])=>Math.abs(y-station)<eps);
  range(hits.map(v=>v[0]),0,1);
  range(hits.map(v=>v[3]),-2,1);
}
for (const [x,y,z,p] of samples) {
  assert.ok(Math.abs(y-.25)<eps || Math.abs(y-.75)<eps);
  close(z,1.25);
  if (Math.abs(x-y)>eps) close(p,x>y ? 1 : -2);
}
// At the shared mesh edge, a step joins the separate pressure levels at
// the same chord coordinate. An exploded neighbor must remain disconnected.
const nextTo = {origin:[0,.5,0]};
const joined = vertices(cut(quad,split,nextTo,{diag:3}).diagram);
const hasJump = samples => samples.some(([x,y,z,p],i) =>
  !(i%2) && Math.abs(x-.5)<eps && Math.abs(samples[i+1][0]-.5)<eps && samples[i+1][3]!==p);
assert.ok(hasJump(joined));
const separate = cut(quad,split,nextTo,{diag:3,offsetElement:id=>id===52 ? [0,0,.2] : null});
assert.ok(!hasJump(vertices(separate.diagram)));
const flat = cut(quad,faces,{origin:[0,0,1.25],normal:[0,0,1]},{diag:3});
assert.equal(flat.coincident,1);
assert.ok(flat.trace.points.length);
assert.equal(flat.diagram.points.length,0);
const zero = cut(quad,[face([0,1,2,3],[0,0,0,0])],nextTo,{diag:3});
assert.ok(zero.trace.points.length);
assert.equal(zero.diagram.points.length,0);
const missed = cut(quad,faces,{origin:[0,2,0],count:3},{diag:3});
assert.equal(missed.count,0);
for (const part of [missed.trace,missed.diagram,missed.ordinates]) assert.equal(part.points.length,0);

// z=(2x-1)(2y-1) has two disconnected hyperbolic branches at z=1/4.
// Verify the actual patch intersection and ensure no segment bridges the gap.
const saddle = positions([[0,0,1],[1,0,-1],[1,1,1],[0,1,-1]]);
const branches = cut(saddle,[face([0,1,2,3],[5,-5,-5,5])],
  {normal:[0,0,1],origin:[0,0,.25]},{diag:3});
assert.equal(branches.count,1);
const samples3D = vertices(branches.trace);
range(samples3D.filter(v=>v[0]<.5).map(v=>v[0]),0,.375);
range(samples3D.filter(v=>v[0]>.5).map(v=>v[0]),.625,1);
for (const [i,[x,y,z,p]] of samples3D.entries()) {
  close(z,.25);
  close((2*x-1)*(2*y-1),z);
  close(p,5-10*x);
  if (i%2) assert.equal(x<.5,samples3D[i-1][0]<.5);
}
for (const part of [branches.diagram,branches.ordinates]) {
  for (const [,,z] of vertices(part)) close(z,.25);
}

// Equal endpoint pressures do not imply a constant cut. On x+y=1,
// p=4xy peaks at the midpoint and vanishes at both ends.
const interior = cut(quad,[face([0,1,2,3],[0,0,4,0])],
  {normal:[1,1,0],origin:[.5,.5,0]},{diag:3});
range(interior.trace.pressures,0,1);
range(interior.diagram.pressures,0,1);

// Interpolation on an edge must ignore the far corners, even if they are
// many orders of magnitude larger than the loads on the edge itself.
const tiny = cut(quad,[face([0,1,2,3],[1e14,1e-4,2e-4,-1e14])],
  {normal:[1,0,0],origin:[1,0,0]},{diag:3});
range(tiny.trace.pressures,1e-4,2e-4);

// Faces sharing an on-plane edge and a prescribed load direction can still
// have opposite projected geometric normals. Keep both diagram branches.
const fold = positions([[0,0,0],[1,0,0],[0,1,1],[0,1,-1]]);
const folded = cut(fold,[face([0,1,2],[1,1,1]),face([1,0,3],[1,1,1],52)],{},{diag:3});
const heights = vertices(folded.diagram).map(v=>v[2]);
assert.ok(Math.min(...heights)<0 && Math.max(...heights)>0);

for (const config of [
  {normal:[0,0,0]}, {normal:[NaN,1,0]}, {origin:[0,Infinity,0]},
  {count:0}, {count:1.5}, {count:2,step:0}, {step:NaN}, {scale:-1}
]) assert.throws(()=>cut(quad,faces,config,{diag:3}));
console.log('PLOAD cuts passed for signed triangle and bilinear quad pressures, inclined planes, reverse spacing, scaling and validation.');
