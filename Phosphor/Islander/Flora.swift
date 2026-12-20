import Foundation

// Islander's trees and grass: a port of flora.js. Placement is a jittered grid kept or not by the terrain's
// seeded hashes, so the same seed grows the same forest as the web game. Five low-poly tree models (pine,
// oak, birch, palm, cactus), each with a far version, and a grass tuft; tiles of 128 m (trees) and 32 m
// (grass) are filled in the background and joined into one instance list per model and detail level.

enum FloraCore {
    @inline(__always) static func gauss(_ v: Double, _ mu: Double, _ sig: Double) -> Double { let t = (v - mu) / sig; return exp(-0.5 * t * t) }
    @inline(__always) static func u(_ i: Int, _ j: Int, _ k: Int) -> Double { TC.hash(i, j, k) * 0.5 + 0.5 }
    static func slopeAt(_ w: TerrainWorld, _ x: Double, _ z: Double, _ e: Double) -> Double {
        let gx = (w.height(x + e, z) - w.height(x - e, z)) / (2 * e), gz = (w.height(x, z + e) - w.height(x, z - e)) / (2 * e)
        return 1 - 1 / (1 + gx * gx + gz * gz).squareRoot()
    }
    // JS Math.round: halves go up
    @inline(__always) static func jsRound(_ v: Double) -> Int { Int((v + 0.5).rounded(.down)) }

    // one tile of trees: per type, [x, y, z, yaw, scale, r, g, b] per tree, x and z from the tile's corner.
    // lv: water, snow line, treeline. Types: 0 pine, 1 oak, 2 birch, 3 palm, 4 cactus
    static func trees(_ w: TerrainWorld, _ x0: Double, _ z0: Double, _ size: Double, _ cell: Double, _ lv: (Double, Double, Double)) -> [[Float]] {
        let water = lv.0, snow = lv.1, tl = lv.2
        var out: [[Float]] = [[], [], [], [], []]
        let n = jsRound(size / cell), ci0 = jsRound(x0 / cell), cj0 = jsRound(z0 / cell)
        let S = Int(toI32(w.seed))
        var P = [Double](repeating: 0, count: 5)
        for j in 0..<n { for i in 0..<n {
            let ci = ci0 + i, cj = cj0 + j
            let x = (Double(ci) + 0.1 + 0.8 * u(ci, cj, S + 1)) * cell, z = (Double(cj) + 0.1 + 0.8 * u(ci, cj, S + 2)) * cell
            let h = w.height(x, z), above = h - water
            if above < 0.6 || h > snow - 60 { continue }
            if w.isl != nil && w.cityAt(x, z, 0.01) != nil { continue }
            if slopeAt(w, x, z, 1.5) > 0.3 { continue }
            let o = w.biome(x, z, h)
            let dry = o.dry, sand = o.sand, forest = o.forest
            let top = 1 - TC.smooth(tl - 30, tl + 40, h)
            let shore = above < 10 ? gauss(above, 2.4, 2.2) : 0
            let dens = 0.035 + 0.85 * forest
            P[0] = dens * gauss(h, 400, 115) * top * (1 - sand) * (1 - 0.5 * dry)
            P[1] = dens * gauss(h, 55, 80) * top * (1 - sand) * (1 - 0.7 * dry) * (1 - shore)
            P[2] = dens * gauss(h, 190, 85) * top * (1 - sand) * (1 - 0.8 * dry) * (1 - shore)
            P[3] = (0.22 + 0.55 * forest + 0.4 * sand) * shore
            P[4] = 0.22 * max(sand, TC.smooth(0.45, 0.95, dry) * 0.45) * gauss(h, 40, 170) * (0.3 + 0.7 * u(ci >> 2, cj >> 2, S + 9)) * (1 - shore)
            let sum = P[0] + P[1] + P[2] + P[3] + P[4]
            let keep = min(0.92, sum)
            if u(ci, cj, S + 3) >= keep { continue }
            var r = u(ci, cj, S + 4) * sum, t = 0
            while t < 4 && r >= P[t] { r -= P[t]; t += 1 }
            let v1 = u(ci, cj, S + 5), v2 = u(ci, cj, S + 6), v3 = u(ci, cj, S + 7)
            let scale = (0.72 + 0.5 * v1) * (t == 4 ? 0.8 + 0.4 * v2 : 1)
            let tint = 0.86 + 0.28 * v2
            out[t] += [Float(x - x0), Float(h - 0.25), Float(z - z0), Float(v3 * 6.2832), Float(scale),
                       Float(tint * (1 + 0.22 * dry)), Float(tint * (0.94 + 0.12 * v1)), Float(tint * (1 - 0.3 * dry))]
        } }
        return out
    }

