import {it,expect} from 'vitest';
import {installWebKitZoomScrollByFix} from '../src/appEntry';
import {trackScrollbarHover} from '../src/scrollbarHover';
it('reveals on edge proximity even when the event targets outside the scroller; hides on leaving',()=>{
 const scroller=document.createElement('div');scroller.className='scroll';document.body.append(scroller);
 Object.defineProperties(scroller,{clientHeight:{value:500},scrollHeight:{value:2000}});
 scroller.getBoundingClientRect=()=>({left:100,right:800,top:50,bottom:550,width:700,height:500,x:100,y:50,toJSON(){}});
 const stop=trackScrollbarHover();
 const thumb=document.querySelector<HTMLElement>('.transcript-scroll-thumb')!;
 const move=(x:number,y:number)=>document.dispatchEvent(new MouseEvent('pointermove',{clientX:x,clientY:y,bubbles:true}));
 expect(thumb.hidden).toBe(true);
 move(775,250);expect(thumb.hidden).toBe(false);expect(thumb.style.left).toBe('789px');
 expect(thumb.style.height).toBe('123px');
 expect(thumb.classList.contains('hovered')).toBe(false);
 move(793,100);expect(thumb.classList.contains('hovered')).toBe(true);
 move(775,100);expect(thumb.classList.contains('hovered')).toBe(false);
 scroller.scrollTop=1500;scroller.dispatchEvent(new Event('scroll'));
 expect(thumb.style.top).toBe('423px');
 move(400,250);expect(thumb.hidden).toBe(false); // stays visible briefly after scrolling
 expect(thumb.style.maskImage).toContain('linear-gradient');
 move(775,250);window.dispatchEvent(new Event('blur'));expect(thumb.hidden).toBe(true);
 stop();expect(thumb.isConnected).toBe(false);scroller.remove();
});
it('keeps drag sensitivity stable when virtualization changes scroll height',()=>{
 const scroller=document.createElement('div');scroller.className='scroll';document.body.append(scroller);
 let height=2000;
 Object.defineProperties(scroller,{clientHeight:{value:500},scrollHeight:{get:()=>height}});
 scroller.getBoundingClientRect=()=>({left:100,right:800,top:50,bottom:550,width:700,height:500,x:100,y:50,toJSON(){}});
 const stop=trackScrollbarHover();const thumb=document.querySelector<HTMLElement>('.transcript-scroll-thumb')!;
 thumb.setPointerCapture=()=>{};thumb.hasPointerCapture=()=>false;
 const pointer=(target:EventTarget,type:string,y:number)=>{
  const event=new MouseEvent(type,{clientX:795,clientY:y,button:0,bubbles:true});
  Object.defineProperty(event,'pointerId',{value:1});target.dispatchEvent(event);
 };
 pointer(document,'pointermove',100);pointer(thumb,'pointerdown',100);
 pointer(document,'pointermove',110);const first=scroller.scrollTop;
 height=4000;
 pointer(document,'pointermove',120);expect(scroller.scrollTop).toBeCloseTo(first*2);
 pointer(document,'pointerup',120);stop();scroller.remove();
});
it('ends track above floating .dock and reaches true bottom even when virtualized height grows mid-drag',()=>{
 const wrap=document.createElement('div');
 const scroller=document.createElement('div');scroller.className='scroll';
 const dock=document.createElement('div');dock.className='dock';
 wrap.append(scroller,dock);document.body.append(wrap);
 let height=2000;
 Object.defineProperties(scroller,{clientHeight:{value:500},scrollHeight:{get:()=>height}});
 scroller.getBoundingClientRect=()=>({left:100,right:800,top:50,bottom:550,width:700,height:500,x:100,y:50,toJSON(){}});
 dock.getBoundingClientRect=()=>({left:100,right:800,top:450,bottom:550,width:700,height:100,x:100,y:450,toJSON(){}});
 const stop=trackScrollbarHover();const thumb=document.querySelector<HTMLElement>('.transcript-scroll-thumb')!;
 thumb.setPointerCapture=()=>{};thumb.hasPointerCapture=()=>false;
 const pointer=(target:EventTarget,type:string,y:number)=>{
  const event=new MouseEvent(type,{clientX:795,clientY:y,button:0,bubbles:true});
  Object.defineProperty(event,'pointerId',{value:1});target.dispatchEvent(event);
 };
 pointer(document,'pointermove',60);pointer(thumb,'pointerdown',60);
 height=5000; // VirtualTurns expands unmeasured tail turns mid-drag
 pointer(document,'pointermove',446); // top of floating .dock (450 - 4)
 expect(scroller.scrollTop).toBe(4500);
 expect(parseFloat(thumb.style.top)+parseFloat(thumb.style.height)).toBeLessThanOrEqual(447);
 pointer(document,'pointerup',446);stop();wrap.remove();
});
it('ignores inline .md.md-compact turns so descender overhang never draws a phantom mid-page divider line',()=>{
 const scroller=document.createElement('div');scroller.className='scroll';
 const turnMd=document.createElement('div');turnMd.className='md md-compact';turnMd.style.overflowY='visible';
 scroller.append(turnMd);document.body.append(scroller);
 Object.defineProperties(scroller,{clientHeight:{value:600},scrollHeight:{value:600}});
 scroller.getBoundingClientRect=()=>({left:0,right:1200,top:40,bottom:640,width:1200,height:600,x:0,y:40,toJSON(){}});
 Object.defineProperties(turnMd,{clientHeight:{value:1400},scrollHeight:{value:1404}});
 turnMd.getBoundingClientRect=()=>({left:240,right:760,top:-200,bottom:1200,width:520,height:1400,x:240,y:-200,toJSON(){}});
 const stop=trackScrollbarHover();
 const thumb=document.querySelector<HTMLElement>('.transcript-scroll-thumb')!;
 document.dispatchEvent(new MouseEvent('pointermove',{clientX:752,clientY:300,bubbles:true}));
 expect(thumb.hidden).toBe(true);
 stop();scroller.remove();
});

