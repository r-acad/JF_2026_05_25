'use strict';
// Run against an owned Boxer server; writes screenshots/evidence to OUTPUT.
// node ui_layout_browser_test.cjs URL OUTPUT [PLAYWRIGHT]
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const [url,out,modulePath='playwright']=process.argv.slice(2);if(!url||!out)throw Error('Expected URL and output folder');
fs.mkdirSync(out,{recursive:true});
(async()=>{const {chromium}=require(modulePath),browser=await chromium.launch({headless:true,executablePath:process.env.CHROME_PATH||undefined,args:['--use-angle=swiftshader','--enable-unsafe-swiftshader']}),page=await browser.newPage({viewport:{width:1600,height:1050}}),errors=[],checks=[];page.on('pageerror',e=>errors.push(e.message));
 const tab=id=>page.evaluate(id=>activateWorkspaceTab(id),id);
 const watchdog=setInterval(async()=>{try{const status=await page.evaluate(()=>({tab:workspaceUI.activeTab,activity:document.getElementById('activity-label').textContent,detail:document.getElementById('activity-detail').textContent,busy:state.workspaceBusy,study:state.studyFile,error:document.getElementById('model-error-text').textContent,dialogs:[...document.querySelectorAll('dialog[open]')].map(e=>e.id)}));fs.writeFileSync(path.join(out,'progress.json'),JSON.stringify({checks,status},null,2));console.log(JSON.stringify(status));}catch{}},30000);
 const unique=async()=>assert.deepEqual(await page.evaluate(()=>{const ids=[...document.querySelectorAll('[id]')].map(e=>e.id);return ids.filter((id,i)=>ids.indexOf(id)!==i);}),[]);
 try{
  await page.goto(url);await page.getByRole('button',{name:'Start new study',exact:true}).click();await page.waitForFunction(()=>state.autoMeshReady&&!state.workspaceBusy&&!state.meshRequestInFlight,null,{timeout:240000});await page.locator('#auto-mesh').uncheck();
  await tab('analysis');assert(await page.locator('#imported-analysis').isHidden());assert.equal(await page.locator('#tab-cases').count(),1);assert.equal(await page.locator('#tab-cases').evaluate(e=>e.closest('[role=menu]')?.id),'aerodynamics-menu');
  for(const [solution,visible]of[['101',[]],['103',['analysis-eigen-fields']],['105',['analysis-eigen-fields','analysis-buckling-fields']],['106',['analysis-nonlinear-fields']]]){
   await page.locator('[id="p-output.solution"]').selectOption(solution);for(const id of ['analysis-eigen-fields','analysis-buckling-fields','analysis-nonlinear-fields'])assert.equal(await page.locator('#'+id).isVisible(),visible.includes(id),solution+': '+id);
  }
  await page.locator('[id="p-output.solution"]').selectOption('103');
  const format=(flag,value)=>page.locator('input[name="analysis-format-'+flag+'"][value="'+value+'"]');
  const formats=()=>page.evaluate(()=>collectParams()['jfem.output_formats']);
  const signature=await page.evaluate(()=>formSignature());
  assert.equal(await page.locator('.analysis-output-formats [role="radiogroup"]').count(),6);
  assert.equal(await formats(),'jrs');
  for(const flag of 'jr')await format(flag,'off').check();
  assert.equal(await formats(),'s');
  for(const flag of 'vhmc')await format(flag,'on').check();
  assert.equal(await formats(),'svhmc');
  assert.equal(await page.evaluate(()=>formSignature()),signature);
  await page.locator('[id="p-output.solution"]').selectOption('105');
  await page.locator('[id="p-output.buckling_compact"]').check();
  assert(await page.locator('#analysis-compact-formats').isVisible());
  for(const flag of 'jvh'){
   assert(await format(flag,'off').isDisabled());
   assert(await format(flag,'off').isChecked());
  }
  await format('r','on').check();
  await page.locator('[id="p-output.buckling_compact"]').uncheck();
  assert(await format('h','on').isChecked());
  assert(await format('v','on').isChecked());
  await page.locator('[id="p-output.solution"]').selectOption('103');
  assert.equal(await formats(),'rsvhmc');
  checks.push('Independent radio groups preserve required results JSON and saved choices across compact output.');
  await page.locator('#analysis-deck-fields > summary').click();await page.locator('[id="p-output.title"]').fill('Grouped Study round trip');await page.locator('[id="p-output.include_aero_shells"]').check();assert(await page.locator('[id="p-output.t_aero_shell"]').isVisible());await page.locator('[id="p-output.include_aero_shells"]').uncheck();assert(await page.locator('[id="p-output.t_aero_shell"]').isHidden());
  const params=await page.evaluate(()=>collectParams());
  await page.evaluate(()=>{const values=collectParams();buildForm(state.schema,values);buildForm(state.schema,values);syncImportedModelMode();});
  assert.deepEqual(await page.evaluate(()=>collectParams()),params);
  assert(await format('h','on').isChecked());await unique();checks.push('Generated analysis is exclusive; SOL-specific groups, deck settings and repeated form rebuild preserve all values and IDs.');
  await page.evaluate(()=>{const values=collectParams();values['jfem.repo']='C:/previous-computer/JFEM';buildForm(state.schema,values);});await page.locator('#analysis-files-fields > summary').click();assert(await page.locator('[id="p-jfem.repo"]').isVisible());await page.locator('[id="p-jfem.repo"]').fill('');
  await tab('cases');assert(await page.locator('#case-loading-fields').isVisible());
  await page.locator('#case-method').selectOption('analytic');
  await page.locator('#case-match_aircraft_lift').uncheck();
  await page.locator('#case-lift_total').fill('6800');await page.locator('#btn-duplicate-load-case').click();assert.equal(await page.locator('#case-lift_total').inputValue(),'6800');await page.locator('#case-name').fill('Second case');await page.locator('#case-method').selectOption('vortex_lattice');assert(await page.locator('#case-flight-conditions').isVisible());await page.locator('#case-method').selectOption('analytic');assert.equal(await page.locator('#case-lift_total').inputValue(),'6800');await unique();
  checks.push('Load case duplication, method changes and canonical values survive task grouping.');
  await tab('fuel');await page.locator('#btn-create-fuel-tank').click();assert(await page.locator('#group-fuel-tank [id="p-fuel.density"]').isVisible());await page.locator('[id="p-fuel.density"]').fill('810');
  await tab('weights');assert(await page.locator('#group-weights').isHidden());
  await tab('supports');assert(await page.locator('#constraint-load-transfer').isVisible());await page.locator('[id="p-supports.mode"]').selectOption('custom');await page.locator('#support-add').click();assert.equal(await page.locator('.support-row').count(),1);await page.locator('[id="p-supports.mode"]').selectOption('root');
  await tab('mesh');assert(await page.locator('#mesh-structural-fields').isVisible());assert(await page.locator('#mesh-aero-fields').isVisible());
  await page.locator('#btn-max-drawing').click();assert.equal(await page.evaluate(()=>workspaceUI.maximizedTab),'mesh');await page.locator('#btn-max-drawing').click();
  for(const id of ['sensitivity','loadplots','deck','log']){await tab(id);const header=page.locator('#sidebar > .panel-heading');assert.equal(await header.locator('button:visible:not(.panel-toggle)').count(),1);await page.locator('#btn-max-'+id).click();assert.equal(await page.evaluate(()=>workspaceUI.maximizedTab),id);await page.locator('#btn-max-'+id).click();}
  checks.push('Fuel density belongs to its tank; every form has one working maximize action.');
  const snapshot=await page.evaluate(async()=>{const p=collectParams();p['references.items']=[];const res=await postParams('/api/validate_workspace',p),body=await res.json();if(!res.ok)throw Error(body.error);return WingWorkspace.snapshot(body.parameters,state.reference,WingWorkspace.captureView(document,state,workspaceUI),{notes:state.studyNotes});});
  const saved=path.join(out,'organized.study.json');fs.writeFileSync(saved,JSON.stringify(snapshot));await page.locator('#model-file').setInputFiles(saved);await page.locator('.study-comments-open').click();await page.waitForFunction(()=>state.studyFile==='organized.study.json'&&!state.workspaceBusy,null,{timeout:240000});assert.equal(await page.evaluate(()=>collectParams()['fuel.density']),810);assert.equal(await page.evaluate(()=>state.loadCases[0].label),'Second case');await unique();
  assert.equal(await formats(),'rsvhmc');
  checks.push('Real Study save/load retains output formats, relocated fields and load cases.');
  const source={kind:'reference',name:'ux_rod.bdf',text:'SOL 101\nCEND\nSUBCASE 1\n  SPC = 1\n  LOAD = 2\nBEGIN BULK\nPARAM,JFBKCOMP,1\nGRID,1,,0.,0.,0.\nGRID,2,,1.,0.,0.\nMAT1,1,7.0+10,,0.3,2700.\nPROD,1,1,0.001\nCROD,1,1,1,2\nSPC1,1,123456,1\nSPC1,1,23456,2\nFORCE,2,2,0,1.,1.,0.,0.\nENDDATA\n',includes:[]};
  await page.evaluate(source=>loadReferenceSource(source),source);await tab('analysis');assert(await page.locator('#imported-analysis').isVisible());assert.equal(await page.locator('#imported-analysis h2').textContent(),'Analysis of imported model');assert(await page.locator('#analysis-deck-fields').isHidden());assert(await page.locator('#tab-geometrymenu').isDisabled());assert(await page.locator('#tab-properties').isDisabled());assert(!(await page.locator('#tab-cases').isDisabled()));await tab('planform');assert.equal(await page.evaluate(()=>workspaceUI.activeTab),'display');await page.evaluate(()=>setWorkspaceMaximized('planform'));assert.equal(await page.evaluate(()=>workspaceUI.maximizedTab),null);await tab('analysis');await page.screenshot({path:path.join(out,'imported-analysis.png')});
  const importedSignature=await page.evaluate(()=>formSignature());
  for(const flag of 'jrvmc')await format(flag,'off').check();
  await format('h','on').check();
  assert.equal(await formats(),'sh');
  assert.equal(await page.evaluate(()=>state.values['jfem.output_formats']),'sh');
  assert.equal(await page.evaluate(()=>formSignature()),importedSignature);
  checks.push('Imported models send their own output choices without invalidating the deck.');
  const importedSetting=key=>page.locator('#imported-analysis [data-key="'+key+'"]');
  await importedSetting('solution').selectOption('105');
  assert(await format('h','off').isDisabled());
  assert(await format('h','off').isChecked());
  await importedSetting('buckling_output_override').check();
  assert(await format('h','on').isEnabled());
  assert(await format('h','on').isChecked());
  await importedSetting('buckling_compact').check();
  assert(await format('h','off').isDisabled());
  await importedSetting('solution').selectOption('source');
  assert(await format('h','on').isChecked());
  assert.equal(await formats(),'sh');
  checks.push('Imported compact buckling requests and overrides preserve file choices.');
  await page.evaluate(()=>{void newStudy({identification:{text:'',visible:false}});});
  await page.getByRole('button',{name:"Don't save",exact:true}).click();
  await page.waitForFunction(()=>!state.importedDeck&&!state.workspaceBusy,null,{timeout:240000});await tab('analysis');assert(await page.locator('#imported-analysis').isHidden());assert(!(await page.locator('#tab-geometrymenu').isDisabled()));await unique();
  checks.push('Actual BDF import and return to generated Study refresh analysis and navigation availability.');
  for(const [id,width]of[['analysis',360],['cases',300],['displayenvironment',420],['displaylabels',360],['display',360]]){await tab(id);await page.evaluate(w=>setPaneWidth(w),width);await page.screenshot({path:path.join(out,id+'.png')});}
  assert.deepEqual(errors,[]);fs.writeFileSync(path.join(out,'summary.json'),JSON.stringify({passed:true,checks,errors},null,2));console.log(JSON.stringify({passed:true,checks}));
 }catch(e){fs.writeFileSync(path.join(out,'failure.json'),JSON.stringify({error:e.stack,errors,checks},null,2));await page.screenshot({path:path.join(out,'failure.png')});throw e;}finally{clearInterval(watchdog);await browser.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
