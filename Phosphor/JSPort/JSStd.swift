import Foundation

// The language's own objects (Object, JSON, console, performance, Date, Array, Number, String, Math) for what the
// translator's mapping tables do not write directly: o.method("assign", ...) on these reaches the functions here.

private let jsStart = ProcessInfo.processInfo.systemUptime
func jsNow() -> Double { jsClock ?? (ProcessInfo.processInfo.systemUptime - jsStart) * 1000 }
func jsDateNow() -> Double { jsClock.map { (jsClockEpoch + $0).rounded(.down) } ?? (Date().timeIntervalSince1970 * 1000).rounded(.down) }
// Reproducible runs (parity with the web game): a clock set by the runner instead of the real one (performance.now
// in ms; Date.now is jsClockEpoch + it), and Math.random from a seed. The web side (tools/parity/web) uses the
// same generator (mulberry32) and the same clock, so the same seed gives the same game.
var jsClock: Double? = nil
var jsClockEpoch: Double = 1_800_000_000_000
private var jsRandomState: UInt32? = nil
func jsSeedRandom(_ seed: UInt32) { jsRandomState = seed }
func jsRandom() -> Double {
    guard let a = jsTablesLock.run({ () -> UInt32? in
        guard var s = jsRandomState else { return nil }
        s = s &+ 0x6D2B79F5; jsRandomState = s; return s
    }) else { return Double.random(in: 0..<1) }
    var t = (a ^ (a >> 15)) &* (1 | a)
    t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
    return Double(t ^ (t >> 14)) / 4294967296
}

private func ns(_ fns: [(String, ([JS]) -> JS)]) -> JS { let o = JSObject(); for (k, f) in fns { o[k] = jsHostFn(f) }; return .obj(o) }

