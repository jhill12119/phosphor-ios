#if canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
import Foundation
import ImageIO

// The 2D canvas, drawn with CoreGraphics: what a game draws with getContext('2d') (the world map, the minimap) lands in
// a bitmap the size of the canvas, which the app shows (JSCanvas.image) and drawImage can draw from. The canvas's
// coordinates (y down, the current transform, save and restore, clip) are kept on the CoreGraphics context itself.
// JSCanvas.enable() puts it in place of the host's no-op context (JSHost.canvas2DHook); without it (Linux), the
// no-op one stays.
enum JSCanvas {
    static func enable() {
        JSHost.canvas2DHook = { make($0) }
        jsGlobal["ImageData"] = JSHost.fn { a in                     // new ImageData(data, w, h) or (w, h)
            if case .nums = a.first ?? .undefined { return imageData(arg(a, 0), arg(a, 1).n, arg(a, 2).isNullish ? arg(a, 0)["length"].n / 4 / max(1, arg(a, 1).n) : arg(a, 2).n) }
            let w = arg(a, 0).n, h = arg(a, 1).n
            return imageData(.nums(JSNums(count: jsInt(w * h * 4), kind: .u8c)), w, h)
        }
    }
    private static func arg(_ a: [JS], _ i: Int) -> JS { i < a.count ? a[i] : .undefined }
    static func imageData(_ data: JS, _ w: Double, _ h: Double) -> JS {
        .object([("data", data), ("width", .num(w)), ("height", .num(h)), ("colorSpace", "srgb")])
    }

