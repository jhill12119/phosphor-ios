import Foundation

// The runtime that code translated by tools/js2swift runs on. Numbers the translator can prove are numbers are
// plain Doubles; everything else is a JS value with JavaScript's own rules (ToNumber, ToInt32, truthiness, +
// joining strings, objects and arrays shared by reference). Typed arrays and arrays of numbers are JSNums,
// a reference type, so a function that fills an array it was handed fills the caller's array, as in JS.

// ---------------------------------------------------------------- number helpers (JS semantics on Doubles)
@inline(__always) func jsToInt32(_ v: Double) -> Int32 {
    if v.isNaN || v.isInfinite { return 0 }
    if abs(v) < 2147483648 { return Int32(v.rounded(.towardZero)) }
    let m = v.rounded(.towardZero).truncatingRemainder(dividingBy: 4294967296)
    return Int32(truncatingIfNeeded: Int64(m < 0 ? m + 4294967296 : m))
}
@inline(__always) func jsToUint32(_ v: Double) -> UInt32 { UInt32(bitPattern: jsToInt32(v)) }
@inline(__always) func jsBitOr(_ a: Double, _ b: Double) -> Double { Double(jsToInt32(a) | jsToInt32(b)) }
@inline(__always) func jsBitAnd(_ a: Double, _ b: Double) -> Double { Double(jsToInt32(a) & jsToInt32(b)) }
@inline(__always) func jsBitXor(_ a: Double, _ b: Double) -> Double { Double(jsToInt32(a) ^ jsToInt32(b)) }
@inline(__always) func jsBitNot(_ a: Double) -> Double { Double(~jsToInt32(a)) }
@inline(__always) func jsShl(_ a: Double, _ b: Double) -> Double { Double(jsToInt32(a) << (jsToUint32(b) & 31)) }
@inline(__always) func jsShr(_ a: Double, _ b: Double) -> Double { Double(jsToInt32(a) >> (jsToUint32(b) & 31)) }
@inline(__always) func jsUshr(_ a: Double, _ b: Double) -> Double { Double(jsToUint32(a) >> (jsToUint32(b) & 31)) }
@inline(__always) func jsImul(_ a: Double, _ b: Double) -> Double { Double(jsToInt32(a) &* jsToInt32(b)) }
@inline(__always) func jsMod(_ a: Double, _ b: Double) -> Double { fmod(a, b) }
@inline(__always) func jsRound(_ v: Double) -> Double { (v + 0.5).rounded(.down) == 0 && v < 0 ? -0.0 : (v + 0.5).rounded(.down) }
@inline(__always) func jsSign(_ v: Double) -> Double { v.isNaN ? .nan : v > 0 ? 1 : v < 0 ? -1 : v }
@inline(__always) func jsTruthy(_ v: Double) -> Bool { v != 0 && !v.isNaN }
@inline(__always) func jsMax(_ a: Double...) -> Double { var m = -Double.infinity; for v in a { if v.isNaN { return .nan }; if v > m { m = v } }; return m }
@inline(__always) func jsMin(_ a: Double...) -> Double { var m = Double.infinity; for v in a { if v.isNaN { return .nan }; if v < m { m = v } }; return m }
@inline(__always) func jsHypot(_ a: Double...) -> Double { var s = 0.0; for v in a { s += v * v }; return s.squareRoot() }
@inline(__always) func jsFround(_ v: Double) -> Double { Double(Float(v)) }
func jsNumberToString(_ v: Double) -> String {
    if v.isNaN { return "NaN" }
    if v.isInfinite { return v > 0 ? "Infinity" : "-Infinity" }
    if v == 0 { return "0" }
    if v == v.rounded() && abs(v) < 9e15 { return String(Int64(v)) }
    // ECMAScript Number::toString: Swift's description has the shortest digits that round-trip; lay them out as JS does
    var d = "\(abs(v))", e = 0
    if let i = d.firstIndex(where: { $0 == "e" || $0 == "E" }) { e = Int(d[d.index(after: i)...]) ?? 0; d = String(d[..<i]) }
    var digits = d.replacingOccurrences(of: ".", with: "")
    let point = (d.firstIndex(of: ".").map { d.distance(from: d.startIndex, to: $0) } ?? d.count) + e
    var lead = 0; while lead < digits.count - 1, digits.first == "0" { digits.removeFirst(); lead += 1 }
    while digits.count > 1, digits.last == "0" { digits.removeLast() }
    let k = digits.count, n = point - lead          // value = 0.digits * 10^n
    var out: String
    if k <= n && n <= 21 { out = digits + String(repeating: "0", count: n - k) }
    else if 0 < n && n <= 21 { out = String(digits.prefix(n)) + "." + String(digits.dropFirst(n)) }
    else if -6 < n && n <= 0 { out = "0." + String(repeating: "0", count: -n) + digits }
    else {
        let x = n - 1
        out = String(digits.prefix(1)) + (k > 1 ? "." + String(digits.dropFirst()) : "") + "e" + (x >= 0 ? "+" : "-") + String(abs(x))
    }
    return v < 0 ? "-" + out : out
}
// parseFloat: the longest decimal number at the start ('3.14abc' is 3.14), NaN if none
func jsParseFloat(_ s: String) -> Double {
    let t = Array(s.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
    var i = 0
    if i < t.count, t[i] == 43 || t[i] == 45 { i += 1 }
    if t.count >= i + 8, String(decoding: t[i..<i + 8], as: UTF8.self) == "Infinity" { return t.first == 45 ? -.infinity : .infinity }
    var end = 0, digits = false
    while i < t.count, t[i] >= 48 && t[i] <= 57 { i += 1; digits = true }
    if i < t.count, t[i] == 46 { i += 1; while i < t.count, t[i] >= 48 && t[i] <= 57 { i += 1; digits = true } }
    if !digits { return .nan }
    end = i
    if i < t.count, t[i] == 101 || t[i] == 69 {
        var j = i + 1
        if j < t.count, t[j] == 43 || t[j] == 45 { j += 1 }
        let d0 = j; while j < t.count, t[j] >= 48 && t[j] <= 57 { j += 1 }
        if j > d0 { end = j }
    }
    return Double(String(decoding: t[0..<end], as: UTF8.self)) ?? .nan
}
// parseInt(s, radix): the digits at the start ('12px' is 12, '0x1f' is 31), NaN if none
func jsParseInt(_ v: JS = .undefined, _ radix: JS = .undefined, _ rest: JS...) -> Double {
    var t = Substring(v.s.trimmingCharacters(in: .whitespacesAndNewlines))
    var neg = false
    if t.first == "-" || t.first == "+" { neg = t.first == "-"; t = t.dropFirst() }
    var r = radix.isNullish ? 0 : Int(jsToInt32(radix.n))
    if r != 0 && (r < 2 || r > 36) { return .nan }
    if (r == 0 || r == 16), t.lowercased().hasPrefix("0x") { t = t.dropFirst(2); r = 16 }
    if r == 0 { r = 10 }
    var n = 0.0, any = false
    for c in t { guard let d = c.hexDigitValue ?? (c.isLetter && c.isASCII ? Int(c.lowercased().unicodeScalars.first!.value) - 87 : nil), d < r else { break }; n = n * Double(r) + Double(d); any = true }
    return any ? (neg ? -n : n) : .nan
}
func jsParseNumber(_ s: String) -> Double {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if t.isEmpty { return 0 }
    if t.hasPrefix("0x") || t.hasPrefix("0X") { return Double(UInt64(t.dropFirst(2), radix: 16) ?? 0) }
    if t == "Infinity" || t == "+Infinity" { return .infinity }
    if t == "-Infinity" { return -.infinity }
    return Double(t) ?? .nan
}

// ---------------------------------------------------------------- arrays of numbers and typed arrays
final class JSNums {
    enum Kind { case f64, f32, i32, i16, i8, u8, u8c, u16, u32 }
    var a: [Double]
    let kind: Kind
    // A plain array the translator made for numbers that JS code then gave something else ([1, 2].push('x')): from
    // then on its items live here, as any JS array's, and every JS-level read and write goes here (JS.norm).
    var gen: JSArray?
    // an ArrayBuffer: its bytes, one per item (a Uint8Array's storage). A typed array made over it (new Int16Array(buf,
    // off, n)) reads the bytes then: a copy, so writes through one view are not seen through another (DataView reads
    // and writes the buffer itself).
    var isBuffer = false
    // its named properties (a typed array is an object too: hqtrees.js keeps M.col and M.d on a meadow patch's matrix)
    var props: [String: JS]?
    var bytesPer: Int { switch kind { case .f64: return 8; case .f32, .i32, .u32: return 4; case .i16, .u16: return 2; default: return 1 } }
    func upgrade() -> JSArray { if let g = gen { return g }; let g = JSArray(a.map { .num($0) }); gen = g; return g }
    init(_ a: [Double] = [], kind: Kind = .f64) { self.kind = kind; self.a = kind == .f64 ? a : a.map { JSNums.store($0, kind) } }
    init(count: Int, kind: Kind) { self.kind = kind; a = [Double](repeating: 0, count: max(0, count)) }
    static func store(_ v: Double, _ k: Kind) -> Double {
        switch k {
        case .f64: return v
        case .f32: return Double(Float(v))
        case .i32: return Double(jsToInt32(v))
        case .u32: return Double(jsToUint32(v))
        case .i16: return Double(Int16(truncatingIfNeeded: jsToInt32(v)))
        case .u16: return Double(UInt16(truncatingIfNeeded: jsToInt32(v)))
        case .u8: return Double(UInt8(truncatingIfNeeded: jsToInt32(v)))
        case .i8: return Double(Int8(truncatingIfNeeded: jsToInt32(v)))
        case .u8c: return v.isNaN ? 0 : min(255, max(0, v.rounded(.toNearestOrEven)))     // Uint8ClampedArray
        }
    }
    var length: Double { gen.map { Double($0.a.count) } ?? Double(a.count) }
    subscript(_ i: Double) -> Double {
        get {
            if let g = gen { if let k = jsIndex(i), k < g.a.count { return g.a[k].n }; return .nan }
            if let k = jsIndex(i), k < a.count { return a[k] }; return .nan
        }
        set {
            guard let k = jsIndex(i) else { return }
            if let g = gen { while g.a.count <= k { g.a.append(.undefined) }; g.a[k] = .num(newValue); return }
            if k < a.count { a[k] = JSNums.store(newValue, kind) }
            else if kind == .f64 { while a.count < k { a.append(.nan) }; a.append(newValue) }   // plain arrays grow, typed ones do not
        }
    }
    @discardableResult func push(_ v: Double...) -> Double { if let g = gen { g.a += v.map { .num($0) }; return length }; for x in v { a.append(JSNums.store(x, kind)) }; return length }
    func pop() -> Double { a.popLast() ?? .nan }
    func fill(_ v: Double) -> JSNums { for i in a.indices { a[i] = JSNums.store(v, kind) }; return self }
    func slice(_ s: Double = 0, _ e: Double? = nil) -> JSNums {
        let n = a.count, lo = s < 0 ? max(0, n + Int(s)) : min(n, Int(s)), hi0 = e.map { $0 < 0 ? n + Int($0) : Int($0) } ?? n
        let out = JSNums(lo < min(n, hi0) ? Array(a[lo..<min(n, hi0)]) : [], kind: kind)
        out.isBuffer = isBuffer
        return out
    }
    // the offset as JS takes it (ToIntegerOrInfinity): left out it arrives as NaN, which is 0. Taken as NaN, every
    // value went to no index, and the water's depth map (waterdepth.js: buf.set(job.out)) stayed all 0 m: the sea
    // drawn as clear as at the beach everywhere
    func set(_ src: JSNums, _ off: Double = 0) {
        let o = off.isNaN ? 0 : off.rounded(.towardZero)
        for (i, v) in src.a.enumerated() { self[o + Double(i)] = v }
    }
}

// ---------------------------------------------------------------- this in plain functions
// o.f(...) sets jsCurThis to o just before calling a function that uses this, which takes it at once (a call
// that is not a method call gets undefined, as in strict mode)
var jsCurThis: JS {
    @inline(__always) get { if let s = jsWorkerState() { return s.curThis }; return jsMainCurThis }
    @inline(__always) set { if let s = jsWorkerState() { s.curThis = newValue } else { jsMainCurThis = newValue } }
}
var jsMainCurThis: JS = .undefined

// ---------------------------------------------------------------- threads
// The game runs on the main thread. A Worker (JSHost.swift) runs its messages on a thread of its own, as a browser's
// does, on its own objects (messages are copied: jsClone). What passes beside a call (this, a held exception, the
// host depth) is per thread: a worker's job sets its JSThreadState as the thread's. The few shared tables (property
// names, function tokens, the once-only notes, the regex cache, the seeded random) take a lock, once a worker thread
// has started (jsThreadsOn, set on the main thread before the first one runs, and never cleared).
var jsThreadsOn = false
final class JSThreadState { var curThis: JS = .undefined; var pending: JS? = nil; var inHost = 0 }
private let jsTSKey: pthread_key_t = { var k = pthread_key_t(); pthread_key_create(&k, nil); return k }()
// the calling thread's state: nil on the main thread (and on any thread while no worker thread has started)
@inline(__always) func jsWorkerState() -> JSThreadState? {
    guard jsThreadsOn, let p = pthread_getspecific(jsTSKey) else { return nil }
    return Unmanaged<JSThreadState>.fromOpaque(p).takeUnretainedValue()
}
func jsSetThreadState(_ s: JSThreadState?) { pthread_setspecific(jsTSKey, s.map { Unmanaged.passUnretained($0).toOpaque() }) }
final class JSLock {
    private let m: UnsafeMutablePointer<pthread_mutex_t>
    init() { m = .allocate(capacity: 1); m.initialize(to: pthread_mutex_t()); pthread_mutex_init(m, nil) }
    @inline(__always) func run<T>(_ f: () throws -> T) rethrows -> T {
        guard jsThreadsOn else { return try f() }
        pthread_mutex_lock(m); defer { pthread_mutex_unlock(m) }
        return try f()
    }
}
let jsNamesLock = JSLock(), jsTablesLock = JSLock()
// a message's structured clone (postMessage): the same values in new objects, so no object is shared by two threads.
// Functions cannot be sent (undefined here; a browser throws); a value met twice is one copy, cycles included.
func jsClone(_ v: JS) -> JS {
    var seen: [ObjectIdentifier: JS] = [:]
    func c(_ v: JS) -> JS {
        switch v {
        case .undefined, .null, .num, .str, .bool: return v
        case .obj(let o):
            if o.call != nil { return .undefined }
            if let d = seen[ObjectIdentifier(o)] { return d }
            let n = JSObject(); seen[ObjectIdentifier(o)] = .obj(n)
            for k in o.keys { n[k] = c(o[k]) }
            return .obj(n)
        case .arr(let a):
            if let d = seen[ObjectIdentifier(a)] { return d }
            let n = JSArray(); seen[ObjectIdentifier(a)] = .arr(n)
            n.a = a.a.map(c); return .arr(n)
        case .nums(let a):
            if let d = seen[ObjectIdentifier(a)] { return d }
            if let g = a.gen { let n = JSArray(); seen[ObjectIdentifier(a)] = .arr(n); n.a = g.a.map(c); return .arr(n) }
            let n = JSNums(count: 0, kind: a.kind); n.a = a.a; n.isBuffer = a.isBuffer
            seen[ObjectIdentifier(a)] = .nums(n); return .nums(n)
        case .map(let m):
            if let d = seen[ObjectIdentifier(m)] { return d }
            let n = JSMap(set: m.isSet); seen[ObjectIdentifier(m)] = .map(n)
            for k in m.order { if let x = m.d[k] { n.set(c(k.v), c(x)) } }
            return .map(n)
        }
    }
    return c(v)
}
@inline(__always) func jsTakeThis() -> JS { let t = jsCurThis; jsCurThis = .undefined; return t }
func jsUsesThis(_ f: JS) -> JS { f.asObj?.usesThis = true; return f }

// ---------------------------------------------------------------- binary data
// the bytes of a typed array, little-endian as on every device the game runs on
func jsBytes(_ x: JSNums) -> [UInt8] {
    if x.kind == .u8 || x.kind == .u8c { return x.a.map { UInt8(truncatingIfNeeded: Int(jsToInt32($0))) } }
    var out = [UInt8](); out.reserveCapacity(x.a.count * x.bytesPer)
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) } }
    for v in x.a {
        switch x.kind {
        case .f64: put(v.bitPattern)
        case .f32: put(Float(v).bitPattern)
        case .i32: put(jsToInt32(v))
        case .u32: put(jsToUint32(v))
        case .i16: put(Int16(truncatingIfNeeded: jsToInt32(v)))
        case .u16: put(UInt16(truncatingIfNeeded: jsToInt32(v)))
        case .i8: put(Int8(truncatingIfNeeded: jsToInt32(v)))
        default: put(UInt8(truncatingIfNeeded: jsToInt32(v)))
        }
    }
    return out
}
// one value of a kind from the bytes at i
@inline(__always) func jsReadBytes(_ b: UnsafeBufferPointer<UInt8>, _ i: Int, _ k: JSNums.Kind, little: Bool = true) -> Double {
    func get<T: FixedWidthInteger>(_ t: T.Type) -> T {
        var v: T = 0
        for j in 0..<MemoryLayout<T>.size { v |= T(truncatingIfNeeded: b[i + (little ? j : MemoryLayout<T>.size - 1 - j)]) << (8 * j) }
        return v
    }
    switch k {
    case .f64: return Double(bitPattern: get(UInt64.self))
    case .f32: return Double(Float(bitPattern: get(UInt32.self)))
    case .i32: return Double(get(Int32.self))
    case .u32: return Double(get(UInt32.self))
    case .i16: return Double(get(Int16.self))
    case .u16: return Double(get(UInt16.self))
    case .i8: return Double(Int8(bitPattern: b[i]))
    default: return Double(b[i])
    }
}
// x.buffer: an ArrayBuffer with the typed array's bytes
func jsBufferOf(_ v: JS) -> JS {
    guard case .nums(let x) = v.norm else { return .undefined }
    if x.isBuffer { return v }
    let b = JSNums(jsBytes(x).map(Double.init), kind: .u8); b.isBuffer = true
    return .nums(b)
}
func jsNewBuffer(_ bytes: [UInt8]) -> JS { let b = JSNums(bytes.map(Double.init), kind: .u8); b.isBuffer = true; return .nums(b) }
// new Int16Array(x), new Int16Array(buffer, byteOffset, length)
func jsTypedNew(_ k: JSNums.Kind, _ src: JS, _ off: JS = .undefined, _ len: JS = .undefined) -> JSNums {
    switch src.norm {
    case .num(let n): return JSNums(count: jsCount(n), kind: k)
    case .nums(let x) where x.isBuffer || !off.isUndefinedJS:
        let bytes = x.isBuffer ? x.a.map { UInt8(truncatingIfNeeded: Int($0)) } : jsBytes(x)
        let o = off.isUndefinedJS ? 0 : max(0, jsInt(off.n))
        let size = JSNums(count: 0, kind: k).bytesPer
        let n = len.isUndefinedJS ? max(0, (bytes.count - o) / size) : max(0, min(jsInt(len.n), (bytes.count - o) / size))
        var out = [Double](repeating: 0, count: n)
        bytes.withUnsafeBufferPointer { b in for i in 0..<n { out[i] = jsReadBytes(b, o + i * size, k) } }
        let r = JSNums(count: 0, kind: k); r.a = out; return r
    case .undefined, .null: return JSNums(count: 0, kind: k)
    default: return JSNums(src.asNums.a, kind: k)
    }
}
extension JS { var isUndefinedJS: Bool { if case .undefined = self { return true }; return false } }
// DataView over a buffer: reads and writes its bytes
func jsDataView(_ buf: JS, _ off: JS, _ len: JS) -> JS {
    guard case .nums(let b) = buf.norm else { return .undefined }
    let base = off.isUndefinedJS ? 0 : max(0, jsInt(off.n)), n = len.isUndefinedJS ? b.a.count - base : jsInt(len.n)
    let o = JSObject(); o.cls = "DataView"
    o["buffer"] = buf; o["byteLength"] = .num(Double(n)); o["byteOffset"] = .num(Double(base))
    let kinds: [(String, JSNums.Kind)] = [("Uint8", .u8), ("Int8", .i8), ("Uint16", .u16), ("Int16", .i16), ("Uint32", .u32), ("Int32", .i32), ("Float32", .f32), ("Float64", .f64)]
    for (name, k) in kinds {
        let size = JSNums(count: 0, kind: k).bytesPer
        o["get" + name] = JS.fn { a in
            let i = base + jsInt(arg(a, 0).n), little = arg(a, 1).truthy
            guard i >= base, i + size <= base + n, i + size <= b.a.count else { jsRangeError("Offset is outside the bounds of the DataView"); return .undefined }
            var bytes = [UInt8](repeating: 0, count: size)
            for j in 0..<size { bytes[j] = UInt8(truncatingIfNeeded: Int(b.a[i + j])) }
            return .num(bytes.withUnsafeBufferPointer { jsReadBytes($0, 0, k, little: little) })
        }
        o["set" + name] = JS.fn { a in
            let i = base + jsInt(arg(a, 0).n), little = arg(a, 2).truthy
            guard i >= base, i + size <= base + n, i + size <= b.a.count else { jsRangeError("Offset is outside the bounds of the DataView"); return .undefined }
            var bytes = jsBytes(JSNums([arg(a, 1).n], kind: k))
            if !little { bytes.reverse() }
            for j in 0..<size { b.a[i + j] = Double(bytes[j]) }
            return .undefined
        }
    }
    return .obj(o)
}
func jsRangeError(_ m: String) { if jsPending == nil { jsPending = .object([("name", .str("RangeError")), ("message", .str(m))]) } }
@inline(__always) func arg(_ a: [JS], _ i: Int) -> JS { i < a.count ? a[i] : .undefined }