    static func grass(_ w: TerrainWorld, _ x0: Double, _ z0: Double, _ size: Double, _ cell: Double, _ lv: (Double, Double, Double)) -> [Float] {
        let water = lv.0, snow = lv.1, tl = lv.2
        var a: [Float] = []
        let n = jsRound(size / cell), ci0 = jsRound(x0 / cell), cj0 = jsRound(z0 / cell)
        let S = Int(toI32(w.seed)) + 101
        for j in 0..<n { for i in 0..<n {
            let ci = ci0 + i, cj = cj0 + j
            let x = (Double(ci) + u(ci, cj, S + 1)) * cell, z = (Double(cj) + u(ci, cj, S + 2)) * cell
            let h = w.height(x, z), above = h - water
            if above < 0.4 || h > snow - 80 { continue }
            if w.isl != nil && w.cityAt(x, z, 0.01) != nil { continue }
            let slope = slopeAt(w, x, z, 0.8)
            if slope > 0.44 { continue }
            let o = w.biome(x, z, h)
            let dry = o.dry, sand = o.sand
            if sand > 0.75 { continue }
            let land = (1 - TC.smooth(0.12, 0.35, sand)) * (1 - TC.smooth(0.35, 0.6, dry)) * (1 - TC.smooth(0.24, 0.34, slope))
                * (1 - TC.smooth(tl - 50, tl + 10, h)) * TC.smooth(1.2, 3.0, above)
            if u(ci, cj, S + 3) >= 0.3 * land { continue }
            let v = u(ci, cj, S + 4), ww = u(ci, cj, S + 5)
            let g = 0.85 + 0.3 * ww
            a += [Float(x - x0), Float(h - 0.04), Float(z - z0), Float(v * 6.2832), Float(0.4 + 0.3 * u(ci, cj, S + 6)),
                  Float(g * (1 + 1.6 * dry)), Float(g * (1 + 0.5 * dry)), Float(g * (1 - 0.2 * dry))]
        } }
        return a
    }
}

// The flat-shaded low-poly builder (flora.js Geo, also the geometry builder all through build.js):
// every triangle has its own three vertices and its face normal; colors are linear.
final class LowPoly {
    var pos: [Float] = [], nor: [Float] = [], col: [Float] = []
    typealias V = SIMD3<Double>

