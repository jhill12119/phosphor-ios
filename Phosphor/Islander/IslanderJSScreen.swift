#if ISLANDER_JS
import GameController
import MetalKit
import SwiftUI
import UIKit

// The translated Islander: the web game's own JavaScript, turned into Swift by tools/js2swift (IslanderJS, made by
// the build: .github/workflows/build.yml, input translated) and run on the host in Phosphor/JSPort, drawn by PHMetal.
// In a translated build it is what the Islander tile opens; the tile's long-press menu switches to the hand port
// (IslanderScreen) and back (ProjectsView, "islander_translated"). It opens as the web does: PLAY pressed, the title page.
//
// Of the web page's HTML, the minimap, the world map and the title page with its options are drawn by the app from
// what the game put in its page (IslanderJSOverlay); every other element it shows at a fixed place (its buttons, clock,
// build bar, a plane's controls) is drawn from the page's own CSS (JSPageHUD, JSHudView). The app's own touch sticks
// (with L and R) drive the game's own TouchControls (phosphor.js), as its HTML pad would.
struct IslanderJSScreen: View {
    let close: () -> Void
    @StateObject private var host = IslanderJSHost()

    var body: some View {
        VStack(spacing: 0) {
            PlayerBar(title: "Islander (translated)", by: "Van Hill", hue: 150, home: { IslanderJSHost.endedCleanly(); close() })
            ZStack(alignment: .topLeading) {
                IslanderJSMetalView(host: host)
                let covered = host.ui.title || host.ui.map
                if !covered { Crosshair().frame(maxWidth: .infinity, maxHeight: .infinity) }
                if !host.hasController && !covered { TouchControls(host: host) }
                IslanderJSOverlay(host: host)
                // on-device numbers, to set beside the web's in Safari: frames a second, and per frame the ms of
                // the game's script, of drawing it, and of its workers' jobs; how much of the main thread they take
                if !host.perf.isEmpty {
                    Text(host.perf).font(.caption2.monospacedDigit()).foregroundStyle(.white).padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.black.opacity(0.55)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, 4).allowsHitTesting(false)       // top center: clear of the map's hint and buttons
                }
                if let p = host.problem {
                    Text(p).font(.footnote).foregroundStyle(.white).padding(10).background(.black.opacity(0.7))
                        .padding(.leading, 12).padding(.top, 14)
                }
            }.ignoresSafeArea(edges: .bottom)
        }
        .background(Color.black)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)   // the pad's touches by the edges reach it at once, not held back for iOS's swipes
    }
}

