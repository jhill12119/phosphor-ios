/* Phosphor open world: trees and grass tufts on the endless terrain (needs terrain.js).
 *
 * - Placement is a jittered grid: one candidate per cell (7 m for trees, 0.9 m for grass), kept or
 *   not by seeded hashes, so the same seed grows the same forest on every device, forever.
 * - Trees: pine, oak, birch, palm (beaches and shores only) and cactus (deserts and dry land).
 *   Each type is densest at its own most common altitude and thins out above and below. Forests
 *   and groves follow the biome's forest noise, with clearings between; none on steep rock, snow
 *   or in water. Deserts grow only cacti.
 * - Grass tufts grow along the edges of areas: shores, rock, the dry belts, sand, forest edges and
 *   the treeline. Only near the player, and they sway.
 * - Tiles (128 m for trees, 32 m for grass) are filled in Web Workers with the terrain's own
 *   height and biome code. The main thread joins the tiles near the camera into one instance list
 *   per tree type and detail level, so all the trees draw in about ten instanced draw calls.
 *   Near tiles get the full low-poly trees (with shadows), far ones a few triangles each.
 */
(function (global) {
'use strict';

// ---------------------------------------------------------------- placement (runs in the workers)
function floraCore(C) {
    const gauss = (v, mu, sig) => { const t = (v - mu) / sig; return Math.exp(-0.5 * t * t); };
    const u = (i, j, k) => C.hash(i, j, k) * 0.5 + 0.5;            // [0, 1]
    const slopeAt = (height, x, z, h, e) => {
        const gx = (height(x + e, z) - height(x - e, z)) / (2 * e), gz = (height(x, z + e) - height(x, z - e)) / (2 * e);
        return 1 - 1 / Math.sqrt(1 + gx * gx + gz * gz);
    };
    // one tile of trees: lists[type] = Float32Array of [x, y, z, yaw, scale, r, g, b] per tree,
    // x and z relative to the tile's corner. lv = [water, snow line, treeline].
    // types: 0 pine, 1 oak, 2 birch, 3 palm, 4 cactus
    function trees(height, biome, x0, z0, size, cell, lv, seed) {
        const water = lv[0], snow = lv[1], tl = lv[2];
        const out = [[], [], [], [], []], o = [0, 0, 0], P = [0, 0, 0, 0, 0];
        const n = Math.round(size / cell), ci0 = Math.round(x0 / cell), cj0 = Math.round(z0 / cell);
        const S = seed | 0;
        for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
            const ci = ci0 + i, cj = cj0 + j;
            const x = (ci + 0.1 + 0.8 * u(ci, cj, S + 1)) * cell, z = (cj + 0.1 + 0.8 * u(ci, cj, S + 2)) * cell;
            const h = height(x, z), above = h - water;
            if (above < 0.6 || h > snow - 60) continue;
            if ((height.cityAt && height.cityAt(x, z, 0.01)) || (height.bare && height.bare(x, z))) continue;   // a city: its own trees, in its plazas
            if (slopeAt(height, x, z, h, 1.5) > 0.3) continue;      // rock
            biome(x, z, h, o);
            const dry = o[0], sand = o[1], forest = o[2];
            const top = 1 - C.smooth(tl - 30, tl + 40, h);         // the treeline
            const shore = above < 10 ? gauss(above, 2.4, 2.2) : 0;
            const dens = 0.035 + 0.85 * forest;
            P[0] = dens * gauss(h, 400, 115) * top * (1 - sand) * (1 - 0.5 * dry);                 // pine: high, to the treeline
            P[1] = dens * gauss(h, 55, 80) * top * (1 - sand) * (1 - 0.7 * dry) * (1 - shore);     // oak: low
            P[2] = dens * gauss(h, 190, 85) * top * (1 - sand) * (1 - 0.8 * dry) * (1 - shore);    // birch: low to mid
            P[3] = (0.22 + 0.55 * forest + 0.4 * sand) * shore;                                    // palm: on the beach
            P[4] = 0.22 * Math.max(sand, C.smooth(0.45, 0.95, dry) * 0.45) * gauss(h, 40, 170)       // cactus: deserts, dry land
                 * (0.3 + 0.7 * u(ci >> 2, cj >> 2, S + 9)) * (1 - shore);
            if (height.haw) { const w = dens * top * (1 - sand) * (1 - C.smooth(1, 1.3, dry)); P[0] = w * C.smooth(500, 1100, h) * 0.8; P[1] = w * (1 - 0.7 * C.smooth(700, 1500, h)) * (1 - 0.8 * Math.min(1, dry)) * (1 - shore); P[2] = P[4] = 0;
                P[3] = Math.max((0.25 + 0.5 * forest) * shore * (dry > 1 ? 0.35 : 1), dens * 0.22 * (1 - C.smooth(60, 220, h)) * (1 - 0.6 * Math.min(1, dry))); }   // Hawaii
            if (height.reg) { const w = dens * (1 - sand) * top; P[0] = w * 0.22; P[1] = w * 0.6; P[2] = w * 0.18; P[3] = P[4] = 0; }   // the rest of the world: temperate woods, no palms
            let sum = P[0] + P[1] + P[2] + P[3] + P[4];
            const keep = Math.min(0.92, sum);
            if (u(ci, cj, S + 3) >= keep) continue;
            let r = u(ci, cj, S + 4) * sum, t = 0;
            while (t < 4 && r >= P[t]) { r -= P[t]; t++; }
            const v1 = u(ci, cj, S + 5), v2 = u(ci, cj, S + 6), v3 = u(ci, cj, S + 7);
            // a little bigger where the type grows best
            const scale = (0.72 + 0.5 * v1) * (t === 4 ? 0.8 + 0.4 * v2 : 1);
            const tint = 0.86 + 0.28 * v2;
            out[t].push(x - x0, h - 0.25, z - z0, v3 * 6.2832, scale,
                tint * (1 + 0.22 * dry), tint * (0.94 + 0.12 * v1), tint * (1 - 0.3 * dry));
        }
        return out.map(a => new Float32Array(a));
    }
    // one tile of grass tufts, scattered thinly over grassland: [x, y, z, yaw, scale, r, g, b]
    function grass(height, biome, x0, z0, size, cell, lv, seed) {
        const water = lv[0], snow = lv[1], tl = lv[2];
        const a = [], o = [0, 0, 0];
        const n = Math.round(size / cell), ci0 = Math.round(x0 / cell), cj0 = Math.round(z0 / cell);
        const S = (seed | 0) + 101;
        for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
            const ci = ci0 + i, cj = cj0 + j;
            const x = (ci + u(ci, cj, S + 1)) * cell, z = (cj + u(ci, cj, S + 2)) * cell;
            const h = height(x, z), above = h - water;
            if (above < 0.4 || h > snow - 80) continue;
            if ((height.cityAt && height.cityAt(x, z, 0.01)) || (height.bare && height.bare(x, z))) continue;
            const slope = slopeAt(height, x, z, h, 0.8);
            if (slope > 0.44) continue;
            biome(x, z, h, o);
            const dry = o[0], sand = o[1], forest = o[2];
            if (sand > 0.75) continue;
            // grassland only: not sand, not dry, not rock, below the treeline, off the beach; there sprinkled
            // evenly and small, an effect over the grass rather than clumps
            const land = (1 - C.smooth(0.12, 0.35, sand)) * (1 - C.smooth(0.35, 0.6, dry)) * (1 - C.smooth(0.24, 0.34, slope))
                       * (1 - C.smooth(tl - 50, tl + 10, h)) * C.smooth(1.2, 3.0, above);
            if (u(ci, cj, S + 3) >= 0.3 * land) continue;
            const v = u(ci, cj, S + 4), w = u(ci, cj, S + 5);
            const g = 0.85 + 0.3 * w;
            a.push(x - x0, h - 0.04, z - z0, v * 6.2832, 0.4 + 0.3 * u(ci, cj, S + 6),
                g * (1 + 1.6 * dry), g * (1 + 0.5 * dry), g * (1 - 0.2 * dry));
        }
        return new Float32Array(a);
    }
    return { trees, grass };
}

