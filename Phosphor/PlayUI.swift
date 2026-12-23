import SwiftUI

// The in-game UI, drawn the way the web player draws it (play.html, creator.html play mode, phosphor.js
// TouchControls, build.js's Islander HUD). Sizes are the web's CSS pixels, which are iOS points.

extension Color {
    init(hex: UInt32, _ a: Double = 1) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: a) }
    // CSS hsl()/hsla(): h degrees, s and l 0...100
    init(hsl h: Double, _ s: Double, _ l: Double, _ a: Double = 1) {
        let S = s / 100, L = l / 100, c = (1 - abs(2 * L - 1)) * S, hp = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
        let x = c * (1 - abs(hp.truncatingRemainder(dividingBy: 2) - 1)), m = L - c / 2
        let (r, g, b): (Double, Double, Double) = hp < 1 ? (c, x, 0) : hp < 2 ? (x, c, 0) : hp < 3 ? (0, c, x) : hp < 4 ? (0, x, c) : hp < 5 ? (x, 0, c) : (c, 0, x)
        self.init(.sRGB, red: r + m, green: g + m, blue: b + m, opacity: a)
    }
}

enum Web {
    // the Phosphor 2 theme the live player resolves to
    static let phos = Color(hex: 0x2ee67d), dim = Color(hex: 0x7fa791), faint = Color(hex: 0xd9ffe9)
    // the touch pad's own hard-coded greens
    static let pad = Color(hex: 0x39ff8b), padDim = Color(hex: 0x1f9d5a)
    // Islander's HUD: dark green glass, white system type, the mint accent
    static let glass = Color(hex: 0x04140a, 0.72), mint = Color(hex: 0x6ff2a0), ink = Color(hex: 0x04140a), bad = Color(hex: 0xff8a7a)
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .monospaced) }
    static func sys(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight) }
}

// The project's card: hue and mark, as play.html picks them (card.hue, else a hash of the name)
struct CardLook {
    var hue: Double, em: String
    init(name: String, card: [String: Any]?) {
        var s: UInt32 = 7
        for ch in name.unicodeScalars { s = s &* 31 &+ UInt32(String(ch).utf16.first ?? 0) }
        hue = (card?["hue"] as? NSNumber)?.doubleValue ?? Double(s % 360)
        em = (card?["em"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "▲"
    }
}

// ---- play.html's top bar: HOME, the title in the project's hue, who made it
struct PlayerBar: View {
    let title: String, by: String?, hue: Double, home: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: home) {
                HStack(spacing: 6) { Image(systemName: "house").font(.system(size: 15)); Text("HOME").font(Web.mono(12)).tracking(12 * 0.14) }
                    .foregroundStyle(Color(hsl: hue, 40, 78, 0.9))
            }.accessibilityLabel("Home")
            Text(title.uppercased()).font(Web.mono(14, .bold)).tracking(14 * 0.14).lineLimit(1)
                .foregroundStyle(Color(hsl: hue, 100, 76)).shadow(color: Color(hsl: hue, 100, 60, 0.6), radius: 6)
            if let by { Text("by " + by).font(Web.mono(11.5)).foregroundStyle(Color(hsl: hue, 30, 74, 0.8)).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(LinearGradient(colors: [Color(hsl: hue, 45, 7), Color(hsl: hue, 45, 4)], startPoint: .top, endPoint: .bottom).ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(hsl: hue, 70, 50, 0.5)).frame(height: 1) }
    }
}

// ---- the `text` block's toast: centered at 16% from the top, gone after 2.6 s
struct WebToast: View {
    let text: String
    var body: some View {
        GeometryReader { g in
            Text(text).font(Web.sys(16)).foregroundStyle(Web.phos).multilineTextAlignment(.center)
                .shadow(color: Color(red: 57 / 255, green: 1, blue: 139 / 255, opacity: 0.6), radius: 5)
                .padding(.horizontal, 22).padding(.vertical, 14)
                .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Web.phos, lineWidth: 1))
                .frame(maxWidth: g.size.width * 0.8)
                .position(x: g.size.width / 2, y: g.size.height * 0.16 + 30)
        }.allowsHitTesting(false)
    }
}

// ---- the crosshair: a "+" in the theme green
struct Crosshair: View {
    var body: some View { Text("+").font(Web.sys(18)).foregroundStyle(Web.phos).allowsHitTesting(false) }
}

