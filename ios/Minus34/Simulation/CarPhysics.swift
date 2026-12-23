import Foundation

struct CarInput {
    var throttle: Double = 0
    var brake: Double = 0
    var steer: Double = 0       // -1 left, +1 right
    var handbrake: Double = 0
    var digital: Bool = false
    var assist: Bool = true
}

struct WheelState {
    var side: Double
    var z: Double
    var b: Double
    var rolling: Double = 0
    var slip: Double = 0
    var lat: Double = 0
    var fz: Double = 0
    var deep: Double = 0
    var fx: Double = 0
    var fy: Double = 0
    var rise: Double = 0
}

struct SnowPulseState {
    var side: Double
    var seed: UInt32
    var age: Double = 10
    var width: Double = 0.28
    var strength: Double = 0
    var cool: Double = 0
    var loaded: Bool = false
    var shoulder: Bool = false
    var previous: Double = 0
}

struct ImpactAudioEvent {
    var t: Double
    var kind: String    // "tree", "pole", "marker"
    var pan: Double
    var level: Double
    var fatal: Bool
    var priority: Int
}

struct ContactHit {
    var closing: Double
    var side: Double
    var arm: Double
    var strength: Double
}

struct GripPose {
    var pitch: Double
    var release: Double
}

final class CarState {
    // Physical constants ported directly from minus-34.html
    static let driveMass: Double = 1445.0
    static let frontDist: Double = 1.35
    static let rearDist: Double = 1.411
    static let driveWB: Double = 1.35 + 1.411
    static let gearRatios: [Double] = [0.0, 11.45, 7.36, 5.09, 3.98, 3.1]
    static let topSpeedKmh: Double = 150.0
    static let upshiftRpm: [Double] = [0.0, 5300.0, 5300.0, 5300.0, 4750.0]

    var s: Double = 0
    var x: Double = -6
    var body: Double = 0
    var u: Double = 0
    var v: Double = 0
    var t: Double = 0
    var speed: Double = 0
    var yawRate: Double = 0
    var yawAcc: Double = 0
    var ax: Double = 0
    var az: Double = 0
    var delta: Double = 0
    var angle: Double = 0
    var handRate: Double = 0
    var turnHold: Double = 0
    var gripMotion: Double = 0
    var leftGrip: Double = 0.025
    var hbPhase: Double = 0
    var hbReach: Double = 0
    var hbLift: Double = 0
    var hbTap: Double = 0
    var gas: Double = 0
    var brake: Double = 0
    var hand: Double = 0
    var beta: Double = 0
    var sprayL: Double = 0
    var sprayR: Double = 0
    var plumes: [SnowPulseState] = [
        SnowPulseState(side: -1, seed: 642171),
        SnowPulseState(side: 1, seed: 235173)
    ]
    var rpm: Double = 870
    var gear: Int = 1
    var fromGear: Int = 1
    var nextGear: Int = 1
    var shift: Double = -1
    var wait: Double = 0
    var ht: Double = 0
    var bounce: Double = 0
    var bodyPitch: Double = 0
    var bodyRoll: Double = 0
    var pitchRate: Double = 0
    var rollRate: Double = 0
    var roadY: Double = 0
    var roadPitch: Double = 0
    var roadRoll: Double = 0
    var lean: Double = 0
    var headX: Double = 0
    var headZ: Double = 0
    var polePower: Double = 0
    var poleSide: Double = 0
    var poleAge: Double = 0
    weak var roadside: Roadside?
    var recoveryUnlocked: Bool = false
    var recoverableHit: Bool = false
    var impactDistance: Double = 0
    var wakeAge: Double = 2
    var crashing: Bool = false
    var crashed: Bool = false
    var crashAge: Double = 0
    var crashSide: Double = 0
    var crashDrag: Double = 0
    var bankRise: Double = 0
    var treeNote: Double = 0
    var crashSpeed: Double = 0
    var headLean: Double = 0
    var leanSpeed: Double = 0
    var contactLoad: Double = 0
    var edgeLoad: Double = 0
    var catchTime: Double = 0
    var catchHold: Double = 0
    var leftHold: Double = 0
    var liftTime: Double = 0
    var exitTime: Double = 0
    var exitSide: Double = 0
    var exitDrive: Double = 0
    var exitGrip: Double = 0
    var exitIntent: Double = 0
    var seatBack: Double = 0
    var seatRate: Double = 0
    var pullArmed: Bool = true
    var pullTime: Double = 0
    var pull: Double = 0
    var driftSide: Double = 0
    var driftPress: Double = 0
    var driftReturn: Double = 0
    var strikeSide: Double = 0
    var strikeUp: Double = 0
    var strikeRoll: Double = 0
    var strikePitch: Double = 0
    var hitHeading: Double = 0
    var sideRate: Double = 0
    var upRate: Double = 0
    var tiltRate: Double = 0
    var nodRate: Double = 0
    var turnRate: Double = 0
    var look: Double = 0
    var roll: Double = 0
    var rough: Double = 0
    var correct: Double = 0
    var frontSet: Double = 0
    var reverseHold: Double = 0
    var wallTime: Double = 0
    var impact: Double = 0
    var bank: Double = 0
    var slide: Double = 0
    var slideRange: Double = 0
    var maxSlide: Double = 0
    var bestAngle: Double = 0
    var distance: Double = 0
    var steerInput: Double = 0
    var lastTreeTouch: Double = -1
    var impactSounds: [ImpactAudioEvent] = []

    var wheels: [WheelState] = (0..<4).map { i in
        let side: Double = (i % 2 == 1) ? 1.0 : -1.0
        let z: Double = (i < 2) ? CarState.frontDist : -CarState.rearDist
        let b: Double = side * (i < 2 ? 0.735 : 0.7475)
        return WheelState(side: side, z: z, b: b)
    }

    init(road: RoadSystem, metres: Double = 0) {
        reset(road: road, metres: metres)
    }

