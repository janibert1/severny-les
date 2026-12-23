import CoreHaptics
import Foundation
import QuartzCore

/// What the hand should know about the car at one moment. Channels are 0...1; `hits` and `strokes` only count upwards.
struct HapticFrame {
    var active = false                      // false on the grid, in a crash, on any menu
    var speed = 0.0, rpm = 0.0, gear = 1    // m/s
    var rough = 0.0, slip = 0.0, snow = 0.0, load = 0.0, brake = 0.0, hand = 0.0
    var hits: UInt8 = 0, hit: UInt8 = 0, hitLevel = 0.0, strokes: UInt8 = 0
}

/// Blends engine, road, snow and tyres into the one intensity and sharpness the Taptic Engine can render.
struct HapticMixer {
    private var metres = 0.0, clock = 0.0
    var duck = 0.0                          // pulls the bed down so a one-off cue stands out

    private func hash(_ i: Int) -> Double {
        var x = UInt32(truncatingIfNeeded: i) &* 2654435769
        x = (x ^ (x >> 16)) &* 2146121005; x = (x ^ (x >> 15)) &* 2221713035
        return Double(x ^ (x >> 16)) / 4294967296
    }
    private func noise(_ x: Double) -> Double {
        let i = floor(x), f = x - i, a = hash(Int(i)), b = hash(Int(i) + 1)
        return a + (b - a) * f * f * (3 - 2 * f)
    }
    private func ramp(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }

    mutating func mix(_ f: HapticFrame, _ dt: Double) -> (intensity: Double, sharpness: Double) {
        metres = (metres + f.speed * dt).truncatingRemainder(dividingBy: 1e5); clock = (clock + dt).truncatingRemainder(dividingBy: 1e4)
        duck *= exp(-dt * 11)
        let rolling = ramp(1, 14, f.speed), rev = max(0, min(1, (f.rpm - 900) / 5400))
        let grain = noise(metres / 0.55), lumps = noise(metres / 1.7 + 71), chatter = noise(clock * 23)
        let layers: [(Double, Double)] = [
            // engine: barely there at cruise, climbing under load towards the limiter
            (0.06 + 0.05 * rev + 0.19 * f.load * pow(rev, 2.2), 0.06 + 0.42 * rev),
            // packed snow is a faint fizz; ruts and washboard dig in
            (rolling * (0.035 + 0.27 * f.rough) * (0.35 + 0.65 * grain), 0.24 + 0.22 * f.rough),
            // deep snow: low, heavy, slow lumps
            (0.46 * f.snow * (0.55 + 0.45 * lumps), 0.05),
            // tyres letting go: grows and sharpens together, stuttering near the limit
            (0.48 * pow(f.slip, 1.25) * (1 - 0.5 * f.slip * chatter), 0.32 + 0.58 * f.slip),
            // hard braking pulses like ABS
            (0.34 * ramp(0.5, 0.9, f.brake) * (sin(clock * 2 * .pi * 11) > 0 ? 1 : 0.15), 0.5),
            // locked rear wheels grind
            (0.2 * f.hand * (0.6 + 0.4 * chatter), 0.55),
        ]
        var power = 0.0, sum = 0.0, sharp = 0.0
        for (i, s) in layers { power += i * i; sum += i; sharp += i * s }
        return (min(0.85, power.squareRoot()) * (1 - 0.65 * min(1, duck)), sum > 0 ? min(1, sharp / sum) : 0)
    }
}

/// One looping player carries the continuous bed and is only ever steered with dynamic parameters; cues are short one-shots on top.
/// Feed it as often as you like from any thread: it runs its own 50 Hz clock, and goes quiet by itself when frames stop coming.
final class HapticsManager {
    private let queue = DispatchQueue(label: "haptics", qos: .userInteractive)
    private let supported = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    /// seconds to hold back cues that belong to a picture arriving later than the telemetry
    private let lag: Double
    // everything below lives on `queue`
    private var on: Bool
    private var engine: CHHapticEngine?, running = false, retryAt = 0.0
    private var bed: CHHapticAdvancedPatternPlayer?, timer: DispatchSourceTimer?
    private var mixer = HapticMixer(), frame = HapticFrame(), fedAt = -1.0, tickedAt = 0.0
    private var sent = (intensity: 0.0, sharpness: 0.0, at: 0.0), hitAt = -1.0, hitLevel = 0.0
    // main thread only
    private var side = 0, detentAt = 0.0