// ---------------------------------------------------------------- dynamic values
// Objects keep their properties in insertion order in two arrays; small objects (the usual case) are searched
// directly, which beats hashing the key, and big ones get an index.
// Property names as small numbers. Every key an object holds has an id here; the translator writes each literal
// name in the program (o.pos) as a JSName made once per file, so a lookup compares integers, not strings.
struct JSName {
    let id: Int32, s: String
    init(_ s: String) { self.s = s; id = JSNames.id(s) }
}
enum JSNames {
    private static var ids: [String: Int32] = [:]
    static func id(_ s: String) -> Int32 {
        jsNamesLock.run {
            if let i = ids[s] { return i }
            let i = Int32(ids.count); ids[s] = i; return i
        }
    }
    static func known(_ s: String) -> Int32? { jsNamesLock.run { ids[s] } }
}

final class JSObject {
    private(set) var keys: [String] = []
    private var ids: [Int32] = []                 // each key's JSNames id
    private var vals: [JS] = []
    private var index: [Int32: Int]?              // id -> slot, once an object has more than 16 keys
    private var nInt = 0                          // how many of keys (at the front) are array indexes
    var call: (([JS]) -> JS)?                     // set for functions (a JS function is an object too)
    var re: NSRegularExpression?                  // set for regular expressions (see JSRegExp.swift)
    var promise: JSPromiseState?                  // set for promises (see JSPromise.swift)
    var cls: String?                              // the class an object was made by (x instanceof C)
    var lenient = false                           // a host object: a method it lacks is logged and does nothing
    var usesThis = false                          // a function that reads this (jsTakeThis): o.f() and f.call(o) hand it o
    init(_ p: [(String, JS)] = []) { keys.reserveCapacity(p.count); vals.reserveCapacity(p.count); for (k, v) in p { self[k] = v } }
    // an object literal's own keys, interned by the translator and never array indexes: no string hashing per key
    init(names p: [(JSName, JS)]) {
        keys.reserveCapacity(p.count); ids.reserveCapacity(p.count); vals.reserveCapacity(p.count)
        for (n, v) in p { if let i = find(n) { vals[i] = v } else { keys.append(n.s); ids.append(n.id); vals.append(v) } }
        if keys.count > 16 { reindex() }
    }
    @inline(__always) private func find(_ k: String) -> Int? {
        if let ix = index { guard let id = JSNames.known(k) else { return nil }; return ix[id] }
        for i in keys.indices where keys[i] == k { return i }
        return nil
    }
    @inline(__always) private func find(_ n: JSName) -> Int? {
        if let ix = index { return ix[n.id] }
        let id = n.id
        return ids.withUnsafeBufferPointer { b in
            var i = 0; while i < b.count { if b[i] == id { return i }; i += 1 }
            return nil
        }
    }
    private func reindex() { index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) }) }
    subscript(_ n: JSName) -> JS {
        @inline(__always) get { if let i = find(n) { return vals[i] }; if let g = getters?[n.s] { return g.callArgs([]) }; return .undefined }
        set {
            if let i = find(n) { vals[i] = newValue; return }
            if setters?[n.s] != nil || jsIndexKey(n.s) != nil { self[n.s] = newValue; return }
            keys.append(n.s); ids.append(n.id); vals.append(newValue)
            if index != nil { index![n.id] = keys.count - 1 } else if keys.count > 16 { reindex() }
        }
    }
    // class getters and setters: consulted only for keys the object does not hold
    private var getters: [String: JS]?, setters: [String: JS]?
    func defineGetter(_ k: String, _ f: JS) { if getters == nil { getters = [:] }; getters![k] = f }
    func defineSetter(_ k: String, _ f: JS) { if setters == nil { setters = [:] }; setters![k] = f }
    func has(_ k: String) -> Bool { find(k) != nil || getters?[k] != nil }
    subscript(_ k: String) -> JS {
        get { if let i = find(k) { return vals[i] }; if let g = getters?[k] { return g.callArgs([]) }; return .undefined }
        set {
            if let i = find(k) { vals[i] = newValue; return }
            if let f = setters?[k] { f.callArgs([newValue]); return }
            // JS order: keys that are array indexes first, ascending; then the others in the order they were added
            if let n = jsIndexKey(k) {
                var p = 0; while p < nInt, jsIndexKey(keys[p])! < n { p += 1 }
                nInt += 1
                if p < keys.count {
                    keys.insert(k, at: p); ids.insert(JSNames.id(k), at: p); vals.insert(newValue, at: p)
                    if index != nil { for j in p..<keys.count { index![ids[j]] = j } } else if keys.count > 16 { reindex() }
                    return
                }
            }
            let id = JSNames.id(k)
            keys.append(k); ids.append(id); vals.append(newValue)
            if index != nil { index![id] = keys.count - 1 } else if keys.count > 16 { reindex() }
        }
    }
    func delete(_ k: String) {
        guard let i = find(k) else { return }
        if i < nInt { nInt -= 1 }
        keys.remove(at: i); ids.remove(at: i); vals.remove(at: i)
        if index != nil { reindex() }
    }
}
final class JSArray { var a: [JS]; init(_ a: [JS] = []) { self.a = a } }
// an object its own functions reach weakly (js2swift markWeakSelf: const g = { f() { g... } } in a function), so the
// object and what it holds are freed once its function's callers let it go
final class JSWeakBox { weak var o: JSObject?; var v: JS { o.map { .obj($0) } ?? .undefined }; func set(_ x: JS) { o = x.asObj } }
final class JSMap {
    var d: [JSKey: JS] = [:], order: [JSKey] = []
    var isSet = false
    func get(_ k: JS) -> JS { d[JSKey(k)] ?? .undefined }
    func has(_ k: JS) -> Bool { d[JSKey(k)] != nil }
    func set(_ k: JS, _ v: JS) { let key = JSKey(k); if d[key] == nil { order.append(key) }; d[key] = v }
    func delete(_ k: JS) -> Bool { let key = JSKey(k); guard d.removeValue(forKey: key) != nil else { return false }; order.removeAll { $0 == key }; return true }
    var size: Double { Double(d.count) }
}
// Map and Set keys: numbers and strings by value, objects by identity
// "0", "17": a canonical array index (no sign, no leading zero, below 2^32 - 1)
@inline(__always) func jsIndexKey(_ k: String) -> UInt32? {
    guard let f = k.utf8.first, f >= 48, f <= 57, k.utf8.count <= 10, f != 48 || k.utf8.count == 1 else { return nil }
    guard let n = UInt32(k), n != UInt32.max else { return nil }
    return n
}
func jsNumsIncludes(_ a: JSNums, _ v: Double) -> Bool {
    if let g = a.gen { return g.a.contains { jsSameValueZero($0, .num(v)) } }
    return v.isNaN ? a.a.contains { $0.isNaN } : a.a.contains(v)
}
// SameValueZero: === except that NaN equals NaN (includes, Map and Set keys)
@inline(__always) func jsSameValueZero(_ a: JS, _ b: JS) -> Bool {
    if case .num(let x) = a, case .num(let y) = b, x.isNaN && y.isNaN { return true }
    return jsStrictEq(a, b)
}
struct JSKey: Hashable {
    let v: JS
    init(_ v: JS) { self.v = v }
    static func == (a: JSKey, b: JSKey) -> Bool { jsSameValueZero(a.v, b.v) }
    func hash(into h: inout Hasher) {
        switch v {
        case .num(let n): h.combine(0); h.combine(n.isNaN ? Double.nan.bitPattern : n == 0 ? 0 : n.bitPattern)
        case .str(let s): h.combine(1); h.combine(s)
        case .bool(let b): h.combine(2); h.combine(b)
        case .undefined: h.combine(3)
        case .null: h.combine(4)
        case .obj(let o): h.combine(ObjectIdentifier(o))
        case .arr(let o): h.combine(ObjectIdentifier(o))
        case .nums(let o): h.combine(ObjectIdentifier(o))
        case .map(let o): h.combine(ObjectIdentifier(o))
        }
    }
}