let jsNS_Object: JS = ns([
    ("assign", { a in let t = arg(a, 0); if let o = t.asObj { for s in a.dropFirst() { jsCopyProps(o, s) } }; return t }),
    ("keys", { a in .array(jsKeys(arg(a, 0)).map { .str($0) }) }),
    ("values", { a in let o = arg(a, 0); return .array(jsKeys(o).map { o[$0] }) }),
    ("entries", { a in let o = arg(a, 0); return .array(jsKeys(o).map { .array([.str($0), o[$0]]) }) }),
    ("fromEntries", { a in let o = JSObject(); for e in jsIter(arg(a, 0)) { o[e[0.0].s] = e[1.0] }; return .obj(o) }),
    ("freeze", { a in arg(a, 0) }),
    ("create", { _ in .object([]) }),
    // a data property, or a live accessor: get (and set) are called on every read (and write), as in JS. The game's
    // vehicles define mesh.matrix this way (bpMk and the others: a getter returning the plane's latest matrix); read
    // once, every airliner stayed at its first matrix, the identity, at the map's origin: invisible at its gate
    ("defineProperty", { a in
        let o = arg(a, 0), k = arg(a, 1).s, d = arg(a, 2)
        if let obj = o.asObj {
            let g = d["get"], s = d["set"]
            if g.asObj?.call != nil || s.asObj?.call != nil {
                obj.delete(k)                                   // a getter is consulted only for keys the object does not hold
                if g.asObj?.call != nil { obj.defineGetter(k, g) }
                if s.asObj?.call != nil { obj.defineSetter(k, s) }
            } else { obj[k] = d["value"] }
        }
        return o }),
])
let jsNS_console: JS = ns([
    ("log", { a in print(a.map { jsDescribe($0) }.joined(separator: " ")); return .undefined }),
    ("info", { a in print(a.map { jsDescribe($0) }.joined(separator: " ")); return .undefined }),
    ("warn", { a in print("warning:", a.map { jsDescribe($0) }.joined(separator: " ")); return .undefined }),
    ("error", { a in print("error:", a.map { jsDescribe($0) }.joined(separator: " ")); return .undefined }),
])
let jsNS_performance: JS = ns([("now", { _ in .num(jsNow()) }), ("getEntriesByType", { _ in .array([]) })])
// Date: Date.now(), and new Date(), new Date(ms), new Date(iso string), new Date(y, m, d, h, mi, s, ms) in local time
let jsNS_Date: JS = {
    let d = ns([("now", { _ in .num(jsDateNow()) })])
    d.asObj!.call = { a in
        var t: Double
        if a.isEmpty { t = jsDateNow() }
        else if a.count == 1 { if case .str(let s) = a[0] { t = jsParseDate(s) } else { t = a[0].n } }
        else {
            var c = DateComponents(); c.timeZone = TimeZone.current
            c.year = jsInt(a[0].n); c.month = 1; c.day = 1
            let n = a.map { $0.n }
            if n.contains(where: { !$0.isFinite }) { t = .nan } else {
                let cal = Calendar(identifier: .gregorian)
                let base = cal.date(from: c)?.timeIntervalSince1970 ?? .nan
                // months, days and the rest carry over as in JS (month 12 is January of the next year)
                var dt = Date(timeIntervalSince1970: base)
                dt = cal.date(byAdding: .month, value: jsInt(n[1]), to: dt) ?? dt
                if n.count > 2 { dt = cal.date(byAdding: .day, value: jsInt(n[2]) - 1, to: dt) ?? dt }
                t = dt.timeIntervalSince1970 * 1000
                if n.count > 3 { t += n[3] * 3_600_000 }
                if n.count > 4 { t += n[4] * 60_000 }
                if n.count > 5 { t += n[5] * 1000 }
                if n.count > 6 { t += n[6] }
            }
        }
        return jsMakeDate(t.isFinite ? t.rounded(.towardZero) : .nan)
    }
    return d
}()
func jsParseDate(_ s: String) -> Double {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return (d.timeIntervalSince1970 * 1000).rounded() }
    f.formatOptions = [.withInternetDateTime]; if let d = f.date(from: s) { return d.timeIntervalSince1970 * 1000 }
    f.formatOptions = [.withFullDate]; if let d = f.date(from: s) { return d.timeIntervalSince1970 * 1000 }
    return .nan
}
func jsMakeDate(_ t: Double) -> JS {
    let o = JSObject(); o.cls = "Date"
    let cal = Calendar(identifier: .gregorian)
    func part(_ c: Calendar.Component) -> JS {
        guard t.isFinite else { return .num(.nan) }
        return .num(Double(cal.component(c, from: Date(timeIntervalSince1970: t / 1000))))
    }
    let ms = t.isFinite ? Double((Int64(t) % 1000 + 1000) % 1000) : .nan
    o["getTime"] = JS.fn { _ in .num(t) }
    o["valueOf"] = JS.fn { _ in .num(t) }
    o["getFullYear"] = JS.fn { _ in part(.year) }
    o["getMonth"] = JS.fn { _ in t.isFinite ? .num(part(.month).n - 1) : .num(.nan) }
    o["getDate"] = JS.fn { _ in part(.day) }
    o["getDay"] = JS.fn { _ in t.isFinite ? .num(part(.weekday).n - 1) : .num(.nan) }
    o["getHours"] = JS.fn { _ in part(.hour) }
    o["getMinutes"] = JS.fn { _ in part(.minute) }
    o["getSeconds"] = JS.fn { _ in part(.second) }
    o["getMilliseconds"] = JS.fn { _ in .num(ms) }
    o["getTimezoneOffset"] = JS.fn { _ in .num(-Double(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: t / 1000))) / 60) }
    let iso: () -> JS = {
        guard t.isFinite else { return .str("Invalid Date") }
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return .str(f.string(from: Date(timeIntervalSince1970: t / 1000)))
    }
    o["toISOString"] = JS.fn { _ in iso() }
    o["toJSON"] = JS.fn { _ in iso() }
    o["toLocaleTimeString"] = JS.fn { _ in
        guard t.isFinite else { return .str("Invalid Date") }
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .medium; return .str(f.string(from: Date(timeIntervalSince1970: t / 1000)))
    }
    o["toLocaleDateString"] = JS.fn { _ in
        guard t.isFinite else { return .str("Invalid Date") }
        let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .none; return .str(f.string(from: Date(timeIntervalSince1970: t / 1000)))
    }
    return .obj(o)
}
let jsNS_Array: JS = ns([
    ("from", { a in
        let src = arg(a, 0), f = arg(a, 1)
        var items = jsIter(src)
        if items.isEmpty, case .obj = src { items = [JS](repeating: .undefined, count: max(0, jsInt(src["length"].n.isNaN ? 0 : src["length"].n))) }
        return .array(f.asObj?.call != nil ? items.enumerated().map { f.call($1, .num(Double($0))) } : items) }),
    ("of", { a in .array(a) }),
    ("isArray", { a in if case .arr = arg(a, 0) { return true }; if case .nums = arg(a, 0) { return true }; return false }),
])
let jsNS_Number: JS = ns([
    ("isInteger", { a in if case .num(let v) = arg(a, 0) { return .bool(v.isFinite && v == v.rounded()) }; return false }),
    ("isFinite", { a in if case .num(let v) = arg(a, 0) { return .bool(v.isFinite) }; return false }),
    ("isNaN", { a in if case .num(let v) = arg(a, 0) { return .bool(v.isNaN) }; return false }),
    ("parseFloat", { a in .num(jsParseFloat(arg(a, 0).s)) }),
    ("parseInt", { a in .num(jsParseInt(arg(a, 0), arg(a, 1))) }),
])
// String is a function too: String(x), [1, 2].map(String)
let jsNS_String: JS = {
    let s = ns([("fromCharCode", { a in .str(String(utf16CodeUnits: a.map { UInt16(truncatingIfNeeded: jsToInt32($0.n)) }, count: a.count)) })])
    s.asObj!.call = { a in .str(a.isEmpty ? "" : a[0].s) }
    return s
}()
let jsNS_Math: JS = ns([("random", { _ in .num(jsRandom()) })])
let jsNS_JSON: JS = ns([
    ("stringify", { a in
        let ind = arg(a, 2), gap = { () -> String in if case .num(let n) = ind { return String(repeating: " ", count: max(0, min(10, Int(n)))) }; if case .str(let s) = ind { return s }; return "" }()
        return jsJSONString(arg(a, 0), gap: gap, at: "").map { .str($0) } ?? .undefined }),
    ("parse", { a in var p = JSONReader(arg(a, 0).s); return p.value() }),
])

