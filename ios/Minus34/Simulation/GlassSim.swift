import Foundation
import simd

/// Windscreen water, slush and rubber. Literal port of upstream makeBladeWater / makeGlassSnow / liveGlass.
struct WiperBlade {
    let pivotX, pivotY, cross, length, sweep: Double
    let half, rMin, rMax: Double
    init(_ x: Double, _ y: Double, _ c: Double, _ l: Double, _ s: Double) {
        pivotX = x; pivotY = y; cross = c; length = l; sweep = s
        half = l / 2; rMin = hypot(Wiper.along - half, c); rMax = hypot(Wiper.along + half, c)
    }
}
enum Wiper {
    static let tilt = 0.718, z = 0.016, rest = -0.4, cant = 0.401, along = 0.284, stroke = 1.46
    static let blades = [WiperBlade(-0.195, -0.053, 0.069, 0.428, 1.782), WiperBlade(0.331, -0.029, 0.045, 0.478, 1.89)]
    static func threadAngle(_ x: Double, _ y: Double, _ b: WiperBlade) -> Double {
        let dx = x - b.pivotX, dy = y - b.pivotY, r = (dx * dx + dy * dy).squareRoot()
        if r < b.rMin || r > b.rMax { return -1 }
        return (atan2(dy, dx) - asin(min(0.999, b.cross / r)) - cant - rest) / b.sweep
    }
}
struct GlassRandom {
    var seed: UInt32
    mutating func next() -> Double { seed = seed &* 1664525 &+ 1013904223; return Double(seed) / 4294967296 }
}
@inline(__always) private func sat(_ x: Double) -> Double { x < 0 ? 0 : x > 1 ? 1 : x }

final class BladeWater {
    static let N = 256
    struct Strip { let dr, diffusion: Double; var stored, next, transfer, hits: [Float] }
    private(set) var pixels = [UInt8](repeating: 0, count: N * N * 4)
    private var strips: [Strip]
    private var row = -1
    private(set) var pair = 1
    var dirty = true
    private let dt = Wiper.stroke / Double(N - 1), response: Double
    init() {
        response = 1 - exp(-dt / 0.02)
        let n = Self.N, dt = self.dt
        strips = Wiper.blades.map { b in
            let dr = (b.rMax - b.rMin) / Double(n - 1), z = [Float](repeating: 0, count: n)
            return Strip(dr: dr, diffusion: min(0.18, dt * 58e-7 / (dr * dr)), stored: z, next: z, transfer: z, hits: z)
        }
    }
    func reset() {
        let z = [Float](repeating: 0, count: Self.N)
        pixels = .init(repeating: 0, count: pixels.count); row = -1; pair = 1; dirty = true
        for k in 0..<2 { strips[k].stored = z; strips[k].hits = z; strips[k].transfer = z }
    }
    func begin(_ rest: Double) {
        pair = 1 - pair; row = -1
        let remaining = exp(-max(0, rest) / 1.8)
        for k in 0..<2 { for i in 0..<Self.N {
            strips[k].hits[i] = 0
            let v = Float(Double(strips[k].stored[i]) * remaining)
            strips[k].stored[i] = v; strips[k].transfer[i] = v
        } }
        advance(0)
    }
    func pickup(_ k: Int, _ r: Double, _ radius: Double) {
        let dr = strips[k].dr, centre = (r - Wiper.blades[k].rMin) / dr, sigma = (165e-5 + 0.74 * radius) / dr
        let lo = max(0, Int(floor(centre - 3.5 * sigma))), hi = min(Self.N - 1, Int(ceil(centre + 3.5 * sigma)))
        let volume = pow(radius / 25e-4, 3) / ((2 * Double.pi).squareRoot() * sigma)
        guard lo <= hi else { return }
        for i in lo...hi { let d = (Double(i) - centre) / sigma; strips[k].hits[i] = Float(Double(strips[k].hits[i]) + volume * exp(-0.5 * d * d)) }
    }
    func advance(_ cycle: Double) {
        let N = Self.N, last = min(N - 1, Int(ceil(cycle / dt)))
        guard last > row else { return }
        func s(_ j: Int) -> Double { pow(max(0, sin(.pi * Double(j) / Double(N - 1))), 1.5) }
        for j in (row + 1)...last {
            let delta = j > 0 ? abs(s(j) - s(j - 1)) : 0
            for k in 0..<2 {
                let b = Wiper.blades[k], angle = delta * b.sweep, dr = strips[k].dr, diffusion = strips[k].diffusion
                var keep = j > 0 ? exp(-dt * 0.87 - angle * b.rMin * 2.68) : 1
                let falloff = exp(-angle * dr * 2.68)
                for i in 0..<N {
                    let v = Double(strips[k].stored[i]), left = i > 0 ? Double(strips[k].stored[i - 1]) : v, right = i + 1 < N ? Double(strips[k].stored[i + 1]) : v
                    let spread = v + diffusion * (left + right - 2 * v), flow = min(0.12, angle * 8e-3 * (b.rMin + Double(i) * dr) / dr)
                    let load = (spread + flow * (left - v)) * keep, tr = Double(strips[k].transfer[i])
                    strips[k].transfer[i] = Float(tr + (load - tr) * response)
                    strips[k].next[i] = Float(load + (j == last ? Double(strips[k].hits[i]) : 0))
                    pixels[(j * N + i) * 4 + 2 * pair + k] = UInt8(max(0, min(255, floor(255 * (1 - exp(-2.35 * Double(strips[k].transfer[i]))) + 0.5))))
                    keep *= falloff
                }
                let old = strips[k].stored; strips[k].stored = strips[k].next; strips[k].next = old
                if j == last { for i in 0..<N { strips[k].hits[i] = 0 } }
            }
        }
        row = last; dirty = true
    }
}