enum JS {
    case undefined, null
    case num(Double), str(String), bool(Bool)
    case obj(JSObject), arr(JSArray), nums(JSNums), map(JSMap)

    // ToNumber
    var n: Double {
        switch norm {
        case .num(let v): return v
        case .bool(let b): return b ? 1 : 0
        case .null: return 0
        case .undefined: return .nan
        case .str(let s): return jsParseNumber(s)
        case .arr(let a): return a.a.isEmpty ? 0 : a.a.count == 1 ? a.a[0].n : .nan
        case .nums(let a): return a.a.isEmpty ? 0 : a.a.count == 1 ? a.a[0] : .nan
        case .obj(let o): if o.call == nil, o.has("valueOf"), let f = o["valueOf"].asObj?.call { return f([]).n }; return .nan     // a Date
        default: return .nan
        }
    }
    var truthy: Bool {
        switch self {
        case .undefined, .null: return false
        case .num(let v): return jsTruthy(v)
        case .str(let s): return !s.isEmpty
        case .bool(let b): return b
        default: return true
        }
    }
    // a number array that took other values is a JS array from then on (JSNums.gen)
    @inline(__always) var norm: JS { if case .nums(let a) = self, let g = a.gen { return .arr(g) }; return self }
    var isNullish: Bool { if case .undefined = self { return true }; if case .null = self { return true }; return false }
    // ToString
    var s: String {
        switch norm {
        case .undefined: return "undefined"
        case .null: return "null"
        case .num(let v): return jsNumberToString(v)
        case .str(let s): return s
        case .bool(let b): return b ? "true" : "false"
        case .arr(let a): return a.a.map { $0.isNullish ? "" : $0.s }.joined(separator: ",")
        case .nums(let a): return a.a.map(jsNumberToString).joined(separator: ",")
        case .obj(let o): return o.call != nil ? "function" : "[object Object]"
        case .map: return "[object Map]"
        }
    }
    var typeOf: String {
        switch self {
        case .undefined: return "undefined"
        case .num: return "number"
        case .str: return "string"
        case .bool: return "boolean"
        case .obj(let o): return o.call != nil ? "function" : "object"
        default: return "object"
        }
    }
    // the typed views the translator asks for at a boundary
    var asNums: JSNums {
        switch self {
        case .nums(let a): return a
        case .arr(let a): return JSNums(a.a.map { $0.n })
        default: return JSNums()
        }
    }
    var asObj: JSObject? { if case .obj(let o) = self { return o }; return nil }

