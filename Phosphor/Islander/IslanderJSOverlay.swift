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
    var hq = false, hqText = "", hqNote = "", hqStatus = "", hqCredit = ""       // hq.js's HIGH GRAPHICS row
    var pickH = "", pickP = "", cards: [JSBtn] = [], det: [JSBtn] = [], detText = "", pplay = false
    var black = false, blackOpacity = 0.0, blackText = ""
    var blackStep = "", blackBar: Double?             // the loading bar (ttStep): what the game is doing, how far along (0 to 1)
    var bg: String?
}

@MainActor
extension IslanderJSHost {
    private static let base = "https://dev.aqua-studios.com"
    static func url(_ s: String) -> URL? { s.hasPrefix("http") ? URL(string: s) : URL(string: base + (s.hasPrefix("/") ? s : "/" + s)) }

    // what the page shows now; the pictures of the two map canvases when they changed
    func syncUI() {
        // the app reading the page, not the program: a missing element's text reads as nothing. (Without this a read
        // of one, q(tt, "h1") while the title page is gone, left a TypeError pending that the game's next code then
        // threw as its own: Van's errors climbing while the plane loads, "reading 'textContent'")
        jsInHost += 1; defer { jsInHost -= 1 }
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
            // what the game animates (ttOpen, ttIn, ttOut, ttToOpts, the pick pages): JSAnimated shows it
            refs["tt"] = tt; refs["h1"] = q(tt, "h1"); refs["opt"] = q(tt, ".ttOpt"); refs["pick"] = q(tt, ".ttPick"); refs["pickH"] = q(tt, ".ttPick h2")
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
                // HIGH GRAPHICS (hq.js addRow): its two texts, On and Off (the one not chosen dim), what it is loading
                let hr = byId("hqRow")
                u.hq = !hr.isNullish
                if u.hq {
                    let ps = kids(hr).filter { $0["tagName"].s == "P" && $0["dataset"]["hqst"].isNullish && kids($0).allSatisfy { $0["tagName"].s != "A" } }
                    u.hqText = ps.first.map(text) ?? ""; u.hqNote = ps.dropFirst().first.map(text) ?? ""
                    u.hqStatus = text(q(hr, "[data-hqst]"))
                    u.hqCredit = text(q(hr, "a"))
                    for k in ["hq1", "hq0"] { let e = q(hr, "[data-\(k)]"); if !e.isNullish { u.optBtns[k] = btn("o" + k, e) } }
                }
            }
            if u.pick {
                u.pickH = q(tt, "[data-ph]")["textContent"].s; u.pickP = q(tt, "[data-pp]")["textContent"].s
                let g = q(tt, "[data-pg]"), dd = q(tt, "[data-pd]")
                if shown(g) { u.cards = kids(g).enumerated().map { btn("c\($0.offset)", $0.element, label: $0.element["textContent"].s) } }
                if disp(dd) == "block" {
                    u.det = qa(dd, "figure").enumerated().map { i, f in
                        refs["f\(i)"] = f
                        var b = JSBtn(id: "f\(i)", label: q(f, "figcaption")["textContent"].s, small: text(q(f, "small")))
                        b.image = Self.cssURL(q(f, ".ttImg")["style"]["backgroundImage"].s); return b
                    }
                    u.detText = qa(dd, ".ttBlurb").map(text).joined(separator: "\n\n")
                }
                let pp = q(tt, "[data-pplay]"); u.pplay = shown(pp); refs["pplay"] = pp; refs["pback"] = q(tt, "[data-pback]")
            }
        }
        let bl = byId("ttBlack"); refs["black"] = bl
        u.black = disp(bl) == "block"
        if u.black {
            let o = bl["style"]["opacity"]; u.blackOpacity = o.isNullish || o.s.isEmpty ? 1 : o.n
            let line = q(bl, "span"); u.blackText = line.isNullish ? text(bl) : text(line)
            let bar = byId("ttBar"), step = byId("ttStep")
            if !bar.isNullish && !step.isNullish {
                u.blackStep = text(step)
                let fill = byId("ttFill"), w = fill.isNullish ? "" : fill["style"]["width"].s
                u.blackBar = Double(w.replacingOccurrences(of: "%", with: "")).map { max(0, min(1, $0 / 100)) } ?? 0
            }
        }
        uiRefs = refs
        if u != ui { ui = u }
        syncHUD(covered: u.title || u.map)
    }

    // the page's other fixed elements (JSPageHUD), five times a second and right after a tap; not under the title or the map
    func syncHUD(covered: Bool) {
        if covered { if !hud.isEmpty { hud = [] }; return }
        hudSync += 1
        if hudSync % 6 != 1 { return }
        var refs: [String: JS] = [:]
        var roots = JSPageHUD.build(skipIds: JSPageHUD.islanderSkipIds, skipClasses: JSPageHUD.islanderSkipClasses, refs: &refs)
        // the canvases: their pictures when they changed
        var seen: Set<String> = []
        func canv(_ n: inout HUDNode) {
            if n.canvas >= 0, let e = refs[n.key], let v = JSCanvas.version(of: e) {
                seen.insert(n.key)
                if v != (hudVersions[n.key] ?? -1) { hudImages[n.key] = JSCanvas.image(of: e)?.0; hudVersions[n.key] = v }
                n.canvas = v
            }
            for i in n.kids.indices { canv(&n.kids[i]) }
        }
        for i in roots.indices { canv(&roots[i]) }
        for k in hudImages.keys where !seen.contains(k) { hudImages[k] = nil; hudVersions[k] = nil }
        hudRefs = refs
        if roots != hud { hud = roots }
    }
    // a touch on one of them, as a browser on a touch screen sends it: pointer and touch events down and up, then
    // (unless a touch handler prevented it) mouse down and up and a click
    // down true, up false, nil a move; at: where in the element (0 to 1 across and down), placed in the rect the
    // game is told it has, so its own reading of clientX and clientY against getBoundingClientRect lands there
    func press(_ key: String, _ down: Bool?, at f: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        guard let e = hudRefs[key], !e.isNullish else { return }
        let r = e.method("getBoundingClientRect")
        let x = r["left"].n + Double(f.x) * r["width"].n, y = r["top"].n + Double(f.y) * r["height"].n
        let p: [(String, JS)] = [("pointerId", 1), ("pointerType", "touch"), ("isPrimary", true), ("button", 0), ("buttons", .num(down == false ? 0 : 1)),
                                 ("clientX", .num(x)), ("clientY", .num(y)), ("touches", .array([])), ("changedTouches", .array([]))]
        guard let down else {
            JSHost.fire(e, "pointermove", p); JSHost.fire(e, "touchmove", p)
            hudSync = 0; syncUI(); return
        }
        if down {
            JSHost.fire(e, "pointerdown", p)
            hudTouchPrevented = JSHost.fire(e, "touchstart", p)["defaultPrevented"].truthy
        } else {
            JSHost.fire(e, "pointerup", p)
            let prevented = JSHost.fire(e, "touchend", p)["defaultPrevented"].truthy || hudTouchPrevented
            if !prevented && !e["disabled"].truthy {
                JSHost.fire(e, "mousedown", p); JSHost.fire(e, "mouseup", p); JSHost.fire(e, "click", p)
            }
        }
        hudSync = 0
        syncUI()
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
                if !host.hud.isEmpty { JSHudView(host: host, size: geo.size, over: false) }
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
                if !host.hud.isEmpty { JSHudView(host: host, size: geo.size, over: true) }
                if u.title { IslanderJSTitle(host: host, u: u, size: geo.size, tick: host.animTick) }
                if u.black {
                    let _ = host.animTick
                    ZStack(alignment: .bottom) {
                        Color.black
                        VStack(spacing: 0) {
                            if !u.blackText.isEmpty { Text(u.blackText).font(.system(size: 14, weight: .bold)).tracking(2.8).foregroundStyle(.white.opacity(0.75)) }
                            if let f = u.blackBar {
                                let w = min(320, geo.size.width * 0.7)
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.18))
                                    Capsule().fill(.white.opacity(0.85)).frame(width: w * f)
                                }.frame(width: w, height: 4).padding(.top, 10).animation(.linear(duration: 0.3), value: f)
                                Text(u.blackStep).font(.system(size: 12, weight: .semibold)).tracking(0.7).foregroundStyle(.white.opacity(0.6)).padding(.top, 10)
                            }
                        }.padding(.bottom, max(0, geo.size.height * 0.12 - (u.blackBar == nil ? 0 : 50)))
                    }.opacity(JSAnim.look(host.uiRefs["black"] ?? .null).opacity ?? u.blackOpacity).allowsHitTesting(false)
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
    let tick: Int                // host.animTick: a new value each game frame while an animation runs, so this redraws
    @Environment(\.openURL) private var openURL
    @State private var drift = false
    private let green = Color(red: 0.435, green: 0.949, blue: 0.627)
    private let light = Color(red: 0.902, green: 0.933, blue: 0.953)
    // redrawn each frame only while one of the page's animations runs (each redraw is the whole page, on the main
    // thread the game also runs on: redrawing it all the time left little for the game and for touches)
    var body: some View { page }
    // the game's animation of one of the page's elements, now
    func anim(_ key: String) -> JSAnimated { JSAnimated(el: host.uiRefs[key], screen: size) }
    @ViewBuilder var page: some View {
        let pad = min(110, max(24, size.width * 0.07))
        ZStack(alignment: .topLeading) {
            Color(red: 0.043, green: 0.102, blue: 0.141)
            if let s = u.bg, let url = IslanderJSHost.url(s) {
                // .ttBg: inset -3%, cover at 68% 50%, faded in, drifting (ttDrift: scale 1 to 1.06 and 1.5% left, 40 s each way)
                let bw = size.width * 1.06, bh = size.height * 1.06, k = max(bw / 1920, bh / 1080), iw = 1920 * k, ih = 1080 * k
                AsyncImage(url: url) { img in
                    img.resizable().frame(width: iw, height: ih).offset(x: (bw - iw) * 0.18, y: 0)
                        .frame(width: bw, height: bh).clipped()
                        .scaleEffect(drift ? 1.06 : 1).offset(x: drift ? -size.width * 1.06 * 0.015 : 0)
                        .transition(.opacity.animation(.easeOut(duration: 1.2)))
                        .onAppear { withAnimation(.easeInOut(duration: 40).repeatForever(autoreverses: true)) { drift = true } }
                } placeholder: { Color.clear }
                    .frame(width: size.width, height: size.height).clipped()
            }
            LinearGradient(stops: [.init(color: Color(red: 0.008, green: 0.039, blue: 0.063).opacity(0.62), location: 0),
                                   .init(color: Color(red: 0.008, green: 0.039, blue: 0.063).opacity(0.32), location: 0.38),
                                   .init(color: .clear, location: 0.62)], startPoint: .leading, endPoint: .trailing)
            if u.dim || u.pick { Color(red: 0.008, green: 0.039, blue: 0.063).opacity(0.66) }
            if u.menu {
                VStack(alignment: .leading, spacing: min(44, max(22, size.height * 0.05))) {
                    Text(u.h1).font(.system(size: min(104, max(46, size.width * 0.085)), weight: .black)).tracking(min(104, max(46, size.width * 0.085)) * 0.12)
                        .foregroundStyle(.white).shadow(color: .black.opacity(0.55), radius: 14, y: 4).lineLimit(1).minimumScaleFactor(0.5).modifier(anim("h1"))
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(u.menuBtns) { b in big(b).modifier(anim(b.id)) }
                    }
                }.padding(.horizontal, pad).frame(maxHeight: .infinity, alignment: .center)
            }
            if u.opts { options(pad).modifier(anim("opt")) }
            if u.pick { pickPage(pad).modifier(anim("pick")) }
            if !u.by.isEmpty {
                Button { if let url = URL(string: "https://vhproduct.com/van-hill/") { openURL(url) } } label: {
                    Text(u.by).font(.system(size: 12)).tracking(0.7).foregroundStyle(light).shadow(color: .black.opacity(0.7), radius: 3)
                }.buttonStyle(.plain).padding(.leading, pad).frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 16)
            }
        }.frame(width: size.width, height: size.height).modifier(anim("tt"))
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
                if u.hq {
                    row("HIGH GRAPHICS", u.hqText) { small("hq1"); small("hq0") }.padding(.bottom, -18)
                    VStack(alignment: .leading, spacing: 4) {
                        if !u.hqNote.isEmpty { Text(u.hqNote).font(.system(size: 14)).foregroundStyle(light.opacity(0.75)).fixedSize(horizontal: false, vertical: true) }
                        if !u.hqStatus.isEmpty { Text(u.hqStatus).font(.system(size: 14)).foregroundStyle(green) }
                        if !u.hqCredit.isEmpty, let url = URL(string: "https://polyhaven.com") {
                            HStack(spacing: 4) {
                                Text("Textures and skies:").font(.system(size: 13)).foregroundStyle(light.opacity(0.75))
                                Link(u.hqCredit, destination: url).font(.system(size: 13)).foregroundStyle(light)
                            }
                        }
                    }.padding(.bottom, 26).shadow(color: .black.opacity(0.7), radius: 6)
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
            Text(u.pickH).font(.system(size: min(44, max(28, size.width * 0.042)), weight: .black)).tracking(4).foregroundStyle(.white).modifier(anim("pickH"))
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
                            }.buttonStyle(.plain).modifier(anim(c.id))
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
                            }.modifier(anim(f.id))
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
    func bigKey(_ key: String, _ label: String) -> some View { big(JSBtn(id: key, label: label)).modifier(anim(key)) }
    func picture(_ s: String?) -> some View {
        ZStack {
            Color.white.opacity(0.08)
            if let s, let url = IslanderJSHost.url(s) { AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear } }
        }.clipped()
    }
}

