import Foundation

// LIVE (rmlive.js), the part that is not drawing: window.owLive, its LIVE button (#liveBtn, under RENDER, shown with it),
// F8, and the choice kept in localStorage ow_live. The web file is not translated: all it does besides this is WebGL,
// and PHLive draws LIVE natively in Metal. The button is a page element as the web's, so the page's HUD draws it.
enum JSLive {
    private(set) static var L: JSObject?
    private static var btn: JS = .undefined, renderBtn: JS = .undefined
    static let scales: [Double] = [0.35, 0.45, 0.55, 0.7, 0.85, 1]

    // once hq.js has run (window.owHQ) and the page has a body
    static func install() {
        guard L == nil else { return }
        let H = jsGlobal["owHQ"], doc = jsGlobal["document"]
        guard H.truthy, doc.truthy, doc["body"].truthy else { return }
        #if os(iOS)
        let si = 1.0
        #else
        let si = 3.0
        #endif
        let o = JSObject([("on", .bool(false)), ("err", .str("")), ("si", .num(si)), ("ema", .num(16)), ("fps", .num(0)),
                          ("glow", .num(0.35)), ("dof", .num(1))])
        L = o
        jsGlobal["owLive"] = .obj(o)
        let b = doc.method("createElement", .str("button"))
        b["id"] = .str("liveBtn"); b["type"] = .str("button")
        b["title"] = .str("Ray march the world live as you play (F8)")
        b["style"]["cssText"] = .str("position:fixed;right:max(12px,env(safe-area-inset-right));top:calc(50% + 30px);z-index:260;display:none;" +
            "font:800 14px system-ui,-apple-system,sans-serif;letter-spacing:.12em;color:#fff;background:rgba(0,0,0,.45);border:0;border-radius:8px;padding:10px 14px;cursor:pointer;text-align:center")
        doc["body"].method("appendChild", b)
        btn = b
        func stop(_ a: [JS]) {
            let e = a.first ?? .undefined
            for m in ["stopPropagation", "preventDefault"] where e[m].asObj?.call != nil { e.method(m) }
        }
        b.method("addEventListener", .str("click"), JS.fn { a in stop(a); toggle(); return .undefined })
        b.method("addEventListener", .str("pointerdown"), JS.fn { a in
            let e = a.first ?? .undefined
            if e["stopPropagation"].asObj?.call != nil { e.method("stopPropagation") }
            return .undefined
        })
        let win = jsGlobal["window"].truthy ? jsGlobal["window"] : jsGlobal
        if win["addEventListener"].asObj?.call != nil {
            win.method("addEventListener", .str("keydown"), JS.fn { a in
                let e = a.first ?? .undefined
                if e["key"].s == "F8", jsGlobal["owHQ"]["on"].truthy { if e["preventDefault"].asObj?.call != nil { e.method("preventDefault") }; toggle() }
                return .undefined
            })
        }
        _ = jsGlobal["setInterval"].call(JS.fn { _ in sync(); return .undefined }, .num(500))
        if (jsGlobal["localStorage"].method("getItem", .str("ow_live"))).s == "1" { o["on"] = .bool(true) }
        sync()
    }

    // the web's syncBtn: shown when RENDER is (high graphics on, not rendering, playing), blue while on
    static func sync() {
        guard let o = L else { return }
        if !renderBtn.truthy { renderBtn = jsGlobal["document"].method("getElementById", .str("hqRenderBtn")) }
        let shown = jsGlobal["owHQ"]["on"].truthy && !jsGlobal["owHQ"]["rendering"].truthy && playing
        btn["style"]["display"] = .str(shown ? "block" : "none")
        let on = o["on"].truthy, err = o["err"].s
        btn["style"]["background"] = .str(on ? "rgba(56,182,245,.85)" : "rgba(0,0,0,.45)")
        let si = siOf(o), fps = o["fps"].n.isFinite ? o["fps"].n : 0
        let note = on ? "<div style=\"font:600 10px system-ui,sans-serif;letter-spacing:0;opacity:.9;margin-top:3px\">\(Int(fps.rounded())) fps, \(Int((scales[si] * 100).rounded()))%</div>"
            : !err.isEmpty ? "<div style=\"font:600 10px system-ui,sans-serif;letter-spacing:0;opacity:.9;margin-top:3px\">failed</div>" : ""
        btn["innerHTML"] = .str("LIVE" + note)
        if !err.isEmpty { btn["title"] = .str("LIVE could not start: " + err) }
    }
    static func siOf(_ o: JSObject) -> Int { let v = o["si"].n; return v.isFinite ? max(0, min(scales.count - 1, Int(v))) : 0 }
    // playing, as hq.js decides it for RENDER (mode 'play', no title page): RENDER's button shows just then
    static var playing: Bool { renderBtn.truthy && renderBtn["style"]["display"].s == "block" }

    static func toggle() {
        guard let o = L, jsGlobal["owHQ"]["on"].truthy, !jsGlobal["owHQ"]["rendering"].truthy else { return }
        let on = !o["on"].truthy
        o["on"] = .bool(on); o["err"] = .str(""); o["ema"] = .num(16)
        _ = jsGlobal["localStorage"].method("setItem", .str("ow_live"), .str(on ? "1" : "0"))
        sync()
    }
    // LIVE could not draw: off, with why (the button says "failed")
    static func fail(_ why: String) {
        guard let o = L else { return }
        o["on"] = .bool(false); o["err"] = .str(why)
        print("LIVE: " + why)
        sync()
    }
    // whether LIVE draws this frame (the web's render wrapper's test)
    static var active: Bool {
        guard let o = L, o["on"].truthy else { return false }
        let H = jsGlobal["owHQ"]
        return H["on"].truthy && !H["env"].isNullish && !H["rendering"].truthy && (JSHost.lastEngine.asObj == nil || JSHost.lastEngine["_vpRect"].isNullish) && playing
    }
}