    // property read: obj.k, a[i], s.length
    subscript(_ k: JS) -> JS {
        get {
            switch norm {
            case .obj(let o): return o[k.s]
            case .arr(let a):
                if case .num(let i) = k { if let j = jsIndex(i), j < a.a.count { return a.a[j] }; return .undefined }
                if k.s == "length" { return .num(Double(a.a.count)) }
                if let i = Int(k.s), i >= 0, i < a.a.count { return a.a[i] }
                return .undefined
            case .nums(let a):
                if case .num(let i) = k { if let j = jsIndex(i), j < a.a.count { return .num(a.a[j]) }; return .undefined }
                if k.s == "length" { return a.isBuffer ? .undefined : .num(a.length) }
                if k.s == "byteLength" { return .num(Double(a.a.count * (a.isBuffer ? 1 : a.bytesPer))) }
                if k.s == "buffer" { return jsBufferOf(self) }
                if k.s == "BYTES_PER_ELEMENT" { return .num(Double(a.bytesPer)) }
                if k.s == "byteOffset" { return .num(0) }
                if let p = a.props, case .str(let n) = k, let v = p[n] { return v }
                return .undefined
            case .str(let s):
                if k.s == "length" { return .num(Double(s.utf16.count)) }
                if case .num(let i) = k { let u = Array(s.utf16); if let j = jsIndex(i), j < u.count { return .str(String(utf16CodeUnits: [u[j]], count: 1)) }; return .undefined }
                return .undefined
            case .map(let m): return k.s == "size" ? .num(m.size) : .undefined
            case .undefined, .null: jsTypeError("Cannot read properties of \(self.s) (reading '\(k.s)')"); return .undefined
            default: return .undefined
            }
        }
        nonmutating set {
            switch norm {
            case .obj(let o): o[k.s] = newValue
            case .arr(let a):
                if case .str("length") = k { let n = jsIndex(newValue.n) ?? a.a.count; if n < a.a.count { a.a.removeLast(a.a.count - n) } else { while a.a.count < n { a.a.append(.undefined) } }; return }
                guard let i = jsIndex(k.n) else { return }
                while a.a.count <= i { a.a.append(.undefined) }
                a.a[i] = newValue
            case .nums(let a):
                if a.kind == .f64, case .num = k { if case .num = newValue {} else { JS.arr(a.upgrade())[k] = newValue; return } }
                if case .str("length") = k { let n = jsIndex(newValue.n) ?? a.a.count; if n < a.a.count { a.a.removeLast(a.a.count - n) } else if a.kind == .f64 { while a.a.count < n { a.a.append(.nan) } }; return }
                if case .str(let n) = k, jsIndex(Double(n) ?? .nan) == nil { if a.props == nil { a.props = [:] }; a.props![n] = newValue; return }
                a[k.n] = newValue.n
            case .undefined, .null: jsTypeError("Cannot set properties of \(self.s) (setting '\(k.s)')")
            default: break
            }
        }
    }
    subscript(_ k: String) -> JS {
        get { if case .obj(let o) = self { return o[k] }; return self[.str(k)] }
        nonmutating set { if case .obj(let o) = self { o[k] = newValue } else { self[.str(k)] = newValue } }
    }
    // a[i] with a number: a plain array's element straight off (the commonest read in translated code, per pixel and
    // per vertex), else as above
    subscript(_ k: Double) -> JS {
        @inline(__always) get {
            if case .arr(let a) = self { if let j = jsIndex(k), j < a.a.count { return a.a[j] }; return .undefined }
            return self[.num(k)]
        }
        nonmutating set { self[.num(k)] = newValue }
    }
    subscript(_ n: JSName) -> JS {
        @inline(__always) get { if case .obj(let o) = self { return o[n] }; return self[.str(n.s)] }
        nonmutating set { if case .obj(let o) = self { o[n] = newValue } else { self[.str(n.s)] = newValue } }
    }

