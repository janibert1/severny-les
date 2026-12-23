import Foundation
import simd

enum GameMode: String, CaseIterable, Identifiable {
    case rally = "rally"
    case sprint = "sprint"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .rally: return "ENDLESS RALLY"
        case .sprint: return "SPRINT 2.5 KM"
        }
    }
    var shortTitle: String {
        switch self {
        case .rally: return "Endless Rally"
        case .sprint: return "Sprint 2.5 km"
        }
    }
}

enum TurnGrade: String {
    case easy
    case medium
    case tight
    case finish
}

struct PacenoteCue: Equatable {
    var start: Double       // distance (m) where turn begins
    var apex: Double        // distance (m) of apex
    var end: Double         // distance (m) where turn ends
    var direction: Int      // -1 left, +1 right, 0 finish
    var speedKmh: Int       // advisory entry speed
    var grade: TurnGrade
}


struct TreeTrunk { var x, s, radius: Double }



struct RoadSurfaceSample { var edge, rut, height, worldHeight: Double }

@inline(__always)
func clampD(_ v: Double, _ a: Double, _ b: Double) -> Double {
    return max(a, min(v, b))
}

@inline(__always)
func satD(_ x: Double) -> Double {
    return max(0.0, min(1.0, x))
}

@inline(__always)
func mixD(_ a: Double, _ b: Double, _ t: Double) -> Double {
    return a + (b - a) * t
}

@inline(__always)
func smoothEdge(_ a: Double, _ b: Double, _ x: Double) -> Double {
    let f = satD((x - a) / (b - a))
    return f * f * (3.0 - 2.0 * f)
}

@inline(__always)
func contourD(_ t: Double) -> Double {
    return t * t * t * (10.0 + t * (6.0 * t - 15.0))
}

@inline(__always)
func bellD(_ x: Double, _ center: Double, _ width: Double) -> Double {
    let z = (x - center) / width
    return exp(-z * z)
}

@inline(__always)
func respondD(_ x: Double, _ y: Double, _ k: Double, _ h: Double) -> Double {
    return x + (y - x) * (1.0 - exp(-h * k))
}

// MARK: - Endless Rally Procedural Sector

final class RallySector {
    struct Turn {
        var a: Double
        var b: Double
        var k: Double
        var bank: Double
        var x: Double = 0
        var prev: Double = 0
        var slope: Double = 0
        var delta: Double = 0
        var tight: Bool = false
        var outside: Double = 0
        var direction: Int = 0
        var start: Double = 0
        var end: Double = 0
        var length: Double = 0
        var until: Double = 0
        var apex: Double = 0
        var speed: Int = 75
        var tilt: Double = 0
        var afterStraight: Bool = false
    }

    struct Hill {
        var start: Double
        var end: Double
        var summit: Double
        var y0: Double
        var y1: Double
        var peak: Double
        var up: Double
        var down: Double
    }

    struct Glade {
        var centre: Double
        var span: Double
        var phase: Double
    }

    struct Opening {
        var side: Double
        var centre: Double
        var span: Double
        var phase: Double
    }

    struct Straight {
        var id: Int
        var centre: Double
        var span: Double
        var shift: Double
    }

    let index: Int
    let start: Double
    let base: Double
    let endX: Double
    let turns: [Turn]
    let heights: [(Double, Double)]
    let hill: Hill?
    let glade: Glade?
    let opening: Opening?
    let straight: Straight?
    let arc: [Double]

    static let sectorL: Double = 720.0
    static let sectorD: Double = 734.0
    static let samplesN: Int = 4 * 720 + 1

