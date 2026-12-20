import CoreGraphics
import Foundation
import ImageIO
import MetalKit
import simd

// The Islander open world in Metal: the endless island terrain (terrain.js + phosphor.js PH3_TERRAIN),
// the forests and grass (flora.js), the lakes and sea, the sky and Islander's day and night (build.js dayFrame).
// World positions are Doubles; everything drawn is relative to the terrain's origin, in Floats.

struct Lighting0 {           // the Open World stage's own lighting (creator.html ?openworld=1)
    var ambient: Float = 0.22, sunColor: SIMD3<Float> = [1, 0.93, 0.82], sunIntensity: Float = 1.15
    var sky: SIMD3<Float> = [0.42, 0.6, 0.86], fog: Float = 0.00055, sunSize: Float = 0.025
}

// build.js: a day is 24 real minutes; DAYK keys the sun, ambient and sky through it (nil: the stage's own)
enum DayNight {
    static let NIGHT: (SIMD3<Float>, Float, Float, SIMD3<Float>) = ([0.6, 0.7, 1], 0, 0.028, [0.016, 0.022, 0.05])
    static let DAYK: [(Float, (SIMD3<Float>, Float, Float, SIMD3<Float>)?)] = [
        (0, NIGHT), (4.9, NIGHT),
        (5.6, ([1, 0.45, 0.3], 0.04, 0.05, [0.3, 0.19, 0.24])),
        (6.3, ([1, 0.58, 0.34], 0.5, 0.11, [0.86, 0.52, 0.36])),
        (7.6, ([1, 0.86, 0.7], 0.95, 0.18, [0.52, 0.63, 0.84])),
        (9.5, nil), (16, nil),
        (17.3, ([1, 0.8, 0.6], 0.95, 0.18, [0.62, 0.6, 0.74])),
        (18.1, ([1, 0.48, 0.24], 0.5, 0.1, [0.92, 0.45, 0.3])),
        (18.8, ([1, 0.38, 0.2], 0.05, 0.05, [0.3, 0.15, 0.22])),
        (19.6, NIGHT), (24, NIGHT)]
    static let MOON: SIMD3<Float> = [0.62, 0.7, 0.95]
    struct Light { var sunDir: SIMD3<Float>, sunColor: SIMD3<Float>, sunUp: Bool, discDir: SIMD3<Float>, discColor: SIMD3<Float>
        var ambient: SIMD3<Float>, sky: SIMD3<Float>, night: Float }

    static func at(_ h: Float, _ L: Lighting0) -> Light {
        func val(_ q: (Float, (SIMD3<Float>, Float, Float, SIMD3<Float>)?)) -> (SIMD3<Float>, Float, Float, SIMD3<Float>) {
            q.1 ?? (L.sunColor, L.sunIntensity, L.ambient, L.sky)
        }
        var a = DAYK[0], b = DAYK[1]
        for k in 0..<(DAYK.count - 1) where h >= DAYK[k].0 && h <= DAYK[k + 1].0 { a = DAYK[k]; b = DAYK[k + 1]; break }
        let t = (h - a.0) / max(1e-6, b.0 - a.0), A = val(a), B = val(b)
        let moon: Float = h >= 19.2 || h < 4.9 ? 1 : h < 5.6 ? (5.6 - h) / 0.7 : h > 18.5 ? (h - 18.5) / 0.7 : 0
        let col = A.0 + (B.0 - A.0) * t, k = A.1 + (B.1 - A.1) * t, amb = A.2 + (B.2 - A.2) * t, sky = A.3 + (B.3 - A.3) * t
        // the sun: east (+x) at 6, high to the south (-z) at noon, west at 18
        let th = (h - 6) / 12 * .pi, el = Float.pi / 3
        let toSun = SIMD3<Float>(cos(th), sin(th) * sin(el), -sin(th) * cos(el))
        let sunUp = k > moon * 0.14
        var to = sunUp ? toSun : -toSun
        let disc = to
        if to.y < 0.07 { to.y = 0.07 }
        let night = 1 - min(1, amb / 0.12)
        return Light(sunDir: simd_normalize(-to), sunColor: sunUp ? col * k : MOON * (0.14 * moon), sunUp: sunUp,
                     discDir: simd_normalize(-disc), discColor: sunUp ? col : MOON,
                     ambient: [amb * (1 - 0.25 * night), amb * 1.05, amb * (1 + 0.35 * night)], sky: sky, night: night)
    }
}

