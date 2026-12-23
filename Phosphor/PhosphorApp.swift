import GameController
import MetalKit
import SwiftUI

// Phosphor for iPad and iPhone: sign in with the VHproduct account, pick one of your projects, play it.

@main
struct PhosphorApp: App {
    @StateObject private var account = Account()
    var body: some Scene {
        WindowGroup {
            Root().environmentObject(account)
                .onOpenURL { _ in }                 // phosphorvh: is caught by the sign-in window itself
        }
    }
}

struct Root: View {
    @EnvironmentObject var account: Account
    var body: some View {
        if account.signedIn { ProjectsView() } else { SignInView() }
    }
}

struct SignInView: View {
    @EnvironmentObject var account: Account
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("Phosphor").font(.system(size: 44, weight: .bold))
            Text("Play your Phosphor projects.").font(.title3).foregroundStyle(.secondary)
            Spacer()
            Button { account.signIn() } label: {
                Text("Sign in").font(.headline).frame(maxWidth: 360).padding(.vertical, 14)
            }.buttonStyle(.borderedProminent)
            Button("Create account") { account.signIn(register: true) }
            if let e = account.error { Text(e).foregroundStyle(.red).font(.footnote) }
            Text("Uses your VHproduct account.").font(.footnote).foregroundStyle(.secondary).padding(.bottom, 30)
        }.padding()
    }
}

struct DriveItem: Decodable, Identifiable {
    let id: Int; let pid: String; let name: String?; let stages: Int?; let objects: Int?
}
struct DriveList: Decodable { let projects: [DriveItem] }

struct ProjectsView: View {
    @EnvironmentObject var account: Account
    @State private var items: [DriveItem] = []
    @State private var loading = true
    @State private var problem: String?
    @State private var playing: Playing?
    @State private var opening: String?
    @State private var islander = false
    @AppStorage("islander_translated") private var islanderJS = true   // in a translated build, the web game translated to Swift; off: the hand port

    var body: some View {
        NavigationStack {
            List {
                Section("Games") {
                    Button { islander = true } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Islander").font(.headline)
                                Text(islanderTranslated ? "The web game, translated to Swift (test)" : "The open world: islands, forests and lakes")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "play.fill").foregroundStyle(.tint)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    #if ISLANDER_JS
                    .contextMenu {
                        Toggle("Play the translated web game", isOn: $islanderJS)
                    }
                    #endif
                }
                if let p = problem { Text(p).foregroundStyle(.red) }
                if !loading && items.isEmpty && problem == nil {
                    Text("No projects yet. Make one in the Phosphor editor on the web, and it shows up here.").foregroundStyle(.secondary)
                }
                ForEach(items) { it in
                    Button { open(it) } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(it.name?.isEmpty == false ? it.name! : "Untitled").font(.headline)
                                Text(summary(it)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if opening == it.pid { ProgressView() } else { Image(systemName: "play.fill").foregroundStyle(.tint) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(opening != nil)
                }
            }
            .overlay { if loading { ProgressView() } }
            .navigationTitle("Your projects")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if let me = account.me { Text("Signed in as \(me.username)") }
                        Button("Sign out", role: .destructive) { account.signOut() }
                    } label: { Image(systemName: "person.crop.circle") }
                }
            }
            .refreshable { await load() }
            .task { await account.loadMe(); await load() }
        }
        .fullScreenCover(isPresented: $islander) {
            #if ISLANDER_JS
            if islanderJS { IslanderJSScreen { islander = false } } else { IslanderScreen { islander = false } }
            #else
            IslanderScreen { islander = false }
            #endif
        }
        .fullScreenCover(item: $playing) { p in
            PlayerScreen(project: p.project) { playing = nil }
        }
    }

    private var islanderTranslated: Bool {
        #if ISLANDER_JS
        return islanderJS
        #else
        return false
        #endif
    }

    private func summary(_ it: DriveItem) -> String {
        let s = it.stages ?? 1, o = it.objects ?? 0
        return "\(s) stage\(s == 1 ? "" : "s"), \(o) object\(o == 1 ? "" : "s")"
    }

    private func load() async {
        loading = true; defer { loading = false }
        do { items = (try await account.get("/api/phosphor/drive") as DriveList).projects; problem = nil }
        catch Api.Failure.signedOut { account.signOut() }
        catch { problem = "Your projects did not load. \(error.localizedDescription)" }
    }

    private func open(_ it: DriveItem) {
        opening = it.pid
        Task {
            defer { opening = nil }
            do {
                let d = try await account.data("/api/phosphor/drive/" + (it.pid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? it.pid))
                guard let top = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw Api.Failure.http(0, "Unreadable project.") }
                var data = top["data"]
                if let s = data as? String { data = try JSONSerialization.jsonObject(with: Data(s.utf8)) }
                guard let json = data as? [String: Any] else { throw Api.Failure.http(0, "This project has no data.") }
                playing = Playing(project: try Project(json: json, name: it.name ?? "Untitled"))
            } catch { problem = "That project did not open. \(error.localizedDescription)" }
        }
    }
}