final class GlassSnow {
    static let slushLimit = 384, lineLimit = 2400
    struct Patch { var pane, start, x, y, anchorX, anchorY, r, side, dryAt, ice, vx, vy, phase, spread, wander, mobility, bead: Double }
    struct Line { var x, y, pane, r, len, ang, start, life, phase: Double }
    private struct Gate { var last = -10.0, ready = true, peak = 0.0, time = Double.infinity }
    private(set) var patches: [Patch] = [], lines: [Line] = []
    private var gates = [Gate(), Gate()], rng = GlassRandom(seed: 130419)
    private(set) var nextWipe = Double.infinity
    let rubber: BladeWater
    var collected = [0.0, 0.0]
    init(_ r: BladeWater) { rubber = r }
    func reset() { rng = GlassRandom(seed: 130419); nextWipe = .infinity; patches = []; lines = []; gates = [Gate(), Gate()] }
    func swept() { nextWipe = .infinity }
    private func put(_ pane: Double, _ t: Double, _ x: Double, _ y: Double, _ r: Double, _ side: Double) {
        if patches.count >= Self.slushLimit { return }
        let f = rng.next(), phase = rng.next() * 6.283185
        let spread = 0.66 + 0.67 * rng.next(), wander = rng.next() * .pi * 2, mobility = 0.68 + 0.7 * rng.next()
        patches.append(Patch(pane: pane, start: t, x: x, y: y, anchorX: x, anchorY: y, r: r, side: side, dryAt: 6.56 + f * 0.55 + min(0.58, r * 30), ice: pane != 0 ? 0 : 1, vx: 0, vy: 0,
                             phase: phase, spread: spread, wander: wander, mobility: mobility, bead: (pane != 0 ? 1 : 0.79) * min(58e-4, r * (0.27 + 0.12 * rng.next()))))
    }
    private func scatter(_ t: Double, _ side: Double, _ amount: Double) {
        let load = smoothEdge(0.14, 0.81, amount), clusters = 2 + Int(floor(load * 3.3 + rng.next()))
        for pane in [0, side] {
            for _ in 0..<(clusters + (pane != 0 ? 1 : 0)) {
                let y = pane != 0 ? 0.055 + 0.174 * rng.next() : 0.089 + 0.232 * rng.next()
                let x = pane != 0 ? 0.398 + rng.next() * (0.493 - y * 0.55) : side < 0 ? -0.275 + rng.next() * 0.157 : 0.481 + rng.next() * (0.244 - 0.24 * y)
                let radius = (0.011 + 0.013 * rng.next()) * (0.73 + 0.53 * load) * (pane != 0 ? 0.9 : 1)
                let when = t + rng.next() * 0.165 + (pane != 0 ? 0 : 0.043)
                put(pane, when, x, y, radius, side)
                let fragments = 5 + Int(floor(6 * rng.next()))
                for j in 0..<fragments {
                    let a = rng.next() * .pi * 2, far = j >= 3
                    let scale = far ? 0.075 + 0.248 * rng.next() : 0.26 + 0.44 * rng.next()
                    let d = radius * (far ? 1.5 + 3.1 * rng.next() : 0.48 + 0.85 * rng.next())
                    let w = when + rng.next() * (far ? 0.068 : 0.023)
                    put(pane, w, x + d * cos(a), y + 0.69 * d * sin(a), max(18e-4, radius * scale), side)
                }
            }
        }
        if !nextWipe.isFinite { nextWipe = t + 4.38 }
    }
    func impact(_ t: Double, _ sprayL: Double, _ sprayR: Double) {
        for i in 0..<2 {
            let v = i == 1 ? sprayR : sprayL
            if v < 0.068 { gates[i].ready = true }
            if v > 0.153 && gates[i].ready && t - gates[i].last > 1.15 { gates[i].last = t; gates[i].time = t + 0.168; gates[i].peak = v; gates[i].ready = false }
            if gates[i].time != .infinity {
                gates[i].peak = max(gates[i].peak, v)
                if t >= gates[i].time { scatter(t, i == 1 ? 1 : -1, gates[i].peak); gates[i].time = .infinity }
            }
        }
    }
    private func hit(_ x: Double, _ y: Double, _ bead: Double, _ lo: Double, _ hi: Double) -> Bool {
        for j in 0..<2 {
            let b = Wiper.blades[j], a = Wiper.threadAngle(x, y, b)
            if a < 0 || a < lo || a > hi { continue }
            if bead != 0 {
                let r = hypot(x - b.pivotX, y - b.pivotY), wet = min(45e-4, bead)
                rubber.pickup(j, r, wet); collected[j] += pow(wet / 25e-4, 3)
            }
            return true
        }
        return false
    }
    private func run(_ p: inout Patch, _ t: Double, _ dt: Double, _ wind: Double, _ forward: Double, _ sideFlow: Double, _ response: Double) {
        let wet = smoothEdge(0.34, 0.97, 1 - p.ice), slide = smoothEdge(72e-5, 39e-4, p.bead) * p.mobility * wet
        let pin = 0.76 + 0.24 * sin(p.phase + 11 * t + 24 * p.x)
        let drift = sin(p.wander + 4.3 * t + p.x * 28) + 0.35 * sin(p.phase * 2 + 10 * t)
        let air = wind * slide * pin
        let vx = p.pane != 0 ? -0.285 * air * forward : air * (0.08 * p.side - sideFlow + 0.021 * drift)
        let vy = p.pane != 0 ? -0.046 * slide + 0.023 * air + 0.018 * drift * slide : -0.04 * slide + (0.134 + 0.018 * drift) * air * forward
        p.vx += (vx - p.vx) * response; p.vy += (vy - p.vy) * response
        p.x += dt * p.vx; p.y += dt * p.vy
        let dx = p.x - p.anchorX, dy = p.y - p.anchorY
        if dx * dx + dy * dy > 52e-4 * 52e-4 {
            let d = hypot(dx, dy)
            if lines.count < Self.lineLimit {
                lines.append(Line(x: p.x - 0.5 * dx, y: p.y - 0.5 * dy, pane: p.pane, r: max(68e-5, p.bead * (0.275 + 0.052 * drift)), len: 0.5 * d + 115e-5, ang: atan2(dx, dy), start: t, life: 0.46 + 0.46 * p.spread, phase: p.phase))
            }
            p.anchorX = p.x; p.anchorY = p.y; p.bead *= exp(-d * 0.93)
        }
    }
    func advance(t: Double, u: Double, beta: Double, _ dt: Double, _ wiping: Bool, _ lo: Double, _ hi: Double) {
        var n = 0
        for i in lines.indices {
            let l = lines[i]
            if t - l.start > l.life || l.pane == 0 && wiping && hit(l.x, l.y, 0, lo, hi) { continue }
            lines[n] = l; n += 1
        }
        lines.removeSubrange(n...)
        if patches.isEmpty { return }
        n = 0
        let wind = min(2.5, (u / 21) * (u / 21)), forward: Double = u > 0 ? 1 : u < 0 ? -1 : 0
        let sideFlow = 0.092 * sin(beta), response = 1 - exp(-dt * 12)
        for i in patches.indices {
            var p = patches[i]
            let age = t - p.start
            if age < 0 { patches[n] = p; n += 1; continue }
            if age > p.dryAt || p.pane == 0 && wiping && hit(p.x, p.y, p.bead, lo, hi) { continue }
            p.ice = p.pane != 0 ? 0 : 1 - smoothEdge(0.035, 0.5, age)
            if p.ice < 0.67 { run(&p, t, dt, wind, forward, sideFlow, response) }
            if p.y < -0.01 || p.y > 0.542 || p.x < (p.pane != 0 ? -0.12 : -0.49) || p.x > 1.12 { continue }
            patches[n] = p; n += 1
        }
        patches.removeSubrange(n...)
    }
}

