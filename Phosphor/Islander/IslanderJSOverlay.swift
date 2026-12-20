#if ISLANDER_JS
import SwiftUI
import UIKit

// The web game's own HTML over the 3D view, drawn by the app: the minimap and its MAP button, the world map (worldmap.js),
// and the title page with its OPTIONS (build.js ttBuild). The game's code runs them as on the web: the app reads what it
// put in its page (which parts are shown, their text, the canvases it drew) once a frame, and sends taps back to the
// same elements as clicks and pointer events (JSHost.fire). Sizes and places follow the page's CSS.
struct JSBtn: Equatable, Identifiable {
    let id: String              // the key of its element in IslanderJSUI.refs
    let label: String
    var small = ""
    var disabled = false
    var on = false
    var cls = ""
    var image: String?
}

struct IslanderJSUI: Equatable {
    var mini = false, miniBtn = false, miniVersion = -1
    var map = false, mapVersion = -1, mapTitle = "", mapHint = "", mapPick = false
    var mapPicks: [JSBtn] = [], panelTitle = "", panel: [JSBtn] = []
    var title = false, menu = false, opts = false, pick = false, dim = false
    var h1 = "", menuBtns: [JSBtn] = [], by = ""
    var spText = "", optBtns: [String: JSBtn] = [:], mcText = "", mcBtns: [JSBtn] = []
    var bart: [JSBtn] = [], bartValue = "", rpText = "", r0 = true, r1 = false
    var pickH = "", pickP = "", cards: [JSBtn] = [], det: [JSBtn] = [], detText = "", pplay = false
    var black = false, blackOpacity = 0.0, blackText = ""
    var bg: String?
}

@MainActor
extension IslanderJSHost {
    private static let base = "https://dev.aqua-studios.com"
    static func url(_ s: String) -> URL? { s.hasPrefix("http") ? URL(string: s) : URL(string: base + (s.hasPrefix("/") ? s : "/" + s)) }

