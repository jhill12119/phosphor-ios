import Foundation
import Metal
import simd

// The frame's camera effects after everything is drawn:
// - LIVE's bloom (rmlive.js bloomPass): the light above about white, from the finished screen, blurred at a quarter and
//   a sixteenth of the screen and added back before the tone curve (owLive.glow, 0.35; 0 is off). The lamps' own glow
//   picture and depth of field are not here yet.
// - The lens flare (phosphor.js FLARE_FS): where the sun is in the picture (scene.lensFlare, and always with LIVE) and
//   off the water's sun glint (scene.glintFlare). Five depth-tested probe points round each source say how much of it
//   shows; the GPU answers when the frame is done and the flare eases toward it, as the engine's occlusion queries.
final class PHPost {
    struct Src { var nx: Float, ny: Float, nz: Float, fade: Float }

    private let dev: MTLDevice
    private let bright: MTLRenderPipelineState, down: MTLRenderPipelineState, blur: MTLRenderPipelineState, glow: MTLRenderPipelineState
    private let flareP: MTLRenderPipelineState, probeP: MTLRenderPipelineState
    private let dsOff: MTLDepthStencilState, dsProbe: MTLDepthStencilState
    private var lv: [MTLTexture] = []                    // a1, b1 (a quarter), a2, b2 (a sixteenth)
    private var vis: [MTLBuffer] = [], visI = 0
    private let lock = NSLock()
    private var flareT = 0.0, glintT = 1.0               // what the probes saw last (under lock)
    private var flareVis = 0.0, glintVis = 1.0

