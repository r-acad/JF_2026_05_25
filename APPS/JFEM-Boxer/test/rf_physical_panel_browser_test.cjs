'use strict';
// Actual native recovery, physical-panel editor, and fractional viewport test.
// FIXTURE_DIR OUTPUT NATIVE_API_BASE PLAYWRIGHT_MODULE [--manual-edits]
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict'),crypto=require('node:crypto');
const[fixtureArg,outArg,apiBase,modulePath='playwright']=process.argv.slice(2);
const manualEdits=process.argv.includes('--manual-edits');
if(!apiBase)throw Error('Expected FIXTURE_DIR OUTPUT NATIVE_API_BASE PLAYWRIGHT_MODULE');
const fixture=path.resolve(fixtureArg),out=path.resolve(outArg),web=path.resolve(__dirname,'../web'),apps=path.resolve(web,'../..'),{chromium}=require(modulePath),schema=JSON.parse(fs.readFileSync(path.join(fixture,'schema.json'),'utf8')),meshBytes=fs.readFileSync(path.join(fixture,'payload.msgpack')),resultBytes=fs.readFileSync(path.join(fixture,'results.msgpack'));
schema.defaults=schema.values;
const PLAIN='plain:upper:bay3:skinstrip1:segment1',COLUMN='upper:bay3:stringer2:segment1',SECOND='upper:bay2:stringer2:segment1';
(async()=>{
 fs.mkdirSync(out,{recursive:true});const browser=await chromium.launch({channel:'chrome',headless:true,args:['--use-angle=swiftshader','--enable-unsafe-swiftshader']}),context=await browser.newContext({viewport:{width:1680,height:1100}}),page=await context.newPage(),origin='http://127.0.0.1:43984',checks=[],requests=[],errors=[],servedAssets={},frames={};
 page.on('pageerror',e=>errors.push(e.stack));page.setDefaultTimeout(180000);
 await context.route(origin+'/**',async route=>{const req=route.request(),p=new URL(req.url()).pathname;if(p.startsWith('/api/'))requests.push(p);
  if(p==='/api/input')return route.fulfill({json:{...schema,ok:true}});
  if(['/api/restore_workspace','/api/validate_workspace'].includes(p))return route.fulfill({json:{ok:true,parameters:req.postDataJSON()}});
  if(['/api/generate','/api/prepare_workspace'].includes(p))return route.fulfill({body:meshBytes,contentType:'application/msgpack'});
  if(p==='/api/jfem_results')return route.fulfill({body:resultBytes,contentType:'application/msgpack'});
  if(['/api/rf_sections','/api/rf_assessment','/api/rf_assessment/cancel'].includes(p)){try{return await route.fulfill({response:await route.fetch({url:apiBase+p,timeout:180000})});}catch(e){if(/closed|disposed|abort|cancel/i.test(e.message))return;throw e;}}
  if(p==='/api/run_jfem')return route.fulfill({json:{job:'verify-banner-launch',deck:'test.bdf',solution:'SOL101'}});
  if(p==='/api/jfem_status')return route.fulfill({json:{state:'running',seconds:1,next_line:0,lines:[],has_more:false}});
  if(p==='/api/activity')return route.fulfill({json:{ok:true,events:[]}});if(p==='/api/last_deck')return route.fulfill({json:{ok:true,available:false}});if(p==='/api/jfem_probe')return route.fulfill({json:{found:true}});
  if(p.startsWith('/api/'))return route.fulfill({status:404,json:{error:'Already-solved native fixture: no new equilibrium solve endpoint exists.'}});
  const asset=p==='/shared/jfem_graphics.js'?path.join(apps,'jfem_graphics.js'):path.join(web,p==='/'?'index.html':decodeURIComponent(p)),body=fs.readFileSync(asset),mime={'.js':'application/javascript','.mjs':'application/javascript','.css':'text/css','.html':'text/html','.svg':'image/svg+xml','.wasm':'application/wasm','.png':'image/png','.woff2':'font/woff2'}[path.extname(asset)]||'application/octet-stream';servedAssets[p]=crypto.createHash('sha256').update(body).digest('hex');return route.fulfill({body,contentType:mime});
 });
 const frame=()=>page.evaluate(keys=>{applyContour();syncReserveFactorVisibility();state.scene.render();const c=state.rfField?.contour,view=state.rfPhysicalView;return{estimated:c?.estimated,draft:reserveFactorDraftCurrent(),parts:keys.map(key=>{const d=c?.detailsByPart?.get(key);return{key,rf:d?.reserveFactor,available:d?.available,mode:d?.modeKey,checks:d?.checks?.map(a=>({mode:a.modeKey,key:a.scopeKey,rf:a.value})),failing:c?.failingPartKeys?.has(key),color:c?.colorByPart?.get(key),visible:view?.visiblePartKeys?.has(key),fragmentOwners:(view?.meshes||[]).reduce((s,m)=>s+(m.metadata?.rfPanelPartKeys||[]).filter(k=>k===key).length,0)};}),outlineVertices:view?.outline?.getTotalVertices(),attention:document.getElementById('tab-inspect').classList.contains('rf-inspect-attention'),analyzeVisible:!document.getElementById('btn-analyze-fem').hidden};},[PLAIN,COLUMN,SECOND]);
 const snapshot=()=>page.evaluate(()=>{const d=document.querySelector('.rf-property-editor'),a=d.querySelector('.rf-panel-assessment'),rows=[...a.querySelectorAll('tr[data-failure-mode]')];return{title:d.querySelector('h2').textContent,panelKey:a.dataset.panelKey,assessmentCount:d.querySelectorAll('.rf-panel-assessment').length,propertyAssessments:d.querySelectorAll('.rf-assembly-section .rf-property-assessment').length,pids:[...d.querySelectorAll('.rf-assembly-section')].map(s=>Number(s.dataset.pid)).sort((a,b)=>a-b),checks:rows.map(r=>({mode:r.dataset.failureMode,key:r.dataset.scopeKey,rf:parseFloat(r.cells[0].textContent),state:r.cells[0].className,text:r.textContent})),min:parseFloat(a.querySelector('h3').textContent.match(/Minimum panel RF\s+([\d.eE+-]+)/)?.[1])};});
 async function doubleClickPart(key){
  await page.evaluate(()=>{activateWorkspaceTab('inspect');document.getElementById('inspect-entity').value='shells';state.camera.alpha=-Math.PI/2;state.camera.beta=.25;fitView();state.scene.render();});
  const point=await page.evaluate(key=>{const canvas=state.engine.getRenderingCanvas(),rect=canvas.getBoundingClientRect(),vp=state.camera.viewport.toGlobal(state.engine.getRenderWidth(),state.engine.getRenderHeight()),scale=state.engine.getHardwareScalingLevel();state.scene.render();for(const m of state.rfPhysicalView?.meshes||[]){const p=m.getVerticesData(BABYLON.VertexBuffer.PositionKind),indices=m.getIndices(),owners=m.metadata.faceElements;for(let i=0;i<indices.length;i+=3){const owner=owners[i/3];if(m.metadata.rfPanelPartKeys[owner]!==key)continue;let center=BABYLON.Vector3.Zero();for(let j=0;j<3;j++)center.addInPlace(BABYLON.Vector3.FromArray(p,indices[i+j]*3));center.scaleInPlace(1/3);center=BABYLON.Vector3.TransformCoordinates(center,m.getWorldMatrix());const v=BABYLON.Vector3.Project(center,BABYLON.Matrix.IdentityReadOnly,state.scene.getTransformMatrix(),vp),x=v.x*scale,y=v.y*scale;if(x<1||y<1||x>=rect.width-1||y>=rect.height-1)continue;const eid=pickElement(x,y,{filter:'shells',inspect:false,select:false});if(eid===m.elementIds[owner]&&state.rfPickedPart?.scopeKey===key)return{x:rect.left+x,y:rect.top+y,eid,scopeKey:state.rfPickedPart.scopeKey};}}throw Error('No actual visible/pickable fractional face for '+key);},key);
  await page.mouse.dblclick(point.x,point.y,{delay:90});await page.locator('.rf-assembly-editor').waitFor();assert.equal(context.pages().length,1,'Physical panel editing stays in the main viewport document');return point;
 }
 async function editPlain(){await page.evaluate(()=>{for(const[pid,field,value]of[[5000063,'thickness','10'],[8000003,'side','60']]){const input=document.querySelector('.rf-assembly-section[data-pid="'+pid+'"] input[data-field="'+field+'"]');if(!input)throw Error('Missing physical panel field P'+pid+' '+field);input.value=value;input.dispatchEvent(new Event('input',{bubbles:true}));}});await page.waitForFunction(()=>{const status=document.querySelector('.rf-property-preview-status');if(status?.textContent.startsWith('Draft RF estimate unavailable'))throw Error(status.textContent);return status?.dataset.phase==='complete';});}
 function verifyEditor(s,key,pids,modes){assert.equal(s.panelKey,key);assert.equal(s.assessmentCount,1);assert.equal(s.propertyAssessments,0);assert.deepEqual(s.pids,pids);assert.deepEqual(s.checks.map(c=>c.mode).sort(),modes.sort());}
 const cancel=()=>page.locator('.rf-property-editor').getByRole('button',{name:'Cancel',exact:true}).click();
 try{
  await page.goto(origin+'/');await page.locator('.startup-study-dialog [data-choice="new"]').click();await page.waitForFunction(()=>state.studyEpoch>0&&!state.workspaceBusy);await page.locator('#btn-create').click();await page.waitForFunction(()=>state.data&&!state.meshRequestInFlight&&!state.workspaceBusy&&!state.buildingScene);
  await page.evaluate(()=>{state.engine.stopRenderLoop();state.autoMeshEnabled=false;document.getElementById('auto-mesh').checked=false;cancelAutoMeshTimer();state.jobId='actual-physical-panels';state.jobSignature=state.modelSignature;});assert(await page.evaluate(()=>loadJfemResults()));
  await page.evaluate(()=>{state.jobAnalysisEpoch=state.analysisEpoch;finishRun(true,'done');activateWorkspaceTab('computerfs');});
  assert.equal(requests.filter(p=>p==='/api/rf_assessment').length,0,'Native recovery alone does not assess RFs in manual mode');
  await page.locator('#btn-compute-rfs').click();
  await page.evaluate(()=>activateWorkspaceTab('stressreport'));await page.waitForFunction(()=>state.stressReport?.report?.nativeBackend&&!state.stressReport.pending);let initialBuilds=requests.filter(p=>p==='/api/rf_assessment').length;
  assert.equal(initialBuilds,1,'One all-case minimum assessment on manual request');
  assert(await page.evaluate(()=>createFEM({preserveView:true})));
  await page.waitForFunction(()=>!state.stressReport.pending&&!!state.stressReport.report);
  assert.equal(requests.filter(p=>p==='/api/rf_assessment').length,initialBuilds,'Identical regeneration reuses solved RFs');
  if(manualEdits){
   assert(!(await page.locator('#auto-reserve-factors').isChecked()));
   checks.push('One explicit RF computation supplies the map with Auto Reserve Factors off.');
  }else{
   await page.locator('#auto-reserve-factors').check();
   await page.evaluate(()=>{beginAnalysisResults('SOL101',{source:'jfem'});state.jobAnalysisEpoch=state.analysisEpoch;});
   assert(await page.evaluate(()=>loadJfemResults()));
   await page.evaluate(()=>finishRun(true,'done'));
   await page.waitForFunction(()=>!state.stressReport.pending&&state.stressReport.report?.nativeBackend);
   assert.equal(requests.filter(p=>p==='/api/rf_assessment').length,++initialBuilds,'Freshly recovered results start one new assessment');
  }
  const popupEvent=context.waitForEvent('page');await page.locator('#btn-reserve-factor-table').click();
  const popup=await popupEvent;await popup.waitForFunction(()=>document.querySelector('#structural-group').value==='skins'&&document.querySelector('#table-view').value==='grid');
  await popup.close();
  await page.locator('#stress-report-failure-mode').selectOption('von_mises');
  await page.locator('#stress-report-case').selectOption('1');
  await page.locator('#stress-report-method').selectOption('mean');
  await page.waitForFunction(()=>!state.stressReport.pending&&state.stressReport.report?.failureMode==='von_mises'&&state.stressReport.report.method==='mean');
  const selectedCase=await page.evaluate(()=>({cases:state.stressReport.report.includedCases.map(c=>c.caseId),rf:state.stressReport.report.rows.find(row=>Number.isFinite(row.reserveFactor))?.reserveFactor}));
  assert.deepEqual(selectedCase.cases,[1]);assert(selectedCase.rf>0);
  await page.locator('#stress-report-stress').click();
  const firstStress=()=>page.locator('#stress-report-table tbody .stress-report-value').first().textContent().then(Number);
  const limitStress=await firstStress();assert(limitStress>0);
  await page.locator('#stress-report-ultimate').click();
  const ultimateStress=await firstStress(),strength=await page.evaluate(()=>readAssessmentPolicy().strengthSafetyFactor);
  assert(Math.abs(ultimateStress/(limitStress*strength)-1)<1e-4,'Rounded table values use the same strength factor');
  assert.match(await page.locator('#stress-report-table caption').textContent(),/ULTIMATE/);
  await page.locator('#stress-report-reserve').click();
  await page.locator('#stress-report-method').selectOption('maximum');
  await page.locator('#stress-report-case').selectOption('all');
  await page.locator('#stress-report-failure-mode').selectOption('minimum_rf');
  await page.waitForFunction(()=>!state.stressReport.pending&&state.stressReport.report?.failureMode==='minimum_rf');
  await page.evaluate(()=>{activateWorkspaceTab('results');showResults();});
  const sample=()=>page.evaluate(()=>{
    const index=contourOptions().findIndex(opt=>opt.name==='Von Mises stress');
    state.contourIdx=index;document.getElementById('contour-select').value=String(index);
    const r=state.results,buckling=WingStressReportData.criteria(state.stressReport.minimumReport).skin_buckling.rows.find(row=>row.reserveFactor>0)?.reserveFactor;return {buckling,max:rawContourValues().max,deflection:activeShape().maxDisp,raw:r.static.maxDisp};
  });
  const limit=await sample();await page.locator('#result-basis').selectOption('ultimate');const ultimate=await sample();
  const factor=await page.evaluate(()=>readAssessmentPolicy().strengthSafetyFactor);
  assert(limit.max>0&&limit.deflection>0);assert.equal(ultimate.max,limit.max*factor);assert.equal(ultimate.deflection,limit.deflection*factor);assert.equal(ultimate.raw,limit.raw);assert(limit.buckling>0);assert.equal(ultimate.buckling,limit.buckling);
  await page.locator('#result-basis').selectOption('limit');assert.deepEqual(await sample(),limit);
  await page.evaluate(()=>{showElement([...state.elements].find(([,e])=>e.group.kind==='quad')[0]);updateAnalysisValidity();});
  await page.evaluate(()=>{setModelDirty(true);});await page.locator('#stale-analyze-fem').waitFor({state:'visible'});
  assert(await page.locator('#stale-analyze-fem').isEnabled());assert.equal(await page.locator('#stale-analyze-fem').evaluate(el=>getComputedStyle(el).pointerEvents),'auto');
  await page.evaluate(()=>{setModelDirty(false);activateWorkspaceTab('stressreport');});
  await page.waitForFunction(()=>!state.stressReport.pending&&!state.stressReport.report?.stale);
  assert.equal(requests.filter(p=>p==='/api/rf_assessment').length,initialBuilds);
  checks.push('Identical mesh regeneration reuses RFs. The assessment covers table defaults, failure modes, case selection, stress statistics, inspection, stale warning and reversible LIMIT/ULTIMATE stress and deformation.');
  await page.locator('#stress-report-show-field').click();await page.waitForFunction(()=>{if(state.rfField&&state.rfField.contour.available===0)throw Error('Actual RF contour has zero assessed elements');return state.rfPhysicalView?.visiblePartKeys?.size>0;});
  frames.all=await frame();assert(frames.all.parts.every(p=>p.available&&p.visible));await page.locator('#stress-report-field-only-failing').check();frames.before=await frame();assert(frames.before.parts.every(p=>p.failing&&p.visible));checks.push('Actual native two-case recovery produces independently assessed physical parts and fractional skin polygons; RF<1 displays each failing part.');
  const picked=await doubleClickPart(PLAIN),opened=await snapshot();verifyEditor(opened,PLAIN,[5000063,8000003],['skin_buckling','spar_cap_buckling','von_mises','von_mises']);assert.match(opened.title,/Edit plain skin panel.*R3.*R4.*Front spar.*S2/);await page.screenshot({path:path.join(out,'plain-panel-before.png')});checks.push('A real 3D fractional-face double-click opens one assessment in the main window, with only the plain skin and front spar-cap properties.');
  await editPlain();frames.draft=await frame();const draft=await snapshot(),plain=frames.draft.parts[0],neighbor=frames.draft.parts[1];verifyEditor(draft,PLAIN,[5000063,8000003],['skin_buckling','spar_cap_buckling','von_mises','von_mises']);assert(draft.checks.every(c=>c.rf>1&&c.state==='rf-check-passing'));assert(plain.rf>1&&!plain.failing&&!plain.visible&&plain.fragmentOwners===0);assert(neighbor.rf<1&&neighbor.failing&&neighbor.visible&&neighbor.fragmentOwners>0);assert(frames.draft.estimated&&frames.draft.draft);assert(Math.abs(plain.rf-3.2693561940339064)<1e-9);assert.equal(neighbor.mode,'stringer_blade');await page.screenshot({path:path.join(out,'plain-panel-hidden-neighbor-failing.png')});checks.push('A 10 mm skin and 60 mm cap yield actual fixed-load plain RF3.26936: its fragments disappear under RF<1 while the adjacent stringer remains red at RF0.172839.');
  await cancel();frames.cancel=await frame();assert.equal(frames.cancel.parts[0].rf,frames.before.parts[0].rf);assert(frames.cancel.parts[0].visible&&!frames.cancel.draft);await doubleClickPart(PLAIN);assert.deepEqual((await snapshot()).checks.map(c=>c.key),opened.checks.map(c=>c.key));await editPlain();await page.locator('.rf-property-apply').click();await page.locator('.rf-property-editor').waitFor({state:'detached'});await page.waitForFunction(()=>!state.rfSizingPending&&!state.stressReport.pending&&!state.rfPropertyDrafts&&!reserveFactorDraftCurrent());frames.applied=await frame();assert(frames.applied.parts[0].rf>1&&!frames.applied.parts[0].visible);assert(frames.applied.parts[1].rf<1&&frames.applied.parts[1].visible);assert(frames.applied.analyzeVisible&&frames.applied.attention);frames.inspectedEditedProperty=await page.evaluate(()=>{const section=[...document.querySelectorAll('#pick-content>details')].find(d=>d.querySelector('summary')?.textContent.startsWith('Edited section properties')),row=section&&[...section.querySelectorAll('tr')].find(r=>r.cells[0].textContent.trim()==='thickness m');return{label:section?.querySelector('summary').textContent,thickness:Number(row?.cells[1].textContent)};});assert.equal(frames.inspectedEditedProperty.thickness,.01);await page.screenshot({path:path.join(out,'applied-plain-hidden-neighbor-red.png')});checks.push('Cancel restores the original local red region. Apply retains the passing plain region and failing neighboring stringer; Inspect identifies the edited 0.01 m section, and Analyze FEM is offered for equilibrium verification.');
  if(manualEdits){
   const accepted=()=>page.evaluate(()=>{
    const note=document.getElementById('stale-results-viewport-warning');
    return {estimated:reserveFactorEstimateCurrent(),filtered:reserveFactorFieldState().onlyBelowOne,
     rerun:state.modelDirty&&!note.hidden&&note.dataset.rfEstimate==='true'&&
      note.getBoundingClientRect().top>=document.getElementById('viewport-tools').getBoundingClientRect().bottom&&
      document.getElementById('compute-rfs-status').textContent.includes('fixed element loads'),
     visible:state.rfPhysicalView?.meshes.some(m=>m.isEnabled()&&m.isVisible&&m.getTotalIndices()>0),
     auto:document.getElementById('auto-reserve-factors').checked};
   });
   const expected={estimated:true,filtered:true,rerun:true,visible:true,auto:false};
   assert.deepEqual(await accepted(),expected,'The first Apply keeps a labeled, filtered RF map in manual mode');
   await doubleClickPart(SECOND);
   assert.equal((await snapshot()).panelKey,SECOND);
   const editor=page.locator('.rf-property-editor');
   await editor.locator('[data-pid="7000058"] input[data-field="web_thickness"]').fill('3');
   await page.waitForFunction(()=>{
    const status=document.querySelector('.rf-property-preview-status');
    if(status?.textContent.startsWith('Draft RF estimate unavailable'))throw Error(status.textContent);
    return status?.dataset.phase==='complete'&&reserveFactorDraftCurrent();
   });
   frames.secondDraft=await frame();
   assert(frames.secondDraft.parts[2].rf>frames.applied.parts[2].rf);
   await editor.locator('.rf-property-apply').click();
   await editor.waitFor({state:'detached'});
   await page.waitForFunction(()=>!state.rfSizingPending&&!state.stressReport.pending&&!state.rfPropertyDrafts);
   // Inspect the existing Babylon scene before the frame helper reapplies any colors.
   assert.deepEqual(await accepted(),expected,'A second Apply retains the map without a fresh equilibrium solution');
   frames.secondApplied=await frame();
   const [first,remaining,edited]=frames.secondApplied.parts;
   assert(Math.abs(first.rf-frames.applied.parts[0].rf)<1e-8&&!first.visible);
   assert(Math.abs(edited.rf-frames.secondDraft.parts[2].rf)<1e-8);
   assert(edited.rf<1&&edited.visible&&edited.fragmentOwners>0);
   assert(remaining.rf<1&&remaining.visible&&remaining.fragmentOwners>0);
   assert.equal(requests.filter(p=>p==='/api/jfem_results').length,1);
   await page.screenshot({path:path.join(out,'manual-map-after-two-edits.png')});
   checks.push('A second panel edit preserves the first correction, updates the edited stringer at fixed loads, and keeps other RF < 1 regions selectable without another solve.');
  }
  await page.evaluate(()=>activateWorkspaceTab('stressreport'));await page.locator('#stress-report-field-only-failing').uncheck();frames.allAfter=await frame();assert(frames.allAfter.parts[0].visible&&frames.allAfter.parts[1].visible);const drawnColors=await page.evaluate(keys=>keys.map(key=>{for(const mesh of state.rfPhysicalView.meshes){const owner=mesh.metadata.rfPanelPartKeys.indexOf(key);if(owner<0)continue;const face=Array.from(mesh.metadata.faceElements).indexOf(owner),vertex=mesh.getIndices()[3*face],colors=mesh.getVerticesData(BABYLON.VertexBuffer.ColorKind);return Array.from(colors.slice(4*vertex,4*vertex+3));}return null;}),[PLAIN,COLUMN]);assert(drawnColors[0][2]>drawnColors[0][0],'Passing plain polygons are blue');assert(drawnColors[1][0]>drawnColors[1][2],'Failing neighboring stringer polygons remain red');frames.drawnColors=drawnColors;await doubleClickPart(COLUMN);const column=await snapshot();verifyEditor(column,COLUMN,[5000063,7000063],['euler_column','stringer_blade','skin_buckling','skin_buckling','von_mises','von_mises']);assert(column.checks.filter(c=>c.mode==='euler_column'||c.mode==='stringer_blade').every(c=>c.key===COLUMN));assert(column.checks.some(c=>c.mode==='stringer_blade'&&c.rf<1));await page.screenshot({path:path.join(out,'adjacent-one-stringer-editor.png')});await cancel();await doubleClickPart(SECOND);const second=await snapshot();assert.equal(second.panelKey,SECOND);assert.deepEqual(second.pids,[5000058,7000058]);assert.equal(second.assessmentCount,1);await cancel();checks.push('Unfiltering shows actual blue vertices on the passing plain polygons and red on the neighboring failing stringer. Each re-inspected compression region contains exactly one stringer and associated skins, with stable scope and no adjacent-stringer property expansion.');
  frames.viewModes=await page.evaluate(()=>{const geometry=document.getElementById('shell-geometry'),original=geometry.value,prior=state.panelExplosion.capture(),baseline=Array.from(state.baseline),capture=()=>{syncPhysicalRFGeometry();state.scene.render();return{vertices:state.rfPhysicalView.meshes.reduce((n,m)=>n+m.getTotalVertices(),0),parts:state.rfPhysicalView.visiblePartKeys.size,liveHelpers:state.scene.meshes.filter(m=>m.metadata?.rfPhysicalPanel&&!m.isDisposed()).length,ownedHelpers:state.rfPhysicalView.meshes.length};},mid=capture();geometry.value='thickness';geometry.dispatchEvent(new Event('change',{bubbles:true}));const thick=capture();state.panelExplosion.restore({...prior,enabled:true,by:'property',distance:.2});const exploded=capture();state.panelExplosion.restore(prior);geometry.value=original;geometry.dispatchEvent(new Event('change',{bubbles:true}));const restored=capture();return{mid,thick,exploded,restored,sourceNodesUnchanged:baseline.every((v,i)=>v===state.baseline[i])};});assert(frames.viewModes.thick.vertices>frames.viewModes.mid.vertices);for(const view of[frames.viewModes.mid,frames.viewModes.thick,frames.viewModes.exploded,frames.viewModes.restored]){assert.equal(view.parts,frames.viewModes.mid.parts);assert.equal(view.liveHelpers,view.ownedHelpers);}assert(frames.viewModes.sourceNodesUnchanged);checks.push('Physical thickness and property explosion preserve the same panel RF scopes and helper count without altering analysis coordinates.');
  if(manualEdits){
   const invalidated=await page.evaluate(()=>{
    const input=document.getElementById('p-loads.lift_total');
    input.value=String(Number(input.value)+1);
    parameterEdited('loads.lift_total');
    return !retainReserveFactorDisplay()&&(!state.rfField||rawContourValues()?.stale);
   });
   assert(invalidated,'Changing external loads must invalidate the fixed-load RF map');
   checks.push('A changed external load invalidates the fixed-load estimate.');
  }
  await page.evaluate(()=>clearReserveFactorField());assert(await page.evaluate(()=>!state.rfPhysicalView&&!(state.rfPhysicalRenderer?.meshes?.length)&&!state.scene.meshes.some(m=>m.metadata?.rfPhysicalPanel&&!m.isDisposed())&&!document.getElementById('tab-inspect').classList.contains('rf-inspect-attention')));assert(!requests.some(p=>/jfem_run|run_jfem|jfem_start|sensitivity\/run/.test(p)));assert.deepEqual(errors,[]);checks.push('Clearing RF removes fractional helper meshes and attention state; no FE analysis or source-Study write is issued.');
  await page.locator('#stale-analyze-fem').click();
  await page.waitForFunction(()=>state.jobId==='verify-banner-launch'&&state.polling);
  assert.equal(requests.filter(p=>p==='/api/run_jfem').length,1);
  checks.push('Clicking Analyze FEM in the stale-results banner sends exactly one launch request using the current model (mocked solver launch).');
  fs.writeFileSync(path.join(out,'summary.json'),JSON.stringify({passed:true,checks,frames,opened,draft,column,second,pickedPoint:picked,servedAssets,requests,errors,source:'Existing exact two-case native SOL101 recovery and original production MsgPack; new native scoped strength and fixed-load sizing kernels.',newEquilibriumSolves:0},null,2));console.log(JSON.stringify({passed:true,checks,RF:{before:frames.before.parts[0].rf,plainAfter:frames.applied.parts[0].rf,neighborAfter:frames.applied.parts[1].rf}},null,2));
 }catch(e){fs.writeFileSync(path.join(out,'failure.json'),JSON.stringify({error:e.stack,checks,requests,errors,frame:await frame().catch(()=>null),editor:await snapshot().catch(()=>null),log:await page.locator('#log').textContent().catch(()=>null)},null,2));await page.screenshot({path:path.join(out,'failure.png')});throw e;}finally{await browser.close();}
})().catch(e=>{console.error(e.stack);process.exitCode=1;});
