// The concrete P: a 2D letter (stem + bowl with a rounded counter) extruded and rounded, meshed by surface nets
// from its signed distance field. Units meters; the letter stands on y=0, its face toward +z, centered on x.
// Usage: node pgeo.js [cell] > p.json
const cell = +(process.argv[2] || 0.06);
const Hh = 12, DEPTH = 3.2, R3 = 0.38;              // letter height, thickness, edge rounding
// rounded box, per-corner radii r = [tr, br, tl, bl]   (Inigo Quilez's sdRoundBox)
function rbox(px, py, cx, cy, hx, hy, r) {
  px -= cx; py -= cy;
  let rr = px > 0 ? (py > 0 ? r[0] : r[1]) : (py > 0 ? r[2] : r[3]);
  const qx = Math.abs(px) - hx + rr, qy = Math.abs(py) - hy + rr;
  return Math.min(Math.max(qx, qy), 0) + Math.hypot(Math.max(qx, 0), Math.max(qy, 0)) - rr;
}
// the letter in 2D (x 0..8.4, y 0..12)
function p2(x, y) {
  const stem = rbox(x, y, 1.6, 6, 1.6, 6, [0.25, 0.25, 0.35, 0.35]);
  const bowl = rbox(x, y, 4.2, 8.4, 4.2, 3.6, [3.6, 3.6, 0.35, 0.25]);
  const hole = rbox(x, y, 4.35, 8.4, 1.25, 1.2, [1.2, 1.2, 0.5, 0.5]);
  return Math.max(Math.min(stem, bowl), -hole);
}
const X0 = 4.2;   // centered
function sdf(x, y, z) {
  const d = p2(x + X0, y), w = Math.abs(z) - DEPTH / 2;
  // the 2D shape shrunk by R3, extruded, then grown back round: every edge a quarter round of R3
  const a = d + R3, b = w + R3;
  return Math.min(Math.max(a, b), 0) + Math.hypot(Math.max(a, 0), Math.max(b, 0)) - R3;
}
const B = [[-4.6, 4.6], [-0.4, 12.4], [-2, 2]];
const N = B.map(([a, b]) => Math.ceil((b - a) / cell) + 1);
const at = (i, j, k) => [B[0][0] + i * cell, B[1][0] + j * cell, B[2][0] + k * cell];
const F = new Float32Array(N[0] * N[1] * N[2]), id = (i, j, k) => (k * N[1] + j) * N[0] + i;
for (let k = 0; k < N[2]; k++) for (let j = 0; j < N[1]; j++) for (let i = 0; i < N[0]; i++) { const p = at(i, j, k); F[id(i, j, k)] = sdf(p[0], p[1], p[2]); }
// surface nets: one vertex per cell the surface crosses (the mean of its edge crossings), one quad per crossing edge
const V = new Int32Array((N[0] - 1) * (N[1] - 1) * (N[2] - 1)).fill(-1), cid = (i, j, k) => (k * (N[1] - 1) + j) * (N[0] - 1) + i;
const pos = [], nor = [], idx = [];
const E = [[0,0,0,1,0,0],[0,1,0,1,1,0],[0,0,1,1,0,1],[0,1,1,1,1,1],[0,0,0,0,1,0],[1,0,0,1,1,0],[0,0,1,0,1,1],[1,0,1,1,1,1],[0,0,0,0,0,1],[1,0,0,1,0,1],[0,1,0,0,1,1],[1,1,0,1,1,1]];
for (let k = 0; k < N[2] - 1; k++) for (let j = 0; j < N[1] - 1; j++) for (let i = 0; i < N[0] - 1; i++) {
  let s = 0, c = 0; const m = [0, 0, 0];
  for (const e of E) {
    const a = F[id(i + e[0], j + e[1], k + e[2])], b = F[id(i + e[3], j + e[4], k + e[5])];
    if ((a < 0) === (b < 0)) continue;
    const t = a / (a - b);
    for (let q = 0; q < 3; q++) m[q] += e[q] + t * (e[q + 3] - e[q]);
    c++;
  }
  if (!c) continue;
  let p = at(i + m[0] / c, j + m[1] / c, k + m[2] / c);
  // pull it onto the surface (two Newton steps on the field), then its normal from the gradient
  const g = (p) => { const h = 1e-3; return [sdf(p[0] + h, p[1], p[2]) - sdf(p[0] - h, p[1], p[2]), sdf(p[0], p[1] + h, p[2]) - sdf(p[0], p[1] - h, p[2]), sdf(p[0], p[1], p[2] + h) - sdf(p[0], p[1], p[2] - h)].map(v => v / (2 * h)); };
  for (let it = 0; it < 2; it++) { const d = sdf(...p), gr = g(p), l = Math.hypot(...gr) || 1; p = p.map((v, q) => v - d * gr[q] / (l * l)); }
  const gr = g(p), l = Math.hypot(...gr) || 1;
  V[cid(i, j, k)] = pos.length / 3; pos.push(...p); nor.push(gr[0] / l, gr[1] / l, gr[2] / l);
}
for (let k = 1; k < N[2] - 1; k++) for (let j = 1; j < N[1] - 1; j++) for (let i = 1; i < N[0] - 1; i++) {
  const a = F[id(i, j, k)] < 0;
  // edges from this corner along +x, +y, +z; the four cells around each
  const tryQ = (b, c0, c1, c2, c3) => { if (a === b) return; const q = [V[c0], V[c1], V[c2], V[c3]]; if (q.some(v => v < 0)) return;
    if (a) idx.push(q[0], q[1], q[2], q[0], q[2], q[3]); else idx.push(q[0], q[2], q[1], q[0], q[3], q[2]); };
  if (i < N[0] - 1) tryQ(F[id(i + 1, j, k)] < 0, cid(i, j - 1, k - 1), cid(i, j, k - 1), cid(i, j, k), cid(i, j - 1, k));
  if (j < N[1] - 1) tryQ(F[id(i, j + 1, k)] < 0, cid(i - 1, j, k - 1), cid(i - 1, j, k), cid(i, j, k), cid(i, j, k - 1));
  if (k < N[2] - 1) tryQ(F[id(i, j, k + 1)] < 0, cid(i - 1, j - 1, k), cid(i, j - 1, k), cid(i, j, k), cid(i - 1, j, k));
}
// winding check: the triangle normals should agree with the field's normals
let agree = 0, n = 0;
for (let t = 0; t < idx.length; t += 3) { const A = idx[t] * 3, Bq = idx[t + 1] * 3, C = idx[t + 2] * 3;
  const u = [pos[Bq] - pos[A], pos[Bq + 1] - pos[A + 1], pos[Bq + 2] - pos[A + 2]], v = [pos[C] - pos[A], pos[C + 1] - pos[A + 1], pos[C + 2] - pos[A + 2]];
  const cr = [u[1] * v[2] - u[2] * v[1], u[2] * v[0] - u[0] * v[2], u[0] * v[1] - u[1] * v[0]];
  agree += (cr[0] * nor[A] + cr[1] * nor[A + 1] + cr[2] * nor[A + 2]) > 0 ? 1 : 0; n++; }
const r = (a, d) => a.map(v => +v.toFixed(d));
process.stderr.write('verts ' + pos.length / 3 + ' tris ' + idx.length / 3 + ' winding agree ' + (agree / n).toFixed(3) + '\n');
process.stdout.write(JSON.stringify({ pos: r(pos, 3), nor: r(nor, 3), idx, flip: agree / n < 0.5 }));