    init(index i: Int, seed: UInt32) {
        self.index = i
        let L = Self.sectorL
        let D = Self.sectorD
        let n = Self.samplesN

        func noise(_ idx: Int, _ key: Int) -> Double {
            var h = seed ^ UInt32(truncatingIfNeeded: idx &* 2654435761) ^ UInt32(truncatingIfNeeded: key &* 1663821227)
            h = (h ^ (h >> 16)) &* 2146121005
            h = (h ^ (h >> 15)) &* 2221713035
            return Double(h ^ (h >> 16)) / 4294967296.0
        }

        func edgeX(_ idx: Int) -> Double { idx != 0 ? noise(idx, 8) * 24.0 - 12.0 : -6.0 }
        func edgeY(_ idx: Int) -> Double { idx != 0 ? noise(idx, 9) * 12.0 - 6.0 : 0.0 }
        func meadow(_ idx: Int) -> Bool {
            idx == 1 || (idx >= 3 && idx % 3 == Int(floor(noise(idx / 3, 5) * 3.0)))
        }
        func runout(_ idx: Int) -> Double {
            if idx % 5 != 2 + Int(floor(noise(idx / 5, 18) * 3.0)) { return 0.0 }
            return 125.0 + noise(idx, 19) * 75.0
        }
        func longHill(_ idx: Int) -> Bool {
            idx % 2 == Int(floor(noise(idx / 2, 91) * 2.0))
        }
        func straightAt(_ id: Int, _ span: Double) -> Straight {
            let chance = noise(id, 92)
            let shift: Double = chance < 0.2 ? -0.5 : (chance < 0.2 + 1.0 / 7.0 ? 1.5 : 0.0)
            return Straight(id: id, centre: Double(id) * L, span: span, shift: shift)
        }

        var kCounter = 30
        func rand() -> Double {
            let v = noise(i, kCounter)
            kCounter += 1
            return v
        }

        let start = Double(i) * L
        let base = Double(i) * D
        let x0 = edgeX(i)
        let x1 = edgeX(i + 1)
        let y0 = edgeY(i)
        let y1 = edgeY(i + 1)
        self.start = start
        self.base = base
        self.endX = x1

        let approach = runout(i)
        let departure = runout(i + 1)
        self.straight = approach > 0 ? straightAt(i, approach) : (departure > 0 ? straightAt(i + 1, departure) : nil)

        var count = (approach > 0 || departure > 0) ? 5 : (5 + Int(floor(rand() * 3.0)))
        let first = approach > 0 ? approach : (34.0 + rand() * 19.0)
        let last = L - (departure > 0 ? departure : (15.0 + rand() * 22.0))
        var side: Double = rand() < 0.5 ? 1.0 : -1.0

        var turns: [Turn] = []
        var heights: [(Double, Double)] = [(start, y0)]

        var gaps = (0..<(count - 1)).map { _ in
            let r = rand()
            return 10.0 + r * r * 56.0
        }
        var lengths = (0..<count).map { _ in 0.65 + rand() * 0.65 }
        if approach > 0 { lengths[0] = 2.15 }

        let gapSum = gaps.reduce(0, +)
        let allowed = last - first - Double(count) * 60.0
        let denom = max(1e-6, gapSum - 10.0 * Double(gaps.count))
        let gapScale = min(1.0, (allowed - 10.0 * Double(gaps.count)) / denom)
        for j in 0..<gaps.count {
            gaps[j] = 10.0 + (gaps[j] - 10.0) * gapScale
        }
        let adjustedGapSum = gaps.reduce(0, +)
        let spare = last - first - adjustedGapSum - Double(count) * 58.0
        let lenSum = lengths.reduce(0, +)
        let f = spare / max(1e-6, lenSum)

        var pos = start + first
        for j in 0..<count {
            let a = pos
            let b = pos + 58.0 + f * lengths[j]
            let kv = (j == count - 1) ? 0.0 : side * (0.66 + 0.48 * rand())
            turns.append(Turn(a: a, b: b, k: kv, bank: rand()))
            side = -side
            pos = b + (j < gaps.count ? gaps[j] : 0.0)
        }

        if count >= 6 && rand() < 0.52 {
            let j = 1 + Int(floor(rand() * Double(count - 4)))
            turns[j].k = 0.34 * turns[j - 1].k
            for q in (j + 1)..<(count - 1) {
                turns[q].k = -turns[q].k
            }
        }

        let elevationSign: Double = rand() < 0.5 ? -1.0 : 1.0
        for j in 1...2 {
            let sPt = start + L * Double(j) / 3.0 + rand() * 64.0 - 32.0
            let yPt = (j == 1 ? 1.0 : -1.0) * elevationSign * (2.8 + rand() * 4.6)
            heights.append((sPt, yPt))
        }
        heights.append((start + L, y1))
        self.heights = heights

        var builtHill: Hill? = nil
        if longHill(i) {
            let peak = 0.5 * (y0 + y1) + 20.0 + noise(i, 93) * 4.0
            let a = sqrt(max(0.01, peak - y0))
            let b = sqrt(max(0.01, peak - y1))
            let summit = start + L * a / (a + b)
            builtHill = Hill(
                start: start,
                end: start + L,
                summit: summit,
                y0: y0,
                y1: y1,
                peak: peak,
                up: 1.0 / max(1.0, summit - start),
                down: 1.0 / max(1.0, start + L - summit)
            )
        }
        self.hill = builtHill

        // Stretch before the open snow: three slow sweepers
        let quiet = base >= 27300 && base + D <= 30300
        if quiet {
            let len = last - first, a = start + first, b = start + last
            let left = len * (0.14 + 0.035 * noise(i, 111)), right = len * (0.14 + 0.035 * noise(i, 112))
            let middle = a + len * (0.46 + 0.08 * noise(i, 113)), half = len * (0.14 + 0.025 * noise(i, 114))
            let sgn: Double = turns[0].k > 0 ? 1 : (turns[0].k < 0 ? -1 : 0)
            turns = [Turn(a: a, b: a + left, k: sgn, bank: turns[0].bank),
                     Turn(a: middle - half, b: middle + half, k: -sgn, bank: turns[1].bank),
                     Turn(a: b - right, b: b, k: 0, bank: turns[2].bank)]
            count = turns.count
        }
        let group = 69 + 4 * Int(floor(Double(i - 69) / 4))
        if i == 67 || (i >= 69 && i <= 80 && i == group + Int(floor(3 * noise(group, 117)))) {
            let dir: Double = turns[0].k > 0 ? -1 : (turns[0].k < 0 ? 1 : 0)
            let span = last - first
            let a = 68 + 9 * noise(i, 119), b = 70 + 9 * noise(i, 120)
            let c = 89 + 11 * noise(i, 121), d = 84 + 11 * noise(i, 122)
            let e = 64 + 9 * noise(i, 123)
            let link = 13 + 5 * noise(i, 124), gap = 16 + 8 * noise(i, 125)
            let fit = min(1, (span - c - d - 2 * link - gap - 58) / (a + b + e))
            let room = span - ((a + b + e) * fit + c + d + 2 * link + gap)
            let pause = room * (0.39 + 0.19 * noise(i, 126))
            let entry = (room - pause) * (0.67 + 0.24 * noise(i, 127))
            let bank = turns.map { $0.bank }
            var line = start + first + entry
            turns.removeAll()
            func add(_ len: Double, _ k: Double, _ space: Double) {
                let j = turns.count
                turns.append(Turn(a: line, b: line + len, k: dir * k, bank: bank[j]))
                line += len + space
            }
            let early = 0.56 + 0.1 * noise(i, 128), late = 0.58 + 0.13 * noise(i, 129)
            if i != 67 && noise(i, 130) > 0.5 {
                add(e * fit, -late, link); add(d, 1.07, gap); add(c, -1, link); add(b * fit, -early, pause); add(a * fit, 0, 0)
            } else {
                add(a * fit, early, pause); add(b * fit, 1, link); add(c, -1.07, gap); add(d, late, link); add(e * fit, 0, 0)
            }
            count = turns.count
        }

        var norm = 0.0
        var area = 0.0
        for j in 0..<(count - 1) {
            let p = turns[j]
            let q = turns[j + 1]
            let w = (q.a + q.b - p.a - p.b) * 0.5
            norm += w
            area += w * p.k
        }
        let bias = (x1 - x0) / max(1e-6, norm)

        func applyScale(_ t: Double) {
            var prev = 0.0
            var curX = x0
            var prevEnd = start
            for j in 0..<count {
                turns[j].x = curX + prev * (turns[j].a - prevEnd)
                turns[j].prev = prev
                turns[j].slope = (j == count - 1) ? 0.0 : (bias + t * (turns[j].k - area / max(1e-6, norm)))
                turns[j].delta = turns[j].slope - prev
                curX = turns[j].x + (turns[j].b - turns[j].a) * 0.5 * (prev + turns[j].slope)
                prev = turns[j].slope
                prevEnd = turns[j].b
            }
        }

        func evalElev(_ s: Double) -> Double {
            if let hill = builtHill {
                let up = s <= hill.summit
                let inv = up ? hill.up : hill.down
                let t2 = satD((up ? s - start : hill.end - s) * inv)
                let baseY = up ? y0 : hill.y1
                return baseY + (hill.peak - baseY) * t2 * t2 * t2 * (8.0 + t2 * (-11.0 + 4.0 * t2))
            }
            let j = s < heights[1].0 ? 0 : (s < heights[2].0 ? 1 : 2)
            let a = heights[j]
            let b = heights[j + 1]
            let t = satD((s - a.0) / max(1e-6, b.0 - a.0))
            return mixD(a.1, b.1, contourD(t))
        }

        func evalX(_ s: Double) -> Double {
            for b in turns {
                if s <= b.a { return b.x + (s - b.a) * b.prev }
                if s < b.b {
                    let l = b.b - b.a
                    let u = (s - b.a) / l
                    return b.x + b.prev * (s - b.a) + 0.5 * b.delta * l * (u - sin(.pi * u) / .pi)
                }
            }
            return x1
        }

        var fixed = [Double](repeating: 0, count: n)
        var swing = [Double](repeating: 0, count: n)
        var dyz = [Double](repeating: 0, count: n)
        var arc = [Double](repeating: 0, count: n)

        applyScale(0.0)
        var prevX = x0
        var prevY = y0
        for j in 1..<n {
            let s = start + 0.25 * Double(j)
            let px = evalX(s)
            let py = evalElev(s)
            fixed[j] = px - prevX
            let dy = py - prevY
            dyz[j] = 0.0625 + dy * dy
            prevY = py
            prevX = px
        }

        applyScale(1.0)
        prevX = x0
        for j in 1..<n {
            let px = evalX(start + 0.25 * Double(j))
            swing[j] = px - prevX - fixed[j]
            prevX = px
        }

        // Newton-solve turn amplitude so every 720m station sector has exact arc length D = 734m
        var amp = 0.3
        for _ in 0..<8 {
            var d = 0.0
            var g = 0.0
            for j in 1..<n {
                let dx = fixed[j] + amp * swing[j]
                let v = sqrt(dyz[j] + dx * dx)
                d += v
                g += dx * swing[j] / max(1e-9, v)
                arc[j] = d
            }
            if abs(d - D) < 1e-9 { break }
            amp += (D - d) / g
        }
        applyScale(amp)
        arc[n - 1] = D
        self.arc = arc

        func metres(_ s: Double) -> Double {
            let u = min(Double(n - 1), max(0.0, (s - start) * 4.0))
            let j = min(n - 2, Int(floor(u)))
            return base + mixD(arc[j], arc[j + 1], u - Double(j))
        }

        for j in 0..<count {
            let p = turns[j]
            let mid = (p.prev + p.slope) * 0.5
            let radius = 2.0 * (p.b - p.a) * pow(1.0 + mid * mid, 1.5) / (.pi * max(1e-5, abs(p.delta)))
            turns[j].afterStraight = (j == 0 && approach > 0)
            turns[j].tight = radius <= 100.0
            turns[j].outside = p.delta >= 0 ? -1.0 : 1.0
            turns[j].direction = p.delta >= 0 ? 1 : -1
            turns[j].start = metres(p.a)
            turns[j].end = metres(p.b)
            turns[j].length = turns[j].end - turns[j].start
            turns[j].until = min(turns[j].end + 25.0, j < count - 1 ? metres(turns[j + 1].a) : base + D)
            turns[j].apex = round(metres((p.a + p.b) * 0.5))
            let rawSpd = max(50.0, min(100.0, 6.6 * sqrt(radius)))
            turns[j].speed = Int(round(rawSpd / 5.0)) * 5
            turns[j].tilt = (p.bank < 0.34 && !turns[j].tight) ? 0.0 : turns[j].outside * (0.035 + 0.06 * p.bank)
        }
        self.turns = turns

        if !quiet && meadow(i) {
            self.glade = Glade(centre: start + 310.0 + rand() * 100.0, span: 100.0 + rand() * 68.0, phase: rand() * 6.0)
            self.opening = nil
        } else {
            self.glade = nil
            if quiet ? (base <= 28800 && base + D > 28800) : noise(i, 94) < 0.43 {
                self.opening = Opening(
                    side: noise(i, 95) < 0.5 ? -1.0 : 1.0,
                    centre: start + 160.0 + noise(i, 96) * 400.0,
                    span: 40.0 + 35.0 * noise(i, 97),
                    phase: noise(i, 98) * .pi * 2.0
                )
            } else {
                self.opening = nil
            }
        }
    }