// ---- game over: the card in the project's hue
struct GameOverCard: View {
    let look: CardLook, again: () -> Void, home: () -> Void
    var body: some View {
        let h = look.hue
        VStack(spacing: 0) {
            Text(look.em).font(.system(size: 44)).foregroundStyle(Color(hsl: h, 100, 76)).shadow(color: Color(hsl: h, 100, 70), radius: 12).padding(.bottom, 8)
            Text("GAME OVER").font(Web.sys(22)).tracking(22 * 0.3).foregroundStyle(Color(hsl: h, 100, 76))
                .shadow(color: Color(hsl: h, 100, 60, 0.7), radius: 8).padding(.bottom, 20)
            Button(action: again) {
                HStack(spacing: 8) { Image(systemName: "arrow.clockwise"); Text("PLAY AGAIN") }
                    .font(Web.sys(13, .bold)).tracking(13 * 0.2).foregroundStyle(Color(hsl: h, 100, 78))
                    .frame(maxWidth: .infinity).padding(.vertical, 12).padding(.horizontal, 18)
                    .background(Color(hsl: h, 100, 60, 0.15), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(hsl: h, 100, 62), lineWidth: 1))
            }
            Button(action: home) {
                HStack(spacing: 6) { Image(systemName: "house").font(.system(size: 13)); Text("HOME") }
                    .font(Web.sys(11.5)).tracking(11.5 * 0.14).foregroundStyle(Color(hsl: h, 35, 75, 0.8))
            }.padding(.top, 12)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.vertical, 34).padding(.horizontal, 46)
        .background(
            ZStack {
                Color(hsl: h, 50, 7)
                RadialGradient(colors: [Color(hsl: h, 100, 55, 0.25), .clear], center: .top, startRadius: 0, endRadius: 170)
            }.clipShape(RoundedRectangle(cornerRadius: 18)))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color(hsl: h, 80, 55, 0.7), lineWidth: 1))
        .shadow(color: Color(hsl: h, 100, 60, 0.35), radius: 23)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.82))
    }
}

// ---- phosphor.js TouchControls: a MOVE stick bottom left, a LOOK stick bottom right, SPACE between, drag
// anywhere else to look; the TOUCH CONTROLS and STICKS chips bottom left. Sticks are fixed rings (128) whose
// knob follows the thumb from where it went down, clamped to 52 points.
protocol PlayInput: ObservableObject {
    var stick: SIMD2<Float> { get set }          // move, -1...1, y up
    var lookStick: SIMD2<Float> { get set }      // look as a turn rate, -1...1, y down
    var touchJump: Bool { get set }
    func drag(_ d: CGSize)
    var hasLR: Bool { get }                       // the web pad's L and R (the translated game: mouse buttons 0 and 2)
    func lr(_ right: Bool, _ down: Bool)
    // a finger down and up on the view (not on a control), where it touched: the translated game gets them as pointer
    // events on its canvas, as a browser on a touch screen sends them (a tap on a cockpit switch is a click there)
    func canvasPointer(_ type: String, at p: CGPoint, in size: CGSize)
}

extension PlayInput {
    var hasLR: Bool { false }
    func lr(_ right: Bool, _ down: Bool) {}
    func canvasPointer(_ type: String, at p: CGPoint, in size: CGSize) {}
}