    // calling a function value
    @discardableResult func call(_ args: JS...) -> JS { callArgs(args) }
    @discardableResult func callArgs(_ args: [JS]) -> JS {
        if case .obj(let o) = self, let f = o.call {
            // translated code runs with TypeErrors on (a host function turns them off for its own reads)
            let h = jsInHost; jsInHost = 0; defer { jsInHost = h }
            return f(args)
        }
        if jsLenientCalls { jsHostMissingSeen["call of " + typeOf + jsCallerName(), default: 0] += 1; return .undefined }
        fatalError("js2swift: not a function: \(self.s)")
    }
    // obj.m(args): the object's own function, or a built-in method of arrays, strings and maps
    @discardableResult func method(_ m: String, _ args: JS...) -> JS { methodArgs(m, args) }
    // o.m(args) with a literal name: a plain object's own function found by id, anything else as above
    @discardableResult func method(_ m: JSName, _ args: JS...) -> JS {
        if case .obj(let o) = self, o.re == nil, o.promise == nil, o.call == nil, !o.lenient, !jsLenientCalls {
            let f = o[m]
            if let fo = f.asObj, fo.call != nil { if fo.usesThis { jsCurThis = self }; return f.callArgs(args) }
        }
        return methodArgs(m.s, args)
    }
    @discardableResult func methodArgs(_ m: String, _ args: [JS]) -> JS {
        switch self {
        case .obj(let o):
            if o.re != nil, let r = jsRegExpMethod(o, m, args) { return r }
            if o.promise != nil, let r = jsPromiseMethod(o, m, args) { return r }
            // f.call(thisArg, ...), f.apply(thisArg, list), f.bind(thisArg, ...): translated functions take no this
            if o.call != nil, !o.has(m) {
                let t = arg(args, 0), u = o.usesThis
                if m == "call" { if u { jsCurThis = t }; return self.callArgs(Array(args.dropFirst())) }
                if m == "apply" { let l = args.count > 1 ? jsIter(args[1]) : []; if u { jsCurThis = t }; return self.callArgs(l) }
                if m == "bind" { let pre = Array(args.dropFirst()); return JS.fn { if u { jsCurThis = t }; return self.callArgs(pre + $0) } }
                if m == "toString" { return .str(jsFnToken(o)) }
            }
            let f = o[m]
            if let fo = f.asObj, fo.usesThis { jsCurThis = self }
            if o.lenient, f.asObj?.call == nil { jsHostMissing(o, m); return .undefined }
            if jsLenientCalls, f.asObj?.call == nil { jsHostMissingSeen["." + m + "() is " + f.typeOf + jsCallerName(), default: 0] += 1; return .undefined }
            return f.callArgs(args)
        case .arr(let a): return jsArrayMethod(a, m, args)
        case .nums(let a):
            if let g = a.gen { return jsArrayMethod(g, m, args) }
            // a plain number array given other values (push, unshift, splice, fill) becomes a JS array
            if a.kind == .f64 {
                let given: ArraySlice<JS> = m == "push" || m == "unshift" ? args[...] : m == "splice" ? args.dropFirst(2) : m == "fill" ? args.prefix(1) : []
                if given.contains(where: { if case .num = $0 { return false }; return true }) { return jsArrayMethod(a.upgrade(), m, args) }
            }
            // the typed arrays' copying methods straight on their numbers: through jsArrayMethod each call first made
            // the whole array JS values (build.js hqSplit, a subarray and a set per triangle of a cabin: minutes)
            switch m {
            case "subarray", "slice":
                let n = a.a.count, f = args.first ?? .undefined, st = args.isEmpty ? 0 : jsInt(f.n), e = args.count > 1 ? jsInt(args[1].n) : n
                let lo = st < 0 ? max(0, n + st) : min(n, st), hi = e < 0 ? max(0, n + e) : min(n, e)
                let r = JSNums(lo < hi ? Array(a.a[lo..<hi]) : [], kind: a.kind); r.isBuffer = a.isBuffer && m == "slice"; return .nums(r)
            case "set":
                let src = args.first ?? .undefined
                if case .nums(let sn) = src, sn.gen == nil { a.set(sn, args.count > 1 ? args[1].n : 0); return .undefined }
            default: break
            }
            return jsArrayMethod(JSArray(a.a.map { .num($0) }), m, args, typed: a)
        case .map(let mp):
            switch m {
            case "get": return mp.get(args.first ?? .undefined)
            case "has": return .bool(mp.has(args.first ?? .undefined))
            case "set": mp.set(args.first ?? .undefined, args.count > 1 ? args[1] : .undefined); return self
            case "delete": return .bool(mp.delete(args.first ?? .undefined))
            case "add": mp.set(args.first ?? .undefined, args.first ?? .undefined); return self
            case "clear": mp.d = [:]; mp.order = []; return .undefined
            case "keys": return .array(mp.order.map { $0.v })
            case "values": return .array(mp.isSet ? mp.order.map { $0.v } : mp.order.map { mp.d[$0] ?? .undefined })
            case "entries": return .array(mp.order.map { .array([$0.v, mp.isSet ? $0.v : mp.d[$0] ?? .undefined]) })
            case "forEach":
                let f = args.first ?? .undefined
                for k in mp.order { if let v = mp.d[k] { f.call(mp.isSet ? k.v : v, k.v, self) } }
                return .undefined
            default: break
            }
        case .str(let s): return jsStringMethod(s, m, args)
        case .num(let v):
            if m == "toFixed" { return .str(jsToFixed(v, args.first?.n ?? 0)) }
            if m == "toString" { let r = jsInt(args.first.map { $0.isNullish ? 10 : $0.n } ?? 10); return .str(jsRadixString(v, r)) }
            if m == "toPrecision" { return .str(args.first.map { $0.isNullish } ?? true ? jsNumberToString(v) : jsToPrecision(v, jsInt(args[0].n))) }
            if m == "valueOf" { return self }
            if m == "toLocaleString" { let f = NumberFormatter(); f.numberStyle = .decimal; f.maximumFractionDigits = 3; return .str(f.string(from: NSNumber(value: v)) ?? jsNumberToString(v)) }
        case .bool(let b):
            if m == "toString" { return .str(b ? "true" : "false") }
        default: break
        }
        if jsLenientCalls { let k = "\(typeOf).\(m)"; if jsHostMissingSeen[k] == nil { print("host: no method \(k)") }; jsHostMissingSeen[k, default: 0] += 1; return .undefined }
        fatalError("js2swift: no method \(m) on \(typeOf)")
    }

    static func fn(_ f: @escaping ([JS]) -> JS) -> JS { let o = JSObject(); o.call = f; return .obj(o) }
    static func object(_ p: [(String, JS)]) -> JS { .obj(JSObject(p)) }
    static func object(names p: [(JSName, JS)]) -> JS { .obj(JSObject(names: p)) }
    static func array(_ a: [JS]) -> JS { .arr(JSArray(a)) }
}
extension JS: ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral {
    init(floatLiteral v: Double) { self = .num(v) }
    init(integerLiteral v: Int) { self = .num(Double(v)) }
    init(stringLiteral v: String) { self = .str(v) }
    init(booleanLiteral v: Bool) { self = .bool(v) }
}

