import Foundation
import Metal
import QuartzCore
import simd

// LIVE (rmlive.js) in Metal: each frame the ground, the sea and the sky are ray marched in one full-screen pass at a
// fraction of the screen that follows the frame rate, put on the screen with their depth, and the engine then draws
// everything else on top (PHMetal leaves out the sky, the terrain meshes and the water while LIVE draws).
// - The ground: the game's own terrain meshes drawn from above into three float height fields round the camera
//   (768 m on a touch device, else 1024 m; 6144 m; 16384 m), at most one redrawn a frame as the camera moves.
// - The sun past the hills: a sun map over the nearest height field, made again when the ground or the sun changes.
// - The objects' and trees' shadows on the ground: the engine's own sun shadow maps (the web draws a map of its own).
// Not yet as the web: LIVE's own lighting of the things on land, its detailed trees and grass, the crowns' shadow
// grid, bloom and depth of field. The engine draws those things as in high graphics.
struct LiveU {
    var viewProj = matrix_identity_float4x4
    var tb0 = SIMD4<Float>(0, 0, 1e-3, 1), tb1 = SIMD4<Float>(0, 0, 1e-3, 1), tb2 = SIMD4<Float>(0, 0, 1e-3, 1)
    var cam = SIMD4<Float>(), camF = SIMD4<Float>(), camR = SIMD4<Float>(), camU = SIMD4<Float>()
    var sunL = SIMD4<Float>(), sunC = SIMD4<Float>(), disc = SIMD4<Float>(), discCol = SIMD4<Float>()
    var fogCol = SIMD4<Float>(), scatter = SIMD4<Float>(), misc = SIMD4<Float>()
    var lev = SIMD4<Float>(0, 760, 560, 0.42), tile = SIMD4<Float>(4, 8, 8, 4)
    var sb = SIMD4<Float>(0, 0, 1, 0), res = SIMD4<Float>()
}

final class PHLive {
    #if os(iOS)
    static let N = 512, spans: [Float] = [768, 6144, 16384], sunN = 256
    #else
    static let N = 1024, spans: [Float] = [1024, 6144, 16384], sunN = 512
    #endif
    final class Tier {
        let tex: MTLTexture, span: Float
        var cx: Float = 0, cz: Float = 0, ready = false, dirty = true
        init(_ t: MTLTexture, _ s: Float) { tex = t; span = s }
    }
    private final class Box { weak var o: JSObject?; let x0, x1, z0, z1, y1: Float; let id: Int
        init(_ o: JSObject, _ b: [Float], _ id: Int) { self.o = o; x0 = b[0]; x1 = b[1]; z0 = b[2]; z1 = b[3]; y1 = b[4]; self.id = id } }

    private let dev: MTLDevice
    private let heightPipe: MTLRenderPipelineState, sunPipe: MTLRenderPipelineState, marchPipe: MTLRenderPipelineState, showPipe: MTLRenderPipelineState
    private let depthLess: MTLDepthStencilState, depthAlways: MTLDepthStencilState
    private let tiers: [Tier], tierDepth: MTLTexture, sunTex: MTLTexture, dummyArr: MTLTexture
    private var sunOK = false, sunKey = "", sunAt = 0.0, sunC = SIMD3<Float>(0, 0, 0), sunSpan: Float = 1
    private var mfb: (c: MTLTexture, d: MTLTexture)?
    private var boxes: [ObjectIdentifier: Box] = [:], boxN = 0
    private var sig = 0, origin = "", maxH: Float = 500
    private var U = LiveU()
    private var lastT = 0.0, lastSwitch = 0.0, ema = 16.0