    init(enabled: Bool, lag: Double = 0) { on = enabled; self.lag = lag }

    func setEnabled(_ v: Bool) {
        queue.async { [self] in
            guard on != v else { return }
            on = v
            if v { play([tick(0, 0.6, 0.6), tick(0.09, 0.85, 0.35)]) } else { rest(); engine?.stop(); running = false }
        }
    }
    func prepare() { queue.async { _ = self.wake() } }

    // MARK: driving
    func feed(_ f: HapticFrame) {
        queue.async { [self] in
            let now = CACurrentMediaTime(), p = frame, fresh = now - fedAt < 0.5
            frame = f; fedAt = now
            guard on, supported else { return }
            if fresh {      // after a gap the counters say nothing about this moment; a late packet counts backwards
                if Int8(bitPattern: f.hits &- p.hits) > 0 { strike(f.hit, f.hitLevel, now) }
                if Int8(bitPattern: f.strokes &- p.strokes) > 0 { play([tick(0, 0.3, 0.45)], after: lag) }
                if f.active && p.active && f.gear != p.gear && f.speed > 2 { shift(from: p.gear, to: f.gear) }
            }
            if f.active && timer == nil { run(now) }
        }
    }
    /// stops the bed at once
    func silence() { queue.async { self.frame.active = false; self.rest() } }

