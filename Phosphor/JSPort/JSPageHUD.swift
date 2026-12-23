import Foundation

// The page's HUD as the app draws it over the 3D view: every element the game shows at a fixed place on its page
// (position: fixed by its CSS or inline style; the BUILD, STORE and BOAT REMOTE buttons, the wood count, the clock, the
// build bar, a plane's buttons and HUD canvas, SHARE WORLD and JOIN, the prompts), with what is inside it. Its style comes
// from the page's own CSS (JSHost.computedStyle), so a new button the game adds is drawn without app code for it.
// Platform neutral (the SwiftUI drawing is IslanderJSOverlay's JSHudView); its keys find the elements again for taps.

struct HUDFont: Equatable {
    var size = 16.0, weight = 400.0, mono = false
    var color = "#fff", tracking = 0.0, upper = false, align = "left", shadow = false
}

// a shape of an inline <svg> (rect, circle, ellipse, path), in the svg's viewBox units
struct HUDShape: Equatable {
    enum Seg: Equatable { case move(Double, Double), line(Double, Double), cubic(Double, Double, Double, Double, Double, Double), quad(Double, Double, Double, Double), close }
    var segs: [Seg] = []
    var fill: String? = "#000", stroke: String?, width = 1.0, opacity = 1.0
    var round = false                       // stroke-linejoin / linecap round
}

struct HUDNode: Equatable {
    var key: String                          // its element in the host's hudRefs
    var tag: String
    var text = ""
    var css: [String: String] = [:]          // its own style (the box: place, size, padding, colors, flex)
    var font = HUDFont()                     // its text's style, inherited as CSS does
    var kids: [HUDNode] = []
    var tap = false                          // it takes taps: a button, or it listens for clicks or pointers
    var svg: (view: [Double], w: Double, h: Double, shapes: [HUDShape])? = nil
    var canvas = -1                          // a 2D canvas: the version of its picture (-1: not a canvas)

    static func == (a: HUDNode, b: HUDNode) -> Bool {
        a.key == b.key && a.tag == b.tag && a.text == b.text && a.css == b.css && a.font == b.font && a.kids == b.kids && a.tap == b.tap
            && a.canvas == b.canvas && a.svg?.view == b.svg?.view && a.svg?.shapes == b.svg?.shapes && a.svg?.w == b.svg?.w && a.svg?.h == b.svg?.h
    }
}

enum JSPageHUD {
    // the style a box needs (the rest of an element's style is not drawn)
    static let boxKeys: Set<String> = ["position", "left", "right", "top", "bottom", "inset", "width", "height", "min-width", "max-width", "min-height",
        "padding", "padding-left", "padding-right", "padding-top", "padding-bottom", "margin", "margin-left", "margin-right", "margin-top", "margin-bottom",
        "background", "background-color", "border", "border-color", "border-width", "border-style", "border-radius", "opacity", "display",
        "flex-direction", "gap", "align-items", "justify-content", "transform", "z-index", "flex-wrap", "pointer-events", "box-shadow", "flex"]
    static let inlineTags: Set<String> = ["SPAN", "B", "I", "SMALL", "STRONG", "EM", "A", "LABEL", "SVG", "IMG", "CODE", "U", "S", "SUP", "SUB", "BR"]
    static let tapTypes = ["click", "pointerdown", "pointerup", "mousedown", "mouseup", "touchstart", "touchend"]
    // Islander's: what the app draws itself (the minimap and MAP, the world map, the title page and its fade, the crosshair,
    // the web touch pad: the app's sticks stand for it) and the editor's (not shown in play)
    static let islanderSkipIds: Set<String> = ["wmMini", "wmMiniBtn", "wmMap", "ttPage", "ttBlack", "view", "editorUI", "cross", "stop"]
    static let islanderSkipClasses: Set<String> = ["ph-tc", "ph-tc-chip", "ph-tc-swap"]