    // what the page shows now; the pictures of the two map canvases when they changed
    func syncUI() {
        let d = jsGlobal["document"]
        func byId(_ id: String) -> JS { d.method("getElementById", .str(id)) }
        func q(_ r: JS, _ s: String) -> JS { r.isNullish ? .null : r.method("querySelector", .str(s)) }
        func qa(_ r: JS, _ s: String) -> [JS] { if !r.isNullish, case .arr(let l) = r.method("querySelectorAll", .str(s)) { return l.a }; return [] }
        func kids(_ e: JS) -> [JS] { if case .arr(let l) = e["children"] { return l.a }; return [] }
        func disp(_ e: JS) -> String { e.isNullish ? "none" : e["style"]["display"].s }
        func shown(_ e: JS) -> Bool { !e.isNullish && disp(e) != "none" && !e["hidden"].truthy }
        func text(_ e: JS) -> String { ([e["textContent"].s] + kids(e).map(text)).filter { !$0.isEmpty }.joined(separator: " ") }
        var refs: [String: JS] = [:]
        func btn(_ key: String, _ e: JS, label: String? = nil) -> JSBtn {
            refs[key] = e
            var b = JSBtn(id: key, label: label ?? e["textContent"].s, disabled: e["disabled"].truthy,
                          on: e["classList"].method("contains", "on").truthy, cls: e["className"].s)
            if let sm = kids(e).first(where: { $0["tagName"].s == "SMALL" }) { b.small = text(sm) }
            if let im = kids(e).first(where: { $0["classList"].method("contains", "ttImg").truthy }) { b.image = Self.cssURL(im["style"]["backgroundImage"].s) }
            return b
        }
        var u = IslanderJSUI()
        // the minimap and its button
        let mini = byId("wmMini"), miniBtn = byId("wmMiniBtn"), box = byId("wmMap")
        u.mini = disp(mini) == "block"; u.miniBtn = disp(miniBtn) == "block"
        if u.miniBtn { refs["miniBtn"] = miniBtn }
        if u.mini, let v = JSCanvas.version(of: mini) { u.miniVersion = v; if v != ui.miniVersion { miniImage = JSCanvas.image(of: mini)?.0 } }
        // the world map
        u.map = disp(box) == "block"
        if u.map {
            let big = q(box, "canvas"); refs["big"] = big
            if let v = JSCanvas.version(of: big) { u.mapVersion = v; if v != ui.mapVersion { mapImage = JSCanvas.image(of: big)?.0 } }
            u.mapTitle = q(box, "#wmTop b")["textContent"].s; u.mapHint = q(box, "#wmHint")["textContent"].s
            u.mapPick = box["classList"].method("contains", "pick").truthy
            u.mapPicks = kids(q(box, "#wmPk")).enumerated().map { btn("pk\($0.offset)", $0.element) }
            refs["me"] = q(box, "[data-me]"); refs["x"] = q(box, "[data-x]")
            let panel = kids(q(box, "#wmPanel"))
            u.panelTitle = panel.first { $0["tagName"].s == "I" }?["textContent"].s ?? ""
            u.panel = panel.filter { $0["tagName"].s == "BUTTON" }.enumerated().map { btn("pn\($0.offset)", $0.element) }
        }
        // the title page
        let tt = byId("ttPage")
        u.title = disp(tt) == "block"
        if u.title {
            u.menu = shown(q(tt, ".ttWrap")); u.opts = disp(q(tt, ".ttOpt")) == "block"
            let pk = q(tt, ".ttPick"); u.pick = disp(pk) != "none" && !disp(pk).isEmpty
            u.dim = q(tt, ".ttDim")["classList"].method("contains", "on").truthy
            u.h1 = q(tt, "h1")["textContent"].s
            u.menuBtns = qa(tt, ".ttCol button").enumerated().map { btn("m\($0.offset)", $0.element) }
            let by = q(tt, ".ttBy a"); u.by = by["textContent"].s
            u.bg = Self.cssURL(q(tt, ".ttBg")["style"]["backgroundImage"].s) ?? "/editor/3-world/title/islander-bg.jpg"
            if u.opts {
                u.spText = q(tt, "[data-sp]")["textContent"].s
                for k in ["pick", "def", "bdg", "reset", "no", "yes", "back"] {
                    let e = q(tt, "[data-\(k)]"); if shown(e) { u.optBtns[k] = btn("o" + k, e) }
                }
                u.mcText = text(q(tt, "[data-mcp]"))
                u.mcBtns = kids(q(tt, "[data-mcb]")).filter(shown).enumerated().map { btn("mc\($0.offset)", $0.element) }
                let sel = q(tt, "[data-bds]"); refs["bds"] = sel
                u.bart = kids(sel).enumerated().map { JSBtn(id: $0.element["value"].s, label: $0.element["textContent"].s) }
                u.bartValue = sel["value"].s.isEmpty ? (u.bart.first?.id ?? "") : sel["value"].s
                u.rpText = q(tt, "[data-rp]")["textContent"].s
                u.r0 = shown(q(tt, "[data-r0]")); u.r1 = shown(q(tt, "[data-r1]"))
            }
            if u.pick {
                u.pickH = q(tt, "[data-ph]")["textContent"].s; u.pickP = q(tt, "[data-pp]")["textContent"].s
                let g = q(tt, "[data-pg]"), dd = q(tt, "[data-pd]")
                if shown(g) { u.cards = kids(g).enumerated().map { btn("c\($0.offset)", $0.element, label: $0.element["textContent"].s) } }
                if disp(dd) == "block" {
                    u.det = qa(dd, "figure").enumerated().map { i, f in
                        var b = JSBtn(id: "f\(i)", label: q(f, "figcaption")["textContent"].s, small: text(q(f, "small")))
                        b.image = Self.cssURL(q(f, ".ttImg")["style"]["backgroundImage"].s); return b
                    }
                    u.detText = qa(dd, ".ttBlurb").map(text).joined(separator: "\n\n")
                }
                let pp = q(tt, "[data-pplay]"); u.pplay = shown(pp); refs["pplay"] = pp; refs["pback"] = q(tt, "[data-pback]")
            }
        }
        let bl = byId("ttBlack")
        u.black = disp(bl) == "block"
        if u.black { let o = bl["style"]["opacity"]; u.blackOpacity = o.isNullish || o.s.isEmpty ? 1 : o.n; u.blackText = text(bl) }
        uiRefs = refs
        if u != ui { ui = u }
    }
    static func cssURL(_ s: String) -> String? {
        guard let a = s.range(of: "url("), let b = s.range(of: ")", range: a.upperBound..<s.endIndex) else { return nil }
        return s[a.upperBound..<b.lowerBound].trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
    }

