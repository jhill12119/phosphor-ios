// Phos Swift runtime: what PhosOut.swift (made by tools/phos, --target swift) needs. The same math, vectors, noise
// and threads as runtime/phos-rt.js on the web; the noise gives the same numbers bit for bit (test/swift-check.sh
// compares them, and a map's pixels, with the web runtime's).
import Foundation

// ---- numbers and vectors: each function on a Double and, per component, on SIMD2/3/4<Double> (as GLSL does)
typealias PhosV2 = SIMD2<Double>
typealias PhosV3 = SIMD3<Double>
typealias PhosV4 = SIMD4<Double>

@inline(__always) func ph_each<V: SIMD>(_ v: V, _ f: (Double) -> Double) -> V where V.Scalar == Double { var o = v; for i in o.indices { o[i] = f(v[i]) }; return o }
@inline(__always) func ph_each2<V: SIMD>(_ a: V, _ b: V, _ f: (Double, Double) -> Double) -> V where V.Scalar == Double { var o = a; for i in o.indices { o[i] = f(a[i], b[i]) }; return o }

func ph_sin(_ x: Double) -> Double { sin(x) }
func ph_cos(_ x: Double) -> Double { cos(x) }
func ph_tan(_ x: Double) -> Double { tan(x) }
func ph_asin(_ x: Double) -> Double { asin(x) }
func ph_acos(_ x: Double) -> Double { acos(x) }
func ph_atan(_ x: Double) -> Double { atan(x) }
func ph_sqrt(_ x: Double) -> Double { x.squareRoot() }
func ph_exp(_ x: Double) -> Double { exp(x) }
func ph_log(_ x: Double) -> Double { log(x) }
func ph_abs(_ x: Double) -> Double { abs(x) }
func ph_floor(_ x: Double) -> Double { x.rounded(.down) }
func ph_ceil(_ x: Double) -> Double { x.rounded(.up) }
// JS Math.round: halves go up (-2.5 -> -2)
func ph_round(_ x: Double) -> Double { (x + 0.5).rounded(.down) }
func ph_sign(_ x: Double) -> Double { x > 0 ? 1 : x < 0 ? -1 : x }
func ph_fract(_ x: Double) -> Double { x - x.rounded(.down) }
func ph_pow(_ x: Double, _ y: Double) -> Double { pow(x, y) }
func ph_mod(_ a: Double, _ b: Double) -> Double { a - b * (a / b).rounded(.down) }
func ph_min(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : Swift.min(a, b) }
func ph_max(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : Swift.max(a, b) }
func ph_clamp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { ph_min(ph_max(x, lo), hi) }
func ph_mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
func ph_step(_ e: Double, _ x: Double) -> Double { x < e ? 0 : 1 }
func ph_smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double { let t = ph_clamp((x - e0) / (e1 - e0), 0, 1); return t * t * (3 - 2 * t) }

func ph_sin<V: SIMD>(_ v: V) -> V where V.Scalar == Double { ph_each(v, sin) }
func ph_cos<V: SIMD>(_ v: V) -> V where V.Scalar == Double { ph_each(v, cos) }
func ph_sqrt<V: SIMD>(_ v: V) -> V where V.Scalar == Double { ph_each(v) { $0.squareRoot() } }
func ph_abs<V: SIMD>(_ v: V) -> V where V.Scalar == Double { ph_each(v) { abs($0) } }
func ph_floor<V: SIMD>(_ v: V) -> V where V.Scalar == Double { ph_each(v) { $0.rounded(.down) } }
func ph_fract<V: SIMD>(_ v: V) -> V where V.Scalar == Double { ph_each(v, ph_fract) }
func ph_round<V: SIMD>(_ v: V) -> V where V.Scalar == Double { ph_each(v, ph_round) }
func ph_min<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar == Double { ph_each2(a, b, ph_min) }
func ph_max<V: SIMD>(_ a: V, _ b: V) -> V where V.Scalar == Double { ph_each2(a, b, ph_max) }
func ph_clamp<V: SIMD>(_ x: V, _ lo: Double, _ hi: Double) -> V where V.Scalar == Double { ph_each(x) { ph_clamp($0, lo, hi) } }
func ph_mix<V: SIMD>(_ a: V, _ b: V, _ t: Double) -> V where V.Scalar == Double { a + (b - a) * t }
func ph_mix<V: SIMD>(_ a: V, _ b: V, _ t: V) -> V where V.Scalar == Double { a + (b - a) * t }