    func x(_ s: Double, slope: Bool = false) -> Double {
        for b in turns {
            if s <= b.a {
                return slope ? b.prev : b.x + (s - b.a) * b.prev
            }
            if s < b.b {
                let l = b.b - b.a
                let u = (s - b.a) / l
                if slope {
                    return b.prev + 0.5 * b.delta * (1.0 - cos(.pi * u))
                } else {
                    return b.x + b.prev * (s - b.a) + 0.5 * b.delta * l * (u - sin(.pi * u) / .pi)
                }
            }
        }
        return slope ? 0.0 : endX
    }

    func elev(_ s: Double, grade: Bool = false) -> Double {
        if let hill = hill {
            let up = s <= hill.summit
            let inv = up ? hill.up : hill.down
            let t2 = satD((up ? s - start : hill.end - s) * inv)
            let baseY = up ? hill.y0 : hill.y1
            if grade {
                return (up ? 1.0 : -1.0) * inv * (hill.peak - baseY) * 4.0 * t2 * t2 * (1.0 - t2) * (6.0 - 5.0 * t2)
            }
            return baseY + (hill.peak - baseY) * t2 * t2 * t2 * (8.0 + t2 * (-11.0 + 4.0 * t2))
        }
        let j = s < heights[1].0 ? 0 : (s < heights[2].0 ? 1 : 2)
        let a = heights[j]
        let b = heights[j + 1]
        let l = max(1e-6, b.0 - a.0)
        let t = satD((s - a.0) / l)
        if grade {
            return (b.1 - a.1) * 30.0 * t * t * (1.0 - t) * (1.0 - t) / l
        }
        return mixD(a.1, b.1, contourD(t))
    }