    init?(device dev: MTLDevice, library lib: MTLLibrary, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int) {
        self.dev = dev
        let tierFmt: MTLPixelFormat = dev.supports32BitFloatFiltering ? .rgba32Float : .rgba16Float   // as the web: RGBA16F without float filtering
        func pipe(_ vs: String, _ fs: String, _ colors: [MTLPixelFormat], depth: MTLPixelFormat = .invalid, samples: Int = 1, vd: MTLVertexDescriptor? = nil) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs); d.fragmentFunction = lib.makeFunction(name: fs)
            guard d.vertexFunction != nil, d.fragmentFunction != nil else { print("LIVE: no shader \(vs)/\(fs)"); return nil }
            d.vertexDescriptor = vd
            for (i, c) in colors.enumerated() { d.colorAttachments[i].pixelFormat = c }
            d.depthAttachmentPixelFormat = depth; d.rasterSampleCount = samples
            do { return try dev.makeRenderPipelineState(descriptor: d) } catch { print("LIVE pipeline \(vs)/\(fs): \(error)"); return nil }
        }
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3; vd.attributes[0].bufferIndex = 10; vd.layouts[10].stride = 12
        vd.attributes[3].format = .float4; vd.attributes[3].bufferIndex = 13; vd.layouts[13].stride = 16
        guard let h = pipe("liveHeightVS", "liveHeightFS", [tierFmt], depth: .depth32Float, vd: vd),
              let s = pipe("liveFullVS", "liveSunFS", [.rg8Unorm]),
              let m = pipe("liveFullVS", "liveMarchFS", [.rgba8Unorm, .r32Float]),
              let w = pipe("liveFullVS", "liveShowFS", [color], depth: depth, samples: samples) else { return nil }
        heightPipe = h; sunPipe = s; marchPipe = m; showPipe = w
        func ds(_ write: Bool, _ cmp: MTLCompareFunction) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor(); d.isDepthWriteEnabled = write; d.depthCompareFunction = cmp
            return dev.makeDepthStencilState(descriptor: d)
        }
        guard let dl = ds(true, .less), let da = ds(true, .always) else { return nil }
        depthLess = dl; depthAlways = da
        func tex(_ f: MTLPixelFormat, _ w: Int, _ h: Int, rt: Bool = true, priv: Bool = false) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
            d.usage = rt ? [.renderTarget, .shaderRead] : .shaderRead
            if priv { d.storageMode = .private }
            return dev.makeTexture(descriptor: d)
        }
        var ts: [Tier] = []
        for sp in PHLive.spans { guard let t = tex(tierFmt, PHLive.N, PHLive.N, priv: true) else { return nil }; ts.append(Tier(t, sp)) }
        guard let td = tex(.depth32Float, PHLive.N, PHLive.N, priv: true), let st = tex(.rg8Unorm, PHLive.sunN, PHLive.sunN, priv: true) else { return nil }
        let a = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        a.textureType = .type2DArray; a.arrayLength = 1; a.usage = .shaderRead
        guard let da1 = dev.makeTexture(descriptor: a) else { return nil }
        da1.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, slice: 0, withBytes: [UInt8(128), 128, 128, 255], bytesPerRow: 4, bytesPerImage: 0)
        tiers = ts; tierDepth = td; sunTex = st; dummyArr = da1
    }

    // ------------------------------------------------------------------ JS values
    private static func fl(_ v: JS, _ n: Int = .max) -> [Float] {
        switch v {
        case .nums(let a): return a.a.prefix(n).map { Float($0) }
        case .arr(let a): return a.a.prefix(n).map { Float($0.n) }
        default: return []
        }
    }
    private static func v3(_ v: JS, _ d: SIMD3<Float>) -> SIMD3<Float> { let f = fl(v, 3); return f.count >= 3 ? SIMD3(f[0], f[1], f[2]) : d }
    // o.k, or undefined when o is not an object (reading a property of undefined throws in the game)
    private static func g(_ o: JS, _ k: String) -> JS { o.asObj == nil ? .undefined : o[k] }
    private static func num(_ v: JS, _ d: Float) -> Float { v.isNullish || v.n.isNaN ? d : Float(v.n) }
    private static func m4(_ v: JS) -> simd_float4x4 {
        let f = fl(v, 16); guard f.count >= 16 else { return matrix_identity_float4x4 }
        return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]), SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
    }
    // a terrain geometry's extent (rmlive.js info), once per geometry object
    private func box(_ geoV: JS) -> Box? {
        guard let g = geoV.asObj else { return nil }
        let k = ObjectIdentifier(g)
        if let b = boxes[k], b.o === g { return b }
        var x0 = Float.infinity, x1 = -Float.infinity, z0 = Float.infinity, z1 = -Float.infinity, y1 = -Float.infinity
        func take(_ x: Float, _ y: Float, _ z: Float) { x0 = min(x0, x); x1 = max(x1, x); z0 = min(z0, z); z1 = max(z1, z); y1 = max(y1, y) }
        switch g["pos"] {
        case .nums(let a): var i = 0; let p = a.a; while i + 2 < p.count { take(Float(p[i]), Float(p[i + 1]), Float(p[i + 2])); i += 3 }
        case .arr(let a): var i = 0; let p = a.a; while i + 2 < p.count { take(Float(p[i].n), Float(p[i + 1].n), Float(p[i + 2].n)); i += 3 }
        default: return nil
        }
        guard x0 <= x1 else { return nil }
        boxN += 1
        if boxN % 64 == 0 { boxes = boxes.filter { $0.value.o != nil } }
        let b = Box(g, [x0, x1, z0, z1, y1], boxN); boxes[k] = b
        return b
    }

    // ------------------------------------------------------------------ a frame
    // Draws the height fields, the sun map and the marched picture for this frame (before the frame's own pass).
    // bind: the engine's shadow maps and high graphics slots; geo: the engine's buffers of a geometry.
    func frame(scene sc: JS, camera: JS, cmd: MTLCommandBuffer, width cw: Int, height ch: Int, viewProj: simd_float4x4,
               terCol: MTLTexture?, bind: (MTLRenderCommandEncoder) -> Void, geo: (JS) -> (pos: MTLBuffer, col: MTLBuffer, count: Int, idx: MTLBuffer?, hasCol: Bool)?) {
        let now = CACurrentMediaTime() * 1000
        guard let L = JSLive.L else { return }
        // the picture's size follows the frame rate: about 60 a second
        var si = JSLive.siOf(L)
        if now - lastT > 500 { lastT = 0; L["ema"] = .num(16) }     // LIVE just turned on, or back from a pause
        if lastT > 0 {
            let dt = min(now - lastT, 200); ema = (L["ema"].n.isNaN ? 16 : L["ema"].n) * 0.9 + dt * 0.1
            if now - lastSwitch > 1200 {
                if ema > 21 && si > 0 { si -= 1; lastSwitch = now }
                else if ema < 15.5 && si < JSLive.scales.count - 1 { si += 1; lastSwitch = now }
            }
            L["ema"] = .num(ema); L["fps"] = .num(1000 / ema); L["si"] = .num(Double(si))
        }
        lastT = now
        let eye = PHLive.v3(camera["position"], .zero)
        guard case .arr(let meshes) = sc["meshes"] else { return }

        // the terrain meshes, and whether the ground changed
        var ter: [(m: JS, b: Box)] = []; var s = 0; var top: Float = -1e9
        var lev: JS = .undefined, tile: JS = .undefined
        for m in meshes.a {
            let mat = m["material"]
            guard m["visible"].truthy, mat.truthy, mat["shading"].s == "terrain", let b = box(m["geo"]) else { continue }
            if ter.isEmpty { lev = mat["terLevels"]; tile = mat["terTile"] }
            ter.append((m, b)); s = s &* 31 &+ b.id
            let M = PHLive.fl(m["matrix"], 16)
            top = max(top, (M.count >= 16 ? M[13] : 0) + b.y1)
        }
        maxH = ter.isEmpty ? 500 : top + 2
        let wo = PHLive.fl(PHLive.g(jsGlobal["terr"], "origin"), 2)
        let o = wo.count >= 2 ? "\(wo[0]),\(wo[1])" : ""
        let sg = ter.count &* 1_000_003 &+ s
        if sg != sig || o != origin { sig = sg; for t in tiers { t.dirty = true } }
        if o != origin { origin = o; for t in tiers { t.ready = false } }
        for t in tiers where max(abs(eye.x - t.cx), abs(eye.z - t.cz)) > t.span * 0.12 { t.dirty = true }
        var done = false
        for t in tiers {
            if !t.ready { drawTier(t, ter, eye, cmd, geo); done = true }
            else if t.dirty && !done { drawTier(t, ter, eye, cmd, geo); done = true }
        }

        // this frame's sun, sky, fog and sea (rmlive.js frameSetup)
        let H = jsGlobal["owHQ"]
        let skyScale = PHLive.num(H["skyScale"], 1)
        var water: (y: Float, color: SIMD3<Float>, amp: Float, dy: Float)?
        for m in meshes.a {
            let mat = m["material"]
            guard m["visible"].truthy, mat.truthy, PHLive.isWater(m, mat) else { continue }
            let M = PHLive.fl(m["matrix"], 16), p = PHLive.fl(PHLive.g(m["geo"], "pos"), 3)
            guard M.count >= 16, p.count >= 3 else { continue }
            let y = M[1] * p[0] + M[5] * p[1] + M[9] * p[2] + M[13], dy = abs(eye.y - y)
            if water == nil || dy < water!.dy {
                let amp = mat["waveAmp"].n > 0 ? Float(mat["waveAmp"].n) : 0.3
                water = (y, PHLive.v3(mat["color"], [0.06, 0.24, 0.36]), amp, dy)   // mat.color || the default
            }
        }
        var dir: JS = .undefined
        if case .arr(let ls) = sc["lights"], let d = ls.a.first(where: { $0["type"].s == "dir" }) { dir = d }
        var sunL = SIMD3<Float>(0.3, 0.8, 0.2), sunCol = SIMD3<Float>(0, 0, 0)
        if !dir.isNullish {
            let d = PHLive.v3(dir["dir"], [0, -1, 0]), n = simd_length(d); sunL = n > 0 ? -d / n : -d
            sunCol = PHLive.v3(dir["color"], [0, 0, 0])
        }
        let sk = sc["sky"]
        let sdv = !PHLive.g(sk, "sunDir").isNullish ? PHLive.v3(PHLive.g(sk, "sunDir"), [0, -1, 0]) : !dir.isNullish ? PHLive.v3(dir["dir"], [0, -1, 0]) : SIMD3<Float>(0, -1, 0)
        let sdn = simd_length(sdv) > 0 ? simd_length(sdv) : 1
        let hs = PHLive.g(H, "sky")
        let skyLight = hs.truthy ? PHLive.num(PHLive.g(hs, "irr"), 0.3) * skyScale : 0.3
        let fog = sc["fog"]
        var fogOn = fog.truthy && PHLive.g(fog, "density").n > 0
        if case .bool(false) = PHLive.g(fog, "on") { fogOn = false }
        let hz = PHLive.fl(PHLive.g(hs, "hz"), 3)
        let fogCol = hz.count >= 3 ? SIMD3(hz[0], hz[1], hz[2]) * skyScale
            : PHLive.v3(PHLive.g(fog, "color"), PHLive.v3(PHLive.g(sk, "horizon"), [0.5, 0.6, 0.8]))
        let light: SIMD3<Float> = SIMD3<Float>(repeating: skyLight * 0.9) + sunCol * (max(sunL.y, 0) * 0.3)
        let scatter: SIMD3<Float> = water.map { $0.color * light } ?? .zero

        // what every pass shares
        U.viewProj = viewProj
        let tb = tiers.map { SIMD4<Float>($0.cx, $0.cz, $0.ready ? $0.span : 1e-3, $0.span / Float(PHLive.N)) }
        U.tb0 = tb[0]; U.tb1 = tb[1]; U.tb2 = tb[2]
        U.cam = SIMD4(eye, maxH)
        U.sunL = SIMD4(sunL, dir.isNullish ? 0 : 1); U.sunC = SIMD4(sunCol, water == nil ? 0 : 1)
        U.disc = SIMD4(-sdv / sdn, PHLive.num(PHLive.g(sk, "sunSize"), 0.015))
        U.discCol = SIMD4(PHLive.v3(PHLive.g(sk, "sunColor"), sunCol), fogOn ? 1 : 0)
        U.fogCol = SIMD4(fogCol, fogOn ? Float(PHLive.g(fog, "density").n) : 0)
        U.scatter = SIMD4(scatter, water?.y ?? -1e9)
        let amp: Float = water.map { min(1.6, max(0.35, $0.amp * 5)) } ?? 1
        U.misc = SIMD4<Float>(amp, Float(now.truncatingRemainder(dividingBy: 100000) / 1000), terCol == nil ? 0 : 1, 0)
        let lf = PHLive.fl(lev, 4), tf = PHLive.fl(tile, 4)
        U.lev = lf.count >= 4 ? SIMD4(lf[0], lf[1], lf[2], lf[3]) : SIMD4(0, 760, 560, 0.42)
        U.tile = tf.count >= 4 ? SIMD4(tf[0], tf[1], tf[2], tf[3]) : SIMD4(4, 8, 8, 4)
        U.res.z = wo.count >= 2 ? wo[0] : 0; U.res.w = wo.count >= 2 ? wo[1] : 0
        let terT = terCol ?? dummyArr
        lastTer = terT

        // the sun map over the nearest height field: again when the ground or the sun changes (at most once a second)
        let key = String(format: "%.3f,%.3f,%.3f,%d", sunL.x, sunL.y, sunL.z, dir.isNullish ? 0 : 1)
        if tiers[0].ready, !(sunOK && sunKey == key), !sunOK || now - sunAt > 1000 {
            sunAt = now; sunKey = key; sunC = SIMD3(tiers[0].cx, tiers[0].cz, 0); sunSpan = tiers[0].span
            var V = U
            V.sb = SIMD4(sunC.x, sunC.y, sunSpan, 0); V.misc.w = 0
            V.res.x = Float(PHLive.sunN); V.res.y = Float(PHLive.sunN)
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = sunTex; p.colorAttachments[0].loadAction = .dontCare; p.colorAttachments[0].storeAction = .store
            if let e = cmd.makeRenderCommandEncoder(descriptor: p) {
                e.label = "LIVE sun map"
                bind(e); bindCommon(e, terT, sun: false)       // not the sun map itself: it is being drawn
                e.setRenderPipelineState(sunPipe)
                e.setFragmentBytes(&V, length: MemoryLayout<LiveU>.stride, index: 0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                e.endEncoding()
                sunOK = true
            }
        } else if !tiers[0].ready { sunOK = false }
        U.sb = SIMD4(sunC.x, sunC.y, sunSpan, 0); U.misc.w = sunOK ? 1 : 0

        // the march, at a fraction of the screen
        let sc0 = Float(JSLive.scales[si])
        let w = max(16, Int((Float(cw) * sc0).rounded())), h = max(16, Int((Float(ch) * sc0).rounded()))
        if mfb == nil || mfb!.c.width != w || mfb!.c.height != h {
            let c = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
            c.usage = [.renderTarget, .shaderRead]; c.storageMode = .private
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            if let ct = dev.makeTexture(descriptor: c), let dt = dev.makeTexture(descriptor: d) { mfb = (ct, dt) } else { mfb = nil; return }
        }
        guard let F = mfb else { return }
        var Fv = PHLive.v3(camera["target"], eye + [0, 0, -1]) - eye
        Fv = simd_length(Fv) > 0 ? simd_normalize(Fv) : SIMD3(0, 0, -1)
        let up = PHLive.v3(camera["up"], [0, 1, 0])
        var R = simd_cross(Fv, up); R = simd_length(R) > 0 ? simd_normalize(R) : SIMD3(1, 0, 0)
        let Uv = simd_cross(R, Fv)
        let fov = camera["fov"].n > 0 ? Float(camera["fov"].n) : Float.pi / 3
        U.camF = SIMD4(Fv, tan(fov / 2)); U.camR = SIMD4(R, Float(w) / Float(h)); U.camU = SIMD4(Uv, 2 * tan(fov / 2) / Float(h))
        U.res.x = Float(w); U.res.y = Float(h)
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = F.c; p.colorAttachments[0].loadAction = .dontCare; p.colorAttachments[0].storeAction = .store
        p.colorAttachments[1].texture = F.d; p.colorAttachments[1].loadAction = .dontCare; p.colorAttachments[1].storeAction = .store
        guard let e = cmd.makeRenderCommandEncoder(descriptor: p) else { return }
        e.label = "LIVE march"
        bind(e); bindCommon(e, terT, sun: true)
        e.setRenderPipelineState(marchPipe)
        e.setFragmentBytes(&U, length: MemoryLayout<LiveU>.stride, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        e.endEncoding()
        show = SIMD4(Float(cw), Float(ch), Float(w), Float(h))
    }
    private var show = SIMD4<Float>()
    private var lastTer: MTLTexture?
    // LIVE's slots for its objects (PHLiveObj) in the frame's pass: this frame's values, the height fields, the
    // terrain textures and the sun map (the shadow maps and high graphics slots are the pass's own)
    func bindObjects(_ e: MTLRenderCommandEncoder) {
        guard let t = lastTer else { return }
        e.setVertexBytes(&U, length: MemoryLayout<LiveU>.stride, index: 0)
        e.setFragmentBytes(&U, length: MemoryLayout<LiveU>.stride, index: 0)
        bindCommon(e, t, sun: U.misc.w > 0.5)
    }
    private func bindCommon(_ e: MTLRenderCommandEncoder, _ terT: MTLTexture, sun: Bool) {
        e.setFragmentTexture(tiers[0].tex, index: 0); e.setFragmentTexture(tiers[1].tex, index: 1); e.setFragmentTexture(tiers[2].tex, index: 2)
        e.setFragmentTexture(terT, index: 3); e.setFragmentTexture(sun ? sunTex : tiers[0].tex, index: 4)
    }
    // the marched picture onto the frame, with its depth (the frame's first draw)
    func draw(_ enc: MTLRenderCommandEncoder) {
        guard let F = mfb else { return }
        enc.setRenderPipelineState(showPipe); enc.setDepthStencilState(depthAlways)
        enc.setCullMode(.none)
        enc.setFragmentBytes(&show, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        enc.setFragmentTexture(F.c, index: 0); enc.setFragmentTexture(F.d, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    // one height field: the terrain meshes in it drawn from above, the highest kept
    private func drawTier(_ T: Tier, _ ter: [(m: JS, b: Box)], _ eye: SIMD3<Float>, _ cmd: MTLCommandBuffer,
                          _ geo: (JS) -> (pos: MTLBuffer, col: MTLBuffer, count: Int, idx: MTLBuffer?, hasCol: Bool)?) {
        let snap = T.span / Float(PHLive.N) * 16
        T.cx = (eye.x / snap).rounded() * snap; T.cz = (eye.z / snap).rounded() * snap
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = T.tex; p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .store
        p.colorAttachments[0].clearColor = MTLClearColor(red: -300, green: 0, blue: 0, alpha: 0)
        p.depthAttachment.texture = tierDepth; p.depthAttachment.loadAction = .clear; p.depthAttachment.storeAction = .dontCare
        p.depthAttachment.clearDepth = 1
        guard let e = cmd.makeRenderCommandEncoder(descriptor: p) else { return }
        e.label = "LIVE height field"
        e.setRenderPipelineState(heightPipe); e.setDepthStencilState(depthLess); e.setCullMode(.none)
        let half = T.span / 2
        for (m, b) in ter {
            let M = PHLive.m4(m["matrix"]), x = M.columns.3.x, z = M.columns.3.z
            if x + b.x1 < T.cx - half || x + b.x0 > T.cx + half || z + b.z1 < T.cz - half || z + b.z0 > T.cz + half { continue }
            guard let g = geo(m["geo"]), g.count > 0 else { continue }
            var MM = M, B = SIMD4<Float>(T.cx, T.cz, half, g.hasCol ? 1 : 0)
            e.setVertexBytes(&MM, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            e.setVertexBytes(&B, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
            e.setVertexBuffer(g.pos, offset: 0, index: 10); e.setVertexBuffer(g.col, offset: 0, index: 13)
            if let ib = g.idx { e.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0) }
            else { e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: g.count) }
        }
        e.endEncoding()
        T.ready = true; T.dirty = false; sunOK = false
    }

    // the sea, as rmlive.js finds it (a see-through wavy or refracting material, not instanced, lit)
    static func isWater(_ m: JS, _ mat: JS) -> Bool {
        let op = mat["opacity"].isNullish ? 1 : mat["opacity"].n
        return !m["_inst"].truthy && !mat["unlit"].truthy && (mat["refract2"].n > 0 || (mat["waveAmp"].n > 0 && op < 1))
    }
}
