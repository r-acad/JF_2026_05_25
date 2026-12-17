'use strict';
const assert=require('node:assert/strict');
const {buildRequest,fmtRF}=require('../web/optimization.js');
assert.equal(fmtRF(1.000000826,1),'1.000000826');
assert.equal(fmtRF(1.24999991,1.25),'1.24999991');
assert.equal(fmtRF(1.24999991,1),'1.25');
const c={cases:[{id:1},{id:2},{id:3,fixed_direction:false}],
  solutions:Object.fromEntries(['101','103','105','106'].map(key=>[key,{available:true,case_ids:['105','106'].includes(key)?[1,2]:[1,2,3]}])),
  variables:[{id:'upper',label:'Upper skin',lower_bound:.001,upper_bound:.01}]};
const setup={objective:'mass',static:'101',percent:'10',margin:'1.0',iterations:'60',tolerance:'.0001',
  move:'15',variables:[{id:'upper',min:'1.3',max:'8'}],cases:[1,2,3],mode:'2',direction:'x',grid:'54',element:'44',surface:'z2'};
const request=changes=>buildRequest({...setup,...changes},c,{test:1});
const sizing=request();
assert.deepEqual(sizing.options,{max_iterations:60,move_limit:.15,tolerance:.0001,all_rf_constraints:true,minimum_rf:1,active_percentile:10});
assert.deepEqual(sizing.case_ids,[1,2]);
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
for(const invalid of [{objective:'frequency',mode:'1.5'},{objective:'node',grid:0},{move:101},{iterations:'2.2'},
  {cases:[]},{cases:[3]},{variables:[]},{variables:[{id:'gone'}]},{variables:[{id:'upper',min:0.1}]},
  {margin:-1},{percent:0},{percent:100.1},{tolerance:0}])assert.throws(()=>request(invalid));
console.log('Optimization request checks passed for all seven objectives, eligibility, bounds, margin and screening.');

const W=require('../web/workspace.js');
(async()=>{
  const view={controls:{},layers:{},camera:{target:[0,0,0],alpha:1,beta:.7,radius:12},activeCase:1,
    workspace:{activeTab:'optimization',width:430,collapsed:false,maximizedTab:null},
    reference:{selectedIndex:-1,mode:'off'},optimization:{...setup,margin:'1.15',percent:'8',cases:[2]}};
  const saved=await W.snapshot({},null,view);
  const restored=W.parse(JSON.stringify(saved)).data;
  assert.deepEqual(restored.view.optimization,view.optimization);
  assert.equal(restored.view.workspace.activeTab,'optimization');
  assert.equal(request(restored.view.optimization).options.minimum_rf,1.15);
  assert.equal(request(restored.view.optimization).options.active_percentile,8);
  assert.deepEqual(request(restored.view.optimization).case_ids,[2]);
  assert.deepEqual(request(restored.view.optimization).bounds,sizing.bounds);
  assert.equal(restored.parameters.optimization,undefined);
  console.log('Portable Study preserved the optimization setup independently of FE parameters.');
})().catch(error=>{console.error(error);process.exitCode=1;});
