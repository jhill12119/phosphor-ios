// Phos tests: node tools/phos/test/run.js
//  1. the examples compile for js and swift
//  2. wrong programs fail with the right message, at the right line
//  3. the web runtime, in node with a stand-in game: a boat boarded with E, rowed with W, its HUD, a map drawn,
//     an object's action; noise numbers fixed (Swift's runtime must give the same)
'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const { compile, load } = require('../core/compile');

let pass = 0, fail = 0;
const ok = (c, what) => { if (c) pass++; else { fail++; console.log('FAIL ' + what); } };
const near = (a, b, e = 1e-6) => Math.abs(a - b) <= e;

// ---- 1
const ex = load([path.join(__dirname, '../examples')]);
const res = compile(ex, ['js', 'swift']);
ok(res.out.js.files['phos-out.js'].includes("P.define(\"vehicle\", \"Rowboat\""), 'js has the vehicle');
ok(res.out.swift.files['PhosOut.swift'].includes('enum Isle {'), 'swift has the world natively');
ok(res.out.swift.files['phos-via-js.js'].includes('"Rowboat"'), 'swift sends the vehicle through JS');
ok(!res.out.js.files['phos-out.js'].includes('ph_ph_'), 'no doubled prefixes');

// ---- 2
const bad = [
  ['spaceship X { }', /no kind of declaration called spaceship/, 1],
  ['vehicle V {\n  model: M\n}', /no model called M/, 2],
  ['model M { part a: box(size: [1, 1, 1]) }\nvehicle V {\n  model: M\n}', /needs a seat/, 2],
  ['model M { part a: box(r: 1) }', /a box has no r/, 1],
  ['model M { part a: box(size: [1, 1]) }', /size is a vec3/, 1],
  ['world W {\n  fn height(x: num, z: num) -> num {\n    return "high"\n  }\n}', /returns a text; the function returns a num/, 3],
  ['world W {\n  fn height(x: num, z: num) -> num {\n    let a = 1\n    a = 2\n    return a\n  }\n}', /a can't be changed/, 4],
  ['world W {\n  fn height(x: num, z: num) -> num { return y }\n}', /no y here/, 2],
  ['world W {\n  fn height(x: num, z: num) -> num { return [1, 2] + [1, 2, 3] }\n}', /\+ on a vec2 and a vec3/, 2],
  ['shader S {\n  fn shade(base: vec3, n: vec3, v: vec3, l: vec3, lit: vec3, uv: vec2, time: num) -> vec3 {\n    let s = "x"\n    return lit\n  }\n}', /no text in a shader|returns/, 3],
  ['shader S {\n  fn shade(base: vec3, n: vec3) -> vec3 { return base }\n}', /shade takes/, 2],
  ['shader S {\n  uniform glow: num\n  fn shade(base: vec3, n: vec3, v: vec3, l: vec3, lit: vec3, uv: vec2, time: num) -> vec3 { return lit }\n}', /the engine gives a shader only/, 2],
  ['model M { part a: box(size: [1, 1, 1]) }\nvehicle V {\n  model: M\n  seat s: [0, 0, 0]\n  interact { go: key(1) }\n}', /key takes a text/, 5],
  ['model M { part a: box(size: [1, 1, 1]) }\nvehicle V {\n  model: M\n  seat s: [0, 0, 0]\n  on jump { }\n}', /has no event jump/, 5],
  ['model M { part a: box(size: [1, 1, 1]) }\nvehicle V {\n  model: M\n  seat s: [0, 0, 0]\n  on frame(dt: num) { input.fly = 1 }\n}', /input has no fly/, 5],
  ['ui U {\n  place: "middle"\n}', /one of: top left/, 2],
  ['model M { part a: box(size: [1, 1, 1]) }\nvehicle V {\n  model: M\n  seat s: [0, 0, 0]\n}\nui U {\n  shows: V\n  button b { action: fly }\n}', /V has no action fly/, 8],
  ['thread T { workers: 20 }', /1 to 8/, 1],
  ['world W {\n  fn height(x: num, z: num) -> num {\n    if x { return 1 }\n    return 0\n  }\n}', /a condition is true or false/, 3],
  ['map M {\n  world: Nope\n  fn color(x: num, z: num) -> color { return #fff }\n}', /no world called Nope/, 2],
  ['world W { fn height(x: num, z: num) -> num { return 1 } fn biome() -> num { return 2 } }', /expected a new line or ';'/, 1],
  ['model M {\n  part a: box(size: [1, 1, 1]\n}', /expected "\)" closing the arguments/, 3],
];
for (const [src, re, line] of bad) {
  let msg = null;
  try { compile([{ name: 't.phos', text: src }], ['js']); } catch (e) { if (!e.loc) throw e; msg = e.message; }
  ok(msg && re.test(msg) && msg.startsWith(`t.phos:${line}:`), `bad program: expected ${re} at line ${line}, got ${msg}`);
}

// ---- 3. the runtime, with a stand-in game
const rtSrc = fs.readFileSync(path.join(__dirname, '../runtime/phos-rt.js'), 'utf8');
function el(tag) {
  const e = { tagName: tag, children: [], style: {}, dataset: {}, listeners: {}, textContent: '', firstChild: null,
    appendChild(c) { this.children.push(c); this.firstChild = this.children[0]; c.parent = this; return c; },
    addEventListener(t, f) { (this.listeners[t] = this.listeners[t] || []).push(f); },
    fire(t) { for (const f of this.listeners[t] || []) f({ preventDefault() {} }); } };
  return e;
}
const all = (e, out = []) => { out.push(e); for (const c of e.children) all(c, out); return out; };
const sandbox = { console, Math, Object, Array, String, Number, JSON, Promise, Set, Map, Error, Uint8ClampedArray, globalThis: null };
sandbox.globalThis = sandbox;
sandbox.document = { createElement: el };
vm.createContext(sandbox);
vm.runInContext(rtSrc, sandbox);
vm.runInContext(res.out.js.files['phos-out.js'], sandbox);
const P = sandbox.phos;
ok(P && P.get('vehicle', 'Rowboat'), 'the runtime has the vehicle');
// noise: these numbers are the contract with Swift's runtime (PhosRuntime.swift); change both or neither
const n1 = P.noise(1.25, -3.5, 7), f1 = P.fbm(10.3, 4.7, 5, 1234), h1 = P.hash(3, -4, 9);
ok(near(h1, 0.00013579451479017735, 1e-12), `hash(3, -4, 9) = ${h1}`);
ok(near(n1, 0.3819580124254571, 1e-12), `noise(1.25, -3.5, 7) = ${n1}`);
ok(near(f1, 0.4100471444797702, 1e-12), `fbm(10.3, 4.7, 5, 1234) = ${f1}`);
console.log(`  noise(1.25, -3.5, 7) = ${n1}\n  fbm(10.3, 4.7, 5, 1234) = ${f1}\n  hash(3, -4, 9) = ${h1}`);

const meshes = [];
const PH = { Mesh: { fromGeometry(geo, material) { const m = { geo, material, position: [0, 0, 0], visible: true }; meshes.push(m); return m; } } };
const keys = {};
const ui = el('div');
const player = { pos: [0, 0, 0], vel: [0, 0, 0], yaw: 0 };
P.attach({ PH, keys, touch: null, player, ground: (x, z) => -2, origin: () => [0, 0], uiLayer: ui });
let list = P.frame(1 / 60);
ok(list.length === 6, `meshes: ${list.length} (boat 4, beacon 2)`);
const boat = P.instances.find(i => i.name === 'Rowboat'), beacon = P.instances.find(i => i.name === 'Beacon');
ok(boat.pos[1] === 0, 'the boat floats at the sea (ground under it is lower)');
ok(near(beacon.pos[1], -2), 'the beacon stands on the ground');
// walk up to the boat, press E
player.pos = P.add(boat.pos, [1, 0, 0]);
keys.KeyE = true; P.frame(1 / 60); keys.KeyE = false; P.frame(1 / 60);
ok(P.riding() === boat && boat.driven, 'E boards the boat');
ok(P.rideTick(1 / 60) && near(player.pos[1], 0.6), 'the player sits in the seat');
const hud = all(ui).find(e => e.dataset && e.dataset.phos === 'RowHud');
ok(hud && hud.style.display === 'block', 'the HUD shows while riding');
// row for two seconds
keys.KeyW = true;
const z0 = boat.pos[2];
for (let i = 0; i < 120; i++) P.frame(1 / 60);
keys.KeyW = false;
ok(boat.speed > 1 && boat.pos[2] < z0 - 1, `rowing moves it forward (-z): speed ${boat.speed.toFixed(2)}, moved ${(z0 - boat.pos[2]).toFixed(2)} m`);
const label = all(hud).find(e => e.dataset && e.dataset.name === 'speed');
ok(label && /^\d+ km\/h$/.test(label.textContent), `the speed label: ${label && label.textContent}`);
const bar = all(hud).find(e => e.dataset && e.dataset.name === 'effort');
ok(bar && /%$/.test(bar.firstChild.style.width), `the bar: ${bar && bar.firstChild.style.width}`);
// steer: D turns it
keys.KeyD = true; const h0 = boat.heading; for (let i = 0; i < 30; i++) P.frame(1 / 60); keys.KeyD = false;
ok(boat.heading > h0, 'D steers');
// LEAVE on the HUD gets out
const leave = all(hud).find(e => e.dataset && e.dataset.name === 'leave');
leave.fire('click');
ok(!P.riding() && !boat.driven, 'LEAVE gets out');
P.frame(1 / 60);
ok(hud.style.display === 'none', 'the HUD hides');
// the beacon: walk up, E toggles its lamp
player.pos = P.add(beacon.pos, [1, 0, 0]);
P.frame(1 / 60);
const lamp = meshes.find(m => m.material.shading === 'custom');
ok(lamp && /vec3 shade\(/.test(lamp.material.customFS), 'the lamp uses the shader');
keys.KeyE = true; P.frame(1 / 60); keys.KeyE = false; P.frame(1 / 60);
ok(beacon.lit === false && lamp.material.emissive.every(x => x === 0), 'E turns the beacon off');
ok(P.errors.length === 0, 'no errors in handlers: ' + P.errors.join('; '));
// the map, drawn (no workers in node: on the main thread)
P.renderMap('IsleMap').then(m => {
  ok(m.size === 512 && m.data.length === 512 * 512 * 4, 'the map has its pixels');
  const px = (i, j) => Array.from(m.data.slice((j * 512 + i) * 4, (j * 512 + i) * 4 + 4));
  const mid = px(256, 256), edge = px(0, 0);
  ok(edge[2] > edge[0], `the corner is sea: ${edge}`);
  console.log(`  map: middle ${mid}, corner ${edge}`);
  done();
}).catch(e => { ok(false, 'map: ' + e.message); done(); });

function done() {
  console.log(`${pass} passed, ${fail} failed`);
  process.exitCode = fail ? 1 : 0;
}
