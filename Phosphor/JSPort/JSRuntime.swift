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
    if v == v.rounded() && abs(v) < 1e21 { return String(Int64(v)) }
    var s = "\(v)"
    if s.hasSuffix(".0") { s.removeLast(2) }
    return s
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
    enum Kind { case f64, f32, i32, i16, u8, u16, u32 }
    var a: [Double]
    let kind: Kind
    // A plain array the translator made for numbers that JS code then gave something else ([1, 2].push('x')): from
    // then on its items live here, as any JS array's, and every JS-level read and write goes here (JS.norm).
    var gen: JSArray?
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
        return JSNums(lo < min(n, hi0) ? Array(a[lo..<min(n, hi0)]) : [], kind: kind)
    }
    func set(_ src: JSNums, _ off: Double = 0) { for (i, v) in src.a.enumerated() { self[off + Double(i)] = v } }
}

// ---------------------------------------------------------------- dynamic values
// Objects keep their properties in insertion order in two arrays; small objects (the usual case) are searched
// directly, which beats hashing the key, and big ones get an index.
final class JSObject {
    private(set) var keys: [String] = []
    private var vals: [JS] = []
    private var index: [String: Int]?
    var call: (([JS]) -> JS)?                     // set for functions (a JS function is an object too)
    var re: NSRegularExpression?                  // set for regular expressions (see JSRegExp.swift)
    var promise: JSPromiseState?                  // set for promises (see JSPromise.swift)
    var cls: String?                              // the class an object was made by (x instanceof C)
    var lenient = false                           // a host object: a method it lacks is logged and does nothing
    init(_ p: [(String, JS)] = []) { keys.reserveCapacity(p.count); vals.reserveCapacity(p.count); for (k, v) in p { self[k] = v } }
    @inline(__always) private func find(_ k: String) -> Int? {
        if let ix = index { return ix[k] }
        for i in keys.indices where keys[i] == k { return i }
        return nil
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
            keys.append(k); vals.append(newValue)
            if index != nil { index![k] = keys.count - 1 } else if keys.count > 16 { index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) }) }
        }
    }
    func delete(_ k: String) {
        guard let i = find(k) else { return }
        keys.remove(at: i); vals.remove(at: i)
        if index != nil { index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) }) }
    }
}
final class JSArray { var a: [JS]; init(_ a: [JS] = []) { self.a = a } }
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
struct JSKey: Hashable {
    let v: JS
    init(_ v: JS) { self.v = v }
    static func == (a: JSKey, b: JSKey) -> Bool { jsStrictEq(a.v, b.v) }
    func hash(into h: inout Hasher) {
        switch v {
        case .num(let n): h.combine(0); h.combine(n == 0 ? 0 : n)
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
                if k.s == "length" { return .num(a.length) }
                return .undefined
            case .str(let s):
                if k.s == "length" { return .num(Double(s.utf16.count)) }
                if case .num(let i) = k { let u = Array(s.utf16); if let j = jsIndex(i), j < u.count { return .str(String(utf16CodeUnits: [u[j]], count: 1)) }; return .undefined }
                return .undefined
            case .map(let m): return k.s == "size" ? .num(m.size) : .undefined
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
                a[k.n] = newValue.n
            default: break
            }
        }
    }
    subscript(_ k: String) -> JS {
        get { if case .obj(let o) = self { return o[k] }; return self[.str(k)] }
        nonmutating set { if case .obj(let o) = self { o[k] = newValue } else { self[.str(k)] = newValue } }
    }
    subscript(_ k: Double) -> JS { get { self[.num(k)] } nonmutating set { self[.num(k)] = newValue } }

    // calling a function value
    @discardableResult func call(_ args: JS...) -> JS { callArgs(args) }
    @discardableResult func callArgs(_ args: [JS]) -> JS {
        if case .obj(let o) = self, let f = o.call { return f(args) }
        if jsLenientCalls { jsHostMissingSeen["call of " + typeOf + jsCallerName(), default: 0] += 1; return .undefined }
        fatalError("js2swift: not a function: \(self.s)")
    }
    // obj.m(args): the object's own function, or a built-in method of arrays, strings and maps
    @discardableResult func method(_ m: String, _ args: JS...) -> JS { methodArgs(m, args) }
    @discardableResult func methodArgs(_ m: String, _ args: [JS]) -> JS {
        switch self {
        case .obj(let o):
            if o.re != nil, let r = jsRegExpMethod(o, m, args) { return r }
            if o.promise != nil, let r = jsPromiseMethod(o, m, args) { return r }
            // f.call(thisArg, ...), f.apply(thisArg, list), f.bind(thisArg, ...): translated functions take no this
            if o.call != nil, !o.has(m) {
                if m == "call" { return self.callArgs(Array(args.dropFirst())) }
                if m == "apply" { return self.callArgs(args.count > 1 ? jsIter(args[1]) : []) }
                if m == "bind" { let pre = Array(args.dropFirst()); return JS.fn { self.callArgs(pre + $0) } }
            }
            let f = o[m]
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
            if m == "toString" { let r = jsInt(args.first.map { $0.isNullish ? 10 : $0.n } ?? 10); return .str(r == 10 || v != v.rounded() ? jsNumberToString(v) : String(Int64(v), radix: r)) }
            if m == "toPrecision" { return .str(String(format: "%.\(jsInt(args.first?.n ?? 6))g", v)) }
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
    switch m {
    case "push": if let t = typed { for x in args { t.push(x.n) }; return .num(t.length) }; a.a += args; return .num(Double(a.a.count))
    case "pop": if let t = typed { return .num(t.pop()) }; return a.a.popLast() ?? .undefined
    case "map": return .array(a.a.enumerated().map { f.call($1, .num(Double($0))) })
    case "forEach": for (i, v) in a.a.enumerated() { f.call(v, .num(Double(i))) }; return .undefined
    case "filter": return .array(a.a.enumerated().filter { f.call($1, .num(Double($0))).truthy }.map { $1 })
    case "some": return .bool(a.a.enumerated().contains { f.call($1, .num(Double($0))).truthy })
    case "every": return .bool(a.a.enumerated().allSatisfy { f.call($1, .num(Double($0))).truthy })
    case "find": return a.a.enumerated().first { f.call($1, .num(Double($0))).truthy }?.element ?? .undefined
    case "findIndex": return .num(Double(a.a.enumerated().first { f.call($1, .num(Double($0))).truthy }?.offset ?? -1))
    case "indexOf": return .num(Double(a.a.firstIndex { jsStrictEq($0, f) } ?? -1))
    case "includes": return .bool(a.a.contains { jsStrictEq($0, f) })
    case "reduce":
        var acc = args.count > 1 ? args[1] : (a.a.first ?? .undefined)
        for (i, v) in a.a.enumerated().dropFirst(args.count > 1 ? 0 : 1) { acc = f.call(acc, v, .num(Double(i))) }
        return acc
    case "join": return .str(a.a.map { $0.isNullish ? "" : $0.s }.joined(separator: args.isEmpty ? "," : f.s))
    case "slice":
        let n = a.a.count, s = args.isEmpty ? 0 : jsInt(f.n), e = args.count > 1 ? jsInt(args[1].n) : n
        let lo = s < 0 ? max(0, n + s) : min(n, s), hi = e < 0 ? max(0, n + e) : min(n, e)
        if let t = typed { return .nums(JSNums(lo < hi ? Array(t.a[lo..<hi]) : [], kind: t.kind)) }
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
        if m == "flatMap" { for (i, v) in a.a.enumerated() { add(f.call(v, .num(Double(i))), 1) } }
        else { let d = args.isEmpty ? 1 : jsInt(f.n.isInfinite ? 1000 : f.n); for v in a.a { add(v, d) } }
        return .array(out)
    case "at": let n = a.a.count, i0 = jsInt(f.n.isNaN ? 0 : f.n), i = i0 < 0 ? n + i0 : i0; return i >= 0 && i < n ? a.a[i] : .undefined
    case "lastIndexOf": return .num(Double(a.a.lastIndex { jsStrictEq($0, f) } ?? -1))
    case "findLast": return a.a.enumerated().reversed().first { f.call($1, .num(Double($0))).truthy }?.element ?? .undefined
    case "findLastIndex": return .num(Double(a.a.enumerated().reversed().first { f.call($1, .num(Double($0))).truthy }?.offset ?? -1))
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
        let n = u.count, a0 = jsInt(args.first?.n ?? 0), b0 = args.count > 1 ? jsInt(args[1].n) : n
        let lo = a0 < 0 ? max(0, n + a0) : min(n, a0), hi = b0 < 0 ? max(0, n + b0) : min(n, b0)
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
func jsLess(_ a: JS, _ b: JS) -> Bool { if case .str(let x) = a, case .str(let y) = b { return x < y }; return a.n < b.n }
// a || b, a && b, a ?? b keep the value, as in JS
@inline(__always) func jsOr(_ a: JS, _ b: @autoclosure () -> JS) -> JS { a.truthy ? a : b() }
@inline(__always) func jsAnd(_ a: JS, _ b: @autoclosure () -> JS) -> JS { a.truthy ? b() : a }
@inline(__always) func jsNullish(_ a: JS, _ b: @autoclosure () -> JS) -> JS { a.isNullish ? b() : a }
@inline(__always) func jsOrN(_ a: Double, _ b: @autoclosure () -> Double) -> Double { jsTruthy(a) ? a : b() }
@inline(__always) func jsAndN(_ a: Double, _ b: @autoclosure () -> Double) -> Double { jsTruthy(a) ? b() : a }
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
    return String(format: "%.\(max(0, min(100, jsInt(d))))f", v == 0 ? 0 : v)   // (-0).toFixed(1) is "0.0"; (-0.001).toFixed(1) is "-0.0"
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
    case (.arr, "Array"), (.nums, "Array"), (.obj, "Object"), (.arr, "Object"), (.map, "Object"): return true
    case (.map(let m), "Map"), (.map(let m), "WeakMap"): return !m.isSet
    case (.map(let m), "Set"), (.map(let m), "WeakSet"): return m.isSet
    case (.nums(let a), _): return c == "Float32Array" && a.kind == .f32 || c == "Float64Array" && a.kind == .f64 || c == "Int32Array" && a.kind == .i32 ||
        c == "Uint8Array" && a.kind == .u8 || c == "Uint16Array" && a.kind == .u16 || c == "Int16Array" && a.kind == .i16 || c == "Uint32Array" && a.kind == .u32
    case (.obj(let o), "RegExp"): return o.re != nil
    case (.obj(let o), "Promise"): return o.promise != nil
    case (.obj(let o), "Function"): return o.call != nil
    case (.obj(let o), "Error"): return o.has("message") && o.has("name")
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
func jsHostMissing(_ o: JSObject, _ m: String) {
    let k = (o.cls ?? "host") + "." + m
    if jsHostMissingSeen[k] == nil { print("host: no \(k)") }
    jsHostMissingSeen[k, default: 0] += 1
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
// a throw nothing in its function catches: reported (once per message), and the function returns
var jsThrowOutSeen: [String: Int] = [:]
func jsThrowOut(_ v: JS) {
    let t = jsErrorText(v)
    if jsThrowOutSeen[t] == nil { print("js2swift: uncaught throw: \(t)") }
    jsThrowOutSeen[t, default: 0] += 1
}

// a number used as an array index: a whole number from 0 up, else nil (NaN, infinite, negative and fractions are not indexes)
@inline(__always) func jsIndex(_ d: Double) -> Int? { d >= 0 && d < 9e15 && d == d.rounded(.down) ? Int(d) : nil }
// a JS number where Swift needs an Int (counts, positions): NaN is 0, infinities and huge values are clamped
@inline(__always) func jsInt(_ d: Double) -> Int { d.isNaN ? 0 : d >= 9e15 ? 9_000_000_000_000_000 : d <= -9e15 ? -9_000_000_000_000_000 : Int(d) }
@inline(__always) func jsCount(_ d: Double) -> Int { max(0, jsInt(d)) }
// where a lenient miss happened: the first translated function on the stack (harness runs only; looked up 20 times at most)
var jsCallerLookups = 0
func jsCallerName() -> String {
    guard jsCallerLookups < 20 else { return "" }
    jsCallerLookups += 1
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
