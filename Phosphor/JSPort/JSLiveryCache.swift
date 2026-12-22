import Foundation

// Host hooks: a translated function js2swift lists in HOST_HOOKS asks jsHostHook first (true: the host did its work,
// the body is skipped) and tells jsHostHookAfter when it is done (whether its body ran or not).
var jsHostHooks: [String: (before: (([JS]) -> Bool)?, after: (([JS]) -> Void)?)] = [:]
@inline(__always) func jsHostHook(_ name: String, _ args: [JS]) -> Bool {
    guard let h = jsHostHooks[name]?.before else { return false }
    jsInHost += 1; defer { jsInHost -= 1 }
    return h(args)
}
func jsHostHookAfter(_ name: String, _ args: [JS]) {
    guard let h = jsHostHooks[name]?.after else { return }
    jsInHost += 1; defer { jsInHost -= 1 }
    h(args)
}
// A function that returns a value (js2swift's HOST_VALUE_HOOK: the planes' skin and fin painters) asks
// jsHostHookValue first (a value: the host's, returned as the function's, the body skipped) and hands what its body
// returned to jsHostHookResult.
var jsHostValueHook: ((String, [JS]) -> JS?)?
var jsHostResultHook: ((String, [JS], JS) -> Void)?
@inline(__always) func jsHostHookValue(_ name: String, _ args: [JS]) -> JS? {
    guard let h = jsHostValueHook else { return nil }
    jsInHost += 1; defer { jsInHost -= 1 }
    return h(name, args)
}
func jsHostHookResult(_ name: String, _ args: [JS], _ r: JS) {
    guard let h = jsHostResultHook else { return }
    jsInHost += 1; defer { jsInHost -= 1 }
    h(name, args, r)
}
// images whose data: URL is set and not yet decoded (JSHost's Image): a painting made while one is loading may lack
// it (the game paints again on its load event), so it is not kept
var jsImagesLoading = 0

// The planes' paint, kept on the disk between loads, so a plane starts without painting:
// - lvTexPaint(kind, id, e) paints a plane's skin and fin for an airline (e.skC, e.tlC): about 11 s of the A330's
//   start on the main thread. Once painted with its logos in (e.ok), both canvases' pixels are written to the
//   folder; the next time the same plane and airline are asked for, the canvases are filled from the file.
// - the skin and fin painters (akSkinTex(cv), apTailTex(cv), ...) paint the plane's own livery (lvId of its kind)
//   onto cv, or a new canvas: about 11 s again for the A330. Kept by painter and livery, when no image was loading
//   and the canvas was new.
// Each painting is the same every time for a build: the file name carries the build (CFBundleVersion), so a new build
// paints afresh, and an older build's files are removed.
enum JSLiveryCache {
    static var dir: URL?
    private static var served = Set<ObjectIdentifier>()       // e objects filled from the disk (nothing to write back)
    static var hits = 0, writes = 0
    static var keepWritten = false                            // the harness: every file's writes kept (written), to compare
    static var written: [String: [Data]] = [:] { didSet { if !keepWritten && !written.isEmpty { written = [:] } } }