// What the world is doing: the terrain, the plants, the time of day and the camera.
final class IslanderWorld {
    static let SEED = 20261121, SPAWN: SIMD3<Double> = [-3700, 90, 2500], SPAWN_YAW = -2.94
    let world: TerrainWorld
    let terrain: TerrainManager
    let flora: Flora
    var lighting = Lighting0()
    var hour: Float = 9                     // build.js START
    var eye: SIMD3<Double> = [-3700, 110, 2560]   // world meters
    var target: SIMD3<Double> = [-3700, 95, 2500]
    let water = 0.0, snow = 760.0, treeline = 560.0
    private(set) var drawNodes: [TerrainManager.Node] = []
    lazy var player = IslanderPlayer(pos: IslanderWorld.SPAWN, yaw: IslanderWorld.SPAWN_YAW)

    // play: the player moves, the camera is their eyes
    func play(_ dt: Double) {
        if player.pos == IslanderWorld.SPAWN { player.pos.y = terrain.surfaceAt(player.pos.x, player.pos.z) }
        player.tick(dt, self)
        eye = player.eyePos; target = player.lookTarget
        update(Float(dt))
    }

    init() {
        world = TerrainWorld(seed: IslanderWorld.SEED, islands: (x: -3700, z: 2500))
        terrain = TerrainManager(world: world)
        flora = Flora(world: world, levels: (water, snow, treeline))
    }

    // creator.html opening view: target the spawn, orbit 60 m out, pitched 0.25, behind the spawn yaw
    func orbit(target t: SIMD3<Double>, dist: Double, pitch: Double, yaw: Double) {
        target = t
        eye = t + SIMD3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * dist
    }

    // per frame: what to draw, and the day's clock (a game hour a real minute)
    func update(_ dt: Float, advanceClock: Bool = true) {
        if advanceClock { hour = (hour + dt * 24 / (24 * 60)).truncatingRemainder(dividingBy: 24) }
        drawNodes = terrain.update(eye.x, eye.y, eye.z)
        _ = flora.update(eye.x, eye.z, origin: terrain.origin)
    }

    // the offscreen checks: build everything in view before the frame
    func settle() {
        terrain.sync = true
        for _ in 0..<40 { update(0, advanceClock: false); if terrain.pending == 0 { break } }
        terrain.sync = false
        let deadline = Date().addingTimeInterval(60)
        while Date() < deadline {
            update(0, advanceClock: false)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            if flora.tiles.values.allSatisfy({ $0.state == 2 }) { update(0, advanceClock: false); break }
        }
    }
}

final class IslanderRenderer {
    let dev: MTLDevice
    private let skyPipe: MTLRenderPipelineState, terrainPipe: MTLRenderPipelineState, floraPipe: MTLRenderPipelineState, waterPipe: MTLRenderPipelineState
    private let depthOn: MTLDepthStencilState, depthRead: MTLDepthStencilState, depthOff: MTLDepthStencilState
    private let sampler: MTLSamplerState
    private var terCol: MTLTexture?, terNor: MTLTexture?, terRough: MTLTexture?
    private var models: [[(MTLBuffer, Int)]] = []          // [type][lod]: vertices, count
    private var tuft: (MTLBuffer, Int)?
    private var inst: [[MTLBuffer?]] = Array(repeating: [nil, nil], count: 5), instN: [[Int]] = Array(repeating: [0, 0], count: 5)
    private var grassBuf: MTLBuffer?, grassN = 0
    private var floraVersion = -1
    private let water: Geo
    private let passes: WaterPasses, depthMap: WaterDepth

