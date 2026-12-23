import SwiftUI

/// Pace notes, live route map and split times of the sprint.
struct SprintGuide {
    enum Grade { case easy, medium, tight, finish }
    struct Cue { var start, end, apex: Double, side: Int, speed: Int, grade: Grade }
    static let paths: [Grade: String] = [.easy: "M8 28V24Q8 19 14 13L24 3M14 3H24V13", .medium: "M7 28V21Q7 11 15 9L26 6M16 1L26 6L20 16", .tight: "M6 28V18Q6 10 14 10H27M20 3L27 10L20 17", .finish: "M7 29V4m1 1q5-4 10 0t9 0v12q-4 4-9 0t-10 0Z"]
    static let sy = 94.0 / 240, sx = 1.38
    let cues: [Cue], x: [Double], centre: [Double]
    let line: Path
    init(_ road: RoadSystem) {
        var c = zip(road.verges, road.bendNotes).map { v, n in Cue(start: v.start, end: v.end, apex: n.apex, side: n.direction, speed: n.speed, grade: v.tight ? .tight : n.speed <= 72 ? .medium : .easy) }
        c.append(Cue(start: 2500, end: .infinity, apex: .infinity, side: 0, speed: 0, grade: .finish))
        cues = c
        let xs = (0...2800).map { Self.sx * road.roadX(road.roadStation(Double(min($0, 2660)))) }
        x = xs
        centre = (0...2500).map { m in
            var lo = Double.infinity, hi = -lo
            for k in stride(from: max(0, m - 60), through: min(2800, m + 242), by: 2) { lo = min(lo, xs[k]); hi = max(hi, xs[k]) }
            return (lo + hi) / 2
        }
        var p = Path(); p.move(to: CGPoint(x: xs[0], y: 0))
        for m in stride(from: 3, through: 2640, by: 3) { p.addLine(to: CGPoint(x: xs[m], y: -Double(m) * Self.sy)) }
        line = p
    }
    func cue(_ m: Double) -> Cue { cues.first { m < $0.end - 4 } ?? cues.last! }
    func at(_ m: Double, _ a: [Double]) -> Double { let q = max(0, min(Double(a.count - 1), m)), i = Int(q); return i + 1 < a.count ? a[i] + (a[i + 1] - a[i]) * (q - Double(i)) : a[i] }
    static func colour(_ g: Grade) -> (Color, Double) { g == .tight ? (Color(0xff8974), 0.98) : g == .medium ? (Color(0xf2bd84), 0.88) : (Color(0xe4edf7), 0.73) }

    /// 100 × 116 units with the car pinned at y = 94
    func draw(_ c: inout GraphicsContext, _ size: CGSize, _ m: Double) {
        let k = min(size.width / 100, size.height / 116)
        c.scaleBy(x: k, y: k)
        var r = c
        r.translateBy(x: 50 - at(m, centre), y: 94 + Self.sy * m)
        let lo = max(0, Int(m) - 60), hi = min(2640, Int(m) + 262)
        r.stroke(section(lo, hi), with: .color(Color(0x080e18, 0.65)), style: StrokeStyle(lineWidth: 4.5, lineCap: .round, lineJoin: .round))
        // tint: straights light, bends by grade with soft ends
        for a in stride(from: lo, to: hi, by: 4) {
            let q = Double(a) + 2; var col = Self.colour(.easy)
            var mix = 0.0
            for b in cues where b.grade == .tight || b.grade == .medium {
                let f = (b.end - b.start) * 0.28
                let w = min(1, max(0, min((q - b.start + f / 2) / f, (b.end + f / 2 - q) / f)))
                if w > mix { mix = w; col = Self.colour(b.grade) }
            }
            let e = Self.colour(.easy), s = section(a, min(hi, a + 5))
            if mix < 1 { r.stroke(s, with: .color(e.0.opacity(e.1 * (1 - mix))), style: StrokeStyle(lineWidth: 2.65, lineCap: .butt)) }
            if mix > 0 { r.stroke(s, with: .color(col.0.opacity(col.1 * mix)), style: StrokeStyle(lineWidth: 2.65, lineCap: .butt)) }
        }
        for b in cues where b.grade == .tight && b.apex > Double(lo) && b.apex < Double(hi) {
            let p = VectorPath.path("M0 -4.5L4.5 0 0 4.5 -4.5 0Z").offsetBy(dx: at(b.apex, x), dy: -b.apex * Self.sy)
            r.fill(p, with: .color(Color(0x281b1c))); r.stroke(p, with: .color(Color(0xff8974)), lineWidth: 2.1)
        }
        if hi > 2480 {
            let dx = at(2500, x), dy = -2500 * Self.sy
            let f = VectorPath.path("M0 0V-16H15V-6H0").offsetBy(dx: dx, dy: dy)
            r.fill(f, with: .color(Color(0x10151d))); r.stroke(f, with: .color(.white), lineWidth: 1.6)
            r.fill(VectorPath.path("M0 -16h5v5h-5zM10 -16h5v5h-5zM5 -11h5v5h-5z").offsetBy(dx: dx, dy: dy), with: .color(.white))
        }
        var pin = c
        let a = max(0, m - 3), b = min(2640, m + 3)
        pin.translateBy(x: 50 - at(m, centre) + at(m, x), y: 94); pin.rotate(by: .radians(atan2(at(b, x) - at(a, x), Self.sy * (b - a))))
        let arrow = VectorPath.path("M0 -9L6.2 6.8 0 3.9 -6.2 6.8Z")
        pin.fill(arrow, with: .color(Color(0xf4f8fc))); pin.stroke(arrow, with: .color(Color(0x0c1320, 0.8)), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
    }
    private func section(_ a: Int, _ b: Int) -> Path {
        var p = Path(); p.move(to: CGPoint(x: x[a], y: -Double(a) * Self.sy))
        for m in stride(from: a + 3, through: max(a + 3, b), by: 3) { p.addLine(to: CGPoint(x: x[min(m, 2800)], y: -Double(m) * Self.sy)) }
        return p
    }
}
struct Splits {
    private(set) var times: [Double] = [], reference: [Double]?
    mutating func reset(_ r: [Double]?) { times = []; reference = r }
    mutating func cross(_ m: Double, _ t: Double) { if times.count < 4 && m >= Double(times.count + 1) * 500 { times.append((t * 1000).rounded()) } }
    func full(_ t: Double) -> [Double]? { times.count == 4 ? times + [(t * 1000).rounded()] : nil }
    /// text, colour and fade of the last split
    func readout(_ t: Double) -> (String, Color, Double)? {
        guard let r = reference, let v = times.last else { return nil }
        let d = v - r[times.count - 1], age = t - v / 1000
        if age >= 4 { return nil }
        return ((d < 0 ? "−" : d > 0 ? "+" : "") + String(format: "%.3f", abs(d) / 1000) + "\u{2009}" + tr("сек"), d < 0 ? Color(0x86dec0) : d > 0 ? Color(0xffa18b) : Color(0xdce7f3), min(1, max(0.2, age / 0.14), (4 - age) / 0.55))
    }
}