// ---------------------------------------------------------------- low-poly models (main thread)
// Flat shaded: every triangle has its own three vertices and its face normal. Colors are linear.
function Geo() {
    const pos = [], nor = [], col = [];
    const g = {
        pos, nor, col,
        // a triangle facing away from the point `inside` (or exactly as given when inside is null)
        tri(a, b, c, k, inside) {
            let ux = b[0] - a[0], uy = b[1] - a[1], uz = b[2] - a[2], vx = c[0] - a[0], vy = c[1] - a[1], vz = c[2] - a[2];
            let nx = uy * vz - uz * vy, ny = uz * vx - ux * vz, nz = ux * vy - uy * vx;
            if (inside) {
                const mx = (a[0] + b[0] + c[0]) / 3 - inside[0], my = (a[1] + b[1] + c[1]) / 3 - inside[1], mz = (a[2] + b[2] + c[2]) / 3 - inside[2];
                if (nx * mx + ny * my + nz * mz < 0) { const t = b; b = c; c = t; nx = -nx; ny = -ny; nz = -nz; }
            }
            const l = Math.hypot(nx, ny, nz) || 1;
            for (const p of [a, b, c]) { pos.push(p[0], p[1], p[2]); nor.push(nx / l, ny / l, nz / l); col.push(k[0], k[1], k[2], 0); }
        },
        both(a, b, c, k) { g.tri(a, b, c, k, null); g.tri(a, c, b, k, null); },
        // a tube from p0 to p1 (radii r0, r1), sides only; its rings stand square to its axis
        tube(p0, p1, r0, r1, sides, k, k2) {
            let d = [p1[0] - p0[0], p1[1] - p0[1], p1[2] - p0[2]]; const dl = Math.hypot(...d); d = d.map(v => v / dl);
            const ref = Math.abs(d[1]) > 0.9 ? [1, 0, 0] : [0, 1, 0];
            let e1 = [d[1] * ref[2] - d[2] * ref[1], d[2] * ref[0] - d[0] * ref[2], d[0] * ref[1] - d[1] * ref[0]];
            const l1 = Math.hypot(...e1); e1 = e1.map(v => v / l1);
            const e2 = [d[1] * e1[2] - d[2] * e1[1], d[2] * e1[0] - d[0] * e1[2], d[0] * e1[1] - d[1] * e1[0]];
            const ring = (p, r) => [...Array(sides).keys()].map(i => {
                const a = i / sides * Math.PI * 2, c = Math.cos(a) * r, s = Math.sin(a) * r;
                return [p[0] + e1[0] * c + e2[0] * s, p[1] + e1[1] * c + e2[1] * s, p[2] + e1[2] * c + e2[2] * s];
            });
            const A = ring(p0, r0), B = ring(p1, r1), mid = [(p0[0] + p1[0]) / 2, (p0[1] + p1[1]) / 2, (p0[2] + p1[2]) / 2];
            for (let i = 0; i < sides; i++) {
                const j = (i + 1) % sides;
                g.tri(A[i], A[j], B[j], k, mid); g.tri(A[i], B[j], B[i], k2 || k, mid);
            }
            return B;
        },
        // a cone over a ring at y0 (radius r) to the tip at y1, with its underside
        cone(cx, cz, y0, y1, r, sides, k, kUnder, ph) {
            const tip = [cx, y1, cz], ring = [...Array(sides).keys()].map(i => {
                const a = (i + (ph || 0)) / sides * Math.PI * 2; return [cx + Math.cos(a) * r, y0, cz + Math.sin(a) * r];
            });
            const inside = [cx, y0 + (y1 - y0) * 0.25, cz];
            for (let i = 0; i < sides; i++) {
                const j = (i + 1) % sides;
                g.tri(ring[i], ring[j], tip, k, inside);
                if (kUnder) g.tri(ring[i], ring[j], [cx, y0 + (y1 - y0) * 0.12, cz], kUnder, [cx, y1, cz]);
            }
        },
        // a lumpy ball (icosahedron, each corner pushed in or out a little)
        blob(c, rx, ry, rz, k, seed, k2) {
            const t = (1 + Math.sqrt(5)) / 2;
            const V = [[-1, t, 0], [1, t, 0], [-1, -t, 0], [1, -t, 0], [0, -1, t], [0, 1, t], [0, -1, -t], [0, 1, -t], [t, 0, -1], [t, 0, 1], [-t, 0, -1], [-t, 0, 1]]
                .map((v, i) => { const l = Math.hypot(...v), f = 0.85 + 0.3 * (Math.sin(i * 12.9898 + seed * 78.233) * 0.5 + 0.5);
                    return [c[0] + v[0] / l * rx * f, c[1] + v[1] / l * ry * f, c[2] + v[2] / l * rz * f]; });
            const F = [[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11], [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
                [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9], [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]];
            F.forEach((f, i) => g.tri(V[f[0]], V[f[1]], V[f[2]], k2 && V[f[0]][1] + V[f[1]][1] + V[f[2]][1] < c[1] * 3 ? k2 : k, c));
        },
        // an eight-sided diamond: the far trees' crowns
        diamond(c, rx, ry, rz, k) {
            const P = [[rx, 0, 0], [0, 0, rz], [-rx, 0, 0], [0, 0, -rz]].map(v => [c[0] + v[0], c[1], c[2] + v[2]]);
            const T = [c[0], c[1] + ry, c[2]], B = [c[0], c[1] - ry * 0.7, c[2]];
            for (let i = 0; i < 4; i++) { g.tri(P[i], P[(i + 1) % 4], T, k, c); g.tri(P[i], P[(i + 1) % 4], B, k, c); }
        },
        build() { return { pos: new Float32Array(pos), nor: new Float32Array(nor), col: new Float32Array(col), uv: new Float32Array(pos.length / 3 * 2), tris: pos.length / 9 }; },
    };
    return g;
}
const BARK = [0.075, 0.05, 0.032], BARK2 = [0.058, 0.04, 0.026];
function modelPine(far) {
    const g = Geo(), N = [0.03, 0.085, 0.035], N2 = [0.022, 0.06, 0.028], U = [0.02, 0.04, 0.02];
    if (far) {
        g.tube([0, -0.4, 0], [0, 2.4, 0], 0.38, 0.25, 3, BARK, BARK2);
        g.cone(0, 0, 1.7, 10.4, 2.4, 5, N, null);
        return g.build();
    }
    g.tube([0, -0.4, 0], [0, 2.4, 0], 0.3, 0.2, 6, BARK, BARK2);
    g.cone(0, 0, 1.7, 5.8, 2.4, 7, N2, U, 0);
    g.cone(0, 0, 3.7, 7.9, 1.85, 7, N, U, 0.5);
    g.cone(0, 0, 5.8, 10.4, 1.25, 7, [0.035, 0.1, 0.04], U, 0.2);
    return g.build();
}
function modelOak(far) {
    const g = Geo(), L = [0.05, 0.12, 0.025], L2 = [0.035, 0.085, 0.02];
    if (far) {
        g.tube([0, -0.4, 0], [0, 3.4, 0], 0.6, 0.42, 3, BARK, BARK2);
        g.diamond([0, 4.9, 0], 3.3, 2.9, 3.3, L);
        return g.build();
    }
    g.tube([0, -0.4, 0], [0, 3.4, 0], 0.48, 0.34, 6, BARK, BARK2);
    g.tube([0, 3.0, 0], [1.1, 4.4, 0.4], 0.22, 0.14, 4, BARK);
    g.blob([0, 4.9, 0], 2.7, 2.1, 2.6, L, 1, L2);
    g.blob([1.4, 5.5, 0.7], 2.0, 1.7, 1.9, [0.06, 0.135, 0.03], 2, L2);
    g.blob([-1.3, 5.2, -0.8], 2.1, 1.7, 2.0, L, 3, L2);
    g.blob([0.2, 6.5, -0.2], 1.8, 1.4, 1.8, [0.065, 0.145, 0.03], 4);
    return g.build();
}
function modelBirch(far) {
    const g = Geo(), W = [0.62, 0.6, 0.55], D = [0.05, 0.045, 0.04], L = [0.12, 0.22, 0.04], L2 = [0.09, 0.17, 0.03];
    if (far) {
        g.tube([0, -0.4, 0], [0, 1.4, 0], 0.27, 0.25, 3, W);
        g.tube([0, 1.4, 0], [0, 7.2, 0], 0.25, 0.13, 3, W, D);
        g.diamond([0, 5.8, 0], 1.8, 2.6, 1.8, L);
        return g.build();
    }
    // a white trunk with dark bands
    const ys = [-0.4, 1.4, 1.6, 4.5, 4.65, 7.2], rs = [0.22, 0.2, 0.2, 0.17, 0.17, 0.11];
    for (let i = 0; i < ys.length - 1; i++) g.tube([0, ys[i], 0], [0, ys[i + 1], 0], rs[i], rs[i + 1], 5, i % 2 ? D : W);
    g.blob([0, 5.6, 0], 1.6, 1.9, 1.5, L, 6, L2);
    g.blob([0.6, 7.0, 0.3], 1.3, 1.7, 1.2, [0.14, 0.25, 0.05], 7, L2);
    g.blob([-0.5, 6.6, -0.4], 1.2, 1.5, 1.2, L, 8);
    return g.build();
}
function modelPalm(far) {
    const g = Geo(), T = [0.2, 0.13, 0.07], T2 = [0.15, 0.09, 0.05], F = [0.06, 0.15, 0.03], F2 = [0.045, 0.11, 0.025];
    const lean = y => 0.03 * y * y;                        // the trunk leans out toward +x
    const H = 7.6;
    if (far) {
        const mid = [lean(H / 2), H / 2, 0];
        g.tube([0, -0.4, 0], mid, 0.36, 0.28, 3, T, T2);
        g.tube(mid, [lean(H), H, 0], 0.28, 0.2, 3, T2, T);
        g.diamond([lean(H), H - 0.4, 0], 3.0, 1.0, 3.0, F);
        return g.build();
    }
    let prev = [0, -0.4, 0];
    for (let i = 1; i <= 6; i++) { const y = H * i / 6, p = [lean(y), y, 0]; g.tube(prev, p, 0.3 - 0.02 * i, 0.3 - 0.02 * (i + 1), 5, i % 2 ? T : T2); prev = p; }
    const top = prev;
    for (let k = 0; k < 8; k++) {                         // fronds: drooping blades, both sides drawn
        const a = k / 8 * Math.PI * 2 + 0.3, dx = Math.cos(a), dz = Math.sin(a), sx = -dz, sz = dx;
        const L = 3.4 + (k % 3) * 0.4;
        const P = [0, 0.45, 0.85, 1].map((f, i) => [top[0] + dx * L * f, top[1] + 0.5 * f - 2.1 * f * f, top[2] + dz * L * f]);
        const w = [0.1, 0.55, 0.45, 0];
        for (let i = 0; i < 3; i++) {
            const A = P[i], B = P[i + 1];
            const Al = [A[0] + sx * w[i], A[1] + 0.1 * w[i], A[2] + sz * w[i]], Ar = [A[0] - sx * w[i], A[1] + 0.1 * w[i], A[2] - sz * w[i]];
            const Bl = [B[0] + sx * w[i + 1], B[1] + 0.1 * w[i + 1], B[2] + sz * w[i + 1]], Br = [B[0] - sx * w[i + 1], B[1] + 0.1 * w[i + 1], B[2] - sz * w[i + 1]];
            const k1 = i === 1 ? F : F2;
            g.both(A, Bl, B, k1); g.both(A, B, Br, k1);
            if (i < 2) { g.both(A, Al, Bl, k1); g.both(A, Br, Ar, k1); }
        }
    }
    g.blob([top[0], top[1] - 0.2, top[2]], 0.45, 0.4, 0.45, [0.09, 0.05, 0.02], 10);   // coconuts
    return g.build();
}
function modelCactus(far) {
    const g = Geo(), K = [0.05, 0.13, 0.05], K2 = [0.04, 0.1, 0.04];
    if (far) {
        g.tube([0, -0.4, 0], [0, 4.0, 0], 0.46, 0.4, 4, K, K2);
        g.cone(0, 0, 4.0, 4.45, 0.4, 4, K2, null, 0);
        return g.build();
    }
    g.tube([0, -0.4, 0], [0, 2.2, 0], 0.42, 0.4, 8, K, K2);
    g.tube([0, 2.2, 0], [0, 4.0, 0], 0.4, 0.36, 8, K, K2);
    g.cone(0, 0, 4.0, 4.45, 0.36, 8, K2, null, 0);
    const arm = (side, y, out, up) => {
        g.tube([side * 0.3, y, 0], [side * out, y + 0.15, 0], 0.22, 0.22, 6, K, K2);
        const top = g.tube([side * out, y, 0], [side * out, y + up, 0], 0.24, 0.21, 6, K, K2);
        g.cone(side * out, 0, y + up, y + up + 0.25, 0.21, 6, K2, null, 0);
    };
    arm(1, 1.7, 1.05, 1.6);
    arm(-1, 2.5, 0.95, 1.1);
    return g.build();
}
function modelTuft() {
    const g = Geo(), up = [0, 1, 0];
    const blade = (a, lean, h, k, kt) => {
        const dx = Math.cos(a), dz = Math.sin(a), sx = -dz * 0.045, sz = dx * 0.045;
        const A = [sx + dx * 0.04, 0, sz + dz * 0.04], B = [-sx + dx * 0.04, 0, -sz + dz * 0.04], T = [dx * lean, h, dz * lean];
        g.both(A, B, T, k);
        // the tip lighter than the root, and lit from above whichever side is seen
        const n = g.nor.length;
        for (let i = n - 18; i < n; i += 3) { g.nor[i] = 0; g.nor[i + 1] = 1; g.nor[i + 2] = 0; }
        const c = g.col.length; g.col[c - 4 * 4 + 0] = kt[0]; g.col[c - 4 * 4 + 1] = kt[1]; g.col[c - 4 * 4 + 2] = kt[2];
        g.col[c - 8 + 0] = kt[0]; g.col[c - 8 + 1] = kt[1]; g.col[c - 8 + 2] = kt[2];
    };
    const k = [0.08, 0.12, 0.022], kt = [0.15, 0.2, 0.04];
    for (let i = 0; i < 5; i++) blade(i * 1.26, 0.12 + 0.04 * (i % 3), 0.22 + 0.07 * ((i * 7) % 4), k, kt);
    return g.build();
}
const TYPES = ['pine', 'oak', 'birch', 'palm', 'cactus'];
const TRUNK = [0.35, 0.5, 0.24, 0.3, 0.45];              // trunk radius, meters at scale 1 (collision)
const MODELS = [modelPine, modelOak, modelBirch, modelPalm, modelCactus];
// detail: how far trees reach, where full trees end, and how far the grass reaches (meters)
const DETAIL = {
    low: { tree: 500, near: 100, grass: 0 },
    medium: { tree: 900, near: 170, grass: 45 },
    high: { tree: 1500, near: 260, grass: 80 },
};

// ---------------------------------------------------------------- the manager (main thread)
const TT = 128, GT = 32;                                  // tile sizes: trees, grass
class Flora {
    constructor(o) {
        this.PH = o.PH; this.engine = o.engine; this.seed = o.seed | 0; this.lv = o.levels;
        this.detail = DETAIL[o.detail] ? o.detail : 'medium';
        this.tiles = new Map(); this.busy = 0; this.frame = 0;
        this.meshes = []; this.sig = ''; this.stats = { trees: 0, near: 0, grass: 0, tris: 0, draws: 0, tiles: 0 };
        this.models = MODELS.map(f => [f(false), f(true)]);
        this.tuft = modelTuft();
        const C = global.PHTerrain.core;
        this.isl = o.islands || null; this.height = C.makeHeight(this.seed, this.isl); this.biome = C.makeBiome(this.seed, !!(this.isl && this.isl.map));
        this.F = floraCore(C);
        this.workers = [];
        if (typeof Worker !== 'undefined') try {
            const body = `const C = ${global.PHTerrain.coreSrc}(); const F = (${floraCore.toString()})(C);
                const height = C.makeHeight(${this.seed}, ${PHTerrain.islSrc(this.isl)}), biome = C.makeBiome(${this.seed}, ${!!(this.isl && this.isl.map)});
                onmessage = e => { const q = e.data; ${PHTerrain.BAY_MSG}
                    if (q.kind === 't') { const r = F.trees(height, biome, q.x0, q.z0, q.size, 7, q.lv, ${this.seed});
                        postMessage({ key: q.key, r }, r.map(a => a.buffer)); }
                    else { const r = F.grass(height, biome, q.x0, q.z0, q.size, 0.9, q.lv, ${this.seed});
                        postMessage({ key: q.key, r }, [r.buffer]); } };`;
            const url = URL.createObjectURL(new Blob([body], { type: 'text/javascript' }));
            const nw = Math.max(1, Math.min(2, ((global.navigator && navigator.hardwareConcurrency) || 2) - 2));
            for (let i = 0; i < nw; i++) {
                const w = new Worker(url);
                w.onmessage = e => this._done(e.data.key, e.data.r);
                w.onerror = () => { this.workers = []; };
                this.workers.push(w);
            }
        } catch (_) { this.workers = []; }
        if (this.height.ready) this._unbay = PHTerrain.bayBind(q => { for (const w of this.workers) w.postMessage(q); });
    }
    setDetail(d) { if (DETAIL[d] && d !== this.detail) { this.detail = d; this.sig = ''; } }
    _done(key, r) {
        this.busy--;
        const t = this.tiles.get(key);
        if (t) { t.data = r; t.state = 'ready'; this.dirty = true; }
    }
    _want(kind, ix, iz) {
        const k = kind + ix + ':' + iz;
        let t = this.tiles.get(k);
        if (!t) {
            const size = kind === 't' ? TT : GT;
            t = { key: k, kind, ix, iz, x0: ix * size, z0: iz * size, size, state: 'new', data: null, used: 0 };
            this.tiles.set(k, t);
        }
        t.used = this.frame;
        return t;
    }
    _ring(kind, cx, cz, R, list) {
        const size = kind === 't' ? TT : GT;
        const i0 = Math.floor((cx - R) / size), i1 = Math.floor((cx + R) / size), j0 = Math.floor((cz - R) / size), j1 = Math.floor((cz + R) / size);
        for (let j = j0; j <= j1; j++) for (let i = i0; i <= i1; i++) {
            const dx = Math.max(i * size - cx, 0, cx - (i + 1) * size), dz = Math.max(j * size - cz, 0, cz - (j + 1) * size);
            const d = Math.hypot(dx, dz);
            if (d > R) continue;
            const t = this._want(kind, i, j); t.d = d; t.dc = Math.hypot((i + 0.5) * size - cx, (j + 0.5) * size - cz); list.push(t);
        }
    }
    // per frame: camera at world (cx, cz); origin = the terrain's world origin. Returns the meshes to draw.
    update(cx, cz, origin, mat) {
        this.frame++;
        const D = DETAIL[this.detail], ox = origin[0], oz = origin[1];
        const tl = [], gl = [];
        this._ring('t', cx, cz, D.tree, tl);
        if (D.grass > 0) this._ring('g', cx, cz, D.grass, gl);
        // fill what is missing, nearest first
        const hr = this.height.ready, want = tl.concat(gl).filter(t => t.state === 'new' && (!hr || hr(t.x0, t.z0, t.size))).sort((a, b) => a.d - b.d);
        if (this.workers.length) {
            for (const t of want) {
                if (this.busy >= this.workers.length * 4) break;
                t.state = 'building'; this.busy++;
                this.workers[this.busy % this.workers.length].postMessage({ key: t.key, kind: t.kind, x0: t.x0, z0: t.z0, size: t.size, lv: this.lv });
            }
        } else {
            const t0 = performance.now();
            for (const t of want) {
                t.data = t.kind === 't' ? this.F.trees(this.height, this.biome, t.x0, t.z0, t.size, 7, this.lv, this.seed)
                    : this.F.grass(this.height, this.biome, t.x0, t.z0, t.size, 0.9, this.lv, this.seed);
                t.state = 'ready'; this.dirty = true;
                if (performance.now() - t0 > 3) break;
            }
        }
        // rejoin the instance lists when the camera moved to another 32 m cell, a tile arrived,
        // the origin moved or the detail changed
        const sig = Math.floor(cx / 32) + ',' + Math.floor(cz / 32) + ',' + ox + ',' + oz + ',' + this.detail;
        if (sig !== this.sig || this.dirty) {
            this.sig = sig; this.dirty = false;
            this._join(tl, gl, ox, oz, D, mat);
        }
        // grass shrinks away toward the edge of its reach
        if (this.grassMesh) this.grassMesh.material.instFade = [cx - ox, cz - oz, D.grass * 0.6, D.grass];
        this._evict(D);
        return this.meshes;
    }
    _join(tl, gl, ox, oz, D, mat) {
        for (const m of this.meshes) this.engine.dropGeometry(m.geo);
        this.meshes = []; this.grassMesh = null;
        const st = this.stats; st.trees = 0; st.near = 0; st.grass = 0; st.tris = 0; st.draws = 0; st.tiles = 0;
        const parts = [];                                   // [type][lod] -> tiles
        for (let t = 0; t < 5; t++) parts.push([[], []]);
        for (const tile of tl) {
            if (tile.state !== 'ready') continue;
            st.tiles++;
            const lod = tile.dc < D.near ? 0 : 1;
            for (let t = 0; t < 5; t++) if (tile.data[t].length) parts[t][lod].push(tile);
        }
        // hide: chopped trees, and whatever stands where something is built (build.js sets it)
        const hide = this.hide, hideTiles = this.hideTiles;
        const join = (tiles, get, t) => {
            let n = 0; for (const tile of tiles) n += get(tile).length;
            const a = new Float32Array(n);
            let o = 0;
            for (const tile of tiles) {
                const s = get(tile), dx = tile.x0 - ox, dz = tile.z0 - oz;
                if (hide && hideTiles && hideTiles.has(tile.key)) {
                    for (let k = 0; k < s.length; k += 8) {
                        if (hide(tile.key, t, k / 8, tile.x0 + s[k], tile.z0 + s[k + 2])) continue;
                        a.set(s.subarray(k, k + 8), o); a[o] += dx; a[o + 2] += dz; o += 8;
                    }
                    continue;
                }
                a.set(s, o);
                for (let i = o; i < o + s.length; i += 8) { a[i] += dx; a[i + 2] += dz; }
                o += s.length;
            }
            return o === n ? a : a.slice(0, o);
        };
        const add = (model, inst, material, shadow) => {
            if (!inst.length) return null;
            const geo = { pos: model.pos, nor: model.nor, uv: model.uv, col: model.col, inst };
            const m = this.PH.Mesh.fromGeometry(geo, material);
            m._inst = true; m.castShadow = shadow; m.position = [0, 0, 0];
            this.meshes.push(m);
            st.tris += model.tris * inst.length / 8; st.draws++;
            return m;
        };
        for (let t = 0; t < 5; t++) for (let lod = 0; lod < 2; lod++) {
            const inst = join(parts[t][lod], tile => tile.data[t], t);
            st.trees += inst.length / 8; if (lod === 0) st.near += inst.length / 8;
            add(this.models[t][lod], inst, Object.assign({}, mat), lod === 0);
        }
        if (D.grass > 0) {
            const inst = join(gl.filter(t => t.state === 'ready'), tile => tile.data, -1);
            st.grass = inst.length / 8;
            this.grassMesh = add(this.tuft, inst, Object.assign({}, mat, { waveAmp: 0.9, specular: 0.05 }), false);
        }
    }
    _evict(D) {
        if (this.frame % 60) return;
        for (const [k, t] of this.tiles) if (t.used < this.frame - 120 && t.state !== 'building') this.tiles.delete(k);
    }
    // push a circle (world x, z, radius r) out of the tree trunks near it; returns [x, z]
    collide(x, z, r) {
        const i = Math.floor(x / TT), j = Math.floor(z / TT);
        for (let jj = j - 1; jj <= j + 1; jj++) for (let ii = i - 1; ii <= i + 1; ii++) {
            const tile = this.tiles.get('t' + ii + ':' + jj);
            if (!tile || tile.state !== 'ready') continue;
            const lx = x - tile.x0, lz = z - tile.z0;
            if (lx < -4 || lz < -4 || lx > TT + 4 || lz > TT + 4) continue;
            for (let t = 0; t < 5; t++) {
                const a = tile.data[t];
                for (let k = 0; k < a.length; k += 8) {
                    const dx = lx - a[k], dz = lz - a[k + 2], R = r + TRUNK[t] * a[k + 4];
                    if (dx * dx + dz * dz >= R * R) continue;
                    if (this.hide && this.hideTiles && this.hideTiles.has(tile.key) && this.hide(tile.key, t, k / 8, tile.x0 + a[k], tile.z0 + a[k + 2])) continue;
                    const d = Math.hypot(dx, dz) || 1e-4, push = R - d;
                    x += dx / d * push; z += dz / d * push;
                }
            }
        }
        return [x, z];
    }
    // the tree a player at world (x, z) facing (fx, fz) can reach: the nearest one within reach,
    // ahead of them (or right against them). Returns { key, tile, type, k, x, z, d } or null.
    reachable(x, z, fx, fz, reach, cosMin = 0.75) {
        const i = Math.floor(x / TT), j = Math.floor(z / TT);
        let best = null;
        for (let jj = j - 1; jj <= j + 1; jj++) for (let ii = i - 1; ii <= i + 1; ii++) {
            const tile = this.tiles.get('t' + ii + ':' + jj);
            if (!tile || tile.state !== 'ready') continue;
            for (let t = 0; t < 5; t++) {
                const a = tile.data[t];
                for (let k = 0; k < a.length; k += 8) {
                    const wx = tile.x0 + a[k], wz = tile.z0 + a[k + 2], dx = wx - x, dz = wz - z;
                    const d = Math.hypot(dx, dz) - TRUNK[t] * a[k + 4];
                    if (d > reach || (best && d >= best.d)) continue;
                    if (d > 1.2 && (dx * fx + dz * fz) / Math.hypot(dx, dz) < cosMin) continue;   // 0.75: about 40 degrees either side
                    if (this.hide && this.hideTiles && this.hideTiles.has(tile.key) && this.hide(tile.key, t, k / 8, wx, wz)) continue;
                    best = { key: tile.key + ':' + t + ':' + (k / 8), tile: tile.key, type: t, k: k / 8, x: wx, z: wz, y: a[k + 1], yaw: a[k + 3], s: a[k + 4], tint: [a[k + 5], a[k + 6], a[k + 7]], d };
                }
            }
        }
        return best;
    }
    dispose() {
        for (const m of this.meshes) this.engine.dropGeometry(m.geo);
        this.meshes = []; this.tiles.clear();
        for (const w of this.workers) w.terminate(); this.workers = []; if (this._unbay) this._unbay();
    }
}

const API = { Flora, floraCore, DETAIL, TYPES, models: MODELS, modelTuft, Geo, TT, GT };
if (typeof module !== 'undefined' && module.exports) module.exports = API;
else global.PHFlora = API;
})(typeof self !== 'undefined' ? self : this);
