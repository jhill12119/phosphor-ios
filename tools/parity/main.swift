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
