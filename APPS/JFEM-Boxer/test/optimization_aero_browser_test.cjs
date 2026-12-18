'use strict';
// node test/optimization_aero_browser_test.cjs [PLAYWRIGHT_MODULE]
// Exercise the actual editor markup, numeric input handling and optimizer job protocol without a Julia server.
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const {chromium}=require(process.argv[2]||'playwright');
const web=file=>path.join(__dirname,'..','web',file);
(async()=>{
  const browser=await chromium.launch({channel:'chrome',headless:true});
  try{
    const page=await browser.newPage({viewport:{width:350,height:940}});
    page.setDefaultTimeout(5000);
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    const html=fs.readFileSync(web('index.html'),'utf8');
    const panel=html.match(/<section id="panel-optimization"[\s\S]*?<\/section>/)[0];
    await page.setContent('<main id="workspace-content">'+panel+'</main>');
    for(const file of ['style.css','optimization.css','ui_consistency.css'])await page.addStyleTag({path:web(file)});
    for(const file of ['numeric_inputs.js','optimization.js'])await page.addScriptTag({path:web(file)});
    await page.evaluate(async()=>{
      document.getElementById('panel-optimization').hidden=false;
      const catalog={variables:[{id:'skin',label:'Skin',value:.002,lower_bound:.001,upper_bound:.01}],
        cases:[{id:1,label:'Cruise',vlm:true},{id:2,label:'Prescribed',vlm:false},{id:3,label:'Follower',fixed_direction:false,vlm:true}],
        solutions:Object.fromEntries(['101','103','106'].map(key=>[key,{available:true,case_ids:[1,2,3]}]))};
      window.logs=[];window.applied=0;
      const request=async(action,body)=>{
        if(action==='catalog')return {catalog};
        if(action==='start'){window.submitted=body;return {id:'mock',outdir:'mock'};}
        if(action==='status')return {state:'done',progress:window.ritz?.repairs?{
          log_events:[{sequence:1,message:'Ritz repair 1 of 2. Every case will be solved again.'}]}:null};
        if(action==='result')return {result:{
          mass:20,initial_mass:22,converged:!window.violated,required_rf:1,minimum_rf:window.violated?0.99:1.04,optimized_params:{},
          final_verification:{complete:true,independent_forward_solve:true,feasible:!window.violated&&window.ritz?.status!=='basis_limit',
            ritz_repair:window.ritz,violated_constraint_count:window.violated?1:0,constraint_count:18},
          iteration_count:4,projected_gradient_norm:3e-7,complementarity_norm:9e-8,constraint_violation:0,
          slp_diagnostics:submitted.options.optimizer==='slp'?{adjoint_rows:102,lp_solves:7,rejected_trials:3,screen_additions:4}:null,
          kkt_valid_for_final_constraint_policy:!['B','C'].includes(submitted.options.aero_strategy),
          metadata:window.legacy?{}:{optimizer:submitted.options.optimizer,full_equilibrium_evaluations:9,
            aeroelastic:{strategy:submitted.options.aero_strategy,batch_size:submitted.options.aero_batch_size,
            refresh_count:3,structural_solves:25,gradient:submitted.options.aero_strategy==='D'?'Coupled adjoint':'Approximate gradients with fixed loads.',
            load_jacobians:6,derivative_factorizations:6,maximum_load_replay_error:3.91e-17,
            vlm_version:'0.2.3',adjoint_version:'0.1.0',julia_version:'1.13.1',
            tolerance:submitted.options.aero_tolerance,final_cases:[{case_id:1,iterations:8,converged:!window.failed,
              displacement_residual:1e-6,load_residual:2e-7,alpha_deg:3,lift_N:4000,warnings:['Check mesh density.']}]}}
        }};
        throw Error('Unexpected request '+action);
      };
      const noop=()=>{};
      window.editor=WingOptimization.install({document,context:()=>({ready:true}),readParams:()=>({}),request,
        onBusy:noop,onEdit:noop,onStart:noop,onLog:text=>logs.push(text),onApply:()=>{window.applied++;}});
      await editor.readCatalog();
    });
    const el=name=>page.locator('#opt-'+name);
    const strategy=el('aero-strategy');
    const optimizer=el('optimizer');
    const repairs=el('ritz-max-repairs');
    assert.equal(await optimizer.inputValue(),'al');
    assert(await repairs.isHidden());
    await optimizer.selectOption('slp');
    assert(await repairs.isVisible());
    assert.equal(await repairs.inputValue(),'3');
    assert.match(await el('optimizer-note').innerText(),/iteration limit applies to each round/);
    assert.match(await el('optimizer-note').innerText(),/individual RF gradients/);
    assert.equal(await strategy.inputValue(),'A');
    assert(await el('aero-controls').isHidden());
    await el('all').click();
    await repairs.fill('7');
    await el('run').click();await el('error').waitFor();
    assert.match(await el('error').innerText(),/Ritz repair limit/);
    await repairs.fill('2');
    await strategy.selectOption('B');
    assert.equal(await el('aero-batch-size').inputValue(),'5');
    assert.match(await el('status').textContent(),/2 incompatible cases are excluded/);
    assert(await el('cases').locator('[data-case="2"]').isDisabled());
    assert(await el('cases').locator('[data-case="3"]').isDisabled());
    const first=el('cases').locator('[data-case="1"]');
    await first.uncheck();assert(await el('run').isDisabled());await first.check();
    await el('aero-batch-size').fill('7');
    await el('aero-controls').locator('summary').click();
    await el('aero-max-iterations').fill('48');
    await el('aero-tolerance').fill('1e-6');
    await el('static').selectOption('106');
    for(const width of [350,920]){
      await page.setViewportSize({width,height:940});
      assert(await el('settings').evaluate(element=>element.scrollWidth<=element.clientWidth+1));
    }
    const saved=await page.evaluate(()=>editor.capture());
    assert.equal(saved.optimizer,'slp');
    assert.equal(saved.ritz_max_repairs,'2');
    await page.evaluate(async saved=>{editor.restore();editor.restore(saved);await editor.readCatalog();},saved);
    assert.equal(await optimizer.inputValue(),'slp');
    assert.equal(await repairs.inputValue(),'2');
    assert.equal(await strategy.inputValue(),'B');
    const initial={round:0,iterations:5,mass_kg:19,nominal_minimum_rf:1.01,audited_minimum_rf:.99,new_failures:1,count:3,maximum_utilization_increase:.02};
    const final={round:1,iterations:4,mass_kg:20,nominal_minimum_rf:1.04,audited_minimum_rf:1.04,new_failures:0,count:1,maximum_utilization_increase:1e-6};
    const report={status:'passed',max_repairs:2,repairs:1,promoted_count:1,rounds:[initial,final]};
    await page.evaluate(r=>window.ritz=r,report);
    await el('run').click();await el('apply').waitFor();
    const req=await page.evaluate(()=>submitted);
    assert.equal(req.options.optimizer,'slp');
    assert.equal(req.options.ritz_max_repairs,2);
    assert(await page.evaluate(()=>logs.some(line=>line.includes('Every case will be solved again.'))));
    assert.match(await el('summary').innerText(),/Ritz verification passed.*Repairs used 1 of 2/);
    await el('summary').getByText('Ritz verification by round',{exact:true}).click();
    assert.match(await el('summary').innerText(),/Initial sizing.*19 kg.*1.01.*0.99.*New failures 1 of 3/);
    assert.match(await el('summary').innerText(),/Repair 1.*20 kg.*1.04/);
    assert.equal(req.solution,'106');assert.deepEqual(req.case_ids,[1]);
    assert.equal(req.options.aero_strategy,'B');assert.equal(req.options.aero_batch_size,7);
    assert.equal(req.options.aero_max_iterations,48);assert.equal(req.options.aero_tolerance,1e-6);
    assert.match(await el('verdict').textContent(),/frozen-load gradients/);
    assert.match(await el('summary').textContent(),/25 structural solves/);
    assert.match(await el('summary').innerText(),/Check mesh density/);
    assert.match(await el('summary').innerText(),/Sequential linear programming \(SLP\).*9 iterations.*9 design evaluations/);
    await el('summary').getByText('Search diagnostics',{exact:true}).click();
    const search=await el('summary').innerText();
    assert.match(search,/final sizing round/);
    assert.match(search,/Linear programs solved\s+7/);
    assert.match(search,/RF rows differentiated\s+102/);
    assert.match(search,/Projected gradient norm\s+3e-7/);
    assert.match(search,/Constraint violation\s+0/);
    assert.match(search,/do not establish stationarity/);
    await el('summary').getByText('Final VLM equilibrium by case',{exact:true}).click();
    assert.match(await el('summary').innerText(),/4000 N/);
    await el('apply').click();
    assert.equal(await page.evaluate(()=>applied),1);
    assert.match(await el('status').textContent(),/prescribed loads/);
    await repairs.fill('0');
    await page.evaluate(row=>{
      window.violated=true;window.ritz={status:'audit_only',max_repairs:0,repairs:0,promoted_count:0,rounds:[row]};
    },initial);
    await el('run').click();await el('result').waitFor();
    assert.equal(await page.evaluate(()=>submitted.options.ritz_max_repairs),0);
    assert.match(await el('verdict').textContent(),/Margin policy unmet/);
    assert.match(await el('summary').innerText(),/Ritz audit only.*New failures.*1/);
    assert(await el('apply').isHidden());
    await page.evaluate(()=>{
      window.ritz.status='nominal_infeasible';window.ritz.rounds[0].count=0;window.ritz.rounds[0].new_failures=0;
    });
    await el('run').click();await el('result').waitFor();
    assert.match(await el('summary').innerText(),/failed the margin policy before Ritz refinement/);
    assert(await el('apply').isHidden());
    await page.evaluate(row=>{
      window.violated=false;window.ritz.status='passed';window.ritz.rounds=[{...row,round:0}];
    },final);
    await el('run').click();await el('apply').waitFor();
    assert.match(await el('summary').innerText(),/Ritz verification passed/);
    await repairs.fill('2');
    for(const [status,note] of [['repair_limit',/repair limit reached/],['repair_stalled',/repairs stopped/],
        ['basis_limit',/mode limit/],[null,/solver did not confirm/]]){
      await page.evaluate(r=>{window.violated=false;window.ritz=r;},status?{...report,status}:null);
      await el('run').click();await el('result').waitFor();
      assert.match(await el('verdict').textContent(),/Ritz verification unresolved/);
      assert.match(await el('summary').innerText(),note);
      assert(await el('apply').isHidden());
    }
    await page.evaluate(r=>window.ritz=r,report);
    await strategy.selectOption('C');
    assert(await el('batch-row').isHidden());
    assert.match(await el('aero-note').innerText(),/approximate/);
    await page.evaluate(()=>window.failed=true);
    await el('run').click();await el('error').waitFor();
    assert.match(await el('error').innerText(),/not confirmed for case IDs 1/);
    assert(await el('apply').isHidden());
    await strategy.selectOption('D');
    assert.match(await el('aero-note').innerText(),/expensive/);
    await page.evaluate(()=>window.failed=false);
    await el('run').click();await el('apply').waitFor();
    assert.match(await el('verdict').textContent(),/RFs verified.*repaired search converged/);
    await el('summary').getByText('Aerodynamic derivatives',{exact:true}).click();
    assert.match(await el('summary').innerText(),/JFEMAeroAdjoint.jl 0.1.0/);
    assert.match(await el('summary').innerText(),/VLM factorizations for derivatives 6/);
    assert.match(await el('summary').innerText(),/3.91e-17/);
    await page.evaluate(()=>window.legacy=true);
    await el('run').click();await el('error').waitFor();
    assert.match(await el('error').innerText(),/did not confirm/);
    assert(await el('apply').isHidden());
    assert(await page.evaluate(()=>logs.some(line=>line.includes('coupled adjoint'))));
    await el('objective').selectOption('frequency');assert(await strategy.isHidden());assert(await optimizer.isHidden());
    assert(await repairs.isHidden());
    await el('objective').selectOption('mass');assert.equal(await strategy.inputValue(),'D');
    await strategy.selectOption('A');assert(await el('cases').locator('[data-case="2"]').isChecked());
    await el('run').click();await el('error').waitFor();
    assert.match(await el('error').innerText(),/sizing algorithm/);
    assert(await el('apply').isHidden());
    await optimizer.selectOption('al');
    assert(await repairs.isHidden());
    assert.match(await el('optimizer-note').innerText(),/weighted adjoint/);
    await el('run').click();await el('apply').waitFor();
    assert.match(await el('summary').innerText(),/Prescribed/);
    assert.equal(await page.evaluate(()=>submitted.options.ritz_max_repairs),undefined);
    assert.doesNotMatch(await el('summary').innerText(),/Ritz/);
    assert.deepEqual(errors,[]);
    console.log('Passed mass strategy UI, case eligibility, Study restore, Ritz repairs and failures, coupled results, solver mismatch and Apply.');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
