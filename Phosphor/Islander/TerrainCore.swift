import Foundation

// Islander's infinite terrain, the engine-independent core: a line-by-line port of terrain.js core().
// The same seed gives the same world as the web game: the hashing reproduces JavaScript's 32-bit
// integer math (Math.imul, |0, >>>) exactly, and everything else is the same double-precision math.
// Not yet here: drawn maps (MAP CREATOR) and the San Francisco Bay map; they come with their stages.

// ---- JavaScript's 32-bit integer operations
@inline(__always) func toI32(_ v: Int) -> Int32 { Int32(truncatingIfNeeded: v) }
@inline(__always) func toI32(_ v: Double) -> Int32 {           // ToInt32 of a JS number (|0)
    guard v.isFinite else { return 0 }
    let t = v.rounded(.towardZero).truncatingRemainder(dividingBy: 4294967296)
    return Int32(truncatingIfNeeded: Int64(t))
}
@inline(__always) func imul(_ a: Int32, _ b: Int32) -> Int32 { a &* b }
@inline(__always) func bits(_ u: UInt32) -> Int32 { Int32(bitPattern: u) }
@inline(__always) func ushr(_ h: Int32, _ n: UInt32) -> Int32 { Int32(bitPattern: UInt32(bitPattern: h) >> n) }
@inline(__always) func u32(_ h: Int32) -> Double { Double(UInt32(bitPattern: h)) }

enum TC {
    static func hash(_ ix: Int, _ iz: Int, _ seed: Int) -> Double {
        var h = imul(toI32(ix), 0x27d4eb2d) ^ imul(toI32(iz), 0x165667b1) ^ imul(toI32(seed), bits(0x9e3779b1))
        h = imul(h ^ ushr(h, 15), bits(0x85ebca6b))
        h = imul(h ^ ushr(h, 13), bits(0xc2b2ae35))
        h ^= ushr(h, 16)
        return u32(h) / 2147483647.5 - 1
    }

    // 2D value noise with analytic derivatives (quintic fade): (value, d/dx, d/dz)
    @inline(__always) static func noised(_ x: Double, _ z: Double, _ seed: Int) -> (Double, Double, Double) {
        let fxl = x.rounded(.down), fzl = z.rounded(.down)
        let ix = Int(fxl), iz = Int(fzl), fx = x - fxl, fz = z - fzl
        let ux = fx * fx * fx * (fx * (fx * 6 - 15) + 10), uz = fz * fz * fz * (fz * (fz * 6 - 15) + 10)
        let dux = 30 * fx * fx * (fx * (fx - 2) + 1), duz = 30 * fz * fz * (fz * (fz - 2) + 1)
        let a = hash(ix, iz, seed), b = hash(ix + 1, iz, seed), c = hash(ix, iz + 1, seed), d = hash(ix + 1, iz + 1, seed)
        let k = a - b - c + d
        return (a + (b - a) * ux + (c - a) * uz + k * ux * uz, dux * ((b - a) + k * uz), duz * ((c - a) + k * ux))
    }

    static func fbm(_ x: Double, _ z: Double, _ oct: Int, _ seed: Int) -> Double {
        var a = 0.0, b = 0.5, f = 1.0, n = 0.0
        for i in 0..<oct { a += b * noised(x * f, z * f, seed + i * 131).0; n += b; b *= 0.5; f *= 2.03 }
        return a / n
    }

    // eroded fBm: each octave damped where the ones before it are steep
    static func eroded(_ x: Double, _ z: Double, _ oct: Int, _ seed: Int) -> Double {
        var a = 0.0, b = 1.0, dx = 0.0, dz = 0.0, px = x, pz = z
        for i in 0..<oct {
            let n = noised(px, pz, seed + i * 977)
            dx += n.1; dz += n.2
            a += b * n.0 / (1 + dx * dx + dz * dz)
            b *= 0.5
            let qx = 1.6 * px - 1.2 * pz, qz = 1.2 * px + 1.6 * pz
            px = qx; pz = qz
        }
        return a
    }

    static func ridged(_ x: Double, _ z: Double, _ oct: Int, _ seed: Int) -> Double {
        var a = 0.0, b = 0.5, f = 1.0, w = 1.0, n = 0.0
        for i in 0..<oct {
            var r = 1 - abs(noised(x * f, z * f, seed + i * 613).0)
            r *= r; r *= w; w = min(1, r * 2)
            a += r * b; n += b; b *= 0.5; f *= 2.1
        }
        return a / n
    }

