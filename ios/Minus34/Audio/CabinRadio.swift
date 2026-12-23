import Foundation
import Accelerate
import AVFoundation

/// Listening position settings of the car stereo (the original's "driver" preset is the default).
struct RadioTuning: Codable, Equatable {
    var bass = 2.0, low = 0.5, mid = 0.5, voice = 1.0, air = -1.0, body = 45.0, space = 32.0, rear = 24.0, pan = 0.0, sub = 35.0, rattle = 24.0, threshold = 50.0
}

private struct Biquad {
    enum Kind { case lowpass, highpass, bandpass, peaking, lowshelf, highshelf }
    let kind: Kind, w0: Double, q: Double
    var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
    init(_ kind: Kind, _ hz: Double, _ q: Double, _ fs: Double) { self.kind = kind; w0 = 2 * Double.pi * min(hz, fs * 0.46) / fs; self.q = q; tune(0) }
    /// Web Audio's coefficient definitions (low/high pass Q is in dB, shelves use S = 1)
    mutating func tune(_ dB: Double) {
        let c = cos(w0), s = sin(w0), A = pow(10, dB / 40)
        var a0 = 1.0
        switch kind {
        case .lowpass, .highpass:
            let al = s / (2 * pow(10, q / 20)), k = kind == .lowpass ? 1 - c : 1 + c
            b0 = k / 2; b1 = kind == .lowpass ? k : -k; b2 = k / 2; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al
        case .bandpass: let al = s / (2 * q); b0 = al; b1 = 0; b2 = -al; a0 = 1 + al; a1 = -2 * c; a2 = 1 - al
        case .peaking: let al = s / (2 * q); b0 = 1 + al * A; b1 = -2 * c; b2 = 1 - al * A; a0 = 1 + al / A; a1 = -2 * c; a2 = 1 - al / A
        case .lowshelf, .highshelf:
            let al = s / 2 * 2.0.squareRoot(), r = 2 * al * A.squareRoot(), k: Double = kind == .lowshelf ? 1 : -1
            b0 = A * ((A + 1) - k * (A - 1) * c + r); b1 = k * 2 * A * ((A - 1) - k * (A + 1) * c); b2 = A * ((A + 1) - k * (A - 1) * c - r)
            a0 = (A + 1) + k * (A - 1) * c + r; a1 = -k * 2 * ((A - 1) + k * (A + 1) * c); a2 = (A + 1) + k * (A - 1) * c - r
        }
        b0 /= a0; b1 /= a0; b2 /= a0; a1 /= a0; a2 /= a0
    }
    @inline(__always) mutating func callAsFunction(_ x: Double) -> Double {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1; x1 = x; y2 = y1; y1 = abs(y) < 1e-30 ? 0 : y
        return y1
    }
}
private struct Delay {
    var buf: [Double], at = 0
    let whole: Int, part: Double
    init(_ ms: Double, _ fs: Double) { let d = ms * fs / 1000; whole = Int(d); part = d - Double(whole); buf = [Double](repeating: 0, count: whole + 2) }
    @inline(__always) mutating func callAsFunction(_ x: Double) -> Double {
        buf[at] = x
        var i = at - whole; if i < 0 { i += buf.count }
        var j = i - 1; if j < 0 { j += buf.count }
        at += 1; if at == buf.count { at = 0 }
        return buf[i] + (buf[j] - buf[i]) * part
    }
}
private struct Glide { var v = 0.0, to = 0.0; @inline(__always) mutating func step(_ k: Double) -> Double { v += (to - v) * k; return v } }

/// The stereo as heard from the driver's seat: speakers, reflections, boot subwoofer, trim rattle and soft ceiling.
final class CabinAcoustics {
    let fs: Double
    private var eq: [[Biquad]], eqGain = [Glide](repeating: Glide(), count: 5)
    private var hp: [Biquad], box: [Biquad], lp: [Biquad], boxGain = Glide()
    private var rearLP: [Biquad], crossA: [Biquad], crossB: [Biquad], nearD: [Delay], backD: [Delay], crossDA: [Delay], crossDB: [Delay]
    private var refHP: [Biquad], refLP: [Biquad]
    private var ir: [[Float]], history: [[Float]]
    private var monoHP: Biquad, monoLP1: Biquad, monoLP2: Biquad, monoD: Delay, rattleHP: Biquad, sideD: [Delay], ring: [[Biquad]]
    private var front = [Glide(), Glide()], rear = [Glide(), Glide()], balance = [Glide(), Glide()]
    private var reflection = Glide(), spatial = Glide(), dry = Glide(), woofer = Glide(), sens = Glide(), pressure = Glide(), trim = Glide(), output = Glide()
    private(set) var last = [Float](repeating: 0, count: 4096), lastAt = 0, shakePeak = 0.0
    private let k: Double, kBlock: Double
    private var scratchL = [Double](repeating: 0, count: 128), scratchR = [Double](repeating: 0, count: 128), refIn = [[Float]](repeating: [Float](repeating: 0, count: 128), count: 2)
    private var refOut = [[Float]](repeating: [Float](repeating: 0, count: 128), count: 2)

