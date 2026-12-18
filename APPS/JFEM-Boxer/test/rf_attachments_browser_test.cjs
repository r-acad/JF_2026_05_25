'use strict';
// node rf_attachments_browser_test.cjs OUTPUT_DIR [PLAYWRIGHT_MODULE]
// Intercept the local worker request and give its exact JSON to the native
// report adapter. No FEM solve, running Boxer instance or external URL needed.
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict'),{spawnSync}=require('node:child_process');
const [output,modulePath='playwright']=process.argv.slice(2),out=path.resolve(output),web=path.resolve(__dirname,'../web');
const {chromium}=require(modulePath),origin='http://127.0.0.1:43996';
const scripts=['assessment_load_policy','color_scales','material_allowables','euler_column_data','stringer_blade_data','skin_buckling_data',
 'component_buckling_data','minimum_rf_data','stress_report_data','reserve_factor_table_data','stress_report_snapshot','rf_incremental',
 'rf_native_report_view','rf_compute_client','stress_report'];
function assess(input){
 const src=path.join(out,'fixture.json'),dest=path.join(out,'packet.json');
 fs.writeFileSync(src,JSON.stringify(input));
 const julia=spawnSync('julia',['--project='+path.resolve(__dirname,'../../..'),'--startup-file=no','-t1','-O0','--heap-size-hint=1G',
  '--compile=min','--compiled-modules=existing','-e',
  'using WingFEGen; W=WingFEGen; write(ARGS[2],W.JSON.json(W.rf_report_assessment(W.JSON.parsefile(ARGS[1]))))',src,dest],
  {encoding:'utf8',env:{...process.env,OPENBLAS_NUM_THREADS:'1',JFEM_SUPPRESS_THREAD_HINT:'1'}});
 if(julia.status!==0)throw Error(julia.error||julia.stderr||julia.stdout);
 return JSON.parse(fs.readFileSync(dest));
}
(async()=>{
 fs.mkdirSync(out,{recursive:true});
 const browser=await chromium.launch({channel:process.env.CHROME_PATH?undefined:'chrome',executablePath:process.env.CHROME_PATH||undefined,headless:true});
 try{
  const context=await browser.newContext(),page=await context.newPage(),errors=[];
  let packet,requests=0,omitMoment=false;
  page.on('pageerror',error=>errors.push(error.stack));
  await context.route(origin+'/**',async route=>{
   const p=new URL(route.request().url()).pathname;
   if(p==='/api/rf_assessment'){
    try{
     requests++;
     const {input}=route.request().postDataJSON();
     assert.equal(input.attachmentChecks.length,2);
     assert.deepEqual(input.cases[1].elementResults[9].attachment,[-.001,0,0]);
     if(omitMoment)return route.fulfill({json:{responses:packet.assessment.responses.filter(r=>r.failure_mode!=='mount_moment')}});
     packet=assess(input);
     return route.fulfill({json:packet});
    }catch(error){errors.push(error.stack);return route.fulfill({status:500,json:{error:error.message}});}
   }
   return p==='/'?route.fulfill({contentType:'text/html',body:'<!doctype html><link rel="stylesheet" href="stress_report.css"><div id="panel-stressreport"></div>'+scripts.map(s=>'<script src="'+s+'.js"></script>').join('')}):route.fulfill({path:path.join(web,p)});
  });
  await page.goto(origin+'/');
  const report=await page.evaluate(async()=>{
   const property={type:'PSHELL',material_id:1,material:{id:1,type:'MAT1'},thickness_m:.002};
   const face={von_mises:10e6,sx:10e6,sy:0,txy:0};
   const fixture=window.fixture={studyEpoch:1,signature:'source',meshIdentity:'mesh',method:'maximum',percentile:95,caseId:'all',
    failureMode:'minimum_rf',assessmentPolicy:{strengthSafetyFactor:1.5,bucklingPolicyFactor:1},allowables:[{material_id:1,mode:'stress',stress:150e6}],
    elements:new Map([[1,{nodes:[0,1,2,3],group:{pid:7,name:'Skin',kind:'quad',properties:property}}]]),
    expectedCases:[{id:1,solution:101,label:'Compression'},{id:2,solution:106,label:'Tension'}],
    attachmentChecks:[{kind:'tube',eid:9,pid:40000001,label:'Box tube',E:70e9,area_m2:1e-4,length_m:1,axis:[1,0,0],I_m4:3e-9,allowable_Pa:100e6},
     {kind:'mount',eid:10,pid:39000001,label:'Engine support',mount_k_rotation:1000,mount_k_translation:12e6,mount_force_allowable_N:1000,mount_moment_allowable_Nm:10}],
    cases:new Map([1,2].map(id=>[id,{analysis:id===1?'SOL101':'SOL106',static:true,matches:true,status:'complete',signature:'source',meshIdentity:'mesh',
     convergence:id===2?{converged:true,full_load:true,partial:false}:undefined,
     elementResults:{1:{stress:{z1:face,z2:face}},9:{attachment:[id===1?-.001:.0001,0,0]},10:{attachment:[0,1e-5,0,0,0,.005]}}}]))};
   const view=window.view=WingStressReport.install({document,host:document.getElementById('panel-stressreport'),readContext:()=>fixture});
   await view.refresh();
   return {hardware:view.report?.attachments,pids:view.report?.rows.map(r=>r.pid),error:view.error};
  });
  assert.deepEqual(errors,[]);assert(!report.error,report.error);assert.deepEqual(report.pids,[7]);
  const hw=report.hardware;
  assert(hw.complete);assert.equal(hw.total,8);assert.equal(hw.failed,2);
  assert.equal(hw.critical.mode,'stay_buckling');assert.equal(hw.critical.caseKey,'1:default');
  assert(Math.abs(hw.critical.reserveFactor-Math.PI**2*70e9*3e-9/7000)<1e-10);
  assert.equal(hw.rows.find(r=>r.mode==='mount_moment').demand,5);
  const rows=page.locator('#stress-report-attachments tbody tr'),section=page.locator('#stress-report-hardware');
  assert.equal(await rows.count(),8);assert.match(await section.textContent(),/2 below RF 1/);
  assert.match(await section.textContent(),/No compression/);
  await page.selectOption('#stress-report-case','2');await page.evaluate(()=>view.refresh());
  assert.equal(await rows.count(),4);assert(!/below RF 1/.test(await section.textContent()));
  assert.match(await section.textContent(),/SOL106/);
  await page.selectOption('#stress-report-failure-mode','von_mises');await page.evaluate(()=>view.refresh());
  assert(await section.isHidden());assert.equal(requests,1);
  const checks=await page.evaluate(packet=>{
   const V=WingRFNativeReportView,{report,criteria}=V.build(fixture,packet);
   const edited={...fixture,estimated:true,allowables:[{material_id:1,mode:'stress',stress:152e6}]};
   const plan=V.planner(edited,report,fixture,criteria),partial=V.scopedInput(edited,plan);
   const missing=V.build(fixture,{responses:packet.assessment.responses.filter(r=>r.failure_mode!=='mount_moment')}).report;
   const legacy=V.build({...fixture,attachmentChecks:[]},packet).report;
   view.clearResults();
   return {incremental:plan.incremental,ids:plan.response_ids,recovery:partial.cases.get(1).elementResults[10],
    missing:missing.attachments.recovered,complete:missing.complete,legacy:!!legacy.attachments};
  },packet);
  assert(checks.incremental);assert(checks.ids.includes('mount_moment:10:2:default'));
  assert.deepEqual(checks.recovery.attachment,[0,1e-5,0,0,0,.005]);
  assert.equal(checks.missing,6);assert(!checks.complete);assert(!checks.legacy);assert(await section.isHidden());assert.deepEqual(errors,[]);
  omitMoment=true;
  await page.selectOption('#stress-report-failure-mode','minimum_rf');await page.evaluate(()=>view.refresh());
  assert.match(await section.textContent(),/3 \/ 4 checks.*Incomplete recovery/);
  assert.match(await section.textContent(),/Missing native attachment result/);
  assert.equal(await page.locator('#stress-report-status').getAttribute('data-complete'),'false');
  assert.deepEqual(errors,[]);assert.equal(requests,2);
  const summary={passed:true,requests,critical:hw.critical,checks};
  fs.writeFileSync(path.join(out,'summary.json'),JSON.stringify(summary,null,2));console.log(JSON.stringify(summary));
 }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
