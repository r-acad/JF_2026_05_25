'use strict';
const assert=require('node:assert/strict');
const {sourceSets,select,gridCoordinates}=require('../web/global_forces.js');
const {field,resultants,components,equivalentApplication}=require('../web/pressure_loads.js');
const {integrate}=require('../web/global_force_axis.js');
const workspace=require('../web/workspace.js');

const patch=(type,p)=>({
  sid:5,type,eid:7,nodes:[0,1,2,3],pressures:[p,p,p,p],direction:[0,0,1],
  center:[.5,.5,0],area:1,force:[0,0,p],moment_center:[0,0,0],
  geometry:[[0,0,0],[1,0,0],[1,1,0],[0,1,0]]
});
const point=(type,sid,position,force,moment=[0,0,0])=>({type,sid,position,force,moment});
const source={
  method:'imported',
  pressure_faces:[patch('PLOAD',4)],
  pressure_by_type:[patch('PLOAD',7),patch('PLOAD2',-3)],
  external_loads:[point('FORCE',12,[0,3,0],[2,0,0]),point('MOMENT',5,[0,2,0],[0,0,0],[1,2,3])],
  force_stations:[{force:[999,0,0]}],moment_stations:[{moment:[0,999,0]}]
};
const snapshot=JSON.stringify(source);
assert.deepEqual(sourceSets(source),[]);
assert.deepEqual(sourceSets({...source,pressure_unselected:true}),[5,12]);
function check(type,force,moment,sid=null) {
  const {rows,loads}=select(source,sid,type);
  const faces=field(rows,4).faces;
  const r=resultants(faces,[0,0,0],[],loads);
  assert.deepEqual(r.force,force,type);
  assert.deepEqual(r.moment,moment,type);
  const root=integrate({loads,faces,count:5}).samples[0];
  assert.deepEqual(root.force,r.force);
  assert.deepEqual(root.moment,r.moment);
  assert.equal(root.torsion,r.moment[1]);
}
check('ALL',[2,0,4],[3,0,-3]);
check('PRESSURE',[0,0,4],[2,-2,0]);
check('PLOAD2',[0,0,-3],[-1.5,1.5,0]);
check('MOMENT',[0,0,0],[1,2,3]);
check('FORCE',[2,0,0],[0,0,-6]);
check('ALL',[0,0,4],[3,0,3],5);
check('ALL',[2,0,0],[0,0,-6],12);
assert.equal(select(source,12,'PLOAD2').type,'ALL');
assert.equal(select(source,null,'ALL').rows.length,1);
assert.deepEqual(select(source,null,'ALL').types,['ALL','PRESSURE','FORCE','MOMENT','PLOAD','PLOAD2']);
assert.equal(JSON.stringify(source),snapshot);

const center=[1,2,3];
const shifted=resultants(field(source.pressure_faces,4).faces,center,[],source.external_loads);
assert.deepEqual(shifted.moment,[-5,-2,1]);
const close=(v,w)=>v.forEach((value,i)=>assert(Math.abs(value-w[i])<1e-12,JSON.stringify([v,w])));
const equivalent=equivalentApplication(shifted);
assert.equal(equivalent.kind,'wrench');
close(equivalent.point,[0,.9,0]);
const atOrigin=equivalentApplication(resultants(field(source.pressure_faces,4).faces,[0,0,0],[],source.external_loads));
close(equivalent.point,atOrigin.point);
close(equivalent.residual,atOrigin.residual);
close(equivalent.residual,[-.6,0,-1.2]);
// Transporting the single force and free moment back to R must recover the
// original selected pressure + FORCE + MOMENT system, including all signs.
const reassembled=resultants([],center,[],[point('FORCE',1,equivalent.point,shifted.force,equivalent.residual)]);
close(reassembled.moment,shifted.moment);
assert(Math.abs(equivalent.point.reduce((sum,v,i)=>sum+v*shifted.force[i],0))<1e-13);
const negative=resultants([],[-4,3,-7],[],[point('FORCE',1,[1,7,5],[0,-3,0])]);
assert.deepEqual(equivalentApplication(negative),{kind:'force',point:[1,0,5],residual:[0,0,0]});
for (const factor of [1e-200,-1,1e200]) {
  const action={reference:[3,7,-4],force:[0,0,2*factor],moment:[-4*factor,-8*factor,6*factor]};
  const application=equivalentApplication(action);
  assert.equal(application.kind,'wrench');
  close(application.point,[7,5,0]);
  assert.deepEqual(application.residual,[0,0,6*factor]);
}
const totals={force:[-4,0,3],moment:[5,-7,-1]};
assert.deepEqual(components(totals,['both','both','off']).map(e=>[e.kind,e.axis,e.vector]),[
  ['force','x',[-4,0,0]],['moment','x',[5,0,0]],['moment','y',[0,-7,0]]
]);
assert.deepEqual(components(totals,['moment','force','force']).map(e=>e.value),[5,3]);
assert.deepEqual(components(totals,['off','off','off']),[]);
for(const kind of ['force','moment']){
  const vectors=components(totals,['both','both','both']).filter(e=>e.kind===kind);
  assert.deepEqual([0,1,2].map(i=>vectors.reduce((s,e)=>s+e.vector[i],0)),totals[kind]);
}
// A 4.8-unit span rounds up in Float32, otherwise creating a spurious
// extra sample just past an interior load boundary at station 1.8.
const bytes=new Uint8Array(49).subarray(1);
const binary=new DataView(bytes.buffer,1);
binary.setFloat64(32,4.8,true);
const basicXYZ=gridCoordinates(bytes);
assert.equal(gridCoordinates(bytes),basicXYZ);
const precision=integrate({positions:Float32Array.of(0,0,0,4.8,0,0),basicXYZ,count:81,
  loads:[point('FORCE',12,[0,1.8,0],[0,0,1])]});
