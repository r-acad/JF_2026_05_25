'use strict';
// node test/imported_pressure_browser_test.cjs (Julia, Playwright and Chromium).
// WING_PLAYWRIGHT_MODULE, JULIA and CHROME_PATH optionally select local installations.
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path');
const {execFileSync}=require('node:child_process'),{chromium}=require(process.env.WING_PLAYWRIGHT_MODULE||'playwright');
const os=require('node:os');
const app=path.resolve(__dirname,'..'),web=path.join(app,'web');

// Exercise the actual parser and import-only load resolver. No solver or HTTP server.
function fixtures(out){
  const jl=String.raw`const IMPORT_REPO = abspath("../..")
include("src/reference_import_native_runtime.jl")
include("src/reference_import_runtime.jl")
const W = WingFEGen
const N = ImportNative
const R = N.ReferenceParser
params = W.default_params()
out = ARGS[1]
write(joinpath(out,"schema.json"), W.JSON.json(W.schema_payload(params,"")))
deck = """
SOL 101
CEND
SUBCASE 10
  LOAD = 110
SUBCASE 20
  LOAD = 120
SUBCASE 30
  LOAD = 130
SUBCASE 40
  LOAD = 140
BEGIN BULK
GRID,1,,0.,0.,0.
GRID,2,,1.,0.,0.
GRID,3,,1.,1.,0.
GRID,4,,0.,1.,0.
GRID,5,,2.,0.,0.
CQUAD4,51,1,1,2,3,4
CTRIA3,52,1,2,5,3
MAT1,1,7.0E10,,0.3,2700.
PSHELL,1,1,0.01
PLOAD4,110,51,1.,2.,-4.,-7.
PLOAD2,120,5.,51
PLOAD,120,-3.,2,5,3
FORCE,130,3,0,20.,0.,0.,-1.
PLOAD2,140,5.,51
PLOAD,140,-3.,2,5,3
FORCE,140,3,0,4.,1.,0.,0.
MOMENT,140,4,0,6.,0.,-1.,0.
ENDDATA
"""
function export_case(text,name)
    source = W.imported_source(Dict("name"=>name*".bdf","text"=>text))
    cc,bulk = R.read_bulk_and_case(R.convert_mystran_to_reference(readlines(IOBuffer(source["flattened"]))))
    cards = R.process_cards(bulk)
    model = N.build_model(cards,cc)
    N.resolve_nested_coords!(model)
    N.transform_geometry!(model)
    m = W.imported_model(model,source,params;cards)
    W.imported_prepare_loads!(N,m)
    data = W.imported_mesh_payload(m)
    data["model_source"] = source
    write(joinpath(out,name*".msgpack"),W.MsgPack.pack(data))
end
export_case(join(("GRID,"*string(i)*",,"*string(i)*".,0.,0." for i in 1:4100),"\n")*
            "\nFORCE,30,1,0,9.,0.,1.,0.\n","grid_loads")
export_case(deck,"cases")
export_case(replace(deck,"PLOAD4,110,51,1.,2.,-4.,-7."=>"PLOAD2,110,7.,51\nPLOAD2,110,-7.,51"),"balanced")
export_case(replace(deck,"1.,2.,-4.,-7."=>"-1.,1.,1.,-1."),"couple")
export_case("BEGIN BULK\n"*last(split(deck,"BEGIN BULK\n")),"punch")
export_case(replace(deck,r"(?m)^(PLOAD.*)$"=>""),"unloaded")`;
  execFileSync(process.env.JULIA||'julia',['--project=../..','--startup-file=no','--compile=min','-O0','--threads=1','-',out],
    {cwd:app,input:jl,windowsHide:true});
}

async function setup(page,out) {
  const script=fs.readFileSync(path.join(web,'app.js'),'utf8'),cut=script.indexOf('(async function start()');
  assert(cut>0);
  await page.route('http://127.0.0.1:43983/**',route=>{
    const file=new URL(route.request().url()).pathname.slice(1);
    if(file==='app.js')return route.fulfill({contentType:'text/javascript',body:script.slice(0,cut)});
    if(file.startsWith('api/'))throw Error('Display must not call '+file);
    return route.fulfill({path:file==='shared/jfem_graphics.js'?path.join(app,'../jfem_graphics.js'):path.join(web,file)});
  });
  await page.goto('http://127.0.0.1:43983/index.html');
  await page.evaluate(schema=>{
    initScene();state.engine.stopRenderLoop();state.schema=schema.schema;state.defaults=schema.values;
    state.autoMeshEnabled=false;document.getElementById('auto-mesh').checked=false;
    window.loadFixture=bytes=>{
      state.data=MessagePack.decode(Uint8Array.from(bytes));state.values=state.data.model_params;
      state.importedDeck={...state.data.imported_deck,source:state.data.model_source};
      buildForm(state.schema,state.values);buildModel(state.data);state.modelSignature=formSignature();
      setModelDirty(false);setBusy(false);activateWorkspaceTab('ploads');
    };
    document.getElementById('splash').hidden=true;WingActivity.end(WingActivity.startup);WingActivity.startup=null;
  },JSON.parse(fs.readFileSync(path.join(out,'schema.json'),'utf8')));
  return name=>page.evaluate(bytes=>loadFixture(bytes),[...fs.readFileSync(path.join(out,name+'.msgpack'))]);
}

// Read actual line buffers. Convert scene YZX to deck XYZ before checking planes.
function sections(page){
  return page.evaluate(()=>{
    state.scene.render();
    const {meshes=[],count=0}=state.pressureDisplay.sections()||{};
    const paths={count,trace:[],diagram:[],planes:[],ordinates:[]};
    for(const mesh of meshes) {
      if(!mesh.isEnabled() || !mesh.isVisible)continue;
      const {kind,pressures}=mesh.metadata,v=mesh.getVerticesData('position');
      const colors=pressures && mesh.getVerticesData('color');
      for(let i=0,j=0;i<v.length;i+=3,j+=4){
        paths[kind].push({x:v[i+2],y:v[i],z:v[i+1],p:pressures?.[i/3],color:colors&&[...colors.slice(j,j+3)]});
      }
    }
    return paths;
  });
}

async function setCut(page,fields){
  for(const [key,value] of Object.entries(fields)){
    const input=page.locator('#pload-cut-'+key);
    await input.fill(String(value));
    await input.dispatchEvent('change');
  }
}

