import Foundation
import Metal
import CoreGraphics
import CoreText
import simd

/// Falling snow and the powder thrown up by the front wheels (upstream winterParticles).
final class Flakes {
    static let slots = 2150
    private let gpu: GPU, geo: Geo, mat: GMat, seed: UnsafePointer<Float>, n: Int
    private var births: [Float], launches: [Float], cursor = 0, carry = [0.0, 0.0], dirty = true
    init(assets: Assets, node: Node, sprint: Bool) {
        gpu = assets.gpu; geo = Geo(sharing: node.geo!); mat = node.mats[0].clone()
        if sprint {
            var a = assets.attr(assets.doc["sprint"]["flakes"]); a.instanced = true; geo.attrs["seed"] = a
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: 256, mipmapped: false), t = gpu.device.makeTexture(descriptor: d)!, u = Uni()
            t.replace(region: MTLRegionMake2D(0, 0, 256, 256), mipmapLevel: 0, withBytes: assets.sprintNoise, bytesPerRow: 1024)
            u.tex = Tex(t, mat.uniforms["noiseTile"]!.tex!.sampler); mat.uniforms["noiseTile"] = u
        }
        let a = geo.attrs["seed"]!
        seed = UnsafePointer((a.buffer.contents() + a.offset).assumingMemoryBound(to: Float.self)); n = a.count
        births = .init(repeating: 0, count: n * 4); launches = births
        geo.instances = n
    }
    func reset() { carry = [0, 0]; cursor = 0; launches = .init(repeating: 0, count: n * 4); dirty = true }
    private func vertical(_ r: RoadSystem, _ x: Double, _ s: Double, _ vx: Double, _ vz: Double) -> Double {
        let dt = 5e-3; return (r.roadAt(s - vz * dt, x: x + vx * dt) - r.roadAt(s + vz * dt, x: x - vx * dt)) / (2 * dt)
    }
    func step(_ st: CarState, _ road: RoadSystem) {
        if st.sprayL <= 3e-3 && st.sprayR <= 3e-3 { return }
        let c = cos(st.body), s = sin(st.body)
        for k in 0..<2 {
            let amount = k == 1 ? st.sprayR : st.sprayL, side = k == 1 ? 1.0 : -1.0
            if amount <= 3e-3 { continue }
            carry[k] += 11.7 * sqrt(amount)
            while carry[k] >= 1 {
                carry[k] -= 1
                let a = 4 * cursor
                cursor = (cursor + 1) % Self.slots
                let x = Double(seed[a]), y = Double(seed[a + 1]), z = Double(seed[a + 2]), dust = seed[a + 3] == 0
                let offset = side * (0.865 + 0.132 * y), forward = 1.48 + 0.65 * x
                let across = st.v + forward * st.yawRate + side * (1.8 + 4.3 * y + 1.35 * amount), along = st.u - offset * st.yawRate + 2.7 + 6.6 * x
                births[a] = Float(st.x + c * offset + s * forward); births[a + 2] = Float(-st.s + s * offset - c * forward)
                births[a + 1] = Float(road.roadAt(-Double(births[a + 2]), x: Double(births[a])) + 0.16 + 0.22 * z); births[a + 3] = Float(st.t)
                launches[a] = Float(c * across + s * along); launches[a + 2] = Float(s * across - c * along)
                launches[a + 1] = Float((dust ? 5.15 : 4.05) + 4.22 * z + 1.85 * amount + vertical(road, Double(births[a]), -Double(births[a + 2]), Double(launches[a]), Double(launches[a + 2])))
                launches[a + 3] = Float(sqrt(amount))
                dirty = true
            }
        }
    }
    func update(_ st: Motion, _ road: RoadSystem) {
        let u = mat.uniforms, c = cos(st.body), s = sin(st.body), vx = c * st.v + s * st.u, vz = s * st.v - c * st.u
        u["time"]!.x = st.t; u["velocity"]!.x = st.speed
        u["carVelocity"]!.set(D3(vx, vertical(road, st.x, st.s, vx, vz), vz))
        if dirty {
            geo.attrs["originTime"] = Attr(buffer: gpu.buffer(births), offset: 0, n: 4, count: n, instanced: true)
            geo.attrs["launch"] = Attr(buffer: gpu.buffer(launches), offset: 0, n: 4, count: n, instanced: true)
            dirty = false
        }
    }
    func draw(_ p: Pass) { p.draw(mat, geo, model: .identity) }
}

