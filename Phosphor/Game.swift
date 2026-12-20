import Foundation
import simd

// Play mode, ported from the web creator (creator.html): enterPlayStage, mainTick, playerCollide,
// playerVsSpheres, colliderBounds, the touch triggers, and the block interpreter (evalExpr, advanceJob).
// The numbers are the web's, so a project feels the same here.

struct Bounds { var shape: String; var isTrigger: Bool; var center: SIMD3<Float>; var half: SIMD3<Float>; var r: Float }

enum Value: CustomStringConvertible {
    case n(Double), s(String)
    var number: Double { switch self { case .n(let d): return d; case .s(let s): return Double(s) ?? 0 } }
    var description: String {
        switch self {
        case .s(let s): return s
        case .n(let d): return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
        }
    }
    var isString: Bool { if case .s = self { return true }; return false }
}

final class Game {
    let project: Project
    private(set) var stageIdx = 0
    var stage: Stage { project.stages[stageIdx] }

    // the player: a box 0.64 wide and 1.7 tall, eyes at 1.55
    var pos: SIMD3<Float> = [0, 1, 0], vel: SIMD3<Float> = .zero
    var onGround = false
    var yaw: Float = .pi, pitch: Float = -0.05
    let half: Float = 0.32, height: Float = 1.7, eye: Float = 1.55

    // input, set by the view each frame: move (x right, y forward), look rate, look drag in points, jump
    var move: SIMD2<Float> = .zero, lookRate: SIMD2<Float> = .zero, lookDrag: SIMD2<Float> = .zero, jump = false

    var vars: [String: Value] = [:]
    var toast: ((String) -> Void)?
    var stageChanged: (() -> Void)?
    var over: (() -> Void)?

    private var solids: [Obj] = [], touchables: [Obj] = [], touching = Set<Int>()
    private struct Walk { let obj: Obj?; let from: SIMD3<Float>; let to: SIMD3<Float>; let dur: Float; var elapsed: Float }
    private struct Job { let blocks: [Block]; var idx = 0; var walk: Walk? }
    private var jobs: [Job] = []
    private var pendingStage: Int?
    private var stages: [Stage]

    init(project: Project) {
        self.project = project; stages = project.stages
        enter(0)
    }

    var objects: [Obj] { stages[stageIdx].objects }

    func enter(_ i: Int) {
        stageIdx = i
        solids = []; touchables = []; touching = []; jobs = []; pendingStage = nil
        for o in objects {
            let cb = bounds(o)
            if o.cutout { if !o.onTouch.isEmpty { touchables.append(o) }; continue }   // cutouts are the hole
            if o.shape == "water" { continue }                                          // water never blocks
            let phys = o.infinite && o.physics == "dynamic" ? "solid" : o.physics
            let blocks = cb != nil && !cb!.isTrigger && phys != "none"
            if blocks { solids.append(o) }
            if !o.onTouch.isEmpty { touchables.append(o) }
        }
        pos = stage.spawn; vel = .zero; yaw = .pi; pitch = -0.05
        if !stage.startup.isEmpty { start(stage.startup) }
        stageChanged?()
    }

    // colliderBounds: the collider is an axis-aligned box (or a sphere) from the shape, scale and collider settings
    func bounds(_ o: Obj) -> Bounds? {
        let c = o.collider
        if c.shape == "none" { return nil }
        if o.infinite {
            let hy = max(o.dims.y * o.scale.y / 2 * c.size.y, 1e-3)
            return Bounds(shape: "box", isTrigger: c.isTrigger, center: [o.pos.x, o.pos.y + c.center.y * o.scale.y, o.pos.z], half: [1e9, hy, 1e9], r: 0)
        }
        let half = simd_max(o.dims * o.scale / 2 * c.size, SIMD3(repeating: 1e-3))
        let center = o.pos + c.center * o.scale
        var shape = c.shape == "mesh" ? "box" : c.shape    // mesh colliders play as their box for now
        if c.shape == "auto" { shape = o.shape == "sphere" ? "sphere" : "box" }
        return Bounds(shape: shape, isTrigger: c.isTrigger, center: center, half: half, r: max(half.x, half.y, half.z))
    }

