import AVFoundation
import Combine
import Foundation

/// The Pioneer: a playlist of the driver's own files played through the cabin acoustics.
final class RadioDeck: ObservableObject {
    struct Track: Codable, Identifiable, Equatable { var id: String, name: String, file: String, order: Double }
    @Published private(set) var list: [Track] = []
    @Published private(set) var index = -1
    @Published private(set) var playing = false
    @Published private(set) var broken = false
    @Published var notice = ""
    @Published private(set) var position = 0.0
    @Published private(set) var duration = 0.0
    @Published private(set) var level = 0
    @Published private(set) var crest = 0
    @Published private(set) var shake = 0.0
    @Published var gain: Double { didSet { UserDefaults.standard.set(gain, forKey: "mvh.volume"); push() } }
    @Published var tuning = RadioTuning() { didSet { push() } }
    @Published private(set) var preset: RadioTuning?
    @Published var bypass = false { didSet { push() } }
    private(set) var muted = false, master = 0.8
    private let host: AudioHost, folder: URL, queue = DispatchQueue(label: "pioneer", qos: .userInitiated)
    private var meter = RadioMeter(), ticket = 0, base = 0.0
    // decoder (only touched on `queue`)
    private var file: AVAudioFile?, converter: AVAudioConverter?, finished = false
    @Published private var ended = false
    static let extensions = ["mp3", "wav", "flac", "m4a", "ogg", "opus", "aac", "webm", "oga", "aif", "aiff", "caf"]

