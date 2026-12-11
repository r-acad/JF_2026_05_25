/* Physical master/secondary rib layout and live reference-plan editors. */
(function(root,factory){const common=typeof module==="object"&&module.exports,api=factory(root,common?require("./spar_view.js"):root.WingSparView,common?require("./planform_view.js"):root.WingPlanformView);if(common)module.exports=api;else root.WingRibLayout=api;})(globalThis,function(root,Spar,Planform){
 "use strict";
 const KEY="ribs.masters",LE_KEY="leading_edge.rib_orientations",RAD=Math.PI/180;
// A rib angle is measured from the outboard tangent of the spar the user chose, front or rear.
const MODES=["flight_direction","front_spar_angle","rear_spar_angle"];
 const PARAM_KEYS=[...new Set([...Spar.PARAM_KEYS,"box.rib_pitch","ribs.plane","ribs.chords_plane_angle",KEY,LE_KEY,"leading_edge.enabled","leading_edge.start_rib","leading_edge.end_rib","leading_edge.disabled_bays","leading_edge.rib_orientation","leading_edge.rib_angle","leading_edge.rib_kink_side"])];
 const number=v=>Number.isFinite(v)?root.WingNumbers?.coordinate?root.WingNumbers.coordinate(v):Number(v.toPrecision(4)).toString():"";
 const roundEven=v=>{const n=Math.floor(v);return v-n===.5?(n%2===0?n:n+1):Math.round(v);};
 const clone=v=>JSON.parse(JSON.stringify(v));
 function nextMasterEta(rows,endEta){const ordered=normalizeMasters(rows,endEta),last=ordered.at(-1)?.eta??0,mid=(last+endEta)/2,rounded=Number(mid.toPrecision(4));return rounded-last>1e-10&&endEta-rounded>1e-10?rounded:mid-last>1e-10&&endEta-mid>1e-10?mid:null;}
 function normalizeMasters(raw,endEta){
  if(raw===undefined)raw=[];if(!Array.isArray(raw)||raw.length>100)throw Error("Use at most 100 intermediate master ribs.");
  const rows=raw.map(row=>{
   if(!row||typeof row!=="object"||Array.isArray(row)||['eta','mode','angle','pitch'].some(k=>!Object.hasOwn(row,k))||Object.keys(row).some(k=>!['eta','mode','angle','pitch','plane','plane_angle','spar_link'].includes(k)))throw Error("Each master rib needs eta, mode, angle and pitch.");
   if(typeof row.eta!=="number"||!Number.isFinite(row.eta)||row.eta<=0||row.eta>=endEta)throw Error("Intermediate master eta must lie between root 0 and the box End ETA.");
   if(!MODES.includes(row.mode))throw Error("Choose flight direction, front-spar angle or rear-spar angle for each master.");
   if(typeof row.angle!=="number"||!Number.isFinite(row.angle)||row.angle<=0||row.angle>=180||typeof row.pitch!=="number"||!Number.isFinite(row.pitch)||row.pitch<=0)throw Error("Master angles must be between 0 and 180 degrees, and outgoing rib pitches positive.");
   if(row.plane!==undefined&&!['inherit','vertical','normal_to_chords_plane','normal_to_midplane'].includes(row.plane))throw Error('Choose Inherit, Vertical, Normal to chords plane or Normal to local midplane.');
   if(row.plane_angle!==undefined&&(typeof row.plane_angle!=='number'||!Number.isFinite(row.plane_angle)||Math.abs(row.plane_angle)>=89))throw Error('Chords plane inclination must be finite and strictly between -89 and 89 degrees.');
   if(row.spar_link!==undefined){const link=row.spar_link;if(!link||Object.keys(link).sort().join(',')!=='edge,point_id'||!['front','rear'].includes(link.edge)||typeof link.point_id!=='string'||!/^[A-Za-z0-9_-]{1,80}$/.test(link.point_id))throw Error('A spar link needs its edge and persistent point identity.');}
   return{eta:row.eta,mode:row.mode,angle:row.angle,pitch:row.pitch,...(row.plane?{plane:row.plane}:{}),...(row.plane_angle!==undefined?{plane_angle:row.plane_angle}:{}),...(row.spar_link?{spar_link:{...row.spar_link}}:{})};
  }).sort((a,b)=>a.eta-b.eta);
  const anchors=[0,...rows.map(r=>r.eta),endEta];if(anchors.some((eta,i)=>i&&eta-anchors[i-1]<=1e-10))throw Error("Master rib eta positions must be distinct, separated by more than 1e-10, including the fixed endpoints.");return rows;
 }
 function normalizeOrientations(raw){
  if(raw===undefined)raw=[];if(!Array.isArray(raw)||raw.length>100)throw Error("Use no more than 100 leading-edge rib overrides.");
  const rows=raw.map(row=>{if(!row||typeof row!=="object"||!["angle,mode,rib","angle,kink_side,mode,rib"].includes(Object.keys(row).sort().join(","))||!Number.isSafeInteger(row.rib)||row.rib<1||row.rib>100001||!MODES.includes(row.mode)||typeof row.angle!=="number"||!Number.isFinite(row.angle)||row.angle<=0||row.angle>=180||row.kink_side!==undefined&&!["inboard","outboard"].includes(row.kink_side))throw Error("Each leading-edge override needs a rib number between 1 and 100001, a direction and an angle between 0 and 180 degrees.");return{rib:row.rib,mode:row.mode,angle:row.angle,...(row.kink_side?{kink_side:row.kink_side}:{})};}).sort((a,b)=>a.rib-b.rib);
  if(rows.some((r,i)=>i&&r.rib===rows[i-1].rib))throw Error("A physical rib can have only one leading-edge direction override.");return rows;
 }
 function geometry(params){const p={...params,"box.stringer_angle":0};if(Array.isArray(p["box.rear_spar_points"]))p["box.rear_spar_points"]=p["box.rear_spar_points"].map(row=>({...row,stringer_angle:0}));return Spar.derive(p);}
 function tangent(data,edge,eta=0,side="inboard"){
  const points=data.edgeVertices[Spar.POINT_KEYS[edge]],tolerance=64*Number.EPSILON*Math.max(1,Math.abs(eta));let i=1;while(i<points.length-1&&(points[i].eta<eta-tolerance||side==="outboard"&&Math.abs(points[i].eta-eta)<=tolerance))i++;
  const a=points[i-1].position,b=points[i].position,dx=b[0]-a[0],dy=b[1]-a[1],length=Math.hypot(dx,dy);return[dx/length,dy/length];
 }
 // Rib direction from a rear-spar point, with its angle measured at the front spar: the reference is
 // the front-spar segment that the rib meets, the first one from the root; where the rib passes between
 // the directions of two segments at a kink, the nearer segment is used. Same rule as the mesh generator.
 function frontReferencedDirection(data,origin,angle){
  const points=data.edgeVertices[Spar.POINT_KEYS[0]],a=angle*RAD,cos=Math.cos(a),sin=Math.sin(a);let best=null,miss=Infinity;
  for(let i=1;i<points.length;i++){
   const p=points[i-1].position,q=points[i].position,ex=q[0]-p[0],ey=q[1]-p[1],length=Math.hypot(ex,ey);if(!(length>0))continue;
   const tx=ex/length,ty=ey/length,d=[cos*tx-sin*ty,sin*tx+cos*ty],den=d[0]*ey-d[1]*ex;if(Math.abs(den)<=1e-14)continue;
   const px=p[0]-origin[0],py=p[1]-origin[1],t=(px*ey-py*ex)/den,u=(px*d[1]-py*d[0])/den;if(!(t>0))continue;
   const gap=Math.max(0,-u,u-1)*length;if(gap<=1e-9*Math.max(length,1))return d;
   if(gap<miss){best=d;miss=gap;}
  }
  if(!best)throw Error("The master rib angle to the front spar points away from the front spar. Adjust its angle.");return best;
 }
 function masterDelta(data,master){
  if(master.mode==="flight_direction")return 0;
  let dx,dy;
  if(master.mode==="front_spar_angle")[dx,dy]=frontReferencedDirection(data,Spar.sample(data,1,master.eta).position,master.angle);
  else{const [tx,ty]=tangent(data,1,master.eta),a=master.angle*RAD;dx=tx*Math.cos(a)-ty*Math.sin(a);dy=tx*Math.sin(a)+ty*Math.cos(a);}
  const delta=Math.atan2(dy,-dx);
  if(!(dx<0&&Math.abs(delta)<85*RAD))throw Error("Master rib angles must point toward the front spar and stay within 85 degrees of flight direction.");return delta;
 }
 function arc(data,a,b){
  const etas=[a,...data.edgeVertices[Spar.POINT_KEYS[1]].map(p=>p.eta).filter(eta=>eta>a&&eta<b),b],pieces=[];let length=0;
  for(let i=1;i<etas.length;i++){const p=Spar.sample(data,1,etas[i-1]).position,q=Spar.sample(data,1,etas[i]).position,l=Math.hypot(...q.map((v,j)=>v-p[j]));pieces.push({a:etas[i-1],b:etas[i],start:length,length:l});length+=l;}
  return{length,etaAt(f){const distance=Math.min(1,Math.max(0,f))*length,piece=pieces.find(p=>distance<=p.start+p.length)||pieces.at(-1);return piece.a+(piece.b-piece.a)*(distance-piece.start)/piece.length;}};
 }
 function resolveLinkedMasters(params){
  const rows=clone(params[KEY]||[]);if(!rows.some(r=>r.spar_link))return normalizeMasters(rows,params['box.end_eta']);
  const data=geometry(params);if(!data.valid)throw Error(data.error||'Complete valid spar geometry before resolving linked ribs.');
  const cross=(a,b)=>a[0]*b[1]-a[1]*b[0];
  for(const row of rows){
   if(!row.spar_link)continue;const link=row.spar_link,edge=link.edge==='front'?0:1;
   const target=data.controls[Spar.POINT_KEYS[edge]].find(p=>p.point_id===link.point_id);
   if(!target){delete row.spar_link;continue;}
   if(!(target.eta>0&&target.eta<params['box.end_eta']))throw Error('The linked spar point must stay inside the box. Unlink the master before moving the point to a closure.');
   if(edge===1){row.eta=target.eta;continue;}
   const position=Spar.sample(data,edge,target.eta).position,vertices=data.edgeVertices[Spar.POINT_KEYS[1]],candidates=[];
// An angle measured at the front spar uses the front segment that ends at the linked point.
let fixed=null;if(row.mode==='front_spar_angle'){const [fx,fy]=tangent(data,0,target.eta),fa=row.angle*RAD;fixed=[fx*Math.cos(fa)-fy*Math.sin(fa),fx*Math.sin(fa)+fy*Math.cos(fa)];}
   for(let i=1;i<vertices.length;i++){
    const a=vertices[i-1],b=vertices[i],segment=b.position.map((v,k)=>v-a.position[k]),length=Math.hypot(segment[0],segment[1]),tx=segment[0]/length,ty=segment[1]/length,angle=row.angle*RAD,d=row.mode==='flight_direction'?[-1,0]:fixed||[tx*Math.cos(angle)-ty*Math.sin(angle),tx*Math.sin(angle)+ty*Math.cos(angle)],offset=position.map((v,k)=>v-a.position[k]),den=cross(segment,d);
    if(Math.abs(den)<1e-14)continue;const u=cross(offset,d)/den,distance=cross(segment,offset)/den,eta=a.eta+u*(b.eta-a.eta);
    if(u>=-1e-12&&u<=1+1e-12&&distance>=-1e-10&&eta>0&&eta<params['box.end_eta'])candidates.push(Math.abs(d[1])<1e-14?target.eta:eta);
   }
   if(!candidates.length)throw Error('The linked master cannot reach its spar point with this direction. Change its direction or unlink it.');
   candidates.sort((a,b)=>Math.abs(a-row.eta)-Math.abs(b-row.eta));row.eta=candidates[0];
  }
  return normalizeMasters(rows,params['box.end_eta']);
 }
 function physical(params){
  const area=params["planform.area"],ar=params["planform.aspect_ratio"],dihedral=params["planform.dihedral"],endEta=params["box.end_eta"],pitch=params["box.rib_pitch"];
  try{
   if(!['vertical','normal_to_chords_plane','normal_to_midplane'].includes(params['ribs.plane']??'vertical'))throw Error('Choose a valid default rib normal reference.');
   if(typeof(params['ribs.chords_plane_angle']??0)!=='number'||!Number.isFinite(params['ribs.chords_plane_angle']??0)||Math.abs(params['ribs.chords_plane_angle']??0)>=89)throw Error('Chords plane inclination must be finite and strictly between -89 and 89 degrees.');
   if(![area,ar,dihedral,endEta,pitch].every(v=>typeof v==="number"&&Number.isFinite(v))||area<=0||ar<=0||pitch<=0||endEta<=0||endEta>1||Math.abs(dihedral)>=89)throw Error("Set valid lifting surface dimensions, box End ETA and a positive root rib pitch.");
   const rows=resolveLinkedMasters(params),masters=[{eta:0,mode:"flight_direction",angle:90,pitch,fixed:true},...rows.map((r,i)=>({...r,row:i,fixed:false})),{eta:endEta,mode:"flight_direction",angle:90,pitch:null,fixed:true}],intervals=[];
   let data=null,bayCount=0;const errors=[];if(rows.length){data=geometry(params);if(!data.drawable&&!data.valid)throw Error(data.error);}
   const deltaFor=master=>{try{return data?masterDelta(data,master):0;}catch(error){errors.push(error.message);return 0;}};
   for(let i=1;i<masters.length;i++){
    const a=masters[i-1],b=masters[i],path=data?arc(data,a.eta,b.eta):null,length=path?path.length:Math.sqrt(area*ar)/2*Math.sqrt(1+Math.tan(dihedral*RAD)**2)*endEta,n=Math.max(1,roundEven(length/a.pitch));
    if(!Number.isSafeInteger(n)||length/a.pitch>100000||bayCount+n>100000)throw Error("Use no more than 100,000 physical rib bays in total or in any master interval.");
    a.number=bayCount+1;intervals.push({a,b,path,count:n,start:bayCount,deltaA:deltaFor(a),deltaB:deltaFor(b)});bayCount+=n;
   }
   masters.at(-1).number=bayCount+1;
   return{valid:errors.length===0,error:errors[0]||"",rows,masters,intervals,geometry:data,bayCount,ribCount:bayCount+1,endEta,at(index){
    if(!Number.isInteger(index)||index<1||index>bayCount+1)throw Error("Physical rib number is outside the box.");
    const interval=intervals.find(p=>index-1<=p.start+p.count)||intervals.at(-1),f=(index-1-interval.start)/interval.count,eta=interval.path?interval.path.etaAt(f):endEta*f,delta=interval.deltaA+(interval.deltaB-interval.deltaA)*f,master=masters.find(m=>m.number===index);
    return{number:index,eta,delta,direction:[-Math.cos(delta),Math.sin(delta),0],isMaster:!!master,master:master||null};
   }};
  }catch(error){return{valid:false,error:error.message,masters:[],intervals:[],bayCount:0,ribCount:0};}
 }
 function intersection(origin,direction,vertices,endEta=1){
  const hits=[];for(let i=1;i<vertices.length;i++){
   const a=vertices[i-1],b=vertices[i],p=a.position,q=b.position,ex=q[0]-p[0],ey=q[1]-p[1],den=direction[0]*ey-direction[1]*ex;if(Math.abs(den)<1e-14)continue;
   const px=p[0]-origin[0],py=p[1]-origin[1],t=(px*ey-py*ex)/den,u=(px*direction[1]-py*direction[0])/den,eta=a.eta+u*(b.eta-a.eta);
   if(t>=-1e-10&&u>=-1e-10&&u<=1+1e-10&&eta>=-1e-10&&eta<=endEta+1e-10&&!hits.some(h=>Math.abs(h.eta-eta)<1e-9))hits.push({eta:Math.max(0,Math.min(endEta,eta)),position:p.map((v,j)=>v+u*(q[j]-v)),distance:t});
  }return hits;
 }
 function derive(params,{maxRibs=2000,include=[]}={}){
  const data=geometry(params),layout=physical(params),result={...layout,geometry:data,drawable:!!(data.valid||data.drawable),ribs:[],error:layout.error||data.error||"",warning:"",valid:layout.valid&&data.valid};
  if(!layout.at||!result.drawable)return result;
  const indices=new Set([1,layout.ribCount,...layout.masters.map(m=>m.number),...include.filter(i=>Number.isInteger(i)&&i>=1&&i<=layout.ribCount)]),stride=Math.max(1,Math.ceil(layout.bayCount/maxRibs));
  for(let i=1;i<=layout.ribCount;i+=stride)indices.add(i);
  for(const index of [...indices].sort((a,b)=>a-b)){
   const rib=layout.at(index),rear=Spar.sample(data,1,rib.eta).position,hits=intersection(rear,rib.direction,data.edgeVertices[Spar.POINT_KEYS[0]],layout.endEta),hit=hits.length===1?hits[0]:null;
   const error=hit?"":`Rib ${index} must intersect the front spar exactly once within the box. Adjust its master position or angle.`;
   result.ribs.push({...rib,rear,front:hit?.position||Spar.sample(data,0,rib.eta).position,frontEta:hit?.eta??rib.eta,valid:!!hit,error});
   if(error)result.warning||=error;
  }
  for(let i=1;i<result.ribs.length;i++)if(result.ribs[i].frontEta<=result.ribs[i-1].frontEta+1e-12){result.warning||="Reference ribs cross or touch at the front spar. The mesh generator will validate the actual airfoil intersections.";result.ribs[i].valid=false;}
  if(result.warning)result.warning="Untwisted reference preview: "+result.warning+" Create FEM checks the actual surfaces.";
  result.sampledRibs=result.ribs.length<layout.ribCount;return applyGenerated(result,params._rib_geometry);
 }
 function applyGenerated(layout,payload){
  if(!payload||!Array.isArray(payload.ribs)||payload.ribs.length!==layout.ribCount)return layout;
  const point=p=>Array.isArray(p)&&p.length===3&&p.every(Number.isFinite),actual=new Map(payload.ribs.map(r=>[r.number,r]));
  if(layout.ribs.some(r=>{const q=actual.get(r.number);return!q||!point(q.front)||!point(q.rear)||Math.abs(q.eta-r.eta)>1e-8;}))return layout;
  return{...layout,generated:true,warning:"",ribs:layout.ribs.map(r=>{const q=actual.get(r.number);return{...r,valid:true,error:"",front:q.front,rear:q.rear,frontEta:q.front_eta,upper:q.upper,lower:q.lower,leading:point(q.leading)?q.leading:null,leFallback:!!q.le_fallback,leStatus:q.le_status||"Generated surface intersection",actual:q};})};
 }
 function leading(params,layout=derive(params)){
  let overrides;try{overrides=normalizeOrientations(params[LE_KEY]);}catch(error){return{...layout,valid:false,error:error.message};}
  const result={...layout,ribs:layout.ribs.map(r=>({...r})),overrides};if(!layout.drawable)return result;
  const data=layout.geometry,globalMode=params["leading_edge.rib_orientation"]||"flight_direction",globalAngle=params["leading_edge.rib_angle"]??90;
  if(params["leading_edge.enabled"]===true&&overrides.some(r=>r.rib>layout.ribCount)){result.valid=false;result.error||=`Leading-edge override numbers must be within ribs 1 to ${layout.ribCount}.`;}
  for(const rib of result.ribs){
   if(layout.generated&&rib.leading)continue;
   const row=overrides.find(r=>r.rib===rib.number),mode=row?.mode||globalMode,angle=row?.angle??globalAngle,a=angle*RAD,side=row?.kink_side||params["leading_edge.rib_kink_side"]||"inboard",[tx,ty]=mode==="rear_spar_angle"?tangent(data,1,rib.eta,side):tangent(data,0,rib.frontEta,side),direction=mode==="flight_direction"?[-1,0,0]:[tx*Math.cos(a)-ty*Math.sin(a),tx*Math.sin(a)+ty*Math.cos(a),0],vertices=data.surfaceVertices[Planform.POINT_KEYS[0]],hits=intersection(rib.front,direction,vertices,layout.endEta);
   const fallback=hits.length===0,flight=fallback?intersection(rib.front,[-1,0,0],vertices,layout.endEta):hits,hit=flight.length===1?flight[0]:null;
   if(flight.length>1)result.warning||=`Untwisted leading-edge rib ${rib.number} has multiple reference intersections. Create FEM checks the actual surfaces.`;
   rib.leading=hit?.position||rib.front;rib.leadingEta=hit?.eta??rib.frontEta;rib.leOverride=!!row;rib.leMode=mode;rib.leAngle=angle;rib.leFallback=fallback;rib.leStatus=fallback?"No surface intersection: flight direction used":hit?"Reference intersection found":"No unique surface intersection";
  }return result;
 }
 function sparTargets(data){
  const geometry=data.geometry||data;if(!geometry.controls)return[];
  return Spar.POINT_KEYS.flatMap((key,edge)=>(geometry.controls[key]||[]).map((p,index)=>({edge,index,pointId:p.point_id,eta:p.eta,label:(edge===0?"F":"B")+(index+1),name:(edge===0?"Front":"Rear")+" spar point "+(index+1),position:Spar.sample(geometry,edge,p.eta).position,inside:p.eta>1e-10&&p.eta<(data.endEta??geometry.sparEnd?.eta??1)-1e-10})));
 }
 // Move a physical rib datum to a spar control point without moving either
 // spar. Keep its current plan-view direction, including for oblique ribs.
 // Only intermediate master ribs can move; secondary ribs follow their masters.
 function snapRibToSparPoint(params,ribNumber,edge,index){
  const layout=derive({...params,_rib_geometry:null},{maxRibs:100000}),target=sparTargets(layout).find(p=>p.edge===edge&&p.index===index),source=layout.ribs.find(r=>r.number===ribNumber);
  if(!layout.valid||!layout.drawable)throw Error(layout.error||"Complete a valid rib layout before snapping.");
  if(!target)throw Error("Choose an existing spar perturbation point.");
  if(!source?.isMaster||source.master.fixed)throw Error("Select an intermediate master rib. Secondary ribs and the root/final closures cannot be moved.");
  if(!target.inside)throw Error("Choose a spar point strictly inside the box. Root, tip and box-end positions cannot receive an intermediate rib.");
  const data=layout.geometry,direction=source.direction,cross=(a,b)=>a[0]*b[1]-a[1]*b[0],candidates=[];
  if(edge===1)candidates.push(target.eta);
  else{
   const vertices=data.edgeVertices[Spar.POINT_KEYS[1]];
   for(let i=1;i<vertices.length;i++){
    const a=vertices[i-1],b=vertices[i],segment=[b.position[0]-a.position[0],b.position[1]-a.position[1]],offset=[target.position[0]-a.position[0],target.position[1]-a.position[1]],den=cross(segment,direction);
    if(Math.abs(den)<1e-14)continue;
    const u=cross(offset,direction)/den,distance=cross(segment,offset)/den,eta=a.eta+u*(b.eta-a.eta);
    if(u>=-1e-12&&u<=1+1e-12&&distance>=-1e-10&&eta>1e-10&&eta<layout.endEta-1e-10&&!candidates.some(v=>Math.abs(v-eta)<1e-10))candidates.push(Math.abs(source.delta)<1e-14?target.eta:eta);
   }
  }
  candidates.sort((a,b)=>Math.abs(a-source.eta)-Math.abs(b-source.eta));
  let reason="The rib's current direction does not connect this point to the rear spar inside the box. Change the rib direction or choose another point.";
  for(const eta of candidates){
   const masters=layout.rows.filter(r=>!source.isMaster||r.eta!==source.eta).map(r=>({...r}));
   if(masters.some(r=>Math.abs(r.eta-eta)<=1e-10)){reason="Another master rib already occupies the required rear-spar eta. Select that rib, or remove the duplicate master before snapping.";continue;}
   const interval=layout.intervals.find(v=>source.number-1<=v.start+v.count)||layout.intervals.at(-1),pitch=source.master?.pitch??interval.a.pitch,[tx,ty]=tangent(data,1,eta),angle=((Math.atan2(direction[1],direction[0])-Math.atan2(ty,tx))/RAD+360)%360;
   const row={...(source.master.plane?{plane:source.master.plane}:{}),...(source.master.plane_angle!==undefined?{plane_angle:source.master.plane_angle}:{}),eta,mode:Math.abs(source.delta)<1e-14?"flight_direction":"rear_spar_angle",angle:Math.abs(source.delta)<1e-14?90:angle,pitch};
   masters.push(row);masters.sort((a,b)=>a.eta-b.eta);
   const changed=derive({...params,[KEY]:masters,_rib_geometry:null},{maxRibs:100000}),moved=changed.ribs.find(r=>r.isMaster&&r.eta===eta);
   if(!changed.valid||!moved?.valid||changed.ribs.some(r=>!r.valid)){reason=changed.error||changed.warning||"The aligned rib would cross another rib. Move the neighboring master or change its direction first.";continue;}
   const point=edge===0?moved.front:moved.rear;if(Math.hypot(point[0]-target.position[0],point[1]-target.position[1])>Math.max(1,data.semispan)*1e-9){reason="The selected point has no unique intersection with this rib direction. Review the spar kink and neighboring ribs.";continue;}
   const pointKey=Spar.POINT_KEYS[edge],pointRows=clone(params[pointKey]||[]),targetRow=pointRows.find(p=>p.eta===target.eta);if(!targetRow)throw Error('The selected spar point is no longer available.');const pointId=targetRow.point_id||('spar_'+(root.crypto?.randomUUID?.()||Math.random().toString(36).slice(2)));targetRow.point_id=pointId;row.spar_link={edge:edge===0?'front':'rear',point_id:pointId};
   return{pointKey,pointRows,rows:masters,eta,sourceRib:source.number,rib:moved.number,promoted:!source.isMaster,target,direction:row.mode,angle:row.angle};
  }
  throw Error(reason);
 }
 function drawingLabels(data,map,selected,snapTarget){
  const specs=[],placed=[],result=new Map();
  for(const point of sparTargets(data)){const id=`point:${point.edge}:${point.index}`,active=snapTarget===`${point.edge}:${point.index}`;specs.push({id,text:point.label,xy:map(point.position),font:14,priority:active?100:80,offsets:point.edge===0?[-10,-30,20]:[30,50,-14],forced:active});}
  const overlaps=(a,b)=>a.left<b.right&&a.right>b.left&&a.top<b.bottom&&a.bottom>b.top;
  for(const label of specs.sort((a,b)=>b.priority-a.priority)){
   const width=label.text.length*label.font*.7,candidates=[];
   for(const dy of label.offsets)for(const dx of [10,-width-10]){const x=Math.max(22,Math.min(778-width,label.xy[0]+dx)),y=Math.max(18,Math.min(320,label.xy[1]+dy)),box={left:x-4,right:x+width+4,top:y-label.font-4,bottom:y+5};candidates.push({x,y,box});}
   const chosen=candidates.find(c=>!placed.some(b=>overlaps(c.box,b)))||(label.forced?candidates[0]:null);if(!chosen)continue;
   placed.push(chosen.box);result.set(label.id,{...label,...chosen});
  }
  return result;
 }
 function ribLabel(data,rib,map){
  const a=map(rib.rear),b=map(rib.front),x=(a[0]+b[0])/2,y=(a[1]+b[1])/2;
  let angle=Math.atan2(b[1]-a[1],b[0]-a[0])/RAD;
  if(angle>90)angle-=180;if(angle<=-90)angle+=180;
  const label=rib.isMaster?`M${data.masters.indexOf(rib.master)+1} / R${rib.number}`:`R${rib.number}`;
  return `<text class="rl-location-label rl-rib-label" data-rib-label="${rib.number}" x="${x}" y="${y}" text-anchor="middle" dominant-baseline="central" transform="rotate(${angle} ${x} ${y})">${label}</text>`;
 }
 function drawing(data,{selected=null,locked=false,transform=null,snapTarget=null,interactiveTargets=true,snapped=new Set()}={}){
  if(!data.drawable)return"";const t=transform||Planform.editorTransform(data.geometry),map=t.map,poly=(points,cls)=>`<polyline class="${cls}" points="${points.map(p=>map(p).join(",")).join(" ")}"/>`;
  const labels=drawingLabels(data,map,selected,snapTarget),text=id=>{const label=labels.get(id);if(!label)return"";const leader=Math.abs(label.y-label.xy[1])>32?`<line class="rl-label-leader" x1="${label.xy[0]}" y1="${label.xy[1]+8}" x2="${label.x+label.text.length*label.font*.35}" y2="${label.y-label.font-3}"/>`:"";return leader+`<text class="rl-location-label${label.ribNumber?" rl-rib-label":""}"${label.ribNumber?` data-rib-label="${label.ribNumber}"`:""} x="${label.x}" y="${label.y}">${label.text}</text>`;};
  let svg='<title>Master ribs and interpolated physical ribs</title><desc>Drag intermediate master anchors on the rear spar. Drag the master rib line or a direction handle to change its orientation. Root and final ribs are fixed. The refined outline, base trapezoid, spars and box end use the same plan view as Spars.</desc>'+Spar.referenceDrawing(data.geometry,{transform:t});
  for(const rib of data.ribs){const master=rib.isMaster,xy=map(rib.rear),front=map(rib.front);svg+=poly([rib.rear,rib.front],`rl-rib${master?" rl-master":""}${(snapped.has(rib.eta)||rib.master?.spar_link)?" rl-snapped":""}${rib.valid?"":" rl-invalid"}`);
   if(master){const row=rib.master,editable=!row.fixed&&!locked,cls=(selected===row.eta?" rl-selected":"")+((snapped.has(rib.eta)||rib.master?.spar_link)?" rl-snapped":"");
    if(!row.fixed)svg+=`<line class="rl-line-handle" data-rib-eta="${row.eta}" data-rib-part="angle" x1="${xy[0]}" y1="${xy[1]}" x2="${front[0]}" y2="${front[1]}" role="button" tabindex="${locked?-1:0}" aria-disabled="${locked}" aria-label="Rotate master rib at eta ${number(row.eta)} by dragging this line"/>`;
    svg+=`<g data-rib-eta="${row.eta}" data-rib-part="anchor" class="rl-handle${cls}" role="button" tabindex="${editable?0:-1}" aria-disabled="${!editable}" aria-label="M${data.masters.indexOf(row)+1} / R${rib.number}, eta ${number(row.eta)}: ${row.fixed?"fixed boundary":"move along rear spar"}"><title>M${data.masters.indexOf(row)+1} / R${rib.number} · rear eta ${number(row.eta)}${row.fixed?" · fixed boundary":" · drag to move the master rib"}</title><circle cx="${xy[0]}" cy="${xy[1]}" r="7"/>${ribLabel(data,rib,map)}</g>`;
    if(!row.fixed)svg+=`<g data-rib-eta="${row.eta}" data-rib-part="angle" class="rl-angle-handle${cls}" role="button" tabindex="${locked?-1:0}" aria-disabled="${locked}" aria-label="Master at eta ${number(row.eta)} orientation handle"><circle cx="${front[0]}" cy="${front[1]}" r="6"/></g>`;
   }else svg+=ribLabel(data,rib,map);
  }
  for(let edge=0;edge<2;edge++)svg+=poly(data.geometry.activeVertices[Spar.POINT_KEYS[edge]].map(p=>p.position),edge?"rl-rear":"rl-front");
  for(const point of sparTargets(data)){const xy=map(point.position),active=snapTarget===`${point.edge}:${point.index}`,disabled=locked||!point.inside||!interactiveTargets,title=`${point.label} · ${point.name} · eta ${number(point.eta)}. ${point.inside?"Select as the target for Snap rib; the point itself is not moved.":"Fixed boundary point; choose an interior point for rib snapping."}`;
   svg+=`<g class="rl-spar-point rl-spar-${point.edge===0?"front":"rear"}${active?" rl-snap-selected":""}" data-rib-spar-point="${point.edge}:${point.index}" role="button" tabindex="${disabled?-1:0}" aria-disabled="${disabled}" aria-label="${title}"><title>${title}</title><circle class="rl-spar-hit" cx="${xy[0]}" cy="${xy[1]}" r="12"/><path class="rl-spar-cross" d="M ${xy[0]-6} ${xy[1]-6} L ${xy[0]+6} ${xy[1]+6} M ${xy[0]-6} ${xy[1]+6} L ${xy[0]+6} ${xy[1]-6}"/><circle class="rl-spar-snap-center" cx="${xy[0]}" cy="${xy[1]}" r="1"/>${text(`point:${point.edge}:${point.index}`)}</g>`;
  }
  return svg;
 }
 function install(host,options={}){return editor(host,options,false);}
 function installLeadingEdge(host,options={}){return editor(host,options,true);}
 function editor(host,options,isLE){
  const doc=host.ownerDocument,key=isLE?LE_KEY:KEY,canonical=doc.getElementById("p-"+key);if(!canonical)return null;
  const section=doc.createElement("section");section.className="rib-layout-editor"+(isLE?" le-rib-editor":"");
  section.innerHTML=`<div class="rl-title"><h3>${isLE?"Individual leading-edge ribs":"Master rib layout"}</h3><button type="button" data-rl="help" aria-expanded="false" aria-label="Rib layout instructions">? Help</button></div>`+
   `<p class="rl-help" hidden>${isLE?"An override applies to one physical rib number. Unlisted ribs inherit the global direction below. Front spar measures the angle from the local front-spar segment touched by the rib; Rear spar measures it from the local rear-spar segment at the rear datum of the same rib. 90 degrees is perpendicular. At an exact kink, choose Inboard or Outboard; Inherit uses the global selection. A direction that misses the surface falls back to flight direction and is marked red. This live drawing is an untwisted reference preview; Create FEM confirms the actual airfoil intersections.":"Root and final master ribs stay at the box boundaries in flight direction. Add intermediate masters at their rear-spar eta. Each pitch sets the outgoing interval; secondary ribs divide its rear-spar distance evenly and interpolate the master directions. Drag a rear anchor to move a master. Drag the rib line or its round front handle to rotate it. Arrow keys provide small adjustments; Shift makes larger steps. Escape cancels a drag. Direction selects the reference of the angle. Rear spar measures it from the local rear-spar segment immediately inboard of the master; Front spar measures it from the front-spar segment that the rib meets. Both are measured from the outboard direction of the spar toward the nose; 90 degrees is perpendicular. Dragging a rib keeps its reference spar. Default rib normal reference applies to all interior ribs. Vertical uses BASIC-Z rib planes. Normal to chords plane puts rib normals in XY rotated about BASIC +X by Chords plane inclination (positive raises outboard +Y); use the wing dihedral for straight covers. Normal to local midplane follows the mean upper/lower cover tangent at the rear-spar anchor, including camber, dihedral, twist and vertical shift. Each master can inherit or override the reference. Secondary normals blend between masters; root and final closures stay vertical to close the defined span. Green ribs have persistent spar-point links. Moving a rib manually releases its link. This is an untwisted reference preview; the mesh generator uses actual airfoil intersections."}</p>`+
   `<div class="rl-preview"><svg id="${isLE?"leading-rib-editor-svg":"rib-layout-svg"}" viewBox="0 0 800 340" role="img" aria-label="${isLE?"Leading edge rib":"Master rib"} reference plan view"></svg><p class="rl-status" role="status"></p><p class="rl-error" role="alert" hidden></p></div><div class="rl-table-wrap"><table><thead><tr>${isLE?"<th>Rib</th>":"<th>Rib</th><th>Rear η</th>"}<th>Direction</th><th>Angle °</th>${isLE?"<th>Kink side</th><th>Status</th>":"<th>Pitch m</th>"}<th></th></tr></thead><tbody></tbody></table></div><button type="button" data-rl="add">+ ${isLE?"Override rib":"Add master rib"}</button>`;
  host.appendChild(section);const tbody=section.querySelector("tbody"),svg=section.querySelector("svg"),error=section.querySelector(".rl-error"),status=section.querySelector(".rl-status"),add=section.querySelector('[data-rl="add"]');
  const legend=doc.createElement("p");legend.className="structural-plan-legend";legend.innerHTML='<i class="surface"></i>Lifting surface <i class="base"></i>Base trapezoid <i class="front"></i>Front spar <i class="rear"></i>Rear spar <i class="rib"></i>Ribs <span class="rl-cross-legend">×</span>Spar points (F front / B rear)';svg.after(legend);
  const snapControls=isLE?null:doc.createElement("div");
  if(snapControls){snapControls.className="rl-snap-controls";snapControls.innerHTML='<label>Rib to align<select data-rl="snap-rib" aria-label="Rib to align with spar point" title="Select an intermediate master rib. Secondary ribs follow their masters; root and final closures are fixed."></select></label><label>Spar point<select data-rl="snap-point" aria-label="Target spar perturbation point" title="Choose the exact target point, or click its cross in the drawing. F is front spar; B is rear spar. Spar points are never moved by Snap rib."></select></label><button type="button" data-rl="snap" title="Move the selected rib to pass through this spar point, preserving its plan-view direction. For oblique ribs, the rear eta may differ from the front point eta. The rib remains linked to this point through later spar edits, until unlinked or the point is deleted.">Snap rib</button><p class="rl-snap-status" role="status">Select a master rib and a spar cross, then Snap rib. Orange means ready; green confirms the alignment.</p>';section.querySelector(".rl-table-wrap").before(snapControls);}
  const snapRib=snapControls?.querySelector('[data-rl="snap-rib"]'),snapPoint=snapControls?.querySelector('[data-rl="snap-point"]'),snapButton=snapControls?.querySelector('[data-rl="snap"]'),snapStatus=snapControls?.querySelector('.rl-snap-status');
  svg.dataset.viewKey=isLE?"leading-edge-ribs":"master-ribs";
  const viewport=globalThis.WingSVGViewport?.install(svg,{textScale:element=>element.hasAttribute('data-rib-label')?.75:.5,host:svg.parentElement,title:isLE?"Leading-edge ribs":"Master ribs",exportName:svg.dataset.viewKey+".svg",snapSelector:"polygon,polyline,.rl-leading,.rl-line-handle,.rl-handle circle,.rl-angle-handle circle,.rl-spar-snap-center",isGeometryTarget:target=>{const handle=target.closest?.("[data-rib-part],[data-rib-spar-point]");return !isLE&&!!handle&&handle.getAttribute("aria-disabled")!=="true";},onChange:options.onViewChange});
  if(!isLE)section.querySelector("th:nth-child(5)").title="Outgoing pitch in metres: physical ribs from this master to the next.";
  let rows=[],drag=null,destroyed=false,selected=null,lastCanonical="",lastData=null,selectedSnapPoint="",selectedSnapRib="",snapSignature="";
  const locked=()=>!!options.isLocked?.(),read=()=>{const params={...options.readValues?.()},generated=options.readGenerated?.();if(generated)params._rib_geometry=generated.rib_layout||generated;return params;},normalized=()=>isLE?normalizeOrientations(rows):normalizeMasters(rows,read()["box.end_eta"]),readDrafts=()=>{const params={...read(),[key]:rows.map(row=>({...row}))};let matches=false;try{const saved=JSON.parse(canonical.value);matches=JSON.stringify(normalized())===JSON.stringify(isLE?normalizeOrientations(saved):normalizeMasters(saved,params["box.end_eta"]));}catch(_){}if(drag||!matches)params._rib_geometry=null;return params;};
  const deriveDraft=()=>isLE?leading(readDrafts()):derive(readDrafts());
  function reload(){try{rows=JSON.parse(canonical.value||"[]");}catch(_){rows=[];}rows=Array.isArray(rows)?rows.map(r=>({...r})):[];lastCanonical=canonical.value;}
  function notify(){options.onEdit?.(key);}
  function commit(data=deriveDraft()){if(destroyed||!data?.valid||locked())return false;const json=JSON.stringify(normalized());if(canonical.value!==json){canonical.value=json;lastCanonical=json;}return true;}
  function field(value,name,index,type="number",disabled=false){
   const input=doc.createElement(type==="select"?"select":"input");input.dataset.field=name;input.dataset.row=String(index);input.setAttribute("aria-label",`${isLE?"Leading-edge":"Master"} row ${index+1} ${name}`);
   if(type==="select"){
    const choices=name==="plane"?[["inherit","Inherit default"],["vertical","Vertical"],["normal_to_chords_plane","Normal to chords plane"],["normal_to_midplane","Normal to local midplane"]]:name==="kink_side"?[["","Inherit"],["inboard","Inboard"],["outboard","Outboard"]]:[["flight_direction","Flight"],["front_spar_angle","Front spar"],["rear_spar_angle","Rear spar"]];
    for(const [v,label]of choices){const option=doc.createElement("option");option.value=v;option.textContent=label;input.appendChild(option);}
   }else{input.type="number";input.step=name==="rib"?"1":["eta","pitch"].includes(name)?"0.1":"any";}
   if(name==="plane")input.title="Inherit uses Default rib normal reference. Vertical retains a BASIC-Z plane. Chords plane uses an explicit inclination. Local midplane follows the mean upper/lower cover tangent at the rear-spar anchor, including camber, dihedral, twist and vertical shift. Secondary normals blend between masters; root and final closures stay vertical.";
   if(name==="plane_angle"){input.title="Reference XY plane rotated about BASIC +X, in degrees. Positive raises outboard +Y. Zero is horizontal; enter the wing dihedral to follow straight covers. This overrides the global inclination only for this master's Chords plane reference.";input.min="-88.999";input.max="88.999";}
   input.value=value??"";input.disabled=disabled||locked();
   input.oninput=()=>{if(locked())return;rows[index][name]=type==="select"?input.value:input.value.trim()===""?NaN:Number(input.value);if(name==="kink_side"&&!input.value)delete rows[index].kink_side;selected=rows[index].eta;const data=refresh(false);commit(data);notify();};
   input.onchange=()=>{if(name==="mode"||name==="plane"){table();refresh(false);}else{const data=refresh(false);commit(data);}};return input;
  }
  function cell(row,content){const td=doc.createElement("td");if(typeof content==="string")td.textContent=content;else td.appendChild(content);row.appendChild(td);return td;}
  function refreshSnap(data){
   if(!snapControls)return;
   const targets=sparTargets(data),signature=JSON.stringify([data.ribCount,data.ribs?.map(r=>[r.number,r.eta,r.isMaster,r.master?.fixed]),targets.map(p=>[p.edge,p.index,p.eta,p.inside])]);
   if(signature!==snapSignature){snapSignature=signature;snapRib.replaceChildren();snapPoint.replaceChildren();
    const option=(select,value,text,disabled=false)=>{const item=doc.createElement("option");item.value=value;item.textContent=text;item.disabled=disabled;select.appendChild(item);};
    option(snapRib,"","Select rib…");for(const rib of data.ribs||[])if(rib.isMaster&&!rib.master.fixed)option(snapRib,String(rib.eta),`R${rib.number} · ${rib.isMaster?"master":"secondary"} · η ${number(rib.eta)}`);
    option(snapPoint,"","Select spar point…");for(const point of targets)option(snapPoint,`${point.edge}:${point.index}`,`${point.label} · ${point.name} · η ${number(point.eta)}`,!point.inside);
    if(![...snapRib.options].some(o=>o.value===selectedSnapRib))selectedSnapRib="";
    if(!targets.some(p=>`${p.edge}:${p.index}`===selectedSnapPoint&&p.inside))selectedSnapPoint="";
   }
   snapRib.value=selectedSnapRib;snapPoint.value=selectedSnapPoint;snapRib.disabled=locked()||!data.valid;snapPoint.disabled=locked()||!data.valid;snapButton.disabled=locked()||!data.valid||!selectedSnapRib||!selectedSnapPoint;
   const selectedRow=rows.find(r=>r.eta===Number(selectedSnapRib)),selectedTarget=targets.find(p=>`${p.edge}:${p.index}`===selectedSnapPoint);snapButton.dataset.snapState=snapButton.disabled?'idle':selectedRow?.spar_link?.point_id===selectedTarget?.pointId&&selectedRow?.spar_link?.edge===(selectedTarget?.edge===0?'front':'rear')?'snapped':'ready';
   snapButton.title=snapButton.dataset.snapState==='snapped'?'This master rib is aligned with the selected spar point.':'Move the selected master rib through the selected spar point, preserving its direction.';
  }
  if(snapControls){
   snapRib.onchange=()=>{selectedSnapRib=snapRib.value;selected=selectedSnapRib?Number(selectedSnapRib):null;refresh(false);};
   snapPoint.onchange=()=>{selectedSnapPoint=snapPoint.value;refresh(false);};
   snapButton.onclick=()=>{if(locked())return;try{const source=lastData.ribs.find(r=>String(r.eta)===selectedSnapRib);if(!source)throw Error("Select a rib to align first.");const [edge,index]=selectedSnapPoint.split(":").map(Number),result=snapRibToSparPoint(readDrafts(),source.number,edge,index);const sparInput=doc.getElementById("p-"+result.pointKey);if(!sparInput)throw Error("The spar definition is unavailable.");options.onPointIdentity?.(result.pointKey,result.target.eta,result.rows.find(r=>r.eta===result.eta).spar_link.point_id);sparInput.value=JSON.stringify(result.pointRows);sparInput.dispatchEvent(new doc.defaultView.Event("input",{bubbles:true}));rows=result.rows;selected=result.eta;selectedSnapRib=String(result.eta);table();const data=refresh(false);if(!commit(data))throw Error(data.error||"The aligned rib layout is invalid.");notify();snapStatus.textContent=`${result.promoted?"Secondary rib promoted to master. ":""}R${result.rib} now passes through ${result.target.label} (point η ${number(result.target.eta)}); rear datum η ${number(result.eta)}. The link follows spar edits and is removed if the point is deleted. Create FEM to check the revised mesh.`;snapStatus.classList.remove("rl-snap-error");}catch(e){snapStatus.textContent=e.message;snapStatus.classList.add("rl-snap-error");}};
  }
  function table(){
   tbody.replaceChildren();const p=read();
   if(!isLE){const tr=doc.createElement("tr");tr.className="rl-fixed";cell(tr,"Root");cell(tr,"0");cell(tr,"Flight");cell(tr,"—");const input=field(p["box.rib_pitch"],"pitch",-1);input.setAttribute("aria-label","Root outgoing rib pitch in metres");input.oninput=()=>{const original=doc.getElementById("p-box.rib_pitch");if(!original||locked())return;original.value=input.value;options.onEdit?.("box.rib_pitch");refresh(false);};cell(tr,input);cell(tr,"—").title="Fixed endpoint";tbody.appendChild(tr);}
   rows.forEach((row,index)=>{const tr=doc.createElement("tr");tr.dataset.row=String(index);if(isLE)cell(tr,field(row.rib,"rib",index));else{cell(tr,"M"+(index+2)).className="rl-master-label";cell(tr,field(row.eta,"eta",index,"number",!!row.spar_link));}cell(tr,field(row.mode,"mode",index,"select"));cell(tr,field(row.angle,"angle",index,"number",row.mode==="flight_direction"));if(isLE){cell(tr,field(row.kink_side||"","kink_side",index,"select",row.mode==="flight_direction"));const td=cell(tr,"");td.className="rl-row-status";}else{cell(tr,field(row.pitch,"pitch",index));}const remove=doc.createElement("button");remove.type="button";remove.textContent="×";remove.setAttribute("aria-label",`Remove ${isLE?"leading-edge override":"master rib"} ${index+1}`);remove.disabled=locked();remove.onclick=()=>{if(locked())return;rows.splice(index,1);table();const data=refresh(false);commit(data);notify();};cell(tr,remove);tbody.appendChild(tr);if(!isLE){const planeRow=doc.createElement("tr");planeRow.className="rl-plane-row";const td=cell(planeRow,"");td.colSpan=6;const settings=doc.createElement("div");settings.className="rl-plane-settings";const label=doc.createElement("label");label.append("Normal reference ",field(row.plane||"inherit","plane",index,"select"));settings.append(label);if(row.plane==="normal_to_chords_plane"){const inclination=doc.createElement("label");inclination.className="rl-plane-inclination";inclination.append("Inclination (deg) ",field(row.plane_angle??p["ribs.chords_plane_angle"]??0,"plane_angle",index));settings.append(inclination);}if(row.spar_link){const unlink=doc.createElement("button");unlink.type="button";unlink.textContent="Unlink";unlink.className="rl-unlink";unlink.title="Keep this rib at its current location and release its spar-point link.";unlink.disabled=locked();unlink.onclick=()=>{delete rows[index].spar_link;table();const data=refresh(false);commit(data);notify();};settings.append(unlink);}td.append(settings);tbody.append(planeRow);}});
   if(!isLE){const tr=doc.createElement("tr");tr.className="rl-fixed";for(const text of["Final",number(p["box.end_eta"]),"Flight","—","—","—"])cell(tr,text);tbody.appendChild(tr);}add.disabled=locked()||rows.length>=100;
  }
  function refresh(sync=true){if(destroyed)return null;if(sync&&!drag&&canonical.value!==lastCanonical){reload();table();}let data;try{if(!isLE&&!drag){const selectedRow=rows.find(r=>String(r.eta)===selectedSnapRib),link=selectedRow?.spar_link,updated=resolveLinkedMasters({...read(),[key]:rows});if(JSON.stringify(updated)!==JSON.stringify(rows)){rows=updated;if(link){const moved=rows.find(r=>r.spar_link?.point_id===link.point_id&&r.spar_link?.edge===link.edge);if(moved)selectedSnapRib=String(moved.eta);}table();}}data=deriveDraft();if(!isLE&&data.valid)commit(data);}catch(e){data={valid:false,drawable:false,error:e.message,ribs:[]};}lastData=data;error.hidden=data.valid&&!data.warning;error.classList.toggle("rl-warning",data.valid&&!!data.warning);error.textContent=data.error||data.warning||"";status.textContent=data.ribCount?`${data.ribCount} physical ribs · ${isLE?rows.length+" individual overrides":rows.length+2+" masters"} · ${data.generated?"Generated rib projection":"Untwisted reference preview"}${locked()?" · Mesh parameters locked":""}`:"Complete the dimensions and master definition to preview the ribs.";
   const transform=drag?.transform||(data.drawable?Planform.editorTransform(data.geometry):null);
   const context=data.drawable?Spar.contextGeometry?.(readDrafts()):null;
   if(isLE&&context)context.ribs=context.ribs.map(rib=>({...rib,noseActive:false}));
   refreshSnap(data);
   svg.innerHTML=drawing(data,{selected,locked:locked(),transform,snapTarget:selectedSnapPoint,interactiveTargets:!isLE,snapped:new Set(rows.filter(r=>r.spar_link).map(r=>r.eta))})+(context?Spar.contextDrawing(context,{transform,includeSpars:false,includeRibs:false}):'');
   if(!isLE){const order=rows.map((row,index)=>({eta:row.eta,index})).sort((a,b)=>a.eta-b.eta);for(const cell of tbody.querySelectorAll(".rl-master-label")){const index=Number(cell.parentElement.dataset.row);cell.textContent="M"+(order.findIndex(row=>row.index===index)+2);}}
   if(isLE&&data.drawable){const map=Planform.editorTransform(data.geometry).map;for(const rib of data.ribs){const a=map(rib.front),b=map(rib.leading||rib.front);svg.insertAdjacentHTML("beforeend",`<line class="rl-leading${rib.leFallback?" rl-fallback":""}" data-leading-rib="${rib.number}" x1="${a[0]}" y1="${a[1]}" x2="${b[0]}" y2="${b[1]}"/>`);}for(const tr of tbody.querySelectorAll("tr[data-row]")){const row=rows[Number(tr.dataset.row)],rib=data.ribs.find(r=>r.number===row.rib),td=tr.querySelector(".rl-row-status");td.textContent=rib?rib.leFallback?"Flight fallback":"Override":"Out of range";td.classList.toggle("rl-fallback",!!rib?.leFallback);td.title=rib?.leStatus||"";}}
   if(data.drawable){const t=drag?.transform||Planform.editorTransform(data.geometry),o=t.map([0,0,0]);viewport?.setMetric?.({origin:{x:o[0],y:o[1]},x:{x:t.scale,y:0},y:{x:0,y:t.scale},unit:"m",gridSpacing:1});}
   viewport?.refresh();return data;
  }
  add.onclick=()=>{if(locked())return;const p=read();if(isLE){const used=new Set(rows.map(r=>r.rib));let rib=1;while(used.has(rib))rib++;rows.push({rib,mode:p["leading_edge.rib_orientation"]||"flight_direction",angle:p["leading_edge.rib_angle"]??90});}else{let eta;try{eta=nextMasterEta(rows,p["box.end_eta"]);if(eta===null)throw Error('No space remains after the last master rib and before End ETA. Move or remove the last master first.');}catch(e){error.hidden=false;error.textContent=e.message;return;}rows.push({eta,mode:"flight_direction",angle:90,pitch:p["box.rib_pitch"]||.6});}table();const data=refresh(false);commit(data);notify();tbody.querySelector('tr[data-row="'+(rows.length-1)+'"] input')?.focus();};
  const local=event=>{if(viewport)return viewport.toDrawingPoint(event);const p=svg.createSVGPoint();p.x=event.clientX;p.y=event.clientY;return p.matrixTransform(svg.getScreenCTM().inverse());};
  function modify(part,index,point,transform,data){
   const row=rows[index],original=drag.original[index];delete row.spar_link;
   if(part==="anchor"){
    const step=Number(((point.x-drag.start.x)/(transform.scale*data.geometry.semispan)).toFixed(6));
    row.eta=step===0?original.eta:Math.max(.000001,Math.min(read()["box.end_eta"]-.000001,original.eta+step));
   }else{
    // Generated rib endpoints can differ from their untwisted parameter line.
    // Apply only the gesture's angular change about the displayed rear point.
    const x=point.y-drag.rear[1],y=point.x-drag.rear[0];if(Math.hypot(x,y)<1e-8)return;
    let delta=Math.atan2(y,x)-drag.pointerAngle;delta=Math.atan2(Math.sin(delta),Math.cos(delta));
    const step=Number((delta/RAD).toFixed(3));
    if(step===0){row.mode=original.mode;row.angle=original.angle;}
    else{if(row.mode!=="front_spar_angle")row.mode="rear_spar_angle";row.angle=((drag.parameterAngle+step)%360+360)%360;}
   }
   selected=row.eta;
  }
  svg.onpointerdown=event=>{const cross=event.target.closest("[data-rib-spar-point]");if(!isLE&&!locked()&&cross&&cross.getAttribute("aria-disabled")!=="true"&&event.button===0&&!event.ctrlKey&&!event.metaKey){event.preventDefault();selectedSnapPoint=cross.dataset.ribSparPoint;refresh(false);snapStatus.textContent="Target selected. Choose the rib to align and press Snap rib; no geometry has moved.";snapStatus.classList.remove("rl-snap-error");return;}const hit=event.target.closest("[data-rib-part]");if(isLE||locked()||!hit||hit.getAttribute("aria-disabled")==="true"||event.button!==0||event.ctrlKey||event.metaKey)return;const index=rows.findIndex(r=>r.eta===Number(hit.dataset.ribEta));if(index<0||!lastData.drawable)return;event.preventDefault();selectedSnapRib=String(rows[index].eta);const transform=Planform.editorTransform(lastData.geometry),start=local(event),master=rows[index],displayed=lastData.ribs.find(r=>r.isMaster&&r.master?.eta===master.eta),rear=transform.map(displayed?.rear||Spar.sample(lastData.geometry,1,master.eta).position),[tx,ty]=tangent(lastData.geometry,1,master.eta);drag={index,part:hit.dataset.ribPart,original:rows.map(r=>({...r})),pointer:event.pointerId,transform,data:lastData,start,rear,pointerAngle:Math.atan2(start.x-rear[0],start.y-rear[1]),parameterAngle:master.mode==="flight_direction"?180-Math.atan2(ty,tx)/RAD:master.angle};svg.setPointerCapture(event.pointerId);};
  svg.onpointermove=event=>{if(!drag||event.pointerId!==drag.pointer)return;modify(drag.part,drag.index,local(event),drag.transform,drag.data);refresh(false);};
  function endDrag(cancel=false){if(!drag)return;const old=drag;drag=null;const changed=JSON.stringify(rows)!==JSON.stringify(old.original);if(cancel)rows=old.original;try{svg.releasePointerCapture(old.pointer);}catch(_){}table();const data=refresh(false);if(!cancel){commit(data);if(changed)notify();}}
  svg.onpointerup=()=>endDrag();svg.onpointercancel=()=>endDrag(true);
  svg.onkeydown=event=>{if(event.key==="Escape"){endDrag(true);return;}const cross=event.target.closest("[data-rib-spar-point]");if(cross&&!isLE&&!locked()&&cross.getAttribute("aria-disabled")!=="true"&&["Enter"," "].includes(event.key)){event.preventDefault();selectedSnapPoint=cross.dataset.ribSparPoint;refresh(false);snapRib.focus();return;}const hit=event.target.closest("[data-rib-part]");if(!hit||locked()||isLE||hit.getAttribute("aria-disabled")==="true")return;const index=rows.findIndex(r=>r.eta===Number(hit.dataset.ribEta));if(index<0)return;if(event.key==="Enter"){event.preventDefault();tbody.querySelector(`tr[data-row="${index}"] input`)?.focus();return;}if(!["ArrowLeft","ArrowRight","ArrowUp","ArrowDown"].includes(event.key))return;event.preventDefault();const direction=event.key==="ArrowLeft"||event.key==="ArrowUp"?-1:1;delete rows[index].spar_link;if(hit.dataset.ribPart==="anchor")rows[index].eta+=(event.shiftKey?.01:.001)*direction;else{if(rows[index].mode!=="front_spar_angle")rows[index].mode="rear_spar_angle";rows[index].angle+=(event.shiftKey?5:.5)*direction;}selected=rows[index].eta;table();const data=refresh(false);commit(data);notify();svg.querySelector(`[data-rib-eta="${selected}"][data-rib-part="${hit.dataset.ribPart}"]`)?.focus();};
  section.querySelector('[data-rl="help"]').onclick=event=>{const help=section.querySelector(".rl-help");help.hidden=!help.hidden;event.currentTarget.setAttribute("aria-expanded",String(!help.hidden));};
  const onExternal=event=>{if(PARAM_KEYS.some(k=>event.target?.id==="p-"+k)){if(event.target.id==="p-"+key){reload();table();}refresh();}},onLock=()=>{endDrag(true);table();refresh(false);},onEscape=event=>{if(event.key==="Escape"&&drag){event.preventDefault();endDrag(true);}};
  doc.addEventListener("input",onExternal);doc.addEventListener("change",onExternal);doc.addEventListener("keydown",onEscape);host.addEventListener("parameterlockchange",onLock);reload();table();refresh(false);
  return{section,viewport,captureView:()=>viewport?.capture(),restoreView:value=>viewport?.restore(value),readDrafts,refresh,validate:deriveDraft,assertValidDraft(){const data=refresh(false);if(!data.valid)throw Error((isLE?"Leading-edge ribs: ":"Master ribs: ")+data.error);commit(data);return data;},destroy(){destroyed=true;viewport?.destroy();doc.removeEventListener("input",onExternal);doc.removeEventListener("change",onExternal);doc.removeEventListener("keydown",onEscape);host.removeEventListener("parameterlockchange",onLock);section.remove();}};
 }
 return{KEY,LE_KEY,PARAM_KEYS,roundEven,nextMasterEta,normalizeMasters,normalizeOrientations,resolveLinkedMasters,tangent,masterDelta,arc,physical,intersection,derive,applyGenerated,leading,sparTargets,snapRibToSparPoint,drawing,install,installLeadingEdge};
});
