import Foundation

/// Everything the picture needs about the car at one instant (upstream `motionKeys`), interpolated between simulation steps.
struct Motion {
    var roadY = 0.0, roadPitch = 0.0, roadRoll = 0.0, poleAge = 0.0, polePower = 0.0, poleSide = 0.0, crashAge = 0.0, wakeAge = 2.0, crashSpeed = 0.0, crashSide = 0.0
    var x = 0.0, s = 0.0, body = 0.0, t = 0.0, ht = 0.0, headX = 0.0, headZ = 0.0, seatBack = 0.0, headLean = 0.0
    var strikeSide = 0.0, strikeUp = 0.0, strikeRoll = 0.0, strikePitch = 0.0, hitHeading = 0.0, rough = 0.0, distance = 0.0, speed = 0.0
    var bodyPitch = 0.0, bodyRoll = 0.0, roll = 0.0, look = 0.0, impact = 0.0, angle = 0.0, gripMotion = 0.0, hbReach = 0.0, hbLift = 0.0, leftGrip = 0.0, leftHold = 0.0
    var u = 0.0, v = 0.0, rpm = 870.0, sprayL = 0.0, sprayR = 0.0, beta = 0.0, yawRate = 0.0, ax = 0.0, az = 0.0
    var lensKmh = 0.0, shift = -1.0
    var recoverableHit = false, gear = 1, fromGear = 1, nextGear = 1
    /// title sequence camera
    struct Shot { var x, y, z, pitch, yaw, roll: Double }
    var shot: Shot?

    static let keys: [WritableKeyPath<Motion, Double>] = [\.roadY, \.roadPitch, \.roadRoll, \.poleAge, \.polePower, \.poleSide, \.crashAge, \.wakeAge, \.crashSpeed, \.crashSide,
        \.x, \.s, \.body, \.t, \.ht, \.headX, \.headZ, \.seatBack, \.headLean, \.strikeSide, \.strikeUp, \.strikeRoll, \.strikePitch, \.hitHeading, \.rough, \.distance, \.speed,
        \.bodyPitch, \.bodyRoll, \.roll, \.look, \.impact, \.angle, \.gripMotion, \.hbReach, \.hbLift, \.leftGrip, \.leftHold, \.u, \.v, \.rpm, \.sprayL, \.sprayR, \.beta, \.yawRate, \.ax, \.az]
    init() {}
    init(_ c: CarState) {
        roadY = c.roadY; roadPitch = c.roadPitch; roadRoll = c.roadRoll; poleAge = c.poleAge; polePower = c.polePower; poleSide = c.poleSide
        crashAge = c.crashAge; wakeAge = c.wakeAge; crashSpeed = c.crashSpeed; crashSide = c.crashSide
        x = c.x; s = c.s; body = c.body; t = c.t; ht = c.ht; headX = c.headX; headZ = c.headZ; seatBack = c.seatBack; headLean = c.headLean
        strikeSide = c.strikeSide; strikeUp = c.strikeUp; strikeRoll = c.strikeRoll; strikePitch = c.strikePitch; hitHeading = c.hitHeading
        rough = c.rough; distance = c.distance; speed = c.speed; bodyPitch = c.bodyPitch; bodyRoll = c.bodyRoll; roll = c.roll; look = c.look; impact = c.impact
        angle = c.angle; gripMotion = c.gripMotion; hbReach = c.hbReach; hbLift = c.hbLift; leftGrip = c.leftGrip; leftHold = c.leftHold
        u = c.u; v = c.v; rpm = c.rpm; sprayL = c.sprayL; sprayR = c.sprayR; beta = c.beta; yawRate = c.yawRate; ax = c.ax; az = c.az
        lensKmh = c.speed * 3.6; shift = c.shift
        recoverableHit = c.recoverableHit; gear = c.gear; fromGear = c.fromGear; nextGear = c.nextGear
    }
    init(_ a: Motion, _ b: Motion, _ f: Double) {
        self = b
        for k in Motion.keys { self[keyPath: k] = a[keyPath: k] + (b[keyPath: k] - a[keyPath: k]) * f }
        lensKmh = a.lensKmh + (b.lensKmh - a.lensKmh) * f
        shift = a.shift >= 0 && b.shift >= 0 ? a.shift + (b.shift - a.shift) * f : b.shift
    }
}
