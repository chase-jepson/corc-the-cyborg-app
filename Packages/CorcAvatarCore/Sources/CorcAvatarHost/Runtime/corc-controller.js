/* Central playback clock. One requestAnimationFrame at most. */
(() => {
 const clamp=(n,a,b)=>Math.min(b,Math.max(a,n));
 class CorcAnimationController {
  constructor(svg,onChange=()=>{}) {
   this.renderer=new window.CorcRenderer(svg);this.definitions=window.CorcAnimationDefinitions;this.onChange=onChange;
   this.activeName=null;this.playbackMode='replay';this.speed=1;this.size=200;this.position=0;this.paused=false;
   this.rafId=null;this.lastNow=null;this.generation=0;this.notify();
  }
  get duration(){return this.activeName?this.definitions[this.activeName].duration:0}
  get state(){return {activeName:this.activeName,playbackMode:this.playbackMode,speed:this.speed,size:this.size,position:Math.min(this.position,this.duration),duration:this.duration,paused:this.paused}}
  notify(){this.onChange(this.state)}
  cancelFrame(){this.generation++;if(this.rafId!==null)cancelAnimationFrame(this.rafId);this.rafId=null;this.lastNow=null}
  schedule(){if(!this.activeName||this.paused||this.rafId!==null)return;const token=this.generation;this.rafId=requestAnimationFrame(now=>{if(token!==this.generation)return;this.rafId=null;this.tick(now)})}
  renderPosition(){
   if(!this.activeName){this.renderer.reset();this.notify();return}
   const def=this.definitions[this.activeName];
   if(def.kind==='one-shot'&&this.position>=def.duration){this.renderer.reset();this.notify();return}
   this.renderer.render(def.render(this.position,0));this.notify();
  }
  playAnimation(name){
   if(!this.definitions[name])throw new Error(`Unknown animation: ${name}`);
   if(!this.definitions[name].enabled)throw new Error(`Animation awaiting traced-rig integration: ${name}`);
   this.stopAnimation();this.activeName=name;this.position=0;this.paused=false;this.renderer.reset();this.notify();this.schedule();
  }
  stopAnimation(){this.cancelFrame();this.activeName=null;this.position=0;this.paused=false;this.renderer.reset();this.notify()}
  resetToNeutral(){this.stopAnimation()}
  tick(now){
   if(!this.activeName||this.paused)return;
   if(this.lastNow===null)this.lastNow=now;
   else this.position+=(now-this.lastNow)*this.speed;
   this.lastNow=now;
   const def=this.definitions[this.activeName];
   if(def.kind==='one-shot'){
    if(this.playbackMode==='reset'&&this.position>=def.duration){this.stopAnimation();return}
    if(this.playbackMode==='replay'&&this.position>=def.duration+250)this.position%=def.duration+250;
   }else if(this.position>=def.duration){
    const start=def.loopStart||0;
    this.position=start+(this.position-start)%(def.duration-start);
   }
   this.renderPosition();this.schedule();
  }
  setPlaybackMode(mode){if(mode!=='reset'&&mode!=='replay')throw new Error(`Unknown playback mode: ${mode}`);this.playbackMode=mode;if(this.activeName&&mode==='reset'&&this.position>=this.duration){this.stopAnimation();return}this.notify()}
  setAnimationSpeed(speed){this.speed=clamp(Number(speed)||1,.25,2.5);this.notify()}
  setAvatarSize(size){const allowed=[64,100,150,200,300,400];if(!allowed.includes(Number(size)))throw new Error(`Unsupported avatar size: ${size}`);this.size=Number(size);this.renderer.svg.style.height=`${this.size}px`;this.notify()}
  pause(){if(!this.activeName||this.paused)return;this.paused=true;this.cancelFrame();this.notify()}
  resume(){if(!this.activeName||!this.paused)return;this.paused=false;this.lastNow=null;this.notify();this.schedule()}
  seek(ms){if(!this.activeName)return;this.position=clamp(Number(ms)||0,0,this.duration);this.lastNow=null;this.renderPosition();if(!this.paused)this.schedule()}
 }
 window.CorcAnimationController=CorcAnimationController;
})();
