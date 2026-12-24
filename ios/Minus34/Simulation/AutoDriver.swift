import Foundation

/// Drives the car for someone who only wants to watch: reads the road ahead and works the same pedals and wheel a player has.
/// Call `drive` once per simulation step. It never moves the car itself.
struct AutoDriver {
    /// lateral and braking comfort in m/s², cruise in m/s
    static let corner = 2.75, easing = 1.15, cruise = 86 / 3.6
    private enum Phase { case road, reverse, away }

    private(set) var steer = 0.0, gas = 0.0, brake = 0.0
    /// extra head turn into the coming bend, in the camera's sign (right is negative)
    private(set) var glance = 0.0
    private(set) var recoveries = 0
    private var phase = Phase.road, clock = 0.0, stuck = 0.0, from = (s: 0.0, x: 0.0), attempts = 0, clearFrom = 0.0
    private var limit = 0.0, aim = 0.0, scan = 0, ahead = 0.0

    /// wedged for good (about a minute and a half of trying): time for a fresh run
    var trapped: Bool { attempts > 12 }

    /// heading of the road, radians to the right of straight on
    private static func heading(_ r: RoadSystem, _ s: Double) -> Double { atan(r.roadSlope(max(0, s))) }
    /// signed curvature in 1/m, right positive
    private static func bend(_ r: RoadSystem, _ s: Double) -> Double {
        let a = heading(r, s - 2), b = heading(r, s + 2)
        return (b - a) / 4 * cos((a + b) / 2)
    }
    /// Wedged between trunks the obvious way out keeps failing the same way, so from the third attempt on work through the others.
    private static let tries: [(back: Double, on: Double)] = [(0, 1), (0, -1), (1, -1), (-1, 1), (1, 1), (-1, -1), (0, 0)]
    private static func wrap(_ a: Double) -> Double { atan2(sin(a), cos(a)) }
    private static func slew(_ x: Double, _ to: Double, up: Double, down: Double, _ h: Double) -> Double {
        x + clampD(to - x, -down * h, up * h)
    }

    /// fastest comfortable speed here, given every bend within braking reach
    private func pace(_ c: CarState, _ r: RoadSystem) -> Double {
        // a slow drift in pace keeps long straights from feeling like cruise control
        var v = Self.cruise + 1.2 * sin(c.t * 0.071) + 0.7 * sin(c.t * 0.173 + 2), d = 0.0
        while d <= 150 {
            let k = abs(Self.bend(r, c.s + d))
            if k > 1e-4 { v = min(v, sqrt(Self.corner / k + 2 * Self.easing * max(0, d - 6))) }
            d += 5
        }
        return max(7, v)
    }

