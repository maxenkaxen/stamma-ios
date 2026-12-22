// Kör med Node. Falsk klocka, rityta och start av appen.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

let time=0, minutes=0, launches=0, strokes=0, callback=null;
const events={}, canvasEvents={}, documentEvents={};
function numbers(...values) { assert.ok(values.every(Number.isFinite)); }
const ctx={
    arc:numbers, moveTo:numbers, lineTo:numbers, quadraticCurveTo:numbers, fillRect:numbers, translate:numbers,
    stroke() { ++strokes; }, fill() {}, fillText() {}, beginPath() {}, save() {}, restore() {},
    createRadialGradient(...args) { numbers(...args); return {addColorStop(){}}; }
};
const register=dest=>(name,fn)=>{ dest[name]=fn; };
const canvas={getContext:()=>ctx,addEventListener:register(canvasEvents)};
const document={hidden:false,getElementById:()=>canvas,addEventListener:register(documentEvents)};
const context={
    document,window:{addEventListener:register(events)},
    Date:class extends Date { constructor(){super(2026,1,1,0,minutes,0);} },
    performance:{now:()=>time},
    requestAnimationFrame(fn) { callback=fn; return 1; },
    cancelAnimationFrame() { callback=null; },
    setTimeout(fn) { fn(); },
    tizen:{application:{ launch(id,ok) { assert.equal(id,'se.butlern.charm'); ++launches; ok(); } }}
};
vm.runInNewContext(fs.readFileSync(path.join(__dirname,'../urtavla/clock.js'),'utf8'),context);
for (minutes=0; minutes<1440; minutes+=7) {
    callback(time+=500);
    callback(time+=600);
}
assert.ok(strokes>2000);
canvasEvents.click();
assert.equal(launches,1);
events.ambientmodechanged({detail:{ambientMode:true}});
assert.equal(callback,null);
const before=strokes;
events.timetick();
assert.equal(strokes-before,4);
canvasEvents.click();
assert.equal(launches,1);
events.ambientmodechanged({detail:{ambientMode:false}});
assert.ok(callback);
document.hidden=true;
documentEvents.visibilitychange();
assert.equal(callback,null);
canvasEvents.click();
assert.equal(launches,1);
console.log('OK: dygn, start av Butlern, viloläge, minutbyte och dold skärm');
