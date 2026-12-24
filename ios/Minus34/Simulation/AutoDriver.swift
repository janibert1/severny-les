import Foundation

/// The line a rally driver would take: the flattest path that fits between the banks, rolled out ahead of the car, with the speed each metre allows.
private struct RacingLine {
    static let step = 4.0, count = 60, behind = 3
    private var first = Int.min
    var ready: Bool { first != Int.min }
    /// path x, limits left and right of the road centre, and the resulting curvature (right positive) and speed
    private var road = [Double](repeating: 0, count: count), off = [Double](repeating: 0, count: count), room = [Double](repeating: 0, count: count)
    private(set) var bend = [Double](repeating: 0, count: count), pace = [Double](repeating: 0, count: count)

    static func chance(_ i: Int, _ salt: Int) -> Double { Forest.treeSample(Int32(truncatingIfNeeded: i &* 1_640_531 &+ salt &* 73_856_093)) }

    mutating func plan(_ c: CarState, _ r: RoadSystem, grip: Double, braking: Double, top: Double) {
        let n = Self.count, h = Self.step, start = Int(floor(c.s / h)) - Self.behind
        if first == Int.min || start < first || start - first > 12 {
            first = start
            for i in 0..<n { fill(i, r); off[i] = clampD(c.x - r.roadX(c.s), -room[i], room[i]) * max(0, 1 - Double(i) / 12) }
        } else if start > first {
            let k = start - first
            first = start
            road.removeFirst(k); off.removeFirst(k); room.removeFirst(k)
            for i in (n - k)..<n { road.append(0); room.append(0); off.append(0.9 * off[i - 1]); fill(i, r) }
        }
        // the first few metres give in towards where the car really is and is going, so a wide moment is driven out of instead of fought
        let fixed = Self.behind + 3, going = c.body + c.beta
        if c.speed > 3 && cos(going) > 0.4 {
            for i in 0..<fixed { off[i] += 0.02 * (c.x + tan(going) * (Double(first + i) * h - c.s) - road[i] - off[i]) }
        }
        // minimum bending energy between the banks: a few Newton steps on a five-band system, leaning on the limits where the line touches them
        let m = n - 2
        for _ in 0..<5 {
            var d0 = [Double](repeating: 0, count: n), d1 = d0, d2 = d0, y = d0
            for i in fixed..<m {
                let q = road[i - 2] - 4 * road[i - 1] + 6 * road[i] - 4 * road[i + 1] + road[i + 2]
                var diag = 6.0002, rhs = -q
                if off[i] > room[i] { diag += 1; rhs += 1 * room[i] } else if off[i] < -room[i] { diag += 1; rhs -= 1 * room[i] }
                if i - 2 < fixed { rhs -= off[i - 2] }; if i - 1 < fixed { rhs += 4 * off[i - 1] }
                if i + 1 >= m { rhs += 4 * off[i + 1] }; if i + 2 >= m { rhs -= off[i + 2] }
                // LDL' factorisation as the rows come in
                let l2 = i - 2 >= fixed ? 1 / d0[i - 2] : 0
                let l1 = i - 1 >= fixed ? (-4 - (i - 2 >= fixed ? l2 * d1[i - 2] * d0[i - 2] : 0)) / d0[i - 1] : 0
                d0[i] = diag - (i - 1 >= fixed ? l1 * l1 * d0[i - 1] : 0) - (i - 2 >= fixed ? l2 * l2 * d0[i - 2] : 0)
                if i - 1 >= fixed { d1[i - 1] = l1 }; if i - 2 >= fixed { d2[i - 2] = l2 }
                y[i] = rhs - (i - 1 >= fixed ? l1 * y[i - 1] : 0) - (i - 2 >= fixed ? l2 * y[i - 2] : 0)
            }
            for i in stride(from: m - 1, through: fixed, by: -1) {
                off[i] = y[i] / d0[i] - (i + 1 < m ? d1[i] * off[i + 1] : 0) - (i + 2 < m ? d2[i] * off[i + 2] : 0)
            }
        }
        for i in 1..<(n - 1) {
            let a = road[i - 1] + off[i - 1], b = road[i] + off[i], d = road[i + 1] + off[i + 1], p = (d - a) / (2 * h)
            bend[i] = (a - 2 * b + d) / (h * h) / pow(1 + p * p, 1.5)
        }
        bend[0] = bend[1]; bend[n - 1] = 0
        pace[n - 1] = 25
        for i in stride(from: n - 2, through: 0, by: -1) {
            let k = max(abs(bend[i]), 0.5 * (abs(bend[max(0, i - 1)]) + abs(bend[i + 1])))
            pace[i] = min(top, sqrt(grip / max(1e-4, k)), sqrt(pace[i + 1] * pace[i + 1] + 2 * braking * h * 1.04))
        }
    }
    private mutating func fill(_ i: Int, _ r: RoadSystem) {
        let k = first + i, s = Double(k) * Self.step
        road[i] = r.roadX(max(0, s)) + min(0, s) * r.roadSlope(0)
        // nobody clips every apex the same way
        let block = Int(floor(Double(k) / 14)), t = Double(k) / 14 - Double(block)
        room[i] = AutoDriver.width * mixD(mixD(0.66, 1, Self.chance(block, 1)), mixD(0.66, 1, Self.chance(block + 1, 1)), smoothEdge(0, 1, t))
    }
    private func at(_ s: Double) -> (Int, Double) {
        let q = clampD(s / Self.step - Double(first), 1, Double(Self.count) - 2.001), i = Int(q)
        return (i, q - Double(i))
    }
    func bend(_ s: Double) -> Double { let (i, t) = at(s); return mixD(bend[i], bend[i + 1], t) }
    func pace(_ s: Double) -> Double { let (i, t) = at(s); return mixD(pace[i], pace[i + 1], t) }
    /// where the path is and which way it points
    func pose(_ s: Double) -> (x: Double, heading: Double) {
        let (i, t) = at(s)
        func x(_ j: Int) -> Double { road[j] + off[j] }
        let p0 = (x(i + 1) - x(i - 1)) / 2, p1 = (x(i + 2) - x(i)) / 2, a = x(i), b = x(i + 1), t2 = t * t, t3 = t2 * t
        return ((2 * t3 - 3 * t2 + 1) * a + (t3 - 2 * t2 + t) * p0 + (3 * t2 - 2 * t3) * b + (t3 - t2) * p1, atan(mixD(p0, p1, t) / Self.step))
    }
}