/// The lettering that hangs in the fog on the long rally (upstream createLanternWords).
final class LanternWords {
    static let metres = [10000.0, 11500, 14500, 14800, 15300, 20300, 26300, 63500]
    private static let reach = 105.0, hold = 10.0, dissolve = 3.35, behind = 18.0, warning = 6, delay = 2.0
    private let gpu: GPU, geo: Geo, mat: GMat, road: RoadSystem, texture: Tex
    private let glyphs: [String: (Double, String)], words: [String: [[String]]]
    var language: String, driver = ""
    private var shown: (Int, String, String)?, seen: [Double], model = M4.identity, position = D3(0, 0, 0)
    private var full = 0.0, first = 0.0, rise = 0.0, visible = false
    init(assets: Assets, road: RoadSystem, language: String) {
        gpu = assets.gpu; self.road = road; self.language = language
        let n = assets.node[assets.doc["ids"]["words"].i]!
        geo = n.geo!; mat = n.mats[0]; texture = mat.uniforms["mask"]!.tex!
        seen = .init(repeating: -1, count: Self.metres.count)
        let j = JS((try? Data(contentsOf: Bundle.minus34.appendingPathComponent("words.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) })
        var g: [String: (Double, String)] = [:]
        for k in j["glyphs"].keys { g[k] = (j["glyphs"][k][0].d, j["glyphs"][k][1].str) }
        glyphs = g
        var w: [String: [[String]]] = [:]
        for k in j["words"].keys { w[k] = j["words"][k].arr.map { $0.arr.map { $0.str } } }
        words = w
    }
    func reset() { seen = .init(repeating: -1, count: seen.count); shown = nil; visible = false }
    private func name(_ i: Int) -> String { i == Self.warning ? driver : "" }

    func update(_ st: Motion, _ L: [String: Uni]) {
        let source = L["wordCenter"]!, axis = L["wordAxis"]!
        source.f[3] = 0; visible = false
        guard road.endless else { return }
        let m = st.distance
        guard let i = Self.metres.firstIndex(where: { m < $0 + Self.behind }), m >= Self.metres[i] - Self.reach else { shown = nil; return }
        let who = name(i)
        if shown == nil || shown! != (i, language, who) { show(i, who); shown = (i, language, who) }
        let until = Self.metres[i] - m, sight = who.isEmpty ? 78 : max(70, min(96, 2 * st.speed + 12))
        if seen[i] < 0 && until <= sight { seen[i] = st.t }
        let elapsed = seen[i] < 0 ? -1 : st.t - seen[i], age = max(0, elapsed - Self.hold)
        if age >= Self.dissolve { return }
        let reply = who.isEmpty ? 1 : smoothEdge(Self.delay, Self.delay + 0.42, elapsed), veil = smoothEdge(35, 76, until)
        let fade = smoothEdge(0, 2, until) * (1 - smoothEdge(43, 81, until)), ink = smoothEdge(17, 54, until), u = mat.uniforms
        u["reply"]!.x = reply; u["veil"]!.x = veil
        u["amount"]!.x = fade * (1.72 + 0.015 * max(0, until)) * (1 + 1.65 * ink)
        u["nearInk"]!.x = (1 - smoothEdge(6, 23, until)) * (1 - smoothEdge(0, 0.35, age / Self.dissolve))
        u["drift"]!.x = max(0, elapsed); u["vapor"]!.x = age / Self.dissolve
        let power = smoothEdge(-Self.behind, -6, until) * (1 - smoothEdge(86, Self.reach, until)) * (1 - smoothEdge(0, 0.94, age / Self.dissolve)) * (who.isEmpty ? 1 : 0.56 + 0.44 * reply)
        axis.set(D4(axisDir, first + (full - first) * reply))
        source.set(D4(position.x, position.y + rise * (1 - reply), position.z, power))
        visible = until > 0
    }
    private var axisDir = D3(1, 0, 0)
    func draw(_ p: Pass, rear: Bool) { if visible && !rear { p.draw(mat, geo, model: model) } }

    private func show(_ i: Int, _ who: String) {
        let code = words[language] == nil ? "en" : language, rows = words[code]![i], w = 1920, h = 688
        var width = 0.0, top = 0.0
        var px = [UInt8](repeating: 0, count: w * h * 4)
        if who.isEmpty { width = paint(rows, code, w, h) { px = $0 } }
        else {
            let span = paint(["", rows.count > 1 ? rows[1] : ""], code, w, h) { a in for k in 0..<(w * h) { px[k * 4] = a[k * 4] } }
            top = paint([who.uppercased(), ""], code, w, h, overlay: true) { a in for k in 0..<(w * h) { for c in 0..<3 { px[k * 4 + c] = UInt8(min(255, Int(px[k * 4 + c]) + Int(a[k * 4 + c]))) } } }
            width = max(span, top)
        }
        // canvas rows run downwards, texture rows upwards
        var flip = [UInt8](repeating: 0, count: px.count)
        for y in 0..<h { flip.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: px[((h - 1 - y) * w * 4)..<((h - y) * w * 4)]) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: true); d.usage = [.shaderRead, .renderTarget]; d.storageMode = .shared
        let t = gpu.device.makeTexture(descriptor: d)!
        t.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: flip, bytesPerRow: w * 4)
        let cb = gpu.queue.makeCommandBuffer()!, b = cb.makeBlitCommandEncoder()!; b.generateMipmaps(for: t); b.endEncoding(); cb.commit()
        texture.mtl = t; mat.blocks.removeAll()
        let s = road.roadStation(Self.metres[i]), size = min(0.0106, 13.3 / max(1, width)), yaw = -atan(road.roadSlope(s)), glyph = size * 0.45
        position = D3(road.roadX(s), road.roadLevel(s) + 2.46 + (rows.count == 2 ? 0.52 : 0), -s)
        model = .compose(position, DQ(axis: D3(0, 1, 0), yaw), D3(Double(w) * glyph, Double(h) * glyph, 1))
        full = max(0.65, width * size * 0.48); first = who.isEmpty ? full : max(0.65, top * size * 0.48)
        rise = who.isEmpty ? 0 : size * (code == "ar" ? 84.5 : 75.5)
        axisDir = D3(cos(yaw), 0, -sin(yaw))
    }
    private func context(_ w: Int, _ h: Int) -> CGContext {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 0, green: 0, blue: 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
        return c
    }
    private func glow(_ c: CGContext, _ alpha: CGFloat, _ blur: CGFloat) { c.setShadow(offset: .zero, blur: blur, color: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)) }
    /// returns the width of the widest row
    private func paint(_ rows: [String], _ code: String, _ w: Int, _ h: Int, overlay: Bool = false, _ done: ([UInt8]) -> Void) -> Double {
        let c = context(w, h)
        defer { done(Array(UnsafeBufferPointer(start: c.data!.assumingMemoryBound(to: UInt8.self), count: w * h * 4))) }
        let layout = rows.map { $0.map { glyphs[String($0)] } }, drawn = !["ar", "ja", "zh"].contains(code) || overlay
        if drawn && !layout.contains(where: { $0.contains { $0 == nil } }) {
            func measure(_ l: [(Double, String)?], _ gap: Double) -> Double { l.reduce(-gap) { $0 + $1!.0 + gap } }
            let tracking = min(24, layout.map { (Double(w) - 172 - measure($0, 0)) / Double(max($0.count - 1, 1)) }.min()!)
            if !(overlay && tracking < 7) {
                let path = CGMutablePath(); var span = 0.0
                for (j, line) in layout.enumerated() {
                    let lw = measure(line, tracking), y = Double(h) * 0.5 - 50 + 151 * (Double(j) - Double(rows.count - 1) * 0.5)
                    var x = (Double(w) - lw) * 0.5
                    span = max(span, lw)
                    for g in line { SVGPath.add(g!.1, to: path, x, y); x += g!.0 + tracking }
                }
                c.setStrokeColor(red: 1, green: 1, blue: 1, alpha: 1); c.setLineCap(.butt); c.setLineJoin(.bevel); c.setLineWidth(5.1)
                for (a, b) in [(0.55, 28.0), (0.54, 8.0)] { glow(c, a, b); c.addPath(path); c.strokePath() }
                return span
            }
        }
        // system lettering for scripts and names without line glyphs
        let size: CGFloat = code == "ar" ? 136 : ["ja", "zh"].contains(code) ? 116 : 137
        let face = ["ja": "HiraginoSans-W3", "zh": "PingFangSC-Light"][code] ?? "HelveticaNeue-Light"
        let font = CTFontCreateWithName(face as CFString, size, nil)
        let lines = rows.map { CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)])) }
        let boxes = lines.map { CTLineGetBoundsWithOptions($0, .useGlyphPathBounds) }, span = boxes.map { $0.width }.max()!, tall = boxes.map { $0.height }.max()!
        if span < 1 { return 0 }
        let k = min(1, (CGFloat(w) - 172) / span, 128 / max(1, tall)), step: CGFloat = code == "ar" ? 169 : 151
        for (a, b) in [(0.55, 28.0), (0.54, 8.0)] {
            glow(c, a, b)
            for (j, l) in lines.enumerated() where boxes[j].width > 0 {
                c.saveGState()
                c.translateBy(x: CGFloat(w) / 2, y: CGFloat(h) / 2); c.scaleBy(x: k, y: k)
                c.translateBy(x: -boxes[j].midX, y: boxes[j].midY + (CGFloat(j) - CGFloat(rows.count - 1) / 2) * step)
                c.scaleBy(x: 1, y: -1); c.textPosition = .zero; CTLineDraw(l, c)
                c.restoreGState()
            }
        }
        return Double(span * k)
    }
}