// The game, once per app run: its page and scripts load the first time the screen opens and stay; closing the
// screen only stops its frames (timers it set keep their schedule).
@MainActor
enum IslanderJSGame {
    private(set) static var game: IslanderJS?
    private(set) static var metal: PHMetal?
    static func start(_ dev: MTLDevice, _ lib: MTLLibrary, color: MTLPixelFormat, depth: MTLPixelFormat, samples: Int, size: CGSize, scale: Double) -> String? {
        if game != nil { return nil }
        guard let r = PHMetal(device: dev, library: lib, color: color, depth: depth, samples: samples, terrainTextures: Bundle.main.resourceURL) else {
            return "The Metal engine did not start."
        }
        metal = r
        jsLenientCalls = true                          // what the host lacks is skipped, as in the headless runs
        JSHost.viewport = (w: Double(size.width), h: Double(size.height), scale: scale)
        JSHost.install()
        JSCanvas.enable()                              // the minimap and the world map draw
        JSHost.metal = r
        JSHost.allowWrites = false                     // a test build reads from the servers, never writes
        // Van's Islander (his saved project "Open #2", tools/js2swift/islander-project.json), opened as the web opens
        // it; without it, the Open World the editor makes (?openworld=1)
        var q = "?openworld=1"
        if let u = Bundle.main.url(forResource: "islander-project", withExtension: "json"), let d = try? Data(contentsOf: u),
           let pq = JSHost.seedProject(String(decoding: d, as: UTF8.self)) { q = pq }
        jsGlobal["location"]["search"] = .str(q)
        jsGlobal["location"]["href"] = .str("https://dev.aqua-studios.com/editor/3-world/creator.html" + q)
        guard let u = Bundle.main.url(forResource: "creator-body", withExtension: "html"), let d = try? Data(contentsOf: u) else {
            return "The page's HTML is missing from the app."
        }
        JSHost.loadBody(String(decoding: d, as: UTF8.self))
        // the planes' livery textures, kept between launches (JSLiveryCache): painting one is seconds of the start
        if let c = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first { JSLiveryCache.install(dir: c.appendingPathComponent("liveries")) }
        let g = IslanderJS()
        game = g
        // the game as the web opens it: its PLAY pressed once the page has run (the touch pad is on by then), so the
        // title page comes up over the world as play starts (build.js ttWatch), and PLAY there puts you in the world
        _ = jsGlobal["setTimeout"].call(JSHost.fn { _ in ensurePlay(); return .undefined }, .num(50))
        return nil
    }
    // PLAY, pressed again (once a second, ten times at most) while the game is not in play: when it threw, the error is
    // kept and shown on the screen, since nothing else would show it
    private(set) static var playTries = 0
    private(set) static var playError: String?
    static func ensurePlay() {
        guard let g = game, g.mode.s != "play", playTries < 10 else { return }
        playTries += 1
        do { try g.startPlay(); playError = nil } catch { playError = "\(error)"; print("startPlay: \(error)") }
    }
    // what the game is doing, for the screen when the title page never came: mode, ground, title, minimap
    static func status() -> String {
        guard let g = game else { return "no game" }
        let d = jsGlobal["document"]
        func disp(_ id: String) -> String { let e = d.method("getElementById", .str(id)); return e.isNullish ? "none" : e["style"]["display"].s }
        return "mode \(g.mode.s), ground \(g.terr.truthy && g.terrStage().truthy ? "up" : "not up"), title \(disp("ttPage")), minimap \(disp("wmMini")), PLAY tries \(playTries)"
    }
}

