import AVFoundation
import Foundation
import os

/// Decoded music waiting for the audio thread.
final class MusicRing {
    static let capacity = 1 << 17
    private let l = FBuf.allocate(capacity: capacity), r = FBuf.allocate(capacity: capacity)
    private var lock = os_unfair_lock(), head = 0, tail = 0
    private(set) var played = 0
    init() { l.initialize(repeating: 0, count: Self.capacity); r.initialize(repeating: 0, count: Self.capacity) }
    deinit { l.deallocate(); r.deallocate() }
    var filled: Int { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return head - tail }
    var consumed: Int { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return played }
    func clear() { os_unfair_lock_lock(&lock); head = 0; tail = 0; played = 0; os_unfair_lock_unlock(&lock) }
    func write(_ a: FBuf, _ b: FBuf, _ n: Int) {
        os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }
        for i in 0..<min(n, Self.capacity - (head - tail)) { let k = head & (Self.capacity - 1); l[k] = a[i]; r[k] = b[i]; head += 1 }
    }
    /// fills what is there, silence for the rest
    func read(_ a: FBuf, _ b: FBuf, _ n: Int) {
        var m = 0
        if os_unfair_lock_trylock(&lock) {
            m = min(n, head - tail)
            for i in 0..<m { let k = tail & (Self.capacity - 1); a[i] = l[k]; b[i] = r[k]; tail += 1 }
            played += m
            os_unfair_lock_unlock(&lock)
        }
        for i in m..<n { a[i] = 0; b[i] = 0 }
    }
}

/// Game sound (synthesised straight six, road, impacts, wipers, forest music) and the car stereo, mixed for the speakers.
final class AudioHost {
    static let fs = 48000.0
    private let engine = AVAudioEngine()
    private let synth: StraightSix, cabin = CabinAcoustics(fs)
    let ring = MusicRing()
    private var node: AVAudioSourceNode?
    private var entry: ([Float], [Float]) = ([], [])

    // shared with the audio thread
    private struct Shared { var state = SoundState(), gain = 0.0, radioOn = false, entryStart = 0, entryStop = 0, volume = 0.0, tuning = RadioTuning(), bypass = false, tuneSerial = 0 }
    private var lock = os_unfair_lock(), shared = Shared()
    private var local = Shared(), gain = 0.0, entryAt = -1, entryFade = 0, tail = 0, quiet = 0
    private var probe = [Float](repeating: 0, count: 4096), probeShake = 0.0
    private let L = FBuf.allocate(capacity: 128), R = FBuf.allocate(capacity: 128), ML = FBuf.allocate(capacity: 128), MR = FBuf.allocate(capacity: 128)
    private var left = 0
    #if targetEnvironment(simulator)
    /// peak, energy, frames since the last check
    var meter: (Float, Float, Int) = (0, 0, 0)
    #endif
    private let gUp = 1 - exp(-1 / (0.017 * fs)), gDown = 1 - exp(-1 / (9e-3 * fs))

