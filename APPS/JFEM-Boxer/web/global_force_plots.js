/* Cumulative load diagrams. Plot the actual stations, including both sides
 * of a point load at the same s. All physical quantities use deck units. */
(function(root,factory){
  const api=factory();
  if(typeof module==="object" && module.exports)module.exports=api;
  else root.WingGlobalForcePlots=api;
})(globalThis,function(){
  "use strict";
  const specs=[
    {key:"force",title:"Total force",symbol:"F"},
    {key:"bending",title:"Bending moment",symbol:"B"},
    {key:"torsion",title:"Torsion",symbol:"T"}
  ];
  const dark={background:"#111c27",text:"#e0eaf2",muted:"#aec2d3",grid:"#293f53",zero:"#7894ab",
    force:"#63ddb1",bending:"#f7bd66",torsion:"#c7a0ff"};
  const light={background:"#ffffff",text:"#20384d",muted:"#415b70",grid:"#dce5ec",zero:"#718394",
    force:"#00785b",bending:"#a95b00",torsion:"#7b3fb0"};

  function value(sample,key,component="magnitude",axis){
    if(key==="torsion")return sample.torsion;
    const vector=sample[key];
    if(component==="shear"){
      // The integration axis is a unit vector. The cross product avoids
      // subtracting nearly equal squared magnitudes for mostly axial loads.
      const [x,y,z]=vector,[a,b,c]=axis;
      // Suppress roundoff on collinear cuts without losing a real small
      // transverse load next to a much larger axial one.
      const diff=(p,q)=>Math.abs(p-q)<=8*Number.EPSILON*(Math.abs(p)+Math.abs(q)) ? 0 : p-q;
      return Math.hypot(diff(y*c,z*b),diff(z*a,x*c),diff(x*b,y*a));
    }
    return component==="magnitude" ? Math.hypot(...vector) : vector["xyz".indexOf(component)];
  }

  // Include zero, using common tick spacing above and below the baseline.
  function scale(values){
    let lo=0,hi=0;
    for(const v of values){lo=Math.min(lo,v);hi=Math.max(hi,v);}
    if(lo===hi)return {min:-1,max:1,ticks:[-1,0,1]};
    const raw=(hi-lo)/4,base=10**Math.floor(Math.log10(raw));
    const step=[1,2,2.5,5,10].map(n=>n*base).find(n=>n>=raw);
    const first=Math.floor(lo/step),last=Math.ceil(hi/step);
    const ticks=Array.from({length:last-first+1},(_,i)=>(first+i)*step);
    return {min:ticks[0],max:ticks[ticks.length-1],ticks};
  }

  // Snap horizontally first, then vertically to resolve a jump at one cut.
  function nearest(points,x,y){
    let best=0;
    for(let i=1;i<points.length;i++){
      const dx=Math.abs(points[i].x-x),prev=Math.abs(points[best].x-x);
      if(dx<prev || (dx===prev && Math.abs(points[i].y-y)<Math.abs(points[best].y-y)))best=i;
    }
    return best;
  }

  function csv({samples,axis,origin}){
    const rows=["station_s,side,x,y,z,Fx,Fy,Fz,F_magnitude,Mx,My,Mz,Bx,By,Bz,B_magnitude,T,axis_x,axis_y,axis_z,origin_x,origin_y,origin_z"];
    for(const p of samples){
      rows.push([p.s,p.side,...p.position,...p.force,value(p,"force"),...p.moment,...p.bending,
        value(p,"bending"),p.torsion,...axis,...origin].join(","));
    }
    return rows.join("\r\n")+"\r\n";
  }

  function create(host,{eng=String,onChange=()=>{}}={}){
    const doc=host.ownerDocument,win=doc.defaultView;
    const element=(tag,cls="",text="")=>{
      const e=doc.createElement(tag);e.className=cls;e.textContent=text;return e;
    };
    const graphic=(tag,attrs,text)=>{
      const e=doc.createElementNS("http://www.w3.org/2000/svg",tag);
      for(const [k,v] of Object.entries(attrs))e.setAttribute(k,v);
      if(text!==undefined)e.textContent=text;
      return e;
    };
    let data=null,index=0,lastWidth=0;
    const body=element("div","gf-diagrams"),tools=element("div","gf-plot-tools");
    const label=element("strong"),theme=element("label"),toggle=element("input");
    toggle.type="checkbox";toggle.id="global-plots-light";
    toggle.onchange=()=>{redraw();onChange();};
    theme.append(toggle,doc.createTextNode("Light mode"));
    const palette=()=>toggle.checked ? light : dark;
    function download(file,content,type){
      const url=win.URL.createObjectURL(new win.Blob([content],{type:type+";charset=utf-8"}));
      const link=element("a");
      link.href=url;link.download=file;
      link.click();win.setTimeout(()=>win.URL.revokeObjectURL(url),1000);
    }
    const fileLabel=()=>String(data.label||"stations").replace(/[^a-z0-9_-]+/gi,"_");
    function saveButton(id,text,title,action){
      const button=element("button","mini",text);
      button.type="button";button.id=id;button.title=title;
      button.onclick=()=>{if(data)action();};
      return button;
    }
    const save=saveButton("global-force-csv","Export CSV",
      "Save all stations and force and moment components in deck units.",
      ()=>download("global-forces-"+fileLabel()+".csv",csv(data),"text/csv"));
    const saveAll=saveButton("global-plots-svg","Export SVG",
      "Save all three diagrams in one SVG with the current components and colors.",()=>exportSVG(cards));
    tools.append(label,theme,saveAll,save);
    const grid=element("div","gf-plot-grid"),note=element("p","gf-plot-note");
    body.hidden=true;body.append(tools,grid,note);host.replaceChildren(body);
    const cards=specs.map(spec=>{
      const card=element("section","gf-plot"),head=element("div","gf-plot-heading");
      card.dataset.quantity=spec.key;
      head.append(element("strong","",spec.key==="force"?"Force / shear":spec.title));
      let select=null;
      if(spec.key!=="torsion"){
        select=element("select");
        select.id="global-"+spec.key+"-component";
        select.setAttribute("aria-label",spec.key==="force"?"Total force, shear or BASIC component":spec.title+" component in BASIC axes");
        if(spec.key==="force")select.title="Shear is the force perpendicular to the integration axis. X, Y and Z are signed global force components.";
        for(const name of ["magnitude","x","y","z"]){
          const text=name==="magnitude" ? "|"+spec.symbol+"| Magnitude" : spec.symbol+name+" · BASIC "+name.toUpperCase();
          const option=element("option","",text);option.value=name;select.append(option);
        }
        if(spec.key==="force"){
          const shear=element("option","","|V| Shear");
          shear.value="shear";select.append(shear);
        }
        select.onchange=()=>{redraw();onChange();};head.append(select);
      }else head.append(element("span","","Signed about +axis"));
      const svg=graphic("svg",{width:"100%",tabindex:0,role:"slider","aria-valuemin":0});
      const output=element("output"),station=element("span"),reading=element("strong");
      output.setAttribute("aria-live","off"); // The focused slider announces the sample.
      output.append(station,reading);card.append(head,svg,output);grid.append(card);
      const plot={...spec,panel:card,svg,select,station,reading};
      const title="Export "+(spec.key==="force"?"force or shear":spec.title.toLowerCase())+" diagram as SVG";
      const saveOne=saveButton("global-"+spec.key+"-svg","SVG",title,()=>exportSVG([plot]));
      saveOne.setAttribute("aria-label",title);
      head.append(saveOne);
      return plot;
    });

    function inspect(i){
      index=Math.max(0,Math.min(data.samples.length-1,i));
      const p=data.samples[index];
      const side=p.side==="outboard" ? " · >" : data.samples[index+1]?.s===p.s ? " · ≥" : "";
      for(const card of cards){
        const {svg,marker,station,reading,name,points}=card;
        const {x,y,v}=points[index];
        marker.setAttribute("transform","translate("+x+",0)");
        marker.lastChild.setAttribute("cy",y);
        station.textContent="s = "+eng(p.s,7)+side;
        station.title=String(p.s);
        reading.textContent=name+" = "+eng(v,7);
        reading.title=String(v);
        svg.setAttribute("aria-valuenow",index);
        svg.setAttribute("aria-valuetext",station.textContent+", "+reading.textContent);
      }
    }

    // Both the viewport and exported file use the same samples and scales.
    // Presentation attributes also work in editors without the app's CSS.
    function graph(svg,card,width,height,left,exporting=false){
      const {min,max,ticks}=card.range;
      const theme=palette(),ink=theme[card.key];
      const right=width-9,top=10,bottom=height-38;
      const a=data.samples[0].s,b=data.samples[data.samples.length-1].s;
      const sx=s=>a===b ? (left+right)/2 : left+(s-a)/(b-a)*(right-left);
      const sy=v=>bottom-(v-min)/(max-min)*(bottom-top);
      const line=(x1,y1,x2,y2,cls)=>graphic("line",{x1,y1,x2,y2,class:cls,stroke:cls==="gf-zero"?theme.zero:theme.grid});
      const tick=(x,y,text,anchor)=>graphic("text",{x,y,"text-anchor":anchor,fill:theme.muted,"font-size":exporting?13:11},text);
      const segments=a===b ? 0 : Math.min(10,Math.max(2,Math.floor((right-left)/(exporting?102:86))));
      const relative=segments && eng(a,4)===eng(a+(b-a)/segments,4);
      if(a<0 && b>0)svg.append(line(sx(0),top,sx(0),bottom,"gf-zero"));
      for(let i=0;i<=segments;i++){
        const s=a+(b-a)*i/(segments||1),x=sx(s);
        svg.append(line(x,top,x,bottom,s===0?"gf-zero":"gf-grid"),tick(x,bottom+15,eng(relative?s-a:s,4),
          !segments?"middle":i===0?"start":i===segments?"end":"middle"));
      }
      svg.append(tick((left+right)/2,height-3,relative?"Distance from first cut":"Station s · deck length","middle"));
      for(const v of ticks){
        const y=sy(v);
        svg.append(line(left,y,right,y,v===0?"gf-zero":"gf-grid"),tick(left-6,y+4,eng(v,4),"end"));
      }
      const points=data.samples.map((p,i)=>({x:sx(p.s),y:sy(card.values[i]),v:card.values[i]}));
      const precision=exporting ? 6 : 2;
      const path=points.map(({x,y},i)=>(i?"L":"M")+x.toFixed(precision)+","+y.toFixed(precision)).join("")+
        (points.length===1 ? "l0,0" : "");
      svg.append(graphic("path",{class:"gf-area",fill:ink,"fill-opacity":.11,d:path+"L"+sx(b)+","+sy(0)+"H"+sx(a)+"Z"}),
        graphic("path",{class:"gf-series",d:path,stroke:ink,"stroke-width":2,"stroke-linejoin":"round","stroke-linecap":"round",fill:"none"}));
      return points;
    }

    function margin(plots,space){
      return Math.max(32,...plots.flatMap(c=>c.range.ticks.map(v=>eng(v,4).length*space+9)));
    }

    // Rebuild at a fixed page width even when the editor pane is narrow.
    function exportSVG(plots){
      const theme=palette(),width=1000,pad=30,height=plots.length===1 ? 360 : 266;
      const row=height+62,pageHeight=96+plots.length*row+14;
      const title="Global Loads · "+label.textContent;
      const svg=graphic("svg",{width,height:pageHeight,viewBox:"0 0 "+width+" "+pageHeight,
        "font-family":"Arial, Helvetica, sans-serif",role:"img","aria-label":title});
      const caption=(x,y,size,fill,text,extra={})=>graphic("text",{x,y,"font-size":size,fill,...extra},text);
      const coords=v=>"("+v.map(n=>eng(n,9)).join(", ")+")";
      svg.append(graphic("title",{},title),graphic("rect",{width,height:pageHeight,fill:theme.background}),
        caption(pad,36,22,theme.text,title,{"font-weight":600}),
        caption(pad,63,14,theme.muted,"Origin "+coords(data.origin)+"    ·    Axis "+coords(data.axis)+"    ·    Global XYZ, deck units"));
      const left=margin(plots,8.5);
      plots.forEach((card,i)=>{
        const top=96+i*row;
        const unit=card.key==="force" ? "Force" : "Force × length";
        const group=graphic("g",{transform:"translate("+pad+","+(top+29)+")","data-quantity":card.key});
        svg.append(graphic("line",{x1:pad,x2:width-pad,y1:top-16,y2:top-16,stroke:theme.grid}),
          caption(pad,top+11,18,theme[card.key],card.heading+"  ·  "+card.name,{"font-weight":600}),
          caption(width-pad,top+11,14,theme.muted,unit,{"text-anchor":"end"}),group);
        graph(group,card,width-2*pad,height,left,true);
      });
      win.WingStudyWatermark?.stampSVG(svg);
      const tag=plots.length===1 ? plots[0].key+"-"+(plots[0].select?.value||"signed") : "diagrams";
      download("global-loads-"+fileLabel()+"-"+tag+".svg",new win.XMLSerializer().serializeToString(svg),"image/svg+xml");
    }

    function draw(card,left){
      const {svg}=card;
      svg.replaceChildren();
      svg.setAttribute("aria-label",card.heading+" "+card.name+" by station. Use the arrow keys to inspect samples.");
      svg.setAttribute("aria-valuemax",data.samples.length-1);
      const width=Math.max(235,svg.clientWidth),height=Math.round(Math.min(340,Math.max(164,width*.5)));
      svg.setAttribute("viewBox","0 0 "+width+" "+height);svg.setAttribute("height",height);
      const points=card.points=graph(svg,card,width,height,left);
      const marker=card.marker=graphic("g",{class:"gf-cursor"});
      marker.append(graphic("line",{x1:0,y1:10,x2:0,y2:height-38,class:"gf-guide"}),graphic("circle",{cx:0,r:3.5}));
      svg.append(marker);
      svg.onpointermove=svg.onpointerdown=e=>{
        const rect=svg.getBoundingClientRect();
        const i=nearest(points,(e.clientX-rect.left)*width/rect.width,(e.clientY-rect.top)*height/rect.height);
        if(i!==index)inspect(i);
      };
      svg.onkeydown=e=>{
        const next={ArrowLeft:index-1,ArrowRight:index+1,ArrowDown:index-1,ArrowUp:index+1,
          Home:0,End:points.length-1}[e.key];
        if(next===undefined)return;
        e.preventDefault();e.stopPropagation();inspect(next);
      };
    }
    function redraw(){
      if(!data)return;
      lastWidth=host.clientWidth;
      const colors=palette();
      body.classList.toggle("gf-light",toggle.checked);
      body.style.setProperty("--gf-background",colors.background);
      body.style.setProperty("--gf-text",colors.text);
      body.style.setProperty("--gf-muted",colors.muted);
      for(const card of cards){
        const {select,symbol}=card,component=select?.value;
        card.heading=component==="shear"?"Shear force":card.title;
        card.name=!select ? symbol : component==="shear" ? "|V|" : component==="magnitude" ? "|"+symbol+"|" : symbol+component;
        card.panel.style.setProperty("--gf-ink",colors[card.key]);
        card.values=data.samples.map(p=>value(p,card.key,component,data.axis));
        card.range=scale(card.values);
      }
      // Share a left margin so the station guides line up in a narrow pane.
      const left=margin(cards,6.8);
      for(const card of cards)draw(card,left);
      inspect(index);
    }
    function clear(){
      data=null;body.hidden=true;label.textContent="";note.textContent="";
      for(const card of cards){
        card.svg.replaceChildren();card.svg.onkeydown=card.svg.onpointermove=card.svg.onpointerdown=null;
        card.values=card.range=card.points=card.marker=null;card.station.textContent=card.reading.textContent="";
      }
    }
    function render(next){
      if(!next?.samples?.length)return clear();
      data=next;index=0;
      label.textContent=next.label||"Cumulative loads";
      note.textContent="Deck units · force and force × length. Move across a curve or use ← → to inspect all three diagrams."+
        (next.samples.some(p=>p.side==="outboard") ? " At a jump, ≥ includes the point load and > excludes it." : "");
      body.hidden=false;redraw();
    }
    if(win.ResizeObserver)new win.ResizeObserver(()=>{if(host.clientWidth!==lastWidth)redraw();}).observe(host);
    return {render,clear};
  }
  return {create,value,scale,nearest,csv};
});