// console.log's formatting (node's util.inspect, on one line): strings bare at the top and quoted inside,
// [ 1, 'a' ], { a: 1, 'b-c': 2 }, -0, [Function: name], nesting past depth 2 as [Array] / [Object]
func jsDescribe(_ v: JS) -> String { if case .str(let s) = v { return s }; return jsInspect(v, depth: 0) }
func jsInspect(_ v: JS, depth: Int) -> String {
    switch v.norm {
    case .str(let s): return "'" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "\n", with: "\\n") + "'"
    case .num(let n): return n == 0 && n.sign == .minus ? "-0" : jsNumberToString(n)
    case .arr, .nums:
        let items = jsIter(v)
        if items.isEmpty { return "[]" }
        if depth > 2 { return "[Array]" }
        return "[ " + items.map { jsInspect($0, depth: depth + 1) }.joined(separator: ", ") + " ]"
    case .map(let m):
        let kind = m.isSet ? "Set" : "Map"
        if m.order.isEmpty { return "\(kind)(0) {}" }
        let items = m.isSet ? m.order.map { jsInspect($0.v, depth: depth + 1) } : m.order.map { jsInspect($0.v, depth: depth + 1) + " => " + jsInspect(m.d[$0] ?? .undefined, depth: depth + 1) }
        return "\(kind)(\(m.order.count)) { " + items.joined(separator: ", ") + " }"
    case .obj(let o):
        if o.call != nil { let nm = o["name"].s; return nm.isEmpty || o["name"].isNullish ? "[Function (anonymous)]" : "[Function: \(nm)]" }
        if o.re != nil || o.promise != nil { return v.s }
        if o.keys.isEmpty { return "{}" }
        if depth > 2 { return "[Object]" }
        let ident = try! NSRegularExpression(pattern: "^[A-Za-z_$][A-Za-z0-9_$]*$")
        return "{ " + o.keys.map { k in
            let key = ident.firstMatch(in: k, range: NSRange(k.startIndex..., in: k)) != nil ? k : "'" + k + "'"
            return key + ": " + jsInspect(o[k], depth: depth + 1)
        }.joined(separator: ", ") + " }"
    default: return v.s
    }
}

