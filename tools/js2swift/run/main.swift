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
// PARITY_FRAMES=n (tools/parity/web/shoot.js is the web side): a reproducible run. Math.random from PARITY_SEED, a
// virtual clock that moves 1/60 s a frame, each frame run only once every request has its answer, a 1280x800 page
// at scale 1, and shots at PARITY_SHOTS (frame numbers) for the pixel compare.
let env = ProcessInfo.processInfo.environment
let parityFrames = env["PARITY_FRAMES"].flatMap { Int($0) }
if parityFrames != nil {
    jsSeedRandom(UInt32(env["PARITY_SEED"].flatMap { UInt32($0) } ?? 1)); jsClock = 0
    JSHost.viewport = (w: 1280, h: 800, scale: 1)
}
JSHost.install()
JSCanvas.enable()              // the 2D canvas draws (the minimap, the world map)
// the page's query: Van's Islander by default (tools/js2swift/islander-project.json, put in the browser's project
// list and opened with ?pid=, as the app does); "?openworld=1" is the Open World the editor makes
var query = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "islander"
if query == "islander" {
    // the trees at medium (creator.html ?detail=, as the web takes it) unless ISLANDER_DETAIL says: his project has them at
    // high, which this -Onone build (about 20 times slower than the app's) cannot run within the CI step's time
    if let d = FileManager.default.contents(atPath: "tools/js2swift/islander-project.json"), let q = JSHost.seedProject(String(decoding: d, as: UTF8.self)) {
        let det = env["ISLANDER_DETAIL"] ?? "medium"; query = det == "project" ? q : q + "&detail=" + det
    }
    else { print("no islander-project.json"); query = "?openworld=1" }
}
print("query: \(query)")
jsGlobal["location"]["search"] = .str(query)
jsGlobal["location"]["href"] = .str("https://dev.aqua-studios.com/editor/3-world/creator.html" + query)
JSHost.allowWrites = false     // a test run reads from the servers, never writes
if let d = FileManager.default.contents(atPath: "tools/js2swift/src/creator-body.html") { JSHost.loadBody(String(decoding: d, as: UTF8.self)) } else { print("no creator-body.html") }
print("page body loaded")
// the Metal engine (Phosphor/Shaders.metal, the app's terrain textures): frames of the translated game are saved as PNGs
let W = 1280, H = 800
var shot: ((String) -> Void)?
var gpuMs: ((Int) -> [Double])?           // the last frame encoded n times: each one's GPU time (ms)
if let dev = MTLCreateSystemDefaultDevice(), let src = try? String(contentsOfFile: "Phosphor/Shaders.metal", encoding: .utf8) {
    do {
        let lib = try dev.makeLibrary(source: src, options: nil)
        // the regular projects' player (Renderer.swift) makes its pipelines from the same shaders and its own vertex
        // layout (VertexColor.descriptor): one that cannot be made draws nothing
        for (vs, fs) in [("meshVS", "meshFS"), ("waterVS", "waterFS")] {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: vs); d.fragmentFunction = lib.makeFunction(name: fs)
            d.vertexDescriptor = VertexColor.descriptor(); d.colorAttachments[0].pixelFormat = .bgra8Unorm; d.depthAttachmentPixelFormat = .depth32Float
            do { _ = try dev.makeRenderPipelineState(descriptor: d); print("native: pipeline \(vs)/\(fs) made") }
            catch { print("native: pipeline FAILED \(vs)/\(fs): \(error)") }
        }
        // the layout as it was before attribute 3 (the cause of the black screen), to show the shaders still need it
        do {
            let d = MTLRenderPipelineDescriptor(), vd = VertexColor.descriptor(); vd.attributes[3].format = .invalid
            d.vertexFunction = lib.makeFunction(name: "meshVS"); d.fragmentFunction = lib.makeFunction(name: "meshFS")
            d.vertexDescriptor = vd; d.colorAttachments[0].pixelFormat = .bgra8Unorm; d.depthAttachmentPixelFormat = .depth32Float
            _ = try dev.makeRenderPipelineState(descriptor: d); print("native: without attribute 3 the pipeline is made too")
        } catch { print("native: without attribute 3: \(String(describing: error).prefix(160))") }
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
                let cmd = queue.makeCommandBuffer()!
                let t = jsNow()
                r.encode(scene: JSHost.lastScene, camera: JSHost.lastCamera, pass: pass, cmd: cmd, size: CGSize(width: W, height: H), time: Float(t / 1000))
                cmd.commit(); cmd.waitUntilCompleted()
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
            gpuMs = { n in
                (0..<n).map { _ in
                    let pass = MTLRenderPassDescriptor()
                    pass.colorAttachments[0].texture = color; pass.colorAttachments[0].storeAction = .store; pass.colorAttachments[0].loadAction = .clear
                    pass.depthAttachment.texture = depth; pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 1
                    let cmd = queue.makeCommandBuffer()!
                    r.encode(scene: JSHost.lastScene, camera: JSHost.lastCamera, pass: pass, cmd: cmd, size: CGSize(width: W, height: H), time: Float(jsNow() / 1000))
                    cmd.commit(); cmd.waitUntilCompleted()
                    return (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
                }
            }
        }
    } catch { print("Shaders.metal: \(error)") }
} else { print("no Metal device") }
// LOAD_PROFILE / PLANE_PROFILE: macOS's sampler over the load (from here into play) or over the 747's model, into
// load-profile-raw.txt / plane-profile-raw.txt (Van: "loading in in any way takes almost two minutes and a lot of
// it shows as on the main thread")
func startSample(_ secs: Int, _ file: String) -> Process? {
    #if os(macOS)
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    p.arguments = [String(ProcessInfo.processInfo.processIdentifier), String(secs), "-mayDie", "-file", file]
    do { try p.run(); Thread.sleep(forTimeInterval: 0.3); return p } catch { print("sample did not run: \(error)"); return nil }
    #else
    return nil
    #endif
}
let loadProf = env["LOAD_PROFILE"] != nil ? startSample(Int(env["LOAD_PROFILE"]!) ?? 40, "load-profile-raw.txt") : nil
let t0 = Date()
// the livery cache in a fresh folder of its own (the fly check below writes, then reads, it)
// (LV_DIR: a folder given, kept between runs: the second start reads what the first kept)
let lvDir = env["LV_DIR"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("lv-\(ProcessInfo.processInfo.processIdentifier)")
JSLiveryCache.install(dir: lvDir)
JSLiveryCache.keepWritten = true
// HQ=1: each high graphics cabin's build time (build.js hqCabBuild; on the web the A330's is about 0.6 s)
if env["HQ"] != nil {
    let v0 = jsHostValueHook, r0 = jsHostResultHook
    var cabT: [Date] = []
    jsHostValueHook = { n, a in
        if n == "hqCabBuild" { let r = v0?(n, a); if r == nil { cabT.append(Date()) } else { print("hq cabin: \(a.first?.s ?? "?") from the host") }; return r }
        return v0?(n, a)
    }
    jsHostResultHook = { n, a, r in
        if n == "hqCabBuild", let t = cabT.popLast() {
            print(String(format: "hq cabin: %@ (%@) built in %.1f s", a.first?.s ?? "?", a.count > 4 ? a[4].s : "?", Date().timeIntervalSince(t)))
        }
        r0?(n, a, r)
    }
}
// HQ=1: HIGH GRAPHICS on from the start (hq.js reads localStorage 'ow_hq'), as a player who turned it on before
if env["HQ"] != nil { _ = jsGlobal["localStorage"].method("setItem", "ow_hq", "1") }
// LIVE=1 (with HQ=1): LIVE on too (JSLive reads localStorage 'ow_live', as rmlive.js)
if env["LIVE"] != nil { _ = jsGlobal["localStorage"].method("setItem", "ow_live", "1") }
let game = IslanderJS()
print("loaded: \(Int(Date().timeIntervalSince(t0) * 1000)) ms")
if let n = parityFrames {
    let shots = Set((env["PARITY_SHOTS"] ?? "60,180").split(separator: ",").compactMap { Int($0) })
    func settle() {
        let until = Date().addingTimeInterval(60)
        repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.005)); jsDrainMicrotasks() } while JSHost.inFlight > 0 && Date() < until
        if JSHost.inFlight > 0 { print("parity: \(JSHost.inFlight) requests still open after 60 s (\(JSHost.workerOpen) of them worker jobs)") }
    }
    settle()
    for f in 1...n {
        let t = Double(f) * 1000 / 60, t1 = Date()
        JSHost.advance(to: t); JSHost.frame(now: t); settle()
        if env["HQ"] != nil, Date().timeIntervalSince(t1) > 2 { print("hq: frame \(f) took \(Int(Date().timeIntervalSince(t1))) s, status \"\(JSHost.lastEngine["hq"]["status"].s)\", \(JSHost.inFlight) requests open") }
        if shots.contains(f) { shot?("parity-\(f)") }
    }
    // PLAY_ONLY: the frames above only let the page settle; no parity shots or diagnostics, straight to the play check
    let playOnly = env["PLAY_ONLY"] != nil
    if !playOnly {
    // one frame more with the water hidden: what is under it (the refraction's background), compared on its own
    if case .arr(let ms) = JSHost.lastScene["meshes"] {
        for m in ms.a where m["material"]["refract2"].n > 0 { m["visible"] = .bool(false) }
        let t = Double(n + 1) * 1000 / 60
        JSHost.advance(to: t); JSHost.frame(now: t); settle(); shot?("parity-dry")
        // and the water again, opaque and without refraction: its own lit color, without the blend
        for m in ms.a where m["material"]["refract2"].n > 0 { m["visible"] = .bool(true); m["material"]["opacity"] = .num(0.999); m["material"]["refract2"] = .num(0) }
        let t2 = Double(n + 2) * 1000 / 60
        JSHost.advance(to: t2); JSHost.frame(now: t2); settle(); shot?("parity-wet")
        PHMetal.debugWater = 1          // the water's N.L, normal and sun as colors (Swift only, not compared)
        let t3 = Double(n + 3) * 1000 / 60
        JSHost.advance(to: t3); JSHost.frame(now: t3); settle(); shot?("debug-water"); PHMetal.debugWater = 0
    }
    print("parity: \(n) frames, \(JSHost.renders) renders, \(JSHost.fetches) fetches")
    // the minimap's canvas (worldmap.js), compared with the web's (shoot.js minimap.png)
    do {
        let c = jsGlobal["document"].method("getElementById", "wmMini")
        print("minimap: \(c.isNullish ? "no #wmMini" : "display \(c["style"]["display"].s), \(c["width"].n)x\(c["height"].n)")")
        print("minimap: worldMap=\(jsGlobal["JSON"].method("stringify", game.project["ui"]["worldMap"]).s) mode=\(game.mode.s) terr=\(game.terr.truthy) stage=\(game.terrStage().truthy) bayMapOn=\(jsGlobal["bayMapOn"].asObj != nil)")
        if let (img, v) = JSCanvas.image(of: c) {
            let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "shots/minimap.png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
            print("shot minimap.png: \(v) draws")
        } else { print("minimap: nothing drawn") }
    }
    // the GPU's time for the frame, with the sun's shadow passes and without (median of 20 each, 1280x800, 1 sample)
    if let g = gpuMs {
        func med(_ a: [Double]) -> Double { let s = a.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
        _ = g(3)
        let on = med(g(20))
        let was = JSHost.lastEngine["shadows"]; JSHost.lastEngine["shadows"] = .bool(false)
        let off = med(g(20))
        JSHost.lastEngine["shadows"] = was
        print(String(format: "gpu: %.2f ms a frame with shadows, %.2f ms without (median of 20)", on, off))
    }
    // the water meshes' materials, as the web side prints them (shoot.js), to compare what the engine is given
    let sc = JSHost.lastScene
    print("scene: reflections=\(sc["reflections"].s) sky=\(sc["sky"]["mode"].s) envMap=\(sc["envMap"].isNullish ? "none" : "set") fog=\(sc["fog"]["on"].s),\(sc["fog"]["density"].s)")
    if case .arr(let ls) = sc["lights"] { print("lights: ambient=[\(sc["ambient"].s)] " + ls.a.map { "\($0["type"].s) color=[\($0["color"].s)] dir=[\($0["dir"].s)] intensity=\($0["intensity"].s)" }.joined(separator: "; ")) }
    if case .arr(let ms) = JSHost.lastScene["meshes"] {
        for m in ms.a where m["material"]["waveAmp"].n > 0 && !m["_inst"].truthy {   // (refract2 is 0 by now: parity-wet)
            let nor = m["geo"]["nor"]; print("water mesh: matrix=[\(m["matrix"].s)] nor0=[\(nor[0.0].s),\(nor[1.0].s),\(nor[2.0].s)] tiling=\(m["tiling"].s)")
        }
        for m in ms.a where m["material"]["waveAmp"].n > 0 {
            let mat = m["material"]
            let line = jsKeys(mat).sorted().compactMap { k -> String? in
                let v = mat[k]
                switch v.norm { case .num, .bool, .str: return "\(k)=\(v.s)"; case .arr, .nums: return "\(k)=[\(v.s)]"; default: return nil }
            }.joined(separator: " ")
            let dm = mat["depthMap"]
            print("water: \(line)" + (dm.isNullish ? "" : " depthMap=\(dm["x0"].s),\(dm["z0"].s),\(dm["span"].s)"))
        }
    }
    }   // !playOnly
    // HQ=1: what hq.js loaded (its sky photo and material textures, from Poly Haven), then a frame with it on
    if env["HQ"] != nil {
        let H = JSHost.lastEngine["hq"]
        let until = Date().addingTimeInterval(240)
        var f = n + 3
        func layers() -> Int { jsKeys(H["layers"]).count }
        while Date() < until && (H["env"].isNullish || !H["status"].s.isEmpty) {
            f += 1; let t = Double(f) * 1000 / 60; JSHost.advance(to: t); JSHost.frame(now: t); settle()
            if f % 30 == 0 { print("hq: waiting, frame \(f), status \"\(H["status"].s)\", layers \(layers())") }
        }
        print("hq: on=\(H["on"].s) env=\(H["env"].isNullish ? "none" : "set") lods=\(H["envLods"].s) layers=\(layers()) of 16 res=\(H["res"].s) status=\"\(H["status"].s)\" sky=\(H["sky"]["key"].s)")
        print("hq: classes " + jsKeys(H["layers"]).sorted().joined(separator: ","))
        for _ in 0..<3 { f += 1; let t = Double(f) * 1000 / 60; JSHost.advance(to: t); JSHost.frame(now: t); settle() }
        shot?("hq-frame")
        if let g = gpuMs { let a = g(10).sorted(); if !a.isEmpty { print(String(format: "hq gpu: %.2f ms a frame (median of 10)", a[a.count / 2])) } }
        // the cabins kept for the next start (JSLiveryCache): each file read back and packed again must be the same bytes
        let cabs = JSLiveryCache.written.filter { $0.key.contains("-cab-") }
        if cabs.isEmpty { print("hq cabin cache: nothing kept") }
        for (name, ds) in cabs.sorted(by: { $0.key < $1.key }) {
            guard let d = ds.last else { continue }
            let t = Date(), v = JSPack.unpack(d), ms = Date().timeIntervalSince(t) * 1000
            let same = v.flatMap { JSPack.pack($0) } == d
            print(String(format: "hq cabin cache: %@ %.1f MB, read back in %.0f ms, %@", name, Double(d.count) / 1e6, ms, v == nil ? "NOT READ" : same ? "same" : "DIFFERENT"))
        }
    }
    // play as the app opens it: PLAY pressed, the title page, PLAY on it; then what the page shows at fixed places, as
    // the app draws it (JSPageHUD; shoot.js prints the web's the same way: "hud:" lines)
    do {
        var f = n + 4
        // frames where the ground is up but no terrain mesh is in the scene (Van: the world vanishes to ocean)
        var bare = 0, bareFirst = -1
        func step(_ k: Int) { for _ in 0..<k { f += 1; let t = Double(f) * 1000 / 60; JSHost.advance(to: t); JSHost.frame(now: t); settle()
            if game.terr.truthy, game.mode.s == "play", case .arr(let ms) = game.scene["meshes"].norm, !ms.a.contains(where: { $0["_ter"].truthy }) {
                bare += 1; if bareFirst < 0 { bareFirst = f } } } }
        let d = jsGlobal["document"]
        func disp(_ id: String) -> String { let e = d.method("getElementById", .str(id)); return e.isNullish ? "none" : e["style"]["display"].s }
        do { try game.startPlay() } catch { print("play: startPlay threw \(error)") }
        step(150)   // the title's buttons slide in for about 1.8 s (tt.busy): PLAY is not taken before
        print("play: mode=\(game.mode.s) title=\(disp("ttPage")) minimap=\(disp("wmMini")) map button=\(disp("wmMiniBtn"))")
        let tt = d.method("getElementById", "ttPage"), pb = tt.isNullish ? JS.null : tt.method("querySelector", "[data-play]")
        if !pb.isNullish { JSHost.fire(pb, "click", [("button", 0)]) } else { print("play: no PLAY on a title page") }
        step(240)
        print("play: after PLAY title=\(disp("ttPage")) minimap=\(disp("wmMini")) map button=\(disp("wmMiniBtn"))")
        var refs: [String: JS] = [:]
        let roots = JSPageHUD.build(skipIds: JSPageHUD.islanderSkipIds, skipClasses: JSPageHUD.islanderSkipClasses, refs: &refs)
        func words(_ n: HUDNode) -> [String] { (n.text.isEmpty ? [] : [n.text]) + n.kids.flatMap(words) }
        for r in roots { print("hud: \(r.key) \(words(r).joined(separator: " ").prefix(60))") }
        // what takes touches over the sticks: a root that is a touch area as a whole (it takes them itself) and covers
        // most of the screen would stop the player moving (0.1 (17) to (20): #uiLayer, pointer-events:none, did)
        for r in roots where r.tap {
            let full = ["inset"].contains { r.css[$0] == "0" || r.css[$0] == "0px" } || (r.css["width"] == "100%" && r.css["height"] == "100%") || (r.css["width"] == "100vw" && r.css["height"] == "100vh")
            print("touch: \(r.key) takes touches\(full ? " OVER THE WHOLE SCREEN (the sticks get none)" : "")")
        }
        // the minimap in play, then MAP: the world map, and a drag on it (compared with the web's: play-*.png)
        func save(_ c: JS, _ name: String) {
            if let (img, v) = JSCanvas.image(of: c) {
                let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: "shots/\(name).png") as CFURL, UTType.png.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(dst, img, nil); CGImageDestinationFinalize(dst)
                print("map: \(name).png \(img.width)x\(img.height), \(v) draws")
            } else { print("map: \(name): nothing drawn") }
        }
        let w0 = (JSHost.workerJobs, JSHost.workerMs)
        save(d.method("getElementById", "wmMini"), "play-minimap")
        let mb = d.method("getElementById", "wmMiniBtn")
        // with MAP_PROFILE, the first 8 s of the fill sampled (the workers' threads among them) into map-fill-profile-raw.txt
        #if os(macOS)
        if env["MAP_PROFILE"] != nil {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            p.arguments = [String(ProcessInfo.processInfo.processIdentifier), "8", "-mayDie", "-file", "map-fill-profile-raw.txt"]
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); Thread.sleep(forTimeInterval: 0.3)
        }
        #endif
        let tMap = Date()
        if !mb.isNullish { JSHost.fire(mb, "click", [("button", 0)]) }
        step(120)                                   // each frame waits for the workers' jobs it started (settle)
        print(String(format: "map: MAP to filled in: %.0f ms real (workers %@)", Date().timeIntervalSince(tMap) * 1000,
                     JSHost.workerThreads ? "on their own threads" : "on the main thread"))
        let box = d.method("getElementById", "wmMap"), big = box.isNullish ? JS.null : box.method("querySelector", "canvas")
        print("map: after MAP display=\(disp("wmMap"))")
        save(big, "play-map")
        if !big.isNullish {
            let W = JSHost.viewport.w / 2, H = JSHost.viewport.h / 2
            func ptr(_ type: String, _ x: Double) { JSHost.fire(big, type, [("pointerId", 1), ("clientX", .num(x)), ("clientY", .num(H)), ("pointerType", "touch"), ("isPrimary", true), ("button", 0), ("buttons", .num(type == "pointerup" ? 0 : 1))]) }
            ptr("pointerdown", W); for i in 1...10 { ptr("pointermove", W + Double(i) * 20) }; ptr("pointerup", W + 200)
            step(60)
            save(big, "play-map-drag")
            // the map's own frames, its tiles in: what each costs the main thread (the app's readout calls it script)
            let tf = Date(); step(30)
            print(String(format: "map: a frame with the map open: %.1f ms real", Date().timeIntervalSince(tf) * 1000 / 30))
            // a full redraw (as each tile's arrival and each drag step makes): timed, and with MAP_PROFILE set, sampled
            // by macOS's profiler into map-profile-raw.txt for where its time goes
            let redraw = jsGlobal["wmapRedraw"]
            if redraw.asObj?.call != nil {
                var prof: Process?
                #if os(macOS)
                if env["MAP_PROFILE"] != nil {
                    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
                    p.arguments = [String(ProcessInfo.processInfo.processIdentifier), "4", "-mayDie", "-file", "map-profile-raw.txt"]
                    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
                    try? p.run(); prof = p; Thread.sleep(forTimeInterval: 0.3)
                }
                #endif
                let tr = Date(); var n = 0
                repeat { _ = redraw.call(); step(1); n += 1 } while Date().timeIntervalSince(tr) < (prof == nil ? 2 : 4.5) && n < 400
                print(String(format: "map: a full redraw: %.1f ms real (%d of them)", Date().timeIntervalSince(tr) * 1000 / Double(n), n))
                prof?.waitUntilExit()
            }
        }
        print("terrain: \(bare) frames in play with no terrain in the scene\(bareFirst >= 0 ? " (the first at frame \(bareFirst))" : "")")
        print("uncaught (count): " + jsThrowOutSeen.sorted(by: { $0.value > $1.value }).prefix(10).map { e in "\(e.key)\(jsTypeErrorWhere.first(where: { k in e.key.hasSuffix(k.key) })?.value ?? "") x\(e.value)" }.joined(separator: "; "))
        print(String(format: "workers: %d messages, %.0f ms of work (%.0f ms the longest), %.0f ms of it on the main thread; since MAP: %d, %.0f ms",
                     JSHost.workerJobs, JSHost.workerMs, JSHost.workerMaxMs, JSHost.workerMainMs, JSHost.workerJobs - w0.0, JSHost.workerMs - w0.1))
    }
    print("missing from the host (count):")
    for (k, c) in jsHostMissingSeen.sorted(by: { $0.value > $1.value }).prefix(40) { print("  \(k) \(c)") }
    // MEM_PLANES: what each airliner's model costs here (Van: the app reached 5 GB and was ended on taking a KLM 747);
    // the app's memory (phys_footprint) after play, then after each plane's shared model is built, then a few frames on
    if env["MEM_PLANES"] != nil {
        func mb() -> Double {
            var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
            return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
        }
        var last = mb()
        func line(_ what: String) { let m = mb(); print(String(format: "mem: %@: %.0f MB (+%.0f)  gpu: %@", what, m, m - last, JSHost.metal?.stats() ?? "none")); last = m }
        line(String(format: "in play (%.1f s from the start)", Date().timeIntervalSince(t0)))
        loadProf?.waitUntilExit()
        // TT_FLY: JUST FLY's start as the title page runs it (ttFly: the A330 at the airport nearest the spawn), each
        // second of the game's clock with what it cost here and the errors so far, until it is done (Van: loading in
        // takes almost two minutes, first a wait at 60 fps, then 0 to 1 fps with the main thread full)
        if env["TT_FLY"] != nil {
            // the map check above leaves the world map open, and the engine's tick does nothing while it is (no
            // genSync, so no city): closed first, as the title page leaves it
            let close = jsGlobal["wmapClose"]; if close.asObj?.call != nil { _ = close.call() }
            var done = false
            let lv = game.LV_FOR["a330"][0.0]
            let pr = game.ttFly(.str("a330"), lv)
            _ = pr.method("then", JS.fn { _ in done = true; return .undefined }, JS.fn { a in print("fly: failed: \(jsErrorText(a.first ?? .undefined))"); done = true; return .undefined })
            let prof = startSample(Int(env["TT_FLY"]!) ?? 60, "fly-profile-raw.txt")
            var f = 1000, sec = 0.0, real = Date(), realAll = Date()
            func errs() -> Int { jsTablesLock.run { jsThrowOutSeen.values.reduce(0, +) } }
            let e0 = errs()
            while !done && f < 1000 + 60 * 180 {
                f += 1; let t = Double(f) * 1000 / 60; JSHost.advance(to: t); JSHost.frame(now: t)
                RunLoop.main.run(until: Date().addingTimeInterval(0.001)); jsDrainMicrotasks()
                if f % 60 == 0 {
                    sec += 1
                    let city = game.CITIES["size"].n
                    // what citySync needs (else it empties CITIES): PHTerrain.core.CITY_H and terr.islands; the cities
                    // worked out so far (cityCache), and the clock genSync goes by
                    let ph = jsGlobal["PHTerrain"]
                    print(String(format: "fly: game second %.0f: %.0f ms real, cities %.0f (cache %.0f), errors %d, CITY_H %@, islands %@, genAt %.0f, now %.0f, player %.0f %.0f", sec, Date().timeIntervalSince(real) * 1000, city,
                                 game.cityCache_build["size"].n, errs() - e0, ph["core"]["CITY_H"].s, game.terr["islands"].isNullish ? "none" : "set", game.genAt, jsNow(),
                                 game.player["pos"][0.0].n, game.player["pos"][2.0].n))
                    // the build frame's gates (frame(): live() = on() && terr && terrStage(); the engine tick stops while
                    // the world map is open), and the frames queued: which one keeps genSync from running
                    let wm = jsGlobal["wmapOpen"]
                    print("fly:   mode \(game.mode.s), lastOn \(game.lastOn), terrStage \(game.terrStage().truthy), wmapOpen \(wm.asObj?.call != nil ? wm.call().truthy.description : "none"), rafs \(JSHost.rafCount)")
                    real = Date()
                }
            }
            // the plane made, in the list the game draws (a plane pushed to a list the sync replaced is never drawn)
            var planes: [JS] = []; if case .arr(let pa) = game.akPlanes { planes = pa.a }
            let mine = planes.filter { $0["tf"].truthy }
            print(mine.isEmpty ? "fly: NO PLANE in akPlanes (\(planes.count) planes)" : "fly: plane in akPlanes, seated \(!game.akSeat.isNullish)")
            print(String(format: "fly: %@ after %.0f game seconds, %.1f s real, %d errors", done ? "done" : "NOT done", sec, Date().timeIntervalSince(realAll), errs() - e0))
            for (k, v) in jsTablesLock.run({ jsThrowOutSeen }).sorted(by: { $0.value > $1.value }).prefix(6) { print("fly: error x\(v): \(k.prefix(140))\(jsTypeErrorWhere.first(where: { k.hasSuffix($0.key) })?.value ?? "")") }
            prof?.waitUntilExit()
            // the A330's livery again from the disk (JSLiveryCache): the in-memory textures dropped, lvTexFor asked once
            // more; the time, whether the file served it, and whether the pixels are the ones painted
            func pixels(_ cv: JS) -> [Double] { if case .nums(let n) = cv.method("getContext", .str("2d")).method("getImageData", .num(0), .num(0), cv["width"], cv["height"])["data"] { return n.a }; return [] }
            let key = JS.str("a330:" + lv.s), was = game.LV_TEX.method("get", key)
            if !was.isNullish {
                let sk0 = pixels(was["skC"]), tl0 = pixels(was["tlC"])
                _ = game.LV_TEX.method("delete", key)
                let tl = Date(), h0 = JSLiveryCache.hits
                let e = (try? game.lvTexFor(.str("a330"), lv)) ?? .undefined
                let sk1 = pixels(e["skC"]), tl1 = pixels(e["tlC"])
                let diff = zip(sk0 + tl0, sk1 + tl1).reduce(0.0) { max($0, abs($1.0 - $1.1)) }
                print(String(format: "fly: livery again: %.0f ms, %@ (files written %d), %d pixels, largest difference %.0f, sizes %@",
                             Date().timeIntervalSince(tl) * 1000, JSLiveryCache.hits > h0 ? "from the disk" : "painted", JSLiveryCache.writes,
                             sk1.count / 4, diff, sk0.count == sk1.count && tl0.count == tl1.count ? "same" : "DIFFER"))
            } else { print("fly: livery again: no A330 texture was kept (key \(key.s))") }
            // the A330's own skin painter (akSkinTex, through akShared at the start) again: from the disk, and the
            // same pixels as a fresh painting (its body, not the cache)
            let ts = Date(), h1 = JSLiveryCache.hits
            let skA = (try? game.akSkinTex(.undefined)) ?? .undefined
            let msA = Date().timeIntervalSince(ts) * 1000, fromDisk = JSLiveryCache.hits > h1
            let tp = Date()
            let skB = (try? game.akSkinTex_hostBody(.undefined)) ?? .undefined
            let msB = Date().timeIntervalSince(tp) * 1000
            let pa = pixels(skA), pb = pixels(skB)
            print(String(format: "fly: skin again: %.0f ms, %@ (painted fresh: %.0f ms), images loading %d, %d pixels, largest difference %.0f, sizes %@",
                         msA, fromDisk ? "from the disk" : "painted", msB, jsImagesLoading, pb.count / 4,
                         zip(pa, pb).reduce(0.0) { max($0, abs($1.0 - $1.1)) }, pa.count == pb.count && !pa.isEmpty ? "same" : "DIFFER"))
            // where they differ (pixels over 24 apart and their box), and whether painting itself gives the same twice
            func box(_ x: [Double], _ y: [Double], _ w: Int) -> String {
                var n = 0, x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1
                for i in stride(from: 0, to: min(x.count, y.count), by: 4) where (0..<4).contains(where: { abs(x[i + $0] - y[i + $0]) > 24 }) {
                    n += 1; let px = (i / 4) % w, py = (i / 4) / w; x0 = min(x0, px); x1 = max(x1, px); y0 = min(y0, py); y1 = max(y1, py)
                }
                return n == 0 ? "none" : "\(n) pixels in x \(x0)-\(x1), y \(y0)-\(y1)"
            }
            let skC = (try? game.akSkinTex_hostBody(.undefined)) ?? .undefined, pc = pixels(skC), wB = jsInt(skB["width"].n)
            // the A330 skin's file, each time it was written: the first painting of the session against the later ones
            for (n, ds) in JSLiveryCache.written where n.contains("akSkinTex") {
                let px = ds.map { d in d.dropFirst(12).map(Double.init) }
                print("fly: skin file \(n): written \(ds.count) times; first vs fresh now: \(box(px[0], pb, wB)); last vs fresh now: \(box(px[px.count - 1], pb, wB)); first vs cached: \(box(px[0], pa, wB))")
            }
            print("fly: skin cached vs fresh: \(box(pa, pb, wB)); fresh vs fresh again: \(box(pb, pc, wB)); livery \(game.lvId(.str("a330")).s), badge \(game.AK_BADGE["complete"].truthy)")
            // MEM_FLIGHT=km: the seated A330 carried along x at 300 m over the ground's start, 250 m/s, its doors shut (Van: the
            // app climbs to 5.1 GB in a flight and is ended); every 2 km the memory, the GPU and what the cities and terrain hold
            if let km = env["MEM_FLIGHT"].flatMap(Double.init), !game.akSeat.isNullish {
                let P = game.akSeat["P"], x0 = P["x"].n, z0 = P["z"].n, y0 = P["y"].n
                func cities() -> String { let c = jsGlobal["owBuild"]; return c.isNullish || c["city"]["mem"].isNullish ? "no city line" : c["city"].method("mem").s }
                line("flight start: " + cities())
                var d = 0.0, next = 2000.0
                while d < km * 1000 {
                    d += 250.0 / 60
                    P["x"] = .num(x0 + d); P["z"] = .num(z0); P["y"] = .num(y0 + 300); P["onG"] = .bool(false); P["V"] = .num(0); P["door"] = .num(0); P["doorWant"] = .num(0)
                    f += 1; let t = Double(f) * 1000 / 60; JSHost.advance(to: t); JSHost.frame(now: t)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.001)); jsDrainMicrotasks()
                    if d >= next {
                        next += 2000
                        line(String(format: "flight %.0f km (plane x %.0f, player %.0f %.0f, seated %@)", d / 1000, P["x"].n, game.player["pos"][0.0].n, game.player["pos"][2.0].n, game.akSeat.isNullish ? "no" : "yes"))
                        print("mem:   " + cities())
                    }
                }
                line("flight done, errors \(errs() - e0)")
            }
        }
        // the KLM livery for the 747, as the app's choice would leave it (LV_FOR.b744 index of 'kl')
        game.lvCur["b744"] = .num(6)
        let builds: [(String, () throws -> JS)] = [("747 (jbShared)", game.jbShared), ("747 KLM airframe (jbAirOf)", game.jbAirOf),
            ("A321", game.apShared), ("A350", game.bpShared), ("A380", game.xsShared), ("MD-11", game.mdShared), ("777", game.svShared)]
        for (name, f) in builds where env["MEM_FLIGHT"] == nil {
            let prof = env["PLANE_PROFILE"] != nil && name.hasPrefix("747 (") ? startSample(Int(env["PLANE_PROFILE"]!) ?? 20, "plane-profile-raw.txt") : nil
            defer { prof?.waitUntilExit() }
            let t0 = Date()
            do { _ = try f() } catch { print("mem: \(name) threw \(error)") }
            line(name + String(format: " %.1f s", Date().timeIntervalSince(t0)))
        }
        var f = 2000
        for _ in 0..<120 { f += 1; let t = Double(f) * 1000 / 60; JSHost.advance(to: t); JSHost.frame(now: t)
            let until = Date().addingTimeInterval(20)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.005)); jsDrainMicrotasks() } while JSHost.inFlight > 0 && Date() < until }
        line("120 frames later")
        shot?("mem-after"); line("one frame drawn")
        // MEM_LEAKS: what is unreachable now and never freed (loops Swift's reference counting keeps): macOS's leaks,
        // with the allocations' stacks when MallocStackLogging is on, into leaks.txt
        #if os(macOS)
        if env["MEM_LEAKS"] != nil {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/leaks")
            p.arguments = [String(ProcessInfo.processInfo.processIdentifier)]
            FileManager.default.createFile(atPath: "leaks.txt", contents: nil)
            if let h = FileHandle(forWritingAtPath: "leaks.txt") { p.standardOutput = h; p.standardError = h }
            do { try p.run(); p.waitUntilExit() } catch { print("mem: leaks did not run: \(error)") }
            line("after leaks")
        }
        #endif
        // WATER_ALT: the water seen from above, as in flight (Van: "the ocean doesn't render in the section under you.
        // Too transparent"): the player held at a height looking down, the frames the depth map needs, then a shot and
        // what the water's depth map (waterdepth.js) holds
        if env["WATER_ALT"] != nil {
            let pos = game.player["pos"], x0 = pos[0.0].n, z0 = pos[2.0].n
            for alt in [80.0, 400.0] {
                for _ in 0..<48 {
                    pos[0.0] = .num(x0); pos[1.0] = .num(alt); pos[2.0] = .num(z0); game.player["vel"] = .array([.num(0), .num(0), .num(0)])
                    game.player["pitch"] = .num(-1.1)
                    f += 1; let t = Double(f) * 1000 / 60; JSHost.advance(to: t); JSHost.frame(now: t)
                    let until = Date().addingTimeInterval(20)
                    repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.005)); jsDrainMicrotasks() } while JSHost.inFlight > 0 && Date() < until
                }
                shot?("alt-\(Int(alt))")
                let o = game.terr["origin"], level = game.terrWater().n
                print(String(format: "water: at %.0f m: ground under %.1f m, player y %.1f, water level %.2f", alt,
                             game.terr.method("height", .num(x0 + o[0.0].n), .num(z0 + o[1.0].n)).n, pos[1.0].n, level))
                if case .arr(let ms) = JSHost.lastScene["meshes"] {
                    let wm = ms.a.filter { $0["material"]["waveAmp"].n > 0 }
                    print("water: \(wm.count) water meshes, \(wm.filter { !$0["material"]["depthMap"].isNullish }.count) with a depth map; opacity \(wm.map { $0["material"]["opacity"].s }.joined(separator: ",")) refract2 \(wm.map { $0["material"]["refract2"].s }.joined(separator: ","))")
                    if let dm = wm.lazy.map({ $0["material"]["depthMap"] }).first(where: { !$0.isNullish }), case .nums(let d) = dm["tex"]["_data"].norm {
                        let v = d.a, n = Double(max(1, v.count))
                        print(String(format: "water: depth map x0 %.0f z0 %.0f span %.0f (player %.0f, %.0f): %d values, min %.1f max %.1f mean %.1f, under 1 m %.0f%%, over 4 m %.0f%%",
                                     dm["x0"].n, dm["z0"].n, dm["span"].n, x0, z0, v.count, v.min() ?? 0, v.max() ?? 0, v.reduce(0, +) / n,
                                     Double(v.filter { $0 < 1 }.count) / n * 100, Double(v.filter { $0 > 4 }.count) / n * 100))
                    }
                }
            }
        }
    }
    withExtendedLifetime(game) {}
    exit(0)
}
// as the app opens it (IslanderJSGame.start): PLAY pressed 50 ms after the page has run, not
// after the world has loaded; the state of play is printed at the end ("app play:")
_ = jsGlobal["setTimeout"].call(JSHost.fn { _ in
    do { try game.startPlay() } catch { print("app play: startPlay threw \(error)") }
    print("app play: right after PLAY mode=\(game.mode.s) ground=\(game.terr.truthy && game.terrStage().truthy)")
    return .undefined
}, .num(50))
let seconds = Double(CommandLine.arguments.dropFirst().first ?? "15") ?? 15
let end = Date().addingTimeInterval(seconds)
var frames = 0, busy = 0.0, worst = 0.0, each: [Double] = []
while Date() < end {
    RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
    let f0 = jsNow()
    JSHost.frame(now: f0)
    let ms = jsNow() - f0
    busy += ms; worst = max(worst, ms); frames += 1; each.append(ms)
    if frames == 60 { shot?("frame-60") }
    if frames % 300 == 0 { print("frames \(frames), renders \(JSHost.renders), meshes per render \(JSHost.renders > 0 ? JSHost.meshesDrawn / JSHost.renders : 0), frame \(String(format: "%.2f", busy / Double(frames))) ms avg, \(String(format: "%.1f", worst)) worst") }
}
print("done: \(frames) frames, \(JSHost.renders) renders, \(JSHost.renders > 0 ? JSHost.meshesDrawn / JSHost.renders : 0) meshes per render, \(JSHost.fetches) fetches, frame \(String(format: "%.2f", busy / Double(max(1, frames)))) ms avg, \(String(format: "%.1f", worst)) ms worst")
// steady state: the frames after the world around the start has loaded (the window above is mostly that loading),
// so one build's number can be held against another's. Median and mean of 120 frames, each run as above.
do {
    var ms: [Double] = []
    for _ in 0..<120 {
        RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 240))
        let f0 = jsNow(); JSHost.frame(now: f0); ms.append(jsNow() - f0)
    }
    let s = ms.sorted()
    print(String(format: "steady: %.2f ms median, %.2f ms mean, %.2f ms p90 over 120 frames", s[60], ms.reduce(0, +) / 120, s[108]))
    // the start's loading as fixed work: frame time summed up to the last frame of the window that took more than
    // three times the steady median (plus 5 ms); "not settled" when that is the window's last frame
    let cut = 3 * s[60] + 5
    if let last = each.lastIndex(where: { $0 > cut }) {
        print(String(format: "loading: %.0f ms of frame time over %d frames%@", each[...last].reduce(0, +), last + 1, last == each.count - 1 ? " (not settled within the window)" : ""))
    } else { print("loading: none above \(Int(cut)) ms") }
}
shot?("end")
do {
    let d = jsGlobal["document"]
    func disp(_ id: String) -> String { let e = d.method("getElementById", .str(id)); return e.isNullish ? "none" : e["style"]["display"].s }
    print("app play: at the end mode=\(game.mode.s) ground=\(game.terr.truthy && game.terrStage().truthy) title=\(disp("ttPage")) minimap=\(disp("wmMini")) map button=\(disp("wmMiniBtn"))")
}
print("missing from the host (count):")
for (k, n) in jsHostMissingSeen.sorted(by: { $0.value > $1.value }).prefix(80) { print("  \(k) \(n)") }
withExtendedLifetime(game) {}