    func metres(_ s: Double) -> Double {
        let n = Self.samplesN
        let u = min(Double(n - 1), max(0.0, (s - start) * 4.0))
        let j = min(n - 2, Int(floor(u)))
        return base + mixD(arc[j], arc[j + 1], u - Double(j))
    }

    func station(_ m: Double) -> Double {
        let q = m - base
        var a = 0
        var b = Self.samplesN - 1
        while a + 1 < b {
            let j = (a + b) >> 1
            if arc[j] < q { a = j } else { b = j }
        }
        let denom = max(1e-9, arc[b] - arc[a])
        return start + 0.25 * (Double(a) + (q - arc[a]) / denom)
    }

    func bank(_ s: Double) -> Double {
        for b in turns {
            if s <= b.a - 5.0 { break }
            if s < b.b + 5.0 {
                let t = (s - b.a + 5.0) / (b.b - b.a + 10.0)
                return b.tilt * contourD(min(1.0, t / 0.48, (1.0 - t) / 0.41))
            }
        }
        return 0.0
    }

    func gladeWidth(_ s: Double, side: Double) -> Double {
        if let g = glade {
            let q = s - g.centre
            let fall = contourD(satD((g.span + 105.0 - abs(q + side * 13.0)) / 105.0))
            return fall * (27.0 + 6.0 * sin(q * 0.035 + side + g.phase) + 3.0 * cos(0.07 * q - side) + 1.2 * sin(q * 0.16))
        }
        if let p = opening, side == p.side {
            let d = s - p.centre
            let margin = p.span - abs(d)
            if margin <= 0 { return 0.0 }
            return contourD(min(1.0, margin / (p.span * 0.48))) * (9.48 + 0.38 * sin(d * 0.13 + p.phase) + 0.21 * cos(d * 0.28))
        }
        return 0.0
    }

    func straightShift(_ s: Double) -> Double {
        guard let p = straight, p.shift != 0 else { return 0.0 }
        let d = s - p.centre
        let margin = d < 0 ? (p.span + d - 26.0) : (p.span - d - 8.0)
        if margin <= 0 { return 0.0 }
        return p.shift * (margin >= 48.0 ? 1.0 : contourD(margin / 48.0))
    }
}

// MARK: - Road (literal port of the upstream route, both modes)

struct Verge { var start, end, length, until: Double; var tight: Bool; var outside: Double; var a = 0.0, b = 0.0 }

final class RoadSystem {
    let mode: GameMode
    let seed: UInt32
    var endless: Bool { mode == .rally }
    var seedCode: String { String(format: "%08X", seed) }