async function checkSections(page){
  const show=page.locator('#show-pload-cuts'),diagram=page.locator('#show-pload-cut-diagram'),planes=page.locator('#show-pload-cut-planes');
  if(!await show.isVisible())await page.locator('#pload-cuts summary').click();
  assert(!await show.isChecked() && await diagram.isChecked() && !await planes.isChecked());
  const defaults={nx:0,ny:1,nz:0,x:0,y:0,z:0,count:1,step:1,scale:1};
  const checkDefaults=async()=>{
    for(const [key,value] of Object.entries(defaults)){
      assert.equal(await page.locator('#pload-cut-'+key).evaluate(input=>input.valueAsNumber),value,key);
    }
    assert(await diagram.isChecked() && !await planes.isChecked());
  };
  await checkDefaults();
  assert.equal((await sections(page)).trace.length,0);
  await show.check();
  const edge=await sections(page);
  assert.equal(edge.count,1);
  assert(edge.trace.length>=2 && edge.trace.every(v=>v.y===0 && v.z===0));
  assert.equal(edge.planes.length,0);
  await setCut(page,{ny:0});
  assert.equal((await sections(page)).trace.length,0);
  assert.match(await page.locator('#pload-cut-status').innerText(),/normal/i);

  // The actual PLOAD4 interpolates from 1 to -7 and 2 to -4 along the two Y edges.
  await setCut(page,{ny:1,y:.125,count:4,step:.25});
  const cuts=await sections(page);
  assert.equal(cuts.count,4);
  const approx=(a,b)=>Math.abs(a-b)<1e-5;
  for(const y of [.125,.375,.625,.875])for(const x of [0,1]){
    const p=x ? 2-6*y : 1-8*y;
    const atEdge=v=>approx(v.y,y)&&approx(v.x,x)&&approx(v.p,p);
    assert(cuts.trace.some(v=>atEdge(v)&&approx(v.z,0)), 'Trace endpoint '+[x,y,p]);
    assert(cuts.diagram.some(v=>atEdge(v)&&(p===0 ? approx(v.z,0) : v.z*p>0)), 'Signed pressure endpoint '+[x,y,p]);
  }
  await setCut(page,{scale:2});
  const peak=paths=>Math.max(...paths.diagram.map(v=>Math.abs(v.z)));
  assert(approx(peak(await sections(page)),2*peak(cuts)));
  await planes.check();
  const framed=await sections(page);
  assert(framed.planes.length>0);
  await page.locator('#view-fe').click();
  assert(await page.evaluate(()=>!!state.temporaryHide.fe));
  assert.deepEqual(await sections(page),framed);
  await page.locator('#view-fe').click();
  await diagram.uncheck();
  const lines=await sections(page);
  assert.deepEqual(lines.trace,framed.trace);
  assert.equal(lines.diagram.length+lines.ordinates.length,0);
  await diagram.check();
  await planes.uncheck();
  await setCut(page,{y:2,count:1});
  const missed=await sections(page);
  assert.equal(missed.count+missed.trace.length+missed.diagram.length,0);
  assert((await page.locator('#pload-cut-status').innerText()).trim());

  // A sloping cut tests the pressure offset projected into the section plane.
  await setCut(page,{nx:1,nz:1,x:.8,y:0});
  const inclined=await sections(page);
  assert(inclined.diagram.length>0 && inclined.diagram.some(v=>Math.abs(v.z)>.001));
  assert([...inclined.trace,...inclined.diagram].every(v=>approx(v.x+v.y+v.z,.8)));
  await show.uncheck();
  const off=await sections(page);
  assert.equal(off.trace.length+off.diagram.length+off.ordinates.length+off.planes.length,0);
  await page.locator('#pload-cut-reset').click();
  await checkDefaults();
  await show.check();
  await setCut(page,{ny:2,y:.875,count:4,step:-.25});
  const reversed=await sections(page);
  assert.equal(reversed.count,4);
  assert.deepEqual(new Set(reversed.trace.map(v=>v.y)),new Set(cuts.trace.map(v=>v.y)));
}