    // ---- one frame
    func tick(_ dtIn: Float) {
        let dt = min(dtIn, 0.1)
        var i = 0
        while i < jobs.count {
            let alive = advance(&jobs[i], dt)
            if !alive { jobs.remove(at: i) } else { i += 1 }
        }
        if let s = pendingStage { pendingStage = nil; enter(s); return }

        yaw -= lookDrag.x * 0.006 + lookRate.x * 2.8 * dt
        pitch = min(1.5, max(-1.5, pitch - lookDrag.y * 0.006 - lookRate.y * 1.9 * dt))
        lookDrag = .zero

        let f = move.y, s = move.x
        let sy = sin(yaw), cy = cos(yaw)
        let wx = f * -sy + s * cy, wz = f * -cy + s * -sy
        let len = hypot(wx, wz)
        if len > 0.001 {
            let k = min(1, (onGround ? 40 : 14) * dt), sp = 6.2 * min(1, len)
            vel.x += ((wx / len) * sp - vel.x) * k
            vel.z += ((wz / len) * sp - vel.z) * k
        } else if onGround {
            let spd = hypot(vel.x, vel.z)
            if spd > 0.01 { let ns = max(0, spd - 26 * dt); vel.x *= ns / spd; vel.z *= ns / spd } else { vel.x = 0; vel.z = 0 }
        }
        if jump && onGround { vel.y = 8.6; onGround = false }
        vel.y -= 22 * dt
        onGround = false
        collide(0, vel.x * dt); collide(2, vel.z * dt); collide(1, vel.y * dt)
        vsSpheres()

        let waters = objects.filter { $0.shape == "water" }
        if !waters.isEmpty {
            let wy = waters.map { $0.pos.y + $0.dims.y * $0.scale.y / 2 }.max()!
            if pos.y <= wy - 0.02 { pos = stage.spawn; vel = .zero }
        } else if pos.y < -25 { pos = stage.spawn; vel = .zero }

        for o in touchables {
            guard let cb = bounds(o) else { continue }
            let hit: Bool
            if cb.shape == "sphere" {
                let py = max(pos.y, min(cb.center.y, pos.y + height))
                hit = simd_length(SIMD3(pos.x, py, pos.z) - cb.center) < cb.r + half + 0.12
            } else {
                let dd = cb.half + 0.18, c = cb.center
                hit = pos.x + half > c.x - dd.x && pos.x - half < c.x + dd.x &&
                      pos.y + height > c.y - dd.y && pos.y < c.y + dd.y &&
                      pos.z + half > c.z - dd.z && pos.z - half < c.z + dd.z
            }
            if hit && !touching.contains(o.id) { touching.insert(o.id); start(o.onTouch) }
            if !hit { touching.remove(o.id) }
        }
    }

    var eyePos: SIMD3<Float> { [pos.x, pos.y + eye, pos.z] }
    var lookTarget: SIMD3<Float> { let e = eyePos; return [e.x - sin(yaw) * cos(pitch), e.y + sin(pitch), e.z - cos(yaw) * cos(pitch)] }

    private func holeAt(_ o: Obj, _ x: Float, _ z: Float) -> Bool {
        o.holes.contains { x >= $0.c.x - $0.h.x && x <= $0.c.x + $0.h.x && z >= $0.c.y - $0.h.y && z <= $0.c.y + $0.h.y }
    }
    private func cutShaft(_ cb: Bounds, _ x: Float, _ z: Float) -> Bool {
        for co in objects where co.cutout {
            let inf = co.infinite; co.infinite = false
            let cc = bounds(co); co.infinite = inf
            guard let c = cc, c.shape == "box" else { continue }
            if x < c.center.x - c.half.x || x > c.center.x + c.half.x { continue }
            if z < c.center.z - c.half.z || z > c.center.z + c.half.z { continue }
            if abs(cb.center.y - c.center.y) > cb.half.y + c.half.y { continue }
            if cb.half.x < 1e8 && (abs(cb.center.x - c.center.x) > cb.half.x + c.half.x || abs(cb.center.z - c.center.z) > cb.half.z + c.half.z) { continue }
            return true
        }
        return false
    }