    init(_ fs: Double) {
        self.fs = fs
        k = 1 - exp(-1 / (fs * 0.018)); kBlock = 1 - exp(-128 / (fs * 0.018))
        func two(_ f: () -> Biquad) -> [Biquad] { [f(), f()] }
        eq = (0..<2).map { _ in [Biquad(.lowshelf, 80, 1.05, fs), Biquad(.peaking, 250, 1.05, fs), Biquad(.peaking, 1000, 1.05, fs), Biquad(.peaking, 3150, 1.05, fs), Biquad(.highshelf, 10000, 1.05, fs)] }
        hp = two { Biquad(.highpass, 42, -1, fs) }; box = two { Biquad(.peaking, 116, 1.14, fs) }; lp = two { Biquad(.lowpass, 15300, -1, fs) }
        rearLP = two { Biquad(.lowpass, 5500, -2, fs) }; crossA = two { Biquad(.lowpass, 2450, -2, fs) }; crossB = two { Biquad(.lowpass, 2450, -2, fs) }
        nearD = [Delay((0.87 + 0.24) / 0.343, fs), Delay(1.32 / 0.343, fs)]; backD = [Delay(1.43 / 0.343, fs), Delay(1.76 / 0.343, fs)]
        crossDA = [Delay(0.41, fs), Delay(0.41, fs)]; crossDB = [Delay(0.41, fs), Delay(0.41, fs)]
        refHP = two { Biquad(.highpass, 155, -2, fs) }; refLP = two { Biquad(.lowpass, 5400, -3, fs) }
        let count = Int((fs * 0.105).rounded(.up))
        ir = (0..<2).map { i in
            var b = [Double](repeating: 0, count: count)
            let taps: [(Double, Double)] = i == 1 ? [(2.6, 0.47), (4.8, -0.35), (7.1, 0.29), (11.3, 0.19), (16, -0.12)] : [(1.8, 0.46), (4.1, -0.38), (6.5, 0.27), (9.2, 0.22), (14.5, -0.13)]
            for (ms, v) in taps { b[Int((fs * ms / 1000).rounded())] = v }
            var seed = UInt32(2147 + i)
            for j in Int((fs * 9e-3).rounded(.up))..<count {
                seed = seed &* 1664525 &+ 1013904223
                b[j] += (Double(seed) / 2147483648 - 1) * 0.025 * (48000 / fs).squareRoot() * exp(-(Double(j) / fs - 9e-3) * 62)
            }
            return b.reversed().map { Float($0) }
        }
        history = (0..<2).map { _ in [Float](repeating: 0, count: count - 1 + 128) }
        monoHP = Biquad(.highpass, 24, -3, fs); monoLP1 = Biquad(.lowpass, 84, -3, fs); monoLP2 = Biquad(.lowpass, 84, -3, fs); monoD = Delay(1.86 / 0.343, fs)
        rattleHP = Biquad(.highpass, 204, -4, fs); sideD = [Delay(1.55, fs), Delay(2.45, fs)]
        ring = [[Biquad(.bandpass, 261, 4.7, fs), Biquad(.bandpass, 557, 7.3, fs), Biquad(.bandpass, 1090, 9, fs)], [Biquad(.bandpass, 324, 4.7, fs), Biquad(.bandpass, 673, 7.3, fs), Biquad(.bandpass, 1250, 9, fs)]]
    }
    func volume(_ v: Double) { output.to = v * 0.5; pressure.to = v }
    func tune(_ p: RadioTuning, bypass: Bool) {
        for (i, v) in [p.bass, p.low, p.mid, p.voice, p.air].enumerated() { eqGain[i].to = v }
        boxGain.to = p.body * 0.055; woofer.to = -1.69 * p.sub / 100
        sens.to = 2.52 * pow(6, (50 - p.threshold) / 100); trim.to = p.rattle * 0.0175
        let fade = p.rear * 0.01
        for i in 0..<2 {
            front[i].to = (i == 1 ? 0.91 : 0.98) * cos(fade * Double.pi / 2)
            rear[i].to = (i == 1 ? 0.87 : 0.94) * sin(fade * Double.pi / 2) * (0.54 + 0.46 * fade)
            let cut = max(0, (i == 1 ? -p.pan : p.pan) / 100)
            balance[i].to = bypass ? 1 : cos(cut * Double.pi / 2)
        }
        reflection.to = p.space * 85e-4; spatial.to = bypass ? 0 : 0.977; dry.to = bypass ? 1 : 0
    }
    @inline(__always) private func contact(_ x: Double) -> Double {
        let d = abs(max(-1, min(1, x))) - (x > 0 ? 0.19 : 0.24)
        if d <= 0 { return 0 }
        let hit = 1 - exp(-d * 36)
        return (x < 0 ? -1 : 1) * hit * hit * (0.36 + 0.64 * exp(-d * 11))
    }
    @inline(__always) private func ceiling(_ y: Double) -> Double {
        let x = max(-1, min(1, y)), a = abs(x)      // the original's 8193 point curve covers −2…2 of its table over −1…1 of input
        let t = a * 2
        return t < 0.78 ? x * 2 : (x < 0 ? -1 : 1) * (0.78 + 0.2 * tanh((t - 0.78) / 0.2))
    }
    /// In place, exactly 128 frames.
    func process(_ L: FBuf, _ R: FBuf) {
        for i in 0..<5 { let g = eqGain[i].step(kBlock); eq[0][i].tune(g); eq[1][i].tune(g) }
        let bg = boxGain.step(kBlock); box[0].tune(bg); box[1].tune(bg)
        var shake = 0.0
        for i in 0..<128 {
            let sl = Double(L[i]), sr = Double(R[i])
            var l = sl, r = sr
            for b in 0..<5 { l = eq[0][b](l); r = eq[1][b](r) }
            let mono = 0.5 * (l + r)
            let cl = lp[0](box[0](hp[0](l))), cr = lp[1](box[1](hp[1](r)))
            let nl = nearD[0](cl) * front[0].step(k), nr = nearD[1](cr) * front[1].step(k)
            let bl = backD[0](rearLP[0](cl)) * rear[0].step(k), br = backD[1](rearLP[1](cr)) * rear[1].step(k)
            let pl = nl + bl + 0.13 * (crossDA[1](crossA[1](nr)) + crossDB[1](crossB[1](br)))
            let pr = nr + br + 0.13 * (crossDA[0](crossA[0](nl)) + crossDB[0](crossB[0](bl)))
            refIn[0][i] = Float(refLP[0](refHP[0](pl))); refIn[1][i] = Float(refLP[1](refHP[1](pr)))
            let w = monoD(monoLP2(monoLP1(monoHP(mono)))) * woofer.step(k)
            let v = rattleHP(contact(w * pressure.step(k) * sens.step(k))) * trim.step(k)
            shake = max(shake, abs(v))
            let v0 = sideD[0](v), v1 = sideD[1](v)
            let s0 = 0.8 * ring[0][0](v0) + 0.59 * ring[0][1](v0) + 0.34 * ring[0][2](v0)
            let s1 = 0.8 * ring[1][0](v1) + 0.59 * ring[1][1](v1) + 0.34 * ring[1][2](v1)
            scratchL[i] = pl + w + s0; scratchR[i] = pr + w + s1
        }
        for c in 0..<2 {
            let n = ir[c].count
            history[c].withUnsafeMutableBufferPointer { h in
                memmove(h.baseAddress!, h.baseAddress! + 128, (n - 1) * 4)
                for i in 0..<128 { h[n - 1 + i] = refIn[c][i] }
                vDSP_conv(h.baseAddress!, 1, ir[c], 1, &refOut[c], 1, 128, vDSP_Length(n))
            }
        }
        for i in 0..<128 {
            let rg = reflection.step(k), sp = spatial.step(k), dr = dry.step(k), out = output.step(k)
            let l = (scratchL[i] + rg * Double(refOut[0][i])) * sp + Double(L[i]) * dr
            let r = (scratchR[i] + rg * Double(refOut[1][i])) * sp + Double(R[i]) * dr
            L[i] = Float(ceiling(l * balance[0].step(k) * out)); R[i] = Float(ceiling(r * balance[1].step(k) * out))
            last[lastAt] = L[i]; last[lastAt + 1] = R[i]; lastAt = (lastAt + 2) & 4095
        }
        shakePeak = max(shakePeak * 0.98, shake)
    }
}

/// Segment meter of the faceplate: 28 bars plus a peak bar.
struct RadioMeter {
    private var envelope = 0.0, peakHold = 0.0, holdUntil = 0.0, stamp = 0.0
    private(set) var level = 0, peak = 0
    mutating func update(_ s: [Float], active: Bool, now: Double) {
        guard active else { envelope = 0; peakHold = 0; holdUntil = 0; stamp = now; level = 0; peak = 0; return }
        var e = 0.0, p = 0.0
        for x in s { e += Double(x * x); p = max(p, Double(abs(x))) }
        let amp = 0.68 * (e / Double(s.count)).squareRoot() + 0.32 * p, dt = max(1e-3, min(0.1, now - stamp))
        stamp = now
        let goal = amp < 5e-4 ? 0 : min(1, pow(amp / 0.37, 0.54))
        envelope += (goal - envelope) * (1 - exp(-dt / (goal > envelope ? 0.017 : 0.098)))
        if envelope > peakHold { peakHold = envelope; holdUntil = now + 0.12 } else if now > holdUntil { peakHold = max(envelope, peakHold - dt * 1.35) }
        level = Int((envelope * 28).rounded()); peak = Int((peakHold * 28).rounded())
    }
}