// an element as the game's animation of it has it now (JSAnim: web animations on the host): its opacity, and its
// transform (CSS order: translate, then rotate and scale about its middle); px in the page's viewport, vw and vh
// an element's look now, as numbers: SwiftUI redraws a modifier only when its values change, so the look is worked
// out where the page is built (each game frame while an animation runs), not in body(content:) from the element,
// which stays the same object and so was never asked again (the page stuck on an animation's first frame)
struct JSAnimated: ViewModifier, Equatable {
    var dx: CGFloat = 0, dy: CGFloat = 0, sx: CGFloat = 1, sy: CGFloat = 1, rot: Double = 0, opacity: Double = 1
    init(el: JS?, screen: CGSize) {
        let l = el.map { JSAnim.look($0) } ?? JSAnimLook(), t = l.transform ?? .none
        let px = screen.width / CGFloat(max(1, JSHost.viewport.w)), vw = screen.width / 100, vh = screen.height / 100
        dx = CGFloat(t.tx) * px + CGFloat(t.txVW) * vw + CGFloat(t.txVH) * vh
        dy = CGFloat(t.ty) * px + CGFloat(t.tyVW) * vw + CGFloat(t.tyVH) * vh
        sx = CGFloat(t.sx); sy = CGFloat(t.sy); rot = t.rot; opacity = l.opacity ?? 1
    }
    func body(content: Content) -> some View {
        content.scaleEffect(x: sx, y: sy).rotationEffect(.degrees(rot)).offset(x: dx, y: dy).opacity(opacity)
    }
}