    private func collide(_ axis: Int, _ amount: Float) {
        pos[axis] += amount
        for o in solids {
            guard let cb = bounds(o), cb.shape == "box" else { continue }
            if cb.half.x > 1e8 && axis != 1 { continue }
            if holeAt(o, pos.x, pos.z) || cutShaft(cb, pos.x, pos.z) { continue }
            let bmin = cb.center - cb.half, bmax = cb.center + cb.half
            let pmin: SIMD3<Float> = [pos.x - half, pos.y, pos.z - half], pmax: SIMD3<Float> = [pos.x + half, pos.y + height, pos.z + half]
            let o3 = simd_min(pmax, bmax) - simd_max(pmin, bmin)
            if o3.x <= 0 || o3.y <= 0 || o3.z <= 0 { continue }
            if axis == 1 {
                if amount <= 0 { pos.y = bmax.y; vel.y = 0; onGround = true }
                else { pos.y = bmin.y - height; vel.y = min(vel.y, 0) }
            } else {
                let c = cb.center[axis], h = cb.half[axis]
                pos[axis] = pos[axis] > c ? c + h + half : c - h - half
                vel[axis] = 0
            }
        }
    }

    private func vsSpheres() {
        for o in solids {
            guard let cb = bounds(o), cb.shape == "sphere" else { continue }
            let py = max(pos.y, min(cb.center.y, pos.y + height))
            var d = SIMD3(pos.x, py, pos.z) - cb.center
            var dist = simd_length(d)
            let minD = cb.r + half
            if dist >= minD { continue }
            if dist < 1e-6 { d = [0, 1, 0]; dist = 1e-6 }
            let n = d / dist, push = minD - dist
            pos += n * push
            if n.y > 0.4 && vel.y <= 0 { vel.y = 0; onGround = true }            // standing on top
            let vn = simd_dot(vel, n); if vn < 0 { vel -= n * vn }               // slide along it
        }
    }

    // ---- logic blocks
    func start(_ name: String) { if let b = project.functions[name] { jobs.append(Job(blocks: b)) } }
    private func obj(_ n: String) -> Obj? { objects.first { $0.name == n } }

    private func advance(_ job: inout Job, _ dt: Float) -> Bool {
        if var w = job.walk {
            w.elapsed += dt
            let t = w.dur > 0 ? min(1, w.elapsed / w.dur) : 1
            if let o = w.obj { o.pos = w.from + (w.to - w.from) * t }
            job.walk = t >= 1 ? nil : w
            if t >= 1 { job.idx += 1 }
            return true
        }
        var steps = 0
        while job.idx < job.blocks.count {
            steps += 1; if steps > 400 { return true }
            let b = job.blocks[job.idx]
            switch b.t {
            case "walk":
                let o = obj(b.s("obj"))
                job.walk = Walk(obj: o, from: o?.pos ?? .zero, to: [numOf(b.f["x"]), numOf(b.f["y"]), numOf(b.f["z"])],
                                dur: max(0.01, numOf(b.f["sec"]) == 0 ? 1 : numOf(b.f["sec"])), elapsed: 0)
                return true
            case "loop": job.idx = 0; return true
            case "stage":
                if let i = project.stages.firstIndex(where: { $0.name == b.s("stage") }) { pendingStage = i }
                return false
            case "stop": over?(); return false
            default: instant(b)
            }
            job.idx += 1
        }
        return false
    }

