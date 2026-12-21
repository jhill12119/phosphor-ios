import Foundation

// JavaScript promises and async functions, run as JS runs them, on one thread (the main one).
//
// The microtask queue (jsMicro): promise reactions and queueMicrotask callbacks. It is drained, in order, after each
// script of the page and after each callback the host makes (a timer, an animation frame, an event: jsReportPending).
// An async function's body is a Swift task on JSActor, whose executor runs the task's pieces as microtasks: the body
// starts at once and runs until its first await (as in JS), and an await resumes as a microtask once its promise
// settles. `await e` is `try await jsAwait(e)`; on a rejected promise it throws (JSThrown), so the enclosing catch gets
// it, or the async function's own promise rejects. A rejection nobody handles is printed.

var jsMicro: [() -> Void] = []
private var jsMicroAt = 0, jsDraining = false
func jsQueueMicrotask(_ f: @escaping () -> Void) {
    if !Thread.isMainThread { DispatchQueue.main.async { jsQueueMicrotask(f); jsDrainMicrotasks() }; return }
    // the host drains after its callbacks; this catches work queued anywhere else (a fetch that completes)
    if jsMicro.count == jsMicroAt && !jsDraining { DispatchQueue.main.async { jsDrainMicrotasks() } }
    jsMicro.append(f)
}
func jsDrainMicrotasks() {
    if jsDraining || jsWorkerState() != nil { return }          // the queue is the main thread's (a worker queues to it)
    jsDraining = true
    while jsMicroAt < jsMicro.count {
        let f = jsMicro[jsMicroAt]; jsMicroAt += 1
        f()
        if let p = jsPending { jsPending = nil; jsUncaught(p) }       // a queueMicrotask callback threw
    }
    jsMicro.removeAll(keepingCapacity: true); jsMicroAt = 0
    jsDraining = false
}

// The executor of async bodies: a piece of a task is a microtask. jsAsync and jsAwait capture the piece they cause
// (the body's start, the resumption after an await) and run it in place.
final class JSExecutor: SerialExecutor, @unchecked Sendable {
    static let shared = JSExecutor()
    var capturing = false
    var captured: UnownedJob?
    // a continuation resumed on the main thread comes back through Swift's global executor (another thread) before
    // it reaches this one: the main thread waits for that hand-off, so the piece still runs in its microtask's place
    private let lock = NSLock(), handed = DispatchSemaphore(value: 0)
    private var waiting = false, handoff: UnownedJob?
    func enqueue(_ job: UnownedJob) {
        if Thread.isMainThread && capturing && captured == nil { captured = job; return }
        lock.lock()
        if waiting && handoff == nil { handoff = job; lock.unlock(); handed.signal(); return }
        lock.unlock()
        jsQueueMicrotask { job.runSynchronously(on: JSExecutor.shared.asUnownedSerialExecutor()) }
    }
    func asUnownedSerialExecutor() -> UnownedSerialExecutor { UnownedSerialExecutor(ordinary: self) }
    // run f; a task piece it causes (the body's start, an await's resumption) runs now, before f's caller goes on
    func runCaptured(resumes: Bool = false, _ f: () -> Void) {
        let c0 = capturing, j0 = captured
        capturing = true; captured = nil
        if resumes { lock.lock(); waiting = true; handoff = nil; lock.unlock() }
        f()
        var j = captured
        capturing = c0; captured = j0
        if resumes {
            if j == nil, handed.wait(timeout: .now() + 2) == .success { lock.lock(); j = handoff; handoff = nil; lock.unlock() }
            lock.lock(); waiting = false; let late = handoff; handoff = nil; lock.unlock()
            if let late { jsQueueMicrotask { late.runSynchronously(on: JSExecutor.shared.asUnownedSerialExecutor()) } }
        }
        j?.runSynchronously(on: asUnownedSerialExecutor())
    }
}
@globalActor actor JSActor {
    static let shared = JSActor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { JSExecutor.shared.asUnownedSerialExecutor() }
}

final class JSPromiseState {
    var settled = false, rejected = false, handled = false
    var value: JS = .undefined
    var reactions: [(JS, Bool) -> Void] = []
    func settle(_ v: JS, rejected r: Bool) {
        if settled { return }
        settled = true; rejected = r; value = v
        let rs = reactions; reactions = []
        for f in rs { jsQueueMicrotask { f(v, r) } }
        if r { DispatchQueue.main.async { [self] in if !handled { print("js2swift: unhandled rejection: \(jsErrorText(v))") } } }
    }
    // resolve(v): a promise passed to resolve is followed
    func resolve(_ v: JS) {
        if case .obj(let o) = v, let p = o.promise, p !== self { p.handled = true; p.whenSettled { self.settle($0, rejected: $1) }; return }
        settle(v, rejected: false)
    }
    func whenSettled(_ f: @escaping (JS, Bool) -> Void) {
        if settled { let v = value, r = rejected; jsQueueMicrotask { f(v, r) } } else { reactions.append(f) }
    }
}
func jsNewPromise() -> (JS, JSPromiseState) {
    let st = JSPromiseState(), o = JSObject()
    o.promise = st
    return (.obj(o), st)
}
func jsResolved(_ v: JS) -> JS { if case .obj(let o) = v, o.promise != nil { return v }; let (p, st) = jsNewPromise(); st.resolve(v); return p }

