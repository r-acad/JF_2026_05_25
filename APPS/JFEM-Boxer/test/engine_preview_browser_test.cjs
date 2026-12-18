'use strict';
// Exercise the real editor, event routing and Babylon renderer without a solver.
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {chromium}=require(process.env.WINGFEGEN_PLAYWRIGHT_MODULE||'playwright');
const web=path.join(__dirname,'../web'),app=fs.readFileSync(path.join(web,'app.js'),'utf8');
const block=(a,b)=>app.slice(app.indexOf('function '+a+'('),app.indexOf('\nfunction '+b+'('));
(async()=>{
  const browser=await chromium.launch({headless:true,executablePath:process.env.CHROME_BIN||undefined,args:['--enable-unsafe-swiftshader']});
  try{
    const page=await browser.newPage(),errors=[];
    page.on('pageerror',error=>errors.push(error.message));
    await page.setContent('<canvas width="500" height="300"></canvas><input id="p-engines.items" type="hidden">'+
      '<input id="p-mesh.method" value="wing"><main></main>');
    for(const file of ['vendor/babylon.js','engines.js'])await page.addScriptTag({path:path.join(web,file)});
    await page.addScriptTag({content:block('formSignature','syncLeadingEdgeOrientation')+
      block('parameterEdited','meshStatus')+block('requestAutoMesh','autoMeshChanged')});
    await page.evaluate(()=>{
      const B=BABYLON,engine=new B.Engine(document.querySelector('canvas'),true),scene=new B.Scene(engine);
      new B.ArcRotateCamera('camera',-.9,.8,10,new B.Vector3(2,0,0),scene);
      new B.HemisphericLight('light',B.Vector3.Up(),scene);
      const coords=[],ribs=[];
      for(let i=0;i<5;i++){
        coords.push(i,.25,0,i,-.25,0,i,-.25,1);
        ribs.push({upper:3*i,lower:3*i+1,upper_y:i,lower_y:i+.1,candidates:[[3*i+1,.2],[3*i+2,.65]]});
      }
      const old=B.MeshBuilder.CreateBox('original',{size:.01},scene),key=WingEngines.KEY;
      const rows=WingEngines.normalize([{name:'Engine 1',x:.5,y:1,z:-1}]);
      document.getElementById('p-'+key).value=JSON.stringify(rows);
      window.state={scene,root:new B.TransformNode('root',scene),diag:5,baseline:Float32Array.from(coords),
        schema:[{key,kind:'engines'},{key:'mesh.method',kind:'string'}],elements:new Map(),
        data:{engine_structure:{mount_ribs:ribs,engines:[{...rows[0],beam_nodes:[15,16,17]}]}},
        layers:new Map([['ENGINE_BEAMS',{visible:true,meshes:[old]}]]),autoMeshReady:true,autoMeshEnabled:true};
      Object.assign(window,{workspaceUI:{activeTab:'engines'},affectsModel:()=>true,markStudyModified:()=>state.studyDirty=true,
        setModelDirty:dirty=>state.modelDirty=dirty,markerRadius:()=>.04,buildLoadCaseEditor:()=>{},meshStatus:message=>state.message=message,
        resultsHavePendingDrafts:()=>false,cancelAutoMeshTimer:()=>clearTimeout(state.autoMeshTimer),createFEM:()=>state.generations++});
      state.generations=0;
      state.enginesEditor=WingEngines.install(document.querySelector('main'),{onEdit:parameterEdited,
        readModel:()=>state.enginePreview||state.data.engine_structure,
        readRibs:()=>ribs.map((_,i)=>({index:i+1,eta:i/4}))});
      state.modelSignature=formSignature();
    });
    const edit=(key,value)=>page.locator('[data-engine-field="'+key+'"]').fill(String(value));
    await edit('y',2.55);await edit('length',2);await edit('aft_xc',.22);await edit('aerodynamic_diameter',.8);
    const rendered=await page.evaluate(()=>{
      state.scene.render();
      const p=state.enginePreview,visible=()=>p.meshes.filter(r=>r.mesh.isEnabled()).length;
      const {mesh:beam}=p.meshes[0],mounts=p.engines[0].mounts;
      const vertices=p.meshes[1].mesh.getVerticesData(BABYLON.VertexBuffer.PositionKind);
      const layer=state.layers.get('ENGINE_BEAMS'),original=layer.meshes[0].isEnabled();
      layer.visible=false;p.sync();const hidden=visible();layer.visible=true;p.sync();
      requestAutoMesh(0);
      return {visible:visible(),original,hidden,center:beam.position.asArray(),mounts:mounts.map(m=>[m.rib,m.nodes]),
        legs:Array.from(vertices),pending:state.autoMeshPending,stale:state.modelDirty&&state.studyDirty,oldY:state.data.engine_structure.engines[0].y};
    });
    assert.deepEqual(rendered.center,[2.55,-1,.5]);
    assert.deepEqual(rendered.mounts,[[4,[6,12]],[3,[4,10,7]]]);
    assert.equal(rendered.legs.length,30);
    assert.deepEqual(rendered.legs.slice(-3),[2,-.25,0]);
    assert.equal(rendered.visible,4);assert.equal(rendered.hidden,2);assert(!rendered.original);
    assert.equal(rendered.oldY,1);assert(rendered.stale&&!rendered.pending);
    await page.locator('[data-engine-field=mount_model]').selectOption('elastic');
    await edit('mount_mass_kg',12);
    assert.deepEqual(await page.evaluate(()=>['ENGINE_MOUNTS','ENGINE_MASSES'].map(layer=>
      state.enginePreview.meshes.filter(record=>record.layer===layer&&record.mesh.isEnabled()).length)),[2,3]);
    await edit('mount_mass_kg',0);
    await page.locator('[data-engine-field=mount_model]').selectOption('rigid');
    assert.equal(await page.evaluate(()=>state.enginePreview.meshes.length),4);
    await page.locator('[data-engine-rib=front_rib]').selectOption('2');
    assert.deepEqual(await page.evaluate(()=>state.enginePreview.engines[0].mounts[0].nodes),[0,6]);
    await edit('mass',0);
    assert.match(await page.evaluate(()=>state.message),/positive/);
    await edit('mass',1300);
    await page.locator('[data-engine-field=enabled]').uncheck();
    assert.equal(await page.evaluate(()=>state.scene.meshes.filter(m=>m.isEnabled()).length),0);
    await page.locator('[data-engine-field=enabled]').check();
    await edit('y',1);await edit('length',3);await edit('aft_xc',.55);await edit('mass',1000);await edit('aerodynamic_diameter',0);
    await page.locator('[data-engine-rib=front_rib]').selectOption('0');
    assert(await page.evaluate(()=>!state.modelDirty&&!state.enginePreview&&state.scene.meshes.length===1&&state.scene.meshes[0].isEnabled()));
    await page.locator('#engine-add').click();
    assert.equal(await page.evaluate(()=>state.enginePreview.engines.length),2);
    await page.waitForTimeout(600);
    assert.equal(await page.evaluate(()=>state.generations),0);
    await page.evaluate(()=>{document.getElementById('p-mesh.method').value='changed';parameterEdited('mesh.method');});
    await page.locator('.engine-card:not([hidden]) [data-engine-field=x]').fill('2');
    await page.waitForFunction(()=>state.generations===1,null,{timeout:3000});
    assert.deepEqual(errors,[]);
    console.log('Engine preview passed in Chrome: exact mount nodes, placement, visibility, undo, validation, no engine remesh and retained wing edits.');
  }finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
