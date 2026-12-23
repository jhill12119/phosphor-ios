import ImageIO
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The browser the translated game runs in: window (jsGlobal), document and its elements, the 2D canvas context,
// timers and animation frames, localStorage, fetch, Image and the other constructors the game uses, and PH_Engine,
// the engine phosphor.js's WebGL Engine is replaced by. Host objects are lenient: a method one lacks is noted
// (jsHostMissing) and does nothing, so the game keeps running while the surface grows.
//
// This first host draws nothing. Elements keep their properties and listeners; the engine runs phosphor.js's frame
// loop and hands each render to JSHost.renderHook (the Metal renderer plugs in there).

enum JSHost {
    // timers and animation frames run on the main queue; frame(now:) runs the animation frame callbacks
    private static var timers: [Int: DispatchWorkItem] = [:]
    private static var nextTimer = 1
    private static var rafs: [(Int, JS)] = []
    static var rafCount: Int { rafs.count }
    private static var nextRaf = 1
    static var renderHook: ((JS, JS) -> Void)?
    static var metal: PHMetal?                    // the Metal engine, when there is one: it is told what geometry is dropped
    static var lastScene: JS = .undefined, lastCamera: JS = .undefined
    static var lastEngine: JS = .undefined            // the engine that rendered last (its lodBias, shadows, shadowRange)
    static var fetchHandler: ((String) -> Data?)?
    static var renders = 0, meshesDrawn = 0
    static var viewport = (w: 1180.0, h: 820.0, scale: 2.0)

    // Reproducible runs (jsClock set, tools/parity): timers wait on the virtual clock and run in advance(to:), and
    // the runner waits for inFlight (requests not yet answered) to reach 0 before each step, as the web side does.
    static var inFlight = 0
    private static var vtimers: [(id: Int, due: Double, f: JS, rest: [JS], every: Double?)] = []
    static func advance(to t: Double) {
        jsClock = t
        while let i = vtimers.indices.filter({ vtimers[$0].due <= t }).min(by: { (vtimers[$0].due, vtimers[$0].id) < (vtimers[$1].due, vtimers[$1].id) }) {
            let v = vtimers[i]
            if let e = v.every { vtimers[i].due += e } else { vtimers.remove(at: i) }
            if v.f.asObj?.call != nil { v.f.callArgs(v.rest) }
            jsReportPending()
        }
    }
    static func frame(now: Double) {
        let due = rafs; rafs = []
        jsReportPending()   // an error left by Swift outside any callback is reported here, not thrown in the game's frame
        for (_, f) in due { f.call(.num(now)); jsReportPending() }
    }

    // ------------------------------------------------------------------ helpers
    static func fn(_ f: @escaping ([JS]) -> JS) -> JS { jsHostFn(f) }
    static func arg(_ a: [JS], _ i: Int) -> JS { i < a.count ? a[i] : .undefined }
    static func obj(_ cls: String, _ p: [(String, JS)] = []) -> JSObject { let o = JSObject(p); o.cls = cls; o.lenient = true; return o }
    static func resolved(_ v: JS) -> JS { jsResolved(v) }

    // listeners: el.addEventListener(type, f), kept so the app's own input can dispatch to them later
    static func addEvents(_ o: JSObject) {
        let ls = JSObject()
        o["addEventListener"] = fn { a in
            let t = arg(a, 0).s
            if case .undefined = ls[t] { ls[t] = .array([]) }
            if case .arr(let l) = ls[t] { l.a.append(arg(a, 1)) }
            return .undefined
        }
        o["removeEventListener"] = fn { a in
            if case .arr(let l) = ls[arg(a, 0).s] { l.a.removeAll { jsStrictEq($0, arg(a, 1)) } }
            return .undefined
        }
        o["dispatchEvent"] = fn { a in
            let e = arg(a, 0), t = e["type"].s
            if case .arr(let l) = ls[t] { for f in l.a { f.call(e); jsReportPending() } }
            let on = o["on" + t]; if on.asObj?.call != nil { on.call(e); jsReportPending() }
            return .bool(true)
        }
        o["_listeners"] = .obj(ls)
    }

    // an event from outside the page (the app's own buttons and touches over the game's HTML): it reaches the element,
    // then its parents in turn until one stops it, as a click or pointer event does in a browser
    @discardableResult
    static func fire(_ el: JS, _ type: String, _ props: [(String, JS)] = []) -> JS {
        var stop = false
        let e = obj("Event", [("type", .str(type)), ("target", el), ("bubbles", true), ("defaultPrevented", false)] + props)
        e["stopPropagation"] = fn { _ in stop = true; return .undefined }
        e["stopImmediatePropagation"] = e["stopPropagation"]
        e["preventDefault"] = fn { _ in e["defaultPrevented"] = true; return .undefined }
        var x = el
        while case .obj(let o) = x, !stop {
            e["currentTarget"] = x
            if o["dispatchEvent"].asObj?.call != nil { _ = x.method("dispatchEvent", .obj(e)) }
            x = o["parentNode"]
        }
        jsReportPending(); jsDrainMicrotasks()
        return .obj(e)
    }

    // ------------------------------------------------------------------ elements
    private static var byId: [String: JS] = [:]
    // ---- the page's CSS, as far as sizes go: px lengths of an element's inline style and of #id rules in <style>
    // elements (with @media (max-width) rules where the viewport is that narrow; later rules win, as in CSS)
    private final class Weak { weak var o: JSObject?; init(_ o: JSObject) { self.o = o } }
    private static var styleEls: [Weak] = []
    private static var cssCache: (key: String, rules: [(sel: String, decl: String)])?
    static func cssRules() -> [(sel: String, decl: String)] {
        styleEls.removeAll { $0.o == nil }
        let texts = styleEls.compactMap { $0.o?["textContent"].s }
        // cheap to tell whether anything changed: the sheets' count and byte lengths (utf8.count is O(1))
        let key = "\(texts.count):\(texts.reduce(0) { $0 &* 31 &+ $1.utf8.count }):\(viewport.w)"
        if let c = cssCache, c.key == key { return c.rules }
        let text = texts.joined(separator: "\n")
        var rules: [(String, String)] = []
        func parse(_ s: Substring) {
            var i = s.startIndex
            while i < s.endIndex {
                guard let open = s[i...].firstIndex(of: "{") else { break }
                let prelude = s[i..<open].trimmingCharacters(in: .whitespacesAndNewlines)
                var depth = 1, j = s.index(after: open)
                while j < s.endIndex && depth > 0 { if s[j] == "{" { depth += 1 } else if s[j] == "}" { depth -= 1 }; j = s.index(after: j) }
                let inner = s[s.index(after: open)..<(depth == 0 ? s.index(before: j) : j)]
                if prelude.hasPrefix("@media") {
                    if let r = prelude.range(of: #"max-width:\s*(\d+)px"#, options: .regularExpression),
                       let n = Double(prelude[r].filter(\.isNumber)), viewport.w <= n { parse(inner) }
                } else if !prelude.hasPrefix("@") {
                    for sel in prelude.split(separator: ",") { rules.append((sel.trimmingCharacters(in: .whitespacesAndNewlines), String(inner))) }
                }
                i = j
            }
        }
        parse(Substring(text))
        cssCache = (key, rules)
        return rules
    }
    static func cssOf(_ o: JSObject) -> [String: Double] {
        var out: [String: Double] = [:]
        func take(_ decl: String) {
            for d in decl.split(separator: ";") {
                let kv = d.split(separator: ":", maxSplits: 1); guard kv.count == 2 else { continue }
                let k = kv[0].trimmingCharacters(in: .whitespaces), v = kv[1].trimmingCharacters(in: .whitespaces)
                guard ["width", "height", "left", "top"].contains(k), v.hasSuffix("px"), let n = Double(v.dropLast(2)) else { continue }
                out[k] = n
            }
        }
        let id = o["id"].s
        if !id.isEmpty { for r in cssRules() where r.sel == "#" + id { take(r.decl) } }
        if case .obj(let st) = o["style"] { for k in ["width", "height", "left", "top"] { let v = st[k]; if case .str(let s) = v, s.hasSuffix("px"), let n = Double(s.dropLast(2)) { out[k] = n } } }
        return out
    }

    // ---- an element's style as the page's CSS and its inline style make it (the app draws the page's HUD from it):
    // the rules whose selector matches (tag, #id, .class, [attr], descendants; a selector with a state such as :hover or
    // a ::before part never matches), by specificity and then order, the inline style over them, !important over all.
    // Names are CSS's (background-color); values as written. Not inherited (the caller passes inheritance down).
    struct StyleRule { let chain: [SelPart]; let spec: Int; let order: Int; let decls: [(String, String, Bool)] }
    private static var styleRuleCache: (key: Int, byId: [String: [StyleRule]], byClass: [String: [StyleRule]], byTag: [String: [StyleRule]], any: [StyleRule])?
    static func declarations(_ decl: String) -> [(String, String, Bool)] {
        var out: [(String, String, Bool)] = [], depth = 0, cur = ""
        func flush() {
            let kv = cur.split(separator: ":", maxSplits: 1); cur = ""
            guard kv.count == 2 else { return }
            var v = kv[1].trimmingCharacters(in: .whitespacesAndNewlines), imp = false
            if let r = v.range(of: "!important") { imp = true; v = v[..<r.lowerBound].trimmingCharacters(in: .whitespaces) }
            out.append((kv[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), v, imp))
        }
        for ch in decl { if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }; if ch == ";" && depth <= 0 { flush() } else { cur.append(ch) } }
        flush()
        return out
    }
    static func kebab(_ s: String) -> String {
        if s.hasPrefix("--") { return s }
        var o = ""; for c in s { if c.isUppercase { o.append("-"); o.append(Character(c.lowercased())) } else { o.append(c) } }
        return o
    }
    static func computedStyle(_ o: JSObject) -> [String: String] {
        let rules = cssRules()
        let key = rules.count &* 31 &+ (cssCache?.key.hashValue ?? 0)
        if styleRuleCache?.key != key {
            var byId: [String: [StyleRule]] = [:], byClass: [String: [StyleRule]] = [:], byTag: [String: [StyleRule]] = [:], any: [StyleRule] = []
            for (i, r) in rules.enumerated() {
                var sel = r.sel
                // :not(...) is dropped (it only narrows); any other state or part leaves the selector out
                while let a = sel.range(of: ":not("), let b = sel[a.upperBound...].firstIndex(of: ")") { sel.removeSubrange(a.lowerBound...b) }
                if sel.replacingOccurrences(of: ":checked", with: "").contains(":") || sel.contains("*") { continue }
                guard let chain = parseSelector(sel).first, let last = chain.last else { continue }
                let spec = chain.reduce(0) { $0 + ($1.id != nil ? 100 : 0) + 10 * ($1.classes.count + $1.attrs.count + ($1.checked ? 1 : 0)) + ($1.tag != nil ? 1 : 0) }
                let sr = StyleRule(chain: chain, spec: spec, order: i, decls: declarations(r.decl))
                if let id = last.id { byId[id, default: []].append(sr) }
                else if let c = last.classes.first { byClass[c, default: []].append(sr) }
                else if let t = last.tag { byTag[t, default: []].append(sr) }
                else { any.append(sr) }
            }
            styleRuleCache = (key, byId, byClass, byTag, any)
        }
        guard let c = styleRuleCache else { return [:] }
        var cand: [StyleRule] = c.any
        let id = o["id"].s; if !id.isEmpty { cand += c.byId[id] ?? [] }
        for cl in o["className"].s.split(separator: " ") { cand += c.byClass[String(cl)] ?? [] }
        cand += c.byTag[o["tagName"].s] ?? []
        let hit = cand.filter { matches(o, $0.chain) }.sorted { $0.spec != $1.spec ? $0.spec < $1.spec : $0.order < $1.order }
        var out: [String: String] = [:]
        for r in hit { for (k, v, imp) in r.decls where !imp { out[k] = v } }
        if case .obj(let st) = o["style"] {
            for k in st.keys { if case .str(let v) = st[k], !v.isEmpty { out[kebab(k)] = v } else if case .num(let n) = st[k] { out[kebab(k)] = JS.num(n).s } }
        }
        for r in hit { for (k, v, imp) in r.decls where imp { out[k] = v } }
        return out
    }

