/* Clock-free adapter for the image-traced rig. Every pose starts from the
 * original attributes; transforms and deformations never accumulate. */
(() => {
  const clamp = x => Math.max(0, Math.min(1, x));
  const smooth = x => x<=0 ? 0 : x>=1 ? 1 : x*x*(3-2*x);
  const NUMBER = /[-+]?(?:\d*\.)?\d+(?:e[-+]?\d+)?/gi;
  // Continuous bends replace rigid cut-outs: every path on both sides of a cut
  // moves through the same rotation field, so traced outlines cannot tear.
  // weight 1 follows the rotated group fully; weight 0 stays with the body.
  // affects(box, rotated) cheaply rules out paths the bend cannot move.
  const HEAD_BEND = {group:'upper-body', pivot:[670,740],
    weight:(x,y)=>1-smooth((y-600)/280),
    affects:([,y0,,y1],rotated)=>rotated ? y1>600 : y0<880};
  // The antenna ball is a circle around its pivot, so the shaft can rotate
  // while the housing outline below it stays put. v runs up the shaft; t across it.
  const along=(x,y)=>(x-1044)*.41-(y-254)*.912, across=(x,y)=>(x-1044)*.912+(y-254)*.41;
  const ANTENNA_BEND = {group:'antenna-motion', pivot:[1044,254],
    weight:(x,y)=>smooth((along(x,y)-4)/31)*(1-smooth((Math.abs(across(x,y))-45)/15)),
    affects:([x0,y0,x1,y1],rotated)=>{
      const corners=[[x0,y0],[x1,y0],[x0,y1],[x1,y1]],v=corners.map(c=>along(...c)),t=corners.map(c=>across(...c));
      const tMin=Math.min(...t),tMax=Math.max(...t),nearest=tMin<=0&&tMax>=0?0:Math.min(Math.abs(tMin),Math.abs(tMax));
      return rotated ? Math.min(...v)<35||Math.max(Math.abs(tMin),Math.abs(tMax))>45 : Math.max(...v)>4&&nearest<60;
    }};
  const PAIRS = {M:1,L:1,C:3,Z:0};
  // Absolute M/L/H/V/C/Z paths as flat coordinate pairs; H and V become L.
  function parsePath(d) {
    const ops=[],xy=[];let x=0,y=0;
    for(const [,cmd,body] of d.matchAll(/([A-Za-z])([^A-Za-z]*)/g)){
      const n=(body.match(NUMBER)||[]).map(Number);
      if(cmd==='Z'){ops.push('Z');continue}
      if(cmd==='H'||cmd==='V'){for(const v of n){if(cmd==='H')x=v;else y=v;ops.push('L');xy.push(x,y)}continue}
      if(!PAIRS[cmd])throw new Error(`Unsupported path command ${cmd}`);
      const size=PAIRS[cmd]*2;if(!n.length||n.length%size)throw new Error(`Malformed ${cmd} path data`);
      for(let i=0;i<n.length;i+=size){ops.push(cmd==='M'&&i?'L':cmd);xy.push(...n.slice(i,i+size));x=n[i+size-2];y=n[i+size-1]}
    }
    return {ops,xy};
  }
  const boxes = new WeakMap();
  function bounds(xy) {
    let box=boxes.get(xy);
    if(!box){box=[Infinity,Infinity,-Infinity,-Infinity];
      for(let i=0;i<xy.length;i+=2){const x=xy[i],y=xy[i+1];if(x<box[0])box[0]=x;if(y<box[1])box[1]=y;if(x>box[2])box[2]=x;if(y>box[3])box[3]=y}
      boxes.set(xy,box)}
    return box;
  }
  function formatPath({ops},xy) {
    let i=0,out='';
    for(const op of ops){out+=op;for(let k=0;k<PAIRS[op];k++,i+=2)out+=`${k?' ':''}${xy[i].toFixed(3)} ${xy[i+1].toFixed(3)}`}
    return out;
  }
  class CorcRenderer {
    constructor(svg) {
      this.svg = svg;
      this.parts = new Map();
      this.original = new Map();
      this.dirty = new Map();
      this.originalOrder = new Map();
      for (const element of svg.querySelectorAll('[id]')) this.parts.set(element.id || element.getAttribute('id'), element);
      for (const id of ['body-motion', 'throat-skin', 'mouth-line', 'organic-eye', 'lens-internals', 'robotic-arm-motion', 'robotic-forearm', 'arm-wrist']) this.part(id);
      this.shapes = new Map();
      this.pending = new Map();
      // The static mouth strip ("jaw") overlaps the throat below the lip line, so
      // both move through one field; it is zero above the lip, joining the head.
      this.warpPaths = [];
      for (const path of [...svg.querySelectorAll('[data-deform="throat"]'), ...svg.querySelectorAll('[data-deform="jaw"]')]) {
        const d = path.getAttribute('d');
        if (/[^MLCZ\s\d.eE,+-]/.test(d)) throw new Error('Throat paths must use absolute M/L/C/Z coordinates');
        this.warpPaths.push(path);
      }
      const cavity=this.parts.get('mouth-cavity');
      if(cavity) this.mouthContour=(cavity.getAttribute('data-upper-contour').match(NUMBER)||[]).map(Number);
      this.indexPaths();
      this.arm3D=new window.CorcArm3D(this);
    }
    // Record which side of each bend every path is drawn on. Clip paths and
    // <use>-referenced definitions are drawn wherever they are referenced.
    indexPaths() {
      const parent=new Map(),refs=new Map(),paths=[];
      const visit=e=>{for(const c of e.children||[]){if(!c||typeof c!=='object')continue;parent.set(c,e);
        const clip=(c.getAttribute('clip-path')||'').match(/^url\(#(.+)\)$/),href=c.getAttribute('href')||c.getAttribute('xlink:href');
        for(const id of [clip&&clip[1],c.tagName==='use'&&href&&href.slice(1)])if(id){if(!refs.has(id))refs.set(id,[]);refs.get(id).push(c)}
        if(c.tagName==='path')paths.push(c);visit(c)}};
      visit(this.svg);
      const contexts=e=>{
        for(let a=parent.get(e);a;a=parent.get(a)){
          if(a.tagName==='clipPath'||(a.tagName==='g'&&parent.get(a)?.tagName==='defs'))return (refs.get(a.id)||[]).flatMap(contexts);
          if(a===this.svg)break;
        }
        const chain=[];for(let a=e;a;a=parent.get(a))chain.push(a);
        // In-tree elements reused by <use> are drawn there as well.
        const reused=chain.flatMap(a=>(a.id&&refs.get(a.id)||[]).filter(r=>r.tagName==='use')).flatMap(contexts);
        return [chain,...reused];
      };
      this.bendPaths=[];
      for(const path of paths){
        const d=path.getAttribute('d');if(!d||d==='M0 0')continue;
        const chains=contexts(path);if(!chains.length)continue;
        this.bendPaths.push({path,chains});
      }
      // Fail at load, not mid-animation, if an edit draws a path on both sides of a bend.
      for(const {group} of [HEAD_BEND,ANTENNA_BEND])for(const entry of this.bendPaths)this.bendSide(entry,this.part(group));
    }
    // The authored path data, parsed once. Rewrites keep its text and reuse
    // every number that did not move, so resting areas stay byte-identical.
    shape(path) {
      let s=this.shapes.get(path);
      if(!s){const d=path.getAttribute('d');s={...parsePath(d),tokens:d.match(NUMBER)||[],text:/[HV]/i.test(d)?null:d.split(NUMBER)};this.shapes.set(path,s)}
      return s;
    }
    setPoints(path,xy) {
      const s=this.shape(path);
      if(s.text){let d=s.text[0];for(let i=0;i<xy.length;i++)d+=(xy[i]===s.xy[i]?s.tokens[i]:xy[i].toFixed(3))+s.text[i+1];this.set(path,'d',d)}
      else this.set(path,'d',formatPath(s,xy));
      this.pending.set(path,xy);
    }
    // This frame's points for a path, and how to write moved points back.
    points(path) {
      if(this.pending.has(path))return {xy:this.pending.get(path),write:xy=>this.setPoints(path,xy)};
      if(this.dirty.get(path)?.has('d')){const g=parsePath(path.getAttribute('d'));return {xy:g.xy,write:xy=>this.set(path,'d',formatPath(g,xy))}}
      return {xy:this.shape(path).xy,write:xy=>this.setPoints(path,xy)};
    }
    // Which side of a bend a path is drawn on; mixed use would tear, so refuse it.
    bendSide(entry,group) {
      if(!entry.sides)entry.sides=new Map();
      if(!entry.sides.has(group)){
        const inside=new Set(entry.chains.map(chain=>chain.includes(group)));
        if(inside.size>1)throw new Error(`Path is drawn on both sides of #${group.id}`);
        entry.sides.set(group,inside.has(true));
      }
      return entry.sides.get(group);
    }
    // Rotate each point by (weight - side) * angle around the pivot. Paths inside
    // the rotated group are drawn in its frame, so they cancel its rotation.
    bend({group:id,pivot:[cx,cy],weight,affects},degrees) {
      const group=this.part(id),angle=degrees*Math.PI/180;
      for(const entry of this.bendPaths){
        const rotated=this.bendSide(entry,group)?1:0,{xy,write}=this.points(entry.path);
        if(!affects(bounds(xy),rotated))continue;
        let out=null;
        for(let i=0;i<xy.length;i+=2){
          const x=xy[i],y=xy[i+1],a=(weight(x,y)-rotated)*angle;
          if(!a)continue;
          if(!out)out=Array.from(xy);
          const c=Math.cos(a),s=Math.sin(a),dx=x-cx,dy=y-cy;
          out[i]=cx+dx*c-dy*s;out[i+1]=cy+dx*s+dy*c;
        }
        if(out)write(out);
      }
    }
    part(id) { const p=this.parts.get(id); if(!p) throw new Error(`Corc rig missing #${id}`); return p; }
    set(element, key, value) {
      if (typeof element === 'string') element = this.part(element);
      if (!this.original.has(element)) this.original.set(element, new Map());
      const base = this.original.get(element);
      if (!base.has(key)) base.set(key, element.getAttribute(key));
      if (!this.dirty.has(element)) this.dirty.set(element, new Set());
      this.dirty.get(element).add(key);
      element.setAttribute(key, String(value));
    }
    reset() {
      for (const [element, keys] of this.dirty) for (const key of keys) {
        const value=this.original.get(element).get(key);
        if(value===null) element.removeAttribute(key); else element.setAttribute(key,value);
      }
      this.dirty.clear();
      this.pending.clear();
      for(const [parent,nodes] of this.originalOrder)parent.replaceChildren(...nodes);
      this.originalOrder.clear();
    }
    order(parent,nodes) {
      if(typeof parent==='string')parent=this.part(parent);
      if(!this.originalOrder.has(parent))this.originalOrder.set(parent,[...parent.childNodes]);
      parent.replaceChildren(...nodes);
    }
    rotate(id, degrees) {
      if (!degrees) return;
      const pivot=this.part(id).getAttribute('data-pivot');
      if(!pivot) throw new Error(`Missing pivot: ${id}`);
      this.set(id,'transform',`rotate(${degrees.toFixed(4)} ${pivot})`);
    }
    render(p={}) {
      this.reset();
      for(const [key,value] of Object.entries(p)) if(!Number.isFinite(value)) throw new Error(`Invalid pose value: ${key}`);
      const throat=clamp(p.throat||0), mouth=clamp(p.mouth||0);
      if(throat || mouth) this.deformThroat(throat,mouth);
      if(mouth) this.renderMouth(mouth);
      if(p.eyeClose) this.renderBlink(clamp(p.eyeClose));
      if(p.scan || p.lensAttention || p.lensX || p.lensY) this.renderLens(p);
      if(p.eyeX || p.eyeY || (p.irisScale && p.irisScale!==1)) this.renderGaze(p);
      const armPose=p.shoulderLift || p.shoulderYaw || p.shoulderTurn || p.shoulderPitch || p.elbowFlex || p.wrist || p.handTwist || p.handFlex || p.fingerCurl || p.fingerSpread;
      if(p.headTilt && armPose) throw new Error('Head tilt bends the resting robotic arm; it cannot be combined with an arm pose');
      if(p.naturalArm) this.rotate('organic-arm',p.naturalArm);
      // Group rotations move rigid parts cheaply; the bends then rebuild every
      // path near each cut, including throat and mouth paths deformed above.
      if(p.antenna){this.rotate('antenna-motion',p.antenna);this.bend(ANTENNA_BEND,p.antenna)}
      if(p.headTilt){this.rotate('upper-body',p.headTilt);this.bend(HEAD_BEND,p.headTilt)}
      if(p.bodyX || p.bodyY || p.bodyTilt || (p.scaleX && p.scaleX!==1) || (p.scaleY && p.scaleY!==1)){
        this.set('body-motion','transform',`translate(${p.bodyX||0} ${p.bodyY||0}) translate(656 1130) rotate(${p.bodyTilt||0}) scale(${p.scaleX||1} ${p.scaleY||1}) translate(-656 -1130)`);
      }
      if(p.antennaPulse){
        const a=clamp(p.antennaPulse);
        this.set('antenna-light','display','inline');
        this.set('antenna-halo','r',58+22*a);
        this.set('antenna-halo','opacity',.48*a);
        this.set('antenna-bright-core','opacity',.72*a);
      }
      if(p.lensDim) this.set('lens-sleep-shade','opacity',clamp(p.lensDim));
      if(p.antennaDim) this.set('antenna-sleep-shade','opacity',clamp(p.antennaDim));
      if(p.groundShadow){
        const a=clamp(p.groundShadow);
        this.set('motion-ground-shadow','opacity',.15*a);
        this.set('motion-ground-shadow','rx',340-75*a);
        this.set('motion-ground-shadow','ry',18-3*a);
      }
      if(armPose) this.arm3D.render(p);
    }
    deformThroat(throat,mouth) {
      // The jaw drops with the same corner taper as the dark mouth opening, so
      // it can never open wider than the mouth and expose a gap at the corners.
      const lip=this.mouthContour,first=lip[0],last=lip[lip.length-2];
      const corner=x=>x<=first||x>=last?0:Math.pow(Math.sin(Math.PI*(x-first)/(last-first)),1.25);
      // The mouth strip stays on the head above the upper-lip contour; below
      // it, the opening mouth covers the step between strip and jaw.
      const lipY=x=>{let i=2;while(i<lip.length-2&&lip[i]<x)i+=2;const t=clamp((x-lip[i-2])/(lip[i]-lip[i-2]));return lip[i-1]+t*(lip[i+1]-lip[i-1])};
      for(const path of this.warpPaths) {
        const coordinates=this.shape(path).xy,strip=path.getAttribute('data-deform')==='jaw';
        const values=coordinates.map((v,i)=> {
          const x=coordinates[i-i%2], y=coordinates[i-i%2+1];
          if(strip&&(x<=first||x>=last||y<=lipY(x)+.5))return v;
          const side=Math.sin(Math.PI*clamp((x-235)/880));
          const lower=smooth((y-575)/250);
          const jaw=corner(x)*smooth((y-540)/55);
          return i%2 ? y + 82*throat*lower*side + 72*mouth*jaw
            : x + (x-671)*.035*throat*lower;
        });
        this.setPoints(path,values);
      }
    }
    renderMouth(amount) {
      const points=[];const coords=this.mouthContour,first=coords[0],last=coords[coords.length-2];
      for(let i=0;i<coords.length;i+=2)points.push([coords[i],coords[i+1]]);
      const top='M'+points.map(([x,y])=>`${x} ${y}`).join('L');
      const lower=points.map(([x,y])=>[x,y+134*amount*Math.pow(Math.sin(Math.PI*(x-first)/(last-first)),1.25)]);
      const d=top+'L'+lower.reverse().map(([x,y])=>`${x.toFixed(3)} ${y.toFixed(3)}`).join('L')+'Z';
      this.set('mouth-cavity','d',d);this.set('mouth-clip-geometry','d',d);
      this.set('mouth-opening','opacity',smooth(amount*12));
      const bottom=550+134*amount;
      this.set('tongue-skin','d',`M520 ${bottom+24}C552 ${bottom-42} 747 ${bottom-42} 790 ${bottom+24}Z`);
      this.set('mouth-tongue','opacity',.82*smooth(amount));
    }
    renderBlink(amount) {
      const top=292+174*amount,bottom=525-59*amount,curve=8*amount;
      this.set('natural-eyelid','opacity',1);
      this.set('lower-eyelid','opacity',1);
      this.set('natural-eyelid-skin','d',`M260 275H535V${top}C450 ${top+curve} 345 ${top+curve} 260 ${top}Z`);
      this.set('lower-eyelid-skin','d',`M260 ${bottom}C345 ${bottom+curve} 450 ${bottom+curve} 535 ${bottom}V540H260Z`);
      this.set('eyelid-crease-line','d',`M280 ${top}C350 ${top+curve} 450 ${top+curve} 515 ${top}`);
      this.set('eyelid-crease','opacity',smooth(amount*5));
    }
    renderLens(p) {
      const x=p.lensX||0,y=p.lensY||0,focus=clamp(p.focus||0),a=clamp(p.scan||p.lensAttention||0);
      this.set('lens-highlight-clip','clip-path','url(#lens-animation-clip)');
      this.set('lens-highlight-motion','transform',`translate(${x*.55} ${y*.55})`);
      this.set('eye-aperture','opacity',.65*a);
      this.set('lens-focus-motion','transform',`translate(${x} ${y})`);
      this.set('lens-focus-ring','r',24-5*focus);
      this.set('lens-focus-core','r',13-5*focus);
      this.set('scan-highlight','opacity',.16*clamp(p.scan||0));
      this.set('lens-scan-stripe','transform',`translate(${969+(p.scanX||0)} 426)`);
    }
    // The eye is layered for motion at rest (eye white under the iris, a static
    // outline above it), so gaze only moves the iris and nothing switches on.
    renderGaze(p) {
      const x=p.eyeX||0,y=p.eyeY||0,s=p.irisScale||1;
      this.set('iris-motion','transform',`translate(${x} ${y}) translate(415 423) scale(${s}) translate(-415 -423)`);
    }
  }
  CorcRenderer.BENDS={head:HEAD_BEND,antenna:ANTENNA_BEND};
  window.CorcRenderer=CorcRenderer;
})();
