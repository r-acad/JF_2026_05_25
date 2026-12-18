'use strict';
const assert=require('node:assert/strict'),S=require('../web/movable_structure.js');let checks=0;
const geometry=[{name:'Flap',eta_start:.2,eta_end:.8}],row={...S.defaults,surface:'Flap'},a={...S.attachmentDefaults,surface:'Flap',eta:.4};
assert.equal(S.normalize([row],[a],geometry).surfaces.length,1);checks++;
assert.equal(S.normalize([{...row,enabled:false}],[],[]).surfaces.length,1);checks++;
for(const delta of [{span_bays:0},{span_elements:101},{height_elements:1.5},{upper_thickness:0},{skin_material:null},{mesh_deflected:0},{secondary_spar:1},{secondary_spar:-.1},{enabled:'yes'},{unexpected:1},{end_eta:.1},{end_eta:.9},{end_eta:null},{max_rib_pitch_ratio:0.9},{max_rib_pitch_ratio:NaN},{max_rib_pitch_ratio:null}]){assert.throws(()=>S.normalize([{...row,...delta}],[a],geometry));checks++;}
for(const delta of [{eta:.9},{eta:null},{kind:'pinned'},{rib:0},{translation_stiffness:0},{tilt_stiffness:Infinity},{hinge_stiffness:-1},{unexpected:1},{fitting:'wrong'},{lug_thickness:0},{lug_material:0},{actuator:1},{actuator_stiffness:-1},{actuator_stiffness:null},{actuator_stiffness:Infinity}]){assert.throws(()=>S.normalize([row],[{...a,...delta}],geometry));checks++;}
assert.throws(()=>S.normalize([row],[],geometry));checks++;
assert.throws(()=>S.normalize([row],[a],[]));checks++;
assert.throws(()=>S.normalize([row,row],[a],geometry));checks++;
assert.throws(()=>S.normalize([row],[a,a],geometry));checks++;
assert.equal(S.normalize([row],[{...a,kind:'rigid'}],geometry).attachments[0].kind,'rigid');checks++;
assert.equal(S.normalize([row],[{...a,hinge_stiffness:0}],geometry).attachments[0].hinge_stiffness,0);checks++;
assert.equal(S.normalize([{...row,end_eta:.6}],[{...a,fitting:'shell_lugs',actuator:true,lateral_stay:true}],geometry).surfaces[0].end_eta,.6);checks++;
assert.equal(S.normalize([row],[{...a,fitting:'shell_lugs',kind:'rigid',actuator:true}],geometry).attachments[0].kind,'rigid');checks++;
for(const legacy of [true,false,null]){assert.equal('lateral_stay' in S.normalize([row],[{...a,lateral_stay:legacy}],geometry).attachments[0],false);checks++;}
assert.equal('lateral_stay' in S.attachmentDefaults,false);checks++;
assert.equal(S.attachmentDefaults.box_lateral_stay,true);checks++;
assert.equal(S.attachmentDefaults.movable_lateral_stay,false);checks++;
assert.equal(S.attachmentDefaults.stay_model,'rigid');checks++;
const tube=S.normalize([row],[{...a,fitting:'shell_lugs',stay_model:'tube',stay_outer_diameter_m:' 0.024 ',stay_wall_m:'1.5e-3',
 stay_E:'70e9',stay_density:'2700',stay_allowable_Pa:'185000000'}],geometry).attachments[0];
assert.deepEqual([tube.stay_outer_diameter_m,tube.stay_wall_m,tube.stay_E,tube.stay_density,tube.stay_allowable_Pa],[.024,.0015,70e9,2700,185e6]);checks++;
for(const delta of [{stay_model:'beam'},{stay_outer_diameter_m:0},{stay_wall_m:.012},{stay_wall_m:'0'},
 {stay_E:NaN},{stay_E:'Infinity'},{stay_E:false},{stay_density:[]},{stay_density:'  '},{stay_allowable_Pa:-1},{stay_allowable_Pa:'185 MPa'}]){
 assert.throws(()=>S.normalize([row],[{...tube,...delta}],geometry));checks++;
}
for(const key of ['box_lateral_stay','movable_lateral_stay'])for(const value of [1,null,'true']){assert.throws(()=>S.normalize([row],[{...a,[key]:value}],geometry));checks++;}
for(const box of [false,true])for(const movable of [false,true]){const normalized=S.normalize([row],[{...a,box_lateral_stay:box,movable_lateral_stay:movable}],geometry).attachments[0];assert.equal(normalized.box_lateral_stay,box);assert.equal(normalized.movable_lateral_stay,movable);checks++;}
assert.equal(S.normalize([row],[{...a,fitting:'shell_lugs',kind:'hinge',actuator:true,lateral_stay:false}],geometry).attachments[0].actuator_stiffness,1e7);checks++;
assert.equal(S.normalize([{...row,max_rib_pitch_ratio:1}],[{...a,actuator_stiffness:0}],geometry).surfaces[0].max_rib_pitch_ratio,1);checks++;
assert.equal(S.normalize([row],[{...a,fitting:'shell_lugs',actuator:false,lateral_stay:false}],geometry).attachments[0].actuator,false);checks++;
const ribs=[{index:3,eta:.6},{index:1,eta:.2},{index:2,eta:.4},{index:4,eta:.8}];
for(const [eta,start,end,excluded,expected]of [[.51,.2,.8,[],3],[.5,.2,.8,[],2],[.1,.4,.8,[],2],[.8,.2,.6,[],3],[.41,.2,.8,[2],3],[.5,.45,.55,[],null],[NaN,0,1,[],null]]){assert.equal(S.nearestAttachmentRib(eta,ribs,start,end,excluded)?.index??null,expected);checks++;}
const unordered=[{...a,eta:.7},{...a,surface:'Aileron',eta:.5},{...a,eta:.3}],before=JSON.stringify(unordered);
assert.deepEqual(S.normalize([row,{...row,surface:'Aileron'}],unordered,[...geometry,{...geometry[0],name:'Aileron'}]).attachments.map(r=>[r.surface,r.eta]),[['Aileron',.5],['Flap',.3],['Flap',.7]]);checks++;
assert.equal(JSON.stringify(unordered),before);checks++;
assert.deepEqual(S.orderAttachments([{surface:'Flap',eta:.4,id:1},{surface:'Flap',eta:null,id:2},{surface:'Flap',eta:.4,id:3}]).map(r=>r.id),[1,3,2]);checks++;
console.log(JSON.stringify({passed:true,checks,scope:'Structure bounds, optional legacy-empty state, separate attachments, rigid and free/elastic hinge definitions'}));