    static func element(_ tag: String, id: String = "") -> JS {
        let o = obj("Element", [("tagName", .str(tag.uppercased())), ("nodeName", .str(tag.uppercased())),
                                ("className", ""), ("textContent", ""), ("innerText", ""), ("value", ""),
                                ("checked", false), ("disabled", false), ("hidden", false), ("title", ""), ("src", ""), ("href", ""),
                                ("parentNode", .null), ("parentElement", .null), ("nodeType", 1),
                                ("scrollTop", 0), ("scrollLeft", 0), ("scrollHeight", 0), ("tabIndex", 0)])
        // id registers the element for getElementById; innerHTML registers the elements with an id it holds
        var myId = id, html = ""
        o.defineGetter("id", fn { _ in .str(myId) })
        o.defineSetter("id", fn { a in myId = arg(a, 0).s; if !myId.isEmpty { byId[myId] = .obj(o) }; return .undefined })
        o.defineGetter("innerHTML", fn { _ in .str(html) })
        o.defineSetter("innerHTML", fn { a in
            html = arg(a, 0).s
            if case .arr(let k) = o["children"] { k.a = [] }
            o["textContent"] = ""; o["innerText"] = ""          // replaced, as in a browser (the text was added to before)
            parseHTML(html, into: .obj(o))
            return .undefined
        })
        let style = obj("Style")
        // a property by its CSS name (background-color) is the camelCase one a script reads (backgroundColor); --custom stays
        func pn(_ s: String) -> String { s.hasPrefix("--") ? s : jsCamel(s) }
        style["setProperty"] = fn { a in style[pn(arg(a, 0).s)] = arg(a, 1); return .undefined }
        style["getPropertyValue"] = fn { a in let v = style[pn(arg(a, 0).s)]; return v.isNullish ? "" : v }
        style["removeProperty"] = fn { a in style.delete(pn(arg(a, 0).s)); return "" }
        // cssText: its declarations become the style's properties
        style.defineGetter("cssText", fn { _ in "" })
        style.defineSetter("cssText", fn { a in
            for k in style.keys { switch style[k] { case .str, .num: style.delete(k); default: break } }   // it replaces the inline style
            for part in arg(a, 0).s.split(separator: ";") {
                let kv = part.split(separator: ":", maxSplits: 1)
                if kv.count == 2 { style[pn(kv[0].trimmingCharacters(in: .whitespaces))] = .str(kv[1].trimmingCharacters(in: .whitespaces)) }
            }
            return .undefined
        })
        o["style"] = .obj(style)
        // Web Animations: nothing moves on the host; an animation ends after its duration, with fill forwards its last
        // keyframe's styles staying on the element, and finished resolving then (the title page waits on it)
        o["animate"] = fn { a in
            let kf = arg(a, 0), opt = arg(a, 1)
            let ms = opt.isNullish ? 0 : (opt.asObj != nil ? opt["duration"].n : opt.n) + (opt.asObj != nil && !opt["delay"].n.isNaN ? opt["delay"].n : 0)
            var last: JS = .undefined
            if case .arr(let l) = kf { last = l.a.last ?? .undefined }
            else if case .obj(let k) = kf { let p = obj("Keyframe"); for key in k.keys { let v = k[key]; if case .arr(let l) = v { p[key] = l.a.last ?? .undefined } else { p[key] = v } }; last = .obj(p) }
            let keep = ["forwards", "both"].contains(opt["fill"].s)
            let an = obj("Animation", [("playState", "running"), ("currentTime", 0)])
            var cancelled = false
            // what it is, for the app's views to show as it runs (JSAnim)
            var frames: [JS] = []
            if case .arr(let l) = kf { frames = l.a }
            else if case .obj(let k) = kf {          // { opacity: [0, 1], transform: [..] }: a frame per item
                let n = k.keys.compactMap { key -> Int? in if case .arr(let l) = k[key] { return l.a.count }; return nil }.max() ?? 1
                frames = (0..<n).map { i in let f = obj("Keyframe"); for key in k.keys { if case .arr(let l) = k[key] { if i < l.a.count { f[key] = l.a[i] } } else { f[key] = k[key] } }; return .obj(f) }
            }
            let rec = JSAnim(el: o, frames: frames, opt: opt, now: jsNow()); JSAnim.add(rec)
            rec.obj = .obj(an)
            let (done, st) = jsNewPromise()
            an["finished"] = done
            _ = jsGlobal["setTimeout"].call(fn { _ in
                    if cancelled { return .undefined }
                    if keep, case .obj(let k) = last { for key in k.keys where !["offset", "easing", "composite"].contains(key) { style[key] = k[key] } }
                    an["playState"] = "finished"
                    let f = an["onfinish"]; if f.asObj?.call != nil { f.call() }
                    st.resolve(.obj(an)); return .undefined
                }, .num(ms.isFinite ? max(0, ms) : 0))
            an["cancel"] = fn { [weak rec, weak an] _ in cancelled = true; rec?.cancelled = true; an?["playState"] = "idle"; return .undefined }
            an["finish"] = fn { _ in .undefined }; an["pause"] = fn { _ in .undefined }; an["play"] = fn { _ in .undefined }
            an["commitStyles"] = fn { _ in if case .obj(let k) = last { for key in k.keys where key != "offset" { style[key] = k[key] } }; return .undefined }
            return .obj(an)
        }
        // its animations running or holding their end (fill forwards), as a browser's
        o["getAnimations"] = fn { _ in
            let now = jsNow()
            return .array(JSAnim.of(o).filter { $0.running(now) || ["forwards", "both"].contains($0.fill) }.map(\.obj))
        }
        o["dataset"] = .obj(obj("DOMStringMap"))
        // the classes are className's words, read each time: a script that sets className (b.className = 'owBtn') and
        // then toggles a class keeps both, as in a browser
        func classes() -> [String] { o["className"].s.split(separator: " ").map(String.init) }
        func setClasses(_ c: [String]) { o["className"] = .str(c.joined(separator: " ")) }
        let cl = obj("ClassList")
        cl["add"] = fn { a in var c = classes(); for x in a where !c.contains(x.s) { c.append(x.s) }; setClasses(c); return .undefined }
        cl["remove"] = fn { a in var c = classes(); c.removeAll { k in a.contains { $0.s == k } }; setClasses(c); return .undefined }
        cl["contains"] = fn { a in .bool(classes().contains(arg(a, 0).s)) }
        cl["toggle"] = fn { a in
            var c = classes(); let k = arg(a, 0).s, on = a.count > 1 ? arg(a, 1).truthy : !c.contains(k)
            c.removeAll { $0 == k }; if on { c.append(k) }
            setClasses(c); return .bool(on)
        }
        o["classList"] = .obj(cl)
        let kids = JSArray()
        o["children"] = .arr(kids); o["childNodes"] = .arr(kids)
        let attrs = JSObject()
        o["setAttribute"] = fn { a in attrs[arg(a, 0).s] = .str(arg(a, 1).s); if arg(a, 0).s == "id" { JS.obj(o)["id"] = .str(arg(a, 1).s) }; return .undefined }
        o["getAttribute"] = fn { a in let v = attrs[arg(a, 0).s]; return v.isNullish ? .null : v }
        o["hasAttribute"] = fn { a in .bool(attrs.has(arg(a, 0).s)) }
        o["removeAttribute"] = fn { a in attrs.delete(arg(a, 0).s); return .undefined }
        let append = fn { a in
            for c in a {
                if case .obj(let co) = c { co["parentNode"] = .obj(o); co["parentElement"] = .obj(o) }
                kids.a.append(c)
            }
            return arg(a, 0)
        }
        o["appendChild"] = append; o["append"] = append
        o["prepend"] = fn { a in kids.a.insert(contentsOf: a, at: 0); return .undefined }
        o["insertBefore"] = fn { a in
            let i = kids.a.firstIndex { jsStrictEq($0, arg(a, 1)) } ?? kids.a.count
            kids.a.insert(arg(a, 0), at: i); return arg(a, 0)
        }
        o["removeChild"] = fn { a in kids.a.removeAll { jsStrictEq($0, arg(a, 0)) }; return arg(a, 0) }
        o["replaceChildren"] = fn { a in kids.a = a; return .undefined }
        o["remove"] = fn { _ in
            if case .obj(let p) = o["parentNode"], case .arr(let pk) = p["children"] { pk.a.removeAll { if case .obj(let x) = $0 { return x === o }; return false } }
            o["parentNode"] = .null; return .undefined
        }
        o["contains"] = fn { a in
            guard case .obj(var x) = arg(a, 0) else { return false }
            while true { if x === o { return true }; guard case .obj(let p) = x["parentNode"] else { return false }; x = p }
        }
        addQueries(o)
        o["closest"] = fn { a in
            let chains = parseSelector(arg(a, 0).s)
            var x: JSObject? = o
            while let e = x { if chains.contains(where: { matches(e, $0) }) { return .obj(e) }; if case .obj(let p) = e["parentNode"] { x = p } else { x = nil } }
            return .null
        }
        o["matches"] = fn { a in .bool(parseSelector(arg(a, 0).s).contains { matches(o, $0) }) }
        o["getBoundingClientRect"] = fn { _ in
            var w = o["width"].isNullish ? viewport.w : o["clientWidth"].n, h = o["height"].isNullish ? viewport.h : o["clientHeight"].n
            var x = 0.0, y = 0.0
            // a size and place the page's CSS gives it (its inline style, or a #id rule in a <style>): the minimap's 150 px
            let css = cssOf(o)
            if let v = css["width"] { w = v }; if let v = css["height"] { h = v }
            if let v = css["left"] { x = v }; if let v = css["top"] { y = v }
            return .object([("x", .num(x)), ("y", .num(y)), ("left", .num(x)), ("top", .num(y)), ("width", .num(w)), ("height", .num(h)), ("right", .num(x + w)), ("bottom", .num(y + h))])
        }
        o["cloneNode"] = fn { _ in element(tag) }
        o["focus"] = fn { _ in .undefined }; o["blur"] = fn { _ in .undefined }
        o["click"] = fn { _ in let f = o["onclick"]; if f.asObj?.call != nil { f.call(.object([("type", "click"), ("target", .obj(o))])) }; return .undefined }
        o["clientWidth"] = .num(viewport.w); o["clientHeight"] = .num(viewport.h)
        o["offsetWidth"] = .num(viewport.w); o["offsetHeight"] = .num(viewport.h)
        addEvents(o)
        if tag.lowercased() == "style" { styleEls.append(Weak(o)) }
        if tag.lowercased() == "canvas" {
            o["width"] = 300; o["height"] = 150
            var ctx2d: JS?, gl: JS?
            o["getContext"] = fn { a in
                let kind = arg(a, 0).s
                if kind == "2d" { if ctx2d == nil { ctx2d = (canvas2DHook ?? context2D)(.obj(o)) }; return ctx2d! }
                if kind.hasPrefix("webgl") { if gl == nil { gl = glStub(.obj(o)) }; return gl! }
                return .null
            }
            o["toDataURL"] = fn { _ in .str(JSCanvas.dataURL(.obj(o)) ?? "data:,") }
            o["toBlob"] = fn { a in arg(a, 0).call(.null); return .undefined }
        }
        return .obj(o)
    }
    // getElementById: an element with that id (from the page's HTML, innerHTML, or given by the script), else null
    static func byIdOrNull(_ id: String) -> JS {
        if let e = byId[id] { return e }
        jsHostMissingSeen["no element #" + id, default: 0] += 1
        return .null
    }
    static func applyAttrs(_ e: JS, _ attrs: [(String, String)]) {
        for (k, v) in attrs {
            switch k {
            case "class": for c in v.split(separator: " ") { e["classList"].method("add", .str(String(c))) }
            case "checked", "disabled", "hidden", "multiple", "selected": e[k] = true
            case "style": for part in v.split(separator: ";") { let kv = part.split(separator: ":", maxSplits: 1); if kv.count == 2 { e["style"][jsCamel(kv[0].trimmingCharacters(in: .whitespaces))] = .str(kv[1].trimmingCharacters(in: .whitespaces)) } }
            case "id": e["id"] = .str(v)
            default: if k.hasPrefix("data-") { e["dataset"][jsCamel(String(k.dropFirst(5)))] = .str(v) } else if !k.hasPrefix("on") { e[k] = .str(v) }
            }
            if k != "id" { e.method("setAttribute", .str(k), .str(v)) }
        }
    }

