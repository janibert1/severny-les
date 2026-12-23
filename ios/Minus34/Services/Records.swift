import Foundation
import Security

/// Drivers, their flags and their best results on this device.
final class DriverBook: ObservableObject {
    struct Row: Identifiable, Equatable { var rank: Int, name: String, country: String, score: Double, own: Bool, player: String?; var id: String { "\(rank)|\(player ?? name)" } }
    private let d = UserDefaults.standard
    /// nil before the first launch question, empty for a guest
    @Published private(set) var name: String?
    @Published private(set) var revision = 0
    private var names: [String] { get { d.stringArray(forKey: "driver.names") ?? [] } set { d.set(newValue, forKey: "driver.names") } }
    init() { name = d.string(forKey: "driver.name") }

    static func clean(_ s: String) -> String { String(s.precomposedStringWithCanonicalMapping.components(separatedBy: .controlCharacters).joined().split(separator: " ").joined(separator: " ").prefix(20)) }
    static func valid(_ s: String) -> Bool { s.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) || $0.properties.isEmojiPresentation } }
    func choose(_ n: String) { name = n; d.set(n, forKey: "driver.name"); if !n.isEmpty && !names.contains(n) { names.append(n) }; revision += 1 }
    var known: Bool { name.map { d.object(forKey: "driver.country." + $0) != nil } ?? false }
    func country(_ n: String? = nil) -> String { d.string(forKey: "driver.country." + (n ?? name ?? "")) ?? "" }
    func setCountry(_ c: String) { d.set(c, forKey: "driver.country." + (name ?? "")); revision += 1 }

    private func key(_ m: GameMode, _ assist: Bool, _ n: String?) -> String { "best.\(m.rawValue).\(assist ? 1 : 0).\(n ?? name ?? "")" }
    /// metres for the rally, seconds for the sprint
    func best(_ m: GameMode, assist: Bool, name n: String? = nil) -> Double? { let v = d.double(forKey: key(m, assist, n)); return v > 0 ? v : nil }
    @discardableResult func improve(_ m: GameMode, assist: Bool, _ v: Double) -> Bool {
        guard v > 0 else { return false }
        if let b = best(m, assist: assist), m == .rally ? v <= b : v >= b { return false }
        d.set(v, forKey: key(m, assist, nil)); revision += 1
        return true
    }
    func splits(assist: Bool) -> [Double]? { let a = d.array(forKey: "splits.\(assist ? 1 : 0).\(name ?? "")") as? [Double]; return a?.count == 5 ? a : nil }
    func saveSplits(_ s: [Double], assist: Bool) { if s.count == 5 { d.set(s, forKey: "splits.\(assist ? 1 : 0).\(name ?? "")") } }
    func local(_ m: GameMode) -> [Row] {
        let a = (names + [""]).compactMap { n -> (String, Double)? in
            let v = [true, false].compactMap { best(m, assist: $0, name: n) }
            guard let b = m == .rally ? v.max() : v.min() else { return nil }
            return (n, b)
        }.sorted { m == .rally ? $0.1 > $1.1 : $0.1 < $1.1 }
        return a.enumerated().map { Row(rank: $0.offset + 1, name: $0.element.0.isEmpty ? tr("Гость") : $0.element.0, country: country($0.element.0), score: $0.element.1, own: $0.element.0 == (name ?? ""), player: nil) }
    }
    // online identity: nothing is sent for a name unless its driver switched publishing on
    func consent(_ n: String) -> Bool { d.string(forKey: "ranks.share." + n) == "yes" }
    func setConsent(_ n: String, _ on: Bool) { if !n.isEmpty { d.set(on ? "yes" : "no", forKey: "ranks.share." + n); revision += 1 } }
    var playerId: String? { get { name.flatMap { $0.isEmpty ? nil : d.string(forKey: "ranks.id." + $0) } } }
    func setPlayer(_ id: String, _ n: String) { d.set(id, forKey: "ranks.id." + n) }
    func token(_ n: String) -> String {
        if let t = d.string(forKey: "ranks.key." + n), t.count == 64 { return t }
        var b = [UInt8](repeating: 0, count: 32); _ = SecRandomCopyBytes(kSecRandomDefault, 32, &b)
        let t = b.map { String(format: "%02x", $0) }.joined(); d.set(t, forKey: "ranks.key." + n); return t
    }
}

/// The driver's inputs, tick by tick, in the original's sprint proof format.
struct SprintTape {
    private(set) var bytes = Data([1]), count = 0, invalid = false
    private var last = 0, repeats = 0, previous = [0.0, 0.0, 0.0, 0.0]
    mutating func step(_ i: CarInput) {
        if invalid { return }
        if count >= 144_000 { invalid = true; return }
        let flags = UInt8((i.digital ? 1 : 0) | (i.assist ? 2 : 0))
        var tags: UInt8 = 0, extra: [Double] = []
        for (k, v) in [i.steer, i.throttle, i.brake, i.handbrake].enumerated() {
            guard v.isFinite, v <= 1, k == 0 ? v >= -1 && (!i.digital || v == v.rounded()) : v >= 0 else { invalid = true; return }
            if v.bitPattern == previous[k].bitPattern { continue }
            let code: UInt8 = v.bitPattern == 0 ? 1 : v == 1 ? 2 : 3
            tags |= code << (2 * UInt8(k)); if code == 3 { extra.append(v) }
            previous[k] = v
        }
        count += 1
        if last > 0 && tags == 0 && bytes[last + 2] == flags && repeats < 65535 { repeats += 1; bytes[last] = UInt8(repeats & 255); bytes[last + 1] = UInt8(repeats >> 8); return }
        if bytes.count + 4 + extra.count * 8 > 1_350_000 { invalid = true; return }
        last = bytes.count; repeats = 1
        bytes.append(contentsOf: [1, 0, flags, tags])
        for v in extra { withUnsafeBytes(of: v.bitPattern.littleEndian) { bytes.append(contentsOf: $0) } }
    }
    var encoded: String? { invalid || count == 0 ? nil : bytes.base64EncodedString() }
}

