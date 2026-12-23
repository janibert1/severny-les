import Foundation
import simd

@inline(__always) func jsSign(_ x: Double) -> Double { x > 0 ? 1 : (x < 0 ? -1 : 0) }
typealias V3 = SIMD3<Double>
struct Pose { var p: V3; var q: simd_quatd
    var matrix: simd_float4x4 { var m = simd_float4x4(simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real)))
        m.columns.3 = SIMD4(Float(p.x), Float(p.y), Float(p.z), 1); return m } }

/// Marker/chevron knock-over physics (upstream makeMarkerMotion).
final class MarkerMotion {
    struct Site { var x, y, s, yaw: Double }
    private struct Moving { var i: Int; var x, s, tx, ts: Double; var axis: V3; var yaw: simd_quatd; var theta = 0.0, omega: Double, slide: Double, lift = 0.0, vy: Double; var landed = false }
    unowned let road: RoadSystem
    private(set) var sites: [Site] = []
    var poses: [Pose] = []
    private var down: [Bool] = [], moving: [Moving] = []
    private var last: (x: Double, s: Double, yaw: Double)?
    /// extra clearance rule (chevrons rest on their panel corners)
    var adjust: ((V3, simd_quatd) -> V3)?
    /// station range touched since the shadow maps last looked
    var dirty: ClosedRange<Double>?
    var revision = 0

