import Compression
import Foundation
import MetalKit

// Material assets, as the web creator loads them (creator.html buildMaterial, phosphor.js materialFromZip):
// a PHA1 pack from /api/phosphor/assets/:id holding a zip pack (ambientCG / Poly Haven), one image, or a
// hand-built set of maps. The maps become Metal textures; the albedo is sRGB, the rest are linear data.

struct PHA {
    let head: [String: Any]
    let bufs: [String: Data]
    var kind: String { head["kind"] as? String ?? "" }
    var matType: String { head["matType"] as? String ?? "zip" }
    var params: [String: Any] { head["params"] as? [String: Any] ?? [:] }

    init?(_ d: Data) {
        guard d.count >= 8 else { return nil }
        let u32 = { (o: Int) -> Int in d.withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: o, as: UInt32.self))) } }
        guard u32(0) == 0x50484131 else { return nil }
        let n = u32(4)
        guard d.count >= 8 + n, let h = try? JSONSerialization.jsonObject(with: d.subdata(in: 8..<(8 + n))) as? [String: Any] else { return nil }
        head = h
        var b: [String: Data] = [:]
        for e in h["bufs"] as? [[String: Any]] ?? [] {
            guard let k = e["key"] as? String, let off = int(e["off"]), let len = int(e["len"]), 8 + n + off + len <= d.count else { continue }
            b[k] = d.subdata(in: (8 + n + off)..<(8 + n + off + len))
        }
        bufs = b
    }
}

// A small zip reader: the central directory, stored and deflated entries.
enum Zip {
    static func entries(_ d: Data) -> [(name: String, data: () -> Data?)] {
        let bytes = [UInt8](d)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        // the end-of-central-directory record, searched from the back (it may carry a comment)
        var eocd = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 22 - 65536) { if u32(i) == 0x06054b50 { eocd = i; break }; i -= 1 }
        guard eocd >= 0 else { return [] }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        var out: [(String, () -> Data?)] = []
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(p) == 0x02014b50 else { break }
            let method = u16(p + 10), csize = u32(p + 20), usize = u32(p + 24)
            let nlen = u16(p + 28), xlen = u16(p + 30), clen = u16(p + 32), local = u32(p + 42)
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
            p += 46 + nlen + xlen + clen
            out.append((name, {
                guard local + 30 <= bytes.count, u32(local) == 0x04034b50 else { return nil }
                let start = local + 30 + u16(local + 26) + u16(local + 28)
                guard start + csize <= bytes.count else { return nil }
                let comp = Data(bytes[start..<(start + csize)])
                if method == 0 { return comp }
                guard method == 8 else { return nil }
                return inflate(comp, size: usize)
            }))
        }
        return out
    }

    // raw DEFLATE (Apple's COMPRESSION_ZLIB is headerless deflate, which is what zip stores)
    static func inflate(_ src: Data, size: Int) -> Data? {
        guard size > 0 else { return Data() }
        var dst = Data(count: size)
        let n = dst.withUnsafeMutableBytes { d in src.withUnsafeBytes { s in
            compression_decode_buffer(d.bindMemory(to: UInt8.self).baseAddress!, size, s.bindMemory(to: UInt8.self).baseAddress!, src.count, nil, COMPRESSION_ZLIB)
        } }
        return n == size ? dst : nil
    }
}

final class Material {
    var color: SIMD3<Float> = [1, 1, 1]
    var specular: Float = 0.7, shininess: Float = 90
    var uvScale: SIMD2<Float> = [1, 1]
    var normalFlipY: Float = 1
    var map: MTLTexture?, normalMap: MTLTexture?, roughMap: MTLTexture?, aoMap: MTLTexture?
}

// Loads each material once, in the background; the renderer draws plain color until it is ready.
final class MaterialStore {
    private let loader: MTKTextureLoader
    private let token: () -> String?
    private var ready: [String: Material] = [:]
    private var pending = Set<String>()
    private let lock = NSLock()
    var onLoad: (() -> Void)?

    init(device: MTLDevice, token: @escaping () -> String? = { nil }) { loader = MTKTextureLoader(device: device); self.token = token }