    // ------------------------------------------------------------------ HTML (the page's body, innerHTML): a tolerant parser
    static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
    static let tokenRe = try! NSRegularExpression(pattern: #"<!--[\s\S]*?-->|<(/?)([a-zA-Z][\w-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>|[^<]+|<"#)
    static let attrRe = try! NSRegularExpression(pattern: #"([^\s"'>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+)))?"#)
    static func entities(_ t: String) -> String {
        guard t.contains("&") else { return t }
        return t.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&nbsp;", with: "\u{a0}").replacingOccurrences(of: "&amp;", with: "&")
    }
    static func parseHTML(_ html: String, into root: JS) {
        let ns = html as NSString
        var stack: [JS] = [root]
        for m in tokenRe.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tok = ns.substring(with: m.range)
            if tok.hasPrefix("<!--") { continue }
            if m.range(at: 2).location == NSNotFound {           // text
                let t = entities(tok), top = stack.last!
                if !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { top["textContent"] = .str(top["textContent"].s + t); top["innerText"] = top["textContent"] }
                continue
            }
            let tag = ns.substring(with: m.range(at: 2)).lowercased()
            if ns.substring(with: m.range(at: 1)) == "/" {
                if let i = stack.lastIndex(where: { $0["tagName"].s == tag.uppercased() }), i > 0 { stack.removeSubrange(i...) }
                continue
            }
            let body = m.range(at: 3).location == NSNotFound ? "" : ns.substring(with: m.range(at: 3))
            var attrs: [(String, String)] = []
            let bs = body as NSString
            for a in attrRe.matches(in: body, range: NSRange(location: 0, length: bs.length)) {
                let v = (2...4).lazy.map { a.range(at: $0) }.first { $0.location != NSNotFound }.map { bs.substring(with: $0) } ?? ""
                attrs.append((bs.substring(with: a.range(at: 1)).lowercased(), entities(v)))
            }
            let e = element(tag)
            applyAttrs(e, attrs)
            stack.last!.method("appendChild", e)
            if !voidTags.contains(tag), !body.hasSuffix("/") { stack.append(e) }
        }
    }
    // the page's body (tools/js2swift/fetch.js writes it beside the scripts)
    static func loadBody(_ html: String) { parseHTML(html, into: jsGlobal["document"]["body"]) }
    // A saved project (its JSON, as the cloud drive keeps it) put in this browser's project list, as the editor's save
    // does (creator.html save: localStorage ph_projects[pid]); opened with ?pid=<pid> the page loads it from there, as the
    // web does a project already in the browser. Returns the query to open it with; nil when the JSON is not a project.
    static func seedProject(_ text: String) -> String? {
        let J = jsGlobal["JSON"], ls = jsGlobal["localStorage"]
        let p = J.method("parse", .str(text)), pid = p["_pid"].s
        guard !pid.isEmpty, case .arr = p["stages"] else { return nil }
        var reg = J.method("parse", ls.method("getItem", "ph_projects"))
        if reg.asObj == nil || reg.isNullish { reg = J.method("parse", "{}") }
        let rec = J.method("parse", "{}")
        rec["name"] = p["name"]; rec["updated"] = .num((Date().timeIntervalSince1970 * 1000).rounded())
        if case .arr(let st) = p["stages"] {
            rec["stages"] = .num(Double(st.a.count))
            rec["objects"] = .num(st.a.reduce(0) { n, s in if case .arr(let o) = s["objects"] { return n + Double(o.a.count) }; return n })
        }
        rec["data"] = p
        reg[pid] = rec
        _ = ls.method("setItem", "ph_projects", J.method("stringify", reg))
        _ = ls.method("setItem", "ph3_project", .str(pid))
        return "?pid=" + pid
    }

    // ------------------------------------------------------------------ selectors: tag, #id, .class, [attr], [attr=v], :checked; descendants
    struct SelPart { var tag: String?; var id: String?; var classes: [String] = []; var attrs: [(String, String?)] = []; var checked = false }
    static let partRe = try! NSRegularExpression(pattern: #"([#.]?)([\w-]+)|\[\s*([\w-]+)\s*(?:[~^$*|]?=\s*["']?([^"'\]]*)["']?)?\s*\]|:([\w-]+)(\([^)]*\))?"#)
    static var selCache: [String: [[SelPart]]] = [:]
    static func parseSelector(_ sel: String) -> [[SelPart]] {
        if let c = selCache[sel] { return c }
        let chains: [[SelPart]] = sel.split(separator: ",").map { one in
            one.replacingOccurrences(of: ">", with: " ").replacingOccurrences(of: "+", with: " ").replacingOccurrences(of: "~", with: " ")
                .split(separator: " ").map { comp in
                    var p = SelPart(); let cs = String(comp), ns = cs as NSString
                    for m in partRe.matches(in: cs, range: NSRange(location: 0, length: ns.length)) {
                        func g(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
                        if let name = g(2) { switch g(1) { case "#": p.id = name; case ".": p.classes.append(name); default: p.tag = name.uppercased() } }
                        else if let an = g(3) { p.attrs.append((an, g(4))) }
                        else if g(5) == "checked" { p.checked = true }
                    }
                    return p
                }
        }
        selCache[sel] = chains
        return chains
    }
    static func matchPart(_ o: JSObject, _ p: SelPart) -> Bool {
        if let t = p.tag, o["tagName"].s != t { return false }
        if let i = p.id, o["id"].s != i { return false }
        if !p.classes.isEmpty { let cl = o["className"].s.split(separator: " "); if !p.classes.allSatisfy({ c in cl.contains { $0 == c } }) { return false } }
        for (an, av) in p.attrs {
            let v = JS.obj(o).method("getAttribute", .str(an))
            if v.isNullish { return false }
            if let av = av, v.s != av { return false }
        }
        if p.checked, !o["checked"].truthy { return false }
        return true
    }
    static func matches(_ o: JSObject, _ chain: [SelPart]) -> Bool {
        guard let last = chain.last, o["nodeType"].n == 1, matchPart(o, last) else { return false }
        var i = chain.count - 2, cur: JSObject? = o["parentNode"].asObj
        while i >= 0, let c = cur { if matchPart(c, chain[i]) { i -= 1 }; cur = c["parentNode"].asObj }
        return i < 0
    }
    static func query(_ root: JSObject, _ sel: String, all: Bool) -> [JSObject] {
        let chains = parseSelector(sel)
        var out: [JSObject] = []
        func walk(_ o: JSObject) -> Bool {
            guard case .arr(let k) = o["children"] else { return false }
            for c in k.a {
                guard case .obj(let co) = c, co["nodeType"].n == 1 else { continue }
                if chains.contains(where: { matches(co, $0) }) { out.append(co); if !all { return true } }
                if walk(co) { return true }
            }
            return false
        }
        _ = walk(root)
        return out
    }
    static func addQueries(_ o: JSObject) {
        o["querySelector"] = fn { a in query(o, arg(a, 0).s, all: false).first.map { .obj($0) } ?? .null }
        o["querySelectorAll"] = fn { a in .array(query(o, arg(a, 0).s, all: true).map { .obj($0) }) }
        o["getElementsByTagName"] = fn { a in .array(query(o, arg(a, 0).s, all: true).map { .obj($0) }) }
        o["getElementsByClassName"] = fn { a in .array(query(o, arg(a, 0).s.split(separator: " ").map { "." + $0 }.joined(), all: true).map { .obj($0) }) }
    }
    static func jsCamel(_ s: String) -> String { let p = s.split(separator: "-"); return p.enumerated().map { $0 == 0 ? String($1) : $1.prefix(1).uppercased() + $1.dropFirst() }.joined() }

    // the 2D context: it keeps its state; drawing is not done yet (a CoreGraphics one replaces this)
    // a drawing 2D context (JSCanvas, on Apple platforms) in place of the no-op one below
    static var canvas2DHook: ((JS) -> JS)?
    static func context2D(_ canvas: JS) -> JS {
        let c = obj("CanvasRenderingContext2D", [("canvas", canvas), ("fillStyle", "#000"), ("strokeStyle", "#000"), ("lineWidth", 1),
                                                   ("font", "10px sans-serif"), ("textAlign", "start"), ("textBaseline", "alphabetic"), ("globalAlpha", 1)])
        c["measureText"] = fn { a in
            let px = Double(c["font"].s.split(separator: "p").first.flatMap { Double($0.split(separator: " ").last ?? "") } ?? 10) ?? 10
            return .object([("width", .num(Double(arg(a, 0).s.count) * px * 0.55)), ("actualBoundingBoxAscent", .num(px * 0.8)), ("actualBoundingBoxDescent", .num(px * 0.2))])
        }
        let imageData = { (w: Double, h: Double) -> JS in
            .object([("width", .num(w)), ("height", .num(h)), ("data", .nums(JSNums(count: max(0, jsInt(w * h * 4)), kind: .u8c)))])
        }
        c["getImageData"] = fn { a in imageData(arg(a, 2).n, arg(a, 3).n) }
        c["createImageData"] = fn { a in imageData(arg(a, 0).n, arg(a, 1).n) }
        let gradient = fn { _ in let g = obj("CanvasGradient"); g["addColorStop"] = fn { _ in .undefined }; return .obj(g) }
        c["createLinearGradient"] = gradient; c["createRadialGradient"] = gradient; c["createConicGradient"] = gradient
        c["createPattern"] = fn { _ in .obj(obj("CanvasPattern")) }
        c["getTransform"] = fn { _ in .object([("a", 1), ("b", 0), ("c", 0), ("d", 1), ("e", 0), ("f", 0)]) }
        c["isPointInPath"] = fn { _ in false }
        c["getLineDash"] = fn { _ in .array([]) }
        for m in ["save", "restore", "beginPath", "closePath", "moveTo", "lineTo", "arc", "arcTo", "rect", "roundRect", "ellipse",
                  "quadraticCurveTo", "bezierCurveTo", "fill", "stroke", "fillRect", "strokeRect", "clearRect", "fillText", "strokeText",
                  "drawImage", "putImageData", "translate", "rotate", "scale", "setTransform", "resetTransform", "transform", "clip", "setLineDash"] {
            c[m] = fn { _ in .undefined }
        }
        return .obj(c)
    }

    // WebGL, for the game's few direct calls (deleting textures, reading pixels back): handles and no-ops
    static func glStub(_ canvas: JS) -> JS {
        let g = obj("WebGL2RenderingContext", [("canvas", canvas), ("drawingBufferWidth", canvas["width"]), ("drawingBufferHeight", canvas["height"])])
        let consts: [(String, Double)] = [("TEXTURE_2D", 3553), ("RGBA", 6408), ("UNSIGNED_BYTE", 5121), ("FLOAT", 5126), ("LINEAR", 9729), ("NEAREST", 9728),
                                         ("CLAMP_TO_EDGE", 33071), ("REPEAT", 10497), ("TEXTURE_MIN_FILTER", 10241), ("TEXTURE_MAG_FILTER", 10240),
                                         ("TEXTURE_WRAP_S", 10242), ("TEXTURE_WRAP_T", 10243), ("FRAMEBUFFER", 36160), ("COLOR_ATTACHMENT0", 36064),
                                         ("UNPACK_FLIP_Y_WEBGL", 37440), ("R8", 33321), ("R16F", 33325), ("R32F", 33326), ("FLOAT", 5126), ("HALF_FLOAT", 5131), ("TEXTURE12", 33996), ("RED", 6403), ("RGBA8", 32856), ("TEXTURE0", 33984)]
        for (k, v) in consts { g[k] = .num(v) }
        // what hq.js asks for (its sky photo's float mip chain, its material texture array)
        for (k, v) in [("TEXTURE_2D_ARRAY", 35866.0), ("RGBA16F", 34842), ("RGBA8", 32856), ("LINEAR_MIPMAP_LINEAR", 9987), ("TEXTURE_MAX_LEVEL", 33085),
                       ("UNPACK_PREMULTIPLY_ALPHA_WEBGL", 37441), ("TEXTURE6", 33990), ("TEXTURE9", 33993)] where g[k].isNullish { g[k] = .num(v) }
        for m in ["createTexture", "createFramebuffer", "createBuffer", "createRenderbuffer"] { g[m] = fn { _ in .obj(obj("WebGLObject")) } }
        // a texture made from numbers (texImage2D with a typed array: waterdepth.js's depth map) keeps them, a copy as
        // WebGL's upload is, for the Metal engine (PHMetal draws the water with it); image textures are the engine's own
        var bound: JSObject? = nil
        g["bindTexture"] = fn { a in bound = arg(a, 1).asObj; return .undefined }
        g["texImage2D"] = fn { a in
            if a.count >= 9, let t = bound, case .nums(let x) = arg(a, 8).norm {
                let level = jsInt(arg(a, 1).n)
                // each mip level the game makes itself (hq.js's sky photo): kept for the Metal engine (PHMetal hqEnv)
                let k = ObjectIdentifier(t)
                if level == 0 { glLevels[k] = [:] }
                if level > 0 || jsInt(arg(a, 2).n) == 34842 {
                    glLevels[k, default: [:]][level] = (jsInt(arg(a, 3).n), jsInt(arg(a, 4).n), x.a.map { Float($0) })
                    glTexOwners[k] = Weak(t)
                }
                if level == 0 {
                    t["_w"] = arg(a, 3); t["_h"] = arg(a, 4); t["_format"] = arg(a, 2)
                    if jsInt(arg(a, 2).n) != 34842 { t["_data"] = .nums(JSNums(x.a, kind: x.kind)) }
                }
                t["_ver"] = .num(t["_ver"].n.isNaN ? 1 : t["_ver"].n + 1)
            }
            return .undefined
        }
        // a texture array (hq.js: per material class two layers of RGBA8): its size, then each layer's bytes
        g["texStorage3D"] = fn { a in
            if let t = bound {
                let k = ObjectIdentifier(t)
                glArrays[k] = (jsInt(arg(a, 3).n), jsInt(arg(a, 4).n), jsInt(arg(a, 5).n), [:])
                glTexOwners[k] = Weak(t)
                t["_ver"] = .num(t["_ver"].n.isNaN ? 1 : t["_ver"].n + 1)
            }
            return .undefined
        }
        g["texSubImage3D"] = fn { a in
            guard let t = bound, jsInt(arg(a, 1).n) == 0, case .nums(let x) = arg(a, 10).norm, var A = glArrays[ObjectIdentifier(t)] else { return .undefined }
            let z = jsInt(arg(a, 4).n), w = jsInt(arg(a, 5).n), h = jsInt(arg(a, 6).n)
            guard w == A.w, h == A.h, z >= 0, z < A.n, x.a.count >= w * h * 4 else { return .undefined }
            A.layers[z] = x.a.prefix(w * h * 4).map { UInt8(max(0, min(255, $0))) }
            glArrays[ObjectIdentifier(t)] = A
            t["_ver"] = .num(t["_ver"].n.isNaN ? 1 : t["_ver"].n + 1)
            return .undefined
        }
        g["activeTexture"] = fn { _ in .undefined }
        g["texParameterf"] = fn { _ in .undefined }
        g["getParameter"] = fn { _ in .num(16) }
        for m in ["deleteTexture", "deleteFramebuffer", "deleteBuffer", "bindFramebuffer", "texSubImage2D",
                  "texParameteri", "pixelStorei", "generateMipmap", "readPixels", "flush", "finish", "viewport", "framebufferTexture2D"] {
            g[m] = fn { _ in .undefined }
        }
        g["getUniform"] = fn { _ in .null }
        g["getExtension"] = fn { _ in .null }
        return .obj(g)
    }

    // ------------------------------------------------------------------ the engine (phosphor.js's Engine API)
    // Engine.prototype: render lives there, so the game can wrap it (PH.Engine.prototype.render = function () { ... R.call(this, ...) })
    static let engineProto: JSObject = {
        let p = JSObject()
        p["render"] = jsUsesThis(fn { a in
            let me = jsTakeThis(); if !me.isNullish { lastEngine = me }
            renders += 1
            lastScene = arg(a, 0); lastCamera = arg(a, 1)
            if case .arr(let ms) = arg(a, 0)["meshes"] { meshesDrawn += ms.a.count }
            renderHook?(arg(a, 0), arg(a, 1))
            return .undefined
        })
        return p
    }()
    static func engineConstructor() -> JS {
        let ctor = fn { a in
            let canvas = arg(a, 0)
            let e = obj("Engine", [("canvas", canvas), ("lodBias", 1), ("fixedFps", 0), ("renderScale", 1), ("shadows", true), ("shadowRange", 60), ("shadowMapSize", 4096),
                                   ("lineNoiseScale", 1), ("lineNoiseEvery", 0), ("shaderErrors", .array([])), ("dbg", .object([]))])
            e["gl"] = canvas.isNullish ? glStub(element("canvas")) : canvas.method("getContext", "webgl2")
            e["_vaoCache"] = jsNewMap(.undefined, set: false)
            e["texture"] = fn { a in
                let t = obj("WebGLTexture"); t["_src"] = arg(a, 0); t["_flipY"] = .bool(!jsStrictEq(arg(a, 1)["flipY"], false)); t["_srgb"] = .bool(arg(a, 1)["srgb"].truthy); return .obj(t)
            }
            e["distanceTexture"] = fn { a in let t = obj("WebGLTexture"); t["_src"] = arg(a, 0); return .obj(t) }
            e["dropGeometry"] = fn { a in metal?.drop(arg(a, 0)); return .undefined }
            e["updateColors"] = fn { _ in .undefined }
            e["render"] = fn { [unowned e] a in
                let r = engineProto["render"]
                if r.asObj?.usesThis == true { jsCurThis = .obj(e) }
                return r.callArgs(a)
            }
            // run(scene, camera, tick): phosphor.js's loop, as written there
            e["run"] = fn { a in
                let scene = arg(a, 0), cam = arg(a, 1), tick = arg(a, 2)
                var last = jsNow()
                var frame: JS = .undefined
                frame = fn { fa in
                    let now = arg(fa, 0).n
                    let fps = e["fixedFps"].n
                    if fps > 0, now - last < 1000 / fps - 0.5 { e["_raf"] = requestFrame(frame); return .undefined }
                    let dt = min((now - last) / 1000, 0.1)
                    last = now
                    if tick.asObj?.call != nil { tick.call(.num(dt), .num(now / 1000)); jsReportPending() }
                    JS.obj(e).method("render", scene, cam)
                    e["_raf"] = requestFrame(frame)
                    return .undefined
                }
                e["_raf"] = requestFrame(frame)
                return .undefined
            }
            e["stop"] = fn { _ in cancelFrame(e["_raf"]); return .undefined }
            for m in ["setTerrainMask", "setTerrainTextures", "bakeProbe", "bakeMirror", "bakeEnvironment", "paint"] { e[m] = fn { _ in .undefined } }
            e["modelFromBuffer"] = fn { _ in resolved(.null) }
            e["materialFromZip"] = fn { _ in resolved(.null) }
            let ee = JS.obj(e)
            return ee
        }
        ctor["prototype"] = .obj(engineProto)
        return ctor
    }
    static var allowWrites = true, fetches = 0
    // textures the game fills from numbers that the Metal engine reads (hq.js): by WebGL texture object
    static var glLevels: [ObjectIdentifier: [Int: (w: Int, h: Int, data: [Float])]] = [:]
    static var glArrays: [ObjectIdentifier: (w: Int, h: Int, n: Int, layers: [Int: [UInt8]])] = [:]
    private static var glTexOwners: [ObjectIdentifier: Weak] = [:]
    // a fetched file's bytes, for createImageBitmap (hq.js's material pictures): by Blob object
    private static var blobData: [ObjectIdentifier: (o: Weak, d: Data)] = [:]
    static func response(_ data: Data, _ status: Int, _ url: String, _ headers: [String: String]) -> JS {
        let r = obj("Response", [("ok", .bool(status >= 200 && status < 300)), ("status", .num(Double(status))), ("url", .str(url))])
        let text = { String(decoding: data, as: UTF8.self) }
        r["text"] = fn { _ in resolved(.str(text())) }
        r["json"] = fn { _ in
            var p = JSONReader(text())
            return resolved(p.value())
        }
        r["arrayBuffer"] = fn { _ in resolved(jsNewBuffer(Array(data))) }
        r["blob"] = fn { _ in
            let b = obj("Blob", [("size", .num(Double(data.count)))])
            blobData[ObjectIdentifier(b)] = (Weak(b), data)
            if blobData.count > 64 { blobData = blobData.filter { $0.value.o.o != nil } }
            return resolved(.obj(b))
        }
        let h = obj("Headers"); h["get"] = fn { a in headers[arg(a, 0).s.lowercased()].map { .str($0) } ?? .null }; h["has"] = fn { a in .bool(headers[arg(a, 0).s.lowercased()] != nil) }
        r["headers"] = .obj(h)
        return .obj(r)
    }
    static func requestFrame(_ f: JS) -> JS { let id = nextRaf; nextRaf += 1; rafs.append((id, f)); return .num(Double(id)) }
    static func cancelFrame(_ id: JS) { rafs.removeAll { Double($0.0) == id.n } }

    // ------------------------------------------------------------------ window
    // ---- Workers. js2swift makes a worker's source text into a function (workerTemplates); __workerSource keeps it
    // with the values its text held and gives back a token, which Blob and URL.createObjectURL carry to Worker. A
    // worker runs on a thread of its own (a serial queue), a message at a time, as a browser's does: what is sent
    // either way is copied (jsClone), and what it sends back arrives on the main thread in a turn of its own. With
    // workerThreads off (JS_WORKERS_MAIN=1) it runs on the main thread instead, each message in a timer turn. A
    // worker from any other text cannot run: new Worker throws, and the game's own no-worker way takes over.
    static var workerThreads = ProcessInfo.processInfo.environment["JS_WORKERS_MAIN"] == nil
    private static var workerSources: [(f: JS, vals: [JS])] = []
    private static func later(_ f: @escaping () -> Void) {
        inFlight += 1
        _ = jsGlobal["setTimeout"].call(JS.fn { _ in
            inFlight -= 1
            let t0 = jsNowReal(); f(); let ms = jsNowReal() - t0
            workerMainMs += ms
            if !workerThreads { workerJobs += 1; workerMs += ms; workerMaxMs = max(workerMaxMs, ms) }
            return .undefined
        }, 0)
    }
    // what the workers' messages cost (ms, real time): on their own threads, or the main thread's (workerThreads off)
    static var workerJobs = 0, workerMs = 0.0, workerMaxMs = 0.0
    // what they cost the main thread: their replies' delivery (all of it with workerThreads off)
    static var workerMainMs = 0.0
    static var workerOpen = 0                      // worker jobs on their threads not yet done (in inFlight)
    private static func jsNowReal() -> Double { Date().timeIntervalSince1970 * 1000 }
    private static func installWorkers(_ g: JS) {
        g["__workerSource"] = fn { a in
            var vals: [JS] = []
            if case .arr(let v) = arg(a, 1) { vals = v.a }
            workerSources.append((arg(a, 0), vals))
            return .str("\u{1}worker:\(workerSources.count - 1)")
        }
        g["Blob"] = fn { a in .obj(obj("Blob", [("text", arg(a, 0)), ("size", 0), ("type", arg(a, 1)["type"])])) }
        g["Worker"] = fn { a in
            let url = arg(a, 0).s, p = "blob:\u{1}worker:"
            guard url.hasPrefix(p), let i = Int(url.dropFirst(p.count)), i < workerSources.count else {
                // thrown for real (jsTypeError stays quiet inside the host): the game's try/catch takes its no-worker way
                if jsPending == nil { jsPending = .object([("name", "SecurityError"), ("message", .str("Worker: only a translated worker's source can run (\(url.prefix(40)))"))]) }
                return .undefined
            }
            // the values put into the text, as the text read them: numbers and booleans as they are, a function's
            // source as the function, JSON as what it says
            let vals: [JS] = workerSources[i].vals.map { v in
                guard case .str(let s) = v else { return v }
                if let f = jsFnFromToken(s) { return f }
                return jsGlobal["JSON"].method("parse", v)
            }
            let w = obj("Worker"); addEvents(w)
            var onmsg: JS = .undefined, alive = true
            func deliver(_ ev: JS, _ type: String) {
                if case .arr(let l) = w["_listeners"][type] { for f in l.a { f.call(ev); jsReportPending() } }
                let on = w["on" + type]; if on.asObj?.call != nil { on.call(ev); jsReportPending() }
            }
            if workerThreads {
                if !jsThreadsOn { jsThreadsOn = true }      // once, before the first worker thread runs
                let q = DispatchQueue(label: "js.worker", qos: .userInitiated), st = JSThreadState(), src = workerSources[i].f
                // the worker's own copies; its functions are the translated ones, which keep no state outside their call
                let wvals = vals.map { v -> JS in if case .obj(let o) = v, o.call != nil { return v }; return jsClone(v) }
                // on the worker's thread: what it sends, and an exception it left, go to the page as copies, each in a
                // main-thread turn of its own (not a timer: on a run's virtual clock a timer would wait for the next frame)
                func toPage(_ f: @escaping () -> Void) {
                    DispatchQueue.main.async { let t0 = jsNowReal(); f(); workerMainMs += jsNowReal() - t0 }
                }
                let post = fn { b in
                    let d = jsClone(arg(b, 0))
                    toPage { if alive { deliver(.object([("data", d), ("type", "message")]), "message") } }
                    return .undefined
                }
                func failed() {
                    guard let e = jsPending else { return }
                    jsPending = nil
                    let c = jsClone(e)
                    toPage { if alive { deliver(.object([("message", c["message"]), ("error", c), ("type", "error")]), "error") } }
                }
                // a job on the worker's thread; counted open (inFlight) until it is done and what it sent is queued
                func job(_ f: @escaping () -> Void) {
                    inFlight += 1; workerOpen += 1
                    q.async {
                        jsSetThreadState(st)
                        let t0 = jsNowReal(); f(); let ms = jsNowReal() - t0
                        jsSetThreadState(nil)
                        DispatchQueue.main.async { inFlight -= 1; workerOpen -= 1; workerJobs += 1; workerMs += ms; workerMaxMs = max(workerMaxMs, ms) }
                    }
                }
                job { onmsg = src.callArgs([post] + wvals); failed() }
                w["postMessage"] = fn { b in
                    let d = jsClone(arg(b, 0))
                    job { guard onmsg.asObj?.call != nil else { return }; onmsg.call(.object([("data", d), ("type", "message")])); failed() }
                    return .undefined
                }
                w["terminate"] = fn { _ in alive = false; return .undefined }
                return .obj(w)
            }
            let post = fn { b in
                let d = arg(b, 0)
                later { if alive { deliver(.object([("data", d), ("type", "message")]), "message") } }
                return .undefined
            }
            onmsg = workerSources[i].f.callArgs([post] + vals)
            if let e = jsPending { jsPending = nil; later { deliver(.object([("message", e["message"]), ("error", e), ("type", "error")]), "error") } }
            w["postMessage"] = fn { b in
                let d = arg(b, 0)
                later {
                    guard alive, onmsg.asObj?.call != nil else { return }
                    onmsg.call(.object([("data", d), ("type", "message")]))
                    if let e = jsPending { jsPending = nil; deliver(.object([("message", e["message"]), ("error", e), ("type", "error")]), "error") }
                }
                return .undefined
            }
            w["terminate"] = fn { _ in alive = false; return .undefined }
            return .obj(w)
        }
    }

    static func install() {
        let g = jsGlobal
        g["window"] = g; g["self"] = g; g["globalThis"] = g
        // the standard namespaces, for code that reaches them through the global object (global.performance.now())
        for (k, v) in [("performance", jsNS_performance), ("console", jsNS_console), ("JSON", jsNS_JSON), ("Math", jsNS_Math),
                       ("Object", jsNS_Object), ("Date", jsNS_Date), ("Array", jsNS_Array), ("String", jsNS_String)] where g[k].isNullish { g[k] = v }
        g["innerWidth"] = .num(viewport.w); g["innerHeight"] = .num(viewport.h); g["devicePixelRatio"] = .num(viewport.scale)
        let orient = obj("ScreenOrientation", [("type", "landscape-primary"), ("angle", 90)]); addEvents(orient)
        orient["lock"] = fn { _ in resolved(.undefined) }
        g["screen"] = .obj(obj("Screen", [("width", .num(viewport.w)), ("height", .num(viewport.h)), ("orientation", .obj(orient))]))
        let vv = obj("VisualViewport", [("width", .num(viewport.w)), ("height", .num(viewport.h)), ("scale", 1), ("offsetTop", 0), ("offsetLeft", 0)]); addEvents(vv)
        g["visualViewport"] = .obj(vv)
        g["location"] = .obj(obj("Location", [("href", "https://dev.aqua-studios.com/editor/3-world/creator.html"), ("search", ""), ("hash", ""),
                                               ("pathname", "/editor/3-world/creator.html"), ("origin", "https://dev.aqua-studios.com"),
                                               ("host", "dev.aqua-studios.com"), ("hostname", "dev.aqua-studios.com"), ("protocol", "https:")]))
        let hist = obj("History", [("length", 1), ("state", .null)])
        hist["pushState"] = fn { a in hist["state"] = arg(a, 0); return .undefined }
        hist["replaceState"] = fn { a in hist["state"] = arg(a, 0); return .undefined }
        g["history"] = .obj(hist)
        g["navigator"] = .obj(obj("Navigator", [("userAgent", "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) PhosphorApp"), ("platform", "iPad"),
                                                 ("maxTouchPoints", 5), ("language", "en-US"), ("languages", .array(["en-US"])), ("onLine", true),
                                                 ("hardwareConcurrency", 6)]))
        g["navigator"]["getGamepads"] = fn { _ in .array([]) }
        g["navigator"]["clipboard"] = .obj(obj("Clipboard"))
        addEvents(g.asObj!)
        g.asObj!.lenient = true; g.asObj!.cls = "Window"

        // document
        let body = element("body"), head = element("head"), html = element("html")
        html.method("appendChild", head); html.method("appendChild", body)
        let d = obj("Document", [("body", body), ("head", head), ("documentElement", html), ("hidden", false), ("visibilityState", "visible"),
                                 ("readyState", "complete"), ("title", "Islander"), ("cookie", ""), ("activeElement", body),
                                 ("fullscreenElement", .null), ("pointerLockElement", .null)])
        d["getElementById"] = fn { a in byIdOrNull(arg(a, 0).s) }
        d["createElement"] = fn { a in element(arg(a, 0).s) }
        d["createElementNS"] = fn { a in element(arg(a, 1).s) }
        d["createTextNode"] = fn { a in .object([("nodeType", 3), ("textContent", arg(a, 0))]) }
        d["createDocumentFragment"] = fn { _ in element("fragment") }
        for m in ["querySelector", "querySelectorAll", "getElementsByTagName", "getElementsByClassName"] { d[m] = html[m] }
        d["fonts"] = .object([("ready", resolved(.undefined))])
        d["fonts"]["load"] = fn { _ in resolved(.array([])) }
        d["fonts"]["add"] = fn { _ in .undefined }
        d["fonts"]["check"] = fn { _ in true }
        d["exitPointerLock"] = fn { _ in .undefined }
        d["exitFullscreen"] = fn { _ in resolved(.undefined) }
        addEvents(d)
        g["document"] = .obj(d)

        // timers and frames
        g["setTimeout"] = fn { a in
            let id = nextTimer; nextTimer += 1
            let f = arg(a, 0), rest = Array(a.dropFirst(2))
            if let c = jsClock { vtimers.append((id, c + max(0, arg(a, 1).n.isNaN ? 0 : arg(a, 1).n), f, rest, nil)); return .num(Double(id)) }
            let w = DispatchWorkItem { timers[id] = nil; jsReportPending(); if f.asObj?.call != nil { f.callArgs(rest); jsReportPending() } }
            timers[id] = w
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, arg(a, 1).n.isNaN ? 0 : arg(a, 1).n) / 1000, execute: w)
            return .num(Double(id))
        }
        g["setInterval"] = fn { a in
            let id = nextTimer; nextTimer += 1
            let f = arg(a, 0), ms = max(4, arg(a, 1).n.isNaN ? 4 : arg(a, 1).n)
            if let c = jsClock { vtimers.append((id, c + ms, f, Array(a.dropFirst(2)), ms)); return .num(Double(id)) }
            func schedule() {
                let w = DispatchWorkItem { guard timers[id] != nil else { return }; jsReportPending(); f.call(); jsReportPending(); schedule() }
                timers[id] = w
                DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: w)
            }
            schedule()
            return .num(Double(id))
        }
        let clear = fn { a in let id = jsInt(arg(a, 0).n.isNaN ? -1 : arg(a, 0).n); timers[id]?.cancel(); timers[id] = nil; vtimers.removeAll { $0.id == id }; return .undefined }
        g["clearTimeout"] = clear; g["clearInterval"] = clear
        g["requestAnimationFrame"] = fn { a in requestFrame(arg(a, 0)) }
        g["cancelAnimationFrame"] = fn { a in cancelFrame(arg(a, 0)); return .undefined }
        g["queueMicrotask"] = fn { a in let f = arg(a, 0); jsQueueMicrotask { f.call() }; return .undefined }

        // storage: localStorage lasts (UserDefaults), sessionStorage does not
        func storage(_ persistent: Bool) -> JS {
            let ud = UserDefaults(suiteName: "islander.localStorage") ?? .standard
            var mem: [String: String] = [:]
            let s = obj("Storage")
            s["getItem"] = fn { a in let k = arg(a, 0).s; if let v = persistent ? ud.string(forKey: k) : mem[k] { return .str(v) }; return .null }
            s["setItem"] = fn { a in let k = arg(a, 0).s, v = arg(a, 1).s; if persistent { ud.set(v, forKey: k) } else { mem[k] = v }; return .undefined }
            s["removeItem"] = fn { a in let k = arg(a, 0).s; if persistent { ud.removeObject(forKey: k) } else { mem[k] = nil }; return .undefined }
            s["clear"] = fn { _ in if persistent { for k in ud.dictionaryRepresentation().keys { ud.removeObject(forKey: k) } } else { mem = [:] }; return .undefined }
            s["key"] = fn { a in let ks = persistent ? Array(ud.dictionaryRepresentation().keys) : Array(mem.keys); let i = jsInt(arg(a, 0).n); return i >= 0 && i < ks.count ? .str(ks[i]) : .null }
            return .obj(s)
        }
        g["localStorage"] = storage(true); g["sessionStorage"] = storage(false)

        // small functions of the window
        g["alert"] = fn { a in print("alert:", arg(a, 0).s); return .undefined }
        g["confirm"] = fn { _ in false }
        g["prompt"] = fn { _ in .null }
        g["matchMedia"] = fn { a in let m = obj("MediaQueryList", [("matches", false), ("media", arg(a, 0))]); addEvents(m); return .obj(m) }
        g["getComputedStyle"] = fn { a in let st = arg(a, 0)["style"]; return st.isNullish ? .obj(obj("Style")) : st }
        g["encodeURIComponent"] = fn { a in .str(arg(a, 0).s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.!~*'()"))) ?? "") }
        g["decodeURIComponent"] = fn { a in .str(arg(a, 0).s.removingPercentEncoding ?? arg(a, 0).s) }
        g["btoa"] = fn { a in .str(Data(arg(a, 0).s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }).base64EncodedString()) }
        g["Boolean"] = fn { a in .bool(arg(a, 0).truthy) }
        g["Number"] = fn { a in .num(a.isEmpty ? 0 : arg(a, 0).n) }
        g["scrollTo"] = fn { _ in .undefined }
        g["speechSynthesis"] = .obj(obj("SpeechSynthesis", [("speaking", false)]))
        g["speechSynthesis"]["getVoices"] = fn { _ in .array([]) }

        // constructors
        // new Image(): setting src to a data: URL decodes it, and in a turn of its own (as a browser's) the image is
        // complete with its size and its load event fires. A web address (or one on the game's page, as hqtrees.js's
        // leaf and bark pictures) is fetched, decoded, and loads the same way, or fires error.
        g["Image"] = fn { _ in
            let i = element("img"); i["complete"] = false; i["naturalWidth"] = 0; i["naturalHeight"] = 0
            guard let o = i.asObj else { return i }
            var cur: JS = .str("")
            o.delete("src")
            o.defineGetter("src", fn { _ in cur })
            o.defineSetter("src", fn { [weak o] a in
                cur = arg(a, 0); let url = cur.s
                if !url.hasPrefix("data:") {
                    guard let u = URL(string: url, relativeTo: URL(string: jsGlobal["location"]["href"].s))?.absoluteURL,
                          ["http", "https"].contains(u.scheme ?? "") else { return .undefined }
                    jsImagesLoading += 1
                    URLSession.shared.dataTask(with: u) { d, r, e in
                        let ok = e == nil && ((r as? HTTPURLResponse)?.statusCode ?? 200) < 400
                        let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                        let img: CGImage? = ok ? d.flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, opts) } : nil
                        DispatchQueue.main.async {
                            jsImagesLoading -= 1
                            guard let o, cur.s == url else { return }
                            guard let img else { _ = fire(.obj(o), "error", [("bubbles", false)]); return }
                            JSCanvas.setPicture(o, img)
                            let w = JS.num(Double(img.width)), h = JS.num(Double(img.height))
                            o["complete"] = true; o["naturalWidth"] = w; o["naturalHeight"] = h; o["width"] = w; o["height"] = h
                            _ = fire(.obj(o), "load", [("bubbles", false)])
                        }
                    }.resume()
                    return .undefined
                }
                jsImagesLoading += 1
                _ = jsGlobal["setTimeout"].call(fn { _ in
                    jsImagesLoading -= 1
                    guard let o, let img = JSCanvas.loadImage(o, url) else { return .undefined }
                    let w = JS.num(Double(img.width)), h = JS.num(Double(img.height))
                    o["complete"] = true; o["naturalWidth"] = w; o["naturalHeight"] = h; o["width"] = w; o["height"] = h
                    _ = fire(.obj(o), "load", [("bubbles", false)])
                    return .undefined
                }, 0)
                return .undefined
            })
            return i
        }
        for t in ["KeyboardEvent", "PointerEvent", "MouseEvent", "Event", "CustomEvent", "TouchEvent"] {
            g[t] = fn { a in let e = obj(t, [("type", arg(a, 0))]); jsCopyProps(e, arg(a, 1)); e["preventDefault"] = fn { _ in .undefined }; e["stopPropagation"] = fn { _ in .undefined }; return .obj(e) }
        }
        installWorkers(g)
        for t in ["WebSocket", "MutationObserver", "ResizeObserver", "IntersectionObserver", "SpeechSynthesisUtterance", "FontFace",
                  "File", "DecompressionStream", "AudioContext", "OfflineAudioContext", "URLSearchParams"] {
            g[t] = fn { a in let o = obj(t, [("readyState", 3), ("text", arg(a, 0))]); return .obj(o) }
        }
        // Web Audio, silent: the graph is built and nothing plays (sound on the device is its own step)
        func param(_ v: Double) -> JS {
            let p = obj("AudioParam", [("value", .num(v)), ("defaultValue", .num(v))])
            for m in ["setValueAtTime", "linearRampToValueAtTime", "exponentialRampToValueAtTime", "setTargetAtTime", "cancelScheduledValues", "setValueCurveAtTime", "cancelAndHoldAtTime"] {
                p[m] = fn { a in if m == "setValueAtTime" { p["value"] = arg(a, 0) }; return .obj(p) }
            }
            return .obj(p)
        }
        func audioNode(_ kind: String, _ params: [(String, Double)] = []) -> JS {
            let n = obj(kind, [("numberOfInputs", 1), ("numberOfOutputs", 1), ("channelCount", 2)])
            n["connect"] = fn { a in arg(a, 0) }
            n["disconnect"] = fn { _ in .undefined }
            for (k, v) in params { n[k] = param(v) }
            return .obj(n)
        }
        func audioBuffer(_ ch: Int, _ len: Int, _ rate: Double) -> JS {
            let b = obj("AudioBuffer", [("numberOfChannels", .num(Double(ch))), ("length", .num(Double(len))), ("sampleRate", .num(rate)), ("duration", .num(Double(len) / rate))])
            let data = (0..<max(ch, 1)).map { _ in JS.nums(JSNums(count: len, kind: .f32)) }
            b["getChannelData"] = fn { a in data[min(max(jsInt(arg(a, 0).n), 0), data.count - 1)] }
            b["copyToChannel"] = fn { _ in .undefined }; b["copyFromChannel"] = fn { _ in .undefined }
            return .obj(b)
        }
        for name in ["AudioContext", "webkitAudioContext", "OfflineAudioContext"] {
            g[name] = fn { _ in
                let c = obj("AudioContext", [("sampleRate", 44100), ("state", "running"), ("currentTime", 0), ("baseLatency", 0)])
                c.defineGetter("currentTime", fn { _ in .num(jsNow() / 1000) })
                c["destination"] = audioNode("AudioDestinationNode")
                c["listener"] = .obj(obj("AudioListener", ["positionX", "positionY", "positionZ", "forwardX", "forwardY", "forwardZ", "upX", "upY", "upZ"].map { ($0, param(0)) }))
                c["listener"]["setPosition"] = fn { _ in .undefined }; c["listener"]["setOrientation"] = fn { _ in .undefined }
                c["createGain"] = fn { _ in audioNode("GainNode", [("gain", 1)]) }
                c["createDynamicsCompressor"] = fn { _ in audioNode("DynamicsCompressorNode", [("threshold", -24), ("knee", 30), ("ratio", 12), ("attack", 0.003), ("release", 0.25)]) }
                c["createBiquadFilter"] = fn { _ in let n = audioNode("BiquadFilterNode", [("frequency", 350), ("Q", 1), ("gain", 0), ("detune", 0)]); n["type"] = "lowpass"; return n }
                c["createStereoPanner"] = fn { _ in audioNode("StereoPannerNode", [("pan", 0)]) }
                c["createPanner"] = fn { _ in let n = audioNode("PannerNode", [("positionX", 0), ("positionY", 0), ("positionZ", 0)]); n["setPosition"] = fn { _ in .undefined }; return n }
                c["createDelay"] = fn { _ in audioNode("DelayNode", [("delayTime", 0)]) }
                c["createConvolver"] = fn { _ in audioNode("ConvolverNode") }
                c["createWaveShaper"] = fn { _ in audioNode("WaveShaperNode") }
                c["createAnalyser"] = fn { _ in let n = audioNode("AnalyserNode"); n["fftSize"] = 2048; n["frequencyBinCount"] = 1024
                    for m in ["getByteFrequencyData", "getFloatFrequencyData", "getByteTimeDomainData", "getFloatTimeDomainData"] { n[m] = fn { _ in .undefined } }; return n }
                for (m, k, ps) in [("createBufferSource", "AudioBufferSourceNode", [("playbackRate", 1.0), ("detune", 0.0)]), ("createOscillator", "OscillatorNode", [("frequency", 440.0), ("detune", 0.0)]),
                                   ("createConstantSource", "ConstantSourceNode", [("offset", 1.0)])] {
                    c[m] = fn { _ in
                        let n = audioNode(k, ps)
                        n["start"] = fn { _ in .undefined }; n["stop"] = fn { _ in .undefined }; n["setPeriodicWave"] = fn { _ in .undefined }
                        return n
                    }
                }
                c["createPeriodicWave"] = fn { _ in .obj(obj("PeriodicWave")) }
                c["createBuffer"] = fn { a in audioBuffer(jsInt(arg(a, 0).n), min(jsInt(arg(a, 1).n), 44100 * 30), arg(a, 2).isNullish ? 44100 : arg(a, 2).n) }
                // there is nothing to decode with: the sound stays silent (a short empty buffer)
                c["decodeAudioData"] = fn { a in let b = audioBuffer(2, 1, 44100); if !arg(a, 1).isNullish { arg(a, 1).call(b) }; return resolved(b) }
                for m in ["resume", "suspend", "close"] { c[m] = fn { _ in resolved(.undefined) } }
                c["startRendering"] = fn { _ in resolved(audioBuffer(2, 1, 44100)) }
                addEvents(c)
                return .obj(c)
            }
        }
        g["URLSearchParams"] = fn { _ in let o = obj("URLSearchParams"); o["get"] = fn { _ in .null }; o["has"] = fn { _ in false }; return .obj(o) }
        g["FontFace"] = fn { _ in let o = obj("FontFace"); o["load"] = fn { _ in resolved(.obj(o)) }; return .obj(o) }
        g["URL"] = fn { a in
            let u = obj("URL", [("href", arg(a, 0)), ("search", ""), ("hash", ""), ("pathname", arg(a, 0))])
            u["searchParams"] = jsConstruct(g["URLSearchParams"], [])
            return .obj(u)
        }
        g["URL"]["createObjectURL"] = fn { a in       // a worker's source keeps its token in the URL
            if case .arr(let parts) = arg(a, 0)["text"], let s = parts.a.first?.s, s.hasPrefix("\u{1}worker:") { return .str("blob:" + s) }
            return "blob:islander"
        }
        g["URL"]["revokeObjectURL"] = fn { _ in .undefined }
        // a Blob of a fetched picture (JPEG, PNG): decoded off the main thread, an ImageBitmap the canvas draws;
        // anything else is handed back as it was
        g["createImageBitmap"] = fn { a in
            let src = arg(a, 0)
            guard let b = src.asObj, let e = blobData[ObjectIdentifier(b)] else { return resolved(src) }
            let (p, st) = jsNewPromise()
            let d = e.d
            inFlight += 1
            DispatchQueue.global(qos: .userInitiated).async {
                let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                let img = CGImageSourceCreateWithData(d as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, opts) }
                DispatchQueue.main.async {
                    inFlight -= 1
                    guard let img else { st.settle(.object([("name", .str("InvalidStateError")), ("message", .str("The source image could not be decoded."))]), rejected: true); return }
                    let bm = obj("ImageBitmap", [("width", .num(Double(img.width))), ("height", .num(Double(img.height)))])
                    bm["close"] = fn { _ in .undefined }
                    JSCanvas.setPicture(bm, img)
                    st.resolve(.obj(bm))
                }
            }
            return p
        }
        // IndexedDB is not there yet: open fails (onerror), so the game falls back to what it does without it
        let idb = obj("IDBFactory")
        idb["open"] = fn { _ in
            let req = obj("IDBOpenDBRequest", [("error", .object([("name", "NotSupportedError"), ("message", "IndexedDB is not available")]))]); addEvents(req)
            DispatchQueue.main.async { let f = req["onerror"]; if f.asObj?.call != nil { f.call(.object([("type", "error"), ("target", .obj(req))])) } }
            return .obj(req)
        }
        g["indexedDB"] = .obj(idb)

        // typed arrays as values (typeof Float32Array, new on a value)
        let kinds: [(String, JSNums.Kind)] = [("Float32Array", .f32), ("Float64Array", .f64), ("Int32Array", .i32), ("Int16Array", .i16),
                                             ("Uint8Array", .u8), ("Uint8ClampedArray", .u8c), ("Uint16Array", .u16), ("Uint32Array", .u32), ("Int8Array", .i8)]
        for (n, k) in kinds {
            g[n] = fn { a in
                if case .num(let c) = arg(a, 0) { return .nums(JSNums(count: max(0, jsInt(c)), kind: k)) }
                return .nums(JSNums(arg(a, 0).asNums.a, kind: k))
            }
        }
        g["ArrayBuffer"] = fn { a in let b = JSNums(count: max(0, jsInt(arg(a, 0).n)), kind: .u8); b.isBuffer = true; return .nums(b) }
        g["DataView"] = fn { a in jsDataView(arg(a, 0), arg(a, 1), arg(a, 2)) }
        // UTF-8 text from bytes and back
        g["TextDecoder"] = fn { _ in
            let o = obj("TextDecoder", [("encoding", "utf-8")])
            o["decode"] = fn { a in
                guard case .nums(let x) = arg(a, 0).norm else { return .str("") }
                let bytes = x.isBuffer || x.kind == .u8 || x.kind == .u8c || x.kind == .i8 ? x.a.map { UInt8(truncatingIfNeeded: Int($0)) } : jsBytes(x)
                return .str(String(decoding: bytes, as: UTF8.self))
            }
            return .obj(o)
        }
        g["TextEncoder"] = fn { _ in
            let o = obj("TextEncoder", [("encoding", "utf-8")])
            o["encode"] = fn { a in .nums(JSNums(Array(arg(a, 0).s.utf8).map(Double.init), kind: .u8)) }
            return .obj(o)
        }

        // fetch: the host's own files first (fetchHandler), else the network. With allowWrites off (the CI runner),
        // only GET goes out; a POST or the like is noted and answered 204, so a test run never writes to the servers.
        g["fetch"] = fn { a in
            let in0 = arg(a, 0), urlS = in0.asObj != nil && !in0["url"].isNullish ? in0["url"].s : in0.s, opts = arg(a, 1)
            let (p, st) = jsNewPromise()
            if let d = fetchHandler?(urlS) { st.resolve(response(d, 200, urlS, [:])); return p }
            let base = URL(string: jsGlobal["location"]["href"].s)
            guard let u = URL(string: urlS, relativeTo: base)?.absoluteURL, ["http", "https", "data"].contains(u.scheme ?? "") else {
                st.settle(.object([("name", "TypeError"), ("message", .str("Failed to fetch \(urlS)"))]), rejected: true); return p
            }
            let method = opts["method"].isNullish ? "GET" : opts["method"].s.uppercased()
            if method != "GET", !allowWrites {
                jsHostMissingSeen["fetch " + method + " (not sent) " + (u.host ?? "") + u.path, default: 0] += 1
                st.resolve(response(Data(), 204, u.absoluteString, [:])); return p
            }
            var req = URLRequest(url: u); req.httpMethod = method
            if case .obj(let h) = opts["headers"] { for k in jsKeys(opts["headers"]) { req.setValue(h[k].s, forHTTPHeaderField: k) } }
            if !opts["body"].isNullish { req.httpBody = opts["body"].s.data(using: .utf8) }
            fetches += 1; inFlight += 1
            URLSession.shared.dataTask(with: req) { d, r, e in
                DispatchQueue.main.async {
                    inFlight -= 1
                    if let e = e { st.settle(.object([("name", "TypeError"), ("message", .str("Failed to fetch: \(e.localizedDescription)"))]), rejected: true); return }
                    let hr = r as? HTTPURLResponse
                    var hs: [String: String] = [:]
                    for (k, v) in hr?.allHeaderFields ?? [:] { hs[String(describing: k).lowercased()] = String(describing: v) }
                    st.resolve(response(d ?? Data(), hr?.statusCode ?? 200, r?.url?.absoluteString ?? u.absoluteString, hs))
                }
            }.resume()
            return p
        }

        g["PH_Engine"] = engineConstructor()
    }
}