    static let sprintRouteLength: Double = 2500.0
    static let stationLimit = 2500 + 192
    static let sprintBends: [(Double, Double, Double)] = [
        (34, 108, 0.30), (120, 232, -0.31), (252, 322, 0.315), (343, 410, -0.335),
        (438, 532, 0.038), (544, 588, 0.0), (634, 752, -0.255), (795, 892, 0.334),
        (903, 973, -0.267), (987, 1059, 0.346), (1127, 1244, -0.17), (1260, 1328, -0.33),
        (1346, 1447, 0.266), (1512, 1614, -0.345), (1631, 1690, 0.216), (1710, 1778, -0.19),
        (1804, 1920, 0.356), (1929, 2028, -0.28), (2052, 2118, 0.32), (2152, 2246, -0.39),
        (2272, 2360, 0.0)
    ]
    static let sprintBendSpeeds: [Int] = [
        80, 72, 58, 55, 77, 92, 95, 70, 58, 58, 80, 87, 68, 70, 55, 68, 76, 65, 56, 60, 78
    ]
    static let sprintHighPoints: [(Double, Double)] = [
        (100, 0), (268, 8.2), (459, -2.1), (736, 13.3), (998, -1.7),
        (1232, 11.0), (1511, -5.7), (1749, 8.2), (1965, -3.6), (2227, 12.4), (2445, 1.3)
    ]
    static let sprintBankedSpecs: [(Int, Double)] = [
        (3, 4.6), (4, 3.2), (8, 5.2), (10, 5.7), (11, 4.1), (15, 5.4), (18, 3.5), (19, 5.6), (20, 4.0)
    ]
    static let sprintGladeBounds: [(Double, Double, Double)] = [
        (1010, 0, 0), (1048, 5, 9), (1100, 19, 26), (1145, 29, 21), (1190, 37, 29), (1238, 32, 39),
        (1290, 25, 36), (1330, 31, 24), (1373, 26, 19), (1400, 19, 22), (1458, 9, 6), (1500, 0, 0)
    ]
    static let sprintLampDefs: [(Double, Double, Float)] = [
        (-75, -1, 0), (-34, 1, 1), (-6, -1, 1), (32, 1, 1), (65, -1, 0), (103, 1, 0),
        (203, -1, 1), (241, 1, 1), (283, -1, 0), (320, 1, 0), (363, 1, 1), (407, -1, 1),
        (505, -1, 0), (547, 1, 0), (581, -1, 1), (612, 1, 1), (658, -1, 0), (726, 1, 0),
        (814, -1, 1), (851, -1, 1), (898, 1, 0), (938, 1, 0), (1004, -1, 1), (1043, -1, 1),
        (1148, 1, 0), (1194, 1, 0), (1240, 1, 0), (1310, 1, 1), (1357, -1, 1), (1409, -1, 1),
        (1507, 1, 0), (1554, 1, 0), (1600, 1, 1), (1645, -1, 1), (1691, -1, 1), (1740, 1, 0),
        (1793, 1, 0), (1898, -1, 1), (1941, -1, 1), (1988, 1, 1), (2032, 1, 0), (2073, 1, 0),
        (2127, -1, 1), (2175, -1, 1), (2223, 1, 0), (2264, 1, 0), (2361, -1, 1), (2414, -1, 1),
        (2454, 1, 0), (2496, 1, 1), (2538, -1, 1), (2592, 1, 0), (2630, 1, 0)
    ]

    static let lanternWaveStart = 48300.0, waveForestStart = 48800.0, waveForestFull = 49100.0
    static let lampOffset = 6.75, bulbOffset = 3.06

    private var bankedTurns: [(Double, Double, Double)] = []
    private var routeTable: [Double] = []
    private(set) var verges: [Verge] = []
    private(set) var finishStation = 0.0
    private(set) var worldEnd = 0
    /// apex metres, end metres, direction, advised km/h
    struct Note: Equatable { var apex, end: Double; var direction: Int; var speed: Int }
    private(set) var bendNotes: [Note] = []
    private(set) var restartPoints: [Double] = []
    private(set) var roadLamps: [(s: Double, side: Double, w: Int)] = []
    private var cache: [Int: RallySector] = [:]
    private var order: [Int] = []
    private var hot: RallySector?
    private(set) var surface: RoadMesh!
    /// granular snow map, generated once per seed
    var snowGrain: [UInt8]?
    var trunkBins: [Int: [TreeTrunk]] = [:]

    init(mode: GameMode, seed: UInt32) {
        self.mode = mode
        self.seed = seed
        if mode == .sprint {
            let B = Self.sprintBends
            bankedTurns = Self.sprintBankedSpecs.map { (n, deg) in
                let (a, b, k) = B[n - 1], prev = n >= 2 ? B[n - 2].2 : 0
                return (a - (n == 4 ? 6 : 11), b + (n == 3 ? 6 : 10), -(k > prev ? 1 : -1) * tan(deg * .pi / 180))
            }
            let count = Self.stationLimit * 4 + 1
            routeTable = [Double](repeating: 0, count: count)
            for i in 1..<count {
                let s0 = Double(i - 1) * 0.25, s1 = Double(i) * 0.25
                let dx = roadX(s1) - roadX(s0), dy = roadElevation(s1) - roadElevation(s0)
                routeTable[i] = routeTable[i - 1] + sqrt(0.0625 + dx * dx + dy * dy)
            }
            for (i, bend) in B.enumerated() {
                let (a, b, k) = bend, prev = i > 0 ? B[i - 1].2 : 0, mid = (k + prev) * 0.5
                let radius = 2 * (b - a) * pow(1 + mid * mid, 1.5) / (.pi * abs(k - prev))
                let start = trackDistance(a), end = trackDistance(b), tight = radius <= 100
                let next: Double? = i + 1 < B.count ? B[i + 1].0 : nil
                let until = tight ? min(end + 25, next.map { trackDistance($0) } ?? Self.sprintRouteLength) : end
                verges.append(Verge(start: start, end: end, length: end - start, until: until, tight: tight,
                                    outside: k > prev ? -1 : 1, a: a, b: b))
                bendNotes.append(Note(apex: jsRound(trackDistance((a + b) * 0.5)), end: end, direction: k > prev ? 1 : -1, speed: Self.sprintBendSpeeds[i]))
                restartPoints.append(i < 5 ? [0, 108, 231, 327, 426][i] : floor(start - 19))
            }
            finishStation = roadStation(Self.sprintRouteLength)
            worldEnd = Int(ceil(finishStation)) + 156
            roadLamps = Self.sprintLampDefs.map { (roadStation($0.0), $0.1, Int($0.2)) }
        }
        surface = RoadMesh(road: self)
    }

