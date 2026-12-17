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
  const defaults={objective:'mass',margin:'1.0',percent:'10',mode:'1',static:'101',direction:'magnitude',
    grid:'',element:'',surface:'z1',iterations:'60',move:'15',tolerance:'0.0001'};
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
    return '';
  }
  function input(value,label,limit=Infinity,integer=false){
    const n=Number(value);
    if(!Number.isFinite(n)||n<=0||n>limit||(integer&&!Number.isSafeInteger(n)))
      throw Error(label+' must be '+(integer?'a positive whole number':'positive')+(Number.isFinite(limit)?' up to '+limit:'')+'.');
    return n;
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
    if(s.objective==='mass')Object.assign(options,{all_rf_constraints:true,
      minimum_rf:input(s.margin,'Margin policy'),active_percentile:input(s.percent,'Worst RF percentage',100)});
    const case_ids=catalog.cases.filter(c=>s.cases.includes(c.id)&&!caseReason(catalog,c,s)).map(c=>c.id);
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
    const el=name=>document.getElementById('opt-'+name);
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
      const host=el('cases');host.replaceChildren();
      if(!catalog)return;
      const s=read();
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
      if(applied&&result)status('Properties applied. Run FE Analysis to review the design and save the Study to keep it.');
      else if(c.unavailable)status(c.unavailable);
      else if(c.pendingDrafts)status('Finish the open property edits first.');
      else if(!c.ready||c.dirty)status('Create the current FEM to read its properties and load cases.');
      else if(!current)status('Read the current properties and confirm the dimensions to vary.');
      else if(!result)status(selected.size?'Ready to solve the full model for the selected cases.':'Select the dimensions the optimizer may change.');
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
    function showResult(data){
      const mass=goal()==='mass',verified=data.final_verification;
      if(!verified?.complete||!verified.independent_forward_solve)throw Error('The final FE verification did not finish. The design has not been applied.');
      const passes=mass?verified.feasible===true&&verified.violated_constraint_count===0&&
        (data.minimum_rf===null||data.minimum_rf>data.required_rf):data.verified===true;
      const massText='Structural mass '+fmt(data.initial_mass)+' → '+fmt(data.mass)+' kg.'+
        (data.weight_n==null?'':' Weight '+fmt(data.weight_n)+' N at 1 g.');
      const info=mass?'Minimum RF '+fmtRF(data.minimum_rf,data.required_rf)+
        ' · must exceed '+data.required_rf+' · '+verified.violated_constraint_count+' of '+verified.constraint_count+' failed.':
        'Response '+fmt(data.initial_objective)+' → '+fmt(data.objective_value)+' '+(data.objective_unit==='1'?'':data.objective_unit)+'.';
      const critical='Governing case '+(data.critical_case_label||data.critical_case_id||'—')+
        (data.critical_failure_mode?' · '+data.critical_failure_mode.replaceAll('_',' '):'');
      result=data;el('result').hidden=false;
      el('verdict').textContent=!passes?'Margin policy unmet':data.converged?'Converged and verified':'Verified design · search stopped before convergence';
      el('result').classList.toggle('opt-caution',!passes||!data.converged);
      const summary=el('summary');summary.replaceChildren(make('p',massText),make('p',info),make('p',critical));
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
      status(passes?'Review the changes before applying them to this Study.':'Check the governing case and allow more dimensions or larger bounds, then run again.');
    }
    async function poll(seq){
      if(seq!==epoch||!job)return;
      let data;
      try{
        data=await request('status',null,job);
      }catch(e){
        if(seq!==epoch)return;
        if(e.status&&e.status<500){fail(e);return;}
        issue('Waiting to reconnect to the solver. '+e.message);
        timer=setTimeout(()=>poll(seq),2500);return;
      }
      if(seq!==epoch)return;
      progress(data);
      if(['running','queued','starting'].includes(data.state)){timer=setTimeout(()=>poll(seq),750);return;}
      if(data.state==='cancelled'||stop){
        finish();status('Optimization stopped. No dimensions were applied.');onLog('Optimization stopped at your request. The Study is unchanged.','warn');return;
      }
      try{
        if(!['done','partial'].includes(data.state))throw Error((data.message||'The solver could not finish.')+(data.outdir?' See '+data.outdir+' for the run files.':''));
        const reply=await request('result',null,job);
        if(seq!==epoch)return;
        if(stop||stamp()!==resultStamp||context().dirty)throw Error('The model changed or the run was stopped. The candidate design has been discarded.');
        issue('');showResult(reply.result);finish();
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
        const reply=await request('start',payload);
        if(!reply.id)throw Error('The server did not assign an optimization job.');
        job=reply.id;
        onLog('Solver job '+job+' has been queued. Run files are in '+reply.outdir+'.','preparation');
        if(stop)await cancel();
        poll(seq);
      }catch(e){if(seq===epoch)fail(e);}
    }
    async function apply(){
      if(!result||busy()||applied||resultStamp!==stamp()||context().dirty||el('apply').hidden)return;
      applying=true;refresh();
      try{
        await onApply(result.optimized_params,result,catalog);
        applied=true;status('Applied. Run FE Analysis to review the updated results and save the Study to keep the design.');
      }catch(e){issue(e.message);onLog('Could not finish applying the design. '+e.message,'err');}
      finally{applying=false;refresh();}
    }
    for(const key of Object.keys(defaults))el(key).addEventListener('input',()=>{
      if(key==='objective'||key==='static')renderGoal();edited();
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
