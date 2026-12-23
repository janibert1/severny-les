// Drives the real physics without a screen and prints what the haptic channels do.
// swiftc -O Minus34/Simulation/*.swift Tests/Haptics/main.swift -o /tmp/test-haptics
// (the simulation leans on the renderer's maths types, so the full source list is every Simulation and Renderer file,
// Audio/{Synth,CabinRadio,AudioHost,RadioDeck}.swift and UI/Lang.swift; pass the Resources folder as the argument)
import Foundation

let world = JS(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("world.json"))))
Forest.configure(world["forest"])

func run(_ name: String, _ seconds: Double, _ drive: (CarState, RoadSystem) -> CarInput) {
    let road = RoadSystem(mode: .rally, seed: 3400), c = CarState(road: road), side = Roadside(road: road, sprintLampHeights: [])
    c.roadside = side
    var sense = HapticSense(), v: [String: [Double]] = [:], hits: [String] = [], last = sense.hits, gear = 1, wipeAt = 2.0
    let h = 1 / 120.0
    for i in 0..<Int(seconds / h) {
        side.ensure(c.s); c.step(road: road, input: drive(c, road), h: h); side.step(c, h)
        if c.t > 8 { wipeAt = 8 }
        sense.step(c, wiperAge: c.t - wipeAt, h)
        if sense.hits != last { last = sense.hits; hits.append(String(format: "%.1fs %@ %.2f", c.t, "\(sense.hit)", sense.hitLevel)) }
        if c.gear != gear { hits.append(String(format: "%.1fs gear %d>%d", c.t, gear, c.gear)); gear = c.gear }
        for (k, x) in ["rawRough": abs(c.rough), "rough": sense.rough, "snow": sense.snow, "slip": sense.slip, "load": sense.load, "brake": sense.brake, "hand": sense.hand, "impact": c.impact, "kmh": c.speed * 3.6, "rpm": c.rpm] {
            precondition(x.isFinite); v[k, default: []].append(x)
        }
        for x in [sense.rough, sense.snow, sense.slip, sense.load, sense.brake, sense.hand] { precondition(x >= 0 && x <= 1.0001) }
        if i % 120 == 0 && c.crashed { break }
    }
    print("\n== \(name): \(Int(c.distance)) m, strokes \(sense.strokes)")
    for k in v.keys.sorted() { let s = v[k]!.sorted(); print(k, [0.1, 0.5, 0.9, 0.99, 1].map { String(format: "%.4f", s[Int(Double(s.count - 1) * $0)]) }.joined(separator: "  ")) }
    print(hits.joined(separator: ", "))
}
/// follows the road centre, holding a target speed
func pilot(_ c: CarState, _ road: RoadSystem, _ kmh: Double, off: Double = 0) -> CarInput {
    let ahead = c.s + 8 + c.u * 0.7
    let want = atan2(road.roadX(ahead) + off - c.x, ahead - c.s)
    let e = kmh / 3.6 - c.speed
    return CarInput(throttle: max(0, min(1, e * 0.4 + 0.3)), brake: max(0, min(1, -e * 0.15 - 0.2)), steer: max(-1, min(1, (want - c.body) * 3.2)))
}
run("cruise 60", 60) { pilot($0, $1, 60) }
run("push 100", 60) { pilot($0, $1, 100) }
run("verge", 40) { pilot($0, $1, 60, off: 3.4) }
run("handbrake", 30) { c, r in var i = pilot(c, r, 70); if c.t.truncatingRemainder(dividingBy: 8) > 7 { i.handbrake = 1; i.steer = 1 }; return i }
run("brake", 20) { c, r in var i = pilot(c, r, 110); if c.t > 12 { i.throttle = 0; i.brake = 1 }; return i }
run("flat out", 40) { c, r in var i = pilot(c, r, 140); i.throttle = 1; i.brake = 0; return i }

/// the blended output for a few typical moments
print("\n== mixer (intensity p10/p50/p90, sharpness p50)")
func feel(_ name: String, _ f: HapticFrame) {
    var m = HapticMixer(), i: [Double] = [], s: [Double] = []
    for _ in 0..<500 { let x = m.mix(f, 0.02); precondition(x.intensity >= 0 && x.intensity <= 0.85 && x.sharpness >= 0 && x.sharpness <= 1); i.append(x.intensity); s.append(x.sharpness) }
    i.sort(); s.sort()
    print(name.padding(toLength: 22, withPad: " ", startingAt: 0), String(format: "%.2f %.2f %.2f   %.2f", i[50], i[250], i[450], s[250]))
}
feel("idle rolling", HapticFrame(speed: 1, rpm: 900))
feel("cruise 60", HapticFrame(speed: 17, rpm: 3800, rough: 0.32, load: 0.2))
feel("rutted 60", HapticFrame(speed: 17, rpm: 3800, rough: 0.9, load: 0.2))
feel("redline", HapticFrame(speed: 28, rpm: 6300, rough: 0.2, load: 1))
for x in [0.2, 0.4, 0.7, 1] { feel("slip \(x)", HapticFrame(speed: 22, rpm: 4300, rough: 0.2, slip: x, load: 0.5)) }
feel("deep snow", HapticFrame(speed: 14, rpm: 4000, rough: 0.2, snow: 1, load: 0.6))
feel("hard braking", HapticFrame(speed: 20, rpm: 3000, rough: 0.3, brake: 1))