/// World ranking of the original game.
final class OnlineBoard {
    static let api = "https://minus34-records.minus34-rally.workers.dev/v1/"
    enum Failure: Error { case server, refused }
    static func request(_ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: api + path)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: body?["replay"] != nil ? 35 : 8.5)
        if let body { r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type"); r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        r.httpShouldHandleCookies = false
        let (d, resp) = try await URLSession.shared.data(for: r)
        guard let h = resp as? HTTPURLResponse, (200..<300).contains(h.statusCode), let o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw Failure.server }
        return o
    }
    struct Page { var rows: [DriverBook.Row], total: Int, offset: Int, own: DriverBook.Row? }
    static func list(_ mode: GameMode, offset: Int, near: Bool, player: String?) async throws -> Page {
        var q = "board?mode=\(mode.rawValue)&offset=\(offset)&limit=100"
        if let p = player?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { q += "&player=" + p + (near ? "&near=1" : "") }
        let o = try await request(q)
        guard let raw = o["rows"] as? [[String: Any]], let total = (o["total"] as? NSNumber)?.intValue else { throw Failure.server }
        func row(_ r: [String: Any]) -> DriverBook.Row? {
            guard let rank = (r["rank"] as? NSNumber)?.intValue, let score = (r["score"] as? NSNumber)?.doubleValue else { return nil }
            let id = r["playerId"] as? String
            return .init(rank: rank, name: r["who"] as? String ?? "", country: r["country"] as? String ?? "", score: mode == .sprint ? score / 1000 : score, own: player != nil && id == player, player: id)
        }
        return Page(rows: raw.compactMap(row), total: total, offset: (o["offset"] as? NSNumber)?.intValue ?? offset, own: (o["self"] as? [String: Any]).flatMap(row))
    }

    /// One ranked attempt; exists only for a driver who publishes records.
    final class Run {
        let mode: GameMode, name: String, book: DriverBook
        private var splits: [Int] = [], tape = SprintTape(), sent = 0, ended = false, bucket = 0
        private let started: Task<String?, Never>
        private var delivery: Task<Bool, Never>?
        private(set) var failed = false
        init?(_ mode: GameMode, _ book: DriverBook) {
            guard let n = book.name, !n.isEmpty, book.consent(n) else { return nil }
            self.mode = mode; name = n; self.book = book
            let token = book.token(n)
            started = Task {
                guard let o = try? await OnlineBoard.request("start", ["token": token, "mode": mode.rawValue]), let run = o["runId"] as? String, let id = o["playerId"] as? String else { return nil }
                await MainActor.run { book.setPlayer(id, n) }
                return run
            }
        }
        private func send(_ metres: Int, _ ms: Int, _ finished: Bool) {
            if ended || metres <= sent || ms < 1 { return }
            sent = metres; ended = finished
            var p: [String: Any] = ["token": book.token(name), "name": name, "country": book.country(name), "meters": metres, "timeMs": ms, "finished": finished, "splits": splits]
            if mode == .sprint { guard let r = tape.encoded else { failed = true; return }; p["replay"] = r }
            let before = delivery
            delivery = Task { [started, weak self] in
                _ = await before?.value
                guard let self, let run = await started.value, self.book.consent(self.name) else { await MainActor.run { self?.failed = true }; return false }
                p["runId"] = run
                let ok = ((try? await OnlineBoard.request("score", p))?["accepted"] as? NSNumber)?.boolValue ?? false
                await MainActor.run { self.failed = !ok; if !ok && self.sent == metres && !finished { self.sent = 0 } }
                return ok
            }
        }
        func progress(_ metres: Double, _ seconds: Double, force: Bool = false) {
            guard mode == .rally, metres >= 1 else { return }
            let b = Int(metres / 1000)
            if !force && b <= bucket { return }
            bucket = b; send(Int(metres), Int((seconds * 1000).rounded()), false)
        }
        func checkpoint(_ metres: Double, _ seconds: Double, _ input: CarInput) {
            guard mode == .sprint, !ended else { return }
            tape.step(input)
            if splits.count < 4 && metres >= Double(splits.count + 1) * 500 { splits.append(Int((seconds * 1000).rounded())) }
        }
        func finish(_ seconds: Double) {
            guard mode == .sprint, !ended, splits.count == 4 else { return }
            let ms = Int((seconds * 1000).rounded()); splits.append(ms); send(2500, ms, true)
        }
        func settle() async { _ = await delivery?.value }
    }
}