    // the elements the game shows at fixed places, front last; skip: ids and classes the app draws itself
    static func build(skipIds: Set<String>, skipClasses: Set<String>, refs: inout [String: JS], limit: Int = 600) -> [HUDNode] {
        jsInHost += 1; defer { jsInHost -= 1 }     // the app reading the page (see syncUI)
        var roots: [(z: Double, n: HUDNode)] = [], count = 0
        let body = jsGlobal["document"]["body"]
        func kids(_ e: JSObject) -> [JSObject] { if case .arr(let l) = e["children"] { return l.a.compactMap { $0.asObj } }; return [] }
        func skipped(_ e: JSObject) -> Bool {
            if skipIds.contains(e["id"].s) { return true }
            if !skipClasses.isEmpty { for c in e["className"].s.split(separator: " ") where skipClasses.contains(String(c)) { return true } }
            return false
        }
        func hidden(_ e: JSObject, _ css: [String: String]) -> Bool {
            css["display"] == "none" || css["visibility"] == "hidden" || e["hidden"].truthy || (css["opacity"].flatMap(Double.init) ?? 1) <= 0.001
        }
        // pointer-events, which is inherited: none lets touches through to what is under (#uiLayer, a full-screen
        // canvas with the editor's pointer handlers, is none in play); auto (or any other value) takes them again
        func events(_ css: [String: String], _ inherited: Bool) -> Bool {
            guard let v = css["pointer-events"]?.trimmingCharacters(in: .whitespaces), v != "inherit" else { return inherited }
            return v != "none"
        }
        // a fixed element and what is inside it
        func node(_ e: JSObject, _ css: [String: String], key: String, inherit: HUDFont, depth: Int, events pe: Bool) -> HUDNode {
            count += 1
            refs[key] = .obj(e)
            let tag = e["tagName"].s
            var n = HUDNode(key: key, tag: tag)
            n.css = css.filter { boxKeys.contains($0.key) }
            n.font = font(css, inherit)
            n.text = tag == "INPUT" || tag == "SELECT" ? e["value"].s : e["textContent"].s
            let on = events(css, pe)
            n.tap = on && tappable(e, tag)
            if tag == "SVG" { n.svg = svg(e); return n }
            if tag == "CANVAS" { n.canvas = 0; return n }
            if depth < 10 {
                for (i, c) in kids(e).enumerated() where c["nodeType"].n == 1 && !skipped(c) && count < limit {
                    let cc = JSHost.computedStyle(c)
                    if hidden(c, cc) { continue }
                    let id = c["id"].s
                    n.kids.append(node(c, cc, key: id.isEmpty ? key + "." + String(i) : "#" + id, inherit: n.font, depth: depth + 1, events: on))
                }
            }
            return n
        }
        // through the page to the fixed elements (a box that is not fixed is not drawn, but what it holds may be)
        func walk(_ e: JSObject, depth: Int, events pe: Bool) {
            for (i, c) in kids(e).enumerated() where c["nodeType"].n == 1 && !skipped(c) && count < limit {
                if c["tagName"].s == "STYLE" || c["tagName"].s == "SCRIPT" { continue }
                let css = JSHost.computedStyle(c)
                if hidden(c, css) { continue }
                if css["position"] == "fixed" {
                    let id = c["id"].s
                    let n = node(c, css, key: id.isEmpty ? "h\(depth).\(i)." + c["className"].s : "#" + id, inherit: HUDFont(), depth: 0, events: events(css, pe))
                    roots.append((Double(css["z-index"] ?? "") ?? 0, n))
                } else if depth < 6 { walk(c, depth: depth + 1, events: events(css, pe)) }
            }
        }
        if case .obj(let b) = body { walk(b, depth: 0, events: true) }
        return roots.enumerated().sorted { $0.element.z != $1.element.z ? $0.element.z < $1.element.z : $0.offset < $1.offset }.map { $0.element.n }
    }

    static func tappable(_ e: JSObject, _ tag: String) -> Bool {
        if ["BUTTON", "A", "LABEL", "INPUT", "SELECT"].contains(tag) { return true }
        for t in ["onclick", "onpointerdown", "onmousedown", "ontouchstart"] where e[t].asObj?.call != nil { return true }
        if case .obj(let ls) = e["_listeners"] { for t in tapTypes { if case .arr(let l) = ls[t], !l.a.isEmpty { return true } } }
        return false
    }

