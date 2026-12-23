import Metal
import simd

// Water as the web engine draws it (phosphor.js, creator.html, waterdepth.js), shared by the Phosphor player and
// Islander. Shaders.metal waterVS / waterFS are the shader; this file holds what feeds it:
//  - WaterU, the water's settings (a water object's waterAlpha, waveAmp, wavePeak, waterRefract, ...);
//  - WaterPasses, the frame grab: the web copies the frame so far before a refracting mesh draws
//    (copyTexImage2D); here the render pass is ended, its color resolved into a texture, and continued;
//  - WaterDepth, the depth map around the camera (waterdepth.js) that thins the water's color in the shallows;
//  - mirrorCamera, the live mirrored-camera feed of creator.html (mirrorCam + engine.bakeMirror).

struct WaterU {
    var col = SIMD4<Float>(0.08, 0.32, 0.55, 0.55)
    var wave = SIMD4<Float>(0.5, 0.35, 0.4, 0)
    var tint = SIMD4<Float>(0.72, 0.78, 0.8, 0)           // the engine's default waveTintColor
    var cloud = SIMD4<Float>(0.45, 0.65, 0.55, 0)         // and cloudColor
    var depthO = SIMD4<Float>()
    var refl = SIMD4<Float>(0, 0, 1, 1.4)                 // specular 1.4 (creator.html buildMesh)
    var misc = SIMD4<Float>(120, 1, 1, 0)                 // shininess 120

    // creator.html: what a water object's fields mean, with the defaults of buildMesh and syncMesh
    init(color: SIMD3<Float>, alpha: Float = 0.55, waveAmp: Float = 0.5, peak: Float = 0.35, refract: Float = 0.4,
         cloud: Float = 0, cloudColor: SIMD3<Float>? = nil, tint: SIMD3<Float>? = nil, reflect: Float = 1, mirror: Bool = false, skyReflections: Bool = false) {
        col = SIMD4(color, alpha)
        wave = [waveAmp, peak, refract, cloud]
        if let c = cloudColor { self.cloud = SIMD4(c, 0) }
        if let t = tint { self.tint = SIMD4(t, 0) }
        refl = [skyReflections ? 1 : 0, mirror ? 1 : 0, reflect, 1.4]
    }
    var grabs: Bool { wave.z > 0 || wave.w > 0 }          // refraction or murk: it needs the frame under it
}

// The sun's shadow maps, in the shaders' fragment slots (Shaders.metal Shadow: buffer 7, textures 8 and 9). Every
// encoder a WaterPasses makes starts with them off; a renderer that draws shadows (PHMetal) binds its own after.
struct ShadowU {
    var mat = matrix_identity_float4x4, mat2 = matrix_identity_float4x4
    var info = SIMD4<Float>()                              // x on, y near map on, z the wide map's texel (m), w the near map's
}
enum ShadowSlots {
    private static var none: MTLTexture?
    static func off(_ enc: MTLRenderCommandEncoder, _ dev: MTLDevice) {
        if none == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 1, height: 1, mipmapped: false)
            d.usage = .shaderRead; d.storageMode = .private
            none = dev.makeTexture(descriptor: d)
        }
        var u = ShadowU()
        enc.setFragmentBytes(&u, length: MemoryLayout<ShadowU>.stride, index: 7)
        enc.setFragmentTexture(none, index: 8); enc.setFragmentTexture(none, index: 9)
        HQSlots.off(enc, dev)
    }
}

// high graphics' slots (Shaders.metal HQ: fragment buffer 8, textures 10 and 11), off: every encoder starts with them
// bound, so a shader never reads an unbound slot (the regular projects' player never turns them on)
struct HQU {
    var a = SIMD4<Float>(), b = SIMD4<Float>(0, 8, 1, -1), c = SIMD4<Float>(), avg = SIMD4<Float>(0.5, 0.5, 0.5, 0), objScale = SIMD4<Float>(1, 1, 1, 0)
}
enum HQSlots {
    private static var env: MTLTexture?, arr: MTLTexture?
    static func off(_ enc: MTLRenderCommandEncoder, _ dev: MTLDevice) {
        if env == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
            d.usage = .shaderRead; env = dev.makeTexture(descriptor: d)
            let a = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
            a.textureType = .type2DArray; a.arrayLength = 1; a.usage = .shaderRead; arr = dev.makeTexture(descriptor: a)
        }
        var q = HQU()
        enc.setFragmentBytes(&q, length: MemoryLayout<HQU>.stride, index: 8)
        enc.setFragmentTexture(env, index: 10); enc.setFragmentTexture(arr, index: 11)
    }
}

