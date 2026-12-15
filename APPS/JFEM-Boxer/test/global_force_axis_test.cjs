'use strict';
const assert = require('node:assert/strict');
const {integrate} = require('../web/global_force_axis.js');
const zero = [0,0,0], z = [0,0,1];
function near(actual,expected,tol=2e-10) {
  if (Array.isArray(expected)) return expected.forEach((v,i)=>near(actual[i],v,tol));
  assert(Math.abs(actual-expected)<=tol*Math.max(1,Math.abs(expected)),actual+' != '+expected);
}
const sample = (data,s,side='inclusive') => {
  const found = data.samples.find(r=>r.side===side && Math.abs(r.s-s)<1e-12);
  assert(found,'Missing '+side+' sample at '+s);
  return found;
};
const rowCut = (row,options={}) => integrate({count:3,faces:[{row}],...options});
const uniform = (geometry,p=1) => ({geometry,pressures:Array(geometry.length>4 ? geometry.length/2 : geometry.length).fill(p)});

for (const options of [{axis:zero},{axis:[NaN,0,0]},{origin:[0,Infinity,0]},{count:1},{count:2002},{count:2.5}])
  assert.throws(()=>integrate(options));

// Signed BASIC loads, including a couple on a negative station. Both sides
// of the tip jump are exact and moments translate to the actual section.
const loads = [
  {position:[2,3,-2],force:[4,5,7],moment:[1,3,2]},
  {position:[0,-1,0],moment:[0,-5,0]}
];
const data = integrate({loads,count:3});
near([data.min,data.max],[-1,3]);
near(sample(data,0).force,[4,5,7]);
near(sample(data,0).moment,[32,-19,0]);
near(sample(data,0).bending,[32,0,0]);
near(sample(data,0).torsion,-19);
near(sample(data,-1).torsion,-24);
near(sample(data,-1,'outboard').torsion,-19);
near(sample(data,3).moment,[11,-19,12]);
near(data.samples.at(-1).moment,zero);
near(data.samples.at(-1).force,zero);
assert.deepEqual(data.samples.slice(-2).map(p=>p.side),['inclusive','outboard']);
const oblique = integrate({origin:[5,2,-1],axis:[3,4,0],loads:[
  {position:[8,6,-1],force:[0,0,10],moment:[1.2,1.6,0]}]});
near(oblique.axis,[.6,.8,0]);
near(sample(oblique,0).bending,[40,-30,0]);
near(sample(oblique,0).torsion,2);
near(sample(oblique,0).forceMagnitude,10);
near(sample(oblique,0).bendingMagnitude,50);
near(sample(oblique,5).position,[8,6,-1]);
const reversed = integrate({axis:[0,-2,0],loads});
near(sample(reversed,0).torsion,5);
near(sample(reversed,0).force,zero);

// Physical line densities fz=1+2y, my=4-y, at x=1. The free couple at
// the midpoint includes the nonuniform force's first moment.
const line = {a:[1,0,0],b:[1,2,0],fa:z,fb:[0,0,5],ma:[0,4,0],mb:[0,2,0]};
const back = {a:line.b,b:line.a,fa:line.fb,fb:line.fa,ma:line.mb,mb:line.ma};
for (const geometry of [line,back]) {
  const d = integrate({loads:[{line:geometry,position:[1,1,0],force:[0,0,6],moment:[4/3,6,0]}],count:3});
  near(sample(d,0).moment,[22/3,0,0]);
  near(sample(d,1).force,[0,0,4]);
  near(sample(d,1).moment,[13/6,-1.5,0]);
  near(sample(d,2).force,zero);
  assert.equal(d.samples.length,3);
}
const transverse = integrate({loads:[{line}],axis:[1,0,0]});
near(sample(transverse,1).force,[0,0,6]);
near(sample(transverse,1,'outboard').force,zero);
const extended = integrate({loads:[{line}],positions:[-1,0,0,4,0,0],count:2});
assert.deepEqual(extended.samples.map(s=>s.s),[-1,0,2,4]);
near(sample(extended,-1).moment,[40/3,0,0]);

// Linear triangle. Use the viewport buffer as a geometry fallback.
const tria = rowCut({nodes:[0,1,2],pressures:[1,3,4],direction:z},
  {positions:Float32Array.of(0,0,0,0,0,1,1,0,0)});
