/* Phos web runtime (window.phos): what phos-out.js plugs into, and how it plugs into the game.
 *
 * Load order: phosphor.js, the game, then phos-rt.js, then phos-out.js. The game calls, once it has a scene:
 *   phos.attach(game)      game: { PH, keys, touch, player, ground(x, z), origin(), uiLayer }
 * and each frame:
 *   phos.frame(dt) -> meshes             (put them in the scene with the terrain's, as owBuild.frame's are)
 *   phos.rideTick(dt, f, s) -> bool      (true while the player rides a Phos vehicle: the game skips walking)
 *
 * Conventions: meters, radians (the language turns deg into radians), seconds. A model's front is -z, as the
 * player's: forward(h) = [-sin h, 0, -cos h]. Positions in a .phos file are world positions; the runtime turns
 * them into the scene's (world minus the terrain's origin).
 */
(function (global) {
'use strict';

// ---- the pure part: math, vectors, noise. Also the start of every worker thread (PURE.toString()), so it must
// not reach outside itself.
function PURE(P) {
  const isA = Array.isArray;
  const map2 = (a, b, f) => isA(a) ? (isA(b) ? a.map((x, i) => f(x, b[i])) : a.map(x => f(x, b))) : (isA(b) ? b.map(y => f(a, y)) : f(a, b));
  P.add = (a, b) => map2(a, b, (x, y) => x + y);
  P.sub = (a, b) => map2(a, b, (x, y) => x - y);
  P.mul = (a, b) => map2(a, b, (x, y) => x * y);
  P.div = (a, b) => map2(a, b, (x, y) => x / y);
  P.neg = (a) => a.map(x => -x);
  P.vec = (n, ...a) => a.slice(0, n);
  P.splat = (x, n) => new Array(n).fill(x);
  P.dot = (a, b) => a.reduce((s, x, i) => s + x * b[i], 0);
  P.length = (a) => Math.sqrt(P.dot(a, a));
  P.distance = (a, b) => P.length(P.sub(a, b));
  P.normalize = (a) => { const l = P.length(a) || 1; return a.map(x => x / l); };
  P.cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  const each = (f) => (a, ...r) => isA(a) ? a.map((x, i) => f(x, ...r.map(y => isA(y) ? y[i] : y))) : f(a, ...r);
  for (const k of ['sin', 'cos', 'tan', 'asin', 'acos', 'atan', 'sqrt', 'exp', 'log', 'abs', 'floor', 'ceil', 'round', 'sign']) P[k] = each(Math[k]);
  P.pow = each(Math.pow);
  P.min = each(Math.min); P.max = each(Math.max);
  P.fract = each(x => x - Math.floor(x));
  P.mod = each((a, b) => a - b * Math.floor(a / b));
  P.clamp = each((x, lo, hi) => Math.min(Math.max(x, lo), hi));
  P.mix = (a, b, t) => isA(a) || isA(b) || isA(t) ? map2(P.sub(b, a), t, (d, k) => d * k).map((x, i) => (isA(a) ? a[i] : a) + x) : a + (b - a) * t;
  P.step = each((e, x) => x < e ? 0 : 1);
  P.smoothstep = (e0, e1, x) => { const f = (x) => { const t = Math.min(Math.max((x - e0) / (e1 - e0), 0), 1); return t * t * (3 - 2 * t); }; return isA(x) ? x.map(f) : f(x); };
  P.range = (a, b) => { const r = []; for (let i = a; i < b; i++) r.push(i); return r; };
  P.pairs = (o) => isA(o) ? o.map((v, i) => [i, v]) : Object.entries(o);
  // noise: an integer hash of the cell and seed (the same numbers in Swift's runtime), smoothed between cells
  P.hash = (ix, iz, s) => {
    let h = (Math.imul(ix | 0, 374761393) + Math.imul(iz | 0, 668265263) + Math.imul(s | 0, 1440662683)) | 0;
    h = Math.imul(h ^ (h >>> 13), 1274126177);
    return ((h ^ (h >>> 16)) >>> 0) / 4294967296;
  };
  P.noise = (x, z, s) => {
    const ix = Math.floor(x), iz = Math.floor(z), fx = x - ix, fz = z - iz;
    const ux = fx * fx * (3 - 2 * fx), uz = fz * fz * (3 - 2 * fz);
    const a = P.hash(ix, iz, s), b = P.hash(ix + 1, iz, s), c = P.hash(ix, iz + 1, s), d = P.hash(ix + 1, iz + 1, s);
    return a + (b - a) * ux + (c - a) * uz + (a - b - c + d) * ux * uz;
  };
  P.fbm = (x, z, oct, s) => {
    let a = 0.5, t = 0, n = 0;
    for (let k = 0; k < Math.min(oct, 8); k++) { t += a * P.noise(x, z, s + k); n += a; x *= 2; z *= 2; a *= 0.5; }
    return t / n;
  };
  P.forward = (h) => [-Math.sin(h), 0, -Math.cos(h)];
  return P;
}

const P = PURE({});
P.version = '0.1';
P.kinds = {};
P.order = [];
P.define = (kind, name, def) => { (P.kinds[kind] = P.kinds[kind] || {})[name] = Object.assign({ kind, name }, def); P.order.push(def); };
P.get = (kind, name) => (P.kinds[kind] || {})[name];
P.time = 0;
P.player = { position: [0, 0, 0], riding: false };
P.errors = [];
let pureSrc = '';
P.pureSource = (s) => { pureSrc += s + '\n'; };
let game = null, isReady = false, spawned = false;
P.ready = () => { isReady = true; };

// an error in a .phos handler is reported once (by its text) and the frame goes on
const seen = new Set();
function guard(where, f) {
  try { return f(); } catch (e) {
    const t = `${where}: ${e && e.message || e}`;
    if (!seen.has(t)) { seen.add(t); P.errors.push(t); console.error('phos: ' + t); }
  }
}

// ---- threads: a pool of workers each started with PURE and every pure function; jobs go to the least busy
class Pool {
  constructor(name, n) {
    this.name = name; this.jobs = new Map(); this.seq = 0; this.workers = [];
    if (typeof Worker === 'undefined' || typeof Blob === 'undefined') return;   // no workers (a test): main thread
    const src = `const P = (${PURE.toString()})({});\n${pureSrc}\n` +
      `onmessage = (e) => { const q = e.data; let r, err = null;
        try {
          if (q.map) { const n = q.size, ext = q.ext, f = self[q.color], px = new Uint8ClampedArray(n * n * 4);
            for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
              const c = f((i + 0.5) / n * ext - ext / 2, (j + 0.5) / n * ext - ext / 2), o = (j * n + i) * 4;
              px[o] = c[0] * 255; px[o + 1] = c[1] * 255; px[o + 2] = c[2] * 255; px[o + 3] = (c[3] == null ? 1 : c[3]) * 255; }
            r = px; }
          else r = self[q.fn].apply(null, q.args);
        } catch (x) { err = String(x && x.message || x); }
        postMessage({ id: q.id, r, err }, r && r.buffer ? [r.buffer] : []); };`;
    const url = URL.createObjectURL(new Blob([src], { type: 'application/javascript' }));
    for (let i = 0; i < n; i++) {
      const w = new Worker(url); w.busy = 0;
      w.onmessage = (e) => { const j = this.jobs.get(e.data.id); if (!j) return; this.jobs.delete(e.data.id); w.busy--; e.data.err ? j.no(new Error(e.data.err)) : j.ok(e.data.r); };
      this.workers.push(w);
    }
  }
  run(q) {
    if (!this.workers.length) return Promise.resolve().then(() => mainRun(q));
    const w = this.workers.reduce((a, b) => b.busy < a.busy ? b : a);
    const id = ++this.seq;
    return new Promise((ok, no) => { this.jobs.set(id, { ok, no }); w.busy++; w.postMessage(Object.assign({ id }, q)); });
  }
}
function mainRun(q) {
  if (q.map) {
    const n = q.size, ext = q.ext, f = fnByName(q.color), px = new Uint8ClampedArray(n * n * 4);
    for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
      const c = f((i + 0.5) / n * ext - ext / 2, (j + 0.5) / n * ext - ext / 2), o = (j * n + i) * 4;
      px[o] = c[0] * 255; px[o + 1] = c[1] * 255; px[o + 2] = c[2] * 255; px[o + 3] = (c[3] == null ? 1 : c[3]) * 255;
    }
    return px;
  }
  return fnByName(q.fn).apply(null, q.args);
}
// a pure function by its output name (Isle$height): phos-out.js defines them in its own scope, and lists them
function fnByName(n) {
  const [decl, fn] = n.split('$');
  const d = P.get('world', decl) || P.get('map', decl);
  if (d && d.fns && d.fns[fn]) return d.fns[fn];
  if (d && fn === 'color' && d.colorFn) return d.colorFn;
  throw new Error(`no pure function ${n}`);
}
const pools = new Map();
P.thread = (name) => {
  if (!name) return null;
  if (!pools.has(name)) { const d = P.get('thread', name); pools.set(name, new Pool(name, d ? d.workers : 1)); }
  return pools.get(name);
};
// a map's pixels (RGBA), drawn on its thread: Promise<{ size, data }>
P.renderMap = (name) => {
  const m = P.get('map', name); if (!m) return Promise.reject(new Error(`no map ${name}`));
  const w = P.get('world', m.world);
  const q = { map: true, size: m.size, ext: w ? w.size : 1000, color: m.color };
  const pool = P.thread(m.runs);
  return (pool ? pool.run(q) : Promise.resolve().then(() => mainRun(q))).then(data => ({ size: m.size, data }));
};
// a world's pure function, called on the main thread (P.world('Isle').height(x, z))
P.world = (name) => { const w = P.get('world', name); return w && w.fns; };

// ---- geometry for model parts: { pos, nor, uv, idx }, the engine's own format
function geoBox(sx, sy, sz) {
  const pos = [], nor = [], uv = [], idx = [];
  const F = [[[1, 0, 0], [0, 0, -1], [0, 1, 0]], [[-1, 0, 0], [0, 0, 1], [0, 1, 0]], [[0, 1, 0], [1, 0, 0], [0, 0, -1]],
             [[0, -1, 0], [1, 0, 0], [0, 0, 1]], [[0, 0, 1], [1, 0, 0], [0, 1, 0]], [[0, 0, -1], [-1, 0, 0], [0, 1, 0]]];
  const h = [sx / 2, sy / 2, sz / 2];
  for (const [n, u, v] of F) {
    const b = pos.length / 3;
    for (const [a, c] of [[-1, -1], [1, -1], [1, 1], [-1, 1]]) {
      for (let k = 0; k < 3; k++) pos.push((n[k] + u[k] * a + v[k] * c) * h[k]);
      nor.push(...n); uv.push((a + 1) / 2, (c + 1) / 2);
    }
    idx.push(b, b + 1, b + 2, b, b + 2, b + 3);
  }
  return { pos, nor, uv, idx };
}
// a cylinder or cone along y, centered (its middle at its place), with caps
function geoCyl(r0, r1, h, seg = 20) {
  const pos = [], nor = [], uv = [], idx = [];
  const slope = (r0 - r1) / h;
  for (let i = 0; i <= seg; i++) {
    const a = i / seg * Math.PI * 2, c = Math.cos(a), s = Math.sin(a), l = Math.hypot(1, slope);
    pos.push(c * r0, -h / 2, s * r0, c * r1, h / 2, s * r1);
    nor.push(c / l, slope / l, s / l, c / l, slope / l, s / l);
    uv.push(i / seg, 0, i / seg, 1);
    if (i < seg) { const b = i * 2; idx.push(b, b + 1, b + 3, b, b + 3, b + 2); }
  }
  for (const [y, r, ny] of [[-h / 2, r0, -1], [h / 2, r1, 1]]) {
    if (r <= 0) continue;
    const c0 = pos.length / 3; pos.push(0, y, 0); nor.push(0, ny, 0); uv.push(0.5, 0.5);
    for (let i = 0; i <= seg; i++) { const a = i / seg * Math.PI * 2; pos.push(Math.cos(a) * r, y, Math.sin(a) * r); nor.push(0, ny, 0); uv.push(0.5 + Math.cos(a) / 2, 0.5 + Math.sin(a) / 2); }
    for (let i = 0; i < seg; i++) ny > 0 ? idx.push(c0, c0 + 2 + i, c0 + 1 + i) : idx.push(c0, c0 + 1 + i, c0 + 2 + i);
  }
  return { pos, nor, uv, idx };
}
function geoSphere(r, seg = 20, ring = 14) {
  const pos = [], nor = [], uv = [], idx = [];
  for (let j = 0; j <= ring; j++) for (let i = 0; i <= seg; i++) {
    const t = j / ring * Math.PI, p = i / seg * Math.PI * 2, n = [Math.sin(t) * Math.cos(p), Math.cos(t), Math.sin(t) * Math.sin(p)];
    pos.push(n[0] * r, n[1] * r, n[2] * r); nor.push(...n); uv.push(i / seg, j / ring);
  }
  for (let j = 0; j < ring; j++) for (let i = 0; i < seg; i++) { const a = j * (seg + 1) + i, b = a + seg + 1; idx.push(a, a + 1, b, a + 1, b + 1, b); }
  return { pos, nor, uv, idx };
}
function geoPlane(sx, sz) { return { pos: [-sx / 2, 0, -sz / 2, sx / 2, 0, -sz / 2, sx / 2, 0, sz / 2, -sx / 2, 0, sz / 2], nor: [0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0], uv: [0, 0, 1, 0, 1, 1, 0, 1], idx: [0, 2, 1, 0, 3, 2] }; }
P.geometry = (p) => {
  switch (p.shape) {
    case 'box': return geoBox(...p.size);
    case 'sphere': return geoSphere(p.r);
    case 'cylinder': return geoCyl(p.r, p.r, p.h);
    case 'cone': return geoCyl(p.r, 0, p.h);
    case 'plane': return geoPlane(p.size[0], p.size[1]);
  }
  return null;   // mesh(url:) loads through the engine (game.loadModel), when the game gives one
};

// ---- 4x4 matrices, column-major as the engine's (M4)
const M = {
  mul(a, b) { const o = new Array(16); for (let c = 0; c < 4; c++) for (let r = 0; r < 4; r++) { let s = 0; for (let k = 0; k < 4; k++) s += a[k * 4 + r] * b[c * 4 + k]; o[c * 4 + r] = s; } return o; },
  t(x, y, z) { return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, x, y, z, 1]; },
  rx(a) { const c = Math.cos(a), s = Math.sin(a); return [1, 0, 0, 0, 0, c, s, 0, 0, -s, c, 0, 0, 0, 0, 1]; },
  ry(a) { const c = Math.cos(a), s = Math.sin(a); return [c, 0, -s, 0, 0, 1, 0, 0, s, 0, c, 0, 0, 0, 0, 1]; },
  rz(a) { const c = Math.cos(a), s = Math.sin(a); return [c, s, 0, 0, -s, c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]; },
  s(x, y, z) { return [x, 0, 0, 0, 0, y, 0, 0, 0, 0, z, 0, 0, 0, 0, 1]; },
};
P.M = M;

