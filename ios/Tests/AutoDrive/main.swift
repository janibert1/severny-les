// Soak test: Auto Drive against the real physics, trees, poles and snow, without a screen.
// Compile like Tests/Haptics (every Simulation and Renderer file, Audio/{Synth,CabinRadio,AudioHost,RadioDeck}.swift, UI/Lang.swift).
// arguments: Resources folder, kilometres per rally seed, number of seeds, then any of:
// seed N, set N (repeatable seeds N*1000+1, +8, ...; must come last), rescue [N] (only rescues, N random ones), quiet, trace,
// wheel (steering wheel and slide angle ten times a second)
import Foundation

let args = CommandLine.arguments
let world = JS(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[1]).appendingPathComponent("world.json"))))
Forest.configure(world["forest"])
let h = 1 / 120.0, km = Double(args[2])!, seeds = Int(args[3])!, trace = args.contains("trace")
setbuf(stdout, nil)

struct Result { var metres = 0.0, seconds = 0.0, crashes = 0, touches = 0, stuck = 0, wipes = 0, finished = false, trapped = false, widest = 0.0, line = "", bendTime = 0, sideways = 0, deep = 0, slides: [Double] = [], spins = 0 }
func run(_ mode: GameMode, _ seed: UInt32, to goal: Double, from start: Double = 0, setup: ((CarState, RoadSystem) -> Void)? = nil) -> Result {
    let road = RoadSystem(mode: mode, seed: seed), c = CarState(road: road, metres: start)
    let side = Roadside(road: road, sprintLampHeights: world["forest"]["lampHeights"].ds), glass = GlassSim()
    c.roadside = side; side.ensure(c.s); setup?(c, road)
    var a = AutoDriver(), out = Result(), speeds: [Double] = [], offs: [Double] = [], rates: [Double] = [], lat: [Double] = [], decel: [Double] = []
    var heard = -1.0, wasCrashing = false, last = 0.0, flips = 0, extreme = 0.0, bank = 0.0, slip = 0.0, nextTrace = 0.0, straight = 0, straightSum = 0.0
    var bendTime = 0, sideways = 0, deep = 0, slides: [Double] = [], peak = 0.0, spins = 0, spun = false, wheel: [Double] = [], turns = 0, wheelAt = 0.0, wheelWay = 1.0, pulls = 0, held = false
    while c.distance - start < goal && c.t < goal / 5 + 90 {
        side.ensure(c.s)
        if a.wantsWipe(glass, c.t), glass.wipe(c.t) { out.wipes += 1 }
        let i = a.drive(c, road, h)
        precondition([i.throttle, i.brake, i.steer].allSatisfy { $0.isFinite && abs($0) <= 1 })
        c.step(road: road, input: i, h: h)
        glass.advance(.init(t: c.t, speed: c.speed, u: c.u, beta: c.beta, sprayL: c.sprayL, sprayR: c.sprayR), h); side.step(c, h)
        if c.crashing && !wasCrashing { out.crashes += 1 }; wasCrashing = c.crashing
        if c.crashed && !c.recoverableHit || a.trapped { break }
        if let e = c.impactSounds.last, e.t > heard { heard = e.t; out.touches += 1; if trace { print("touch \(e.kind) at \(Int(c.distance)) m \(Int(c.speed * 3.6)) km/h") } }
        // a reversal only counts as wobble when the wheel swings back by more than 0.06 within the same bend
        if (i.steer - extreme) * last < 0 { if abs(i.steer - extreme) > 0.06 { flips += 1; last = i.steer > extreme ? 1 : -1; extreme = i.steer } } else { if last == 0 { last = 1 }; extreme = i.steer }
        let off = c.x - road.roadX(c.s)
        if args.contains("wheel"), Int(c.t * 120 + 0.5) % 12 == 0 { print(String(format: "W %.1f %.0f %.0f", c.t, c.angle * -57.3, c.beta * 57.3)) }
        if c.t > 8 { speeds.append(c.speed * 3.6); decel.append(-c.az) }
        offs.append(abs(off)); rates.append(abs(c.handRate)); lat.append(abs(c.u * c.yawRate)); bank = max(bank, c.bank); slip = max(slip, abs(c.beta))
        // a bend is anything tighter than 200 m; a slide is one excursion beyond 10 degrees
        let bend = abs(atan(road.roadSlope(c.s + 2)) - atan(road.roadSlope(max(0, c.s - 2)))) / 4 > 1 / 200.0, tilt = abs(c.beta) * 180 / .pi
        if bend { bendTime += 1; if tilt > 10 { sideways += 1 }; if tilt > 15 { deep += 1 } }
        if tilt > 10 { peak = max(peak, tilt) } else if tilt < 6 && peak > 0 { slides.append(peak); peak = 0 }
        if tilt > 50 { if !spun { spins += 1 }; spun = true } else if tilt < 20 { spun = false }
        wheel.append(abs(c.angle)); if (c.angle - wheelAt) * wheelWay > 0 { wheelAt = c.angle } else if abs(c.angle - wheelAt) > 0.07 { turns += 1; wheelWay = -wheelWay; wheelAt = c.angle }
        if i.handbrake > 0.5 && !held { pulls += 1 }; held = i.handbrake > 0.5
        let near = stride(from: -10.0, through: 60, by: 10).map { abs(road.roadSlope(c.s + $0 + 2) - road.roadSlope(max(0, c.s + $0 - 2))) }.max()!
        if near < 1e-6 { straight += 1; straightSum += abs(i.steer) }
        if trace && c.t > nextTrace { nextTrace += 0.25; print(String(format: "%5.0fs %6.0fm %3.0fkm/h off %+.2f steer %+.2f gas %.2f brk %.2f gear %d radius %5.0f beta %+.2f want %+.2f hand %.0f body %+.2f", c.t, c.distance, c.speed * 3.6, off, i.steer, i.throttle, i.brake, c.gear, 4 / max(1e-4, abs(atan(road.roadSlope(c.s + 2)) - atan(road.roadSlope(max(0, c.s - 2))))), c.beta, a.angle, i.handbrake, c.body)) }
    }
    func q(_ v: [Double], _ p: Double) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : s[Int(Double(s.count - 1) * p)] }
    out.metres = c.distance - start; out.seconds = c.t; out.stuck = a.recoveries; out.widest = q(offs, 1); out.trapped = a.trapped; out.bendTime = bendTime; out.sideways = sideways; out.deep = deep; out.slides = slides; out.spins = spins; out.finished = out.metres >= goal
    out.line = String(format: "%6.2f km %5.0f s avg %4.1f p5 %3.0f p50 %3.0f p95 %3.0f max %3.0f km/h | off p95 %.2f max %.2f | wheel rad/s p95 %.2f max %.2f | swings/km %.1f | lat p95 %.1f brake max %.1f | bank %.2f slip %.2f | straight steer %.3f | crash %d touch %d stuck %d wipes %d%@",
        out.metres / 1000, c.t, out.metres / c.t * 3.6, q(speeds, 0.05), q(speeds, 0.5), q(speeds, 0.95), q(speeds, 1), q(offs, 0.95), q(offs, 1), q(rates, 0.95), q(rates, 1),
        Double(flips) / max(0.1, out.metres / 1000), q(lat, 0.95), q(decel, 1), bank, slip, straight > 0 ? straightSum / Double(straight) : 0, out.crashes, out.touches, out.stuck, out.wipes, out.finished ? "" : "  <-- DID NOT ARRIVE")
    out.line += String(format: "\n    slides %.1f/km peak p50 %.0f p90 %.0f max %.0f deg | of bend time >10deg %.0f%% >15deg %.0f%% | spins %d | handbrake %d | wheel reversals %.2f/s, turned p50 %.0f p95 %.0f deg",
        Double(slides.count) / max(0.1, out.metres / 1000), q(slides, 0.5), q(slides, 0.9), q(slides, 1), 100 * Double(sideways) / Double(max(1, bendTime)), 100 * Double(deep) / Double(max(1, bendTime)), spins, pulls, Double(turns) / c.t, q(wheel, 0.5) * 57.3, q(wheel, 0.95) * 57.3)
    return out
}
var total = Result(), rng = SystemRandomNumberGenerator(), bad = 0
func note(_ name: String, _ r: Result, clean: Bool = true) {
    print(name.padding(toLength: 19, withPad: " ", startingAt: 0), r.line)
    if !r.finished || clean && (r.crashes > 0 || r.touches > 0 || r.stuck > 0 || r.spins > 0 || r.widest > 4) { bad += 1 }
}
for n in 0..<(args.contains("rescue") ? 0 : seeds) {
    let seed: UInt32 = args.contains("set") ? UInt32(Int(args.last!)! * 1000 + n * 7 + 1) : args.count > 5 && args[4] == "seed" ? UInt32(args[5])! : n == 0 && !args.contains("random") ? 3400 : UInt32.random(in: 1...UInt32.max, using: &rng), r = run(.rally, seed, to: km * 1000)
    note("rally \(seed)", r); total.metres += r.metres; total.seconds += r.seconds; total.crashes += r.crashes; total.touches += r.touches; total.stuck += r.stuck; total.widest = max(total.widest, r.widest)
    total.bendTime += r.bendTime; total.sideways += r.sideways; total.deep += r.deep; total.slides += r.slides; total.spins += r.spins
}
print(String(format: "RALLY TOTAL %.1f km in %.1f min over %d seeds, avg %.1f km/h, crashes %d, touches %d, stuck %d", total.metres / 1000, total.seconds / 60, seeds, total.metres / max(1, total.seconds) * 3.6, total.crashes, total.touches, total.stuck))
let angles = total.slides.sorted()
if !angles.isEmpty { print(String(format: "SLIDES %d, peak p50 %.0f p90 %.0f max %.0f deg, bend time beyond 10 deg %.0f%%, 15 deg %.0f%%, spins %d, widest %.2f m", angles.count, angles[angles.count / 2], angles[angles.count * 9 / 10], angles.last!, 100 * Double(total.sideways) / Double(max(1, total.bendTime)), 100 * Double(total.deep) / Double(max(1, total.bendTime)), total.spins, total.widest)) }
if !args.contains("rescue") { note("sprint", run(.sprint, 0, to: 2500)) }

