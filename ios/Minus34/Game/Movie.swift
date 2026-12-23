import AVFoundation
import CoreVideo
import Metal

/// "Record run": every simulation step is logged, the drive is replayed afterwards and rendered to a clean 1080p30 MP4 with stereo sound.
final class Movie: ObservableObject {
    static let width = 1920, height = 1080, fps = 30, ticksPerFrame = 4, block = 800, rate = 48000
    /// settings that may change while driving
    struct View: Equatable { var seat: DriverCamera, lens: Game.SpeedLens, surface: Double, exhaust: Double, motor: Double, volume: Double }
    struct Tick { var input: CarInput, wipe: Bool, yaw: Double, pitch: Double, roll: Double, view: Int32 }
    /// a stretch of music: ticks first..<last play `file` from `offset`
    struct Cue { var first: Int, last: Int, file: URL, offset: Double, volume: Double, tuning: RadioTuning, bypass: Bool }
    struct Log { var ticks: [Tick] = [], views: [View] = [], cues: [Cue] = [] }
    enum Panel: Equatable { case closed, preparing, exporting(Int, Int, Int), assembling, done(URL, Double, Double), failed(Bool) }

    @Published private(set) var writing = false
    @Published private(set) var seconds = 0
    @Published var panel = Panel.closed
    @Published private(set) var cancelling = false
    @Published private(set) var last: Panel?
    @Published private(set) var retry = false
    /// everything since the start line; replaying it gives the present state
    private(set) var log = Log()
    private var first: Int?, end = 0, tape: (log: Log, first: Int)?, wiped = false
    private let lock = NSLock(); private var stopFlag = false
    var aborted: Bool { lock.lock(); defer { lock.unlock() }; return stopFlag }

    var waiting: Bool { writing && first == nil }
    var active: Bool { writing && first != nil }
    var busy: Bool { switch panel { case .preparing, .exporting, .assembling: return true; default: return false } }
    var clock: String { let s = tape.map { ($0.log.ticks.count - $0.first) / 120 } ?? seconds; return String(format: "%d:%02d", s / 60, s % 60) }

    // MARK: recording
    func newRun() { log = Log(); wiped = false; if !waiting { first = nil; writing = false } }
    func routeChanged() { log = Log(); tape = nil; retry = false }
    func start() { tape = nil; retry = false; first = nil; seconds = 0; writing = true }
    /// true when there is something to export
    func stop() -> Bool {
        guard writing else { return false }
        writing = false
        guard let f = first, end > f else { return false }
        var l = log; l.ticks.removeSubrange(end...); tape = (l, f); retry = true
        return true
    }
    func wipe() { wiped = true }
    func add(_ input: CarInput, yaw: Double, pitch: Double, roll: Double, view: View, running: Bool, radio: (file: URL, at: Double, volume: Double, tuning: RadioTuning, bypass: Bool)?) {
        if log.views.last != view { log.views.append(view) }
        let n = log.ticks.count
        if writing && first == nil { first = n }
        log.ticks.append(Tick(input: input, wipe: wiped, yaw: yaw, pitch: pitch, roll: roll, view: Int32(log.views.count - 1))); wiped = false
        if let r = radio {
            if let c = log.cues.last, c.last == n, c.file == r.file, c.volume == r.volume, c.tuning == r.tuning, c.bypass == r.bypass, abs(c.offset + Double(n - c.first) / 120 - r.at) < 0.2 { log.cues[log.cues.count - 1].last = n + 1 }
            else { log.cues.append(Cue(first: n, last: n + 1, file: r.file, offset: r.at, volume: r.volume, tuning: r.tuning, bypass: r.bypass)) }
        }
        if writing && running { end = n + 1; let s = (end - first!) / 120; if s != seconds { seconds = s } }
    }

