import Foundation

// JavaScript regular expressions on NSRegularExpression (ICU). A RegExp is a JSObject with `re` set and the
// properties source, flags, global and lastIndex. Indices are UTF-16 offsets, as in JS.

private var jsRegexCache: [String: NSRegularExpression] = [:]

// JS pattern syntax ICU reads differently: [^] (any character), and [ or & inside a class (ICU nests sets there)
func jsICUPattern(_ p: String) -> String {
    var out = "", inClass = false, esc = false
    let c = Array(p)
    var i = 0
    while i < c.count {
        let ch = c[i]
        if esc { out.append(ch); esc = false; i += 1; continue }
        if ch == "\\" { out.append(ch); esc = true; i += 1; continue }
        if !inClass, ch == "[", i + 2 < c.count, c[i + 1] == "^", c[i + 2] == "]" { out += "[\\s\\S]"; i += 3; continue }
        if !inClass, ch == "[" { inClass = true; out.append(ch); if i + 1 < c.count, c[i + 1] == "^" { out.append("^"); i += 1 }; if i + 1 < c.count, c[i + 1] == "]" { out += "\\]"; i += 1 }; i += 1; continue }
        if inClass, ch == "]" { inClass = false; out.append(ch); i += 1; continue }
        if inClass, ch == "[" || ch == "&" { out += "\\" + String(ch); i += 1; continue }
        out.append(ch); i += 1
    }
    return out
}

func jsRegExp(_ source: String, _ flags: String) -> JS {
    let key = flags + "/" + source
    var re = jsTablesLock.run { jsRegexCache[key] }
    if re == nil {
        var o: NSRegularExpression.Options = []
        if flags.contains("i") { o.insert(.caseInsensitive) }
        if flags.contains("m") { o.insert(.anchorsMatchLines) }
        if flags.contains("s") { o.insert(.dotMatchesLineSeparators) }
        do { re = try NSRegularExpression(pattern: jsICUPattern(source), options: o) }
        catch { fatalError("js2swift: regular expression /\(source)/ does not compile: \(error)") }
        jsTablesLock.run { jsRegexCache[key] = re }
    }
    let obj = JSObject([("source", .str(source)), ("flags", .str(flags)), ("global", .bool(flags.contains("g"))), ("lastIndex", .num(0))])
    obj.re = re
    return .obj(obj)
}

private func groups(_ m: NSTextCheckingResult, _ ns: NSString) -> [JS] {
    (0..<m.numberOfRanges).map { i in let r = m.range(at: i); return r.location == NSNotFound ? .undefined : .str(ns.substring(with: r)) }
}
private func isGlobal(_ o: JSObject) -> Bool { o["global"].truthy }

// re.test(s), re.exec(s); a global or sticky RegExp starts at lastIndex and moves it, as in JS
func jsRegExpMethod(_ o: JSObject, _ m: String, _ args: [JS]) -> JS? {
    guard let re = o.re, m == "test" || m == "exec" else { return nil }
    let s = (args.first ?? .undefined).s, ns = s as NSString
    let g = isGlobal(o) || o["flags"].s.contains("y")
    let start = g ? jsInt(o["lastIndex"].n) : 0
    guard start <= ns.length, let r = re.firstMatch(in: s, range: NSRange(location: start, length: ns.length - start)) else {
        if g { o["lastIndex"] = .num(0) }
        return m == "test" ? .bool(false) : .null
    }
    if g { o["lastIndex"] = .num(Double(r.range.location + r.range.length)) }
    return m == "test" ? .bool(true) : .array(groups(r, ns))
}

// "$1 $& $$" in a replacement string
private func expand(_ t: String, _ m: NSTextCheckingResult, _ ns: NSString) -> String {
    if !t.contains("$") { return t }
    var out = "", c = Array(t), i = 0
    while i < c.count {
        if c[i] == "$", i + 1 < c.count {
            let n = c[i + 1]
            if n == "$" { out.append("$"); i += 2; continue }
            if n == "&" { out += ns.substring(with: m.range); i += 2; continue }
            if let d = n.wholeNumberValue {
                var k = d, len = 2
                if i + 2 < c.count, let d2 = c[i + 2].wholeNumberValue, k * 10 + d2 < m.numberOfRanges { k = k * 10 + d2; len = 3 }
                if k > 0, k < m.numberOfRanges { let r = m.range(at: k); if r.location != NSNotFound { out += ns.substring(with: r) }; i += len; continue }
            }
        }
        out.append(c[i]); i += 1
    }
    return out
}

func jsStringRegexMethod(_ s: String, _ m: String, _ args: [JS]) -> JS? {
    let a0 = args.first ?? .undefined, ns = s as NSString
    let reObj = a0.asObj.flatMap { $0.re != nil ? $0 : nil }
    switch m {
    case "replace", "replaceAll":
        let repl = args.count > 1 ? args[1] : .undefined
        let isFn = repl.asObj?.call != nil
        var matches: [NSTextCheckingResult]
        if let o = reObj {
            matches = isGlobal(o) ? o.re!.matches(in: s, range: NSRange(location: 0, length: ns.length)) : (o.re!.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)).map { [$0] } ?? [])
        } else {
            let pat = NSRegularExpression.escapedPattern(for: a0.s)
            let re = try! NSRegularExpression(pattern: pat)
            matches = m == "replaceAll" ? re.matches(in: s, range: NSRange(location: 0, length: ns.length)) : (re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)).map { [$0] } ?? [])
        }
        if matches.isEmpty { return .str(s) }
        var out = "", last = 0
        for r in matches {
            out += ns.substring(with: NSRange(location: last, length: r.range.location - last))
            if isFn { out += repl.callArgs(groups(r, ns) + [.num(Double(r.range.location)), .str(s)]).s }
            else { out += reObj != nil ? expand(repl.s, r, ns) : repl.s.replacingOccurrences(of: "$&", with: ns.substring(with: r.range)) }
            last = r.range.location + r.range.length
        }
        out += ns.substring(from: last)
        return .str(out)
    case "match":
        guard let o = reObj else { return jsStringRegexMethod(s, m, [jsRegExp(NSRegularExpression.escapedPattern(for: a0.s), "")]) }
        if isGlobal(o) {
            let all = o.re!.matches(in: s, range: NSRange(location: 0, length: ns.length))
            return all.isEmpty ? .null : .array(all.map { .str(ns.substring(with: $0.range)) })
        }
        return o.re!.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)).map { .array(groups($0, ns)) } ?? .null
    case "matchAll":
        guard let o = reObj else { return nil }
        return .array(o.re!.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { .array(groups($0, ns)) })
    case "search":
        guard let o = reObj else { return .num(Double(ns.range(of: a0.s).location == NSNotFound ? -1 : ns.range(of: a0.s).location)) }
        return .num(Double(o.re!.firstMatch(in: s, range: NSRange(location: 0, length: ns.length))?.range.location ?? -1))
    case "split":
        guard let o = reObj else { return nil }
        var out: [JS] = [], last = 0
        for r in o.re!.matches(in: s, range: NSRange(location: 0, length: ns.length)) where r.range.length > 0 || r.range.location > last {
            out.append(.str(ns.substring(with: NSRange(location: last, length: r.range.location - last))))
            for g in 1..<max(1, r.numberOfRanges) { let gr = r.range(at: g); out.append(gr.location == NSNotFound ? .undefined : .str(ns.substring(with: gr))) }
            last = r.range.location + r.range.length
        }
        out.append(.str(ns.substring(from: last)))
        return .array(out)
    default: return nil
    }
}