    func material(_ id: String) -> Material? {
        lock.lock(); defer { lock.unlock() }
        if let m = ready[id] { return m }
        if !pending.contains(id) { pending.insert(id); Task.detached(priority: .utility) { [weak self] in await self?.load(id) } }
        return nil
    }

    // loaded, or tried and failed
    func isSettled(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return ready[id] != nil || failed.contains(id) }
    private var failed = Set<String>()

    static var cacheDir: URL {
        let u = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    // the asset's bytes, from the cache on disk or the server
    static func fetch(_ id: String, token: String?) async -> Data? {
        let safe = id.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        guard !safe.isEmpty else { return nil }
        let file = cacheDir.appendingPathComponent(safe + ".pha")
        if let d = try? Data(contentsOf: file) { return d }
        var req = URLRequest(url: URL(string: "/api/phosphor/assets/" + safe, relativeTo: API)!)
        if let t = token { req.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        guard let (d, r) = try? await URLSession.shared.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200, PHA(d) != nil else { return nil }
        try? d.write(to: file, options: .atomic)
        return d
    }

    private func load(_ id: String) async {
        var mat: Material?
        if let d = await MaterialStore.fetch(id, token: token()), let pha = PHA(d), pha.kind == "material" { mat = build(pha) }
        lock.lock()
        if let m = mat { ready[id] = m } else { failed.insert(id) }   // a failed load stays plain color, no retry storm
        lock.unlock()
        if mat != nil { DispatchQueue.main.async { self.onLoad?() } }
    }

    private func tex(_ d: Data?, srgb: Bool) -> MTLTexture? {
        guard let d = d, !d.isEmpty else { return nil }
        return try? loader.newTexture(data: d, options: [
            .SRGB: srgb, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.bottomLeft,
            .textureUsage: MTLTextureUsage.shaderRead.rawValue, .textureStorageMode: MTLStorageMode.private.rawValue])
    }

    private func build(_ pha: PHA) -> Material {
        let m = Material()
        let p = pha.params
        switch pha.matType {
        case "image", "custom":
            m.color = vec3(p["color"]) ?? [1, 1, 1]
            m.specular = num(p["specular"]) ?? 0.5; m.shininess = num(p["shininess"]) ?? 60
            m.uvScale = vec2(p["uvScale"]) ?? [1, 1]
            if pha.matType == "image" { m.map = tex(pha.bufs["data"], srgb: true) }
            else {
                m.map = tex(pha.bufs["map:albedo"], srgb: true); m.normalMap = tex(pha.bufs["map:normal"], srgb: false)
                m.roughMap = tex(pha.bufs["map:roughness"], srgb: false); m.aoMap = tex(pha.bufs["map:ao"], srgb: false)
            }
        default:                                   // a zip pack, sorted by file name like classifyMaterialFiles
            guard let zip = pha.bufs["data"] else { return m }
            let all = Zip.entries(zip)
            let imgs = all.filter { $0.name.range(of: #"\.(png|jpe?g|webp|bmp)$"#, options: [.regularExpression, .caseInsensitive]) != nil }
            func find(_ re: String) -> (name: String, data: () -> Data?)? {
                imgs.first { ($0.name.split(separator: "/").last.map(String.init) ?? $0.name).lowercased().range(of: re, options: .regularExpression) != nil }
            }
            let albedo = find("(albedo|base[_-]?colou?r|basecolor|diffuse|diff|_col|_color)")
            let normal = find("(normal|_nor|_nrm|nrm)")
            let rough = find("(rough|_rgh|roughness)")
            let ao = find("(ambient[_-]?occlusion|_ao|occlusion)")
            if let n = normal {
                let b = (n.name.split(separator: "/").last.map(String.init) ?? n.name).lowercased().replacingOccurrences(of: #"\.[a-z0-9]+$"#, with: "", options: .regularExpression)
                m.normalFlipY = b.range(of: "directx|[_-]dx", options: .regularExpression) != nil || b.hasSuffix("dx") ? -1 : 1
            }
            m.map = tex(albedo?.data(), srgb: true); m.normalMap = tex(normal?.data(), srgb: false)
            m.roughMap = tex(rough?.data(), srgb: false); m.aoMap = tex(ao?.data(), srgb: false)
        }
        return m
    }
}
