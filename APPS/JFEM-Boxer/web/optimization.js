// Analysis > Optimization. One case envelope and a shared set of dimensions.
(function(root,factory){
  const api=factory();
  if(typeof module==='object'&&module.exports)module.exports=api;
  else root.WingOptimization=api;
})(globalThis,()=>{
  'use strict';
  const objectives={
    mass:'Minimize structural mass. Every selected case is solved again before the final RF check.',
    frequency:'Raise the lowest frequency for this mode number across the selected mass and fuel cases (SOL103).',
    buckling:'Raise the lowest buckling factor for this mode number across the selected preloads (SOL105).',
    tip:'Reduce the largest translation at the upper front-spar cap on the last structural rib.',
    node:'Reduce the largest translation at the specified GRID across the selected cases.',
    shell:'Reduce the highest von Mises stress on the selected shell surface (SOL101).',
    bar:'Reduce the largest absolute axial stress in the selected bar (SOL101).'
  };
  const defaults={objective:'mass',optimizer:'al',ritz_max_repairs:'3',margin:'1.0',percent:'10',mode:'1',static:'101',direction:'magnitude',
    aero_strategy:'A',aero_batch_size:'5',aero_max_iterations:'30',aero_tolerance:'0.0001',
    grid:'',element:'',surface:'z1',iterations:'60',move:'15',tolerance:'0.0001'};
  const optimizerNotes={
    al:'Combines the active RF gradients into a weighted adjoint for each contributing load case.',
    slp:'Uses individual RF gradients and a full FE analysis at each trial. If a finer Ritz basis reveals a plate failure or changes utilization beyond tolerance, SLP can resize the model. The iteration limit applies to each round. Set the repair limit to 0 for an audit only.'
  };
  const aeroNotes={
    A:'Keep the original aerodynamic loads throughout sizing and verification.',
    B:'Update VLM equilibrium after each batch of accepted steps and at final verification. Gradients are approximate and hold aerodynamic loads fixed.',
    C:'Update VLM equilibrium at every trial design. Gradients are approximate and hold aerodynamic loads fixed.',
    D:'Update VLM equilibrium at every trial design. The coupled adjoint differentiates circulation, lift trim and load transfer. Large meshes can be expensive.'
  };
  const prescribedNotice='Only dimensions are applied to the Study. Standalone FE Analysis still uses prescribed loads.';
  const updatesAero=s=>s.objective==='mass'&&(s.aero_strategy??defaults.aero_strategy)!=='A';
  const fmt=n=>n!=null&&Number.isFinite(+n)?Number(Number(n).toPrecision(6)).toString():'—';
  const fmtRF=(n,required)=>n==null?'(no demand)':fmt(n)===fmt(required)?String(n):fmt(n);
  const mm=n=>Number((1000*n).toPrecision(8));
  const solution=s=>s.objective==='frequency'?'103':s.objective==='buckling'?'105':
    ['mass','tip','node'].includes(s.objective)?s.static:'101';
  function caseReason(catalog,c,s){
    const sol=catalog.solutions[solution(s)];
    if(!sol?.available)return sol?.reason||'This solution is unavailable.';
    if(!sol.case_ids.includes(c.id))return sol.case_reasons?.[c.id]||'Incompatible load definition.';
    if(s.objective==='mass'&&c.fixed_direction===false)return 'RF sizing needs fixed-direction loads.';
    if(updatesAero(s)&&!c.vlm)return 'Choose Aerodynamic (VLM) in Loads → Cases or use strategy A.';
    return '';
  }
  function input(value,label,limit=Infinity,integer=false){
    const n=Number(value);
    if(!Number.isFinite(n)||n<=0||n>limit||(integer&&!Number.isSafeInteger(n)))
      throw Error(label+' must be '+(integer?'a positive whole number':'positive')+(Number.isFinite(limit)?' up to '+limit:'')+'.');
    return n;
  }
  function aeroOptions(s){
    const strategy=s.aero_strategy??defaults.aero_strategy;
    if(!Object.hasOwn(aeroNotes,strategy))throw Error('Choose an aerodynamic load strategy from A to D.');
    if(!['101','106'].includes(solution(s)))throw Error('Mass sizing requires SOL101 or SOL106.');
    const batch=strategy==='B'?s.aero_batch_size:null;
    const iterations=strategy==='A'?null:s.aero_max_iterations;
    const tolerance=strategy==='A'?null:s.aero_tolerance;
    const options={aero_strategy:strategy,
      aero_batch_size:input(batch??defaults.aero_batch_size,'Accepted steps between updates',100,true),
      aero_max_iterations:input(iterations??defaults.aero_max_iterations,'Aeroelastic iteration limit',200,true),
      aero_tolerance:input(tolerance??defaults.aero_tolerance,'Aeroelastic tolerance',1e-2)};
    if(options.aero_max_iterations<2)throw Error('Allow at least two iterations per aeroelastic equilibrium.');
    if(options.aero_tolerance<1e-8)throw Error('Set the aeroelastic tolerance to at least 1e-8.');
    return options;
  }
  function buildRequest(s,catalog,parameters){
    let objective;
    switch(s.objective){
      case 'mass':objective={type:'mass'};break;
      case 'frequency':case 'buckling':
        objective={type:s.objective==='frequency'?'frequency_eigenvalue':'buckling_factor',mode:input(s.mode,'Mode',20,true)};break;
      case 'tip':case 'node':
        objective={type:'displacement',component:s.direction,node_id:s.objective==='tip'?'tip':input(s.grid,'GRID ID',Infinity,true)};break;
      case 'shell':case 'bar':
        objective={type:s.objective+'_stress',element_id:input(s.element,'Element ID',Infinity,true),
          ...(s.objective==='bar'?{component:'axial'}:{component:'von_mises',surface:s.surface})};break;
      default:throw Error('Choose an objective.');
    }
    const options={max_iterations:input(s.iterations,'Iteration limit',1000,true),
      move_limit:input(s.move,'Move per step',100)/100,tolerance:input(s.tolerance,'Tolerance',.1)};
    if(s.objective==='mass'){
      const optimizer=s.optimizer??defaults.optimizer;
      if(!Object.hasOwn(optimizerNotes,optimizer))throw Error('Choose a sizing algorithm.');
      Object.assign(options,aeroOptions(s),{optimizer,all_rf_constraints:true,
        minimum_rf:input(s.margin,'Margin policy'),active_percentile:input(s.percent,'Worst RF percentage',100)});
      if(optimizer==='slp'){
        const value=s.ritz_max_repairs??defaults.ritz_max_repairs;
        const repairs=typeof value==='string'&&value.trim()?Number(value):value;
        if(!Number.isSafeInteger(repairs)||repairs<0||repairs>6)
          throw Error('Ritz repair limit must be a whole number from 0 to 6. Use 0 for an audit only.');
        options.ritz_max_repairs=repairs;
      }
    }
    const case_ids=catalog.cases.filter(c=>s.cases.includes(c.id)&&!caseReason(catalog,c,s)).map(c=>c.id);
    if(!case_ids.length&&updatesAero(s))throw Error('Select a fixed-direction VLM case for this strategy or use A for prescribed loads.');
    if(!case_ids.length)throw Error('Select at least one compatible load case.');
    const vars=new Map(catalog.variables.map(v=>[v.id,v]));
    const bounds=s.variables.map(({id,min,max})=>{
      const v=vars.get(id);
      if(!v)throw Error('The property list changed. Read the dimensions again.');
      const lo=min==null||Number(min)===mm(v.lower_bound)?v.lower_bound:input(min,'Minimum for '+v.label)/1000;
      const hi=max==null||Number(max)===mm(v.upper_bound)?v.upper_bound:input(max,'Maximum for '+v.label)/1000;
      if(lo<v.lower_bound-1e-12||lo>=hi)throw Error(v.label+' needs a lower bound of at least '+fmt(mm(v.lower_bound))+' mm and a higher upper bound.');
      if(!(lo>0))throw Error('Set a positive lower bound for '+v.label+'.');
      return {id,min:lo,max:hi};
    });
    if(!bounds.length)throw Error('Choose the dimensions that may change.');
    return {parameters,objective,solution:solution(s),case_ids,variables:bounds.map(b=>b.id),bounds,options};
  }

  function install({document,context,readParams,request,rebuild,onBusy,onStart,onApply,onLog,onEdit,inspected,openLog}){
    const el=name=>document.getElementById('opt-'+name.replaceAll('_','-'));
    const make=(tag,text)=>{const a=document.createElement(tag);if(text!=null)a.textContent=text;return a;};
    const field=key=>el(key).value;
    const goal=()=>field('objective');
    const read=()=>Object.fromEntries(Object.keys(defaults).map(k=>[k,field(k)]));
    let catalog=null,source=null,selected=new Map(),caseIds=null,page=0,job=null,loading=false,
        result=null,resultStamp=null,applied=false,epoch=0,applying=false,lastEvent=0,stop=false,timer=null;
    const pageSize=24;
    function stamp(c=context()){
      return JSON.stringify([c.studyEpoch,c.signature,c.meshIdentity,c.definitionSignature,c.assessmentSignature]);
    }
    const busy=()=>job!==null||loading||applying;
    const issue=msg=>{el('error').hidden=!msg;el('error').textContent=msg||'';};
    const status=msg=>{el('status').textContent=msg;};
    function capture(){
      return {...read(),cases:caseIds===null?null:[...caseIds],variables:[...selected.values()].map(v=>({...v}))};
    }
    function restore(saved){
      if(job!==null||applying)return;
      epoch++;loading=false;catalog=null;source=null;result=null;page=0;applied=false;issue('');
      el('result').hidden=true;el('filter').value='';el('selected').checked=false;
      for(const [key,value] of Object.entries(defaults)){
        const control=el(key),v=saved?.[key];
        control.value=typeof v==='string'&&v.length<64?v:value;
        if(control.tagName==='SELECT'&&!control.value)control.value=value;
      }
      selected=new Map();
      for(const v of Array.isArray(saved?.variables)?saved.variables:[]){
        if(typeof v?.id==='string'&&v.id.length<=240)selected.set(v.id,{id:v.id,min:v.min,max:v.max});
      }
      caseIds=Array.isArray(saved?.cases)?new Set(saved.cases.filter(Number.isInteger)):null;
      renderGoal();renderDimensions();refresh();
    }
    function renderGoal(){
      for(const row of el('settings').querySelectorAll('[data-goals]'))row.hidden=!row.dataset.goals.split(' ').includes(goal());
      el('explanation').textContent=objectives[goal()]+(goal()==='tip'&&catalog?.tip_grid?' GRID '+catalog.tip_grid+'.':'');
      const s=read();
      el('optimizer-note').textContent=optimizerNotes[s.optimizer];
      el('ritz-row').hidden=s.objective!=='mass'||s.optimizer!=='slp';
      el('aero-note').textContent=aeroNotes[s.aero_strategy];
      el('aero-note').parentElement.classList.toggle('is-expensive',s.aero_strategy==='D');
      el('aero-controls').hidden=!updatesAero(s);
      el('batch-row').hidden=s.aero_strategy!=='B';
      const host=el('cases');host.replaceChildren();
      if(!catalog)return;
      for(const c of catalog.cases){
        const reason=caseReason(catalog,c,s),box=make('input'),label=make('label');
        box.type='checkbox';box.dataset.case=String(c.id);box.disabled=!!reason;box.checked=!reason&&caseIds.has(c.id);
        box.onchange=()=>{if(box.checked)caseIds.add(c.id);else caseIds.delete(c.id);edited();};
        label.className='opt-check';label.append(box,make('span',c.id+' · '+c.label+(reason?' — '+reason:'')));
        host.append(label);
      }
    }
    function matches(){
      const text=field('filter').toLowerCase().trim(),only=el('selected').checked;
      return (catalog?.variables||[]).filter(v=>(!only||selected.has(v.id))&&(!text||
        [v.label,v.id,...(v.pids||[])].join(' ').toLowerCase().includes(text)));
    }
    function renderDimensions(){
      const rows=matches(),host=el('dimensions');host.replaceChildren();
      page=Math.max(0,Math.min(page,Math.ceil(rows.length/pageSize)-1));
      const start=page*pageSize;
      el('prev').disabled=page===0;el('next').disabled=start+pageSize>=rows.length;
      el('page').textContent=(start+1)+'–'+Math.min(start+pageSize,rows.length)+' of '+rows.length;
      el('pages').hidden=rows.length<=pageSize;
      el('count').textContent=selected.size+' selected';
      if(!rows.length){host.textContent=catalog?'No matching dimensions.':'';return;}
      for(const v of rows.slice(start,start+pageSize)){
        const item=make('div'),label=make('label'),check=make('input');
        item.className='opt-variable';label.className='opt-check';check.type='checkbox';check.checked=selected.has(v.id);check.dataset.variable=v.id;
        label.append(check,make('span',v.label));label.title=v.id+' · PID '+(v.pids||[]).join(', ');
        item.append(label,make('small',fmt(mm(v.value))+' mm'));
        const bounds=make('div');bounds.className='opt-grid';bounds.hidden=!check.checked;
        for(const [key,title,base] of [['min','Min',v.lower_bound],['max','Max',v.upper_bound]]){
          const box=make('input'),wrap=make('label',title+' (mm)');
          box.type='number';box.step='any';box.value=selected.get(v.id)?.[key]??mm(base);box.min=mm(v.lower_bound);
          box.setAttribute('aria-label',v.label+' '+title+' (mm)');
          box.oninput=()=>{if(selected.has(v.id)){selected.get(v.id)[key]=box.value;edited();}};
          wrap.append(box);bounds.append(wrap);
        }
        check.onchange=()=>{
          if(check.checked)selected.set(v.id,{id:v.id});else selected.delete(v.id);
          renderDimensions();edited();
        };
        item.append(bounds);host.append(item);
      }
    }
    function edited(){
      issue('');result=null;el('result').hidden=true;onEdit();refresh();
    }
    function refresh(){
      const c=context(),ready=c.ready&&!c.dirty&&!c.blocked&&!c.unavailable;
      const current=catalog&&source===stamp(c);
      el('settings').disabled=busy();
      el('read').disabled=!!(c.unavailable||c.blocked||c.pendingDrafts);
      el('read').textContent=c.dirty||!c.ready?'Create FEM':'Read properties';
      el('run').disabled=busy()||!ready||c.pendingDrafts||!current||!selected.size;
      el('stop').hidden=job===null;el('stop').disabled=stop;
      el('apply').disabled=busy()||applied||!ready||c.pendingDrafts||resultStamp!==stamp(c);
      if(busy())return;
      if(applied&&result)status('Properties applied. '+(updatesAero(read())?
        'Standalone FE Analysis uses prescribed loads. Repeat sizing to check aeroelastic equilibrium. ':
        'Run FE Analysis to review the design. ')+'Save the Study to keep it.');
      else if(c.unavailable)status(c.unavailable);
      else if(c.pendingDrafts)status('Finish the open property edits first.');
      else if(!c.ready||c.dirty)status('Create the current FEM to read its properties and load cases.');
      else if(!current)status('Read the current properties and confirm the dimensions to vary.');
      else if(!result){
        const s=read();
        if(updatesAero(s)){
          const eligible=catalog.cases.filter(c=>!caseReason(catalog,c,s));
          const count=eligible.filter(c=>caseIds.has(c.id)).length;
          if(!count){
            status(eligible.length?'Select at least one fixed-direction VLM case.':
              'No compatible cases. Choose a fixed-direction VLM case under Loads → Cases, or use A for prescribed loads.');
            el('run').disabled=true;return;
          }
          if(selected.size){
            const excluded=catalog.cases.length-eligible.length;
            status('Ready to size for '+count+' VLM '+(count===1?'case.':'cases.')+
              (excluded?' '+excluded+' incompatible '+(excluded===1?'case is':'cases are')+' excluded.':''));
            return;
          }
        }
        status(selected.size?'Ready to solve the full model for the selected cases.':'Select the dimensions the optimizer may change.');
      }
    }
    async function readCatalog(){
      if(busy())return;
      const c=context();if(c.blocked||c.unavailable||c.pendingDrafts){refresh();return;}
      const seq=++epoch;loading=true;issue('');refresh();
      try{
        if(!c.ready||c.dirty){
          status('Creating the FEM before reading dimensions…');
          if(!await rebuild())throw Error('Create FEM did not finish. Check the mesh messages in Log.');
        }
        if(seq!==epoch)return;
        status('Reading physical dimensions, bounds and load cases…');
        const key=stamp(),data=await request('catalog',{parameters:readParams()});
        if(seq!==epoch)return;
        if(key!==stamp())throw Error('The model changed during setup. Read the properties again.');
        catalog=data.catalog;source=key;
        if(resultStamp!==key){result=null;applied=false;el('result').hidden=true;}
        const ids=new Set(catalog.variables.map(v=>v.id));
        const obsolete=[...selected.keys()].filter(id=>!ids.has(id));
        for(const id of obsolete)selected.delete(id);
        if(obsolete.length)issue(obsolete.length+' dimensions are no longer available. Review the selection.');
        const available=new Set(catalog.cases.map(c=>c.id));
        caseIds=caseIds===null?available:new Set([...caseIds].filter(id=>available.has(id)));
        renderGoal();renderDimensions();
      }catch(e){if(seq===epoch){issue(e.message);onLog('Could not read the optimization setup. '+e.message,'err');}}
      finally{if(seq===epoch){loading=false;refresh();}}
    }
    function finish(){
      clearTimeout(timer);job=null;stop=false;onBusy(false);refresh();
    }
    function fail(e){
      finish();status('Optimization stopped. The Study properties are unchanged.');
      issue(e.message);onLog('Optimization stopped. '+e.message,'err');
    }
    let lastReport=0,lastPhase='';
    function progress(data){
      const p=data.progress||{};
      const seconds=Math.round(data.seconds||0);
      const previous=lastEvent;
      for(const row of p.log_events||[]){
        if(row.sequence<=lastEvent)continue;
        lastEvent=row.sequence;onLog(row.message,'info');
      }
      const detail=p.detail||data.worker?.stage_message||'Waiting for the shared Julia solver.';
      const phase=p.phase||data.worker?.stage||'waiting';
      if(previous===lastEvent&&!stop&&(phase!==lastPhase||seconds-lastReport>=30)){
        const note=phase===lastPhase?'Still working after '+seconds+' s. ':'';
        onLog(note+detail,'preparation');
        lastReport=seconds;
      }else if(previous!==lastEvent)lastReport=seconds;
      lastPhase=phase;
      status(stop?'Stopping after the current solver operation…':seconds+' s · '+detail);
    }
    function aeroSummary(summary,aero){
      const strategy=aero?.strategy||'A';
      if(strategy==='A'){
        summary.append(make('p','A · Prescribed aerodynamic loads throughout sizing and verification.'));
        return;
      }
      const label=el('aero_strategy').selectedOptions[0].textContent+(strategy==='B'?' · '+aero.batch_size+' accepted steps per batch':'');
      const stats=[aero.refresh_count!=null?aero.refresh_count+' equilibrium updates':'',
        aero.structural_solves!=null?aero.structural_solves+' structural solves':''].filter(Boolean).join(' · ');
      const text=label+'. '+(aero.gradient||aeroNotes[strategy]);
      summary.append(make('p',text));
      if(stats)summary.append(make('p',stats));
      if(aero.final_cases?.length){
        const details=make('details');
        details.append(make('summary','Final VLM equilibrium by case'));
        const tolerance=aero.verification_tolerance??aero.tolerance;
        if(tolerance!=null)details.append(make('p','Final relative tolerance '+fmt(tolerance)));
        for(const row of aero.final_cases){
          const items=['Case '+row.case_id,row.iterations+(row.iterations===1?' iteration':' iterations'),
            'motion residual '+fmt(row.displacement_residual),'load residual '+fmt(row.load_residual)];
          if(row.alpha_deg!=null)items.push('α '+fmt(row.alpha_deg)+'°');
          if(row.lift_N!=null)items.push('half-wing lift '+fmt(row.lift_N)+' N');
          details.append(make('div',items.join(' · ')));
          for(const warning of row.warnings||[]){
            const note='Case '+row.case_id+' · '+warning;
            summary.append(make('p',note));onLog(note,'warn');
          }
        }
        summary.append(details);
      }
      if(strategy==='D'&&aero.load_jacobians!=null){
        const details=make('details');
        details.append(make('summary','Aerodynamic derivatives'));
        const versions=[aero.vlm_version&&'VortexLattice.jl '+aero.vlm_version,
          aero.adjoint_version&&'JFEMAeroAdjoint.jl '+aero.adjoint_version,
          aero.julia_version&&'Julia '+aero.julia_version].filter(Boolean);
        if(versions.length)details.append(make('p',versions.join(' · ')));
        if(aero.load_jacobians>0){
          details.append(make('p','Load Jacobians '+fmt(aero.load_jacobians)+
            ' · VLM factorizations for derivatives '+fmt(aero.derivative_factorizations)));
          details.append(make('p','Largest relative error reproducing the applied loads '+
            fmt(aero.maximum_load_replay_error)));
        }else details.append(make('p','No active response required an aerodynamic derivative.'));
        summary.append(details);
      }
      summary.append(make('p',prescribedNotice));
      onLog([text,stats,prescribedNotice].filter(Boolean).join(' '),'info');
    }
    function ritzSummary(summary,report,required,confirmed){
      const rounds=Array.isArray(report?.rounds)?report.rounds:[],last=rounds.at(-1);
      const reasons={
        passed:last?.count?'Ritz verification passed.':'No critical plates required Ritz refinement.',
        audit_only:'Ritz audit only. Allow repairs to resize the model and repeat verification.',
        repair_limit:'Ritz repair limit reached. Review the critical plates and the number of repairs allowed.',
        repair_stalled:'Ritz repairs stopped because the plate checks could not be refined further.',
        basis_limit:'The larger Ritz basis exceeded the mode limit for at least one plate. Verification is incomplete.',
        nominal_infeasible:'The design failed the margin policy before Ritz refinement.'
      };
      let note='The solver did not confirm the requested Ritz check. Update the solver and run again.';
      if(confirmed&&Object.hasOwn(reasons,report.status)){
        note=reasons[report.status];
        if(report.max_repairs>0)note+=' Repairs used '+report.repairs+' of '+report.max_repairs+'.';
        if(report.promoted_count){
          note+=' Plate checks retained on finer bases · '+report.promoted_count+'.';
          if(report.status==='passed')note+=' The search used tighter limits on these checks. Verification used the original margin policy.';
        }
        if(last.new_failures)note+=' New failures on the final audit · '+last.new_failures+'.';
        else if(['audit_only','repair_limit','repair_stalled'].includes(report.status))
          note+=' Utilization changed beyond the sizing tolerance.';
      }
      summary.append(make('p',note));
      onLog(note,confirmed&&report.status==='passed'?'info':'warn');
      if(!last)return;
      const details=make('details');
      details.append(make('summary','Ritz verification by round'));
      for(const row of rounds){
        const parts=[row.round===0?'Initial sizing':'Repair '+row.round,fmt(row.mass_kg)+' kg'];
        if(row.iterations!=null)parts.push(row.iterations+(row.iterations===1?' iteration':' iterations'));
        parts.push('Minimum RF '+fmtRF(row.nominal_minimum_rf,required));
        if(row.count){
          parts.push('After audit '+fmtRF(row.audited_minimum_rf,required),
            'New failures '+row.new_failures+' of '+row.count,'Largest utilization increase '+fmt(row.maximum_utilization_increase));
        }
        details.append(make('div',parts.join(' · ')));
      }
      summary.append(details);
    }
    function sizingSummary(summary,data){
      const name=el('optimizer').selectedOptions[0].textContent;
      const count=data.metadata?.full_equilibrium_evaluations;
      const rounds=data.metadata?.optimizer==='slp'?data.final_verification.ritz_repair?.rounds:null;
      const iterations=Array.isArray(rounds)&&rounds.length&&rounds.every(r=>Number.isSafeInteger(r.iterations))?
        rounds.reduce((n,r)=>n+r.iterations,0):data.iteration_count;
      const stats=[name];
      if(iterations!=null)stats.push(iterations+(iterations===1?' iteration':' iterations'));
      if(count!=null)stats.push(count+(count===1?' design evaluation':' design evaluations'));
      summary.append(make('p',stats.join(' · ')));
      const slp=data.slp_diagnostics;
      const rows=[
        ['Projected gradient norm',data.projected_gradient_norm],
        ['Complementarity norm',data.complementarity_norm],
        ['Constraint violation',data.constraint_violation],
        ['Linear programs solved',slp?.lp_solves],
        ['RF rows differentiated',slp?.adjoint_rows],
        ['Checks added after screening',slp?.screen_additions],
        ['Rejected trials',slp?.rejected_trials]
      ].filter(([,value])=>Number.isFinite(value));
      if(!rows.length)return;
      const details=make('details'),list=make('dl');
      list.className='opt-metrics';
      for(const [label,value] of rows)list.append(make('dt',label),make('dd',fmt(value)));
      details.append(make('summary','Search diagnostics'));
      if(rounds?.length>1)details.append(make('p','These measures describe the final sizing round.'));
      details.append(list);
      if(data.kkt_valid_for_final_constraint_policy===false)
        details.append(make('p','These search residuals do not establish stationarity for the final load and constraint model.'));
      summary.append(details);
    }
    function showResult(data,requestedCases){
      const mass=goal()==='mass',verified=data.final_verification;
      if(!verified?.complete||!verified.independent_forward_solve)throw Error('The final FE verification did not finish. The design has not been applied.');
      const aero=data.metadata?.aeroelastic;
      if(mass&&(data.metadata?.optimizer??'al')!==field('optimizer'))
        throw Error('The solver did not confirm the requested sizing algorithm. Check the solver version and run again.');
      if(mass&&(aero?.strategy??'A')!==field('aero_strategy'))
        throw Error('The solver did not confirm the requested aerodynamic load strategy. Check the solver version and run again.');
      if(mass&&aero&&aero.strategy!=='A'){
        const converged=new Set((aero.final_cases||[]).filter(row=>row.converged).map(row=>String(row.case_id)));
        const missing=requestedCases.filter(id=>!converged.has(String(id)));
        if(missing.length)throw Error('Final VLM equilibrium was not confirmed for case IDs '+missing.join(', ')+'. Check the solver log.');
      }
      const slp=mass&&field('optimizer')==='slp',ritz=verified.ritz_repair;
      const confirmed=slp&&ritz?.max_repairs===Number(field('ritz_max_repairs'))&&Array.isArray(ritz.rounds)&&ritz.rounds.length>0;
      const unresolved=slp&&(!confirmed||ritz.status!=='passed');
      const meetsMargin=mass?verified.violated_constraint_count===0&&
        (data.minimum_rf===null||data.minimum_rf>data.required_rf):data.verified===true;
      const passes=meetsMargin&&!unresolved&&(!mass||verified.feasible===true);
      const massText='Structural mass '+fmt(data.initial_mass)+' → '+fmt(data.mass)+' kg.'+
        (data.weight_n==null?'':' Weight '+fmt(data.weight_n)+' N at 1 g.');
      const info=mass?'Minimum RF '+fmtRF(data.minimum_rf,data.required_rf)+
        ' · must exceed '+data.required_rf+' · '+verified.violated_constraint_count+' of '+verified.constraint_count+' failed.':
        'Response '+fmt(data.initial_objective)+' → '+fmt(data.objective_value)+' '+(data.objective_unit==='1'?'':data.objective_unit)+'.';
      const critical='Governing case '+(data.critical_case_label||data.critical_case_id||'—')+
        (data.critical_failure_mode?' · '+data.critical_failure_mode.replaceAll('_',' '):'');
      result=data;el('apply').hidden=true;el('result').hidden=false;
      const frozenGradient=mass&&['B','C'].includes(aero?.strategy);
      el('verdict').textContent=!meetsMargin?'Margin policy unmet':unresolved?'Ritz verification unresolved':!passes?'Verification incomplete':
        !data.converged?'Verified design · search stopped before convergence':
        frozenGradient?'RFs verified · convergence uses frozen-load gradients':
        slp&&ritz.promoted_count?'RFs verified · the repaired search converged':'Converged and verified';
      el('result').classList.toggle('opt-caution',!passes||!data.converged);
      const summary=el('summary');summary.replaceChildren(make('p',massText),make('p',info),make('p',critical));
      if(slp)ritzSummary(summary,ritz,data.required_rf,confirmed);
      if(mass){sizingSummary(summary,data);aeroSummary(summary,aero);}
      if(!data.converged)summary.append(make('p','Stop reason · '+(data.termination_reason||'search ended').replaceAll('_',' ')));
      for(const row of data.critical_constraints||[]){
        const mode=(row.failure_mode||'').replaceAll('_',' ');
        const detail=[row.case_label||row.case_id,row.scope,row.scope?.includes(mode)?'':mode].filter(Boolean).join(' · ');
        summary.append(make('div','RF '+fmtRF(row.rf,data.required_rf)+' · '+detail.replaceAll('_',' ')));
      }
      const diff=el('diff');diff.replaceChildren();
      for(const row of data.dimension_updates||[]){
        diff.append(make('div',row.label+' · '+fmt(mm(row.initial_value))+' → '+fmt(mm(row.optimized_value))+' mm'));
      }
      el('apply').hidden=!passes;
      const text=el('verdict').textContent+'. '+massText+' '+info+' '+critical;
      onLog(text,passes&&data.converged?'good':'warn');
      status(passes?'Review the changes before applying them to this Study.':
        unresolved&&ritz?.status!=='nominal_infeasible'?'Review the Ritz verification. The Study properties are unchanged.':
        'Check the governing case and allow more dimensions or larger bounds, then run again.');
    }
    async function poll(seq,requestedCases){
      if(seq!==epoch||!job)return;
      let data;
      try{
        data=await request('status',null,job);
      }catch(e){
        if(seq!==epoch)return;
        if(e.status&&e.status<500){fail(e);return;}
        issue('Waiting to reconnect to the solver. '+e.message);
        timer=setTimeout(()=>poll(seq,requestedCases),2500);return;
      }
      if(seq!==epoch)return;
      progress(data);
      if(['running','queued','starting'].includes(data.state)){timer=setTimeout(()=>poll(seq,requestedCases),750);return;}
      if(data.state==='cancelled'||stop){
        finish();status('Optimization stopped. No dimensions were applied.');onLog('Optimization stopped at your request. The Study is unchanged.','warn');return;
      }
      try{
        if(!['done','partial'].includes(data.state))throw Error((data.message||'The solver could not finish.')+(data.outdir?' See '+data.outdir+' for the run files.':''));
        const reply=await request('result',null,job);
        if(seq!==epoch)return;
        if(stop||stamp()!==resultStamp||context().dirty)throw Error('The model changed or the run was stopped. The candidate design has been discarded.');
        issue('');showResult(reply.result,requestedCases);finish();
      }catch(e){if(seq===epoch)fail(e);}
    }
    async function cancel(){
      if(job===null)return;
      stop=true;refresh();status('Requesting cancellation…');
      if(!job)return;
      try{await request('cancel',{id:job});}
      catch(e){if(job!==null){stop=false;issue('Could not confirm cancellation. '+e.message);refresh();}}
    }
    async function start(){
      if(busy())return;
      let payload;
      try{
        const c=context();
        if(!catalog||c.blocked||!c.ready||c.dirty||c.pendingDrafts||c.unavailable||source!==stamp(c))throw Error('Refresh the FEM and its optimization properties first.');
        payload=buildRequest(capture(),catalog,readParams());
      }catch(e){issue(e.message);onLog('Optimization cannot start. '+e.message,'warn');return;}
      const seq=++epoch;
      try{
        issue('');result=null;applied=false;el('result').hidden=true;
        onStart();resultStamp=stamp();job='';lastEvent=0;lastReport=0;lastPhase='';stop=false;onBusy(true);refresh();
        status('Checking bounds and preparing the solver…');
        onLog('Starting optimization. '+el('objective').selectedOptions[0].textContent+' using SOL'+payload.solution+
          ' for case IDs '+payload.case_ids.join(', ')+'. '+payload.variables.length+' dimensions may change.','preparation');
        const {optimizer,aero_strategy:strategy,aero_batch_size:batch,aero_max_iterations:limit,aero_tolerance:tol}=payload.options;
        if(optimizer)onLog(el('optimizer').selectedOptions[0].textContent+'. '+optimizerNotes[optimizer],'preparation');
        if(optimizer==='slp')onLog('Ritz repair limit '+payload.options.ritz_max_repairs+
          ' · up to '+payload.options.max_iterations+' sizing iterations per round.','preparation');
        if(strategy)onLog('Strategy '+strategy+' · '+aeroNotes[strategy]+
          (strategy==='B'?' Batch size '+batch+'.':'')+
          (strategy!=='A'?' Each case allows up to '+limit+' equilibrium iterations at relative tolerance '+tol+'.':''),
          strategy==='D'?'warn':'preparation');
        const reply=await request('start',payload);
        if(!reply.id)throw Error('The server did not assign an optimization job.');
        job=reply.id;
        onLog('Solver job '+job+' has been queued. Run files are in '+reply.outdir+'.','preparation');
        if(stop)await cancel();
        poll(seq,payload.case_ids);
      }catch(e){if(seq===epoch)fail(e);}
    }
    async function apply(){
      if(!result||busy()||applied||resultStamp!==stamp()||context().dirty||el('apply').hidden)return;
      applying=true;refresh();
      try{
        await onApply(result.optimized_params,result,catalog);
        applied=true;
        if(updatesAero(read()))onLog(prescribedNotice,'info');
      }catch(e){issue(e.message);onLog('Could not finish applying the design. '+e.message,'err');}
      finally{applying=false;refresh();}
    }
    for(const key of Object.keys(defaults))el(key).addEventListener('input',()=>{
      if(key==='objective'||key==='optimizer'||key==='static'||key==='aero_strategy')renderGoal();edited();
    });
    el('picked').onclick=()=>{
      const key=goal()==='node'?'grid':'element',id=inspected(key);
      if(!id){issue('Inspect a '+(key==='grid'?'node':'matching element')+' first, or enter its ID.');return;}
      el(key).value=id;edited();
    };
    el('all').onclick=()=>{for(const v of matches())if(!selected.has(v.id))selected.set(v.id,{id:v.id});renderDimensions();edited();};
    el('none').onclick=()=>{for(const v of matches())selected.delete(v.id);renderDimensions();edited();};
    el('filter').oninput=el('selected').onchange=()=>{page=0;renderDimensions();};
    el('prev').onclick=()=>{page--;renderDimensions();};
    el('next').onclick=()=>{page++;renderDimensions();};
    el('read').onclick=readCatalog;el('run').onclick=start;el('stop').onclick=cancel;
    el('apply').onclick=apply;el('log').onclick=openLog;
    restore();
    return {capture,restore,refresh,readCatalog,
      open(){refresh();const c=context();if(!busy()&&!c.blocked&&!c.unavailable&&c.ready&&!c.dirty&&source!==stamp(c))readCatalog();},
      clearResults(){if(!busy()){result=null;el('result').hidden=true;refresh();}}};
  }
  return {install,buildRequest,caseReason,fmtRF};
});