it('keeps the grabbed point under the pointer when the viewport shrinks mid-drag', () => {
 const scroller = document.createElement('div');
 scroller.className = 'scroll';
 document.body.append(scroller);
 let viewport = 500;
 Object.defineProperties(scroller, {clientHeight: {get: () => viewport}, scrollHeight: {value: 2000}});
 scroller.getBoundingClientRect = () => new DOMRect(100, 50, 700, viewport);
 const stop = trackScrollbarHover();
 try {
  const thumb = document.querySelector<HTMLElement>('.transcript-scroll-thumb')!;
  thumb.setPointerCapture = () => {};
  const pointer = (target: EventTarget, type: string, y: number) => {
   const event = new MouseEvent(type, {clientX: 795, clientY: y, button: 0, bubbles: true});
   Object.defineProperty(event, 'pointerId', {value: 1});
   target.dispatchEvent(event);
  };
  pointer(document, 'pointermove', 100);
  const centerY = () => parseFloat(thumb.style.top) + parseFloat(thumb.style.height) / 2;
  pointer(thumb, 'pointerdown', centerY());
  viewport = 300;
  pointer(document, 'pointermove', 160);
  expect(centerY()).toBeCloseTo(160);
 } finally {
  stop();
  scroller.remove();
 }
});

it('routes instant Element.scrollBy through scrollTop/scrollLeft on WebKit while delegating smooth scrolls', () => {
 let smoothCalls = 0;
 const proto = {
  scrollBy(this: { scrollLeft: number; scrollTop: number }, opts?: ScrollToOptions | number) {
   if (opts && typeof opts === 'object' && opts.behavior === 'smooth') smoothCalls++;
   else throw new Error('unexpected native instant scrollBy');
  },
 } as { scrollBy: typeof Element.prototype.scrollBy };
 installWebKitZoomScrollByFix(proto, true);
 installWebKitZoomScrollByFix(proto, true);
 const box = { scrollLeft: 10, scrollTop: 500, scrollBy: proto.scrollBy };
 box.scrollBy({ left: 0, top: -180, behavior: 'instant' });
 expect(box.scrollTop).toBe(320);
 box.scrollBy(5, -20);
 expect(box.scrollLeft).toBe(15);
 expect(box.scrollTop).toBe(300);
 box.scrollBy({ top: -50, behavior: 'smooth' });
 expect(smoothCalls).toBe(1);
});