    @inline(__always) static func smooth(_ e0: Double, _ e1: Double, _ v: Double) -> Double {
        let t = min(1, max(0, (v - e0) / (e1 - e0))); return t * t * (3 - 2 * t)
    }

    static func hh4(_ a: Int, _ b: Int, _ c: Int, _ d: Int) -> Double {
        let s = Int64(imul(toI32(a), 374761393)) + Int64(imul(toI32(b), 668265263)) + Int64(imul(toI32(c), 1274126177)) + Int64(imul(toI32(d), bits(2246822519)))
        var h = Int32(truncatingIfNeeded: s)
        h = imul(h ^ ushr(h, 15), bits(2246822519)); h = imul(h ^ ushr(h, 13), bits(3266489917)); h ^= ushr(h, 16)
        return u32(h) / 4294967296
    }

    // FNV-1a over the seed's decimal digits (seedHash)
    static func seedHash(_ s: Int) -> Int {
        var h = bits(2166136261)
        for ch in String(s).utf16 { h = imul(h ^ Int32(ch), 16777619) }
        return Int(h)
    }

    static let ISL_CELL = 3600.0, ISL_SPAWN_R = 1900.0, CITY_H = 3.5, CITY_FLAT = 0.66, CITY_IN = 0.64, CITY_SINK = 0.5
    struct Rwy { static let RL = 1000.0, A = 1030.0, AI = 1630.0, B0 = 538.0, B1 = 657.0, SLOPE = 70.0, BI1 = 905.0
                 static let XA0 = -1460.0, XA1 = -1130.0, XB = 2800.0, TA0 = -900.0, TA1 = 420.0, TB1 = 2280.0 }
    static let AP_DIRS: [(Double, Double)] = [(1, 0), (0, 1), (-1, 0), (0, -1)]
}

// one island of the sea (islandCell): where it is, how big, and what is on it
final class IslandCell {
    let gx: Int, gz: Int
    var x: Double, z: Double, r: Double
    var spawn = false, city = false, intl = false, sfo = false
    var xb = 0.0
    var ao: Int? = nil, ang: Double? = nil
    var noAir = false, airOnly = false
    var name: String? = nil
    init(gx: Int, gz: Int, x: Double, z: Double, r: Double) { self.gx = gx; self.gz = gz; self.x = x; self.z = z; self.r = r }
}

// The world for one seed: the height and biome functions (makeHeight, makeBiome) and the island layout.
final class TerrainWorld {
    let seed: Int
    let isl: (x: Double, z: Double)?           // the spawn, for an island world; nil: one big land
    private var intlCellV: (gx: Int, gz: Int)!
    private var intlObjV: IslandCell!

    init(seed: Int, islands: (x: Double, z: Double)?) {
        self.seed = Int(toI32(seed)); isl = islands
        if let i = islands { intlCellV = computeIntlCell(i); intlObjV = computeIntlObj(i) }
    }

    // ---- islands
    private func computeIntlCell(_ isl: (x: Double, z: Double)) -> (gx: Int, gz: Int) {
        let s = seed
        let sgx = Int((isl.x / TC.ISL_CELL).rounded(.down)), sgz = Int((isl.z / TC.ISL_CELL).rounded(.down))
        var best: IslandCell? = nil, bd = Double.infinity
        for j in (sgz - 5)...(sgz + 5) { for i in (sgx - 5)...(sgx + 5) {
            guard let c = islandCell0(i, j, s, isl), c.city else { continue }
            let d = hypot(c.x - isl.x, c.z - isl.z); if d < bd { bd = d; best = c }
        } }
        return best.map { ($0.gx, $0.gz) } ?? (sgx + 2, sgz)
    }
    private func computeIntlObj(_ isl: (x: Double, z: Double)) -> IslandCell {
        let s = seed, I = intlCellV!, gx = I.gx, gz = I.gz
        var c = islandCell0(gx, gz, s, isl)
        if c == nil || !c!.city {
            let x = (Double(gx) + 0.5) * TC.ISL_CELL + TC.hash(gx, gz, s + 5103) * 600, z = (Double(gz) + 0.5) * TC.ISL_CELL + TC.hash(gx, gz, s + 5107) * 600
            let n = IslandCell(gx: gx, gz: gz, x: x, z: z, r: min(1400, hypot(x - isl.x, z - isl.z) - TC.ISL_SPAWN_R - 1100)); n.city = true; c = n
        }
        let cc = c!
        cc.intl = true
        let o = airportO(cc, s)
        func W(_ a: Double, _ b: Double) -> (Double, Double) { (cc.x - a * o.1 + b * o.0, cc.z + a * o.0 + b * o.1) }
        cc.xb = 0
        var B = TC.Rwy.XB
        while B >= 1900 {
            var ok = true
            var b = TC.Rwy.BI1
            while b <= B && ok {
                for a in [TC.Rwy.XA0, TC.Rwy.XA1] { let p = W(a, b); if hypot(p.0 - isl.x, p.1 - isl.z) < TC.ISL_SPAWN_R + 450 { ok = false } }
                b += 100
            }
            if ok { cc.xb = B; break }
            B -= 50
        }
        cc.sfo = true
        for a in [TC.Rwy.TA0, TC.Rwy.TA1] {
            var b = TC.Rwy.BI1
            while b <= TC.Rwy.TB1 { let p = W(a, b); if hypot(p.0 - isl.x, p.1 - isl.z) < TC.ISL_SPAWN_R + 450 { cc.sfo = false }; b += 125 }
        }
        return cc
    }

