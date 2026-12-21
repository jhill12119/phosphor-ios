// Run on Linux under the thread sanitizer, from Phosphor/JSPort:
//   swiftc -sanitize=thread -g -Onone -o /tmp/wst JS{Runtime,Std,Promise,RegExp,Host,PageHUD}.swift \
//     ../../tools/js2swift/conformance/linux-stubs.swift ../../tools/js2swift/conformance/workers-threads/main.swift && /tmp/wst
// It prints PASS, and the sanitizer prints nothing.
import Foundation
// Workers on threads under the thread sanitizer: 3 workers, 300 messages each, while the main thread keeps making
// objects with new property names, calling with this, and throwing. Each reply is checked against the same sum
// made on the main thread.
JSHost.viewport = (w: 800, h: 600, scale: 1)
// as the run harness: a virtual clock (timers wait for JSHost.advance), so replies must not wait on a timer
jsClock = 0
JSHost.install()
func work(_ k: Double, _ tag: String) -> (JS, Double) {
    let o = JSObject()
    var sum = 0.0
    for i in 0..<40 { let name = "\(tag)\(Int(k) % 50)_\(i)"; o[name] = .num(Double(i) * k); sum += o[name].n }
    let nums = JSNums(count: 64, kind: .f32); for i in 0..<64 { nums[Double(i)] = Double(i) + k }
    let arr = JS.array([.num(k), .str("x\(k)"), JS.object([("deep", JS.object([("v", .num(sum))]))])])
    return (JS.object([("sum", .num(sum)), ("nums", .nums(nums)), ("arr", arr), ("o", .obj(o))]), sum)
}
let thisFn = jsUsesThis(JS.fn { _ in let t = jsTakeThis(); return t["v"] })
let src = jsFnT { a in
    let post = a[0], scale = a[1].n
    return jsFnT { e in
        let q = e[0]["data"], k = q["k"].n
        if Int(k) % 97 == 13 { throw JSThrown(JS.object([("name", "Error"), ("message", .str("boom \(Int(k))"))])) }
        let (r, _) = work(k * scale, "w")
        let holder = JS.object([("v", .num(k)), ("f", thisFn)])
        let back = holder.method("f")
        r["k"] = .num(k); r["back"] = back
        _ = post.call(r)
        return .undefined
    }
}
let tok = jsGlobal["__workerSource"].call(src, JS.array([.num(1)])).s
var got = 0, bad = 0, errs = 0
var ws: [JS] = []
for _ in 0..<3 {
    let w = jsGlobal["Worker"].call(.str("blob:" + tok))
    w["onmessage"] = JS.fn { a in
        let d = a[0]["data"], k = d["k"].n
        let (_, want) = work(k, "w")
        if d["sum"].n != want || d["back"].n != k || d["arr"][2.0]["deep"]["v"].n != want || d["nums"][3.0].n != 3 + k { bad += 1 }
        got += 1; return .undefined
    }
    w["onerror"] = JS.fn { a in if a[0]["message"].s.hasPrefix("boom") { errs += 1 }; return .undefined }
    ws.append(w)
}
for k in 0..<900 { _ = ws[k % 3].method("postMessage", JS.object([("k", .num(Double(k)))])) }
// the main thread meanwhile: new names, this, held exceptions
var mainSum = 0.0
let t0 = Date()
while (JSHost.inFlight > 0 || got + errs < 900) && Date().timeIntervalSince(t0) < 120 {
    for i in 0..<200 { let (_, s) = work(Double(i), "m\(i % 7)"); mainSum += s }
    let h = JS.object([("v", .num(5)), ("f", thisFn)]); if h.method("f").n != 5 { bad += 1 }
    jsTypeError("main test"); if jsPending == nil { bad += 1 }; jsPending = nil
    RunLoop.main.run(until: Date().addingTimeInterval(0.002)); jsDrainMicrotasks()
}
let wantErrs = (0..<900).filter { $0 % 97 == 13 }.count
print("replies \(got) (want \(900 - wantErrs)), errors \(errs) (want \(wantErrs)), wrong \(bad), jobs \(JSHost.workerJobs), main ms \(Int(JSHost.workerMainMs)) of \(Int(JSHost.workerMs)), threads \(JSHost.workerThreads)")
print(got == 900 - wantErrs && errs == wantErrs && bad == 0 ? "PASS" : "FAIL")