// ---- instances: vehicles and objects in the world
const REACH = 4;                 // m: how near the player must be for a key or button to reach an instance
const instances = [];
let riding = null;               // { inst, seat }
function toScene(w) { const o = game && game.origin ? game.origin() : [0, 0]; return [w[0] - o[0], w[1], w[2] - o[1]]; }
function surfaceY(inst, x, z) {
  const on = inst.def.moves || (inst.def.place && inst.def.place.on) || 'ground';
  if (on === 'water') return Math.max(0, game.ground ? game.ground(x, z) : 0);
  if (on === 'air') return null;
  return game.ground ? game.ground(x, z) : 0;
}
function makeInstance(def, k) {
  const self = { def, kind: def.kind, name: def.name, pos: [0, 0, 0], heading: 0, driven: false, physics: def.physics || {}, input: {}, parts: {}, meshes: [], near: false };
  Object.assign(self, def.state(self));
  for (const a of def.interact || []) self.input[a.name] = 0;
  self.fn = {}; for (const [n, f] of Object.entries(def.fn || {})) self.fn[n] = (...a) => f(self, ...a);
  self.move = (by) => { self.pos = P.add(self.pos, by); settle(self); };
  self.moveTo = (to) => { self.pos = toScene(to); settle(self); };
  self.turnTo = (h) => { self.heading = h; };
  self.enter = (seat) => { if (!def.seats || !def.seats[seat]) return; if (riding) riding.inst.driven = false; riding = { inst: self, seat }; self.driven = true; P.player.riding = true; fire(self, 'enter'); };
  self.exit = () => {
    if (!riding || riding.inst !== self) return;
    riding = null; self.driven = false; P.player.riding = false;
    // step out beside it, on the ground
    const side = [Math.cos(self.heading) * 2, 0, -Math.sin(self.heading) * 2];
    if (game.player) { const p = P.add(self.pos, side); p[1] = (game.ground ? game.ground(p[0], p[2]) : p[1]) + 1; game.player.pos = p; if (game.player.vel) game.player.vel = [0, 0, 0]; }
    fire(self, 'exit');
  };
  // where it starts: its place (world), spread apart when there are several
  const pl = def.place || {};
  const at = pl.near ? pl.near.slice() : (game.player ? P.add(game.player.pos, [3 + k * 4, 0, 0]) : [0, 0, 0]);
  if (pl.near && (pl.spread || k)) { const a = k * 2.4; at[0] += Math.cos(a) * (pl.spread || 4) * k; at[2] += Math.sin(a) * (pl.spread || 4) * k; }
  self.pos = pl.near ? toScene(at) : at;
  settle(self);
  buildMeshes(self);
  return self;
}
function settle(inst) { const y = surfaceY(inst, inst.pos[0], inst.pos[2]); if (y != null) inst.pos[1] = y; }
function buildMeshes(inst) {
  const PH = game.PH;
  for (const p of inst.def.parts || []) {
    const geo = P.geometry(p);
    if (!geo || !PH) continue;
    const c = p.color || [0.8, 0.8, 0.8, 1];
    const mat = { color: c.slice(0, 3), emissive: p.glow ? c.slice(0, 3).map(x => x * p.glow) : [0, 0, 0], unlit: !!p.unlit };
    if (p.metallic != null) mat.metallic = p.metallic;
    if (p.roughness != null) mat.roughness = p.roughness;
    const sh = p.shader && P.get('shader', p.shader);
    if (sh) { mat.shading = 'custom'; mat.customFS = sh.glsl; mat.custom = p.custom || [0, 0, 0, 0]; }
    const mesh = PH.Mesh.fromGeometry(geo, mat);
    mesh._phos = inst;
    const local = M.mul(M.mul(M.mul(M.mul(M.t(...(p.at || [0, 0, 0])), M.rz((p.turn || [0, 0, 0])[2])), M.ry((p.turn || [0, 0, 0])[1])), M.rx((p.turn || [0, 0, 0])[0])), M.s(...(p.scale || [1, 1, 1])));
    // the whole transform: the instance's place and heading, then the part's own
    Object.defineProperty(mesh, 'matrix', { get: () => M.mul(M.mul(M.t(...inst.pos), M.ry(inst.heading)), local) });
    // position: the engine's culling and sorting read it
    Object.defineProperty(mesh, 'position', { get: () => P.add(inst.pos, rotY(p.at || [0, 0, 0], inst.heading)), set() {} });
    const st = { glow: p.glow || 0, visible: true, color: c.slice() };
    inst.parts[p.name] = {
      get glow() { return st.glow; }, set glow(v) { st.glow = v; mesh.material.emissive = st.color.slice(0, 3).map(x => x * v); },
      get visible() { return st.visible; }, set visible(v) { st.visible = !!v; mesh.visible = !!v; },
      get color() { return st.color; }, set color(v) { st.color = v.slice(); mesh.material.color = v.slice(0, 3); this.glow = st.glow; },
      at: p.at || [0, 0, 0], turn: p.turn || [0, 0, 0],
    };
    inst.meshes.push(mesh);
  }
}
const rotY = (v, h) => { const c = Math.cos(h), s = Math.sin(h); return [v[0] * c + v[2] * s, v[1], -v[0] * s + v[2] * c]; };
function fire(inst, ev, ...a) { const f = inst.def.on && inst.def.on[ev]; if (f) guard(`${inst.name} on ${ev}`, () => f(inst, ...a)); }