    var intlObj: IslandCell? { intlObjV }

    func islandCell(_ gx: Int, _ gz: Int) -> IslandCell? {
        guard let isl = isl else { return nil }
        let I = intlCellV!
        if gx == I.gx && gz == I.gz { return intlObjV }
        guard let c = islandCell0(gx, gz, seed, isl) else { return nil }
        if c.spawn { return c }
        return runwayD(intlObjV, c.x, c.z) < c.r + 350 ? nil : c
    }

    private func islandCell0(_ gx: Int, _ gz: Int, _ s: Int, _ isl: (x: Double, z: Double)) -> IslandCell? {
        let sgx = Int((isl.x / TC.ISL_CELL).rounded(.down)), sgz = Int((isl.z / TC.ISL_CELL).rounded(.down))
        if gx == sgx && gz == sgz { let c = IslandCell(gx: gx, gz: gz, x: isl.x, z: isl.z, r: TC.ISL_SPAWN_R); c.spawn = true; return c }
        if TC.hash(gx, gz, s + 5101) < -0.55 { return nil }
        let x = (Double(gx) + 0.5) * TC.ISL_CELL + TC.hash(gx, gz, s + 5103) * 600, z = (Double(gz) + 0.5) * TC.ISL_CELL + TC.hash(gx, gz, s + 5107) * 600
        let far = hypot(x - isl.x, z - isl.z) - TC.ISL_SPAWN_R - 1100
        if TC.hash(gx, gz, s + 5131) < -0.712 {
            let rc = min(1375 + TC.hash(gx, gz, s + 5137) * 75, far)
            if rc >= 1300 { let c = IslandCell(gx: gx, gz: gz, x: x, z: z, r: rc); c.city = true; return c }
        }
        var r = 700 + TC.hash(gx, gz, s + 5109) * 200
        r = min(r, far)
        return r < 380 ? nil : IslandCell(gx: gx, gz: gz, x: x, z: z, r: r)
    }

    // 0 far at sea .. 1 inland: the nearest island's distance over its radius, bent by noise
    func islandD(_ x: Double, _ z: Double) -> (d: Double, c: IslandCell?, e: Double) {
        let gx = Int((x / TC.ISL_CELL).rounded(.down)), gz = Int((z / TC.ISL_CELL).rounded(.down))
        var d = 9.0, nc: IslandCell? = nil
        for j in (gz - 1)...(gz + 1) { for i in (gx - 1)...(gx + 1) {
            guard let c = islandCell(i, j) else { continue }
            let e = hypot(x - c.x, z - c.z) / c.r; if e < d { d = e; nc = c }
        } }
        return (d + 0.22 * ((nc?.city ?? false) ? 0.35 : 1) * TC.fbm(x / 520, z / 520, 4, seed + 5113), nc, d)
    }

    func cityAt(_ x: Double, _ z: Double, _ m: Double = 0) -> IslandCell? {
        let gx = Int((x / TC.ISL_CELL).rounded(.down)), gz = Int((z / TC.ISL_CELL).rounded(.down))
        for j in (gz - 1)...(gz + 1) { for i in (gx - 1)...(gx + 1) {
            if let c = islandCell(i, j), c.city, hypot(x - c.x, z - c.z) < c.r * (TC.CITY_FLAT + m) || runwayD(c, x, z) < 12 { return c }
        } }
        return nil
    }

