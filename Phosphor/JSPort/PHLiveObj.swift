import Foundation
import Metal
import simd

// LIVE's detailed trees and grass (rmlive.js collect, drawGroups). hqtrees.js (translated, in the game)
// answers owHQ.swap(geo, material, mesh) for the game's instanced flora meshes: the detailed trees near the camera,
// the same trees simplified (two levels) farther out, the meadow's single blades and flowers, and the fallen leaves
// and weeds at the trees' feet. Each answer's models are grouped by geometry and material, with every copy's matrix
// and tint, and drawn instanced with liveObjFS. While LIVE draws them the game's own trees and tufts are not drawn
// (a mesh is LIVE's when swap answers for it; new meshes are taken the frame they appear). The towns' street trees
// (cut out of a district's mesh on the web) stay the game's here.
final class PHLiveObj {
    #if os(iOS)
    static let near: Double = 60, mid: Double = 250        // rmlive.js LIVE_NEAR, LIVE_MID (touch)
    #else
    static let near: Double = 150, mid: Double = 600
    #endif

    private final class Group {
        let geo: JS, mat: JS
        var list: [Float] = [], buf: MTLBuffer?, n = 0
        init(_ g: JS, _ m: JS) { geo = g; mat = m }
    }
    private let dev: MTLDevice
    private let pipe: MTLRenderPipelineState, ds: MTLDepthStencilState
    private var groups: [String: Group] = [:]
    private var hide = Set<ObjectIdentifier>()
    // the models LIVE draws in detail (their vertex arrays, kept): the game's copies of them are never drawn while
    // LIVE is on, also those it has not taken yet (rmlive.js floraGeo: the game's own tree drawn with the new one)
    private var swapped: [ObjectIdentifier: JSNums] = [:]
    private var sig = 0, at = 0.0, pos: SIMD3<Double>?