@MainActor
final class IslanderJSHost: ObservableObject, PlayInput {
    @Published var hasController = GCController.current != nil
    @Published var problem: String?
    @Published var ui = IslanderJSUI()                 // the page's HTML the app draws (IslanderJSOverlay)
    @Published var miniImage: CGImage?
    @Published var mapImage: CGImage?
    var uiRefs: [String: JS] = [:]
    @Published var animTick = 0                        // counts game frames while a page animation runs: the title page redraws on each
    @Published var hud: [HUDNode] = []               // the rest of the page's fixed HUD (JSPageHUD), drawn by JSHudView
    var hudRefs: [String: JS] = [:]
    var hudImages: [String: CGImage] = [:]           // its 2D canvases' pictures
    var hudSync = 0
    var hudVersions: [String: Int] = [:]
    var hudTouchPrevented = false
    private var uiFrame = 0
    private var animWas = false
    private var titleSeen = false
    @Published var perf = ""
    private var perfStart = CACurrentMediaTime(), perfFrames = 0, perfScript = 0.0, perfDraw = 0.0
    private var perfWork = 0.0, perfMain = 0.0
    // one frame's real times (ms), from the view's draw: shown once a second
    func countFrame(script: Double, draw: Double) {
        perfFrames += 1; perfScript += script; perfDraw += draw
        let now = CACurrentMediaTime(), s = now - perfStart
        guard s >= 1 else { return }
        // workers on their own threads (JSHost.workerThreads): their time is the other cores', shown apart
        let work = JSHost.workerMs - perfWork, n = Double(perfFrames), threads = JSHost.workerThreads
        let busy = (perfScript + perfDraw + (JSHost.workerMainMs - perfMain)) / (s * 1000) * 100
        perf = String(format: "%.0f fps  script %.0f ms  draw %.0f ms  workers %.0f ms%@  main thread %.0f%%",
                      n / s, perfScript / n, perfDraw / n, work / n, threads ? " (own threads)" : "", min(busy, 100)) + "\n" + worldLine() + "\n" + memLine()
        perfStart = now; perfFrames = 0; perfScript = 0; perfDraw = 0; perfWork = JSHost.workerMs; perfMain = JSHost.workerMainMs
    }
    // Van: under load the world vanishes and only the ocean draws. What the terrain is doing then: its pieces drawn of
    // those it has, how many are in the scene, the ground and the player's and camera's heights, and the errors thrown
    private func worldLine() -> String {
        jsInHost += 1; defer { jsInHost -= 1 }     // a readout: what it reads must not leave the game an error
        guard let g = IslanderJSGame.game, g.terr.truthy else { return "terrain: none" }
        let st = g.terrStats, o = g.terr["origin"]
        var inScene = 0
        if case .arr(let ms) = g.scene["meshes"].norm { inScene = ms.a.reduce(0) { $0 + ($1["_ter"].truthy ? 1 : 0) } }
        let px = g.player["pos"][0.0].n, py = g.player["pos"][1.0].n, pz = g.player["pos"][2.0].n
        let ground = g.terr.method("surfaceAt", .num(px + o[0.0].n), .num(pz + o[1.0].n)).n
        let seen = jsTablesLock.run { jsThrowOutSeen }
        let errs = seen.values.reduce(0, +), last = seen.max(by: { $0.value < $1.value })?.key ?? ""
        return String(format: "terrain %.0f of %.0f drawn, %d in scene  ground %.0f m  you %.0f m  camera %.0f m  errors %d%@",
                      st["drawn"].n, st["nodes"].n, inScene, ground, py, g.cam["position"][1.0].n, errs, errs > 0 ? " (\(last.prefix(60)))" : "")
    }
    func frameUI() {
        uiFrame += 1
        // the title page's animations: a redraw each game frame while one runs, and one more when the last ends
        // (TimelineView, paused between animations, did not draw the page at all when it started paused)
        let moving = JSAnim.moving()
        if moving || animWas { animTick &+= 1 }
        animWas = moving
        if uiFrame % 2 == 0 { syncUI() }
        if ui.title { titleSeen = true }
        if uiFrame % 60 == 0 {
            IslanderJSGame.ensurePlay()
            if let e = IslanderJSGame.playError { problem = "PLAY did not start: \(e) (\(IslanderJSGame.status()))" }
            else if !titleSeen && uiFrame >= 60 * 20 && problem == nil { problem = "No title page after 20 s: \(IslanderJSGame.status())" }
            else if titleSeen, problem?.hasPrefix("No title") == true { problem = nil }
        }
    }
    var stick: SIMD2<Float> = .zero, lookStick: SIMD2<Float> = .zero
    var touchJump = false
    private var look = CGSize.zero
    private var keys: [String: Bool] = [:]
    private var watchers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        watchers = [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect].map { n in
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hasController = GCController.current != nil }
            }
        }
        watchers.append(nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            IslanderJSHost.memWarnings += 1; UserDefaults.standard.set(IslanderJSHost.memWarnings, forKey: "ijs_mem_warn")
            JSHost.metal?.purge()
        })
        // in the background iOS may end the app at any time: that is no fault, so it does not count as one
        watchers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in IslanderJSHost.endedCleanly() })
        watchers.append(nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            UserDefaults.standard.set(true, forKey: "ijs_running") })
        // the last session: it ended without leaving through the bar (the app stopped): what its memory was then
        let d = UserDefaults.standard
        if d.bool(forKey: "ijs_running") {
            lastEnd = String(format: "last session stopped unexpectedly: memory %.0f MB (peak %.0f), %d memory warnings",
                             d.double(forKey: "ijs_mem"), d.double(forKey: "ijs_mem_peak"), d.integer(forKey: "ijs_mem_warn"))
        }
        d.set(true, forKey: "ijs_running"); d.set(0.0, forKey: "ijs_mem_peak"); d.set(0, forKey: "ijs_mem_warn")
    }
    // Van: "It also crashes a lot, even when the iPad isn't very hot". The app's memory (what iOS counts against it,
    // phys_footprint), iOS's warnings, and the last session's when it stopped: too much memory, or a fault
    static var memWarnings = 0
    private var lastEnd = "", memPeak = 0.0
    static func footprintMB() -> Double {
        var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return r == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }
    static func endedCleanly() { UserDefaults.standard.set(false, forKey: "ijs_running") }
    private func memLine() -> String {
        let mb = IslanderJSHost.footprintMB(); memPeak = max(memPeak, mb)
        let d = UserDefaults.standard; d.set(mb, forKey: "ijs_mem"); d.set(memPeak, forKey: "ijs_mem_peak")
        // what the game waits on (Van: "when loading planes, there is a long period of time where the processor is
        // doing nothing"): downloads and worker jobs not back yet
        return String(format: "memory %.0f MB (peak %.0f), %d memory warnings  waiting on %d (%d worker jobs)", mb, memPeak, IslanderJSHost.memWarnings,
                      JSHost.inFlight - JSHost.workerOpen, JSHost.workerOpen)
            + (JSHost.metal.map { "\nGPU: " + $0.stats() + ($0.liveStats.isEmpty ? "" : "  " + $0.liveStats) } ?? "")   // what grows (Van: LIVE grew 100 MB a second)
            + cityLine()
            + (lastEnd.isEmpty ? "" : "\n" + lastEnd)
    }
    // what the cities and the terrain hold (build.js cityMemLine): plans, meshes by kind, held while the doors are shut
    private func cityLine() -> String {
        let c = jsGlobal["owBuild"]
        guard !c.isNullish, !c["city"].isNullish, !c["city"]["mem"].isNullish else { return "" }
        let t = c["city"].method("mem").s
        return t.isEmpty || t == "undefined" ? "" : "\n" + t
    }
    deinit { watchers.forEach(NotificationCenter.default.removeObserver) }
    // the web pad's L and R: touch.state.l and r, and mouse buttons 0 and 2 on the canvas (phosphor.js bindBtn)
    var hasLR: Bool { true }
    func lr(_ right: Bool, _ down: Bool) {
        guard let tc = IslanderJSGame.game?.touch, tc.truthy, tc["enabled"].truthy else { return }
        tc["state"][right ? "r" : "l"] = .bool(down)
        tc.method("_mouse", .num(right ? 2 : 0), .bool(down))
    }
    func drag(_ d: CGSize) { look.width += d.width; look.height += d.height }
    // down and up only (no moves: the app turns the view itself, drag above), so the game's own drag-to-look stays still;
    // its tap test (build.js ubHud: up within 14 px and 500 ms of down) and pickRay take the page's coordinates
    func canvasPointer(_ type: String, at p: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let c = jsGlobal["document"].method("getElementById", "view")
        guard !c.isNullish else { return }
        let x = Double(p.x / size.width) * JSHost.viewport.w, y = Double(p.y / size.height) * JSHost.viewport.h
        JSHost.fire(c, type, [("pointerId", 7), ("pointerType", "touch"), ("isPrimary", true), ("button", 0), ("buttons", .num(type == "pointerup" ? 0 : 1)),
                              ("clientX", .num(x)), ("clientY", .num(y))])
        jsReportPending()
    }

    // into the game's TouchControls, as its HTML pad does (phosphor.js makeStick, bindBtn, the canvas drag):
    // state.move (y down) with W A S D past 0.35, state.look as a turn rate, _look as dragged points, Space
    func feed() {
        guard let g = IslanderJSGame.game else { return }
        let tc = g.touch
        guard tc.truthy, tc["enabled"].truthy else { return }
        var move = simd_length(stick) > 0.08 ? stick : .zero, turn = lookStick, jump = touchJump
        if let pad = GCController.current?.extendedGamepad {
            let l = SIMD2(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
            if simd_length(l) > 0.12 { move = l }
            let r = SIMD2(pad.rightThumbstick.xAxis.value, -pad.rightThumbstick.yAxis.value)
            if simd_length(r) > 0.1 { turn = r }
            jump = jump || pad.buttonA.isPressed
        }
        if let kb = GCKeyboard.coalesced?.keyboardInput {
            func k(_ c: GCKeyCode) -> Float { kb.button(forKeyCode: c)?.isPressed == true ? 1 : 0 }
            let kx = k(.keyD) - k(.keyA), ky = k(.keyW) - k(.keyS)
            if kx != 0 || ky != 0 { move = [kx, ky] }
            turn += [k(.rightArrow) - k(.leftArrow), k(.downArrow) - k(.upArrow)]
            jump = jump || k(.spacebar) > 0
        }
        let x = Double(move.x), y = Double(-move.y)
        let st = tc["state"]
        st["move"] = .array([.num(x), .num(y)])
        st["look"] = .array([.num(Double(turn.x)), .num(Double(turn.y))])
        st["jump"] = .bool(jump)
        key(tc, "KeyW", y < -0.35); key(tc, "KeyS", y > 0.35); key(tc, "KeyA", x < -0.35); key(tc, "KeyD", x > 0.35)
        key(tc, "Space", jump)
        if look != .zero {
            let l = tc["_look"]
            l[0.0] = .num(l[0.0].n + Double(look.width)); l[1.0] = .num(l[1.0].n + Double(look.height))
            look = .zero
        }
    }
    private func key(_ tc: JS, _ code: String, _ down: Bool) {
        if (keys[code] ?? false) == down { return }
        keys[code] = down
        tc.method("_key", .str(code), .bool(down))
    }
}

