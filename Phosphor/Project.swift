import Foundation
import simd

// A Phosphor 3 project, read from its JSON the way the web creator reads it (creator.html: SHAPES,
// newObj, defaultLighting, migrate). Saved projects are untrusted, loosely typed JSON, so every field
// is read with a default and broken objects are dropped, as migrate() does.

let SHAPE_DIMS: [String: SIMD3<Float>] = [
    "cube": [1, 1, 1], "sphere": [1, 1, 1], "slab": [2.4, 0.4, 2.4],
    "pillar": [0.6, 2.4, 0.6], "water": [4, 0.15, 4], "npc": [0.5, 1.72, 0.4],
]
let D2R: Float = .pi / 180

struct Lighting {
    var ambient: Float = 0.06
    var sunColor: SIMD3<Float> = [0.4, 0.7, 0.5]
    var sunAz: Float = 320, sunEl: Float = 42, sunIntensity: Float = 0.9
    var sky: SIMD3<Float> = [0.010, 0.12, 0.05]
    var fog: Float = 0.012, fill: Float = 1.4, sunSize: Float = 0.03
    var toonSky = false, toonBands: Float = 5
    var reflections = false                      // scene reflections: shiny water mirrors the sky

    // the direction the sunlight travels (applyLighting)
    var sunDir: SIMD3<Float> {
        let az = sunAz * D2R, el = sunEl * D2R
        return simd_normalize([-cos(el) * sin(az), -sin(el), -cos(el) * cos(az)])
    }
}

struct Shader {
    var mode = "lit"                       // lit | toon | unlit | custom (custom plays as lit for now)
    var metallic: Float = 0, roughness: Float = 0.5, specular: Float = 0.5
    var emissive: SIMD3<Float> = .zero, emissiveStrength: Float = 1, alpha: Float = 1
}

struct Collider {
    var shape = "auto"                     // auto | box | sphere | mesh | none
    var isTrigger = false
    var center: SIMD3<Float> = .zero, size: SIMD3<Float> = [1, 1, 1]
}

final class Obj {
    let id: Int
    var name: String
    var shape: String
    var pos: SIMD3<Float>, rot: SIMD3<Float>, scale: SIMD3<Float>
    var color: SIMD3<Float>
    var physics: String                    // solid | dynamic | none
    var onTouch: String
    var collider: Collider
    var shader: Shader?
    var infinite: Bool, cutout: Bool
    var holes: [(c: SIMD2<Float>, h: SIMD2<Float>)] = []
    var waterAlpha: Float = 0.55, waveAmp: Float = 0.5
    // creator.html's water fields, with buildMesh's defaults
    var wavePeak: Float = 0.35, waterRefract: Float = 0.4, waterCloud: Float = 0
    var waterCloudColor: SIMD3<Float>? = nil, waterTint: SIMD3<Float>? = nil
    var reflMirror = false, reflect: Float = 1, noReflect = false
    var mat = ""                                // a material asset id
    var tile: SIMD2<Float> = [1, 1], tileSide: SIMD2<Float>? = nil
    var renderDist: Float = 150                 // how far infinite tiles reach
    var lines: [String] = []

    var dims: SIMD3<Float> { SHAPE_DIMS[shape] ?? [1, 1, 1] }

