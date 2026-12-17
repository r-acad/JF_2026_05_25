'use strict';
// node test/global_axis_drag_browser_test.cjs with Playwright and Chrome.
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
const {chromium}=require(process.env.WING_PLAYWRIGHT_MODULE||'playwright');
const asset=file=>path.resolve(__dirname,'../web',file);
const close=(v,w)=>assert(Math.abs(v-w)<1e-5,`${v} differs from ${w}`);
(async()=>{
  const browser=await chromium.launch({headless:true,...(process.env.CHROME_PATH?
    {executablePath:process.env.CHROME_PATH}:{channel:'chrome'}),args:['--use-angle=swiftshader','--enable-unsafe-swiftshader']});
  try {
    const page=await browser.newPage({viewport:{width:1250,height:940}}), errors=[];
    page.on('pageerror',err=>errors.push(String(err)));
    const html=fs.readFileSync(asset('index.html'),'utf8');
    const panel=html.match(/<details id="global-axis-panel">[\s\S]*?<\/details>/)[0];
    await page.setContent(`<style>#app{display:flex}#panel-ploads{width:360px}#viewport{position:relative}
      #render{width:800px;height:600px}</style>
      <div id="app"><div id="panel-ploads">${panel}</div><main id="viewport"><canvas id="render"></canvas></main></div>`);
    await page.addStyleTag({path:asset('pressure_loads.css')});
    for (const name of ['vendor/babylon','load_glyphs','viewport_tools','global_force_axis','global_force_plots','global_forces'])
      await page.addScriptTag({path:asset(name+'.js')});
    await page.evaluate(()=>{
      const get=id=>document.getElementById(id),B=BABYLON,canvas=get('render');
      const engine=new B.Engine(canvas,true),scene=new B.Scene(engine);
      scene.useRightHandedSystem=true;
      engine.setHardwareScalingLevel(.8);
      const camera=new B.ArcRotateCamera('cam',Math.PI/2,Math.PI/2,6,B.Vector3.Zero(),scene);
      camera.minZ=.01;
      camera.attachControl(canvas,true);
      const state={engine,scene,camera,baseline:Float32Array.of(0,0,0,2,1,1),diag:3};
      const lineMesh=(name,buf)=>B.MeshBuilder.CreateLines(name,{points:[B.Vector3.FromArray(buf),B.Vector3.FromArray(buf,3)]},scene);
      const editor=WingGlobalForces.createAxis({state,get,lineMesh,eng:x=>String(x),markStudyViewModified(){}});
      window.fixture={editor,camera,scene};
      editor.refresh({loads:[{position:[1,2,1],force:[0,0,2],moment:[0,0,0]}]});
      engine.runRenderLoop(()=>scene.render());
    });
    const mode=page.locator('#global-axis-mode'), show=page.locator('#show-global-axis');
    const a=page.locator('#global-axis-handle-a'),b=page.locator('#global-axis-handle-b');
    const values=()=>page.evaluate(()=>fixture.editor.values());
    const center=async handle=>{
      const box=await handle.boundingBox(); assert(box);
      return [box.x+box.width/2,box.y+box.height/2];
    };
    async function drag(handle,dx,dy,cancel=false) {
      const [x,y]=await center(handle);
      await page.mouse.move(x,y); await page.mouse.down();
      await page.mouse.move(x+dx,y+dy,{steps:5});
      assert.match(await page.locator('#global-axis-status').innerText(),/release/i);
      if (cancel) await page.keyboard.press('Escape');
      await page.mouse.up();
      if (!cancel) {
        const [u,v]=await center(handle);
        assert(Math.abs(u-x-dx)<.5 && Math.abs(v-y-dy)<.5);
      }
    }
    await page.locator('#global-axis-panel summary').click();
    await mode.selectOption('points');
    assert(await show.isChecked());
    assert.deepEqual((await values()).axis,[0,1,0]);
    await drag(b,40,-65);
    const first=await values();
    assert(first.axis[2]>.1); close(first.axis[0],0);
    assert.deepEqual(first.origin,[0,0,0]);
    await drag(a,-40,30,true);
    assert.deepEqual(await values(),first);
    await page.evaluate(()=>{
      const {camera}=fixture;
      Object.assign(camera,{mode:BABYLON.Camera.ORTHOGRAPHIC_CAMERA,orthoLeft:-4,orthoRight:4,orthoBottom:-3,orthoTop:3});
      fixture.scene.render();
    });
    await drag(a,-45,60);
    const second=await values();
    second.origin.forEach((v,i)=>close(v,[0,-.45,-.6][i]));
    const root=second.samples.find(p=>p.s===0);
    root.moment.forEach((v,i)=>close(v,[4.9,-2,0][i]));
    close(root.torsion,4.9*second.axis[0]-2*second.axis[1]);
    const angles=await page.evaluate(()=>[fixture.camera.alpha,fixture.camera.beta]);
    angles.forEach(v=>close(v,Math.PI/2));
    await mode.selectOption('vector');
    assert(await a.isHidden() && await b.isHidden());
    (await values()).axis.forEach((v,i)=>close(v,second.axis[i]));
    await mode.selectOption('points');
    for (const k of 'xyz') await page.locator('#global-end-'+k).fill(await page.locator('#global-origin-'+k).inputValue());
    assert.equal(await values(),null);
    assert.match(await page.locator('#global-axis-status').innerText(),/distinct/);
    await page.locator('#global-axis-place').click();
    (await values()).axis.forEach((v,i)=>close(v,[0,1,0][i]));
    await show.uncheck();
    assert(await b.isHidden());
    await show.check();
    assert(await b.isVisible());
    await page.evaluate(()=>document.getElementById('panel-ploads').hidden=true);
    assert(await b.isHidden());
    await page.evaluate(()=>document.getElementById('panel-ploads').hidden=false);
    await page.locator('#global-axis-reset').click();
    assert.equal(await mode.inputValue(),'vector');
    assert.deepEqual((await values()).origin,[0,0,0]);
    await mode.selectOption('points');
    await page.evaluate(()=>fixture.editor.refresh(null));
    assert(await a.isHidden() && await b.isHidden());
    assert.deepEqual(errors,[]);
    console.log('Global Loads axis passed perspective and orthographic drags, cancellation, coincident points, mode and visibility changes.');
  } finally {await browser.close();}
})().catch(err=>{console.error(err.stack);process.exitCode=1;});