    func tri(_ a0: V, _ b0: V, _ c0: V, _ k: V, _ inside: V?) {
        var a = a0, b = b0, c = c0
        let u = b - a, v = c - a
        var n = V(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
        if let ins = inside {
            let m = (a + b + c) / 3 - ins
            if (n * m).sum() < 0 { let t = b; b = c; c = t; n = -n }
        }
        var l = (n * n).sum().squareRoot(); if l == 0 { l = 1 }
        _ = a
        for p in [a, b, c] { pos += [Float(p.x), Float(p.y), Float(p.z)]; nor += [Float(n.x / l), Float(n.y / l), Float(n.z / l)]; col += [Float(k.x), Float(k.y), Float(k.z), 0] }
    }
    func both(_ a: V, _ b: V, _ c: V, _ k: V) { tri(a, b, c, k, nil); tri(a, c, b, k, nil) }

    @discardableResult
    func tube(_ p0: V, _ p1: V, _ r0: Double, _ r1: Double, _ sides: Int, _ k: V, _ k2: V? = nil) -> [V] {
        var d = p1 - p0; let dl = (d * d).sum().squareRoot(); d /= dl
        let ref: V = abs(d.y) > 0.9 ? [1, 0, 0] : [0, 1, 0]
        var e1 = V(d.y * ref.z - d.z * ref.y, d.z * ref.x - d.x * ref.z, d.x * ref.y - d.y * ref.x)
        e1 /= (e1 * e1).sum().squareRoot()
        let e2 = V(d.y * e1.z - d.z * e1.y, d.z * e1.x - d.x * e1.z, d.x * e1.y - d.y * e1.x)
        func ring(_ p: V, _ r: Double) -> [V] { (0..<sides).map { i in let a = Double(i) / Double(sides) * .pi * 2; return p + e1 * (cos(a) * r) + e2 * (sin(a) * r) } }
        let A = ring(p0, r0), B = ring(p1, r1), mid = (p0 + p1) / 2
        for i in 0..<sides {
            let j = (i + 1) % sides
            tri(A[i], A[j], B[j], k, mid); tri(A[i], B[j], B[i], k2 ?? k, mid)
        }
        return B
    }

    func cone(_ cx: Double, _ cz: Double, _ y0: Double, _ y1: Double, _ r: Double, _ sides: Int, _ k: V, _ kUnder: V?, _ ph: Double = 0) {
        let tip = V(cx, y1, cz)
        let ring = (0..<sides).map { i -> V in let a = (Double(i) + ph) / Double(sides) * .pi * 2; return V(cx + cos(a) * r, y0, cz + sin(a) * r) }
        let inside = V(cx, y0 + (y1 - y0) * 0.25, cz)
        for i in 0..<sides {
            let j = (i + 1) % sides
            tri(ring[i], ring[j], tip, k, inside)
            if let ku = kUnder { tri(ring[i], ring[j], V(cx, y0 + (y1 - y0) * 0.12, cz), ku, V(cx, y1, cz)) }
        }
    }

    func blob(_ c: V, _ rx: Double, _ ry: Double, _ rz: Double, _ k: V, _ seed: Double, _ k2: V? = nil) {
        let t = (1 + 5.0.squareRoot()) / 2
        let base: [V] = [[-1, t, 0], [1, t, 0], [-1, -t, 0], [1, -t, 0], [0, -1, t], [0, 1, t], [0, -1, -t], [0, 1, -t], [t, 0, -1], [t, 0, 1], [-t, 0, -1], [-t, 0, 1]]
        let Vs = base.enumerated().map { (i, v) -> V in
            let l = (v * v).sum().squareRoot(), f = 0.85 + 0.3 * (sin(Double(i) * 12.9898 + seed * 78.233) * 0.5 + 0.5)
            return V(c.x + v.x / l * rx * f, c.y + v.y / l * ry * f, c.z + v.z / l * rz * f)
        }
        let F = [[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11], [1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
                 [3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9], [4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1]]
        for f in F {
            let under = k2 != nil && Vs[f[0]].y + Vs[f[1]].y + Vs[f[2]].y < c.y * 3
            tri(Vs[f[0]], Vs[f[1]], Vs[f[2]], under ? k2! : k, c)
        }
    }

    func diamond(_ c: V, _ rx: Double, _ ry: Double, _ rz: Double, _ k: V) {
        let P: [V] = ([[rx, 0, 0], [0, 0, rz], [-rx, 0, 0], [0, 0, -rz]] as [V]).map { V(c.x + $0.x, c.y, c.z + $0.z) }
        let T = V(c.x, c.y + ry, c.z), B = V(c.x, c.y - ry * 0.7, c.z)
        for i in 0..<4 { tri(P[i], P[(i + 1) % 4], T, k, c); tri(P[i], P[(i + 1) % 4], B, k, c) }
    }

    var tris: Int { pos.count / 9 }
}

enum FloraModels {
    typealias V = SIMD3<Double>
    static let BARK: V = [0.075, 0.05, 0.032], BARK2: V = [0.058, 0.04, 0.026]

    static func pine(_ far: Bool) -> LowPoly {
        let g = LowPoly(), N: V = [0.03, 0.085, 0.035], N2: V = [0.022, 0.06, 0.028], U: V = [0.02, 0.04, 0.02]
        if far { g.tube([0, -0.4, 0], [0, 2.4, 0], 0.38, 0.25, 3, BARK, BARK2); g.cone(0, 0, 1.7, 10.4, 2.4, 5, N, nil); return g }
        g.tube([0, -0.4, 0], [0, 2.4, 0], 0.3, 0.2, 6, BARK, BARK2)
        g.cone(0, 0, 1.7, 5.8, 2.4, 7, N2, U, 0)
        g.cone(0, 0, 3.7, 7.9, 1.85, 7, N, U, 0.5)
        g.cone(0, 0, 5.8, 10.4, 1.25, 7, [0.035, 0.1, 0.04], U, 0.2)
        return g
    }
    static func oak(_ far: Bool) -> LowPoly {
        let g = LowPoly(), L: V = [0.05, 0.12, 0.025], L2: V = [0.035, 0.085, 0.02]
        if far { g.tube([0, -0.4, 0], [0, 3.4, 0], 0.6, 0.42, 3, BARK, BARK2); g.diamond([0, 4.9, 0], 3.3, 2.9, 3.3, L); return g }
        g.tube([0, -0.4, 0], [0, 3.4, 0], 0.48, 0.34, 6, BARK, BARK2)
        g.tube([0, 3.0, 0], [1.1, 4.4, 0.4], 0.22, 0.14, 4, BARK)
        g.blob([0, 4.9, 0], 2.7, 2.1, 2.6, L, 1, L2)
        g.blob([1.4, 5.5, 0.7], 2.0, 1.7, 1.9, [0.06, 0.135, 0.03], 2, L2)
        g.blob([-1.3, 5.2, -0.8], 2.1, 1.7, 2.0, L, 3, L2)
        g.blob([0.2, 6.5, -0.2], 1.8, 1.4, 1.8, [0.065, 0.145, 0.03], 4)
        return g
    }
    static func birch(_ far: Bool) -> LowPoly {
        let g = LowPoly(), W: V = [0.62, 0.6, 0.55], D: V = [0.05, 0.045, 0.04], L: V = [0.12, 0.22, 0.04], L2: V = [0.09, 0.17, 0.03]
        if far {
            g.tube([0, -0.4, 0], [0, 1.4, 0], 0.27, 0.25, 3, W)
            g.tube([0, 1.4, 0], [0, 7.2, 0], 0.25, 0.13, 3, W, D)
            g.diamond([0, 5.8, 0], 1.8, 2.6, 1.8, L)
            return g
        }
        let ys = [-0.4, 1.4, 1.6, 4.5, 4.65, 7.2], rs = [0.22, 0.2, 0.2, 0.17, 0.17, 0.11]
        for i in 0..<(ys.count - 1) { g.tube([0, ys[i], 0], [0, ys[i + 1], 0], rs[i], rs[i + 1], 5, i % 2 == 1 ? D : W) }
        g.blob([0, 5.6, 0], 1.6, 1.9, 1.5, L, 6, L2)
        g.blob([0.6, 7.0, 0.3], 1.3, 1.7, 1.2, [0.14, 0.25, 0.05], 7, L2)
        g.blob([-0.5, 6.6, -0.4], 1.2, 1.5, 1.2, L, 8)
        return g
    }
    static func palm(_ far: Bool) -> LowPoly {
        let g = LowPoly(), T: V = [0.2, 0.13, 0.07], T2: V = [0.15, 0.09, 0.05], F: V = [0.06, 0.15, 0.03], F2: V = [0.045, 0.11, 0.025]
        func lean(_ y: Double) -> Double { 0.03 * y * y }
        let H = 7.6
        if far {
            let mid = V(lean(H / 2), H / 2, 0)
            g.tube([0, -0.4, 0], mid, 0.36, 0.28, 3, T, T2)
            g.tube(mid, [lean(H), H, 0], 0.28, 0.2, 3, T2, T)
            g.diamond([lean(H), H - 0.4, 0], 3.0, 1.0, 3.0, F)
            return g
        }
        var prev = V(0, -0.4, 0)
        for i in 1...6 { let y = H * Double(i) / 6, p = V(lean(y), y, 0); g.tube(prev, p, 0.3 - 0.02 * Double(i), 0.3 - 0.02 * Double(i + 1), 5, i % 2 == 1 ? T : T2); prev = p }
        let top = prev
        for k in 0..<8 {
            let a = Double(k) / 8 * .pi * 2 + 0.3, dx = cos(a), dz = sin(a), sx = -dz, sz = dx
            let L = 3.4 + Double(k % 3) * 0.4
            let P = [0, 0.45, 0.85, 1].map { f in V(top.x + dx * L * f, top.y + 0.5 * f - 2.1 * f * f, top.z + dz * L * f) }
            let w = [0.1, 0.55, 0.45, 0]
            for i in 0..<3 {
                let A = P[i], B = P[i + 1]
                let Al = V(A.x + sx * w[i], A.y + 0.1 * w[i], A.z + sz * w[i]), Ar = V(A.x - sx * w[i], A.y + 0.1 * w[i], A.z - sz * w[i])
                let Bl = V(B.x + sx * w[i + 1], B.y + 0.1 * w[i + 1], B.z + sz * w[i + 1]), Br = V(B.x - sx * w[i + 1], B.y + 0.1 * w[i + 1], B.z - sz * w[i + 1])
                let k1 = i == 1 ? F : F2
                g.both(A, Bl, B, k1); g.both(A, B, Br, k1)
                if i < 2 { g.both(A, Al, Bl, k1); g.both(A, Br, Ar, k1) }
            }
        }
        g.blob([top.x, top.y - 0.2, top.z], 0.45, 0.4, 0.45, [0.09, 0.05, 0.02], 10)
        return g
    }
    static func cactus(_ far: Bool) -> LowPoly {
        let g = LowPoly(), K: V = [0.05, 0.13, 0.05], K2: V = [0.04, 0.1, 0.04]
        if far { g.tube([0, -0.4, 0], [0, 4.0, 0], 0.46, 0.4, 4, K, K2); g.cone(0, 0, 4.0, 4.45, 0.4, 4, K2, nil, 0); return g }
        g.tube([0, -0.4, 0], [0, 2.2, 0], 0.42, 0.4, 8, K, K2)
        g.tube([0, 2.2, 0], [0, 4.0, 0], 0.4, 0.36, 8, K, K2)
        g.cone(0, 0, 4.0, 4.45, 0.36, 8, K2, nil, 0)
        func arm(_ side: Double, _ y: Double, _ out: Double, _ up: Double) {
            g.tube([side * 0.3, y, 0], [side * out, y + 0.15, 0], 0.22, 0.22, 6, K, K2)
            g.tube([side * out, y, 0], [side * out, y + up, 0], 0.24, 0.21, 6, K, K2)
            g.cone(side * out, 0, y + up, y + up + 0.25, 0.21, 6, K2, nil, 0)
        }
        arm(1, 1.7, 1.05, 1.6); arm(-1, 2.5, 0.95, 1.1)
        return g
    }
    static func tuft() -> LowPoly {
        let g = LowPoly()
        func blade(_ a: Double, _ lean: Double, _ h: Double, _ k: V, _ kt: V) {
            let dx = cos(a), dz = sin(a), sx = -dz * 0.045, sz = dx * 0.045
            let A = V(sx + dx * 0.04, 0, sz + dz * 0.04), B = V(-sx + dx * 0.04, 0, -sz + dz * 0.04), T = V(dx * lean, h, dz * lean)
            g.both(A, B, T, k)
            let n = g.nor.count
            var i = n - 18; while i < n { g.nor[i] = 0; g.nor[i + 1] = 1; g.nor[i + 2] = 0; i += 3 }
            let c = g.col.count
            g.col[c - 16] = Float(kt.x); g.col[c - 15] = Float(kt.y); g.col[c - 14] = Float(kt.z)
            g.col[c - 8] = Float(kt.x); g.col[c - 7] = Float(kt.y); g.col[c - 6] = Float(kt.z)
        }
        let k: V = [0.08, 0.12, 0.022], kt: V = [0.15, 0.2, 0.04]
        for i in 0..<5 { blade(Double(i) * 1.26, 0.12 + 0.04 * Double(i % 3), 0.22 + 0.07 * Double((i * 7) % 4), k, kt) }
        return g
    }
    static let all: [(Bool) -> LowPoly] = [pine, oak, birch, palm, cactus]
    static let TRUNK: [Float] = [0.35, 0.5, 0.24, 0.3, 0.45]       // trunk radius at scale 1 (collision)
}

// how far trees reach, where full trees end, how far the grass reaches (meters)
struct FloraDetail { let tree: Double, near: Double, grass: Double
    static let low = FloraDetail(tree: 500, near: 100, grass: 0)
    static let medium = FloraDetail(tree: 900, near: 170, grass: 45)
    static let high = FloraDetail(tree: 1500, near: 260, grass: 80)
}

// The tile manager: fills tiles in the background, joins the near ones into instance lists.
final class Flora {
    static let TT = 128.0, GT = 32.0
    final class Tile {
        let key: String, kind: Character, ix: Int, iz: Int, x0: Double, z0: Double, size: Double
        var state = 0                    // 0 new, 1 building, 2 ready
        var trees: [[Float]] = [], grass: [Float] = []
        var used = 0, d = 0.0, dc = 0.0
        init(key: String, kind: Character, ix: Int, iz: Int, size: Double) {
            self.key = key; self.kind = kind; self.ix = ix; self.iz = iz; self.size = size; x0 = Double(ix) * size; z0 = Double(iz) * size
        }
    }
    let world: TerrainWorld
    let lv: (Double, Double, Double)
    var detail = FloraDetail.medium
    private(set) var tiles: [String: Tile] = [:]
    private var frame = 0, busy = 0
    private var sig = ""
    private(set) var dirty = true
    private let work = DispatchQueue(label: "flora", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    // the joined lists, per type and level (0 near, 1 far), plus grass; positions relative to the origin
    private(set) var lists: [[[Float]]] = Array(repeating: [[], []], count: 5)
    private(set) var grassList: [Float] = []
    private(set) var version = 0
    var hide: ((String, Int, Int, Double, Double) -> Bool)?     // chopped trees and built-over ground (the building system sets it)
    var hideTiles: Set<String> = []

    init(world: TerrainWorld, levels: (Double, Double, Double)) { self.world = world; lv = levels }

    private func want(_ kind: Character, _ ix: Int, _ iz: Int) -> Tile {
        let k = "\(kind)\(ix):\(iz)"
        if let t = tiles[k] { t.used = frame; return t }
        let t = Tile(key: k, kind: kind, ix: ix, iz: iz, size: kind == "t" ? Flora.TT : Flora.GT)
        t.used = frame; tiles[k] = t; return t
    }
    private func ring(_ kind: Character, _ cx: Double, _ cz: Double, _ R: Double) -> [Tile] {
        let size = kind == "t" ? Flora.TT : Flora.GT
        let i0 = Int(((cx - R) / size).rounded(.down)), i1 = Int(((cx + R) / size).rounded(.down))
        let j0 = Int(((cz - R) / size).rounded(.down)), j1 = Int(((cz + R) / size).rounded(.down))
        var out: [Tile] = []
        for j in j0...j1 { for i in i0...i1 {
            let dx = max(Double(i) * size - cx, 0, cx - Double(i + 1) * size), dz = max(Double(j) * size - cz, 0, cz - Double(j + 1) * size)
            let d = hypot(dx, dz); if d > R { continue }
            let t = want(kind, i, j); t.d = d; t.dc = hypot((Double(i) + 0.5) * size - cx, (Double(j) + 0.5) * size - cz); out.append(t)
        } }
        return out
    }

    // per frame, camera at world (cx, cz); origin: the terrain's world origin. Returns true when the lists changed.
    func update(_ cx: Double, _ cz: Double, origin: (Double, Double)) -> Bool {
        frame += 1
        let D = detail
        let tl = ring("t", cx, cz, D.tree), gl = D.grass > 0 ? ring("g", cx, cz, D.grass) : []
        lock.lock(); let ready = tl.filter { $0.state == 2 }.count + gl.filter { $0.state == 2 }.count; _ = ready; lock.unlock()
        let todo = (tl + gl).filter { $0.state == 0 }.sorted { $0.d < $1.d }
        let cap = max(2, ProcessInfo.processInfo.activeProcessorCount - 1) * 4
        for t in todo {
            if busy >= cap { break }
            t.state = 1; busy += 1
            let w = world, lv = self.lv
            work.async { [weak self] in
                var trees: [[Float]] = [], grass: [Float] = []
                if t.kind == "t" { trees = FloraCore.trees(w, t.x0, t.z0, t.size, 7, lv) } else { grass = FloraCore.grass(w, t.x0, t.z0, t.size, 0.9, lv) }
                DispatchQueue.main.async { guard let self = self else { return }
                    t.trees = trees; t.grass = grass; t.state = 2; self.busy -= 1; self.dirty = true }
            }
        }
        let s = "\(Int((cx / 32).rounded(.down))),\(Int((cz / 32).rounded(.down))),\(origin.0),\(origin.1),\(D.tree)"
        var changed = false
        if s != sig || dirty { sig = s; dirty = false; join(tl, gl, origin, D); changed = true }
        if frame % 60 == 0 { for (k, t) in tiles where t.used < frame - 120 && t.state != 1 { tiles[k] = nil } }
        return changed
    }

    private func join(_ tl: [Tile], _ gl: [Tile], _ origin: (Double, Double), _ D: FloraDetail) {
        var L: [[[Float]]] = Array(repeating: [[], []], count: 5)
        for tile in tl where tile.state == 2 {
            let lod = tile.dc < D.near ? 0 : 1
            let dx = Float(tile.x0 - origin.0), dz = Float(tile.z0 - origin.1)
            let hiding = hide != nil && hideTiles.contains(tile.key)
            for t in 0..<5 {
                let a = tile.trees[t]
                var k = 0
                while k < a.count {
                    if hiding && hide!(tile.key, t, k / 8, tile.x0 + Double(a[k]), tile.z0 + Double(a[k + 2])) { k += 8; continue }
                    L[t][lod] += [a[k] + dx, a[k + 1], a[k + 2] + dz, a[k + 3], a[k + 4], a[k + 5], a[k + 6], a[k + 7]]
                    k += 8
                }
            }
        }
        var G: [Float] = []
        for tile in gl where tile.state == 2 {
            let dx = Float(tile.x0 - origin.0), dz = Float(tile.z0 - origin.1), a = tile.grass
            var k = 0
            while k < a.count { G += [a[k] + dx, a[k + 1], a[k + 2] + dz, a[k + 3], a[k + 4], a[k + 5], a[k + 6], a[k + 7]]; k += 8 }
        }
        lists = L; grassList = G; version += 1
    }

    // push a circle (world x, z, radius r) out of the trunks near it
    func collide(_ x0: Double, _ z0: Double, _ r: Double) -> (Double, Double) {
        var x = x0, z = z0
        let i = Int((x / Flora.TT).rounded(.down)), j = Int((z / Flora.TT).rounded(.down))
        for jj in (j - 1)...(j + 1) { for ii in (i - 1)...(i + 1) {
            guard let tile = tiles["t\(ii):\(jj)"], tile.state == 2 else { continue }
            let lx = x - tile.x0, lz = z - tile.z0
            if lx < -4 || lz < -4 || lx > Flora.TT + 4 || lz > Flora.TT + 4 { continue }
            for t in 0..<5 {
                let a = tile.trees[t]
                var k = 0
                while k < a.count {
                    defer { k += 8 }
                    let dx = (x - tile.x0) - Double(a[k]), dz = (z - tile.z0) - Double(a[k + 2]), R = r + Double(FloraModels.TRUNK[t] * a[k + 4])
                    if dx * dx + dz * dz >= R * R { continue }
                    if let h = hide, hideTiles.contains(tile.key), h(tile.key, t, k / 8, tile.x0 + Double(a[k]), tile.z0 + Double(a[k + 2])) { continue }
                    let d = max(hypot(dx, dz), 1e-4), push = R - d
                    x += dx / d * push; z += dz / d * push
                }
            }
        } }
        return (x, z)
    }

    struct Reach { let key: String, tile: String, type: Int, k: Int, x: Double, z: Double, y: Double, yaw: Double, s: Double, tint: SIMD3<Float>, d: Double }
    // the tree a player at (x, z) facing (fx, fz) can reach
    func reachable(_ x: Double, _ z: Double, _ fx: Double, _ fz: Double, _ reach: Double, cosMin: Double = 0.75) -> Reach? {
        let i = Int((x / Flora.TT).rounded(.down)), j = Int((z / Flora.TT).rounded(.down))
        var best: Reach? = nil
        for jj in (j - 1)...(j + 1) { for ii in (i - 1)...(i + 1) {
            guard let tile = tiles["t\(ii):\(jj)"], tile.state == 2 else { continue }
            for t in 0..<5 {
                let a = tile.trees[t]
                var k = 0
                while k < a.count {
                    defer { k += 8 }
                    let wx = tile.x0 + Double(a[k]), wz = tile.z0 + Double(a[k + 2]), dx = wx - x, dz = wz - z
                    let d = hypot(dx, dz) - Double(FloraModels.TRUNK[t] * a[k + 4])
                    if d > reach || (best != nil && d >= best!.d) { continue }
                    if d > 1.2 && (dx * fx + dz * fz) / hypot(dx, dz) < cosMin { continue }
                    if let h = hide, hideTiles.contains(tile.key), h(tile.key, t, k / 8, wx, wz) { continue }
                    best = Reach(key: "\(tile.key):\(t):\(k / 8)", tile: tile.key, type: t, k: k / 8, x: wx, z: wz, y: Double(a[k + 1]), yaw: Double(a[k + 3]),
                                 s: Double(a[k + 4]), tint: [a[k + 5], a[k + 6], a[k + 7]], d: d)
                }
            }
        } }
        return best
    }
}