    init(road: RoadSystem) { self.road = road }
    private func snow(_ x: Double, _ s: Double) -> Double { road.roadSurface(s, off: x - road.roadX(s)).worldHeight }
    private func write(_ i: Int, _ p: V3, _ q: simd_quatd) {
        poses[i] = Pose(p: adjust?(p, q) ?? p, q: q)
        let a = min(p.z, -sites[i].s), b = max(p.z, -sites[i].s)
        dirty = dirty.map { min($0.lowerBound, a)...max($0.upperBound, b) } ?? a...b
        revision += 1
    }
    private func stand(_ i: Int) { let p = sites[i]; write(i, V3(p.x, p.y, -p.s), simd_quatd(angle: p.yaw, axis: V3(0, 1, 0))) }
    /// previous[i] = index of the same marker in the old list, or -1
    func replace(_ next: [Site], previous: [Int]? = nil) {
        let oldPoses = poses, oldDown = down
        sites = next
        poses = .init(repeating: Pose(p: .zero, q: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)), count: next.count)
        down = .init(repeating: false, count: next.count)
        var where_: [Int: Int] = [:]
        for i in next.indices {
            let old = previous?[i] ?? -1
            if old < 0 { stand(i); continue }
            poses[i] = oldPoses[old]; down[i] = oldDown[old]; where_[old] = i
        }
        moving = moving.compactMap { m in where_[m.i].map { var c = m; c.i = $0; return c } }
        revision += 1
    }
    func reset() { down = .init(repeating: false, count: sites.count); moving.removeAll(); last = nil; for i in sites.indices { stand(i) } }

    private func strike(_ i: Int, _ c: CarState, _ cb: Double, _ sb: Double, _ dx: Double, _ ds: Double) {
        let x = dx * cb - ds * sb, z = dx * sb + ds * cb
        let bx = max(-0.705, min(0.705, x)), bz = max(-2.16, min(2.13, z)), rx = x - bx, rz = z - bz, d2 = rx * rx + rz * rz
        if d2 > 0.238 * 0.238 { return }
        let p = sites[i], d = sqrt(d2), vx = c.v + c.yawRate * bz, vz = c.u - c.yawRate * bx, speed = hypot(vx, vz)
        if speed < 1e-6 { return }
        let nx = d > 1e-6 ? rx / d : vx / speed, nz = d > 1e-6 ? rz / d : vz / speed
        let wx = cb * nx + sb * nz, ws = cb * nz - sb * nx, a = cos(p.yaw), b = sin(p.yaw)
        if d > 0.17 + 0.0625 * abs(a * wx + b * ws) + 0.026 * abs(b * wx - a * ws) { return }
        let closing = vx * nx + vz * nz
        if closing <= 0 { return }
        let push = 0.65 * closing + 0.28 * speed
        let ax = 0.47 * (cb * vx + sb * vz) + push * wx, as_ = 0.47 * (cb * vz - sb * vx) + push * ws
        let scale = 1 / hypot(ax, as_), tx = ax * scale, ts = as_ * scale, hit = min(42, 0.82 * closing + 0.18 * speed)
        down[i] = true
        if !c.crashing { c.registerImpact(kind: "marker", side: max(-1, min(1, x / 0.88)), speed: hit, fatal: false) }
        moving.append(Moving(i: i, x: p.x, s: p.s, tx: tx, ts: ts, axis: V3(-ts, 0, -tx), yaw: simd_quatd(angle: p.yaw, axis: V3(0, 1, 0)),
                             omega: 1.75 + 1.12 * hit, slide: 0.58 * hit, vy: min(0.94, max(0, hit - 4) * 0.045)))
    }
    private func update(_ m: inout Moving, _ h: Double) -> Bool {
        let drag = exp(-(m.landed ? 14 : 7.6) * h), run = m.slide * h * (1 + drag) * 0.5
        m.slide *= drag; m.x += m.tx * run; m.s += m.ts * run
        m.vy -= 9.81 * h; m.lift += m.vy * h
        if m.lift < 0 { m.lift = 0; m.vy = 0 }
        m.omega += h * (13.6 * sin(m.theta) - 0.9 * m.omega); m.theta += m.omega * h
        var stop = Double.pi * 0.5
        if m.theta > 0.6 || m.landed {
            for _ in 0..<2 {
                let span = sin(stop), dx = m.tx * span, ds = m.ts * span
                let rise = snow(m.x + dx * 1.01, m.s + ds * 1.01) - snow(m.x - dx * 0.14, m.s - ds * 0.14)
                stop = atan2(1.15 * span, rise)
            }
            if m.theta >= stop || m.landed { m.theta = stop; m.omega = 0; m.landed = true }
        }
        let q = simd_quatd(angle: m.theta, axis: m.axis) * m.yaw
        let done = m.landed && m.slide < 0.012 && m.lift == 0
        var y = snow(m.x, m.s)
        if m.theta > 0.6 || m.landed {
            let dx = sin(m.theta) * m.tx, ds = sin(m.theta) * m.ts, dy = cos(m.theta)
            let release = m.landed ? 1 : min(1, (m.theta - 0.6) / max(0.1, min(0.55, stop - 0.6)))
            var support = -Double.infinity
            let samples = done ? 24 : m.landed ? 12 : 4
            for i in 0..<4 {
                let c = q.act(V3(i & 1 != 0 ? 0.0625 : -0.0625, 0, i & 2 != 0 ? 0.026 : -0.026)), x = m.x + c.x, s = m.s - c.z
                for j in 0...samples {
                    let r = -0.14 + 1.15 * Double(j) / Double(samples)
                    support = max(support, snow(x + dx * r, s + ds * r) - c.y - dy * r)
                }
            }
            y += (support - 8e-3 - y) * release
        }
        write(m.i, V3(m.x, y + m.lift, -m.s), q)
        return done
    }
    func step(_ c: CarState, _ h: Double) {
        let x = c.x, s = c.s, yaw = c.body
        let near = last.map { abs($0.x - x) < 1 && abs($0.s - s) < 1 && abs($0.yaw - yaw) < 0.2 } ?? false
        let (x0, s0, a0) = near ? (last!.x, last!.s, last!.yaw) : (x, s, yaw)
        last = (x, s, yaw)
        var lo = 0, hi = sites.count
        let start = min(s, s0) - 2.55, end = max(s, s0) + 2.55
        while lo < hi { let mid = (lo + hi) >> 1; if sites[mid].s < start { lo = mid + 1 } else { hi = mid } }
        var i = lo
        while i < sites.count && sites[i].s <= end {
            let p = sites[i]
            if !(down[i] || p.x < min(x0, x) - 2.55 || p.x > max(x0, x) + 2.55) {
                let n = max(1, Int(ceil((hypot(x - x0, s - s0) + 2.55 * abs(yaw - a0)) / 0.075)))
                var j = 1
                while j <= n && !down[i] {
                    let f = Double(j) / Double(n), a = a0 + (yaw - a0) * f
                    strike(i, c, cos(a), sin(a), p.x - x0 - (x - x0) * f, p.s - s0 - (s - s0) * f); j += 1
                }
            }
            i += 1
        }
        var k = moving.count - 1
        while k >= 0 { if update(&moving[k], h) { moving.remove(at: k) }; k -= 1 }
    }
}