func ph_dot<V: SIMD>(_ a: V, _ b: V) -> Double where V.Scalar == Double { (a * b).sum() }
func ph_length<V: SIMD>(_ a: V) -> Double where V.Scalar == Double { ph_dot(a, a).squareRoot() }
func ph_distance<V: SIMD>(_ a: V, _ b: V) -> Double where V.Scalar == Double { ph_length(a - b) }
func ph_normalize<V: SIMD>(_ a: V) -> V where V.Scalar == Double { let l = ph_length(a); return l == 0 ? a : a / l }
func ph_cross(_ a: PhosV3, _ b: PhosV3) -> PhosV3 { PhosV3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x) }
func ph_vec2(_ a: Double, _ b: Double) -> PhosV2 { PhosV2(a, b) }
func ph_vec3(_ a: Double, _ b: Double, _ c: Double) -> PhosV3 { PhosV3(a, b, c) }
func ph_vec3(_ a: PhosV2, _ c: Double) -> PhosV3 { PhosV3(a.x, a.y, c) }
func ph_vec4(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> PhosV4 { PhosV4(a, b, c, d) }
func ph_vec4(_ a: PhosV3, _ d: Double) -> PhosV4 { PhosV4(a.x, a.y, a.z, d) }

// ---- noise: the web runtime's integer hash (Math.imul on 32 bits), smoothed between cells
@inline(__always) private func u32(_ x: Double) -> UInt32 { UInt32(bitPattern: Int32(truncatingIfNeeded: Int(x.isFinite ? x : 0))) }
func ph_hash(_ ix: Double, _ iz: Double, _ s: Double) -> Double {
    var h = u32(ix) &* 374761393 &+ u32(iz) &* 668265263 &+ u32(s) &* 1440662683
    h = (h ^ (h >> 13)) &* 1274126177
    return Double(h ^ (h >> 16)) / 4294967296
}
func ph_noise(_ x: Double, _ z: Double, _ s: Double) -> Double {
    let ix = x.rounded(.down), iz = z.rounded(.down), fx = x - ix, fz = z - iz
    let ux = fx * fx * (3 - 2 * fx), uz = fz * fz * (3 - 2 * fz)
    let a = ph_hash(ix, iz, s), b = ph_hash(ix + 1, iz, s), c = ph_hash(ix, iz + 1, s), d = ph_hash(ix + 1, iz + 1, s)
    return a + (b - a) * ux + (c - a) * uz + (a - b - c + d) * ux * uz
}
func ph_fbm(_ x0: Double, _ z0: Double, _ oct: Double, _ s: Double) -> Double {
    var a = 0.5, t = 0.0, n = 0.0, x = x0, z = z0, k = 0.0
    while k < Swift.min(oct, 8) { t += a * ph_noise(x, z, s + k); n += a; x *= 2; z *= 2; a *= 0.5; k += 1 }
    return t / n
}

// ---- texts as the web shows them (a whole number without .0)
func ph_text(_ v: Any) -> String {
    if let d = v as? Double { return d.isFinite && d == d.rounded() && abs(d) < 1e15 ? String(Int(d)) : String(d) }
    return String(describing: v)
}
func ph_json(_ s: String) -> Any { (try? JSONSerialization.jsonObject(with: Data(s.utf8), options: [.fragmentsAllowed])) ?? NSNull() }

// ---- threads: thread Name { workers: n } is a concurrent queue that runs at most n jobs at once
final class PhosThread {
    let name: String
    private let queue: DispatchQueue
    private let slots: DispatchSemaphore
    init(name: String, workers: Int, qos: DispatchQoS) {
        self.name = name
        queue = DispatchQueue(label: "phos." + name, qos: qos, attributes: .concurrent)
        slots = DispatchSemaphore(value: workers)
    }
    func run(_ job: @escaping () -> Void) {
        queue.async { [slots] in slots.wait(); job(); slots.signal() }
    }
    static let main = PhosThread(name: "main", workers: 1, qos: .userInitiated)
}

// ---- models as data (the app's renderer builds meshes from them; see README: Swift, what is next)
struct PhosPart {
    var name: String
    var shape: String
    var size: [Double]? = nil
    var r: Double? = nil
    var h: Double? = nil
    var url: String? = nil
    var color: [Double]? = nil
    var at: [Double]? = nil
    var turn: [Double]? = nil
    var scale: [Double]? = nil
    var glow: Double? = nil
    var unlit: Bool? = nil
    var shader: String? = nil
    var custom: [Double]? = nil
    var metallic: Double? = nil
    var roughness: Double? = nil
    var opacity: Double? = nil
}
struct PhosModel {
    var name: String
    var parts: [PhosPart]
}
