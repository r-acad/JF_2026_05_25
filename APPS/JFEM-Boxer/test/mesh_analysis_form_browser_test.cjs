'use strict';
const fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
if(process.argv.length<4||process.argv.length>5)throw Error('Usage: node test/mesh_analysis_form_browser_test.cjs <schema.json> <evidence-directory> [playwright-module]');
const web=path.resolve(__dirname,'../web');
const schemaPath=path.resolve(process.argv[2]),output=path.resolve(process.argv[3]);
const {chromium}=require(process.argv[4]||process.env.WING_PLAYWRIGHT_MODULE||'playwright');
const payload=JSON.parse(fs.readFileSync(schemaPath,'utf8'));fs.mkdirSync(output,{recursive:true});
const checks=[],errors=[];
(async()=>{
 const launchOptions={headless:true};if(process.env.CHROME_PATH)launchOptions.executablePath=process.env.CHROME_PATH;
 const browser=await chromium.launch(launchOptions);
 const page=await browser.newPage({viewport:{width:1440,height:1100}});
 try{
  page.on('pageerror',error=>errors.push(error.stack));
  const html=fs.readFileSync(path.join(web,'index.html'),'utf8');
  await page.setContent(html.replace(/<script\b[^>]*>[\s\S]*?<\/script>/g,'').replace(/<link\b[^>]*>/g,''));
  for(const[,file]of html.matchAll(/<link\s+rel="stylesheet"\s+href="([^"]+)"/g))await page.addStyleTag({path:path.join(web,file)});
  // Match browser loading order: synchronous dependencies precede deferred modules.
  const scripts=[...html.matchAll(/<script\s+src="([^"]+)"([^>]*)>/g)].sort((a,b)=>a[2].includes('defer')-b[2].includes('defer'));
  for(const[,file]of scripts)if(file!=='app.js'){
   await page.addScriptTag({path:file.startsWith('shared/')?path.join(web,'../..',file.slice(7)):path.join(web,file)});
  }
  const app=fs.readFileSync(path.join(web,'app.js'),'utf8');await page.addScriptTag({content:app.slice(0,app.indexOf('(async function start()'))});
  await page.evaluate(payload=>{
   const keys=['mesh.elements_spar_height','mesh.elements_between_ribs','mesh.span_refinement','mesh.elements_between_stringers','mesh.aero_chord_points','leading_edge.enabled','leading_edge.chord_elements','output.solution','output.n_modes','output.buckling_max_factor'];
   state.schema=payload.schema.filter(spec=>keys.includes(spec.key));state.values=payload.values;
   document.getElementById('auto-mesh').checked=false;state.autoMeshEnabled=false;
   buildForm(state.schema,state.values);document.getElementById('splash').hidden=true;activateWorkspaceTab('mesh');
  },payload);
  const vertical=page.locator('[id="p-mesh.elements_spar_height"]');
  assert(await vertical.isVisible());assert.equal(await vertical.inputValue(),'3');
  assert.equal(await vertical.getAttribute('min'),'1');assert.equal(await vertical.getAttribute('step'),'1');
  assert.match(await page.locator('[id="row-mesh.elements_spar_height"] label').textContent(),/spars, ribs and leading edge/);
  const local=page.locator('#mesh-structural-fields [id="p-mesh.span_refinement"]');
  assert(await local.isVisible());assert.equal(await local.getAttribute('type'),'text');assert.equal(await local.inputValue(),'');
  await local.fill('1-2=4,3=8');
  assert.equal(await page.evaluate(()=>collectParams()['mesh.span_refinement']),'1-2=4,3=8');
  await page.locator('#lock-mesh').click();assert(await vertical.isDisabled());assert(await local.isDisabled());await page.locator('#lock-mesh').click();
  await local.fill('');assert.equal(await page.evaluate(()=>collectParams()['mesh.span_refinement']),'');
  checks.push('Local span overrides are text under Structural subdivisions, preserve ranges and separators, clear cleanly and respect the mesh lock.');
  await vertical.fill('6');assert.equal(await page.evaluate(()=>collectParams()['mesh.elements_spar_height']),6);
  await page.screenshot({path:path.join(output,'vertical-mesh-form.png')});
  checks.push('Actual schema exposes shared vertical count in Structural Mesh, preserves default 3, accepts 6 and respects the Mesh lock.');
  const leading=page.locator('#group-mesh [id="p-leading_edge.chord_elements"]');
  assert(await leading.isVisible());assert.equal(await leading.inputValue(),'8');
  assert.equal(await page.locator('[id="p-leading_edge.chord_elements"]').count(),1);
  assert.equal(await page.locator('#group-leading-edge [id="p-leading_edge.chord_elements"]').count(),0);
  assert.equal(await leading.getAttribute('min'),'2');assert.equal(await leading.getAttribute('max'),'100');
  assert.match(await leading.getAttribute('title'),/EACH leading-edge skin/);
  const aeroTitle=await page.locator('[id="p-mesh.aero_chord_points"]').getAttribute('title');
  assert.match(aeroTitle,/Cosine-spaced sample points/);assert.match(aeroTitle,/does not refine structural skins or change VLM loads/);
  const aeroHelp=page.locator('[id="row-mesh.aero_chord_points"] .help-icon');
  await aeroHelp.hover();assert.equal(await aeroHelp.getAttribute('title'),aeroTitle);
  await aeroHelp.click();assert(await page.locator('#help-dialog').isVisible());
  assert.equal(await page.locator('#help-content').textContent(),aeroTitle);
  await page.screenshot({path:path.join(output,'aero-chord-points-help.png')});await page.locator('#btn-close-help').click();
  await page.locator('#lock-mesh').click();assert(await leading.isDisabled());await page.locator('#lock-mesh').click();
  await leading.fill('13');assert.equal(await page.evaluate(()=>collectParams()['leading_edge.chord_elements']),13);
  assert.equal(await vertical.inputValue(),'6');await page.screenshot({path:path.join(output,'leading-edge-skin-mesh-form.png')});
  checks.push('Independent leading-edge skin count is visible in Structural Mesh, retains default 8 and its saved key, supports 2 to 100, respects Mesh lock and has a concrete tooltip distinct from Aero chord points/VLM.');
  await page.evaluate(()=>activateWorkspaceTab('analysis'));
  await page.locator('[id="p-output.solution"]').selectOption('105');
  const note=page.locator('#analysis-eigrl-note');assert(await note.isVisible());
  assert.equal(await note.locator('code').textContent(),'EIGRL | SID=1 | V1=1e-6 | V2=50 | ND=10');
  assert.match(await note.textContent(),/dimensionless buckling load factors, not frequencies in Hz/);
  assert.match(await note.textContent(),/1\.0000-650\.00000 separates as 1\.0000-6 \| 50\.00000/);
  await page.screenshot({path:path.join(output,'eigrl-default-buckling.png')});
  await page.locator('[id="p-output.n_modes"]').fill('7');await page.locator('[id="p-output.buckling_max_factor"]').fill('125.5');
  assert.equal(await note.locator('code').textContent(),'EIGRL | SID=1 | V1=1e-6 | V2=125.5 | ND=7');
  await page.locator('[id="p-output.solution"]').selectOption('103');
  assert.equal(await note.locator('code').textContent(),'EIGRL | SID=1 | V1=blank | V2=blank | ND=7 | NORM=MASS');
  assert(await page.locator('[id="row-output.buckling_max_factor"]').isHidden());
  await page.locator('[id="p-output.solution"]').selectOption('101');assert(await note.isHidden());
  checks.push('Generated Analysis shows the exact user example split into fields, tracks edited ND/V2, explains SOL105 factors and SOL103 blank bounds with MASS, and hides extraction guidance for SOL101.');
  await page.evaluate(()=>{
   const host=document.createElement('section');host.id='test-imported-analysis';document.getElementById('group-analysis').append(host);
   window.testDeck={name:'source.bdf',solution:'105',source:WingReferenceImport.source({kind:'reference',name:'source.bdf',text:'SOL 105\nCEND\nSPC=1\nSUBCASE 1\n LOAD=1\nSUBCASE 2\n METHOD=1\n STATSUB=1\nBEGIN BULK\nGRID,1,,0.,0.,0.\nGRID,2,,1.,0.,0.\nMAT1,1,7.+10,,.3,2700.\nPBAR,1,1,.01,1.-6,1.-6,2.-6\nCBAR,1,1,1,2,0.,1.,0.\nSPC1,1,123456,1\nFORCE,1,2,0,1.,-1.,0.,0.\nEIGRL,1,1.-6,100.,10\nENDDATA\n'})};
   window.testImported=WingImportedAnalysis.create({host,read:()=>testDeck,onChange:value=>{testDeck.source.analysis=value;}});testImported.refresh();
  });
  const imported=page.locator('#test-imported-analysis'),importNote=imported.locator('[data-eigen-note]');
  assert(await imported.isVisible());assert(await importNote.isHidden());
  await imported.locator('details:has([data-eigen-note]) > summary').click();assert(await importNote.isVisible());
  assert.match(await importNote.textContent(),/retains its METHOD and EIGRL\/EIGR cards/);assert(await imported.locator('[data-eigen]').isHidden());
  await imported.locator('[data-key="solution"]').selectOption('105');
  await imported.locator('[data-key="modes"]').fill('9');await imported.locator('[data-key="modes"]').blur();
  await imported.locator('[data-key="buckling_max_factor"]').fill('80');await imported.locator('[data-key="buckling_max_factor"]').blur();
  assert.match(await importNote.locator('code').textContent(),/V1=1e-6 \| V2=80 \| ND=9 \| NORM=MASS/);
  await imported.locator('[data-key="solution"]').selectOption('103');
  assert.match(await importNote.locator('code').textContent(),/V1=blank \| V2=blank \| ND=9/);
  assert(await imported.locator('[data-key="buckling_max_factor"]').isHidden());
  await imported.locator('[data-key="solution"]').selectOption('source');
  assert.match(await importNote.textContent(),/source limits and root counts/);
  await page.screenshot({path:path.join(output,'eigrl-imported-source.png')});
  checks.push('Imported Analysis explains preserved source METHOD/EIGRL values until override and displays live override fields with SOL-specific bounds.');
  assert.deepEqual(errors,[]);fs.writeFileSync(path.join(output,'mesh-analysis-browser-summary.json'),JSON.stringify({passed:true,checks,errors},null,2));console.log(checks.join('\n'));
 }catch(error){fs.writeFileSync(path.join(output,'mesh-analysis-browser-failure.json'),JSON.stringify({error:error.stack,checks,errors},null,2));await page.screenshot({path:path.join(output,'mesh-analysis-browser-failure.png')});throw error;}
 finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
