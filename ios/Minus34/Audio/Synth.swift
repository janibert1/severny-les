import Foundation

/// Mixer values of the original (saved settings plus its fixed studio values).
struct MixSettings {
    var masterCutHz = 4200.0, masterLP = 1.0
    var engineLevel = 0.0, engineBass = 0.0, engineMid = 4.5, engineTreble = 0.5, engineWet = 6.0, engineDecay = 0.32, engineDamp = 58.0
    var exhaustBass = 11.5, exhaustMid = -12.0, exhaustTreble = -12.0, exhaustWet = 35.0, exhaustDecay = 0.54, exhaustDamp = 95.0
    var depth = 8.5, trigger = -20.0, ratio = 2.5, attack = 24.0, release = 230.0
}
struct WiperCue: Equatable { var start: Double, age: Double, index: Int, gap: Double }
struct ImpactCue { var time: Double, events: [ImpactAudioEvent], offline = false }
struct SoundState {
    var impacts: ImpactCue?, wiper: WiperCue?
    var wave = 0.0, waveClock = 0.0
    var rpm = 870.0, gear = 1, gas = 0.0, brake = 0.0, cut = 0.0, speed = 0.0, rough = 0.0, slip = 0.0, snow = 0.0
    var l = 0.0, r = 0.0, impact = 0.0, road = 0.41, exhaust = 0.78
    var reset = false
    var serial = 0
    var mix = MixSettings()
}

typealias FBuf = UnsafeMutablePointer<Float>
@inline(__always) private func clamp01(_ x: Double) -> Double { min(1, max(0, x)) }
@inline(__always) private func clip(_ x: Double) -> Float { Float(max(-1, min(1, x))) }

private struct Band {
    let a, b, g: Double
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    init(_ hz: Double, _ q: Double, _ fs: Double) {
        let w = 2 * Double.pi * hz / fs, alpha = sin(w) / (2 * q)
        a = 2 * cos(w) / (1 + alpha); b = (1 - alpha) / (1 + alpha); g = (3 * alpha / (1 + alpha)).squareRoot()
    }
    @inline(__always) mutating func callAsFunction(_ x: Double) -> Double {
        let y = g * (x - x2) + a * y1 - b * y2
        x2 = x1; x1 = x; y2 = y1; y1 = y
        return y
    }
}
private struct Resonance {
    let re, im: Double
    var x = 0.0, y = 0.0
    init(_ hz: Double, _ ms: Double, _ fs: Double) {
        let a = 2 * Double.pi * hz / fs, d = exp(-1000 / (ms * fs)); re = d * cos(a); im = d * sin(a)
    }
    @inline(__always) mutating func callAsFunction(_ impulse: Double) -> Double {
        x += impulse
        let nx = x * re - y * im
        y = x * im + y * re; x = nx
        return y
    }
}
private struct Tone {
    let a, b, fast: Double
    var bottom = 0.0, body = 0.0, B = 1.0, M = 1.0, T = 1.0, tB = 1.0, tM = 1.0, tT = 1.0
    init(_ lo: Double, _ hi: Double, _ fs: Double, _ fast: Double) {
        a = 1 - exp(-2 * Double.pi * lo / fs); b = 1 - exp(-2 * Double.pi * hi / fs); self.fast = fast
    }
    mutating func set(_ l: Double, _ m: Double, _ h: Double) { tB = pow(10, l / 20); tM = pow(10, m / 20); tT = pow(10, h / 20) }
    @inline(__always) mutating func callAsFunction(_ x: Double) -> Double {
        bottom += a * (x - bottom); body += b * (x - body)
        B += fast * (tB - B); M += fast * (tM - M); T += fast * (tT - T)
        return B * bottom + M * (body - bottom) + T * (x - body)
    }
}
private final class Chamber {
    let fs, fast, slow: Double
    let b0, b1, b2, b3: FBuf
    let n0, n1, n2, n3: Int
    var i0 = 0, i1 = 0, i2 = 0, i3 = 0
    var f0 = 0.0, f1 = 0.0, f2 = 0.0, f3 = 0.0, t0 = 0.0, t1 = 0.0, t2 = 0.0, t3 = 0.0
    var tone = 0.25, targetTone = 0.25, wet = 0.0, wetTarget = 0.0, sub = 0.0, prev = -1.0
    var left = 0.0, right = 0.0
    init(_ times: [Double], _ fs: Double, _ fast: Double, _ slow: Double) {
        self.fs = fs; self.fast = fast; self.slow = slow
        let n = times.map { Int((fs * $0 + 0.5).rounded(.down)) }
        func buf(_ c: Int) -> FBuf { let p = FBuf.allocate(capacity: c); p.initialize(repeating: 0, count: c); return p }
        n0 = n[0]; n1 = n[1]; n2 = n[2]; n3 = n[3]
        b0 = buf(n0); b1 = buf(n1); b2 = buf(n2); b3 = buf(n3)
    }
    deinit { b0.deallocate(); b1.deallocate(); b2.deallocate(); b3.deallocate() }
    func set(_ w: Double, _ t: Double, _ damp: Double) {
        wetTarget = clamp01(w / 100)
        targetTone = 1 - exp(-2 * Double.pi * (7800 * pow(0.075, damp / 100)) / fs)
        if t == prev { return }
        prev = t
        func fb(_ n: Int) -> Double { pow(1e-3, Double(n) / (fs * max(0.1, t))) }
        f0 = fb(n0); f1 = fb(n1); f2 = fb(n2); f3 = fb(n3)
    }
    @inline(__always) func run(_ x: Double) {
        wet += fast * (wetTarget - wet); tone += slow * (targetTone - tone); sub += 0.011 * (x - sub)
        let y = (x - sub) * 0.37
        t0 += tone * (Double(b0[i0]) - t0); t1 += tone * (Double(b1[i1]) - t1)
        t2 += tone * (Double(b2[i2]) - t2); t3 += tone * (Double(b3[i3]) - t3)
        let a = t0, b = t1, d = t2, e = t3
        b0[i0] = Float(y + 0.5 * f0 * (a + b + d + e)); b1[i1] = Float(y + 0.5 * f1 * (a - b + d - e))
        b2[i2] = Float(-y + 0.5 * f2 * (a + b - d - e)); b3[i3] = Float(y + 0.5 * f3 * (a - b - d + e))
        i0 += 1; if i0 == n0 { i0 = 0 }
        i1 += 1; if i1 == n1 { i1 = 0 }
        i2 += 1; if i2 == n2 { i2 = 0 }
        i3 += 1; if i3 == n3 { i3 = 0 }
        left = wet * (a + 0.58 * b - 0.68 * d - 0.32 * e)
        right = wet * (b + 0.58 * a - 0.68 * e - 0.32 * d)
    }
}