func jsArrayMethod(_ a: JSArray, _ m: String, _ args: [JS], typed: JSNums? = nil) -> JS {
    let f = args.first ?? .undefined
    // a callback's third argument: the array itself (filter((v, i, A) => ... A[i - 1] ...))
    let me: JS = typed.map { .nums($0) } ?? .arr(a)
    switch m {
    case "push": if let t = typed { for x in args { t.push(x.n) }; return .num(t.length) }; a.a += args; return .num(Double(a.a.count))
    case "pop": if let t = typed { return .num(t.pop()) }; return a.a.popLast() ?? .undefined
    case "map": return .array(a.a.enumerated().map { f.call($1, .num(Double($0)), me) })
    case "forEach": for (i, v) in a.a.enumerated() { f.call(v, .num(Double(i)), me) }; return .undefined
    case "filter": return .array(a.a.enumerated().filter { f.call($1, .num(Double($0)), me).truthy }.map { $1 })
    case "some": return .bool(a.a.enumerated().contains { f.call($1, .num(Double($0)), me).truthy })
    case "every": return .bool(a.a.enumerated().allSatisfy { f.call($1, .num(Double($0)), me).truthy })
    case "find": return a.a.enumerated().first { f.call($1, .num(Double($0)), me).truthy }?.element ?? .undefined
    case "findIndex": return .num(Double(a.a.enumerated().first { f.call($1, .num(Double($0)), me).truthy }?.offset ?? -1))
    case "indexOf": return .num(Double(a.a.firstIndex { jsStrictEq($0, f) } ?? -1))
    case "includes": return .bool(a.a.contains { jsSameValueZero($0, f) })
    case "reduce":
        var acc = args.count > 1 ? args[1] : (a.a.first ?? .undefined)
        for (i, v) in a.a.enumerated().dropFirst(args.count > 1 ? 0 : 1) { acc = f.call(acc, v, .num(Double(i)), me) }
        return acc
    case "join": return .str(a.a.map { $0.isNullish ? "" : $0.s }.joined(separator: args.isEmpty ? "," : f.s))
    case "slice":
        let n = a.a.count, s = args.isEmpty ? 0 : jsInt(f.n), e = args.count > 1 ? jsInt(args[1].n) : n
        let lo = s < 0 ? max(0, n + s) : min(n, s), hi = e < 0 ? max(0, n + e) : min(n, e)
        if let t = typed { let r = JSNums(lo < hi ? Array(t.a[lo..<hi]) : [], kind: t.kind); r.isBuffer = t.isBuffer && m == "slice"; return .nums(r) }
        return .array(lo < hi ? Array(a.a[lo..<hi]) : [])
    case "concat": return .array(a.a + args.flatMap { v -> [JS] in switch v.norm { case .arr(let b): return b.a; case .nums(let b): return b.a.map { .num($0) }; default: return [v] } })
    case "sort":
        let cmp: (JS, JS) -> Bool = f.isNullish ? { $0.s < $1.s } : { f.call($0, $1).n < 0 }
        a.a.sort(by: cmp)
        if let t = typed { t.a = a.a.map { $0.n }; return .nums(t) }
        return .arr(a)
    case "reverse": a.a.reverse(); return .arr(a)
    case "fill": if let t = typed { return .nums(t.fill(f.n)) }; for i in a.a.indices { a.a[i] = f }; return .arr(a)
    case "subarray": return jsArrayMethod(a, "slice", args, typed: typed)
    case "flatMap", "flat":
        var out: [JS] = []
        func add(_ v: JS, _ depth: Int) { if depth > 0, case .arr(let b) = v.norm { for x in b.a { add(x, depth - 1) } } else if depth > 0, case .nums(let b) = v { out += b.a.map { .num($0) } } else { out.append(v) } }
        if m == "flatMap" { for (i, v) in a.a.enumerated() { add(f.call(v, .num(Double(i)), me), 1) } }
        else { let d = args.isEmpty ? 1 : jsInt(f.n.isInfinite ? 1000 : f.n); for v in a.a { add(v, d) } }
        return .array(out)
    case "at": let n = a.a.count, i0 = jsInt(f.n.isNaN ? 0 : f.n), i = i0 < 0 ? n + i0 : i0; return i >= 0 && i < n ? a.a[i] : .undefined
    case "lastIndexOf": return .num(Double(a.a.lastIndex { jsStrictEq($0, f) } ?? -1))
    case "findLast": return a.a.enumerated().reversed().first { f.call($1, .num(Double($0)), me).truthy }?.element ?? .undefined
    case "findLastIndex": return .num(Double(a.a.enumerated().reversed().first { f.call($1, .num(Double($0)), me).truthy }?.offset ?? -1))
    case "shift": if let t = typed { return t.a.isEmpty ? .undefined : .num(t.a.removeFirst()) }; return a.a.isEmpty ? .undefined : a.a.removeFirst()
    case "unshift": if let t = typed { t.a.insert(contentsOf: args.map { $0.n }, at: 0); return .num(t.length) }; a.a.insert(contentsOf: args, at: 0); return .num(Double(a.a.count))
    case "splice":
        let n = a.a.count, s0 = args.isEmpty ? 0 : jsInt(f.n.isNaN ? 0 : f.n), st = s0 < 0 ? max(0, n + s0) : min(n, s0)
        let dc = args.count < 2 ? n - st : max(0, min(n - st, jsInt(args[1].n.isNaN ? 0 : args[1].n)))
        let removed = Array(a.a[st..<st + dc])
        a.a.replaceSubrange(st..<st + dc, with: args.dropFirst(2))
        if let t = typed { t.a = a.a.map { $0.n } }
        return .array(removed)
    case "keys": return .array(a.a.indices.map { .num(Double($0)) })
    case "values": return .array(a.a)
    case "entries": return .array(a.a.enumerated().map { .array([.num(Double($0)), $1]) })
    case "toString": return .str(JS.arr(a).s)
    case "toSorted", "toReversed": let c = JSArray(a.a); return jsArrayMethod(c, m == "toSorted" ? "sort" : "reverse", args)
    case "copyWithin", "set":
        if let t = typed, m == "set" { t.set(f.asNums, args.count > 1 ? args[1].n : 0); return .undefined }
        return .arr(a)
    default:
        if jsLenientCalls { jsHostMissingSeen["array." + m, default: 0] += 1; return .undefined }
        fatalError("js2swift: no array method \(m)")
    }
}
func jsStringMethod(_ s: String, _ m: String, _ args: [JS]) -> JS {
    let u = Array(s.utf16)
    switch m {
    case "charCodeAt": let i = jsInt(args.first?.n ?? 0); return i >= 0 && i < u.count ? .num(Double(u[i])) : .num(.nan)
    case "indexOf": return .num(Double(s.range(of: args.first?.s ?? "").map { s.utf16.distance(from: s.startIndex, to: $0.lowerBound) } ?? -1))
    case "includes": return .bool(s.contains(args.first?.s ?? ""))
    case "startsWith": return .bool(s.hasPrefix(args.first?.s ?? ""))
    case "endsWith": return .bool(s.hasSuffix(args.first?.s ?? ""))
    case "toUpperCase": return .str(s.uppercased())
    case "toLowerCase": return .str(s.lowercased())
    case "trim": return .str(s.trimmingCharacters(in: .whitespacesAndNewlines))
    case "split":
        if let a0 = args.first, a0.asObj?.re != nil { return jsStringRegexMethod(s, m, args)! }
        if args.first?.isNullish ?? true { return .array([.str(s)]) }
        let sep = args.first!.s
        var parts: [JS] = sep.isEmpty ? u.map { .str(String(utf16CodeUnits: [$0], count: 1)) } : s.components(separatedBy: sep).map { .str($0) }
        if args.count > 1, !args[1].isNullish { parts = Array(parts.prefix(max(0, jsInt(args[1].n)))) }
        return .array(parts)
    case "slice", "substring":
        let n = u.count
        let a0 = args.first.map { $0.n.isNaN ? 0 : jsInt(max(-1e9, min(1e9, $0.n))) } ?? 0
        let b0 = args.count > 1 && !{ if case .undefined = args[1] { return true }; return false }() ? (args[1].n.isNaN ? 0 : jsInt(max(-1e9, min(1e9, args[1].n)))) : n
        var lo: Int, hi: Int
        if m == "slice" { lo = a0 < 0 ? max(0, n + a0) : min(n, a0); hi = b0 < 0 ? max(0, n + b0) : min(n, b0) }
        else { lo = min(n, max(0, a0)); hi = min(n, max(0, b0)); if lo > hi { swap(&lo, &hi) } }    // substring: negatives are 0, the ends swap
        return .str(lo < hi ? String(utf16CodeUnits: Array(u[lo..<hi]), count: hi - lo) : "")
    case "padStart":
        let w = jsInt(args.first?.n ?? 0), p = args.count > 1 ? args[1].s : " "
        var out = s; while out.utf16.count < w { out = p + out }; return .str(String(out.suffix(max(w, s.count))))
    case "repeat": return .str(String(repeating: s, count: max(0, jsInt(args.first?.n ?? 0))))
    case "at": let i0 = jsInt(args.first?.n ?? 0), i = i0 < 0 ? u.count + i0 : i0; return i >= 0 && i < u.count ? .str(String(utf16CodeUnits: [u[i]], count: 1)) : .undefined
    case "charAt": let i = jsInt(args.first?.n.isNaN == false ? args.first!.n : 0); return .str(i >= 0 && i < u.count ? String(utf16CodeUnits: [u[i]], count: 1) : "")
    case "codePointAt": let i = jsInt(args.first?.n ?? 0); return i >= 0 && i < u.count ? .num(Double(u[i])) : .undefined
    case "lastIndexOf": return .num(Double(s.range(of: args.first?.s ?? "", options: .backwards).map { s.utf16.distance(from: s.startIndex, to: $0.lowerBound) } ?? -1))
    case "trimStart": return .str(String(s.drop { $0.isWhitespace }))
    case "trimEnd": return .str(String(s.reversed().drop { $0.isWhitespace }.reversed()))
    case "padEnd":
        let w = jsInt(args.first?.n ?? 0), p = args.count > 1 ? args[1].s : " "
        var out = s; while out.utf16.count < w, !p.isEmpty { out += p }; return .str(String(out.prefix(max(w, s.count))))
    case "localeCompare": let o = args.first?.s ?? ""; return .num(s < o ? -1 : s > o ? 1 : 0)
    case "normalize": return .str(s.precomposedStringWithCanonicalMapping)
    case "concat": return .str(s + args.map { $0.s }.joined())
    case "substr":
        let n = u.count, a0 = jsInt(args.first?.n ?? 0), st = a0 < 0 ? max(0, n + a0) : min(n, a0), ln = args.count > 1 ? max(0, jsInt(args[1].n)) : n - st
        let hi = min(n, st + ln); return .str(st < hi ? String(utf16CodeUnits: Array(u[st..<hi]), count: hi - st) : "")
    case "toString", "valueOf": return .str(s)
    case "toLocaleString", "toLocaleUpperCase", "toLocaleLowerCase": return .str(m == "toLocaleUpperCase" ? s.uppercased() : m == "toLocaleLowerCase" ? s.lowercased() : s)
    default:
        if let r = jsStringRegexMethod(s, m, args) { return r }
        if jsLenientCalls { jsHostMissingSeen["string." + m, default: 0] += 1; return .undefined }
        fatalError("js2swift: no string method \(m)")
    }
}

