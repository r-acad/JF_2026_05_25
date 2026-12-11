'use strict';
// The command catalog is rebuilt in short steps and never while the user drags, wheels or types,
// so that it cannot interrupt the 3D view or a drawing.
//   node APPS/JFEM-Boxer/test/boxer_commands_background_scan_test.cjs
const assert=require('node:assert/strict'),path=require('node:path');
const {chromium}=require(process.env.WINGFEGEN_PLAYWRIGHT_MODULE||'playwright');
const source=path.join(__dirname,'../web/boxer_commands.js');

(async()=>{
  const browser=await chromium.launch({headless:true,...(process.env.CHROME_BIN?{executablePath:process.env.CHROME_BIN}:{})});
  const page=await browser.newPage();const errors=[];page.on('pageerror',error=>errors.push(error.message));const checks=[];
  try{
    // A form several times the size of a real Study, so that one whole pass is a long task.
    await page.setContent('<!doctype html><title>Catalog scan</title><body><main id="form"></main></body>');
    await page.evaluate(()=>{
      const form=document.getElementById('form');
      for(let g=0;g<200;g++){
        const set=document.createElement('fieldset');set.innerHTML='<legend>Group '+g+'</legend>';
        for(let k=0;k<40;k++)set.insertAdjacentHTML('beforeend','<div class="row"><label for="in-'+g+'-'+k+'">Value '+k+' <span class="unit">mm</span></label><input id="in-'+g+'-'+k+'" type="number" value="'+k+'"><button>Apply '+k+'</button></div>');
        form.append(set);
      }
      window.longTasks=[];new PerformanceObserver(list=>{for(const entry of list.getEntries())window.longTasks.push(Math.round(entry.duration));}).observe({entryTypes:['longtask']});
    });
    await page.addScriptTag({path:source});
    await page.evaluate(()=>{window.controller=WingBoxerCommands.create({connect:false,scanDelay:60});});
    const revision=()=>page.evaluate(()=>controller.catalog(false).revision);
    const counts=()=>page.evaluate(()=>{const value=controller.catalog(false);return[value.action_count,value.input_count];});
    assert.deepEqual(await counts(),[8000,8000]);
    const first=await revision();

    // 1. A change made while a pointer is down is not scanned until the pointer is released.
    await page.evaluate(()=>{
      document.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true}));
      document.getElementById('form').insertAdjacentHTML('beforeend','<button id="added">Added while dragging</button>');
    });
    await page.waitForTimeout(700);
    assert.equal(await revision(),first);
    await page.evaluate(()=>{window.longTasks.length=0;document.dispatchEvent(new PointerEvent('pointerup',{bubbles:true}));});
    await page.waitForFunction(value=>controller.catalog(false).revision>value,first,{timeout:20000});
    assert.deepEqual(await counts(),[8001,8000]);
    const background=await page.evaluate(()=>window.longTasks.slice());
    checks.push('A change made during a drag is catalogued only after the pointer is released.');

    // 2. The background pass is cut into short steps; the same rebuild in one go is far longer.
    const whole=await page.evaluate(async()=>{
      document.getElementById('form').insertAdjacentHTML('beforeend','<button id="again">Added again</button>');
      await new Promise(resolve=>setTimeout(resolve,0));          // the page change is noticed after the current task
      const began=performance.now();const found=controller.listActions('Added again',5).length;return{ms:performance.now()-began,found};
    });
    assert.equal(whole.found,1);
    if(whole.ms>=60)assert.deepEqual(background,[],'the background pass ran as long tasks of '+background.join(', ')+' ms while the whole pass takes '+Math.round(whole.ms)+' ms');
    checks.push('The background pass leaves no long task ('+(whole.ms>=60?'the same pass in one go takes '+Math.round(whole.ms)+' ms':'this machine rebuilds the catalog in '+Math.round(whole.ms)+' ms, too short to tell')+').');

    // 3. Wheeling and typing postpone it as well; a command that needs the catalog gets it at once.
    const before=await revision();
    await page.evaluate(()=>{document.dispatchEvent(new WheelEvent('wheel',{bubbles:true}));document.getElementById('again').remove();});
    for(let k=0;k<8;k++){await page.evaluate(k=>document.dispatchEvent(new (k%2?WheelEvent:KeyboardEvent)(k%2?'wheel':'keydown',{bubbles:true})),k);await page.waitForTimeout(100);}
    assert.equal(await revision(),before);
    assert.equal(await page.evaluate(()=>controller.listActions('Added again',5).length),0);
    assert(await revision()>before);
    checks.push('Wheel and key input postpone the background pass; listing actions rebuilds the catalog immediately.');

    // 4. Step by step or in one go, the catalog is the same.
    const same=await page.evaluate(async()=>{
      const strip=value=>JSON.stringify([value.actions,value.inputs]);
      document.getElementById('form').insertAdjacentHTML('beforeend','<div class="row"><label>Last value<input id="last" type="number" value="7"></label></div>');
      const start=controller.catalog(false).revision;
      await new Promise(resolve=>{const wait=()=>controller.catalog(false).revision>start?resolve():setTimeout(wait,30);wait();});
      const stepped=strip(controller.catalog(false));
      document.getElementById('last').title='changed';document.getElementById('last').removeAttribute('title');
      return stepped===strip(controller.catalog(true))&&stepped.includes('Last value');
    });
    assert.equal(same,true);
    checks.push('The catalog built in steps equals the one built in one go.');
    assert.deepEqual(errors,[]);
    console.log(JSON.stringify({ok:true,checks,errors},null,2));
  }finally{await browser.close();}
})().catch(error=>{console.error(error.stack||error);process.exit(1);});
