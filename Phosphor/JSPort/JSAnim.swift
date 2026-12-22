import Foundation

// Web Animations on the host (element.animate, getAnimations): what each animation is, so the app's own views of
// the page (the title page, IslanderJSTitle) can show it as a browser does, at any moment: opacity and the transform
// (translate in px, vw, vh; rotate; scale), keyframes at their offsets, the animation's easing over the whole of it,
// delay and fill. The game's timing (finished, onfinish) stays on the JS clock as before (JSHost animate).
struct JSTransform: Equatable {
    var tx = 0.0, txVW = 0.0, txVH = 0.0, ty = 0.0, tyVW = 0.0, tyVH = 0.0   // translate: px and viewport parts
    var rot = 0.0                                                            // degrees, clockwise
    var sx = 1.0, sy = 1.0
    static let none = JSTransform()

    // 'translateX(-70vw) rotate(16deg)', 'translateY(-50%) scale(.92,.55)', 'none'. A percent translate (of the
    // element's own size) is left out: the app's views center their elements themselves (translateY(-50%) is that)
    static func parse(_ s: String) -> JSTransform {
        var t = JSTransform()
        let re = try! NSRegularExpression(pattern: "([a-zA-Z]+)\\(([^)]*)\\)")
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let fn = ns.substring(with: m.range(at: 1)), args = ns.substring(with: m.range(at: 2)).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            func len(_ a: String, _ x: Bool) {
                let v = Double(a.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-+").inverted)) ?? 0
                if a.hasSuffix("vw") { if x { t.txVW += v } else { t.tyVW += v } }
                else if a.hasSuffix("vh") { if x { t.txVH += v } else { t.tyVH += v } }
                else if a.hasSuffix("%") { }
                else { if x { t.tx += v } else { t.ty += v } }
            }
            func num(_ a: String) -> Double { Double(a) ?? 1 }
            switch fn {
            case "translateX": if let a = args.first { len(a, true) }
            case "translateY": if let a = args.first { len(a, false) }
            case "translate": if args.count > 0 { len(args[0], true) }; if args.count > 1 { len(args[1], false) }
            case "rotate", "rotateZ":
                if let a = args.first { let v = Double(a.trimmingCharacters(in: CharacterSet(charactersIn: "0123456789.-+").inverted)) ?? 0
                    t.rot += a.hasSuffix("rad") ? v * 180 / .pi : a.hasSuffix("turn") ? v * 360 : v }
            case "scale": if args.count > 0 { t.sx *= num(args[0]); t.sy *= num(args.count > 1 ? args[1] : args[0]) }
            case "scaleX": if let a = args.first { t.sx *= num(a) }
            case "scaleY": if let a = args.first { t.sy *= num(a) }
            default: break
            }
        }
        return t
    }
    static func mix(_ a: JSTransform, _ b: JSTransform, _ k: Double) -> JSTransform {
        func m(_ x: Double, _ y: Double) -> Double { x + (y - x) * k }
        return JSTransform(tx: m(a.tx, b.tx), txVW: m(a.txVW, b.txVW), txVH: m(a.txVH, b.txVH), ty: m(a.ty, b.ty), tyVW: m(a.tyVW, b.tyVW),
                           tyVH: m(a.tyVH, b.tyVH), rot: m(a.rot, b.rot), sx: m(a.sx, b.sx), sy: m(a.sy, b.sy))
    }
}

// what an element shows now: nil for a property no animation sets
struct JSAnimLook { var opacity: Double?; var transform: JSTransform? }

final class JSAnim {
    weak var el: JSObject?
    let start: Double, dur: Double, fill: String, ease: (Double) -> Double
    let opacity: [(Double, Double)], transform: [(Double, JSTransform)]     // (offset, value), the frames that set it
    var cancelled = false
    var obj: JS = .undefined                    // the game's Animation object (getAnimations hands it back)

    init(el: JSObject, frames: [JS], opt: JS, now: Double) {
        self.el = el
        let isObj = opt.asObj != nil
        let d = isObj ? opt["duration"].n : opt.n, delay = isObj ? opt["delay"].n : 0
        dur = d.isFinite ? max(0, d) : 0
        start = now + (delay.isFinite ? delay : 0)
        fill = isObj ? opt["fill"].s : ""
        ease = JSAnim.easing(isObj ? opt["easing"].s : "")
        // offsets: given, or spread evenly between the given ones (the first 0 and the last 1 when not given)
        var offs = frames.map { f -> Double? in let o = f["offset"]; return o.isNullish ? nil : o.n }
        if !offs.isEmpty { if offs[0] == nil { offs[0] = frames.count == 1 ? 1 : 0 }; if offs[offs.count - 1] == nil { offs[offs.count - 1] = 1 } }
        var i = 0
        while i < offs.count {
            if offs[i] == nil {
                var j = i; while offs[j] == nil { j += 1 }
                let a = offs[i - 1]!, b = offs[j]!
                for k in i..<j { offs[k] = a + (b - a) * Double(k - i + 1) / Double(j - i + 1) }
                i = j
            }
            i += 1
        }
        var op: [(Double, Double)] = [], tf: [(Double, JSTransform)] = []
        for (f, o) in zip(frames, offs) {
            let ov = f["opacity"]; if !ov.isNullish { op.append((o ?? 0, ov.n)) }
            let tv = f["transform"]; if !tv.isNullish { tf.append((o ?? 0, JSTransform.parse(tv.s))) }
        }
        opacity = op; transform = tf
    }