// ---------------------------------------------------------------- operators on dynamic values
func jsStrictEq(_ a: JS, _ b: JS) -> Bool {
    switch (a, b) {
    case (.undefined, .undefined), (.null, .null): return true
    case (.num(let x), .num(let y)): return x == y
    case (.str(let x), .str(let y)): return x == y
    case (.bool(let x), .bool(let y)): return x == y
    case (.obj(let x), .obj(let y)): return x === y
    case (.arr(let x), .arr(let y)): return x === y
    case (.nums(let x), .nums(let y)): return x === y
    case (.map(let x), .map(let y)): return x === y
    default: return false
    }
}
func jsLooseEq(_ a: JS, _ b: JS) -> Bool {
    if a.isNullish || b.isNullish { return a.isNullish && b.isNullish }
    switch (a, b) {
    case (.num, .str), (.str, .num), (.bool, _), (_, .bool): return a.n == b.n
    default: return jsStrictEq(a, b)
    }
}
func + (a: JS, b: JS) -> JS {
    if case .num(let x) = a, case .num(let y) = b { return .num(x + y) }
    func prim(_ v: JS) -> Bool { switch v { case .str, .obj, .arr, .nums, .map: return true; default: return false } }
    if prim(a) || prim(b) { return .str(a.s + b.s) }
    return .num(a.n + b.n)
}
// a < b and a <= b as JS: strings by UTF-16 code units, arrays and objects through their string form (a Date through its
// number), anything with NaN false
private func jsPrim(_ v: JS) -> JS {
    switch v.norm {
    case .arr, .nums, .map: return .str(v.s)
    case .obj(let o): return o.has("valueOf") && o.call == nil ? .num(v.n) : .str(v.s)
    default: return v.norm
    }
}
func jsLess(_ a: JS, _ b: JS) -> Bool {
    let x = jsPrim(a), y = jsPrim(b)
    if case .str(let p) = x, case .str(let q) = y { return p.utf16.lexicographicallyPrecedes(q.utf16) }
    return x.n < y.n
}
func jsLessEq(_ a: JS, _ b: JS) -> Bool {
    let x = jsPrim(a), y = jsPrim(b)
    if case .str(let p) = x, case .str(let q) = y { return !q.utf16.lexicographicallyPrecedes(p.utf16) }
    return x.n <= y.n
}
// a || b, a && b, a ?? b keep the value, as in JS
@inline(__always) func jsOr(_ a: JS, _ b: @autoclosure () throws -> JS) rethrows -> JS { try a.truthy ? a : b() }
@inline(__always) func jsAnd(_ a: JS, _ b: @autoclosure () throws -> JS) rethrows -> JS { try a.truthy ? b() : a }
@inline(__always) func jsNullish(_ a: JS, _ b: @autoclosure () throws -> JS) rethrows -> JS { try a.isNullish ? b() : a }
@inline(__always) func jsOrN(_ a: Double, _ b: @autoclosure () throws -> Double) rethrows -> Double { try jsTruthy(a) ? a : b() }
@inline(__always) func jsAndN(_ a: Double, _ b: @autoclosure () throws -> Double) rethrows -> Double { try jsTruthy(a) ? b() : a }
@discardableResult @inline(__always) func jsPostInc(_ v: inout Double) -> Double { let o = v; v += 1; return o }
@discardableResult @inline(__always) func jsPostDec(_ v: inout Double) -> Double { let o = v; v -= 1; return o }
@discardableResult @inline(__always) func jsPreInc(_ v: inout Double) -> Double { v += 1; return v }
@discardableResult @inline(__always) func jsPreDec(_ v: inout Double) -> Double { v -= 1; return v }
// a JS for-of over any iterable value
func jsIter(_ v: JS) -> [JS] {
    switch v.norm {
    case .arr(let a): return a.a
    case .nums(let a): return a.a.map { .num($0) }
    case .str(let s): return s.map { .str(String($0)) }
    case .map(let m): return m.isSet ? m.order.map { $0.v } : m.order.map { .array([$0.v, m.d[$0] ?? .undefined]) }
    default: return []
    }
}
func jsKeys(_ v: JS) -> [String] {
    switch v.norm {
    case .obj(let o): return o.keys
    case .arr(let a): return a.a.indices.map { String($0) }
    case .nums(let a): return a.a.indices.map { String($0) }
    default: return []
    }
}
// {...src}: the source's own enumerable properties, copied in order (arrays by index, strings by character)
func jsCopyProps(_ o: JSObject, _ src: JS) {
    switch src {
    case .obj(let s): for k in s.keys { o[k] = s[k] }
    case .arr, .nums, .str: for (i, v) in jsIter(src).enumerated() { o[String(i)] = v }
    default: break
    }
}
// n.toFixed(d): JS rounds the exact binary value, as printf does
func jsToFixed(_ v: Double, _ d: Double) -> String {
    if v.isNaN { return "NaN" }
    if abs(v) >= 1e21 { return jsNumberToString(v) }
    let f = max(0, min(100, jsInt(d))), x = v == 0 ? 0 : v      // (-0).toFixed(1) is "0.0"; (-0.001).toFixed(1) is "-0.0"
    // printf rounds a value exactly halfway to even; JS rounds it up (away from zero): (2.5).toFixed(0) is "3"
    let long = String(format: "%.\(f + 30)f", abs(x)), tail = long.split(separator: ".").last.map { String($0.dropFirst(f)) } ?? ""
    if tail.first == "5", tail.dropFirst().allSatisfy({ $0 == "0" }) { return String(format: "%.\(f)f", x > 0 ? x.nextUp : x.nextDown) }
    return String(format: "%.\(f)f", x)
}
func jsToPrecision(_ v: Double, _ p: Int) -> String {
    if !v.isFinite { return jsNumberToString(v) }
    let p = max(1, min(100, p))
    if v == 0 { return p > 1 ? "0." + String(repeating: "0", count: p - 1) : "0" }
    let e = String(format: "%.\(p - 1)e", v)                    // d.ddde+XX: the digits, rounded
    let parts = e.split(separator: "e"), x = Int(parts[1]) ?? 0
    var digits = parts[0].replacingOccurrences(of: ".", with: ""); let neg = digits.hasPrefix("-"); if neg { digits.removeFirst() }
    var out: String
    if x < -6 || x >= p {
        let frac: String = p > 1 ? "." + String(digits.dropFirst()) : "", sign: String = x >= 0 ? "+" : "-"
        out = String(digits.prefix(1)) + frac + "e" + sign + String(abs(x))
    } else if x >= 0 {
        let frac: String = p > x + 1 ? "." + String(digits.dropFirst(x + 1)) : ""
        out = String(digits.prefix(x + 1)) + frac
    }
    else { out = "0." + String(repeating: "0", count: -x - 1) + digits }
    return neg ? "-" + out : out
}
// (255).toString(16), (0.5).toString(2): digits in a radix, the fraction to about the precision of a double
func jsRadixString(_ v: Double, _ r: Int) -> String {
    if r == 10 || r < 2 || r > 36 || !v.isFinite { return jsNumberToString(v) }
    let digit = Array("0123456789abcdefghijklmnopqrstuvwxyz")
    var ip = abs(v).rounded(.down), fp = abs(v) - ip
    var head = ""
    if ip == 0 { head = "0" } else { while ip > 0 { let q = (ip / Double(r)).rounded(.down); head = String(digit[Int(ip - q * Double(r))]) + head; ip = q } }
    var frac = ""
    if fp > 0 {
        var delta = max(0.5 * (abs(v).nextUp - abs(v)), Double.leastNonzeroMagnitude)
        repeat { fp *= Double(r); delta *= Double(r); let d = Int(fp); frac.append(digit[d]); fp -= Double(d) } while fp >= delta && frac.count < 1100
        // rounding of the last digit as V8 does it
        if fp > 0.5 || (fp == 0.5 && (Int(String(frac.last!), radix: r)! & 1) == 1), var cs = Optional(Array(frac)) {
            var i = cs.count - 1
            while i >= 0 { let d = Int(String(cs[i]), radix: r)! + 1; if d < r { cs[i] = digit[d]; break }; cs.removeLast(); i -= 1 }
            frac = String(cs)
        }
    }
    return (v < 0 ? "-" : "") + head + (frac.isEmpty ? "" : "." + frac)
}
func jsNewMap(_ src: JS, set: Bool) -> JS {
    let m = JSMap(set: set)
    for v in jsIter(src) { if set { m.set(v, v) } else { m.set(v[0.0], v[1.0]) } }
    return .map(m)
}
// new C(args) for a constructor the host provides: a function on jsGlobal that returns the new object
func jsConstruct(_ c: JS, _ args: [JS]) -> JS { c.callArgs(args) }
// [a] + jsIter(b) + ... without the + operator (its overloads make big expressions slow to type-check)
func jsCat(_ parts: [JS]...) -> [JS] { var o = [JS](); for p in parts { o += p }; return o }
func jsCatD(_ parts: [Double]...) -> [Double] { var o = [Double](); for p in parts { o += p }; return o }
func jsObjectRest(_ src: JS, _ named: [String]) -> JS {
    let o = JSObject()
    if case .obj(let s) = src { for k in s.keys where !named.contains(k) { o[k] = s[k] } }
    return .obj(o)
}
// x instanceof C, for the built-in kinds the runtime knows; anything else is false
func jsInstanceOf(_ v: JS, _ c: String) -> Bool {
    switch (v, c) {
    case (.nums(let a), "ArrayBuffer"): return a.isBuffer
    case (.nums(let a), "Array"): return !a.isBuffer
    case (.arr, "Array"), (.obj, "Object"), (.arr, "Object"), (.map, "Object"): return true
    case (.map(let m), "Map"), (.map(let m), "WeakMap"): return !m.isSet
    case (.map(let m), "Set"), (.map(let m), "WeakSet"): return m.isSet
    case (.nums(let a), _): return !a.isBuffer && (c == "Float32Array" && a.kind == .f32 || c == "Float64Array" && a.kind == .f64 || c == "Int32Array" && a.kind == .i32 ||
        c == "Uint8Array" && a.kind == .u8 || c == "Uint8ClampedArray" && a.kind == .u8c || c == "Int8Array" && a.kind == .i8 || c == "Uint16Array" && a.kind == .u16 || c == "Int16Array" && a.kind == .i16 || c == "Uint32Array" && a.kind == .u32)
    case (.obj(let o), "RegExp"): return o.re != nil
    case (.obj(let o), "Promise"): return o.promise != nil
    case (.obj(let o), "Function"): return o.call != nil
    case (.obj(let o), "Error"): return o.has("message") && o.has("name")
    case (.obj(let o), "TypeError"), (.obj(let o), "RangeError"), (.obj(let o), "SyntaxError"), (.obj(let o), "ReferenceError"): return o.has("message") && o["name"].s == c
    case (.obj(let o), _): return o.cls == c
    default: return false
    }
}
func jsAtob(_ s: String) -> String {
    guard let d = Data(base64Encoded: s, options: .ignoreUnknownCharacters) else { return "" }
    return String(d.map { Character(Unicode.Scalar($0)) })
}