    init?(_ j: [String: Any], index: Int) {
        guard let shape = j["shape"] as? String, let p = vec3(j["pos"]) else { return nil }
        self.shape = shape; pos = p
        id = int(j["id"]) ?? index
        name = j["name"] as? String ?? ""
        if let r = vec3(j["rot"]) { rot = r } else { rot = [0, (num(j["rotY"]) ?? 0) / D2R, 0] }   // old saves: rotY in radians
        if let s = vec3(j["scale"]) { scale = s } else if let s = num(j["scale"]) { scale = [s, s, s] } else { scale = [1, 1, 1] }
        color = vec3(j["color"]) ?? [0.55, 0.6, 0.65]
        physics = j["physics"] as? String ?? "solid"
        onTouch = j["onTouch"] as? String ?? ""
        infinite = j["infinite"] as? Bool ?? false
        cutout = j["cutout"] as? Bool ?? false
        mat = j["mat"] as? String ?? ""
        tile = vec2(j["tile"]) ?? [1, 1]
        tileSide = vec2(j["tileSide"])
        if let d = num(j["renderDist"]), d > 0 { renderDist = d }
        var c = Collider()
        if let cj = j["collider"] as? [String: Any] {
            c.shape = cj["shape"] as? String ?? "auto"
            c.isTrigger = cj["isTrigger"] as? Bool ?? false
            c.center = vec3(cj["center"]) ?? .zero
            c.size = vec3(cj["size"]) ?? [1, 1, 1]
        }
        collider = c
        if let sj = j["shader"] as? [String: Any] {
            var s = Shader()
            s.mode = sj["mode"] as? String ?? "lit"
            s.metallic = num(sj["metallic"]) ?? 0; s.roughness = num(sj["roughness"]) ?? 0.5
            s.specular = num(sj["specular"]) ?? 0.5
            s.emissive = vec3(sj["emissive"]) ?? .zero; s.emissiveStrength = num(sj["emissiveStrength"]) ?? 1
            s.alpha = num(sj["alpha"]) ?? 1
            shader = s
        }
        if let hs = j["holes"] as? [[String: Any]] {
            for h in hs { if let c = vec2(h["c"]), let hh = vec2(h["h"]) { holes.append((c, hh)) } }
        }
        if let a = num(j["waterAlpha"]) { waterAlpha = a }
        if let a = num(j["waveAmp"]) { waveAmp = a }
        if let a = num(j["wavePeak"]) { wavePeak = a }
        if let a = num(j["waterRefract"]) { waterRefract = a }
        if let a = num(j["waterCloud"]) { waterCloud = a }
        waterCloudColor = vec3(j["waterCloudColor"]); waterTint = vec3(j["waterTint"])
        reflMirror = j["reflMirror"] as? Bool ?? false
        if let a = num(j["reflect"]) { reflect = a }
        noReflect = j["noReflect"] as? Bool ?? false
        lines = (j["lines"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    // the object's transform: translate, then rotate Z·Y·X in degrees, then scale (phosphor.js Mesh.matrix)
    var matrix: simd_float4x4 {
        let r = rot * D2R
        return translate(pos) * rotZ(r.z) * rotY(r.y) * rotX(r.x) * scaleM(scale)
    }
}

struct Stage {
    var name: String
    var spawn: SIMD3<Float>
    var startup: String
    var lighting: Lighting
    var objects: [Obj]
}

struct Block {
    let t: String
    let f: [String: Any]
    func s(_ k: String) -> String { if let v = f[k] as? String { return v }; if let n = f[k] as? NSNumber { return n.stringValue }; return "" }
}

struct Project {
    var name: String
    var stages: [Stage]
    var functions: [String: [Block]]
    var card: [String: Any]?             // the hub card: hue, em (its mark), pat

    // the JSON a drive project holds in "data" (an object, or the same as a string)
    init(json: [String: Any], name fallback: String) throws {
        name = json["name"] as? String ?? fallback
        card = json["card"] as? [String: Any]
        var sts: [Stage] = []
        for (i, sv) in ((json["stages"] as? [Any]) ?? []).enumerated() {
            guard let s = sv as? [String: Any] else { continue }
            var L = Lighting()
            if let l = s["lighting"] as? [String: Any] {
                L.ambient = num(l["ambient"]) ?? L.ambient
                L.sunColor = vec3(l["sunColor"]) ?? L.sunColor
                L.sunAz = num(l["sunAz"]) ?? L.sunAz; L.sunEl = num(l["sunEl"]) ?? L.sunEl
                L.sunIntensity = num(l["sunIntensity"]) ?? L.sunIntensity
                L.sky = vec3(l["sky"]) ?? L.sky
                L.fog = num(l["fog"]) ?? L.fog; L.fill = num(l["fill"]) ?? L.fill
                L.sunSize = num(l["sunSize"]) ?? L.sunSize
                L.toonSky = l["toonSky"] as? Bool ?? false; L.toonBands = num(l["toonBands"]) ?? 5
                L.reflections = l["reflections"] as? Bool ?? false
            }
            let objs = ((s["objects"] as? [Any]) ?? []).enumerated().compactMap { k, o in (o as? [String: Any]).flatMap { Obj($0, index: 100_000 + k) } }
            sts.append(Stage(name: s["name"] as? String ?? "stage \(i + 1)", spawn: vec3(s["spawn"]) ?? [0, 1, 4],
                             startup: s["startup"] as? String ?? "", lighting: L, objects: objs))
        }
        guard !sts.isEmpty else { throw NSError(domain: "Phosphor", code: 1, userInfo: [NSLocalizedDescriptionKey: "This project has no stages."]) }
        stages = sts
        var fns: [String: [Block]] = [:]
        for fv in (json["functions"] as? [Any]) ?? [] {
            guard let f = fv as? [String: Any], let n = f["name"] as? String else { continue }
            fns[n] = ((f["blocks"] as? [Any]) ?? []).compactMap { b in
                guard let b = b as? [String: Any], let t = b["t"] as? String else { return nil }
                return Block(t: t, f: b)
            }
        }
        functions = fns
    }
}

// ---- loose JSON readers
func num(_ v: Any?) -> Float? {
    if let n = v as? NSNumber { return n.floatValue }
    if let s = v as? String { return Float(s) }
    return nil
}
func int(_ v: Any?) -> Int? { (v as? NSNumber)?.intValue }
func vec3(_ v: Any?) -> SIMD3<Float>? {
    guard let a = v as? [Any], a.count >= 3, let x = num(a[0]), let y = num(a[1]), let z = num(a[2]) else { return nil }
    return [x, y, z]
}
func vec2(_ v: Any?) -> SIMD2<Float>? {
    guard let a = v as? [Any], a.count >= 2, let x = num(a[0]), let y = num(a[1]) else { return nil }
    return [x, y]
}

// ---- matrices (column major, right handed, like the web engine)
func translate(_ t: SIMD3<Float>) -> simd_float4x4 {
    var m = matrix_identity_float4x4; m.columns.3 = [t.x, t.y, t.z, 1]; return m
}
func scaleM(_ s: SIMD3<Float>) -> simd_float4x4 { simd_float4x4(diagonal: [s.x, s.y, s.z, 1]) }
func rotX(_ a: Float) -> simd_float4x4 {
    let c = cos(a), s = sin(a)
    return simd_float4x4(columns: ([1, 0, 0, 0], [0, c, s, 0], [0, -s, c, 0], [0, 0, 0, 1]))
}
func rotY(_ a: Float) -> simd_float4x4 {
    let c = cos(a), s = sin(a)
    return simd_float4x4(columns: ([c, 0, -s, 0], [0, 1, 0, 0], [s, 0, c, 0], [0, 0, 0, 1]))
}
func rotZ(_ a: Float) -> simd_float4x4 {
    let c = cos(a), s = sin(a)
    return simd_float4x4(columns: ([c, s, 0, 0], [-s, c, 0, 0], [0, 0, 1, 0], [0, 0, 0, 1]))
}
func lookAt(_ eye: SIMD3<Float>, _ target: SIMD3<Float>, _ up: SIMD3<Float> = [0, 1, 0]) -> simd_float4x4 {
    let f = simd_normalize(target - eye), s = simd_normalize(simd_cross(f, up)), u = simd_cross(s, f)
    return simd_float4x4(columns: ([s.x, u.x, -f.x, 0], [s.y, u.y, -f.y, 0], [s.z, u.z, -f.z, 0],
                                   [-simd_dot(s, eye), -simd_dot(u, eye), simd_dot(f, eye), 1]))
}
// Metal clip space: depth 0...1
func perspective(fovY: Float, aspect: Float, near: Float, far: Float) -> simd_float4x4 {
    let y = 1 / tan(fovY / 2), x = y / aspect, z = far / (near - far)
    return simd_float4x4(columns: ([x, 0, 0, 0], [0, y, 0, 0], [0, 0, z, -1], [0, 0, z * near, 0]))
}
