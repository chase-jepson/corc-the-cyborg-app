/* CommandOS bridge for the Corc runtime. Our own file, outside the vendored set.
   One inline SVG, inserted once by the host page; one controller; Swift calls the methods below with
   allowlisted names. It posts to Swift only when the active name or the paused flag changes, plus an
   `ended` event when a one-shot finishes on its own. Never one message per frame. */
(() => {
 'use strict';
 const NAME = /^[a-z][a-z-]{0,31}$/;
 const post = message => {
  try { window.webkit.messageHandlers.corc.postMessage(message); } catch (error) { /* no host: ignore */ }
 };
 window.addEventListener('error', event => post({type: 'error', message: String(event.message)}));
 window.addEventListener('unhandledrejection', event => post({type: 'error', message: String(event.reason)}));

 const svg = document.querySelector('#corc svg');
 if (!svg) { post({type: 'error', message: 'no inline svg'}); return; }
 // Our framing and our own accessible name. Wave and Arm Stretch reach past the right edge; this viewBox never clips.
 svg.setAttribute('viewBox', '-176 0 1664 1199');
 svg.removeAttribute('width');
 svg.removeAttribute('height');
 svg.removeAttribute('aria-labelledby');
 svg.setAttribute('role', 'img');
 svg.setAttribute('aria-label', 'Corc');
 for (const child of Array.from(svg.children)) {
  if (child.localName === 'title' || child.localName === 'desc') child.remove();
 }

 const definitions = window.CorcAnimationDefinitions;
 let commanded = 0;
 let lastName = null;
 let lastPaused = false;
 const controller = new window.CorcAnimationController(svg, state => {
  if (state.activeName !== lastName || state.paused !== lastPaused) {
   const previous = lastName;
   const endedByItself = commanded === 0 && state.activeName === null && previous !== null;
   lastName = state.activeName;
   lastPaused = state.paused;
   post({type: 'state', activeName: state.activeName, paused: state.paused});
   if (endedByItself) post({type: 'ended', name: previous});
  }
 });
 controller.setPlaybackMode('reset');

 const command = action => { commanded += 1; try { return action(); } finally { commanded -= 1; } };
 const usable = name => typeof name === 'string' && NAME.test(name) && definitions[name] && definitions[name].enabled;

 window.CorcBridge = {
  names: () => Object.keys(definitions).map(name => ({name, kind: definitions[name].kind, enabled: !!definitions[name].enabled})),
  play(name) {
   if (!usable(name)) { command(() => controller.stopAnimation()); post({type: 'fallback', name: String(name)}); return false; }
   command(() => controller.playAnimation(name));
   return true;
  },
  stop() { command(() => controller.stopAnimation()); },
  pause() { command(() => controller.pause()); },
  resume() { command(() => controller.resume()); },
  seek(ms) { command(() => controller.seek(Number(ms) || 0)); },
  state: () => controller.state,
  teardown() { command(() => controller.stopAnimation()); },
 };
 post({type: 'ready', animations: window.CorcBridge.names()});
})();
