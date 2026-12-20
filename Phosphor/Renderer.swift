import MetalKit
import simd

// Draws a Phosphor stage with Metal: the sky, then every solid object, then water and see-through
// objects blended on top. Shapes are built once (box, sphere, water plane) and shared; an object is
// one draw with its own transform and material. Infinite ground and water are drawn as instanced tiles
// in a camera-centred lattice, with the web engine's limits (renderDist, 63 x 63 at most).

struct FrameU {
    var viewProj = matrix_identity_float4x4, invViewProj = matrix_identity_float4x4
    var camPos = SIMD4<Float>(), sunDir = SIMD4<Float>(), sunColor = SIMD4<Float>(), ambient = SIMD4<Float>()
    var fillPos = SIMD4<Float>(), fillColor = SIMD4<Float>(), fogColor = SIMD4<Float>()
    var horizon = SIMD4<Float>(), zenith = SIMD4<Float>(), ground = SIMD4<Float>(), skyInfo = SIMD4<Float>()
}
struct DrawU {
    var model = matrix_identity_float4x4, normalM = matrix_identity_float4x4
    var color = SIMD4<Float>(), emissive = SIMD4<Float>(), mat = SIMD4<Float>(), wave = SIMD4<Float>()
    var uvs = SIMD4<Float>(1, 1, 1, 1), maps = SIMD4<Float>(), extra = SIMD4<Float>(1, 0, 0, 0)
}

final class Geo {
    let vb: MTLBuffer, ib: MTLBuffer, count: Int
    init(_ dev: MTLDevice, pos: [Float], nor: [Float], uv: [Float], idx: [UInt32]) {
        var v: [Float] = []; v.reserveCapacity(pos.count / 3 * 8)
        for i in 0..<(pos.count / 3) {
            v += [pos[i * 3], pos[i * 3 + 1], pos[i * 3 + 2], nor[i * 3], nor[i * 3 + 1], nor[i * 3 + 2], uv[i * 2], uv[i * 2 + 1]]
        }
        vb = dev.makeBuffer(bytes: v, length: v.count * 4)!
        ib = dev.makeBuffer(bytes: idx, length: idx.count * 4)!
        count = idx.count
    }

    // phosphor.js boxGeometry: centred, one quad per face, CCW from outside
    static func box(_ dev: MTLDevice, _ s: SIMD3<Float>) -> Geo {
        let x = s.x / 2, y = s.y / 2, z = s.z / 2
        var pos: [Float] = [], nor: [Float] = [], uv: [Float] = [], idx: [UInt32] = []
        func quad(_ n: SIMD3<Float>, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            let o = UInt32(pos.count / 3)
            for p in [a, b, c, d] { pos += [p.x, p.y, p.z]; nor += [n.x, n.y, n.z] }
            uv += [0, 0, 1, 0, 1, 1, 0, 1]; idx += [o, o + 1, o + 2, o, o + 2, o + 3]
        }
        quad([0, 0, 1], [-x, -y, z], [x, -y, z], [x, y, z], [-x, y, z])
        quad([0, 0, -1], [x, -y, -z], [-x, -y, -z], [-x, y, -z], [x, y, -z])
        quad([1, 0, 0], [x, -y, z], [x, -y, -z], [x, y, -z], [x, y, z])
        quad([-1, 0, 0], [-x, -y, -z], [-x, -y, z], [-x, y, z], [-x, y, -z])
        quad([0, 1, 0], [-x, y, z], [x, y, z], [x, y, -z], [-x, y, -z])
        quad([0, -1, 0], [-x, -y, -z], [x, -y, -z], [x, -y, z], [-x, -y, z])
        return Geo(dev, pos: pos, nor: nor, uv: uv, idx: idx)
    }