// ---- input: each action's value this frame, and its press (0 -> on)
const prevKeys = {}, pressed = new Set();
function inputValue(inp) {
  const keys = game.keys || {}, touch = game.touch && game.touch.enabled ? game.touch.state : null;
  switch (inp.type) {
    case 'key': return keys[inp.args[0]] ? 1 : 0;
    case 'button': return pressed.has('button:' + inp.args[0]) || held.has(inp.args[0]) ? 1 : 0;
    case 'stick': {
      if (!touch) return 0;
      const [stick, ax] = inp.args[0].split('.'), v = touch[stick];
      if (!v) return 0;
      const x = ax === 'x' ? v[0] : -v[1];        // stick y is screen down; up is +1
      return Math.abs(x) > 0.08 ? x : 0;
    }
    case 'axis': return inputValue(inp.args[1]) - inputValue(inp.args[0]);
  }
  return 0;
}
function pressOf(inp) {
  switch (inp.type) {
    case 'key': return (game.keys || {})[inp.args[0]] && !prevKeys[inp.args[0]];
    case 'button': return pressed.has('button:' + inp.args[0]);
    case 'axis': return pressOf(inp.args[0]) || pressOf(inp.args[1]);
  }
  return false;
}
// on-screen buttons for the actions of what the player can reach (and what they ride), held while pressed
const held = new Set();
let btnBar = null;
function buttons(target) {
  if (!game.uiLayer || typeof document === 'undefined') return;
  const want = [];
  if (target) for (const a of target.def.interact || []) for (const i of a.inputs) if (i.type === 'button') want.push(i.args[0]);
  const sig = want.join('|');
  if (btnBar && btnBar._sig === sig) return;
  if (!btnBar) {
    btnBar = document.createElement('div'); btnBar.id = 'phosButtons';
    Object.assign(btnBar.style, { position: 'absolute', right: '16px', bottom: '120px', display: 'flex', flexDirection: 'column', gap: '8px', zIndex: 20 });
    game.uiLayer.appendChild(btnBar);
  }
  btnBar._sig = sig; btnBar.textContent = '';
  for (const label of [...new Set(want)]) {
    const b = document.createElement('button'); b.textContent = label;
    Object.assign(b.style, BTN);
    b.addEventListener('pointerdown', (e) => { e.preventDefault(); held.add(label); pressed.add('button:' + label); });
    const up = () => held.delete(label);
    b.addEventListener('pointerup', up); b.addEventListener('pointercancel', up); b.addEventListener('pointerleave', up);
    btnBar.appendChild(b);
  }
}
const BTN = { background: '#38b6f5', color: '#fff', border: 'none', borderRadius: '6px', padding: '10px 16px', font: '600 14px system-ui, sans-serif', touchAction: 'none' };
P.act = (inst) => (action) => { if (inst) fire(inst, action, 1); };

