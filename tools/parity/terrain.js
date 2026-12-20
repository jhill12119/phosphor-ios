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