/// Straight six, exhaust, road, cabin rooms and master filter — a line for line port of the original's audio worklet.
final class StraightSix {
    let fs: Double
    var impactFx: ImpactLayer?, wiperFx: WiperLayer?, waveFx: WaveLayer?
    private(set) var reduction = 0.0
    private static let N = 1024
    private static let orders: [Double] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12, 15, 18, 24, 30, 36, 42, 48]
    private static let phase = [0.23, 1.21, -0.74, 2.38, 0.55, 0, 1.13, -2.16, -0.93, 2.1, -1.23, 0.55, -2.24, 2.57, 0.79, -0.56, 2.3, -1.54]
    private static let fit: [[Double]] = [
        [39, 1, 4, 9, 11, 5, 110, 7, 9, 7, 7, 62, 7, 19, 12, 6, 5, 2, 2], [52, 1, 4, 9, 10, 5, 133, 6, 6, 7, 6, 59, 5, 14, 9, 4, 3, 3, 2],
        [67, 1, 3, 11, 10, 5, 136, 9, 7, 9, 6, 28, 5, 11, 9, 6, 5, 4, 2], [89, 1, 3, 14, 10, 6, 161, 7, 6, 7, 5, 36, 6, 13, 9, 9, 7, 5, 3],
        [107, 2, 6, 18, 11, 7, 145, 7, 7, 10, 4, 31, 6, 14, 11, 7, 5, 4, 2], [128, 2, 9, 14, 10, 6, 124, 5, 12, 18, 7, 43, 5, 18, 20, 6, 3, 3, 2],
        [141, 3, 24, 15, 13, 6, 130, 9, 9, 13, 7, 39, 7, 20, 29, 5, 3, 2, 2], [155, 4, 39, 25, 26, 8, 102, 10, 9, 18, 7, 29, 9, 14, 23, 4, 4, 2, 2],
        [169, 4, 34, 32, 43, 10, 86, 6, 6, 20, 11, 28, 11, 12, 18, 5, 4, 3, 2], [182, 6, 28, 31, 42, 11, 92, 7, 18, 16, 14, 37, 15, 15, 22, 6, 3, 2, 2],
        [195, 7, 35, 33, 39, 11, 94, 8, 10, 12, 10, 31, 10, 24, 10, 4, 3, 2, 2], [205, 8, 24, 28, 37, 12, 100, 9, 7, 11, 15, 41, 7, 24, 13, 5, 3, 2, 1],
        [217, 11, 21, 24, 38, 10, 95, 9, 8, 10, 20, 31, 6, 36, 12, 5, 4, 3, 2], [225, 12, 20, 20, 39, 9, 86, 7, 8, 9, 23, 29, 7, 40, 9, 6, 5, 3, 2],
        [247, 10, 26, 18, 31, 11, 86, 12, 11, 15, 17, 41, 6, 31, 12, 6, 3, 3, 1], [271, 8, 29, 20, 25, 8, 91, 11, 13, 16, 14, 42, 5, 25, 15, 7, 4, 2, 1],
        [300, 11, 25, 27, 24, 8, 80, 10, 12, 13, 12, 33, 9, 28, 11, 5, 5, 3, 1], [350, 10, 21, 28, 25, 8, 74, 10, 11, 15, 12, 25, 8, 25, 13, 5, 4, 2, 1]]
    private let rows = StraightSix.fit.count
    private let hzOf: UnsafeMutablePointer<Double>
    private let low, high, breath: FBuf      // rows × 1025
    private var chassis, roll, tyre, hiss, inlet, fire, valve, lowAir, powderL, powderR, gravelL, gravelR, rattle, box, wander, buffet: Band
    private var rearBody, pipeA, pipeB, bark, neck: Resonance
    private var rush, chuff, shell: Band
    private let toHz, open, close, hang, fast, slow, tail, shelf, cover, blockDC, pulseTail, attack, decay, unwind, detection, transition: Double
    private var seed: Int32 = 50133, exhaustSeed: Int32 = 8721163
    private var theta = 0.0, hz = 43.5, load = 0.0, rumble = 0.0, speed = 0.0, slip = 0.0, L = 0.0, R = 0.0, gear = 1, clack = 0.0, thump = 0.0
    private var flutter = 0.0, rough = 0.0, prevHit = 0.0, snow = 0.0, index = 0, roadLevel = 0.75
    private let delay: FBuf, delayCount: Int
    private var smoothed = 0.0, next = 0.0, pos = 0, lp = 0.0, lp2 = 0.0, softL = 0.0, softR = 0.0, airL = 0.0, airR = 0.0
    private var exhaust = 0.68, port = 0, previousAngle = -1.0, tail1 = 0.0, tail2 = 0.0, dc = 0.0, rollOff = 0.0, env = 0.0, envSmooth = 0.0, over = 0.0
    private var eqMotor, eqPipe: Tone
    private let motorRoom, pipeRoom: Chamber
    private var energy = 0.0, duck = 1.0, want = 1.0, controlClock = 0, motorVolume = 1.0
    private var cutoffG = 0.0, amount = 0.0, left1 = 0.0, left2 = 0.0, right1 = 0.0, right2 = 0.0

    init(_ fs: Double) {
        self.fs = fs
        let N = Self.N, R = Self.fit.count
        hzOf = .allocate(capacity: R)
        low = .allocate(capacity: R * 1025); high = .allocate(capacity: R * 1025); breath = .allocate(capacity: R * 1025)
        for t in [low, high, breath] { t.initialize(repeating: 0, count: R * 1025) }
        let waves = (0..<18).map { h in (0..<N).map { i in Float(1e-3 * cos(Double(i) * Self.orders[h] * 2 * Double.pi / Double(N) + Self.phase[h])) } }
        for (k, row) in Self.fit.enumerated() {
            hzOf[k] = row[0]
            let bottom = low + k * 1025, top = high + k * 1025, res = breath + k * 1025
            for h in 0..<18 {
                let table = Self.orders[h] < 7 ? bottom : top
                for i in 0..<N {
                    let v = row[h + 1] * Double(waves[h][i])
                    table[i] = Float(Double(table[i]) + v)
                    if Self.orders[h] == 3 || Self.orders[h] == 4 { res[i] = Float(Double(res[i]) + v) }
                }
            }
            bottom[N] = bottom[0]; top[N] = top[0]; res[N] = res[0]
        }
        func b(_ hz: Double, _ q: Double) -> Band { Band(hz, q, fs) }
        chassis = b(38, 1.75); roll = b(83, 0.95); tyre = b(252, 0.66); hiss = b(1360, 0.71); inlet = b(620, 2.1); fire = b(162, 1.23)
        valve = b(1320, 1.15); lowAir = b(79, 1.5); powderL = b(880, 0.78); powderR = b(970, 0.8); gravelL = b(3090, 1.1); gravelR = b(3230, 1.3)
        rattle = b(72, 3.8); box = b(213, 1.85); wander = b(9, 0.59); buffet = b(4, 0.72)
        rush = b(215, 1.85); chuff = b(361, 2.1); shell = b(493, 2.4)
        rearBody = Resonance(72, 12, fs); pipeA = Resonance(119, 9.5, fs); pipeB = Resonance(142, 9.1, fs); bark = Resonance(226, 6.4, fs); neck = Resonance(335, 4.6, fs)
        func c(_ t: Double) -> Double { 1 - exp(-1 / (fs * t)) }
        toHz = c(0.022); open = c(0.032); close = c(0.044); hang = c(0.097); fast = c(0.012); slow = c(0.084); tail = c(0.136)
        shelf = 1 - exp(-2 * Double.pi * 4450 / fs); cover = c(33e-5); blockDC = c(54e-4); pulseTail = c(0.044)
        attack = c(17e-4); decay = c(0.012); unwind = c(0.16); detection = c(0.014); transition = c(8e-3)
        delayCount = max(1, Int(fs * 0.0113)); delay = .allocate(capacity: delayCount); delay.initialize(repeating: 0, count: delayCount)
        eqMotor = Tone(135, 1150, fs, c(0.012)); eqPipe = Tone(100, 480, fs, c(0.012))
        motorRoom = Chamber([0.0117, 0.0161, 0.0197, 0.0269], fs, c(0.012), c(0.084))
        pipeRoom = Chamber([0.0157, 0.0213, 0.0271, 0.0337], fs, c(0.012), c(0.084))
    }
    deinit { hzOf.deallocate(); low.deallocate(); high.deallocate(); breath.deallocate(); delay.deallocate() }

    @inline(__always) private func noise() -> Double {
        seed ^= seed << 13
        seed ^= Int32(bitPattern: UInt32(bitPattern: seed) >> 17)
        seed ^= seed << 5
        return Double(seed) / 2147483648
    }
    private static let banks = (0, 1, 0, 0, 1, 0, 1, 1)
    @inline(__always) private func portGain(_ p: Int) -> (Double, Bool, Double) {   // gain, bank B, arrival
        switch p {
        case 0: return (1.53, false, 0); case 1: return (0.47, true, 1.105); case 2: return (0.74, false, 2); case 3: return (0.87, false, 3)
        case 4: return (1.06, true, 4.105); case 5: return (1.23, false, 5); case 6: return (0.49, true, 6.105); default: return (0.28, true, 7.105)
        }
    }
    @inline(__always) private func tailpipe(_ th: Double, _ hz2: Double, _ ld: Double, _ rum: Double, _ unload: Double, _ puff: Double, _ random: Double) -> Double {
        let a = th * (8 / Double(Self.N))
        if a < previousAngle { port = 0 }
        previousAngle = a
        var A = 0.0, B = 0.0
        if port < 8 {
            let (gain, bankB, arrival) = portGain(port)
            if a >= arrival {
                let idle = clamp01((117 - hz2) / 68)
                let level = (0.63 + 0.99 * ld + 0.6 * rum + 0.88 * rollOff) * (54 / (hz2 + 10)).squareRoot()
                let beat = port == 0 ? 1.31 : port == 5 ? 1.08 : port == 4 ? 0.74 : 0.56
                let hit = gain * level * (1 + (0.12 + 0.14 * idle) * random + 0.083 * puff) * (1 + (beat - 1) * (0.35 + 0.65 * idle))
                if bankB { B = hit } else { A = hit }
                env += hit * (port == 0 ? 1.55 : port == 5 ? 1.29 : 0.6)
                port += 1
            }
        }
        let body = rearBody(A + 0.79 * B), first = pipeA(A + 0.18 * B), second = pipeB(B + 0.17 * A)
        let wall = bark(A + 0.52 * B), edge = neck(0.68 * A + B)
        over += unwind * (ld - over)
        rollOff += pulseTail * (max(unload, over - ld) - rollOff)
        env -= decay * env
        envSmooth += attack * (env - envSmooth)
        exhaustSeed = exhaustSeed &* 1664525 &+ 1013904223
        let air = Double(exhaustSeed) / 2147483648
        let breath2 = (0.13 * rush(air) + 0.077 * chuff(air) + 0.049 * shell(air)) * (1 + 0.7 * rollOff) * envSmooth
        let p1 = 0.81 * body + 0.73 * first + 0.67 * second
        let pressure = p1 + (0.56 + 0.27 * ld + 0.41 * rollOff) * wall + (0.34 + 0.16 * ld) * edge + breath2
        tail1 += cover * (pressure - tail1)
        tail2 += cover * (tail1 - tail2)
        dc += blockDC * (tail2 - dc)
        let pp = tail2 - dc
        return 0.263 * pp / (1 + 0.47 * pp * pp).squareRoot()
    }
    @inline(__always) private func saturate(_ x: Double) -> Double {
        let a = abs(x)
        return a < 0.67 ? x : (x < 0 ? -1 : 1) * (0.67 + 0.3 * tanh((a - 0.67) / 0.3))
    }
    private func master(_ left: FBuf, _ right: FBuf, _ n: Int, _ set: MixSettings, _ reset: Bool) {
        let cutoff = max(300, min(2e4, fs * 0.475, set.masterCutHz == 0 ? 4200 : set.masterCutHz))
        let target = tan(Double.pi * cutoff / fs), active: Double = set.masterLP != 0 ? 1 : 0
        if reset || cutoffG == 0 { cutoffG = target; amount = active; left1 = 0; left2 = 0; right1 = 0; right2 = 0 }
        for i in 0..<n {
            cutoffG += fast * (target - cutoffG)
            amount += transition * (active - amount)
            if abs(amount - active) < 1e-7 { amount = active }
            let g = cutoffG, a = 1 / (1 + g * (g + 2.0.squareRoot())), b = a * g, d = b * g
            let x = Double(left[i]), y = Double(right[i]), l = x - left2, r = y - right2
            let vL = a * left1 + b * l, vR = a * right1 + b * r
            let outL = left2 + b * left1 + d * l, outR = right2 + b * right1 + d * r
            left1 = 2 * vL - left1; left2 = 2 * outL - left2; right1 = 2 * vR - right1; right2 = 2 * outR - right2
            if amount != 0 { left[i] = clip(x + amount * (outL - x)); right[i] = clip(y + amount * (outR - y)) }
        }
    }
    @inline(__always) private func read(_ t: FBuf, _ i: Int, _ q: Double) -> Double { let a = Double(t[i]); return a + q * (Double(t[i + 1]) - a) }

    /// Renders one block (128 frames in the original's worklet). Clears `s.reset`.
    func render(_ left: FBuf, _ right: FBuf, _ frames: Int, _ s: inout SoundState) {
        let aim = max(39, min(340, s.rpm / 20))
        let power = s.gas * (1 - 0.88 * s.cut) * (1 - 0.9 * s.brake)
        let v = min(1.3, s.speed / 26), exhaustTarget = clamp01(s.exhaust), set = s.mix, resetMaster = s.reset
        eqMotor.set(set.engineBass, set.engineMid, set.engineTreble)
        eqPipe.set(set.exhaustBass, set.exhaustMid, set.exhaustTreble)
        motorRoom.set(set.engineWet, set.engineDecay, set.engineDamp)
        pipeRoom.set(set.exhaustWet, set.exhaustDecay, set.exhaustDamp)
        let vol = set.engineLevel * 0.01, threshold = set.trigger, ratio = 1 - 1 / set.ratio, limit = set.depth
        let attackDuck = 1 - exp(-1 / (fs * set.attack * 1e-3)), releaseDuck = 1 - exp(-1 / (fs * set.release * 1e-3))
        if s.reset {
            motorVolume = vol; energy = 0; duck = 1; want = 1; hz = aim; load = power; rumble = power; speed = v; slip = s.slip; L = 0; R = 0
            exhaust = exhaustTarget; clack = 0; thump = 0; prevHit = 0; gear = s.gear; s.reset = false
        }
        if s.gear != gear { gear = s.gear; clack = 0.8 }
        if s.impacts == nil && s.impact > prevHit + 0.01 { thump = max(thump, s.impact) }
        prevHit = s.impact
        let N = Double(Self.N)
        for i in 0..<frames {
            let n = noise(), b = noise(), r = noise(), f = noise()
            hz += toHz * (aim - hz)
            load += (power > load ? open : close) * (power - load)
            rumble += hang * (load - rumble)
            flutter += fast * (s.cut - flutter)
            speed += slow * (v - speed); slip += slow * (s.slip - slip); rough += slow * (s.rough - rough); snow += slow * (s.snow - snow)
            roadLevel += fast * (s.road - roadLevel)
            L += (s.l > L ? open : tail) * (s.l - L); R += (s.r > R ? open : tail) * (s.r - R)
            let rpmLoad = clamp01((hz - 46) / 120), running = clamp01((hz - 42) / 35)
            let instability = 0.63 * wander(n), puff = buffet(r)
            let cycle = hz * (1 + (28e-4 + 31e-4 * (1 - running)) * instability)
            theta += cycle * (N / 6 / fs)
            if theta >= N { theta -= N }
            while index > 0 && hzOf[index] > hz { index -= 1 }
            while index < rows - 2 && hzOf[index + 1] < hz { index += 1 }
            let h = Int(theta), m = theta - Double(h), j = index + 1, w = (hz - hzOf[index]) / (hzOf[j] - hzOf[index])
            let a0 = index * 1025, a1 = j * 1025
            let bass = read(low + a0, h, m) * (1 - w) + read(low + a1, h, m) * w
            let treble = read(high + a0, h, m) * (1 - w) + read(high + a1, h, m) * w
            let sub = read(breath + a0, h, m) * (1 - w) + read(breath + a1, h, m) * w
            let torque = 0.2 + 0.145 * running + 0.28 * rumble + 0.345 * load
            let pressure = (0.7 + 0.3 * running) * (0.16 + 0.27 * rumble + 0.57 * load)
            let inletAir = inlet(n), combustion = fire(b), timing = valve(f)
            let growl = clamp01(0.24 + rpmLoad * 0.66 + speed * 0.23), smooth = clamp01((hz - 85) / 112)
            let breathing = 0.02 * combustion + 0.021 * lowAir(n) + 0.021 * growl * inletAir + (3e-3 + 4e-3 * rpmLoad) * timing
            let air = pressure * breathing * (1 + 1.12 * bass + 1.35 * treble)
            let airG = 1 - exp(-6.28318 * (1180 + 2300 * smooth) / fs)
            smoothed += airG * (air - smoothed)
            next += airG * (smoothed - next)
            let blockA = torque * (bass + sub * (0.9 * speed - 0.12)) * (1 + 0.042 * puff + 0.049 * instability)
            let blockB = 1.1 * treble * torque * (0.47 + 0.53 * load) * (0.98 + 0.072 * instability)
            let block = blockA + blockB + next
            let unload = max(0, rumble - load)
            let mechA = (0.026 * clack + 9e-3 * flutter) * box(b)
            let mechanical = mechA + (0.039 * clack + (0.127 - 0.052 * exhaust) * unload + 0.125 * thump) * rattle(r)
            clack *= 1 - open; thump *= 1 - slow
            let wheel = 0.069 * speed + 8e-3 * slip + 0.024 * snow
            let bodyA = 3e-3 + 0.035 * speed + 0.017 * slip + 0.041 * rough
            let body = chassis(r) * (bodyA + 0.018 * snow + 0.011 * rumble + 0.085 * unload)
            let roadA = body + wheel * (0.42 * roll(r) + 0.19 * tyre(n))
            let road = (roadA + (4e-3 * speed * speed + 6e-3 * slip + 4e-3 * snow) * hiss(b)) * (1 + 0.1 * puff)
            let blend = 7e-4 * speed + 14e-4 * slip
            let snowL = (blend + 0.06 * L) * (0.75 * powderL(f) + 0.38 * gravelL(f))
            let snowR = (blend + 0.06 * R) * (0.75 * powderR(r) + 0.38 * gravelR(r))
            exhaust += open * (exhaustTarget - exhaust)
            let pipe = exhaust * eqPipe(tailpipe(theta, hz, load, rumble, unload, puff, f))
            energy += detection * (pipe * pipe - energy)
            if controlClock & 15 == 0 {
                let above = 10 * log10(energy + 1e-12) - threshold
                let knee = above >= 2 ? above : above <= -2 ? 0 : (above + 2) * (above + 2) / 8
                want = pow(10, -min(limit, ratio * knee) / 20)
            }
            controlClock &+= 1
            duck += (want < duck ? attackDuck : releaseDuck) * (want - duck)
            motorVolume += fast * (vol - motorVolume)
            let drive = eqMotor(block + mechanical) * motorVolume * duck
            motorRoom.run(drive); pipeRoom.run(pipe)
            let motor = drive + pipe, echo = Double(delay[pos])
            delay[pos] = Float(motor)
            pos += 1; if pos == delayCount { pos = 0 }
            lp += 0.165 * (echo - lp); lp2 += 0.12 * (lp - lp2)
            let stereo = 0.067 * (lp - lp2), dry = 0.96 * motor + 0.068 * lp + road * roadLevel
            let a = dry + stereo + motorRoom.left + pipeRoom.left + roadLevel * (snowL + 0.23 * snowR)
            let d = dry - stereo + motorRoom.right + pipeRoom.right + roadLevel * (snowR + 0.23 * snowL)
            softL += shelf * (a - softL); airL += shelf * (softL - airL)
            softR += shelf * (d - softR); airR += shelf * (softR - airR)
            left[i] = Float(saturate(airL)); right[i] = Float(saturate(airR))
        }
        impactFx?.render(left, right, frames, s, resetMaster)
        waveFx?.render(left, right, frames, s, resetMaster)
        master(left, right, frames, set, resetMaster)
        wiperFx?.render(left, right, frames, s, resetMaster)
        reduction = -20 * log10(duck)
    }
}