    // phosphor.js sphereGeometry (radius 0.5, 22 segments, 14 rings for the editor's sphere)
    static func sphere(_ dev: MTLDevice, radius r: Float = 0.5, segments: Int = 22, rings: Int = 14) -> Geo {
        var pos: [Float] = [], nor: [Float] = [], uv: [Float] = [], idx: [UInt32] = []
        for j in 0...rings {
            let v = Float(j) / Float(rings), th = v * .pi
            for i in 0...segments {
                let u = Float(i) / Float(segments), ph = u * 2 * .pi
                let n = SIMD3<Float>(sin(th) * cos(ph), cos(th), sin(th) * sin(ph))
                pos += [n.x * r, n.y * r, n.z * r]; nor += [n.x, n.y, n.z]; uv += [u, 1 - v]
            }
        }
        let w = UInt32(segments + 1)
        for j in 0..<UInt32(rings) { for i in 0..<UInt32(segments) {
            let a = j * w + i, b = a + w
            idx += [a, a + 1, b, b, a + 1, b + 1]
        } }
        return Geo(dev, pos: pos, nor: nor, uv: uv, idx: idx)
    }

    // the water: a double-sided plane at the top of its slab
    static func water(_ dev: MTLDevice) -> Geo {
        let d = SHAPE_DIMS["water"]!, x = d.x / 2, y = d.y / 2, z = d.z / 2
        return Geo(dev, pos: [-x, y, z, x, y, z, x, y, -z, -x, y, -z, -x, y, -z, x, y, -z, x, y, z, -x, y, z],
                   nor: [0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0, 0, -1, 0, 0, -1, 0, 0, -1, 0, 0, -1, 0],
                   uv: [0, 0, 1, 0, 1, 1, 0, 1, 0, 0, 1, 0, 1, 1, 0, 1], idx: [0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7])
    }
}

final class Renderer: NSObject, MTKViewDelegate {
    let dev: MTLDevice
    let materials: MaterialStore
    private let queue: MTLCommandQueue
    private let meshPipe: MTLRenderPipelineState, blendPipe: MTLRenderPipelineState, skyPipe: MTLRenderPipelineState
    private let depthOn: MTLDepthStencilState, depthRead: MTLDepthStencilState, depthOff: MTLDepthStencilState
    private let sampler: MTLSamplerState
    private var geos: [String: Geo] = [:]
    private let one: MTLBuffer                       // a single zero offset, for objects drawn once
    static let tileCap = 65536                       // instance offsets per frame, all tiled objects together
    private var tiles: [MTLBuffer] = []              // rebuilt each frame (triple buffered)
    private var frameNo = 0
    private let inflight = DispatchSemaphore(value: 3)
    private var last = CACurrentMediaTime()
    let started = CACurrentMediaTime()
    var game: Game?

    convenience init?(view: MTKView, token: @escaping () -> String? = { nil }) {
        guard let dev = view.device ?? MTLCreateSystemDefaultDevice(), let lib = dev.makeDefaultLibrary() else { return nil }
        view.device = dev
        view.colorPixelFormat = .bgra8Unorm          // the shaders do their own gamma, as the web engine does
        view.depthStencilPixelFormat = .depth32Float
        view.preferredFramesPerSecond = 120
        view.sampleCount = 4
        self.init(device: dev, library: lib, color: view.colorPixelFormat, depth: view.depthStencilPixelFormat, samples: view.sampleCount, token: token)
    }

    init?(device dev: MTLDevice, library lib: MTLLibrary, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int, token: @escaping () -> String? = { nil }) {
        guard let q = dev.makeCommandQueue() else { return nil }
        self.dev = dev; queue = q
        materials = MaterialStore(device: dev, token: token)

        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float3; vd.attributes[1].offset = 12; vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float2; vd.attributes[2].offset = 24; vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = 32

        func pipe(_ vs: String, _ fs: String, blend: Bool, verts: MTLVertexDescriptor?) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs); d.fragmentFunction = lib.makeFunction(name: fs)
            d.vertexDescriptor = verts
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
        guard let m = pipe("meshVS", "meshFS", blend: false, verts: vd), let b = pipe("meshVS", "meshFS", blend: true, verts: vd),
              let s = pipe("skyVS", "skyFS", blend: false, verts: nil) else { return nil }
        meshPipe = m; blendPipe = b; skyPipe = s

