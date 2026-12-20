// Stage the icon shot. node stage.js preview|render [spp]
// A forest clearing near Islander's spawn point; a concrete P standing in it; two planes overhead; the camera pinned.
const fs = require('fs'), OUT = __dirname + '/out', MODE = process.argv[2] || 'preview', SPP = +(process.argv[3] || 384);
const SZ = MODE === 'render' ? +(process.env.SZ || 2048) : 1024, TOP = 52;   // the editor's top bar: the canvas is the window less 52 px
(async () => {
  const { b, p, errs, wait, X } = await require('./lib.js')(SZ, SZ + TOP, __dirname + '/prof');
  const P = JSON.parse(fs.readFileSync(__dirname + '/p.json', 'utf8'));
  await p.evaluate((P) => { window.__P = P; }, P);
  // 1. let the forest around the spawn point load, then find the spot
  await wait(15000);
  const spot = await X(`(() => {
    const sp = spawnAt(), sun = scene.lights.find(l => l.type === 'dir'), sd = sun.dir || sun.direction;
    const toSun = [-sd[0], -sd[2]], tl = Math.hypot(...toSun); toSun[0] /= tl; toSun[1] /= tl;
    const T = [];
    for (const t of flora.tiles.values()) { if (t.kind !== 't' || !t.data) continue;
      for (let ty = 0; ty < 3; ty++) { const a = t.data[ty]; if (!a) continue; for (let k = 0; k < a.length; k += 8) T.push([t.x0 + a[k], t.z0 + a[k + 2], a[k + 4]]); } }
    const G = new Map(), gk = (x, z) => Math.floor(x / 20) + ',' + Math.floor(z / 20);
    for (const q of T) { const k = gk(q[0], q[1]); if (!G.has(k)) G.set(k, []); G.get(k).push(q); }
    const near = (x, z, r) => { const out = []; for (let j = -Math.ceil(r / 20); j <= Math.ceil(r / 20); j++) for (let i = -Math.ceil(r / 20); i <= Math.ceil(r / 20); i++) { const L = G.get((Math.floor(x / 20) + i) + ',' + (Math.floor(z / 20) + j)); if (L) for (const q of L) if (Math.hypot(q[0] - x, q[1] - z) < r) out.push(q); } return out; };
    const segD = (q, a, b) => { const vx = b[0] - a[0], vz = b[1] - a[1], L2 = vx * vx + vz * vz, t = Math.max(0, Math.min(1, ((q[0] - a[0]) * vx + (q[1] - a[1]) * vz) / L2)); return Math.hypot(q[0] - a[0] - t * vx, q[1] - a[1] - t * vz); };
    const DIST = 20.5; let best = null;
    for (let z = sp.z - 700; z < sp.z + 700; z += 4) for (let x = sp.x - 700; x < sp.x + 700; x += 4) {
      if (near(x, z, 7.5).length) continue;
      const h0 = terr.surfaceAt(x, z); if (!(h0 > wl() + 3)) continue;
      const ring = near(x, z, 45).length; if (ring < 40) continue;
      for (let a = 0; a < 24; a++) {
        const an = a * Math.PI / 12, dx = Math.sin(an), dz = Math.cos(an), cdot = dx * toSun[0] + dz * toSun[1];
        if (cdot < 0.45 || cdot > 0.92) continue;                        // the sun behind the camera, off to one side
        const c = [x + dx * DIST, z + dz * DIST], h1 = terr.surfaceAt(c[0], c[1]);
        if (Math.abs(h1 - h0) > 2.5) continue;
        const L = near((x + c[0]) / 2, (z + c[1]) / 2, DIST / 2 + 6); if (L.some(q => segD(q, [x, z], c) < 4.5)) continue;
        const side = near(c[0], c[1], 30).length;                       // trees around the camera too: in the forest
        const sc = ring + side * 0.7 - Math.abs(h1 - h0) * 4;
        if (!best || sc > best.sc) best = { sc, x, z, h0, c, h1, an, ring, side };
      }
    }
    // the clearing used for the icon (found by the search above on the first run): fixed, so a re-render matches
    if (${JSON.stringify(process.env.SEARCH !== '1')}) { const x = -4256, z = 2768, c = [x, z - DIST]; best = { pinned: true, x, z, h0: terr.surfaceAt(x, z), c, h1: terr.surfaceAt(c[0], c[1]), an: Math.PI }; }
    window.__spot = best; return { best, trees: T.length, sun: sd, toSun };
  })()`);
  console.log('ICON spot', JSON.stringify(spot));
  if (!spot.best) { await b.close(); return; }
  // 2. stand there; the P and two planes; the camera pinned
  const view = await X(`(() => {
    const s = __spot, o = terr.origin;
    player.pos = [s.c[0] - o[0], s.h1 + 0.2, s.c[1] - o[1]]; player.vel = [0, 0, 0];
    const PP = __P, geo = { pos: new Float32Array(PP.pos), nor: new Float32Array(PP.nor), idx: new Uint32Array(PP.idx) };
    const mat = { color: [0.5, 0.495, 0.478], specular: 0.12, shininess: 12 }; mat._hq = { cls: 'concrete', k: 1, size: 2.4 };
    const m = PH.Mesh.fromGeometry(geo, mat); m.castShadow = true;
    const yaw = Math.atan2(s.c[0] - s.x, s.c[1] - s.z) + 0.32;
    window.__icon = (list, ox, oz) => { for (const [Q, w] of (window.__planes || [])) { Q.x = w.x; Q.y = w.y; Q.z = w.z; Q.gearT = 0; Q.onG = false; Q.door = 0; Q.doorWant = 0; } m.position = [s.x - ox, s.h0 - 0.35, s.z - oz]; m.rotation = [0, yaw, 0]; list.push(m); };
    // the camera: 1.6 m up, looking at the P's middle, a little up
    // in world coordinates, so it holds when the world re-centers (terr.origin moves)
    const E = [s.c[0], s.h1 + 1.6, s.c[1]], TG = [s.x, s.h0 + 6.3, s.z];
    const pin = { position: () => [E[0] - terr.origin[0], E[1], E[2] - terr.origin[1]], target: () => [TG[0] - terr.origin[0], TG[1], TG[2] - terr.origin[1]], up: () => [0, 1, 0], fov: () => 48 * Math.PI / 180 };
    for (const k in pin) Object.defineProperty(cam, k, { get: pin[k], set: () => {}, configurable: true });
    return { E, TG, o };
  })()`);
  console.log('ICON view', JSON.stringify(view));
  // the planes: placed along rays through two points high in the frame
  const pl = await X(`(() => {
    const s = __spot, o = terr.origin, sp = spawnAt();
    let aps = []; for (const R of [15000, 40000, 90000]) { aps = ffAirports(sp.x, sp.z, R).filter(a => !a.pl.airport.sfoRw); if (aps.length) break; }
    const apl = aps[0].pl;
    const e = cam.position, f = [cam.target[0] - e[0], cam.target[1] - e[1], cam.target[2] - e[2]], fl = Math.hypot(...f); f.forEach((v, i) => f[i] = v / fl);
    const r = [-f[2], 0, f[0]], rl = Math.hypot(...r); r.forEach((v, i) => r[i] = v / rl);    // the right, in the frame (checked by the preview)
    const u = [r[1] * f[2] - r[2] * f[1], r[2] * f[0] - r[0] * f[2], r[0] * f[1] - r[1] * f[0]];
    const th = Math.tan(cam.fov / 2), out = [];
    const put = (kind, sx, sy, dist, yawOff, roll) => {     // sx, sy in -1..1 of the frame (sy up)
      const d = [0, 1, 2].map(i => f[i] + r[i] * sx * th + u[i] * sy * th), dl = Math.hypot(...d);
      const w = [e[0] + d[0] / dl * dist + o[0], e[1] + d[1] / dl * dist, e[2] + d[2] / dl * dist + o[1]];
      const T = FF_T[kind], make = { a321: apMake, b744: jbMake, a350: bpMake, a380: xsMake }[kind];
      const G = { s: 0, L: 1, t: kind, ref: [w[0] - apl.x, w[2] - apl.z], yaw: 0 };
      const Pq = make(apl, G, 'icon' + kind); Pq.tf = true; Pq.atGate = false;
      Pq.x = w[0]; Pq.y = w[1]; Pq.z = w[2]; Pq.gx = w[0]; Pq.gz = w[2];
      Pq.yaw = Math.atan2(-f[2], f[0]) + yawOff; Pq.pitch = 0.06; Pq.roll = roll; Pq.onG = false; Pq.gearT = 0; Pq.door = 0; Pq.doorWant = 0; Pq.V = 120; Pq.flapT = 0;
      T.list().push(Pq); (window.__planes = window.__planes || []).push([Pq, { x: Pq.x, y: Pq.y, z: Pq.z }]); out.push([kind, w.map(v => Math.round(v)), Math.round(dist)]);
    };
    put('b744', -0.62, 0.78, 520, 1.25, 0.12);
    put('a321', 0.6, 0.74, 380, 1.9, -0.18);
    return out;
  })()`);
  console.log('ICON planes', JSON.stringify(pl));
  await wait(MODE === 'render' ? 30000 : 20000);
  await X(`(() => { for (const el of document.body.children) if (el.tagName !== 'CANVAS' && el.id !== 'hqLens') el.style.display = 'none'; dispatchEvent(new Event('resize')); })()`);
  await wait(1500);
  fs.writeFileSync(OUT + '/preview.jpg', await p.screenshot({ type: 'jpeg', quality: 85 }));
  console.log('ICON canvas', JSON.stringify(await X(`[canvas.width, canvas.height, canvas.getBoundingClientRect().top]`)));
  const chk = await X(`(() => { const L = FF_T.b744.list(), Q = L[L.length - 1]; return [Q.x, Q.y, Q.z, Q.onG, Q.gearT]; })()`);
  console.log('ICON plane after wait', JSON.stringify(chk));
  if (MODE === 'render') {
    await X(`(() => { localStorage.setItem('ow_lens', JSON.stringify({ focal: 0, N: 8, af: true, focusM: 24, shutter: 1 / 250, iso: 100, autoT: true, where: 'device' })); owHQ.openRender(); })()`);
    for (let i = 0; i < 60 && !(await X(`!!document.querySelector('#hqLens [data-shoot]')`)); i++) await wait(1000);
    await wait(1500);
    await X(`document.querySelector('#hqLens [data-shoot]').click()`);
    // passes of at most ROWS rows: the pass size follows the frame time, which a headless page reports badly, and a
    // pass too big for the card's watchdog loses the context
    for (let i = 0; i < 60 && !(await X(`!!hqRender._state()`)); i++) await wait(250);
    await X(`(() => { const s = hqRender._state(); const v = ${+(process.env.ROWS || 48)}; Object.defineProperty(s, 'rows', { get: () => v, set: () => {}, configurable: true }); })()`);
    if (process.env.OUTPX) {   // trace at this size, not the window's: the size setting's restart, by the bounces menu (same value)
      for (let i = 0; i < 60 && !(await X(`!!(hqRender._state() && hqRender._state().acc)`)); i++) await wait(1000);
      await X(`(() => { const s = hqRender._state(); s.size = [${+process.env.OUTPX}, ${+process.env.OUTPX}]; document.querySelector('[data-bn]').dispatchEvent(new Event('change')); return s.acc && [s.acc.w, s.acc.h]; })()`);
    }
    const t0 = Date.now(); let st = null;
    while (Date.now() - t0 < 55 * 60e3) { await wait(20000); st = await X(`(() => { const s = hqRender._state(); return s ? { spp: s.spp, done: !!s.done, err: s.error || '', max: s.maxSpp, lost: engine.gl.isContextLost(), rows: s.rows, row: s.row, acc: s.acc && [s.acc.w, s.acc.h] } : null; })()`); console.log('ICON', JSON.stringify(st), Math.round((Date.now() - t0) / 1000) + 's'); if (!st || st.err || st.done || st.spp >= SPP) break; }
    const u = await p.evaluate(async () => { const bl = await hqRender.workerFrame('image/png'); return await new Promise(r => { const fr = new FileReader(); fr.onload = () => r(fr.result); fr.readAsDataURL(bl); }); });
    fs.writeFileSync(OUT + '/render.png', Buffer.from(u.split(',')[1], 'base64'));
  }
  console.log('errs', JSON.stringify(errs.slice(0, 5)));
  await b.close();
})();