// taking over a car that is already in trouble: beside the road among the trees, facing anywhere, or arriving far too fast
func rescue(_ name: String, _ seed: UInt32, _ at: Double, _ off: Double, _ yaw: Double, _ kmh: Double) -> Result {
    let r = run(.rally, seed, to: 600, from: at, setup: { c, r in
        c.x += off; c.body += yaw; c.u = kmh / 3.6; c.speed = c.u
        for i in 0..<4 { c.wheels[i].rolling = c.u }
        if kmh > 0 { c.gear = 4 }
        c.updateRoadAttitude(road: r)
    })
    if !r.finished || !args.contains("quiet") { print(String(format: "%@ seed %u at %.0f off %.2f yaw %.2f %.0f km/h", name, seed, at, off, yaw, kmh), r.line) }
    return r
}
if let i = args.firstIndex(of: "rescue") {
    let count = args.count > i + 1 ? Int(args[i + 1]) ?? 0 : 0
    var lost = 0, givenUp = 0, slow = 0.0, tries = 0
    if count == 0 { for (off, yaw) in [(3.6, 0.5), (-3.6, -0.6), (5.0, 1.2), (-5.5, -1.4), (0.0, 1.57), (0.0, 3.1), (6.5, 0.3)] { for s: UInt32 in [11, 3400, 90210] { let r = rescue("parked", s, 400, off, yaw, 0); if !r.finished { lost += 1 } } } }
    for n in 0..<count {
        let r = rescue("parked \(n)", .random(in: 1...UInt32.max), .random(in: 100...4000), .random(in: -9...9), .random(in: -3.14...3.14), 0)
        if !r.finished { if r.trapped { givenUp += 1 } else { lost += 1 } }; slow = max(slow, r.seconds); tries = max(tries, r.stuck)
    }
    bad += lost
    print("RESCUES FAILED \(lost), wedged and restarted \(givenUp), slowest \(Int(slow)) s for 600 m, most reversals \(tries)")
    // informative only: a car leaving the road at speed can be past saving
    var gone = 0
    for n in 0..<count { if !rescue("fast \(n)", .random(in: 1...UInt32.max), .random(in: 100...4000), .random(in: -1.8...1.8), .random(in: -0.15...0.15), .random(in: 90...140)).finished { gone += 1 } }
    print("taken over at 90-140 km/h: \(gone) of \(count) lost")
}
print(bad == 0 ? "AUTO DRIVE SOAK PASSED" : "AUTO DRIVE SOAK: \(bad) RUNS FAILED")
exit(bad == 0 ? 0 : 1)