/// The lantern forest music bed (28–63 km), built from one looped recording.
final class WaveLayer {
    private struct Filter {
        let q, fs: Double
        var a = 0.0, b = 0.0, c = 0.0, u = 0.0, v = 0.0
        init(_ q: Double, _ fs: Double) { self.q = q; self.fs = fs }
        mutating func tune(_ f: Double) { let g = tan(Double.pi * f / fs); a = 1 / (1 + g * (g + 1 / q)); b = g * a; c = g * b }
        mutating func clear() { u = 0; v = 0 }
        @inline(__always) mutating func callAsFunction(_ x: Double) -> Double {
            let y = a * u + b * (x - v), z = v + b * u + c * (x - v)
            u = 2 * y - u; v = 2 * z - v
            return y / q
        }
    }
    let fs: Double, pcm: [Float], period: Double, n: Double
    private var low, high, body, pulse: Filter
    private let attack, release, follow, easeDown, easeUp: Double
    private var a: [Float], b: [Float], ai = 0, bi = 0, t = 0.0, p = 0.0, r = 0.0, amp = 0.0, running = false, keyPower = 0.0, carGain = 1.0
    init(_ fs: Double, _ pcm: [Float]) {
        self.fs = fs; self.pcm = pcm; period = Double(pcm.count); n = 8000 / fs
        low = Filter(2.4, fs); high = Filter(3.9, fs); body = Filter(1.3, fs); pulse = Filter(4.15, fs); body.tune(99)
        func c(_ t: Double) -> Double { 1 - exp(-1 / (t * fs)) }
        attack = c(0.085); release = c(0.17); follow = c(0.035); easeDown = c(0.052); easeUp = c(0.225)
        a = [Float](repeating: 0, count: Int((fs * 0.0973 + 0.5).rounded(.down))); b = [Float](repeating: 0, count: Int((fs * 0.1467 + 0.5).rounded(.down)))
    }
    private func wrap(_ x: Double) -> Double { (x.truncatingRemainder(dividingBy: period) + period).truncatingRemainder(dividingBy: period) }
    @inline(__always) private func read(_ p: Double) -> Double {
        let i = Int(p), j = i + 1 == pcm.count ? 0 : i + 1, v = Double(pcm[i])
        return v + (Double(pcm[j]) - v) * (p - Double(i))
    }
    func render(_ left: FBuf, _ right: FBuf, _ frames: Int, _ s: SoundState, _ reset: Bool) {
        if s.wave == 0 { running = false; return }
        if !running || reset {
            t = s.waveClock
            p = wrap(8000 * (0.8 * t - 0.018 / 0.317 * cos(t * 0.317) - 9e-3 / 0.109 * cos(t * 0.109)))
            r = wrap(8000 * (0.797 * t + 7.13 - 0.017 / 0.241 * cos(t * 0.241 + 2.6) - 9e-3 / 0.511 * cos(t * 0.511)))
            ai = 0; bi = 0
            for i in a.indices { a[i] = 0 }
            for i in b.indices { b[i] = 0 }
            low.clear(); high.clear(); body.clear(); pulse.clear(); amp = 0; keyPower = 0; carGain = 1; running = true
        }
        let level = 1.18 * s.wave * (0.25 + 0.75 * min(1, s.speed / 16))
        var i = 0
        while i < frames {
            let end = min(i + 64, frames)
            let dp = n * (0.8 + 0.018 * sin(0.317 * t) + 9e-3 * sin(0.109 * t)), dr = n * (0.797 + 0.017 * sin(0.241 * t + 2.6) + 9e-3 * sin(0.511 * t))
            let lift = 0.56 * sin(0.421 * t) + 0.31 * sin(0.913 * t + 1.6) + 0.13 * sin(0.148 * t)
            let drift = 0.53 * sin(0.333 * t + 2.2) + 0.32 * sin(0.792 * t) + 0.15 * sin(0.109 * t + 2.1)
            low.tune(202 * pow(2, 1.02 * lift)); high.tune(516 * pow(2, 0.88 * drift))
            let sw1 = 0.22 * sin(t * 0.614 + 0.92 * sin(0.173 * t)), sw2 = 0.14 * sin(0.248 * t + 1.7)
            let swell = 0.68 + sw1 + sw2 + 0.09 * sin(1.13 * t)
            let beat = 2 * Double.pi * t / 1.53 + 0.68 * sin(t * 0.463)
            let push = 0.5 - 0.5 * cos(beat + 0.38 * sin(t * 0.177))
            let weight = 0.13 + 1.65 * push * push * (0.92 + 0.08 * sin(0.862 * t))
            pulse.tune(150 + 6 * sin(0.512 * t) + 3 * sin(0.82 * t))
            let target = level * (0.37 + 0.63 * swell), shade = 0.42 + 0.17 * sin(0.392 * t + 0.4)
            t += Double(end - i) / fs
            while i < end {
                let x = read(p), y = read(r)
                p += dp; r += dr
                if p >= period { p -= period }
                if r >= period { r -= period }
                let mid = x * (1 - shade) + y * shade, bottom = body(mid), hit = weight * pulse(mid)
                let l = low(0.77 * x + 0.23 * y), h = high(0.35 * x + 0.65 * y), wide = Double(a[ai]), late = Double(b[bi])
                a[ai] = Float(0.37 * l + 0.69 * h + 0.09 * x + 0.46 * hit + 0.59 * late)
                b[bi] = Float(0.4 * l + 0.58 * h + 0.11 * y + 0.36 * hit - 0.56 * wide)
                ai += 1; if ai == a.count { ai = 0 }
                bi += 1; if bi == b.count { bi = 0 }
                amp += (target - amp) * (target > amp ? attack : release)
                let key = amp * hit
                keyPower += follow * (key * key - keyPower)
                let over = max(0, keyPower - 225e-6), aim = 1 - 0.438 * over / (over + 25e-4)
                carGain += (aim - carGain) * (aim < carGain ? easeDown : easeUp)
                let mono = 0.07 * mid + 0.09 * bottom + 0.4 * l + 0.74 * h + hit
                left[i] = clip(Double(left[i]) * carGain + amp * (mono + 0.58 * wide + 0.08 * late))
                right[i] = clip(Double(right[i]) * carGain + amp * (mono + 0.56 * late + 0.08 * wide))
                i += 1
            }
        }
    }
}