    private func instant(_ b: Block) {
        switch b.t {
        case "mobj": if let o = obj(b.s("obj")) { o.pos = [numOf(b.f["x"]), numOf(b.f["y"]), numOf(b.f["z"])] }
        case "mply": pos = [numOf(b.f["x"]), numOf(b.f["y"]), numOf(b.f["z"])]; vel = .zero
        case "text": toast?(textOf(b.s("msg")))
        case "set": let n = b.s("name"); if !n.isEmpty { vars[n] = eval(b.s("value")) }
        case "add":
            let n = b.s("name"); if n.isEmpty { break }
            let cur = vars[n] ?? .n(0), v = eval(b.s("value"))
            vars[n] = cur.isString || v.isString ? .s(cur.description + v.description) : .n(cur.number + v.number)
        default: break                     // "ui" (screen elements) comes with the HUD
        }
    }

    private func numOf(_ v: Any?) -> Float {
        if let n = v as? NSNumber { return n.floatValue }
        return Float(eval((v as? String) ?? "").number)
    }

    func textOf(_ m: String) -> String {
        let t = m.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("$"), t.count > 1, !t.contains(" ") { return eval(t).description }
        var out = "", i = m.startIndex
        while i < m.endIndex {
            if m[i] == "$", let j = m.index(i, offsetBy: 1, limitedBy: m.endIndex), j < m.endIndex, m[j].isLetter || m[j] == "_" {
                var k = j; while k < m.endIndex, m[k].isLetter || m[k].isNumber || m[k] == "_" { k = m.index(after: k) }
                out += vars[String(m[j..<k])]?.description ?? ""; i = k
            } else { out.append(m[i]); i = m.index(after: i) }
        }
        return out
    }

    // evalExpr: numbers, 'strings', $variables, + - * / and brackets; + with a string joins
    func eval(_ src: String) -> Value {
        let s = Array(src.trimmingCharacters(in: .whitespaces)); if s.isEmpty { return .n(0) }
        var i = 0
        func skip() { while i < s.count && s[i] == " " { i += 1 } }
        func peek() -> Character? { i < s.count ? s[i] : nil }
        func factor() -> Value {
            skip()
            guard let ch = peek() else { return .n(0) }
            if ch == "(" { i += 1; let v = expr(); skip(); if peek() == ")" { i += 1 }; return v }
            if ch == "-" { i += 1; return .n(-factor().number) }
            if ch == "'" || ch == "\"" { i += 1; var o = ""; while i < s.count && s[i] != ch { o.append(s[i]); i += 1 }; i += 1; return .s(o) }
            if ch == "$" { i += 1; var n = ""; while i < s.count && (s[i].isLetter || s[i].isNumber || s[i] == "_") { n.append(s[i]); i += 1 }; return vars[n] ?? .n(0) }
            var n = ""; while i < s.count && (s[i].isNumber || s[i] == ".") { n.append(s[i]); i += 1 }
            if !n.isEmpty { return .n(Double(n) ?? 0) }
            var w = ""; while i < s.count && !"+-*/() ".contains(s[i]) { w.append(s[i]); i += 1 }
            if w.isEmpty { i += 1 }        // never stall on a stray character
            return .s(w)
        }
        func term() -> Value {
            var v = factor()
            while true { skip(); guard let op = peek(), op == "*" || op == "/" else { return v }; i += 1; let r = factor()
                v = op == "*" ? .n(v.number * r.number) : .n(r.number != 0 ? v.number / r.number : 0) }
        }
        func expr() -> Value {
            var v = term()
            while true { skip(); guard let op = peek(), op == "+" || op == "-" else { return v }; i += 1; let r = term()
                v = op == "+" ? (v.isString || r.isString ? .s(v.description + r.description) : .n(v.number + r.number)) : .n(v.number - r.number) }
        }
        return expr()
    }
}