/// The subset of SVG path syntax used by the original's artwork.
enum SVGPath {
    static func add(_ d: String, to path: CGMutablePath, _ dx: Double = 0, _ dy: Double = 0) {
        var i = d.unicodeScalars.makeIterator(), next = i.next()
        var cmd: Character = "M", cur = CGPoint.zero, start = CGPoint.zero, last = CGPoint.zero, lastCmd: Character = "M"
        func skip() { while let c = next, c == " " || c == "," || c == "\n" { next = i.next() } }
        func number() -> Double? {
            skip()
            var s = "", dot = false, e = false
            while let c = next {
                if c == "-" || c == "+" { if s.isEmpty || s.last == "e" { s.unicodeScalars.append(c) } else { break } }
                else if c == "." { if dot { break }; dot = true; s.append(".") }
                else if c == "e" { e = true; s.append("e") }
                else if c.value >= 48 && c.value <= 57 { s.unicodeScalars.append(c) } else { break }
                next = i.next()
            }
            _ = e
            return Double(s)
        }
        func pt(_ rel: Bool) -> CGPoint? { guard let x = number(), let y = number() else { return nil }; return CGPoint(x: x + (rel ? cur.x : 0), y: y + (rel ? cur.y : 0)) }
        func at(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
        while true {
            skip()
            guard let c = next else { break }
            if CharacterSet.letters.contains(c) { cmd = Character(c); next = i.next() }
            let rel = cmd.isLowercase
            switch Character(cmd.uppercased()) {
            case "M": guard let p = pt(rel) else { return }; path.move(to: at(p)); cur = p; start = p; cmd = rel ? "l" : "L"
            case "L": guard let p = pt(rel) else { return }; path.addLine(to: at(p)); cur = p
            case "H": guard let x = number() else { return }; cur.x = x + (rel ? cur.x : 0); path.addLine(to: at(cur))
            case "V": guard let y = number() else { return }; cur.y = y + (rel ? cur.y : 0); path.addLine(to: at(cur))
            case "Q": guard let a = pt(rel), let p = pt(rel) else { return }; path.addQuadCurve(to: at(p), control: at(a)); last = a; cur = p
            case "T":
                let a = "QT".contains(lastCmd.uppercased()) ? CGPoint(x: 2 * cur.x - last.x, y: 2 * cur.y - last.y) : cur
                guard let p = pt(rel) else { return }; path.addQuadCurve(to: at(p), control: at(a)); last = a; cur = p
            case "C": guard let a = pt(rel), let b = pt(rel), let p = pt(rel) else { return }; path.addCurve(to: at(p), control1: at(a), control2: at(b)); last = b; cur = p
            case "S":
                let a = "CS".contains(lastCmd.uppercased()) ? CGPoint(x: 2 * cur.x - last.x, y: 2 * cur.y - last.y) : cur
                guard let b = pt(rel), let p = pt(rel) else { return }; path.addCurve(to: at(p), control1: at(a), control2: at(b)); last = b; cur = p
            case "A":
                guard let rx = number(), let ry = number(), let rot = number(), let large = number(), let sweep = number(), let p = pt(rel) else { return }
                arc(path, cur, p, rx, ry, rot, large != 0, sweep != 0, at); cur = p
            case "Z": path.closeSubpath(); cur = start
            default: return
            }
            lastCmd = cmd
        }
    }
    private static func arc(_ path: CGMutablePath, _ a: CGPoint, _ b: CGPoint, _ rx0: Double, _ ry0: Double, _ rot: Double, _ large: Bool, _ sweep: Bool, _ at: (CGPoint) -> CGPoint) {
        if rx0 == 0 || ry0 == 0 || a == b { path.addLine(to: at(b)); return }
        let f = rot * .pi / 180, cf = cos(f), sf = sin(f), dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let x = cf * dx + sf * dy, y = -sf * dx + cf * dy
        var rx = abs(rx0), ry = abs(ry0)
        let l = x * x / (rx * rx) + y * y / (ry * ry)
        if l > 1 { rx *= sqrt(l); ry *= sqrt(l) }
        let q = max(0, (rx * rx * ry * ry - rx * rx * y * y - ry * ry * x * x) / (rx * rx * y * y + ry * ry * x * x)), k = (large == sweep ? -1 : 1) * sqrt(q)
        let cx = k * rx * y / ry, cy = -k * ry * x / rx, mx = cf * cx - sf * cy + (a.x + b.x) / 2, my = sf * cx + cf * cy + (a.y + b.y) / 2
        let t0 = atan2((y - cy) / ry, (x - cx) / rx)
        var dt = atan2((-y - cy) / ry, (-x - cx) / rx) - t0
        if sweep && dt < 0 { dt += 2 * .pi } else if !sweep && dt > 0 { dt -= 2 * .pi }
        let n = max(1, Int((abs(dt) / (.pi / 2)).rounded(.up))), h = dt / Double(n), z = 4.0 / 3 * tan(h / 4)
        func P(_ t: Double, _ u: Double) -> CGPoint { let px = rx * (cos(t) - u * sin(t)), py = ry * (sin(t) + u * cos(t)); return at(CGPoint(x: cf * px - sf * py + mx, y: sf * px + cf * py + my)) }
        for i in 0..<n { let t = t0 + Double(i) * h; path.addCurve(to: P(t + h, 0), control1: P(t, z), control2: P(t + h, -z)) }
    }
}
extension Bundle { static var resourceOverride: URL?; static var minus34: URL { resourceOverride ?? Bundle.main.resourceURL! } }