    func sector(atIndex i: Int) -> RallySector {
        if let h = hot, h.index == i { return h }
        if let c = cache[i] { hot = c; return c }
        let v = RallySector(index: i, seed: seed)
        if order.count >= 12 { cache[order.removeFirst()] = nil }
        cache[i] = v; order.append(i); hot = v
        return v
    }
    @inline(__always) func sector(_ s: Double) -> RallySector { sector(atIndex: max(0, Int(floor(s / RallySector.sectorL)))) }

    func roadSlope(_ s: Double) -> Double {
        if endless { return sector(s).x(s, slope: true) }
        var prev = 0.0
        for (a, b, k) in Self.sprintBends {
            if s <= a { return prev }
            if s < b { return prev + (k - prev) * (0.5 - 0.5 * cos(.pi * (s - a) / (b - a))) }
            prev = k
        }
        return prev
    }
    func roadX(_ s: Double) -> Double {
        if endless { return sector(s).x(s) }
        var x = -6.0, prev = 0.0
        for (a, b, k) in Self.sprintBends {
            if s <= a { break }
            let length = b - a, u = min(1, (s - a) / length)
            x += (k - prev) * (0.5 * length * (u - sin(.pi * u) / .pi) + max(0, s - b))
            prev = k
        }
        return x
    }
    func profileAt(_ s: Double, _ grade: Bool) -> Double {
        if endless { return sector(s).elev(s, grade: grade) }
        let H = Self.sprintHighPoints
        var (a, y) = H[0]
        if s <= a { return grade ? 0 : y }
        for i in 1..<H.count {
            let (b, z) = H[i]
            if s < b {
                let t = (s - a) / (b - a)
                return grade ? (z - y) * 30 * t * t * (1 - t) * (1 - t) / (b - a) : mixD(y, z, contourD(t))
            }
            a = b; y = z
        }
        return grade ? 0 : y
    }
    func roadElevation(_ s: Double) -> Double { profileAt(s, false) }
    func roadTilt(_ s: Double) -> Double {
        let k = roadSlope(s), d = 1 + k * k
        var tilt = profileAt(s, true) * k / d
        if endless { return tilt + sector(s).bank(s) / sqrt(d) }
        for (a, b, slope) in bankedTurns {
            if s <= a { break }
            if s < b {
                let t = (s - a) / (b - a)
                tilt += slope * contourD(min(1, t / 0.48, (1 - t) / 0.41)) / sqrt(d)
                break
            }
        }
        return tilt
    }
    func bankReach(_ off: Double) -> Double {
        let x = abs(off)
        return x <= 8 ? off : (off > 0 ? 1 : -1) * (8 + 4 * tanh((x - 8) / 4))
    }
    func roadLevel(_ s: Double, off: Double = 0) -> Double { roadElevation(s) + bankReach(off) * roadTilt(s) }
    func roadAt(_ s: Double, x: Double) -> Double { roadLevel(s, off: x - roadX(s)) }

    func trackDistance(_ s: Double) -> Double {
        if s <= 0 { return s }
        if endless { return sector(s).metres(s) }
        let i = Int(floor(s * 4))
        if i >= routeTable.count - 1 { return routeTable[routeTable.count - 1] + s - Double(Self.stationLimit) }
        return mixD(routeTable[i], routeTable[i + 1], 4 * s - Double(i))
    }
    func roadStation(_ m: Double) -> Double {
        if m <= 0 { return m }
        if endless { return sector(atIndex: Int(floor(m / RallySector.sectorD))).station(m) }
        var a = 0, b = routeTable.count - 1
        if m >= routeTable[b] { return Double(Self.stationLimit) + m - routeTable[b] }
        while a + 1 < b {
            let k = (a + b) >> 1
            if routeTable[k] < m { a = k } else { b = k }
        }
        return 0.25 * (Double(a) + (m - routeTable[a]) / (routeTable[b] - routeTable[a]))
    }