    // ---- the bitmaps, by canvas
    final class Backing {
        let ctx: CGContext, w: Int, h: Int
        var version = 0
        var transform = CGAffineTransform.identity                  // the canvas's own (y down)
        var stack: [CGAffineTransform] = []
        init?(_ w: Int, _ h: Int) {
            guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx = c; self.w = w; self.h = h
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)   // y down, as a canvas
            c.saveGState()                                             // the state a size change starts again from
        }
    }
    private final class Weak { weak var o: JSObject?; let b: Backing; init(_ o: JSObject, _ b: Backing) { self.o = o; self.b = b } }
    private static var backings: [ObjectIdentifier: Weak] = [:]
    // the canvas's bitmap, made again (cleared) when its width or height changed, as a canvas's is
    private static let nCW = JSName("width"), nCH = JSName("height")
    private static var lastBacking: Weak?
    static func backing(_ canvas: JS) -> Backing? {
        guard case .obj(let o) = canvas else { return nil }
        let w = max(0, jsInt(o[nCW].n)), h = max(0, jsInt(o[nCH].n)), k = ObjectIdentifier(o)
        if let l = lastBacking, l.o === o, l.b.w == w, l.b.h == h { return l.b }      // the one drawn on last (each draw asks)
        if let e = backings[k], e.o === o, e.b.w == w, e.b.h == h { lastBacking = e; return e.b }
        guard let b = Backing(w, h) else { return nil }
        backings[k] = Weak(o, b)
        if backings.count > 64 { backings = backings.filter { $0.value.o != nil } }
        return b
    }
    // what the app shows: the canvas's picture now, and a number that changes when it does
    static func image(of canvas: JS) -> (CGImage, Int)? {
        guard case .obj(let o) = canvas, let e = backings[ObjectIdentifier(o)], e.o === o, let img = e.b.ctx.makeImage() else { return nil }
        return (img, e.b.version)
    }
    static func version(of canvas: JS) -> Int? {
        guard case .obj(let o) = canvas, let e = backings[ObjectIdentifier(o)], e.o === o else { return nil }
        return e.b.version
    }

    // a picture drawn scaled, at the same size again and again (the map's tiles, at each step of a drag and at each tile
    // that arrives): scaled once (bilinear, as a browser's), then copied at a whole-pixel place, which CoreGraphics does
    // without resampling. A browser scales on the GPU; resampling the whole screen on the CPU at each redraw was most of
    // the map's redraw on the iPad. A size seen once is only remembered: a pinch, whose sizes change at each frame, is
    // drawn as before.
    private struct ScaledKey: Hashable { let src: ObjectIdentifier, ver: Int, sx: Int, sy: Int, sw: Int, sh: Int, w: Int, h: Int }
    private static var scaled: [ScaledKey: CGImage] = [:], scaledBytes = 0, scaledSeen = Set<ScaledKey>()
    private static func scaledImage(_ k: ScaledKey, _ part: CGImage) -> CGImage? {
        if let s = scaled[k] { return s }
        guard scaledSeen.contains(k) else {
            if scaledSeen.count > 4096 { scaledSeen.removeAll(keepingCapacity: true) }
            scaledSeen.insert(k); return nil
        }
        guard k.w > 0, k.h > 0, k.w * k.h <= 4_000_000,
              let c = CGContext(data: nil, width: k.w, height: k.h, bitsPerComponent: 8, bytesPerRow: k.w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .low
        c.draw(part, in: CGRect(x: 0, y: 0, width: k.w, height: k.h))
        guard let img = c.makeImage() else { return nil }
        if scaledBytes > 96_000_000 { scaled.removeAll(keepingCapacity: true); scaledBytes = 0 }
        scaled[k] = img; scaledBytes += k.w * k.h * 4
        return img
    }

    // a line of text on a big canvas (the full map's names and signs, the same few hundred at each redraw): drawn once
    // into a small picture at the canvas's scale, then copied at whole pixels, as a browser's glyph cache does
    struct TextKey: Hashable { let s: String, font: String, stroke: Bool, color: String, lw: Double, join: String, maxW: Double, scale: Double }
    final class TextSprite {
        let img: CGImage?, w: CGFloat, asc: CGFloat, desc: CGFloat, pad: Int, base: Int, pw: Int, ph: Int
        init(img: CGImage?, w: CGFloat, asc: CGFloat, desc: CGFloat, pad: Int, base: Int, pw: Int, ph: Int) {
            self.img = img; self.w = w; self.asc = asc; self.desc = desc; self.pad = pad; self.base = base; self.pw = pw; self.ph = ph
        }
    }
    static var sprites: [TextKey: TextSprite] = [:]

    // ImageData and bitmaps made from it: their picture, made once (the data of a worker's tile does not change)
    private static var pics: [ObjectIdentifier: (o: Weak2, img: CGImage)] = [:]
    private final class Weak2 { weak var n: JSNums?; init(_ n: JSNums) { self.n = n } }
    // what a drawImage source's picture is, while it stays the same: a canvas and its version, or an ImageData's data
    // ---- <img> (new Image()): the picture of a data: URL, decoded when its src is set (the liveries' wordmarks and
    // logos, and the wordmarks the game draws on a canvas and turns into an image with toDataURL)
    private final class WeakO { weak var o: JSObject?; init(_ o: JSObject) { self.o = o } }
    private static var imgs: [ObjectIdentifier: (o: WeakO, img: CGImage, ver: Int)] = [:]
    private static var imgVer = 0
    static func loadImage(_ o: JSObject, _ url: String) -> CGImage? {
        guard url.hasPrefix("data:"), let comma = url.firstIndex(of: ",") else { return nil }
        guard url[..<comma].hasSuffix(";base64"), let d = Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters),
              let src = CGImageSourceCreateWithData(d as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        imgVer += 1
        imgs[ObjectIdentifier(o)] = (WeakO(o), img, imgVer)
        if imgs.count > 300 { imgs = imgs.filter { $0.value.o.o != nil } }
        return img
    }
    // a picture decoded by the host (createImageBitmap of a fetched file): drawn as an <img> is
    static func setPicture(_ o: JSObject, _ img: CGImage) {
        imgVer += 1
        imgs[ObjectIdentifier(o)] = (WeakO(o), img, imgVer)
        if imgs.count > 300 { imgs = imgs.filter { $0.value.o.o != nil } }
    }
    private static func imgPic(_ src: JS) -> (img: CGImage, ver: Int)? {
        guard let o = src.asObj, let e = imgs[ObjectIdentifier(o)], e.o.o === o else { return nil }
        return (e.img, e.ver)
    }
    // canvas.toDataURL(): a PNG of its picture
    static func dataURL(_ canvas: JS) -> String? {
        guard let img = cgImage(canvas) else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, nil)
        guard CGImageDestinationFinalize(dst) else { return nil }
        return "data:image/png;base64," + (out as Data).base64EncodedString()
    }
    static func sourceKey(_ src: JS) -> (ObjectIdentifier, Int)? {
        if let p = imgPic(src), let o = src.asObj { return (ObjectIdentifier(o), p.ver) }
        if src.asObj?["getContext"].asObj?.call != nil { guard let b = backing(src) else { return nil }; return (ObjectIdentifier(b), b.version) }
        if case .nums(let d) = src["data"] { return (ObjectIdentifier(d), 0) }
        return nil
    }
    static func cgImage(_ src: JS) -> CGImage? {
        if let p = imgPic(src) { return p.img }                                                   // an <img>
        if src.asObj?["getContext"].asObj?.call != nil { return backing(src)?.ctx.makeImage() }    // a canvas
        guard case .nums(let d) = src["data"] else { return nil }
        let w = jsInt(src["width"].n), h = jsInt(src["height"].n)
        guard w > 0, h > 0, d.a.count >= w * h * 4 else { return nil }
        let k = ObjectIdentifier(d)
        if let p = pics[k], p.o.n === d { return p.img }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        d.a.withUnsafeBufferPointer { s in for i in 0..<(w * h * 4) { let v = s[i]; bytes[i] = v.isNaN ? 0 : UInt8(max(0, min(255, v))) } }
        guard let prov = CGDataProvider(data: Data(bytes) as CFData),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        pics[k] = (Weak2(d), img)
        if pics.count > 400 { pics = pics.filter { $0.value.o.n != nil } }
        return img
    }

    // CSS colors: #rgb, #rgba, #rrggbb, #rrggbbaa, rgb(), rgba(), and a few names
    // a draw reads its colors from the context's style strings: each string parsed once (the map draws thousands of
    // shapes in a few colors a frame). The canvas is the main thread's.
    private static var colors: [String: CGColor?] = [:]
    static func color(_ s: String) -> CGColor? {
        if let c = colors[s] { return c }
        if colors.count > 512 { colors.removeAll(keepingCapacity: true) }
        let c = parseColor(s); colors[s] = c; return c
    }
    private static let nFill = JSName("fillStyle"), nStroke = JSName("strokeStyle"), nWidth = JSName("lineWidth"),
                       nAlpha = JSName("globalAlpha"), nCap = JSName("lineCap"), nJoin = JSName("lineJoin"),
                       nSmooth = JSName("imageSmoothingEnabled"), nQuality = JSName("imageSmoothingQuality"),
                       nComp = JSName("globalCompositeOperation"), nFont = JSName("font")
    static func parseColor(_ s: String) -> CGColor? {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
        if t.hasPrefix("#") {
            let h = Array(t.dropFirst()); func v(_ x: ArraySlice<Character>) -> Double { Double(Int(String(x), radix: 16) ?? 0) }
            switch h.count {
            case 3, 4: let a = h.count == 4 ? v(h[3...3]) / 15 : 1; return c(v(h[0...0]) / 15, v(h[1...1]) / 15, v(h[2...2]) / 15, a)
            case 6, 8: let a = h.count == 8 ? v(h[6...7]) / 255 : 1; return c(v(h[0...1]) / 255, v(h[2...3]) / 255, v(h[4...5]) / 255, a)
            default: return nil
            }
        }
        if t.hasPrefix("rgb") || t.hasPrefix("hsl"), let o = t.firstIndex(of: "("), let e = t.lastIndex(of: ")") {
            let parts = t[t.index(after: o)..<e].split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map { String($0) }
            func num(_ p: String, _ scale: Double) -> Double { p.hasSuffix("%") ? (Double(p.dropLast()) ?? 0) / 100 : (Double(p) ?? 0) / scale }
            guard parts.count >= 3 else { return nil }
            let a = parts.count > 3 ? num(parts[3], 1) : 1
            if t.hasPrefix("rgb") { return c(num(parts[0], 255), num(parts[1], 255), num(parts[2], 255), a) }
            let H = (Double(parts[0].replacingOccurrences(of: "deg", with: "")) ?? 0) / 360, S = num(parts[1], 100), L = num(parts[2], 100)
            func f(_ n: Double) -> Double { let k = (n + H * 12).truncatingRemainder(dividingBy: 12), A = S * min(L, 1 - L); return L - A * max(-1, min(k - 3, 9 - k, 1)) }
            return c(f(0), f(8), f(4), a)
        }
        switch t {
        case "white": return c(1, 1, 1); case "black": return c(0, 0, 0); case "transparent": return c(0, 0, 0, 0)
        case "red": return c(1, 0, 0); case "green": return c(0, 0.5, 0); case "blue": return c(0, 0, 1)
        case "yellow": return c(1, 1, 0); case "gray", "grey": return c(0.5, 0.5, 0.5); case "orange": return c(1, 0.647, 0)
        default: return nil
        }
    }
    // a CSS font: "700 11px system-ui, sans-serif", "bold 14px monospace", "12px Menlo"
    static func font(_ s: String) -> CTFont {
        var size = 10.0, weight = 400.0, mono = false
        for w in s.split(separator: " ") {
            let p = String(w).lowercased()
            if p.hasSuffix("px"), let v = Double(p.dropLast(2)) { size = v }
            else if let v = Double(p), v >= 100, v <= 1000 { weight = v }
            else if p == "bold" || p == "bolder" { weight = 700 }
            else if p.contains("mono") || p.contains("menlo") || p.contains("consolas") || p.contains("courier") { mono = true }
        }
        let w = CGFloat(weight <= 400 ? 0 : weight <= 500 ? 0.23 : weight <= 600 ? 0.3 : weight <= 700 ? 0.4 : weight <= 800 ? 0.56 : 0.62)
        let attrs: [CFString: Any] = [kCTFontFamilyNameAttribute: mono ? "Menlo" : "Helvetica Neue", kCTFontTraitsAttribute: [kCTFontWeightTrait: w]]
        let sys = CTFontCreateUIFontForLanguage(mono ? .userFixedPitch : .system, CGFloat(size), nil)
        if let sys { return CTFontCreateCopyWithAttributes(sys, CGFloat(size), nil, CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: [kCTFontWeightTrait: w]] as CFDictionary)) }
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attrs as CFDictionary), CGFloat(size), nil)
    }

    // ---- the context
    static func make(_ canvas: JS) -> JS {
        let c = JSHost.obj("CanvasRenderingContext2D", [("canvas", canvas), ("fillStyle", "#000"), ("strokeStyle", "#000"), ("lineWidth", 1),
                                                         ("font", "10px sans-serif"), ("textAlign", "start"), ("textBaseline", "alphabetic"), ("globalAlpha", 1),
                                                         ("imageSmoothingEnabled", true), ("imageSmoothingQuality", "low"), ("lineCap", "butt"), ("lineJoin", "miter"), ("globalCompositeOperation", "source-over")])
        c.lenient = true
        let fn = JSHost.fn
        func B() -> Backing? { backing(canvas) }
        func n(_ a: [JS], _ i: Int) -> CGFloat { let v = arg(a, i).n; return v.isFinite ? CGFloat(v) : 0 }
        // the context's look from the JS properties, at each draw
        // the last colors' strings and what they parsed to: most draws reuse them (a string compare, not a hash)
        var lastFill = "", lastFillC = CGColor(gray: 0, alpha: 1), lastStroke = "", lastStrokeC = CGColor(gray: 0, alpha: 1)
        func style(_ g: CGContext) {
            let a = c[nAlpha], w = c[nWidth], fs = c[nFill].s, ss = c[nStroke].s
            g.setAlpha(CGFloat(a.isNullish ? 1 : a.n))
            if fs != lastFill { lastFill = fs; lastFillC = color(fs) ?? CGColor(gray: 0.5, alpha: 1) }
            if ss != lastStroke { lastStroke = ss; lastStrokeC = color(ss) ?? CGColor(gray: 0.5, alpha: 1) }
            g.setFillColor(lastFillC)
            g.setStrokeColor(lastStrokeC)
            g.setLineWidth(CGFloat(w.n.isFinite ? w.n : 1))
            switch c[nCap].s { case "round": g.setLineCap(.round); case "square": g.setLineCap(.square); default: g.setLineCap(.butt) }
            switch c[nJoin].s { case "round": g.setLineJoin(.round); case "bevel": g.setLineJoin(.bevel); default: g.setLineJoin(.miter) }
            // as a browser: smoothing on is imageSmoothingQuality, 'low' (bilinear) unless the page asks for more
            if !c[nSmooth].truthy { g.interpolationQuality = .none }
            else { switch c[nQuality].s { case "high": g.interpolationQuality = .high; case "medium": g.interpolationQuality = .medium; default: g.interpolationQuality = .low } }
            switch c[nComp].s {
            case "copy": g.setBlendMode(.copy); case "destination-out": g.setBlendMode(.destinationOut); case "lighter": g.setBlendMode(.plusLighter)
            case "multiply": g.setBlendMode(.multiply); case "destination-over": g.setBlendMode(.destinationOver); case "source-atop": g.setBlendMode(.sourceAtop)
            default: g.setBlendMode(.normal)
            }
        }
        func changed(_ b: Backing) { b.version &+= 1 }
        // the transform: CoreGraphics' CTM is kept as (the canvas's transform) x (the y flip)
        func setT(_ b: Backing, _ m: CGAffineTransform) { b.ctx.concatenate(m.concatenating(b.transform.inverted())); b.transform = m }
        func mul(_ t: CGAffineTransform) { guard let b = B() else { return }; setT(b, t.concatenating(b.transform)) }
        c["save"] = fn { _ in if let b = B() { b.ctx.saveGState(); b.stack.append(b.transform) }; return .undefined }
        c["restore"] = fn { _ in if let b = B(), let t = b.stack.popLast() { b.ctx.restoreGState(); b.transform = t }; return .undefined }
        c["translate"] = fn { a in mul(CGAffineTransform(translationX: n(a, 0), y: n(a, 1))); return .undefined }
        c["rotate"] = fn { a in mul(CGAffineTransform(rotationAngle: n(a, 0))); return .undefined }
        c["scale"] = fn { a in mul(CGAffineTransform(scaleX: n(a, 0), y: n(a, 1))); return .undefined }
        c["transform"] = fn { a in mul(CGAffineTransform(a: n(a, 0), b: n(a, 1), c: n(a, 2), d: n(a, 3), tx: n(a, 4), ty: n(a, 5))); return .undefined }
        c["setTransform"] = fn { a in
            guard let b = B() else { return .undefined }
            if a.count >= 6 { setT(b, CGAffineTransform(a: n(a, 0), b: n(a, 1), c: n(a, 2), d: n(a, 3), tx: n(a, 4), ty: n(a, 5))) }
            else if case .obj(let m) = arg(a, 0) { setT(b, CGAffineTransform(a: CGFloat(m["a"].n), b: CGFloat(m["b"].n), c: CGFloat(m["c"].n), d: CGFloat(m["d"].n), tx: CGFloat(m["e"].n), ty: CGFloat(m["f"].n))) }
            else { setT(b, .identity) }
            return .undefined
        }
        c["resetTransform"] = fn { _ in if let b = B() { setT(b, .identity) }; return .undefined }
        c["getTransform"] = fn { _ in let t = B()?.transform ?? .identity; return .object([("a", .num(t.a)), ("b", .num(t.b)), ("c", .num(t.c)), ("d", .num(t.d)), ("e", .num(t.tx)), ("f", .num(t.ty))]) }
        // paths: CoreGraphics' current path, which fill, stroke and clip would use up; a canvas keeps it, so it is put back
        func keep(_ b: Backing, _ f: (CGContext) -> Void) { let p = b.ctx.path; f(b.ctx); if let p { b.ctx.addPath(p) } }
        c["beginPath"] = fn { _ in B()?.ctx.beginPath(); return .undefined }
        c["closePath"] = fn { _ in if let g = B()?.ctx, !g.isPathEmpty { g.closePath() }; return .undefined }
        c["moveTo"] = fn { a in B()?.ctx.move(to: CGPoint(x: n(a, 0), y: n(a, 1))); return .undefined }
        c["lineTo"] = fn { a in if let g = B()?.ctx { if g.isPathEmpty { g.move(to: CGPoint(x: n(a, 0), y: n(a, 1))) } else { g.addLine(to: CGPoint(x: n(a, 0), y: n(a, 1))) } }; return .undefined }
        c["rect"] = fn { a in B()?.ctx.addRect(CGRect(x: n(a, 0), y: n(a, 1), width: n(a, 2), height: n(a, 3))); return .undefined }
        c["roundRect"] = fn { a in
            let r = arg(a, 4); let rad: CGFloat = { if case .arr(let l) = r { return CGFloat(l.a.first?.n ?? 0) }; if case .nums(let l) = r { return CGFloat(l.a.first ?? 0) }; return CGFloat(r.n.isFinite ? r.n : 0) }()
            let rc = CGRect(x: n(a, 0), y: n(a, 1), width: n(a, 2), height: n(a, 3)).standardized
            let k = min(rad, rc.width / 2, rc.height / 2)
            B()?.ctx.addPath(CGPath(roundedRect: rc, cornerWidth: max(0, k), cornerHeight: max(0, k), transform: nil)); return .undefined
        }
        c["arc"] = fn { a in
            B()?.ctx.addArc(center: CGPoint(x: n(a, 0), y: n(a, 1)), radius: max(0, n(a, 2)), startAngle: n(a, 3), endAngle: n(a, 4), clockwise: arg(a, 5).truthy)
            return .undefined
        }
        c["ellipse"] = fn { a in
            guard let g = B()?.ctx else { return .undefined }
            let rx = max(1e-6, n(a, 2)), ry = max(1e-6, n(a, 3))
            var t = CGAffineTransform(translationX: n(a, 0), y: n(a, 1)).rotated(by: n(a, 4)).scaledBy(x: rx, y: ry)
            let p = CGMutablePath(); p.addArc(center: .zero, radius: 1, startAngle: n(a, 5), endAngle: n(a, 6), clockwise: arg(a, 7).truthy, transform: t)
            g.addPath(p); _ = t; t = .identity; return .undefined
        }
        c["arcTo"] = fn { a in B()?.ctx.addArc(tangent1End: CGPoint(x: n(a, 0), y: n(a, 1)), tangent2End: CGPoint(x: n(a, 2), y: n(a, 3)), radius: n(a, 4)); return .undefined }
        c["quadraticCurveTo"] = fn { a in B()?.ctx.addQuadCurve(to: CGPoint(x: n(a, 2), y: n(a, 3)), control: CGPoint(x: n(a, 0), y: n(a, 1))); return .undefined }
        c["bezierCurveTo"] = fn { a in B()?.ctx.addCurve(to: CGPoint(x: n(a, 4), y: n(a, 5)), control1: CGPoint(x: n(a, 0), y: n(a, 1)), control2: CGPoint(x: n(a, 2), y: n(a, 3))); return .undefined }
        c["fill"] = fn { a in
            guard let b = B() else { return .undefined }
            style(b.ctx); keep(b) { $0.fillPath(using: arg(a, 0).s == "evenodd" ? .evenOdd : .winding) }; changed(b); return .undefined
        }
        c["stroke"] = fn { _ in guard let b = B() else { return .undefined }; style(b.ctx); keep(b) { $0.strokePath() }; changed(b); return .undefined }
        c["clip"] = fn { a in guard let b = B() else { return .undefined }; keep(b) { $0.clip(using: arg(a, 0).s == "evenodd" ? .evenOdd : .winding) }; return .undefined }
        c["fillRect"] = fn { a in guard let b = B() else { return .undefined }; style(b.ctx); b.ctx.fill(CGRect(x: n(a, 0), y: n(a, 1), width: n(a, 2), height: n(a, 3))); changed(b); return .undefined }
        c["strokeRect"] = fn { a in guard let b = B() else { return .undefined }; style(b.ctx); b.ctx.stroke(CGRect(x: n(a, 0), y: n(a, 1), width: n(a, 2), height: n(a, 3))); changed(b); return .undefined }
        c["clearRect"] = fn { a in guard let b = B() else { return .undefined }; b.ctx.clear(CGRect(x: n(a, 0), y: n(a, 1), width: n(a, 2), height: n(a, 3))); changed(b); return .undefined }
        c["setLineDash"] = fn { a in
            var l: [CGFloat] = []; if case .arr(let x) = arg(a, 0) { l = x.a.map { CGFloat($0.n) } } else if case .nums(let x) = arg(a, 0) { l = x.a.map { CGFloat($0) } }
            B()?.ctx.setLineDash(phase: 0, lengths: l); return .undefined
        }
        // text
        func line(_ s: String, _ stroke: Bool) -> CTLine {
            let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font(c["font"].s),
                                                        NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
            return CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        }
        func text(_ a: [JS], _ stroke: Bool) {
            guard let b = B() else { return }
            let t = b.transform
            if b.w * b.h >= 500_000, t.b == 0, t.c == 0, t.a > 0, abs(t.a - t.d) < 1e-9 { sprite(a, stroke, b); return }
            let s = arg(a, 0).s, l = line(s, stroke), g = b.ctx
            var asc: CGFloat = 0, desc: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(l, &asc, &desc, nil))
            let maxW = arg(a, 3).isNullish ? CGFloat.infinity : n(a, 3)
            let sx = w > maxW && maxW > 0 ? maxW / w : 1
            var x = n(a, 1)
            switch c["textAlign"].s { case "center": x -= w * sx / 2; case "right", "end": x -= w * sx; default: break }
            var y = n(a, 2)
            switch c["textBaseline"].s { case "top", "hanging": y += asc; case "middle": y += (asc - desc) / 2; case "bottom", "ideographic": y -= desc; default: break }
            style(g); g.saveGState()
            g.translateBy(x: x, y: y); g.scaleBy(x: sx, y: -1)
            g.textMatrix = .identity; g.textPosition = .zero
            g.setTextDrawingMode(stroke ? .stroke : .fill)
            CTLineDraw(l, g)
            g.restoreGState(); changed(b)
        }
        func sprite(_ a: [JS], _ stroke: Bool, _ b: Backing) {
            let t = b.transform, scale = t.a, s = arg(a, 0).s
            let maxW = arg(a, 3).isNullish ? -1 : n(a, 3)
            let lw = stroke ? (c[nWidth].n.isFinite ? c[nWidth].n : 1) : 0
            let k = TextKey(s: s, font: c[nFont].s, stroke: stroke, color: c[stroke ? nStroke : nFill].s, lw: lw,
                            join: stroke ? c[nJoin].s : "", maxW: Double(maxW), scale: Double(scale))
            let sp: TextSprite
            if let e = sprites[k] { sp = e } else {
                let l = line(s, stroke)
                var asc: CGFloat = 0, desc: CGFloat = 0
                let w = CGFloat(CTLineGetTypographicBounds(l, &asc, &desc, nil))
                let sx = maxW > 0 && w > maxW ? maxW / w : 1
                let pad = Int((CGFloat(lw) / 2 * scale).rounded(.up)) + 2
                let base = pad + Int((desc * scale).rounded(.up))
                let pw = Int((w * sx * scale).rounded(.up)) + 2 * pad, ph = base + Int((asc * scale).rounded(.up)) + pad
                var img: CGImage? = nil
                if pw > 0, ph > 0, pw * ph <= 4_000_000,
                   let g = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                    g.translateBy(x: CGFloat(pad), y: CGFloat(base)); g.scaleBy(x: scale * sx, y: scale)
                    let col = color(k.color) ?? CGColor(gray: 0.5, alpha: 1)
                    g.setFillColor(col); g.setStrokeColor(col); g.setLineWidth(CGFloat(lw))
                    switch k.join { case "round": g.setLineJoin(.round); case "bevel": g.setLineJoin(.bevel); default: g.setLineJoin(.miter) }
                    g.textMatrix = .identity; g.textPosition = .zero
                    g.setTextDrawingMode(stroke ? .stroke : .fill)
                    CTLineDraw(l, g)
                    img = g.makeImage()
                }
                sp = TextSprite(img: img, w: w * sx, asc: asc, desc: desc, pad: pad, base: base, pw: pw, ph: ph)
                if sprites.count > 3000 { sprites.removeAll(keepingCapacity: true) }
                sprites[k] = sp
            }
            guard let img = sp.img else { return }
            var x = n(a, 1)
            switch c["textAlign"].s { case "center": x -= sp.w / 2; case "right", "end": x -= sp.w; default: break }
            var y = n(a, 2)
            switch c["textBaseline"].s { case "top", "hanging": y += sp.asc; case "middle": y += (sp.asc - sp.desc) / 2; case "bottom", "ideographic": y -= sp.desc; default: break }
            // the baseline's start, in device pixels (y down), at a whole pixel; the picture's top left from it
            let left = (t.a * x + t.tx).rounded() - CGFloat(sp.pad), top = (t.d * y + t.ty).rounded() - CGFloat(sp.ph - sp.base)
            let g = b.ctx; style(g); g.saveGState()
            g.interpolationQuality = .none
            g.translateBy(x: (left - t.tx) / t.a, y: (top - t.ty) / t.d + CGFloat(sp.ph) / t.d); g.scaleBy(x: 1, y: -1)
            g.draw(img, in: CGRect(x: 0, y: 0, width: CGFloat(sp.pw) / t.a, height: CGFloat(sp.ph) / t.d))
            g.restoreGState(); changed(b)
        }
        c["fillText"] = fn { a in text(a, false); return .undefined }
        c["strokeText"] = fn { a in text(a, true); return .undefined }
        c["measureText"] = fn { a in
            var asc: CGFloat = 0, desc: CGFloat = 0
            let w = CTLineGetTypographicBounds(line(arg(a, 0).s, false), &asc, &desc, nil)
            return .object([("width", .num(w)), ("actualBoundingBoxAscent", .num(Double(asc))), ("actualBoundingBoxDescent", .num(Double(desc))),
                            ("fontBoundingBoxAscent", .num(Double(asc))), ("fontBoundingBoxDescent", .num(Double(desc))), ("actualBoundingBoxLeft", 0), ("actualBoundingBoxRight", .num(w))])
        }
        // images: a canvas, ImageData, a bitmap made from it (createImageBitmap); an <img> is not loaded by the host yet
        c["drawImage"] = fn { a in
            guard let b = B(), let img = cgImage(arg(a, 0)) else { return .undefined }
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            var src = CGRect(x: 0, y: 0, width: iw, height: ih), dst: CGRect
            switch a.count {
            case 9: src = CGRect(x: n(a, 1), y: n(a, 2), width: n(a, 3), height: n(a, 4)); dst = CGRect(x: n(a, 5), y: n(a, 6), width: n(a, 7), height: n(a, 8))
            case 5: dst = CGRect(x: n(a, 1), y: n(a, 2), width: n(a, 3), height: n(a, 4))
            default: dst = CGRect(x: n(a, 1), y: n(a, 2), width: iw, height: ih)
            }
            let part = src == CGRect(x: 0, y: 0, width: iw, height: ih) ? img : img.cropping(to: src.integral)
            guard let part else { return .undefined }
            let g = b.ctx; style(g); g.saveGState()
            // scaled, smoothed, with a plain scale-and-move transform: the picture scaled once, then put at whole pixels
            let t = b.transform, dev = dst.applying(t)
            let w = Int(dev.width.rounded()), h = Int(dev.height.rounded())
            // only on a big canvas (the full map), where resampling costs most: on a small one (the minimap) the half
            // pixel shows
            if b.w * b.h >= 500_000, t.b == 0, t.c == 0, t.a > 0, t.d > 0, g.interpolationQuality != .none, w > 0, h > 0,
               abs(CGFloat(w) - CGFloat(part.width)) > 0.5 || abs(CGFloat(h) - CGFloat(part.height)) > 0.5,
               let id = sourceKey(arg(a, 0)) {
                let k = ScaledKey(src: id.0, ver: id.1, sx: Int(src.minX), sy: Int(src.minY), sw: Int(src.width), sh: Int(src.height), w: w, h: h)
                if let s = scaledImage(k, part) {
                    let x = (dev.minX.rounded() - t.tx) / t.a, y = (dev.minY.rounded() - t.ty) / t.d
                    g.interpolationQuality = .none
                    g.translateBy(x: x, y: y + CGFloat(h) / t.d); g.scaleBy(x: 1, y: -1)
                    g.draw(s, in: CGRect(x: 0, y: 0, width: CGFloat(w) / t.a, height: CGFloat(h) / t.d))
                    g.restoreGState(); changed(b)
                    return .undefined
                }
            }
            g.translateBy(x: dst.minX, y: dst.maxY); g.scaleBy(x: 1, y: -1)     // an image's rows run down
            g.draw(part, in: CGRect(x: 0, y: 0, width: dst.width, height: dst.height))
            g.restoreGState(); changed(b)
            return .undefined
        }
        // pixels: straight into and out of the bitmap (no transform, no clip, as a canvas's are)
        c["putImageData"] = fn { a in
            guard let b = B(), case .nums(let d) = arg(a, 0)["data"], let base = b.ctx.data else { return .undefined }
            let w = jsInt(arg(a, 0)["width"].n), h = jsInt(arg(a, 0)["height"].n), dx = jsInt(arg(a, 1).n), dy = jsInt(arg(a, 2).n)
            let p = base.assumingMemoryBound(to: UInt8.self), row = b.ctx.bytesPerRow
            d.a.withUnsafeBufferPointer { s in
                for y in 0..<h where y + dy >= 0 && y + dy < b.h {
                    for x in 0..<w where x + dx >= 0 && x + dx < b.w {
                        let i = (y * w + x) * 4; guard i + 3 < s.count else { continue }
                        let o = (y + dy) * row + (x + dx) * 4, al = max(0, min(255, s[i + 3]))
                        for k in 0..<3 { p[o + k] = UInt8(max(0, min(255, s[i + k])) * al / 255) }
                        p[o + 3] = UInt8(al)
                    }
                }
            }
            changed(b); return .undefined
        }
        c["getImageData"] = fn { a in
            let x0 = jsInt(arg(a, 0).n), y0 = jsInt(arg(a, 1).n), w = max(0, jsInt(arg(a, 2).n)), h = max(0, jsInt(arg(a, 3).n))
            let out = JSNums(count: w * h * 4, kind: .u8c)
            if let b = B(), let base = b.ctx.data {
                let p = base.assumingMemoryBound(to: UInt8.self), row = b.ctx.bytesPerRow
                for y in 0..<h where y + y0 >= 0 && y + y0 < b.h {
                    for x in 0..<w where x + x0 >= 0 && x + x0 < b.w {
                        let o = (y + y0) * row + (x + x0) * 4, i = (y * w + x) * 4, al = Double(p[o + 3])
                        for k in 0..<3 { out.a[i + k] = al > 0 ? (Double(p[o + k]) * 255 / al).rounded() : 0 }
                        out.a[i + 3] = al
                    }
                }
            }
            return imageData(.nums(out), Double(w), Double(h))
        }
        c["createImageData"] = fn { a in
            let w = arg(a, 0)["width"].isNullish ? arg(a, 0).n : arg(a, 0)["width"].n, h = arg(a, 0)["height"].isNullish ? arg(a, 1).n : arg(a, 0)["height"].n
            return imageData(.nums(JSNums(count: jsInt(w * h * 4), kind: .u8c)), w, h)
        }
        let gradient = fn { _ in let g = JSHost.obj("CanvasGradient"); g["addColorStop"] = fn { _ in .undefined }; return .obj(g) }
        c["createLinearGradient"] = gradient; c["createRadialGradient"] = gradient; c["createConicGradient"] = gradient
        c["createPattern"] = fn { _ in .obj(JSHost.obj("CanvasPattern")) }
        c["isPointInPath"] = fn { _ in false }
        c["getLineDash"] = fn { _ in .array([]) }
        return .obj(c)
    }
}
#endif
