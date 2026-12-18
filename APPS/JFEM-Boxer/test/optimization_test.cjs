'use strict';
const assert=require('node:assert/strict');
const {buildRequest,fmtRF}=require('../web/optimization.js');
assert.equal(fmtRF(1.000000826,1),'1.000000826');
assert.equal(fmtRF(1.24999991,1.25),'1.24999991');
assert.equal(fmtRF(1.24999991,1),'1.25');
const c={cases:[{id:1,vlm:true},{id:2,vlm:false},{id:3,vlm:true,fixed_direction:false}],
  solutions:Object.fromEntries(['101','103','105','106'].map(key=>[key,{available:true,case_ids:['105','106'].includes(key)?[1,2]:[1,2,3]}])),
  variables:[{id:'upper',label:'Upper skin',lower_bound:.001,upper_bound:.01}]};
const setup={objective:'mass',static:'101',percent:'10',margin:'1.0',iterations:'60',tolerance:'.0001',
  move:'15',variables:[{id:'upper',min:'1.3',max:'8'}],cases:[1,2,3],mode:'2',direction:'x',grid:'54',element:'44',surface:'z2'};
const request=changes=>buildRequest({...setup,...changes},c,{test:1});
const sizing=request();
assert.deepEqual(sizing.options,{max_iterations:60,move_limit:.15,tolerance:.0001,optimizer:'al',all_rf_constraints:true,minimum_rf:1,active_percentile:10,
  aero_strategy:'A',aero_batch_size:5,aero_max_iterations:30,aero_tolerance:1e-4});
assert.deepEqual(sizing.case_ids,[1,2]);
assert.equal(request({optimizer:'slp'}).options.optimizer,'slp');
assert.equal(request({optimizer:'slp'}).options.ritz_max_repairs,3);
for(const n of [0,'0','1','6'])
  assert.equal(request({optimizer:'slp',ritz_max_repairs:n}).options.ritz_max_repairs,+n);
for(const n of [-1,7,'1.2','',false,' '])
  assert.throws(()=>request({optimizer:'slp',ritz_max_repairs:n}),/Ritz repair limit/);
assert.deepEqual(request({ritz_max_repairs:'invalid'}),sizing);
assert.throws(()=>request({optimizer:'invalid'}),/sizing algorithm/);
assert.deepEqual(sizing.bounds,[{id:'upper',min:.0013,max:.008}]);
assert.equal(request({margin:'1.2',percent:100}).options.minimum_rf,1.2);
assert.equal(request({objective:'tip'}).objective.node_id,'tip');
assert.equal(request({objective:'node',static:'106'}).solution,'106');
assert.equal(request({objective:'node'}).objective.node_id,54);
assert.deepEqual(request({objective:'frequency'}).objective,{type:'frequency_eigenvalue',mode:2});
assert.equal(request({objective:'frequency'}).solution,'103');
assert.equal(request({objective:'buckling'}).solution,'105');
assert.deepEqual(request({objective:'buckling'}).case_ids,[1,2]);
assert.equal(request({objective:'shell'}).objective.component,'von_mises');
assert.equal(request({objective:'bar'}).objective.component,'axial');
const periodic={aero_strategy:'B',aero_batch_size:'7',aero_max_iterations:'80',aero_tolerance:'1e-6'};
for(const strategy of ['B','C','D']){
  for(const sol of ['101','106']){
    const req=request({...periodic,optimizer:'slp',aero_strategy:strategy,static:sol});
    assert.equal(req.options.optimizer,'slp');
    assert.equal(req.solution,sol);
    assert.equal(req.options.aero_strategy,strategy);
    assert.equal(req.options.aero_max_iterations,80);
    assert.equal(req.options.aero_tolerance,1e-6);
    assert.deepEqual(req.case_ids,[1]);
  }
  assert.throws(()=>request({aero_strategy:strategy,cases:[2,3]}),/VLM/);
}
assert.equal(request(periodic).options.aero_batch_size,7);
assert.equal(request({aero_strategy:'B'}).options.aero_batch_size,5);
assert.equal(request({aero_strategy:'C',aero_batch_size:''}).options.aero_batch_size,5);
assert.deepEqual(request({aero_strategy:'A',aero_tolerance:''}),sizing);
for(const objective of ['tip','frequency','node','buckling','shell','bar']){
  assert.deepEqual(request({...periodic,optimizer:'slp',ritz_max_repairs:'invalid',objective}),request({objective}));
}
for(const invalid of [{aero_strategy:'V'},{static:'105'},{aero_batch_size:0},{aero_batch_size:1.5},
  {aero_batch_size:101},{aero_max_iterations:1},{aero_max_iterations:201},{aero_max_iterations:7.5},
  {aero_tolerance:1e-9},{aero_tolerance:.02},{aero_tolerance:''}])assert.throws(()=>request({...periodic,...invalid}));
for(const [aero_batch_size,aero_max_iterations,aero_tolerance] of [[1,2,1e-8],[100,200,.01]])
  assert.equal(request({...periodic,aero_batch_size,aero_max_iterations,aero_tolerance}).options.aero_tolerance,aero_tolerance);
for(const invalid of [{objective:'frequency',mode:'1.5'},{objective:'node',grid:0},{move:101},{iterations:'2.2'},
  {cases:[]},{cases:[3]},{variables:[]},{variables:[{id:'gone'}]},{variables:[{id:'upper',min:0.1}]},
  {margin:-1},{percent:0},{percent:100.1},{tolerance:0}])assert.throws(()=>request(invalid));
console.log('Optimization request checks passed for all seven objectives, eligibility, bounds, margin and screening.');

const W=require('../web/workspace.js');
(async()=>{
  const view={controls:{},layers:{},camera:{target:[0,0,0],alpha:1,beta:.7,radius:12},activeCase:1,
    workspace:{activeTab:'optimization',width:430,collapsed:false,maximizedTab:null},
    reference:{selectedIndex:-1,mode:'off'},optimization:{...setup,...periodic,optimizer:'slp',ritz_max_repairs:'0',margin:'1.15',percent:'8',cases:[1]}};
  const saved=await W.snapshot({},null,view);
  const restored=W.parse(JSON.stringify(saved)).data;
  assert.deepEqual(restored.view.optimization,view.optimization);
  assert.equal(restored.view.workspace.activeTab,'optimization');
  assert.equal(request(restored.view.optimization).options.minimum_rf,1.15);
  assert.equal(request(restored.view.optimization).options.optimizer,'slp');
  assert.equal(request(restored.view.optimization).options.ritz_max_repairs,0);
  assert.equal(request(restored.view.optimization).options.active_percentile,8);
  assert.deepEqual(request(restored.view.optimization).case_ids,[1]);
  assert.equal(request(restored.view.optimization).options.aero_batch_size,7);
  assert.deepEqual(request(restored.view.optimization).bounds,sizing.bounds);
  assert.equal(restored.parameters.optimization,undefined);
  console.log('Portable Study preserved the optimization setup independently of FE parameters.');
})().catch(error=>{console.error(error);process.exitCode=1;});