final class WiperLayer {
    let fs: Double, pcm: [Float], length: Double, step: Double
    private var previous: (cue: WiperCue, serial: Int)?, clock = 0.0
    init(_ fs: Double, _ pcm: [Float]) { self.fs = fs; self.pcm = pcm; length = Double(pcm.count / 6); step = 48000 / fs }
    private func add(_ left: FBuf, _ right: FBuf, _ n: Int, _ index: Int, _ age: Double) {
        var p = age * 48000
        if p >= length || p + Double(n) * step <= 0 { return }
        let offset = index * Int(length) * 2
        for i in 0..<n {
            if p >= length - 1 { break }
            if p >= 0 {
                let j = Int(p), k = offset + 2 * j, t = p - Double(j)
                left[i] = clip(Double(left[i]) + 1.15 * (Double(pcm[k]) + (Double(pcm[k + 2]) - Double(pcm[k])) * t))
                right[i] = clip(Double(right[i]) + 1.15 * (Double(pcm[k + 1]) + (Double(pcm[k + 3]) - Double(pcm[k + 1])) * t))
            }
            p += step
        }
    }
    func render(_ left: FBuf, _ right: FBuf, _ n: Int, _ s: SoundState, _ reset: Bool) {
        guard let w = s.wiper else { previous = nil; return }
        if previous == nil || previous!.serial != s.serial {
            if reset || previous == nil || w.start != previous!.cue.start || abs(w.age - clock) > 0.055 { clock = w.age }
            previous = (w, s.serial)
        }
        if w.gap < length / 48000 { add(left, right, n, (w.index + 2) % 3, clock + w.gap) }
        add(left, right, n, w.index % 3, clock)
        clock += Double(n) / fs
    }
}

