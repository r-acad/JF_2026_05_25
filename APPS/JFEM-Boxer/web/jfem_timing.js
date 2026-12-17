(function(root,factory){const api=factory();if(typeof module==='object'&&module.exports)module.exports=api;else root.WingRunTimings=api;})(globalThis,function(){
 'use strict';
 const duration=value=>Number.isFinite(value)&&value>=0?(value>0&&value<0.1?value.toPrecision(3):value.toFixed(1))+' s':'unavailable';
 function progressText(p,outcome){
  const heading=[p.run_count?'Run '+p.run_index+' of '+p.run_count:null,
   p.case_label?'Case '+p.case_id+' · '+p.case_label:null,p.solution?'SOL'+p.solution:'JFEM'].filter(Boolean).join(' · ');
  if(outcome==='cancelled')return heading+' · Stopped at your request.';
  if(outcome==='partial')return 'Some analyses finished. Check the case summaries below before using the available results.';
  if(outcome==='failed'){
   const step=p.failed_stage||p.stage_message||p.stage;
   return heading+' · '+(step?'Stopped during '+step+'. ':'The analysis stopped. ')+
    (p.check_hint||p.message||'Check the first error in the log.');
  }
  if(outcome==='done')return heading+' · The solver finished. See the log below for result checks and timings.';
  let action=p.description||p.stage_message||p.detail||p.message||'Waiting for the next update.';
  let next=p.next_step||'';
  if(p.stage_state==='completed'){
   action='Finished '+(p.stage_message||p.stage)+'.';next='Waiting for the next phase.';
  }else if(p.stage_state==='failed'){
   action='The solver reported a problem during '+(p.failed_stage||p.stage_message||p.stage)+'.';next='Waiting for the diagnostic details.';
  }else if(p.modal){
   const m=p.modal;
   action=({factorization:'Preparing the equations used in the vibration search.',extraction:'Searching for vibration modes.',
    inertia:'Checking whether the search captured the modes in this range.',recovery:'Checking the mode shapes against the original stiffness and mass matrices.'})[m.phase]||m.label;
   next=Number.isFinite(m.converged)?m.converged+' candidates converged'+(Number.isFinite(m.requested)?' of '+m.requested+' requested':'')+'.':
    Number.isFinite(m.operator_applications)?m.operator_applications.toLocaleString()+' matrix operations so far. The number of accepted modes is checked separately.':'';
  }else if(p.stage_category!=='export'&&['iterating','cutback'].includes(p.phase)&&Number.isFinite(p.target_percent)){
   const accepted=Number.isFinite(p.accepted_percent)?' Last accepted load '+p.accepted_percent.toFixed(2)+'%.':'';
   next=(p.phase==='cutback'?'Retrying a smaller step at ':'Trying ')+p.target_percent.toFixed(2)+'% load'+(p.iteration?', iteration '+p.iteration:'')+'.'+accepted;
  }
  const elapsed=Number.isFinite(p.stage_seconds)?' · '+duration(p.stage_seconds)+' in this phase':'';
  return heading+elapsed+' · '+action+(next?' '+next:'');
 }
 function completion(job){
  const timing=job.timings;
  const aggregateCompiler=timing?.stages?.some(stage=>stage.inclusive?.compilation_seconds>stage.inclusive?.wall_seconds);
  const compute=(job.worker_timings||job.progress?.worker_timings||job.result?.worker_timings)?.sensitivity_compute;
  if(!timing?.available&&compute&&Number.isFinite(compute.wall_seconds))return[
   'JFEM calculation '+(job.state&&job.state!=='done'?job.state:'completed')+': execution excluding measured compilation '+duration(compute.execution_seconds)+'; measured Julia compilation '+duration(compute.compilation_seconds)+'.',
   'This calculation scope includes deck preparation, the baseline solve, adjoint, derivatives and intermediate exports; it is not a pure solution-time measurement. Calculation wall '+duration(compute.wall_seconds)+'; total request elapsed '+duration(job.seconds)+'. Worker startup and final result writing are outside the calculation scope. Nested baseline timings overlap this total.'+(compute.compilation_seconds>compute.wall_seconds?' Compilation measurements overlap across Julia threads; elapsed execution cannot be obtained by subtracting them from wall time.':'')
  ];
  if(!timing?.available||!Number.isFinite(timing.solution_seconds))return[
   'JFEM '+(job.state&&job.state!=='done'?job.state:'finished')+'. The measured solution time is unavailable. Total elapsed '+duration(job.seconds)+'.',
   aggregateCompiler?'Aggregate compiler work across threads exceeds a stage wall time; numerical wall time excluding compilation cannot be separated. Total elapsed remains the measured request duration.':
    'This run did not report separate solution and compilation timings. Total elapsed is not a solution-time measurement.'
  ];
  return[
   (job.state&&job.state!=='done'?'JFEM '+job.state+'. Measured numerical execution took ': 'JFEM solution completed in ')+duration(timing.solution_seconds)+' (compilation excluded).',
   'JFEM timings: Julia compilation within measured phases '+duration(timing.compilation_seconds)+
    '; deck preparation '+duration(timing.preparation_seconds)+'; result export '+duration(timing.export_seconds)+
    (timing.adjoint_seconds===null||timing.adjoint_seconds>0?'; optional adjoint stage '+duration(timing.adjoint_seconds):'')+
    '; startup, package loading and unclassified process overhead '+duration(timing.startup_overhead_seconds)+' (may include precompilation)'+
    '; total elapsed '+duration(timing.total_seconds)+'.'
  ];
 }
 function stageEntries(stages,label){
  const result=[];
  if(stages?.length)result.push({kind:'info',text:label+' timing detail: inclusive parent and child times overlap; do not add them. Category totals use exclusive execution only. Recompilation is part of compilation; garbage collection is part of wall time.'});
  for(const stage of stages||[]){
   const title=stage.label||stage.phase||'Unnamed phase',inclusive=stage.inclusive||{},exclusive=stage.exclusive||{},prefix=label+(stage.case_id!==undefined?' case '+stage.case_id:'')+(stage.solution?' SOL'+stage.solution:'')+' phase · '+title;
   const aggregateCompiler=exclusive.compilation_seconds>exclusive.wall_seconds;
   result.push({kind:'info',text:prefix+' — '+(stage.calls??1)+' call(s); inclusive wall '+duration(inclusive.wall_seconds??stage.wall_seconds)+
    (stage.parent?'; within '+stage.parent:'')+'.'});
   result.push({kind:stage.category==='numerical'?'numerical':'preparation',text:'  exclusive '+(stage.category==='numerical'?'numerical execution':'execution')+' '+duration(exclusive.execution_seconds)+
    ' (child phases and measured compilation excluded); exclusive wall '+duration(exclusive.wall_seconds)+'.'});
   result.push({kind:'compilation',text:'  exclusive '+(aggregateCompiler?'aggregate compiler work across threads ':'Julia compilation ')+duration(exclusive.compilation_seconds)+
    '; recompilation '+duration(exclusive.recompilation_seconds)+'; garbage collection '+duration(exclusive.gc_seconds)+'.'+
    (aggregateCompiler?' Numerical wall time excluding compilation cannot be separated for this stage.':'')});
  }
  return result;
 }
 function entries(job,{label='JFEM'}={}){
  const result=completion(job).map((text,index)=>({text:text.replaceAll('JFEM',label),kind:index===0&&job.timings?.available&&Number.isFinite(job.timings.solution_seconds)?'numerical':'preparation'}));
  result.push(...stageEntries(job.timings?.stages,label));
  // Older sensitivity workers expose measured startup stages independently.
  // Their nested native_analysis aggregate must never be summed with its parent.
  const worker=job.worker_timings||job.progress?.worker_timings||job.result?.worker_timings;
  if(worker&&!job.timings?.stages?.length)for(const [name,value]of Object.entries(worker)){
   if(!Number.isFinite(value?.seconds))continue;
   const compile=value.compilation_seconds??value.compile_seconds,execution=Object.hasOwn(value,'execution_seconds')?value.execution_seconds:Number.isFinite(compile)&&compile<=value.seconds?value.seconds-compile:null;
   result.push({kind:'preparation',text:label+' worker phase · '+name.replaceAll('_',' ')+': wall '+duration(value.seconds)+
    '; measured Julia compilation '+duration(compile)+'; execution excluding compilation '+duration(execution)+
    '; garbage collection '+duration(value.gc_seconds)+'. Phase scopes may overlap; these rows are not an additive total.'+(compile>value.seconds?' Compilation measurements also overlap across Julia threads; elapsed execution is unavailable.':'')});
  }
  if(worker?.native_analysis?.stages?.length&&!job.timings?.stages?.length)result.push(...stageEntries(worker.native_analysis.stages,label+' baseline'));
  const unseparated=job.result?.timings_seconds||job.progress?.timings_seconds;
  if(unseparated){
   result.push({kind:'preparation',text:label+' compute wall timings: compilation is not separately measured for these scopes. Nested operator and baseline detail overlaps its parent; do not sum these rows or add them to worker timings.'});
   for(const [name,value]of Object.entries(unseparated))if(Number.isFinite(value))result.push({kind:'preparation',text:label+' · '+name.replaceAll('_',' ')+': '+duration(value)+' wall, including any compilation.'});
  }
  return result;
 }
 return{completion,entries,stageEntries,duration,progressText};
});