// ---- each frame
function spawn() {
  spawned = true;
  for (const kind of ['vehicle', 'object']) for (const def of Object.values(P.kinds[kind] || {})) {
    for (let k = 0; k < (def.count || 1); k++) { const inst = makeInstance(def, k); instances.push(inst); fire(inst, 'spawn'); }
  }
  for (const def of Object.values(P.kinds.ui || {})) uiBuild(def);
}
let lastNow = 0;
P.frame = (dt) => {
  if (!game || !isReady) return [];
  // no dt given: the time since the last frame, at most 0.1 s (a stall does not throw things across the map)
  if (dt == null) { const now = typeof performance !== 'undefined' ? performance.now() : Date.now(); dt = lastNow ? Math.min((now - lastNow) / 1000, 0.1) : 1 / 60; lastNow = now; }
  if (!spawned) spawn();
  P.time += dt;
  const pp = game.player ? game.player.pos : [0, 0, 0];
  P.player.position = pp;
  // what the player's input goes to: what they ride, else the nearest within reach
  let target = riding ? riding.inst : null;
  if (!target) {
    let best = REACH;
    for (const i of instances) { const d = P.distance([i.pos[0], 0, i.pos[2]], [pp[0], 0, pp[2]]); if (d < best) { best = d; target = i; } }
  }
  buttons(target);
  for (const inst of instances) {
    const d = P.distance([inst.pos[0], 0, inst.pos[2]], [pp[0], 0, pp[2]]);
    if (inst.kind === 'object') { const n = d < REACH; if (n !== inst.near) { inst.near = n; fire(inst, n ? 'near' : 'far'); } }
    for (const a of inst.def.interact || []) {
      const near = a.inputs.find(i => i.type === 'near');
      if (inst === target) {
        let v = 0; for (const i of a.inputs) { const x = inputValue(i); if (Math.abs(x) > Math.abs(v)) v = x; }
        inst.input[a.name] = v;
        if (a.inputs.some(pressOf)) fire(inst, a.name, v || 1);
      } else inst.input[a.name] = 0;
      if (near) { const inside = d < near.args[0]; if (inside && !inst['_in_' + a.name]) fire(inst, a.name, 1); inst['_in_' + a.name] = inside; }
    }
    fire(inst, 'frame', dt);
  }
  for (const k of Object.keys(game.keys || {})) prevKeys[k] = game.keys[k];
  pressed.clear();
  uiFrame();
  const out = [];
  for (const i of instances) for (const m of i.meshes) out.push(m);
  return out;
};
// while riding: the player sits in the seat and the game skips walking
P.rideTick = (dt) => {
  if (!riding || !game || !game.player) return false;
  const inst = riding.inst, seat = inst.def.seats[riding.seat];
  game.player.pos = P.add(inst.pos, rotY(seat, inst.heading));
  if (game.player.vel) game.player.vel = [0, 0, 0];
  return true;
};
P.riding = () => riding ? riding.inst : null;
P.instances = instances;