    // a tap on one of the page's buttons: a click on its element, which bubbles as in a browser
    func click(_ key: String) {
        guard let e = uiRefs[key], !e.isNullish, !e["disabled"].truthy else { return }
        JSHost.fire(e, "click", [("button", 0)])
        syncUI()
    }
    func selectBart(_ v: String) { if let s = uiRefs["bds"] { s["value"] = .str(v); JSHost.fire(s, "change"); syncUI() } }
    // a touch on the world map: a pointer event on its canvas, in the page's coordinates
    func pointer(_ type: String, id: Int, at p: CGPoint, in size: CGSize) {
        guard let big = uiRefs["big"], size.width > 0, size.height > 0 else { return }
        let x = Double(p.x / size.width) * JSHost.viewport.w, y = Double(p.y / size.height) * JSHost.viewport.h
        JSHost.fire(big, type, [("pointerId", .num(Double(id))), ("clientX", .num(x)), ("clientY", .num(y)), ("pointerType", "touch"),
                                ("isPrimary", .bool(id == 1)), ("buttons", .num(type == "pointerup" ? 0 : 1))])
    }
}

struct IslanderJSOverlay: View {
    @ObservedObject var host: IslanderJSHost
    var body: some View {
        let u = host.ui
        GeometryReader { geo in
            let narrow = geo.size.width <= 500, R: CGFloat = narrow ? 116 : 150
            ZStack(alignment: .topLeading) {
                if u.mini {
                    Group {
                        if let im = host.miniImage { Image(decorative: im, scale: 1).resizable().interpolation(.high) } else { Color(red: 0.106, green: 0.165, blue: 0.133) }
                    }
                    .frame(width: R, height: R).clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 2))
                    .shadow(color: .black.opacity(0.45), radius: 5, y: 2)
                    .offset(x: 12, y: 62).allowsHitTesting(false)
                }
                if u.miniBtn {
                    Button { host.click("miniBtn") } label: {
                        Text("MAP").font(.system(size: 13, weight: .bold)).tracking(1.04).foregroundStyle(Color(red: 0.016, green: 0.078, blue: 0.039))
                            .frame(width: R).padding(.vertical, 8).background(Color.white, in: RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).offset(x: 12, y: narrow ? 186 : 220)
                }
                if u.title { IslanderJSTitle(host: host, u: u, size: geo.size) }
                if u.black {
                    ZStack(alignment: .bottom) {
                        Color.black
                        if !u.blackText.isEmpty { Text(u.blackText).font(.system(size: 14, weight: .bold)).tracking(2.8).foregroundStyle(.white.opacity(0.75)).padding(.bottom, geo.size.height * 0.12) }
                    }.opacity(u.blackOpacity).animation(.easeInOut(duration: 1.2), value: u.blackOpacity).allowsHitTesting(false)
                }
                if u.map { IslanderJSMap(host: host, u: u, size: geo.size) }
            }
        }
    }
}

// the world map: its canvas, the touches on it, the bar along the top and the hint
private struct IslanderJSMap: View {
    @ObservedObject var host: IslanderJSHost
    let u: IslanderJSUI, size: CGSize
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(red: 0.106, green: 0.165, blue: 0.133)
            if let im = host.mapImage { Image(decorative: im, scale: 1).resizable().interpolation(.high).frame(width: size.width, height: size.height) }
            JSPointerView { type, id, p in host.pointer(type, id: id, at: p, in: size) }
            VStack(alignment: .trailing, spacing: 8) {
                HStack(spacing: 8) {
                    Text(u.mapTitle).font(.system(size: 14, weight: .bold)).tracking(1.7).foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 3, y: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(u.mapPicks) { b in mapButton(b, pick: true) }
                    mapButton(JSBtn(id: "me", label: "Center"), pick: false)
                    mapButton(JSBtn(id: "x", label: "Close"), pick: false)
                }
                if !u.panel.isEmpty {
                    HStack(spacing: 6) {
                        Text(u.panelTitle).font(.system(size: 12, weight: .bold)).tracking(1.2).foregroundStyle(.white)
                        ForEach(u.panel) { b in
                            Button { host.click(b.id) } label: {
                                Text(b.label).font(.system(size: 12, weight: .bold)).foregroundStyle(Color(red: 0.016, green: 0.078, blue: 0.039))
                                    .padding(.horizontal, 10).padding(.vertical, 7)
                                    .background(b.on ? Color(red: 1, green: 0.827, blue: 0.302) : Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }.padding(12)
            Text(u.mapHint).font(.system(size: 12)).foregroundStyle(.white).padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color(red: 0.016, green: 0.078, blue: 0.039).opacity(0.7), in: RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: max(100, size.width - 180), alignment: .trailing)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing).padding(12).allowsHitTesting(false)
        }.frame(width: size.width, height: size.height)
    }
    func mapButton(_ b: JSBtn, pick: Bool) -> some View {
        Button { host.click(b.id) } label: {
            Text(b.label).font(.system(size: 13, weight: .bold)).foregroundStyle(Color(red: 0.016, green: 0.078, blue: 0.039))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(pick ? Color(red: 0.435, green: 0.949, blue: 0.627) : Color.white, in: RoundedRectangle(cornerRadius: 10))
                .opacity(b.disabled ? 0.45 : 1)
        }.buttonStyle(.plain).disabled(b.disabled)
    }
}

// every touch on the map as a pointer event of its own, as a browser's are (one finger drags, two pinch)
private struct JSPointerView: UIViewRepresentable {
    let send: (String, Int, CGPoint) -> Void
    func makeUIView(context: Context) -> V { let v = V(); v.isMultipleTouchEnabled = true; v.backgroundColor = .clear; v.send = send; return v }
    func updateUIView(_ v: V, context: Context) { v.send = send }
    final class V: UIView {
        var send: ((String, Int, CGPoint) -> Void)?
        private var ids: [ObjectIdentifier: Int] = [:], nextId = 1
        private func each(_ t: Set<UITouch>, _ type: String, end: Bool) {
            for x in t {
                let k = ObjectIdentifier(x)
                var id = 0
                if let i = ids[k] { id = i } else { id = nextId; nextId += 1; ids[k] = id }
                send?(type, id, x.location(in: self))
                if end { ids[k] = nil; if ids.isEmpty { nextId = 1 } }
            }
        }
        override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { each(t, "pointerdown", end: false) }
        override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) { each(t, "pointermove", end: false) }
        override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { each(t, "pointerup", end: true) }
        override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { each(t, "pointercancel", end: true) }
    }
}