    func reset(road: RoadSystem, metres: Double = 0) {
        let station = road.roadStation(metres)
        s = station
        x = road.roadX(station)
        body = atan(road.roadSlope(station))
        u = 0; v = 0; t = 0; speed = 0; yawRate = 0; yawAcc = 0
        ax = 0; az = 0; delta = 0; angle = 0; handRate = 0; turnHold = 0
        gripMotion = 0; leftGrip = 0.025
        hbPhase = 0; hbReach = 0; hbLift = 0; hbTap = 0
        gas = 0; brake = 0; hand = 0; beta = 0; sprayL = 0; sprayR = 0
        plumes = [SnowPulseState(side: -1, seed: 642171), SnowPulseState(side: 1, seed: 235173)]
        rpm = 870; gear = 1; fromGear = 1; nextGear = 1; shift = -1; wait = 0
        ht = 0; bounce = 0; bodyPitch = 0; bodyRoll = 0; pitchRate = 0; rollRate = 0
        lean = 0; headX = 0; headZ = 0
        polePower = 0; poleSide = 0; poleAge = 0
        recoveryUnlocked = (metres >= 10000.0 && road.mode == .rally)
        recoverableHit = false; impactDistance = 0; wakeAge = 2
        crashing = false; crashed = false; crashAge = 0; crashSide = 0; crashDrag = 0
        bankRise = 0; treeNote = 0; crashSpeed = 0
        headLean = 0; leanSpeed = 0; contactLoad = 0; edgeLoad = 0
        catchTime = 0; catchHold = 0; leftHold = 0; liftTime = 0
        exitTime = 0; exitSide = 0; exitDrive = 0; exitGrip = 0; exitIntent = 0
        seatBack = 0; seatRate = 0; pullArmed = true; pullTime = 0; pull = 0
        driftSide = 0; driftPress = 0; driftReturn = 0
        strikeSide = 0; strikeUp = 0; strikeRoll = 0; strikePitch = 0; hitHeading = 0
        sideRate = 0; upRate = 0; tiltRate = 0; nodRate = 0; turnRate = 0
        look = 0; roll = 0; rough = 0; correct = 0; frontSet = 0
        reverseHold = 0; wallTime = 0; impact = 0; bank = 0
        slide = 0; slideRange = 0; maxSlide = 0; bestAngle = 0
        distance = metres; steerInput = 0; lastTreeTouch = -1
        impactSounds.removeAll()
        for i in 0..<4 {
            wheels[i].rolling = 0; wheels[i].slip = 0; wheels[i].lat = 0
            wheels[i].fz = 0; wheels[i].deep = 0; wheels[i].fx = 0; wheels[i].fy = 0; wheels[i].rise = 0
        }
        updateRoadAttitude(road: road)
    }

    func updateRoadAttitude(road: RoadSystem) {
        let cb = cos(body)
        let sb = sin(body)
        var front = 0.0
        var rear = 0.0
        var right = 0.0
        for w in wheels {
            let y = road.roadAt(s + cb * w.z - sb * w.b, x: x + sb * w.z + cb * w.b)
            if w.z > 0 { front += y } else { rear += y }
            right += y * w.side
        }
        roadY = road.roadAt(s, x: x)
        roadPitch = atan2(front - rear, 2.0 * Self.driveWB)
        roadRoll = atan2(right, 2.0 * (0.735 + 0.7475))
    }

    private func shiftTo(_ next: Int) {
        shift = 0
        fromGear = gear
        nextGear = next
        wait = 1.08
    }

    static func upperGrip(_ p: Double) -> Double {
        return 0.025 + min(p, 1.25) + 0.442 * tanh(max(0.0, p - 1.25) / 0.442)
    }

    static func rimFromGrip(_ a: Double) -> Double {
        let p = abs(a)
        let sgn: Double = a >= 0 ? 1.0 : -1.0
        return sgn * (upperGrip(min(p, 3.55)) - 0.025 + max(0.0, p - 3.55))
    }

    static func gripPose(_ a: Double, side: Double, motion: Double) -> GripPose {
        let p = abs(a)
        let up = a * side >= 0
        var pitch: Double
        var release: Double = 0
        if p <= 3.55 {
            let stretch = max(0.0, p - 0.54)
            let pickup = smoothEdge(2.24, 3.55, p)
            if up {
                pitch = upperGrip(p)
            } else {
                pitch = 0.025 - min(0.54, p) - 0.39 * tanh(stretch * 2.7) + 1.745 * pickup
                release = 4.0 * pickup * (1.0 - pickup)
            }
        } else {
            let cycle = (p - 3.55).truncatingRemainder(dividingBy: 4.26)
            let pulling = cycle < 1.9
            let q = pulling ? cycle : (cycle - 1.9)
            let f = smoothEdge(0.0, pulling ? 1.9 : 2.36, q)
            if pulling {
                pitch = up ? (upperGrip(3.55) - 2.36 * f) : (0.84 - q)
            } else {
                pitch = up ? (upperGrip(3.55) - 2.36 + q) : (-1.06 + 1.9 * f)
            }
            if pulling == up {
                release = 4.0 * f * (1.0 - f)
            }
        }
        return GripPose(pitch: pitch, release: release * motion)
    }

    func registerImpact(kind: String, side: Double, speed: Double, fatal: Bool) {
        guard speed.isFinite, speed >= 0.32 else { return }
        let priority = fatal ? 4 : (kind == "tree" ? 3 : (kind == "pole" ? 2 : 1))
        if let last = impactSounds.last, t - last.t < 0.065 {
            if last.priority >= priority { return }
            impactSounds.removeLast()
        }
        impactSounds = impactSounds.filter { t - $0.t < 1.12 }
        let denom: Double = kind == "marker" ? 15.0 : (kind == "pole" ? 19.0 : 14.0)
        let force = min(1.0, speed / denom)
        let ev = ImpactAudioEvent(
            t: t,
            kind: kind,
            pan: clampD(side, -1.0, 1.0),
            level: sqrt(force),
            fatal: fatal,
            priority: priority
        )
        impactSounds.append(ev)
        if impactSounds.count > 4 {
            impactSounds.removeFirst(impactSounds.count - 4)
        }
    }

