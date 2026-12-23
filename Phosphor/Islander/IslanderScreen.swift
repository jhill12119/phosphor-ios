import GameController
import MetalKit
import SwiftUI

// Islander in the app: the Metal view, the touch sticks, the clock and the walk / fly switch.
struct IslanderScreen: View {
    let close: () -> Void
    @StateObject private var host = IslanderHost()

    var body: some View {
        VStack(spacing: 0) {
            PlayerBar(title: "Islander", by: "Van Hill", hue: 150, home: close)
            ZStack(alignment: .topLeading) {
                IslanderMetalView(host: host)
                Crosshair().frame(maxWidth: .infinity, maxHeight: .infinity)
                if !host.hasController { TouchControls(host: host) }
                // build.js's clock (left, under the bar) and the white buttons of the right column
                Text(host.clock).font(Web.sys(13, .bold).monospacedDigit()).tracking(13 * 0.04)
                    .padding(.horizontal, 10).padding(.vertical, 5).owGlass(9)
                    .padding(.leading, 12).padding(.top, 14)
                VStack(alignment: .trailing, spacing: 10) {
                    OwButton(label: host.flying ? "WALK" : "FLY", on: host.flying) { host.toggleFly() }
                    if host.flying && !host.hasController {
                        OwHold(label: "UP") { host.up = $0 }
                        OwHold(label: "DOWN") { host.down = $0 }
                    }
                }.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 12).padding(.top, 60)
            }.ignoresSafeArea(edges: .bottom)
        }
        .background(Color.black)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)   // the pad's touches by the edges reach it at once, not held back for iOS's swipes
        .onDisappear { host.stop() }
    }
}

@MainActor
final class IslanderHost: ObservableObject, PlayInput {
    @Published var clock = "9:00 AM"
    @Published var flying = false
    @Published var hasController = GCController.current != nil
    var stick: SIMD2<Float> = .zero, lookStick: SIMD2<Float> = .zero
    var touchJump = false
    var up = false, down = false
    let world = IslanderWorld()
    private var watchers: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        watchers = [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect].map { n in
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hasController = GCController.current != nil }
            }
        }
    }
    func stop() { watchers.forEach(NotificationCenter.default.removeObserver); watchers = [] }
    func drag(_ d: CGSize) { world.player.lookDrag += [Float(d.width), Float(d.height)] }
    func toggleFly() { flying.toggle(); world.player.flying = flying; world.player.vel = .zero }

    // the render loop: input, then the world
    func frame(_ dt: Double) {
        let p = world.player
        var move = simd_length(stick) > 0.08 ? stick : .zero, look = lookStick, jump = touchJump || up, dn = down
        if let pad = GCController.current?.extendedGamepad {
            let l = SIMD2(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
            if simd_length(l) > 0.12 { move = l }
            let r = SIMD2(pad.rightThumbstick.xAxis.value, -pad.rightThumbstick.yAxis.value)
            if simd_length(r) > 0.1 { look = r }
            jump = jump || pad.buttonA.isPressed; dn = dn || pad.buttonB.isPressed
        }
        if let kb = GCKeyboard.coalesced?.keyboardInput {
            func k(_ c: GCKeyCode) -> Float { kb.button(forKeyCode: c)?.isPressed == true ? 1 : 0 }
            let kx = k(.keyD) - k(.keyA), ky = k(.keyW) - k(.keyS)
            if kx != 0 || ky != 0 { move = [kx, ky] }
            look += [k(.rightArrow) - k(.leftArrow), k(.downArrow) - k(.upArrow)]
            jump = jump || k(.spacebar) > 0; dn = dn || k(.leftShift) > 0
        }
        p.move = move; p.lookRate = look; p.jump = jump; p.down = dn
        world.play(dt)
        let h = world.hour, hh = Int(h), mm = Int((h - Float(hh)) * 60)
        let c = "\((hh + 11) % 12 + 1):\(mm < 10 ? "0" : "")\(mm) \(hh < 12 ? "AM" : "PM")"
        if c != clock { clock = c }
    }
}

final class IslanderDelegate: NSObject, MTKViewDelegate {
    let r: IslanderRenderer, queue: MTLCommandQueue
    weak var host: IslanderHost?
    private var last = CACurrentMediaTime()
    private let started = CACurrentMediaTime()
    private let inflight = DispatchSemaphore(value: 3)
    init(_ r: IslanderRenderer, _ q: MTLCommandQueue, _ h: IslanderHost) { self.r = r; queue = q; host = h }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    func draw(in view: MTKView) {
        let now = CACurrentMediaTime(), dt = now - last; last = now
        guard let host = host else { return }
        MainActor.assumeIsolated { host.frame(dt) }
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { return }
        inflight.wait()
        let cmd = queue.makeCommandBuffer()!
        cmd.addCompletedHandler { [inflight] _ in inflight.signal() }
        MainActor.assumeIsolated { r.encode(host.world, pass: pass, size: view.drawableSize, cmd: cmd, time: Float(now - started)) }
        cmd.present(drawable)
        cmd.commit()
    }
}

struct IslanderMetalView: UIViewRepresentable {
    let host: IslanderHost
    func makeCoordinator() -> Coord { Coord() }
    final class Coord { var d: IslanderDelegate? }
    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        guard let dev = v.device, let lib = dev.makeDefaultLibrary(), let q = dev.makeCommandQueue() else { return v }
        v.colorPixelFormat = .bgra8Unorm; v.depthStencilPixelFormat = .depth32Float
        v.preferredFramesPerSecond = 60; v.sampleCount = 4
        v.depthStencilStorageMode = .private          // the water continues the pass after its frame grab: depth must be kept
        if let r = IslanderRenderer(device: dev, library: lib, color: v.colorPixelFormat, depth: v.depthStencilPixelFormat, samples: 4,
                                    textures: Bundle.main.resourceURL) {
            let d = IslanderDelegate(r, q, host); context.coordinator.d = d; v.delegate = d
        }
        return v
    }
    func updateUIView(_ uiView: MTKView, context: Context) {}
}
