import SwiftUI
import UIKit

/// SVG path data drawn the way the browser does.
enum VectorPath {
    private static var cache: [String: Path] = [:]
    static func path(_ d: String) -> Path { if let p = cache[d] { return p }; let p = parse(d); cache[d] = p; return p }
    private static func parse(_ d: String) -> Path {
        let c = Array(d.utf8); var i = 0, p = Path(), cmd: UInt8 = 0, at = CGPoint.zero, start = CGPoint.zero, ctrl = CGPoint.zero
        func skip() { while i < c.count, c[i] == 32 || c[i] == 44 || c[i] == 10 { i += 1 } }
        func num() -> CGFloat {
            skip(); let s = i
            if i < c.count, c[i] == 45 || c[i] == 43 { i += 1 }
            var dot = false
            while i < c.count { if c[i] == 46 { if dot { break }; dot = true; i += 1 } else if c[i] >= 48 && c[i] <= 57 { i += 1 } else { break } }
            return CGFloat(Double(String(decoding: c[s..<i], as: UTF8.self)) ?? 0)
        }
        func flag() -> Bool { skip(); let v = c[i] == 49; i += 1; return v }
        while true {
            skip(); if i >= c.count { break }
            if c[i] >= 65 { cmd = c[i]; i += 1 }
            let rel = cmd >= 97, o = rel ? at : .zero
            func pt() -> CGPoint { let x = num(), y = num(); return CGPoint(x: o.x + x, y: o.y + y) }
            switch cmd | 32 {
            case 109: at = pt(); start = at; p.move(to: at); cmd = rel ? 108 : 76
            case 108: at = pt(); p.addLine(to: at)
            case 104: at.x = o.x + num(); p.addLine(to: at)
            case 118: at.y = o.y + num(); p.addLine(to: at)
            case 99: let a = pt(), b = pt(); at = pt(); ctrl = b; p.addCurve(to: at, control1: a, control2: b)
            case 115: let a = CGPoint(x: 2 * at.x - ctrl.x, y: 2 * at.y - ctrl.y), b = pt(); at = pt(); ctrl = b; p.addCurve(to: at, control1: a, control2: b)
            case 113: ctrl = pt(); at = pt(); p.addQuadCurve(to: at, control: ctrl)
            case 116: ctrl = CGPoint(x: 2 * at.x - ctrl.x, y: 2 * at.y - ctrl.y); at = pt(); p.addQuadCurve(to: at, control: ctrl)
            case 97: let rx = num(), ry = num(), rot = num(), big = flag(), sweep = flag(), to = pt(); arc(&p, at, to, rx, ry, rot, big, sweep); at = to
            case 122: p.closeSubpath(); at = start
            default: i = c.count
            }
        }
        return p
    }
    private static func arc(_ p: inout Path, _ a: CGPoint, _ b: CGPoint, _ rx0: CGFloat, _ ry0: CGFloat, _ rot: CGFloat, _ big: Bool, _ sweep: Bool) {
        if a == b { return }
        var rx = abs(rx0), ry = abs(ry0); let f = rot * .pi / 180, cf = cos(f), sf = sin(f)
        let dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2, x = cf * dx + sf * dy, y = -sf * dx + cf * dy
        let l = x * x / (rx * rx) + y * y / (ry * ry); if l > 1 { rx *= sqrt(l); ry *= sqrt(l) }
        let q = max(0, (rx * rx * ry * ry - rx * rx * y * y - ry * ry * x * x) / (rx * rx * y * y + ry * ry * x * x)), k = (big == sweep ? -1 : 1) * sqrt(q)
        let cx = k * rx * y / ry, cy = -k * ry * x / rx
        let t0 = atan2((y - cy) / ry, (x - cx) / rx); var dt = atan2((-y - cy) / ry, (-x - cx) / rx) - t0
        if sweep && dt < 0 { dt += 2 * .pi } else if !sweep && dt > 0 { dt -= 2 * .pi }
        let m = CGAffineTransform(translationX: cf * cx - sf * cy + (a.x + b.x) / 2, y: sf * cx + cf * cy + (a.y + b.y) / 2).rotated(by: f).scaledBy(x: rx, y: ry)
        let n = max(1, Int(ceil(abs(dt) / (.pi / 2)))), h = dt / CGFloat(n), t = 4 / 3 * tan(h / 4)
        for j in 0..<n {
            let u = t0 + CGFloat(j) * h, v = u + h
            p.addCurve(to: CGPoint(x: cos(v), y: sin(v)).applying(m), control1: CGPoint(x: cos(u) - t * sin(u), y: sin(u) + t * cos(u)).applying(m), control2: CGPoint(x: cos(v) + t * sin(v), y: sin(v) - t * cos(v)).applying(m))
        }
    }
}
/// A stroked (or filled) icon fitted into its frame by its view box.
struct Icon: View {
    let d: String; var box = CGSize(width: 24, height: 24), line = 1.8, fill = false
    var body: some View {
        GeometryReader { g in
            let k = min(g.size.width / box.width, g.size.height / box.height)
            let t = CGAffineTransform(translationX: (g.size.width - box.width * k) / 2, y: (g.size.height - box.height * k) / 2).scaledBy(x: k, y: k)
            if fill { VectorPath.path(d).applying(t).fill() } else { VectorPath.path(d).applying(t).stroke(style: StrokeStyle(lineWidth: line * k, lineCap: .round, lineJoin: .round)) }
        }
    }
}
enum Art {
    static let rally = "M48 27C38.2 14.6 32 7 22.4 7a20 20 0 1 0 0 40C32 47 38.2 39.4 48 27S64 7 73.6 7a20 20 0 1 1 0 40C64 47 57.8 39.4 48 27Z"
    static let sprint = "M22 7 42 27 22 47M42 7 62 27 42 47M62 7 82 27 62 47", routeBox = CGSize(width: 96, height: 54)
    static let close = "M6 6 18 18M18 6 6 18", chevron = "m9 6 6 6-6 6", down = "m6 9 6 6 6-6"
    static let globe = "M12 2.5a9.5 9.5 0 1 0 0 19a9.5 9.5 0 1 0 0-19M2.5 12h19M12 2.5q-8 9.5 0 19M12 2.5q8 9.5 0 19"
    static let person = "M12 4a4 4 0 1 0 0 8a4 4 0 1 0 0-8M4.5 20c0-7.5 15-7.5 15 0"
    static let trophy = "M6.5 4h11v4.5c0 3.8-2.6 6.5-5.5 6.5s-5.5-2.7-5.5-6.5zM6 6H2.5q0 6 5 6M18 6h3.5q0 6-5 6M12 15v5m-4 0h8"
    static let eye = "M2 12Q12 1 22 12Q12 23 2 12ZM9 12a3 3 0 1 0 6 0a3 3 0 1 0-6 0", eyeOff = eye + "M4 20L20 4"
    static let wiper = "M2 7Q12 2 22 7l-3.5 10Q12 15 5.5 17ZM12 20l5-11", pause = "M8 5v14m8-14v14", menu = "M5 5h14M5 12h14M5 19h14"
    static let sound = "M3 9v6h4l5 4V5L7 9ZM16 9q3 3 0 6M19 6q6 6 0 12", mute = "M3 9v6h4l5 4V5L7 9ZM16 9l6 6m0-6-6 6"
    static let phone = "M7 2h10v20H7ZM11 19h2", touch = "M3 5h7v6H3zM14 5h7v6h-7zM3 15h18v4H3z", bars = "M3 10v4m4-8v12m5-15v18m5-15v12m4-8v4"
    static let note = "M9 17V5l12-2v12m-12 2a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0m12-2a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0"
    static let camera = "M3 7h3l2-3h8l2 3h3v13H3zM16 13a4 4 0 1 1-8 0 4 4 0 1 1 8 0"
    static let instagram = "M7 2.8h10a4.2 4.2 0 0 1 4.2 4.2v10a4.2 4.2 0 0 1-4.2 4.2H7a4.2 4.2 0 0 1-4.2-4.2V7a4.2 4.2 0 0 1 4.2-4.2ZM16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0M17.4 6.6v.01"
    static let arrow = "M4 12h16m-6-6 6 6-6 6", tune = "M5 3v8m0 5v5M2 14h6m4-11v3m0 5v10M9 8h6m4-5v10m0 5v3m-3-5h6"
    static let refresh = "M20 11a8 8 0 1 0-2.3 6.3M20 4v7h-7"
}