    private func advanceBody(road: RoadSystem, h: Double, rot: Double) -> ContactHit? {
        treeNote = max(0.0, treeNote - h)
        var hit: ContactHit? = nil
        let spd = hypot(u, v)
        body += rot
        let off = abs(x - road.roadX(s))
        let steps = off < 3.0 ? 1 : max(1, Int(ceil((h * spd + 2.55 * abs(rot)) / 0.1)))
        let dt = h / Double(steps)
        let cb = cos(body)
        let sb = sin(body)

        for _ in 0..<steps {
            s += dt * (u * cb - v * sb)
            x += dt * (u * sb + v * cb)
            if off < 3.0 { continue }
            guard let near = road.trunkBins[Int(floor(s / 8.0))] else { continue }
            for tree in near {
                let dx = tree.x - x
                let ds = tree.s - s
                if abs(dx) > 3.1 || abs(ds) > 3.1 { continue }
                let lx = dx * cb - ds * sb
                let lz = dx * sb + ds * cb
                let bx = clampD(lx, -0.705, 0.705)
                let bz = clampD(lz, -2.16, 2.13)
                let rx = lx - bx
                let rz = lz - bz
                let r = tree.radius + 0.17
                let d2 = rx * rx + rz * rz
                if d2 >= r * r || d2 < 1e-14 { continue }
                let d = sqrt(d2)
                let nx = rx / d
                let nz = rz / d
                let depth = r - d + 1e-5
                x -= (cb * nx + sb * nz) * depth
                s -= (cb * nz - sb * nx) * depth
                let arm = bz * nx - bx * nz
                let closing = v * nx + u * nz + arm * yawRate
                if closing <= 0 { continue }
                let incoming = hypot(u, v)
                let nose = (bz == 2.13 && nz > 0.6 && u > 0.55 * incoming && closing > 0.32 * incoming)
                let fatal = nose && incoming > 70.0 / 3.6
                let push = 1.018 * closing / (1.0 + Self.driveMass * arm * arm / 2480.0)
                v -= push * nx
                u -= push * nz
                yawRate = clampD(yawRate - push * arm * Self.driveMass / 2480.0, -2.35, 2.35)
                if closing > 0.4 { treeNote = 1.25 }
                if hit == nil || closing > hit!.closing {
                    hit = ContactHit(
                        closing: closing,
                        side: clampD(nx + 0.5 * bx * abs(nz), -1.0, 1.0),
                        arm: bz / 2.16,
                        strength: 1.88 * (1.0 - exp(-closing * 0.205))
                    )
                }
                if fatal && !crashing {
                    impactDistance = road.trackDistance(s)
                    recoveryUnlocked = recoveryUnlocked || (impactDistance >= 10000.0 && road.mode == .rally)
                    recoverableHit = recoveryUnlocked
                    crashing = true
                    crashSide = clampD(lx / 0.78, -1.0, 1.0)
                    crashAge = 0
                    crashSpeed = 3.6 * incoming
                    crashDrag = 20.0
                    u *= 0.1
                    v *= 0.1
                    yawRate *= 0.35
                    contactLoad *= 0.2
                    pitchRate -= 0.44
                }
            }
        }
        return hit
    }

    private func cornerExit(throttle: Double, steer: Double, raw: Double, h: Double) {
        let enabled = gear > 0 && u > 15.0 && !crashing && bank < 0.34 && brake < 0.08 && hand < 0.06
        if !enabled {
            liftTime = 0; exitTime = 0; exitSide = 0; exitDrive = 0; exitGrip = 0; exitIntent = 0
            return
        }
        if throttle < 0.13 {
            liftTime = min(0.6, liftTime + h)
            exitTime = 0
        } else if throttle > 0.28 {
            if liftTime >= 0.105 && abs(steer) > 0.46 && steer * delta > 0 && raw * steer > 0.12 {
                exitTime = 1.2
                exitSide = steer >= 0 ? 1.0 : -1.0
                exitIntent = 0
            }
            liftTime = 0
        }
        let side = exitSide
        if raw * side < -0.06 || yawRate * side < -0.12 || beta * side > 0.055 || abs(beta) > 0.29 {
            exitTime = 0
        }
        let pressing = smoothEdge(0.14, 0.8, throttle)
        let turn = smoothEdge(0.46, 0.87, steer * side)
        if exitTime > 0 { exitIntent = max(exitIntent, turn) }
        let spdFactor = smoothEdge(15.0, 21.0, u)
        let stable = 1.0 - smoothEdge(0.09, 0.24, abs(beta))
        let intent = 0.64 * exitIntent + 0.36 * turn
        let target = intent * pressing * spdFactor * smoothEdge(0.0, 0.59, exitTime) * stable
        exitDrive = respondD(exitDrive, target, target > exitDrive ? 24.0 : 17.0, h)
        exitTime = max(0.0, exitTime - h)
        let settling = smoothEdge(0.065, 0.19, abs(beta))
        exitGrip = respondD(exitGrip, exitDrive, exitDrive > exitGrip ? 40.0 : (5.0 - 2.0 * settling), h)
        if exitDrive < 1e-4 { exitDrive = 0 }
        if exitGrip < 1e-4 { exitGrip = 0 }
    }

    private func slidePickup(throttle: Double, braking: Double, handbrake: Double, h: Double) -> Double {
        let slip = abs(beta)
        if gear <= 0 || crashing || braking > 0.04 || handbrake > 0.08 {
            pullTime = 0; pull = 0
            pullArmed = throttle < 0.13 || (handbrake > 0.08 && pullArmed && gas < 0.72)
            return 0.0
        }
        if throttle < 0.13 {
            pullTime = 0
            if gas < 0.47 { pullArmed = true }
        } else if pullArmed && throttle > 0.26 {
            pullArmed = false
            if slip > 0.16 && speed > 3.0 && u > 0 { pullTime = 1.15 }
        }
        let envelope = smoothEdge(0.0, 0.37, pullTime)
        let target = envelope * smoothEdge(0.12, 0.85, throttle) * smoothEdge(0.04, 0.55, gas)
        pull = respondD(pull, target, target > pull ? 30.0 : 22.0, h)
        pullTime = max(0.0, pullTime - h)
        if pull < 1e-4 { pull = 0 }
        let forward = smoothEdge(0.01, 0.32, u / max(1.0, speed))
        return pull * forward * smoothEdge(0.165, 0.52, slip) * smoothEdge(3.0, 8.0, speed) * (1.0 - smoothEdge(0.04, 0.57, hand)) * (1.0 - smoothEdge(0.02, 0.35, brake))
    }

    private func driftControl(input: CarInput, raw: Double, h: Double) -> Double {
        let slip = abs(beta)
        if gear < 0 || speed < 3.5 || crashing || brake > 0.28 {
            driftSide = 0; driftPress = 0; driftReturn = 0
            return 0.0
        }
        if input.handbrake > 0.08 && hand > 0.4 && abs(yawRate) > 0.12 {
            driftSide = slip > 0.055 ? (beta >= 0 ? 1.0 : -1.0) : (yawRate >= 0 ? -1.0 : 1.0)
            driftPress = 0; driftReturn = 0
        }
        driftReturn = max(0.0, driftReturn - h)
        if driftSide == 0 { return 0.0 }
        let correction = driftSide * raw
        if input.handbrake > 0.08 {
            driftPress = 0
        } else {
            let rate = correction > 0.38 ? smoothEdge(0.38, 0.93, correction) : -2.8
            driftPress = clampD(driftPress + h * rate, 0.0, 0.55)
        }
        if hand < 0.14 && (beta * driftSide < 0.052 || driftPress >= 0.54 || catchTime <= 0) {
            driftReturn = 1.1
            driftSide = 0; driftPress = 0
            return 0.0
        }
        return (1.0 - smoothEdge(0.16, 0.54, driftPress))
            * (1.0 - smoothEdge(0.405, 0.73, slip))
            * smoothEdge(0.052, 0.15, slip)
            * smoothEdge(0.0, 0.7, catchTime)
            * (1.0 - smoothEdge(0.16, 0.82, hand))
            * smoothEdge(3.5, 8.0, speed)
    }

