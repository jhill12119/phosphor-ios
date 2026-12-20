import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

// Runs the translated game (IslanderJS) headless on the headless host (JSHost): the page's scripts at load, then
// the frame loop for some seconds. Prints how long loading took, the frame time, and what the game reached for that
// the host does not have yet. Usage: run [seconds] [query, default ?openworld=1]
setvbuf(stdout, nil, _IOLBF, 0)
jsLenientCalls = true
JSHost.install()
// the page's query: the Open World (Islander) by default
let query = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "?openworld=1"
jsGlobal["location"]["search"] = .str(query)
jsGlobal["location"]["href"] = .str("https://dev.aqua-studios.com/editor/3-world/creator.html" + query)
JSHost.allowWrites = false     // a test run reads from the servers, never writes
if let d = FileManager.default.contents(atPath: "tools/js2swift/src/creator-body.html") { JSHost.loadBody(String(decoding: d, as: UTF8.self)) } else { print("no creator-body.html") }
print("page body loaded")
// the Metal engine (Phosphor/Shaders.metal, the app's terrain textures): frames of the translated game are saved as PNGs
let W = 1280, H = 800
var shot: ((String) -> Void)?
if let dev = MTLCreateSystemDefaultDevice(), let src = try? String(contentsOfFile: "Phosphor/Shaders.metal", encoding: .utf8) {
    do {
        let lib = try dev.makeLibrary(source: src, options: nil)
        if let r = PHMetal(device: dev, library: lib, color: .bgra8Unorm, depth: .depth32Float, samples: 1,
                           terrainTextures: URL(fileURLWithPath: "Phosphor/Resources/terrain")) {
            JSHost.metal = r
            func tex(_ f: MTLPixelFormat, _ usage: MTLTextureUsage) -> MTLTexture {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: W, height: H, mipmapped: false)
                d.usage = usage; d.storageMode = f == .depth32Float ? .private : .shared
                return dev.makeTexture(descriptor: d)!
            }
            let color = tex(.bgra8Unorm, [.renderTarget, .shaderRead]), depth = tex(.depth32Float, .renderTarget), queue = dev.makeCommandQueue()!
            try? FileManager.default.createDirectory(atPath: "shots", withIntermediateDirectories: true)
            shot = { name in
                guard !JSHost.lastScene.isNullish else { print("no frame to draw yet"); return }
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = color; pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
                pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 1
                let cmd = queue.makeCommandBuffer()!, enc = cmd.makeRenderCommandEncoder(descriptor: pass)!
                let t = jsNow()
                r.encode(scene: JSHost.lastScene, camera: JSHost.lastCamera, enc: enc, size: CGSize(width: W, height: H), time: Float(t / 1000))
                enc.endEncoding(); cmd.commit(); cmd.waitUntilCompleted()
                if let e = cmd.error { print("GPU error \(name): \(e)") }
                var px = [UInt8](repeating: 0, count: W * H * 4)
                color.getBytes(&px, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
                let ctx = CGContext(data: &px, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "shots/\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(dst, ctx.makeImage()!, nil); CGImageDestinationFinalize(dst)
                print("shot \(name).png: \(r.draws) draws, \(Int(jsNow() - t)) ms")
                for (k, v) in r.skipped.sorted(by: { $0.key < $1.key }) { print("  not drawn: \(k) \(v)") }
            }
        }
    } catch { print("Shaders.metal: \(error)") }
} else { print("no Metal device") }
let t0 = jsNow()
let game = IslanderJS()
print("loaded: \(Int(jsNow() - t0)) ms")
let seconds = Double(CommandLine.arguments.dropFirst().first ?? "15") ?? 15
let end = Date().addingTimeInterval(seconds)
var frames = 0, busy = 0.0, worst = 0.0
while Date() < end {
    RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
    let f0 = jsNow()
    JSHost.frame(now: f0)
    let ms = jsNow() - f0
    busy += ms; worst = max(worst, ms); frames += 1
    if frames == 60 { shot?("frame-60") }
    if frames % 300 == 0 { print("frames \(frames), renders \(JSHost.renders), meshes per render \(JSHost.renders > 0 ? JSHost.meshesDrawn / JSHost.renders : 0), frame \(String(format: "%.2f", busy / Double(frames))) ms avg, \(String(format: "%.1f", worst)) worst") }
}
print("done: \(frames) frames, \(JSHost.renders) renders, \(JSHost.renders > 0 ? JSHost.meshesDrawn / JSHost.renders : 0) meshes per render, \(JSHost.fetches) fetches, frame \(String(format: "%.2f", busy / Double(max(1, frames)))) ms avg, \(String(format: "%.1f", worst)) ms worst")
shot?("end")
print("missing from the host (count):")
for (k, n) in jsHostMissingSeen.sorted(by: { $0.value > $1.value }).prefix(80) { print("  \(k) \(n)") }
withExtendedLifetime(game) {}