    func outerWidening(_ s: Double, _ side: Double) -> Double {
        let sec: RallySector? = endless ? sector(s) : nil
        if let sec { let d = sec.straightShift(s); if d != 0 { return d } }
        let m = trackDistance(s)
        func one(_ start: Double, _ end: Double, _ length: Double, _ until: Double, _ tight: Bool, _ outside: Double) -> Double? {
            if m <= start { return 0 }
            if m >= until { return nil }
            if side != outside { return 0 }
            if tight {
                let entry = 1 + (m - start - 0.55 * length) / 24, exit = (until - m) / (until - end + 5)
                return 2.5 * contourD(max(0, min(1, entry, exit)))
            }
            let u = (m - start) / length
            let t = max(0, min(1, (u - 0.34) / 0.21, (1 - u) / 0.35))
            return 2 * t * t * (3 - 2 * t)
        }
        if let sec {
            for v in sec.turns { if let r = one(v.start, v.end, v.length, v.until, v.tight, v.outside) { return r } }
        } else {
            for v in verges { if let r = one(v.start, v.end, v.length, v.until, v.tight, v.outside) { return r } }
        }
        return 0
    }
    func bendTreeSetback(_ s: Double) -> Double {
        func one(_ a: Double, _ b: Double) -> Double? {
            if s <= a { return 0 }
            if s < b {
                let m = trackDistance(s)
                let t = min(1, (m - trackDistance(a)) / 6, (trackDistance(b) - m) / 6)
                return t * t * (3 - 2 * t)
            }
            return nil
        }
        if endless { for v in sector(s).turns { if let r = one(v.a, v.b) { return r } } }
        else { for (a, b, _) in Self.sprintBends { if let r = one(a, b) { return r } } }
        return 0
    }
    func waveWoodland(_ m: Double) -> Double { 1 - smoothEdge(59600, 62000, m) }
    func lanternDensity(_ m: Double, brush: Bool = false) -> Double {
        if m <= 20300 || m >= 62000 { return 1 }
        if m < 30000 {
            if brush || m >= 27300 { return 1 }
            if m < 21300 { return 1 - 0.8 * contourD((m - 20300) / 1000) }
            if m <= 26300 { return 0.2 }
            return 0.2 + 0.8 * contourD((m - 26300) / 1000)
        }
        if m < 30300 { return 1 - contourD((m - 30000) / 300) }
        if m <= Self.waveForestStart { return 0 }
        return smoothEdge(Self.waveForestStart, Self.waveForestFull, m)
    }
    func gladeWidth(_ s: Double, side: Double, planting: Bool = false) -> Double {
        if endless {
            let sec = sector(s), gap = sec.gladeWidth(s, side: side), m = trackDistance(s)
            if m <= 26300 || m >= 62000 { return gap }
            if m >= Self.lanternWaveStart {
                let opening = gap * (1 - waveWoodland(m))
                if planting { return opening }
                return mixD(opening, 65, pow(1 - lanternDensity(m), 3))
            }
            let close = contourD(satD((m - 26300) / 1000)) * (1 - contourD(satD((m - 30000) / 300)))
            let edge = gap != 0 && close != 0 && sec.glade != nil ? gap * (1 - close) : gap
            if planting || m <= 30000 { return edge }
            let bare = 1 - lanternDensity(m)
            return mixD(edge, 65, m < 30300 ? bare : bare * bare * bare)
        }
        let m = trackDistance(s)
        if m <= 1010 || m >= 1500 { return 0 }
        var i = 1
        while m > Self.sprintGladeBounds[i].0 { i += 1 }
        let a = Self.sprintGladeBounds[i - 1], b = Self.sprintGladeBounds[i]
        let t = (m - a.0) / (b.0 - a.0)
        let width = mixD(side < 0 ? a.1 : a.2, side < 0 ? b.1 : b.2, t * t * (3 - 2 * t))
        let ripple = 1.35 * sin(0.099 * m + side * 0.9) + 0.78 * sin(0.178 * m - 1.6 * side)
        return width + ripple * min(1, width / 12)
    }
    func roadSurface(_ s: Double, off: Double) -> RoadSurfaceSample { surface.sample(s, off) }

    func upcomingNote(_ m: Double) -> Note? {
        if !endless { return bendNotes.first { m < $0.end - 4 } }
        func note(_ p: RallySector.Turn) -> Note { Note(apex: p.apex, end: p.end, direction: p.direction, speed: p.speed) }
        let i = max(0, Int(floor(m / RallySector.sectorD)))
        for p in sector(atIndex: i).turns where m < p.end - 4 { return note(p) }
        return note(sector(atIndex: i + 1).turns[0])
    }
    func bendsBetween(_ lo: Double, _ hi: Double) -> [RallySector.Turn] {
        var out: [RallySector.Turn] = []
        let a = max(0, Int(floor(lo / RallySector.sectorL))), b = max(0, Int(floor(hi / RallySector.sectorL)))
        for i in a...b { for p in sector(atIndex: i).turns where p.b >= lo && p.a <= hi { out.append(p) } }
        return out
    }

    // MARK: lamps, wires, verge markers

