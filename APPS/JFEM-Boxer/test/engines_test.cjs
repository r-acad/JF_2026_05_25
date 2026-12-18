'use strict';
const assert = require('node:assert/strict'), fs = require('node:fs'), path = require('node:path'), vm = require('node:vm');
const E = require('../web/engines.js'), locks = require('../web/parameter_locks.js');
let checks = 0;
assert.deepEqual(E.normalize([]), []); checks++;
assert.deepEqual(E.normalize([{name:' A '}])[0], {...E.defaults,name:'A'}); checks++;
assert.equal(E.normalize([{name:'A',front_rib:3,aft_rib:3}])[0].aft_rib,3); checks++;
assert.equal(E.normalize([{name:'A'}])[0].aerodynamic_diameter,0); checks++;
const pod={name:'A',x:.1,y:2,z:-.8,length:1.6,aerodynamic_diameter:.6};
assert.deepEqual(E.aerodynamicGeometry([{...pod,mass:90},{name:'B'},{...pod,name:'C',enabled:false}]),[pod]); checks++;
// A new engine attaches automatically: rib 0 is the rib in line with the engine.
assert.deepEqual([E.defaults.front_rib,E.defaults.aft_rib],[0,0]); checks++;
assert.deepEqual([E.defaults.mount_model,E.defaults.aft_patch_nodes,E.defaults.mount_mass_kg],['rigid',1,0]); checks++;
const candidateRibs=Array.from({length:3},(_,i)=>({upper:10*i,lower:10*i+1,upper_y:i,lower_y:i,
  candidates:Array.from({length:7},(_,k)=>[10*i+1+k,.2+.1*k])}));
for(const [width,xc,expected] of [[1,.49,[14]],[3,.49,[13,14,15]],[5,0,[11,12,13,14,15]],[5,1,[13,14,15,16,17]]]){
  const [preview]=E.previewGeometry([{...pod,mount_model:'elastic',mount_mass_kg:7,aft_patch_nodes:width,aft_xc:xc}],candidateRibs);
  assert.deepEqual(preview.mounts[1].nodes,[1,21,...expected]);checks++;
}
assert.throws(()=>E.previewGeometry([{...pod,aft_patch_nodes:5}],candidateRibs.map(r=>({...r,candidates:r.candidates.slice(0,4)}))),/only 4/);checks++;
assert.equal(E.normalize([pod])[0].aft_cap_length_m,0);checks++;
assert.deepEqual(E.aerodynamicGeometry([{...pod,aft_cap_length_m:.4}]),[pod]);checks++;
for(const length of [-1,NaN,Infinity,'0.5',null,true]){
  assert.throws(()=>E.normalize([{...pod,aft_cap_length_m:length}]),/aft cap length/);checks++;
}
// Nonuniform cap mesh. A half-length of .2 cuts the first segment on
// one side and ends exactly at a node on the other (including roundoff).
const padRibs=Array.from({length:5},(_,i)=>({upper:10*i,lower:10*i+1,upper_y:i,lower_y:i,
  candidates:Array.from({length:5},(_,k)=>[10*i+1+k,.2+.1*k]),
  lower_span:[i-1,i,i+1].filter(j=>j>=0&&j<=4).map(j=>[10*j+1,j])}));
const refined=structuredClone(padRibs);
for(const i of [1,3])refined[i].lower_span=[
  [10*i-9,i-1],[100*i+1,i-.4],[100*i+2,i-.1],[10*i+1,i],
  [100*i+3,i+.2],[100*i+4,i+.45],[10*i+11,i+1]];
const layout=(length,settings={},catalog=refined)=>E.previewGeometry(
  [{...pod,aft_xc:.4,aft_cap_length_m:length,...settings}],catalog)[0].mounts.map(m=>m.nodes);
assert.deepEqual(layout(0),[[10,30],[11,31,23]]);checks++;
assert.deepEqual(layout(.4),[[10,30],[101,102,11,103,301,302,31,303,23]]);checks++;
assert.deepEqual(layout(.41,{aft_patch_nodes:3,mount_model:'elastic'}),
  [[10,30],[101,102,11,103,104,301,302,31,303,304,22,23,24]]);checks++;
