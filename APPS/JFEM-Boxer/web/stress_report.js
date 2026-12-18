/* Results / Stress Report: property statistics across physical load cases. */
(function(root){
 'use strict';
 function install({document,host,readContext,onEditProperty,onShowField,onClearField,readFieldState,onRefresh,allowCompute=()=>true,onAssessed,onEditLoadPolicy,onFieldRequestChange}){
  const data=root.WingStressReportData,tableData=root.WingReserveFactorTableData,finite=Number.isFinite;
  const modeInfo=mode=>tableData.modeInfo(mode),rfFormat=value=>tableData.formatRF(value),rfDisplay=row=>rfFormat(row.reserveFactor)+(row.governingApproximation?' (100-term approx.)':row.approximation?' (includes approx.)':'');
  const evaluator=root.WingRFCompute?.create();let lastSource=null,lastBuildInput=null,lastAssessment=null,minimumReport=null;
  // A retained snapshot identifies one set of FE recovery and assessment properties.
  // Solved and fixed-load estimates have separate keys. Presentation reads their rows.
  const assessments=new WeakMap();
  let report=null,table='reserve',page=0,lastContext=null,liveContext=null,sourceContext=null,validationError='',reportEpoch=0,draftSuspended=false;
  let pending=null,refreshAgain=false,destroyed=false,lastRequest=null,requested=null,assessmentActivity=null;
  const snapshots=root.WingStressReportSnapshot.create();const palettes={stress:'viridis',reserve:'signed'};
  const pageSize=100;
  function el(tag,text,cls){const node=document.createElement(tag);if(text!==undefined)node.textContent=text;if(cls)node.className=cls;return node;}
  function select(id,items){const node=el('select');node.id=id;for(const[value,text]of items){const option=el('option',text);option.value=value;node.append(option);}return node;}
  function field(text,input){const label=el('label',undefined,'stress-report-field');label.append(el('span',text),input);return label;}
  const introduction=el('p','Compare property regions across current SOL101 and converged, full-load SOL106 cases. Use Maximize for wider tables.','pick-note');
  const loadPolicy=el('fieldset',undefined,'stress-report-load-policy');loadPolicy.id='stress-report-load-policy';loadPolicy.append(el('legend','Load levels for sizing'));
  const policySummary=el('p');policySummary.id='stress-report-policy-summary';policySummary.setAttribute('aria-live','polite');
  const editPolicy=el('button','Edit sizing load policy','mini');editPolicy.id='stress-report-edit-policy';editPolicy.type='button';editPolicy.hidden=typeof onEditLoadPolicy!=='function';editPolicy.onclick=()=>onEditLoadPolicy?.();
  editPolicy.title='Open Analysis / Sizing load policy. The shared factors change assessments without rerunning the finite-element solution.';
  loadPolicy.append(policySummary,editPolicy);
  function syncPolicy(context){
   try{const p=root.WingAssessmentLoadPolicy.read(context);policySummary.textContent='Strength: ULTIMATE = '+p.strengthSafetyFactor+' × LIMIT. Buckling assessment = '+p.bucklingPolicyFactor+' × LIMIT. The case multiplier is already included in the recovered LIMIT demands.';loadPolicy.dataset.invalid='false';
    for(const warning of context.assessmentPolicyWarnings||[])policySummary.textContent+=' '+warning;
   }catch(error){policySummary.textContent=error.message;loadPolicy.dataset.invalid='true';}
  }
  const controls=el('div',undefined,'stress-report-controls');
  const scope=select('stress-report-case',[['all','All eligible load cases']]);
  const failureMode=select('stress-report-failure-mode',[['minimum_rf','Minimum RF'],['von_mises','Von Mises stress'],['principal_strain','Laminate principal strain'],['euler_column','Euler column buckling'],['stringer_blade','Stringer blade instability'],['skin_buckling','Skin panel buckling'],...['spar_web_buckling','rib_web_buckling','spar_cap_buckling','rib_stiffener_buckling','rib_stiffener_blade'].map(mode=>[mode,modeInfo(mode).label])]);
  failureMode.value='minimum_rf';
  const palette=select('stress-report-palette',root.WingReserveFactorTableData.PALETTES);palette.value=palettes.reserve;
  failureMode.title='Minimum RF compares all applicable failure checks and selected load cases for each property, retaining the full scope of physical plate and column checks. Von Mises compares recovered isotropic stress with material allowables. Euler compares a physical stringer column\u2019s critical axial load with recovered compression at each section cut. Blade instability compares the elastic free-web buckling stress with the signed average axial bar stress between ribs. Skin panel buckling combines averaged biaxial membrane stress and shear over each recorded skin panel. Spar and rib web checks use physical web compartments; spar cap and rib stiffener column checks use isolated members between recorded restraints. These stability checks require generated physical-region metadata; an imported property ID alone cannot define a restrained region.';
  palette.title='Choose the table colors and the numerical 3D RF colors. Reserve-factor scales use fixed limits 0 and 2; larger values retain the color at 2 and use dark-orange numbers. RFs above 999 display as 999; uncapped values still select the critical case. Truncated plate checks are marked as approximations.';
  const method=select('stress-report-method',[['maximum','Maximum'],['mean','Average'],['trimmed_mean','Average below percentile']]);
  const percentile=el('input');percentile.id='stress-report-percentile';percentile.type='number';percentile.min='0.1';percentile.max='100';percentile.step='0.1';percentile.required=true;percentile.value='95';
  const percentileField=field('Keep at or below percentile (%)',percentile);percentileField.hidden=true;
  method.title='Calculate this statistic within each property and load case, then take the largest case value. Averages weight elements equally.';
  percentile.title='Compute the percentile of element peak stresses separately for each property and case. Average values at or below the cutoff; retain ties and discard only values strictly above it.';
  const search=el('input');search.id='stress-report-search';search.type='search';search.placeholder='Property ID, name or material';
  controls.append(field('Assessment',failureMode),field('Load cases',scope),field('Stress envelope',method),percentileField);
  const switcher=el('div',undefined,'stress-report-tabs');switcher.hidden=true;switcher.setAttribute('role','group');switcher.setAttribute('aria-label','Stress report tables');
  let stressBasis='LIMIT';
  const ultimateButton=el('button','ULTIMATE stress values');ultimateButton.id='stress-report-ultimate';
  const stressButton=el('button','LIMIT stress values'),reserveButton=el('button','RF values');stressButton.id='stress-report-stress';reserveButton.id='stress-report-reserve';
  stressButton.title='Show the recovered physical LIMIT stress envelope in MPa. Strength reserve factors use this demand multiplied by the strength safety factor.';reserveButton.title='Switch this table to reserve factors: allowable stress divided by the ULTIMATE stress envelope (strength safety factor times recovered LIMIT stress). This changes presentation only and does not run a solver. Choose Minimum RF in Assessment to combine all implemented failure checks.';for(const button of[stressButton,ultimateButton,reserveButton])button.type='button';switcher.append(stressButton,ultimateButton,reserveButton);
  const actions=el('div',undefined,'stress-report-actions');
  for(const[format,title,mime]of[['csv','CSV','text/csv'],['markdown','Markdown','text/markdown'],['html','HTML','text/html']]){
   const button=el('button','Export '+title,'mini');button.type='button';button.id='stress-report-export-'+format;
   button.onclick=async()=>{await refresh();if(pending||validationError||!report||['von_mises','minimum_rf'].includes(failureMode.value)&&method.value==='trimmed_mean'&&!percentile.checkValidity())return;const shown=filteredReport(),blob=new Blob([data[format](shown,table)],{type:mime+';charset=utf-8'}),url=URL.createObjectURL(blob),link=el('a');link.href=url;link.download='property-'+(table==='reserve'?'reserve-factors':'stress-report')+'.'+(format==='markdown'?'md':format);link.click();setTimeout(()=>URL.revokeObjectURL(url),1000);};actions.append(button);
  }
  const fields3D=el('fieldset',undefined,'stress-report-field-controls');fields3D.id='stress-report-3d-fields';fields3D.hidden=typeof onShowField!=='function';fields3D.append(el('legend','3D model fields'));
  // A single assessment controls both tables and the numerical 3D field.
  const fieldMode=select('stress-report-field-kind',[
   ['minimum_rf','Reserve factor for selected assessment'],
   ['critical_case','Critical load case (minimum RF)'],['critical_failure','Critical failure mode (minimum RF)']]);
  fieldMode.title='The RF field follows Assessment above. Critical case and critical failure mode use Minimum RF across all applicable checks and switch Assessment accordingly.';
  const fieldTools=el('div',undefined,'stress-report-field-tools'),showField=el('button','Show field','mini'),clearField=el('button','Clear field','mini');showField.type=clearField.type='button';showField.id='stress-report-show-field';clearField.id='stress-report-clear-field';showField.disabled=clearField.disabled=true;fieldTools.append(showField,clearField);
  const onlyFailing=el('input');onlyFailing.type='checkbox';onlyFailing.id='stress-report-field-only-failing';
  const onlyFailingLabel=el('label',undefined,'stress-report-field-filter');onlyFailingLabel.append(onlyFailing,el('span','Show only RF < 1 in tables and model'));
  onlyFailingLabel.title='Temporarily hide elements with RF ≥ 1 and elements without a complete RF assessment. Critical-case and failure-mode fields use their governing numerical RF. Existing entity visibility choices are preserved; turn this off or clear the field to restore them.';
  fieldTools.append(onlyFailingLabel);
  const fieldStatus=el('p','Choose a field to color the full model.','stress-report-field-status');fieldStatus.id='stress-report-field-status';fieldStatus.setAttribute('role','status');fieldStatus.setAttribute('aria-live','polite');
  fields3D.append(field('Color model by',fieldMode),fieldTools,fieldStatus);
  fields3D.title='Uses the shared assessment, load cases, stress envelope and RF color scale. Text filters restrict the table only. Critical cases and failure modes have categorical colors. Unassessed regions remain gray; unassessed movable shells and their geometry preview are wireframe. Movable shells have material checks when allowables and recovery are available; dedicated movable buckling checks are not yet implemented.';
  let localFieldState={active:false,message:''},fieldPending=false,fieldEpoch=0,fieldActionError='';
  function fieldAssessment(){return fieldMode.value.startsWith('rf:')?fieldMode.value.slice(3):'minimum_rf';}
  function alignAssessmentToField(){const value=fieldAssessment(),changed=failureMode.value!==value;failureMode.value=value;table='reserve';alignFieldToAssessment();return changed;}
  function alignFieldToAssessment(){const previous=fieldMode.value,value=failureMode.value==='minimum_rf'?'minimum_rf':'rf:'+failureMode.value;fieldMode.options[0].value=value;fieldMode.value=failureMode.value==='minimum_rf'&&['critical_case','critical_failure'].includes(previous)?previous:value;}
  function setOnlyBelowOne(value){onlyFailing.checked=value===true;page=0;notifyFieldRequest();render();requestField(true);}
  function getFieldRequest(){const value=fieldMode.value,usesStatistic=['von_mises','minimum_rf'].includes(failureMode.value);return{kind:value.startsWith('rf:')?'failure_rf':value,...(value.startsWith('rf:')?{failureMode:value.slice(3)}:{}),caseId:scope.value==='all'?'all':Number(scope.value),method:usesStatistic?method.value:'maximum',percentile:usesStatistic&&method.value==='trimmed_mean'?Number(percentile.value):95,palette:palettes.reserve,onlyBelowOne:onlyFailing.checked};}
  function notifyFieldRequest(){onFieldRequestChange?.(getFieldRequest());}
  function fieldState(){return readFieldState?.()||localFieldState;}
  function fieldBlockReason(){return validationError||(pending?'Reserve factors are updating; wait for the current assessment.':!report?'Create a current Stress Report first.':report.stale||(liveContext?.modelDirty&&!report.estimated)||liveContext?.pendingDrafts?'The model and results are not in sync. Tables retain the last analysed model; run a current analysis before showing an RF field.':liveContext?.running?'An analysis is running. RF fields are withheld until current results are available.':!report.includedCases.length?'No eligible current SOL101 or full-load SOL106 result is available.':'');}
  function syncFieldState(next){if(next&&typeof next==='object')localFieldState={...localFieldState,...next};const current=fieldState(),blocked=fieldBlockReason();showField.disabled=fieldPending||!!blocked;clearField.disabled=!current.active&&!current.pending&&!fieldPending;showField.setAttribute('aria-pressed',String(!!current.active));fieldStatus.textContent=fieldPending?'Preparing the 3D field…':current.draft?current.message:blocked||fieldActionError||(current.message||(!current.active?'Choose a field to color the full model.':'Field shown in the 3D model.'));fieldStatus.dataset.active=String(!!current.active);fieldStatus.dataset.blocked=String(!current.draft&&(!!blocked||!!fieldActionError));}
  function requestField(refresh=false){
   if(typeof onShowField!=='function'||refresh&&!fieldState().active)return;
   // The accepted field remains the complete visible frame while a new report
   // is evaluated. Only the final, current report may replace its colors/mask.
   if(refresh&&pending){syncFieldState();return;}
   const blockedReason=fieldBlockReason();if(blockedReason&&!refresh){syncFieldState();return;}
   const epoch=++fieldEpoch;fieldPending=true;fieldActionError='';syncFieldState();
   function failed(error){if(epoch!==fieldEpoch)return;fieldPending=false;fieldActionError='Cannot show this field: '+(error?.message||String(error));syncFieldState({active:false,message:fieldActionError});}
   try{Promise.resolve(onShowField(getFieldRequest(),{refresh,blockedReason})).then(next=>{if(epoch!==fieldEpoch)return;fieldPending=false;syncFieldState(next||{active:!blockedReason});},failed);}
   catch(error){failed(error);}
  }
  showField.onclick=async()=>{alignAssessmentToField();await refresh();render();requestField(false);};clearField.onclick=()=>{fieldEpoch++;fieldPending=false;fieldActionError='';const next=onClearField?.();syncFieldState(next||{active:false,message:'RF field cleared.'});};
  fieldMode.onchange=()=>{const changed=alignAssessmentToField();notifyFieldRequest();if(changed)refresh();else{render();requestField(true);}};
  onlyFailing.onchange=()=>setOnlyBelowOne(onlyFailing.checked);
  const status=el('p',undefined,'stress-report-status');status.id='stress-report-status';status.setAttribute('role','status');status.setAttribute('aria-live','polite');
  const staleNotice=el('p',undefined,'stress-report-stale');staleNotice.id='stress-report-stale';staleNotice.hidden=true;staleNotice.setAttribute('role','status');
  const detached=root.WingReserveFactorTables?.connect({readSnapshot:()=>({report:pending?null:report,requestedFailureMode:failureMode.value,onlyBelowOne:onlyFailing.checked,error:pending?'Updating reserve factors for the current assessment and load policy.':validationError,panels:lastContext?.panels||[],componentGroups:lastContext?.componentGroups||[],generated:!!lastContext?.generated,caseScopeLabel:scope.selectedOptions[0]?.textContent||'All eligible load cases'}),onEditProperty:(pid,doc,hooks)=>onEditProperty?.(pid,doc,{...hooks,sourceContext}),onOnlyBelowOne:setOnlyBelowOne,onFailureMode:async value=>{failureMode.value=value;alignFieldToAssessment();if(value!=='von_mises')table='reserve';notifyFieldRequest();await refresh();if(report?.failureMode!==value)throw new Error(validationError||'The selected assessment is unavailable.');},onError:message=>{status.textContent=message;status.dataset.complete='false';}});
  detached?.installButton(actions);
  const legend=el('div',undefined,'stress-report-legend');
  const viewport=el('div',undefined,'stress-report-table-scroll');viewport.tabIndex=0;viewport.setAttribute('role','region');viewport.setAttribute('aria-label','Property results table');
  const grid=el('table');grid.id='stress-report-table';viewport.append(grid);
  const hardware=el('details');hardware.id='stress-report-hardware';hardware.hidden=true;
  const paging=el('div',undefined,'stress-report-actions'),previous=el('button','Previous','mini'),next=el('button','Next','mini'),pageNote=el('span');previous.type=next.type='button';paging.append(previous,pageNote,next);
  const details=el('details'),detailsTitle=el('summary','Load cases and recovery coverage');details.append(detailsTitle);const coverage=el('div');details.append(coverage);
  const help=el('details'),helpTitle=el('summary','How the envelope and reserve factor are calculated'),helpText=el('p');help.append(helpTitle,helpText);
  const presentation=el('div',undefined,'stress-report-presentation');presentation.append(field('Color scale',palette),field('Find in table',search));
  const assessment=el('fieldset',undefined,'stress-report-assessment');assessment.append(el('legend','Assessment and load cases'),controls);
  const tableSection=el('section',undefined,'stress-report-table-section');tableSection.setAttribute('aria-label','Assessment table');tableSection.append(switcher,presentation,actions,legend,viewport,paging);
  host.replaceChildren(loadPolicy,assessment,staleNotice,status,hardware,fields3D,tableSection,details,help);
  help.insertBefore(introduction,helpText);
  function displayStressFactor(){return report.stressFactor*(table==='stress'&&stressBasis==='ULTIMATE'?report.assessmentPolicy.strengthSafetyFactor:1);}
  function filteredReport(){const term=search.value.trim().toLowerCase();return{...report,stressBasis:table==='stress'?stressBasis:'LIMIT',stressFactor:displayStressFactor(),palette:palettes[table],rows:report.rows.filter(row=>(!onlyFailing.checked||tableData.isBelowOne(tableData.reserveValue(row).value))&&(!term||[row.label,row.pid,...(row.propertyIds||[]),...(row.names||[]),...(row.materialIds||[]).map(mid=>'MID '+mid)].join(' ').toLowerCase().includes(term)))};}
  function recoveryMethods(row){const found=new Map();for(const item of[...(row.recoveryMethods||[]),...(row.combined?.assessments||[]).flatMap(a=>a.recoveryMethods||[])]){const description=item.description||item.method;if(description)found.set((item.method||'')+'|'+description,{...item,description});}return[...found.values()];}
  function showCoverage(){
   coverage.replaceChildren();
   for(const item of report.includedCases)coverage.append(el('p','Included: '+item.label));
   for(const item of report.excludedCases)coverage.append(el('p','Excluded: '+item.label+' — '+item.reason));
   for(const item of report.missingCases)coverage.append(el('p','Missing: '+item.label+' — '+item.reason));
   const shown=filteredReport().rows;
   coverage.append(el('p',(report.failureMode==='minimum_rf'?'Failure-check':modeInfo(report.failureMode).kind==='column'?'Section-cut':modeInfo(report.failureMode).kind==='blade'?'Bar-element':'Element')+' recovery details below follow the filtered page. Exports include all filtered regions.'));
   for(const row of shown.slice(page*pageSize,(page+1)*pageSize)){
    if(!row.reasons.length&&!recoveryMethods(row).length&&method.value!=='trimmed_mean'&&!(modeInfo(report.failureMode).kind==='plate'||report.failureMode==='minimum_rf'||modeInfo(report.failureMode).component))continue;
    const section=el('details');section.append(el('summary',row.label+' · '+row.coverage.recovered+' / '+row.coverage.total+(report.failureMode==='minimum_rf'?' applicable failure checks':modeInfo(report.failureMode).kind==='column'?' section-cut/case samples':modeInfo(report.failureMode).kind==='blade'?' bar-element/case samples':' element/case samples')));
    for(const c of row.caseResults){const retained=report.failureMode==='von_mises'&&method.value==='trimmed_mean'?' · '+c.retained+' retained, '+c.discarded+' above cutoff '+stress(c.cutoff):'';const assessment=modeInfo(report.failureMode).kind==='plate'?' · σx '+stress(c.averageStressX)+' / σy '+stress(c.averageStressY)+' / τxy '+stress(c.averageShear)+' '+report.stressUnit+(c.certifiedNonGoverning?' · RF ≥ '+data.format(c.lowerBound)+' (certified non-governing; case eigenvalue unresolved)':' · RF '+rfFormat(c.reserveFactor))+(c.noDestabilizingLoad?(modeInfo(report.failureMode).component?' (no destabilizing spatial field)':' (no destabilizing mean state)'):finite(c.convergenceError)?' · Ritz ΔRF '+data.format(100*c.convergenceError)+'%':''):'';section.append(el('p',c.label+': '+c.recovered+' / '+c.total+' recovered'+retained+assessment));}
    for(const item of row.reasons)section.append(el('p',item.caseLabel+': '+item.count+(report.failureMode==='minimum_rf'?' check(s)':modeInfo(report.failureMode).kind==='column'?' section cut(s)':modeInfo(report.failureMode).kind==='blade'?' bar element(s)':' element(s)')+' — '+item.reason));
    for(const item of row.combined?.assessments||[])section.append(el('p',(item.modeLabel||item.label||item.failureMode||'Failure check')+' · RF '+rfFormat(item.reserveFactor)+(item.caseLabel?' · '+item.caseLabel:'')+(item.scope?' · '+item.scope:'')+(item.scopeNote?' · '+item.scopeNote:'')+(item.reason?' · '+item.reason:'')));
    for(const item of row.combined?.assessments||[])for(const note of tableData.caseCertificateNotes(item))section.append(el('p',note));
    for(const item of row.combined?.excluded||[])section.append(el('p','Excluded: '+(item.modeLabel||item.label||item.failureMode||'Failure check')+(item.scope?' · '+item.scope:'')+' · '+(item.reason||'Not applicable to this region.')));
    for(const item of recoveryMethods(row))section.append(el('p',item.description));
    for(const note of tableData.plateDiagnosticNotes(row))section.append(el('p',note));
    coverage.append(section);
   }
  }
  const millimeters=value=>finite(value)?data.format(value*1000):'Unavailable';
  function clearHardware(){hardware.hidden=true;hardware.replaceChildren();}
  function showHardware(){
   const active=report.failureMode==='minimum_rf'&&lastContext?.attachmentChecks?.length;
   if(!active)return clearHardware();
   hardware.hidden=false;
   const result=report.attachments,critical=result?.critical;
   const formatRF=n=>data.format(n)==='1'&&n!==1?String(n):data.format(n);
   const lowest=critical?' · Lowest '+(result.complete?'':'available ')+'RF '+formatRF(critical.reserveFactor)+' at '+critical.label+' · '+critical.check+' · '+critical.caseLabel:'';
   const message=!result?'Attachment checks unavailable. Use the current native solver to recover the attachment results.':
    'Attachments · '+result.recovered+' / '+result.total+' checks'+(result.complete?'':' · Incomplete recovery')+
    (result.failed?' · '+result.failed+' below RF 1':'');
   status.textContent+=' · '+message;
   const warning=!result?.complete||result.failed>0;
   if(warning){status.dataset.complete='false';hardware.open=true;}
   hardware.replaceChildren(el('summary',message+lowest));
   if(!result)return;
   hardware.append(el('p','Tube force is positive in tension. Only compression contributes to Euler buckling. Mount forces and moments are magnitudes. Demand is shown before the assessment factor. SOL106 checks use estimated demand. Property exports and model contours exclude these connections.'));
   const term=search.value.trim().toLowerCase();
   const rows=result.rows.filter(r=>(!onlyFailing.checked||finite(r.reserveFactor)&&r.reserveFactor<1)&&
    (!term||[r.label,r.eid,r.check,r.caseLabel].join(' ').toLowerCase().includes(term)));
   if(!rows.length){hardware.append(el('p',result.rows.length?'No attachment checks match the filters.':'No eligible physical solutions. See load-case coverage below.'));return;}
   const scroll=el('div',undefined,'stress-report-table-scroll'),table=el('table'),head=el('thead'),headers=el('tr'),body=el('tbody');
   scroll.tabIndex=0;table.id='stress-report-attachments';
   for(const name of ['Attachment','Check','Case','Demand','Factor','Capacity','RF'])headers.append(el('th',name));
   head.append(headers);table.append(el('caption','Attachment checks by load case'),head,body);scroll.append(table);hardware.append(scroll);
   const controls=el('div',undefined,'stress-report-actions'),prev=el('button','Previous','mini'),next=el('button','Next','mini'),label=el('span');
   let start=0;
   function showPage(){
    body.replaceChildren();scroll.scrollTop=0;
    for(const r of rows.slice(start,start+pageSize)){
     const tr=el('tr'),title=el('th',r.label),value=el('td');
     title.scope='row';title.append(el('small','EID '+r.eid));
     const quantity=n=>finite(n)?data.format(n)+' '+r.units:'—';
     if(!r.complete)value.textContent='Unavailable. '+r.reason;
     else if(r.noDemand)value.textContent=r.mode==='stay_buckling'?'No compression':'No demand';
     else{
      const badge=el('span',formatRF(r.reserveFactor),'stress-report-value');
      badge.dataset.reserve=r.reserveFactor<1?'below':'within';badge.title=String(r.reserveFactor);value.append(badge);
     }
     tr.append(title,el('td',r.check),el('td',r.caseLabel),el('td',quantity(r.demand)),el('td',finite(r.factor)?data.format(r.factor):'—'),el('td',quantity(r.limit)),value);body.append(tr);
    }
    label.textContent=(start+1)+'–'+Math.min(start+pageSize,rows.length)+' of '+rows.length;
    prev.disabled=!start;next.disabled=start+pageSize>=rows.length;
   }
   if(rows.length>pageSize){
    prev.type=next.type='button';prev.onclick=()=>{start-=pageSize;showPage();};next.onclick=()=>{start+=pageSize;showPage();};
    controls.append(prev,label,next);hardware.append(controls);
   }
   showPage();
  }
  function stress(value){return finite(value)?data.format(value*displayStressFactor()):'Unavailable';}
  function withholdReport(message){
   clearHardware();
   report=null;minimumReport=null;validationError=message;page=0;staleNotice.hidden=true;
   introduction.textContent=message;status.textContent=message;status.dataset.complete='false';legend.replaceChildren();coverage.replaceChildren();helpText.textContent=message;paging.hidden=true;pageNote.textContent='';
   const body=el('tbody'),row=el('tr');row.append(el('td',message));body.append(row);grid.replaceChildren(el('caption','Stress Report unavailable'),body);
   ultimateButton.disabled=stressButton.disabled=reserveButton.disabled=true;for(const button of actions.querySelectorAll('[id^="stress-report-export-"]'))button.disabled=true;
   detached?.refresh(true);syncFieldState();requestField(true);return null;
  }
  function render(){
   if(!report)return;
   staleNotice.hidden=!report.stale&&!report.estimated;staleNotice.textContent=report.estimateMessage||report.staleMessage||'';staleNotice.dataset.estimated=String(!!report.estimated);
   const shown=filteredReport(),rows=shown.rows,unit=report.stressUnit,info=modeInfo(report.failureMode),minimum=report.failureMode==='minimum_rf',principal=report.failureMode==='principal_strain',euler=info.kind==='column',blade=info.kind==='blade',skin=info.kind==='plate',instability=euler||blade||skin||minimum||principal,isReserve=table==='reserve';
   palette.value=palettes[table];palette.options[0].textContent=isReserve?'Red below 1 / blue above 1':'Signed red (-) / blue (+)';switcher.hidden=instability;ultimateButton.disabled=stressButton.disabled=instability;stressButton.hidden=instability;reserveButton.disabled=false;
   method.closest('label').hidden=instability&&!minimum;introduction.textContent=info.component?tableData.componentNote(report.failureMode):minimum?'Compare each property across all applicable failure checks and selected load cases. The minimum complete RF governs; plate and column contributors retain their full physical scope. Yellow marks RF above 1 with every relevant dimension at minimum gauge.':skin?'Assess skin panels under combined biaxial membrane stress and shear. Each case uses the panel-average signed stress state; the lowest elastic plate buckling reserve factor governs. Set the skin buckling fixity coefficient in Solve / Analysis / Compute RFs.':blade?'Assess local free-web instability of beam stringers between ribs. Each case uses the signed arithmetic average axial bar stress; the lowest critical-stress / average-compression ratio governs.':euler?'Assess each physical stringer column across current SOL101 and converged, full-load SOL106 cases. The lowest section/case reserve factor governs. Set the end-fixity coefficient c in Solve / Analysis / Compute RFs.':'Compare property regions across current SOL101 and converged, full-load SOL106 cases. Use Maximize for wider tables.';
   stressButton.setAttribute('aria-pressed',String(!isReserve&&stressBasis==='LIMIT'));ultimateButton.setAttribute('aria-pressed',String(!isReserve&&stressBasis==='ULTIMATE'));reserveButton.setAttribute('aria-pressed',String(isReserve));
   const pending=report.missingCases.length+report.excludedCases.filter(c=>c.relevant).length;
   status.dataset.complete=String(report.complete);
   status.textContent=rows.length+' / '+report.rows.length+(' '+info.plural+' · ')+report.includedCases.length+' physical solutions · '+(report.propertyComplete===undefined?'Model-wide':'Property')+' coverage '+report.coverage.recovered+' / '+report.coverage.total+(minimum?' assessed applicable failure checks':euler?' recovered section-cut/case samples':blade?' recovered bar-element/case samples':' recovered element/case samples')+((report.propertyComplete??report.complete)?'':pending?' · Missing or incomplete cases: '+pending+'. Reserve factors withheld.':rows.length&&rows.every(row=>row.complete)?' · Displayed regions are assessed; other model regions remain unassessed.':' · Incomplete recovery or unsupported assessment; affected regions are not assessed.');
   if(!report.includedCases.length)status.textContent='No eligible current SOL101 or full-load SOL106 results. Run an analysis with '+(euler?'axial force-resultant recovery.':blade?'signed axial bar-stress recovery.':skin?'complete signed shell membrane-force recovery.':'element stress recovery.')+' See coverage below for exclusions.';
   const rf=root.WingReserveFactorTableData,scale=isReserve?rf.scale(rows.map(row=>({pid:row.pid,rowKey:row.rowKey,value:row.reserveFactor}))):data.colorScales(shown,table);legend.replaceChildren();
   if(isReserve){const bar=el('span',undefined,'stress-report-colorbar'),stops=rf.colorStops(scale,palettes.reserve);bar.style.background='linear-gradient(90deg,'+stops.map(s=>s.color+' '+s.position*100+'%').join(',')+')';legend.append(bar,el('span','RF: 0 — 1 — 2 · fixed color limits; > 2 saturates and has dark-orange numbers. '+(['signed','coolwarm'].includes(palettes.reserve)?'Red below 1; blue above 1; neutral at 1. ':'')+'Gray: unassessed. Yellow: RF > 1 and all relevant dimensions at minimum gauge.'));}
   else if(finite(scale.min)){const bar=el('span',undefined,'stress-report-colorbar');bar.style.background=root.WingColorScales.gradient(palettes.stress,scale.min,scale.max);legend.append(bar,el('span',data.format(scale.min*scale.factor)+' – '+data.format(scale.max*scale.factor)+' '+unit+' · displayed envelope range'));}
   const headers=principal?['Property / material','Principal-strain limit','Principal-strain demand','Reserve Factor','Governing load case','Coverage / assessment']:minimum?['Property / material','Minimum RF','Critical case','Failure mode','Governing physical scope','Minimum gauge / assessment']:skin?[info.entity+' / property','Average σx ('+unit+')','Average σy ('+unit+')','Average τxy ('+unit+')','Reserve Factor','Governing load case','Length / width / fixity / coverage']:blade?[info.entity+' / free web','Critical buckling stress ('+unit+')','Average compression ('+unit+')','Reserve Factor','Governing load case','Clear height / thickness / coverage']:euler?[info.entity+' / section','Critical load ('+(report.forceUnit||'source force units')+')','Governing compression ('+(report.forceUnit||'source force units')+')','Reserve Factor','Governing load case','Length / c / coverage']:isReserve?['Property / material','Allowable','Envelope','Reserve Factor','Governing load case','Coverage / assessment']:['Property / type','Absolute maximum','Peak element / case','Envelope','Governing load case','Recovery'];
   const caption=el('caption',principal?'Laminate principal-strain reserve factors \u00b7 dimensionless strain':minimum?'Minimum reserve factors across applicable failure modes and selected load cases':skin?info.label+' reserve factors · stress in '+unit+' · '+info.axes+' · tension positive; compression negative':blade?info.label+' reserve factors · stress in '+unit:euler?info.label+' reserve factors · '+(report.forceUnit||'source force units'):(isReserve?'Reserve factors':stressBasis+' von Mises stress'+(stressBasis==='ULTIMATE'&&report.nonlinearDemandEstimate?' (proportional estimate)':''))+' · '+data.methodLabel(report)+' · '+(isReserve?'stress in ':'')+unit);
   const head=el('thead'),header=el('tr');for(const text of headers){const cell=el('th',text);cell.scope='col';header.append(cell);}head.append(header);const body=el('tbody');
   page=Math.max(0,Math.min(page,Math.ceil(rows.length/pageSize)-1));
   for(const row of rows.slice(page*pageSize,(page+1)*pageSize)){
    const tr=el('tr');tr.dataset.pid=String(row.pid);tr.dataset.rowKey=row.rowKey||String(row.pid);tr.dataset.status=row.status;
    const id=el('th');id.scope='row';id.append(el('strong',row.label));if(instability)id.append(el('small',skin||info.component?'PIDs '+(row.propertyIds||[row.pid]).join(', '):'PID '+row.pid));id.append(el('small',isReserve?row.materialIds.map(mid=>'MID '+mid).join(', '):row.propertyType),el('small',row.names.join(' · ')));tr.append(id);
    const models=recoveryMethods(row);if(models.length){const methodNote=el('small',models.some(m=>m.method?.includes('solid_rectangular_section_envelope'))?'Conservative solid-rectangle equivalent-stress envelope':models.some(m=>m.method?.includes('finite_thickness_t_nominal_envelope'))?'Finite-thickness nominal T-section envelope':models.some(m=>m.method?.includes('thin_walled_t_section_envelope'))?'Thin-walled T equivalent-stress envelope':'Equivalent-stress recovery model','stress-report-recovery-method');methodNote.title=models.map(m=>m.description).join('\n\n');id.append(methodNote);}
    function cell(text){const c=el('td',text);tr.append(c);return c;}
    function colored(value,display){const c=cell(display);if(finite(value)){const badge=el('span',display,'stress-report-value');if(isReserve){badge.dataset.minimumGauge=String(rf.atMinimumGauge(row,value));badge.dataset.reserve=value<1?'below':value>1?'within':'threshold';badge.style.background=rf.valueColor(value,scale,palettes.reserve,row);const ink=rf.valueInk(value,scale,palettes.reserve,row);badge.style.color=ink.color;if(ink.backing){const number=el('span',display,'rf-high-number');number.style.background=ink.backing;badge.replaceChildren(number);}}else{const rgb=scale.color(value,palettes.stress);if(rgb){badge.style.background=root.WingColorScales.css(rgb);badge.style.color=rgb[0]*.299+rgb[1]*.587+rgb[2]*.114>.54?'#102436':'#fff';}}c.replaceChildren(badge);}return c;}
    if(minimum){const c=colored(row.reserveFactor,finite(row.reserveFactor)?rfDisplay(row):'Unavailable');c.title=row.reserveFactorReason||((row.combined?.sentinel?'RF 99 means no destabilizing demand in the complete applicable check set; it is a display sentinel, not a computed margin. ':'')+(row.combined?.governingScope||''));cell(row.envelopeCaseLabel||'Unavailable');cell(row.combined?.governingModeLabel||'Unavailable');cell(row.combined?.governingScope||'Unavailable');cell(rf.minimumGaugeLabel(row)+(row.reserveFactorReason?' · '+row.reserveFactorReason:'')+(!row.complete&&finite(row.combined?.knownMinimum)?' · Known minimum '+rfFormat(row.combined.knownMinimum)+' (incomplete assessment)':''));}
    else if(skin){const p=row.skinBuckling||{};for(const value of[p.averageStressX,p.averageStressY,p.averageShear])cell(stress(value));const rfCell=colored(row.reserveFactor,finite(row.reserveFactor)?rfDisplay(row):'Unavailable');rfCell.title=row.reserveFactorReason||(p.noDestabilizingLoad?(info.component?'No destabilizing spatial membrane field in the complete case set; RF 99 is a display sentinel.':'No destabilizing average membrane stress in the complete case set; RF 99 is a display sentinel.'):(info.component?'Combined biaxial and shear elastic plate buckling multiplier using the spatial membrane field. Displayed stresses are area averages.':'Combined biaxial and shear elastic plate buckling multiplier for the governing averaged membrane state.'));cell(row.envelopeCaseLabel||'—');cell('L = '+data.format(p.length)+' m · W = '+data.format(p.width)+' m · c = '+data.format(p.fixityCoefficient)+' · '+(p.sourceCount??0)+' shells · '+row.coverage.recovered+' / '+row.coverage.total+(finite(p.convergenceError)?' · Ritz ΔRF '+data.format(100*p.convergenceError)+'%':'')+(row.reserveFactorReason?' · '+row.reserveFactorReason:''));}
    else if(blade){const critical=cell(stress(row.blade?.criticalStress));critical.title='Minimum local free-web critical stress'+(row.blade?.criticalEid?' at EID '+row.blade.criticalEid:'')+(row.blade?.criticalPid?' / PID '+row.blade.criticalPid:'')+'. The displayed clear height and thickness belong to this section. k = '+data.format(row.blade?.coefficient)+'.';const demand=cell(stress(row.blade?.compressionDemand));demand.title='Arithmetic mean of signed axial bar stresses in this physical member; tension offsets compression. Governing signed mean: '+stress(row.blade?.averageStress)+' '+unit+'.';const rfCell=colored(row.reserveFactor,finite(row.reserveFactor)?rfDisplay(row):'Unavailable');rfCell.title=row.reserveFactorReason||(row.blade?.noCompression?'No average compression in the complete case set; RF 99 is a display sentinel.':'Elastic free-web buckling stress / average compressive axial bar stress.');cell(row.envelopeCaseLabel||'—');cell('h = '+millimeters(row.blade?.clearHeight)+' mm · t = '+millimeters(row.blade?.thickness)+' mm · '+(row.blade?.sourceCount??0)+' bars · '+row.coverage.recovered+' / '+row.coverage.total+(row.reserveFactorReason?' · '+row.reserveFactorReason:''));}
    else if(euler){cell(data.format(row.euler?.criticalLoad));cell(data.format(row.euler?.compressionDemand));const rfCell=colored(row.reserveFactor,finite(row.reserveFactor)?rfDisplay(row):'Unavailable');rfCell.title=row.reserveFactorReason||(row.euler?.governingStation?'Governing section cut '+row.euler.governingStation+'. ':'')+(row.euler?.noCompression?'No compression; RF 99 is a display sentinel.':'Euler critical load / compression at the governing section and load case.');cell(row.envelopeCaseLabel||'—');cell('L = '+data.format(row.euler?.length)+' '+(report.lengthUnit||'source length units')+' · c = '+data.format(row.euler?.endFactor)+' · '+row.coverage.recovered+' / '+row.coverage.total+(row.reserveFactorReason?' · '+row.reserveFactorReason:''));}
    else if(principal){cell(data.format(row.principalStrain?.allowable));cell(data.format(row.principalStrain?.demand));colored(row.reserveFactor,finite(row.reserveFactor)?rfDisplay(row):'Unavailable');cell(row.envelopeCaseLabel||'\u2014');cell(row.coverage.recovered+' / '+row.coverage.total+' \u00b7 '+(row.reserveFactorReason||row.status));}
    else if(isReserve){cell(stress(row.allowableStress));cell(stress(row.envelopeStress));colored(row.reserveFactor,finite(row.reserveFactor)?rfDisplay(row):'Unavailable');cell(row.envelopeCaseLabel||'—');cell(row.coverage.recovered+' / '+row.coverage.total+' · '+(row.reserveFactorReason||(row.reserveFactor<1?'Allowable exceeded':'Within specified allowable')));}
    else{cell(stress(row.maxStress));cell(row.maxEid?'EID '+row.maxEid+' · '+row.maxFace+' · '+row.maxCaseLabel:'Unavailable');colored(row.envelopeStress,stress(row.envelopeStress));cell(row.envelopeCaseLabel||'—');cell(row.coverage.recovered+' / '+row.coverage.total+' · '+row.status);}
    if(row.componentBuckling?.note){const certificates=tableData.caseCertificateNotes(row),detail=el('details'),summary=el('summary',(row.componentBuckling.fieldMethod||'Assessment method')+(certificates.length?' · '+certificates.length+' case(s) certified non-governing':''));detail.append(summary);let loaded=false;detail.ontoggle=()=>{if(detail.open&&!loaded){detail.append(el('p',row.componentBuckling.note));for(const note of certificates)detail.append(el('p',note));loaded=true;}};tr.lastElementChild.append(detail);}
    const plateNotes=tableData.plateDiagnosticNotes(row);if(plateNotes.length){const detail=el('details',undefined,'plate-assessment-details');detail.append(el('summary','Plate assessment details'));detail.title=plateNotes.join('\n\n');let loaded=false;detail.ontoggle=()=>{if(detail.open&&!loaded){for(const note of plateNotes)detail.append(el('p',note));loaded=true;}};tr.lastElementChild.append(detail);}
    body.append(tr);
   }
   if(!rows.length){const tr=el('tr'),td=el('td',report.rows.length?'No regions match this filter.':info.component?'No generated '+info.plural+' metadata is available. Regenerate the mesh to prepare physical boundaries, sections and element membership. Imported property IDs alone do not define this assessment.':skin?'No generated skin-panel buckling metadata is available. Regenerate the mesh if this study predates the skin-panel assessment. Imported property IDs alone do not define rib-bay and stringer boundaries.':blade?'No generated stringer-blade metadata is available. Regenerate the mesh if this generated study was saved before blade assessments were added. This assessment needs isotropic T beam stringers with a defined free web and recorded rib-bay membership. Shell stringers and imported properties alone are not assessed.':euler?'No generated stringer-column geometry is available. This assessment needs generated rib-bay/stringer sections; imported property IDs alone do not define columns. For a generated lifting surface, create FEM with stringers to prepare the sections.':'No supported structural property regions are available.');td.colSpan=headers.length;tr.append(td);body.append(tr);}
   grid.replaceChildren(caption,head,body);previous.disabled=page===0;next.disabled=(page+1)*pageSize>=rows.length;paging.hidden=rows.length<=pageSize;pageNote.textContent=(page*pageSize+1)+'–'+Math.min((page+1)*pageSize,rows.length)+' of '+rows.length;
   for(const button of actions.querySelectorAll('[id^="stress-report-export-"]'))button.disabled=!report.includedCases.length||!rows.length;
   const recoveryNotes=[...new Set(report.rows.flatMap(row=>recoveryMethods(row).map(item=>item.description)))];
   helpText.textContent=report.note+(instability?'':' Reserve Factor is available only for isotropic properties with a positive stress allowable. Select Laminate principal strain in Assessment for laminate checks in the table and 3D RF field; FE Results also offers Material allowable utilization.')+' Exports contain every filtered row, not just this page.'+(recoveryNotes.length?' '+recoveryNotes.join(' '):'');
   showHardware();
   if(details.open)showCoverage();else coverage.replaceChildren();
   detached?.refresh();
   syncFieldState();
  }
  details.ontoggle=()=>{if(details.open&&report)showCoverage();};
  async function refreshNow(){
   const epoch=reportEpoch,buildStamp=requestStamp();liveContext=readContext();
   try{root.WingAssessmentLoadPolicy.read(liveContext);}catch(error){syncPolicy(liveContext);return withholdReport(error.message);}
   const retained=snapshots.select(liveContext);sourceContext=retained.context;
   const estimate=retained.stale&&root.WingRFSizingEstimate?root.WingRFSizingEstimate.project(sourceContext,liveContext):null;
   const estimated=!!estimate?.estimated,context=estimated?estimate.context:retained.context;lastContext=context;
   const selected=scope.value;scope.replaceChildren();const all=el('option','All eligible load cases');all.value='all';scope.append(all);
   for(const c of context.expectedCases||[]){const option=el('option',c.label||'Load case '+c.id);option.value=String(c.id);scope.append(option);}
   // Imported result sets can carry cases not present in older Study metadata.
   for(const[id]of context.cases||[]){if([...scope.options].some(o=>o.value===String(id)))continue;const option=el('option',context.caseLabels?.get(id)||'Load case '+id);option.value=String(id);scope.append(option);}
   scope.value=[...scope.options].some(o=>o.value===selected)?selected:'all';
   const instability=!['von_mises','minimum_rf'].includes(failureMode.value);method.disabled=instability;percentile.disabled=instability;percentileField.hidden=instability||method.value!=='trimmed_mean';
   const reportMethod=instability?'maximum':method.value;
   const percentileValue=reportMethod==='trimmed_mean'?Number(percentile.value):95;
   if(reportMethod==='trimmed_mean'&&(!percentile.value.trim()||!finite(percentileValue)||percentileValue<0.1||percentileValue>100||!percentile.checkValidity()))return withholdReport('Set a percentile from 0.1 to 100 in the Study window. The report and exports are withheld until this input is valid.');
   validationError='';
   try{const input={...context,failureMode:failureMode.value,caseId:scope.value==='all'?'all':Number(scope.value),method:reportMethod,percentile:percentileValue};
     const owner=estimated?context:retained.source;
     if(!owner)return withholdReport('Run a current analysis to assess these properties.');
     let assessment=assessments.get(owner);
     if(!assessment){
      if(!allowCompute(liveContext))return withholdReport('Compute reserve factors in Solve / Analysis / Compute RFs for the current inputs.');
      const all={...input,caseId:'all',failureMode:'minimum_rf',method:'maximum',percentile:95,retain_stress_samples:true};
      const progress=detail=>{if(!destroyed&&epoch===reportEpoch)status.textContent=detail?.message||'Evaluating reserve factors…';};
      status.textContent=estimated?'Updating edited-property reserve factors at fixed internal loads.':'Recovering stresses and calculating reserve factors.';
      const token=assessmentActivity=root.WingActivity?.begin(estimated?'Updating edited-property reserve factors':'Calculating reserve factors',{category:'numerical',blocking:false,detail:status.textContent});
      // Reuse section checks only against the same solved recovery.
      const previous=lastSource===retained.source?lastAssessment:null;
      const previousInput=previous?lastBuildInput:null;
      let combined;
      try{
       combined=evaluator?await evaluator.evaluate(all,previous,previousInput,{retainCases:true,activityToken:token,onProgress:progress}):
        root.WingRFIncremental&&estimated?root.WingRFIncremental.build(all,previous,previousInput):data.build(all);
      }finally{if(token)root.WingActivity?.end(token);if(assessmentActivity===token)assessmentActivity=null;}
      if(destroyed||epoch!==reportEpoch)return report;
      assessment={combined,view:null,viewKey:null};assessments.set(owner,assessment);
      lastSource=retained.source;lastBuildInput=all;lastAssessment=combined;
     }
     let combined=assessment.combined;
     if(input.caseId!=='all'||input.method!=='maximum'){
      const viewKey=JSON.stringify([input.caseId,input.method,input.method==='trimmed_mean'?percentileValue:null]);
      let scoped=assessment.viewKey===viewKey?assessment.view:null;
      if(!scoped){
       const selectedInput={...input,failureMode:'minimum_rf'};
       scoped=evaluator?.caseReport(selectedInput,combined);
       if(!scoped){
        // A single eligible physical case can share the full envelope only
        // when no other selected or missing case affected that envelope.
        const only=[...combined.includedCases,...combined.excludedCases,...combined.missingCases].every(c=>String(c.caseId)===String(input.caseId));
        if(only&&input.method==='maximum')scoped=combined;
        else if(!evaluator)scoped=data.build(selectedInput);
        else throw Error('No retained assessment is available for the selected case.');
       }
       assessment.viewKey=viewKey;assessment.view=scoped;
      }
      combined=scoped;
     }
     const criteria=data.criteria(combined);
     if(input.attachmentChecks?.length&&!combined.attachments)
      combined={...combined,propertyComplete:combined.complete,complete:false};
     const selectedReport=input.failureMode==='minimum_rf'?combined:criteria?.[input.failureMode];
     if(!selectedReport)throw Error('The selected failure check is unavailable.');
     const built={...selectedReport,nativeBackend:combined.nativeBackend,browserCompatibility:combined.browserCompatibility,
      materialRegions:combined.materialRegions||[]};
     data.rememberCriteria(built,criteria);data.bindContext(built,input);
     const currentStamp=requestStamp();
     if(epoch!==reportEpoch)return report;
     if(destroyed||refreshAgain||!sameRequest(buildStamp,currentStamp)){
      if(!destroyed&&!sameRequest(buildStamp,currentStamp)){requested=currentStamp;refreshAgain=true;}
      return report;
     }
    const source=retained.source?Object.fromEntries(['studyEpoch','signature','meshIdentity','capturedAt'].map(key=>[key,retained.source[key]])):null;
    const notice=estimated?estimate.message:retained.message+(estimate?.message?' '+estimate.message:'');
    report=Object.assign(built,{stale:retained.stale&&!estimated,staleMessage:retained.stale&&!estimated?notice:'',estimated,estimateMessage:estimated?notice:'',source,note:(retained.stale?notice+' ':'')+built.note});
    minimumReport=input.failureMode==='minimum_rf'?report:data.bindContext({...combined,source,estimated,stale:report.stale,staleMessage:report.staleMessage,estimateMessage:report.estimateMessage},input);
    if(minimumReport!==report)data.rememberCriteria(minimumReport,criteria);
    if(!report.estimated&&!report.stale)onAssessed?.(liveContext);
   }
   catch(error){if(epoch!==reportEpoch||error?.name==='AbortError')return report;return withholdReport('Cannot calculate the Stress Report: '+(error?.message||String(error)));}
   syncPolicy(context);if(retained.stale&&!estimated)policySummary.textContent='Retained assessment policy. '+policySummary.textContent;
   page=0;render();return report;
  }
  const sameRequest=(a,b)=>!!a&&!!b&&a.length===b.length&&a.every((v,i)=>Object.is(v,b[i]));
  function requestStamp(){
   const c=readContext({regions:false}),stamp=[c.studyEpoch,c.analysisEpoch,c.signature,c.definitionSignature,c.meshIdentity,c.sectionUpdateCertificate,c.elements,c.cases,c.panels,c.eulerColumns,c.stringerBlades,c.skinBucklingPanels,c.componentBuckling,c.attachmentChecks,
    c.modelDirty,c.pendingDrafts,c.running,JSON.stringify([c.assessmentPolicy,c.assessmentPolicyWarnings,c.allowables,c.componentFixities,c.eulerFixityCoefficient,c.skinFixityCoefficient,c.expectedCases]),failureMode.value,scope.value,method.value,percentile.value];
   for(const[id,r]of c.cases||[])stamp.push(id,r,r.elementResults,r.matches,r.available,r.status,r.signature,r.meshIdentity,r.variants,JSON.stringify(r.convergence));
   return stamp;
  }
  function prime(){const current=readContext(),retained=snapshots.select(current);sourceContext=retained.context;return sourceContext;}
  function refresh(){
   const live=readContext({regions:false});
   if(!allowCompute(live)&&!report&&!pending){
    status.textContent='Compute reserve factors in Solve / Analysis / Compute RFs for the current inputs.';
    return Promise.resolve(null);
   }
   // A modal has its own isolated local evaluator. Merely starting a draft
   // must not rebind the accepted report to a cloned retained snapshot and
   // launch a second full-model assessment. Keep accepted RFs/fields until
   // Apply, while still blocking new field/export actions for pending inputs.
   if(report&&lastContext&&sourceContext&&live.pendingDrafts&&live.localPropertyDrafts===true&&live.definitionSignature===live.localPropertyDraftSignature&&!live.running&&
      sourceContext.studyEpoch===live.studyEpoch&&sourceContext.meshIdentity===live.meshIdentity&&
      root.WingRFSizingEstimate?.definitionCompatible(sourceContext,live)){
    draftSuspended=true;liveContext=live;status.textContent='Editing properties. Draft RFs are estimated locally in the property editor; the accepted report remains visible until Apply.';for(const button of actions.querySelectorAll('[id^="stress-report-export-"]'))button.disabled=true;syncFieldState();return Promise.resolve(report);
   }
   if(draftSuspended){draftSuspended=false;liveContext=live;render();}
   prime();
   if(!data.caseList({...sourceContext,caseId:'all'}).included.length){
    clearResults({reason:readContext().running?'The analysis is running. Its reserve factors will appear when current results are available.':'Run a current SOL101 or eligible SOL106 analysis to assess reserve factors.'});
    return Promise.resolve(null);
   }
   const next=requestStamp();
   if(pending){if(!sameRequest(requested,next)){requested=next;refreshAgain=true;}return pending;}
   if((report||validationError)&&sameRequest(lastRequest,next))return Promise.resolve(report);
   requested=next;
   const epoch=reportEpoch;let task;
   task=(async()=>{
    try{
     do{
      refreshAgain=false;const stamp=requested;
      await (root.WingActivity?.yieldFrame()||new Promise(resolve=>setTimeout(resolve,0)));
      if(!destroyed&&epoch===reportEpoch){await refreshNow();if(epoch===reportEpoch)lastRequest=stamp;}
     }while(refreshAgain&&!destroyed&&epoch===reportEpoch);
     return report;
    }finally{if(pending===task)pending=null;if(!destroyed&&epoch===reportEpoch){for(const button of actions.querySelectorAll('[id^="stress-report-export-"]'))button.disabled=!report||!!validationError||!report.includedCases?.length||!filteredReport().rows.length;detached?.refresh(true);syncFieldState();requestField(true);onRefresh?.();}}
   })();
   pending=task;
   for(const button of actions.querySelectorAll('[id^="stress-report-export-"]'))button.disabled=true;
   detached?.refresh(true);syncFieldState();return pending;
  }
  scope.onchange=method.onchange=percentile.onchange=()=>{notifyFieldRequest();refresh();};search.oninput=()=>{page=0;render();};
  failureMode.onchange=()=>{alignFieldToAssessment();if(failureMode.value!=='von_mises')table='reserve';notifyFieldRequest();refresh();};palette.onchange=()=>{palettes[table]=palette.value;notifyFieldRequest();render();if(table==='reserve')requestField(true);};
  stressButton.onclick=()=>{table='stress';stressBasis='LIMIT';render();};ultimateButton.onclick=()=>{table='stress';stressBasis='ULTIMATE';render();};reserveButton.onclick=()=>{table='reserve';render();};previous.onclick=()=>{page--;render();};next.onclick=()=>{page++;render();};
  function clearResults({reason='A new analysis is running. Current reserve factors will appear when its results are available.'}={}){
   clearHardware();
   if(assessmentActivity)root.WingActivity?.end(assessmentActivity);assessmentActivity=null;
   reportEpoch++;evaluator?.cancel();fieldEpoch++;fieldPending=false;fieldActionError='';
   pending=null;refreshAgain=false;report=null;minimumReport=null;lastRequest=null;requested=null;lastSource=null;lastBuildInput=null;lastAssessment=null;
   lastContext=liveContext=sourceContext=null;validationError='';draftSuspended=false;snapshots.reset();page=0;
   localFieldState={active:false,message:''};staleNotice.hidden=true;staleNotice.textContent='';
   legend.replaceChildren();coverage.replaceChildren();grid.replaceChildren();pageNote.textContent='';paging.hidden=true;
   status.textContent=reason;status.dataset.complete='false';helpText.textContent='';
   for(const button of actions.querySelectorAll('[id^="stress-report-export-"]'))button.disabled=true;
   detached?.clearResults({reason});syncFieldState();
  }
  // Validity badges, busy flags and tab navigation are presentation events.
  // Only a transition to/from a stale definition needs the retained report rebound.
  function syncValidity(c){
   if(!liveContext||!report||pending)return;
   if(c.running||!c.cases?.size||c.studyEpoch!==liveContext.studyEpoch)return;
   if(c.pendingDrafts!==liveContext.pendingDrafts||c.modelDirty!==liveContext.modelDirty||
      c.meshIdentity!==liveContext.meshIdentity||c.signature!==liveContext.signature)refresh();
  }
  return{refresh,prime,syncValidity,clearResults,get minimumReport(){return minimumReport;},get pending(){return!!pending;},get error(){return validationError;},getFieldRequest,syncFieldState,invalidate(){lastRequest=null;},destroy(){destroyed=true;if(assessmentActivity)root.WingActivity?.end(assessmentActivity);assessmentActivity=null;evaluator?.destroy();fieldEpoch++;snapshots.reset();detached?.destroy();},get report(){return report;},get assessmentContext(){return lastContext;},get sourceContext(){return sourceContext;}};
 }
 root.WingStressReport={install};
})(globalThis);