    func fixtureNoise(_ index: Int, _ salt: UInt32) -> Double {
        var x = seed ^ (UInt32(truncatingIfNeeded: index) &* 2654435769) ^ salt
        x = (x ^ (x >> 16)) &* 2146121005
        x = (x ^ (x >> 15)) &* 2221713035
        return Double(x ^ (x >> 16)) / 4294967296
    }
    private static let lampsPerBlock = 106
    private func lampSection(_ block: Int) -> (sparse: Int, pinkStart: Int?) {
        let base = block * Self.lampsPerBlock - 3 - Int(seed % 6)
        let sparse = base + 11 * (5 + Int(2 * fixtureNoise(block, 43474))) - 3
        let pink = block % 6 == 1 + Int(5 * fixtureNoise(0, 15895))
            ? base + 11 * (1 + Int(3 * fixtureNoise(block, 60777))) + Int(2 * fixtureNoise(block, 51975)) : nil
        return (sparse, pink)
    }
    private func fdiv(_ a: Int, _ b: Int) -> Int { Int(floor(Double(a) / Double(b))) }
    func lampSlot(_ s: Double) -> Int {
        let grid = Int(jsRound((s + 6) / 42))
        let original = grid - fdiv(grid + 3 + Int(seed % 6), 12)
        if original < 0 { return original }
        let block = original / 110, i = original - 4 * block
        let sparse = lampSection(block).sparse
        if i < sparse { return i }
        if i >= sparse + 6 { return i - 4 }
        return i < sparse + 3 ? sparse : sparse + 1
    }
    struct Lamp { var s: Double; var w: Int; var index: Int; var active = true }
    func ordinaryLamp(_ i: Int) -> Lamp {
        let block = i < 0 ? 0 : i / Self.lampsPerBlock
        let (sparse, pink) = lampSection(block)
        let j = i + 4 * block + (i < sparse ? 0 : i < sparse + 2 ? 2 : 4)
        let grid = j + fdiv(j + 3 + Int(seed % 6), 11)
        let shift: Double = i == sparse ? -18 : i == sparse + 1 ? 18 : 0
        let s = Double(42 * grid - 6) + 8 * (fixtureNoise(j, 11) - 0.5) + shift
        let rose = pink.map { i >= $0 && i < $0 + 10 } ?? false
        return Lamp(s: s, w: rose ? 2 : (fixtureNoise(j, 23) < 0.53 ? 1 : 0), index: j)
    }
    private lazy var approachSites: [Int: (s: Double, w: Int)] = {
        var sites: [Int: (s: Double, w: Int)] = [:], prev = Int.min / 2
        for j in 0...14 {
            let m = 30300 + 4000 * (pow(20, Double(j) / 14) - 1) / 19, s = roadStation(m)
            var k = lampSlot(s)
            for n in [k - 1, k + 1] where abs(ordinaryLamp(n).s - s) < abs(ordinaryLamp(k).s - s) { k = n }
            prev = max(prev + 1, k)
            sites[prev] = (s, j % 2)
        }
        return sites
    }()
    func lampFixture(_ i: Int) -> Lamp {
        var p = ordinaryLamp(i)
        if !endless || p.s < 20500 || p.s > 62000 { return p }
        let m = trackDistance(p.s)
        if m < 21300 || m >= 62000 { return p }
        let lead = 35300.0
        if m < 30000 { p.active = Double(i * 2 % 5) <= 0.5 + 4 * (1 - smoothEdge(21300, 26300, m)) }
        else if m < 34800 {
            if let t = approachSites[i] { p.s = t.s; p.w = t.w }
            else { p.active = m < 30270 && Double(i * 2 % 5) <= 0.5 + 4 * smoothEdge(30000, 30270, m) }
        } else if abs(m - 48300) < 300 {
            let s = roadStation(48300)
            p.active = lampSlot(s) == i
            if p.active { p.s = s; p.w = 1 }
        } else if m < 48300 {
            let j = Int(jsRound((m - lead) / 1000)), target = lead + 1000 * Double(j)
            p.active = j >= 0 && j <= 10 && abs(m - target) < 300 && lampSlot(roadStation(target)) == i
            if p.active { p.s = roadStation(target); p.w = j == 0 ? 1 : 2 + j }
        } else {
            p.active = (Double(i) * 0.618033988749895).truncatingRemainder(dividingBy: 1) < smoothEdge(48300, 62000, m)
        }
        return p
    }
    func ordinaryWire(_ i: Int) -> Double? {
        let s = Double(-14 + 36 * i), near = lampSlot(s)
        var prev = ordinaryLamp(near - 1).s
        for j in near...(near + 1) {
            let next = ordinaryLamp(j).s
            if next - prev > 70 && next - prev < 95 && s > prev + 4 && s < next - 4 { return nil }
            if abs(s - prev) < 2.4 { return prev + 2.4 }
            prev = next
        }
        return abs(s - prev) < 2.4 ? prev + 2.4 : s
    }
    func wireSite(_ i: Int) -> Double? {
        guard let s = ordinaryWire(i) else { return nil }
        if !endless || s < 20500 || s > 62000 { return s }
        let m = trackDistance(s)
        if m < 21300 || m >= 62000 { return s }
        if m >= 30300 && m < 48300 { return nil }
        let density = m < 30300 ? 1 - smoothEdge(21300, 30300, m) : smoothEdge(48300, 62000, m)
        return (Double(fdiv(i, 4)) * 0.618033988749895).truncatingRemainder(dividingBy: 1) < density ? s : nil
    }
    struct Marker { var m, s, side, x, y, yaw: Double; var id: Int { Int(jsRound(m * 1000)) * 2 + (side > 0 ? 1 : 0) } }
    func layOutMarkers(_ centre: Double = 0) -> [Marker] {
        var poles: [Double] = [], starts: [Double] = []
        if endless {
            let lo = centre - 188, hi = centre + 228
            starts = bendsBetween(lo, hi).filter { $0.a >= lo && $0.a <= hi && $0.tight }.map { $0.start }
            let lamp = lampSlot(centre), wire = Int(jsRound((centre + 14) / 36))
            for i in (lamp - 7)...(lamp + 7) { let p = lampFixture(i); if p.active { poles.append(trackDistance(p.s)) } }
            for i in (wire - 7)...(wire + 7) { if let s = wireSite(i) { poles.append(trackDistance(s)) } }
        } else {
            starts = verges.filter { $0.tight }.map { $0.start }
            for l in roadLamps { poles.append(trackDistance(l.s)) }
            var s = -86.0
            while s < Double(worldEnd - 12) { poles.append(trackDistance(s)); s += 36 }
        }
        poles.sort()
        var sites: [Marker] = []
        for start in starts { for ahead in [40.0, 20, 9, 3] {
            let target = start - ahead
            var lo = target, hi = target
            for p in poles.reversed() where abs(p - lo) < 1.5 { lo = p - 1.5 }
            for p in poles where abs(p - hi) < 1.5 { hi = p + 1.5 }
            let m = target - lo < hi - target ? lo : hi
            let s = roadStation(m), approach = roadStation(m - 25)
            for side in [-1.0, 1.0] {
                let offset = side * (roadSurface(s, off: side).edge + 0.525), x = roadX(s) + offset
                sites.append(Marker(m: m, s: s, side: side, x: x, y: roadSurface(s, off: offset).worldHeight,
                                    yaw: atan2(roadX(approach) - x, s - approach)))
            }
        } }
        if endless { sites = sites.enumerated().sorted { a, b in
            a.element.s != b.element.s ? a.element.s < b.element.s : a.element.side != b.element.side ? a.element.side < b.element.side : a.offset < b.offset }.map { $0.element } }
        return sites
    }

    // MARK: trunk collisions

    func indexTrunk(_ t: TreeTrunk, into bins: inout [Int: [TreeTrunk]]) {
        let reach = 2.6 + t.radius
        for b in Int(floor((t.s - reach) / 8))...Int(floor((t.s + reach) / 8)) { bins[b, default: []].append(t) }
    }
}

@inline(__always) func jsRound(_ x: Double) -> Double { floor(x + 0.5) }