private struct TitleButtonStyle: ButtonStyle {
    let green: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.colorMultiply(configuration.isPressed ? green : .white)
    }
}
// ---- the page's fixed HUD (JSPageHUD): each element where its CSS puts it, its box (padding, size, background, border,
// corners) and its text as styled, flex rows and columns as stacks, absolutely placed children over their parent,
// inline <svg> icons and 2D canvases drawn. Touches on what takes them go back as the browser's events (press).
// only an element that takes touches itself is a touch area over its whole box; a box that only holds buttons (or a
// layer the page lets touches through, pointer-events:none) leaves the rest of the screen to what is under it
struct JSHudTapShape: ViewModifier {
    let on: Bool, shape: AnyShape
    func body(content: Content) -> some View { if on { content.contentShape(shape) } else { content } }
}

struct JSHudView: View {
    @ObservedObject var host: IslanderJSHost
    let size: CGSize
    // the page's stacking: the minimap and its MAP button are z-index 65 (worldmap.js), drawn between the elements under
    // them and those over them (a plane's buttons, z-index 90, sit on the minimap as on the web)
    var over: Bool? = nil
    static let miniZ = 65.0
    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(host.hud.filter { n in over.map { ((Double(n.css["z-index"] ?? "") ?? 0) > JSHudView.miniZ) == $0 } ?? true }, id: \.key) { n in
                JSHud.placed(n, host: host, in: size) }
        }.frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

