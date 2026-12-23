import CoreGraphics
import Foundation

/// The original's picture sizes (720p and Full HD widths, 50…100 % of Full HD) plus the panel's own pixels, and an automatic choice.
enum GraphicsMode: String, CaseIterable, Identifiable {
    case auto, hd, full, native, custom
    var id: String { rawValue }
    var label: String { self == .hd ? "720p" : self == .full ? "Full HD" : self == .native ? "Native" : self == .auto ? tr("Автоматически") : "" }
}
/// Picks the largest picture whose measured GPU time leaves room for 60 frames a second.
final class Resolution {
    struct Stat: Codable { var width: Int, height: Int, median: Double, p95: Double, fps: Double, frames: Int }
    static let budget = 1000.0 / 60
    /// widths the automatic mode moves between
    private static let steps = [960, 1104, 1216, 1280, 1408, 1536, 1728, 1920]
    private let d = UserDefaults.standard
    private(set) var stats: [String: Stat]
    var mode: GraphicsMode { didSet { d.set(mode.rawValue, forKey: "graphics.mode"); if mode == .auto && oldValue != .auto { ceiling = Int.max }; restart() } }
    /// used by `.custom`
    var percent: Int { didSet { d.set(percent, forKey: "graphics.percent"); restart() } }
    private var auto: Int { didSet { d.set(auto, forKey: "graphics.auto") } }
    /// smallest size that proved too slow on this phone; choosing Auto again clears it
    private var ceiling: Int { didSet { d.set(ceiling, forKey: "graphics.ceiling") } }
    private var panel = CGSize(width: 2532, height: 1170)
    private var gpu: [Double] = [], gaps: [Double] = [], skip = 30

    init() {
        mode = GraphicsMode(rawValue: d.string(forKey: "graphics.mode") ?? "") ?? .auto
        percent = d.object(forKey: "graphics.percent") as? Int ?? 63
        let a = d.integer(forKey: "graphics.auto"); auto = a > 0 ? a : 1216
        let c = d.integer(forKey: "graphics.ceiling"); ceiling = c > 0 ? c : Int.max
        stats = (d.data(forKey: "graphics.stats").flatMap { try? JSONDecoder().decode([String: Stat].self, from: $0) }) ?? [:]
    }
    func setPanel(_ s: CGSize) { panel = CGSize(width: max(s.width, s.height), height: min(s.width, s.height)) }
    private var ladder: [Int] { let n = Int(panel.width); return Self.steps.filter { $0 < n } + [n] }
    var width: Int {
        let n = Int(panel.width)
        switch mode {
        case .auto: return min(auto, n)
        case .hd: return min(1280, n)
        case .full: return min(1920, n)
        case .native: return n
        case .custom: return min(Int((Double(percent) * 1.2).rounded()) * 16, n)
        }
    }
    var size: (Int, Int) { let w = width; return (w, max(1, Int((Double(w) * panel.height / panel.width).rounded()))) }
    /// position of the render scale slider
    var shownPercent: Int { max(50, min(100, Int((Double(width) / 19.2).rounded()))) }

    func restart() { gpu.removeAll(keepingCapacity: true); gaps.removeAll(keepingCapacity: true); skip = 30 }
    /// one finished frame at the current size; returns true when the picture should change size
    func record(gpuMs: Double, gap: Double, limit: Double) -> Bool {
        if skip > 0 { skip -= 1; return false }
        gpu.append(gpuMs); if gap > 0 && gap < 250 { gaps.append(gap) }
        // clearly too slow: do not wait for the full window
        let early = gpu.count == 30 && gpu.sorted()[15] > Self.budget
        guard gpu.count >= 180 || early else { return false }
        let s = gpu.sorted(), (w, h) = size, median = s[s.count / 2], p95 = s[Int(Double(s.count) * 0.95)]
        let mean = gaps.isEmpty ? 0 : gaps.reduce(0, +) / Double(gaps.count)
        stats["\(w)x\(h)"] = Stat(width: w, height: h, median: median, p95: p95, fps: mean > 0 ? 1000 / mean : 0, frames: s.count)
        if let j = try? JSONEncoder().encode(stats) { d.set(j, forKey: "graphics.stats") }
        gpu.removeAll(keepingCapacity: true)
        guard mode == .auto, let i = ladder.lastIndex(where: { $0 <= width }) else { gaps.removeAll(keepingCapacity: true); return false }
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        // late frames count only when the GPU is busy enough to be the cause
        let slot = max(Self.budget, limit > 0 ? 1000 / limit : 0), late = gaps.isEmpty ? 0 : Double(gaps.filter { $0 > slot * 1.4 }.count) / Double(gaps.count)
        let slow = p95 > Self.budget || (late > 0.05 && median > Self.budget * 0.6)
        gaps.removeAll(keepingCapacity: true)
        if slow || hot {
            guard i > 0 else { return false }
            if slow && !hot { ceiling = min(ceiling, ladder[i]) }
            auto = ladder[i - 1]; skip = 30; return true
        }
        guard i + 1 < ladder.count, ladder[i + 1] < ceiling else { return false }
        // A lightly loaded phone GPU lowers its clock, so its time overstates the cost: try the next size when it is plausible and fall back if it is not held.
        let next = p95 * pow(Double(ladder[i + 1]) / Double(ladder[i]), 2)
        if next < Self.budget * 1.2 { auto = ladder[i + 1]; skip = 30; return true }
        return false
    }
    var current: Stat? { let (w, h) = size; return stats["\(w)x\(h)"] }
}