// an async function: its body starts now and runs to its first await; the caller gets its promise then
func jsAsync(_ body: @escaping @JSActor () async throws -> JS) -> JS {
    let (p, st) = jsNewPromise()
    JSExecutor.shared.runCaptured {
        Task { @JSActor in
            do { st.resolve(try await body()) } catch { st.settle(jsCaught(error), rejected: true) }
        }
    }
    return p
}
@JSActor func jsAwait(_ v: JS) async throws -> JS {
    let st: JSPromiseState
    if case .obj(let o) = v, let s = o.promise { st = s } else { st = JSPromiseState(); st.settle(v, rejected: false) }   // await 1: still a microtask later
    st.handled = true
    let (val, rej): (JS, Bool) = await withCheckedContinuation { c in
        st.whenSettled { a, b in JSExecutor.shared.runCaptured(resumes: true) { c.resume(returning: (a, b)) } }
    }
    if rej { throw JSThrown(val) }        // the await throws, as in JS: the enclosing catch, or the async function's promise, gets it
    return val
}

// p.then(f, g), p.catch(g), p.finally(f)
func jsPromiseMethod(_ o: JSObject, _ m: String, _ args: [JS]) -> JS? {
    guard let st = o.promise, m == "then" || m == "catch" || m == "finally" else { return nil }
    st.handled = true
    let onOk: JS = m == "then" ? (args.first ?? .undefined) : .undefined
    let onErr: JS = m == "then" ? (args.count > 1 ? args[1] : .undefined) : m == "catch" ? (args.first ?? .undefined) : .undefined
    let fin: JS = m == "finally" ? (args.first ?? .undefined) : .undefined
    let (p, next) = jsNewPromise()
    st.whenSettled { v, rej in
        if fin.asObj?.call != nil { _ = fin.call(); if let e = jsPending { jsPending = nil; next.settle(e, rejected: true) } else { next.settle(v, rejected: rej) }; return }
        let h = rej ? onErr : onOk
        if h.asObj?.call != nil { let r = h.call(v); if let e = jsPending { jsPending = nil; next.settle(e, rejected: true) } else { next.resolve(r) } } else { next.settle(v, rejected: rej) }
    }
    return p
}

// the Promise constructor and its statics, on jsGlobal
func jsPromiseConstructor() -> JS {
    let ctor = JS.fn { a in
        let (p, st) = jsNewPromise()
        let res = JS.fn { st.resolve($0.first ?? .undefined); return .undefined }
        let rej = JS.fn { st.settle($0.first ?? .undefined, rejected: true); return .undefined }
        (a.first ?? .undefined).call(res, rej)
        if let e = jsPending { jsPending = nil; st.settle(e, rejected: true) }     // the executor threw: the promise rejects
        return p
    }
    ctor["resolve"] = JS.fn { jsResolved($0.first ?? .undefined) }
    ctor["reject"] = JS.fn { let (p, st) = jsNewPromise(); st.settle($0.first ?? .undefined, rejected: true); return p }
    func combine(_ name: String) -> JS {
        JS.fn { a in
            let items = jsIter(a.first ?? .undefined), (p, st) = jsNewPromise()
            var out = [JS](repeating: .undefined, count: items.count), left = items.count
            if items.isEmpty { st.resolve(.array([])); return p }
            for (i, it) in items.enumerated() {
                guard case .obj(let o) = jsResolved(it), let s = o.promise else { continue }
                s.handled = true
                s.whenSettled { v, rej in
                    switch name {
                    case "race": st.settle(v, rejected: rej)
                    case "allSettled":
                        out[i] = .object([("status", .str(rej ? "rejected" : "fulfilled")), (rej ? "reason" : "value", v)])
                        left -= 1; if left == 0 { st.resolve(.array(out)) }
                    default:
                        if rej { st.settle(v, rejected: true); return }
                        out[i] = v; left -= 1; if left == 0 { st.resolve(.array(out)) }
                    }
                }
            }
            return p
        }
    }
    ctor["all"] = combine("all"); ctor["race"] = combine("race"); ctor["allSettled"] = combine("allSettled")
    return ctor
}