final class GlassSim {
    static let dropLimit = 2048, trailLimit = 6144
    struct Drop { var start = 0.0, x = 0.0, y = 0.0, lastX = 0.0, lastY = 0.0, r = 0.0, snow = 0.0, freeze = 0.0, gain = 0.0, seed = 0.0, phase = 0.0, vx = 0.0, vy = 0.0, bias = 0.0, ice = 0.0 }
    struct Trail { var x = 0.0, y = 0.0, start = 0.0, end = 0.0, s = 0.0, flow = 0.0, r = 0.0, length = 0.0, a = 0.0, left = 0.0, right = 0.0 }
    struct Input { var t = 0.0, speed = 0.0, u = 0.0, beta = 0.0, sprayL = 0.0, sprayR = 0.0, title = false }
    private(set) var drops = [Drop](repeating: Drop(), count: dropLimit), trails = [Trail](repeating: Trail(), count: trailLimit)
    private(set) var count = 0, threads = 0, start = -Double.infinity, previous = -Double.infinity, strokeIndex = 0, left = 0.18, right = 0.18, revision = 0
    let rubber = BladeWater(), snow: GlassSnow
    private var rng = GlassRandom(seed: 285193), airCarry = 0.0, sprayCarry = 0.0, dirty = 0.0, driving = 0.0
    private var grid = [Int32](repeating: -1, count: 180 * 63)
    /// how much has landed in the driver's view since the last stroke; the interval wiper goes at 0.86
    var buildup: Double { dirty }
    init() { snow = GlassSnow(rubber); reset() }
    func phase(_ t: Double) -> Double { let e = t - start; return e > 0 && e < Wiper.stroke ? pow(sin(.pi * e / Wiper.stroke), 1.5) : 0 }
    private func smooth(_ x: Double) -> Double { let x = sat(x); return x * x * (3 - 2 * x) }