private func quote(_ s: String) -> String {
    var o = "\""
    for u in s.unicodeScalars {
        switch u {
        case "\"": o += "\\\""
        case "\\": o += "\\\\"
        case "\n": o += "\\n"
        case "\r": o += "\\r"
        case "\t": o += "\\t"
        default: if u.value < 0x20 { o += String(format: "\\u%04x", u.value) } else { o.unicodeScalars.append(u) }
        }
    }
    return o + "\""
}
// JSON.stringify: nil where JS gives undefined (functions, undefined)
func jsJSONString(_ v: JS, gap: String, at: String) -> String? {
    let inner = at + gap, nl = gap.isEmpty ? "" : "\n", sep = gap.isEmpty ? ":" : ": "
    switch v {
    case .undefined: return nil
    case .null: return "null"
    case .bool(let b): return b ? "true" : "false"
    case .num(let n): return n.isFinite ? jsNumberToString(n) : "null"
    case .str(let s): return quote(s)
    case .arr, .nums:
        let items = jsIter(v).map { jsJSONString($0, gap: gap, at: inner) ?? "null" }
        if items.isEmpty { return "[]" }
        return "[" + nl + items.map { inner + $0 }.joined(separator: "," + nl) + nl + at + "]"
    case .map: return "{}"
    case .obj(let o):
        if o.call != nil { return nil }
        if o["toJSON"].asObj?.call != nil { return jsJSONString(o["toJSON"].call(), gap: gap, at: at) }
        let items = o.keys.compactMap { k in jsJSONString(o[k], gap: gap, at: inner).map { quote(k) + sep + $0 } }
        if items.isEmpty { return "{}" }
        return "{" + nl + items.map { inner + $0 }.joined(separator: "," + nl) + nl + at + "}"
    }
}

// JSON.parse, keeping the order of keys as JS does
struct JSONReader {
    let u: [UInt16]; var i = 0
    init(_ s: String) { u = Array(s.utf16) }
    mutating func ws() { while i < u.count, u[i] == 32 || u[i] == 10 || u[i] == 13 || u[i] == 9 { i += 1 } }
    mutating func value() -> JS {
        ws(); guard i < u.count else { return .undefined }
        switch u[i] {
        case 123:  // {
            i += 1; let o = JSObject(); ws()
            if i < u.count, u[i] == 125 { i += 1; return .obj(o) }
            while i < u.count { ws(); let k = string(); ws(); i += 1; o[k] = value(); ws(); if i < u.count, u[i] == 44 { i += 1; continue }; i += 1; break }
            return .obj(o)
        case 91:   // [
            i += 1; var a: [JS] = []; ws()
            if i < u.count, u[i] == 93 { i += 1; return .array(a) }
            while i < u.count { a.append(value()); ws(); if i < u.count, u[i] == 44 { i += 1; continue }; i += 1; break }
            return .array(a)
        case 34: return .str(string())
        case 116: i += 4; return .bool(true)
        case 102: i += 5; return .bool(false)
        case 110: i += 4; return .null
        default:
            let s = i
            while i < u.count, (u[i] >= 48 && u[i] <= 57) || u[i] == 45 || u[i] == 43 || u[i] == 46 || u[i] == 101 || u[i] == 69 { i += 1 }
            return .num(Double(String(utf16CodeUnits: Array(u[s..<i]), count: i - s)) ?? .nan)
        }
    }
    mutating func string() -> String {
        i += 1; var out: [UInt16] = []
        while i < u.count, u[i] != 34 {
            if u[i] == 92, i + 1 < u.count {
                i += 1
                switch u[i] {
                case 110: out.append(10); case 114: out.append(13); case 116: out.append(9); case 98: out.append(8); case 102: out.append(12)
                case 117: if i + 4 < u.count, let c = UInt16(String(utf16CodeUnits: Array(u[(i + 1)...(i + 4)]), count: 4), radix: 16) { out.append(c); i += 4 }
                default: out.append(u[i])
                }
            } else { out.append(u[i]) }
            i += 1
        }
        i += 1
        return String(utf16CodeUnits: out, count: out.count)
    }
}