// named arithmetic: the translator writes these instead of + - * / so long expressions type-check at once
@inline(__always) func jsAdd(_ a: Double, _ b: Double) -> Double { a + b }
@inline(__always) func jsSub(_ a: Double, _ b: Double) -> Double { a - b }
@inline(__always) func jsMul(_ a: Double, _ b: Double) -> Double { a * b }
@inline(__always) func jsDiv(_ a: Double, _ b: Double) -> Double { a / b }
@inline(__always) func jsNeg(_ a: Double) -> Double { -a }
@inline(__always) func jsPow(_ a: Double, _ b: Double) -> Double { Foundation.pow(a, b) }
@inline(__always) func jsAddJ(_ a: JS, _ b: JS) -> JS { a + b }
func jsMaxA(_ a: [Double]) -> Double { var m = -Double.infinity; for v in a { if v.isNaN { return .nan }; if v > m { m = v } }; return m }
func jsMinA(_ a: [Double]) -> Double { var m = Double.infinity; for v in a { if v.isNaN { return .nan }; if v < m { m = v } }; return m }
func jsHypotA(_ a: [Double]) -> Double { var s = 0.0; for v in a { s += v * v }; return s.squareRoot() }
func jsNumsRange(_ n: Double) -> JSNums { JSNums((0..<max(0, jsInt(n))).map(Double.init)) }

// the browser's global object (self, window): a host can put data on it before running translated code
let jsGlobal: JS = { let g = JS.object([]); g["Promise"] = jsPromiseConstructor(); return g }()
// a method a lenient host object does not have: noted once (JSHost.missing), so a run lists what the game reaches for
var jsHostMissingSeen: [String: Int] = [:]
// the run harness sets this: calling what is not a function, or a method a value lacks, is counted, not fatal
var jsLenientCalls = false
// f.toString(): a translated function has no source; it gives a token standing for itself, which a worker made from
// text holding it (JSHost.swift Worker, js2swift workerTemplates) turns back into the function
private var jsFnTokens: [JSObject] = []
func jsFnToken(_ o: JSObject) -> String {
    jsTablesLock.run {
        if let i = jsFnTokens.firstIndex(where: { $0 === o }) { return "\u{1}fn:\(i)" }
        jsFnTokens.append(o); return "\u{1}fn:\(jsFnTokens.count - 1)"
    }
}
func jsFnFromToken(_ s: String) -> JS? {
    let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "() \n\t"))
    guard t.hasPrefix("\u{1}fn:"), let i = Int(t.dropFirst(4)) else { return nil }
    return jsTablesLock.run { i < jsFnTokens.count ? .obj(jsFnTokens[i]) : nil }
}

func jsHostMissing(_ o: JSObject, _ m: String) {
    let k = (o.cls ?? "host") + "." + m
    jsTablesLock.run {
        if jsHostMissingSeen[k] == nil { print("host: no \(k)") }
        jsHostMissingSeen[k, default: 0] += 1
    }
}
extension JSMap {
    convenience init(set: Bool) { self.init(); isSet = set }
}

// ------------------------------------------------------------------ exceptions
// throw inside try/catch (or in an async function) is a Swift throw of the JS value
struct JSThrown: Error { let value: JS; init(_ v: JS) { value = v } }
func jsCaught(_ e: Error) -> JS { (e as? JSThrown)?.value ?? .str("\(e)") }
func jsErrorText(_ v: JS) -> String {
    if case .obj(let o) = v, o.has("message") { return (o["name"].isNullish ? "Error" : o["name"].s) + ": " + o["message"].s }
    return v.s
}
// Exceptions. A translated function that can throw is a Swift throws function and a JS throw is a Swift throw, so
// it reaches the caller's catch. A JS function value (JS.fn) cannot throw in Swift: when one throws, its exception is
// held here (jsPending) and raised again where translated code gets control back (jsR after a dynamic call). Where
// the host called it (a timer, an animation frame, an event), it is reported as uncaught.
var jsPending: JS? {
    @inline(__always) get { if let s = jsWorkerState() { return s.pending }; return jsMainPending }
    @inline(__always) set { if let s = jsWorkerState() { s.pending = newValue } else { jsMainPending = newValue } }
}
var jsMainPending: JS? = nil
struct JSPendingThrow: Error {}
@inline(__always) func jsR(_ v: JS) throws -> JS { if let p = jsPending { jsPending = nil; throw JSThrown(p) }; return v }
@inline(__always) func jsR(_ v: Double) throws -> Double { if let p = jsPending { jsPending = nil; throw JSThrown(p) }; return v }
@inline(__always) func jsR(_ v: Bool) throws -> Bool { if let p = jsPending { jsPending = nil; throw JSThrown(p) }; return v }
@inline(__always) func jsR(_ v: Void) throws { if let p = jsPending { jsPending = nil; throw JSThrown(p) } }
@inline(__always) func jsR<T>(_ v: T) throws -> T { if let p = jsPending { jsPending = nil; throw JSThrown(p) }; return v }
// what the engine throws (null.x): held, and raised where translated code next checks
// > 0 while the host's own Swift runs (JSHost.fn): its reads of a missing object's properties are not the program's
var jsInHost: Int {
    @inline(__always) get { if let s = jsWorkerState() { return s.inHost }; return jsMainInHost }
    @inline(__always) set { if let s = jsWorkerState() { s.inHost = newValue } else { jsMainInHost = newValue } }
}
var jsMainInHost = 0
func jsHostFn(_ f: @escaping ([JS]) -> JS) -> JS { JS.fn { a in jsInHost += 1; defer { jsInHost -= 1 }; return f(a) } }
func jsTypeError(_ m: String) {
    guard jsInHost == 0, jsPending == nil else { return }
    jsPending = .object([("name", .str("TypeError")), ("message", .str(m))])
    // where it was thrown, the first time each message is (an uncaught one is reported with it)
    if jsTablesLock.run({ jsTypeErrorWhere[m] == nil }) { let w = jsCallerName(); jsTablesLock.run { if jsTypeErrorWhere[m] == nil { jsTypeErrorWhere[m] = w } } }
}
var jsTypeErrorWhere: [String: String] = [:]
// a translated function that throws, as a JS function value
func jsFnT(_ f: @escaping ([JS]) throws -> JS) -> JS {
    JS.fn { a in do { return try f(a) } catch { jsPending = jsCaught(error); return .undefined } }
}
// a throwing call where Swift cannot throw (a property getter): the exception is held
func jsPend<T>(_ d: T, _ f: () throws -> T) -> T { do { return try f() } catch { jsPending = jsCaught(error); return d } }
// the host's end of a callback: an exception nothing caught
// the end of a callback the host made: an exception it left is reported, then the microtasks it queued run
func jsReportPending() { if let p = jsPending { jsPending = nil; jsUncaught(p) }; jsDrainMicrotasks() }
func jsUncaught(_ e: Error) { jsUncaught(jsCaught(e)) }
func jsUncaught(_ v: JS) {
    let t = jsErrorText(v)
    jsTablesLock.run {
        if jsThrowOutSeen[t] == nil { print("Uncaught \(t)\(jsTypeErrorWhere.first(where: { t.hasSuffix($0.key) })?.value ?? "")") }
        jsThrowOutSeen[t, default: 0] += 1
    }
}
// a throw nothing in its function catches: reported (once per message), and the function returns
var jsThrowOutSeen: [String: Int] = [:]
func jsThrowOut(_ v: JS) {
    let t = jsErrorText(v)
    jsTablesLock.run {
        if jsThrowOutSeen[t] == nil { print("js2swift: uncaught throw: \(t)") }
        jsThrowOutSeen[t, default: 0] += 1
    }
}

// a number used as an array index: a whole number from 0 up, else nil (NaN, infinite, negative and fractions are not indexes)
@inline(__always) func jsIndex(_ d: Double) -> Int? { d >= 0 && d < 9e15 && d == d.rounded(.down) ? Int(d) : nil }
// a JS number where Swift needs an Int (counts, positions): NaN is 0, infinities and huge values are clamped
@inline(__always) func jsInt(_ d: Double) -> Int { d.isNaN ? 0 : d >= 9e15 ? 9_000_000_000_000_000 : d <= -9e15 ? -9_000_000_000_000_000 : Int(d) }
@inline(__always) func jsCount(_ d: Double) -> Int { max(0, jsInt(d)) }
// where a lenient miss happened: the first translated function on the stack (harness runs only; looked up 20 times at most)
var jsCallerLookups = 0
func jsCallerName() -> String {
    guard jsTablesLock.run({ () -> Bool in if jsCallerLookups >= 20 { return false }; jsCallerLookups += 1; return true }) else { return "" }
    for f in Thread.callStackSymbols.dropFirst(2) where f.contains("IslanderJS") {
        if let sym = f.split(separator: " ").first(where: { $0.hasPrefix("$s") || $0.hasPrefix("_$s") }) { return " in " + jsDemangleHint(String(sym)) }
    }
    return " (somewhere)"
}
// the readable words of a mangled Swift name (enough to find the function)
func jsDemangleHint(_ str: String) -> String {
    let c = Array(str)
    var out: [String] = [], i = 0
    while i < c.count {
        guard c[i].isNumber else { i += 1; continue }
        var j = i, n = 0
        while j < c.count, let d = c[j].wholeNumberValue { n = n * 10 + d; j += 1 }
        if n > 0, j + n <= c.count { out.append(String(c[j..<(j + n)])); i = j + n } else { i = j }
    }
    return out.filter { $0 != "IslanderJS" && $0 != "islander" }.prefix(3).joined(separator: ".")
}