    private func emitSnow(index idx: Int, crossSpeed: Double, depth: Double, h: Double) -> Double {
        let p = plumes[idx]
        let sweep = p.side * crossSpeed
        let movement = smoothEdge(1.7, 9.3, speed)
        let sideLoad = smoothEdge(0.65, 3.8, sweep) * movement
        let digging = smoothEdge(0.1, 0.94, depth) * movement
        let energy = max(sideLoad, digging)
        let shoulder = digging > 0.19
        let loaded = energy > 0.042
        let hit = shoulder && !p.shoulder
        plumes[idx].age += h
        plumes[idx].cool -= h
        if loaded && (plumes[idx].cool <= 0 || hit || (!p.loaded && plumes[idx].age > 0.38)) {
            func nextNoise() -> Double {
                plumes[idx].seed = plumes[idx].seed &* 1664525 &+ 1013904223
                return Double(plumes[idx].seed) / 4294967296.0
            }
            plumes[idx].age = 0
            plumes[idx].width = 0.31 + 0.2 * nextNoise() + 0.084 * digging
            plumes[idx].strength = (0.74 + 0.26 * nextNoise()) * (shoulder ? 0.94 : 0.85)
            plumes[idx].cool = plumes[idx].width + 0.23 + 0.68 * nextNoise()
        }
        plumes[idx].loaded = loaded
        plumes[idx].shoulder = shoulder
        let f = plumes[idx].age / max(0.01, plumes[idx].width)
        let env = smoothEdge(0.0, 0.17, f) * (1.0 - smoothEdge(0.4, 1.0, f))
        let active = env * plumes[idx].strength * sqrt(max(0.0, energy))
        plumes[idx].previous = respondD(plumes[idx].previous, active, active > plumes[idx].previous ? 26.0 : 13.0, h)
        return plumes[idx].previous < 15e-5 ? 0.0 : plumes[idx].previous
    }

    private func headDynamics(impactVal: Double, side: Double, arm: Double, closing: Double, h: Double) {
        let intensity = smoothEdge(1.7, 9.0, speed) * smoothEdge(0.12, 1.0, abs(v))
        let direction = atan2(v, max(abs(u), 3.7))
        let want = 0.085 * tanh(direction * 3.1) * intensity
        leanSpeed += h * (183.0 * (want - headLean) - 21.0 * leanSpeed)
        headLean += h * leanSpeed

        let rise = max(0.0, impactVal - contactLoad)
        let edgeL = max(wheels[0].deep, wheels[2].deep)
        let edgeR = max(wheels[1].deep, wheels[3].deep)
        let edge = max(edgeL, edgeR)
        let edgeSign: Double = edgeR > edgeL ? 1.0 : -1.0
        let brush = max(0.0, edge - edgeLoad) * smoothEdge(2.0, 13.0, speed)
        edgeLoad = max(edge, edgeLoad * exp(-h * 4.0))
        contactLoad = max(impactVal, contactLoad * exp(-h * 5.2))

        let shock = rise * (0.83 + 0.28 * min(1.8, closing / 4.5))
        let push = shock * side + brush * 0.33 * edgeSign
        let lift = shock + 0.36 * brush
        let rumble = impactVal * min(1.0, speed / 8.0) * sin(2.07 * s + 3.1 * arm)

        sideRate += 0.76 * push
        upRate += 0.94 * lift
        tiltRate -= 1.38 * push
        nodRate -= 1.45 * lift
        turnRate += 0.91 * shock * arm * side

        sideRate += h * (-860.0 * strikeSide - 19.0 * sideRate)
        upRate += h * (7.5 * rumble - 1590.0 * strikeUp - 20.0 * upRate)
        tiltRate += h * (-710.0 * strikeRoll - 16.0 * tiltRate)
        nodRate += h * (6.9 * rumble - 1320.0 * strikePitch - 20.0 * nodRate)
        turnRate += h * (-1080.0 * hitHeading - 19.0 * turnRate)

        strikeSide = clampD(strikeSide + h * sideRate, -0.03, 0.03)
        strikeUp = clampD(strikeUp + h * upRate, -0.031, 0.031)
        strikeRoll = clampD(strikeRoll + h * tiltRate, -0.064, 0.064)
        strikePitch = clampD(strikePitch + h * nodRate, -0.058, 0.058)
        hitHeading = clampD(hitHeading + h * turnRate, -0.04, 0.04)
    }

    private func settleImpact(h: Double) {
        t += h
        crashAge += h
        let decay = exp(-h * 12.0)
        ax *= decay; az *= decay; yawAcc *= decay; impact *= decay
        seatBack *= decay; headX *= decay; headZ *= decay; look *= decay
        rollRate += h * (-105.0 * bodyRoll - 16.0 * rollRate)
        pitchRate += h * (-145.0 * bodyPitch - 17.0 * pitchRate)
        bodyRoll += h * rollRate
        bodyPitch += h * pitchRate
        sprayL *= decay; sprayR *= decay
        rpm = respondD(rpm, 870.0 + 14.0 * sin(t * 11.0), 7.0, h)
        headDynamics(impactVal: 0, side: 0, arm: 0, closing: 0, h: h)
    }

    func returnToRoad(road: RoadSystem) {
        let savedT = t
        let savedBestAngle = bestAngle
        let savedMaxSlide = maxSlide
        let targetDist = max(0.0, (impactDistance > 0 ? impactDistance : distance) - 4.0)
        reset(road: road, metres: targetDist)
        let rolling = 5.0
        for i in 0..<4 { wheels[i].rolling = rolling }
        t = savedT
        bestAngle = savedBestAngle
        maxSlide = savedMaxSlide
        recoveryUnlocked = true
        wakeAge = 0
        speed = rolling
        u = rolling
        rpm = rolling * 30.15 * Self.gearRatios[1]
    }

    // MARK: - Main Physics Step (faithful port of stepCar)

