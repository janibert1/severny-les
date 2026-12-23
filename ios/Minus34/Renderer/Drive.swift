import Foundation
import Metal
import simd

/// The running car with everything that moves with it, at a fixed 120 Hz step, plus the four samples used for interpolation and shutter blur.
final class Drive {
    static let step = 1.0 / 120
    let road: RoadSystem, side: Roadside, world: WorldRenderer, frame: FrameRenderer
    let car: CarState
    private(set) var tracker = [Motion](repeating: Motion(), count: 4)
    private var rested = 0

    init(road: RoadSystem, side: Roadside, assets: Assets, language: String) {
        self.road = road; self.side = side
        world = WorldRenderer(assets: assets, side: side, language: language)
        frame = FrameRenderer(assets: assets, world: world)
        car = CarState(road: road); car.roadside = side
        reset()
    }
    func reset(metres: Double = 18, keepScenery: Bool = false) {
        car.reset(road: road, metres: metres)
        world.ensure(car.s)
        if !keepScenery { side.reset() }
        fill()
        frame.glass.reset(); world.flakes.reset(); frame.cabin.fir.reset(); world.words.reset()
    }
    func fill() { let m = Motion(car); tracker = [m, m, m, m] }
    /// one simulation step; returns true when a recovery put the car back on the road
    @discardableResult func tick(_ input: CarInput) -> Bool {
        world.ensure(car.s)
        let recovering = car.recoverableHit
        car.step(road: road, input: input, h: Self.step)
        var m = Motion(car)
        world.flakes.step(car, road)
        frame.cabin.fir.step(m, yawAcc: car.yawAcc, Self.step)
        frame.glass.advance(.init(t: car.t, speed: car.speed, u: car.u, beta: car.beta, sprayL: car.sprayL, sprayR: car.sprayR), Self.step)
        side.step(car, Self.step)
        tracker.removeFirst()
        if recovering && !car.crashing { tracker = [m, m, m, m]; frame.userYaw = 0; frame.lookUp = 0; frame.userRoll = 0; return true }
        let k = tracker[2].lensKmh
        m.lensKmh = max(k - 65 * Self.step, min(k + 65 * Self.step, m.lensKmh))
        tracker.append(m)
        return false
    }
    // MARK: title sequence: the camera rides slowly along the same road
    private var shotCar: CarState?, waterClock = 0.0
    private(set) var shotClock = 0.0
    func startTitle() { shotCar = nil; shotClock = 0; waterClock = 0; world.flakes.reset(); frame.glass.reset(); frame.cabin.fir.reset() }
    /// returns the moment to draw and the opacity of the loop's fade
    func titleFrame(_ dt: Double) -> (Motion, Double) {
        let first = shotCar == nil, c = shotCar ?? CarState(road: road, metres: 18)
        shotCar = c
        if !first { shotClock += dt }
        let phase = shotClock.truncatingRemainder(dividingBy: 90), dist = 18 + phase * 22.2
        c.distance = dist; c.s = road.roadStation(dist); world.ensure(c.s)
        c.x = road.roadX(c.s); c.body = atan(road.roadSlope(c.s)); c.u = 22.2; c.speed = 22.2; c.rpm = 3290; c.gear = 3
        let target = first ? 1.25 : waterClock + dt
        while waterClock < target - 1e-7 {
            let h = min(Self.step, target - waterClock)
            waterClock += h
            frame.glass.advance(.init(t: waterClock, speed: 22.2, u: 22.2, beta: 0, sprayL: 0, sprayR: 0, title: true), h)
        }
        c.t = waterClock; c.updateRoadAttitude(road: road)
        var m = Motion(c)
        m.shot = .init(x: 0.17, y: 1.021, z: -0.627, pitch: 0.257, yaw: -0.52, roll: -0.045)
        return (m, shotClock < 1.2 ? 1 : min(1, phase / 1.2, (90 - phase) / 1.2))
    }
    func drawTitle(_ cb: MTLCommandBuffer, _ m: Motion, out: MTLTexture) {
        let seat = frame.cabin.seat, lens = frame.speedLens
        frame.cabin.seat.focal = 14; frame.cabin.seat.x = 0; frame.cabin.seat.y = 0; frame.cabin.seat.forward = 0; frame.cabin.seat.pitch = 0
        frame.speedLens.enabled = false
        frame.draw(cb, st: m, prior: m, out: out, mirror: true, menuGlass: true)
        frame.cabin.seat = seat; frame.speedLens = lens
    }
    func sample(_ f: Double) -> (now: Motion, prior: Motion) { (Motion(tracker[2], tracker[3], f), Motion(tracker[0], tracker[1], f)) }
}