(async()=>{
  const out=fs.mkdtempSync(path.join(os.tmpdir(),'boxer-pressure-'));
  let browser;
  try {
    fixtures(out);
    browser=await chromium.launch({headless:true,...(process.env.CHROME_PATH?{executablePath:process.env.CHROME_PATH}:{}),args:['--use-angle=swiftshader','--enable-unsafe-swiftshader']});
    const page=await browser.newPage({viewport:{width:1450,height:940}});
    const errors=[];
    page.on('pageerror',e=>{errors.push(e.stack);console.error(e.stack);});
    const load=await setup(page,out);
    const vectors=page.locator('#show-pload-vectors'),contour=page.locator('#show-pload-contour');
    const showCuts=page.locator('#show-pload-cuts');
    const scale=page.locator('#pload-vector-scale'),cases=page.locator('#pload-case-select'),sets=page.locator('#pload-set-select');
    const generalCases=page.locator('#load-case-select');
    const forces=page.locator('#show-pload-forces'),resultant=page.locator('#show-pload-resultant'),moment=page.locator('#show-pload-moment');
    const couples=page.locator('#show-pload-couples'),coupleValues=page.locator('#show-pload-couple-values');
    const enterReference=async (x,y,z)=>{
      for(const [axis,value] of Object.entries({x,y,z})){
        const field=page.locator('#pload-ref-'+axis);
        await field.fill(String(value));
        await field.dispatchEvent('change');
      }
    };
    const goToPloads=async()=>{
      await page.locator('#tab-utilsmenu').click();
      await page.locator('#tab-ploads').click();
      assert(await page.locator('#panel-ploads').isVisible());
    };
    const closeVector=(actual,expected)=>{
      assert.equal(actual.length,expected.length);
      expected.forEach((v,i)=>assert(Math.abs(actual[i]-v)<1e-8,JSON.stringify({actual,expected})));
    };
    const tableRows=id=>page.locator('#'+id+' tbody tr').evaluateAll(rows=>
      rows.map(row=>Array.from(row.cells,cell=>cell.innerText.trim())));
    const arrowGeometry=layer=>page.evaluate(layer=>state.layers.get(layer).meshes
      .filter(m=>m.isEnabled()).map(m=>Array.from(m.getVerticesData('position'))),layer);
    const capture=()=>page.evaluate(()=>{
      state.scene.render();
      const meshes=name=>state.layers.get(name)?.meshes.filter(m=>m.isEnabled())||[];
      const arrows=meshes('PLOAD_VECTORS').flatMap(m=>m.metadata.glyphs.map(g=>{
        const positions=m.getVerticesData('position'),i=g.first_vertex*3;
        return {p:g.pressure,eid:g.eid,start:[...positions.slice(i,i+3)],dy:positions[i+4]-positions[i+1]};
      }));
      const corners=meshes('PLOAD_CONTOUR').flatMap(m=>{
        const colors=m.getVerticesData('color'),positions=m.getVerticesData('position');
        return Array.from(m.metadata.pressures,(p,i)=>({p,node:m.metadata.nodes[i],y:positions[3*i+1],color:[...colors.slice(i*4,i*4+3)]}));
      });
      const {force,moment,reference,elements=[]}=state.pressureDisplay.summary()||{};
      const labels=state.pressureDisplay.labels(currentPositions()).filter(l=>l.quantity!=="reference").map(({text,quantity})=>({text,quantity}));
      state.annotations.render(true);
      const visibleLabels=state.annotations.stats.ploadValuesShown||[];
      const drawn=['PLOAD_FORCES','PLOAD_COUPLES','PLOAD_RESULTANT','PLOAD_MOMENT'].filter(name=>meshes(name).some(m=>m.getTotalVertices()>0));
      return {arrows,corners,force,moment,reference,elements:elements.map(e=>({eid:e.eid,force:e.force})),
        labels,visibleLabels,drawn,legend:document.getElementById('viewport-legends').innerText,status:document.getElementById('pload-status').innerText};
    });

    await load('cases');
    await page.locator('#tab-utilsmenu').click();
    await page.locator('#tab-feedit').click();
    assert(await page.locator('#panel-feedit').isVisible());
    await page.evaluate(()=>activateWorkspaceTab('displayloads'));
    assert(await generalCases.isVisible());
    assert.equal(await page.locator('#panel-displayloads #show-pload-vectors').count(),0);
    await page.locator('#panel-displayloads [data-workspace-target="ploads"]').click();
    assert(await page.locator('#panel-ploads').isVisible());
    assert.match(await page.locator('#tab-ploads').innerText(),/Global Loads/i);
    assert(await vectors.isVisible() && await contour.isVisible() && await sets.isVisible());
    assert.equal(await sets.inputValue(),"case");
    assert(!await vectors.isChecked() && !await contour.isChecked());
    const source=await page.evaluate(()=>JSON.stringify(state.data.load_cases));
    await checkSections(page);

    // Case 10 has a nonuniform PLOAD4 even when equivalent nodal loads are unavailable.
    await vectors.check();
    const arrowsOnly=await capture();
    assert.equal(arrowsOnly.corners.length,0);
    assert.equal(arrowsOnly.arrows.length,1);
    const arrow=arrowsOnly.arrows[0];
    assert.equal(arrow.eid,51);
    assert.equal(arrow.p,-2);
    assert.deepEqual(arrow.start,[.5,0,.5]);
    assert(arrow.dy<0,'Negative mean pressure points down in this grid order');
    await contour.check();
    const both=await capture();
    assert.deepEqual(both.arrows,arrowsOnly.arrows);
    // Integrate p(x,y) = 1 + x - 8y + 2xy over the unit square.
    closeVector(both.force,[0,0,-2]);
    closeVector(both.moment,[-19/12,5/6,0]);
    assert.deepEqual(both.corners.map(c=>c.p),[1,2,-4,-7]);
    assert.equal(new Set(both.corners.map(c=>c.color.join(','))).size,4);
    assert.match(both.legend,/PLOAD/);
    assert.match(both.status,/-7.*2/);
    const offset=page.locator('#pload-offset'),colors=page.locator('#show-global-line-colors');
    const lineColors=layer=>page.evaluate(layer=>Array.from(state.layers.get(layer).meshes[0].getVerticesData("color")||[]),layer);
    await colors.check();
    assert.equal((await arrowGeometry('PLOAD_VECTORS'))[0].length,6);
    const pressureColor=await lineColors('PLOAD_VECTORS');
    assert.equal(pressureColor.length,8);
    closeVector(pressureColor.slice(0,3),await page.evaluate(()=>fieldColor(-2,-7,2,"pload").map(Math.fround)));
    await offset.fill('1');
    const adjusted=await capture();
    assert.deepEqual(adjusted.corners.map(c=>c.p),[0,1,-5,-8]);
    closeVector(adjusted.force,[0,0,-3]);
    closeVector(adjusted.moment,[-25/12,4/3,0]);
    await page.locator('#pload-offset-reset').click();
    await sets.selectOption('all');
    const combined=await capture();
    closeVector(combined.force,[4,0,-15]);
    assert.equal(combined.arrows.length,2);
    assert.deepEqual(combined.corners.filter(c=>c.p>0).map(c=>c.p),[11,12,6,3]);
    await offset.fill('2');
    closeVector((await capture()).force,[4,0,-18]);
    await forces.check();await couples.check();
    const breakdownPanel=page.locator('#global-breakdown');
    await breakdownPanel.locator('summary').click();
    await page.locator('#global-by-type').getByText('Pressure offset',{exact:true}).waitFor();
    const offsetRow=(await tableRows('global-by-type')).find(([name])=>name==='Pressure offset');
    assert.equal(Number(offsetRow[3]),-3);
    await breakdownPanel.locator('summary').click();
    assert.equal((await lineColors('PLOAD_FORCES')).length,32);
    assert.equal((await lineColors('PLOAD_COUPLES')).length,8);
    assert.match((await capture()).legend,/Force magnitude/i);
    assert.match((await capture()).legend,/Moment magnitude/i);
    const originalColors=await lineColors('PLOAD_FORCES');
    await page.evaluate(()=>WingLegends.setPalette("pload","viridis"));
    assert.notDeepEqual(await lineColors('PLOAD_FORCES'),originalColors);
    await page.evaluate(()=>WingLegends.setPalette("pload","signed"));
    await forces.uncheck();await couples.uncheck();await colors.uncheck();
    await offset.fill('0');
    await sets.selectOption("130");
    closeVector((await capture()).force,[0,0,-20]);
    await sets.selectOption("case");
    closeVector((await capture()).force,both.force);
    assert.equal(await page.evaluate(()=>JSON.stringify(state.data.load_cases)),source);
    await scale.fill('2');
    assert(Math.abs((await capture()).arrows[0].dy/arrow.dy-2)<1e-5);
    await vectors.uncheck();
    const colorsOnly=await capture();
    assert.deepEqual(colorsOnly.corners,both.corners);
    assert.equal(colorsOnly.arrows.length,0);
    await vectors.check();

    // A unit display scale and a prescribed rigid shift exercise the real deformation path.
    await page.evaluate(()=>{
      const disp=new Float32Array(state.baseline.length);
      for(let i=2;i<disp.length;i+=3)disp[i]=.25;
      state.results={matches:true,analysis:'SOL101',static:{disp,maxDisp:.25},modes:[],contours:[]};
      state.realScale=true;state.activeMode=-1;document.getElementById('animate').checked=false;
      applyDeformation();
    });
    const moved=await capture();
    const displaced=await sections(page);
    assert.equal(displaced.count,4);
    assert(displaced.trace.length>0 && displaced.trace.every(v=>Math.abs(v.z-.25)<1e-5));
    assert.equal(moved.arrows[0].start[1],.25);
    assert(moved.corners.every(c=>c.y===.25));
    assert.deepEqual(moved.corners.map(c=>c.p),both.corners.map(c=>c.p));
    closeVector(moved.force,both.force);
    closeVector(moved.moment,both.moment);
    await page.evaluate(()=>{state.results=null;state.realScale=false;restoreBaseline();});

    // PLOAD2 and a grid-defined triangular PLOAD share an edge. Keep the jump.
    await cases.selectOption('20');
    assert.equal(await generalCases.inputValue(),'20');
    const mixed=await capture();
    const mixedCuts=await sections(page);
    assert.equal(mixedCuts.count,4);
    assert.deepEqual(new Set(mixedCuts.trace.map(v=>v.p)),new Set([-3,5]));
    assert.equal(mixed.arrows.length,2);
    assert(mixed.arrows.some(a=>a.p===5&&a.dy>0) && mixed.arrows.some(a=>a.p===-3&&a.dy<0));
    const shared=mixed.corners.filter(c=>c.node===1);
    assert.deepEqual(shared.map(c=>c.p).sort((a,b)=>a-b),[-3,5]);
    assert.notDeepEqual(shared[0].color,shared[1].color);
    for(const vertex of [...mixedCuts.trace,...mixedCuts.diagram]){
      assert.deepEqual(vertex.color,shared.find(c=>c.p===vertex.p).color);
    }
    await contour.uncheck();
    assert.match((await capture()).legend,/PLOAD/);
    await showCuts.uncheck();
    assert.doesNotMatch((await capture()).legend,/PLOAD/);
    assert.equal((await capture()).arrows.length,2);
    await contour.check();

    // The quad pressure acts over unit area, the triangle over half that.
    // M = sum(r x F) for (0.5,0.5,0) and (4/3,1/3,0) in BASIC axes.
    closeVector(mixed.force,[0,0,3.5]);
    closeVector(mixed.moment,[2,-.5,0]);
    closeVector(mixed.reference,[0,0,0]);
    assert.equal(mixed.elements.length,2);
    closeVector(mixed.elements.find(e=>e.eid===51).force,[0,0,5]);
    closeVector(mixed.elements.find(e=>e.eid===52).force,[0,0,-1.5]);
    const totals=await tableRows('pload-summary');
    assert.deepEqual(totals.slice(0,3).map(row=>row[0]),['X','Y','Z']);
    closeVector(totals.slice(0,3).map(row=>Number(row[1])),mixed.force);
    closeVector(totals.slice(0,3).map(row=>Number(row[2])),mixed.moment);
    await page.locator('#pload-element-details summary').click();
    assert.equal((await tableRows('pload-elements')).length,2);
    await page.locator('#pload-element-filter').fill('52');
    const filtered=await tableRows('pload-elements');
    assert.equal(filtered.length,1);
    closeVector(filtered[0].map(Number),[52,0,0,-1.5,1.5]);
    closeVector((await capture()).force,mixed.force);
    await page.locator('#pload-element-filter').fill('');
    await page.locator('#pload-element-details summary').click();
    await vectors.uncheck();
    await contour.uncheck();
    const valueOptions=[
      ['pressure','#show-pload-values',[[5],[-3]]],
      ['force','#show-pload-force-values',[[51,0,0,5],[52,0,0,-1.5]]],
      ['resultant','#show-pload-resultant-values',[[0,0,3.5]]],
      ['moment','#show-pload-moment-values',[[2,-.5,0]]]
    ];
    for (const [quantity,selector,expected] of valueOptions) {
      const toggle=page.locator(selector);
      await toggle.check();
      const labelsOnly=await capture();
      assert.equal(labelsOnly.arrows.length+labelsOnly.drawn.length,0);
      assert.deepEqual([...new Set(labelsOnly.labels.map(l=>l.quantity))],[quantity]);
      const numbers=labelsOnly.labels.map(l=>l.text.match(/-?\d+(?:\.\d+)?/g).map(Number));
      assert.deepEqual(numbers.sort(),expected.slice().sort(),quantity+' annotation values');
      assert(labelsOnly.labels.some(l=>labelsOnly.visibleLabels.includes(l.text)),quantity+' annotation drawn');
      await toggle.uncheck();
    }
    const arrowOptions=[
      [forces,'PLOAD_FORCES','#pload-force-scale'],[resultant,'PLOAD_RESULTANT','#pload-resultant-scale'],
      [moment,'PLOAD_MOMENT','#pload-moment-scale']
    ];
    for (const [control,layer,multiplier] of arrowOptions) {
      await control.check();
      const only=await capture();
      assert.deepEqual(only.drawn,[layer]);
      assert.equal(only.arrows.length+only.labels.length,0);
      const original=await arrowGeometry(layer);
      await page.locator(multiplier).fill('1.7');
      assert.notDeepEqual(await arrowGeometry(layer),original);
      await control.uncheck();
    }
    await forces.check();await resultant.check();await moment.check();
    await vectors.check();await contour.check();
    await enterReference(1,1,0);
    const shifted=await capture();
    closeVector(shifted.reference,[1,1,0]);
    closeVector(shifted.force,mixed.force);
    closeVector(shifted.moment,[-1.5,3,0]);
    closeVector((await tableRows('pload-summary')).slice(0,3).map(row=>Number(row[2])),shifted.moment);
    assert.equal(shifted.arrows.length,2);
    assert.equal(shifted.drawn.length,3);
    const [sumLine]=await arrowGeometry('PLOAD_RESULTANT');
    const [momentLine]=await arrowGeometry('PLOAD_MOMENT');
    closeVector(sumLine.slice(0,3),[1,0,1]); // scene coordinates are Y, Z, X
    closeVector(momentLine.slice(0,3),[1,0,1]);
    assert(sumLine[4]>0 && momentLine[3]>1 && momentLine[5]<1);
    const [elementLines]=await arrowGeometry('PLOAD_FORCES');
    assert.equal(elementLines.length,12);
    assert(elementLines[4]>0 && elementLines[10]<0);
    assert(Math.abs(elementLines[10]/elementLines[4]+.3)<1e-6);
    await page.evaluate(()=>toggleEntityFamily('fe'));
    const hidden=await capture();
    assert.deepEqual(hidden.drawn,shifted.drawn);
    assert.deepEqual(hidden.arrows,shifted.arrows);
    assert.deepEqual(hidden.corners,shifted.corners);
    closeVector(hidden.moment,shifted.moment);
    await page.evaluate(()=>toggleEntityFamily('fe'));
    // Both totals start at the shifted reference, permuted from XYZ to scene YZX.
    const [[fy,fz,fx,fy2,fz2,fx2]]=await arrowGeometry('PLOAD_RESULTANT');
    const [[my,mz,mx,my2,mz2,mx2]]=await arrowGeometry('PLOAD_MOMENT');
    closeVector([fx,fy,fz],[1,1,0]);
    closeVector([mx,my,mz],[1,1,0]);
    assert(fz2>fz && fy2===fy && fx2===fx);
    assert(mx2<mx && my2>my && mz2===mz);
    assert(Math.abs((my2-my)/(mx2-mx)+2)<1e-5,'Moment arrow follows the global moment vector');
    await page.locator('#pload-reset-reference').click();
    closeVector((await capture()).moment,mixed.moment);
    await showCuts.check();
    await page.evaluate(()=>activateWorkspaceTab('displayloads'));
    await generalCases.selectOption('30'); // FORCE only
    assert.equal(await cases.inputValue(),'30');
    await goToPloads();
    assert(await vectors.isDisabled() && await contour.isDisabled());
    const point=await capture();
    assert.equal((await sections(page)).trace.length,0);
    assert.equal(point.arrows.length+point.corners.length,0);
    assert.doesNotMatch(point.legend,/PLOAD/);
    closeVector(point.force,[0,0,-20]);
    closeVector(point.moment,[-20,20,0]);
    assert.deepEqual(point.drawn,['PLOAD_FORCES','PLOAD_RESULTANT','PLOAD_MOMENT']);
    const [grid]=await arrowGeometry('PLOAD_FORCES');
    closeVector(grid.slice(0,3),[1,0,1]);
    assert(grid[4]<0);
    assert.equal(await page.evaluate(()=>JSON.stringify(state.data.load_cases)),source);

    // Mix two pressure cards with a FORCE at GRID 3 and a MOMENT at GRID 4.
    // The equivalent nodal loads also contain the pressures. Count each load once.
    await cases.selectOption('40');
    const radio=type=>page.locator('#global-load-types input[name="global-load-family"][value="'+type+'"]');
    assert(await radio('ALL').isChecked());
    await showCuts.uncheck();
    await couples.check();
    await coupleValues.check();
    await page.locator('#show-pload-force-values').check();
    const allLoads=await capture();
    closeVector(allLoads.force,[4,0,3.5]);
    closeVector(allLoads.moment,[2,-6.5,-4]);
    assert.deepEqual(allLoads.drawn,['PLOAD_FORCES','PLOAD_COUPLES','PLOAD_RESULTANT','PLOAD_MOMENT']);
    assert(allLoads.labels.some(l=>l.quantity==='force'&&l.text.includes('G3')&&l.text.includes('(4, 0, 0)')));
    assert(allLoads.labels.some(l=>l.quantity==='couple'&&l.text.includes('G4')&&l.text.includes('(0, -6, 0)')));
    await page.locator('#global-breakdown summary').click();
    await page.locator('#global-by-type tbody tr').first().waitFor();
    const detail=await tableRows('global-by-type');
    assert.equal(detail.length,4);
    const byType=Object.fromEntries(detail.map(([name,...rest])=>[name,rest.map(Number)]));
    closeVector(byType.PLOAD,[0,0,-1.5,-.5,2,0]);
    closeVector(byType.PLOAD2,[0,0,5,2.5,-2.5,0]);
    closeVector(byType.FORCE,[4,0,0,0,0,-4]);
    closeVector(byType.MOMENT,[0,0,0,0,-6,0]);
    await page.locator('#global-breakdown summary').click();

    for(const type of ['PRESSURE','PLOAD','PLOAD2','FORCE','MOMENT']){
      await radio(type).check();
      const selected=await capture();
      closeVector([...selected.force,...selected.moment],type==='PRESSURE'?[0,0,3.5,2,-.5,0]:byType[type]);
      assert.equal(selected.arrows.length,type==='PRESSURE'?2:type.startsWith('PLOAD')?1:0);
      if(type==='FORCE'){
        assert.deepEqual(selected.drawn,['PLOAD_FORCES','PLOAD_RESULTANT','PLOAD_MOMENT']);
        const [shaft]=await arrowGeometry('PLOAD_FORCES');
        closeVector(shaft.slice(0,3),[1,0,1]);
        assert(shaft[3]===1 && shaft[4]===0 && shaft[5]>1);
      }
    }
    const gridMoment=await capture();
    assert.deepEqual(gridMoment.drawn,['PLOAD_COUPLES','PLOAD_MOMENT']);
    const [coupleShaft]=await arrowGeometry('PLOAD_COUPLES');
    closeVector(coupleShaft.slice(0,3),[1,0,0]);
    assert(coupleShaft[3]<1 && coupleShaft[4]===0 && coupleShaft[5]===0);
    await page.locator('#pload-couple-scale').fill('2');
    const [longer]=await arrowGeometry('PLOAD_COUPLES');
    assert(Math.abs((longer[3]-1)/(coupleShaft[3]-1)-2)<1e-5);
    await couples.uncheck();
    const textMoment=await capture();
    assert(!textMoment.drawn.includes('PLOAD_COUPLES'));
    assert(textMoment.visibleLabels.some(label=>label.includes('G4')));
    await couples.check();
    await radio('ALL').check();

    // Components are independent of total arrows and share their scale. Read
    // the actual GPU input in FE coordinates, with exactly one segment per vector.
    const component=(axis,choice)=>page.locator('#global-vector-'+axis+'-'+choice);
    const componentLabels=page.locator('#show-global-component-values');
    const componentMeshes=()=>page.evaluate(()=>{
      const entries=state.scene.meshes.filter(m=>/^GLOBAL_(FORCE|MOMENT)_[XYZ]$/.test(m.name));
      const out={};
      for (const mesh of entries) {
        if(out[mesh.name])throw new Error('Duplicate component '+mesh.name);
        const [y,z,x,ty,tz,tx]=mesh.getVerticesData('position');
        out[mesh.name]={origin:[x,y,z],vector:[tx-x,ty-y,tz-z],vertices:mesh.getTotalVertices()};
      }
      return out;
    });
    assert.deepEqual(await componentMeshes(),{});
    const [[, , ,sumY,sumZ,sumX]]=await arrowGeometry('PLOAD_RESULTANT');
    const [[, , ,torqueY,torqueZ,torqueX]]=await arrowGeometry('PLOAD_MOMENT');
    await resultant.uncheck();await moment.uncheck();
    await component('x','force').check();
    await component('z','moment').check();
    const separate=await componentMeshes();
    assert.deepEqual(Object.keys(separate).sort(),['GLOBAL_FORCE_X','GLOBAL_MOMENT_Z']);
    closeVector(separate.GLOBAL_FORCE_X.vector,[sumX,0,0]);
    closeVector(separate.GLOBAL_MOMENT_Z.vector,[0,0,torqueZ]);
    assert.equal(separate.GLOBAL_FORCE_X.vertices,2);
    assert.equal(separate.GLOBAL_MOMENT_Z.vertices,2);
    assert.deepEqual((await capture()).drawn,['PLOAD_FORCES','PLOAD_COUPLES']);
    await componentLabels.check();
    const compText=async()=>(await capture()).labels.filter(l=>l.quantity.endsWith('-component')).map(l=>l.text);
    assert.deepEqual(await compText(),['Fx = 4','Mz = -4']);
    await component('x','both').check();await component('y','both').check();await component('z','both').check();
    const together=await componentMeshes();
    assert.equal(Object.keys(together).length,5); // Fy is zero
    closeVector(together.GLOBAL_MOMENT_X.vector,[torqueX,0,0]);
    closeVector(together.GLOBAL_MOMENT_Y.vector,[0,torqueY,0]);
    closeVector(together.GLOBAL_FORCE_Z.vector,[0,0,sumZ]);
    await page.locator('#pload-resultant-scale').fill('3.4');
    const doubled=await componentMeshes();
    assert(Math.abs(doubled.GLOBAL_FORCE_X.vector[0]/sumX-2)<1e-5);
    assert.deepEqual(doubled.GLOBAL_MOMENT_X,together.GLOBAL_MOMENT_X);
    await page.locator('#pload-resultant-scale').fill('1.7');
    await resultant.check();await moment.check();
    assert.deepEqual(await componentMeshes(),together);

    // The marker is fixed. The movable XYZ triad and total vectors stay at the moment reference.
    const application=page.locator('#show-global-application-point');
    const pointStatus=page.locator('#global-application-status');
    const marker=()=>page.evaluate(()=>state.scene.meshes.filter(m=>m.name==='GLOBAL_APPLICATION_POINT').length);
    const applicationRows=()=>page.locator('#global-application-table tbody tr').evaluateAll(rows=>
      rows.map(row=>Array.from(row.cells).slice(1).map(cell=>Number(cell.title))));
    assert(await application.isChecked());
    assert.equal(await marker(),1);
    const P=[91/113,92/113,-104/113], transferred=await applicationRows();
    closeVector(transferred.map(row=>row[0]),P);
    closeVector(transferred.map(row=>row[1]),[-96/113,0,-84/113]);
    closeVector((await capture()).moment,allLoads.moment);
    closeVector((await tableRows('pload-summary')).slice(0,3).map(row=>Number(row[2])),allLoads.moment);
    assert.deepEqual(await componentMeshes(),together);
    const crossPositions=()=>page.evaluate(()=>Array.from(state.scene.getMeshByName("GLOBAL_APPLICATION_POINT").getVerticesData("position")));
    const markerBefore=await crossPositions();
    await enterReference(-3,4,-2);
    assert.deepEqual(await crossPositions(),markerBefore);
    closeVector((await applicationRows()).map(row=>row[0]),P);
    const triad=()=>page.evaluate(()=>["X","Y","Z"].map(axis=>Array.from(state.scene.getMeshByName("GLOBAL_REFERENCE_"+axis).getVerticesData("position"))));
    const axes=await triad();
    for (const [i,line] of axes.entries()){
      closeVector(line.slice(0,3),[4,-2,-3]);
      assert(line[3+(i+2)%3]>line[(i+2)%3]);
    }
    await radio('FORCE').check();
    closeVector((await applicationRows()).map(row=>row[0]),[0,1,0]);
    assert.equal((await arrowGeometry('PLOAD_MOMENT'))[0].length,6);
    await enterReference(0,0,0);
    await radio('ALL').check();
    assert.equal(await marker(),1);
    await cases.selectOption('30');
    assert(await application.isChecked());
    closeVector((await applicationRows()).map(row=>row[0]),[1,1,0]);
    assert.equal(await marker(),1);
    await cases.selectOption('40');
    closeVector((await applicationRows()).map(row=>row[0]),P);
    assert.equal(await marker(),1);
    await application.uncheck();
    assert.equal(await marker(),0);
    assert.deepEqual(await componentMeshes(),together);

    const axisPanel=page.locator('#global-axis-panel'),axisToggle=page.locator('#show-global-axis');
    const plots=page.locator('#global-force-plots'),forcePlot=plots.locator('[data-quantity="force"] svg');
    const forceComponent=page.locator('#global-force-component'),bendComponent=page.locator('#global-bending-component');
    const axisValues=()=>page.evaluate(()=>state.pressureDisplay.axis());
    const axisLine=()=>page.evaluate(()=>state.scene.getMeshByName('GLOBAL_INTEGRATION_AXIS')?.getVerticesData('position')?.slice(0,6));
    if(!await axisPanel.evaluate(el=>el.open))await axisPanel.locator('summary').click();
    await forcePlot.waitFor();
    await page.locator('#global-stations').fill('9');
    await axisToggle.check();
    const axisInitial=await axisValues();
    closeVector(axisInitial.axis,[0,1,0]);
    closeVector(axisInitial.origin,[0,0,0]);
    closeVector(Array.from(await axisLine()),[0,0,0,1,0,0]);
    assert.equal(axisInitial.samples.length,10);
    const [rootCut,,,,halfCut]=axisInitial.samples;
    closeVector(rootCut.force,allLoads.force);
    closeVector(rootCut.moment,allLoads.moment);
    // Above y=0.5 the remaining quad and triangle areas are 1/2 and 1/8.
    assert.equal(halfCut.s,.5);
    closeVector(halfCut.force,[4,0,2.125]);
    closeVector(halfCut.bending,[.5625,0,-2]);
    assert(Math.abs(halfCut.torsion+6.8125)<1e-8);
    const [atTip,pastTip]=axisInitial.samples.slice(-2);
    assert.deepEqual([atTip.s,atTip.side,pastTip.s,pastTip.side],[1,'inclusive',1,'outboard']);
    closeVector(atTip.force,[4,0,0]);
    closeVector(atTip.moment,[0,-6,0]);
    closeVector(pastTip.force,[0,0,0]);
    closeVector(pastTip.moment,[0,0,0]);
    assert.equal(await plots.locator('svg .gf-series').count(),3);
    await forceComponent.selectOption('z');
    await bendComponent.selectOption('x');
    await forcePlot.press('End');
    await forcePlot.press('ArrowLeft');
    assert.match(await plots.locator('[data-quantity="torsion"] output').innerText(),/T = -6/);
    for(let i=0;i<4;i++)await forcePlot.press('ArrowLeft');
    assert.match(await plots.locator('[data-quantity="force"] output').innerText(),/Fz = 2\.125/);
    assert.match(await plots.locator('[data-quantity="bending"] output').innerText(),/Bx = 0\.5625/);
    const [download]=await Promise.all([page.waitForEvent('download'),page.locator('#global-force-csv').click()]);
    const csv=fs.readFileSync(await download.path(),'utf8').trim().split(/\r?\n/);
    assert.equal(csv.length,11);
    assert.deepEqual(csv.slice(-2).map(row=>row.split(',').slice(0,2)),[['1','inclusive'],['1','outboard']]);

    const light=page.locator('#global-plots-light');
    const exportPlot=async(id,quantities,background)=>{
      const [file]=await Promise.all([page.waitForEvent('download'),page.locator('#'+id).click()]);
      assert.match(file.suggestedFilename(),/\.svg$/);
      const xml=fs.readFileSync(await file.path(),'utf8');
      const layout=await page.evaluate(text=>{
        const doc=new DOMParser().parseFromString(text,'image/svg+xml');
        if(doc.querySelector('parsererror'))throw Error('Invalid SVG export');
        return {quantities:Array.from(doc.querySelectorAll('g[data-quantity]'),g=>g.getAttribute('data-quantity')),
          background:doc.querySelector('rect').getAttribute('fill'),
          paths:[...doc.querySelectorAll('path.gf-series')].map(p=>p.getAttribute('d')),
          decorations:doc.querySelectorAll('script,foreignObject,.gf-cursor,image').length};
      },xml);
      assert.equal(layout.background,background);
      assert.deepEqual(layout.quantities,quantities);
      assert.equal(layout.paths.length,quantities.length);
      assert(layout.paths.every(d=>(d.match(/[ML]/g)||[]).length===10 && !/NaN|Infinity/.test(d)));
      assert.equal(layout.decorations,0);
      assert.match(xml,/Case 40/);
      return xml;
    };
    assert(!await light.isChecked());
    await exportPlot('global-torsion-svg',['torsion'],'#111c27');
    await light.check();
    await forceComponent.selectOption('shear');
    assert.match(await exportPlot('global-plots-svg',['force','bending','torsion'],'#ffffff'),/Shear force/);
    await exportPlot('global-force-svg',['force'],'#ffffff');
    assert.match(await exportPlot('global-bending-svg',['bending'],'#ffffff'),/Bx/);
    assert.deepEqual(await axisValues(),axisInitial);

    // A pressure datum affects the field, all cut integrations and the
    // total force. Point loads, applied couples and deck rows stay unchanged.
    await offset.fill('2');
    closeVector((await axisValues()).samples[0].force,[4,0,.5]);
    closeVector((await axisValues()).samples[0].moment,(await capture()).moment);
    await offset.fill('0');
    assert.deepEqual(await axisValues(),axisInitial);

    // Changing the overall moment reference leaves all station axes unchanged.
    await enterReference(1,1,0);
    closeVector((await capture()).moment,[-1.5,-3,0]);
    const shiftedComponents=await componentMeshes();
    assert(!shiftedComponents.GLOBAL_MOMENT_Z);
    assert(shiftedComponents.GLOBAL_MOMENT_X.vector[0]<0);
    for (const item of Object.values(shiftedComponents)) closeVector(item.origin,[1,1,0]);
    assert.deepEqual(await axisValues(),axisInitial);
    await page.locator('#global-origin-copy').click();
    closeVector((await axisValues()).origin,[1,1,0]);
    await page.locator('#global-axis-reset').click();
    await page.locator('#global-axis-y').fill('0');
    assert.equal((await axisValues())??null,null);
    assert.equal(await plots.locator('svg .gf-series').count(),0);
    assert.match(await page.locator('#global-axis-status').innerText(),/axis/i);
    await page.locator('#global-axis-z').fill('2');
    await page.locator('#global-axis-y').fill('2');
    await page.locator('#global-stations').fill('13');
    const oblique=await axisValues();
    closeVector(oblique.axis,[0,Math.SQRT1_2,Math.SQRT1_2]);
    closeVector(oblique.samples[0].bending,[2,-1.25,1.25]);
    assert(Math.abs(oblique.samples[0].torsion+10.5*Math.SQRT1_2)<1e-8);
    await forcePlot.press('Home');
    const shear=Number(await plots.locator('[data-quantity="force"] output strong').getAttribute('title'));
    assert(Math.abs(shear-Math.hypot(4,3.5*Math.SQRT1_2))<1e-9);
    await forceComponent.selectOption('z');
    await component('x','force').check();
    await component('z','off').check();

    await application.check();
    await radio('MOMENT').check();
    assert(await application.isDisabled());
    assert.match(await pointStatus.innerText(),/pure couple/i);
    assert.equal(await marker(),0);
    await page.locator('#global-origin-x').fill('.25');
    const savedValues=await axisValues();
    closeVector(savedValues.samples[0].force,[0,0,0]);
    closeVector(savedValues.samples[0].moment,[0,-6,0]);
    const globalView=await page.evaluate(()=>{
      const view=WingWorkspace.captureView(document,state,workspaceUI);
      WingWorkspace.validateView(view);
      return view;
    });
    await radio('ALL').check();
    assert.equal(await marker(),1);
    await application.uncheck();
    await light.uncheck();await componentLabels.uncheck();await component('y','off').check();
    await axisToggle.uncheck();
    assert.equal(await axisLine(),undefined);
    await page.locator('#global-axis-reset').click();
    await forceComponent.selectOption('magnitude');
    await bendComponent.selectOption('magnitude');
    await page.locator('#pload-couple-scale').fill('1');
    await couples.uncheck();await coupleValues.uncheck();
    await page.evaluate(view=>restoreWorkspaceView(view),globalView);
    assert(await radio('MOMENT').isChecked());
    assert(await application.isChecked());
    assert.match(await pointStatus.innerText(),/pure couple/i);
    assert.equal(await marker(),0);
    assert(await light.isChecked() && await plots.locator('.gf-diagrams.gf-light').isVisible());
    assert(await componentLabels.isChecked() && await component('x','force').isChecked() && await component('y','both').isChecked());
    assert.deepEqual(Object.keys(await componentMeshes()),['GLOBAL_MOMENT_Y']);
    assert.deepEqual(await compText(),['My = -6']);
    assert(await couples.isChecked() && await coupleValues.isChecked() && await axisToggle.isChecked());
    assert.equal(await page.locator('#pload-couple-scale').inputValue(),'2');
    assert.equal(await forceComponent.inputValue(),'z');
    assert.equal(await bendComponent.inputValue(),'x');
    assert.deepEqual(await axisValues(),savedValues);
    assert(await axisLine());
    await axisPanel.locator('summary').click();
    assert.equal(await page.evaluate(()=>JSON.stringify(state.data.load_cases)),source);

    await load('punch');
    assert(await application.isChecked());
    assert(!await componentLabels.isChecked() && !await light.isChecked());
    assert.deepEqual(await componentMeshes(),{});
    assert.equal(await axisLine(),undefined);
    assert(await sets.isVisible());
    assert.deepEqual(await sets.locator('option').evaluateAll(rows=>rows.map(o=>o.value)),['all','110','120','130','140']);
    assert.equal(await sets.inputValue(),'110');
    await sets.selectOption('all');
    closeVector((await capture()).force,[4,0,-15]);
    await sets.selectOption('130');
    closeVector((await capture()).force,[0,0,-20]);
    await sets.selectOption('120');
    await vectors.check();await contour.check();
    if(!await showCuts.isVisible())await page.locator('#pload-cuts summary').click();
    await showCuts.check();
    await setCut(page,{nx:1,ny:2,nz:-1,x:.25,y:.375,z:.25,count:2,step:.25,scale:1.75});
    await page.locator('#show-pload-cut-planes').check();
    const punch=await capture();
    const punchCuts=await sections(page);
    assert.equal(punch.arrows.length,2);
    const legend=page.locator('#viewport-legends [data-scale="pload"]');
    await legend.locator('[data-legend-action="palette"]').click();
    await legend.locator('[data-palette-value="spectrum"]').click();
    const recolored=await capture();
    assert.notDeepEqual(recolored.corners,punch.corners);
    const recoloredCuts=await sections(page);
    assert.notDeepEqual(recoloredCuts.trace,punchCuts.trace);
    await legend.locator('[data-legend-action="limits"]').click();
    await legend.locator('[name="minimum"]').fill('-10');
    await legend.locator('[name="maximum"]').fill('10');
    await legend.locator('[data-legend-action="limits-apply"]').click();
    const ranged=await capture();
    assert.notDeepEqual(ranged.corners,recolored.corners);
    assert.match(ranged.legend,/-10/);
    await scale.fill('3');
    await enterReference(1,1,0);
    await forces.check();await resultant.check();await moment.check();
    for(const [,layer,multiplier] of arrowOptions)await page.locator(multiplier).fill(layer==='PLOAD_MOMENT'?'1.4':'1.5');
    for(const [,selector] of valueOptions)await page.locator(selector).check();
    const savedCuts=await sections(page);
    assert.notDeepEqual(savedCuts.diagram,recoloredCuts.diagram);
    assert.equal(savedCuts.count,2);
    assert(savedCuts.planes.length>0 && savedCuts.diagram.length>0);
    const saved=await page.evaluate(()=>{
      const view=WingWorkspace.captureView(document,state,workspaceUI);
      WingWorkspace.validateView(view);
      return view;
    });
    const before=await capture();
    assert.equal(before.drawn.length,3);
    assert.deepEqual(new Set(before.labels.map(l=>l.quantity)),new Set(valueOptions.map(([quantity])=>quantity)));
    await sets.selectOption('110');
    assert.deepEqual((await capture()).corners.map(c=>c.p),[1,2,-4,-7]);
    assert.notDeepEqual((await sections(page)).trace,savedCuts.trace);
    await page.locator('#pload-cut-reset').click();
    await showCuts.uncheck();
    await scale.fill('1');
    for(const [,,multiplier] of arrowOptions)await page.locator(multiplier).fill('1');
    await page.locator('#pload-reset-reference').click();
    await forces.uncheck();await resultant.uncheck();await moment.uncheck();
    for(const [,selector] of valueOptions)await page.locator(selector).uncheck();
    await vectors.uncheck();await contour.uncheck();
    await page.evaluate(view=>{WingLegends.restore(null);restoreWorkspaceView(view);},saved);
    assert.equal(await sets.inputValue(),'120');
    assert(await showCuts.isChecked());
    assert.deepEqual(await sections(page),savedCuts);
    assert.equal(await scale.inputValue(),'3');
    for(const [,layer,multiplier] of arrowOptions)assert.equal(await page.locator(multiplier).inputValue(),layer==='PLOAD_MOMENT'?'1.4':'1.5');
    assert.deepEqual(await capture(),before);
    // A pressure couple has no resultant force. Do not normalize rounding
    // noise into a full-size arrow. The integrated moment is independent of R.
    await load('couple');
    assert.equal((await sections(page)).trace.length,0);
    closeVector((await capture()).reference,[0,0,0]);
    await vectors.check();await forces.check();await resultant.check();await moment.check();
    await enterReference(100,-300,-.125);
    assert(await application.isDisabled());
    assert.match(await pointStatus.innerText(),/pure couple/i);
    assert.equal(await marker(),0);
    const couple=await capture();
    assert.deepEqual(couple.force,[0,0,0]);
    assert.equal(couple.arrows.length,0);
    assert.deepEqual(couple.drawn,['PLOAD_MOMENT']);
    closeVector(couple.moment,[0,-1/6,0]);
    await load('balanced');
    assert(await application.isDisabled());
    assert.match(await pointStatus.innerText(),/no unique application point/i);
    assert.equal(await marker(),0);
    await vectors.check();await forces.check();await resultant.check();await moment.check();await contour.check();
    const balanced=await capture();
    assert.deepEqual(balanced.elements,[{eid:51,force:[0,0,0]}]);
    assert.deepEqual(balanced.moment,[0,0,0]);
    assert.equal(balanced.arrows.length+balanced.drawn.length,0);
    assert.equal(balanced.corners.length,4);
    assert(balanced.corners.every(c=>c.p===0 && c.color.every(Number.isFinite)));
    await load('grid_loads');
    assert.deepEqual(await page.evaluate(()=>{
      const layer=state.layers.get('NODES'),mesh=layer.meshes[0];
      state.scene.render();
      const points=[layer.visible,layer.meshes.length,mesh.getTotalVertices(),visibleNodeIndices().size];
      setLayerVisible('NODES',false);
      points.push(mesh.isEnabled(),visibleNodeIndices().size);
      setLayerVisible('NODES',true);
      points.push(mesh.isEnabled(),layer.meshes.length);
      return points;
    }),[true,1,4100,4100,false,0,true,1]);
    closeVector((await capture()).force,[0,9,0]);
    await load('unloaded');
    assert(await sets.isVisible());
    assert.equal(await sets.inputValue(),"case");
    const reset=await capture();
    assert.equal(reset.arrows.length+reset.corners.length+reset.drawn.length+reset.labels.length,0);
    assert.doesNotMatch(reset.legend,/PLOAD/);
    assert.deepEqual(errors,[]);
    console.log('Global Loads passed (all SIDs, offsets, line colors, fixed application point, reference triad, components, SVG, light mode, shear, pressure sections, FORCE, MOMENT, filters, diagrams, annotations, cases, deformation, punch sets, Study restore, replacement).');
  } finally {
    await browser?.close();
    fs.rmSync(out,{recursive:true,force:true});
  }
})().catch(err=>{console.error(err.stack);process.exitCode=1;});
