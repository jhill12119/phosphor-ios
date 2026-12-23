import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

// phosphor.js's Engine.render on Metal: draws a translated game's scene (PH.Scene) from its camera (PH.Camera) with
// the app's hand-ported shaders (Shaders.metal): the sky, lit meshes, the terrain with its texture layers, and
// instanced plants. Geometry is uploaded once per geo object and kept until the game drops it (dropGeometry).
//
// Water (a material with refract2, or waves and opacity under 1) draws last, with Water.swift's frame grab and
// Shaders.metal waterVS / waterFS, as the hand-ported Islander does; tiled meshes (m.tiling) draw as instances.
// Not here yet (phosphor.js draws them; this draws without them): shadows, material textures
// and mirror feed, outlines, point lights past the first, post effects, high graphics.

struct PHFrameU {          // Shaders.metal Frame
    var viewProj = matrix_identity_float4x4, invViewProj = matrix_identity_float4x4
    var camPos = SIMD4<Float>(), sunDir = SIMD4<Float>(), sunColor = SIMD4<Float>(), ambient = SIMD4<Float>()
    var fillPos = SIMD4<Float>(), fillColor = SIMD4<Float>(), fogColor = SIMD4<Float>()
    var horizon = SIMD4<Float>(), zenith = SIMD4<Float>(), ground = SIMD4<Float>(), skyInfo = SIMD4<Float>()
    var clip = SIMD4<Float>()
}
struct PHDrawU {           // Shaders.metal Draw
    var model = matrix_identity_float4x4, normalM = matrix_identity_float4x4
    var color = SIMD4<Float>(), emissive = SIMD4<Float>(), mat = SIMD4<Float>(), wave = SIMD4<Float>()
    var uvs = SIMD4<Float>(1, 1, 1, 1), maps = SIMD4<Float>(), extra = SIMD4<Float>(1, 0, 0, 0)
}
struct PHTerU { var place = SIMD4<Float>(), off = SIMD4<Float>(), levels = SIMD4<Float>(0, 760, 560, 0.42), tile = SIMD4<Float>(4, 8, 8, 4) }
struct PHFloU { var mat = SIMD4<Float>(0.15, 16, 0, 0), fade = SIMD4<Float>() }

final class PHMetal {
    let dev: MTLDevice
    private let skyPipe: MTLRenderPipelineState, meshPipe: MTLRenderPipelineState, meshBlendPipe: MTLRenderPipelineState
    private let terrainPipe: MTLRenderPipelineState, floraPipe: MTLRenderPipelineState, waterPipe: MTLRenderPipelineState
    private let passes: WaterPasses
    private let blank: MTLTexture                 // bound where the water's depth map and mirror feed are not drawn yet
    private let depthOn: MTLDepthStencilState, depthRead: MTLDepthStencilState, depthOff: MTLDepthStencilState
    private let sampler: MTLSamplerState
    private let zero: MTLBuffer
    private var terCol: MTLTexture?, terNor: MTLTexture?, terRough: MTLTexture?
    var draws = 0
    var skipped: [String: Int] = [:]          // meshes not drawn last frame, by reason
    private func skip(_ why: String) { skipped[why, default: 0] += 1 }