// The frame so far, for refraction. A pass drawn in pieces: the first piece clears, each later one loads what
// the one before stored, and the frame is resolved (or copied) into `grab` between them; the last stores as the
// caller's pass asked (onto the screen).
final class WaterPasses {
    let dev: MTLDevice
    private(set) var grab: MTLTexture?
    private var base: MTLRenderPassDescriptor!
    private var first = true
    init(_ dev: MTLDevice) { self.dev = dev }

    private func ensureGrab(_ like: MTLTexture) -> MTLTexture {
        if let g = grab, g.width == like.width, g.height == like.height, g.pixelFormat == like.pixelFormat { return g }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: like.pixelFormat, width: like.width, height: like.height, mipmapped: false)
        d.usage = [.shaderRead, .renderTarget]; d.storageMode = .private
        grab = dev.makeTexture(descriptor: d)
        return grab!
    }

    // the descriptor for the next piece of the pass; `last` = nothing more will be grabbed after it
    private func piece(last: Bool) -> MTLRenderPassDescriptor {
        let p = base.copy() as! MTLRenderPassDescriptor
        if !first { p.colorAttachments[0].loadAction = .load; p.depthAttachment.loadAction = .load }
        if !last, let tex = base.colorAttachments[0].texture {
            if tex.sampleCount > 1 {
                p.colorAttachments[0].resolveTexture = ensureGrab(tex)
                p.colorAttachments[0].storeAction = .storeAndMultisampleResolve
            } else {
                _ = ensureGrab(tex)
                p.colorAttachments[0].storeAction = .store
            }
            p.depthAttachment.storeAction = .store
        }
        first = false
        return p
    }

    // the first encoder of a frame; `grabs` = how many times the frame will be grabbed later
    func begin(_ pass: MTLRenderPassDescriptor, _ cmd: MTLCommandBuffer, grabs: Int) -> MTLRenderCommandEncoder {
        base = pass; first = true
        let enc = cmd.makeRenderCommandEncoder(descriptor: piece(last: grabs == 0))!
        ShadowSlots.off(enc, dev); VertexColor.white(enc)
        return enc
    }

    // ends `enc` with the frame so far in `grab`, and continues the pass in a new encoder
    // (between: passes of its own on the grab before the pass goes on, as LIVE's bloom)
    func split(_ enc: MTLRenderCommandEncoder, _ cmd: MTLCommandBuffer, last: Bool, between: ((MTLCommandBuffer) -> Void)? = nil) -> MTLRenderCommandEncoder {
        enc.endEncoding()
        if let tex = base.colorAttachments[0].texture, tex.sampleCount == 1, let g = grab, let b = cmd.makeBlitCommandEncoder() {
            b.copy(from: tex, to: g); b.endEncoding()
        }
        between?(cmd)
        let enc = cmd.makeRenderCommandEncoder(descriptor: piece(last: last))!
        ShadowSlots.off(enc, dev); VertexColor.white(enc)
        return enc
    }
}

// waterdepth.js: a small float texture of the water's depth (the water line minus the ground, meters) around the
// camera, rebuilt a few rows a frame once the camera has moved on. Past its edge the water counts as deep.
final class WaterDepth {
    static let N = 128, CELL = 6.0, ROWS = 8                // a touch device's size (the web: 256 and 16 on a desktop)
    static var SPAN: Double { Double(N) * CELL }
    let dev: MTLDevice
    private(set) var tex: MTLTexture?
    private(set) var x0 = 0.0, z0 = 0.0                    // world meters
    private(set) var ready = false
    private var job: (x0: Double, z0: Double, j: Int, out: [Float16])?
    private var lastLevel: Double?
    init(_ dev: MTLDevice) { self.dev = dev }