    // CSS easings: the keywords and cubic-bezier(x1,y1,x2,y2)
    static func easing(_ s: String) -> (Double) -> Double {
        let t = s.replacingOccurrences(of: " ", with: "")
        var p: [Double]
        switch t {
        case "", "linear": return { $0 }
        case "ease": p = [0.25, 0.1, 0.25, 1]
        case "ease-in": p = [0.42, 0, 1, 1]
        case "ease-out": p = [0, 0, 0.58, 1]
        case "ease-in-out": p = [0.42, 0, 0.58, 1]
        default:
            guard t.hasPrefix("cubic-bezier(") else { return { $0 } }
            p = t.dropFirst(13).dropLast().split(separator: ",").compactMap { Double($0) }
            guard p.count == 4 else { return { $0 } }
        }
        let (x1, y1, x2, y2) = (p[0], p[1], p[2], p[3])
        func bez(_ a: Double, _ b: Double, _ u: Double) -> Double { 3 * a * u * (1 - u) * (1 - u) + 3 * b * u * u * (1 - u) + u * u * u }
        return { x in
            if x <= 0 { return 0 }; if x >= 1 { return 1 }
            var lo = 0.0, hi = 1.0
            for _ in 0..<30 { let m = (lo + hi) / 2; if bez(x1, x2, m) < x { lo = m } else { hi = m } }
            return bez(y1, y2, (lo + hi) / 2)
        }
    }

    // progress through the keyframes now, or nil when the animation has no effect now (before it without backwards
    // fill, after it without forwards fill)
    func progress(_ now: Double) -> Double? {
        if cancelled { return nil }
        let local = dur > 0 ? (now - start) / dur : (now >= start ? 1 : 0)
        if local < 0 { return ["backwards", "both"].contains(fill) ? ease(0) : nil }
        if local >= 1 { return ["forwards", "both"].contains(fill) ? ease(1) : nil }
        return ease(local)
    }
    var done: Bool { cancelled }
    func running(_ now: Double) -> Bool { !cancelled && now < start + dur }

    private static func at<V>(_ fs: [(Double, V)], _ p: Double, base: V, mix: (V, V, Double) -> V) -> V {
        var f = fs
        if f.first.map({ $0.0 > 0 }) ?? true { f.insert((0, base), at: 0) }
        if f.last.map({ $0.0 < 1 }) ?? true { f.append((1, base)) }
        if p <= f[0].0 { return f[0].1 }
        for i in 1..<f.count where p <= f[i].0 {
            let (a, b) = (f[i - 1], f[i]); let span = b.0 - a.0
            return mix(a.1, b.1, span > 0 ? (p - a.0) / span : 1)
        }
        return f[f.count - 1].1
    }

    // the element's animations, the later over the earlier as a browser composites them (replace)
    static var all: [ObjectIdentifier: [JSAnim]] = [:]
    static func add(_ a: JSAnim) {
        guard let e = a.el else { return }
        let k = ObjectIdentifier(e)
        all[k] = (all[k] ?? []).filter { !$0.cancelled && $0.el != nil } + [a]
        if all.count > 200 { all = all.filter { $0.value.contains { $0.el != nil && !$0.cancelled } } }
    }
    static func of(_ e: JSObject) -> [JSAnim] { (all[ObjectIdentifier(e)] ?? []).filter { !$0.cancelled && $0.el === e } }
    static func look(_ v: JS, now: Double = jsNow()) -> JSAnimLook {
        guard let e = v.asObj else { return JSAnimLook() }
        var r = JSAnimLook()
        for a in of(e) {
            guard let p = a.progress(now) else { continue }
            if !a.opacity.isEmpty { r.opacity = at(a.opacity, p, base: 1, mix: { $0 + ($1 - $0) * $2 }) }
            if !a.transform.isEmpty { r.transform = at(a.transform, p, base: .none, mix: JSTransform.mix) }
        }
        return r
    }
    // any animation still moving: the app's views redraw each frame while one is
    static func moving(now: Double = jsNow()) -> Bool { all.values.contains { $0.contains { $0.el != nil && $0.running(now) } } }
}