    static func makeSynth(_ folder: URL) -> StraightSix {
        func data(_ n: String) -> Data { (try? Data(contentsOf: folder.appendingPathComponent(n))) ?? Data() }
        func pcm16(_ n: String) -> [Float] { data(n).withUnsafeBytes { $0.bindMemory(to: Int16.self).map { Float($0) / 32768 } } }
        let synth = StraightSix(fs)
        synth.impactFx = ImpactLayer(fs, pcm16("impact_pcm.bin"))
        synth.wiperFx = WiperLayer(fs, data("wiper_pcm.bin").withUnsafeBytes { Array($0.bindMemory(to: Float.self)) })
        synth.waveFx = WaveLayer(fs, pcm16("wave_pcm.bin"))
        return synth
    }
    init(folder: URL) {
        synth = Self.makeSynth(folder)
        if let f = try? AVAudioFile(forReading: folder.appendingPathComponent("race_entry.wav")), let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil, let c = b.floatChannelData {
            let n = Int(b.frameLength), k = Int(f.processingFormat.channelCount)
            entry = (Array(UnsafeBufferPointer(start: c[0], count: n)), Array(UnsafeBufferPointer(start: c[k > 1 ? 1 : 0], count: n)))
        }
    }
    // MARK: main thread
    private func edit(_ f: (inout Shared) -> Void) { os_unfair_lock_lock(&lock); f(&shared); os_unfair_lock_unlock(&lock) }
    func start() {
        #if os(iOS)
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setPreferredIOBufferDuration(0.008); try? s.setActive(true)
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            if (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue { self?.resume() }
        }
        #endif
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in self?.resume() }
        let format = AVAudioFormat(standardFormatWithSampleRate: Self.fs, channels: 2)!
        let n = AVAudioSourceNode(format: format) { [unowned self] _, _, frames, list in
            let b = UnsafeMutableAudioBufferListPointer(list)
            guard b.count > 1, let l = b[0].mData?.assumingMemoryBound(to: Float.self), let r = b[1].mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            self.pull(l, r, Int(frames))
            return noErr
        }
        node = n
        engine.attach(n); engine.connect(n, to: engine.mainMixerNode, format: format)
        resume()
    }
    func resume() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(true)
        #endif
        if !engine.isRunning { engine.prepare(); try? engine.start() }
    }
    func suspend() { engine.pause() }
    /// `level` is the game volume 0…1, zero whenever the game is not running or muted
    func post(_ s: SoundState?, level: Double) {
        edit { q in
            q.gain = level
            guard var s else { return }
            s.serial = q.state.serial + 1
            s.reset = s.reset || (q.state.reset && q.state.serial != seen)
            q.state = s
        }
    }
    private var seen = 0
    func playEntry() { edit { $0.entryStart += 1 } }
    func stopEntry() { edit { $0.entryStop += 1 } }
    func radio(on: Bool, volume: Double, tuning: RadioTuning, bypass: Bool) { edit { $0.radioOn = on; $0.volume = volume; if $0.tuning != tuning || $0.bypass != bypass || $0.tuneSerial == 0 { $0.tuning = tuning; $0.bypass = bypass; $0.tuneSerial += 1 } } }
    /// last 2048 stereo frames that left the stereo, and the rattle level
    func radioProbe() -> ([Float], Double) { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return (probe, probeShake) }

    // MARK: audio thread
    func pull(_ l: FBuf, _ r: FBuf, _ frames: Int) {
        var i = 0
        while i < frames {
            if left == 0 { block(); left = 128 }
            let n = min(left, frames - i), from = 128 - left
            memcpy(l + i, L + from, n * 4); memcpy(r + i, R + from, n * 4)
            i += n; left -= n
        }
    }
    private func block() {
        if os_unfair_lock_trylock(&lock) {
            if shared.entryStart != local.entryStart { entryAt = 0; entryFade = 0 }
            if shared.entryStop != local.entryStop && entryAt >= 0 && entryFade == 0 && shared.entryStart == local.entryStart { entryFade = Int(0.06 * Self.fs) }
            let tune = shared.tuneSerial != local.tuneSerial
            local = shared; seen = shared.state.serial
            if tune { cabin.tune(local.tuning, bypass: local.bypass) }
            cabin.volume(local.volume)
            if tail > 0 { cabin.last.withUnsafeBytes { s in probe.withUnsafeMutableBytes { $0.copyMemory(from: s) } }; probeShake = cabin.shakePeak }
            os_unfair_lock_unlock(&lock)
        }
        if local.gain > 0 || gain > 1e-4 {
            synth.render(L, R, 128, &local.state)
            local.state.reset = false
            if entryAt >= 0 {
                for i in 0..<128 {
                    guard entryAt < entry.0.count else { entryAt = -1; break }
                    var g: Float = 1
                    if entryFade > 0 { entryFade -= 1; if entryFade == 0 { entryAt = -1; break }; g = min(1, Float(entryFade) / 480) }
                    L[i] += entry.0[entryAt] * g; R[i] += entry.1[entryAt] * g; entryAt += 1
                }
            }
            let k = local.gain > 0 ? gUp : gDown
            for i in 0..<128 { gain += (local.gain - gain) * k; L[i] *= Float(gain); R[i] *= Float(gain) }
        } else {
            gain = 0; entryAt = -1
            for i in 0..<128 { L[i] = 0; R[i] = 0 }
        }
        if local.radioOn { tail = 400 } else if tail > 0 { tail -= 1 }
        if tail > 0 {
            if local.radioOn { ring.read(ML, MR, 128) } else { for i in 0..<128 { ML[i] = 0; MR[i] = 0 } }
            cabin.process(ML, MR)
            for i in 0..<128 { L[i] += ML[i]; R[i] += MR[i] }
        }
        for i in 0..<128 { L[i] = max(-1, min(1, L[i])); R[i] = max(-1, min(1, R[i])) }
        #if targetEnvironment(simulator)
        for i in 0..<128 { meter.0 = max(meter.0, abs(L[i]), abs(R[i])); meter.1 += L[i] * L[i] }; meter.2 += 128
        #endif
    }
}

/// What the sound needs to know about the car (upstream `driveSoundState`).
func driveSound(_ c: CarState, glass g: GlassSim, seed: UInt32, endless: Bool, surface: Double, exhaust: Double, reset: Bool) -> SoundState {
    var s = SoundState()
    let v = abs(c.speed), spd = min(1, v / 6)
    var dirt = 0.0, scrub = 0.0
    for w in c.wheels { dirt += w.deep; scrub += min(1, abs(w.slip) * 0.78 + abs(w.lat) * 1.32) }
    if let e = c.impactSounds.last, c.t - e.t <= 1.12 { s.impacts = ImpactCue(time: c.t, events: c.impactSounds) }
    let age = c.t - g.start
    if c.t > 0 && age < 1.64 { s.wiper = WiperCue(start: g.start, age: age, index: g.strokeIndex, gap: g.start - g.previous) }
    s.wave = endless ? WorldRenderer.lanternBend(c.distance) : 0
    s.waveClock = s.wave != 0 ? c.t + Double(seed % 10007) * 0.137 : 0
    s.rpm = c.rpm; s.gear = c.gear; s.gas = c.crashing ? 0 : c.gas; s.brake = c.brake
    s.cut = c.shift < 0 ? 0 : exp(-pow((c.shift - 0.46) / 0.196, 2))
    s.speed = v; s.rough = min(1, abs(c.rough) * 110) * spd; s.slip = min(1, scrub * 0.29) * spd; s.snow = 0.25 * dirt * spd
    s.l = min(1, c.sprayL); s.r = min(1, c.sprayR); s.impact = min(1, c.impact); s.road = surface; s.exhaust = exhaust; s.reset = reset
    return s
}