@MainActor
enum JSHud {
    static func color(_ s: String?, _ current: String = "#fff") -> Color? {
        guard var t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        if t.lowercased() == "currentcolor" { t = current }
        guard let c = JSCanvas.color(t) else { return nil }
        return Color(cgColor: c)
    }
    static func weight(_ w: Double) -> Font.Weight {
        switch w { case ..<250: return .thin; case ..<350: return .light; case ..<450: return .regular; case ..<550: return .medium
        case ..<650: return .semibold; case ..<750: return .bold; case ..<850: return .heavy; default: return .black }
    }
    static func hasTap(_ n: HUDNode) -> Bool { n.tap || n.kids.contains(where: hasTap) }
    static func isAbs(_ n: HUDNode) -> Bool { n.css["position"] == "absolute" || n.css["position"] == "fixed" }

    // an element at its CSS place (left, right, top, bottom, inset; translate(-50%) centers it) in a box of that size
    static func placed(_ n: HUDNode, host: IslanderJSHost, in size: CGSize) -> some View {
        let c = n.css, W = Double(size.width), H = Double(size.height), em = n.font.size
        let inset = JSPageHUD.px(c["inset"]?.split(separator: " ").first.map(String.init), basis: W, em: em)
        let L = JSPageHUD.px(c["left"], basis: W, em: em) ?? inset, R = JSPageHUD.px(c["right"], basis: W, em: em) ?? inset
        let T = JSPageHUD.px(c["top"], basis: H, em: em) ?? inset, B = JSPageHUD.px(c["bottom"], basis: H, em: em) ?? inset
        let tf = (c["transform"] ?? "").replacingOccurrences(of: " ", with: "")
        let cx = tf.contains("translateX(-50%)") || tf.hasPrefix("translate(-50%"), cy = tf.contains("translateY(-50%)") || tf.contains("translate(-50%,-50%)")
        var w = JSPageHUD.px(c["width"], basis: W, em: em), h = JSPageHUD.px(c["height"], basis: H, em: em)
        if w == nil, let L, let R, c["width"] == nil { w = W - L - R }
        if h == nil, let T, let B, c["height"] == nil { h = H - T - B }
        let m = JSPageHUD.sides(c, "margin", em: em)
        return JSHudNode(n: n, host: host, w: w, h: h, screen: size)
            .alignmentGuide(HorizontalAlignment.leading) { d in
                if let L { return CGFloat(-(L + m[3])) + (cx ? d.width / 2 : 0) }
                if let R { return CGFloat(-(W - R - m[1])) + d.width }
                return 0
            }
            .alignmentGuide(VerticalAlignment.top) { d in
                if let T { return CGFloat(-(T + m[0])) + (cy ? d.height / 2 : 0) }
                if let B { return CGFloat(-(H - B - m[2])) + d.height }
                return 0
            }
    }
}

