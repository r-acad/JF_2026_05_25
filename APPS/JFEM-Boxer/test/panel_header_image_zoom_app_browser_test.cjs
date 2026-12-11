'use strict';
// node panel_header_image_zoom_app_browser_test.cjs URL OUTPUT PLAYWRIGHT
// The panel title bar carries the help and lock buttons of a heading that repeats its name; the
// background image of a drawing zooms ten times finer with Ctrl+Shift, its Image zoom field shows two
// decimals and steps by one percent, and zooming the image is not interrupted by long tasks.
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const [url,out,modulePath='playwright']=process.argv.slice(2);
if(!url||!out)throw Error('Expected URL and output folder');fs.mkdirSync(out,{recursive:true});
const image=path.join(__dirname,'../../../utils/images/fgen-model.png');
(async()=>{
 const {chromium}=require(modulePath),browser=await chromium.launch({headless:true,executablePath:process.env.CHROME_PATH||undefined,args:['--enable-unsafe-webgpu','--disable-gpu-sandbox']}),page=await browser.newPage({viewport:{width:1600,height:950}}),errors=[],checks=[];
 page.on('pageerror',error=>errors.push(error.message));
 try{
  await page.goto(url,{timeout:120000});await page.getByRole('button',{name:'Start new study',exact:true}).click();
  await page.waitForFunction(()=>typeof state!=='undefined'&&!state.meshRequestInFlight&&/press Create FEM|up to date/i.test(document.getElementById('mesh-status')?.textContent||''),null,{timeout:180000});
  const show=tab=>page.evaluate(tab=>activateWorkspaceTab(tab),tab);
  const header=()=>page.evaluate(()=>{
    const bar=document.querySelector('#sidebar > .panel-heading'),slot=document.getElementById('workspace-title-tools');
    const headings=[...document.querySelectorAll('#workspace-content [data-workspace-panel]:not([hidden]) > .parameter-heading')];
    return{title:document.getElementById('workspace-title').textContent,height:Math.round(bar.getBoundingClientRect().height),tools:[...slot.children].map(node=>node.id||node.className),
      headings:headings.map(heading=>[heading.querySelector('h2')?.textContent,getComputedStyle(heading).display!=='none',heading.children.length])};
  });

  // ---- 1. One line for the panel name, its help and its lock ----------------------------------------
  await show('planform');
  let state1=await header();
  assert.equal(state1.title,'Geometry / Planform');assert.deepEqual(state1.tools,['help-icon','lock-planform']);
  assert.deepEqual(state1.headings,[['Planform',false,1]]);assert(state1.height<=40,'the title bar is one line, '+state1.height+' px');
  assert.equal(await page.locator('[data-workspace-panel="planform"] .planform-editor-toolbar strong').count(),0);
  const row=await page.evaluate(()=>{const legend=document.querySelector('[data-workspace-panel="planform"] .planform-editor-toolbar .pf-legend').getBoundingClientRect(),open=document.getElementById('btn-planform-view').getBoundingClientRect();return Math.abs(legend.top+legend.height/2-open.top-open.height/2);});
  assert(row<12,'the legend and the plan-view button share a row');
  // The lock still works from the title bar, and the buttons go back when another tool is opened.
  await page.click('#workspace-title-tools #lock-planform');
  assert.equal(await page.locator('#lock-planform').getAttribute('aria-pressed'),'true');assert.equal(await page.locator('#lock-planform').textContent(),'Unlock planform');
  await page.click('#lock-planform');assert.equal(await page.locator('#lock-planform').getAttribute('aria-pressed'),'false');
  await show('engines');
  state1=await header();
  assert.equal(state1.title,'Engines');assert.deepEqual(state1.tools,[]);assert.deepEqual(state1.headings.map(item=>item.slice(0,2)),[['Engine / pylon',true]]);
  assert.equal(await page.evaluate(()=>document.getElementById('lock-planform').closest('.parameter-heading')?.querySelector('h2')?.textContent),'Planform');
  await show('mesh');
  state1=await header();assert.deepEqual([state1.title,state1.tools,state1.headings[0].slice(0,2)],['Structural Mesh',['help-icon','lock-mesh'],['Structural Mesh',false]]);
  await show('planform');assert.deepEqual((await header()).tools,['help-icon','lock-planform']);
  await page.screenshot({path:path.join(out,'panel-header.png'),clip:{x:0,y:84,width:366,height:120}});
  checks.push('The title bar names the tool once and holds its help and lock buttons; a heading with another name stays; the planform legend shares the row of the plan-view button.');

  // ---- 2. Background image: fine zoom, the Image zoom field, and no interruption --------------------
  await page.locator('[data-workspace-panel="planform"] [data-svgv="file"]').setInputFiles(image);
  await page.waitForFunction(()=>!document.querySelector('[data-workspace-panel="planform"] [data-svgv="scale"]').disabled,null,{timeout:30000});
  const field=page.locator('[data-workspace-panel="planform"] [data-svgv="scale"]');
  const percent=async()=>Number(await field.inputValue());
  const transform=()=>page.evaluate(()=>document.querySelector('#planform-editor-svg image')?.getAttribute('transform')||document.querySelector('#planform-editor-svg image')?.getAttribute('width'));
  const box=await page.locator('#planform-editor-svg').boundingBox();
  await page.mouse.move(box.x+box.width/2,box.y+box.height/2);
  const wheel=async(keys,notches)=>{for(const key of keys)await page.keyboard.down(key);for(let k=0;k<notches;k++){await page.mouse.wheel(0,-100);await page.waitForTimeout(30);}for(const key of keys.slice().reverse())await page.keyboard.up(key);await page.waitForTimeout(300);};
  const start=await percent();assert.equal(start,100);
  await wheel(['Control'],4);const coarse=await percent();
  await wheel(['Control','Shift'],4);const fine=await percent();
  const ratio=Math.log(fine/coarse)/Math.log(coarse/start);
  assert(Math.abs(Math.log(coarse/start)-.6)<.02,'four Ctrl notches zoom by exp(0.6): '+coarse);assert(Math.abs(ratio-.1)<.02,'Ctrl+Shift is ten times finer: '+ratio);
  assert.equal(String(fine),(Math.round(fine*100)/100).toString());
  checks.push('Ctrl+wheel scales the image ('+start+' % to '+coarse+' %); Ctrl+Shift+wheel is ten times finer ('+coarse+' % to '+fine+' %).');
  // The field steps by one percent from the value shown, with the keyboard and with its arrows.
  await page.evaluate(()=>{document.querySelector('[data-workspace-panel="planform"] details.svgv-image-options').open=true;});
  await field.scrollIntoViewIfNeeded();await field.focus();
  const drawn=await transform();
  await page.keyboard.press('ArrowUp');await page.waitForTimeout(250);const up1=await percent();
  await page.keyboard.press('ArrowUp');await page.waitForTimeout(250);const up2=await percent();
  await page.keyboard.press('ArrowDown');await page.waitForTimeout(250);const down=await percent();
  const near=(a,b)=>Math.abs(a-b)<1e-9;
  assert(near(up1,fine+1)&&near(up2,fine+2)&&near(down,fine+1),'keyboard steps: '+[fine,up1,up2,down].join(' '));
  assert.notEqual(await transform(),drawn);
  const spot=await field.boundingBox();
  await page.mouse.click(spot.x+spot.width-17,spot.y+spot.height*.32);await page.waitForTimeout(300);const click1=await percent();
  await page.mouse.click(spot.x+spot.width-17,spot.y+spot.height*.32);await page.waitForTimeout(300);const click2=await percent();
  await page.mouse.click(spot.x+spot.width-17,spot.y+spot.height*.68);await page.waitForTimeout(300);const click3=await percent();
  assert(near(click1,down+1)&&near(click2,down+2)&&near(click3,down+1),'arrow clicks: '+[down,click1,click2,click3].join(' '));
  // A typed value is kept to two decimals and becomes the new base of the steps.
  await field.fill('150.456');await field.press('Enter');await page.waitForTimeout(250);assert.equal(await percent(),150.46);
  await field.press('ArrowUp');await page.waitForTimeout(250);assert.equal(await percent(),151.46);
  checks.push('The Image zoom field shows two decimals and changes by 1 % for each key press or arrow click ('+fine+' → '+up1+' → '+up2+' → '+down+'; typed 150.456 is shown as 150.46).');
  // Zooming and panning the image is not held up by long tasks.
  await page.evaluate(()=>{window.longTasks=[];new PerformanceObserver(list=>{for(const entry of list.getEntries())window.longTasks.push(Math.round(entry.duration));}).observe({entryTypes:['longtask']});});
  await page.mouse.move(box.x+box.width/2,box.y+box.height/2);
  await page.keyboard.down('Control');
  for(let k=0;k<100;k++){await page.mouse.wheel(0,k%40<20?-40:40);await page.waitForTimeout(25);}
  await page.mouse.down({button:'right'});
  for(let k=0;k<100;k++){await page.mouse.move(box.x+box.width/2+50*Math.sin(k/12),box.y+box.height/2+25*Math.cos(k/15));await page.waitForTimeout(16);}
  await page.mouse.up({button:'right'});await page.keyboard.up('Control');
  const long=await page.evaluate(()=>window.longTasks);
  assert(long.every(duration=>duration<200),'long tasks while zooming and panning the image: '+long.join(', ')+' ms');
  checks.push('About four seconds of zooming and panning the image: '+(long.length?'longest task '+Math.max(...long)+' ms':'no long task')+'.');
  assert.deepEqual(errors,[]);
  fs.writeFileSync(path.join(out,'panel_header_image_zoom.json'),JSON.stringify({ok:true,checks},null,1));
  console.log(JSON.stringify({ok:true,checks,errors},null,2));
 }finally{await browser.close();}
})().catch(error=>{console.error(error.stack||error);process.exit(1);});