// the title page: the picture, ISLANDER and its menu; OPTIONS (the spawn point, the map creator, DEBUG BART, reset);
// JUST FLY, SAIL and DRIVE's pages of cards
private struct IslanderJSTitle: View {
    @ObservedObject var host: IslanderJSHost
    let u: IslanderJSUI, size: CGSize
    @Environment(\.openURL) private var openURL
    private let green = Color(red: 0.435, green: 0.949, blue: 0.627)
    private let light = Color(red: 0.902, green: 0.933, blue: 0.953)
    var body: some View {
        let pad = min(110, max(24, size.width * 0.07))
        ZStack(alignment: .topLeading) {
            Color(red: 0.043, green: 0.102, blue: 0.141)
            if let s = u.bg, let url = IslanderJSHost.url(s) {
                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                    .frame(width: size.width, height: size.height).clipped()
            }
            LinearGradient(stops: [.init(color: Color(red: 0.008, green: 0.039, blue: 0.063).opacity(0.62), location: 0),
                                   .init(color: Color(red: 0.008, green: 0.039, blue: 0.063).opacity(0.32), location: 0.38),
                                   .init(color: .clear, location: 0.62)], startPoint: .leading, endPoint: .trailing)
            if u.dim || u.pick { Color(red: 0.008, green: 0.039, blue: 0.063).opacity(0.66) }
            if u.menu {
                VStack(alignment: .leading, spacing: min(44, max(22, size.height * 0.05))) {
                    Text(u.h1).font(.system(size: min(104, max(46, size.width * 0.085)), weight: .black)).tracking(min(104, max(46, size.width * 0.085)) * 0.12)
                        .foregroundStyle(.white).shadow(color: .black.opacity(0.55), radius: 14, y: 4).lineLimit(1).minimumScaleFactor(0.5)
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(u.menuBtns) { b in big(b) }
                    }
                }.padding(.horizontal, pad).frame(maxHeight: .infinity, alignment: .center)
            }
            if u.opts { options(pad) }
            if u.pick { pickPage(pad) }
            if !u.by.isEmpty {
                Button { if let url = URL(string: "https://vhproduct.com/van-hill/") { openURL(url) } } label: {
                    Text(u.by).font(.system(size: 12)).tracking(0.7).foregroundStyle(light).shadow(color: .black.opacity(0.7), radius: 3)
                }.buttonStyle(.plain).padding(.leading, pad).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 16)
            }
        }.frame(width: size.width, height: size.height)
    }
    func big(_ b: JSBtn) -> some View {
        let fs = min(38, max(26, size.width * 0.036))
        return Button { host.click(b.id) } label: {
            Text(b.label).font(.system(size: fs, weight: .heavy)).tracking(fs * 0.16).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.65), radius: 7, y: 2).padding(.vertical, 8)
        }.buttonStyle(TitleButtonStyle(green: green))
    }
    func small(_ key: String) -> some View {
        Group {
            if let b = u.optBtns[key] {
                Button { host.click(b.id) } label: {
                    Text(b.label).font(.system(size: 17, weight: .heavy)).tracking(2)
                        .foregroundStyle(b.cls.contains("warn") ? Color(red: 1, green: 0.541, blue: 0.541) : b.cls.contains("dim") ? Color.white.opacity(0.72) : Color.white)
                        .shadow(color: .black.opacity(0.7), radius: 6).padding(.vertical, 8)
                }.buttonStyle(TitleButtonStyle(green: green))
            }
        }
    }
    func row<C: View>(_ title: String, _ text: String, @ViewBuilder _ buttons: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 15, weight: .bold)).tracking(2.4).foregroundStyle(green)
            if !text.isEmpty { Text(text).font(.system(size: 16)).lineSpacing(4).foregroundStyle(light).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 28) { buttons() }
        }.padding(.bottom, 26).shadow(color: .black.opacity(0.7), radius: 6)
    }
    func options(_ pad: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("OPTIONS").font(.system(size: min(44, max(30, size.width * 0.042)), weight: .black)).tracking(5).foregroundStyle(.white).padding(.bottom, 26)
                row("SPAWN POINT", u.spText) { small("pick"); small("def") }
                row("MAP CREATOR", u.mcText) {
                    ForEach(u.mcBtns) { b in
                        Button { host.click(b.id) } label: { Text(b.label).font(.system(size: 17, weight: .heavy)).tracking(2).foregroundStyle(.white).padding(.vertical, 8) }
                            .buttonStyle(TitleButtonStyle(green: green))
                    }
                }
                row("DEBUG BART", "Start on a BART platform of your choosing with a train coming in 40 seconds. It plays the San Francisco Bay map.") {
                    Menu {
                        ForEach(u.bart) { s in Button(s.label) { host.selectBart(s.id) } }
                    } label: {
                        Text(u.bart.first { $0.id == u.bartValue }?.label ?? "").font(.system(size: 16, weight: .semibold)).foregroundStyle(.black)
                            .padding(.horizontal, 10).padding(.vertical, 8).background(Color.white, in: RoundedRectangle(cornerRadius: 6))
                    }
                    small("bdg")
                }
                row("RESET WORLD", u.rpText) {
                    if u.r0 { small("reset") }
                    if u.r1 { small("no"); small("yes") }
                }
                small("back")
            }.frame(width: min(460, size.width - 48), alignment: .leading).padding(.leading, pad).padding(.vertical, 24)
        }.frame(maxHeight: .infinity)
    }
    func pickPage(_ pad: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(u.pickH).font(.system(size: min(44, max(28, size.width * 0.042)), weight: .black)).tracking(4).foregroundStyle(.white)
            Text(u.pickP).font(.system(size: 15)).foregroundStyle(light).padding(.top, 6).padding(.bottom, 18)
            ScrollView {
                if !u.cards.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: min(230, (size.width - 2 * pad) / 2 - 8)), spacing: 16)], alignment: .leading, spacing: 18) {
                        ForEach(u.cards) { c in
                            Button { host.click(c.id) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    picture(c.image).aspectRatio(16 / 9, contentMode: .fit)
                                    Text(c.label.uppercased()).font(.system(size: 14, weight: .heavy)).tracking(1.4).foregroundStyle(.white)
                                    if !c.small.isEmpty { Text(c.small).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.7)) }
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if !u.det.isEmpty {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(u.det) { f in
                            VStack(alignment: .leading, spacing: 8) {
                                picture(f.image).aspectRatio(16 / 9, contentMode: .fit)
                                Text(f.label).font(.system(size: 13, weight: .heavy)).tracking(1.8).foregroundStyle(.white)
                                if !f.small.isEmpty { Text(f.small).font(.system(size: 12)).foregroundStyle(.white.opacity(0.8)) }
                            }
                        }
                        if !u.detText.isEmpty { Text(u.detText).font(.system(size: 16)).lineSpacing(6).foregroundStyle(light).frame(maxWidth: 760, alignment: .leading) }
                    }
                }
            }
            HStack(spacing: 34) {
                if u.pplay { bigKey("pplay", "PLAY") }
                bigKey("pback", "BACK")
            }.padding(.top, 10)
        }.padding(.horizontal, pad).padding(.top, min(48, max(20, size.height * 0.05))).padding(.bottom, 44)
         .shadow(color: .black.opacity(0.7), radius: 6)
    }
    func bigKey(_ key: String, _ label: String) -> some View { big(JSBtn(id: key, label: label)) }
    func picture(_ s: String?) -> some View {
        ZStack {
            Color.white.opacity(0.08)
            if let s, let url = IslanderJSHost.url(s) { AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear } }
        }.clipped()
    }
}

private struct TitleButtonStyle: ButtonStyle {
    let green: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.colorMultiply(configuration.isPressed ? green : .white)
    }
}
#endif