    // ---- CSS values
    // a length in px: px, vw, vh, % of the given basis, em of the font size, a plain 0; nil for auto or what is not read
    static func px(_ v: String?, basis: Double = 0, em: Double = 16, vw: Double = JSHost.viewport.w, vh: Double = JSHost.viewport.h) -> Double? {
        guard var s = v?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasPrefix("calc(") || s.hasPrefix("min(") || s.hasPrefix("max(") || s.hasPrefix("clamp(") { return calc(s, basis: basis, em: em, vw: vw, vh: vh) }
        if s == "0" { return 0 }
        // env(safe-area-inset-*, fallback): the app keeps the page inside the safe area itself, so 0 (or the fallback)
        if s.hasPrefix("env("), s.hasSuffix(")") {
            let inner = s.dropFirst(4).dropLast()
            if let c = inner.firstIndex(of: ",") { return px(String(inner[inner.index(after: c)...]), basis: basis, em: em, vw: vw, vh: vh) ?? 0 }
            return 0
        }
        func num(_ suffix: String) -> Double? { s.hasSuffix(suffix) ? Double(s.dropLast(suffix.count)) : nil }
        if let n = num("px") { return n }
        if let n = num("vw") { return n * vw / 100 }
        if let n = num("vh") { return n * vh / 100 }
        if let n = num("%") { return n * basis / 100 }
        if let n = num("rem") { return n * 16 }
        if let n = num("em") { return n * em }
        s = s.lowercased()
        return Double(s)
    }
    // calc(), min(), max() and clamp() of lengths: + and - between terms, the functions' arguments by commas
    static func calc(_ s: String, basis: Double, em: Double, vw: Double, vh: Double) -> Double? {
        guard let o = s.firstIndex(of: "("), s.hasSuffix(")") else { return nil }
        let name = String(s[..<o]), inner = String(s[s.index(after: o)..<s.index(before: s.endIndex)])
        var args: [String] = [], depth = 0, cur = ""
        for ch in inner { if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }; if ch == "," && depth == 0 { args.append(cur); cur = "" } else { cur.append(ch) } }
        args.append(cur)
        func sum(_ e: String) -> Double? {
            var total = 0.0, sign = 1.0, tok = "", d = 0
            func take() -> Bool { let t = tok.trimmingCharacters(in: .whitespaces); tok = ""; if t.isEmpty { return true }; guard let v = px(t, basis: basis, em: em, vw: vw, vh: vh) else { return false }; total += sign * v; return true }
            let cs = Array(e)
            for (i, ch) in cs.enumerated() {
                if ch == "(" { d += 1 } else if ch == ")" { d -= 1 }
                // a + or - between terms has spaces around it in CSS
                if d == 0, ch == "+" || ch == "-", i > 0, cs[i - 1] == " " { if !take() { return nil }; sign = ch == "+" ? 1 : -1; continue }
                tok.append(ch)
            }
            return take() ? total : nil
        }
        let vals = args.map(sum)
        if vals.contains(where: { $0 == nil }) { return nil }
        let v = vals.map { $0! }
        switch name {
        case "calc": return v.first
        case "min": return v.min()
        case "max": return v.max()
        case "clamp": return v.count == 3 ? max(v[0], min(v[1], v[2])) : nil
        default: return nil
        }
    }
    // padding / margin: 1 to 4 values, then their -left etc.; [top, right, bottom, left]
    static func sides(_ css: [String: String], _ name: String, em: Double) -> [Double] {
        var out = [0.0, 0, 0, 0]
        if let s = css[name] {
            let p = s.split(separator: " ").map { px(String($0), em: em) ?? 0 }
            switch p.count { case 1: out = [p[0], p[0], p[0], p[0]]; case 2: out = [p[0], p[1], p[0], p[1]]; case 3: out = [p[0], p[1], p[2], p[1]]; case 4...: out = Array(p[0..<4]); default: break }
        }
        for (i, k) in ["top", "right", "bottom", "left"].enumerated() { if let v = px(css[name + "-" + k], em: em) { out[i] = v } }
        return out
    }
    // the text's style: font (shorthand), font-size, font-weight, font-family, color, letter-spacing, text-transform
    static func font(_ css: [String: String], _ inherit: HUDFont) -> HUDFont {
        var f = inherit
        if let s = css["font"] {
            for w in s.split(separator: " ") {
                let p = String(w).lowercased()
                let sizePart = p.split(separator: "/").first.map(String.init) ?? p
                if let v = px(sizePart, em: inherit.size), sizePart.contains("px") || sizePart.contains("em") || sizePart.contains("vw") || sizePart.hasPrefix("clamp") { f.size = v }
                else if let v = Double(p), v >= 100, v <= 1000 { f.weight = v }
                else if p == "bold" || p == "bolder" { f.weight = 700 }
            }
            f.mono = s.lowercased().contains("mono") || s.lowercased().contains("menlo")
        }
        if let v = px(css["font-size"], em: inherit.size) { f.size = v }
        if let w = css["font-weight"] { f.weight = Double(w) ?? (w.hasPrefix("bold") ? 700 : 400) }
        if let fam = css["font-family"]?.lowercased() { f.mono = fam.contains("mono") || fam.contains("menlo") }
        if let c = css["color"] { f.color = c }
        if let ls = css["letter-spacing"] { f.tracking = ls == "normal" ? 0 : px(ls, em: f.size) ?? 0 }
        if let t = css["text-transform"] { f.upper = t == "uppercase" }
        if let a = css["text-align"] { f.align = a }
        if let sh = css["text-shadow"] { f.shadow = sh != "none" }
        return f
    }
    // a color in a background shorthand: its first color word (a gradient or a picture is not drawn)
    static func backgroundColor(_ css: [String: String]) -> String? {
        if let c = css["background-color"] { return c }
        guard let b = css["background"], b != "none" else { return nil }
        if b.contains("gradient(") || b.contains("url(") {
            // the gradient's first color stands for it
            if let r = b.range(of: #"(#[0-9a-fA-F]{3,8}|rgba?\([^)]*\))"#, options: .regularExpression) { return String(b[r]) }
            return nil
        }
        if let r = b.range(of: #"^(#[0-9a-fA-F]{3,8}|rgba?\([^)]*\)|hsla?\([^)]*\)|[a-z]+)"#, options: .regularExpression) { return String(b[r]) }
        return nil
    }
    // a border: width and color (border, or border-width and border-color); none when it is 0 or none
    static func border(_ css: [String: String]) -> (Double, String)? {
        var w = 0.0, c = "currentcolor"
        if let b = css["border"] {
            if b == "0" || b == "none" { return nil }
            for p in b.split(separator: " ") {
                let s = String(p)
                if let v = px(s) { w = v } else if !["solid", "dashed", "dotted", "double"].contains(s) { c = s }
            }
            if let r = b.range(of: #"rgba?\([^)]*\)"#, options: .regularExpression) { c = String(b[r]) }
        }
        if let v = px(css["border-width"]) { w = v }
        if let v = css["border-color"] { c = v }
        if w <= 0 { return nil }
        return (w, c)
    }

    // ---- inline SVG: rect, circle, ellipse, path (M L H V C S Q T Z, either case), polygon; fill, stroke, opacity
    static func svg(_ e: JSObject) -> (view: [Double], w: Double, h: Double, shapes: [HUDShape]) {
        func attr(_ o: JSObject, _ k: String) -> String? { let v = JS.obj(o).method("getAttribute", .str(k)); return v.isNullish ? nil : v.s }
        func num(_ o: JSObject, _ k: String) -> Double { attr(o, k).flatMap { Double($0.replacingOccurrences(of: "px", with: "")) } ?? 0 }
        let vb = (attr(e, "viewBox") ?? attr(e, "viewbox"))?.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) } ?? []
        let w = num(e, "width"), h = num(e, "height")
        let view = vb.count == 4 ? vb : [0, 0, w > 0 ? w : 24, h > 0 ? h : 24]
        var shapes: [HUDShape] = []
        func walk(_ o: JSObject, _ inFill: String?, _ inStroke: String?, _ inWidth: Double) {
            guard case .arr(let l) = o["children"] else { return }
            for case .obj(let c) in l.a {
                let tag = c["tagName"].s.lowercased()
                let fill = attr(c, "fill") ?? inFill, stroke = attr(c, "stroke") ?? inStroke
                let sw = attr(c, "stroke-width").flatMap(Double.init) ?? inWidth
                if tag == "g" { walk(c, fill, stroke, sw); continue }
                var s = HUDShape(fill: fill == "none" ? nil : (fill ?? "#000"), stroke: stroke == "none" ? nil : stroke, width: sw)
                s.opacity = (attr(c, "opacity").flatMap(Double.init) ?? 1) * (attr(c, "fill-opacity").flatMap(Double.init) ?? 1)
                s.round = attr(c, "stroke-linejoin") == "round" || attr(c, "stroke-linecap") == "round"
                switch tag {
                case "rect":
                    let x = num(c, "x"), y = num(c, "y"), rw = num(c, "width"), rh = num(c, "height"), rx = min(max(num(c, "rx"), num(c, "ry")), min(rw, rh) / 2)
                    if rx > 0 {
                        let k = rx * 0.5523
                        s.segs = [.move(x + rx, y), .line(x + rw - rx, y), .cubic(x + rw - rx + k, y, x + rw, y + rx - k, x + rw, y + rx), .line(x + rw, y + rh - rx),
                                  .cubic(x + rw, y + rh - rx + k, x + rw - rx + k, y + rh, x + rw - rx, y + rh), .line(x + rx, y + rh),
                                  .cubic(x + rx - k, y + rh, x, y + rh - rx + k, x, y + rh - rx), .line(x, y + rx), .cubic(x, y + rx - k, x + rx - k, y, x + rx, y), .close]
                    } else { s.segs = [.move(x, y), .line(x + rw, y), .line(x + rw, y + rh), .line(x, y + rh), .close] }
                case "circle", "ellipse":
                    let cx = num(c, "cx"), cy = num(c, "cy"), rx = tag == "circle" ? num(c, "r") : num(c, "rx"), ry = tag == "circle" ? num(c, "r") : num(c, "ry")
                    let kx = rx * 0.5523, ky = ry * 0.5523
                    s.segs = [.move(cx + rx, cy), .cubic(cx + rx, cy + ky, cx + kx, cy + ry, cx, cy + ry), .cubic(cx - kx, cy + ry, cx - rx, cy + ky, cx - rx, cy),
                              .cubic(cx - rx, cy - ky, cx - kx, cy - ry, cx, cy - ry), .cubic(cx + kx, cy - ry, cx + rx, cy - ky, cx + rx, cy), .close]
                case "path": s.segs = path(attr(c, "d") ?? "")
                case "polygon", "polyline":
                    let p = (attr(c, "points") ?? "").split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
                    for i in stride(from: 0, to: p.count - 1, by: 2) { s.segs.append(i == 0 ? .move(p[i], p[i + 1]) : .line(p[i], p[i + 1])) }
                    if tag == "polygon" { s.segs.append(.close) }
                default: continue
                }
                shapes.append(s)
            }
        }
        walk(e, nil, nil, 1)
        return (view, w > 0 ? w : view[2], h > 0 ? h : view[3], shapes)
    }
    // path data to absolute segments
    static func path(_ d: String) -> [HUDShape.Seg] {
        var toks: [String] = [], cur = ""
        func flush() { if !cur.isEmpty { toks.append(cur); cur = "" } }
        for ch in d {
            if ch.isLetter && ch != "e" && ch != "E" { flush(); toks.append(String(ch)) }
            else if ch == "," || ch == " " || ch == "\n" || ch == "\t" { flush() }
            else if ch == "-" && !cur.isEmpty && !cur.hasSuffix("e") { flush(); cur.append(ch) }
            else if ch == "." && cur.contains(".") { flush(); cur.append(ch) }
            else { cur.append(ch) }
        }
        flush()
        var out: [HUDShape.Seg] = [], i = 0, cmd: Character = "M", x = 0.0, y = 0.0, sx = 0.0, sy = 0.0, lcx = 0.0, lcy = 0.0, lqx = 0.0, lqy = 0.0
        var prev: Character = " "
        func n() -> Double? { guard i < toks.count, let v = Double(toks[i]) else { return nil }; i += 1; return v }
        while i < toks.count {
            if let c = toks[i].first, c.isLetter { cmd = c; i += 1; if c == "z" || c == "Z" { out.append(.close); x = sx; y = sy; prev = c; continue } }
            let rel = cmd.isLowercase, ox = rel ? x : 0, oy = rel ? y : 0
            switch cmd.uppercased() {
            case "M":
                guard let a = n(), let b = n() else { i = toks.count; break }
                x = ox + a; y = oy + b; sx = x; sy = y; out.append(.move(x, y)); cmd = rel ? "l" : "L"
            case "L": guard let a = n(), let b = n() else { i = toks.count; break }; x = ox + a; y = oy + b; out.append(.line(x, y))
            case "H": guard let a = n() else { i = toks.count; break }; x = (rel ? x : 0) + a; out.append(.line(x, y))
            case "V": guard let b = n() else { i = toks.count; break }; y = (rel ? y : 0) + b; out.append(.line(x, y))
            case "C":
                guard let a = n(), let b = n(), let c = n(), let d2 = n(), let e = n(), let f = n() else { i = toks.count; break }
                lcx = ox + c; lcy = oy + d2; x = ox + e; y = oy + f; out.append(.cubic(ox + a, oy + b, lcx, lcy, x, y))
            case "S":
                guard let c = n(), let d2 = n(), let e = n(), let f = n() else { i = toks.count; break }
                let smooth = "CcSs".contains(prev), ax = smooth ? 2 * x - lcx : x, ay = smooth ? 2 * y - lcy : y
                lcx = ox + c; lcy = oy + d2; x = ox + e; y = oy + f; out.append(.cubic(ax, ay, lcx, lcy, x, y))
            case "Q":
                guard let a = n(), let b = n(), let e = n(), let f = n() else { i = toks.count; break }
                lqx = ox + a; lqy = oy + b; x = ox + e; y = oy + f; out.append(.quad(lqx, lqy, x, y))
            case "T":
                guard let e = n(), let f = n() else { i = toks.count; break }
                let smooth = "QqTt".contains(prev)
                lqx = smooth ? 2 * x - lqx : x; lqy = smooth ? 2 * y - lqy : y; x = ox + e; y = oy + f; out.append(.quad(lqx, lqy, x, y))
            default: i = toks.count          // an arc or what is not read: the path ends there
            }
            prev = cmd
        }
        return out
    }
}