/// Lamp posts and utility poles with their wires; both can be knocked over.
final class Poles {
    final class Pole {
        let lamp: Bool
        var id = Int.min, x = 0.0, y = 0.0, s = 0.0, height = 0.0, active = false
        var pose = Pose(p: .zero, q: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))
        // lamp only
        var boom = 0.0, side = 1.0, kind = 0, lit = false
        /// bulb x offset in pole space; light = xyz + kind, w < 0 when dark
        var light = SIMD4<Double>(0, 0, 0, -1)
        init(lamp: Bool) { self.lamp = lamp }
        var key: Int { id * 2 + (lamp ? 1 : 0) }
        func tip(_ drop: Double) -> V3 { pose.q.act(V3(0, height - drop, 0)) + pose.p }
    }
    struct Span { var a: Pole; var b: Pole?; var visible = false; var lines = [simd_float4x4](repeating: matrix_identity_float4x4, count: 2) }
    private struct Fall { var s, dx, ds, sx, ss, skidTime, angle, base, age, duration: Double }
    unowned let road: RoadSystem
    private(set) var lamps: [Pole] = [], utilities: [Pole] = [], spans: [Span] = []
    private var fallen: [Int: Fall] = [:], moving: [(Pole, Int)] = []
    private var lampAt: Int?, wireAt: Int?, revision = 0, bound = -1
    private(set) var dirty: Set<Double> = []
    static let utilityHeight = 7.6

    /// sprintLampHeights: upstream draws these from a stream shared with the cabin builder, so they are baked.
    init(road: RoadSystem, sprintLampHeights: [Double]) {
        self.road = road
        if road.endless {
            lamps = (0..<13).map { _ in Pole(lamp: true) }
            utilities = (0..<11).map { _ in Pole(lamp: false) }
            spans = utilities.map { Span(a: $0) }
            ensure(0)
        } else {
            for (i, l) in road.roadLamps.enumerated() {
                let p = Pole(lamp: true); lamps.append(p)
                setLamp(p, i, l.s, l.side, l.w, i < sprintLampHeights.count ? sprintLampHeights[i] : 7.2)
            }
            var prev: Pole?, s = -86.0
            func st(_ m: Double) -> Double { road.roadStation(m) }
            while s < Double(road.worldEnd - 12) {
                let on = !(s > st(103) && s < st(203) || s > st(1043) && s < st(1148) || s > st(1793) && s < st(1898))
                let off = 6.89 + road.outerWidening(s, 1), p = Pole(lamp: false)
                place(p, Int((s + 14) / 36), road.roadX(s) + off, road.roadLevel(s, off: off), s, Self.utilityHeight, on)
                if on { utilities.append(p); if let q = prev { spans.append(Span(a: q, b: p)) }; prev = p } else { prev = nil }
                s += 36
            }
            syncWires()
        }
    }
    private func place(_ p: Pole, _ id: Int, _ x: Double, _ y: Double, _ s: Double, _ h: Double, _ active: Bool) {
        revision += 1
        p.id = id; p.x = x; p.y = y; p.s = s; p.height = h; p.active = active; p.lit = active
        p.pose = Pose(p: V3(x, y, -s), q: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1))
    }
    private func setLamp(_ p: Pole, _ id: Int, _ s: Double, _ k: Double, _ w: Int, _ h: Double) {
        let off = RoadSystem.lampOffset + road.outerWidening(s, k)
        p.boom = off - RoadSystem.bulbOffset; p.side = k; p.kind = w
        place(p, id, road.roadX(s) + k * off, road.roadLevel(s, off: k * off), s, h, true)
        p.light = SIMD4(p.x - k * p.boom, p.y + h - 0.12, -s, Double(w))
    }
    private func anchor(_ i: Int, _ p: Pole) {
        let st = road.wireSite(i), s = st ?? Double(-14 + 36 * i), off = 6.89 + road.outerWidening(s, 1)
        place(p, i, road.roadX(s) + off, road.roadLevel(s, off: off), s, Self.utilityHeight, st != nil)
    }
    private func fill(_ pool: [Pole], _ mid: Int, _ move: (Pole, Int) -> Void) {
        let r = pool.count >> 1, n = pool.count
        for i in (mid - r)...(mid + r) { let p = pool[((i % n) + n) % n]; if p.id != i { move(p, i) } }
    }
    func ensure(_ s: Double) {
        if road.endless {
            let i = road.lampSlot(s), j = Int(jsRound((s + 14) / 36))
            if i != lampAt {
                fill(lamps, i) { p, i in
                    let l = road.lampFixture(i)
                    if l.active { setLamp(p, i, l.s, i % 2 == 0 ? -1 : 1, l.w, 6.9 + road.fixtureNoise(l.index, 41) * 0.65) }
                    else { place(p, i, 0, 0, l.s, 0, false); p.light = SIMD4(0, 0, -l.s, -1) }
                }
                lampAt = i
            }
            if j != wireAt {
                fill(utilities, j) { p, i in anchor(i, p) }
                wireAt = j
                for k in spans.indices {
                    let a = spans[k].a, next = utilities[(k + 1) % utilities.count]
                    if next.id == a.id + 1 { spans[k].b = next } else { let b = Pole(lamp: false), r = revision; anchor(a.id + 1, b); revision = r; spans[k].b = b }
                }
                syncWires()
            }
        }
        if bound != revision {
            if road.endless { fallen = fallen.filter { abs($0.value.s - s) <= 1100 } }
            bind(false)
        }
    }
    private func syncWires() {
        for i in spans.indices {
            let a = spans[i].a
            guard let b = spans[i].b, a.active, b.active else { spans[i].visible = false; continue }
            spans[i].visible = true
            for j in 0..<2 {
                let drop = 0.4 * Double(j), A = a.tip(drop), B = b.tip(drop)
                let shifted = A.x != a.x || A.z != -a.s || A.y != a.y + (a.height - drop) || B.x != b.x || B.z != -b.s || B.y != b.y + (b.height - drop)
                var sag = 1.0
                if shifted {
                    let slack = simd_length(V3(a.x - b.x, a.y - b.y, a.s - b.s)) - simd_distance(A, B)
                    let clearance = (A.y - a.y + B.y - b.y) / (a.height + b.height - 2 * drop)
                    sag = max(0.22, min(2.6, 1 + 0.45 * slack)) * max(0.04, min(1, clearance))
                }
                // unit cable: 36 m along -z, 1 m of sag
                let t = (A - B) / 36
                spans[i].lines[j] = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, Float(sag), 0, 0),
                    SIMD4(Float(t.x), Float(t.y), Float(t.z), 0), SIMD4(Float(A.x), Float(A.y), Float(A.z), 1)))
            }
        }
    }
    private func snow(_ x: Double, _ s: Double) -> Double { road.roadSurface(s, off: x - road.roadX(s)).worldHeight }
    private func apply(_ p: Pole, _ f: Fall) {
        let t = min(1, f.age / f.duration), swing = t * (0.66 + 0.34 * t), tau = max(0, f.age - f.duration)
        let bounce = 0.052 * sin(.pi * min(1, tau / 0.186)), k = 1 - min(1, f.age / f.skidTime), shift = 1 - k * k
        p.pose = Pose(p: V3(p.x + f.sx * shift, mixD(p.y, f.base, shift) + 0.24 * shift * (1 - shift), -p.s - f.ss * shift),
                      q: simd_quatd(angle: f.angle * swing - bounce, axis: V3(-f.ds, 0, -f.dx)))
        dirty.insert(p.s)
    }
    private func bind(_ clear: Bool) {
        bound = revision; moving.removeAll()
        var wire = false
        for p in lamps + utilities where p.active {
            if let f = fallen[p.key] {
                p.lit = false; apply(p, f)
                if f.age < f.duration + 0.19 { moving.append((p, p.key)) }
            } else if clear {
                p.pose = Pose(p: V3(p.x, p.y, -p.s), q: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)); p.lit = true; dirty.insert(p.s)
            } else { continue }
            if !p.lamp { wire = true }
        }
        if wire { syncWires() }
    }
    private func knock(_ p: Pole, _ c: CarState, _ speed: Double, _ side: Double, _ normal: Double, _ u: Double, _ v: Double) {
        let direct = satD(normal / max(0.1, speed)), strength = (0.12 + 0.88 * smoothEdge(0, 22, speed)) * (0.4 + 0.6 * direct)
        let loss = (0.045 + 0.185 * direct) * (0.48 + 0.52 * smoothEdge(0, 18, speed))
        let vx = (u * sin(c.body) + v * cos(c.body)) / speed, vs = (u * cos(c.body) - v * sin(c.body)) / speed
        let offset = (p.x - c.x) * vs - (p.s - c.s) * vx, outward = jsSign(p.x - road.roadX(p.s))
        let sgn = abs(offset) > 0.08 ? jsSign(offset) : (vs == 0 ? 1 : jsSign(vs)) * outward
        let skew = 0.36 * sgn, norm = 1 / hypot(1, skew), dx = (vx + skew * vs) * norm, ds = (vs - skew * vx) * norm
        let slide = 0.2 + min(2.6, 0.078 * speed) * (0.56 + 0.44 * direct), eject = sgn * clampD(1.71 - abs(offset), 0.24, 1.71)
        let sx = slide * vx + eject * vs, ss = slide * vs - eject * vx, skid = clampD(5.3 / speed, 0.125, 0.54)
        let x = p.x + sx, s = p.s + ss, base = snow(x, s) + 0.11
        var grade = -1.0
        for ratio in [0.25, 0.5, 0.75, 1] { let r = p.height * ratio; grade = max(grade, (snow(x + dx * r, s + ds * r) + 0.085 - base) / r) }
        if p.lamp {
            let reach = -p.side * p.boom, tx = x + dx * p.height + reach * (1 - dx * dx), ts = s + ds * p.height - reach * dx * ds
            grade = max(grade, (snow(tx, ts) + 0.16 - base + reach * dx) / p.height)
        }
        fallen[p.key] = Fall(s: p.s, dx: dx, ds: ds, sx: sx, ss: ss, skidTime: skid, angle: .pi / 2 - atan(grade), base: base, age: 0, duration: 1.04 - 0.47 * strength)
        moving.append((p, p.key)); p.lit = false; dirty.insert(p.s)
        if c.crashing || c.polePower > 0 && c.poleAge < 0.29 { return }
        c.registerImpact(kind: "pole", side: side, speed: speed * (0.26 + 0.74 * direct), fatal: false)
        c.u *= 1 - loss; c.v *= 1 - loss
        c.polePower = strength; c.poleSide = side; c.poleAge = 0; c.impact = max(c.impact, 0.9 * strength)
    }
    func step(_ c: CarState, _ h: Double, _ oldX: Double, _ oldS: Double, _ oldBody: Double, _ u: Double, _ v: Double) {
        if c.polePower > 0 { c.poleAge += h; if c.poleAge >= 0.72 { c.polePower = 0 } }
        if !moving.isEmpty {
            var wire = false
            moving.removeAll { (p, key) in
                fallen[key]!.age += h
                let f = fallen[key]!; apply(p, f)
                if !p.lamp { wire = true }
                return f.age >= f.duration + 0.19
            }
            if wire { syncWires() }
        }
        if c.crashed || c.crashing && c.crashAge > 0 || abs(c.x - road.roadX(c.s)) < 3 { return }
        let speed = hypot(u, v)
        if speed < 0.08 { return }
        let n = max(1, Int(ceil((h * speed + 2.55 * abs(c.body - oldBody)) / 0.095)))
        for pool in [lamps, utilities] { for p in pool {
            if !p.active || abs(p.s - c.s) > 3.2 || abs(p.x - c.x) > 3.2 || fallen[p.key] != nil { continue }
            let r = 0.17 + (p.lamp ? 0.15 : 0.14)
            for i in 0...n {
                let t = Double(i) / Double(n), b = mixD(oldBody, c.body, t), co = cos(b), si = sin(b)
                let dx = p.x - mixD(oldX, c.x, t), ds = p.s - mixD(oldS, c.s, t), x = dx * co - ds * si, z = dx * si + ds * co
                let bx = clampD(x, -0.705, 0.705), bz = clampD(z, -2.16, 2.13), rx = x - bx, rz = z - bz, dd = rx * rx + rz * rz
                if dd > r * r { continue }
                let closing = dd > 1e-10 ? (v * rx + u * rz + (bz * rx - bx * rz) * c.yawRate) / sqrt(dd) : speed
                knock(p, c, speed, clampD(x / 0.88, -1, 1), closing, u, v)
                break
            }
        } }
    }
    func reset() { let r = !fallen.isEmpty; fallen.removeAll(); bind(r) }
    func shadowDirty(_ s: Double) -> Bool { dirty.contains { abs(s - $0) < 34 } }
    func presented() { dirty.removeAll() }
}

