import CoreGraphics
import CoreText
import Foundation
import Metal

/// The Pioneer's dot matrix display and level meter in the dashboard.
final class RadioFace {
    private let gpu: GPU, screen: Tex, main: Uni, hold: Uni
    private var glyphs: [Character: [Int]] = [:], letters: [[Int]] = [], message = "", start = 0.0, key = ""
    private var pending: MTLBuffer?
    private static let W = 1344, H = 320

    init(assets: Assets, glyphs g: [String: [Int]]) {
        gpu = assets.gpu; screen = assets.tex[49]!
        main = assets.mat[71]!.uniforms["uVUMain"]!; hold = assets.mat[71]!.uniforms["uVUHold"]!
        for (k, v) in g { if let c = k.first { glyphs[c] = v } }
    }
    /// returns true when the picture changed
    @discardableResult func update(message m: String, playing on: Bool, loaded: Bool, muted off: Bool, level: Int, peak: Int, now: Double) -> Bool {
        var changed = main.x != Double(level) || hold.x != Double(peak)
        main.x = Double(level); hold.x = Double(peak)
        if message != m {
            message = m; start = now
            letters = m.precomposedStringWithCanonicalMapping.map { c in
                glyphs[c] ?? String(c).decomposedStringWithCanonicalMapping.unicodeScalars.first.flatMap { glyphs[Character($0)] } ?? glyphs["?"] ?? []
            }
        }
        let n = letters.count, cycle = Double((n + 3) * 340 + 1450)
        let offset = n > 14 ? Int(max(0, ((now - start) * 1000).truncatingRemainder(dividingBy: cycle) - 1450) / 340) : 0
        let k = "\(m)|\(offset)|\(on)|\(loaded)|\(off)"
        if k != key { key = k; paint(offset, on, loaded, off); changed = true }
        return changed
    }
    /// Canvas coordinates are used unchanged in CoreGraphics' y-up space, which stores the picture bottom row first as the shader expects.
    private func paint(_ offset: Int, _ on: Bool, _ loaded: Bool, _ off: Bool) {
        let b = gpu.device.makeBuffer(length: Self.W * Self.H * 4, options: .storageModeShared)!
        let c = CGContext(data: b.contents(), width: Self.W, height: Self.H, bitsPerComponent: 8, bytesPerRow: Self.W * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let ink = CGColor(srgbRed: 0xe1 / 255, green: 0xec / 255, blue: 0xf5 / 255, alpha: 1)
        c.setFillColor(CGColor(srgbRed: 12 / 255, green: 16 / 255, blue: 21 / 255, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: Self.W, height: Self.H))
        c.translateBy(x: 672, y: 202); c.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.14, d: 1, tx: 0, ty: 0))
        c.setFillColor(ink)
        let shown = min(14, letters.count)
        for i in 0..<shown {
            let at = (offset + i) % (letters.count + 3)
            guard at < letters.count, letters[at].count == 9 else { continue }
            let pos = (Double(i) - Double(shown - 1) / 2) * 91
            for y in 0..<9 { for x in 0..<5 where letters[at][y] & (16 >> x) != 0 {
                let u = pos + Double(x - 2) * 15.2, v = Double(y - 4) * 19.5, h = 4.8, k = 6.05
                c.addLines(between: [CGPoint(x: u - h + 1, y: v - k), CGPoint(x: u + h, y: v - k), CGPoint(x: u + h, y: v + k - 1.6), CGPoint(x: u + h - 1.6, y: v + k), CGPoint(x: u - h, y: v + k), CGPoint(x: u - h, y: v - k + 1)])
                c.closePath()
            } }
        }
        c.fillPath()
        c.translateBy(x: 0, y: -146)
        for y in 0..<3 { for x in 0..<(26 + y) { c.fill(CGRect(x: -492 + Double(x) * 16, y: Double(y) * 16 - 23, width: 10.5, height: 10.5)) } }
        if loaded && !on { c.fill(CGRect(x: -598, y: -17, width: 13, height: 35)); c.fill(CGRect(x: -574, y: -17, width: 13, height: 35)) }
        else if on { c.addLines(between: [CGPoint(x: -596, y: -18), CGPoint(x: -559, y: 0), CGPoint(x: -596, y: 18)]); c.fillPath() }
        c.fill(CGRect(x: 222, y: -19, width: 141, height: 42))
        let font = CTFontCreateWithName("Arial-BoldMT" as CFString, 41, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: off ? "MUTE" : "S.Rtrv", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)]))
        let wide = CTLineGetTypographicBounds(line, nil, nil, nil)
        c.saveGState(); c.translateBy(x: 228, y: 4 + 0.275 * 41); c.scaleBy(x: min(1, 126 / wide), y: -1); c.textMatrix = .identity; c.textPosition = .zero
        CTLineDraw(line, c); c.restoreGState()
        c.setStrokeColor(ink); c.setLineWidth(5)
        func path(_ l: [[Double]]) { for p in l { c.addLines(between: stride(from: 0, to: p.count, by: 2).map { CGPoint(x: p[$0], y: p[$0 + 1]) }) }; c.strokePath() }
        path([[449, -12, 502, -12, 492, -22], [506, 9, 453, 9, 463, 19]])
        c.setAlpha(0.35)
        path([[530, -17, 545, -17, 574, 15, 588, 15], [530, 15, 545, 15, 574, -17, 588, -17]])
        pending = b
    }
    func flush(_ cb: MTLCommandBuffer) {
        guard let b = pending, let e = cb.makeBlitCommandEncoder() else { return }
        pending = nil
        e.copy(from: b, sourceOffset: 0, sourceBytesPerRow: Self.W * 4, sourceBytesPerImage: Self.W * Self.H * 4, sourceSize: MTLSize(width: Self.W, height: Self.H, depth: 1), to: screen.mtl, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        e.generateMipmaps(for: screen.mtl)
        e.endEncoding()
    }
}