    func airportO(_ c: IslandCell, _ s: Int? = nil) -> (Double, Double) {
        if let a = c.ang { return (cos(a), sin(a)) }
        if let ao = c.ao { return TC.AP_DIRS[ao & 3] }
        return TC.AP_DIRS[Int((TC.hh4(TC.seedHash(s ?? seed), c.gx + 130000, c.gz, 4) * 4).rounded(.down))]
    }

    // how far (meters) a point lies outside a city island's runway corridor (0 inside)
    func runwayD(_ c: IslandCell, _ x: Double, _ z: Double) -> Double {
        let o = airportO(c), dx = x - c.x, dz = z - c.z, a = -dx * o.1 + dz * o.0, b = dx * o.0 + dz * o.1
        typealias R = TC.Rwy
        if !c.intl { return hypot(max(0, abs(a) - R.A), max(0, R.B0 - b, b - R.B1)) }
        let d1 = hypot(max(0, abs(a) - R.AI), max(0, R.B0 - b, b - R.BI1))
        let d2 = c.xb != 0 ? min(d1, hypot(max(0, R.XA0 - a, a - R.XA1), max(0, R.B0 - b, b - c.xb))) : d1
        return c.sfo ? min(d2, hypot(max(0, R.TA0 - a, a - R.TA1), max(0, R.BI1 - 30 - b, b - R.TB1))) : d2
    }

    // ---- the height (makeHeight)
    func height(_ x: Double, _ z: Double) -> Double {
        guard isl != nil else { return land(x, z, nil) }
        let (h, c) = islandBase(x, z)
        let g0 = TC.CITY_H - TC.CITY_SINK
        let d = min(c.map { $0.city ? runwayD($0, x, z) : 1e9 } ?? 1e9, runwayD(intlObjV, x, z))
        if d >= TC.Rwy.SLOPE { return h }
        return g0 + (h - g0) * TC.smooth(0, TC.Rwy.SLOPE, d)
    }

    private func islandBase(_ x: Double, _ z: Double) -> (Double, IslandCell?) {
        let s = seed
        let near = islandD(x, z), d = near.d
        if d > 1.15 { return (-40 + 6 * TC.fbm(x / 900, z / 900, 3, s + 5117), near.c) }
        let k = 1 - TC.smooth(0.72, 1.12, d)
        var h: Double
        if let c = near.c, c.city {
            let f = 1 - TC.smooth(TC.CITY_FLAT, TC.CITY_FLAT + 0.08, near.e)
            let g0 = TC.CITY_H - TC.CITY_SINK
            h = f >= 1 ? g0 : g0 + (1 - f) * 0.25 * (land(x, z, 1) - g0)
        } else { h = land(x, z, TC.smooth(0.45, 0.85, d)) }
        let floor = -40 + 6 * TC.fbm(x / 900, z / 900, 3, s + 5117)
        return (floor + (h - floor) * k, near.c)
    }

    // one big land (the height without islands); flat damps the mountains
    func land(_ x: Double, _ z: Double, _ flat: Double?) -> Double {
        let s = seed
        let wx = x + 260 * TC.fbm(x / 2100, z / 2100, 3, s + 11)
        let wz = z + 260 * TC.fbm(x / 2100 + 5.2, z / 2100 + 1.3, 3, s + 23)
        let cont = TC.fbm(wx / 5200, wz / 5200, 4, s + 37)
        let fl = flat ?? 0
        let mtn = TC.smooth(-0.2, 0.25, cont) * (fl != 0 ? 1 - fl : 1)
        let lows = 70 * TC.fbm(wx / 1300, wz / 1300, 4, s + 41)
        let hills = 26 * TC.fbm(wx / 260, wz / 260, 5, s + 53) * (1 - 0.6 * mtn)
        var h = 18 + lows + hills
        if mtn > 0 {
            let e = TC.eroded(wx / 1500, wz / 1500, 9, s + 67)
            let r = TC.ridged(wx / 850, wz / 850, 5, s + 79)
            let m = max(0, e * 0.55 + 0.45)
            h += mtn * (760 * m * m + 300 * r * (0.3 + m))
        }
        return h
    }

