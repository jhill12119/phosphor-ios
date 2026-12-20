import Foundation
// The same samples as terrain.js, from the Swift port.
var r: UInt32 = 12345
func rnd() -> Double { r = r &* 1103515245 &+ 12345; return Double(r) / 4294967296 }
var pts: [(Double, Double)] = []
for _ in 0..<400 { let a = rnd(), b = rnd(); pts.append((-3700 + (a - 0.5) * 40000, 2500 + (b - 0.5) * 40000)) }
for _ in 0..<100 { let a = rnd(), b = rnd(); pts.append((-3700 + (a - 0.5) * 4000, 2500 + (b - 0.5) * 4000)) }
let seed = 20261121
for (mode, isl) in [("isl", (x: -3700.0, z: 2500.0) as (x: Double, z: Double)?), ("land", nil)] {
    let w = TerrainWorld(seed: seed, islands: isl)
    for (x, z) in pts {
        let y = w.height(x, z), b = w.biome(x, z, y)
        print(mode, String(format: "%.3f %.3f %.6f %.6f %.6f %.6f", x, z, y, b.dry, b.sand, b.forest))
    }
    let n = w.buildNode(-3712, 2496, 64, 32)
    var s = 0.0
    var k = 0
    for vi in 0..<(n.verts.count / TerrainMesh.stride) { for c in 0..<3 { s += Double(n.verts[vi * TerrainMesh.stride + c]) * Double((k % 7) + 1); k += 1 } }
    for i in n.idx { s += Double(i % 13) }
    print(mode, "node", n.verts.count / TerrainMesh.stride * 3, n.idx.count, String(format: "%.1f", s))
}
// trees and grass (flora.js placement) on tiles round the spawn
do {
    let w = TerrainWorld(seed: seed, islands: (x: -3700.0, z: 2500.0)), lv = (0.0, 760.0, 560.0)
    func sum(_ a: [Float]) -> Double { var s = 0.0; for (i, v) in a.enumerated() { s += Double(v) * Double((i % 5) + 1) }; return s }
    let bx = Int((-3700.0 / 128).rounded(.down)), bz = Int((2500.0 / 128).rounded(.down))
    for j in -3...3 { for i in -3...3 {
        let x0 = Double((bx + i * 5) * 128), z0 = Double((bz + j * 5) * 128)
        let t = FloraCore.trees(w, x0, z0, 128, 7, lv)
        print("flora", "trees", Int(x0), Int(z0), t.map { String($0.count / 8) }.joined(separator: ","), String(format: "%.1f", t.map(sum).reduce(0, +)))
    } }
    let gx = Int((-3700.0 / 32).rounded(.down)), gz = Int((2500.0 / 32).rounded(.down))
    for j in -2...2 { for i in -2...2 {
        let x0 = Double((gx + i * 3) * 32), z0 = Double((gz + j * 3) * 32)
        let g = FloraCore.grass(w, x0, z0, 32, 0.9, lv)
        print("flora", "grass", Int(x0), Int(z0), g.count / 8, String(format: "%.1f", sum(g)))
    } }
}