        func depthState(_ write: Bool, _ cmp: MTLCompareFunction) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor(); d.isDepthWriteEnabled = write; d.depthCompareFunction = cmp
            return dev.makeDepthStencilState(descriptor: d)!
        }
        depthOn = depthState(true, .less); depthRead = depthState(false, .less); depthOff = depthState(false, .lessEqual)
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear; sd.magFilter = .linear; sd.mipFilter = .linear
        sd.sAddressMode = .repeat; sd.tAddressMode = .repeat; sd.maxAnisotropy = 8
        sampler = dev.makeSamplerState(descriptor: sd)!
        one = dev.makeBuffer(length: 16)!
        for _ in 0..<3 { tiles.append(dev.makeBuffer(length: 16 * Renderer.tileCap, options: .storageModeShared)!) }
        super.init()
        geos["sphere"] = Geo.sphere(dev); geos["water"] = Geo.water(dev)
        for (k, d) in SHAPE_DIMS where k != "sphere" && k != "water" { geos[k] = Geo.box(dev, d) }
        geos["unit"] = Geo.box(dev, [1, 1, 1])
    }

    private func geo(_ o: Obj) -> Geo { geos[o.shape] ?? geos["unit"]! }   // models show as a box until model loading lands

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), dt = Float(now - last); last = now
        guard let game = game else { return }
        game.tick(dt)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        inflight.wait()
        let cmd = queue.makeCommandBuffer()!
        cmd.addCompletedHandler { [inflight] _ in inflight.signal() }
        encode(game, pass: pass, size: view.drawableSize, cmd: cmd, time: Float(now - started))
        cmd.present(drawable)
        cmd.commit()
    }

    // one frame of the stage into any pass (the screen, or an offscreen texture for checks)
    func encode(_ game: Game, pass: MTLRenderPassDescriptor, size: CGSize, cmd: MTLCommandBuffer, time: Float) {
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        let enc = cmd.makeRenderCommandEncoder(descriptor: pass)!

        let L = game.stage.lighting
        let aspect = Float(size.width / max(size.height, 1))
        let eye = game.eyePos
        let view4 = lookAt(eye, game.lookTarget)
        let proj = perspective(fovY: .pi / 3, aspect: aspect, near: 0.1, far: 4000)
        var F = FrameU()
        F.viewProj = proj * view4
        F.invViewProj = F.viewProj.inverse
        F.camPos = SIMD4(eye, 1)
        F.sunDir = SIMD4(L.sunDir, 0)
        F.sunColor = SIMD4(L.sunColor * L.sunIntensity, L.sunIntensity)
        F.ambient = SIMD4(L.ambient, L.ambient * 1.05, L.ambient, 0)
        F.fillPos = [0, 9, 0, 40]
        F.fillColor = SIMD4(simd_float3(L.sunColor * 0.5 + 0.15) * L.fill, L.fill > 0 ? 1 : 0)
        F.fogColor = SIMD4(L.sky, L.fog > 0.0005 ? L.fog : 0)
        F.horizon = SIMD4(L.sky, 0); F.zenith = SIMD4(L.sky * 0.06, 0); F.ground = SIMD4(L.sky * 0.3, 0)
        F.skyInfo = [L.sunSize, L.toonSky ? L.toonBands : 0, time, 0]

        enc.setRenderPipelineState(skyPipe)
        enc.setDepthStencilState(depthOff)
        enc.setFragmentBytes(&F, length: MemoryLayout<FrameU>.stride, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        enc.setVertexBytes(&F, length: MemoryLayout<FrameU>.stride, index: 1)
        enc.setFragmentBytes(&F, length: MemoryLayout<FrameU>.stride, index: 1)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.setCullMode(.back); enc.setFrontFacing(.counterClockwise)

        let tileBuf = tiles[frameNo % 3]; frameNo += 1
        var tileUsed = 0
        var blended: [Obj] = []
        enc.setRenderPipelineState(meshPipe)
        enc.setDepthStencilState(depthOn)
        for o in game.objects where !o.cutout {
            let alpha = o.shader?.alpha ?? 1
            if o.shape == "water" || alpha < 0.999 { blended.append(o); continue }
            draw(o, enc, tileBuf, &tileUsed, eye)
        }
        if !blended.isEmpty {
            enc.setRenderPipelineState(blendPipe)
            enc.setDepthStencilState(depthRead)
            enc.setCullMode(.none)
            for o in blended.sorted(by: { simd_distance($0.pos, eye) > simd_distance($1.pos, eye) }) { draw(o, enc, tileBuf, &tileUsed, eye) }
        }
        enc.endEncoding()
    }

    private func draw(_ o: Obj, _ enc: MTLRenderCommandEncoder, _ tileBuf: MTLBuffer, _ used: inout Int, _ eye: SIMD3<Float>) {
        let g = geo(o)
        var D = DrawU()
        D.model = o.matrix
        D.normalM = D.model.inverse.transpose
        let s = o.shader
        let m = o.mat.isEmpty ? nil : materials.material(o.mat)
        // the material's own specular and shininess (a zip pack: 0.7 and 90), else the plain default
        var spec: Float = m?.specular ?? 0.8, shin: Float = m?.shininess ?? 55, metal: Float = 0, mode: Float = 0
        if let s = s {
            let r = min(max(s.roughness, 0), 1)
            shin = 4 + (220 - 4) * pow(1 - r, 2); spec = s.specular * (1 - r * 0.85); metal = s.metallic
            mode = s.mode == "unlit" ? 1 : s.mode == "toon" ? 2 : 0
            D.emissive = SIMD4(s.emissive * s.emissiveStrength, 0)
        }
        var alpha = s?.alpha ?? 1
        if o.shape == "water" { spec = 1.4; shin = 120; mode = 3; alpha = o.waterAlpha; D.wave = [o.waveAmp, 0, 0, 0] }
        D.color = SIMD4(o.color, alpha)
        D.mat = [spec, shin, metal, mode]
        if let m = m {
            // applyTile: the object's tile counts scale the material's own UV scale, walls separately
            let ts = o.tileSide ?? o.tile
            D.uvs = [m.uvScale.x * o.tile.x, m.uvScale.y * o.tile.y, m.uvScale.x * ts.x, m.uvScale.y * ts.y]
            D.maps = [m.map != nil ? 1 : 0, m.normalMap != nil ? 1 : 0, m.roughMap != nil ? 1 : 0, m.aoMap != nil ? 1 : 0]
            D.extra.x = m.normalFlipY
            enc.setFragmentTexture(m.map, index: 0); enc.setFragmentTexture(m.normalMap, index: 1)
            enc.setFragmentTexture(m.roughMap, index: 2); enc.setFragmentTexture(m.aoMap, index: 3)
        }
        enc.setVertexBuffer(g.vb, offset: 0, index: 0)
        enc.setVertexBytes(&D, length: MemoryLayout<DrawU>.stride, index: 2)
        enc.setFragmentBytes(&D, length: MemoryLayout<DrawU>.stride, index: 2)

        var count = 1
        if o.infinite || o.shape == "water" {
            // creator.html syncMesh + phosphor.js: one copy per footprint (dims x scale), camera-centred,
            // out to renderDist, at most 63 x 63
            let stepX = max(o.dims.x * abs(o.scale.x), 0.05), stepZ = max(o.dims.z * abs(o.scale.z), 0.05)
            let ext = o.renderDist
            let cols = min(2 * Int((ext / stepX).rounded(.up)) + 1, 63)
            let rows = min(2 * Int((ext / stepZ).rounded(.up)) + 1, 63)
            let ci = Int(((eye.x - o.pos.x) / stepX).rounded()) - (cols - 1) / 2
            let ri = Int(((eye.z - o.pos.z) / stepZ).rounded()) - (rows - 1) / 2
            let want = cols * rows
            if used + want <= Renderer.tileCap {
                let p = tileBuf.contents().bindMemory(to: SIMD4<Float>.self, capacity: Renderer.tileCap)
                var k = used
                for r in 0..<rows { for c in 0..<cols {
                    p[k] = [Float(ci + c) * stepX, 0, Float(ri + r) * stepZ, 0]; k += 1
                } }
                enc.setVertexBuffer(tileBuf, offset: used * 16, index: 3)
                count = want; used += want
            } else { enc.setVertexBuffer(one, offset: 0, index: 3) }
        } else { enc.setVertexBuffer(one, offset: 0, index: 3) }
        enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: g.ib, indexBufferOffset: 0, instanceCount: count)
    }
}