    private func strike(_ t: Double, _ x: Double, _ y: Double, _ r: Double, _ snow: Double, _ age: Double = 0) {
        if count >= Self.dropLimit { return }
        var p = Drop()
        p.start = t - age; p.x = x; p.y = y; p.lastX = x; p.lastY = y; p.r = r; p.snow = snow
        p.freeze = 0.15 + 0.54 * rng.next() + snow * 0.13
        p.gain = 0.52 + rng.next() * 0.91
        p.seed = rng.next(); p.phase = rng.next() * 2 * .pi
        p.bias = (rng.next() - 0.5) * 0.37
        p.ice = snow * (1 - smooth((age - 0.035) / p.freeze))
        drops[count] = p; count += 1
        if x > -0.235 && x < 0.59 && y < 0.466 { dirty += r * r * 374 }
    }
    func reset() {
        rng = GlassRandom(seed: 285193)
        airCarry = 0; sprayCarry = 0; driving = 0; dirty = 0; strokeIndex = 0
        start = -.infinity; previous = -.infinity; count = 0; threads = 0; left = 0.18; right = 0.18
        snow.collected = [0, 0]; rubber.reset(); snow.reset()
        for _ in 0..<364 {
            let x = -0.474 + 1.585 * rng.next(), y = 0.017 + rng.next() * 0.5, r = 74e-5 + 333e-5 * pow(rng.next(), 3.25), s = 0.25 + 0.71 * rng.next()
            strike(0, x, y, r, s, 0.02 + 2.68 * rng.next())
        }
        revision += 1
    }
    @discardableResult func wipe(_ t: Double) -> Bool {
        if !t.isFinite || t < start + Wiper.stroke { return false }
        if start.isFinite { strokeIndex = (strokeIndex + 1) % 3 }
        previous = start; start = t
        rubber.begin(t - previous - Wiper.stroke)
        snow.swept(); dirty = 0; driving = 0; snow.collected = [0, 0]; revision += 1
        return true
    }
    private func splash(_ t: Double, _ left: Bool) {
        let u = pow(rng.next(), 1.41), x = left ? -0.436 + 0.462 * u : 0.971 - 0.495 * u
        let y = 0.012 + 0.466 * pow(rng.next(), 1.38), radius = 94e-5 + 432e-5 * pow(rng.next(), 2.5)
        strike(t, x, y, radius, 0.71 + 0.29 * rng.next())
        if radius > 38e-4 { for _ in 0..<3 {
            let a = rng.next() * 2 * .pi, r = radius * (1.55 + 2.6 * rng.next())
            strike(t, x + r * cos(a), y + r * sin(a), 68e-5 + rng.next() * 12e-4, 0.91)
        } }
    }
    private func reversal(_ t: Double) {
        for k in 0..<2 {
            let b = Wiper.blades[k], a = b.sweep + Wiper.cant + Wiper.rest
            let n = min(k == 1 ? 14 : 26, Int(floor(snow.collected[k] * 0.27 + 0.5)))
            for _ in 0..<max(0, n) {
                let along = Wiper.along + (2 * rng.next() - 1) * (b.half - 0.024), cross = b.cross + 58e-4 + 22e-4 * rng.next()
                for _ in 0..<3 {
                    let f = along + 0.012 * (rng.next() - 0.5)
                    strike(t, b.pivotX + f * cos(a) - cross * sin(a), b.pivotY + f * sin(a) + cross * cos(a), 68e-5 + 183e-5 * pow(rng.next(), 2), 0.12)
                }
            }
        }
    }
    private func thread(_ p: Drop, _ t: Double, _ distance: Double) {
        if threads >= Self.trailLimit { return }
        var q = Trail()
        q.x = (p.x + p.lastX) * 0.5; q.y = (p.y + p.lastY) * 0.5
        q.start = t; q.end = t + 0.54 + 0.65 * p.seed; q.s = p.seed
        q.flow = 0.52 + 0.48 * sin(p.phase + 132 * q.y + 1.4 * sin(59 * q.x))
        q.r = max(68e-5, p.r * (0.122 + 0.127 * p.seed + 0.086 * q.flow))
        q.length = 0.5 * distance + 64e-5; q.a = atan2(p.x - p.lastX, p.y - p.lastY)
        q.left = Wiper.threadAngle(q.x, q.y, Wiper.blades[0]); q.right = Wiper.threadAngle(q.x, q.y, Wiper.blades[1])
        trails[threads] = q; threads += 1
    }
    func advance(_ st: Input, _ dt: Double) {
        guard dt > 0 else { return }
        let t = st.t, speed = max(0, st.speed), left = sat(st.sprayL), right = sat(st.sprayR)
        let v = min(1.48, speed / 21.5), pressure = v * v, cross = -0.91 * sin(st.beta) + 0.026 * sin(4 * t)
        airCarry += (10 + 131 * v) * dt
        while airCarry >= 1 {
            airCarry -= 1
            let x = -0.474 + 1.585 * rng.next(), y = 0.017 + rng.next() * 0.5, r = 74e-5 + 333e-5 * pow(rng.next(), 3.25)
            strike(t, x, y, r, 0.25 + 0.71 * rng.next())
        }
        let reachL = left * left.squareRoot(), reachR = right * right.squareRoot(), spray = reachL + reachR
        snow.impact(t, st.sprayL, st.sprayR)
        sprayCarry += dt * 490 * min(1.32, spray)
        while sprayCarry >= 1 { sprayCarry -= 1; splash(t, rng.next() * spray < reachL) }
        let base = 0.18 + 0.104 * v
        self.left = sat(self.left + dt * ((base - self.left) * 0.22 + left * (1 - self.left) * 2.65))
        self.right = sat(self.right + dt * ((base - self.right) * 0.22 + right * (1 - self.right) * 2.65))
        if speed > 2.4 && !st.title {
            driving += dt * (0.4 + 0.6 * v)
            let due = snow.nextWipe.isFinite ? t >= snow.nextWipe : driving >= 6.8 || dirty >= 0.86
            if t - start > 2.4 && due { wipe(t) }
        }
        let cycle = t - start, wiping = cycle >= 0 && cycle < Wiper.stroke + dt
        let a0 = wiping ? phase(t - dt) : 0, a1 = wiping ? phase(t) : 0
        let reversing = wiping && cycle >= Wiper.stroke * 0.5 && cycle - dt < Wiper.stroke * 0.5
        let lo = min(a0, a1), hi = reversing ? 1 : max(a0, a1)
        var windows = [(nx: 0.0, ny: 0.0, half: 0.0), (nx: 0.0, ny: 0.0, half: 0.0)]
        if wiping { for k in 0..<2 {
            let sweep = Wiper.blades[k].sweep, mid = (lo + hi) * 0.5 * sweep + Wiper.cant + Wiper.rest
            windows[k] = (-sin(mid), cos(mid), (hi - lo) * 0.5 * sweep)
        } }
        var n = 0
        for i in 0..<threads {
            let q = trails[i]
            if q.end <= t || wiping && (q.left >= lo && q.left <= hi || q.right >= lo && q.right <= hi) { continue }
            if i != n { trails[n] = q }
            n += 1
        }
        threads = n
        let ax = 1 - pow(0.852, 80 * dt), ay = 1 - pow(0.897, 80 * dt)
        for i in grid.indices { grid[i] = -1 }
        n = 0
        let total = count
        outer: for i in 0..<total {
            var p = drops[i]
            let age = t - p.start
            if age > 4.8 { continue }
            p.ice = age - 0.035 >= p.freeze ? 0 : p.snow * (1 - smooth((age - 0.035) / p.freeze))
            let liquid = 1 - p.ice
            if p.r > 162e-5 || p.vy > 5e-5 || p.vy < -5e-5 {
                let mobile = smooth((p.r - 162e-5) / 252e-5), force = mobile * pressure * p.gain * smooth((liquid - 0.36) / 0.64)
                let drag = 0.93 + 0.226 * sin(13 * t + p.phase) + 0.173 * sin(128 * p.y + 5 * p.phase)
                let pin = 0.65 * smooth((sin(p.phase + 7 * t + 38 * p.x) - 0.695) * 3.3)
                let up = max(0, 0.24 * force * drag * (1 - pin) - 0.012) - 0.025 * mobile * liquid * max(0, 1 - v * 2)
                let lateral = up * (0.61 * (p.x - 0.271) + cross + p.bias + 0.194 * sin(109 * p.y + p.phase) + 0.122 * sin(t * 18 + p.phase))
                p.vx += (lateral - p.vx) * ax; p.vy += (up - p.vy) * ay
                p.x += dt * p.vx; p.y += dt * p.vy
            }
            if p.y > 0.556 || p.y < -0.02 || p.x < -0.51 || p.x > 1.174 { continue }
            if wiping {
                for k in 0..<2 {
                    let b = Wiper.blades[k], dx = p.x - b.pivotX, dy = p.y - b.pivotY, r = (dx * dx + dy * dy).squareRoot()
                    if r < b.rMin - p.r || r > b.rMax + p.r { continue }
                    let contact = 34e-4 / max(25e-4, r * r - b.cross * b.cross).squareRoot(), w = windows[k]
                    if r * 0.999 >= b.cross && abs(w.nx * dx + w.ny * dy - b.cross) > r * (w.half + contact) + 1e-10 { continue }
                    let a = atan2(dy, dx) - asin(min(0.999, b.cross / r)) - Wiper.cant - Wiper.rest
                    if a > lo * b.sweep - contact && a < hi * b.sweep + contact {
                        rubber.pickup(k, r, p.r); snow.collected[k] += pow(p.r / 25e-4, 3)
                        continue outer
                    }
                }
            }
            if liquid > 0.87 && p.r > 14e-4 {
                let index = Int(floor((p.y + 0.043) * 100)) * 180 + Int(floor((p.x + 0.54) * 100))
                for yy in -1...1 { for xx in -1...1 {
                    let c = index + xx + 180 * yy
                    let a = c >= 0 && c < grid.count ? Int(grid[c]) : -1
                    if a < 0 { continue }
                    var b = drops[a]
                    if abs(p.vy) + abs(b.vy) < 0.011 { continue }
                    let dx = b.x - p.x, dy = b.y - p.y
                    if dx * dx + dy * dy > (b.r + p.r) * (b.r + p.r) * 0.81 { continue }
                    let sum = pow(p.r, 3) + pow(b.r, 3), f = pow(p.r, 3) / sum
                    b.x += f * (p.x - b.x); b.y += f * (p.y - b.y)
                    b.vx += (p.vx - b.vx) * f; b.vy += (p.vy - b.vy) * f
                    b.r = min(65e-4, cbrt(sum))
                    drops[a] = b
                    continue outer
                } }
                if index >= 0 && index < grid.count { grid[index] = Int32(n) }
            }
            if abs(p.vy) > 0.013 {
                let dx = p.x - p.lastX, dy = p.y - p.lastY, d2 = dx * dx + dy * dy
                if d2 > 36e-4 * 36e-4 {
                    let distance = d2.squareRoot()
                    thread(p, t, distance)
                    p.lastX = p.x; p.lastY = p.y; p.r *= 1 - 0.56 * distance
                }
            }
            drops[n] = p; n += 1
        }
        count = n
        snow.advance(t: t, u: st.u, beta: st.beta, dt, wiping, lo, hi)
        if wiping { rubber.advance(cycle); if reversing { reversal(t) } }
        revision += 1
    }
}