near(sample(tria,.5).force,[0,0,5/12]);
near(sample(tria,.5).moment,[7/96,-9/128,0]);
const square = [[0,0,0],[2,0,0],[2,2,0],[0,2,0]];
const bilinear = rowCut({geometry:square,pressures:[2,6,12,4],direction:z,
  force:[0,0,24],center:[1,1,0],moment_center:[8/3,-4,0]});
assert.deepEqual(sample(bilinear,0).force,[0,0,24]);
near(sample(bilinear,0).moment,[24+8/3,-28,0]);
near(sample(bilinear,1).force,[0,0,14]);
near(sample(bilinear,1).moment,[22/3,-49/3,0]);
const balanced = rowCut({geometry:square,pressures:[-1,-1,1,1],direction:z});
near(sample(balanced,0).force,zero);
near(sample(balanced,0).moment,[4/3,0,0]);
near(sample(balanced,1).moment,[2/3,-1,0]);
// An interior load adds a station and its own jump. The pressure must be
// clipped at that extra cut and the force arm computed in local coordinates.
const shift = [1e10,2e10,-3e10];
const translated = xyz=>xyz.map((v,i)=>v+shift[i]);
const mixed = rowCut(uniform(square.map(translated)),{origin:shift,loads:[{
  position:translated([1,.5,0]),force:[0,0,-3],moment:[0,4,0]
}]});
near(sample(mixed,.5,'outboard').force,[0,0,3]);
near(sample(mixed,.5,'outboard').moment,[2.25,-3,0]);
near(sample(mixed,.5).force,zero);
near(sample(mixed,.5).moment,[2.25,4,0]);
near(sample(mixed,0).moment,[2.5,3,0]);
const diagonal = rowCut(uniform(square),{axis:[1,1,0]});
near(sample(diagonal,Math.SQRT2).force,[0,0,2]);
near(sample(diagonal,Math.SQRT2).moment,[2/3,-2/3,0]);
const flat = rowCut(uniform(square),{axis:z});
near(sample(flat,0).force,[0,0,4]);
near(sample(flat,0,'outboard').force,zero);

// z=uv gives a varying area vector [-v,-u,1]. A prescribed direction
// instead scales with sqrt(1+u²+v²), checked by independent cubature.
const warped = uniform([[0,0,0],[1,0,0],[1,1,1],[0,1,0]]);
const normal = rowCut({...warped,prescribed:false,direction:[-1,-1,2]});
near(sample(normal,.5).force,[-3/8,-1/4,.5]);
near(sample(normal,.5).moment,[1/4,-19/48,-1/16]);
const fixed = rowCut({...warped,prescribed:true,direction:[1,0,0]});
near(sample(fixed,.5).force,[.6890456825768517,0,0]);
near(sample(fixed,.5).moment,[0,.2723187417366151,-.1779453655910743]);
const hyperbola = rowCut(warped,{axis:z});
near(sample(hyperbola,.5).force,[-.125,-.125,.5+.5*Math.log(.5)]);

// T6/Q8 with a parabolic elevation z=4v(1-v). An axial cut in Z can
// cross twice despite every corner being below that plane.
const t6 = uniform([[0,0,0],[1,0,0],[0,1,0],[.5,0,0],[.5,.5,1],[0,.5,1]]);
const q8 = uniform([[0,0,0],[1,0,0],[1,1,0],[0,1,0],[.5,0,0],[1,.5,1],[.5,1,0],[0,.5,1]]);
near(sample(rowCut(t6),.5).force,[0,1/6,1/8]);
near(sample(rowCut(q8),.5).force,[0,1,.5]);
near(sample(rowCut(q8),.5).moment,[-.375,-.25,.5]);
near(sample(rowCut(t6,{axis:z,count:5}),.75).force[2],.25);
near(sample(rowCut(q8,{axis:z,count:5}),.75).force,[0,0,.5]);
// Interior maximum z=1. At z=1/2 the retained projection is a disk.
const dome = uniform(q8.geometry.map(([u,v])=>[u,v,1-4*(u-.5)**2-4*(v-.5)**2]));
const circular = rowCut(dome,{axis:z,count:5});
near([circular.min,circular.max],[-1,1]);
near(sample(circular,.5).force,[0,0,Math.PI/8]);
console.log('Global-force axis checks passed for signed cuts, concentrated jumps, line loads and clipped T3/Q4/T6/Q8 tractions.');