private enum HudItem: Identifiable {
    case text(String), node(HUDNode)
    var id: String { switch self { case .text: return "text"; case .node(let n): return n.key } }
}

struct JSHudNode: View {
    let n: HUDNode
    @ObservedObject var host: IslanderJSHost
    var w: Double? = nil, h: Double? = nil
    let screen: CGSize
    @State private var down = false
    @State private var size = CGSize.zero          // its size on screen: where in it a touch is, for the game's own reading
    private func frac(_ p: CGPoint) -> CGPoint {
        guard size.width > 0, size.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        return CGPoint(x: min(max(p.x / size.width, 0), 1), y: min(max(p.y / size.height, 0), 1))
    }

    var body: some View {
        let c = n.css, f = n.font, em = f.size
        let pad = JSPageHUD.sides(c, "padding", em: em)
        let bw = w ?? JSPageHUD.px(c["width"], basis: Double(screen.width), em: em)
        let bh = h ?? JSPageHUD.px(c["height"], basis: Double(screen.height), em: em)
        let minW = JSPageHUD.px(c["min-width"], basis: Double(screen.width), em: em)
        let maxW = JSPageHUD.px(c["max-width"], basis: Double(screen.width), em: em)
        let minH = JSPageHUD.px(c["min-height"], basis: Double(screen.height), em: em)
        let r = c["border-radius"] ?? "0"
        let shape: AnyShape = r.contains("%") ? AnyShape(Capsule()) : AnyShape(RoundedRectangle(cornerRadius: CGFloat(JSPageHUD.px(r.split(separator: " ").first.map(String.init), em: em) ?? 0)))
        let bg = JSHud.color(JSPageHUD.backgroundColor(c), f.color) ?? .clear
        let border = JSPageHUD.border(c)
        let flexCenter = c["justify-content"] == "center" || (c["display"] != "flex" && f.align == "center")
        let shadow = (c["box-shadow"] ?? "none") != "none"
        let tappable = JSHud.hasTap(n)
        let abs = n.kids.filter(JSHud.isAbs)
        return AnyView(
            content
                .padding(EdgeInsets(top: pad[0], leading: pad[3], bottom: pad[2], trailing: pad[1]))
                .frame(width: bw.map { CGFloat($0) }, height: bh.map { CGFloat($0) }, alignment: flexCenter ? .center : .leading)
                .frame(minWidth: minW.map { CGFloat($0) }, maxWidth: maxW.map { CGFloat($0) }, minHeight: minH.map { CGFloat($0) })
                .background { shape.fill(bg).allowsHitTesting(n.tap) }
                .overlay { if let bd = border, let col = JSHud.color(bd.1, f.color) { shape.stroke(col, lineWidth: CGFloat(bd.0)) } }
                .overlay(alignment: .topLeading) {
                    if !abs.isEmpty {
                        GeometryReader { g in
                            ZStack(alignment: .topLeading) { ForEach(abs, id: \.key) { k in JSHud.placed(k, host: host, in: g.size) } }
                                .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
                        }
                    }
                }
                .clipShape(shape)
                .shadow(color: .black.opacity(shadow ? 0.35 : 0), radius: shadow ? 5 : 0, y: shadow ? 2 : 0)
                .opacity(Double(c["opacity"] ?? "") ?? 1)
                .modifier(JSHudTapShape(on: n.tap, shape: shape))
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
                // down, each move, and up where the finger is: the thrust lever reads the touch's height on it
                // (Van: "can only be brought up to max power"; every touch came at 0, 0, which is the top: full)
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        guard n.tap else { return }
                        let f = frac(v.location)
                        if !down { down = true; host.press(n.key, true, at: f) } else { host.press(n.key, nil, at: f) }
                    }
                    .onEnded { v in if n.tap { down = false; host.press(n.key, false, at: frac(v.location)) } }, including: n.tap ? .all : .subviews)
                .allowsHitTesting(tappable)
        )
    }

    @ViewBuilder private var content: some View {
        if let s = n.svg {
            Canvas { ctx, sz in
                let sx = sz.width / CGFloat(max(1e-6, s.view[2])), sy = sz.height / CGFloat(max(1e-6, s.view[3]))
                let k = min(sx, sy)
                ctx.translateBy(x: (sz.width - CGFloat(s.view[2]) * k) / 2 - CGFloat(s.view[0]) * k, y: (sz.height - CGFloat(s.view[3]) * k) / 2 - CGFloat(s.view[1]) * k)
                ctx.scaleBy(x: k, y: k)
                for sh in s.shapes {
                    var p = Path()
                    for g in sh.segs {
                        switch g {
                        case .move(let x, let y): p.move(to: CGPoint(x: x, y: y))
                        case .line(let x, let y): p.addLine(to: CGPoint(x: x, y: y))
                        case .cubic(let a, let b, let c2, let d, let x, let y): p.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c2, y: d))
                        case .quad(let a, let b, let x, let y): p.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: a, y: b))
                        case .close: p.closeSubpath()
                        }
                    }
                    ctx.opacity = sh.opacity
                    if let fc = JSHud.color(sh.fill, n.font.color) { ctx.fill(p, with: .color(fc)) }
                    if let sc = JSHud.color(sh.stroke, n.font.color) {
                        ctx.stroke(p, with: .color(sc), style: StrokeStyle(lineWidth: CGFloat(sh.width), lineCap: sh.round ? .round : .butt, lineJoin: sh.round ? .round : .miter))
                    }
                }
            }.frame(width: CGFloat(s.w), height: CGFloat(s.h))
        } else if n.canvas >= 0 {
            if let im = host.hudImages[n.key] { Image(decorative: im, scale: 1).resizable() } else { Color.clear }
        } else {
            let flow = n.kids.filter { !JSHud.isAbs($0) }
            let items: [HudItem] = (n.text.isEmpty ? [] : [.text(n.text)]) + flow.map { .node($0) }
            let c = n.css, em = n.font.size
            let gap = CGFloat(JSPageHUD.px(c["gap"]?.split(separator: " ").first.map(String.init), em: em) ?? 0)
            let layout: AnyLayout = {
                if c["display"] == "flex" || c["display"] == "inline-flex" {
                    let col = (c["flex-direction"] ?? "row").hasPrefix("column")
                    let ai = c["align-items"] ?? "stretch"
                    if col { return AnyLayout(VStackLayout(alignment: ai == "center" ? .center : ai == "flex-end" || ai == "end" ? .trailing : .leading, spacing: gap)) }
                    return AnyLayout(HStackLayout(alignment: ai == "flex-start" || ai == "start" ? .top : ai == "flex-end" || ai == "end" ? .bottom : .center, spacing: gap))
                }
                let inline = flow.allSatisfy { JSPageHUD.inlineTags.contains($0.tag) && !["block", "flex"].contains($0.css["display"] ?? "") }
                if inline { return AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 0)) }
                return AnyLayout(VStackLayout(alignment: n.font.align == "center" ? .center : n.font.align == "right" ? .trailing : .leading, spacing: 0))
            }()
            layout {
                ForEach(items) { it in
                    switch it {
                    case .text(let t): text(t)
                    case .node(let k): JSHudNode(n: k, host: host, screen: screen)
                    }
                }
            }
        }
    }

    private func text(_ t: String) -> some View {
        let f = n.font
        return Text(f.upper ? t.uppercased() : t)
            .font(.system(size: CGFloat(f.size), weight: JSHud.weight(f.weight), design: f.mono ? .monospaced : .default))
            .tracking(CGFloat(f.tracking))
            .foregroundStyle(JSHud.color(f.color) ?? .white)
            .multilineTextAlignment(f.align == "center" ? .center : f.align == "right" ? .trailing : .leading)
            .shadow(color: .black.opacity(f.shadow ? 0.6 : 0), radius: f.shadow ? 2 : 0, y: f.shadow ? 1 : 0)
    }
}
#endif
