/* Cumulative load diagrams. Plot the actual stations, including both sides
 * of a point load at the same s. All physical quantities use deck units. */
(function(root,factory){
  const api=factory();
  if(typeof module==="object" && module.exports)module.exports=api;
  else root.WingGlobalForcePlots=api;
})(globalThis,function(){
  "use strict";
  const specs=[
    {key:"force",title:"Total force",symbol:"F",color:"#63ddb1"},
    {key:"bending",title:"Bending moment",symbol:"B",color:"#f7bd66"},
    {key:"torsion",title:"Torsion",symbol:"T",color:"#c7a0ff"}
  ];

  function value(sample,key,component="magnitude"){
    if(key==="torsion")return sample.torsion;
    const vector=sample[key];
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
    const label=element("strong"),save=element("button","mini","Export CSV");
    save.type="button";save.id="global-force-csv";
    save.title="Save every station, including all force and moment components in deck units.";
    save.onclick=()=>{
      if(!data)return;
      const url=win.URL.createObjectURL(new win.Blob([csv(data)],{type:"text/csv;charset=utf-8"}));
      const link=element("a");
      link.href=url;link.download="global-forces-"+String(data.label||"stations").replace(/[^a-z0-9_-]+/gi,"_")+".csv";
      link.click();win.setTimeout(()=>win.URL.revokeObjectURL(url),1000);
    };
    tools.append(label,save);
    const grid=element("div","gf-plot-grid"),note=element("p","gf-plot-note");
    body.hidden=true;body.append(tools,grid,note);host.replaceChildren(body);
    const cards=specs.map(spec=>{
      const card=element("section","gf-plot"),head=element("div","gf-plot-heading");
      card.dataset.quantity=spec.key;card.style.setProperty("--gf-ink",spec.color);
      head.append(element("strong","",spec.title));
      let select=null;
      if(spec.key!=="torsion"){
        select=element("select");
        select.id="global-"+spec.key+"-component";
        select.setAttribute("aria-label",spec.title+" component in BASIC axes");
        for(const name of ["magnitude","x","y","z"]){
          const text=name==="magnitude" ? "|"+spec.symbol+"| Magnitude" : spec.symbol+name+" · BASIC "+name.toUpperCase();
          const option=element("option","",text);option.value=name;select.append(option);
        }
        select.onchange=()=>{redraw();onChange();};head.append(select);
      }else head.append(element("span","","Signed about +axis"));
      const svg=graphic("svg",{width:"100%",tabindex:0,role:"slider","aria-valuemin":0});
      const output=element("output"),station=element("span"),reading=element("strong");
      output.setAttribute("aria-live","off"); // The focused slider announces the sample.
      output.append(station,reading);card.append(head,svg,output);grid.append(card);
      return {...spec,svg,select,station,reading};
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

    function draw(card,values,{min,max,ticks},left){
      const {svg,select,symbol}=card;
      const component=select?.value;
      card.name=select ? (component==="magnitude" ? "|"+symbol+"|" : symbol+component) : symbol;
      svg.replaceChildren();
      svg.setAttribute("aria-label",card.title+" "+card.name+" by station. Use the arrow keys to inspect samples.");
      svg.setAttribute("aria-valuemax",data.samples.length-1);
      const width=Math.max(235,svg.clientWidth),height=Math.round(Math.min(340,Math.max(164,width*.5)));
      svg.setAttribute("viewBox","0 0 "+width+" "+height);svg.setAttribute("height",height);
      const right=width-9,top=10,bottom=height-38;
      const a=data.samples[0].s,b=data.samples[data.samples.length-1].s;
      const sx=s=>a===b ? (left+right)/2 : left+(s-a)/(b-a)*(right-left);
      const sy=v=>bottom-(v-min)/(max-min)*(bottom-top);
      const line=(x1,y1,x2,y2,cls)=>graphic("line",{x1,y1,x2,y2,class:cls});
      const tick=(x,y,text,anchor)=>graphic("text",{x,y,"text-anchor":anchor},text);
      const segments=a===b ? 0 : Math.min(10,Math.max(2,Math.floor((right-left)/86)));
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
      const points=card.points=data.samples.map((p,i)=>({x:sx(p.s),y:sy(values[i]),v:values[i]}));
      const path=points.map(({x,y},i)=>(i?"L":"M")+x.toFixed(2)+","+y.toFixed(2)).join("");
      const marker=card.marker=graphic("g",{class:"gf-cursor"});
      marker.append(line(0,top,0,bottom,"gf-guide"),graphic("circle",{cx:0,r:3.5}));
      svg.append(graphic("path",{class:"gf-area",d:path+"L"+sx(b)+","+sy(0)+"H"+sx(a)+"Z"}),
        graphic("path",{class:"gf-series",d:path}),marker);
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
      // Share a left margin so the station guides line up in a narrow pane.
      const values=cards.map(c=>data.samples.map(p=>value(p,c.key,c.select?.value)));
      const axes=values.map(scale);
      const left=Math.max(32,...axes.flatMap(axis=>axis.ticks.map(v=>eng(v,4).length*6.8+9)));
      cards.forEach((card,i)=>draw(card,values[i],axes[i],left));
      inspect(index);
    }
    function clear(){
      data=null;body.hidden=true;label.textContent="";note.textContent="";
      for(const card of cards){
        card.svg.replaceChildren();card.svg.onkeydown=card.svg.onpointermove=card.svg.onpointerdown=null;
        card.points=card.marker=null;card.station.textContent=card.reading.textContent="";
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
