/* A small orthographic arm rig. Units are native SVG pixels; +z faces the
 * viewer. Poses are solved in 3D before any vector face is projected to SVG.
 * This module owns no clock and never changes the canonical rest geometry. */
(() => {
 const rad=a=>a*Math.PI/180;
 const add=(a,b)=>a.map((v,i)=>v+b[i]);
 const sub=(a,b)=>a.map((v,i)=>v-b[i]);
 const mul=(a,b)=>a.map(row=>b[0].map((_,j)=>row.reduce((s,v,k)=>s+v*b[k][j],0)));
 const apply=(m,p)=>m.map(row=>row.reduce((s,v,i)=>s+v*p[i],0));
 const rz=a=>{const c=Math.cos(rad(a)),s=Math.sin(rad(a));return [[c,-s,0],[s,c,0],[0,0,1]]};
 function axisRotation(axis,angle){
  const length=Math.hypot(...axis),[x,y,z]=axis.map(v=>v/length),c=Math.cos(rad(angle)),s=Math.sin(rad(angle)),k=1-c;
  return [[c+x*x*k,x*y*k-z*s,x*z*k+y*s],[y*x*k+z*s,c+y*y*k,y*z*k-x*s],[z*x*k-y*s,z*y*k+x*s,c+z*z*k]];
 }
 const S=[1137,744,0],E=[1195,779,0],W=[1166,884,0];
 function pose(p){
  // Forward kinematics: shoulder yaw/pitch carry the upper arm in depth;
  // the elbow hinge then bends the forearm in the shoulder's local plane.
  const shoulder=mul(mul(rz(p.shoulderLift||0),axisRotation([0,1,0],p.shoulderYaw||0)),axisRotation([1,0,0],p.shoulderPitch||0));
  const upper=mul(shoulder,axisRotation(sub(E,S),p.shoulderTurn||0));
  const elbow=add(S,apply(upper,sub(E,S)));
  const fore=mul(upper,rz(p.elbowFlex||0));
  const wrist=add(elbow,apply(fore,sub(W,E)));
  // Pronation rotates the palm about the forearm's longitudinal axis. It
  // changes palm facing, rather than using shoulder rotation to aim fingers.
  const hand=mul(mul(mul(fore,axisRotation(sub(W,E),p.handTwist||0)),axisRotation(sub(E,S),p.handFlex||0)),rz(p.wrist||0));
  const handJoint={r:hand,pivot:W,position:wrist};
  const fingers={};
  for(const [name,pivot,spread] of [['thumb',[1082,889,0],-1],['one',[1104,943,0],0],['two',[1146,960,0],1]]){
   fingers[name]={pivot,position:project(handJoint,...pivot),r:mul(hand,mul(rz(spread*(p.fingerSpread||0)),axisRotation([1,0,0],p.fingerCurl||0)))};
  }
  return {upper:{r:upper,pivot:S,position:S},fore:{r:fore,pivot:E,position:elbow},hand:handJoint,
   thumb:fingers.thumb,'finger-one':fingers.one,'finger-two':fingers.two,fingers,shoulder:S,elbow,wrist};
 }
 function project(joint,x,y,z=0){return add(joint.position,apply(joint.r,sub([x,y,z],joint.pivot)))}
 function matrix(joint,z){
  const r=joint.r,origin=project(joint,0,0,z);
  return `matrix(${[r[0][0],r[1][0],r[0][1],r[1][1],origin[0],origin[1]].map(v=>v.toFixed(6)).join(' ')})`;
 }
 function polygon(points){
  let area=0;for(let i=0;i<points.length;i++){const a=points[i],b=points[(i+1)%points.length];area+=a[0]*b[1]-b[0]*a[1]}
  if(area<0)points.reverse();
  return 'M'+points.map(p=>`${p[0].toFixed(3)} ${p[1].toFixed(3)}`).join('L')+'Z';
 }
 const smooth=x=>{x=Math.max(0,Math.min(1,x));return x*x*(3-2*x)};
 function hull(points){
  const sorted=points.slice().sort((a,b)=>a[0]-b[0]||a[1]-b[1]);
  const cross=(a,b,c)=>(b[0]-a[0])*(c[1]-a[1])-(b[1]-a[1])*(c[0]-a[0]);
  const half=ps=>{const h=[];for(const p of ps){while(h.length>1&&cross(h.at(-2),h.at(-1),p)<=0)h.pop();h.push(p)}return h.slice(0,-1)};
  return half(sorted).concat(half(sorted.slice().reverse()));
 }
 function shell(rings,joint,depth,back=1){
  // The hidden side of each rounded shell is completed before projection.
  // One silhouette receives screen-space ink; overlapping mesh faces do not.
  // back scales the half behind the artwork plane (z < 0).
  const points=[];
  for(const ring of rings){
   const xs=ring.map(p=>p[0]),ys=ring.map(p=>p[1]);
   const cx=(Math.min(...xs)+Math.max(...xs))/2,cy=(Math.min(...ys)+Math.max(...ys))/2;
   for(let k=0;k<=24;k++){
    const a=-Math.PI/2+Math.PI*k/24,c=Math.cos(a),z=Math.sin(a)*depth/2*(a<0?back:1);
    for(const [x,y] of ring)points.push(project(joint,cx+(x-cx)*c,cy+(y-cy)*c,z));
   }
  }
  return polygon(hull(points));
 }
 function capVertex(joint,[x,y],side=1){
  // A raised bearing on the convex shoulder, with the original XY artwork
  // unchanged at rest. Rotation carries it UP over the shoulder horizon.
  const u=(x-1150)/110,v=(y-765)/110,w=Math.sqrt(Math.max(.015,1-u*u-v*v));
  const z=side*58*w,normal=apply(joint.r,[u/110,v/110,side*w/58]);
  return {point:project(joint,x,y,z),visible:normal[2]};
 }
 function curvedCap(triangles,joint,side=1){
  let d='';
  for(const triangle of triangles){
   const input=triangle.map(p=>capVertex(joint,p,side)),output=[];
   for(let i=0;i<input.length;i++){
    const a=input[i],b=input[(i+1)%input.length];
    if(a.visible>=0)output.push(a.point);
    if((a.visible>=0)!==(b.visible>=0)){
     const t=a.visible/(a.visible-b.visible);
     output.push(a.point.map((v,k)=>v+(b.point[k]-v)*t));
    }
   }
   if(output.length>=3)d+=polygon(output);
  }
  return d;
 }
 class CorcArm3D {
  constructor(renderer){
   this.renderer=renderer;this.solids=[];
   for(const element of renderer.svg.querySelectorAll('[data-volume-rings]'))this.solids.push({element,rings:JSON.parse(element.getAttribute('data-volume-rings')),joint:['thumb','finger-one','finger-two'].find(n=>element.id.startsWith(n+'-'))||element.getAttribute('data-joint'),depth:Number(element.getAttribute('data-depth'))});
   this.pieces=[...renderer.svg.querySelectorAll('[data-arm-piece]')].map((element,index)=>{
    const name=element.getAttribute('data-arm-piece'),solid=this.solids.find(s=>s.element.id===name+'-volume-surface');
    const points=solid.rings.flat(),xs=points.map(p=>p[0]),ys=points.map(p=>p[1]);
    return {element,index,name,joint:solid.joint,center:[(Math.min(...xs)+Math.max(...xs))/2,(Math.min(...ys)+Math.max(...ys))/2]};
   });
   this.cap=[...renderer.svg.querySelectorAll('[data-cap-mesh]')].map(element=>({element,d:element.getAttribute('d'),triangles:JSON.parse(element.getAttribute('data-cap-mesh'))}));
  }
  render(p){
   const rig=pose(p),set=(...args)=>this.renderer.set(...args);
   const turn=Math.abs(p.shoulderTurn||0),art=smooth((turn-5)/12);
   // Neutral uses the untouched traced paths. Illustration corrections ease
   // in as the limb starts moving; reset restores all original attributes.
   set('wave-leg-repair','opacity',smooth(turn/30));
   set('arm-cast-shadow','opacity',1-smooth(turn/30));
   for(const piece of this.pieces){
    const {name,joint}=piece,j=rig[joint];
    if(name==='shoulder-bearing')continue;
    const solid=this.solids.find(s=>s.element.id===name+'-volume-surface');
    const d=shell(solid.rings,j,solid.depth);
    set(name+'-depth','opacity',smooth(turn/5));
    set(name+'-volume-ink','opacity',0);
    set(name+'-volume-surface','d',d);
    set(name+'-volume-surface','stroke','#1b0f0a');
    set(name+'-volume-surface','stroke-width',20);
    set(name+'-volume-surface','stroke-linejoin','round');
    set(name+'-volume-surface','paint-order','stroke fill');
    set(name+'-face','transform',matrix(j,0));
    set(name+'-face','opacity',smooth(j.r[2][2]*5));
    set(name+'-ink','opacity',1-art);
    if(name==='shoulder-shell'){
     // As the forearm lifts forward it occludes the shoulder paint as well
     // as its shell. Use the same live projected face behind the forearm;
     // preserve the traced foreground overlap during neutral recovery.
     // This shares the existing shell-introduction envelope, without a
     // discrete layer switch or a second independently outlined surface.
     const occlusion=smooth(turn/5);
     set(name+'-front-visibility','opacity',1-occlusion);
     set('shoulder-front-underlay','opacity',occlusion);
    }
    set(name+'-front-visibility','clip-path','none');
    set(name+'-projected-boundary','d',d);
    set(name+'-lit-surface','opacity',0);
    if(name==='shoulder-shell'||name==='forearm-shell'){
     // A small flat underside band, fixed in screen-space like the original
     // illustration. It does not cast a moving shadow onto the body.
     const shifted=d.replace(/(-?[\d.]+) (-?[\d.]+)/g,(_,x,y)=>`${Number(x)-11} ${Number(y)-15}`);
     set(name+'-lit-surface','d',d+shifted);
     set(name+'-lit-surface','fill','#45434c');
     set(name+'-lit-surface','fill-rule','evenodd');
     set(name+'-lit-surface','clip-path',`url(#${name}-projected-clip)`);
     set(name+'-lit-surface','opacity',.7*smooth(-j.r[2][2]*2));
    }
    if(name==='thumb')set('thumb-interior-ink','opacity',art);
    if(joint==='upper')set(name+'-back','opacity',0);
   }
   // The existing cyan bearing wraps around the shoulder, preserving its
   // actual horizon. No dynamic light or duplicated front/depth ink.
   // The bearing's raised front/rear caps require a solid carrier between
   // them. Without it the rear grazing rim floats below the shoulder shell.
   // The rear cap reads as a cap only once it turns toward the viewer. Edge-on
   // it is a thin lens floating past the arm, so it and the rear half of its
   // carrier ease in with its facing (Arm Stretch never turns far enough).
   const rear=smooth((-rig.upper.r[2][2]-.34)/.1);
   const bearing=this.solids.find(s=>s.element.id==='shoulder-bearing-volume-surface');
   const carrier=shell(bearing.rings,rig.upper,116,rear);
   set('shoulder-bearing-depth','opacity',smooth(turn/5));
   set('shoulder-bearing-volume-ink','opacity',0);
   set('shoulder-bearing-volume-surface','d',carrier);
   set('shoulder-bearing-volume-surface','stroke','#1b0f0a');
   set('shoulder-bearing-volume-surface','stroke-width',20);
   set('shoulder-bearing-volume-surface','stroke-linejoin','round');
   set('shoulder-bearing-volume-surface','paint-order','stroke fill');
   this.renderer.order('arm-shoulder-depths',[this.renderer.part('shoulder-bearing-depth'),this.renderer.part('shoulder-shell-depth')]);
   const footprint=this.cap.find(c=>c.element.id==='shoulder-bearing-ink').triangles
    .map(triangle=>polygon(triangle.map(([x,y])=>project(rig.upper,x,y)))).join('');
   const capInk=this.cap.find(c=>c.element.id==='shoulder-bearing-ink');
   // Clip to the visible horizon from early in the motion. Switching the clips
   // on only once a vertex crossed the horizon cut the raised rim in one frame.
   // Waiting for 2 degrees of turn keeps the first frames exactly neutral; the
   // mesh-versus-curve difference then is a one-pixel rim edge, hidden by motion.
   if(turn>2){
    set('shoulder-bearing-support','clip-path','url(#shoulder-bearing-support-clip)');
    set('shoulder-bearing-face','clip-path','url(#bearing-horizon-clip)');
    set('bearing-horizon-boundary','d',curvedCap(capInk.triangles,rig.upper));
   }
   set('shoulder-bearing-support-boundary','d',this.renderer.part('shoulder-shell-volume-surface').getAttribute('d')+
    this.renderer.part('forearm-shell-volume-surface').getAttribute('d')+carrier+footprint);
   set('shoulder-bearing-face','transform','matrix(1 0 0 1 0 0)');
   set('shoulder-bearing-face','opacity',1);
   set('shoulder-bearing-back','opacity',rear);
   for(const key of ['ink','surface']){
    const mesh=this.cap.find(c=>c.element.id==='shoulder-bearing-'+key);
    set('shoulder-bearing-back-'+key,'d',curvedCap(mesh.triangles,rig.upper,-1));
   }
   // Project the canonical Bezier controls while retaining their curves.
   // Replacing these curves with triangles at 1ms caused a raster ink jump.
   // The mesh is used only for the actual horizon visibility clip.
   for(const {element,d} of this.cap){
    const values=(d.match(/[-+]?(?:\d*\.)?\d+(?:e[-+]?\d+)?/gi)||[]).map(Number),points=[];
    for(let i=0;i<values.length;i+=2)points.push(...capVertex(rig.upper,[values[i],values[i+1]]).point.slice(0,2));
    let i=0;set(element,'d',d.replace(/[-+]?(?:\d*\.)?\d+(?:e[-+]?\d+)?/gi,()=>points[i++].toFixed(6)));
   }
   set('shoulder-bearing-detail-clip','clip-path','none');
   // This greeting keeps the palm facing us and the digits uncrossed.
   // Preserve the traced attachment order: socket behind palm, fingers over
   // palm. Centroid sorting incorrectly pulls the wrist collar through the
   // palm on the very first infinitesimal 3D turn.
   return rig;
  }
 }
 CorcArm3D.pose=pose;CorcArm3D.project=project;
 CorcArm3D.bearingPoint=capVertex;
 window.CorcArm3D=CorcArm3D;
})();
