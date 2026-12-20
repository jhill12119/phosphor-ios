import Foundation
// The same samples as tools/parity/terrain.js, run on the Swift that js2swift made from terrain.js and flora.js.
// Uses only the translated units' `exports` (the JS API), so it keeps working whatever types the translator picks.
func fx(_ v: Double, _ d: Int) -> String { String(format: "%.\(d)f", v) }
var r: UInt32 = 12345
func rnd() -> Double { r = r &* 1103515245 &+ 12345; return Double(r) / 4294967296 }
var pts: [(Double, Double)] = []
for _ in 0..<400 { let a = rnd(), b = rnd(); pts.append((-3700 + (a - 0.5) * 40000, 2500 + (b - 0.5) * 40000)) }
for _ in 0..<100 { let a = rnd(), b = rnd(); pts.append((-3700 + (a - 0.5) * 4000, 2500 + (b - 0.5) * 4000)) }
let seed = JS.num(20261121)
let T = TerrainCoreJS(), C = T.exports
let t0 = Date()
for (mode, isl) in [("isl", JS.object([("x", -3700), ("z", 2500)])), ("land", JS.null)] {
    let h = C["makeHeight"].call(seed, isl), b = C["makeBiome"].call(seed, false), out = JS.nums(JSNums([0, 0, 0, 0]))
    for (x, z) in pts {
        let y = h.call(.num(x), .num(z)).n
        b.call(.num(x), .num(z), .num(y), out)
        print(mode, fx(x, 3), fx(z, 3), fx(y, 6), fx(out[0.0].n, 6), fx(out[1.0].n, 6), fx(out[2.0].n, 6))
    }
    let n = C["buildNode"].call(h, -3712, 2496, 64, 32, b)
    let pos = n["pos"].asNums, idx = n["idx"].asNums
    var s = 0.0
    for i in 0..<pos.a.count { s += pos.a[i] * Double((i % 7) + 1) }
    for v in idx.a { s += fmod(v, 13) }
    print(mode, "node", pos.a.count, idx.a.count, fx(s, 1))
}
let t1 = Date()
do {
    let F = FloraCoreJS(T).exports
    let h = C["makeHeight"].call(seed, JS.object([("x", -3700), ("z", 2500)])), b = C["makeBiome"].call(seed, false), lv = JS.array([0, 760, 560])
    func sum(_ a: JSNums) -> Double { var s = 0.0; for (i, v) in a.a.enumerated() { s += v * Double((i % 5) + 1) }; return s }
    for j in -3...3 { for i in -3...3 {
        let x0 = ((-3700.0 / 128).rounded(.down) + Double(i * 5)) * 128, z0 = ((2500.0 / 128).rounded(.down) + Double(j * 5)) * 128
        let t = jsIter(F["trees"].call(h, b, .num(x0), .num(z0), 128, 7, lv, seed)).map { $0.asNums }
        print("flora", "trees", jsNumberToString(x0), jsNumberToString(z0), t.map { jsNumberToString(Double($0.a.count) / 8) }.joined(separator: ","), fx(t.map(sum).reduce(0, +), 1))
    } }
    for j in -2...2 { for i in -2...2 {
        let x0 = ((-3700.0 / 32).rounded(.down) + Double(i * 3)) * 32, z0 = ((2500.0 / 32).rounded(.down) + Double(j * 3)) * 32
        let g = F["grass"].call(h, b, .num(x0), .num(z0), 32, 0.9, lv, seed).asNums
        print("flora", "grass", jsNumberToString(x0), jsNumberToString(z0), jsNumberToString(Double(g.a.count) / 8), fx(sum(g), 1))
    } }
}
FileHandle.standardError.write("time terrain \(fx(t1.timeIntervalSince(t0), 3)) s, flora \(fx(Date().timeIntervalSince(t1), 3)) s\n".data(using: .utf8)!)