    final class NodeGPU { let vb: MTLBuffer, ib: MTLBuffer, count: Int
        init(_ vb: MTLBuffer, _ ib: MTLBuffer, _ c: Int) { self.vb = vb; self.ib = ib; count = c } }

    init?(device dev: MTLDevice, library lib: MTLLibrary, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int, textures: URL?) {
        self.dev = dev
        let meshVD = MTLVertexDescriptor()
        meshVD.attributes[0].format = .float3; meshVD.attributes[0].offset = 0
        meshVD.attributes[1].format = .float3; meshVD.attributes[1].offset = 12
        meshVD.attributes[2].format = .float2; meshVD.attributes[2].offset = 24
        meshVD.layouts[0].stride = 32
        let terVD = MTLVertexDescriptor()
        terVD.attributes[0].format = .float3; terVD.attributes[0].offset = 0
        terVD.attributes[1].format = .float3; terVD.attributes[1].offset = 12
        terVD.attributes[2].format = .float2; terVD.attributes[2].offset = 24
        terVD.attributes[3].format = .float4; terVD.attributes[3].offset = 32
        terVD.layouts[0].stride = 48
        let floVD = MTLVertexDescriptor()
        floVD.attributes[0].format = .float3; floVD.attributes[0].offset = 0
        floVD.attributes[1].format = .float3; floVD.attributes[1].offset = 12
        floVD.attributes[3].format = .float4; floVD.attributes[3].offset = 24
        floVD.layouts[0].stride = 40

        func pipe(_ vs: String, _ fs: String, _ vd: MTLVertexDescriptor?, blend: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs); d.fragmentFunction = lib.makeFunction(name: fs)
            d.vertexDescriptor = vd
            d.colorAttachments[0].pixelFormat = color
            d.depthAttachmentPixelFormat = depth
            d.rasterSampleCount = samples
            if blend {
                let c = d.colorAttachments[0]!
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = .sourceAlpha; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            do { return try dev.makeRenderPipelineState(descriptor: d) } catch { print("pipeline \(vs)/\(fs): \(error)"); return nil }
        }
        guard let s = pipe("skyVS", "skyFS", nil), let t = pipe("terrainVS", "terrainFS", terVD), let f = pipe("floraVS", "floraFS", floVD),
              let w = pipe("waterVS", "waterFS", meshVD, blend: true) else { return nil }
        skyPipe = s; terrainPipe = t; floraPipe = f; waterPipe = w
        func depthState(_ write: Bool, _ cmp: MTLCompareFunction) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor(); d.isDepthWriteEnabled = write; d.depthCompareFunction = cmp
            return dev.makeDepthStencilState(descriptor: d)!
        }
        depthOn = depthState(true, .less); depthRead = depthState(false, .less); depthOff = depthState(false, .lessEqual)
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .repeat; sd.tAddressMode = .repeat; sd.maxAnisotropy = 8
        sampler = dev.makeSamplerState(descriptor: sd)!
        water = Geo.water(dev)
        passes = WaterPasses(dev); depthMap = WaterDepth(dev)