    init(host: AudioHost) {
        self.host = host
        let d = UserDefaults.standard
        gain = d.object(forKey: "mvh.volume") as? Double ?? 45
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pioneer")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let j = d.data(forKey: "mvh.sound.driver.v1"), let p = try? JSONDecoder().decode(RadioTuning.self, from: j) { preset = p; tuning = p }
        if let j = try? Data(contentsOf: folder.appendingPathComponent("list.json")), let l = try? JSONDecoder().decode([Track].self, from: j) {
            list = l.filter { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.file).path) }
            if !list.isEmpty { let c = d.string(forKey: "mvh.current"); select(max(0, list.firstIndex { $0.id == c } ?? 0), go: false) }
        }
        push()
    }
    var current: Track? { list.indices.contains(index) ? list[index] : nil }
    var display: String { broken ? "FILE ERROR" : current?.name.uppercased() ?? "--FRONT  USB--" }
    /// what is sounding right now, for the run recorder
    var sounding: (file: URL, at: Double, volume: Double, tuning: RadioTuning, bypass: Bool)? {
        guard playing, let t = current else { return nil }
        return (folder.appendingPathComponent(t.file), base + Double(host.ring.consumed) / AudioHost.fs, muted ? 0 : master * gain / 100, tuning, bypass)
    }
    private func store() { if let j = try? JSONEncoder().encode(list) { try? j.write(to: folder.appendingPathComponent("list.json"), options: .atomic) } }
    private func push() { host.radio(on: playing, volume: muted ? 0 : master * gain / 100, tuning: tuning, bypass: bypass) }
    func mix(muted m: Bool, master v: Double) { if m != muted || v != master { muted = m; master = v; push(); objectWillChange.send() } }

    // MARK: transport
    func select(_ i: Int, go: Bool) {
        ticket += 1; playing = false; broken = false; notice = ""; index = i; base = 0; position = 0; duration = 0; push(); host.ring.clear()
        guard let t = current else { queue.async { self.file = nil }; return }
        UserDefaults.standard.set(t.id, forKey: "mvh.current")
        let url = folder.appendingPathComponent(t.file), k = ticket
        queue.async {
            let f = try? AVAudioFile(forReading: url)
            let c = f.flatMap { AVAudioConverter(from: $0.processingFormat, to: AVAudioFormat(standardFormatWithSampleRate: AudioHost.fs, channels: 2)!) }
            self.file = f; self.converter = c; self.finished = false
            let len = f.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
            DispatchQueue.main.async {
                guard k == self.ticket else { return }
                self.duration = len; self.ended = false
                if f == nil || c == nil { self.broken = true; self.playing = false; self.notice = Lang.radio("badFile").replacingOccurrences(of: "{0}", with: t.name); self.push() }
            }
        }
        if go { play() }
    }
    func play() {
        guard current != nil else { return }
        host.stopEntry(); host.resume(); playing = true; pump(); push()
    }
    func pause() { if playing { playing = false; push() } }
    func toggle() { if playing { pause() } else if broken { select(index, go: true) } else { play() } }
    func step(_ d: Int) { if !list.isEmpty { select((index + d + list.count) % list.count, go: true) } }
    func seek(_ f: Double) {
        guard duration > 0 else { return }
        base = duration * f; position = base; ended = false
        let at = base
        queue.async {
            guard let f = self.file else { return }
            f.framePosition = min(f.length, AVAudioFramePosition(at * f.processingFormat.sampleRate)); self.converter?.reset(); self.finished = false
            self.host.ring.clear()
        }
        pump()
    }
    /// keeps about two seconds decoded ahead
    private func pump() {
        queue.async {
            guard let f = self.file, let c = self.converter else { return }
            while !self.finished && self.host.ring.filled < 96000 {
                let out = AVAudioPCMBuffer(pcmFormat: c.outputFormat, frameCapacity: 8192)!
                var error: NSError?, empty = false
                let r = c.convert(to: out, error: &error) { n, status in
                    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)!
                    if f.framePosition >= f.length || (try? f.read(into: b, frameCount: n)) == nil || b.frameLength == 0 { empty = true; status.pointee = .endOfStream; return nil }
                    status.pointee = .haveData; return b
                }
                if out.frameLength > 0, let d = out.floatChannelData { self.host.ring.write(d[0], d[1], Int(out.frameLength)) }
                if r == .endOfStream || r == .error || (empty && out.frameLength == 0) { self.finished = true; DispatchQueue.main.async { self.ended = true } }
            }
        }
    }
    /// called about thirty times a second
    func tick(now: Double, rattle: Bool) {
        let (samples, vibration) = host.radioProbe(), live = playing && !muted && master > 0 && gain > 0
        meter.update(samples, active: live, now: now)
        if level != meter.level { level = meter.level }
        if crest != meter.peak { crest = meter.peak }
        let s = rattle && live && !bypass && tuning.sub > 0 && tuning.rattle > 0 ? max(shake * 0.65, min(1, vibration * 10)) : 0
        if abs(s - shake) > 0.004 { shake = s }
        guard playing else { return }
        pump()
        let p = min(max(duration, 0), base + Double(host.ring.consumed) / AudioHost.fs)
        if abs(p - position) >= 0.25 { position = p }
        if ended && host.ring.filled < 128 { ended = false; step(1) }
    }

    // MARK: playlist
    func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let good = urls.filter { Self.extensions.contains($0.pathExtension.lowercased()) }
        guard !good.isEmpty else { notice = Lang.radio("choose"); return }
        notice = ""
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var addedAny = false
        for url in good {
            let open = url.startAccessingSecurityScopedResource()
            defer { if open { url.stopAccessingSecurityScopedResource() } }
            let ext = url.pathExtension.isEmpty ? "mp3" : url.pathExtension.lowercased()
            let name = UUID().uuidString + "." + ext
            let to = folder.appendingPathComponent(name)
            var copyErr: Error?
            do {
                try fm.copyItem(at: url, to: to)
            } catch {
                var coordErr: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordErr) { src in
                    do { try fm.copyItem(at: src, to: to) } catch { copyErr = error }
                }
                if copyErr == nil, let coordErr { copyErr = coordErr }
                if !fm.fileExists(atPath: to.path) { copyErr = copyErr ?? error }
            }
            if copyErr != nil || !fm.fileExists(atPath: to.path) {
                try? fm.removeItem(at: to)
                notice = Lang.radio("noSpace")
                continue
            }
            let size = (try? fm.attributesOfItem(atPath: to.path)[.size] as? NSNumber)?.intValue ?? 0
            if size == 0 {
                try? fm.removeItem(at: to)
                notice = Lang.radio("badFile").replacingOccurrences(of: "{0}", with: url.lastPathComponent)
                continue
            }
            let id = "\(url.lastPathComponent)|\(size)"
            if let existing = list.firstIndex(where: { $0.id == id }) {
                try? fm.removeItem(at: to)
                if !playing { select(existing, go: true) }
                continue
            }
            let t = Track(id: id, name: Self.title(to, original: url), file: name, order: Date().timeIntervalSince1970)
            list.append(t); store()
            addedAny = true
            if !playing { select(list.count - 1, go: true) }
        }
        if addedAny { notice = "" }
    }
    func hasTrack(id: String) -> Bool { list.contains(where: { $0.id == id }) }
    @discardableResult
    func addTrack(from localURL: URL, id: String, title: String) -> Bool {
        if let existing = list.firstIndex(where: { $0.id == id }) {
            if !playing { select(existing, go: true) }
            return true
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = localURL.pathExtension.isEmpty ? "m4a" : localURL.pathExtension.lowercased()
        let name = UUID().uuidString + "." + ext
        let to = folder.appendingPathComponent(name)
        do {
            try fm.copyItem(at: localURL, to: to)
        } catch {
            notice = Lang.radio("noSpace")
            return false
        }
        let cleanTitle = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(250))
        let t = Track(id: id, name: cleanTitle.isEmpty ? "Track" : cleanTitle, file: name, order: Date().timeIntervalSince1970)
        list.append(t); store()
        notice = ""
        if !playing { select(list.count - 1, go: true) }
        return true
    }
    func remove(_ i: Int) {
        guard list.indices.contains(i) else { return }
        let was = playing, t = list.remove(at: i)
        if i == index { select(min(i, list.count - 1), go: was && !list.isEmpty) } else if i < index { index -= 1 }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(t.file)); store()
    }
    private static func title(_ url: URL, original: URL) -> String {
        let n = original.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
        guard url.pathExtension.lowercased() == "mp3" else { return n }
        let meta = AVURLAsset(url: url).commonMetadata
        func text(_ k: AVMetadataKey) -> String? { AVMetadataItem.metadataItems(from: meta, withKey: k, keySpace: .common).first?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let song = text(.commonKeyTitle), !song.isEmpty else { return n }
        return String([text(.commonKeyArtist) ?? "", song].filter { !$0.isEmpty }.joined(separator: " — ").prefix(250))
    }
    // MARK: sound profile
    func keepPreset() { if let j = try? JSONEncoder().encode(tuning) { UserDefaults.standard.set(j, forKey: "mvh.sound.driver.v1"); preset = tuning } }
}