it('accumulates subpixel scrollBy deltas on integer-quantized WebKit textarea scrollTop', () => {
 const proto = {
  scrollBy() {},
  scrollTo() {},
 } as unknown as { scrollBy: typeof Element.prototype.scrollBy; scrollTo: typeof Element.prototype.scrollTo };
 installWebKitZoomScrollByFix(proto, true);
 let quantizedTop = 100;
 const ta = {
  scrollLeft: 0,
  clientHeight: 200,
  scrollHeight: 600,
  get scrollTop() {
   return quantizedTop;
  },
  set scrollTop(v: number) {
   quantizedTop = Math.max(0, Math.min(400, Math.round(v)));
  },
  scrollBy: proto.scrollBy,
  scrollTo: proto.scrollTo,
 };
 ta.scrollBy({ top: -0.35, behavior: 'instant' });
 expect(ta.scrollTop).toBe(100);
 ta.scrollBy({ top: -0.35, behavior: 'instant' });
 expect(ta.scrollTop).toBe(99);
 ta.scrollBy({ top: -0.35, behavior: 'instant' });
 expect(ta.scrollTop).toBe(99);
 ta.scrollBy({ top: -0.35, behavior: 'instant' });
 expect(ta.scrollTop).toBe(99);
 ta.scrollBy({ top: -0.35, behavior: 'instant' });
 expect(ta.scrollTop).toBe(98);
 ta.scrollBy({ top: 0.6, behavior: 'instant' });
 expect(ta.scrollTop).toBe(99);
});

it('upgrades orb-webview-host document-start __orbZoomSafe shim to accumulate subpixel scrollBy deltas', () => {
 let smoothCalls = 0;
 const nativeBy = function (this: { scrollLeft: number; scrollTop: number }, opts?: ScrollToOptions | number) {
  if (opts && typeof opts === 'object' && opts.behavior === 'smooth') smoothCalls++;
  else throw new Error('unexpected native instant scrollBy');
 } as typeof Element.prototype.scrollBy;
 // Simulate host_view.c zoom_scroll_guard_js injected at WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START:
 const hostShim = function (this: { scrollLeft: number; scrollTop: number }, a?: ScrollToOptions | number, b?: number) {
  if (typeof a === 'number') {
   if (a) this.scrollLeft += a;
   if (b) this.scrollTop += b;
   return;
  }
  if (a && typeof a === 'object' && a.behavior !== 'smooth') {
   if (a.left) this.scrollLeft += a.left;
   if (a.top) this.scrollTop += a.top;
   return;
  }
  if (a !== undefined) (nativeBy as (this: unknown, opts?: ScrollToOptions) => void).call(this, a);
 } as typeof Element.prototype.scrollBy & { __orbZoomSafe?: boolean };
 hostShim.__orbZoomSafe = true;
 const proto = { scrollBy: hostShim, scrollTo() {} } as unknown as {
  scrollBy: typeof Element.prototype.scrollBy;
  scrollTo: typeof Element.prototype.scrollTo;
 };
 installWebKitZoomScrollByFix(proto, true);
 expect((proto.scrollBy as { __orbZoomSafe?: boolean }).__orbZoomSafe).toBe(true);
 expect((proto.scrollBy as { __orbSubpixelScrollSafe?: boolean }).__orbSubpixelScrollSafe).toBe(true);
 let quantizedTop = 100;
 const ta = {
  scrollLeft: 0,
  clientHeight: 200,
  scrollHeight: 600,
  get scrollTop() {
   return quantizedTop;
  },
  set scrollTop(v: number) {
   quantizedTop = Math.max(0, Math.min(400, Math.round(v)));
  },
  scrollBy: proto.scrollBy,
  scrollTo: proto.scrollTo,
 };
 for (let i = 0; i < 5; i++) ta.scrollBy({ top: -0.35, behavior: 'instant' });
 expect(ta.scrollTop).toBe(98);
 ta.scrollBy({ top: -40, behavior: 'smooth' });
 expect(smoothCalls).toBe(1);
});