/// Drives the car for someone who only wants to watch, the way a winter rally driver would: late on the brakes, sideways through the bends,
/// always busy at the wheel. Reads the road ahead and works the same pedals, handbrake and wheel a player has.
/// Call `drive` once per simulation step. It never moves the car itself.
struct AutoDriver {
    /// careful mode, used to get back on the road: lateral and braking comfort in m/s², cruise in m/s
    static let corner = 2.75, easing = 1.15, cruise = 60 / 3.6
    /// attack mode: cornering and braking in m/s², top speed in m/s, how far from the middle the line may go in m
    static let grip = 5.6, braking = 3.0, top = 142 / 3.6, width = 0.8
    private enum Entry { case flick, hand, lift, power }
    private enum Phase { case road, reverse, away }

    private(set) var steer = 0.0, gas = 0.0, brake = 0.0
    /// extra head turn into the coming bend, in the camera's sign (right is negative)
    private(set) var glance = 0.0
    private(set) var recoveries = 0
    private var phase = Phase.road, clock = 0.0, stuck = 0.0, from = (s: 0.0, x: 0.0), attempts = 0, clearFrom = 0.0
    private var limit = 0.0, aim = 0.0, scan = 0, ahead = 0.0
    private var line = RacingLine(), attacking = false
    /// the slide being asked for (right positive, like the car's own beta), and how this bend is being taken
    private(set) var angle = 0.0
    private var loose = 0.0, held = 9.0, dab = -9.0
    private var side = 0.0, entry = Entry.lift, big = 0.0, since = 9.0, pulled = 0.0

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
        if scan == 0 && !attacking { limit = pace(c, r); ahead = Self.bend(r, c.s + max(8, 1.1 * v)) }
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