    func tick(camX cx: Double, camZ cz: Double, level: Double, height: (Double, Double) -> Double) {
        let N = WaterDepth.N, CELL = WaterDepth.CELL, SPAN = WaterDepth.SPAN
        if level != lastLevel { lastLevel = level; ready = false; job = nil }
        if job == nil && (!ready || abs(cx - (x0 + SPAN / 2)) > SPAN / 6 || abs(cz - (z0 + SPAN / 2)) > SPAN / 6) {
            job = (((cx - SPAN / 2) / CELL).rounded() * CELL, ((cz - SPAN / 2) / CELL).rounded() * CELL, 0, [Float16](repeating: 0, count: N * N))
        }
        guard var J = job else { return }
        var r = 0
        while r < WaterDepth.ROWS && J.j < N {
            let z = J.z0 + (Double(J.j) + 0.5) * CELL
            for i in 0..<N {
                let h = height(J.x0 + (Double(i) + 0.5) * CELL, z)
                J.out[J.j * N + i] = Float16(h.isFinite ? max(-2, min(60, level - h)) : 60)
            }
            r += 1; J.j += 1
        }
        if J.j >= N {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: N, height: N, mipmapped: false)
            d.usage = .shaderRead
            if let t = dev.makeTexture(descriptor: d) {
                J.out.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, N, N), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: N * 2) }
                tex = t                                    // a new texture each time: frames still in flight keep the old one
            }
            x0 = J.x0; z0 = J.z0; ready = true; job = nil
        } else { job = J }
    }
    // the shader's depthO, for scene coordinates `origin` meters off the world's
    func uniform(originX ox: Double, originZ oz: Double) -> SIMD4<Float> {
        ready && tex != nil ? [Float(x0 - ox), Float(z0 - oz), Float(1 / WaterDepth.SPAN), 1] : .zero
    }
}

// creator.html mirrorCam: the play camera reflected across the water's own plane (a true reflection, so the
// feed stays glued to the surface), and the clip plane that keeps what is under the water out of the feed.
// `n` is the plane's normal and `c` a point on it; returns the mirrored view, the mirrored eye and the clip.
func mirrorCamera(view: simd_float4x4, eye: SIMD3<Float>, n nIn: SIMD3<Float>, c: SIMD3<Float>) -> (simd_float4x4, SIMD3<Float>, SIMD4<Float>) {
    let n = simd_normalize(nIn), pd = simd_dot(c, n)
    let R = simd_float4x4(columns: (
        [1 - 2 * n.x * n.x, -2 * n.x * n.y, -2 * n.x * n.z, 0],
        [-2 * n.x * n.y, 1 - 2 * n.y * n.y, -2 * n.y * n.z, 0],
        [-2 * n.x * n.z, -2 * n.y * n.z, 1 - 2 * n.z * n.z, 0],
        [2 * pd * n.x, 2 * pd * n.y, 2 * pd * n.z, 1]))
    let d = simd_dot(eye - c, n)
    let side: Float = simd_dot(eye, n) - pd >= 0 ? 1 : -1
    return (view * R, eye - 2 * d * n, SIMD4(n * side, -pd * side + 0.05))
}

// the one vertex color this player's meshes draw with (meshVS attribute 3): white, all the material's own color and map
enum VertexColor {
    static let index = 6
    // this player's vertices (position, normal, uv, 32 bytes) and meshVS's vertex color (attribute 3, the translated
    // game's area colors): none in its meshes, so one white for every vertex (constant step), which leaves its colors as
    // they were. Without attribute 3 the mesh pipelines are not made and nothing draws (regular projects went black)
    static func descriptor() -> MTLVertexDescriptor {
        let vd = MTLVertexDescriptor()
        vd.attributes[0].format = .float3; vd.attributes[0].offset = 0; vd.attributes[0].bufferIndex = 0
        vd.attributes[1].format = .float3; vd.attributes[1].offset = 12; vd.attributes[1].bufferIndex = 0
        vd.attributes[2].format = .float2; vd.attributes[2].offset = 24; vd.attributes[2].bufferIndex = 0
        vd.layouts[0].stride = 32
        vd.attributes[3].format = .float4; vd.attributes[3].offset = 0; vd.attributes[3].bufferIndex = index
        vd.layouts[index].stride = 16; vd.layouts[index].stepFunction = .constant; vd.layouts[index].stepRate = 0
        return vd
    }
    static func white(_ enc: MTLRenderCommandEncoder) {
        var c = SIMD4<Float>(1, 1, 1, 1)
        enc.setVertexBytes(&c, length: 16, index: index)
    }
}
