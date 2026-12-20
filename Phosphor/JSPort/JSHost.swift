import Foundation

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
    private static var nextRaf = 1
    static var renderHook: ((JS, JS) -> Void)?
    static var fetchHandler: ((String) -> Data?)?
    static var renders = 0, meshesDrawn = 0
    static var viewport = (w: 1180.0, h: 820.0, scale: 2.0)

    static func frame(now: Double) {
        let due = rafs; rafs = []
        for (_, f) in due { f.call(.num(now)) }
    }

    // ------------------------------------------------------------------ helpers
    static func fn(_ f: @escaping ([JS]) -> JS) -> JS { JS.fn(f) }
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
            if case .arr(let l) = ls[t] { for f in l.a { f.call(e) } }
            let on = o["on" + t]; if on.asObj?.call != nil { on.call(e) }
            return .bool(true)
        }
        o["_listeners"] = .obj(ls)
    }

    // ------------------------------------------------------------------ elements
    private static var byId: [String: JS] = [:]
    // the page's elements that have an id: tag and attributes (tools/js2swift/fetch.js writes creator-dom.json)
    static var staticDom: [String: (tag: String, attrs: [String: String])] = [:]
    static func loadDom(_ data: Data) {
        guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return }
        for (id, e) in d { staticDom[id] = ((e["tag"] as? String) ?? "div", (e["attrs"] as? [String: String]) ?? [:]) }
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
            for (cid, tag, attrs) in parseIds(html) where byId[cid] == nil {
                let c = makeElement(cid, tag, attrs)
                if case .obj(let co) = c { co["parentNode"] = .obj(o); co["parentElement"] = .obj(o) }
                if case .arr(let k) = o["children"] { k.a.append(c) }
            }
            return .undefined
        })
        let style = obj("Style")
        style["setProperty"] = fn { a in style[arg(a, 0).s] = arg(a, 1); return .undefined }
        style["getPropertyValue"] = fn { a in let v = style[arg(a, 0).s]; return v.isNullish ? "" : v }
        style["removeProperty"] = fn { a in style.delete(arg(a, 0).s); return "" }
        o["style"] = .obj(style)
        o["dataset"] = .obj(obj("DOMStringMap"))
        var classes: [String] = []
        let cl = obj("ClassList")
        cl["add"] = fn { a in for c in a where !classes.contains(c.s) { classes.append(c.s) }; o["className"] = .str(classes.joined(separator: " ")); return .undefined }
        cl["remove"] = fn { a in classes.removeAll { c in a.contains { $0.s == c } }; o["className"] = .str(classes.joined(separator: " ")); return .undefined }
        cl["contains"] = fn { a in .bool(classes.contains(arg(a, 0).s)) }
        cl["toggle"] = fn { a in
            let c = arg(a, 0).s, on = a.count > 1 ? arg(a, 1).truthy : !classes.contains(c)
            classes.removeAll { $0 == c }; if on { classes.append(c) }
            o["className"] = .str(classes.joined(separator: " ")); return .bool(on)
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
        o["contains"] = fn { a in .bool(kids.a.contains { jsStrictEq($0, arg(a, 0)) }) }
        o["querySelector"] = fn { a in
            let sel = arg(a, 0).s
            if sel.hasPrefix("#"), !sel.contains(" ") { return byIdOrNull(String(sel.dropFirst())) }
            jsHostMissingSeen["querySelector " + sel, default: 0] += 1
            return .null
        }
        o["querySelectorAll"] = fn { _ in .array([]) }
        o["getElementsByTagName"] = fn { _ in .array([]) }
        o["closest"] = fn { _ in .null }
        o["matches"] = fn { _ in false }
        o["getBoundingClientRect"] = fn { _ in
            let w = o["width"].isNullish ? viewport.w : o["clientWidth"].n, h = o["height"].isNullish ? viewport.h : o["clientHeight"].n
            return .object([("x", 0), ("y", 0), ("left", 0), ("top", 0), ("width", .num(w)), ("height", .num(h)), ("right", .num(w)), ("bottom", .num(h))])
        }
        o["cloneNode"] = fn { _ in element(tag) }
        o["focus"] = fn { _ in .undefined }; o["blur"] = fn { _ in .undefined }
        o["click"] = fn { _ in let f = o["onclick"]; if f.asObj?.call != nil { f.call(.object([("type", "click"), ("target", .obj(o))])) }; return .undefined }
        o["clientWidth"] = .num(viewport.w); o["clientHeight"] = .num(viewport.h)
        o["offsetWidth"] = .num(viewport.w); o["offsetHeight"] = .num(viewport.h)
        addEvents(o)
        if tag.lowercased() == "canvas" {
            o["width"] = 300; o["height"] = 150
            var ctx2d: JS?, gl: JS?
            o["getContext"] = fn { a in
                let kind = arg(a, 0).s
                if kind == "2d" { if ctx2d == nil { ctx2d = context2D(.obj(o)) }; return ctx2d! }
                if kind.hasPrefix("webgl") { if gl == nil { gl = glStub(.obj(o)) }; return gl! }
                return .null
            }
            o["toDataURL"] = fn { _ in "data:," }
            o["toBlob"] = fn { a in arg(a, 0).call(.null); return .undefined }
        }
        return .obj(o)
    }
    // getElementById: the page's elements (staticDom), those the script made with an id, else null as in a browser
    static func byIdOrNull(_ id: String) -> JS {
        if let e = byId[id] { return e }
        if let st = staticDom[id] { let e = makeElement(id, st.tag, st.attrs); return e }
        jsHostMissingSeen["no element #" + id, default: 0] += 1
        return .null
    }
    // the elements with an id in some HTML: (id, tag, attributes)
    static func parseIds(_ html: String) -> [(String, String, [String: String])] {
        guard html.contains("id=") else { return [] }
        var out: [(String, String, [String: String])] = []
        let tagRe = try! NSRegularExpression(pattern: #"<([a-zA-Z][\w-]*)\s([^>]*\bid=["']([^"']+)["'][^>]*)>"#)
        let attrRe = try! NSRegularExpression(pattern: #"([\w:-]+)(?:=["']([^"']*)["'])?"#)
        let ns = html as NSString
        for m in tagRe.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            var attrs: [String: String] = [:]
            let body = ns.substring(with: m.range(at: 2)) as NSString
            for a in attrRe.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
                attrs[body.substring(with: a.range(at: 1))] = a.range(at: 2).location == NSNotFound ? "" : body.substring(with: a.range(at: 2))
            }
            out.append((ns.substring(with: m.range(at: 3)), ns.substring(with: m.range(at: 1)).lowercased(), attrs))
        }
        return out
    }
    static func makeElement(_ id: String, _ tag: String, _ attrs: [String: String]) -> JS {
        let e = element(tag, id: id)
        byId[id] = e
        do {
            for (k, v) in attrs {
                switch k {
                case "class": e["className"] = .str(v); for c in v.split(separator: " ") { e["classList"].method("add", .str(String(c))) }
                case "checked", "disabled", "hidden", "multiple", "selected": e[k] = true
                case "style": for part in v.split(separator: ";") { let kv = part.split(separator: ":", maxSplits: 1); if kv.count == 2 { e["style"][kv[0].trimmingCharacters(in: .whitespaces)] = .str(kv[1].trimmingCharacters(in: .whitespaces)) } }
                case "id": break
                default:
                    if k.hasPrefix("data-") { e["dataset"][jsCamel(String(k.dropFirst(5)))] = .str(v) } else { e[k] = .str(v) }
                    e.method("setAttribute", .str(k), .str(v))
                }
            }
        }
        return e
    }
    static func jsCamel(_ s: String) -> String { let p = s.split(separator: "-"); return p.enumerated().map { $0 == 0 ? String($1) : $1.prefix(1).uppercased() + $1.dropFirst() }.joined() }

    // the 2D context: it keeps its state; drawing is not done yet (a CoreGraphics one replaces this)
    static func context2D(_ canvas: JS) -> JS {
        let c = obj("CanvasRenderingContext2D", [("canvas", canvas), ("fillStyle", "#000"), ("strokeStyle", "#000"), ("lineWidth", 1),
                                                   ("font", "10px sans-serif"), ("textAlign", "start"), ("textBaseline", "alphabetic"), ("globalAlpha", 1)])
        c["measureText"] = fn { a in
            let px = Double(c["font"].s.split(separator: "p").first.flatMap { Double($0.split(separator: " ").last ?? "") } ?? 10) ?? 10
            return .object([("width", .num(Double(arg(a, 0).s.count) * px * 0.55)), ("actualBoundingBoxAscent", .num(px * 0.8)), ("actualBoundingBoxDescent", .num(px * 0.2))])
        }
        let imageData = { (w: Double, h: Double) -> JS in
            .object([("width", .num(w)), ("height", .num(h)), ("data", .nums(JSNums(count: max(0, Int(w * h * 4)), kind: .u8)))])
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
                                         ("UNPACK_FLIP_Y_WEBGL", 37440), ("R8", 33321), ("RED", 6403), ("RGBA8", 32856), ("TEXTURE0", 33984)]
        for (k, v) in consts { g[k] = .num(v) }
        for m in ["createTexture", "createFramebuffer", "createBuffer", "createRenderbuffer"] { g[m] = fn { _ in .obj(obj("WebGLObject")) } }
        for m in ["deleteTexture", "deleteFramebuffer", "deleteBuffer", "bindTexture", "bindFramebuffer", "texImage2D", "texSubImage2D",
                  "texParameteri", "pixelStorei", "generateMipmap", "readPixels", "flush", "finish", "viewport", "framebufferTexture2D"] {
            g[m] = fn { _ in .undefined }
        }
        g["getUniform"] = fn { _ in .null }
        g["getExtension"] = fn { _ in .null }
        return .obj(g)
    }

    // ------------------------------------------------------------------ the engine (phosphor.js's Engine API)
    static func engineConstructor() -> JS {
        fn { a in
            let canvas = arg(a, 0)
            let e = obj("Engine", [("canvas", canvas), ("lodBias", 1), ("fixedFps", 0), ("renderScale", 1), ("shadows", true),
                                   ("lineNoiseScale", 1), ("lineNoiseEvery", 0), ("shaderErrors", .array([])), ("dbg", .object([]))])
            e["gl"] = canvas.isNullish ? glStub(element("canvas")) : canvas.method("getContext", "webgl2")
            e["_vaoCache"] = jsNewMap(.undefined, set: false)
            e["texture"] = fn { a in
                let t = obj("WebGLTexture"); t["_src"] = arg(a, 0); t["_flipY"] = .bool(!jsStrictEq(arg(a, 1)["flipY"], false)); return .obj(t)
            }
            e["distanceTexture"] = fn { a in let t = obj("WebGLTexture"); t["_src"] = arg(a, 0); return .obj(t) }
            e["dropGeometry"] = fn { _ in .undefined }
            e["updateColors"] = fn { _ in .undefined }
            e["render"] = fn { a in
                renders += 1
                if case .arr(let ms) = arg(a, 0)["meshes"] { meshesDrawn += ms.a.count }
                renderHook?(arg(a, 0), arg(a, 1))
                return .undefined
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
                    if tick.asObj?.call != nil { tick.call(.num(dt), .num(now / 1000)) }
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
    }
    static func requestFrame(_ f: JS) -> JS { let id = nextRaf; nextRaf += 1; rafs.append((id, f)); return .num(Double(id)) }
    static func cancelFrame(_ id: JS) { rafs.removeAll { Double($0.0) == id.n } }

    // ------------------------------------------------------------------ window
    static func install() {
        let g = jsGlobal
        g["window"] = g; g["self"] = g; g["globalThis"] = g
        g["innerWidth"] = .num(viewport.w); g["innerHeight"] = .num(viewport.h); g["devicePixelRatio"] = .num(viewport.scale)
        g["screen"] = .object([("width", .num(viewport.w)), ("height", .num(viewport.h)), ("orientation", .object([("type", "landscape-primary")]))])
        g["location"] = .obj(obj("Location", [("href", "https://dev.aqua-studios.com/editor/3-world/creator.html"), ("search", ""), ("hash", ""),
                                               ("pathname", "/editor/3-world/creator.html"), ("origin", "https://dev.aqua-studios.com"),
                                               ("host", "dev.aqua-studios.com"), ("hostname", "dev.aqua-studios.com"), ("protocol", "https:")]))
        g["history"] = .obj(obj("History", [("length", 1), ("state", .null)]))
        g["navigator"] = .obj(obj("Navigator", [("userAgent", "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) PhosphorApp"), ("platform", "iPad"),
                                                 ("maxTouchPoints", 5), ("language", "en-US"), ("languages", .array(["en-US"])), ("onLine", true),
                                                 ("hardwareConcurrency", 6)]))
        g["navigator"]["getGamepads"] = fn { _ in .array([]) }
        g["navigator"]["clipboard"] = .obj(obj("Clipboard"))
        addEvents(g.asObj!)
        g.asObj!.lenient = true; g.asObj!.cls = "Window"

        // document
        let body = element("body"), head = element("head"), html = element("html")
        let d = obj("Document", [("body", body), ("head", head), ("documentElement", html), ("hidden", false), ("visibilityState", "visible"),
                                 ("readyState", "complete"), ("title", "Islander"), ("cookie", ""), ("activeElement", body),
                                 ("fullscreenElement", .null), ("pointerLockElement", .null)])
        d["getElementById"] = fn { a in byIdOrNull(arg(a, 0).s) }
        d["createElement"] = fn { a in element(arg(a, 0).s) }
        d["createElementNS"] = fn { a in element(arg(a, 1).s) }
        d["createTextNode"] = fn { a in .object([("nodeType", 3), ("textContent", arg(a, 0))]) }
        d["createDocumentFragment"] = fn { _ in element("fragment") }
        d["querySelector"] = fn { a in
            let sel = arg(a, 0).s
            if sel.hasPrefix("#"), !sel.contains(" ") { return byIdOrNull(String(sel.dropFirst())) }
            jsHostMissingSeen["querySelector " + sel, default: 0] += 1
            return .null
        }
        d["querySelectorAll"] = fn { _ in .array([]) }
        d["getElementsByTagName"] = fn { _ in .array([]) }
        d["getElementsByClassName"] = fn { _ in .array([]) }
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
            let w = DispatchWorkItem { timers[id] = nil; if f.asObj?.call != nil { f.callArgs(rest) } }
            timers[id] = w
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, arg(a, 1).n.isNaN ? 0 : arg(a, 1).n) / 1000, execute: w)
            return .num(Double(id))
        }
        g["setInterval"] = fn { a in
            let id = nextTimer; nextTimer += 1
            let f = arg(a, 0), ms = max(4, arg(a, 1).n.isNaN ? 4 : arg(a, 1).n)
            func schedule() {
                let w = DispatchWorkItem { guard timers[id] != nil else { return }; f.call(); schedule() }
                timers[id] = w
                DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: w)
            }
            schedule()
            return .num(Double(id))
        }
        let clear = fn { a in let id = Int(arg(a, 0).n.isNaN ? -1 : arg(a, 0).n); timers[id]?.cancel(); timers[id] = nil; return .undefined }
        g["clearTimeout"] = clear; g["clearInterval"] = clear
        g["requestAnimationFrame"] = fn { a in requestFrame(arg(a, 0)) }
        g["cancelAnimationFrame"] = fn { a in cancelFrame(arg(a, 0)); return .undefined }
        g["queueMicrotask"] = fn { a in let f = arg(a, 0); DispatchQueue.main.async { f.call() }; return .undefined }

        // storage: localStorage lasts (UserDefaults), sessionStorage does not
        func storage(_ persistent: Bool) -> JS {
            let ud = UserDefaults(suiteName: "islander.localStorage") ?? .standard
            var mem: [String: String] = [:]
            let s = obj("Storage")
            s["getItem"] = fn { a in let k = arg(a, 0).s; if let v = persistent ? ud.string(forKey: k) : mem[k] { return .str(v) }; return .null }
            s["setItem"] = fn { a in let k = arg(a, 0).s, v = arg(a, 1).s; if persistent { ud.set(v, forKey: k) } else { mem[k] = v }; return .undefined }
            s["removeItem"] = fn { a in let k = arg(a, 0).s; if persistent { ud.removeObject(forKey: k) } else { mem[k] = nil }; return .undefined }
            s["clear"] = fn { _ in if persistent { for k in ud.dictionaryRepresentation().keys { ud.removeObject(forKey: k) } } else { mem = [:] }; return .undefined }
            s["key"] = fn { a in let ks = persistent ? Array(ud.dictionaryRepresentation().keys) : Array(mem.keys); let i = Int(arg(a, 0).n); return i >= 0 && i < ks.count ? .str(ks[i]) : .null }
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
        g["Image"] = fn { _ in let i = element("img"); i["complete"] = false; i["naturalWidth"] = 0; i["naturalHeight"] = 0; return i }
        for t in ["KeyboardEvent", "PointerEvent", "MouseEvent", "Event", "CustomEvent", "TouchEvent"] {
            g[t] = fn { a in let e = obj(t, [("type", arg(a, 0))]); jsCopyProps(e, arg(a, 1)); e["preventDefault"] = fn { _ in .undefined }; e["stopPropagation"] = fn { _ in .undefined }; return .obj(e) }
        }
        for t in ["Worker", "WebSocket", "MutationObserver", "ResizeObserver", "IntersectionObserver", "SpeechSynthesisUtterance", "FontFace",
                  "Blob", "File", "DecompressionStream", "TextEncoder", "TextDecoder", "AudioContext", "OfflineAudioContext", "URLSearchParams"] {
            g[t] = fn { a in let o = obj(t, [("readyState", 3), ("text", arg(a, 0))]); return .obj(o) }
        }
        g["URLSearchParams"] = fn { _ in let o = obj("URLSearchParams"); o["get"] = fn { _ in .null }; o["has"] = fn { _ in false }; return .obj(o) }
        g["FontFace"] = fn { _ in let o = obj("FontFace"); o["load"] = fn { _ in resolved(.obj(o)) }; return .obj(o) }
        g["URL"] = fn { a in
            let u = obj("URL", [("href", arg(a, 0)), ("search", ""), ("hash", ""), ("pathname", arg(a, 0))])
            u["searchParams"] = jsConstruct(g["URLSearchParams"], [])
            return .obj(u)
        }
        g["URL"]["createObjectURL"] = fn { _ in "blob:islander" }
        g["URL"]["revokeObjectURL"] = fn { _ in .undefined }
        g["createImageBitmap"] = fn { a in resolved(arg(a, 0)) }
        g["indexedDB"] = .obj(obj("IDBFactory"))

        // typed arrays as values (typeof Float32Array, new on a value)
        let kinds: [(String, JSNums.Kind)] = [("Float32Array", .f32), ("Float64Array", .f64), ("Int32Array", .i32), ("Int16Array", .i16),
                                             ("Uint8Array", .u8), ("Uint8ClampedArray", .u8), ("Uint16Array", .u16), ("Uint32Array", .u32), ("Int8Array", .i16)]
        for (n, k) in kinds {
            g[n] = fn { a in
                if case .num(let c) = arg(a, 0) { return .nums(JSNums(count: Int(c), kind: k)) }
                return .nums(JSNums(arg(a, 0).asNums.a, kind: k))
            }
        }
        g["ArrayBuffer"] = fn { a in .nums(JSNums(count: Int(arg(a, 0).n), kind: .u8)) }
        g["DataView"] = fn { a in .obj(obj("DataView", [("buffer", arg(a, 0))])) }

        // fetch: the host's files (fetchHandler), else a 404
        g["fetch"] = fn { a in
            let url = arg(a, 0).s, data = fetchHandler?(url)
            let r = obj("Response", [("ok", .bool(data != nil)), ("status", .num(data != nil ? 200 : 404)), ("url", .str(url))])
            let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            r["text"] = fn { _ in resolved(.str(text)) }
            r["json"] = fn { _ in var p = JSONReader(text); return resolved(data == nil ? .null : p.value()) }
            r["arrayBuffer"] = fn { _ in resolved(.nums(JSNums((data.map { Array($0) } ?? []).map(Double.init), kind: .u8))) }
            r["blob"] = fn { _ in resolved(.obj(obj("Blob"))) }
            return resolved(.obj(r))
        }

        g["PH_Engine"] = engineConstructor()
    }
}
