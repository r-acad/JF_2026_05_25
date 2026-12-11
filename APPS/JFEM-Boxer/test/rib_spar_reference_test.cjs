'use strict';
// The angle of a rib can be measured at the front spar or at the rear spar, for master ribs and for
// leading-edge ribs alike. Same wing and same hand-computed angles as test/rib_spar_reference_test.jl,
// so that the editor preview and the mesh generator agree.
//   node APPS/JFEM-Boxer/test/rib_spar_reference_test.cjs
const assert=require('node:assert/strict'),S=require('../web/spar_view.js'),R=require('../web/rib_layout.js');
const DEG=180/Math.PI,near=(a,b,tolerance=1e-9)=>assert(Math.abs(a-b)<tolerance,a+' != '+b);
// Semispan 2 m, chord 1 m. Front spar at 0.20c, moved aft by 0.04c at mid span; rear spar at 0.55c,
// moved forward by 0.05c at mid span.
const base={'planform.area':4,'planform.aspect_ratio':4,'planform.taper_ratio':1,'planform.sweep':0,'planform.sweep_ref_xc':.25,'planform.twist_axis_xc':.25,
  'planform.root_ref_x':0,'planform.root_ref_y':0,'planform.root_ref_z':0,'planform.dihedral':0,'planform.twist_tip':0,
  'box.end_eta':1,'box.front_spar_xc':.2,'box.rear_spar_xc':.55,'box.rib_pitch':.5,
  'box.front_spar_points':[{eta:.5,dxc:.04,point_id:'front_mid'}],'box.rear_spar_points':[{eta:.5,dxc:-.05}],'leading_edge.enabled':false};
const master=(eta,mode,angle,extra={})=>({eta,mode,angle,pitch:.5,...extra});
const rib=params=>{const layout=R.derive(params);assert(layout.valid,layout.error);return layout.ribs.find(item=>item.isMaster&&!item.master.fixed);};
const delta=row=>rib({...base,'ribs.masters':[row]}).delta*DEG;
const frontIn=Math.atan(.04)*DEG,frontOut=-frontIn,rearIn=-Math.atan(.05)*DEG,rearOut=-rearIn;

// ---- Master ribs ------------------------------------------------------------------------------------
near(delta(master(.25,'front_spar_angle',90)),frontIn);near(delta(master(.75,'front_spar_angle',90)),frontOut);
near(delta(master(.25,'rear_spar_angle',90)),rearIn);near(delta(master(.75,'rear_spar_angle',90)),rearOut);
near(delta(master(.25,'front_spar_angle',80)),frontIn+10);near(delta(master(.25,'rear_spar_angle',80)),rearIn+10);
// Near the front kink the segment that the rib meets decides; between both directions, the nearer segment end.
near(delta(master(.49,'front_spar_angle',90)),frontIn);near(delta(master(.52,'front_spar_angle',90)),frontOut);
near(delta(master(.502,'front_spar_angle',90)),frontOut);near(delta(master(.498,'front_spar_angle',90)),frontIn);
// The rib arrives at the front spar at the stated angle, and its drawn front end is on the spar.
{
  const item=rib({...base,'ribs.masters':[master(.25,'front_spar_angle',75)]}),data=S.derive(base),t=R.tangent(data,0,item.frontEta);
  near(Math.acos(t[0]*item.direction[0]+t[1]*item.direction[1])*DEG,75);
  const spar=S.sample(data,0,item.frontEta).position;near(item.front[0],spar[0]);near(item.front[1],spar[1]);
}
// Parallel spars: both references give the same rib.
{
  const straight={...base,'box.front_spar_points':[],'box.rear_spar_points':[]};
  near(rib({...straight,'ribs.masters':[master(.4,'front_spar_angle',82)]}).delta,rib({...straight,'ribs.masters':[master(.4,'rear_spar_angle',82)]}).delta,1e-12);
}
// Validation: three directions, nothing else; a rib that would point along the span is reported.
assert.equal(R.normalizeMasters([master(.25,'front_spar_angle',90)],1)[0].mode,'front_spar_angle');
assert.throws(()=>R.normalizeMasters([master(.25,'spar_angle',90)],1),/front-spar angle or rear-spar angle/);
assert.equal(R.derive({...base,'ribs.masters':[master(.25,'front_spar_angle',1)]}).valid,false);

// ---- Master linked to a front-spar point --------------------------------------------------------------
{
  const linked={...base,'ribs.masters':[master(.3,'front_spar_angle',80,{spar_link:{edge:'front',point_id:'front_mid'}})]};
  const solved=R.resolveLinkedMasters(linked),item=rib(linked),data=S.derive(base),point=S.sample(data,0,.5).position;
  near(item.eta,solved[0].eta,1e-12);near(item.delta*DEG,frontIn+10);
  // The rib from its rear anchor passes through the linked front point.
  near((point[0]-item.rear[0])*item.direction[1]-(point[1]-item.rear[1])*item.direction[0],0,1e-10);
  assert(item.eta>0&&item.eta<.5,'the rear anchor is inboard of the front point: '+item.eta);
}

// ---- Leading-edge ribs ----------------------------------------------------------------------------------
{
  const le={...base,'leading_edge.enabled':true,'leading_edge.rib_angle':90};
  const dot=(a,b)=>a[0]*b[0]+a[1]*b[1];
  const rear=R.leading({...le,'leading_edge.rib_orientation':'rear_spar_angle'}),front=R.leading({...le,'leading_edge.rib_orientation':'front_spar_angle'});
  const outboard=R.leading({...le,'leading_edge.rib_orientation':'rear_spar_angle','leading_edge.rib_kink_side':'outboard'});
  for(const [data,side] of [[rear,'inboard'],[outboard,'outboard']])for(const item of data.ribs.filter(r=>r.number>1&&r.number<5)){
    const t=R.tangent(data.geometry,1,item.eta,side),direction=[item.leading[0]-item.front[0],item.leading[1]-item.front[1]];
    near(dot(t,direction),0,1e-10);assert.equal(item.leMode,'rear_spar_angle');
  }
  // Ribs 2 and 4 are away from the kink: only rib 3, at the rear kink, depends on the kink side.
  assert.deepEqual(rear.ribs[1].leading,outboard.ribs[1].leading);assert.deepEqual(rear.ribs[3].leading,outboard.ribs[3].leading);
  assert(Math.abs(rear.ribs[2].leading[1]-outboard.ribs[2].leading[1])>.01);
  assert(Math.abs(rear.ribs[1].leading[1]-front.ribs[1].leading[1])>.01,'front and rear references differ where the spars are not parallel');
  // One rib can take the rear spar while the others keep the front spar.
  const mixed=R.leading({...le,'leading_edge.rib_orientation':'front_spar_angle','leading_edge.rib_orientations':[{rib:2,mode:'rear_spar_angle',angle:90}]});
  assert.deepEqual(mixed.ribs[1].leading,rear.ribs[1].leading);assert.deepEqual(mixed.ribs[3].leading,front.ribs[3].leading);
  assert.equal(R.normalizeOrientations([{rib:2,mode:'rear_spar_angle',angle:90}])[0].mode,'rear_spar_angle');
  assert.throws(()=>R.normalizeOrientations([{rib:2,mode:'spar_angle',angle:90}]));
}
console.log('Rib spar reference: master ribs, linked masters and leading-edge ribs measured at the front or the rear spar passed.');