struct Playing: Identifiable { let id = UUID(); let project: Project }

// ---- the player, as the web's play.html: the bar on top, the game under it, the touch pad, toast and game over
struct PlayerScreen: View {
    let project: Project
    let close: () -> Void
    @StateObject private var host = GameHost()

    var body: some View {
        let look = CardLook(name: project.name, card: project.card)
        VStack(spacing: 0) {
            PlayerBar(title: project.name, by: nil, hue: look.hue, home: close)
            ZStack {
                MetalView(host: host)
                Crosshair()
                if !host.hasController { TouchControls(host: host) }
                if let t = host.toast { WebToast(text: t) }
                if host.gameOver { GameOverCard(look: look, again: { host.restart() }, home: close) }
            }.ignoresSafeArea(edges: .bottom)
        }
        .background(Color.black)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .defersSystemGestures(on: .all)   // the pad's touches by the edges reach it at once, not held back for iOS's swipes
        .onAppear { host.start(project) }
        .onDisappear { host.stop() }
    }
}

@MainActor
final class GameHost: ObservableObject {
    @Published var toast: String?
    @Published var stageName = ""
    @Published var gameOver = false
    @Published var hasController = GCController.current != nil
    var game: Game?
    var renderer: Renderer?
    private var project: Project?
    private var toastTask: Task<Void, Never>?
    private var watchers: [NSObjectProtocol] = []

    // touch input, read every frame
    var stick: SIMD2<Float> = .zero, lookStick: SIMD2<Float> = .zero
    var touchJump = false

    func start(_ p: Project) {
        project = p
        let g = Game(project: p)
        g.toast = { [weak self] m in Task { @MainActor in self?.show(m) } }
        g.stageChanged = { [weak self, weak g] in Task { @MainActor in self?.stageName = g?.stage.name ?? "" } }
        g.over = { [weak self] in Task { @MainActor in self?.gameOver = true } }
        stageName = g.stage.name
        game = g; renderer?.game = g
        let nc = NotificationCenter.default
        watchers = [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect].map { n in
            nc.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hasController = GCController.current != nil }
            }
        }
    }

    func restart() { gameOver = false; if let p = project { start(p) } }
    func stop() { renderer?.game = nil; watchers.forEach(NotificationCenter.default.removeObserver); watchers = [] }

    // the web toast simply appears and is gone after 2.6 s; a new one replaces it
    private func show(_ m: String) {
        toast = m
        toastTask?.cancel()
        toastTask = Task { try? await Task.sleep(nanoseconds: 2_600_000_000); if !Task.isCancelled { toast = nil } }
    }

    // called on the render loop, before the game ticks
    func feed() {
        guard let g = game else { return }
        if gameOver { g.move = .zero; g.lookRate = .zero; g.jump = false; return }
        // the web's 0.08 dead zone on the move stick
        var move = simd_length(stick) > 0.08 ? stick : .zero, look = lookStick, jump = touchJump
        if let pad = GCController.current?.extendedGamepad {
            let l = SIMD2(pad.leftThumbstick.xAxis.value, pad.leftThumbstick.yAxis.value)
            if simd_length(l) > 0.12 { move = l }
            let r = SIMD2(pad.rightThumbstick.xAxis.value, -pad.rightThumbstick.yAxis.value)
            if simd_length(r) > 0.1 { look = r }
            jump = jump || pad.buttonA.isPressed
        }
        if let kb = GCKeyboard.coalesced?.keyboardInput {
            func k(_ c: GCKeyCode) -> Float { kb.button(forKeyCode: c)?.isPressed == true ? 1 : 0 }
            let kx = k(.keyD) - k(.keyA), ky = k(.keyW) - k(.keyS)
            if kx != 0 || ky != 0 { move = [kx, ky] }
            look += [k(.rightArrow) - k(.leftArrow), k(.downArrow) - k(.upArrow)]
            jump = jump || k(.spacebar) > 0
        }
        g.move = move; g.lookRate = look; g.jump = jump
    }

    func drag(_ d: CGSize) { game?.lookDrag += [Float(d.width), Float(d.height)] }
}

final class FedRenderer: NSObject, MTKViewDelegate {
    let inner: Renderer; weak var host: GameHost?
    init(_ r: Renderer, _ h: GameHost) { inner = r; host = h }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { inner.mtkView(view, drawableSizeWillChange: size) }
    func draw(in view: MTKView) { MainActor.assumeIsolated { host?.feed() }; inner.draw(in: view) }
}

struct MetalView: UIViewRepresentable {
    let host: GameHost
    func makeCoordinator() -> Coord { Coord() }
    final class Coord { var fed: FedRenderer? }
    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        if let r = Renderer(view: v, token: { Keychain.read() }) {
            r.game = host.game; host.renderer = r
            let f = FedRenderer(r, host); context.coordinator.fed = f; v.delegate = f
        }
        return v
    }
    func updateUIView(_ uiView: MTKView, context: Context) {}
}

extension GameHost: PlayInput {}
