import Foundation

// The terrain quadtree (terrain.js class Terrain): nodes of 64 m to 8192 m, split while the camera is
// closer than SPLIT x a node's size, built in the background, drawn out to FAR. The origin follows the
// camera in REBASE steps so everything near the player stays in small Float coordinates.
final class TerrainManager {
    final class Node {
        let key: Int64, level: Int, ix: Int, iz: Int, size: Double, x0: Double, z0: Double
        var state = 0                       // 0 new, 1 building, 2 ready
        var mesh: TerrainMesh?
        var used = 0
        var gpu: AnyObject?                 // the renderer's buffers for it
        init(level: Int, ix: Int, iz: Int, size: Double) {
            self.level = level; self.ix = ix; self.iz = iz; self.size = size; x0 = Double(ix) * size; z0 = Double(iz) * size
            key = TerrainManager.key(level, ix, iz)
        }
    }
    static func key(_ l: Int, _ ix: Int, _ iz: Int) -> Int64 { (Int64(l) << 56) ^ (Int64(ix & 0xFFFFFFF) << 28) ^ Int64(iz & 0xFFFFFFF) }

    let world: TerrainWorld
    let GRID = 32, MIN = 64.0, LEVELS = 8
    var SPLIT = 1.25, FAR = 4000.0, REBASE = 1024.0, CACHE = 600
    private(set) var origin = (0.0, 0.0)
    private(set) var nodes: [Int64: Node] = [:]
    private var frame = 0, busy = 0
    var sync = false                         // build on the calling thread (the offscreen checks)
    var onRebase: ((Double, Double) -> Void)?
    var onDrop: ((Node) -> Void)?
    private let work = DispatchQueue(label: "terrain", qos: .userInitiated, attributes: .concurrent)
    private(set) var pending = 0             // nodes wanted but not built, last update

    init(world: TerrainWorld) { self.world = world }

    private func node(_ level: Int, _ ix: Int, _ iz: Int) -> Node {
        let k = TerrainManager.key(level, ix, iz)
        if let n = nodes[k] { return n }
        let n = Node(level: level, ix: ix, iz: iz, size: MIN * pow(2, Double(level)))
        nodes[k] = n
        return n
    }
    func dist(_ n: Node, _ cx: Double, _ cz: Double, _ above: Double) -> Double {
        let dx = max(n.x0 - cx, 0, cx - (n.x0 + n.size)), dz = max(n.z0 - cz, 0, cz - (n.z0 + n.size))
        return (dx * dx + dz * dz + above * above).squareRoot()
    }
    // the exact height of the drawn finest mesh at a world point
    func surfaceAt(_ x: Double, _ z: Double) -> Double {
        let s = MIN / Double(GRID), i = (x / s).rounded(.down), j = (z / s).rounded(.down), fx = x / s - i, fz = z / s - j
        let a = world.height(i * s, j * s), d = world.height((i + 1) * s, (j + 1) * s)
        if fz >= fx { let c = world.height(i * s, (j + 1) * s); return a + (c - a) * fz + (d - c) * fx }
        let b = world.height((i + 1) * s, j * s); return a + (b - a) * fx + (d - b) * fz
    }

    // per frame: camera in WORLD meters; returns the nodes to draw, each built
    func update(_ cx: Double, _ cy: Double, _ cz: Double) -> [Node] {
        frame += 1
        let ox = (cx / REBASE).rounded() * REBASE, oz = (cz / REBASE).rounded() * REBASE
        if ox != origin.0 || oz != origin.1 {
            let dx = ox - origin.0, dz = oz - origin.1
            origin = (ox, oz)
            onRebase?(dx, dz)
        }
        let above = max(0, cy - world.height(cx, cz))
        var want: [Node] = [], draw: [Node] = []
        func visit(_ n: Node) -> [Node]? {
            n.used = frame
            if n.level > 0 && dist(n, cx, cz, above) < SPLIT * n.size {
                var all: [Node] = [], ok = true
                for q in 0..<4 {
                    let kid = node(n.level - 1, n.ix * 2 + (q & 1), n.iz * 2 + (q >> 1))
                    if let p = visit(kid) { all += p } else { ok = false }
                }
                if ok { return all }
            }
            if n.state == 2 { return [n] }
            if n.state == 0 { want.append(n) }
            return nil
        }
        let R = MIN * pow(2, Double(LEVELS - 1))
        let r0x = Int(((cx - FAR) / R).rounded(.down)), r1x = Int(((cx + FAR) / R).rounded(.down))
        let r0z = Int(((cz - FAR) / R).rounded(.down)), r1z = Int(((cz + FAR) / R).rounded(.down))
        for iz in r0z...r1z { for ix in r0x...r1x {
            let root = node(LEVELS - 1, ix, iz)
            if dist(root, cx, cz, 0) > FAR { continue }
            if let p = visit(root) { draw += p }
        } }
        want.sort { dist($0, cx, cz, above) / $0.size < dist($1, cx, cz, above) / $1.size }
        pending = want.count
        build(want)
        evict()
        return draw
    }

    private func build(_ want: [Node]) {
        if sync {
            for n in want { n.mesh = world.buildNode(n.x0, n.z0, n.size, GRID); n.state = 2 }
            return
        }
        let cap = max(2, ProcessInfo.processInfo.activeProcessorCount - 1) * 3
        for n in want {
            if busy >= cap { break }
            n.state = 1; busy += 1
            let w = world, G = GRID
            work.async { [weak self] in
                let m = w.buildNode(n.x0, n.z0, n.size, G)
                DispatchQueue.main.async { n.mesh = m; n.state = 2; self?.busy -= 1 }
            }
        }
    }

    private func evict() {
        guard nodes.count > CACHE else { return }
        let old = nodes.values.filter { $0.used < frame - 2 && $0.state != 1 }.sorted { $0.used < $1.used }
        for n in old.prefix(nodes.count - CACHE) { onDrop?(n); nodes[n.key] = nil }
    }
}