        // flat out while the car is on the road and pointing roughly along it, careful otherwise
        let lostIt = abs(off) > 3.9 || abs(course) > 1.25 || c.gear < 0
        if attacking ? (lostIt || v < 4.5) : (phase == .road && !lostIt && v > 6 && abs(off) < 3.4 && abs(course) < 0.7) {
            attacking.toggle(); side = 0; loose = 0; angle = c.beta; line = RacingLine(); scan = 0
            if !attacking { limit = pace(c, r) }
        }
        if attacking { return attack(c, r, h) }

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

    // MARK: attack

    /// smooth random hand movement, -1...1
    private static func noise(_ t: Double, _ salt: Int) -> Double {
        let i = Int(floor(t)), f = t - floor(t)
        return 2 * mixD(RacingLine.chance(i, salt), RacingLine.chance(i + 1, salt), f * f * (3 - 2 * f)) - 1
    }

    /// Front wheel angle the car's steering settles at for a wheel position, mirroring CarState.step.
    private static func rack(_ c: CarState, _ raw: Double) -> Double {
        let b = abs(c.beta), v = c.speed, sgn = c.beta >= 0 ? 1.0 : -1.0, into = raw * sgn
        let catching = smoothEdge(0, 0.7, c.catchTime) * (1 - smoothEdge(0.04, 0.65, c.hand)) * smoothEdge(0.136, 0.48, b) * smoothEdge(3, 10, v)
        let severe = smoothEdge(0.26, 0.55, b) * smoothEdge(1.4, 4.2, v) * (1 - smoothEdge(0.04, 0.64, c.hand))
        let recovery = max(catching, severe * smoothEdge(0.035, 0.68, into)), fast = smoothEdge(15, 25, v) * smoothEdge(0.1, 0.3, b) * (1 - smoothEdge(0.12, 0.55, c.hand))
        let unwind = clampD(b - (0.21 + 0.06 * fast) * sgn * c.yawRate, 0.085, 0.555), held = c.catchHold
        let lock = mixD(mixD(0.066 + 0.497 / (1 + 0.012 * v * v), 0.555, recovery), unwind, held * smoothEdge(0, 0.6, into))
        let manual = lock * raw * (0.64 + 0.36 * raw * raw) + c.correct * (1 - max(held, recovery) * smoothEdge(0, 0.82, abs(raw)))
        let aligned = into > 0 ? max(severe, catching) * smoothEdge(0, 0.15, sgn * c.correct) : 0
        let eased = mixD(manual, mixD(c.correct, sgn * mixD(0.555, unwind, held), pow(abs(raw), 4.5)), aligned)
        let back = sgn * c.yawRate
        let drift = c.driftSide == 0 ? 0 : (1 - smoothEdge(0.16, 0.54, c.driftPress)) * (1 - smoothEdge(0.405, 0.73, b)) * smoothEdge(0.052, 0.15, b)
            * smoothEdge(0, 0.7, c.catchTime) * (1 - smoothEdge(0.16, 0.82, c.hand)) * smoothEdge(3.5, 8, v)
        let trim = mixD(c.correct, sgn * min(0.52, 0.92 * b + 0.015), smoothEdge(0, 1, into)), rackTarget = mixD(eased, trim, smoothEdge(0.02, 0.52, into) * drift)
        let settling = max(c.driftSide != 0 ? 1 : smoothEdge(0, 0.65, c.driftReturn), 0.48 * fast) * smoothEdge(0.06, 0.57, back) * smoothEdge(0.04, 0.74, into) * (1 - smoothEdge(0.27, 0.59, b))
        let out = mixD(rackTarget, sgn * max(0.028, b - (0.14 + 0.07 * fast) * back), (0.81 + 0.1 * fast) * settling)
        return clampD(out * (1 - 0.13 * fast * smoothEdge(0.36, 0.92, into) * (1 - smoothEdge(0.62, 1.05, b))), -0.555, 0.555)
    }

