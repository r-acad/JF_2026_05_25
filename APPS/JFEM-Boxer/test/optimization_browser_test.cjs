'use strict';
// node optimization_browser_test.cjs http://127.0.0.1:PORT SCRATCH PLAYWRIGHT_MODULE
// Use a disposable local Boxer server. The editor reads a real FEM catalog.
// Only optimizer job events are simulated to exercise delayed, repeated and failed delivery.
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const [url,out,pw='playwright']=process.argv.slice(2);
const {chromium}=require(pw);
(async()=>{
  fs.mkdirSync(out,{recursive:true});
  const browser=await chromium.launch({channel:'chrome',headless:true,args:['--use-angle=swiftshader','--enable-unsafe-swiftshader']});
  const page=await browser.newPage({viewport:{width:1540,height:1040}}),errors=[];
  page.setDefaultTimeout(120000);
  page.on('pageerror',e=>{errors.push(e.message);console.error(e.message);});
  let start,mode='finish',polls=0,cancels=0;
  try{
    await page.route('**/api/optimization/**',async route=>{
      const action=new URL(route.request().url()).pathname.split('/').pop();
      if(action==='catalog')return route.continue();
      let reply;
      if(action==='start'){
        start=route.request().postDataJSON();polls=0;
        reply={id:'opt1',outdir:'Test run'};
      }else if(action==='cancel'){cancels++;reply={ok:true};}
      else if(action==='status'){
        const state=cancels?'cancelled':mode==='hold'||!polls++?'running':mode==='fail'?'partial':'done';
        reply={state,progress:{detail:'Checking constraints',log_events:[{sequence:1,message:'Test iteration 1, mass 32 kg, limiting RF 1.07'}]}};
      }else if(action==='result'){
        reply={result:{converged:mode==='finish',initial_mass:36,mass:32,minimum_rf:mode==='finish'?1.07:1,required_rf:1,critical_case_id:1,
          critical_failure_mode:'skin_buckling',variables:start.variables,optimized_params:start.parameters,dimension_updates:[],
          final_verification:{complete:true,independent_forward_solve:true,feasible:mode==='finish',violated_constraint_count:mode==='finish'?0:1,constraint_count:39}}};
      }
      await route.fulfill({json:reply});
    });
    await page.goto(url);await page.locator('.startup-study-dialog [data-choice="new"]').click();
    await page.waitForFunction(()=>state.autoMeshReady&&!state.workspaceBusy);
    if(!await page.evaluate(()=>!!state.data))await page.locator('#btn-create').click();
    await page.waitForFunction(()=>state.data&&!state.meshRequestInFlight&&!state.busy,null,{timeout:420000});
    await page.locator('#tab-analysismenu').click();await page.locator('#tab-optimization').click();
    const first=page.locator('#opt-dimensions input[type="checkbox"]').first();
    await first.waitFor({timeout:160000});await first.check();
    await page.locator('#opt-margin').fill('1.2');await page.locator('#opt-percent').fill('12');
    const setup=await page.evaluate(()=>state.optimization.capture());
    assert.equal(setup.margin,'1.2');assert.equal(setup.variables.length,1);
    await page.evaluate(saved=>{state.optimization.restore();state.optimization.restore(saved);state.optimization.open();},setup);
    await first.waitFor();assert(await first.isChecked());assert.equal(await page.inputValue('#opt-percent'),'12');
    await page.locator('#opt-margin').fill('1');await page.locator('#opt-percent').fill('10');
    await page.screenshot({path:path.join(out,'optimization.png')});
    assert.equal(await page.getByRole('button',{name:/^Maximize/}).count(),1);
    await page.locator('#btn-max-optimization').click();
    await page.screenshot({path:path.join(out,'wide.png')});
    await page.locator('#btn-max-optimization').click();
    await page.locator('#opt-run').click();await page.locator('#opt-apply').waitFor();
    assert.equal(start.options.active_percentile,10);assert.equal(start.options.minimum_rf,1);
    assert.deepEqual(start.case_ids,setup.cases);assert.equal(start.variables.length,1);
    assert(await page.locator('#opt-apply').isEnabled());
    assert.equal(await page.evaluate(()=>logEl.textContent.split('Test iteration 1').length-1),1);
    await page.locator('#opt-apply').click();
    await page.waitForFunction(()=>!state.modelDirty&&!state.busy&&document.getElementById('opt-status').textContent.includes('applied'));
    await page.locator('#opt-read').click();
    await page.waitForFunction(()=>!document.getElementById('opt-run').disabled);
    mode='fail';await page.locator('#opt-run').click();
    await page.waitForFunction(()=>document.getElementById('opt-verdict').textContent.includes('unmet')&&!state.busy);
    assert(await page.locator('#opt-apply').isHidden());
    await page.locator('#opt-objective').selectOption('frequency');await page.locator('#opt-mode').fill('2');
    mode='hold';await page.locator('#opt-run').click();await page.locator('#opt-stop').click();
    await page.waitForFunction(()=>!state.busy&&!state.rfSensitivityBusy);
    assert.equal(cancels,1);assert.deepEqual(start.objective,{type:'frequency_eigenvalue',mode:2});
    assert.equal(start.solution,'103');assert.deepEqual(errors,[]);
    console.log('Passed Optimization navigation, layout, cases, dimensions, restored settings, deduplicated log, apply, RF policy and stop.');
  }catch(e){
    console.error(await page.locator('#opt-status,#opt-error').allTextContents());
    await page.screenshot({path:path.join(out,'failure.png')});throw e;
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