assert.equal(precision.max,4.8);
assert.equal(precision.samples.length,82);
const balanced=[
  point('FORCE',1,[0,4,0],[1,0,0]),point('FORCE',1,[0,1,0],[-1,0,0]),
  point('MOMENT',1,[0,2,0],[0,0,0],[0,0,3])
];
assert.deepEqual(resultants([],center,[],balanced).moment,[0,0,0]);
assert.deepEqual(equivalentApplication(resultants([],center,[],balanced)),
  {kind:'zero',point:null,residual:[0,0,0]});
assert.deepEqual(equivalentApplication(resultants([],center,[],balanced.slice(0,2))),
  {kind:'couple',point:null,residual:[0,0,-3]});
const nearBalance=[...balanced,point('FORCE',1,center,[Number.EPSILON,0,0])];
assert.equal(equivalentApplication(resultants([],center,[],nearBalance)).point,null);
const legacy=select({method:'imported',force_stations:source.force_stations},null,'ALL');
assert.equal(legacy.loads.length,0);
assert.match(legacy.warnings.join(' '),/Reimport/);
const broken=select({external_loads:[...balanced,point('FORCE',1,center,[NaN,0,0])]},null,'ALL');
assert.equal(broken.loads.length,3);
assert.match(broken.warnings.join(' '),/omitted/);

const view=controls=>({controls,layers:{},loadLayers:{PLOAD_COUPLES:true},
  camera:{target:[0,0,0],alpha:0,beta:1,radius:10},workspace:{activeTab:'ploads',width:360,collapsed:false},activeCase:1});
workspace.validateView(view({'global-load-type':'PLOAD4 LINE','show-global-axis':true,
  'global-axis-x':'-3','global-axis-y':'0','global-origin-z':'5.06e4','global-stations':'2',
  'global-force-component':'magnitude','global-bending-component':'x','show-pload-couple-values':true}));
workspace.validateView(view({'global-vector-x':'force','global-vector-y':'both','global-vector-z':'moment',
  'show-global-component-values':true,'global-force-component':'shear','global-plots-light':true,
  'show-global-application-point':true,'show-global-reference-axes':false,'show-global-line-colors':true,
  'pload-offset':'-3.5','pload-set-select':'all','global-axis-mode':'points','global-end-y':'2'}));
assert.throws(()=>workspace.validateView(view({'global-axis-mode':'points','global-end-y':'0'})));
assert.throws(()=>workspace.validateView(view({'global-axis-mode':'points','global-origin-y':'2','global-end-y':'2'})));
for(const [id,value] of Object.entries({'global-load-type':'bad','global-stations':'2002',
  'global-axis-mode':'plane','global-end-z':'NaN','pload-offset':'Infinity','pload-set-select':'both',
  'global-vector-y':'x','global-vector-x':true,'global-plots-light':'false','global-bending-component':'shear',
  'global-axis-y':'-0','global-origin-x':'','global-force-component':'xx','global-bending-component':'4',
  'show-global-axis':'false','show-pload-couple-values':2,'pload-couple-scale':'0','show-global-application-point':'off'})){
  assert.throws(()=>workspace.validateView(view({[id]:value})));
}
console.log('Mixed loads, equivalent points, shifted resultants, diagram agreement, types, raw sets and Study validation passed.');