    // a geo object's buffers: vertex attributes in buffers 10 (pos) 11 (nor) 12 (uv) 13 (col), instances in 3
    final class GeoGPU {
        weak var owner: JSObject?
        var pos: MTLBuffer?, nor: MTLBuffer?, uv: MTLBuffer?, col: MTLBuffer?, idx: MTLBuffer?, inst: MTLBuffer?
        var count = 0, indexed = false, instN = 0
        var hasCol = true                           // the geometry has its own area colors (else all 1s here)
        var rad: Float = 0                          // its bounding sphere's radius (local)
        var oneBright = true                        // rmlive.js oneBright: no colors, or all one bright color (a lamp)
    }
    private var geos: [ObjectIdentifier: GeoGPU] = [:]   // by geometry object; purge() drops those whose object is gone
    private var skyRefl = false
    // the sun's shadow maps (phosphor.js _renderShadowMap): the wide one and the near one, drawn before each frame
    private var shPipe: MTLRenderPipelineState?, shInstPipe: MTLRenderPipelineState?
    private var shTex: [MTLTexture] = []
    private var shadowU = ShadowU()
    // each geometry's radius (the shadow pass's culling), its object held weakly: held strongly, every geometry ever
    // drawn stayed, its numbers and its GPU buffers with it (Van: memory and the GPU climbed in flight to 5.1 GB)
    private final class Rad { weak var o: JSObject?; let r: Double; init(_ o: JSObject, _ r: Double) { self.o = o; self.r = r } }
    private var geoRad: [ObjectIdentifier: Rad] = [:], radN = 0
    static var debugWater: Float = 0                // the parity harness's water diagnostic (waterFS, misc.w)
    // the water's depth map (waterdepth.js uploads it with texImage2D; JSHost keeps the numbers): one texture per
    // WebGL texture object, filled again when the game uploads again
    private var depthMaps: [ObjectIdentifier: (tex: MTLTexture, ver: Double)] = [:]
    private func depthMap(_ t: JS) -> MTLTexture? {
        guard let o = t.asObj, case .nums(let x) = o["_data"].norm else { return nil }
        let w = jsInt(o["_w"].n), h = jsInt(o["_h"].n), ver = o["_ver"].n
        guard w > 0, h > 0, x.a.count >= w * h else { return nil }
        if let c = depthMaps[ObjectIdentifier(o)], c.ver == ver { return c.tex }
        var tex = depthMaps[ObjectIdentifier(o)]?.tex
        if tex == nil || tex!.width != w || tex!.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: w, height: h, mipmapped: false)
            d.usage = .shaderRead; tex = dev.makeTexture(descriptor: d)
        }
        guard let tx = tex else { return nil }
        let half = x.a.prefix(w * h).map { Float16(Float($0)) }
        half.withUnsafeBytes { tx.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 2) }
        depthMaps[ObjectIdentifier(o)] = (tx, ver)
        return tx
    }

    // LIVE (PHLive), made the first frame it draws
    private var live: PHLive?, liveTried = false
    private let liveMake: () -> PHLive?
    // the camera effects (PHPost): LIVE's bloom, the lens flare
    private var post: PHPost?, postTried = false
    private let postMake: () -> PHPost?
    // LIVE's detailed trees and grass (PHLiveObj, hqtrees.js's models)
    private var liveObj: PHLiveObj?, liveObjTried = false
    private let liveObjMake: () -> PHLiveObj?

    init?(device dev: MTLDevice, library lib: MTLLibrary, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int, terrainTextures: URL?) {
        self.dev = dev
        liveMake = { PHLive(device: dev, library: lib, color: color, depth: depth, samples: samples) }
        postMake = { PHPost(device: dev, library: lib, color: color, depth: depth, samples: samples) }
        liveObjMake = { PHLiveObj(device: dev, library: lib, color: color, depth: depth, samples: samples) }
        func vd(_ attrs: [(Int, MTLVertexFormat, Int)]) -> MTLVertexDescriptor {
            let d = MTLVertexDescriptor()
            for (i, f, stride) in attrs {
                d.attributes[i].format = f; d.attributes[i].offset = 0; d.attributes[i].bufferIndex = 10 + i
                d.layouts[10 + i].stride = stride
            }
            return d
        }
        let meshVD = vd([(0, .float3, 12), (1, .float3, 12), (2, .float2, 8), (3, .float4, 16)])   // 3: the area colors (phosphor.js aCol)
        let terVD = vd([(0, .float3, 12), (1, .float3, 12), (2, .float2, 8), (3, .float4, 16)])
        let floVD = vd([(0, .float3, 12), (1, .float3, 12), (3, .float4, 16)])
        func pipe(_ vs: String, _ fs: String, _ v: MTLVertexDescriptor?, blend: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs); d.fragmentFunction = lib.makeFunction(name: fs)
            d.vertexDescriptor = v
            d.colorAttachments[0].pixelFormat = color
            d.depthAttachmentPixelFormat = depth
            d.rasterSampleCount = samples
            if blend {
                let c = d.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .sourceAlpha; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            do { return try dev.makeRenderPipelineState(descriptor: d) } catch { print("PHMetal pipeline \(vs)/\(fs): \(error)"); return nil }
        }
        guard let s = pipe("skyVS", "skyFS", nil), let m = pipe("meshVS", "meshFS", meshVD), let mb = pipe("meshVS", "meshFS", meshVD, blend: true),
              let t = pipe("terrainVS", "terrainFS", terVD), let f = pipe("floraVS", "floraFS", floVD),
              let w = pipe("waterVS", "waterFS", meshVD, blend: true) else { return nil }
        skyPipe = s; meshPipe = m; meshBlendPipe = mb; terrainPipe = t; floraPipe = f; waterPipe = w
        func depthPipe(_ vs: String) -> MTLRenderPipelineState? {   // the shadow maps: depth only
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs)
            d.vertexDescriptor = vd([(0, .float3, 12)])
            d.depthAttachmentPixelFormat = .depth32Float
            do { return try dev.makeRenderPipelineState(descriptor: d) } catch { print("PHMetal pipeline \(vs): \(error)"); return nil }
        }
        shPipe = depthPipe("shadowVS"); shInstPipe = depthPipe("shadowInstVS")
        passes = WaterPasses(dev)
        let bd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: 1, height: 1, mipmapped: false)
        bd.usage = .shaderRead
        blank = dev.makeTexture(descriptor: bd)!
        func depthState(_ write: Bool, _ cmp: MTLCompareFunction) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor(); d.isDepthWriteEnabled = write; d.depthCompareFunction = cmp
            return dev.makeDepthStencilState(descriptor: d)!
        }
        depthOn = depthState(true, .less); depthRead = depthState(false, .less); depthOff = depthState(false, .lessEqual)
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .repeat; sd.tAddressMode = .repeat; sd.maxAnisotropy = 8
        sampler = dev.makeSamplerState(descriptor: sd)!
        zero = dev.makeBuffer(length: 4096, options: .storageModeShared)!
        if let dir = terrainTextures { loadTerrainTextures(dir) }
    }

    // ------------------------------------------------------------------ JS values to Metal
    private static func floats(_ v: JS) -> [Float] {
        switch v {
        case .nums(let a): return a.a.map { Float($0) }
        case .arr(let a): return a.a.map { Float($0.n) }
        default: return []
        }
    }
    private static func v3(_ v: JS, _ d: SIMD3<Float> = .zero) -> SIMD3<Float> {
        let f = floats(v); return f.count >= 3 ? SIMD3(f[0], f[1], f[2]) : d
    }
    private static func v4(_ v: JS, _ d: SIMD4<Float>) -> SIMD4<Float> {
        let f = floats(v); return f.count >= 4 ? SIMD4(f[0], f[1], f[2], f[3]) : d
    }
    private static func m4(_ v: JS) -> simd_float4x4 {      // phosphor.js matrices are column-major Float32Array(16), as GL
        let f = floats(v); guard f.count >= 16 else { return matrix_identity_float4x4 }
        return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]), SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
    }
    private func buffer(_ f: [Float]) -> MTLBuffer? { f.isEmpty ? nil : dev.makeBuffer(bytes: f, length: f.count * 4, options: .storageModeShared) }

    private func gpu(_ geoV: JS) -> GeoGPU? {
        guard case .obj(let geo) = geoV else { return nil }
        let key = ObjectIdentifier(geo)
        if let g = geos[key], g.owner === geo { return g }
        let pos = PHMetal.floats(geo["pos"]); let n = pos.count / 3
        guard n > 0 else { return nil }
        let g = GeoGPU(); g.owner = geo
        g.pos = buffer(pos)
        var nor = PHMetal.floats(geo["nor"]); if nor.count < n * 3 { nor = Array(repeating: 0, count: n * 3); for i in 0..<n { nor[i * 3 + 1] = 1 } }
        g.nor = buffer(nor)
        var uv = PHMetal.floats(geo["uv"]); if uv.count < n * 2 { uv = Array(repeating: 0, count: n * 2) }
        g.uv = buffer(uv)
        var col = PHMetal.floats(geo["col"]); if col.count < n * 4 { col = Array(repeating: 1, count: n * 4); g.hasCol = false }
        if g.hasCol {
            if max(col[0], col[1], col[2]) < 0.7 { g.oneBright = false }
            else { var i = 4; while i < col.count { if col[i] != col[0] || col[i + 1] != col[1] || col[i + 2] != col[2] { g.oneBright = false; break }; i += 4 } }
        }
        do {
            var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo, i = 0
            let st = max(1, n / 2000)
            while i < n { let p = SIMD3(pos[i * 3], pos[i * 3 + 1], pos[i * 3 + 2]); lo = simd_min(lo, p); hi = simd_max(hi, p); i += st }
            g.rad = simd_length(hi - lo) / 2 * 1.05
        }
        g.col = buffer(col)
        let idx = PHMetal.floats(geo["idx"])
        if !idx.isEmpty { let u = idx.map { UInt32(max(0, $0)) }; g.idx = dev.makeBuffer(bytes: u, length: u.count * 4, options: .storageModeShared); g.indexed = true; g.count = u.count }
        else { g.count = n }
        let inst = PHMetal.floats(geo["inst"])
        if !inst.isEmpty { g.inst = buffer(inst); g.instN = inst.count / 8 }
        geos[key] = g
        // the buffers of geometry the game let go (its object gone): freed. Before, they were kept for good, and as
        // the world was rebuilt around the player the app grew until iOS ended it (Van: 5108 MB, 4 memory warnings)
        geoMade += 1; if geoMade % 64 == 0 { purge() }
        return g
    }
    func drop(_ geo: JS) { if case .obj(let o) = geo { geos[ObjectIdentifier(o)] = nil } }
    private var geoMade = 0
    // what it holds on the GPU: geometries and their buffers' bytes, textures and theirs (with mips, about 4/3)
    func stats() -> String {
        var gb = 0
        for g in geos.values { for b in [g.pos, g.nor, g.uv, g.col, g.idx, g.inst] { gb += b?.length ?? 0 } }
        let tb = texs.values.reduce(0) { $0 + $1.tex.width * $1.tex.height * 4 * ($1.tex.mipmapLevelCount > 1 ? 4 : 3) / 3 }
        return String(format: "%d geometries %.0f MB (%d gone), %d textures %.0f MB", geos.count, Double(gb) / 1_048_576,
                      geos.values.filter { $0.owner == nil }.count, texs.count, Double(tb) / 1_048_576)
    }
    var liveStats: String { liveObj?.stats ?? "" }
    func purge() {
        geos = geos.filter { $0.value.owner != nil }
        texs = texs.filter { $0.value.o != nil }
    }

    // ------------------------------------------------------------------ a frame
    // a water material, as phosphor.js decides its water path (uHQWater / doRefract)
    private static func isWater(_ m: JS, _ mat: JS) -> Bool {
        let op = mat["opacity"].isNullish ? 1 : mat["opacity"].n
        return !m["_inst"].truthy && !mat["unlit"].truthy && (mat["refract2"].n > 0 || (mat["waveAmp"].n > 0 && op < 1))
    }
    // m.tiling: one copy per step round the camera, out to `extent` (phosphor.js: at most 63 a side, skips left out)
    private static func tiles(_ m: JS, eye: SIMD3<Float>) -> [SIMD4<Float>]? {
        let t = m["tiling"]
        guard !t.isNullish, t["stepX"].n > 0.001, t["stepZ"].n > 0.001 else { return nil }
        let sx = Float(t["stepX"].n), sz = Float(t["stepZ"].n), ext = Float(t["extent"].isNullish ? 140 : t["extent"].n)
        let cols = min(2 * Int((ext / sx).rounded(.up)) + 1, 63), rows = min(2 * Int((ext / sz).rounded(.up)) + 1, 63)
        let p = v3(m["position"])
        let ci = Int(((eye.x - p.x) / sx).rounded()) - (cols - 1) / 2, ri = Int(((eye.z - p.z) / sz).rounded()) - (rows - 1) / 2
        var skips = Set<SIMD2<Int>>()
        if case .arr(let sk) = t["skips"] { for q in sk.a.prefix(8) { let f = floats(q); if f.count >= 2 { skips.insert([Int((f[0] / sx).rounded()), Int((f[1] / sz).rounded())]) } } }
        var out: [SIMD4<Float>] = []
        for r in 0..<rows { for c in 0..<cols where !skips.contains([ci + c, ri + r]) { out.append([Float(ci + c) * sx, 0, Float(ri + r) * sz, 0]) } }
        return out
    }
    // ------------------------------------------------------------------ high graphics (hq.js: engine.hq)
    // The sky photo (a float mip chain hq.js makes itself) and the material texture array (two RGBA8 layers per class),
    // made Metal textures when hq.js uploads them (JSHost keeps the numbers), and the values phosphor.js sends as uHQ*
    private var hqOn = false, hqU = HQU()
    private var hqEnv: (k: ObjectIdentifier, ver: Double, tex: MTLTexture)?, hqArr: (k: ObjectIdentifier, ver: Double, tex: MTLTexture, have: Set<Int>)?
    private lazy var hqQueue = dev.makeCommandQueue()
    private func hqEnvTexture(_ t: JS) -> MTLTexture? {
        guard let o = t.asObj else { return nil }
        let k = ObjectIdentifier(o), ver = o["_ver"].n
        if let e = hqEnv, e.k == k, e.ver == ver { return e.tex }
        guard let lv = JSHost.glLevels[k], let l0 = lv[0], l0.w > 0, l0.h > 0 else { return nil }
        var n = 0; while lv[n] != nil { n += 1 }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: l0.w, height: l0.h, mipmapped: n > 1)
        d.mipmapLevelCount = n; d.usage = .shaderRead
        guard let tex = dev.makeTexture(descriptor: d) else { return nil }
        for i in 0..<n {
            guard let L = lv[i], L.data.count >= L.w * L.h * 4 else { return nil }
            let half = L.data.prefix(L.w * L.h * 4).map { Float16($0) }
            half.withUnsafeBytes { tex.replace(region: MTLRegionMake2D(0, 0, L.w, L.h), mipmapLevel: i, withBytes: $0.baseAddress!, bytesPerRow: L.w * 8) }
        }
        hqEnv = (k, ver, tex)
        return tex
    }
    private func hqArrTexture(_ t: JS) -> MTLTexture? {
        guard let o = t.asObj, let A = JSHost.glArrays[ObjectIdentifier(o)], A.w > 0, A.n > 0 else { return nil }
        let k = ObjectIdentifier(o), ver = o["_ver"].n
        if let e = hqArr, e.k == k, e.ver == ver { return e.tex }
        var tex = hqArr?.k == k ? hqArr?.tex : nil, have = hqArr?.k == k ? hqArr!.have : []
        if tex == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: A.w, height: A.h, mipmapped: true)
            d.textureType = .type2DArray; d.arrayLength = A.n; d.usage = .shaderRead
            tex = dev.makeTexture(descriptor: d); have = []
        }
        guard let tx = tex else { return nil }
        var changed = false
        for (z, bytes) in A.layers where !have.contains(z) && bytes.count >= A.w * A.h * 4 {
            bytes.withUnsafeBytes { tx.replace(region: MTLRegionMake2D(0, 0, A.w, A.h), mipmapLevel: 0, slice: z, withBytes: $0.baseAddress!, bytesPerRow: A.w * 4, bytesPerImage: 0) }
            have.insert(z); changed = true
        }
        if changed, let q = hqQueue, let c = q.makeCommandBuffer(), let b = c.makeBlitCommandEncoder() {   // as gl.generateMipmap
            b.generateMipmaps(for: tx); b.endEncoding(); c.commit()
        }
        hqArr = (k, ver, tx, have)
        return tx
    }
    // this frame's high graphics, as phosphor.js decides it (this.hq.on and this.hq.env)
    private func hqFrame() {
        let H = JSHost.lastEngine["hq"]
        hqOn = false; hqU = HQU()
        guard H.truthy, H["on"].truthy, !H["env"].isNullish, let env = hqEnvTexture(H["env"]) else { return }
        func num(_ k: String, _ d: Double) -> Float { let v = H[k]; return Float(v.isNullish || v.n.isNaN || v.n == 0 ? d : v.n) }
        hqOn = true; _ = env
        hqU.a = SIMD4(1, num("exposure", 1), num("envScale", 1), num("skyScale", 1))
        hqU.b = SIMD4(Float(H["yaw"].isNullish ? 0 : H["yaw"].n), num("envLods", 8), num("skyScale", 1), -1)
        _ = H["tex"].isNullish ? nil : hqArrTexture(H["tex"])
    }
    private func hqBind(_ enc: MTLRenderCommandEncoder) {
        guard hqOn, let env = hqEnv?.tex else { return }        // else the encoder's own (HQSlots): off
        enc.setFragmentBytes(&hqU, length: MemoryLayout<HQU>.stride, index: 8)
        enc.setFragmentTexture(env, index: 10)
        if let a = hqArr?.tex { enc.setFragmentTexture(a, index: 11) }
    }
    // a draw's texture class (phosphor.js: mat._hq, from hq.js classify, kept on the material), and whether it is water
    private func hqDraw(_ enc: MTLRenderCommandEncoder, _ m: JS, _ mat: JS, _ geo: JS, terrain: Bool, water: Bool) {
        guard hqOn else { return }
        let H = JSHost.lastEngine["hq"], inst = m["_inst"].truthy
        var U = hqU
        if mat["_hq"].isUndefinedJS {
            let c = H["classify"]
            mat["_hq"] = c.asObj?.call == nil ? .null : { let r = c.call(m, mat, geo); return r.isNullish ? .null : r }()
        }
        let q = mat["_hq"], L = q.isNullish || terrain || hqArr == nil ? JS.undefined : H["layers"][q["cls"].s]
        if !L.isNullish {
            U.b.w = Float(L["index"].n)
            let size = !q["size"].isNullish ? q["size"].n : !L["size"].isNullish ? L["size"].n : 2
            U.c.x = Float(1 / size)
            U.c.y = Float(!q["k"].isNullish ? q["k"].n : !L["k"].isNullish ? L["k"].n : 0.8)
            let avg = PHMetal.floats(L["avg"]); if avg.count >= 3 { U.avg = SIMD4(avg[0], avg[1], avg[2], 0) }
            U.objScale = inst ? SIMD4(1, 1, 1, 0) : SIMD4(PHMetal.v3(m["scale"], [1, 1, 1]), 0)
        }
        U.c.z = water ? 1 : 0; U.c.w = inst ? 1 : 0
        enc.setFragmentBytes(&U, length: MemoryLayout<HQU>.stride, index: 8)
    }

    private func instBuffer(_ p: [SIMD4<Float>]) -> MTLBuffer? { dev.makeBuffer(bytes: p, length: max(p.count, 1) * 16, options: .storageModeShared) }

    func encode(scene: JS, camera: JS, pass: MTLRenderPassDescriptor, cmd: MTLCommandBuffer, size: CGSize, time: Float) {
        draws = 0; skipped = [:]
        // sky reflections, as phosphor.js turns them on (uReflOn: scene.reflections with a sky or an environment map)
        skyRefl = scene["reflections"].truthy && (!scene["sky"].isNullish || !scene["envMap"].isNullish)
        // LIVE (rmlive.js): the ground, the sea and the sky ray marched; the engine draws the rest on top
        JSLive.install()
        hqFrame()
        var liveOn = hqOn && JSLive.active
        if liveOn && live == nil {
            if !liveTried { liveTried = true; live = liveMake() }
            if live == nil { JSLive.fail("this device could not make LIVE's shaders"); liveOn = false }
        }
        var waters: [JS] = { if case .arr(let ms) = scene["meshes"] { return ms.a.filter { $0["visible"].truthy && PHMetal.isWater($0, $0["material"]) && $0["parts"].isNullish } }; return [] }()
        if liveOn { waters = [] }                           // the marched sea instead
        shadowU = renderShadows(scene, camera, cmd)
        let aspect = Float(size.width / max(size.height, 1))
        let proj = phPerspective(fovY: Float(camera["fov"].n), aspect: aspect, near: Float(camera["near"].n), far: Float(camera["far"].n))
        let view = PHMetal.m4(camera.method("view"))
        if liveOn, let lv = live {
            let ct = pass.colorAttachments[0].texture
            lv.frame(scene: scene, camera: camera, cmd: cmd, width: ct?.width ?? Int(size.width), height: ct?.height ?? Int(size.height), viewProj: proj * view,
                     terCol: terCol,
                     bind: { [unowned self] e in ShadowSlots.off(e, self.dev); self.bindShadows(e); self.hqBind(e) },
                     geo: { [unowned self] v in
                         guard let g = self.gpu(v), let p = g.pos, let c = g.col else { return nil }
                         return (p, c, g.count, g.indexed ? g.idx : nil, g.hasCol)
                     })
            if liveObj == nil && !liveObjTried { liveObjTried = true; liveObj = liveObjMake() }
            liveObj?.collect(scene: scene, camera: camera, now: Date().timeIntervalSinceReferenceDate * 1000)
        }
        // the lens flare (phosphor.js: scene.lensFlare, and with LIVE) and LIVE's bloom
        let vpRect = JSHost.lastEngine.asObj != nil && !JSHost.lastEngine["_vpRect"].isNullish
        let lensFlare = scene["lensFlare"].truthy || liveOn, glintFlare = scene["glintFlare"].truthy
        let glowK: Float = { guard liveOn, let L = JSLive.L else { return 0 }; let v = L["glow"]; return v.isNullish || v.n.isNaN ? 0.35 : Float(v.n) }()
        let dofN: Float = { guard liveOn, let L = JSLive.L else { return 0 }; let v = L["dof"]; return v.isNullish || v.n.isNaN ? 1 : Float(v.n) }()   // LIVE's f-number
        var glows: [PHPost.Glow] = []                   // LIVE's lamps, for the glow picture
        if (lensFlare || glintFlare || glowK > 0 || dofN > 0) && !vpRect && post == nil && !postTried { postTried = true; post = postMake() }
        let fbTex = pass.colorAttachments[0].texture
        let vw = fbTex?.width ?? Int(size.width), vh = fbTex?.height ?? Int(size.height)
        var sunSrc: PHPost.Src?, glintSrc: PHPost.Src?, glintZ: Float?
        if post != nil && !vpRect && (lensFlare || glintFlare) {
            let skyV = scene["sky"], l0: JS = { if case .arr(let ls) = scene["lights"], let f = ls.a.first { return f }; return .undefined }()
            let sd = !skyV.isNullish && !skyV["sunDir"].isNullish ? PHMetal.v3(skyV["sunDir"], [-0.4, -0.35, -0.6])
                : l0.asObj != nil && !l0["dir"].isNullish ? PHMetal.v3(l0["dir"], [-0.4, -0.35, -0.6]) : SIMD3<Float>(-0.4, -0.35, -0.6)
            let pv = proj * view, cam = PHMetal.v3(camera["position"])
            func projSun(_ d: SIMD3<Float>) -> PHPost.Src? {
                let c = pv * SIMD4<Float>(cam - d * 900, 1)
                guard c.w > 0 else { return nil }
                let nx = c.x / c.w, ny = c.y / c.w
                let fade = max(0, 1 - max(0, max(abs(nx), abs(ny)) - 0.85) / 0.45)
                return fade > 0.01 ? PHPost.Src(nx: nx, ny: ny, nz: min(c.z / c.w, 0.99995), fade: fade) : nil
            }
            if lensFlare { sunSrc = projSun(sd) }
            if glintFlare { glintSrc = projSun(SIMD3(sd.x, -sd.y, sd.z)) }
            if glintSrc != nil, scene["glintOcclude"].truthy, case .num(let gy) = scene["glintY"] {
                var md = SIMD3<Float>(-sd.x, sd.y, -sd.z); md = simd_length(md) > 0 ? simd_normalize(md) : md
                let t = md.y < -1e-4 ? (Float(gy) - cam.y) / md.y : -1
                if t > 0.05 { let c = pv * SIMD4<Float>(cam + md * (t * 0.985), 1); if c.w > 0 { glintZ = min(c.z / c.w, 0.99995) } }
            }
        }
        let counters = post?.prepare(pass, want: sunSrc != nil || (glintSrc != nil && glintZ != nil))
        let bloom: Bool = { if case .arr = scene["meshes"] { return (glowK > 0 || dofN > 0) && post != nil && !vpRect }; return false }()
        var enc = passes.begin(pass, cmd, grabs: waters.isEmpty && !bloom ? 0 : 1)
        defer { enc.endEncoding() }
        bindShadows(enc)
        hqBind(enc)
        var F = PHFrameU()
        F.viewProj = proj * view; F.invViewProj = F.viewProj.inverse
        let eye = PHMetal.v3(camera["position"])
        F.camPos = SIMD4(eye, 1)
        let ambient = PHMetal.v3(scene["ambient"], [0.06, 0.07, 0.06])
        F.ambient = SIMD4(ambient, 0)
        // lights: the first directional is the sun, the first point light the fill (phosphor.js: Engine.DEFAULT_LIGHTS without lights)
        var sunDir = simd_normalize(SIMD3<Float>(-0.45, -0.7, -0.5)), sunCol = SIMD3<Float>(0.62, 0.68, 0.62)
        if case .arr(let ls) = scene["lights"], !ls.a.isEmpty {
            sunCol = .zero
            if let d = ls.a.first(where: { $0["type"].s == "dir" }) { sunDir = simd_normalize(PHMetal.v3(d["dir"], [0, -1, 0])); sunCol = PHMetal.v3(d["color"], [1, 1, 1]) }
            if let p = ls.a.first(where: { $0["type"].s == "point" }) {
                F.fillPos = SIMD4(PHMetal.v3(p["pos"]), Float(p["range"].isNullish ? 12 : p["range"].n))
                F.fillColor = SIMD4(PHMetal.v3(p["color"], [1, 1, 1]), 1)
            }
        }
        F.sunDir = SIMD4(sunDir, 0); F.sunColor = SIMD4(sunCol, max(sunCol.x, sunCol.y, sunCol.z, 1e-3))
        let sky = scene["sky"]
        if !sky.isNullish {
            F.horizon = SIMD4(PHMetal.v3(sky["horizon"]), 0); F.zenith = SIMD4(PHMetal.v3(sky["zenith"]), 0); F.ground = SIMD4(PHMetal.v3(sky["ground"]), 0)
            F.skyInfo = SIMD4(Float(sky["sunSize"].isNullish ? 0.015 : sky["sunSize"].n), sky["mode"].s == "toon" ? Float(sky["bands"].isNullish ? 5 : sky["bands"].n) : 0, time, 0)
        }
        let fog = scene["fog"]
        if fog["on"].truthy {
            let fc = fog["color"].isNullish ? (sky["mode"].s == "gradient" ? PHMetal.v3(sky["horizon"]) : .zero) : PHMetal.v3(fog["color"])
            F.fogColor = SIMD4(fc, Float(fog["density"].n))
            // high graphics: distant things fade into the photo's own horizon color, at the game's brightness (hq.js
            // sets fog.color only while the frame draws, which here is later)
            if hqOn { let H = JSHost.lastEngine["hq"], hz = PHMetal.v3(H["sky"]["hz"], [fc.x, fc.y, fc.z]); F.fogColor = SIMD4(hz * hqU.b.z, F.fogColor.w) }
        }
        enc.setFrontFacing(.counterClockwise)
        enc.setCullMode(.none)

        // the sky first, with its own sun (with LIVE: the marched picture and its depth)
        if liveOn, let lv = live {
            lv.draw(enc)
            if let lo = liveObj, lo.any {                    // its trees and grass, against the marched ground
                lv.bindObjects(enc)
                lo.draw(enc, gpu: { [unowned self] v in self.gpu(v) }, texture: { [unowned self] t in self.texture(t) }, blank: blank)
            }
        } else if !sky.isNullish {
            var S = F
            S.sunDir = SIMD4(simd_normalize(PHMetal.v3(sky["sunDir"], [0, -1, 0])), 0)
            S.sunColor = SIMD4(PHMetal.v3(sky["sunColor"], [1, 1, 1]), 1)
            if hqOn { S.skyInfo.x = min(S.skyInfo.x, 0.012) }       // phosphor.js: the game's sun on the photo, at most 0.012
            enc.setRenderPipelineState(skyPipe); enc.setDepthStencilState(depthOff)
            enc.setFragmentBytes(&S, length: MemoryLayout<PHFrameU>.stride, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        enc.setVertexBytes(&F, length: MemoryLayout<PHFrameU>.stride, index: 1)
        enc.setFragmentBytes(&F, length: MemoryLayout<PHFrameU>.stride, index: 1)
        enc.setFragmentSamplerState(sampler, index: 0)
        // everything after the sky culls back faces, as phosphor.js (CULL_FACE, BACK, counterclockwise front)
        enc.setCullMode(.back)

        guard case .arr(let meshes) = scene["meshes"] else { return }
        let waterIDs = Set(waters.compactMap { $0.asObj.map(ObjectIdentifier.init) })
        let lodBias = Float(JSHost.lastEngine["lodBias"].isNullish ? 1 : JSHost.lastEngine["lodBias"].n)   // phosphor.js this.lodBias
        for m in meshes.a {
            guard m["visible"].truthy else { skip("hidden"); continue }
            if let o = m.asObj, waterIDs.contains(ObjectIdentifier(o)) { continue }      // drawn last
            let mat = m["material"]
            if liveOn && (mat["shading"].s == "terrain" || PHMetal.isWater(m, mat)) { continue }   // LIVE marched them
            if liveOn, let lo = liveObj, lo.hides(m) { continue }                                  // LIVE drew its own
            // auto LOD, as phosphor.js: the simplified geometry past each level's distance
            var geoV = m["geo"]
            if case .arr(let lods) = m["lods"] {
                let p = PHMetal.v3(m["position"]), s = PHMetal.v3(m["scale"], [1, 1, 1])
                let d = simd_distance(eye, p), k = max(s.x, s.y, s.z) * lodBias
                for l in lods.a where d >= Float(l["dist"].n) * k { geoV = l["geo"] }
            }
            if m["_inst"].truthy {
                guard let g = gpu(geoV), g.instN > 0, let inst = g.inst else { skip("instanced, no geometry or instances"); continue }
                var U = PHFloU()
                U.mat = SIMD4(Float(mat["specular"].n.isNaN ? 0.15 : mat["specular"].n), Float(mat["shininess"].n.isNaN ? 16 : mat["shininess"].n), 0, 0)
                let fade = PHMetal.floats(mat["instFade"]); if fade.count >= 4 { U.fade = SIMD4(fade[0], fade[1], fade[2], fade[3]) }
                enc.setRenderPipelineState(floraPipe); enc.setDepthStencilState(depthOn)
                enc.setVertexBuffer(g.pos, offset: 0, index: 10); enc.setVertexBuffer(g.nor, offset: 0, index: 11); enc.setVertexBuffer(g.col, offset: 0, index: 13)
                enc.setVertexBuffer(inst, offset: 0, index: 3)
                enc.setVertexBytes(&U, length: MemoryLayout<PHFloU>.stride, index: 2); enc.setFragmentBytes(&U, length: MemoryLayout<PHFloU>.stride, index: 2)
                hqDraw(enc, m, mat, geoV, terrain: false, water: false)
                draw(enc, g, instances: g.instN)
                continue
            }
            if mat["shading"].s == "terrain", terCol == nil { skip("terrain, no textures") }
            if mat["shading"].s == "terrain", let tc = terCol {
                guard let g = gpu(geoV) else { skip("terrain, no geometry"); continue }
                var T = PHTerU()
                T.place = SIMD4(PHMetal.v3(m["position"]), 0)
                let off = PHMetal.floats(mat["terOff"]); if off.count >= 2 { T.off = SIMD4(off[0], off[1], 0, 0) }
                T.levels = PHMetal.v4(mat["terLevels"], T.levels); T.tile = PHMetal.v4(mat["terTile"], T.tile)
                enc.setRenderPipelineState(terrainPipe); enc.setDepthStencilState(depthOn)
                enc.setVertexBuffer(g.pos, offset: 0, index: 10); enc.setVertexBuffer(g.nor, offset: 0, index: 11)
                enc.setVertexBuffer(g.uv, offset: 0, index: 12); enc.setVertexBuffer(g.col, offset: 0, index: 13)
                enc.setVertexBytes(&T, length: MemoryLayout<PHTerU>.stride, index: 2); enc.setFragmentBytes(&T, length: MemoryLayout<PHTerU>.stride, index: 2)
                enc.setFragmentTexture(tc, index: 0); enc.setFragmentTexture(terNor, index: 1); enc.setFragmentTexture(terRough, index: 2)
                hqDraw(enc, m, mat, geoV, terrain: true, water: false)
                draw(enc, g, instances: 1)
                continue
            }
            let model = PHMetal.m4(m["matrix"])
            let tiled = PHMetal.tiles(m, eye: eye), tileBuf = tiled.flatMap(instBuffer)
            let parts: [JS] = { if case .arr(let p) = m["parts"] { return p.a }; return [.null] }()
            for part in parts {
                let pm = part.isNullish ? mat : part["material"]
                guard let g = gpu(part.isNullish ? geoV : part["geo"]) else { skip("mesh, no geometry (\(PHMetal.describe(part.isNullish ? geoV : part["geo"])))"); continue }
                var D = PHDrawU()
                D.model = model; D.normalM = model.inverse.transpose
                let opacity = pm["opacity"].isNullish ? Float(1) : Float(pm["opacity"].n)
                D.color = SIMD4(PHMetal.v3(pm["color"], [0.8, 0.8, 0.8]), opacity)
                let es = pm["emissiveStrength"].isNullish ? Float(1) : Float(pm["emissiveStrength"].n)
                D.emissive = SIMD4(PHMetal.v3(pm["emissive"]) * es, 0)
                let unlit = pm["unlit"].truthy || pm["shading"].s == "unlit", toon = pm["shading"].s == "toon"
                let water = (pm["waveAmp"].n > 0 || pm["refract2"].n > 0) && opacity < 1
                // rmlive.js glowOf: an unlit surface glows its color, an emissive one its emission, times 3 to bloom
                // (not a vehicle's baked-in inside, not a sky dome)
                if bloom && liveOn && tileBuf == nil && opacity != 0 && !m["_inst"].truthy && !water && pm["shading"].s != "terrain" {
                    let gj = part.isNullish ? geoV : part["geo"]
                    let baked = unlit && m["_M"].truthy && pm["map"].isNullish && !(opacity < 0.95) && !g.oneBright
                    var c: SIMD3<Float>?
                    if baked || gj["nor"].isNullish || gj["mode"].s == "LINES" || !gj["inst"].isNullish {}
                    else if unlit { c = PHMetal.v3(pm["color"], [1, 1, 1]) * 3 }
                    else if max(D.emissive.x, D.emissive.y, D.emissive.z) > 0.02 { c = SIMD3(D.emissive.x, D.emissive.y, D.emissive.z) * 3 }
                    let sc = max(simd_length(model.columns.0), simd_length(model.columns.1), simd_length(model.columns.2))
                    if let c, g.rad * sc < 1500 { glows.append(PHPost.Glow(M: model, c: c * (hqOn ? hqU.a.y : 1), g: g)) }
                }
                D.mat = SIMD4(Float(pm["specular"].isNullish ? 0.5 : pm["specular"].n), Float(pm["shininess"].isNullish ? 32 : pm["shininess"].n),
                              Float(pm["metallic"].isNullish ? 0 : pm["metallic"].n), unlit ? 1 : toon ? 2 : water ? 3 : 0)
                D.wave = SIMD4(Float(pm["waveAmp"].isNullish ? 0 : pm["waveAmp"].n), 0, 0, 0)
                let uvs = PHMetal.floats(pm["uvScale"]); if uvs.count >= 2 { D.uvs = SIMD4(uvs[0], uvs[1], uvs[0], uvs[1]) }
                // the material's picture (phosphor.js uMap): a canvas the game drew, as a texture while the canvas stays the same
                let mapTex = pm["map"].isNullish ? nil : texture(pm["map"])
                if let mapTex {
                    D.maps.x = 1; enc.setFragmentTexture(mapTex, index: 0)
                    let ma = pm["mapAlpha"]; D.extra.y = ma.isNullish || !ma.truthy ? 0 : ma.s == "premul" ? 2 : 1
                    D.extra.z = pm["mapGlow"].isNullish ? 0 : Float(pm["mapGlow"].n)
                }
                let blend = opacity < 1
                enc.setRenderPipelineState(blend ? meshBlendPipe : meshPipe); enc.setDepthStencilState(blend ? depthRead : depthOn)
                enc.setVertexBuffer(g.pos, offset: 0, index: 10); enc.setVertexBuffer(g.nor, offset: 0, index: 11); enc.setVertexBuffer(g.uv, offset: 0, index: 12); enc.setVertexBuffer(g.col, offset: 0, index: 13)
                enc.setVertexBuffer(tileBuf ?? zero, offset: 0, index: 3)
                enc.setVertexBytes(&D, length: MemoryLayout<PHDrawU>.stride, index: 2); enc.setFragmentBytes(&D, length: MemoryLayout<PHDrawU>.stride, index: 2)
                hqDraw(enc, m, pm, part.isNullish ? geoV : part["geo"], terrain: false, water: PHMetal.isWater(m, pm))
                draw(enc, g, instances: tiled?.count ?? 1)
            }
        }
        if !waters.isEmpty { enc = drawWater(waters, enc, cmd, pass, &F, eye: eye, size: size) }
        if let po = post, sunSrc != nil || glintSrc != nil {
            let skyV = scene["sky"], tint = !skyV.isNullish && !skyV["sunColor"].isNullish ? PHMetal.v3(skyV["sunColor"], [1, 0.95, 0.8]) : SIMD3<Float>(1, 0.95, 0.8)
            po.flare(enc, cmd, counters: counters, sun: sunSrc, glint: glintSrc, glintZ: glintZ, glintOcclude: scene["glintOcclude"].truthy,
                     lensFlare: lensFlare, tint: tint, width: vw, height: vh)
        }
        if bloom, let po = post {
            let lens = PHPost.Lens(fn: dofN, near: Float(camera["near"].n), far: Float(camera["far"].n), fov: Float(camera["fov"].n))
            let depthT = pass.depthAttachment.texture, vpM = F.viewProj
            enc = passes.split(enc, cmd, last: true, between: { c in
                if let g = self.passes.grab { po.bloomLevels(c, src: g, depth: depthT, viewProj: vpM, glows: glows, lens: lens) }
            })
            if let g = passes.grab { po.bloomComposite(enc, src: g, k: glowK) }
        }
    }
    static func describe(_ geo: JS) -> String {
        guard case .obj(let o) = geo else { return "geo is \(geo.typeOf)" }
        let p = o["pos"]
        switch p { case .nums(let a): return "pos nums \(a.a.count)"; case .arr(let a): return "pos array \(a.a.count)"; default: return "pos \(p.typeOf)" }
    }
    // the water, over a copy of the frame so far (refraction): creator.html's water object fields as material fields
    private func drawWater(_ waters: [JS], _ encIn: MTLRenderCommandEncoder, _ cmd: MTLCommandBuffer, _ pass: MTLRenderPassDescriptor,
                           _ F: inout PHFrameU, eye: SIMD3<Float>, size: CGSize) -> MTLRenderCommandEncoder {
        let enc = passes.split(encIn, cmd, last: true)
        bindShadows(enc); hqBind(enc)
        enc.setVertexBytes(&F, length: MemoryLayout<PHFrameU>.stride, index: 1)
        enc.setFragmentBytes(&F, length: MemoryLayout<PHFrameU>.stride, index: 1)
        enc.setFrontFacing(.counterClockwise); enc.setCullMode(.back)   // as phosphor.js: a water box shows its top, not its floor
        enc.setFragmentSamplerState(sampler, index: 0)
        let vp = pass.colorAttachments[0].texture.map { SIMD2<Float>(Float($0.width), Float($0.height)) } ?? SIMD2(Float(size.width), Float(size.height))
        for m in waters {
            let mat = m["material"]
            guard let g = gpu(m["geo"]) else { skip("water, no geometry"); continue }
            func num(_ k: String, _ d: Float) -> Float { mat[k].isNullish ? d : Float(mat[k].n) }
            let tint = PHMetal.floats(mat["waveTintColor"]), cloudC = PHMetal.floats(mat["cloudColor"])
            var U = WaterU(color: PHMetal.v3(mat["color"], [0.08, 0.32, 0.55]), alpha: num("opacity", 1), waveAmp: num("waveAmp", 0),
                           peak: num("waveTint", 0), refract: num("refract2", 0), cloud: num("cloud", 0),
                           cloudColor: cloudC.count >= 3 ? SIMD3(cloudC[0], cloudC[1], cloudC[2]) : nil,
                           tint: tint.count >= 3 ? SIMD3(tint[0], tint[1], tint[2]) : nil, reflect: num("reflect", 1))
            U.refl.w = num("specular", 1.4); U.misc.x = num("shininess", 120); U.refl.x = skyRefl ? 1 : 0; U.misc.w = PHMetal.debugWater
            U.misc.y = vp.x; U.misc.z = vp.y
            // the depth map as phosphor.js gives it (uWDepthO: its corner x, z, 1 / span, on)
            let dm = mat["depthMap"], dtex = dm.isNullish ? nil : depthMap(dm["tex"])
            if dtex != nil { U.depthO = SIMD4(Float(dm["x0"].n), Float(dm["z0"].n), Float(1 / dm["span"].n), 1) }
            var D = PHDrawU()
            D.model = PHMetal.m4(m["matrix"]); D.normalM = D.model.inverse.transpose
            let tiled = PHMetal.tiles(m, eye: eye) ?? [.zero]
            guard let ib = instBuffer(tiled) else { continue }
            enc.setRenderPipelineState(waterPipe); enc.setDepthStencilState(depthRead)
            enc.setVertexBuffer(g.pos, offset: 0, index: 10); enc.setVertexBuffer(g.nor, offset: 0, index: 11); enc.setVertexBuffer(g.uv, offset: 0, index: 12); enc.setVertexBuffer(g.col, offset: 0, index: 13)
            enc.setVertexBuffer(ib, offset: 0, index: 3)
            enc.setVertexBytes(&D, length: MemoryLayout<PHDrawU>.stride, index: 2)
            enc.setVertexBytes(&U, length: MemoryLayout<WaterU>.stride, index: 4); enc.setFragmentBytes(&U, length: MemoryLayout<WaterU>.stride, index: 4)
            enc.setFragmentTexture(passes.grab, index: 4); enc.setFragmentTexture(dtex ?? blank, index: 5); enc.setFragmentTexture(blank, index: 6)
            hqDraw(enc, m, mat, m["geo"], terrain: false, water: true)
            draw(enc, g, instances: tiled.count)
        }
        return enc
    }
    private func bindShadows(_ enc: MTLRenderCommandEncoder) {
        guard shadowU.info.x > 0.5, shTex.count == 2 else { return }      // else the passes' own: off
        enc.setFragmentBytes(&shadowU, length: MemoryLayout<ShadowU>.stride, index: 7)
        enc.setFragmentTexture(shTex[0], index: 8); enc.setFragmentTexture(shTex[1], index: 9)
    }

    // ---- the sun's shadow maps, as phosphor.js _renderShadowMap / _renderShadowCascade, its math step for step
    // (column-major Float32 matrices, GL's clip space); Metal's depth range is 0..1, so the passes draw through
    // a z remap, and the maps hold what GL's would.
    private typealias M16 = [Float]
    private static func mul(_ a: M16, _ b: M16) -> M16 {
        var o = M16(repeating: 0, count: 16)
        for c in 0..<4 { for r in 0..<4 {
            let s = Double(a[r]) * Double(b[c * 4]) + Double(a[4 + r]) * Double(b[c * 4 + 1]) + Double(a[8 + r]) * Double(b[c * 4 + 2]) + Double(a[12 + r]) * Double(b[c * 4 + 3])
            o[c * 4 + r] = Float(s)
        } }
        return o
    }
    private static func lookAt(_ eye: SIMD3<Double>, _ at: SIMD3<Double>, _ up: SIMD3<Double>) -> M16 {
        func norm(_ a: SIMD3<Double>) -> SIMD3<Double> { let l = (a * a).sum().squareRoot(); return l == 0 ? a : a / l }
        let z = norm(eye - at), x = norm(simd_cross(up, z)), y = simd_cross(z, x)
        return [x.x, y.x, z.x, 0, x.y, y.y, z.y, 0, x.z, y.z, z.z, 0, -simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1].map { Float($0) }
    }
    private static func ortho(_ l: Double, _ r: Double, _ b: Double, _ t: Double, _ n: Double, _ f: Double) -> M16 {
        var o = M16(repeating: 0, count: 16)
        o[0] = Float(2 / (r - l)); o[5] = Float(2 / (t - b)); o[10] = Float(-2 / (f - n)); o[15] = 1
        o[12] = Float(-(r + l) / (r - l)); o[13] = Float(-(t + b) / (t - b)); o[14] = Float(-(f + n) / (f - n))
        return o
    }
    private static func simdM(_ m: M16) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(m[0], m[1], m[2], m[3]), SIMD4(m[4], m[5], m[6], m[7]), SIMD4(m[8], m[9], m[10], m[11]), SIMD4(m[12], m[13], m[14], m[15])))
    }
    private static func d3(_ v: JS) -> SIMD3<Double>? { let f = floats(v); return f.count >= 3 ? SIMD3(Double(f[0]), Double(f[1]), Double(f[2])) : nil }
    private func radius(_ geoV: JS) -> Double {                    // phosphor.js geoRadius
        guard let o = geoV.asObj else { return 0 }
        if let c = geoRad[ObjectIdentifier(o)], c.o === o { return c.r }
        let p = PHMetal.floats(o["pos"]); var r2 = 0.0
        var i = 0; while i + 2 < p.count { r2 = max(r2, Double(p[i] * p[i] + p[i + 1] * p[i + 1] + p[i + 2] * p[i + 2])); i += 3 }
        radN += 1; if radN % 64 == 0 { geoRad = geoRad.filter { $0.value.o != nil } }
        geoRad[ObjectIdentifier(o)] = Rad(o, r2.squareRoot())
        return r2.squareRoot()
    }

    private func renderShadows(_ scene: JS, _ camera: JS, _ cmd: MTLCommandBuffer) -> ShadowU {
        var U = ShadowU()
        let engine = JSHost.lastEngine
        guard !jsStrictEq(engine["shadows"], false), let shPipe, let shInstPipe else { return U }
        // the sun: the first directional light (Engine.DEFAULT_LIGHTS when the scene has none)
        var dir = simd_normalize(SIMD3<Double>(-0.45, -0.7, -0.5))
        if case .arr(let ls) = scene["lights"], !ls.a.isEmpty {
            guard let d = ls.a.first(where: { $0["type"].s == "dir" }), let v = PHMetal.d3(d["dir"]) else { return U }
            dir = v
        }
        let S = min(engine["shadowMapSize"].isNullish ? 4096 : jsInt(engine["shadowMapSize"].n), 16384)
        if shTex.count != 2 || shTex[0].width != S {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: S, height: S, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
            shTex = [dev.makeTexture(descriptor: d)!, dev.makeTexture(descriptor: d)!]
        }
        let lodBias = engine["lodBias"].isNullish ? 1 : engine["lodBias"].n
        let R = (engine["shadowRange"].isNullish ? 60 : engine["shadowRange"].n) * lodBias
        guard let pos = PHMetal.d3(camera["position"]) else { return U }
        let target = PHMetal.d3(camera["target"]) ?? pos
        guard case .arr(let meshes) = scene["meshes"] else { return U }
        func cascade(_ R: Double, _ focus: SIMD3<Double>, _ tex: MTLTexture) -> M16 {
            let up: SIMD3<Double> = abs(dir.y) > 0.95 ? [1, 0, 0] : [0, 1, 0]
            let view = PHMetal.lookAt(focus - dir * (R * 1.6), focus, up)
            var vp = PHMetal.mul(PHMetal.ortho(-R, R, -R, R, 0.05, R * 3.6), view)
            let Sd = Double(S)                                            // texel-snap the window, so edges don't shimmer
            let ox = fmod(Double(vp[12]) * Sd / 2, 1), oy = fmod(Double(vp[13]) * Sd / 2, 1)
            vp = PHMetal.mul([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, Float(-ox * 2 / Sd), Float(-oy * 2 / Sd), 0, 1], vp)
            let p = MTLRenderPassDescriptor()
            p.depthAttachment.texture = tex; p.depthAttachment.loadAction = .clear; p.depthAttachment.clearDepth = 1; p.depthAttachment.storeAction = .store
            guard let enc = cmd.makeRenderCommandEncoder(descriptor: p) else { return vp }
            enc.setDepthStencilState(depthOn)
            enc.setFrontFacing(.counterClockwise); enc.setCullMode(.back)
            enc.setDepthBias(6, slopeScale: 2, clamp: 0)                  // gl.polygonOffset(2, 6)
            var SD = (vp: PHMetal.simdM(PHMetal.mul([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0.5, 0, 0, 0, 0.5, 1], vp)), model: matrix_identity_float4x4)
            func put(_ g: GeoGPU, _ inst: MTLBuffer, _ n: Int) {
                guard g.count > 0, n > 0 else { return }
                enc.setVertexBuffer(g.pos, offset: 0, index: 10); enc.setVertexBuffer(inst, offset: 0, index: 3)
                enc.setVertexBytes(&SD, length: MemoryLayout<simd_float4x4>.stride * 2, index: 2)
                if g.indexed, let ib = g.idx { enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0, instanceCount: n) }
                else { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: g.count, instanceCount: n) }
            }
            var instCast: [JS] = []
            enc.setRenderPipelineState(shPipe)
            for m in meshes.a {
                guard m["visible"].truthy, !jsStrictEq(m["castShadow"], false) else { continue }
                if m["_inst"].truthy { instCast.append(m); continue }
                let parts: [JS] = { if case .arr(let p) = m["parts"] { return p.a.map { $0["geo"] } }; return [m["geo"]] }()
                guard let g0 = parts.first, g0["mode"].s != "LINES" else { continue }
                var offs: [SIMD4<Float>] = [.zero]
                let t = m["tiling"], mp = PHMetal.d3(m["position"]) ?? .zero
                if !t.isNullish, t["stepX"].n > 0.001, t["stepZ"].n > 0.001 {
                    let sx = t["stepX"].n, sz = t["stepZ"].n, ext = min(t["extent"].truthy ? t["extent"].n : 140, R)
                    let cols = min(2 * Int((ext / sx).rounded(.up)) + 1, 63), rows = min(2 * Int((ext / sz).rounded(.up)) + 1, 63)
                    let ci = ((focus.x - mp.x) / sx + 0.5).rounded(.down) - Double(cols - 1) / 2   // Math.round
                    let ri = ((focus.z - mp.z) / sz + 0.5).rounded(.down) - Double(rows - 1) / 2
                    let ox = Float(ci * sx), oz = Float(ri * sz)
                    var skips: [SIMD2<Float>] = []
                    if case .arr(let sk) = t["skips"] { skips = sk.a.prefix(8).map { SIMD2(Float($0[0.0].n), Float($0[1.0].n)) } }
                    offs = []
                    for k in 0..<(cols * rows) {
                        let o = SIMD2(ox + Float(k % cols) * Float(sx), oz + Float(k / cols) * Float(sz))
                        if skips.contains(where: { abs(o.x - $0.x) < max(Float(sx), 0.01) * 0.45 && abs(o.y - $0.y) < max(Float(sz), 0.01) * 0.45 }) { continue }
                        offs.append(SIMD4(o.x, 0, o.y, 0))
                    }
                } else {                                                  // only what is in range casts
                    let s = PHMetal.d3(m["scale"]) ?? [1, 1, 1]
                    if simd_length(focus - mp) - radius(g0) * max(s.x, s.y, s.z) > R { continue }
                }
                guard let ib = offs.count == 1 && offs[0] == .zero ? zero : instBuffer(offs) else { continue }
                SD.model = PHMetal.m4(m["matrix"])
                for gv in parts { if let g = gpu(gv) { put(g, ib, offs.count) } }
            }
            if !instCast.isEmpty {
                enc.setRenderPipelineState(shInstPipe)
                for m in instCast {
                    guard let g = gpu(m["geo"]), g.instN > 0, let inst = g.inst else { continue }
                    SD.model = PHMetal.m4(m["matrix"])
                    put(g, inst, g.instN)
                }
            }
            enc.endEncoding()
            return PHMetal.mul([0.5, 0, 0, 0, 0, 0.5, 0, 0, 0, 0, 0.5, 0, 0.5, 0.5, 0.5, 1], vp)   // NDC -> [0, 1], as GL samples
        }
        U.mat = PHMetal.simdM(cascade(R, target, shTex[0])); U.info.z = Float(2 * R / Double(S))
        let near = max(6, min(R * 0.15, 24))
        U.mat2 = PHMetal.simdM(cascade(near, pos, shTex[1])); U.info.w = Float(2 * near / Double(S))
        U.info.x = 1; U.info.y = engine["dbg"]["nonear"].truthy ? 0 : 1
        return U
    }

    private func draw(_ enc: MTLRenderCommandEncoder, _ g: GeoGPU, instances: Int) {
        guard g.count > 0 else { return }
        draws += 1
        if g.indexed, let ib = g.idx { enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0, instanceCount: instances) }
        else { enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: g.count, instanceCount: instances) }
    }

    // ------------------------------------------------------------------ the materials' pictures (engine.texture: a canvas, kept as _src)
    // One Metal texture per texture object, made again when its canvas changes (JSCanvas counts each canvas's
    // drawing: a cockpit screen redrawn, ubTexSet's new livery). As phosphor.js: flipped (UNPACK_FLIP_Y) unless the
    // texture says flipY false, sRGB for color maps (srgb: true), mipmapped and repeating; straight (not premultiplied)
    // alpha, as WebGL uploads a canvas. A texture redrawn after it was made is kept without mipmaps: no stall per frame.
    private final class TexEntry { weak var o: JSObject?; var tex: MTLTexture; var key: (ObjectIdentifier, Int); var updates = 0
        init(_ o: JSObject, _ t: MTLTexture, _ k: (ObjectIdentifier, Int)) { self.o = o; tex = t; key = k } }
    private var texs: [ObjectIdentifier: TexEntry] = [:], texMade = 0
    private lazy var texQueue: MTLCommandQueue? = dev.makeCommandQueue()
    private func texture(_ t: JS) -> MTLTexture? {
        guard let o = t.asObj else { return nil }
        let src = o["_src"]
        guard let key = JSCanvas.sourceKey(src) else { return nil }
        let id = ObjectIdentifier(o)
        if let e = texs[id], e.o === o, e.key == key { return e.tex }
        guard let img = JSCanvas.cgImage(src) else { return nil }
        let w = img.width, h = img.height
        guard w > 0, h > 0, w <= 16384, h <= 16384 else { return nil }
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let flip = !jsStrictEq(o["_flipY"], false)
        let ok = px.withUnsafeMutableBytes { b -> Bool in
            guard let ctx = CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            if flip { ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1) }   // GL's v = 0 is the picture's bottom row
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] != 255 && px[i + 3] != 0 {   // straight alpha
            let a = Float(px[i + 3]) / 255
            for c in 0..<3 { px[i + c] = UInt8(min(255, (Float(px[i + c]) / a).rounded())) }
        }
        let old = texs[id], again = old != nil && old!.o === o
        let mips = !again
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: o["_srgb"].truthy ? .rgba8Unorm_srgb : .rgba8Unorm, width: w, height: h, mipmapped: mips)
        d.usage = .shaderRead
        let reuse = again && !mips && old!.tex.width == w && old!.tex.height == h && old!.tex.mipmapLevelCount == 1 && old!.tex.pixelFormat == d.pixelFormat
        guard let tex = reuse ? old!.tex : dev.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: px, bytesPerRow: w * 4)
        if mips, let cmd = texQueue?.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex); blit.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
        }
        let e = TexEntry(o, tex, key); e.updates = (again ? old!.updates : 0) + (again ? 1 : 0)
        texs[id] = e
        texMade += 1; if texMade % 32 == 0 { texs = texs.filter { $0.value.o != nil } }   // the textures of objects gone: freed
        return tex
    }

    // ------------------------------------------------------------------ the terrain's texture layers (as IslanderRenderer loads them)
    private func loadTerrainTextures(_ dir: URL) {
        let layers = ["grass", "rock", "snow", "dirt"]
        func array(_ kind: String, _ size: Int, _ fmt: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DArray; d.pixelFormat = fmt; d.width = size; d.height = size; d.arrayLength = 4
            d.mipmapLevelCount = Int(log2(Double(size))) + 1; d.usage = .shaderRead
            guard let tex = dev.makeTexture(descriptor: d) else { return nil }
            for (i, l) in layers.enumerated() {
                guard let px = PHMetal.decode(dir.appendingPathComponent("\(l)-\(kind).jpg"), size) else { print("PHMetal: no \(l)-\(kind).jpg"); return nil }
                tex.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, slice: i, withBytes: px, bytesPerRow: size * 4, bytesPerImage: size * size * 4)
            }
            return tex
        }
        terCol = array("color", 1024, .rgba8Unorm_srgb); terNor = array("normal", 1024, .rgba8Unorm); terRough = array("rough", 512, .rgba8Unorm)
        if let q = dev.makeCommandQueue(), let cmd = q.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
            for t in [terCol, terNor, terRough].compactMap({ $0 }) { blit.generateMipmaps(for: t) }
            blit.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
        }
    }
    static func decode(_ url: URL, _ size: Int) -> [UInt8]? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        var px = [UInt8](repeating: 0, count: size * size * 4)
        let ok = px.withUnsafeMutableBytes { b -> Bool in
            guard let ctx = CGContext(data: b.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        return ok ? px : nil
    }
}

// Metal clip space (depth 0...1), the projection phosphor.js's M4.perspective makes for GL
func phPerspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let y = 1 / tan(fovY / 2), x = y / aspect, z = far / (near - far)
    return simd_float4x4(columns: ([x, 0, 0, 0], [0, y, 0, 0], [0, 0, z, -1], [0, 0, z * near, 0]))
}
