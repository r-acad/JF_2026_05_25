'use strict';
// node entity_hide_spar_reference_app_browser_test.cjs URL OUTPUT PLAYWRIGHT
// A new FEM shows the translucent aerodynamic loft and its span cuts. The icon bar hides and brings back
// the geometric entities and the FE entities that are shown. The leading-edge override table shows its
// rib number, and a rib angle can be measured at the front spar or at the rear spar.
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const [url,out,modulePath='playwright']=process.argv.slice(2);
if(!url||!out)throw Error('Expected URL and output folder');fs.mkdirSync(out,{recursive:true});
(async()=>{
 const {chromium}=require(modulePath),browser=await chromium.launch({headless:true,executablePath:process.env.CHROME_PATH||undefined,args:['--enable-unsafe-webgpu','--disable-gpu-sandbox']}),page=await browser.newPage({viewport:{width:1600,height:950}}),errors=[],checks=[];
 page.on('pageerror',error=>errors.push(error.message));
 try{
  await page.goto(url,{timeout:120000});await page.getByRole('button',{name:'Start new study',exact:true}).click();
  await page.waitForFunction(()=>typeof state!=='undefined'&&!state.meshRequestInFlight&&/press Create FEM|up to date/i.test(document.getElementById('mesh-status')?.textContent||''),null,{timeout:180000});
  const createFEM=async()=>{
    await page.evaluate(()=>{window.builtBefore=state.data;});
    await page.evaluate(()=>document.getElementById('btn-create').click());
    await page.waitForFunction(()=>state.data&&state.data!==window.builtBefore&&!state.meshRequestInFlight&&!state.busy&&!state.buildingScene,null,{timeout:300000});
    await page.waitForTimeout(500);
  };
  const shot=name=>page.screenshot({path:path.join(out,name)});
  const visible=()=>page.evaluate(()=>Object.fromEntries(Array.from(state.layers,([name,layer])=>[name,layer.visible])));
  const button=id=>page.evaluate(id=>{const node=document.getElementById('view-'+id);return{label:node.querySelector('span').textContent,pressed:node.getAttribute('aria-pressed'),disabled:node.disabled,title:node.title};},id);
  const geometryNames=['AERO_SURFACE','AIRFOIL_SECTIONS','REFERENCE_AERO','MOVABLE_PREVIEW','MOVABLE_PREVIEW_HINGES','FUEL_TANK'];
  const split=layers=>({geometry:Object.keys(layers).filter(name=>geometryNames.includes(name)&&layers[name]).sort(),fe:Object.keys(layers).filter(name=>!geometryNames.includes(name)&&layers[name]).sort()});

  // ---- 1. A new FEM shows the undeformed loft, translucent, and the loft intersections ----------------
  assert.deepEqual([(await button('geometry')).disabled,(await button('fe')).disabled],[true,true],'nothing to hide before a model exists');
  await createFEM();
  const first=await page.evaluate(()=>{const layer=state.layers.get('AERO_SURFACE'),mesh=layer.meshes.find(item=>!item.metadata?.aeroWireframe);
    return{loft:layer.visible,enabled:mesh.isEnabled(),style:aeroSurfaceStyle(),alpha:mesh.material.alpha,shape:!!activeShape(),cuts:document.getElementById('show-loft-cuts').checked,cutsShown:state.loftCuts.visible,sections:state.loftCuts.planes.length,segments:state.loftCuts.segmentCount,pickable:mesh.isPickable};});
  assert.deepEqual([first.loft,first.enabled,first.style,first.shape,first.cuts,first.cutsShown,first.pickable],[true,true,'translucent',false,true,true,false]);
  assert(first.alpha>0&&first.alpha<1,'the loft is translucent: alpha '+first.alpha);assert(first.sections>0&&first.segments>0,'loft cuts are drawn: '+first.segments+' segments');
  await page.evaluate(()=>document.getElementById('view-iso').click());await page.waitForTimeout(600);await shot('1-new-fem.png');
  checks.push('After Create FEM the undeformed aerodynamic loft is shown translucent (alpha '+first.alpha.toFixed(2)+') with '+first.sections+' span cuts; it cannot be picked, so elements under it stay selectable.');

  // ---- 2. Hide and show the geometric entities ---------------------------------------------------------
  // The user also chose the airfoil sections and the rib datum planes.
  await page.evaluate(()=>{setModelEntitiesVisible(['AIRFOIL_SECTIONS'],true);const datums=document.getElementById('show-rib-datums');datums.checked=true;datums.dispatchEvent(new Event('change',{bubbles:true}));});
  const chosen=await visible(),revision=await page.evaluate(()=>state.studyViewRevision);
  assert.deepEqual(split(chosen).geometry,['AERO_SURFACE','AIRFOIL_SECTIONS'].concat(chosen.FUEL_TANK?['FUEL_TANK']:[]).sort());
  assert.deepEqual([(await button('geometry')).label,(await button('geometry')).pressed],['Geometry','true']);
  await page.click('#view-geometry');await page.waitForTimeout(300);
  let now=await visible();
  assert.deepEqual(split(now).geometry,[]);assert.deepEqual(split(now).fe,split(chosen).fe,'the FE entities are not touched');
  assert.deepEqual(await page.evaluate(()=>[document.getElementById('show-loft-cuts').checked,state.loftCuts.visible,document.getElementById('show-rib-datums').checked,state.layers.get('AERO_SURFACE').meshes.some(mesh=>mesh.isEnabled())]),[false,false,false,false]);
  let state2=await button('geometry');assert.deepEqual([state2.label,state2.pressed,state2.disabled],['Geometry off','false',false]);assert.match(state2.title,/^Show again the \d+ geometric entities hidden with this button$/);
  await shot('2-geometry-hidden.png');
  // A Study saved now keeps the choice, and the temporary state does not count as a change of the Study view.
  const saved=await page.evaluate(()=>{const view=WingWorkspace.captureView(document,state,workspaceUI);return[view.layers.AERO_SURFACE,view.layers.AIRFOIL_SECTIONS,view.controls['show-loft-cuts'],view.controls['show-rib-datums'],state.studyViewRevision];});
  assert.deepEqual(saved,[true,true,true,true,revision]);
  await page.click('#view-geometry');await page.waitForTimeout(300);
  now=await visible();assert.deepEqual(now,chosen,'the same entities come back');
  assert.deepEqual(await page.evaluate(()=>[document.getElementById('show-loft-cuts').checked,state.loftCuts.visible,document.getElementById('show-rib-datums').checked,state.temporaryHide.geometry,state.studyViewRevision]),[true,true,true,null,revision]);
  assert.deepEqual([(await button('geometry')).label,(await button('geometry')).pressed],['Geometry','true']);
  // Something chosen while hidden is added to what comes back.
  await page.click('#view-geometry');await page.evaluate(()=>setModelEntitiesVisible(['AIRFOIL_SECTIONS'],true));
  assert.deepEqual([(await button('geometry')).label,(await button('geometry')).pressed],['Geometry','true']);
  await page.click('#view-geometry');assert.deepEqual(split(await visible()).geometry,[]);
  await page.click('#view-geometry');assert.deepEqual(await visible(),chosen);
  checks.push('The Geometry button hides the loft, the airfoil sections, the loft cuts and the rib datum planes that were shown and brings exactly those back; a Study saved meanwhile keeps the choice.');

  // ---- 3. Hide and show the FE entities ------------------------------------------------------------------
  await page.evaluate(()=>setModelEntitiesVisible(['NODES'],true));
  const fem=await visible();assert(split(fem).fe.length>5);
  await page.click('#view-fe');await page.waitForTimeout(300);
  now=await visible();assert.deepEqual(split(now).fe,[]);assert.deepEqual(split(now).geometry,split(fem).geometry,'the geometric entities are not touched');
  assert.equal(await page.evaluate(()=>state.scene.meshes.filter(mesh=>mesh.isEnabled()&&mesh.metadata?.feGroup).length),0,'no FE mesh is drawn');
  const state3=await button('fe');assert.deepEqual([state3.label,state3.pressed],['FE model off','false']);
  await shot('3-fe-hidden.png');
  await page.click('#view-fe');await page.waitForTimeout(300);
  assert.deepEqual(await visible(),fem);assert.deepEqual([(await button('fe')).label,(await button('fe')).pressed],['FE model','true']);
  // Both families hidden at once, then back in the other order.
  await page.click('#view-fe');await page.click('#view-geometry');
  now=await visible();assert.deepEqual([split(now).fe,split(now).geometry],[[],[]]);
  await page.click('#view-fe');await page.click('#view-geometry');assert.deepEqual(await visible(),fem);
  // With Panels on, the shells and beams belong to that display: it is left and entered again.
  const panels=await page.evaluate(()=>{const toggle=document.getElementById('show-panels');if(toggle.disabled)return false;toggle.checked=true;toggle.dispatchEvent(new Event('change',{bubbles:true}));return!!state.panelView;});
  if(panels){
    const shown=await visible();
    await page.click('#view-fe');await page.waitForTimeout(300);
    assert.deepEqual([split(await visible()).fe,await page.evaluate(()=>!!state.panelView)],[[],false]);
    assert.equal(await page.evaluate(()=>WingWorkspace.captureView(document,state,workspaceUI).controls['show-panels']),true);
    await page.click('#view-fe');await page.waitForTimeout(300);
    assert.deepEqual([await visible(),await page.evaluate(()=>!!state.panelView)],[shown,true]);
    await page.evaluate(()=>{const toggle=document.getElementById('show-panels');toggle.checked=false;toggle.dispatchEvent(new Event('change',{bubbles:true}));});
    assert.deepEqual(await visible(),fem);
  }
  await page.evaluate(()=>setModelEntitiesVisible(['NODES'],false));
  checks.push('The FE model button hides every FE entity shown ('+split(fem).fe.length+' layers) and brings the same ones back'+(panels?', also from the Panels display':'')+'; geometry and FE are independent.');

  // ---- 4. A rebuilt FEM keeps what the user hid on purpose ------------------------------------------------
  await page.evaluate(()=>{setModelEntitiesVisible(['AERO_SURFACE'],false);const cuts=document.getElementById('show-loft-cuts');cuts.checked=false;cuts.dispatchEvent(new Event('change',{bubbles:true}));});
  await createFEM();
  assert.deepEqual(await page.evaluate(()=>[state.layers.get('AERO_SURFACE').visible,state.loftCuts.visible]),[false,false]);
  await page.evaluate(()=>{setModelEntitiesVisible(['AERO_SURFACE'],true);const cuts=document.getElementById('show-loft-cuts');cuts.checked=true;cuts.dispatchEvent(new Event('change',{bubbles:true}));});
  checks.push('A loft or loft cuts switched off by the user stay off when the FEM is created again.');

  // ---- 5. Leading-edge override table: the rib number is readable; front or rear spar reference -----------
  const panelOf=selector=>page.evaluate(selector=>document.querySelector(selector)?.closest('[data-workspace-panel]')?.dataset.workspacePanel,selector);
  const open=async selector=>{const tab=await panelOf(selector);assert(tab,'panel of '+selector);await page.evaluate(tab=>activateWorkspaceTab(tab),tab);await page.evaluate(selector=>{for(let node=document.querySelector(selector);node;node=node.parentElement)if(node.tagName==='DETAILS')node.open=true;},selector);await page.waitForTimeout(300);};
  await open('.le-rib-editor');
  await page.evaluate(()=>{const enable=document.getElementById('p-leading_edge.enabled');if(!enable.checked){enable.checked=true;enable.dispatchEvent(new Event('change',{bubbles:true}));}});
  await page.locator('.le-rib-editor [data-rl="add"]').scrollIntoViewIfNeeded();await page.locator('.le-rib-editor [data-rl="add"]').click();await page.waitForTimeout(300);
  const ribInput=page.locator('.le-rib-editor tbody tr[data-row="0"] input').first();
  await ribInput.fill('128');await ribInput.press('Tab');await page.waitForTimeout(300);
  const row=await page.evaluate(()=>{
    const tr=document.querySelector('.le-rib-editor tbody tr[data-row="0"]'),input=tr.querySelector('input'),style=getComputedStyle(input),probe=document.createElement('canvas').getContext('2d');probe.font=style.fontSize+' '+style.fontFamily;
    const text=probe.measureText(input.value).width,room=input.clientWidth-parseFloat(style.paddingLeft)-parseFloat(style.paddingRight)-16;      // 16 px of spin buttons
    const wrap=document.querySelector('.le-rib-editor .rl-table-wrap');
    return{value:input.value,text,room,head:[...document.querySelectorAll('.le-rib-editor thead th')].map(th=>th.textContent),options:[...tr.querySelector('select').options].map(option=>[option.value,option.textContent]),scroll:wrap.scrollWidth-wrap.clientWidth};
  });
  assert.equal(row.value,'128');assert(row.room>=row.text+4,'the rib number has room: '+row.text.toFixed(1)+' px of text in '+row.room.toFixed(1)+' px');
  assert.deepEqual(row.options,[['flight_direction','Flight'],['front_spar_angle','Front spar'],['rear_spar_angle','Rear spar']]);
  await ribInput.fill('3');await ribInput.press('Tab');await page.waitForTimeout(300);          // a rib of this wing
  await page.locator('.le-rib-editor tbody tr[data-row="0"] select').first().selectOption('rear_spar_angle');await page.waitForTimeout(300);
  assert.deepEqual(await page.evaluate(()=>JSON.parse(JSON.stringify(collectParams()['leading_edge.rib_orientations']))),[{rib:3,mode:'rear_spar_angle',angle:90}]);
  await page.locator('.le-rib-editor .rl-table-wrap').screenshot({path:path.join(out,'5-override-table.png')});
  // The global leading-edge direction offers the rear spar as well, and shows the angle for it.
  const global=await page.evaluate(()=>{const select=document.getElementById('p-leading_edge.rib_orientation');select.value='rear_spar_angle';select.dispatchEvent(new Event('change',{bubbles:true}));
    return{options:[...select.options].map(option=>option.value),angleShown:!document.getElementById('row-leading_edge.rib_angle').hidden,note:document.getElementById('leading-edge-orientation-note').textContent};});
  assert.deepEqual(global.options,['flight_direction','front_spar_angle','rear_spar_angle']);assert.equal(global.angleShown,true);assert.match(global.note,/local rear-spar segment/);
  checks.push('The override table shows its rib number ('+row.text.toFixed(0)+' px of text in '+row.room.toFixed(0)+' px) and offers Flight, Front spar and Rear spar; the global leading-edge direction offers the rear spar too.');

  // ---- 6. A master rib at 80 degrees to the front spar: the editor and the generated FEM agree -------------
  await open('.rib-layout-editor:not(.le-rib-editor)');
  await page.locator('.rib-layout-editor:not(.le-rib-editor) [data-rl="add"]').scrollIntoViewIfNeeded();await page.locator('.rib-layout-editor:not(.le-rib-editor) [data-rl="add"]').click();await page.waitForTimeout(300);
  const masterRow='.rib-layout-editor:not(.le-rib-editor) tbody tr[data-row="0"]';
  assert.deepEqual(await page.locator(masterRow+' select').first().evaluate(select=>[...select.options].map(option=>option.textContent)),['Flight','Front spar','Rear spar']);
  await page.locator(masterRow+' select').first().selectOption('front_spar_angle');await page.waitForTimeout(300);
  const angle=page.locator(masterRow+' input').nth(1);await angle.fill('80');await angle.press('Tab');await page.waitForTimeout(400);
  const preview=await page.evaluate(()=>{const params=readEditorParams(WingRibLayout.PARAM_KEYS),layout=WingRibLayout.derive(params),rib=layout.ribs.find(item=>item.isMaster&&!item.master.fixed),t=WingRibLayout.tangent(layout.geometry,0,rib.frontEta);
    return{master:params['ribs.masters'][0],number:rib.number,valid:layout.valid,error:layout.error,angle:Math.acos(t[0]*rib.direction[0]+t[1]*rib.direction[1])*180/Math.PI};});
  assert.equal(preview.valid,true,preview.error);assert.equal(preview.master.mode,'front_spar_angle');assert.equal(preview.master.angle,80);assert(Math.abs(preview.angle-80)<1e-6,'preview angle '+preview.angle);
  await page.locator('#rib-layout-svg').screenshot({path:path.join(out,'6-master-front-spar.png')});
  await createFEM();
  const built=await page.evaluate(number=>{
    const ribs=state.data.rib_layout.ribs,rib=ribs.find(item=>item.number===number),next=ribs.find(item=>item.number===number+1),before=ribs.find(item=>item.number===number-1);
    // Plan-view angle between the generated rib and the front spar, taken between the front points of its neighbours.
    const spar=[next.front[0]-before.front[0],next.front[1]-before.front[1]],line=[rib.front[0]-rib.rear[0],rib.front[1]-rib.rear[1]],dot=spar[0]*line[0]+spar[1]*line[1];
    return{angle:Math.acos(dot/Math.hypot(...spar)/Math.hypot(...line))*180/Math.PI,generated:WingRibLayout.derive({...readEditorParams(WingRibLayout.PARAM_KEYS),_rib_geometry:state.data.rib_layout}).generated===true,le:(state.data.leading_edge?.rib_metadata||state.data.le_rib_metadata||[]).find(item=>item.rib===3)||null};
  },preview.number);
  assert(Math.abs(built.angle-80)<1.5,'generated rib meets the front spar at '+built.angle+' degrees');assert.equal(built.generated,true,'the editor shows the generated ribs');
  checks.push('A master rib set to Front spar, 80 degrees: '+preview.angle.toFixed(3)+' degrees in the editor, '+built.angle.toFixed(2)+' degrees between the generated rib and the generated front spar (twisted, tapered wing).');
  await page.evaluate(()=>activateWorkspaceTab('mesh'));await page.evaluate(()=>document.getElementById('view-top').click());await page.waitForTimeout(700);await shot('6-fem-top.png');

  assert.deepEqual(errors,[]);
  fs.writeFileSync(path.join(out,'entity_hide_spar_reference.json'),JSON.stringify({ok:true,checks},null,1));
  console.log(JSON.stringify({ok:true,checks,errors},null,2));
 }finally{await browser.close();}
})().catch(error=>{console.error(error.stack||error);process.exit(1);});
