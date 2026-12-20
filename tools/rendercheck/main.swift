import Foundation
import Metal
import MetalKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Render check: draws project stages with the app's own Renderer into PNGs, on a Mac build machine.
//   rendercheck <Shaders.metal> <out dir> <project.json> [<project.json> ...]
// Each project file is the API's {name, data} reply. One frame per view: the spawn, turned around,
// and a look down at the ground, after the material textures have had time to load.

let API = URL(string: "https://phosphor.vhproduct.com")!
let a = CommandLine.arguments
let dev = MTLCreateSystemDefaultDevice()!
let lib = try! dev.makeLibrary(source: String(contentsOfFile: a[1]), options: nil)
let out = URL(fileURLWithPath: a[2])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let W = 1280, H = 800
let r = Renderer(device: dev, library: lib, color: .bgra8Unorm, depth: .depth32Float, samples: 1)!

func tex(_ f: MTLPixelFormat, _ usage: MTLTextureUsage) -> MTLTexture {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: W, height: H, mipmapped: false)
    d.usage = usage; d.storageMode = f == .depth32Float ? .private : .shared
    return dev.makeTexture(descriptor: d)!
}
let color = tex(.bgra8Unorm, [.renderTarget, .shaderRead]), depth = tex(.depth32Float, .renderTarget)
let queue = dev.makeCommandQueue()!

func frame(_ g: Game, _ name: String) {
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = color; pass.colorAttachments[0].storeAction = .store
    pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 1
    let cmd = queue.makeCommandBuffer()!
    r.encode(g, pass: pass, size: CGSize(width: W, height: H), cmd: cmd, time: 1)
    cmd.commit(); cmd.waitUntilCompleted()
    if let e = cmd.error { print("GPU error \(name): \(e)") }
    save(name)
}
func save(_ name: String) {
    var px = [UInt8](repeating: 0, count: W * H * 4)
    color.getBytes(&px, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
    let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let dst = CGImageDestinationCreateWithURL(out.appendingPathComponent(name + ".png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, ctx.makeImage()!, nil); CGImageDestinationFinalize(dst)
    print("wrote \(name).png")
}

// Islander: rendercheck <Shaders.metal> <out> islander <terrain texture dir>
if a.count > 4 && a[3] == "islander" {
    let ir = IslanderRenderer(device: dev, library: lib, color: .bgra8Unorm, depth: .depth32Float, samples: 1, textures: URL(fileURLWithPath: a[4]))!
    let w = IslanderWorld()
    func shot(_ name: String) {
        w.settle()
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color; pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 1
        let cmd = queue.makeCommandBuffer()!
        ir.encode(w, pass: pass, size: CGSize(width: W, height: H), cmd: cmd, time: 1)
        cmd.commit(); cmd.waitUntilCompleted()
        if let e = cmd.error { print("GPU error \(name): \(e)") }
        save(name)
        print(name, "nodes", w.drawNodes.count, "trees", w.flora.lists.flatMap { $0 }.map { $0.count / 8 }.reduce(0, +), "grass", w.flora.grassList.count / 8)
    }
    let sp = IslanderWorld.SPAWN
    let g0 = w.terrain.surfaceAt(sp.x, sp.z)
    print("spawn ground", g0)
    w.orbit(target: [sp.x, g0 + 5, sp.z], dist: 60, pitch: 0.25, yaw: IslanderWorld.SPAWN_YAW + .pi); shot("isl-spawn")
    // in the oak wood north of the spawn, at eye height
    let fx = -3650.0, fz = 1210.0, fg = w.terrain.surfaceAt(fx, fz)
    w.eye = [fx, fg + 1.7, fz]; w.target = [fx + 30, w.terrain.surfaceAt(fx + 30, fz + 10) + 3, fz + 10]; shot("isl-forest")
    w.orbit(target: [sp.x, g0, sp.z], dist: 900, pitch: 0.45, yaw: 0.6); shot("isl-high")
    w.hour = 18.2; w.orbit(target: [sp.x, g0 + 5, sp.z], dist: 120, pitch: 0.15, yaw: -1.2); shot("isl-sunset")
    w.hour = 22; shot("isl-night")
    exit(0)
}

for path in a.dropFirst(3) {
    let top = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
    var data = top["data"]
    if let s = data as? String { data = try! JSONSerialization.jsonObject(with: Data(s.utf8)) }
    let p = try! Project(json: data as! [String: Any], name: top["name"] as? String ?? "x")
    let g = Game(project: p)
    let tag = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
    // let the material textures arrive (the store loads them in the background)
    for o in p.stages.flatMap({ $0.objects }) where !o.mat.isEmpty { _ = r.materials.material(o.mat) }
    var waited = 0.0
    while waited < 120 {
        let ids = Set(p.stages.flatMap { $0.objects }.map { $0.mat }.filter { !$0.isEmpty })
        if ids.allSatisfy({ r.materials.isSettled($0) }) { break }
        RunLoop.main.run(until: Date().addingTimeInterval(0.5)); waited += 0.5
    }
    for t in 0..<20 { _ = t; g.tick(1.0 / 60) }      // settle onto the ground
    frame(g, tag + "-spawn")
    g.yaw += .pi; frame(g, tag + "-back")
    g.pitch = -0.6; frame(g, tag + "-down")
    g.pos.y += 25; g.pitch = -0.35; frame(g, tag + "-high")
}
