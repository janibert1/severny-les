import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Main-thread only. The two Metal callbacks may arrive in either order, even after pause.
/// Keep the last two minutes of driving in memory. Aggregate only when the panel opens.
final class DrivingMetrics {
    struct Settings: Equatable, Encodable {
        let segment: Int, route: String, seed: UInt32, graphics: String
        let width: Int, height: Int, fpsLimit: Int, cabinAA: Int
        let recording: Bool, thermal: String, lowPower: Bool
    }
    struct Sample {
        let id: Int, settings: Settings, elapsed: Double, metres: Int, kmh: Int
        let mirror: Bool, wiping: Bool
        var issue: String?, shown: Double?, gpu: Double?, wait: Double?, encode: Double?, tick: Double?
        var draws = 0
    }

    private static let capacity = 120 * 120
    private var ring = [Sample?](repeating: nil, count: capacity)
    private var next = 0, segment = 0, elapsed = 0.0, last: Double?, powerAt = -Double.infinity
    private var thermal = "unknown", low = false
    func split() { segment += 1; last = nil; powerAt = -.infinity }

    func begin(now: Double, route: String, seed: UInt32, graphics: String, width: Int, height: Int,
               fpsLimit: Int, cabinAA: Int, recording: Bool, metres: Int, kmh: Int, mirror: Bool, wiping: Bool) -> Int {
        if let last { elapsed += max(0, now - last) }
        last = now
        if now - powerAt >= 1 {
            powerAt = now
            let info = ProcessInfo.processInfo
            low = info.isLowPowerModeEnabled
            switch info.thermalState {
            case .nominal: thermal = "nominal"
            case .fair: thermal = "fair"
            case .serious: thermal = "serious"
            case .critical: thermal = "critical"
            @unknown default: thermal = "unknown"
            }
        }
        let detail = Settings(segment: segment, route: route, seed: seed, graphics: graphics, width: width,
                              height: height, fpsLimit: fpsLimit, cabinAA: cabinAA, recording: recording, thermal: thermal, lowPower: low)
        let id = next
        ring[id % Self.capacity] = Sample(id: id, settings: detail, elapsed: elapsed, metres: metres,
                                         kmh: kmh, mirror: mirror, wiping: wiping)
        next += 1
        return id
    }
    func update(_ id: Int?, _ change: (inout Sample) -> Void) {
        guard let id else { return }
        let i = id % Self.capacity
        if ring[i]?.id == id { change(&ring[i]!) }
    }