    mutating func drive(_ c: CarState, _ r: RoadSystem, _ h: Double) -> CarInput {
        if c.crashing || c.crashed || c.wakeAge < 0.62 {
            let n = recoveries
            self = AutoDriver(); recoveries = n
            return CarInput(assist: true)
        }
        let v = c.speed, road = Self.heading(r, c.s), course = Self.wrap(c.body - road)
        let off = (c.x - r.roadX(c.s)) * cos(road)
        if scan == 0 { limit = pace(c, r); ahead = Self.bend(r, c.s + max(8, 1.1 * v)) }
        scan = (scan + 1) % 6
        clock += h

        switch phase {
        case .road, .away:
            // wheels turning but the car going nowhere means a snowbank or a trunk
            stuck = v < 0.9 && clock > 1.5 ? stuck + h : max(0, stuck - 2 * h)
            if phase == .away && clock > 2 && v > 3 { phase = .road }
            if c.distance > clearFrom + 40 { attempts = 0 }
            if stuck > 1.1 {
                phase = .reverse; clock = 0; stuck = 0; from = (c.s, c.x)
                attempts += 1; recoveries += 1; clearFrom = c.distance
            }
        case .reverse:
            let moved = hypot(c.s - from.s, c.x - from.x), want = [4.5, 6, 7.5, 9, 3][attempts % 5]
            if moved > want || clock > 5.5 { phase = .away; clock = 0 }
        }
        if phase == .reverse { return backUp(c, course, off, h) }

        // wheel: road curvature a moment ahead, plus a critically damped pull back to the line
        // the hands and the front tyres need a moment, so judge heading and offset where the car will be by then
        let lag = 0.26 * smoothEdge(3, 9, v), now = Self.wrap(course + (v > 2 ? c.beta : 0))
        let track = now + clampD((c.yawRate - v * Self.bend(r, c.s)) * lag, -0.25, 0.25)
        let reach = max(6, 1.0 * v), line = clampD(24 * ahead, -0.38, 0.38), miss = off + v * sin(now) * lag - line
        let pull = clampD(miss / (reach * reach), -0.6 / reach, 0.6 / reach)
        let curve = Self.bend(r, c.s + 0.42 * v) - pull - 1.9 * sin(clampD(track, -1.5, 1.5)) / reach
        let sliding = smoothEdge(0.09, 0.2, abs(c.beta))
        let rack = atan(CarState.driveWB * curve) + 0.03 * clampD(curve * v - c.yawRate, -0.6, 0.6) * smoothEdge(3, 9, v)
        let lock = 0.066 + 0.497 / (1 + 0.012 * v * v), ask = Self.wheel(clampD(rack / lock, -1, 1))
        let urgent = max(sliding, smoothEdge(1.2, 2.4, abs(miss)), 1 - smoothEdge(3, 8, v))
        aim = respondD(aim, ask, mixD(7, 14, urgent), h)
        steer = Self.slew(steer, aim, up: mixD(1.15, 3.6, urgent), down: mixD(1.15, 3.6, urgent), h)

        if phase == .away && attempts >= 3 && clock < 2.2 { steer = Self.slew(steer, Self.tries[attempts % Self.tries.count].on, up: 3, down: 3, h); aim = steer }

        // pedals: ask for an acceleration, then work out which pedal gives it
        let lost = max(smoothEdge(1.8, 3, abs(miss)), smoothEdge(0.25, 0.7, abs(course)), 0.7 * sliding)
        let goal = min(limit, mixD(limit, 7, lost)), hurry = smoothEdge(4, 9, v - goal)   // only when handed a car that is far too fast
        let want = clampD(0.55 * (goal - v), mixD(-1.9, -4.4, hurry), 1.25)
        let mass = CarState.driveMass, ratio = CarState.gearRatios[max(1, c.gear)]
        let engine = min(5500, 225 * ratio * 2.8), drag = 2 * min(295, 14 * v)
        let need = mass * want + 210 + 0.448 * v * v + mass * 9.81 * sin(c.roadPitch)
        // driving force shares the rear tyres' grip with cornering: too much of it uphill in second makes the tail wander
        let digging = phase == .away || (stuck > 0.3 && clock > 1.5) || abs(off) > 2.8 && v < 9
        let share = digging ? need : min(need, 2500 - 260 * min(4, abs(v * c.yawRate)))
        let press = (share + drag) / (engine + drag)
        // after a recovery the car sits in deep snow and needs a real push
        let top = digging ? 0.95 : mixD(0.62, 0.92, smoothEdge(3, 9, v)) * (1 - 0.5 * sliding)
        gas = Self.slew(gas, clampD(press, 0, top), up: 0.9, down: 2.2, h)
        let stop = press < -0.02 ? clampD(-(share + drag) / (mass * 7.7), 0, mixD(0.5, 0.75, hurry)) : 0
        brake = Self.slew(brake, stop, up: mixD(0.8, 4, hurry), down: 1.4, h)
        if brake > 0.01 { gas = min(gas, 0.12) }

        glance = respondD(glance, clampD(-6.5 * ahead, -0.085, 0.085) * smoothEdge(5, 14, v), 1.6, h)
        // rolling backwards or still in reverse: the gas pedal brakes, then selects first
        if c.gear < 0 { return CarInput(throttle: 0.8, steer: steer, assist: true) }
        return CarInput(throttle: gas, brake: brake, steer: steer, assist: true)
    }

    /// wheel travel for a share of the available lock (undoes the wheel's progressive response)
    private static func wheel(_ y: Double) -> Double {
        var x = y
        for _ in 0..<4 { x -= (x * (0.64 + 0.36 * x * x) - y) / (0.64 + 1.08 * x * x) }
        return clampD(x, -1, 1)
    }

    /// Hold the brake to select reverse, then swing the nose back towards the road.
    private mutating func backUp(_ c: CarState, _ course: Double, _ off: Double, _ h: Double) -> CarInput {
        // where the nose should point once clear: along the road and a little towards its middle
        let turn = Self.wrap(course + clampD(off * 0.16, -0.5, 0.5))
        let lock = attempts < 3 ? clampD(turn * 2.2, -1, 1) : Self.tries[attempts % Self.tries.count].back
        steer = Self.slew(steer, lock, up: 2.5, down: 2.5, h)
        glance = respondD(glance, 0, 2, h); gas = 0; brake = 0; aim = steer
        return CarInput(brake: c.gear < 0 && c.u < -2.6 ? 0.15 : c.gear < 0 ? 0.75 : 1, steer: steer, assist: true)
    }

    /// Clears the screen a little sooner than the car's own interval wiper would.
    func wantsWipe(_ g: GlassSim, _ t: Double) -> Bool { t - g.start > 4.5 && g.buildup > 0.55 }
}

/// Spots a driver who really means to take over. Whatever was held when Auto Drive began has to be let go first.
struct Takeover {
    private var armed = false, held = 0.0
    mutating func step(gas: Double, brake: Double, steer: Double, hand: Bool, _ dt: Double) -> Bool {
        let firm = gas > 0.35 || brake > 0.35 || abs(steer) > 0.55 || hand
        if !armed { armed = gas < 0.1 && brake < 0.1 && abs(steer) < 0.2 && !hand; return false }
        held = firm ? held + dt : 0
        return held > 0.2
    }
}
