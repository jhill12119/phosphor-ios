import Foundation
import Metal
import simd
import QuartzCore

// The frame's camera effects after everything is drawn:
// - LIVE's bloom (rmlive.js bloomPass): the light above about white, from the finished screen, blurred at a quarter and
//   a sixteenth of the screen and added back before the tone curve (owLive.glow, 0.35; 0 is off). Lamps (unlit
//   surfaces) and emissive ones glow as in RENDER: their light times 3 drawn into a quarter-size glow picture, hidden
//   behind what is in front of them by the frame's own depth, added to what blooms.
// - LIVE's depth of field with autofocus: the focus slides (about a quarter second) to the nearest thing at the middle
//   of the view, and what is nearer or farther blurs by a real lens's circle of confusion (a full frame camera at the
//   view's field of view, owLive.dof the f-number: 1.0, 0 is off).
// - The lens flare (phosphor.js FLARE_FS): where the sun is in the picture (scene.lensFlare, and always with LIVE) and
//   off the water's sun glint (scene.glintFlare). Five depth-tested probe points round each source say how much of it
//   shows; the GPU answers when the frame is done and the flare eases toward it, as the engine's occlusion queries.
final class PHPost {
    struct Src { var nx: Float, ny: Float, nz: Float, fade: Float }
    struct Glow { var M: simd_float4x4; var c: SIMD3<Float>; var g: PHMetal.GeoGPU }
    struct Lens { var fn: Float, near: Float, far: Float, fov: Float }

