import Foundation

/// Condenses the 120 Hz simulation into the few signals a hand on the wheel would notice.
/// Continuous channels are 0...1; one-off events only ever count upwards so a reader may miss frames.
struct HapticSense {
    enum Hit: UInt8 { case none, marker, pole, tree, crash, bank }
    private(set) var rough = 0.0, slip = 0.0, snow = 0.0, load = 0.0, brake = 0.0, hand = 0.0
    private(set) var hits: UInt8 = 0, hitLevel = 0.0, hit = Hit.none, strokes: UInt8 = 0
    private var clock = 0.0, heard = -1.0, struck = -1.0, crashing = false, bankPeak = 0.0, wiper = Double.infinity

    /// Call once after every simulation step.
    mutating func step(_ c: CarState, wiperAge: Double, _ h: Double) {
        if c.t < clock || c.t == 0 { heard = -1; struck = -1; crashing = false; bankPeak = 0; wiper = .infinity }
        clock = c.t

        let w = c.wheels, moving = smoothEdge(1.2, 6, c.speed)
        // the body's bob is filtered out of `rough`, leaving only what comes through the tyres
        let bumps = min(1, abs(c.rough) / 0.024) * moving
        rough = respondD(rough, bumps, bumps > rough ? 60 : 14, h)
        let loose = 0.25 * (w[0].deep + w[1].deep + w[2].deep + w[3].deep)
        snow = respondD(snow, min(1, 0.4 * loose + 0.6 * c.bank) * moving, 18, h)
        // Rear angle leads: that is the end that steps out. The fronts report scrub, wheelspin comes on top.
        let rear = max(abs(w[2].lat), abs(w[3].lat)), front = max(abs(w[0].lat), abs(w[1].lat))
        let angle = max(0, min(1, (max(rear, 0.8 * front) - 0.05) / 0.43))
        let spin = 0.55 * smoothEdge(0.07, 0.4, max(w[2].slip, w[3].slip)) * smoothEdge(0.2, 0.7, c.gas)
        slip = respondD(slip, max(pow(angle, 0.8) * moving, spin), 26, h)
        load = c.gas * (c.shift < 0 ? 1 : 1 - 0.73 * bellD(c.shift, 0.49, 0.195))
        brake = c.brake * moving; hand = c.hand * moving

        if c.crashing && !crashing { event(.crash, 1); heard = c.t }
        crashing = c.crashing
        if let e = c.impactSounds.last, e.t > heard {
            heard = e.t
            if !e.fatal { event(e.kind == "tree" ? .tree : e.kind == "pole" ? .pole : .marker, e.level) }
        }
        // snowbank: a fresh rise of the shock envelope, unless a solid object caused it
        let rise = c.impact - bankPeak
        bankPeak = max(c.impact, bankPeak * exp(-h * 3))
        if rise > 0.012 && c.impact > 0.16 && c.t - struck > 0.34 && !c.crashing { event(.bank, min(1, 0.25 + 0.75 * c.impact)) }

        for end in [Wiper.stroke / 2, Wiper.stroke] where wiper < end && wiperAge >= end { strokes &+= 1 }
        wiper = wiperAge
    }
    private mutating func event(_ k: Hit, _ level: Double) { hit = k; hitLevel = max(0, min(1, level)); hits &+= 1; struck = clock }
}