/// Paper fir under the mirror: a card on a short cord, solved in the accelerating cabin. Port of treePendulum.
struct FirPendulum {
    static let L = 0.049, offset = 0.042, I = 755e-6
    private let mount: SIMD3<Double>
    private(set) var link = SIMD3<Double>(0, -1, 0), bodyQ = DQ.one
    private var d = SIMD3<Double>(0, -1, 0), r = SIMD3<Double>(0, -1, 0) * (L + offset), v = SIMD3<Double>(), spin = SIMD3<Double>(), filtered = SIMD3<Double>(), oldArm = SIMD3<Double>(), oldSlope = SIMD3<Double>()
    private var phi = -0.27, omega = 0.0, warm = 0
    init(mount: SIMD3<Double>) { self.mount = mount; bodyQ = DQ(axis: D3(0, 1, 0), phi) }
    mutating func reset() { self = FirPendulum(mount: mount) }
    mutating func step(_ st: Motion, yawAcc alpha: Double, _ dt: Double) {
        guard dt > 0 else { return }
        let down = D3(0, -1, 0), up = D3(0, 1, 0), offset = Self.offset, L = Self.L, I = Self.I, rate = st.yawRate
        let tilt = DQ(euler: D3(st.roadPitch + st.bodyPitch, 0, st.roadRoll + st.bodyRoll), .yxz), heading = DQ(axis: up, -st.body), inv = (heading * tilt).conjugate
        let arm = tilt.act(mount)
        if warm == 0 { oldArm = arm }
        let slope = (arm - oldArm) / dt
        if warm < 2 { oldSlope = slope }
        let armAcc = (slope - oldSlope) / dt
        oldArm = arm; oldSlope = slope; warm = min(2, warm + 1)
        var acc = D3(st.ax - alpha * arm.z - rate * rate * arm.x - 2 * rate * slope.z, 0, -st.az + alpha * arm.x - rate * rate * arm.z + 2 * rate * slope.x) + armAcc
        let al = simd_length(acc)
        if al > 15 { acc *= 15 / al }
        acc = heading.act(acc)
        filtered += (acc - filtered) * (1 - exp(-dt / 0.023))
        let parts = max(1, Int(ceil(dt * 240))), h = dt / Double(parts)
        for _ in 0..<parts {
            var n = simd_normalize(r - d * offset)
            let drag = 2.62 + 1.42 * simd_length(v) + 32 * max(0, 0.64 + n.y)
            let effective = D3(0, -9.81, 0) - filtered - v * drag, hdot = v - spin * offset
            var angular = d * -simd_length_squared(spin) - spin * 5.7
            let proj = simd_dot(d, n)
            let tension = max(0, (simd_dot(n, effective) - offset * simd_dot(n, angular) + simd_length_squared(hdot) / L) / (1 + offset * offset / I * (1 - proj * proj)))
            angular += n * (tension * offset / I) - d * (tension * offset * proj / I)
            spin += angular * h
            v += effective * h - n * (tension * h)
            d = simd_normalize(d + spin * h)
            spin -= d * simd_dot(spin, d)
            r += v * h
            n = simd_normalize(r - d * offset)
            r = n * L + d * offset
            v += n * (offset * simd_dot(n, spin) - simd_dot(v, n))
            link = inv.act(n)
            let lateral = inv.act(v), yaw = 18 * tanh(alpha / 18)
            omega += (yaw * 0.96 + 5.4 * lateral.x + 12.3 * link.x - 13.5 * (phi + 0.27) - 2.36 * omega) * h
            phi += omega * h
        }
        bodyQ = DQ(unit: down, to: inv.act(d)) * DQ(axis: up, phi)
    }
}