/// Everything beside the road for one route; owns streaming order.
final class Roadside {
    let road: RoadSystem, forest: Forest, poles: Poles
    let delineators: MarkerMotion, chevrons: MarkerMotion
    private(set) var markers: [RoadSystem.Marker] = []
    private(set) var chevronDirection = 1
    private var section: Int?, cell: Int?, active: Double?

    init(road: RoadSystem, sprintLampHeights: [Double] = []) {
        self.road = road
        poles = Poles(road: road, sprintLampHeights: sprintLampHeights)
        road.surface.ensure(0)
        forest = Forest(road: road)
        forest.ensure(0)
        delineators = MarkerMotion(road: road); chevrons = MarkerMotion(road: road)
        chevrons.adjust = { [unowned road] p, q in
            var p = p
            if q.imag.x * q.imag.x + q.imag.z * q.imag.z > 0.06 {
                for a in [-0.305, 0, 0.305] { for b in [0.644, 0.91, 1.176] { for c in [0.01, 0.053] {
                    let o = q.act(V3(a, b, c)), s = -p.z - o.z
                    p.y = max(p.y, road.roadSurface(s, off: p.x + o.x - road.roadX(s)).worldHeight - o.y - 4e-3)
                } } }
            }
            return p
        }
        if !road.endless { setMarkers(road.layOutMarkers()) }
        ensure(0)
    }
    private func setMarkers(_ next: [RoadSystem.Marker]) {
        if next.map({ $0.id }) == markers.map({ $0.id }) && !next.isEmpty { return }
        var slots: [Int: Int] = [:]
        for (i, p) in markers.enumerated() { slots[p.id] = i }
        let previous = next.map { slots[$0.id] ?? -1 }
        markers = next
        delineators.replace(next.map { .init(x: $0.x, y: $0.y, s: $0.s, yaw: $0.yaw) }, previous: previous)
    }
    func ensure(_ s: Double) {
        guard s.isFinite else { return }
        road.surface.ensure(s)
        forest.ensure(s)
        poles.ensure(s)
        guard road.endless else { return }
        let key = Int(floor(s / 32))
        if key != section { section = key; setMarkers(road.layOutMarkers(Double(32 * key + 16))) }
        let k = Int(floor(s / 16))
        if k != cell {
            cell = k
            let c = Double(16 * k + 8)
            let b = road.bendsBetween(c - 230, c + 210).first { $0.afterStraight && $0.a > c - 192 && $0.a + 74 < c + 192 }
            if b?.a != active { active = b?.a; chevrons.replace(b.map(placeChevrons) ?? []); chevrons.reset() }
        }
    }
    private func placeChevrons(_ b: RallySector.Turn) -> [MarkerMotion.Site] {
        let side = b.outside, first = min(12, b.length * 0.16), lastM = min(74, b.length * 0.82), eye = b.a - 30, eyeX = road.roadX(eye)
        chevronDirection = b.direction
        var sites: [(MarkerMotion.Site, Double)] = []
        for j in 0..<4 {
            var best: (MarkerMotion.Site, Double)!, score = Double.infinity
            let target = b.start + mixD(first, lastM, Double(j) / 3)
            for k in -10...10 {
                let m = target + Double(k) * 0.5, s = road.roadStation(m)
                let off = side * (road.roadSurface(s, off: side).edge + (j == 0 ? 0.89 : 0.7)), x = road.roadX(s) + off
                var cost = Double(k * k) * 2e-3
                let near = road.lampSlot(s), line = Int(jsRound((s + 14) / 36))
                for i in (near - 1)...(near + 1) where (i % 2 == 0 ? -1.0 : 1.0) == side { let q = max(0, 2.3 - abs(road.lampFixture(i).s - s)); cost += 30 * q * q }
                if side == 1 { for i in (line - 1)...(line + 1) { if let p = road.wireSite(i) { let q = max(0, 2.3 - abs(p - s)); cost += 30 * q * q } } }
                for t in road.trunkBins[Int(floor(s / 8))] ?? [] { let q = max(0, 1.9 - (hypot(t.x - x, t.s - s) - t.radius)); cost += 20 * q * q }
                if let (prev, pm) = sites.last {
                    let projected = side * ((prev.x - eyeX) * (s - eye) / (prev.s - eye) - (x - eyeX))
                    let width = 0.305 * (1 + (s - eye) / (prev.s - eye)), q = max(0, width + 0.18 - projected), r = max(0, 9 - (m - pm))
                    cost += q * q + 4 * r * r
                }
                if cost >= score { continue }
                score = cost
                let look = road.roadStation(m - 42)
                best = (.init(x: x, y: road.roadSurface(s, off: off).worldHeight, s: s, yaw: atan2(road.roadX(look) - x, s - look)), m)
            }
            sites.append(best)
        }
        return sites.map { $0.0 }
    }
    func step(_ c: CarState, _ h: Double) { delineators.step(c, h); chevrons.step(c, h) }
    func reset() { poles.reset(); delineators.reset(); chevrons.reset() }
}