    init?(device dev: MTLDevice, library lib: MTLLibrary, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int) {
        self.dev = dev
        let vd = MTLVertexDescriptor()
        for (i, f, st) in [(0, MTLVertexFormat.float3, 12), (1, .float3, 12), (2, .float2, 8), (3, .float4, 16)] {
            vd.attributes[i].format = f; vd.attributes[i].offset = 0; vd.attributes[i].bufferIndex = 10 + i; vd.layouts[10 + i].stride = st
        }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "liveObjVS"); d.fragmentFunction = lib.makeFunction(name: "liveObjFS")
        guard d.vertexFunction != nil, d.fragmentFunction != nil else { print("LIVE objects: no shaders"); return nil }
        d.vertexDescriptor = vd
        d.colorAttachments[0].pixelFormat = color; d.depthAttachmentPixelFormat = depth; d.rasterSampleCount = samples
        do { pipe = try dev.makeRenderPipelineState(descriptor: d) } catch { print("LIVE objects pipeline: \(error)"); return nil }
        let s = MTLDepthStencilDescriptor(); s.isDepthWriteEnabled = true; s.depthCompareFunction = .less
        guard let st = dev.makeDepthStencilState(descriptor: s) else { return nil }
        ds = st
    }

    private static func g(_ o: JS, _ k: String) -> JS { o.asObj == nil ? .undefined : o[k] }
    private static func key(_ v: JS) -> Int {
        switch v {
        case .obj(let o): return ObjectIdentifier(o).hashValue
        case .nums(let a): return ObjectIdentifier(a).hashValue
        case .arr(let a): return ObjectIdentifier(a).hashValue
        default: return 0
        }
    }
    private static func nums(_ v: JS) -> [Double] {
        switch v {
        case .nums(let a): return a.gen == nil ? a.a : a.gen!.a.map { $0.n }
        case .arr(let a): return a.a.map { $0.n }
        default: return []
        }
    }

    // while LIVE is on: whether the engine leaves this mesh to LIVE
    func hides(_ m: JS) -> Bool {
        guard let o = m.asObj else { return false }
        if hide.contains(ObjectIdentifier(o)) { return true }
        guard !hide.isEmpty, !swapped.isEmpty else { return false }
        let g = m["geo"]
        guard g.asObj != nil, PHLiveObj.g(g, "inst").truthy, case .nums(let p) = g["pos"] else { return false }
        return swapped[ObjectIdentifier(p)] === p
    }

    // the copies of each model round the camera (again when the meshes change, or the camera moved 5 m, or every 2 s)
    func collect(scene sc: JS, camera: JS, now: Double) {
        let H = jsGlobal["owHQ"], swap = PHLiveObj.g(H, "swap")
        guard swap.asObj?.call != nil, case .arr(let meshes) = sc["meshes"] else { hide = []; return }
        var s = meshes.a.count
        for m in meshes.a {
            let gm = m["geo"]
            guard gm.asObj != nil, PHLiveObj.g(gm, "inst").truthy else { continue }
            s = s &* 31 &+ PHLiveObj.key(gm) &* 7 &+ PHLiveObj.key(gm["inst"]) &+ (m["visible"].truthy ? 1 : 0)
        }
        let cpv = PHLiveObj.nums(camera["position"]), cp = cpv.count >= 3 ? SIMD3(cpv[0], cpv[1], cpv[2]) : SIMD3<Double>()
        let moved = pos.map { simd_distance($0, cp) } ?? 1e9
        if s == sig && moved < 5 && now - at < 2000 { return }
        if now - at < 250 && at > 0 { return }                  // moving fast, or the scene changing each frame: a few times a second is plenty
        sig = s; at = now; pos = cp; collects += 1
        for G in groups.values { G.list.removeAll(keepingCapacity: true) }
        var hid = Set<ObjectIdentifier>()
        let reach = PHLiveObj.g(H, "meadowReach")
        for m in meshes.a {
            let gm = m["geo"]
            guard m["visible"].truthy, let mo = m.asObj, gm.asObj != nil, PHLiveObj.g(gm, "inst").truthy, PHLiveObj.g(gm, "pos").truthy else { continue }
            let mat = m["material"].truthy ? m["material"] : JS.object([] as [(String, JS)])
            var sw = swap.call(gm, mat, m)
            if jsPending != nil { jsPending = nil; sw = .undefined }          // (the web's try: no swap for it)
            guard case .arr(let list) = sw, !list.a.isEmpty else { continue }
            hid.insert(ObjectIdentifier(mo))
            if case .nums(let p) = gm["pos"], swapped[ObjectIdentifier(p)] == nil, swapped.count < 64 { swapped[ObjectIdentifier(p)] = p }
            var entries = list.a.map { (e: $0, liveMin: Double?.none) }
            // the game's tufts (their swap is the meadow: grass colored as the ground): drawn by LIVE past the meadow
            if list.a.contains(where: { PHLiveObj.g($0["mat"], "groundCol").truthy }) {
                let lm: Double? = (reach.isNullish || reach.n.isNaN ? 90 : reach.n) * 0.85
                let te: [(String, JS)] = [("geo", gm), ("mat", m["material"])]
                entries.append((e: JS.object(te), liveMin: lm))
            }
            let M = PHLiveObj.nums(m["matrix"]); guard M.count >= 16 else { continue }
            for (E, liveMin) in entries {
                if E["single"].truthy { continue }
                let eg = E["geo"], ep = PHLiveObj.g(eg, "pos")
                guard eg.asObj != nil, ep["length"].n >= 9 else { continue }
                let em = E["mat"]
                let k = "\(PHLiveObj.key(eg)):\(PHLiveObj.key(em))"
                let G = groups[k] ?? { let n = Group(eg, em); groups[k] = n; return n }()
                if case .arr(let mats) = E["mats"] {
                    for Lm in mats.a {
                        let L = PHLiveObj.nums(Lm); guard L.count >= 16 else { continue }
                        let c = PHLiveObj.nums(Lm["col"])
                        put(G, M, L, c.count >= 3 ? (c[0], c[1], c[2]) : (1, 1, 1))
                    }
                    continue
                }
                let I = PHLiveObj.nums(E["inst"].truthy ? E["inst"] : gm["inst"]); guard I.count >= 8 else { continue }
                let lod = E["lod"].isNullish ? -1 : E["lod"].n
                let lo = liveMin ?? (lod == 1 ? PHLiveObj.near : lod == 2 ? PHLiveObj.mid : 0)
                let hi = lod == 0 ? PHLiveObj.near : lod == 1 ? PHLiveObj.mid : 1e9
                var LM = [Double](repeating: 0, count: 16); LM[15] = 1
                var k8 = 0
                while k8 + 7 < I.count {
                    let ix = I[k8], iy = I[k8 + 1], iz = I[k8 + 2]
                    let x = M[0] * ix + M[4] * iy + M[8] * iz + M[12], y = M[1] * ix + M[5] * iy + M[9] * iz + M[13], z = M[2] * ix + M[6] * iy + M[10] * iz + M[14]
                    let dc = ((x - cp.x) * (x - cp.x) + (y - cp.y) * (y - cp.y) + (z - cp.z) * (z - cp.z)).squareRoot()
                    if dc >= lo && dc <= hi {
                        let ic = cos(I[k8 + 3]), isn = sin(I[k8 + 3]), sc = I[k8 + 4]
                        LM[0] = ic * sc; LM[2] = -isn * sc; LM[5] = sc; LM[8] = isn * sc; LM[10] = ic * sc
                        LM[12] = ix; LM[13] = iy; LM[14] = iz
                        put(G, M, LM, (I[k8 + 5], I[k8 + 6], I[k8 + 7]))
                    }
                    k8 += 8
                }
            }
        }
        hide = hid
        for G in groups.values {
            G.n = G.list.count / 20
            G.buf = G.n > 0 ? G.list.withUnsafeBytes { dev.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) } : nil
            G.list = []
        }
        // a group with no copies this time goes, and with it its hold on the geometry: the game makes its grass (and
        // trees) again as new objects, and each old one was kept, with its GPU buffers (Van: 100 MB a second)
        groups = groups.filter { $0.value.n > 0 }
    }
    // a copy: the mesh's matrix times its own (column-major, as GL), and its tint
    private func put(_ G: Group, _ a: [Double], _ b: [Double], _ c: (Double, Double, Double)) {
        for col in 0..<4 { for r in 0..<4 {
            G.list.append(Float(a[r] * b[col * 4] + a[4 + r] * b[col * 4 + 1] + a[8 + r] * b[col * 4 + 2] + a[12 + r] * b[col * 4 + 3]))
        } }
        G.list.append(Float(c.0)); G.list.append(Float(c.1)); G.list.append(Float(c.2)); G.list.append(1)
    }

    var any: Bool { !hide.isEmpty }
    // for the readout: how often it has placed the copies, its groups, the copies, and their bytes
    private(set) var collects = 0
    var stats: String {
        let n = groups.values.reduce(0) { $0 + $1.n }, b = groups.values.reduce(0) { $0 + ($1.buf?.length ?? 0) }
        return String(format: "LIVE objects: placed %d times, %d groups, %d copies %.0f MB, %d hidden", collects, groups.count, n, Double(b) / 1_048_576, hide.count)
    }

    // in the frame's pass, after the marched ground (LIVE's slots already bound: PHLive.bindObjects)
    func draw(_ enc: MTLRenderCommandEncoder, gpu: (JS) -> PHMetal.GeoGPU?, texture: (JS) -> MTLTexture?, blank: MTLTexture) {
        guard !hide.isEmpty else { return }
        enc.setRenderPipelineState(pipe); enc.setDepthStencilState(ds); enc.setCullMode(.none)
        struct ObjU { var color: SIMD4<Float>; var flags: SIMD4<Float>; var mat: SIMD4<Float> }
        for G in groups.values {
            guard G.n > 0, let ib = G.buf, let g = gpu(G.geo), let p = g.pos, let nr = g.nor, let uv = g.uv, let cl = g.col else { continue }
            let mat = G.mat, mapV = PHLiveObj.g(mat, "map"), map = mapV.truthy ? texture(mapV) : nil
            let hq = PHLiveObj.g(mat, "_hq"), foliage = PHLiveObj.g(hq, "cls").s == "foliage"
            let cv = PHLiveObj.nums(PHLiveObj.g(mat, "color"))
            func n(_ k: String, _ d: Float) -> Float { let v = PHLiveObj.g(mat, k); return v.isNullish || v.n.isNaN ? d : Float(v.n) }
            var U = ObjU(color: SIMD4(cv.count >= 3 ? Float(cv[0]) : 1, cv.count >= 3 ? Float(cv[1]) : 1, cv.count >= 3 ? Float(cv[2]) : 1, map != nil ? 1 : 0),
                         flags: SIMD4(map != nil && PHLiveObj.g(mat, "mapAlpha").truthy ? 1 : 0, foliage ? 1 : 0, PHLiveObj.g(mat, "groundCol").truthy ? 1 : 0, 0),
                         mat: SIMD4(n("specular", 0), n("shininess", 32), 0, 0))
            enc.setFragmentBytes(&U, length: MemoryLayout<ObjU>.stride, index: 1)
            enc.setFragmentTexture(map ?? blank, index: 5)
            enc.setVertexBuffer(p, offset: 0, index: 10); enc.setVertexBuffer(nr, offset: 0, index: 11)
            enc.setVertexBuffer(uv, offset: 0, index: 12); enc.setVertexBuffer(cl, offset: 0, index: 13)
            enc.setVertexBuffer(ib, offset: 0, index: 3)
            if g.indexed, let ix = g.idx { enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: ix, indexBufferOffset: 0, instanceCount: G.n) }
            else { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: g.count, instanceCount: G.n) }
        }
    }
}
