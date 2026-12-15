'use strict';
const assert = require('node:assert/strict');
const {field, resultants, momentAbout} = require('../web/pressure_loads.js');
const workspace = require('../web/workspace.js');
const face = (eid,nodes,center,force,moment_center=[0,0,0]) => ({
  row:{eid,nodes,center,force,moment_center,area:1}
});

// Combine independent directions on one element, including a pure couple on
// opposed faces. Preserve the moment from each individual line of action.
const faces = [
  face(7,[0,1,2],[0,0,0],[0,4,0]),
  face(7,[3,4,5],[2,0,0],[0,-4,0]),
  face(7,[0,1,2],[0,0,0],[2,0,0],[0,1,0]),
  face(3,[6,7,8],[0,1,0],[0,0,3])
];
const original = JSON.stringify(faces);
const r = resultants(faces);
assert.deepEqual(r.reference,[0,0,0]);
assert.deepEqual(r.elements.map(e=>e.eid),[3,7]);
assert.deepEqual(r.elements[1].force,[2,0,0]);
assert.deepEqual(r.elements[1].nodes,[0,1,2,3,4,5]);
assert.deepEqual(r.force,[2,0,3]);
assert.deepEqual(r.moment,[3,1,-8]);
assert.deepEqual(momentAbout(faces,[2,3,4]),[-6,-1,-2]);
assert.equal(JSON.stringify(faces),original);

// A GRID polygon with uncertain ownership stays distinct from a coincident
// element. Repeated GRID records remain one entry, irrespective of winding.
const grid = resultants([
  face(null,[2,0,1],[0,0,0],[1,0,0]),
  face(null,[0,1,2],[0,0,0],[0,0,4]),
  face(3,[0,1,2],[0,0,0],[-1,0,0])
],[0,0,0],[110,105,601]);
assert.equal(grid.elements.length,2);
assert.equal(grid.elements[1].id,'Face 105/110/601');
assert.deepEqual(grid.force,[0,0,4]);
assert.equal(resultants([]),null);
assert.equal(resultants([...faces,{row:{}}]),null);

// A small independent component must survive cancellation of a much larger
// component. The tiny local moment survives a large common translation.
const far = [1e11,0,0];
const pair = [face(1,[0,1,2],far,[1e-22,0,-.3],[0,1e-25,0]),
  face(2,[3,4,5],far,[0,0,.1+.2])];
assert.deepEqual(resultants(pair,far).force,[1e-22,0,0]);
assert.deepEqual(momentAbout(pair,far),[0,1e-25,0]);
const zero = field([{nodes:[0,1,2],pressures:[.1,.2,-.3],direction:[0,1,0]}],3);
assert.equal(zero.peak,0);

const view = controls => ({controls, layers:{},loadLayers:{PLOAD_FORCES:true,PLOAD_RESULTANT:false,PLOAD_MOMENT:true},
  camera:{target:[0,0,0],alpha:0,beta:1,radius:10},workspace:{activeTab:'ploads',width:360,collapsed:false},activeCase:1});
workspace.validateView(view({'pload-ref-x':'-1.24e+3','pload-resultant-scale':'0.01','show-pload-values':true}));
for (const v of ['',' ','NaN','Infinity','1e500']) assert.throws(()=>workspace.validateView(view({'pload-ref-y':v})));
for (const v of ['0','101','NaN']) assert.throws(()=>workspace.validateView(view({'pload-force-scale':v})));
assert.throws(()=>workspace.validateView(view({'show-pload-moment-values':'true'})));
const sectionDefaults = {
  'show-pload-cuts':false, 'show-pload-cut-diagram':true, 'show-pload-cut-planes':false,
  'pload-cut-nx':'0', 'pload-cut-ny':'1', 'pload-cut-nz':'0',
  'pload-cut-x':'0', 'pload-cut-y':'0', 'pload-cut-z':'0',
  'pload-cut-count':'1', 'pload-cut-step':'1', 'pload-cut-scale':'1'
};
const sectionInputs = Object.fromEntries(Object.entries(sectionDefaults).map(([id,v]) =>
  [id, typeof v==='boolean' ? {defaultChecked:v} : {defaultValue:v}]));
const sectionDoc = {getElementById:id=>sectionInputs[id]};
const legacy = workspace.completeView(view({}),sectionDoc);
for (const [id,v] of Object.entries(sectionDefaults)) assert.equal(legacy.controls[id],v,id);
const sections = {
  'show-pload-cuts':true, 'show-pload-cut-diagram':false, 'show-pload-cut-planes':true,
  'pload-cut-nx':'1', 'pload-cut-ny':'0', 'pload-cut-nz':'-1',
  'pload-cut-x':'1.4e3', 'pload-cut-y':'-4', 'pload-cut-z':'8',
  'pload-cut-count':'200', 'pload-cut-step':'-1.5', 'pload-cut-scale':'0.01'
};
const restored = workspace.completeView(view(sections),sectionDoc);
workspace.applyControls(sectionDoc,restored.controls);
for (const [id,v] of Object.entries(sections)) assert.equal(sectionInputs[id][typeof v==='boolean'?'checked':'value'],v,id);
for (const [key,invalid] of Object.entries({
  'show-pload-cuts':['true'], 'show-pload-cut-diagram':[1], 'show-pload-cut-planes':['false'],
  'pload-cut-count':['0','1.25','201'], 'pload-cut-ny':['NaN',''], 'pload-cut-x':[' ','1e999'],
  'pload-cut-step':['0','-0','Infinity'], 'pload-cut-scale':['0.009','101']
})) for (const value of invalid) assert.throws(()=>workspace.validateView(view({[key]:value})));
assert.throws(()=>workspace.validateView(view({'pload-cut-nx':'0','pload-cut-ny':'-0','pload-cut-nz':'0'})),/normal/);
console.log('PLOAD resultants, cancellation, GRID grouping, shifted moments and Study validation passed.');