    // MARK: export
    func cancel() { lock.lock(); stopFlag = true; lock.unlock(); cancelling = true }
    /// `restore` runs on the main thread once the car is back where it was
    func export(_ d: Drive, gpu: GPU, sounds: URL, apply: @escaping (View) -> Void, restore: @escaping () -> Void) {
        guard !busy, let t = tape else { return }
        lock.lock(); stopFlag = false; lock.unlock(); cancelling = false; panel = .preparing
        let live = log
        DispatchQueue.global(qos: .userInitiated).async {
            var result = Panel.failed(false)
            do { result = try self.write(t.log, t.first, d, gpu, sounds, apply) }
            catch { result = .failed(self.aborted); if !self.aborted { NSLog("Export: %@", "\(error)") } }
            // bring the simulation back to the moment of the pause
            d.reset(metres: 0); Self.run(d, live, 0, live.ticks.count)
            DispatchQueue.main.async {
                if case .done = result { self.last = result; self.tape = nil; self.retry = false }
                self.cancelling = false; self.panel = result; restore()
            }
        }
    }
    private static func run(_ d: Drive, _ l: Log, _ from: Int, _ to: Int) {
        guard from < to else { return }
        for i in from..<to {
            let t = l.ticks[i]; d.frame.userYaw = t.yaw; d.frame.lookUp = t.pitch; d.frame.userRoll = t.roll
            if t.wipe { _ = d.frame.glass.wipe(d.car.t) }
            d.tick(t.input)
        }
    }
    private struct Fault: Error { let text: String }
    private func write(_ log: Log, _ first: Int, _ d: Drive, _ gpu: GPU, _ soundFolder: URL, _ apply: (View) -> Void) throws -> Panel {
        let count = log.ticks.count - first, frames = (count + Self.ticksPerFrame - 1) / Self.ticksPerFrame, total = Double(frames) / Double(Self.fps)
        let stamp = DateFormatter(); stamp.locale = Locale(identifier: "en_US_POSIX"); stamp.dateFormat = "yyyy-MM-dd-HH-mm-ss"
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("movies")
        try? FileManager.default.removeItem(at: folder); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("Minus-34-" + stamp.string(from: Date()) + ".mp4")
        let w = try AVAssetWriter(outputURL: url, fileType: .mp4); w.shouldOptimizeForNetworkUse = true
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Self.width, AVVideoHeightKey: Self.height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 34_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel, AVVideoMaxKeyFrameIntervalKey: 2 * Self.fps, AVVideoExpectedSourceFrameRateKey: Self.fps]])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000])
        video.expectsMediaDataInRealTime = true; audio.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Self.width, kCVPixelBufferHeightKey as String: Self.height,
            kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]])
        w.add(video); w.add(audio)
        guard w.startWriting() else { throw w.error ?? Fault(text: "writer") }
        var finished = false
        defer { if !finished { w.cancelWriting(); try? FileManager.default.removeItem(at: url) } }
        w.startSession(atSourceTime: .zero)
        var cache: CVMetalTextureCache?; CVMetalTextureCacheCreate(nil, nil, gpu.device, nil, &cache)
        guard let cache, let pool = adaptor.pixelBufferPool else { throw Fault(text: "pool") }

        let mix = MovieSound(soundFolder, log.cues, first: first, ticks: count)
        let samples = d.frame.cabin.samples; d.frame.cabin.samples = 4
        defer { d.frame.cabin.samples = samples }
        d.reset(metres: 0); Self.run(d, log, 0, first)
        d.frame.resize(Self.width, Self.height)
        var shown: Int32 = -1, view = log.views[0]
        // the writer may want one track further ahead than the other, so both queue up here
        var pictures: [(CVPixelBuffer, CMTime)] = [], sounds: [CMSampleBuffer] = []
        func feed(_ room: Int) throws {
            while true {
                if aborted { throw CancellationError() }
                if w.status != .writing { throw w.error ?? Fault(text: "encoder") }
                while let p = pictures.first, video.isReadyForMoreMediaData { guard adaptor.append(p.0, withPresentationTime: p.1) else { throw w.error ?? Fault(text: "video") }; pictures.removeFirst() }
                while let a = sounds.first, audio.isReadyForMoreMediaData { guard audio.append(a) else { throw w.error ?? Fault(text: "audio") }; sounds.removeFirst() }
                if pictures.count <= room && sounds.count <= room * 8 { return }
                usleep(1500)
            }
        }
        for i in 0..<frames {
            if aborted { throw CancellationError() }
            try autoreleasepool {
                let from = i * Self.ticksPerFrame, to = min(from + Self.ticksPerFrame, count)
                var states: [SoundState] = [], base = from
                while base < to {
                    let stop = min(base + 2, to)
                    for j in base..<stop where log.ticks[first + j].view != shown { shown = log.ticks[first + j].view; view = log.views[Int(shown)]; apply(view) }
                    Self.run(d, log, first + base, first + stop)
                    var s = driveSound(d.car, glass: d.frame.glass, seed: d.road.seed, endless: d.road.mode == .rally, surface: view.surface / 100, exhaust: view.exhaust / 100, reset: base == 0)
                    s.mix.engineLevel = view.motor; s.serial = base / 2 + 1
                    states.append(s); base = stop
                }
                var pixel: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixel)
                guard let pixel else { throw Fault(text: "buffer") }
                var ref: CVMetalTexture?
                CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixel, [kCVMetalTextureUsage as String: MTLTextureUsage.renderTarget.rawValue] as CFDictionary, .bgra8Unorm, Self.width, Self.height, 0, &ref)
                guard let ref, let target = CVMetalTextureGetTexture(ref) else { throw Fault(text: "texture") }
                gpu.gate.wait(); defer { gpu.gate.signal() }
                guard let cb = gpu.queue.makeCommandBuffer() else { throw Fault(text: "queue") }
                gpu.nextFrame(); let m = d.sample(1); d.frame.draw(cb, st: m.now, prior: m.prior, out: target)
                cb.commit(); cb.waitUntilCompleted()
                if let e = cb.error { throw e }
                pictures.append((pixel, CMTime(value: Int64(i), timescale: Int32(Self.fps))))
                for b in 0..<2 { sounds.append(try mix.next(b < states.count ? states[b] : nil, volume: view.volume / 100)) }
                try feed(8)
            }
            if i % 3 == 0 || i == frames - 1 { let n = i + 1; DispatchQueue.main.async { if self.busy { self.panel = n == frames ? .assembling : .exporting(n * 100 / frames, n / Self.fps, frames / Self.fps) } } }
        }
        try feed(0)
        video.markAsFinished(); audio.markAsFinished()
        w.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: Int32(Self.fps)))
        let done = DispatchSemaphore(value: 0); w.finishWriting { done.signal() }; done.wait()
        if aborted { throw CancellationError() }
        guard w.status == .completed else { throw w.error ?? Fault(text: "file") }
        finished = true
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return .done(url, total, Double(size) / 1e6)
    }
}
/// The sound track, 1/60 s at a time: the same synthesiser from a clean start plus the car stereo.
private final class MovieSound {
    private let synth: StraightSix, cues: [Movie.Cue], first: Int, active: Int
    private let l = FBuf.allocate(capacity: Movie.block), r = FBuf.allocate(capacity: Movie.block)
    private var at = 0, state = SoundState(), format: CMAudioFormatDescription?
    // stereo
    private var cue = 0, cabin: CabinAcoustics?, file: AVAudioFile?, converter: AVAudioConverter?, opened: URL?, wait: ([Float], [Float]) = ([], []), used = 0
    init(_ folder: URL, _ cues: [Movie.Cue], first: Int, ticks: Int) {
        synth = AudioHost.makeSynth(folder); self.cues = cues; self.first = first; active = ticks * 400
        var d = AudioStreamBasicDescription(mSampleRate: Double(Movie.rate), mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &d, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
    }
    deinit { l.deallocate(); r.deallocate() }
    func next(_ s: SoundState?, volume: Double) throws -> CMSampleBuffer {
        let n = Movie.block
        if let s, at < active {
            state = s; synth.render(l, r, n, &state)
            for i in 0..<n { let p = at + i, g = Float(volume * max(0, min(1, Double(p) / 384, Double(active - 1 - p) / 384))); l[i] *= g; r[i] *= g }
        } else { for i in 0..<n { l[i] = 0; r[i] = 0 } }
        music(at, n)
        var out = [Float](repeating: 0, count: n * 2); for i in 0..<n { out[2 * i] = l[i]; out[2 * i + 1] = r[i] }
        var block: CMBlockBuffer?, sample: CMSampleBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: n * 8, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: n * 8, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: out, blockBuffer: block!, offsetIntoDestination: 0, dataLength: n * 8)
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format!, sampleCount: n, presentationTimeStamp: CMTime(value: Int64(at), timescale: Int32(Movie.rate)), packetDescriptions: nil, sampleBufferOut: &sample)
        at += n
        guard let sample else { throw CocoaError(.fileWriteUnknown) }
        return sample
    }
    private func ceiling(_ x: Float) -> Float { abs(x) < 0.9 ? x : (x < 0 ? -1 : 1) * (0.9 + 0.095 * tanh((abs(x) - 0.9) / 0.095)) }
    private func music(_ start: Int, _ n: Int) {
        var p = start; let limit = min(start + n, active)
        while p < limit, cue < cues.count {
            let c = cues[cue], a = max(0, (c.first - first) * 400), b = (c.last - first) * 400
            if p >= b { cue += 1; cabin = nil; continue }
            if a >= limit { return }
            p = max(p, a)
            if cabin == nil { open(c, Double(max(0, first - c.first)) / 120) }
            let stop = min(b, limit)
            while p < stop {
                if used == wait.0.count { fill() }
                let g = Float(min(1, Double(p - a) / 288, Double(b - 1 - p) / 288)), i = p - start
                l[i] = ceiling(l[i] + wait.0[used] * g); r[i] = ceiling(r[i] + wait.1[used] * g); used += 1; p += 1
            }
        }
    }
    private func open(_ c: Movie.Cue, _ late: Double) {
        let m = CabinAcoustics(Double(Movie.rate)); m.tune(c.tuning, bypass: c.bypass); m.volume(c.volume); cabin = m; wait = ([], []); used = 0
        if opened != c.file { opened = c.file; file = try? AVAudioFile(forReading: c.file) }
        converter = file.flatMap { AVAudioConverter(from: $0.processingFormat, to: AVAudioFormat(standardFormatWithSampleRate: Double(Movie.rate), channels: 2)!) }
        // a short run-up lets the filters and the reflections settle
        let from = c.offset + late, run = min(0.18, from), blocks = Int(run * Double(Movie.rate)) / 128
        if let f = file { f.framePosition = max(0, min(f.length, AVAudioFramePosition((from - Double(blocks * 128) / Double(Movie.rate)) * f.processingFormat.sampleRate))) }
        for _ in 0..<blocks { fill() }
        used = wait.0.count
    }
    private var raw: ([Float], [Float]) = ([], [])
    private func fill() {
        while raw.0.count < 128 {
            guard let f = file, let c = converter, let out = AVAudioPCMBuffer(pcmFormat: c.outputFormat, frameCapacity: 4096) else { break }
            var e: NSError?
            _ = c.convert(to: out, error: &e) { n, status in
                guard f.framePosition < f.length, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n), (try? f.read(into: b, frameCount: n)) != nil, b.frameLength > 0 else { status.pointee = .endOfStream; return nil }
                status.pointee = .haveData; return b
            }
            let k = Int(out.frameLength); if k == 0 { break }
            let d = out.floatChannelData!; raw.0 += UnsafeBufferPointer(start: d[0], count: k); raw.1 += UnsafeBufferPointer(start: d[1], count: k)
        }
        while raw.0.count < 128 { raw.0.append(0); raw.1.append(0) }
        var a = Array(raw.0.prefix(128)), b = Array(raw.1.prefix(128)); raw.0.removeFirst(128); raw.1.removeFirst(128)
        a.withUnsafeMutableBufferPointer { x in b.withUnsafeMutableBufferPointer { y in cabin!.process(x.baseAddress!, y.baseAddress!) } }
        wait = (a, b); used = 0
    }
}