    /// Sideways on purpose: the steering holds the slide angle, the throttle decides how hard the tail pushes the car round the bend.
    private mutating func attack(_ c: CarState, _ r: RoadSystem, _ h: Double) -> CarInput {
        let v = max(4, c.speed), mass = CarState.driveMass, L = CarState.driveWB
        if scan == 1 || !line.ready { line.plan(c, r, grip: Self.grip, braking: Self.braking, top: Self.top) }
        since += h

        // a new bend: decide how to throw the car into it
        let next = line.bend(c.s + 1.1 * v), load = abs(next) * v * v, way = next >= 0 ? 1.0 : -1.0
        if load > 1.7 && way != side {
            let pick = RacingLine.chance(Int(c.s / 3), 5), size = RacingLine.chance(Int(c.s / 3), 6)
            side = way; since = 0; pulled = 0; big = mixD(0.3, 0.48, size)
            entry = pick < (v < 24 ? 0.65 : 0.4) ? .hand : pick > 0.82 && abs(c.beta) < 0.1 ? .flick : pick < 0.68 ? .lift : .power
        }

        // path: how hard the car has to turn right now
        let p = line.pose(c.s), miss = (c.x - p.x) * cos(p.heading), drift = Self.wrap(c.body + c.beta - p.heading)
        let want = line.bend(c.s + 0.12 * v) * v * v
        let turn = clampD(want - 1.5 * clampD(miss, -1.5, 1.5) - 2.6 * v * sin(clampD(drift, -0.5, 0.5)), -5.4, 5.4)

        // slide angle: what the tail needs for grip, or a proper drift when the bend is worth it
        let need = abs(turn) / 5.5, calm = L * 0.511 * turn / (v * v) - (turn >= 0 ? 1 : -1) * atanh(min(0.93, need)) / 15.5
        let soon = line.bend(c.s + 0.35 * v) * v * v, into = soon >= 0 ? 1.0 : -1.0, coming = abs(soon)
        // Sideways tyres always pull about 5.4 m/s² into the bend, also while the slide is being gathered up again. So count the turning still
        // to be done over the next moment against what letting go now would already deliver, and let go in time.
        let left = into * (v * Self.wrap(line.pose(c.s + 0.8 * v).heading - c.body - c.beta) - 0.8 * miss)
        let gather = 5 * (0.2 + abs(c.beta) / mixD(1.3, 0.8, smoothEdge(25, 34, v)))
        held += h
        if loose == 0 {
            if coming > 2.4 && left > 2 && v > 11 && held > 0.25 { loose = into; held = 0 }
        } else if into != loose || coming < 1.2 || left < gather || v < 9 { loose = 0; held = 0 }
        var goal = calm
        if loose != 0 {
            // how far sideways: less when flat out or when the bend asks for everything the tyres have, and never quite the same
            var size = big * (1 - 0.25 * smoothEdge(25, 36, v))
            size *= mixD(0.7, 1, smoothEdge(2, 4.5, coming)) * (1 - 0.5 * smoothEdge(4.6, 7, abs(want)))
            size *= 1 + 0.16 * Self.noise(c.t * 0.9, 11)
            goal = -loose * max(0.2, size)
        } else if entry == .flick && since < 0.38 && coming < 2 { goal = side * 0.1 }
        let before = angle
        angle = Self.slew(angle, goal, up: 2, down: 2, h)

        // wheel: yaw the car towards that angle, through the front tyres
        // (gripping, the bend itself sets the pace of the turn; sliding, only what the tyres really deliver counts)
        let sliding = smoothEdge(0.08, 0.25, abs(c.beta))
        let ay = c.ax * cos(c.beta) - c.az * sin(c.beta), rate = mixD(turn, ay, 0.8 * sliding) / v + 3.5 * clampD(c.beta - angle, -0.35, 0.35) - 0.7 * (angle - before) / h
        let rear = c.wheels[2].fy + c.wheels[3].fy, load0 = (c.wheels[0].fz + c.wheels[1].fz) * 0.585
        let moment = 2480 * 7.5 * (clampD(rate, -1.5, 1.5) - c.yawRate) + CarState.rearDist * rear + c.yawRate * (470 + 1700 * satD(abs(c.beta) * 2.5))
        let push = clampD(moment / CarState.frontDist / max(1000, load0), -0.95, 0.95)
        // hands: never still, sawing for grip and stabbing at the wheel in a slide
        let fidget = 0.6 * Self.noise(c.t * 3.1, 21) + 0.4 * Self.noise(c.t * 6.7, 22), stab = pow(max(0, Self.noise(c.t * 2.3, 23)), 3) * (Self.noise(c.t * 1.1, 24) > 0 ? 1.0 : -1.0)
        let hands = mixD(0.019, 0.072, sliding) * fidget + mixD(0.018, 0.105, sliding) * stab
        let ask = atan2(c.v + c.yawRate * CarState.frontDist, max(3.7, c.u)) + atanh(push) / 14 + hands
        var lo = -1.0, hi = 1.0
        for _ in 0..<11 { let m = 0.5 * (lo + hi); if Self.rack(c, m) < ask { lo = m } else { hi = m } }
        aim = 0.5 * (lo + hi)
        steer = Self.slew(steer, aim, up: 9, down: 9, h)

        // pedals
        let wide = smoothEdge(0.8, 2, -miss * side), target = min(line.pace(c.s + 0.1 * v), line.pace(c.s + 0.4 * v) + 2) * (1 - 0.12 * wide)
        let ratio = CarState.gearRatios[max(1, c.gear)], engine = min(5500, 228 * ratio * 2.8), drag = 2 * min(295, 14 * v)
        let slowing = min(0, (pow(line.pace(c.s + 0.9 * v), 2) - pow(line.pace(c.s + 0.1 * v), 2)) / (1.6 * v))
        let accel = clampD(1.3 * (target - v) + 0.8 * slowing * smoothEdge(3, 0, target - v), -4.6, 3.5)
        let force = mass * accel + 210 + 0.448 * v * v + mass * 9.81 * sin(c.roadPitch) + mass * 0.9 * abs(ay * sin(c.beta))
        let tail = (c.wheels[2].fz + c.wheels[3].fz) * 0.6, used = min(0.97, mass * abs(turn) * 0.489 / tail / 0.93)
        let over = max(0, abs(c.beta) - max(abs(angle), 0.1))
        var spare = tail * 0.92 * sqrt(1 - used * used) * (1 - smoothEdge(0.08, 0.3, over))
        // feathering the slide instead of holding the pedal
        spare *= 1 + sliding * (0.16 * Self.noise(c.t * 2.4, 31) + 0.1 * Self.noise(c.t * 5.3, 32))
        // sideways, the pedal is for the tail: enough wheelspin that the car follows the bend instead of tucking into it
        let carried = max(min(force, spare), mixD(min(force, spare), spare, sliding * smoothEdge(5, 1.5, v - target)))
        var foot = clampD((carried + drag) / (engine + drag), 0, 1), stop = force < -drag && carried < 0 ? clampD(-(force + drag) / (mass * 7.7), 0, 0.62) : 0, pull = 0.0
        let short = max(0, -side * angle) - max(0, -side * c.beta)   // slide still missing
        if loose != 0 && held < 0.9 && short > 0.08 && stop < 0.05 {
            // breaking the tail loose: on the handbrake, off the pedal and back on it, or simply with too much power
            switch entry {
            case .hand where pulled < 0.35 && held > 0.08: pull = 1; pulled += h; foot = 0
            case .lift: foot = held < 0.16 ? 0 : 1
            case .power, .flick: foot = 1
            default: break
            }
        }
        // tucking in too early: a dab of handbrake keeps the tail out and lets the car run wide again
        dab = max(dab - h, -9)
        if loose != 0 && dab < -0.7 && left - gather < 0.6 && abs(c.beta) > 0.12 && abs(c.beta) < 0.42 && v > 14 { dab = 0.2 }
        if dab > 0 && loose != 0 { pull = 1; foot = 0 }
        if abs(c.beta) > 0.16 { stop *= 0.7 }
        gas = Self.slew(gas, foot, up: 5, down: 9, h)
        brake = Self.slew(brake, stop, up: 5, down: 6, h)
        if brake > 0.03 { gas = min(gas, 0.1) }

        // eyes on the exit: turn the head from the nose of the car towards where the road goes
        let look = line.pose(c.s + 1.15 * v), bearing = Self.wrap(atan2(look.x - c.x, 1.15 * v) - c.body)
        glance = respondD(glance, clampD(-0.6 * bearing + 0.25 * c.beta, -0.26, 0.26) * smoothEdge(5, 14, v), 3.2, h)
        return CarInput(throttle: gas, brake: brake, steer: steer, handbrake: pull, assist: true)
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