// Node 21 participates in both pads and the lower rib patch.
assert.deepEqual(layout(2,{aft_xc:.2,aft_patch_nodes:3},padRibs),[[10,30],[1,11,21,31,41,22,23]]);checks++;
const reversed=refined.map(r=>({...r,lower_y:-r.lower_y,lower_span:r.lower_span.map(([n,y])=>[n,-y])}));
assert.deepEqual(layout(.4,{aft_rib:3},reversed),layout(.4));checks++;
assert.throws(()=>layout(2.01),/half the pad length/);checks++;
assert.throws(()=>layout(.1,{aft_rib:2}),/half the pad length/);checks++;
assert.throws(()=>layout(.1,{aft_rib:4}),/half the pad length/);checks++;
assert.throws(()=>layout(.1,{},candidateRibs),/refresh the wing mesh/);checks++;
assert.throws(()=>layout(Number.MIN_VALUE),/larger pad length/);checks++;
const invalid=structuredClone(refined);invalid[1].lower_span[2][1]=1.01;
assert.throws(()=>layout(.4,{},invalid),/monotone/);checks++;
invalid[1].lower_span[2][1]=1-Number.EPSILON;
assert.throws(()=>layout(.4,{},invalid),/monotone/);checks++;
for(const edit of [{mount_model:'spring'},{aft_patch_nodes:2},{aft_patch_nodes:'3'},{mount_mass_kg:5},
  {mount_model:'elastic',mount_mass_kg:-1},{mount_k_translation:0},{mount_k_rotation:Infinity},
  {mount_force_allowable_N:NaN},{mount_moment_allowable_Nm:-2}]){
  assert.throws(()=>E.normalize([edit]));checks++;
}
assert.deepEqual((({front_rib,aft_rib})=>[front_rib,aft_rib])(E.normalize([{name:'A'}])[0]),[0,0]); checks++;
assert.equal(E.normalize([{name:'A',front_rib:0,aft_rib:4}])[0].aft_rib,4); checks++;
for (const edit of [{name:''},{name:null},{enabled:1},{aerodynamic_diameter:-1},{aerodynamic_diameter:NaN},{aerodynamic_diameter:'1'},{mass:0},{length:0},{mass:NaN},{length:Infinity},{x:null},{y:'1'},{z:Infinity},{front_rib:-1},{aft_rib:1.5},{aft_xc:-.1},{aft_xc:1.1},{unknown:1},
 {E:0},{G:-1},{A:0},{I1:0},{I2:0},{J:0},{E:Infinity},{G:null},{A:'0.01'},{I1:NaN},{I2:Infinity},{J:null}]) {
  assert.throws(() => E.normalize([{...E.defaults,...edit}])); checks++;
}
// A follower aerodynamic force and a fixed thrust can share the same node.
const viewer=require('../web/geometry_export.js');
const station={node_index:3,gid:88,target_rbe3_eid:null,follower_forces:true};
const records=viewer.loadStations({force_stations:[
  {...station,target_kind:'engine_aero',force:[-2,1,7]},
  {...station,target_kind:'engine_mass',force:[-60,0,-12]},
  {...station,target_kind:'engine_mass',node_index:4,gid:89,target_rbe3_eid:103,force:[0,0,-5]}]});
assert.equal(records[0].source,'aerodynamic');checks++;
assert.deepEqual(records.map(s=>s.follower_forces),[true,false,false]);checks++;
assert.deepEqual(records.map(s=>s.target_rbe3_eid),[null,null,103]);checks++;
assert.deepEqual(viewer.loadsByNode(records).get(3).force,[-62,1,-5]);checks++;
assert.deepEqual(viewer.loadsByNode(records).get(4).force,[0,0,-5]);checks++;
assert.throws(()=>E.normalize([{name:'A'},{name:' A '}])); checks++;
assert.throws(()=>E.normalize(Array.from({length:101},(_,i)=>({name:'E'+i})))); checks++;
assert.equal(locks.scope('engines.items'),'mesh'); checks++;
assert(locks.GROUPS.mesh.includes('Engines')); checks++;

// Exercise the real application identity function: old studies with no engines
// remain identical to normalized empty definitions, while physical edits make
// existing result snapshots stale.
const source=fs.readFileSync(path.resolve(__dirname,'../web/app.js'),'utf8');
const signatureSource=source.slice(source.indexOf('function formSignature(params)'),source.indexOf('\nfunction syncLeadingEdgeOrientation()'));
const context={state:{schema:[{key:E.KEY,kind:'engines'}]},affectsModel:()=>true,WingEngines:E};
vm.createContext(context);vm.runInContext(signatureSource+'\nthis.signature=formSignature;',context);
assert.equal(context.signature({}),context.signature({[E.KEY]:[]}));checks++;
const input={[E.KEY]:[{name:'A'}]}, normalized={[E.KEY]:E.normalize(input[E.KEY])};
assert.equal(context.signature(input),context.signature(normalized));checks++;
const changedPad=context.signature({[E.KEY]:[{name:'A',aft_cap_length_m:.3}]});
assert.notEqual(changedPad,context.signature(input));checks++;
assert(E.engineEditOnly(context.signature(input),changedPad));checks++;
const scheduled=(engine,thrust,load=2)=>JSON.stringify([[E.KEY,E.canonical([{name:engine}])],
  ['loads.engine_thrust',[{engine,thrust_n:thrust}]],['loads.cases',[[['engine_thrust',[{engine,thrust_n:-thrust}]],['load_factor',load]]]]]);
assert(E.engineEditOnly(scheduled('old',45),scheduled('new',45)));checks++;
assert(!E.engineEditOnly(scheduled('old',45),scheduled('old',55)));checks++;
assert(!E.engineEditOnly(scheduled('old',45),scheduled('new',45,3)));checks++;
for(const [key,value]of [['mass',1200],['length',5],['aerodynamic_diameter',.8],['x',2],['y',3],['z',-2],['front_rib',4],['aft_rib',5],['aft_xc',.6],['enabled',false],['E',68e9],['G',25e9],['A',.012],['I1',1.6e-4],['I2',1.8e-4],['J',3e-4]]) {
  const modified=structuredClone(normalized);modified[E.KEY][0][key]=value;
  assert.notEqual(context.signature(normalized),context.signature(modified));checks++;
}
console.log(JSON.stringify({passed:true,checks,scope:'Engine validation, missing defaults, mesh locks and actual model/result identity'}));
