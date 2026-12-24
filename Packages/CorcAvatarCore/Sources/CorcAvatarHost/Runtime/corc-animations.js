/* Animation poses are pure functions of time. Values are consumed by CorcRenderer. */
(() => {
 const clamp=(x,a=0,b=1)=>Math.min(b,Math.max(a,x));
 const ease=x=>{x=clamp(x);return x*x*(3-2*x)};
 const pulse=(t,a,b,c)=>t<a||t>c?0:t<b?ease((t-a)/(b-a)):1-ease((t-b)/(c-b));
 const wave=(t,period)=>Math.sin(2*Math.PI*t/period);
 const blinkShape=(t,double=false)=>double?Math.max(pulse(t,.08,.18,.33),pulse(t,.42,.50,.64)):pulse(t,.08,.18,.33);
 const talkShape=ms=>{const beats=[[300,.78],[230,.36],[360,.95],[270,.55],[180,0],[320,.83],[260,.42],[370,.9],[560,0]];let pos=ms%beats.reduce((sum,b)=>sum+b[0],0);for(const [duration,peak] of beats){if(pos<duration)return peak*Math.pow(Math.sin(Math.PI*pos/duration),2);pos-=duration}return 0};
 const envelope=(t,d,edge=450)=>ease(t/edge)*(1-ease((t-d+edge)/edge));
 const blinkAt=(t,start)=>pulse(t,start,start+110,start+280);
 const reach=a=>({shoulderLift:-15*a,shoulderYaw:40*a,shoulderPitch:35*a,
  shoulderTurn:100*a,elbowFlex:6*a+12*Math.sin(Math.PI*a),
  handTwist:-155*a,handFlex:-65*Math.sin(Math.PI*a),fingerCurl:8*a,fingerSpread:3*a});
 const animations={
  talking:{kind:'continuous',duration:2850,render:t=>{const a=talkShape(t);return {mouth:a,throat:a*.44}}},
  listening:{kind:'continuous',duration:3600,render:t=>{
   const a=envelope(t,3600,550),nod=pulse(t,1550,1810,2200);
   return {headTilt:(-2.2+.7*nod)*a,eyeX:-13*a,eyeY:3*a,
    lensX:-11*a,lensY:3*a,lensAttention:.45*a,focus:.35*a,
    eyeClose:.08*a+.82*blinkAt(t,2500),throat:.045*a};
  }},
  thinking:{kind:'continuous',duration:4200,render:t=>{
   const a=envelope(t,4200,650),idea=pulse(t,2200,2700,3450);
   return {headTilt:1.6*a,eyeX:12*a,eyeY:-16*a,lensX:10*a,lensY:-11*a,
    lensAttention:.55*a,focus:(.35+.25*idea)*a,eyeClose:.24*a,
    antenna:-1.2*a,antennaPulse:.35*idea,throat:.035*a};
  }},
  'reading-lens':{kind:'continuous',duration:2600,render:t=>{
   const envelope=ease(t/300)*(1-ease((t-2250)/350));
   const scan=t<1150?ease(t/1150):t<1450?1:1-ease((t-1450)/900);
   return {lensX:(-24+48*scan)*envelope,lensY:7*wave(t,2600)*envelope,focus:(.25+.6*ease((t-1050)/250)*(1-ease((t-1650)/350)))*envelope,scan:envelope,scanX:-65+130*scan};
  }},
  processing:{kind:'continuous',duration:3600,render:t=>{
   const a=envelope(t,3600,400),s=wave(t,1200);
   return {lensX:14*s*a,lensY:7*wave(t+300,1200)*a,focus:(.5+.25*wave(t,1800))*a,
    scan:.72*a,scanX:46*s,lensAttention:a,antennaPulse:(.18+.42*s*s)*a,
    eyeClose:.12*a,throat:.025*a};
  }},
  blink:{kind:'one-shot',duration:780,render:t=>({eyeClose:t<80?0:t<180?ease((t-80)/100):t<220?1:t<370?1-ease((t-220)/150):0})},
  happy:{kind:'one-shot',duration:2000,render:t=>{
   const a=ease((t-80)/350)*(1-ease((t-1350)/550));
   const bounce=pulse(t,150,420,750)+.65*pulse(t,800,1000,1280);
   return {mouth:.38*a,eyeClose:.18*a,throat:.18*a,headTilt:-1.1*a,
    scaleY:1+.019*bounce,scaleX:1-.007*bounce,antenna:1.4*bounce};
  }},
  surprised:{kind:'one-shot',duration:1650,render:t=>{
   const a=ease((t-60)/160)*(1-ease((t-850)/650));
   return {mouth:.62*a,irisScale:1-.13*a,headTilt:1.5*a,throat:.18*a,
    scaleY:1+.022*a,scaleX:1-.009*a,antenna:-3.5*a,
    antennaPulse:.5*pulse(t,90,260,580),lensAttention:.65*a,focus:.65*a};
  }},
  confused:{kind:'continuous',duration:3600,render:t=>{
   const a=envelope(t,3600,500),side=pulse(t,0,650,1700)-.85*pulse(t,1550,2150,3150);
   return {headTilt:3.1*side,eyeX:-11*side,eyeY:3*a,lensX:-10*side,lensY:3*a,
    lensAttention:.45*a,focus:.55*a,antenna:-2.3*side,
    eyeClose:.12*a+.85*Math.max(blinkAt(t,2490),blinkAt(t,2800))};
  }},
  yawn:{kind:'one-shot',duration:3400,render:t=>{
   const open=ease((t-240)/1000)*(1-ease((t-1950)/900));
   const eyes=ease((t-100)/550)*(1-ease((t-2650)/500));
   return {mouth:.92*open,eyeClose:.94*eyes,throat:.25*open,
    scaleY:1+.015*open,headTilt:-1.2*open,antenna:1.6*open};
  }},
  idle:{kind:'continuous',duration:6400,render:t=>{
   const a=envelope(t,6400,450),breath=(.5-.5*Math.cos(2*Math.PI*t/3200))*a;
   const glance=pulse(t,3150,3750,4400);
   return {scaleY:1+.006*breath,throat:.065*breath,
    eyeClose:Math.max(blinkAt(t,1700),blinkAt(t,4870)),eyeX:6*glance,
    antenna:.7*wave(t,3200)*a};
  }},
  settle:{kind:'one-shot',duration:1900,render:t=>{
   const a=pulse(t,80,650,1550),recover=pulse(t,1320,1550,1810);
   return {bodyX:-9*a,headTilt:-1.6*a+.4*recover,scaleY:1-.028*a,
    scaleX:1+.018*a,throat:.06*a,eyeClose:.38*pulse(t,250,650,1050)};
  }},
  'arm-stretch':{kind:'one-shot',duration:2600,render:t=>{
   const a=.72*ease(t/700)*(1-ease((t-1850)/750));
   return {...reach(a),wrist:-14*a+18*pulse(t,800,1300,1850),
    fingerCurl:8*a-7*pulse(t,850,1300,1850)};
  }},
  wave:{kind:'one-shot',duration:2450,render:t=>{
   const lift=t<650?ease(t/650):t<1750?1:1-ease((t-1750)/700);
   const greeting=ease((t-750)/100)*(1-ease((t-1550)/100));
   // Keep the established lift and joint anchors. Present the original hand
   // more upright, then give two complete wrist cycles while the arm holds.
   const present=ease((lift-.35)/.65);
   return {shoulderLift:-15*lift,shoulderYaw:40*lift,shoulderPitch:35*lift,
    shoulderTurn:100*lift,elbowFlex:10*lift+12*Math.sin(Math.PI*lift),
    handTwist:-155*lift,handFlex:-65*Math.sin(Math.PI*lift)-15*present,
    wrist:-24*present+18*wave(t-750,450)*greeting*lift,
    fingerCurl:2*lift,fingerSpread:0};
  }},
  'tiny-hop':{kind:'one-shot',duration:1500,render:t=>{
   const crouch=pulse(t,0,230,360),flight=t<=260||t>=840?0:Math.pow(Math.sin(Math.PI*(t-260)/580),1.1);
   const land=pulse(t,840,940,1280);
   return {bodyY:-34*flight,scaleY:1-.045*crouch+.008*flight-.055*land,
    scaleX:1+.026*crouch-.015*flight+.035*land,headTilt:.6*crouch-.9*flight+.9*land,
    throat:.06*land,groundShadow:flight};
  }},
  notification:{kind:'one-shot',duration:2600,render:t=>{
   const a=envelope(t,2600,450),alert=Math.max(pulse(t,100,270,590),pulse(t,650,820,1180));
   const nod=pulse(t,1200,1450,1800);
   return {antennaPulse:.95*alert,antenna:-1.5*alert,headTilt:-1.2*nod,
    lensAttention:.7*a,focus:.72*a,lensX:7*a,eyeX:7*a,
    eyeClose:.9*blinkAt(t,1900),throat:.04*nod};
  }},
  // One entry, followed by a closed-eye breathing loop. The controller wraps
  // at loopStart, so sleeping does not wake up at every cycle boundary.
  sleep:{kind:'continuous',duration:5600,loopStart:1000,render:t=>{
   const enter=ease(t/700),phase=Math.max(0,t-1000)/4600;
   const breath=.5-.5*Math.cos(2*Math.PI*phase);
   return {eyeClose:enter,lensDim:.78*enter,antennaDim:.72*enter,
    headTilt:1.15*enter,scaleY:1+.007*breath,throat:(.035+.07*breath)*enter};
  }},
  'inflate-throat':{kind:'one-shot',duration:1500,render:t=>({throat:t<500?ease(t/500):t<900?1:1-ease((t-900)/600)})}
 };
 for(const definition of Object.values(animations)) definition.enabled=true;
 window.CorcAnimationDefinitions=animations;
})();
