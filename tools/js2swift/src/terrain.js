/* Phosphor infinite terrain: the engine-independent core.
 *
 * - height(x, z): a seeded, deterministic height function (meters). Same seed, same world, on
 *   every device: integer hashing only, no Math.random.
 * - A quadtree of square nodes around the camera. Every node is a GRID x GRID mesh, so a node
 *   twice the size has half the detail. A node splits into four while the camera is closer than
 *   SPLIT x its size. The finest nodes (MIN_SIZE) sit under the player.
 * - Node meshes carry skirts: a strip hanging down from every edge, so where a fine node meets a
 *   coarser one the gap between their edges is covered and no crack can show.
 * - Meshes are built in a Web Worker (the same code, sent as a Blob), so walking never waits on
 *   noise. Without a Worker they are built on the main thread within a time budget per frame.
 * - Positions are local to each node's corner, and the world origin follows the camera in steps of
 *   REBASE meters, so the numbers sent to the GPU stay small anywhere in the infinite world.
 * - surfaceAt(x, z) returns the height of the rendered finest mesh (the same two triangles per
 *   cell), so the player stands exactly on what is drawn.
 */
(function (global) {
'use strict';

function core() {
    // ---------------------------------------------------------------- noise
    // 2D value noise with analytic derivatives (quintic fade), on an integer-hashed lattice.
    function hash(ix, iz, seed) {
        let h = Math.imul(ix | 0, 0x27d4eb2d) ^ Math.imul(iz | 0, 0x165667b1) ^ Math.imul(seed | 0, 0x9e3779b1);
        h = Math.imul(h ^ (h >>> 15), 0x85ebca6b);
        h = Math.imul(h ^ (h >>> 13), 0xc2b2ae35);
        h ^= h >>> 16;
        return (h >>> 0) / 2147483647.5 - 1;          // [-1, 1]
    }
    const out3 = new Float64Array(3);
    function noised(x, z, seed) {                      // writes [value, d/dx, d/dz] into out3
        const ix = Math.floor(x), iz = Math.floor(z), fx = x - ix, fz = z - iz;
        const ux = fx * fx * fx * (fx * (fx * 6 - 15) + 10), uz = fz * fz * fz * (fz * (fz * 6 - 15) + 10);
        const dux = 30 * fx * fx * (fx * (fx - 2) + 1), duz = 30 * fz * fz * (fz * (fz - 2) + 1);
        const a = hash(ix, iz, seed), b = hash(ix + 1, iz, seed), c = hash(ix, iz + 1, seed), d = hash(ix + 1, iz + 1, seed);
        const k = a - b - c + d;
        out3[0] = a + (b - a) * ux + (c - a) * uz + k * ux * uz;
        out3[1] = dux * ((b - a) + k * uz);
        out3[2] = duz * ((c - a) + k * ux);
        return out3;
    }
    // plain fBm, [-1, 1]-ish
    function fbm(x, z, oct, seed) {
        let a = 0, b = 0.5, f = 1, n = 0;
        for (let i = 0; i < oct; i++) {
            a += b * noised(x * f, z * f, seed + i * 131)[0]; n += b; b *= 0.5; f *= 2.03;
        }
        return a / n;
    }
    // eroded fBm: each octave is damped where the octaves before it are steep, which leaves smooth
    // valley floors and sharp, gullied slopes (the derivative trick from Inigo Quilez's terrains)
    function eroded(x, z, oct, seed) {
        let a = 0, b = 1, dx = 0, dz = 0, px = x, pz = z;
        for (let i = 0; i < oct; i++) {
            const n = noised(px, pz, seed + i * 977);
            dx += n[1]; dz += n[2];
            a += b * n[0] / (1 + dx * dx + dz * dz);
            b *= 0.5;
            const qx = 1.6 * px - 1.2 * pz, qz = 1.2 * px + 1.6 * pz;   // rotate and double
            px = qx; pz = qz;
        }
        return a;                                       // about [-1.3, 1.3]
    }
    // ridged multifractal: sharp crests where the noise crosses zero
    function ridged(x, z, oct, seed) {
        let a = 0, b = 0.5, f = 1, w = 1, n = 0;
        for (let i = 0; i < oct; i++) {
            let r = 1 - Math.abs(noised(x * f, z * f, seed + i * 613)[0]);
            r *= r; r *= w; w = Math.min(1, r * 2);
            a += r * b; n += b; b *= 0.5; f *= 2.1;
        }
        return a / n;                                   // [0, 1]
    }
    const smooth = (e0, e1, v) => { const t = Math.min(1, Math.max(0, (v - e0) / (e1 - e0))); return t * t * (3 - 2 * t); };

    // ---------------------------------------------------------------- the world's height
    // Lowlands with lakes below the water line (0 m), rolling hills, and mountain ranges where a
    // slow "continent" noise rises: eroded massifs with ridged crests on top, up to about 1100 m.
    // ---------------------------------------------------------------- islands (optional)
    // isl = { x, z } (the spawn), or null for one big land. The world is cut into ISL_CELL squares;
    // most hold one island (500 to 900 m across its radius, coast bent by noise), the rest are open sea.
    // The spawn's island sits on the spawn and is larger (1900 m); islands near it shrink or drop out so a
    // wide sea always lies between. Between islands the sea floor is about 40 m down.
    // City islands: about one island in seven (never the spawn's) is a city island, larger (1300 to 1450 m) and
    // flat: inside CITY_FLAT of its radius the ground is a level plateau CITY_H - CITY_SINK over the water, under the
    // city's streets (at CITY_H, so they never flicker against it far off) and buildings (build.js lays them out within CITY_IN). Its coast is bent less, and the ring
    // between the plateau and the beach is low hills, never mountains.
    const ISL_CELL = 3600, ISL_SPAWN_R = 1900, CITY_H = 3.5, CITY_FLAT = 0.66, CITY_IN = 0.64, CITY_SINK = 0.5;   // the ground sits CITY_SINK under the city's streets (CITY_H)
    // The international airport's island: the city island nearest the spawn (within 5 cells; else the cell two east
    // of the spawn's, made one). It keeps its city; its airport gets the long runway (RWY.AI) and the A380s' gates.
    const intlC = { s: null, x: null, z: null, v: null };
    function intlCell(s, isl) {
        if (intlC.s === s && intlC.x === isl.x && intlC.z === isl.z) return intlC.v;
        const sgx = Math.floor(isl.x / ISL_CELL), sgz = Math.floor(isl.z / ISL_CELL); let best = null, bd = Infinity;
        for (let j = sgz - 5; j <= sgz + 5; j++) for (let i = sgx - 5; i <= sgx + 5; i++) { const c = islandCell0(i, j, s, isl); if (!c || !c.city) continue;
            const d = Math.hypot(c.x - isl.x, c.z - isl.z); if (d < bd) { bd = d; best = c; } }
        intlC.s = s; intlC.x = isl.x; intlC.z = isl.z; intlC.v = best ? { gx: best.gx, gz: best.gz } : { gx: sgx + 2, gz: sgz, force: true }; return intlC.v;
    }
    // the international island itself (one object, kept): its city, and xb, how far out (b) its crossing runways'
    // corridor runs (RWY.XB, less where that would come near the spawn's island; 0: too short, none)
    const intlO = { s: null, x: null, z: null, c: null };
    function intlObj(s, isl) {
        if (intlO.s === s && intlO.x === isl.x && intlO.z === isl.z) return intlO.c;
        const I = intlCell(s, isl), gx = I.gx, gz = I.gz; let c = islandCell0(gx, gz, s, isl);
        if (!c || !c.city) { const x = (gx + 0.5) * ISL_CELL + hash(gx, gz, s + 5103) * 600, z = (gz + 0.5) * ISL_CELL + hash(gx, gz, s + 5107) * 600;
            c = { gx, gz, x, z, r: Math.min(1400, Math.hypot(x - isl.x, z - isl.z) - ISL_SPAWN_R - 1100), city: true }; }
        c.intl = true; const o = airportO(c, s), W = (a, b) => [c.x - a * o[1] + b * o[0], c.z + a * o[0] + b * o[1]]; c.xb = 0;
        for (let B = RWY.XB; B >= 1900; B -= 50) { let ok = true;
            for (let b = RWY.BI1; b <= B && ok; b += 100) for (const a of [RWY.XA0, RWY.XA1]) { const p = W(a, b); if (Math.hypot(p[0] - isl.x, p[1] - isl.z) < ISL_SPAWN_R + 450) ok = false; }
            if (ok) { c.xb = B; break; } }
        c.sfo = true; for (const a of [RWY.TA0, RWY.TA1]) for (let b = RWY.BI1; b <= RWY.TB1; b += 125) { const p = W(a, b); if (Math.hypot(p[0] - isl.x, p[1] - isl.z) < ISL_SPAWN_R + 450) c.sfo = false; }
        intlO.s = s; intlO.x = isl.x; intlO.z = isl.z; intlO.c = c; return c;
    }
    function islandCell(gx, gz, s, isl) {
        if (isl && isl.map) { const M = mapOf(isl); return M ? M.cells.get(gx + ',' + gz) || null : null; }   // a map not come yet: nothing
        const I = intlCell(s, isl);
        if (gx === I.gx && gz === I.gz) return intlObj(s, isl);
        const c = islandCell0(gx, gz, s, isl);
        if (!c || c.spawn) return c;
        // an island in the way of the international airport's corridors (with 350 m of sea between) is left out
        const K = intlObj(s, isl); return runwayD(K, c.x, c.z, s) < c.r + 350 ? null : c;
    }
    function islandCell0(gx, gz, s, isl) {
        const sgx = Math.floor(isl.x / ISL_CELL), sgz = Math.floor(isl.z / ISL_CELL);
        if (gx === sgx && gz === sgz) return { gx, gz, x: isl.x, z: isl.z, r: ISL_SPAWN_R, spawn: true };
        if (hash(gx, gz, s + 5101) < -0.55) return null;                       // open sea
        const x = (gx + 0.5) * ISL_CELL + hash(gx, gz, s + 5103) * 600, z = (gz + 0.5) * ISL_CELL + hash(gx, gz, s + 5107) * 600;
        const far = Math.hypot(x - isl.x, z - isl.z) - ISL_SPAWN_R - 1100;    // a wide sea round the spawn's island
        if (hash(gx, gz, s + 5131) < -0.712) {                                  // a city island, where it fits
            const rc = Math.min(1375 + hash(gx, gz, s + 5137) * 75, far);
            if (rc >= 1300) return { gx, gz, x, z, r: rc, city: true };
        }
        let r = 700 + hash(gx, gz, s + 5109) * 200;
        r = Math.min(r, far);
        return r < 380 ? null : { gx, gz, x, z, r };
    }
    // 0 far out at sea .. 1 well inland: the nearest island's distance / its radius, bent by noise (a city's coast less).
    // near (optional) gets the nearest island's cell and its plain distance / radius
    // the 3 x 3 cells round the last cell islandD was asked about: the samples come in runs over one cell (a map tile,
    // a terrain node), and working the nine out again for each was most of their cost
    const idK = { gx: NaN, gz: NaN, s: NaN, isl: null, ix: NaN, iz: NaN, M: null }, idC = [];
    function islandD(x, z, s, isl, near) {
        const gx = Math.floor(x / ISL_CELL), gz = Math.floor(z / ISL_CELL), M = isl && isl.map ? mapOf(isl) : null;
        if (idK.gx !== gx || idK.gz !== gz || idK.s !== s || idK.isl !== isl || idK.M !== M || (isl && (idK.ix !== isl.x || idK.iz !== isl.z))) {
            idC.length = 0;
            for (let j = gz - 1; j <= gz + 1; j++) for (let i = gx - 1; i <= gx + 1; i++) idC.push(islandCell(i, j, s, isl));
            idK.gx = gx; idK.gz = gz; idK.s = s; idK.isl = isl; idK.M = M; idK.ix = isl ? isl.x : NaN; idK.iz = isl ? isl.z : NaN;
        }
        let d = 9, nc = null;
        for (let n = 0; n < 9; n++) {
            const c = idC[n]; if (!c) continue;
            const e = Math.hypot(x - c.x, z - c.z) / c.r; if (e < d) { d = e; nc = c; }
        }
        if (near) { near.c = nc; near.e = d; }
        return d + 0.22 * (nc && nc.city ? 0.35 : 1) * fbm(x / 520, z / 520, 4, s + 5113);
    }
    // the city island whose plateau (with a margin m, of its radius) holds the point, or null; its airport's
    // runway corridor counts too
    function cityAt(x, z, s, isl, m) {
        if (isl && isl.map) { const M = mapOf(isl); return M ? mapSiteAt(M, x, z, s, m || 0, 12) : null; }
        const gx = Math.floor(x / ISL_CELL), gz = Math.floor(z / ISL_CELL);
        for (let j = gz - 1; j <= gz + 1; j++) for (let i = gx - 1; i <= gx + 1; i++) {
            const c = islandCell(i, j, s, isl);
            if (c && c.city && (Math.hypot(x - c.x, z - c.z) < c.r * (CITY_FLAT + (m || 0)) || runwayD(c, x, z, s) < 12)) return c;
        }
        return null;
    }
    // a city's airport: on the side (of four) its seed picks (build.js lays it out there; the side always fits, as
    // the plateau is round and wider than the airport). a runs along the runway, b out from the city's middle.
    // The runway and its taxiway run 1 km either way of the middle, past the plateau: the ground in their
    // corridor is cut down (the low hills) or built up (the beach, the sea) to the plateau, sloping back over 70 m.
    const RWY = { RL: 1000, A: 1030, AI: 1630, B0: 538, B1: 657, SLOPE: 70, BI1: 905, XA0: -1460, XA1: -1130, XB: 2800, TA0: -900, TA1: 420, TB1: 2280 };
    // The international airport (modeled on SFO): 3.2 km runways in a parallel pair (b 610 and 839, to BI1), and a
    // crossing pair running out from the city (a XA0 to XA1, b out to the island's xb, at most XB); past the pair, new
    // land for SFO's terminals (a TA0 to TA1, b BI1 to TB1; build.js sfo.part.js), where it keeps clear of the spawn's island
    let shS = null, shH = 0;
    const seedHash = (s) => { if (s === shS) return shH; shS = s; const t = String(s); let h = 2166136261; for (let k = 0; k < t.length; k++) h = Math.imul(h ^ t.charCodeAt(k), 16777619); return (shH = h | 0); };
    function hh4(a, b, c, d) {
        let h = (Math.imul(a | 0, 374761393) + Math.imul(b | 0, 668265263) + Math.imul(c | 0, 1274126177) + Math.imul(d | 0, 2246822519)) | 0;
        h = Math.imul(h ^ (h >>> 15), 2246822519); h = Math.imul(h ^ (h >>> 13), 3266489917); h ^= h >>> 16;
        return (h >>> 0) / 4294967296;
    }
    const AP_DIRS = [[1, 0], [0, 1], [-1, 0], [0, -1]];
    const apDir = (c) => c.ang != null ? [Math.cos(c.ang), Math.sin(c.ang)] : AP_DIRS[c.ao & 3];   // a drawn map's airport may face any way (ang: radians, from x toward z)
    function airportO(c, s) { if (c.ao != null || c.ang != null) return apDir(c); if (c._ao && c._ao.s === s) return c._ao.o; const o = AP_DIRS[Math.floor(hh4(seedHash(s), c.gx + 130000, c.gz, 4) * 4)]; c._ao = { s, o }; return o; }
    // how far (meters) the point lies outside the runway corridor of a city island (0 inside)
    function runwayD(c, x, z, s) {
        const o = airportO(c, s), dx = x - c.x, dz = z - c.z, a = -dx * o[1] + dz * o[0], b = dx * o[0] + dz * o[1];
        if (!c.intl) return Math.hypot(Math.max(0, Math.abs(a) - RWY.A), Math.max(0, RWY.B0 - b, b - RWY.B1));
        const d1 = Math.hypot(Math.max(0, Math.abs(a) - RWY.AI), Math.max(0, RWY.B0 - b, b - RWY.BI1));
        const d2 = c.xb ? Math.min(d1, Math.hypot(Math.max(0, RWY.XA0 - a, a - RWY.XA1), Math.max(0, RWY.B0 - b, b - c.xb))) : d1;
        return c.sfo ? Math.min(d2, Math.hypot(Math.max(0, RWY.TA0 - a, a - RWY.TA1), Math.max(0, RWY.BI1 - 30 - b, b - RWY.TB1))) : d2;
    }

    // ---------------------------------------------------------------- a drawn map (the map creator, build.js mapc.part.js)
    // isl.map names a map; its data comes in isl.mapData (the workers) or from self.PH_MAPS (the page). The data:
    //   { n: cells a side (ISL_CELL squares from cell gx0, gz0), tex: height samples a side, h: base64 of tex * tex bytes
    //     (row by row from the map's corner; 0..40 the sea floor -40..0 m, 41..255 land 4 m a step), sites: [{ k: 'city' |
    //     'air' | 'cityair' | 'intl', x, z (where it was put: a city's middle, an airport's terminal), ao: 0..3 the airport's
    //     side, name }], ports: [{ x, z }] }
    // Each site is a city cell as islandCell gives them (r 1375; noAir: a city with no airport, airOnly: an airport alone).
    // The ground: the drawn heights, bent and roughened by noise (low hills on the land, ridges on the high ground), flattened
    // to the plateau under each city (its disk), each lone airport (a box round its terminal and apron) and every runway corridor.
    const MAPS = new Map(), MAP_R = 1375, MAP_AIR_B = 500;
    const mapLv = (v) => v <= 40 ? v - 40 : (v - 40) * 4;
    function mapOf(isl) {
        if (!isl || !isl.map) return null;
        let M = MAPS.get(isl.map); if (M) return M;
        const D = isl.mapData || (typeof self !== 'undefined' && self.PH_MAPS && self.PH_MAPS[isl.map]); if (!D) return null;
        M = mapDecode(D); MAPS.set(isl.map, M); return M;
    }
    // ---- the bay (a real map, D.bay: San Francisco Bay out to Antioch, build.js bay.part.js): the heights come in tiles
    // of BT_S meters (BT_G + 3 samples a side, BT_G steps of BT_G0 meters, one extra sample round the edge, decimeters),
    // loaded near the camera (the page's bayTick below, the workers get each one as it arrives: bayPut); everywhere else
    // an overview (D.bay.ov, every D.bay.os meters). Tiles that hold only open sea are not on the server (D.bay.has).
    const BT_S = 2048, BT_G = 64, BT_N = BT_G + 3, BT_G0 = BT_S / BT_G, BAYT = new Map(); let BAYM = null;
    const bayPut = (k, a) => { BAYT.set(k, a); }, bayDrop = (k) => { BAYT.delete(k); };
    const b64i16 = (b) => { const t = atob(b || ''), u = new Uint8Array(t.length); for (let i = 0; i < t.length; i++) u[i] = t.charCodeAt(i); return u; };
    function bayDecode(D) {
        const B = D.bay, ob = b64i16(B.ov), ov = new Int16Array(ob.buffer, 0, ob.length >> 1), U = b64i16(B.u), has = b64i16(B.has);
        const M = { n: D.n | 0, x0: 0, z0: 0, cells: new Map(), site: new Map(), sites: [], bay: { ov, U, has, ow: B.ow | 0, oh: B.oh | 0, os: B.os, tw: B.tw | 0, th: B.th | 0, url: B.url || 'bay/', w: B.w, h: B.h, hbS: B.hb, bw: B.bw | 0, bh: B.bh | 0,
            lm: B.lm, labels: B.labels, mapk: B.mapk, roads: B.roads, hr: B.hr, us: B.us, uw: B.uw | 0, uh: B.uh | 0, ub: B.ub } };   // the landmarks, the map's names and pictures, the roads (build.js bayx.part.js)
        mapSites(M, D); BAYM = M; return M;
    }
    const cr4 = (a, b, c, d, t) => b + 0.5 * t * (c - a + t * (2 * a - 5 * b + 4 * c - d + t * (3 * (b - c) + d - a)));
    function bayHas(B, i, j) { if (i < 0 || j < 0 || i >= B.tw || j >= B.th) return false; const k = j * B.tw + i; return !!(B.has[k >> 3] & (1 << (k & 7))); }
    function bayOv(B, x, z) {                                                          // the overview, bilinear
        const fu = x / B.os, fv = z / B.os, u = Math.floor(fu), v = Math.floor(fv), tu = fu - u, tv = fv - v;
        const at = (a, b) => a < 0 || b < 0 || a >= B.ow || b >= B.oh ? -400 : B.ov[b * B.ow + a];
        const h = (at(u, v) * (1 - tu) + at(u + 1, v) * tu) * (1 - tv) + (at(u, v + 1) * (1 - tu) + at(u + 1, v + 1) * tu) * tv;
        return h / 10;
    }
    function bayBase(M, x, z) {
        const B = M.bay, i = Math.floor(x / BT_S), j = Math.floor(z / BT_S), a = bayHas(B, i, j) && BAYT.get(i + '_' + j);
        if (!a) return Math.max(-60, bayOv(B, x, z));
        const fu = (x - i * BT_S) / BT_G0 + 1, fv = (z - j * BT_S) / BT_G0 + 1, u = Math.min(BT_G, Math.floor(fu)), v = Math.min(BT_G, Math.floor(fv)), tu = fu - u, tv = fv - v;
        const row = (r) => { const o = r * BT_N + u; return cr4(a[o - 1], a[o], a[o + 1], a[o + 2], tu); };   // Catmull-Rom both ways: no creases at 32 m
        return Math.max(-60, cr4(row(v - 1), row(v), row(v + 1), row(v + 2), tv) / 10);
    }
    // a node or patch can be built once every tile under it has come (the page keeps a ring of them round the camera)
    function bayReady(M, x0, z0, size) {
        const B = M.bay, i0 = Math.floor((x0 - 40) / BT_S), i1 = Math.floor((x0 + size + 40) / BT_S), j0 = Math.floor((z0 - 40) / BT_S), j1 = Math.floor((z0 + size + 40) / BT_S);
        for (let j = j0; j <= j1; j++) for (let i = i0; i <= i1; i++) if (bayHas(B, i, j) && !BAYT.has(i + '_' + j)) return false;
        return true;
    }
    // built-up land (0..1, from how many buildings stand there): no woods, the ground paler
    function bayUrban(B, x, z) {
        const fu = x / B.os - 0.5, fv = z / B.os - 0.5, u = Math.floor(fu), v = Math.floor(fv), tu = fu - u, tv = fv - v;
        const at = (a, b) => a < 0 || b < 0 || a >= B.ow || b >= B.oh ? 0 : B.U[b * B.ow + a];
        return ((at(u, v) * (1 - tu) + at(u + 1, v) * tu) * (1 - tv) + (at(u, v + 1) * (1 - tu) + at(u + 1, v + 1) * tu) * tv) / 255;
    }
    function mapSites(M, D) {
        for (const q of D.sites || []) {
            const ao = (q.ao | 0) & 3, ang = typeof q.ang === 'number' && isFinite(q.ang) ? q.ang : null, o = ang != null ? [Math.cos(ang), Math.sin(ang)] : AP_DIRS[ao], air = q.k === 'air' || q.k === 'intlair';
            const x = air ? q.x - o[0] * MAP_AIR_B : q.x, z = air ? q.z - o[1] * MAP_AIR_B : q.z, gx = Math.floor(x / ISL_CELL), gz = Math.floor(z / ISL_CELL), key = gx + ',' + gz;
            if (M.site.has(key)) continue;                                             // one a cell (the editor keeps them so)
            const c = { gx, gz, x, z, r: MAP_R, city: true, ao, ang, name: q.name ? String(q.name).slice(0, 40) : null, map: true };
            if (q.k === 'city') c.noAir = true; if (air) c.airOnly = true;
            if (q.k === 'intl' || q.k === 'intlair') { c.intl = true; c.xb = typeof q.xb === 'number' ? Math.max(1900, Math.min(RWY.XB, q.xb)) : RWY.XB; c.sfo = true; }   // xb: a map may end the cross runways short
            M.site.set(key, c); M.sites.push(c); M.cells.set(key, c);
        }
        for (const p of D.ports || []) {
            const gx = Math.floor(p.x / ISL_CELL), gz = Math.floor(p.z / ISL_CELL), key = gx + ',' + gz;
            let c = M.cells.get(key); if (!c) { c = { gx, gz, x: p.x, z: p.z, r: 300 }; M.cells.set(key, c); }
            if (!c.port) c.port = { x: p.x, z: p.z };
        }
    }
    function mapDecode(D) {
        if (D.bay) return bayDecode(D);
        const n = D.n | 0, tex = D.tex | 0, gx0 = D.gx0 | 0, gz0 = D.gz0 | 0, T = n * ISL_CELL / tex, H = new Float32Array(tex * tex);
        const bin = atob(D.h || ''); for (let i = 0; i < H.length; i++) H[i] = mapLv(i < bin.length ? bin.charCodeAt(i) : 0);
        const M = { n, tex, T, x0: gx0 * ISL_CELL, z0: gz0 * ISL_CELL, H, cells: new Map(), site: new Map(), sites: [] };
        // the land of each cell: where it is (its middle) and how far it reaches, for the homes and the docks
        for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
            let k = 0, sx = 0, sz = 0; const a = Math.floor(i * tex / n), b = Math.floor((i + 1) * tex / n), c0 = Math.floor(j * tex / n), c1 = Math.floor((j + 1) * tex / n);
            for (let v = c0; v < c1; v++) for (let u = a; u < b; u++) if (H[v * tex + u] > 0) { k++; sx += u; sz += v; }
            if (k < 6) continue;
            const x = M.x0 + (sx / k + 0.5) * T, z = M.z0 + (sz / k + 0.5) * T; let r = 0;
            for (let v = c0; v < c1; v++) for (let u = a; u < b; u++) if (H[v * tex + u] > 0) r = Math.max(r, Math.hypot(M.x0 + (u + 0.5) * T - x, M.z0 + (v + 0.5) * T - z));
            M.cells.set((gx0 + i) + ',' + (gz0 + j), { gx: gx0 + i, gz: gz0 + j, x, z, r: Math.max(150, r + T) });
        }
        mapSites(M, D);
        return M;
    }
    // a lone airport's box (its terminal, apron, hangar, tower and road; the runway's corridor is runwayD's): how far outside
    function mapAirD(c, x, z) {
        const o = apDir(c), dx = x - c.x, dz = z - c.z, a = -dx * o[1] + dz * o[0], b = dx * o[0] + dz * o[1];
        return Math.hypot(Math.max(0, Math.abs(a) - 470), Math.max(0, 330 - b, b - 690));
    }
    function mapSiteAt(M, x, z, s, m, rw) {
        const gx = Math.floor(x / ISL_CELL), gz = Math.floor(z / ISL_CELL);
        for (let j = gz - 1; j <= gz + 1; j++) for (let i = gx - 1; i <= gx + 1; i++) {
            const c = M.site.get(i + ',' + j); if (!c) continue;
            if (!c.airOnly && Math.hypot(x - c.x, z - c.z) < c.r * (CITY_FLAT + m)) return c;
            if (c.airOnly && mapAirD(c, x, z) < c.r * m + 1) return c;
            if (!c.noAir && runwayD(c, x, z, s) < rw) return c;
        }
        return null;
    }
    // the drawn ground at a point, before the flattening
    function mapBase(M, x, z, s) {
        const fu = (x - M.x0) / M.T - 0.5, fv = (z - M.z0) / M.T - 0.5, tex = M.tex, H = M.H;
        const at = (u, v) => u < 0 || v < 0 || u >= tex || v >= tex ? -40 : H[v * tex + u];
        const u0 = Math.floor(fu), v0 = Math.floor(fv), tu = fu - u0, tv = fv - v0;
        const a = at(u0, v0), b = at(u0 + 1, v0), c = at(u0, v0 + 1), d = at(u0 + 1, v0 + 1);
        const su = tu * tu * (3 - 2 * tu), sv = tv * tv * (3 - 2 * tv);             // smoothstep between samples: no creases along the grid
        const h0 = a + (b - a) * su + (c - a) * sv + (a - b - c + d) * su * sv;
        const floor = -40 + 6 * fbm(x / 900, z / 900, 3, s + 5117);
        if (h0 <= -39.5) return floor;
        let h = h0 + 11 * fbm(x / 380, z / 380, 3, s + 7001) * smooth(-34, -12, h0) * (1 - smooth(40, 120, h0));   // the coast bent
        if (h > 0) h += (3 + 0.1 * h0) * fbm(x / 240, z / 240, 4, s + 7003) * smooth(0, 14, h);               // hills on the land, the beaches smooth
        const mt = smooth(140, 480, h0);
        if (mt > 0) h += mt * 0.32 * h0 * (ridged(x / 760, z / 760, 5, s + 7005) - 0.45) * 2;                     // ridges on the high ground
        return h0 < -36 ? floor + (h - floor) * smooth(-39.5, -36, h0) : h;
    }
    function mapHeight(s, isl) {
        const M = mapOf(isl), g0 = CITY_H - CITY_SINK;
        if (!M) { const sea = () => -40; sea.cityAt = () => null; return sea; }
        const height = function height(x, z) {
            let h = M.bay ? bayBase(M, x, z) : mapBase(M, x, z, s);
            const gx = Math.floor(x / ISL_CELL), gz = Math.floor(z / ISL_CELL);
            for (let j = gz - 1; j <= gz + 1; j++) for (let i = gx - 1; i <= gx + 1; i++) {
                const c = M.site.get(i + ',' + j); if (!c) continue;
                if (!c.airOnly) { const d = Math.hypot(x - c.x, z - c.z), rp = c.r * CITY_FLAT; if (d < rp + 220) h = g0 + (h - g0) * smooth(rp, rp + 220, d); }
                else { const d = mapAirD(c, x, z); if (d < 160) h = g0 + (h - g0) * smooth(0, 160, d); }
                if (!c.noAir) { const d = runwayD(c, x, z, s); if (d < RWY.SLOPE) h = g0 + (h - g0) * smooth(0, RWY.SLOPE, d); }
            }
            return h;
        };
        height.cityAt = (x, z, m) => mapSiteAt(M, x, z, s, m || 0, 12);
        height.map = M;
        if (M.bay) { height.ready = (x0, z0, size) => bayReady(M, x0, z0, size); height.bare = (x, z) => bayUrban(M.bay, x, z) > 0.22; }   // the towns: no woods, no palms, no grass
        return height;
    }
    function makeHeight(seed, isl) {
        const s = seed | 0;
        if (isl && isl.map) return mapHeight(s, isl);
        if (isl) {
            const land = makeHeight(seed, null), near = { c: null, e: 9 }, g0 = CITY_H - CITY_SINK;
            const height = function height(x, z) {
                const h = base(x, z), c = near.c;
                // the international airport's corridors run far out to sea, where another island may be the nearest
                const d = Math.min(c && c.city ? runwayD(c, x, z, s) : 1e9, runwayD(intlObj(s, isl), x, z, s)); if (d >= RWY.SLOPE) return h;
                return g0 + (h - g0) * smooth(0, RWY.SLOPE, d);                   // the runway's corridor
            };
            const base = function (x, z) {
                const d = islandD(x, z, s, isl, near);
                if (d > 1.15) return -40 + 6 * fbm(x / 900, z / 900, 3, s + 5117);
                const k = 1 - smooth(0.72, 1.12, d);                            // 1 inland, 0 at sea
                let h;
                if (near.c && near.c.city) {                                    // a city island: the plateau, low hills round it
                    const f = 1 - smooth(CITY_FLAT, CITY_FLAT + 0.08, near.e);
                    const g0 = CITY_H - CITY_SINK;
                    h = f >= 1 ? g0 : g0 + (1 - f) * 0.25 * (land(x, z, 1) - g0);
                } else h = land(x, z, smooth(0.45, 0.85, d));                  // mountains only in the islands' hearts
                const floor = -40 + 6 * fbm(x / 900, z / 900, 3, s + 5117);
                return floor + (h - floor) * k;
            };
            height.cityAt = (x, z, m) => cityAt(x, z, s, isl, m);              // the trees keep off the cities
            return height;
        }
        return function height(x, z, flat) {
            // domain warp: bends ranges and valleys so nothing runs in straight lines
            const wx = x + 260 * fbm(x / 2100, z / 2100, 3, s + 11);
            const wz = z + 260 * fbm(x / 2100 + 5.2, z / 2100 + 1.3, 3, s + 23);
            const cont = fbm(wx / 5200, wz / 5200, 4, s + 37);           // where the ranges are
            const mtn = smooth(-0.2, 0.25, cont) * (flat ? 1 - flat : 1);
            const lows = 70 * fbm(wx / 1300, wz / 1300, 4, s + 41);       // basins and low rises
            const hills = 26 * fbm(wx / 260, wz / 260, 5, s + 53) * (1 - 0.6 * mtn);
            let h = 18 + lows + hills;
            if (mtn > 0) {
                const e = eroded(wx / 1500, wz / 1500, 9, s + 67);         // massifs and valleys
                const r = ridged(wx / 850, wz / 850, 5, s + 79);           // crests
                const m = Math.max(0, e * 0.55 + 0.45);
                h += mtn * (760 * m * m + 300 * r * (0.3 + m));
            }
            return h;
        };
    }

    // ---------------------------------------------------------------- biomes
    // Deserts (sand, only cacti), the dry land a few hundred meters round them, dry patches of
    // their own elsewhere, and where the forests grow. All from seeded noise like the height, so
    // the 3D ground, the trees and the world map agree everywhere. Writes into out:
    //   [0] dry  0..1  grass turning tan and dry      [1] sand 0..1  desert sand
    //   [2] forest 0..1  how thick the woods are here (before altitude and dryness)
    // drawn (a drawn map: no deserts or dry patches, as nothing to draw them with; the woods as anywhere)
    function makeBiome(seed, drawn) {
        const s = seed | 0;
        return function biome(x, z, h, out) {
            const low = 1 - smooth(140, 300, h);                       // deserts lie low
            const d = fbm(x / 9000, z / 9000, 4, s + 101) + 0.035 * fbm(x / 600, z / 600, 2, s + 103);
            const sand = smooth(0.375, 0.405, d) * low;
            const ring = smooth(0.29, 0.375, d) * low;                 // the dry belt round a desert
            const p = fbm(x / 1800, z / 1800, 4, s + 113);
            const patch = smooth(0.2, 0.32, p) * 0.85 * (1 - smooth(380, 560, h));
            const dry = Math.max(ring, patch, sand);
            const f = fbm(x / 700, z / 700, 4, s + 127) + 0.3 * fbm(x / 110, z / 110, 2, s + 131);
            const forest = smooth(-0.02, 0.2, f) * (1 - 0.75 * dry) * (1 - sand);
            if (drawn && BAYM) { const u = bayUrban(BAYM.bay, x, z); out[0] = 0.4 * (1 - u) * smooth(4, 30, h); out[1] = 0; out[2] = smooth(0.05, 0.3, f) * (1 - smooth(0.04, 0.25, u)); out[3] = u; return out; }   // the bay: golden hills, the towns paved
            if (drawn) { out[0] = 0; out[1] = 0; out[2] = smooth(-0.02, 0.2, f); return out; }
            out[0] = dry; out[1] = sand; out[2] = forest;
            return out;
        };
    }

    // ---------------------------------------------------------------- one node's mesh
    // GRID x GRID quads over size x size meters, corner (x0, z0) in world meters (doubles).
    // Positions are local to the corner. Normals come from the height function one grid step
    // either side, so they match across node edges. Skirts hang SKIRT meters below each edge.
    function buildNode(height, x0, z0, size, GRID, biome) {
        const n = GRID + 1, step = size / GRID;
        const H = new Float64Array((n + 2) * (n + 2));    // one extra ring for the normals
        for (let j = -1; j <= n; j++)
            for (let i = -1; i <= n; i++)
                H[(j + 1) * (n + 2) + (i + 1)] = height(x0 + i * step, z0 + j * step);
        const hAt = (i, j) => H[(j + 1) * (n + 2) + (i + 1)];
        const skirt = step * 1.5 + size * 0.01;
        const nv = n * n + 4 * n;
        const pos = new Float32Array(nv * 3), nor = new Float32Array(nv * 3), uv = new Float32Array(nv * 2);
        // per vertex: dry, sand (the terrain shader reads them as the vertex color)
        const col = biome ? new Float32Array(nv * 4) : null, B = biome ? new Float32Array(n * n * 3) : null, bo = [0, 0, 0, 0];
        if (biome) for (let j = 0; j < n; j++) for (let i = 0; i < n; i++) {
            bo[3] = 0; biome(x0 + i * step, z0 + j * step, hAt(i, j), bo); B[(j * n + i) * 3] = bo[0]; B[(j * n + i) * 3 + 1] = bo[1]; B[(j * n + i) * 3 + 2] = bo[3];
        }
        let minY = Infinity, maxY = -Infinity, v = 0;
        const put = (i, j, y) => {
            const hx = hAt(i + 1, j) - hAt(i - 1, j), hz = hAt(i, j + 1) - hAt(i, j - 1);
            const nx = -hx, ny = 2 * step, nz = -hz, l = Math.hypot(nx, ny, nz);
            pos[v * 3] = i * step; pos[v * 3 + 1] = y; pos[v * 3 + 2] = j * step;
            nor[v * 3] = nx / l; nor[v * 3 + 1] = ny / l; nor[v * 3 + 2] = nz / l;
            uv[v * 2] = i / GRID; uv[v * 2 + 1] = j / GRID;
            if (col) { col[v * 4] = B[(j * n + i) * 3]; col[v * 4 + 1] = B[(j * n + i) * 3 + 1]; col[v * 4 + 2] = B[(j * n + i) * 3 + 2]; col[v * 4 + 3] = 1; }   // b: paved (the bay)
            return v++;
        };
        for (let j = 0; j < n; j++)
            for (let i = 0; i < n; i++) {
                const y = hAt(i, j); put(i, j, y);
                if (y < minY) minY = y; if (y > maxY) maxY = y;
            }
        const nTri = 2 * GRID * GRID + 8 * GRID;
        const idx = new Uint32Array(nTri * 3);
        let k = 0;
        const tri = (a, b, c) => { idx[k++] = a; idx[k++] = b; idx[k++] = c; };
        // two triangles per cell, split on the a-d diagonal: (a, c, d) and (a, d, b) - counter-
        // clockwise seen from above. surfaceAt() uses the same split.
        for (let j = 0; j < GRID; j++)
            for (let i = 0; i < GRID; i++) {
                const a = j * n + i, b = a + 1, c = a + n, d = c + 1;
                tri(a, c, d); tri(a, d, b);
            }
        // skirts: the four edges, each walked so its strip faces outward
        const edges = [
            [...Array(n).keys()].map(i => [i, 0]),                       // z = 0 (north)
            [...Array(n).keys()].map(j => [GRID, j]),                    // x = size (east)
            [...Array(n).keys()].map(i => [GRID - i, GRID]),             // z = size (south)
            [...Array(n).keys()].map(j => [0, GRID - j]),                // x = 0 (west)
        ];
        for (const e of edges) {
            const low = e.map(([i, j]) => put(i, j, hAt(i, j) - skirt));
            for (let t = 0; t < GRID; t++) {
                const a = e[t][1] * n + e[t][0], b = e[t + 1][1] * n + e[t + 1][0];
                tri(a, b, low[t + 1]); tri(a, low[t + 1], low[t]);
            }
        }
        return { x0, z0, size, pos, nor, uv, idx, col, minY: minY - skirt, maxY, tris: nTri, surfaceTris: 2 * GRID * GRID };
    }

    return { hash, noised, fbm, eroded, ridged, smooth, makeHeight, makeBiome, buildNode, islandCell, islandD, cityAt, airportO, runwayD, RWY, mapOf, MAP_R, MAP_AIR_B, ISL_CELL, CITY_H, CITY_FLAT, CITY_IN, CITY_SINK, bayPut, bayDrop, bayHas, BT_S };
}

const C = core();

// ---------------------------------------------------------------- the quadtree manager
class Terrain {
    constructor(o = {}) {
        this.seed = o.seed | 0;
        this.GRID = o.grid || 32;               // quads per node side
        this.MIN = o.minSize || 64;             // finest node, meters (2 m between vertices at grid 32)
        this.LEVELS = o.levels || 8;            // node sizes MIN, 2 MIN, ... MIN * 2^(LEVELS-1)
        this.SPLIT = o.split || 1.0;            // split while closer than SPLIT x size
        this.FAR = o.far || 6000;               // draw distance, meters
        this.REBASE = o.rebase || 1024;         // origin step, meters (a multiple of every texture tile)
        this.CACHE = o.cache || 600;            // nodes kept built
        // high up (over LOW m, 250 ft, above the ground) the finest nodes are not made: COARSE[0] m nodes from there,
        // COARSE[1] m over HIGH m; the finer ones made before are let go, and only COARSE_CACHE nodes are kept
        this.LOW = o.low || 76; this.HIGH = o.high || 600; this.COARSE = o.coarse || [256, 512]; this.COARSE_CACHE = o.coarseCache || 150;
        this.floor = 0;                         // the finest level made now
        this.islands = o.islands || null;      // { x, z } of the spawn: islands in a sea; null: one land
        this.height = C.makeHeight(this.seed, this.islands);
        this.biome = C.makeBiome(this.seed, !!(this.islands && this.islands.map));
        this.origin = [0, 0];                   // world meters (multiples of REBASE)
        this.nodes = new Map();                 // key -> {key, level, x0, z0, size, state, data, used}
        this.queue = []; this.busy = 0; this.frame = 0;
        this.onRebase = o.onRebase || null;     // (dx, dz): everything local must move by -dx, -dz
        this.useWorker = o.worker !== false && typeof Worker !== 'undefined' && typeof Blob !== 'undefined';
        this.workers = [];
        if (this.useWorker) {
            try {
                const src = '(' + core.toString() + ')';
                const body = `const C = ${src}(); const height = C.makeHeight(${this.seed}, ${islSrc(this.islands)}), biome = C.makeBiome(${this.seed}, ${!!(this.islands && this.islands.map)});
                    onmessage = e => { const q = e.data; ${BAY_MSG} const d = C.buildNode(height, q.x0, q.z0, q.size, q.grid, biome);
                        postMessage({ key: q.key, d }, [d.pos.buffer, d.nor.buffer, d.uv.buffer, d.idx.buffer, d.col.buffer]); };`;
                const url = URL.createObjectURL(new Blob([body], { type: 'text/javascript' }));
                const nw = Math.max(1, Math.min(3, ((global.navigator && navigator.hardwareConcurrency) || 2) - 1));
                for (let i = 0; i < nw; i++) {
                    const w = new Worker(url);
                    w.onmessage = e => this._done(e.data.key, e.data.d);
                    w.onerror = () => { this.useWorker = false; };
                    this.workers.push(w);
                }
            } catch (_) { this.useWorker = false; }
        }
        if (this.height.ready) this._unbay = bayBind(q => { for (const w of this.workers) w.postMessage(q); });
    }
    key(level, ix, iz) { return level + ':' + ix + ':' + iz; }
    node(level, ix, iz) {
        const k = this.key(level, ix, iz);
        let n = this.nodes.get(k);
        if (!n) {
            const size = this.MIN * 2 ** level;
            n = { key: k, level, ix, iz, size, x0: ix * size, z0: iz * size, state: 'new', data: null, used: 0 };
            this.nodes.set(k, n);
        }
        return n;
    }
    // distance from the camera to a node's square (and the camera's height over the ground)
    dist(n, cx, cz, above) {
        const dx = Math.max(n.x0 - cx, 0, cx - (n.x0 + n.size)), dz = Math.max(n.z0 - cz, 0, cz - (n.z0 + n.size));
        return Math.hypot(dx, dz, above);
    }
    // the exact height of the drawn finest mesh at a world point
    surfaceAt(x, z) {
        const s = this.MIN / this.GRID, i = Math.floor(x / s), j = Math.floor(z / s), fx = x / s - i, fz = z / s - j;
        const a = this.height(i * s, j * s), d = this.height((i + 1) * s, (j + 1) * s);
        if (fz >= fx) { const c = this.height(i * s, (j + 1) * s); return a + (c - a) * fz + (d - c) * fx; }   // triangle a, c, d
        const b = this.height((i + 1) * s, j * s); return a + (b - a) * fx + (d - b) * fz;                     // triangle a, d, b
    }
    // Per frame: camera in WORLD meters. Returns the nodes to draw (each fully built).
    update(cx, cy, cz, budgetMs = 4) {
        this.frame++;
        if (this.height.ready && !global.PH_BAY_HOLD) bayTick(this.height.map, cx, cz);   // held while the title is up (the page's PH_BAY_HOLD)
        // origin: follow the camera in REBASE steps
        const ox = Math.round(cx / this.REBASE) * this.REBASE, oz = Math.round(cz / this.REBASE) * this.REBASE;
        if (ox !== this.origin[0] || oz !== this.origin[1]) {
            const dx = ox - this.origin[0], dz = oz - this.origin[1];
            this.origin = [ox, oz];
            if (this.onRebase) this.onRebase(dx, dz);
        }
        const above = Math.max(0, cy - this.height(cx, cz));
        const lvOf = (m) => Math.max(0, Math.min(this.LEVELS - 1, Math.round(Math.log2(m / this.MIN))));
        const fl = above > this.HIGH ? lvOf(this.COARSE[1]) : above > this.LOW * 1.2 || (this.floor > 0 && above > this.LOW) ? lvOf(this.COARSE[0]) : 0;
        this.floor = fl;
        const want = [], draw = [];
        const visit = n => {
            n.used = this.frame;
            if (n.level > fl && this.dist(n, cx, cz, above) < this.SPLIT * n.size) {
                const kids = [0, 1, 2, 3].map(q => this.node(n.level - 1, n.ix * 2 + (q & 1), n.iz * 2 + (q >> 1)));
                const parts = kids.map(visit);
                if (parts.every(p => p)) return [].concat(...parts);
                // not every child is ready: keep drawing this node meanwhile (it is wanted too)
            }
            if (n.state === 'ready') return [n];
            if (n.state === 'new' && (n.level > 5 || !this.height.ready || this.height.ready(n.x0, n.z0, n.size))) want.push(n);
            if (n.level > 0 && n.level <= fl) { const r = had(n); if (r) return r; }   // just gone coarse: the finer ones drawn till it comes
            return null;
        };
        const had = n => {                      // the finer nodes already made under n, if they cover it (nothing new is asked for)
            const kids = [0, 1, 2, 3].map(q => this.nodes.get(this.key(n.level - 1, n.ix * 2 + (q & 1), n.iz * 2 + (q >> 1))));
            if (kids.some(k => !k)) return null;
            const parts = kids.map(k => { k.used = this.frame; return k.state === 'ready' ? [k] : k.level > 0 ? had(k) : null; });
            return parts.every(q => q) ? [].concat(...parts) : null;
        };
        const R = this.MIN * 2 ** (this.LEVELS - 1);
        const r0x = Math.floor((cx - this.FAR) / R), r1x = Math.floor((cx + this.FAR) / R);
        const r0z = Math.floor((cz - this.FAR) / R), r1z = Math.floor((cz + this.FAR) / R);
        for (let iz = r0z; iz <= r1z; iz++)
            for (let ix = r0x; ix <= r1x; ix++) {
                const root = this.node(this.LEVELS - 1, ix, iz);
                if (this.dist(root, cx, cz, 0) > this.FAR) continue;
                const p = visit(root);
                if (p) draw.push(...p);
            }
        // build what is wanted, nearest and coarsest first (coarse nodes cover the most ground)
        want.sort((a, b) => this.dist(a, cx, cz, above) / a.size - this.dist(b, cx, cz, above) / b.size);
        this._build(want, budgetMs);
        this._evict();
        return draw;
    }
    _build(want, budgetMs) {
        if (this.useWorker && this.workers.length) {
            const cap = this.workers.length * 3;
            for (const n of want) {
                if (this.busy >= cap) break;
                n.state = 'building'; this.busy++;
                this.workers[this.busy % this.workers.length].postMessage(
                    { key: n.key, x0: n.x0, z0: n.z0, size: n.size, grid: this.GRID });
            }
            return;
        }
        const t0 = (global.performance || Date).now();
        for (const n of want) {
            n.data = C.buildNode(this.height, n.x0, n.z0, n.size, this.GRID, this.biome); n.state = 'ready';
            if ((global.performance || Date).now() - t0 > budgetMs) break;
        }
    }
    _done(key, d) {
        this.busy--;
        const n = this.nodes.get(key);
        if (n) { n.data = d; n.state = 'ready'; }
    }
    _evict() {
        const cap = this.floor > 0 ? this.COARSE_CACHE : this.CACHE;
        const fine = this.floor > 0 && [...this.nodes.values()].some(n => n.level < this.floor && n.used < this.frame - 2 && n.state !== 'building');
        if (this.nodes.size <= cap && !fine) return;
        const old = [...this.nodes.values()].filter(n => n.used < this.frame - 2 && n.state !== 'building')
            .sort((a, b) => (a.level < this.floor ? 0 : 1) - (b.level < this.floor ? 0 : 1) || a.used - b.used);
        const nf = old.filter(n => n.level < this.floor).length;
        for (const n of old.slice(0, Math.max(nf, this.nodes.size - cap))) {
            if (this.onDrop) this.onDrop(n);
            this.nodes.delete(n.key);
        }
    }
    dispose() { for (const w of this.workers) w.terminate(); this.workers = []; if (this._unbay) this._unbay(); }
}

// ---------------------------------------------------------------- the bay's height tiles (the page)
// Every Terrain and Flora of a bay map binds its workers here: each tile goes to them as it arrives, and goes again
// from them when it is dropped. bayTick keeps the tiles within R of the camera (nearest first, a few at a time).
const BAY = { subs: new Set(), have: new Map(), busy: 0, R: 5600, KEEP: 8200, last: 0 };
function bayBind(post) { BAY.subs.add(post); for (const [k, a] of BAY.have) post({ bt: k, d: a }); return () => BAY.subs.delete(post); }
function bayTick(M, cx, cz) {
    const B = M && M.bay; if (!B) return;
    const S = C.BT_S, R = BAY.R, i0 = Math.floor((cx - R) / S), i1 = Math.floor((cx + R) / S), j0 = Math.floor((cz - R) / S), j1 = Math.floor((cz + R) / S), want = [];
    for (let j = j0; j <= j1; j++) for (let i = i0; i <= i1; i++) {
        if (!C.bayHas(B, i, j)) continue; const k = i + '_' + j; if (BAY.have.has(k)) continue;
        const d = Math.hypot(Math.max(i * S - cx, 0, cx - (i + 1) * S), Math.max(j * S - cz, 0, cz - (j + 1) * S)); if (d < R) want.push([d, k]);
    }
    want.sort((a, b) => a[0] - b[0]);
    const now = (global.performance || Date).now();
    for (const [d, k] of want) {
        if (BAY.busy >= 3 || (d > 2500 && now - BAY.last < 60)) break;                // the near ones at once, the rest one by one
        BAY.last = now;
        BAY.busy++; BAY.have.set(k, null);
        fetch(B.url + 't/' + k + '.bin').then(r => r.ok ? r.arrayBuffer() : Promise.reject(r.status)).then(buf => {
            BAY.busy--; if (!BAY.have.has(k)) return;
            const a = new Int16Array(buf); BAY.have.set(k, a); C.bayPut(k, a); for (const f of BAY.subs) f({ bt: k, d: a });
        }).catch(() => { BAY.busy--; BAY.have.delete(k); });
    }
    if (BAY.have.size > 60) for (const [k, a] of BAY.have) {                    // far behind: forget it
        if (!a) continue; const [i, j] = k.split('_').map(Number);
        if (Math.hypot(Math.max(i * S - cx, 0, cx - (i + 1) * S), Math.max(j * S - cz, 0, cz - (j + 1) * S)) < BAY.KEEP) continue;
        BAY.have.delete(k); C.bayDrop(k); for (const f of BAY.subs) f({ bdrop: k });
    }
}
// a worker's message handler for the tiles (put in front of its own)
const BAY_MSG = `if (q.bt) { C.bayPut(q.bt, q.d); return; } if (q.bdrop) { C.bayDrop(q.bdrop); return; }`;
// an islands object as source for a worker: a drawn map's data goes with it (the page keeps it in self.PH_MAPS)
function islSrc(isl) { return JSON.stringify(isl && isl.map ? Object.assign({}, isl, { mapData: (global.PH_MAPS || {})[isl.map] || null }) : isl || null); }
// coreSrc: the core's source, for workers of other tools (the world map) that need the same heights
const API = { Terrain, core: C, islSrc, bayBind, bayTick, BAY, BAY_MSG, coreSrc: '(' + core.toString() + ')' };
if (typeof module !== 'undefined' && module.exports) module.exports = API;
else global.PHTerrain = API;
})(typeof self !== 'undefined' ? self : this);