    struct Stats: Encodable {
        let count: Int, median: Double, p95: Double, p99: Double, max: Double
        init?(_ values: [Double]) {
            guard !values.isEmpty else { return nil }
            let v = values.sorted()
            func p(_ percent: Int) -> Double { rounded(v[(percent * v.count - 1) / 100]) }
            count = v.count; median = p(50); p95 = p(95); p99 = p(99); max = rounded(v.last!)
        }
    }
    fileprivate struct Row {
        let sample: Sample, interval: Double?
    }
    struct Summary: Encodable {
        let activeSeconds: Double, attempts: Int, presented: Int, notPresented: Int, presentationUnknown: Int
        let issues: [String: Int], displayedFPS: Double?, over50ms: Int?
        let displayIntervalMs: Stats?, gpuMs: Stats?, mainTickMs: Stats?, encodeMs: Stats?, drawableWaitMs: Stats?, draws: Stats?
        fileprivate init(_ rows: ArraySlice<Row>) {
            let gaps = rows.compactMap(\.interval)
            let frames = rows.map(\.sample)
            activeSeconds = rounded((frames.last?.elapsed ?? 0) - (frames.first?.elapsed ?? 0))
            attempts = frames.count
            issues = Dictionary(grouping: frames.compactMap(\.issue), by: { $0 }).mapValues(\.count)
            presented = frames.filter { ($0.shown ?? 0) > 0 }.count
            notPresented = frames.filter { $0.shown == 0 }.count
            presentationUnknown = frames.filter { $0.shown == nil && $0.issue == nil }.count
            displayedFPS = gaps.isEmpty ? nil : rounded(1000 * Double(gaps.count) / gaps.reduce(0,+))
            over50ms = gaps.isEmpty ? nil : gaps.filter { $0 > 50 }.count
            displayIntervalMs = Stats(gaps); gpuMs = Stats(frames.compactMap(\.gpu))
            mainTickMs = Stats(frames.compactMap(\.tick)); encodeMs = Stats(frames.compactMap(\.encode))
            drawableWaitMs = Stats(frames.compactMap(\.wait))
            draws = Stats(frames.compactMap { $0.draws > 0 ? Double($0.draws) : nil })
        }
    }
    struct Window: Encodable {
        let startSeconds: Double, settings: Settings, fromMetres: Int, toMetres: Int, summary: Summary
    }
    struct SlowFrame: Encodable {
        let seconds: Double, gapMs: Double, gpuMs: Double?, mainTickMs: Double?, drawableWaitMs: Double?, draws: Int
        let metres: Int, kmh: Int, mirror: Bool, wiping: Bool, settings: Settings
    }
    struct Report: Encodable {
        let version: String, build: String, machine: String, os: String, maximumHz: Int, simulator: Bool
        let summary: Summary, windows: [Window], longestDisplayIntervals: [SlowFrame]
        let notes = "Driving only. Windows split every 5 s or on context changes. FPS uses Metal presentation timestamps within uninterrupted segments. Zero fpsLimit means uncapped. Main tick includes drawable wait and encoding. GPU measures command buffer execution. Missing timings are unavailable."
        func file() throws -> URL {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Minus34-performance-b\(build)-\(UUID().uuidString.prefix(8)).json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(self).write(to: url, options: .atomic)
            return url
        }
    }
    func snapshot() -> Report? {
        var rows: [Row] = [], prev: Double?, previousSegment: Int?
        for id in max(0, next - Self.capacity)..<next {
            guard let s = ring[id % Self.capacity], elapsed - s.elapsed <= 120 else { continue }
            if previousSegment != s.settings.segment { prev = nil; previousSegment = s.settings.segment }
            var gap: Double?
            if let t = s.shown, t > 0 {
                if let p = prev, t > p { gap = (t - p) * 1000 }
                prev = t
            }
            rows.append(Row(sample: s, interval: gap))
        }
        guard let first = rows.first?.sample else { return nil }
        var windows: [Window] = [], i = 0
        while i < rows.count {
            let f = rows[i].sample
            var end = i + 1
            while end < rows.count && rows[end].sample.settings == f.settings && rows[end].sample.elapsed - f.elapsed < 5 { end += 1 }
            windows.append(Window(startSeconds: rounded(f.elapsed - first.elapsed), settings: f.settings, fromMetres: f.metres,
                                  toMetres: rows[end - 1].sample.metres, summary: Summary(rows[i..<end])))
            i = end
        }
        let slow = rows.filter { $0.interval != nil }.sorted { $0.interval! > $1.interval! }.prefix(12).map { r -> SlowFrame in
            let f = r.sample
            return SlowFrame(seconds: rounded(f.elapsed - first.elapsed), gapMs: rounded(r.interval!), gpuMs: f.gpu.map(rounded),
                             mainTickMs: f.tick.map(rounded), drawableWaitMs: f.wait.map(rounded), draws: f.draws,
                             metres: f.metres, kmh: f.kmh, mirror: f.mirror, wiping: f.wiping, settings: f.settings)
        }
        var u = utsname(); uname(&u)
        let machine = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let info = Bundle.main.infoDictionary
        #if canImport(UIKit)
        let hz = UIScreen.main.maximumFramesPerSecond
        #else
        let hz = 0
        #endif
        #if targetEnvironment(simulator)
        let simulator = true
        #else
        let simulator = false
        #endif
        return Report(version: info?["CFBundleShortVersionString"] as? String ?? "?", build: info?["CFBundleVersion"] as? String ?? "?",
                      machine: machine, os: ProcessInfo.processInfo.operatingSystemVersionString, maximumHz: hz, simulator: simulator,
                      summary: Summary(rows[...]), windows: windows, longestDisplayIntervals: slow)
    }
}

private func rounded(_ n: Double) -> Double { (n * 100).rounded() / 100 }