final class ImpactLayer {
    let fs: Double, pcm: [Float], step: Double
    private var serial: Int?, clock = 0.0, latest = -Double.infinity
    init(_ fs: Double, _ pcm: [Float]) { self.fs = fs; self.pcm = pcm; step = 48000 / fs }
    private func voice(_ l: FBuf, _ r: FBuf, _ n: Int, _ age: Double, _ start: Int, _ frames: Double, _ gain: Double, _ pan: Double, _ fade: Double = 0) {
        var p = age * 48000
        if p >= frames || p + step * Double(n) <= 0 { return }
        let gl = gain * (1 - 0.55 * pan).squareRoot(), gr = gain * (1 + 0.55 * pan).squareRoot()
        for i in 0..<n {
            if p >= frames - 1 { break }
            if p >= 0 {
                let j = Int(p), k = 2 * (start + j), d = p - Double(j)
                let a = fade > 0 && p > frames - fade ? (frames - p) / fade : 1, e = a * a * (3 - 2 * a)
                l[i] = Float(Double(l[i]) + (Double(pcm[k]) + d * (Double(pcm[k + 2]) - Double(pcm[k]))) * gl * e)
                r[i] = Float(Double(r[i]) + (Double(pcm[k + 1]) + d * (Double(pcm[k + 3]) - Double(pcm[k + 1]))) * gr * e)
            }
            p += step
        }
    }
    func render(_ l: FBuf, _ r: FBuf, _ n: Int, _ s: SoundState, _ reset: Bool) {
        guard let q = s.impacts, let last = q.events.last else { serial = nil; latest = -.infinity; return }
        if serial != s.serial {
            if serial == nil || reset || q.offline || abs(q.time - clock) > 0.055 { clock = q.time }
            if !q.offline && last.t != latest && q.time - last.t < 0.09 { clock = last.t }
            latest = last.t; serial = s.serial
        }
        for h in q.events {
            let age = clock - h.t
            if age > 1.1 { continue }
            let pan = h.pan, g = h.level
            if h.kind == "marker" { voice(l, r, n, age, 133440, 8640, 0.086 * g, pan) }
            else if h.kind == "pole" { voice(l, r, n, age, 0, 52800, 0.205 * g, pan) }
            else {
                let side = !h.fatal && abs(pan) > 0.6
                voice(l, r, n, age, 52800, side ? 13920 : 32640, (side ? 0.175 : 0.244) * g, pan, side ? 6000 : 0)
                if h.fatal { voice(l, r, n, age, 85440, 48000, 0.155 * g, pan * 0.27) }
            }
        }
        clock += Double(n) / fs
    }
}