final class IslanderJSDelegate: NSObject, MTKViewDelegate {
    let queue: MTLCommandQueue
    weak var host: IslanderJSHost?
    private let inflight = DispatchSemaphore(value: 3)
    private let started = CACurrentMediaTime()
    init(_ q: MTLCommandQueue, _ h: IslanderJSHost) { queue = q; host = h }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        let t0 = CACurrentMediaTime()
        MainActor.assumeIsolated {
            host?.feed()
            JSHost.frame(now: jsNow())                  // the game's requestAnimationFrame callbacks: it renders into the host
            host?.frameUI()
        }
        let script = (CACurrentMediaTime() - t0) * 1000
        guard let r = MainActor.assumeIsolated({ IslanderJSGame.metal }), !JSHost.lastScene.isNullish,
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        inflight.wait()
        let cmd = queue.makeCommandBuffer()!
        cmd.addCompletedHandler { [inflight] _ in inflight.signal() }
        let t1 = CACurrentMediaTime()
        r.encode(scene: JSHost.lastScene, camera: JSHost.lastCamera, pass: pass, cmd: cmd, size: view.drawableSize,
                 time: Float(CACurrentMediaTime() - started))
        cmd.present(drawable)
        cmd.commit()
        let draw = (CACurrentMediaTime() - t1) * 1000
        MainActor.assumeIsolated { host?.countFrame(script: script, draw: draw) }
    }
}

struct IslanderJSMetalView: UIViewRepresentable {
    let host: IslanderJSHost
    func makeCoordinator() -> Coord { Coord() }
    final class Coord { var d: IslanderJSDelegate? }
    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        guard let dev = v.device, let lib = dev.makeDefaultLibrary(), let q = dev.makeCommandQueue() else { return v }
        v.colorPixelFormat = .bgra8Unorm; v.depthStencilPixelFormat = .depth32Float
        v.preferredFramesPerSecond = 60; v.sampleCount = 4
        v.depthStencilStorageMode = .private          // the water continues the pass after its frame grab: depth must be kept
        v.depthStencilAttachmentTextureUsage = [.renderTarget, .shaderRead]   // LIVE's glow picture and depth of field read it
        let screen = UIScreen.main
        if let p = IslanderJSGame.start(dev, lib, color: v.colorPixelFormat, depth: v.depthStencilPixelFormat, samples: 4,
                                         size: screen.bounds.size, scale: Double(screen.scale)) {
            host.problem = p; return v
        }
        let d = IslanderJSDelegate(q, host); context.coordinator.d = d; v.delegate = d
        return v
    }
    func updateUIView(_ uiView: MTKView, context: Context) {}
}
#endif