struct TouchControls<H: PlayInput>: View {
    @ObservedObject var host: H
    @AppStorage("ph_tc_on") private var on = true
    @AppStorage("ph_tc_swap") private var swap = false
    @State private var lastLook: CGSize = .zero
    @State private var pressing = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                // drag to look: everything that is not a control
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        if !pressing { pressing = true; host.canvasPointer("pointerdown", at: v.startLocation, in: geo.size) }
                        host.drag(CGSize(width: v.translation.width - lastLook.width, height: v.translation.height - lastLook.height))
                        lastLook = v.translation
                    }.onEnded { v in
                        lastLook = .zero
                        if pressing { pressing = false; host.canvasPointer("pointerup", at: v.location, in: geo.size) }
                    })
                if on {
                    Stick(label: swap ? "LOOK" : "MOVE") { swap ? (host.lookStick = [$0.x, $0.y]) : (host.stick = [$0.x, -$0.y]) }
                        .position(x: 26 + 64, y: geo.size.height - 56 - 64)
                    Stick(label: swap ? "MOVE" : "LOOK") { swap ? (host.stick = [$0.x, -$0.y]) : (host.lookStick = [$0.x, $0.y]) }
                        .position(x: geo.size.width - 26 - 64, y: geo.size.height - 56 - 64)
                    PadButton(label: "SPACE", size: 84) { host.touchJump = $0 }
                        .position(x: geo.size.width - 172 - 42, y: geo.size.height - 60 - 42)
                    if host.hasLR {                       // .ph-l right 196 bottom 162, .ph-r right 128 bottom 196, 58 across
                        PadButton(label: "L", size: 58) { host.lr(false, $0) }.position(x: geo.size.width - 196 - 29, y: geo.size.height - 162 - 29)
                        PadButton(label: "R", size: 58) { host.lr(true, $0) }.position(x: geo.size.width - 128 - 29, y: geo.size.height - 196 - 29)
                    }
                }
                Chip(text: (on ? "☑ " : "☐ ") + "TOUCH CONTROLS") { on.toggle(); host.stick = .zero; host.lookStick = .zero; host.touchJump = false }
                    .padding(.leading, 14).padding(.bottom, 12)
                if on { Chip(text: "⇄ STICKS") { swap.toggle(); host.stick = .zero; host.lookStick = .zero }.padding(.leading, 196).padding(.bottom, 12) }
            }
        }.ignoresSafeArea()
    }

    private struct Stick: View {
        let label: String, set: (SIMD2<Float>) -> Void
        @State private var knob: CGSize = .zero
        var body: some View {
            ZStack {
                Circle().fill(Color(red: 0, green: 20 / 255, blue: 10 / 255, opacity: 0.35))
                    .overlay(Circle().stroke(Web.padDim, lineWidth: 1))
                    .overlay(Circle().stroke(Web.pad.opacity(0.10), lineWidth: 14).blur(radius: 10).clipShape(Circle()))
                Text(label).font(Web.mono(10)).tracking(3).foregroundStyle(Web.padDim)
                Circle().fill(Web.pad.opacity(0.22)).overlay(Circle().stroke(Web.pad, lineWidth: 1))
                    .shadow(color: Web.pad.opacity(0.35), radius: 9)
                    .frame(width: 54, height: 54).offset(knob)
            }
            .frame(width: 128, height: 128).contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                var d = v.translation; let r: CGFloat = 52, l = hypot(d.width, d.height)
                if l > r { d.width *= r / l; d.height *= r / l }
                knob = d; set([Float(d.width / r), Float(d.height / r)])
            }.onEnded { _ in knob = .zero; set(.zero) })
        }
    }
    private struct PadButton: View {
        let label: String, size: CGFloat, set: (Bool) -> Void
        @State private var down = false
        @State private var since = Date.distantPast
        @State private var press = 0
        // a press is held at least this long: near the screen's edge iOS can hold a short tap back and send its down
        // and up together, and the game, which reads its keys once a frame, never saw it (SPACE only jumped while a
        // finger was already on a stick, when iOS does not hold touches back)
        var minHold: Double { 0.12 }
        var body: some View {
            Text(label).font(Web.mono(13)).tracking(13 * 0.12).foregroundStyle(Web.pad).shadow(color: Web.pad.opacity(0.5), radius: 4)
                .frame(width: size, height: size)
                .background(down ? Web.pad.opacity(0.3) : Color(red: 0, green: 20 / 255, blue: 10 / 255, opacity: 0.4), in: Circle())
                .overlay(Circle().stroke(Web.pad, lineWidth: 1))
                .contentShape(Circle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                    if !down { down = true; since = Date(); press += 1; set(true) }
                }.onEnded { _ in
                    down = false
                    let mine = press, left = minHold - Date().timeIntervalSince(since)
                    if left <= 0 { set(false) } else { DispatchQueue.main.asyncAfter(deadline: .now() + left) { if press == mine && !down { set(false) } } }
                })
                .accessibilityLabel(label == "SPACE" ? "Jump" : label)
        }
    }
    private struct Chip: View {
        let text: String, tap: () -> Void
        var body: some View {
            Button(action: tap) {
                Text(text).font(Web.mono(12)).tracking(12 * 0.18).foregroundStyle(Web.pad)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .background(Color.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Web.padDim, lineWidth: 1))
            }
        }
    }
}

// ---- Islander's HUD pieces (build.js): the dark glass panel and the white buttons of the right column
struct OwGlass: ViewModifier {
    var radius: CGFloat = 9
    func body(content: Content) -> some View {
        content.foregroundStyle(.white).background(Web.glass, in: RoundedRectangle(cornerRadius: radius)).shadow(color: .black.opacity(0.35), radius: 5, y: 2)
    }
}
extension View { func owGlass(_ radius: CGFloat = 9) -> some View { modifier(OwGlass(radius: radius)) } }

struct OwButton: View {
    let label: String; var on = false; let tap: () -> Void
    var body: some View {
        Button(action: tap) {
            Text(label).font(Web.sys(13, .heavy)).tracking(13 * 0.06).foregroundStyle(Web.ink)
                .padding(.horizontal, 16).padding(.vertical, 11)
                .background(on ? Web.mint : .white, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
        }
    }
}
// a button that is held (Up / Down while flying)
struct OwHold: View {
    let label: String, set: (Bool) -> Void
    @State private var down = false
    var body: some View {
        Text(label).font(Web.sys(13, .heavy)).tracking(13 * 0.06).foregroundStyle(Web.ink)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(down ? Web.mint : .white, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !down { down = true; set(true) } }.onEnded { _ in down = false; set(false) })
    }
}