    private func run(_ now: Double) {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(20), leeway: .milliseconds(3))
        t.setEventHandler { [weak self] in self?.beat() }
        tickedAt = now; timer = t; t.resume()
    }
    private func rest() {
        timer?.cancel(); timer = nil
        try? bed?.stop(atTime: CHHapticTimeImmediate); bed = nil
    }
    private func beat() {
        let now = CACurrentMediaTime()
        guard on, frame.active, now - fedAt < 0.25 else { rest(); return }
        let m = mixer.mix(frame, max(0.001, min(0.1, now - tickedAt))); tickedAt = now
        guard wake() else { return }
        if bed == nil { startBed(); sent = (0, 0, 0) }
        // unchanged values are skipped, but never for long: a loop restart falls back to silence
        guard abs(m.intensity - sent.intensity) > 0.006 || abs(m.sharpness - sent.sharpness) > 0.01 || now - sent.at > 0.1 else { return }
        do {
            try bed?.sendParameters([CHHapticDynamicParameter(parameterID: .hapticIntensityControl, value: Float(m.intensity), relativeTime: 0),
                                     CHHapticDynamicParameter(parameterID: .hapticSharpnessControl, value: Float(m.sharpness), relativeTime: 0)], atTime: CHHapticTimeImmediate)
            sent = (m.intensity, m.sharpness, now)
        } catch { down() }
    }
    private func startBed() {
        guard let engine else { return }
        do {
            // intensity control multiplies the event, sharpness control adds to it; both begin at nothing
            let e = CHHapticEvent(eventType: .hapticContinuous, parameters: [.init(parameterID: .hapticIntensity, value: 1), .init(parameterID: .hapticSharpness, value: 0)], relativeTime: 0, duration: 30)
            let p = try engine.makeAdvancedPlayer(with: CHHapticPattern(events: [e], parameters: [.init(parameterID: .hapticIntensityControl, value: 0, relativeTime: 0)]))
            p.loopEnabled = true
            try p.start(atTime: CHHapticTimeImmediate)
            bed = p
        } catch { down() }
    }

    // MARK: engine life
    private func wake() -> Bool {
        if running { return true }
        let now = CACurrentMediaTime()
        guard on, supported, now >= retryAt else { return false }
        do {
            if engine == nil {
                let e = try CHHapticEngine()
                e.playsHapticsOnly = true; e.isAutoShutdownEnabled = true
                // calls, locking the phone, idling and media-server resets all end here; the next beat or cue starts it again
                e.stoppedHandler = { [weak self, weak e] _ in self?.queue.async { if let self, let e, self.engine === e { self.running = false; self.dropBed() } } }
                e.resetHandler = { [weak self, weak e] in self?.queue.async { if let self, let e, self.engine === e { self.down() } } }
                engine = e
            }
            try engine?.start()
            running = true
        } catch { down(); retryAt = now + 0.5 }
        return running
    }
    private func dropBed() { try? bed?.stop(atTime: CHHapticTimeImmediate); bed = nil }
    /// forget the engine and build a new one when next needed
    private func down() { dropBed(); engine = nil; running = false }

    // MARK: cues
    private func tick(_ t: Double, _ i: Double, _ s: Double) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [.init(parameterID: .hapticIntensity, value: Float(i)), .init(parameterID: .hapticSharpness, value: Float(s))], relativeTime: t)
    }
    /// a rumble that dies away; stepped by hand because the envelope parameters have no unit of time
    private func hum(_ t: Double, _ i: Double, _ s: Double, _ length: Double) -> [CHHapticEvent] {
        [1, 0.62, 0.36, 0.17].enumerated().map { k, x in
            CHHapticEvent(eventType: .hapticContinuous, parameters: [.init(parameterID: .hapticIntensity, value: Float(i * x)), .init(parameterID: .hapticSharpness, value: Float(s))],
                          relativeTime: t + length / 4 * Double(k), duration: length / 4)
        }
    }
    private func play(_ events: [CHHapticEvent], after wait: Double = 0, duck: Double = 0) {
        guard on, wake(), let engine else { return }
        mixer.duck = max(mixer.duck, duck)
        do {
            let p = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
            try p.start(atTime: wait > 0 ? engine.currentTime + wait : CHHapticTimeImmediate)
        } catch { down() }
    }
    private func shift(from a: Int, to b: Int) {
        if a > 0 && b > a { play([tick(0, 0.8, 0.85), tick(0.05, 0.4, 0.25)], after: lag, duck: 0.9) }              // kick, then the drive taking up
        else if b > 0 && a > b { play([tick(0, 0.32, 0.4), tick(0.055, 0.52, 0.6)], after: lag, duck: 0.6) }        // blip
        else { play([tick(0, 0.6, 0.2)], after: lag, duck: 0.5) }                                                   // in or out of reverse
    }
    private func strike(_ kind: UInt8, _ level: Double, _ now: Double) {
        let x = max(0, min(1, level)), crash = kind == 4
        guard crash || now - hitAt > 0.1 || x > hitLevel + 0.15 else { return }
        hitAt = now; hitLevel = x
        switch kind {
        case 4:     // full stop: slam, crunch, long rumble, debris
            play([tick(0, 1, 0.25), tick(0.018, 1, 0.95), tick(0.12, 0.7, 0.8), tick(0.21, 0.5, 0.6), tick(0.34, 0.35, 0.7)] + hum(0.02, 1, 0.2, 0.5), after: lag, duck: 1)
        case 5:     // snowbank: all push, no edge
            play([tick(0, 0.2 + 0.6 * x, 0.1)] + hum(0.01, 0.2 + 0.5 * x, 0.08, 0.1 + 0.14 * x), after: lag, duck: 0.5 * x)
        case 1:     // plastic marker: a light crack
            play([tick(0, 0.25 + 0.45 * x, 0.9), tick(0.03, 0.15 + 0.25 * x, 0.5)], after: lag, duck: 0.4)
        default:    // tree or pole: thump, crunch, shudder
            play([tick(0, 0.4 + 0.6 * x, 0.3), tick(0.014, 0.25 + 0.7 * x, 0.95)] + hum(0.015, 0.3 + 0.6 * x, kind == 2 ? 0.5 : 0.25, 0.09 + 0.16 * x), after: lag, duck: 0.6 + 0.4 * x)
        }
    }

    // MARK: controls
    func tap() { queue.async { self.play([self.tick(0, 0.5, 0.6)]) } }
    func success() { queue.async { self.play([self.tick(0, 0.55, 0.5), self.tick(0.13, 0.7, 0.6), self.tick(0.26, 1, 0.7)]) } }
    /// ratchet clicks on the way up, one soft drop on release
    func handbrake(_ pulled: Bool) {
        queue.async { [self] in play(pulled ? [tick(0, 0.4, 0.7), tick(0.03, 0.55, 0.75), tick(0.062, 0.8, 0.6)] : [tick(0, 0.45, 0.25)], duck: 0.5) }
    }
    /// Main thread. Ticks as a dragging thumb passes the middle; exactly 0 means it was lifted, which stays silent.
    func steer(_ v: Double) {
        let next = v > 0.05 ? 1 : v < -0.05 ? -1 : 0
        guard next != side else { return }
        let now = CACurrentMediaTime(), leaving = side == 0
        side = next
        if leaving || v == 0 || now - detentAt < 0.09 { return }
        detentAt = now
        queue.async { self.play([self.tick(0, 0.38, 0.8)]) }
    }
}
