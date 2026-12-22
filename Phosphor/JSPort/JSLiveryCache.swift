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

// The planes' livery textures, kept on the disk between loads. lvTexPaint(kind, id, e) paints a plane's skin and fin
// for an airline (e.skC, e.tlC): about 11 s of the A330's start on the main thread, the same pixels every time for a
// build. Once painted with its logos in (e.ok), both canvases' pixels are written to the cache folder; the next time
// the same plane and airline are asked for, the canvases are filled from the file and the painting is skipped.
// The file name carries the build (CFBundleVersion), so a new build paints afresh.
enum JSLiveryCache {
    static var dir: URL?
    private static var served = Set<ObjectIdentifier>()       // e objects filled from the disk (nothing to write back)
    static var hits = 0, writes = 0

    static func install(dir d: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        // an older build's files are not read again: removed
        let mine = "lv-" + String(stamp.map { $0.isLetter || $0.isNumber ? $0 : "-" }) + "-"
        for n in (try? fm.contentsOfDirectory(atPath: d.path)) ?? [] where n.hasPrefix("lv-") && !n.hasPrefix(mine) {
            try? fm.removeItem(at: d.appendingPathComponent(n))
        }
        dir = d
        jsHostHooks["lvTexPaint"] = (before: load, after: save)
    }
    private static var stamp: String { (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "dev" }
    private static func file(_ a: [JS]) -> URL? {
        guard let d = dir, a.count >= 3 else { return nil }
        let safe = { (s: String) in String(s.map { $0.isLetter || $0.isNumber ? $0 : "-" }) }
        return d.appendingPathComponent("lv-\(safe(stamp))-\(safe(a[0].s))-\(safe(a[1].s)).bin")
    }

    // the file: "LVC1", then for the skin and the fin each its width and height (UInt32) and its RGBA bytes
    private static func load(_ a: [JS]) -> Bool {
        guard let f = file(a), let data = try? Data(contentsOf: f), data.count > 4, data.prefix(4) == Data("LVC1".utf8) else { return false }
        let e = a[2]
        var at = 4
        func u32() -> Int? {
            guard at + 4 <= data.count else { return nil }
            let v = data[(data.startIndex + at)..<(data.startIndex + at + 4)].reduce(0) { $0 << 8 | Int($1) }; at += 4; return v
        }
        var canvases: [JS] = []
        for key in ["skC", "tlC"] {
            guard let w = u32(), let h = u32(), w > 0, h > 0, at + w * h * 4 <= data.count else { return false }
            let cv = e[key].isNullish ? jsGlobal["document"].method("createElement", .str("canvas")) : e[key]
            cv["width"] = .num(Double(w)); cv["height"] = .num(Double(h))
            let ctx = cv.method("getContext", .str("2d"))
            let img = ctx.method("createImageData", .num(Double(w)), .num(Double(h)))
            guard case .nums(let px) = img["data"], px.a.count == w * h * 4 else { return false }
            let base = data.startIndex + at
            data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                let p = b.bindMemory(to: UInt8.self)
                for i in 0..<(w * h * 4) { px.a[i] = Double(p[base - data.startIndex + i]) }
            }
            at += w * h * 4
            ctx.method("putImageData", img, .num(0), .num(0))
            canvases.append(cv)
        }
        e["skC"] = canvases[0]; e["tlC"] = canvases[1]; e["ok"] = .bool(true)
        if let o = e.asObj { served.insert(ObjectIdentifier(o)) }
        hits += 1
        return true
    }

    private static func save(_ a: [JS]) {
        guard a.count >= 3, let f = file(a) else { return }
        let e = a[2]
        if let o = e.asObj, served.remove(ObjectIdentifier(o)) != nil { return }
        guard e["ok"].truthy else { return }                 // the logos not in yet: painted again when they are
        var out = Data("LVC1".utf8)
        func put(_ v: Int) { out.append(contentsOf: [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }
        for key in ["skC", "tlC"] {
            let cv = e[key], w = jsInt(cv["width"].n), h = jsInt(cv["height"].n)
            guard w > 0, h > 0 else { return }
            let img = cv.method("getContext", .str("2d")).method("getImageData", .num(0), .num(0), .num(Double(w)), .num(Double(h)))
            guard case .nums(let px) = img["data"], px.a.count == w * h * 4 else { return }
            put(w); put(h)
            out.append(contentsOf: px.a.map { UInt8(max(0, min(255, $0))) })
        }
        if (try? out.write(to: f, options: .atomic)) != nil { writes += 1 }
    }
}