// MARK: type and colour
extension Color {
    init(_ hex: UInt32, _ a: Double = 1) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, opacity: a) }
    static let paper = Color(0xf9f8f2), ink = Color(0xe9eaed), quiet = Color(0xadb2bd), ember = Color(0xff6656), hair = Color(0xe4ebf3, 0.145)
}
extension Font {
    /// CSS weights including the in-between ones; the system font is variable
    static func css(_ size: Double, _ w: Double = 400, digits: Bool = false) -> Font {
        let table: [(Double, Double)] = [(100, -0.8), (200, -0.6), (300, -0.4), (400, 0), (500, 0.23), (600, 0.3), (700, 0.4), (800, 0.56), (900, 0.62)]
        var r = 0.0
        for k in 1..<table.count where w <= table[k].0 { let a = table[k - 1], b = table[k]; r = a.1 + (b.1 - a.1) * (w - a.0) / 100; break }
        let f = UIFont.systemFont(ofSize: size, weight: UIFont.Weight(r))
        guard digits else { return Font(f) }
        let d = f.fontDescriptor.addingAttributes([.featureSettings: [[UIFontDescriptor.FeatureKey.type: kNumberSpacingType, UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector]]])
        return Font(UIFont(descriptor: d, size: size))
    }
}
extension View {
    func css(_ size: Double, _ w: Double = 400, _ c: Color = .ink, ls: Double = 0, digits: Bool = false) -> some View { font(.css(size, w, digits: digits)).tracking(ls).foregroundColor(c) }
    /// absolute placement inside a full-size ZStack
    func at(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ a: Alignment = .leading) -> some View { frame(width: max(0, w), height: max(0, h), alignment: a).position(x: x + w / 2, y: y + h / 2) }
    func hudShadow() -> some View { shadow(color: .black.opacity(0.867), radius: 1.5, y: 1).shadow(color: .black.opacity(0.733), radius: 4.5, y: 1) }
    func textShadow() -> some View { shadow(color: .black.opacity(0.733), radius: 3, y: 2) }
}
/// The page in the original's units: points, with its edge rules.
struct Stage {
    var w = 874.0, h = 402.0, l = 26.2, r = 26.2, t = 9.0, b = 14.0
    init() {}
    init(_ g: GeometryProxy) {
        w = g.size.width; h = g.size.height
        let s = g.safeAreaInsets
        w += s.leading + s.trailing; h += s.top + s.bottom
        l = max(14, 0.03 * w, s.leading > 0 ? s.leading + 6 : 0); r = max(14, 0.03 * w, s.trailing > 0 ? s.trailing + 6 : 0)
        t = max(9, s.top > 0 ? s.top + 4 : 0); b = max(14, s.bottom > 0 ? s.bottom + 7 : 0)
    }
}
/// Buttons answer immediately and dim slightly, as in the original.
struct Press: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label.contentShape(Rectangle()).opacity(c.isPressed ? 0.72 : 1).scaleEffect(c.isPressed ? 0.985 : 1) } }

struct Flag: View {
    private static let table: [String: String] = { (try? JSONSerialization.jsonObject(with: Data(contentsOf: Bundle.minus34.appendingPathComponent("flags.json"))) as? [String: String]) ?? [:] }()
    private static var cache: [String: UIImage] = [:]
    let code: String
    static func image(_ c: String) -> UIImage? {
        if let i = cache[c] { return i }
        guard let s = table[c], let d = Data(base64Encoded: s), let i = UIImage(data: d) else { return nil }
        cache[c] = i; return i
    }
    var body: some View { if let i = Flag.image(code) { Image(uiImage: i).resizable().interpolation(.high).frame(width: 24, height: 18).clipShape(RoundedRectangle(cornerRadius: 2)) } else { Color.clear.frame(width: 24, height: 18) } }
}
