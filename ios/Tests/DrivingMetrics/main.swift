// swiftc Minus34/Services/Performance.swift Tests/DrivingMetrics/main.swift -o /tmp/test-driving-metrics
import Foundation

let metrics = DrivingMetrics()
@discardableResult func sample(_ t: Double, _ shown: Double?, _ width: Int = 1280) -> Int {
    let id = metrics.begin(now: t, route: "rally", seed: 777, graphics: "auto", width: width,
                           height: 592, fpsLimit: 60, cabinAA: 0, recording: false, metres: 100, kmh: 50, mirror: false, wiping: false)
    metrics.update(id) { $0.shown = shown; $0.gpu = 8 }
    return id
}
precondition(metrics.snapshot() == nil)
let first = sample(10, nil)
sample(10.02, 10.02)
sample(10.04, 0)
sample(10.06, 10.06, 1408)
metrics.update(first) { $0.shown = 10 }
metrics.split()
sample(1010, 1010)
let skipped = sample(1010.02, nil)
metrics.update(skipped) { $0.issue = "inFlightLimit"; $0.gpu = nil }
sample(1010.06, 1010.06)
let r = metrics.snapshot()!
precondition(r.windows.count == 3 && r.summary.activeSeconds == 0.12)
precondition(r.summary.displayedFPS == 25 && r.summary.displayIntervalMs?.p95 == 60)
precondition(r.summary.over50ms == 1 && r.summary.issues["inFlightLimit"] == 1 && r.summary.notPresented == 1)
precondition(r.summary.gpuMs?.count == 6 && r.summary.presented == 5)
let url = try r.file()
let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String:Any]
precondition(json["windows"] != nil)
try FileManager.default.removeItem(at: url)
metrics.split()
for i in 0..<15000 { let t = 2000 + Double(i)/120; sample(t,t) }
metrics.update(first) { $0.gpu = 9999 }
let last = metrics.snapshot()!
precondition(last.summary.attempts == 14400 && last.summary.gpuMs?.max == 8 && last.summary.displayedFPS == 120)
metrics.split()
sample(4000,nil)
sample(4121,nil)
let empty = metrics.snapshot()!
precondition(empty.summary.displayedFPS == nil && empty.summary.attempts == 1)
print("DrivingMetrics tests passed")