    // ---- biomes (makeBiome): dry 0..1, sand 0..1, forest 0..1, paved 0..1 (the bay only)
    func biome(_ x: Double, _ z: Double, _ h: Double) -> (dry: Double, sand: Double, forest: Double, paved: Double) {
        let s = seed
        let low = 1 - TC.smooth(140, 300, h)
        let d = TC.fbm(x / 9000, z / 9000, 4, s + 101) + 0.035 * TC.fbm(x / 600, z / 600, 2, s + 103)
        let sand = TC.smooth(0.375, 0.405, d) * low
        let ring = TC.smooth(0.29, 0.375, d) * low
        let p = TC.fbm(x / 1800, z / 1800, 4, s + 113)
        let patch = TC.smooth(0.2, 0.32, p) * 0.85 * (1 - TC.smooth(380, 560, h))
        let dry = max(ring, patch, sand)
        let f = TC.fbm(x / 700, z / 700, 4, s + 127) + 0.3 * TC.fbm(x / 110, z / 110, 2, s + 131)
        let forest = TC.smooth(-0.02, 0.2, f) * (1 - 0.75 * dry) * (1 - sand)
        return (dry, sand, forest, 0)
    }
}

// One quadtree node's mesh (buildNode): GRID x GRID quads, positions local to the corner, normals from the
// height one grid step either side (so they match across node edges), skirts down every edge.
struct TerrainMesh {
    var x0: Double, z0: Double, size: Double
    var verts: [Float]          // per vertex: pos 3, normal 3, uv 2, biome 4 (dry, sand, paved, 1)
    var idx: [UInt32]
    var minY: Double, maxY: Double
    var surfaceTris: Int
    static let stride = 12
}

extension TerrainWorld {
    func buildNode(_ x0: Double, _ z0: Double, _ size: Double, _ GRID: Int) -> TerrainMesh {
        let n = GRID + 1, step = size / Double(GRID), W = n + 2
        var H = [Double](repeating: 0, count: W * W)
        for j in -1...n { for i in -1...n { H[(j + 1) * W + (i + 1)] = height(x0 + Double(i) * step, z0 + Double(j) * step) } }
        @inline(__always) func hAt(_ i: Int, _ j: Int) -> Double { H[(j + 1) * W + (i + 1)] }
        let skirt = step * 1.5 + size * 0.01
        var B = [Float](repeating: 0, count: n * n * 3)
        for j in 0..<n { for i in 0..<n {
            let b = biome(x0 + Double(i) * step, z0 + Double(j) * step, hAt(i, j))
            B[(j * n + i) * 3] = Float(b.dry); B[(j * n + i) * 3 + 1] = Float(b.sand); B[(j * n + i) * 3 + 2] = Float(b.paved)
        } }
        var v: [Float] = []; v.reserveCapacity((n * n + 4 * n) * TerrainMesh.stride)
        var count: UInt32 = 0
        var minY = Double.infinity, maxY = -Double.infinity
        func put(_ i: Int, _ j: Int, _ y: Double) -> UInt32 {
            let hx = hAt(i + 1, j) - hAt(i - 1, j), hz = hAt(i, j + 1) - hAt(i, j - 1)
            let nx = -hx, ny = 2 * step, nz = -hz, l = (nx * nx + ny * ny + nz * nz).squareRoot()
            let b = (j * n + i) * 3
            v += [Float(Double(i) * step), Float(y), Float(Double(j) * step), Float(nx / l), Float(ny / l), Float(nz / l),
                  Float(i) / Float(GRID), Float(j) / Float(GRID), B[b], B[b + 1], B[b + 2], 1]
            count += 1; return count - 1
        }
        for j in 0..<n { for i in 0..<n { let y = hAt(i, j); _ = put(i, j, y); minY = min(minY, y); maxY = max(maxY, y) } }
        var idx: [UInt32] = []; idx.reserveCapacity((2 * GRID * GRID + 8 * GRID) * 3)
        for j in 0..<GRID { for i in 0..<GRID {
            let a = UInt32(j * n + i), b = a + 1, c = a + UInt32(n), d = c + 1
            idx += [a, c, d, a, d, b]
        } }
        let edges: [[(Int, Int)]] = [
            (0..<n).map { ($0, 0) }, (0..<n).map { (GRID, $0) }, (0..<n).map { (GRID - $0, GRID) }, (0..<n).map { (0, GRID - $0) }]
        for e in edges {
            let low = e.map { put($0.0, $0.1, hAt($0.0, $0.1) - skirt) }
            for t in 0..<GRID {
                let a = UInt32(e[t].1 * n + e[t].0), b = UInt32(e[t + 1].1 * n + e[t + 1].0)
                idx += [a, b, low[t + 1], a, low[t + 1], low[t]]
            }
        }
        return TerrainMesh(x0: x0, z0: z0, size: size, verts: v, idx: idx, minY: minY - skirt, maxY: maxY, surfaceTris: 2 * GRID * GRID)
    }
}
