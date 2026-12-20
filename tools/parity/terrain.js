// Prints terrain samples from the web game's own terrain.js, for comparing with the Swift port.
const T = require(require('path').resolve(process.argv[2]));
const C = T.core;
const pts = [];
let r = 12345;
const rnd = () => { r = (Math.imul(r, 1103515245) + 12345) >>> 0; return r / 4294967296; };
for (let i = 0; i < 400; i++) pts.push([-3700 + (rnd() - 0.5) * 40000, 2500 + (rnd() - 0.5) * 40000]);
for (let i = 0; i < 100; i++) pts.push([-3700 + (rnd() - 0.5) * 4000, 2500 + (rnd() - 0.5) * 4000]);
const seed = 20261121;
for (const [mode, isl] of [['isl', { x: -3700, z: 2500 }], ['land', null]]) {
  const h = C.makeHeight(seed, isl), b = C.makeBiome(seed, false), out = [0, 0, 0, 0];
  for (const [x, z] of pts) { const y = h(x, z); b(x, z, y, out); console.log(mode, x.toFixed(3), z.toFixed(3), y.toFixed(6), out[0].toFixed(6), out[1].toFixed(6), out[2].toFixed(6)); }
  const n = C.buildNode(h, -3712, 2496, 64, 32, b);
  let s = 0; for (let i = 0; i < n.pos.length; i++) s += n.pos[i] * ((i % 7) + 1); for (let i = 0; i < n.idx.length; i++) s += n.idx[i] % 13;
  console.log(mode, 'node', n.pos.length, n.idx.length, s.toFixed(1));
}
// trees and grass (flora.js placement) on tiles round the spawn
if (process.argv[3]) {
  const F = require(require('path').resolve(process.argv[3])).floraCore(C);
  const h = C.makeHeight(seed, { x: -3700, z: 2500 }), b = C.makeBiome(seed, false), lv = [0, 760, 560];
  const sum = a => { let s = 0; for (let i = 0; i < a.length; i++) s += a[i] * ((i % 5) + 1); return s; };
  for (let j = -3; j <= 3; j++) for (let i = -3; i <= 3; i++) {
    const x0 = (Math.floor(-3700 / 128) + i * 5) * 128, z0 = (Math.floor(2500 / 128) + j * 5) * 128;
    const t = F.trees(h, b, x0, z0, 128, 7, lv, seed);
    console.log('flora', 'trees', x0, z0, t.map(a => a.length / 8).join(','), t.map(sum).reduce((p, q) => p + q, 0).toFixed(1));
  }
  for (let j = -2; j <= 2; j++) for (let i = -2; i <= 2; i++) {
    const x0 = (Math.floor(-3700 / 32) + i * 3) * 32, z0 = (Math.floor(2500 / 32) + j * 3) * 32;
    const g = F.grass(h, b, x0, z0, 32, 0.9, lv, seed);
    console.log('flora', 'grass', x0, z0, g.length / 8, sum(g).toFixed(1));
  }
}