    static func install(dir d: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        // an older build's files are not read again: removed
        let mine = "lv-" + safe(stamp) + "-"
        for n in (try? fm.contentsOfDirectory(atPath: d.path)) ?? [] where n.hasPrefix("lv-") && !n.hasPrefix(mine) {
            try? fm.removeItem(at: d.appendingPathComponent(n))
        }
        dir = d
        jsHostHooks["lvTexPaint"] = (before: load, after: save)
        jsHostValueHook = paintLoad
        jsHostResultHook = paintSave
    }
    private static var stamp: String { (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "dev" }
    private static func safe(_ s: String) -> String { String(s.map { $0.isLetter || $0.isNumber ? $0 : "-" }) }
    private static func file(_ parts: [String]) -> URL? {
        guard let d = dir else { return nil }
        return d.appendingPathComponent("lv-\(safe(stamp))-" + parts.map(safe).joined(separator: "-") + ".bin")
    }

    // the file: "LVC1", then for each canvas its width and height (UInt32) and its RGBA bytes
    private static func read(_ f: URL, into: [JS]) -> [JS]? {
        guard let data = try? Data(contentsOf: f), data.count > 4, data.prefix(4) == Data("LVC1".utf8) else { return nil }
        var at = 4
        func u32() -> Int? {
            guard at + 4 <= data.count else { return nil }
            let v = data[(data.startIndex + at)..<(data.startIndex + at + 4)].reduce(0) { $0 << 8 | Int($1) }; at += 4; return v
        }
        var canvases: [JS] = []
        for given in into {
            guard let w = u32(), let h = u32(), w > 0, h > 0, at + w * h * 4 <= data.count else { return nil }
            let cv = given.isNullish ? jsGlobal["document"].method("createElement", .str("canvas")) : given
            cv["width"] = .num(Double(w)); cv["height"] = .num(Double(h))
            let ctx = cv.method("getContext", .str("2d"))
            let img = ctx.method("createImageData", .num(Double(w)), .num(Double(h)))
            guard case .nums(let px) = img["data"], px.a.count == w * h * 4 else { return nil }
            let off = at
            data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                let p = b.bindMemory(to: UInt8.self)
                for i in 0..<(w * h * 4) { px.a[i] = Double(p[off + i]) }
            }
            at += w * h * 4
            ctx.method("putImageData", img, .num(0), .num(0))
            canvases.append(cv)
        }
        return canvases
    }
    private static func write(_ f: URL, _ canvases: [JS]) {
        var out = Data("LVC1".utf8)
        func put(_ v: Int) { out.append(contentsOf: [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }
        for cv in canvases {
            let w = jsInt(cv["width"].n), h = jsInt(cv["height"].n)
            guard w > 0, h > 0 else { return }
            let img = cv.method("getContext", .str("2d")).method("getImageData", .num(0), .num(0), .num(Double(w)), .num(Double(h)))
            guard case .nums(let px) = img["data"], px.a.count == w * h * 4 else { return }
            put(w); put(h)
            out.append(contentsOf: px.a.map { UInt8(max(0, min(255, $0))) })
        }
        if (try? out.write(to: f, options: .atomic)) != nil { writes += 1; written[f.lastPathComponent, default: []].append(out) }
    }

    // lvTexPaint(kind, id, e)
    private static func load(_ a: [JS]) -> Bool {
        guard a.count >= 3, let f = file([a[0].s, a[1].s]) else { return false }
        let e = a[2]
        guard let cs = read(f, into: [e["skC"], e["tlC"]]) else { return false }
        e["skC"] = cs[0]; e["tlC"] = cs[1]; e["ok"] = .bool(true)
        if let o = e.asObj { served.insert(ObjectIdentifier(o)) }
        hits += 1
        return true
    }
    private static func save(_ a: [JS]) {
        guard a.count >= 3, let f = file([a[0].s, a[1].s]) else { return }
        let e = a[2]
        if let o = e.asObj, served.remove(ObjectIdentifier(o)) != nil { return }
        guard e["ok"].truthy else { return }                 // the logos not in yet: painted again when they are
        write(f, [e["skC"], e["tlC"]])
    }

    // a skin or fin painter: args (cv, the livery's id). Only a painting onto a new canvas (cv not given): one onto a
    // canvas painted before (a repaint, lvTexPaint's scratch) starts from what the last painting left set on its
    // context, so it may differ (the A330's titles did)
    private static func paintLoad(_ name: String, _ a: [JS]) -> JS? {
        guard a.count >= 2, a[0].isNullish, let f = file(["p", name, a[1].s]), let cs = read(f, into: [a[0]]) else { return nil }
        hits += 1
        return cs[0]
    }
    private static func paintSave(_ name: String, _ a: [JS], _ r: JS) {
        guard a.count >= 2, a[0].isNullish, jsImagesLoading == 0, r.asObj != nil, let f = file(["p", name, a[1].s]) else { return }
        write(f, [r])
    }
}