    init?(device dev: MTLDevice, library lib: MTLLibrary, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int) {
        self.dev = dev
        func pipe(_ vs: String, _ fs: String, _ c: MTLPixelFormat, main: Bool, add: Bool = false, noColor: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs); d.fragmentFunction = lib.makeFunction(name: fs)
            guard d.vertexFunction != nil, d.fragmentFunction != nil else { print("effects: no shader \(vs)/\(fs)"); return nil }
            d.colorAttachments[0].pixelFormat = c
            if main { d.depthAttachmentPixelFormat = depth; d.rasterSampleCount = samples }
            if add {
                let a = d.colorAttachments[0]!
                a.isBlendingEnabled = true
                a.sourceRGBBlendFactor = .one; a.destinationRGBBlendFactor = .one
                a.sourceAlphaBlendFactor = .zero; a.destinationAlphaBlendFactor = .one
            }
            if noColor { d.colorAttachments[0].writeMask = [] }
            do { return try dev.makeRenderPipelineState(descriptor: d) } catch { print("effects pipeline \(vs)/\(fs): \(error)"); return nil }
        }
        guard let b = pipe("liveFullVS", "liveBrightFS", .rgba16Float, main: false),
              let dn = pipe("liveFullVS", "liveDownFS", .rgba16Float, main: false),
              let bl = pipe("liveFullVS", "liveBlurFS", .rgba16Float, main: false),
              let g = pipe("liveFullVS", "liveGlowFS", color, main: true),
              let f = pipe("liveFullVS", "flareFS", color, main: true, add: true),
              let p = pipe("flareProbeVS", "flareProbeFS", color, main: true, noColor: true) else { return nil }
        bright = b; down = dn; blur = bl; glow = g; flareP = f; probeP = p
        func ds(_ cmp: MTLCompareFunction) -> MTLDepthStencilState? {
            let d = MTLDepthStencilDescriptor(); d.isDepthWriteEnabled = false; d.depthCompareFunction = cmp
            return dev.makeDepthStencilState(descriptor: d)
        }
        guard let o = ds(.always), let q = ds(.lessEqual) else { return nil }
        dsOff = o; dsProbe = q
        for _ in 0..<3 { guard let v = dev.makeBuffer(length: 10 * 8, options: .storageModeShared) else { return nil }; vis.append(v) }
    }

    // ------------------------------------------------------------------ the lens flare
    // Before the frame's pass is made: its counters, when a flare may be drawn
    func prepare(_ pass: MTLRenderPassDescriptor, want: Bool) -> MTLBuffer? {
        guard want else { pass.visibilityResultBuffer = nil; return nil }
        let v = vis[visI]; visI = (visI + 1) % vis.count
        memset(v.contents(), 0, v.length)
        pass.visibilityResultBuffer = v
        return v
    }
    // At the end of the frame's pass: the probes, then the flares
    func flare(_ enc: MTLRenderCommandEncoder, _ cmd: MTLCommandBuffer, counters: MTLBuffer?, sun: Src?, glint: Src?, glintZ: Float?,
               glintOcclude: Bool, lensFlare: Bool, tint t: SIMD3<Float>, width vw: Int, height vh: Int) {
        let aspect = Float(vw) / Float(max(vh, 1))
        if glint != nil && glintOcclude { if glintZ == nil { lock.lock(); glintT = 1; lock.unlock() } }
        else if !glintOcclude { lock.lock(); glintT = 1; lock.unlock(); glintVis = 1 }
        var doF = false, doG = false
        if let c = counters {
            enc.setRenderPipelineState(probeP); enc.setDepthStencilState(dsProbe); enc.setCullMode(.none)
            var A = aspect
            enc.setVertexBytes(&A, length: 4, index: 1)
            let R: Float = 0.045, px = 4 / Float(max(vh, 1)), pts: [SIMD2<Float>] = [[0, 0], [R, 0], [-R, 0], [0, R], [0, -R]]
            func probe(_ s: (Float, Float, Float), _ base: Int) {
                for (i, q) in pts.enumerated() {
                    var P = SIMD4<Float>(s.0 + q.x / aspect, s.1 + q.y, s.2, px)
                    enc.setVertexBytes(&P, length: 16, index: 0)
                    enc.setVisibilityResultMode(.boolean, offset: (base + i) * 8)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
                }
                enc.setVisibilityResultMode(.disabled, offset: 0)
            }
            if let s = sun { probe((s.nx, s.ny, s.nz), 0); doF = true }
            if let g = glint, glintOcclude, let z = glintZ { probe((g.nx, g.ny, z), 5); doG = true }
            if doF || doG {
                cmd.addCompletedHandler { [weak self] _ in
                    guard let self else { return }
                    let p = c.contents().bindMemory(to: UInt64.self, capacity: 10)
                    let f = Double((0..<5).filter { p[$0] != 0 }.count) / 5, g = Double((5..<10).filter { p[$0] != 0 }.count) / 5
                    self.lock.lock()
                    if doF { self.flareT = f }
                    if doG { self.glintT = g }
                    self.lock.unlock()
                }
            }
        }
        lock.lock(); let ft = flareT, gt = glintT; lock.unlock()
        glintVis += ((glint != nil ? gt : 0) - glintVis) * 0.25
        flareVis += ((sun != nil ? ft : 0) - flareVis) * 0.25
        var vp = SIMD2<Float>(Float(vw), Float(vh))
        let tint = t * 0.55 + 0.45                                  // washed toward white: a lens's ghosts are pale
        func draw(_ s: Src, _ fade: Float) {
            var F = (SIMD4<Float>(s.nx * aspect, s.ny, aspect, fade), SIMD4<Float>(tint, Float(vh)))
            enc.setRenderPipelineState(flareP); enc.setDepthStencilState(dsOff); enc.setCullMode(.none)
            enc.setFragmentBytes(&F, length: 32, index: 0)
            enc.setFragmentBytes(&vp, length: 8, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let s = sun, s.fade * Float(flareVis) > 0.01 { draw(s, s.fade * Float(flareVis)) }
        let gv = glintOcclude ? Float(glintVis) : 1
        if let g = glint, g.fade * gv > 0.01 { draw(g, g.fade * 0.85 * gv * (lensFlare ? max(Float(flareVis), 0.35) : 1)) }
    }

    // ------------------------------------------------------------------ the bloom
    // Between the frame's pieces: the bright light of the finished frame (src), blurred, at two sizes
    func bloomLevels(_ cmd: MTLCommandBuffer, src: MTLTexture) {
        let w1 = max(1, src.width >> 2), h1 = max(1, src.height >> 2), w2 = max(1, w1 >> 2), h2 = max(1, h1 >> 2)
        if lv.count != 4 || lv[0].width != w1 || lv[0].height != h1 {
            lv = []
            for (w, h) in [(w1, h1), (w1, h1), (w2, h2), (w2, h2)] {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
                guard let t = dev.makeTexture(descriptor: d) else { lv = []; return }
                lv.append(t)
            }
        }
        let a1 = lv[0], b1 = lv[1], a2 = lv[2], b2 = lv[3]
        func pass(_ dst: MTLTexture, _ p: MTLRenderPipelineState, _ s: MTLTexture, _ arg: SIMD2<Float>?) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = dst; d.colorAttachments[0].loadAction = .dontCare; d.colorAttachments[0].storeAction = .store
            guard let e = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
            e.label = "bloom"
            e.setRenderPipelineState(p)
            e.setFragmentTexture(s, index: 0)
            if var a = arg { e.setFragmentBytes(&a, length: 8, index: 0) }
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        pass(a1, bright, src, nil)
        pass(b1, blur, a1, [1 / Float(w1), 0]); pass(a1, blur, b1, [0, 1 / Float(h1)])
        pass(a2, down, a1, [1 / Float(w2), 1 / Float(h2)])
        pass(b2, blur, a2, [1 / Float(w2), 0]); pass(a2, blur, b2, [0, 1 / Float(h2)])
    }
    // In the frame's last piece: the frame (src, as it was) with its bloom, over itself
    func bloomComposite(_ enc: MTLRenderCommandEncoder, src: MTLTexture, k: Float) {
        guard lv.count == 4 else { return }
        var K = k
        enc.setRenderPipelineState(glow); enc.setDepthStencilState(dsOff); enc.setCullMode(.none)
        enc.setFragmentBytes(&K, length: 4, index: 0)
        enc.setFragmentTexture(src, index: 0); enc.setFragmentTexture(lv[0], index: 1); enc.setFragmentTexture(lv[2], index: 2)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