    func step(road: RoadSystem, input rawInput: CarInput, h: Double) {
        if crashed {
            settleImpact(h: h)
            roadside?.poles.step(self, h, x, s, body, u, v)
            if recoverableHit && crashAge >= 4.0 - 1e-8 {
                returnToRoad(road: road)
            }
            return
        }

        var input = rawInput
        if wakeAge < 2.0 {
            wakeAge = min(2.0, wakeAge + h)
            if wakeAge < 0.62 {
                input = CarInput(throttle: 0, brake: 0, steer: 0, handbrake: 0, digital: false, assist: input.assist)
            }
        }

        let mass = Self.driveMass
        let spd = speed
        if crashing {
            input = CarInput(throttle: 0, brake: 0.32, steer: steerInput, handbrake: 0, digital: false, assist: true)
        }

        t += h
        wait = max(0.0, wait - h)

        var throttle = satD(input.throttle)
        var braking = satD(input.brake)
        if gear < 0 {
            if throttle > 0.1 && u > -0.48 {
                gear = 1; shift = -1; wait = 0.45; reverseHold = 0
            } else {
                swap(&throttle, &braking)
            }
        } else {
            if braking > 0.55 && spd < 0.45 && throttle < 0.05 {
                reverseHold += h
            } else {
                reverseHold = 0
            }
            if reverseHold > 0.42 {
                gear = -1; shift = -1; wait = 0.45; reverseHold = 0
                throttle = braking; braking = 0
            }
        }

        if shift >= 0 {
            shift += h / 0.59
            if shift >= 0.5 { gear = nextGear }
            if shift >= 1.0 { shift = -1 }
        } else if gear > 0 && wait <= 0 {
            if gear < 5 && spd * 30.15 * Self.gearRatios[gear] > Self.upshiftRpm[gear] {
                shiftTo(gear + 1)
            } else if gear > 1 && spd * 30.15 * Self.gearRatios[gear - 1] < 3560.0 {
                shiftTo(gear - 1)
            }
        }

        let reverse = gear < 0
        gas = respondD(gas, throttle, throttle > gas ? 7.0 : 13.0, h)
        brake = respondD(brake, braking, 16.0, h)
        hand = respondD(hand, satD(input.handbrake), input.handbrake > 0 ? 20.0 : 11.0, h)

        let fast = smoothEdge(18.9, 25.0, u)
        let coasting = fast * (1.0 - smoothEdge(0.04, 0.55, gas)) * (1.0 - brake) * (1.0 - hand)
        frontSet = respondD(frontSet, coasting, coasting > frontSet ? 10.0 : 2.08, h)
        let setVal = fast * frontSet * (1.0 - smoothEdge(0.085, 0.2, abs(beta))) * (1.0 - hand)
        let offGas = frontSet * coasting * (1.0 - smoothEdge(0.105, 0.235, abs(beta)))
        let pickup = setVal * gas * smoothEdge(0.014, 0.073, abs(delta))

        let raw = clampD(input.steer, -1.0, 1.0)
        catchTime = hand > 0.12 ? 2.85 : max(0.0, catchTime - h)
        let drift = driftControl(input: input, raw: raw, h: h)
        let handRecovery = smoothEdge(0.0, 0.7, catchTime) * (1.0 - smoothEdge(0.04, 0.65, hand)) * smoothEdge(0.136, 0.48, abs(beta)) * smoothEdge(3.0, 10.0, spd) * (reverse ? 0.0 : 1.0)
        let slideSide: Double = beta > 0 ? 1.0 : (beta < 0 ? -1.0 : 0.0)
        let severe = (reverse || crashing) ? 0.0 : smoothEdge(0.26, 0.55, abs(beta)) * smoothEdge(1.4, 4.2, spd) * (1.0 - smoothEdge(0.04, 0.64, hand)) * smoothEdge(-0.48, 0.02, u / max(spd, 1.0))
        let manualCatch = severe * smoothEdge(0.035, 0.68, max(slideSide * raw, slideSide * steerInput))
        let recovery = max(handRecovery, manualCatch)
        let slideSpeed = (!input.assist || reverse || crashing) ? 0.0 : smoothEdge(15.0, 25.0, spd) * smoothEdge(0.1, 0.3, abs(beta)) * (1.0 - smoothEdge(0.12, 0.55, hand))
        let easeIn = slideSpeed * smoothEdge(0.0, 0.55, raw * slideSide) * (1.0 - 0.22 * drift)
        let sustainedCatch = smoothEdge(0.38, 0.87, slideSide * steerInput)
        let digitalRate = raw == 0 ? (10.0 + 3.8 * recovery + 5.3 * manualCatch) : ((raw * steerInput < 0 ? 14.0 : 5.2) + recovery * 3.55 + manualCatch * (2.35 + 5.9 * sustainedCatch))
        steerInput = respondD(steerInput, raw, (input.digital ? digitalRate : (18.0 + 4.0 * manualCatch)) * (1.0 - 0.18 * easeIn), h)

        let low = smoothEdge(0.5, 7.0, spd)
        let maxLock = 0.066 + 0.497 / (1.0 + 0.012 * spd * spd)
        let slipHelp = (!input.assist || reverse) ? 0.0 : low
        let desiredAssist = slipHelp * clampD(0.66 * beta - 0.096 * yawRate, -0.36, 0.36) * smoothEdge(0.028, 0.22, abs(beta) + abs(yawRate) * 0.09)
        correct = respondD(correct, desiredAssist * (1.0 - drift * (0.2 - 0.155 * gas)), 10.0, h)
        let steer = steerInput

        let catchInput = steer * slideSide
        let caught = recovery * max(slipHelp, !input.assist ? 0.0 : manualCatch) * smoothEdge(0.12, 0.76, catchInput) * (1.0 - 0.85 * drift)
        let gripRise = raw * slideSide > 0 ? min(caught, catchHold + 7.75 * h) : 0.0
        catchHold = max(gripRise, max(0.0, catchHold - h * mixD(1.42, 0.82, smoothEdge(0.24, 0.86, catchHold)))) * ((reverse || !input.assist || input.handbrake > 0.08) ? 0.0 : 1.0)

        let unwind = clampD(abs(beta) - (0.21 + 0.06 * slideSpeed) * slideSide * yawRate, 0.085, 0.555)
        let driverLock = mixD(mixD(maxLock, 0.555, recovery), unwind, catchHold * smoothEdge(0.0, 0.6, catchInput))
        let blendedAssist = correct * (1.0 - max(catchHold, recovery) * smoothEdge(0.0, 0.82, abs(steer)))
        let manual = driverLock * steer * (0.64 + 0.36 * steer * steer) + blendedAssist
        let aligned = catchInput > 0 ? max(severe, handRecovery) * smoothEdge(0.0, 0.15, slideSide * correct) : 0.0
        let progressive = mixD(correct, slideSide * mixD(0.555, unwind, catchHold), pow(abs(steer), 4.5))
        let adjusting = smoothEdge(0.02, 0.52, catchInput) * drift
        let trimAngle = slideSide * min(0.52, 0.92 * abs(beta) + 0.015)
        let fine = mixD(correct, trimAngle, smoothEdge(0.0, 1.0, catchInput))
        let turnBack = slideSide * yawRate
        let settling = max(driftSide != 0 ? 1.0 : smoothEdge(0.0, 0.65, driftReturn), 0.48 * slideSpeed) * slipHelp * smoothEdge(0.06, 0.57, turnBack) * smoothEdge(0.04, 0.74, catchInput) * (1.0 - smoothEdge(0.27, 0.59, abs(beta)))
        let trimEnd = slideSide * max(0.028, abs(beta) - (0.14 + 0.07 * slideSpeed) * turnBack)
        let rackTarget = mixD(mixD(manual, progressive, aligned), fine, adjusting)
        let eased = mixD(rackTarget, trimEnd, (0.81 + 0.1 * slideSpeed) * settling)
        let reserve = slideSpeed * smoothEdge(0.36, 0.92, catchInput) * (1.0 - smoothEdge(0.62, 1.05, abs(beta))) * (1.0 - 0.36 * drift)
        let request = clampD(eased * (1.0 - 0.13 * reserve), -0.555, 0.555)
        let rackSpeed = 1.72 + 1.08 * recovery + manualCatch * (0.42 + 0.76 * sustainedCatch)
        delta += clampD(request - delta, -h * rackSpeed, h * rackSpeed)

        let yawNeed = clampD(2.6 * abs(beta) - slideSide * yawRate, -0.65, 1.0)
        let growing = smoothEdge(0.0, 0.85, -slideSide * yawRate)
        let driftReserve = driftSide != 0 ? 0.29 * smoothEdge(0.26, 0.56, abs(beta)) * smoothEdge(0.025, 0.49, -slideSide * yawRate) * (1.0 - smoothEdge(0.12, 0.75, hand)) : 0.0
        let driftExit: Double
        if driftSide != 0 {
            driftExit = max(
                smoothEdge(0.29, 0.54, driftPress),
                1.0 - smoothEdge(0.052, 0.15, abs(beta)),
                1.0 - smoothEdge(0.0, 0.46, catchTime)
            ) * (1.0 - smoothEdge(0.14, 0.66, hand))
        } else {
            driftExit = smoothEdge(0.0, 0.75, driftReturn)
        }
        let liftBite = 1.0 + 0.44 * manualCatch * growing * (1.0 - 0.65 * gas)
        let recoveryLoad = (catchInput > 0 ? recovery * catchInput * yawNeed * liftBite : 0.48 * handRecovery * catchInput) * (1.0 - 0.79 * drift)

        cornerExit(throttle: throttle, steer: steer, raw: raw, h: h)
        let pullVal = slidePickup(throttle: throttle, braking: braking, handbrake: input.handbrake, h: h)

        // Steering wheel angle dynamics
        let cruise = -2.24 * tanh(15.7 * delta / 2.24)
        let sustained = abs(raw) > 0.58 && raw * steerInput > 0
        turnHold = sustained ? min(1.05, turnHold + h) : max(0.0, turnHold - 3.0 * h)
        let parking = (1.0 - smoothEdge(4.17, 6.11, spd)) * smoothEdge(0.34, 1.05, turnHold) * smoothEdge(0.1, 0.31, abs(delta))
        let targetAngle = mixD(cruise, -15.7 * delta, parking)
        let error2 = targetAngle - angle
        let winding = abs(targetAngle) > abs(angle) && targetAngle * angle >= 0
        let rateLimit = winding ? mixD(5.25, 3.24, parking) : 6.65
        let response = 16.5 - 4.0 * parking
        let travelLimit = min(rateLimit, sqrt(122.0 * abs(error2)))
        let desiredRate = clampD(0.99 * response * error2, -travelLimit, travelLimit)
        let slowing = (desiredRate - handRate) * handRate < 0
        let acceleration = clampD((desiredRate - handRate) * response * 1.94, slowing ? -89.0 : -47.0, slowing ? 89.0 : 47.0)
        handRate += h * acceleration
        let beforeAngle = angle
        angle += h * handRate
        if abs(error2) < 3e-5 && abs(handRate) < 1e-3 {
            angle = targetAngle
            handRate = 0
        }

        let rimStep = Self.rimFromGrip(angle) - Self.rimFromGrip(beforeAngle)
        gripMotion = respondD(gripMotion, smoothEdge(0.12, 2.4, abs(handRate)), 17.0, h)
        if input.handbrake > 0.08 { hbTap = max(hbTap, 0.279 - 0.125 * hbPhase) }
        hbTap = max(0.0, hbTap - h)
        let grabbing = hbTap > 0 || input.handbrake > 0.08
        let hbRate: Double = grabbing ? (hbPhase < 1.0 ? 6.85 : 9.6) : (hbPhase > 1.0 ? -10.6 : -5.85)
        hbPhase = clampD(hbPhase + h * hbRate, 0.0, 2.0)
        hbReach = smoothEdge(0.0, 1.0, hbPhase)
        hbLift = smoothEdge(1.0, 2.0, hbPhase)

        let hold = hbReach > 0 || shift >= 0
        if hold && leftHold < 1.0 {
            let base = Self.gripPose(beforeAngle, side: -1, motion: 0).pitch
            leftGrip = mixD(base, leftGrip, smoothEdge(0.0, 1.0, leftHold))
        }
        leftHold = hold ? 1.0 : max(0.0, leftHold - h / 0.16)
        if leftHold > 0 {
            leftGrip = clampD(leftGrip - rimStep, -1.67, 1.72)
        } else {
            leftGrip = Self.gripPose(angle, side: -1, motion: 0).pitch
        }

        // Engine torque & wheel forces
        let turn = delta
        let cb = cos(body)
        let sb = sin(body)
        let ratio = reverse ? 10.3 : Self.gearRatios[gear]
        let cut = shift < 0 ? 1.0 : (1.0 - 0.73 * bellD(shift, 0.49, 0.195))
        let rearSpin = 0.5 * (wheels[2].rolling + wheels[3].rolling)
        let targetRpm = max(860.0 + sin(t * 11.0) * 14.0, min(6750.0, abs(rearSpin) * 30.15 * ratio + max(0.0, 1.0 - spd / 6.0) * gas * 1660.0))
        rpm = respondD(rpm, targetRpm, 14.0, h)
        let torque = 195.0 + 43.0 * bellD(rpm, 3900.0, 1880.0) - 36.0 * smoothEdge(5450.0, 6500.0, rpm)
        let limiter = reverse ? (1.0 - smoothEdge(4.1, 7.0, spd)) : (1.0 - smoothEdge(Self.topSpeedKmh - 3.0, Self.topSpeedKmh + 3.0, spd * 3.6))
        let drive = (reverse ? -1.0 : 1.0) * min(5500.0, torque * ratio * 0.89 / 0.318) * gas * cut * limiter * (1.0 - 0.98 * hand) * (1.0 - 0.9 * brake) * (1.0 + max(0.5 * exitDrive, 0.38 * pullVal))
        let slideBrake = (reverse || crashing || brake < 1e-4 || input.handbrake > 0.08) ? 0.0 : brake * smoothEdge(36.0, 60.0, spd * 3.6) * smoothEdge(0.102, 0.28, abs(beta)) * (1.0 - smoothEdge(0.04, 0.55, hand)) * smoothEdge(-0.8, 0.0, u / max(spd, 1.0))

        var brakeSupport = 0.0
        var F = 0.0, L = 0.0, M = 0.0
        var roughSum = 0.0, bankMax = 0.0, compression = 0.0, weight = 0.0
        var impulse = 0.0, hitDirection = 0.0, hitArm = 0.0, closing = 0.0
        var riseSum = 0.0, riseRoll = 0.0, risePitch = 0.0, pack = 0.0

        for i in 0..<4 {
            let front = i < 2
            let wSide = wheels[i].side
            let b = wheels[i].b
            let z = wheels[i].z
            let wx = x + cb * b + sb * z
            let ws = s + cb * z - sb * b
            let off = wx - road.roadX(ws)
            let surf = road.roadSurface(ws, off: off)
            let beyond = abs(off) - surf.edge
            let loose = smoothEdge(-1.16, 0.19, beyond)
            let deep = smoothEdge(-0.17, 0.8, beyond)
            let rut = surf.rut
            let height = surf.height
            let ground = min(0.32, max(0.0, height - 0.014) * 0.61 * smoothEdge(-0.45, 0.14, beyond))
            wheels[i].rise = ground
            riseSum += ground * 0.25
            riseRoll += ground * 0.25 * wSide
            risePitch += ground * 0.25 * z
            pack += deep * 0.25
            wheels[i].deep = loose
            bankMax = max(bankMax, deep)

            let steerAngle = front ? atan2(tan(turn), 1.0 - b * tan(turn) / Self.driveWB) : 0.0
            let sn = sin(steerAngle)
            let cs = cos(steerAngle)
            let across = v + yawRate * z
            let forward = u - yawRate * b
            let long = forward * cs + across * sn
            let lat = across * cs - forward * sn

            let fz = max(
                420.0,
                mass * ((front ? Self.rearDist : Self.frontDist) * 9.81 + (front ? -1.0 : 1.0) * 0.52 * az) / Self.driveWB * 0.5
                    - wSide * mass * 0.52 * ax / (front ? 2.77 : 3.18)
            )
            let mu = (0.583 + 0.026 * rut + 0.019 * sin(ws * 0.131) + 9e-3 * sin(ws * 0.333 + off) - 0.157 * loose) * (front ? 1.0 : 1.034)
            let bite = pullVal * (1.0 - 0.85 * deep)
            let capBase = front
                ? (1.0 + 0.031 * setVal + 0.035 * offGas + 0.18 * exitGrip)
                : (1.0 + 0.034 * offGas + 0.31 * exitGrip + 0.32 * recoveryLoad + 0.18 * catchHold)
            let cap = fz * mu * capBase * (1.0 + (front ? 0.17 : 0.21) * bite)
            let longitudinal = front ? cap : cap * (1.0 + 0.22 * bite)
            let slipAngle = atan2(lat, max(3.7, abs(long)))
            let wHand = front ? 0.0 : hand
            let direction = tanh(long * 2.7)
            let brakeDemand = brake * (front ? 0.32 : 0.18) * mass * 7.7
            let engineDrag = front ? 0.0 : (1.0 - gas) * (min(295.0, abs(long) * 14.0) + 106.0 * coasting)
            let diff = front ? 0.0 : clampD((rearSpin - wheels[i].rolling) * 52.0, -340.0, 340.0)
            let share = 0.5 - clampD(0.024 * ax, -0.14, 0.14) * wSide * exitDrive
            let ask = (front ? 0.0 : (share * drive + diff)) - (engineDrag + brakeDemand) * direction
            let slideReserve: Double
            if front {
                slideReserve = 0.0
            } else {
                slideReserve = max(
                    0.19 * exitGrip * smoothEdge(0.055, 0.185, abs(beta)),
                    0.51 * max(catchHold, recovery * smoothEdge(0.025, 0.68, catchInput) * (1.0 - 0.8 * drift)),
                    driftReserve,
                    0.29 * driftExit
                )
            }
            brakeSupport += mu * fz
            let brakeLimit = front ? 0.93 : (0.93 - 0.34 * slideBrake)
            let driveForce = clampD(ask, -brakeLimit * longitudinal, (0.93 - slideReserve) * longitudinal)
            let ratioForce = driveForce / max(1e-6, longitudinal)
            let balance = sqrt(max(0.01, 1.0 - ratioForce * ratioForce))
            let flex = tanh(slipAngle * (front ? 14.0 * (1.0 + 0.066 * setVal + 0.048 * offGas) : 15.5 * (1.0 + 0.05 * offGas))) * (1.0 - 0.15 * smoothEdge(0.135, 0.51, abs(slipAngle)))
            let resisting = front ? smoothEdge(0.0, 0.15, slipAngle * slideSide) : 0.0
            let lateral = -cap * balance * flex * (front ? (1.0 - 0.56 * recoveryLoad * resisting) : (1.0 - 0.085 * pickup))
            let lock = -0.78 * cap / max(1.7, hypot(lat, long))
            let fx2 = mixD(driveForce, lock * long, wHand)
            let fy = mixD(lateral, lock * lat, wHand)
            let surfaceDrag = (0.014 + 0.047 * loose + (0.025 + 0.075 * smoothEdge(4.0, 17.0, spd)) * deep) * fz
            let drag = surfaceDrag / max(1.8, hypot(long, lat))
            let fl = fx2 * cs - fy * sn - drag * forward
            let fr = fy * cs + fx2 * sn - drag * across
            F += fl
            L += fr
            M += fr * z - fl * b

            let slipTarget = clampD(ask / max(1e-6, longitudinal), -1.0, 1.0) * 0.091 + clampD((ask - driveForce) / max(1e-6, longitudinal), -0.26, 0.59) * 0.98
            wheels[i].rolling = respondD(wheels[i].rolling, (long + slipTarget * max(3.0, abs(long))) * (1.0 - wHand), 21.0, h)
            wheels[i].fz = fz
            wheels[i].fx = fx2
            wheels[i].fy = fy
            wheels[i].slip = (wheels[i].rolling - long) / max(3.0, abs(long))
            wheels[i].lat = slipAngle

            let textureHeight = mixD(height, 7e-3, smoothEdge(-0.41, 0.2, beyond))
            roughSum += 0.25 * (textureHeight + 0.012)
            compression += 0.25 * textureHeight * z
            weight += 0.25 * textureHeight * wSide

            if beyond > -0.32 {
                let bankSide: Double = off >= 0 ? 1.0 : -1.0
                let kSlope = road.roadSlope(ws)
                let Linv = bankSide / hypot(1.0, kSlope)
                let nr = (cb + kSlope * sb) * Linv
                let nf = (sb - kSlope * cb) * Linv
                let outward = max(0.0, across * nr + forward * nf)
                let face = smoothEdge(-0.32, 0.52, beyond) * (1.0 - smoothEdge(0.67, 1.3, beyond))
                let uphill = face * (0.135 + 0.035 * loose)
                let compaction = (0.26 * face + 0.26 * deep) * tanh(outward / 3.3)
                let resistance = fz * (uphill + compaction)
                F -= resistance * nf
                L -= resistance * nr
                M -= resistance * (nr * z - nf * b)
                let shock = min(1.3, face * (0.18 + 0.13 * outward) + 0.092 * deep) * smoothEdge(1.0, 8.0, spd)
                if shock > impulse {
                    impulse = shock
                    hitDirection = nr
                    hitArm = z / 1.41
                    closing = outward
                }
            }
        }

        bankRise = riseSum
        wallTime = pack > 0.075 ? (wallTime + h) : max(0.0, wallTime - 3.0 * h)
        let plough = pack * (0.58 + 0.084 * spd) * mass / max(1.7, spd)
        F -= plough * u
        L -= plough * v

        if pullVal > 0 && spd > 0.01 {
            let available = pullVal * (1.0 - 0.83 * smoothEdge(0.12, 0.94, pack))
            let redirect = available * min(4.5, 1.1 * abs(v))
            F += mass * redirect * abs(v) / spd
            L -= mass * redirect * (v >= 0 ? 1.0 : -1.0) * u / spd
        }
        if slideBrake > 0 && spd > 0.01 {
            let extra = 0.5 * slideBrake * brakeSupport / spd
            F -= extra * u
            L -= extra * v
        }

        F -= 0.448 * u * abs(u)
        L -= 0.84 * v * abs(v)
        if !crashing {
            let gravity = mass * 9.81 * smoothEdge(0.05, 0.46, spd)
            F -= gravity * sin(roadPitch)
            L -= gravity * cos(roadPitch) * sin(roadRoll)
        }
        M -= yawRate * (470.0 + 1700.0 * satD(abs(beta) * 2.5) + max(0.0, 4.0 - spd) * 375.0)

        let axNew = L / mass
        let azNew = F / mass
        let yawAccNew = M / 2480.0
        let oldYaw = yawRate
        yawRate = clampD(oldYaw + yawAccNew * h, -3.6, 3.6)
        let rot = 0.5 * h * (yawRate + oldYaw)
        let co = cos(rot)
        let si = sin(rot)
        let u2 = u + azNew * h
        let v2 = v + axNew * h
        u = u2 * co + v2 * si
        v = v2 * co - u2 * si

        if brake > 0.09 && u * u2 < 0 && abs(u) < 0.2 { u = 0 }
        if abs(u) < 0.065 && gas < 0.05 && spd < 0.14 {
            u = 0; v = 0; yawRate = 0
        }

        if crashing {
            crashAge += h
            let brk = exp(-h * crashDrag)
            u *= brk
            v *= brk
            yawRate *= exp(-h * 12.0)
            if crashAge >= 0.208 {
                u = 0; v = 0; yawRate = 0; crashed = true
            }
        }

        let wasCrashing = crashing
        let oldX = x, oldS = s, oldBody = body, oldU = u, oldV = v
        let contact = advanceBody(road: road, h: h, rot: rot)
        if let contact = contact, !wasCrashing && (crashing || contact.closing > 0.32) {
            if crashing || t - lastTreeTouch > 0.22 {
                registerImpact(kind: "tree", side: crashing ? crashSide : contact.side, speed: contact.closing, fatal: crashing)
            }
            lastTreeTouch = t
        }
        roadside?.poles.step(self, h, oldX, oldS, oldBody, oldU, oldV)
        if let contact = contact, contact.strength > impulse {
            impulse = contact.strength
            hitDirection = contact.side
            hitArm = contact.arm
            closing = contact.closing
        }

        if s < -4.0 {
            s = -4.0; v = 0; u = 0
        }

        updateRoadAttitude(road: road)
        speed = hypot(u, v)
        distance = road.trackDistance(s)
        if !crashing && !recoveryUnlocked {
            recoveryUnlocked = (distance >= 10000.0 && road.mode == .rally)
        }
        beta = atan2(v, max(abs(u), 1.85))
        ax = respondD(ax, clampD(axNew, -16.0, 16.0), 16.0, h)
        az = respondD(az, clampD(azNew, -17.0, 17.0), 16.0, h)
        yawAcc = respondD(yawAcc, clampD(yawAccNew, -14.0, 14.0), 19.0, h)
        bank = bankMax
        impact = respondD(impact, impulse, impulse > impact ? 39.0 : 9.0, h)

        let crossSpeed = v - Self.rearDist * yawRate
        sprayL = emitSnow(index: 0, crossSpeed: crossSpeed, depth: max(wheels[0].deep, wheels[2].deep), h: h)
        sprayR = emitSnow(index: 1, crossSpeed: crossSpeed, depth: max(wheels[1].deep, wheels[3].deep), h: h)

        let bob = clampD(roughSum, -0.037, 0.045) * 0.53 + 0.93 * riseSum
        bounce += h * ((bob - ht) * 174.0 - 14.0 * bounce)
        ht += h * bounce

        let rollGoal = clampD(ax * 78e-4 + weight * 0.19, -0.086, 0.086) + clampD(1.09 * riseRoll, -0.142, 0.142)
        let pitchGoal = clampD(az * 58e-4 + compression * 0.125, -0.066, 0.066) + clampD(0.439 * risePitch, -0.083, 0.083)
        rollRate += h * ((rollGoal - bodyRoll) * 99.0 - 14.0 * rollRate)
        pitchRate += h * ((pitchGoal - bodyPitch) * 122.0 - 15.0 * pitchRate)
        bodyRoll += h * rollRate
        bodyPitch += h * pitchRate

        rough = respondD(rough, clampD(roughSum + 0.93 * riseSum - bob, -0.025, 0.025), 30.0, h)
        headX = respondD(headX, clampD(-43e-4 * ax, -0.04, 0.04), 8.4, h)
        let forwardAccel = (speed - spd) / max(1e-5, h)
        let push = smoothEdge(0.2, 2.52, forwardAccel) * max(exitDrive, pullVal)
        seatRate += h * (178.0 * (0.022 * push - seatBack) - 23.0 * seatRate)
        seatBack = clampD(seatBack + seatRate * h, 0.0, 0.022)
        headZ = respondD(headZ, clampD(37e-4 * az, -0.036, 0.036), 9.0, h)
        headDynamics(impactVal: impulse, side: hitDirection, arm: hitArm, closing: closing, h: h)

        look = respondD(look, (-0.37 * clampD(beta, -0.39, 0.39) - 0.11 * yawRate) * smoothEdge(2.0, 10.0, u), 7.8, h)
        roll = bodyRoll * 0.74

        let slipping = abs(beta) > 0.102 && u > 6.0 && bankMax < 0.85
        slide = respondD(slide, slipping ? 1.0 : 0.0, slipping ? 16.0 : 6.0, h)
        if slipping {
            slideRange += speed * h
            maxSlide = max(maxSlide, slideRange)
            bestAngle = max(bestAngle, abs(beta))
        } else if slide < 0.08 {
            slideRange = 0
        }
    }
}