        for make in FloraModels.all { models.append([false, true].map { far in IslanderRenderer.upload(dev, make(far)) }) }
        tuft = IslanderRenderer.upload(dev, FloraModels.tuft())
        if let dir = textures { loadTerrainTextures(dir) }
    }

    private static func upload(_ dev: MTLDevice, _ g: LowPoly) -> (MTLBuffer, Int) {
        let n = g.pos.count / 3
        var v: [Float] = []; v.reserveCapacity(n * 10)
        for i in 0..<n {
            v += [g.pos[i * 3], g.pos[i * 3 + 1], g.pos[i * 3 + 2], g.nor[i * 3], g.nor[i * 3 + 1], g.nor[i * 3 + 2],
                  g.col[i * 4], g.col[i * 4 + 1], g.col[i * 4 + 2], g.col[i * 4 + 3]]
        }
        return (dev.makeBuffer(bytes: v, length: max(v.count, 1) * 4)!, n)
    }

    // terrain/{grass,rock,snow,dirt}-{color,normal,rough}.jpg into three texture arrays (layer order 0 grass, 1 rock, 2 snow, 3 dirt)
    private func loadTerrainTextures(_ dir: URL) {
        let layers = ["grass", "rock", "snow", "dirt"]
        func array(_ kind: String, _ size: Int, _ fmt: MTLPixelFormat) -> MTLTexture? {
            let d = MTLTextureDescriptor()
            d.textureType = .type2DArray; d.pixelFormat = fmt; d.width = size; d.height = size; d.arrayLength = 4
            d.mipmapLevelCount = Int(log2(Double(size))) + 1; d.usage = .shaderRead
            guard let tex = dev.makeTexture(descriptor: d) else { return nil }
            for (i, l) in layers.enumerated() {
                guard let px = IslanderRenderer.decode(dir.appendingPathComponent("\(l)-\(kind).jpg"), size) else { return nil }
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

    // a JPEG as RGBA8 at size x size, top row first (the web uploads without a flip, so row 0 is v = 0)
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

    func encode(_ W: IslanderWorld, pass: MTLRenderPassDescriptor, size: CGSize, cmd: MTLCommandBuffer, time: Float) {
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        // the frame is drawn in two pieces: the world, then the water over a copy of it (refraction)
        var enc = passes.begin(pass, cmd, grabs: 1)
        let ox = W.terrain.origin.0, oz = W.terrain.origin.1
        let eye = SIMD3<Float>(Float(W.eye.x - ox), Float(W.eye.y), Float(W.eye.z - oz))
        let tgt = SIMD3<Float>(Float(W.target.x - ox), Float(W.target.y), Float(W.target.z - oz))
        let aspect = Float(size.width / max(size.height, 1))
        let fov = Float.pi / 3
        let viewM = lookAt(eye, tgt), proj = perspective(fovY: fov, aspect: aspect, near: 0.3, far: Float(W.terrain.FAR) + 500)
        let D = DayNight.at(W.hour, W.lighting)
        var F = FrameU()
        F.viewProj = proj * viewM; F.invViewProj = F.viewProj.inverse
        F.camPos = SIMD4(eye, 1)
        F.sunDir = SIMD4(D.sunDir, 0)
        F.sunColor = SIMD4(D.sunColor, 1)
        F.ambient = SIMD4(D.ambient, 0)
        F.fogColor = SIMD4(D.sky, W.lighting.fog)
        F.horizon = SIMD4(D.sky, 0); F.zenith = SIMD4(D.sky * 0.06, 0); F.ground = SIMD4(D.sky * 0.3, 0)
        F.skyInfo = [W.lighting.sunSize, 0, time, 0]

        // the sky: its sun disc follows the sun (or the moon), in its own color
        var Fs = F
        Fs.sunDir = SIMD4(D.discDir, 0); Fs.sunColor = SIMD4(D.discColor, 1)
        enc.setRenderPipelineState(skyPipe)
        enc.setDepthStencilState(depthOff)
        enc.setFragmentBytes(&Fs, length: MemoryLayout<FrameU>.stride, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        enc.setVertexBytes(&F, length: MemoryLayout<FrameU>.stride, index: 1)
        enc.setFragmentBytes(&F, length: MemoryLayout<FrameU>.stride, index: 1)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setFrontFacing(.counterClockwise)

        // the terrain: the patches in view (a cone round the view direction, widened by each patch's size)
        if let tc = terCol, let tn = terNor, let tr = terRough {
            enc.setRenderPipelineState(terrainPipe)
            enc.setDepthStencilState(depthOn)
            enc.setCullMode(.back)
            enc.setFragmentTexture(tc, index: 0); enc.setFragmentTexture(tn, index: 1); enc.setFragmentTexture(tr, index: 2)
            let f = simd_normalize(tgt - eye)
            let halfDiag = atan(tan(fov / 2) * (1 + aspect * aspect).squareRoot())
            let texOff = 8192.0
            let off = SIMD2<Float>(Float(((ox.truncatingRemainder(dividingBy: texOff)) + texOff).truncatingRemainder(dividingBy: texOff)),
                                   Float(((oz.truncatingRemainder(dividingBy: texOff)) + texOff).truncatingRemainder(dividingBy: texOff)))
            for n in W.drawNodes {
                guard let m = n.mesh else { continue }
                let half = Float(n.size / 2), ymid = Float((m.minY + m.maxY) / 2)
                let r = (2 * half * half + pow(Float(m.maxY - m.minY) / 2 + Float(n.size) * 0.01, 2)).squareRoot()
                let v = SIMD3<Float>(Float(n.x0 - ox) + half - eye.x, ymid - eye.y, Float(n.z0 - oz) + half - eye.z)
                let dist = simd_length(v)
                if dist > r && simd_dot(v, f) / dist < cos(min(.pi, halfDiag + asin(min(1, r / dist)))) { continue }
                let g: NodeGPU
                if let have = n.gpu as? NodeGPU { g = have } else {
                    g = NodeGPU(dev.makeBuffer(bytes: m.verts, length: m.verts.count * 4)!, dev.makeBuffer(bytes: m.idx, length: m.idx.count * 4)!, m.idx.count)
                    n.gpu = g
                }
                var T = Ter(place: [Float(n.x0 - ox), 0, Float(n.z0 - oz), 0], off: [off.x, off.y, 0, 0],
                            levels: [Float(W.water), Float(W.snow), Float(W.treeline), 0.42], tile: [4, 8, 8, 4])
                enc.setVertexBuffer(g.vb, offset: 0, index: 0)
                enc.setVertexBytes(&T, length: MemoryLayout<Ter>.stride, index: 2)
                enc.setFragmentBytes(&T, length: MemoryLayout<Ter>.stride, index: 2)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: g.ib, indexBufferOffset: 0)
            }
        }

        // trees and grass: one instanced draw per model and detail level
        if W.flora.version != floraVersion {
            floraVersion = W.flora.version
            for t in 0..<5 { for lod in 0..<2 {
                let a = W.flora.lists[t][lod]
                instN[t][lod] = a.count / 8
                inst[t][lod] = a.isEmpty ? nil : dev.makeBuffer(bytes: a, length: a.count * 4, options: .storageModeShared)
            } }
            let g = W.flora.grassList
            grassN = g.count / 8; grassBuf = g.isEmpty ? nil : dev.makeBuffer(bytes: g, length: g.count * 4, options: .storageModeShared)
        }
        enc.setRenderPipelineState(floraPipe)
        enc.setDepthStencilState(depthOn)
        enc.setCullMode(.back)
        var M = Flo(mat: [0.06, 10, 0, 0], fade: [0, 0, 0, 0])
        enc.setVertexBytes(&M, length: MemoryLayout<Flo>.stride, index: 2); enc.setFragmentBytes(&M, length: MemoryLayout<Flo>.stride, index: 2)
        for t in 0..<5 { for lod in 0..<2 {
            guard let b = inst[t][lod], instN[t][lod] > 0 else { continue }
            enc.setVertexBuffer(models[t][lod].0, offset: 0, index: 0)
            enc.setVertexBuffer(b, offset: 0, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: models[t][lod].1, instanceCount: instN[t][lod])
        } }
        if let gb = grassBuf, grassN > 0, let tf = tuft {
            let R = Float(W.flora.detail.grass)
            var G = Flo(mat: [0.05, 10, 0.9, 0], fade: [Float(W.eye.x - ox), Float(W.eye.z - oz), R * 0.6, R])
            enc.setCullMode(.none)
            enc.setVertexBytes(&G, length: MemoryLayout<Flo>.stride, index: 2); enc.setFragmentBytes(&G, length: MemoryLayout<Flo>.stride, index: 2)
            enc.setVertexBuffer(tf.0, offset: 0, index: 0); enc.setVertexBuffer(gb, offset: 0, index: 3)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: tf.1, instanceCount: grassN)
        }

        // the lakes and the sea: the Open World's water object (creator.html ?openworld=1: color, clarity 0.7, waves
        // 0.12, peaks 0.25, refraction 0.3, reflect 0.6 with no mirror feed), 400 x its 4 m footprint per copy, out to
        // the fog, drawn last over a copy of the frame (phosphor.js MESH_FS's water path, HQ off)
        do {
            depthMap.tick(camX: W.eye.x, camZ: W.eye.z, level: W.water) { W.world.height($0, $1) }
            enc = passes.split(enc, cmd, last: true)
            enc.setVertexBytes(&F, length: MemoryLayout<FrameU>.stride, index: 1)
            enc.setFragmentBytes(&F, length: MemoryLayout<FrameU>.stride, index: 1)
            enc.setFrontFacing(.counterClockwise)
            var Dw = DrawU()
            let s: Float = 400, step = 4 * s, ext = Float(W.terrain.FAR)
            Dw.model = simd_float4x4(diagonal: [s, 1, s, 1]); Dw.model.columns.3 = [0, Float(W.water) - 0.075, 0, 1]
            Dw.normalM = matrix_identity_float4x4
            var U = WaterU(color: [0.06, 0.24, 0.36], alpha: 0.7, waveAmp: 0.12, peak: 0.25, refract: 0.3, reflect: 0.6)
            U.depthO = depthMap.uniform(originX: ox, originZ: oz)
            let vp = pass.colorAttachments[0].texture.map { SIMD2<Float>(Float($0.width), Float($0.height)) } ?? SIMD2(Float(size.width), Float(size.height))
            U.misc.y = vp.x; U.misc.z = vp.y
            let cols = min(2 * Int((ext / step).rounded(.up)) + 1, 63)
            let ci = Int((eye.x / step).rounded()) - (cols - 1) / 2, ri = Int((eye.z / step).rounded()) - (cols - 1) / 2
            var p: [SIMD4<Float>] = []
            for r in 0..<cols { for c in 0..<cols { p.append([Float(ci + c) * step, 0, Float(ri + r) * step, 0]) } }
            let k = p.count
            enc.setRenderPipelineState(waterPipe)
            enc.setDepthStencilState(depthRead)
            enc.setCullMode(.back)
            enc.setVertexBuffer(water.vb, offset: 0, index: 0)
            enc.setVertexBytes(p, length: p.count * 16, index: 3)
            enc.setVertexBytes(&Dw, length: MemoryLayout<DrawU>.stride, index: 2)
            enc.setVertexBytes(&U, length: MemoryLayout<WaterU>.stride, index: 4)
            enc.setFragmentBytes(&U, length: MemoryLayout<WaterU>.stride, index: 4)
            enc.setFragmentTexture(passes.grab, index: 4)
            enc.setFragmentTexture(depthMap.tex, index: 5)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: water.count, indexType: .uint32, indexBuffer: water.ib, indexBufferOffset: 0, instanceCount: k)
        }
        enc.endEncoding()
    }
}

struct Ter { var place: SIMD4<Float>, off: SIMD4<Float>, levels: SIMD4<Float>, tile: SIMD4<Float> }
struct Flo { var mat: SIMD4<Float>, fade: SIMD4<Float> }