// ---- UI: page elements, rebuilt never; texts and bars updated when they change
const uis = [];
function uiBuild(def) {
  if (typeof document === 'undefined' || !game.uiLayer) return;
  const root = document.createElement('div');
  root.className = 'phos-ui'; root.dataset.phos = def.name;
  const [v, h] = def.place.split(' ');
  const pos = { position: 'absolute', display: 'none', zIndex: 20, pointerEvents: 'auto', font: '600 15px system-ui, sans-serif', color: '#fff' };
  if (v === 'top') pos.top = '16px'; else if (v === 'bottom') pos.bottom = '16px'; else { pos.top = '50%'; pos.transform = 'translateY(-50%)'; }
  if (h === 'left' || def.place === 'center left') pos.left = '16px'; else if (h === 'right' || def.place === 'center right') pos.right = '16px';
  else { pos.left = '50%'; pos.transform = (pos.transform || '') + ' translateX(-50%)'; }
  Object.assign(root.style, pos);
  const live = [];
  const make = (n) => {
    const tag = n.type === 'button' ? 'button' : n.type === 'image' ? 'img' : 'div';
    const el = document.createElement(tag);
    if (n.name) el.dataset.name = n.name;
    const st = n.style || {};
    if (n.type === 'row' || n.type === 'column') Object.assign(el.style, { display: 'flex', flexDirection: n.type === 'row' ? 'row' : 'column', alignItems: 'center', gap: (st.gap != null ? st.gap : 8) + 'px' });
    if (n.type === 'label') Object.assign(el.style, { padding: '6px 10px', background: 'rgba(0,0,0,0.55)', borderRadius: '6px', whiteSpace: 'nowrap' });
    if (n.type === 'button') Object.assign(el.style, BTN);
    if (n.type === 'bar') { Object.assign(el.style, { width: (st.width || 120) + 'px', height: (st.height || 8) + 'px', background: 'rgba(0,0,0,0.55)', borderRadius: '4px', overflow: 'hidden' }); el.appendChild(document.createElement('div')); Object.assign(el.firstChild.style, { height: '100%', width: '0%', background: '#38b6f5' }); }
    if (n.type === 'spacer') el.style.flex = '1';
    if (n.type === 'image' && st.src) el.src = st.src;
    if (st.color) el.style.color = css(st.color);
    if (st.background) el.style.background = css(st.background);
    if (st.size) el.style.fontSize = st.size + 'px';
    if (n.type === 'bar' && st.color) el.firstChild.style.background = css(st.color);
    if (n.action || n.tap) el.addEventListener('click', () => { const s = ui.self; if (n.action && s) fire(s, n.action, 1); if (n.tap) guard(`${def.name} tap`, () => n.tap(s)); });
    if (n.text || n.value || n.visible) live.push({ n, el, last: {} });
    for (const c of n.children || []) el.appendChild(make(c));
    return el;
  };
  for (const c of def.children) root.appendChild(make(c));
  game.uiLayer.appendChild(root);
  const ui = { def, root, live, self: null, shown: false };
  uis.push(ui);
}
const css = (c) => `rgba(${Math.round(c[0] * 255)}, ${Math.round(c[1] * 255)}, ${Math.round(c[2] * 255)}, ${c[3] == null ? 1 : c[3]})`;
const forced = new Map();       // show(name) / hide(name) from code
P.showUI = (n) => forced.set(n, true);
P.hideUI = (n) => forced.set(n, false);
function uiFrame() {
  for (const ui of uis) {
    const d = ui.def;
    let self = null, on = true;
    if (d.shows) {
      self = riding && riding.inst.name === d.shows ? riding.inst : null;
      if (!self) { const pp = P.player.position; self = instances.find(i => i.name === d.shows && i.kind === 'object' && i.near) || null; }
      on = !!self;
    }
    if (forced.has(d.name)) on = forced.get(d.name);
    if (on && d.visible) on = !!guard(`${d.name} visible`, () => d.visible(self));
    ui.self = self;
    if (on !== ui.shown) { ui.shown = on; ui.root.style.display = on ? 'block' : 'none'; }
    if (!on) continue;
    for (const L of ui.live) {
      if (L.n.text) { const t = guard(`${d.name} text`, () => String(L.n.text(self))); if (t !== L.last.text) { L.last.text = t; if (L.n.type === 'button' || L.n.type === 'label') L.el.textContent = t; } }
      if (L.n.value) { const v = guard(`${d.name} value`, () => L.n.value(self)); if (v !== L.last.value) { L.last.value = v; if (L.el.firstChild) L.el.firstChild.style.width = Math.round(Math.min(Math.max(v, 0), 1) * 100) + '%'; } }
      if (L.n.visible) { const v = !!guard(`${d.name} visible`, () => L.n.visible(self)); if (v !== L.last.visible) { L.last.visible = v; L.el.style.display = v ? '' : 'none'; } }
    }
  }
}

P.attach = (g) => { game = g; return P; };
P.PURE = PURE;
global.phos = P;
})(typeof window !== 'undefined' ? window : globalThis);