    private let dev: MTLDevice
    private let bright: MTLRenderPipelineState, down: MTLRenderPipelineState, blur: MTLRenderPipelineState, glow: MTLRenderPipelineState
    private let flareP: MTLRenderPipelineState, probeP: MTLRenderPipelineState
    private let dsOff: MTLDepthStencilState, dsProbe: MTLDepthStencilState
    private var lv: [MTLTexture] = []                    // a1, b1 (a quarter), a2, b2 (a sixteenth)
    private var vis: [MTLBuffer] = [], visI = 0
    private let lock = NSLock()
    private var flareT = 0.0, glintT = 1.0               // what the probes saw last (under lock)
    private var flareVis = 0.0, glintVis = 1.0
    private var gobjP: MTLRenderPipelineState?, focusP: MTLRenderPipelineState?, cocP: MTLRenderPipelineState?, dofbP: MTLRenderPipelineState?
    private var gw: MTLTexture?, coc: MTLTexture?, dofT: MTLTexture?, fo: [MTLTexture] = [], fi = 0, foInit = false, ft = 0.0
    private var dofOn = false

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
        // the glow picture and the depth of field (without them, the bloom goes on)
        let gd = MTLRenderPipelineDescriptor()
        gd.vertexFunction = lib.makeFunction(name: "liveGlowObjVS"); gd.fragmentFunction = lib.makeFunction(name: "liveGlowObjFS")
        if gd.vertexFunction != nil && gd.fragmentFunction != nil {
            let vd = MTLVertexDescriptor()
            for (i, f, st) in [(0, MTLVertexFormat.float3, 12), (1, .float3, 12), (2, .float2, 8), (3, .float4, 16)] {
                vd.attributes[i].format = f; vd.attributes[i].offset = 0; vd.attributes[i].bufferIndex = 10 + i; vd.layouts[10 + i].stride = st
            }
            gd.vertexDescriptor = vd; gd.colorAttachments[0].pixelFormat = .rgba16Float
            do { gobjP = try dev.makeRenderPipelineState(descriptor: gd) } catch { print("effects glow: \(error)") }
        }
        focusP = pipe("liveFullVS", "liveFocusFS", .rgba16Float, main: false)
        cocP = pipe("liveFullVS", "liveCocFS", .rgba16Float, main: false)
        dofbP = pipe("liveFullVS", "liveDofBlurFS", .rgba16Float, main: false)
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
    private func rt(_ w: Int, _ h: Int) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]; d.storageMode = .private
        return dev.makeTexture(descriptor: d)
    }
    // Between the frame's pieces: the lamps' glow picture and the depth of field (from the frame's depth, when it can
    // be read), then the bright light of the finished frame (src), blurred, at two sizes
    func bloomLevels(_ cmd: MTLCommandBuffer, src: MTLTexture, depth: MTLTexture? = nil, viewProj: simd_float4x4 = matrix_identity_float4x4,
                     glows: [Glow] = [], lens: Lens? = nil) {
        let w1 = max(1, src.width >> 2), h1 = max(1, src.height >> 2), w2 = max(1, w1 >> 2), h2 = max(1, h1 >> 2)
        if lv.count != 4 || lv[0].width != w1 || lv[0].height != h1 {
            lv = []; gw = nil; coc = nil; dofT = nil
            for (w, h) in [(w1, h1), (w1, h1), (w2, h2), (w2, h2)] {
                guard let t = rt(w, h) else { lv = []; return }
                lv.append(t)
            }
            gw = rt(w1, h1); coc = rt(w1, h1); dofT = rt(w1, h1)
        }
        if fo.isEmpty, let a = rt(1, 1), let b = rt(1, 1) { fo = [a, b] }
        let a1 = lv[0], b1 = lv[1], a2 = lv[2], b2 = lv[3]
        func pass(_ dst: MTLTexture, _ p: MTLRenderPipelineState, _ s: MTLTexture?, _ arg: SIMD2<Float>?, clear: Bool = false,
                  _ more: ((MTLRenderCommandEncoder) -> Void)? = nil) {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = dst; d.colorAttachments[0].storeAction = .store
            d.colorAttachments[0].loadAction = clear ? .clear : .dontCare; d.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            guard let e = cmd.makeRenderCommandEncoder(descriptor: d) else { return }
            e.label = "bloom"
            e.setRenderPipelineState(p)
            if let s { e.setFragmentTexture(s, index: 0) }
            if var a = arg { e.setFragmentBytes(&a, length: 8, index: 0) }
            more?(e)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            e.endEncoding()
        }
        // the depth, when the frame's can be read (its first sample)
        let D = depth.flatMap { $0.textureType == .type2DMultisample && $0.usage.contains(.shaderRead) ? $0 : nil }
        // the lamps' glow picture: cleared, then each lamp where nothing stands in front of it
        if let g = gw {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = g; d.colorAttachments[0].loadAction = .clear; d.colorAttachments[0].storeAction = .store
            d.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            if let e = cmd.makeRenderCommandEncoder(descriptor: d) {
                e.label = "glow"
                if let P = gobjP, let D, let lens, !glows.isEmpty {
                    var G = (viewProj, SIMD4<Float>(lens.near, lens.far, Float(src.width) / Float(w1), Float(src.height) / Float(h1)))
                    e.setRenderPipelineState(P); e.setCullMode(.none)
                    e.setVertexBytes(&G, length: MemoryLayout.size(ofValue: G), index: 0); e.setFragmentBytes(&G, length: MemoryLayout.size(ofValue: G), index: 0)
                    e.setFragmentTexture(D, index: 0)
                    for it in glows {
                        let g = it.g
                        guard g.count > 0 else { continue }
                        var I = (it.M, SIMD4<Float>(it.c, 1))
                        e.setVertexBytes(&I, length: 80, index: 3)
                        e.setVertexBuffer(g.pos, offset: 0, index: 10); e.setVertexBuffer(g.nor, offset: 0, index: 11)
                        e.setVertexBuffer(g.uv, offset: 0, index: 12); e.setVertexBuffer(g.col, offset: 0, index: 13)
                        if g.indexed, let ib = g.idx { e.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0) }
                        else { e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: g.count) }
                    }
                }
                e.endEncoding()
            }
        }
        // the depth of field: the focus (eased, on the GPU), each quarter texel's blur, the lens's disc
        dofOn = false
        if let lens, lens.fn > 0, let D, let fP = focusP, let cP = cocP, let bP = dofbP, let co = coc, let dt = dofT, fo.count == 2 {
            let now = CACurrentMediaTime(), step = min(0.25, max(0, now - (ft == 0 ? now : ft))); ft = now
            let sens: Float = 0.024, focal = sens / 2 / tan(lens.fov / 2)          // a full frame camera with the view's field of view
            let maxC = max(2, (Float(h1) * 0.03).rounded())                         // the most blur: 3% of the screen's height
            var U = (SIMD4<Float>(lens.near, lens.far, 0, 0), SIMD4<Float>(focal * focal / (lens.fn * sens) * Float(h1), focal, maxC, 0),
                     SIMD4<Float>(Float(1 - exp(-step * 6)), 0.008 * Float(src.height) / Float(src.width), 0.008, 0))
            let prev = fo[fi], next = fo[1 - fi]; fi = 1 - fi
            let first = !foInit; foInit = true
            let uLen = MemoryLayout.size(ofValue: U)
            if first {                                      // no focus yet: the first frame takes it at once
                let d = MTLRenderPassDescriptor()
                d.colorAttachments[0].texture = prev; d.colorAttachments[0].loadAction = .clear; d.colorAttachments[0].storeAction = .store
                d.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
                cmd.makeRenderCommandEncoder(descriptor: d)?.endEncoding()
            }
            pass(next, fP, nil, nil) { e in e.setFragmentBytes(&U, length: uLen, index: 0); e.setFragmentTexture(D, index: 0); e.setFragmentTexture(prev, index: 1) }
            pass(co, cP, src, nil) { e in e.setFragmentBytes(&U, length: uLen, index: 0); e.setFragmentTexture(D, index: 1); e.setFragmentTexture(next, index: 2) }
            pass(dt, bP, co, nil) { e in e.setFragmentBytes(&U, length: uLen, index: 0) }
            dofOn = true
        }
        pass(a1, bright, src, nil) { e in e.setFragmentTexture(self.gw, index: 1) }
        pass(b1, blur, a1, [1 / Float(w1), 0]); pass(a1, blur, b1, [0, 1 / Float(h1)])
        pass(a2, down, a1, [1 / Float(w2), 1 / Float(h2)])
        pass(b2, blur, a2, [1 / Float(w2), 0]); pass(a2, blur, b2, [0, 1 / Float(h2)])
    }
    // In the frame's last piece: the frame (src, as it was) with its bloom, over itself
    func bloomComposite(_ enc: MTLRenderCommandEncoder, src: MTLTexture, k: Float) {
        guard lv.count == 4 else { return }
        var K = SIMD2<Float>(k, dofOn ? 1 : 0)
        enc.setRenderPipelineState(glow); enc.setDepthStencilState(dsOff); enc.setCullMode(.none)
        enc.setFragmentBytes(&K, length: 8, index: 0)
        enc.setFragmentTexture(src, index: 0); enc.setFragmentTexture(lv[0], index: 1); enc.setFragmentTexture(lv[2], index: 2)
        enc.setFragmentTexture(dofOn ? dofT : lv[0], index: 3)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}
