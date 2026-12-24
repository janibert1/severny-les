import Combine
import Foundation
import Metal
import QuartzCore
import SwiftUI

struct HUDState: Equatable {
    var kmh = 0, gear = 1, rev = 0.0, metres = 0.0, time = 0.0, fill = 0.0, caption = ""
    var icon = "", mirrored = false, distance = "", advice = "", over = false, tint = Color.white
    var split: Double? = nil
}
final class HUDModel: ObservableObject { @Published var s = HUDState(); var splits = Splits() }

final class Game: ObservableObject {
    enum Mode { case loading, ready, run, pause, audio, seat, crash, done }
    enum Page { case menu, welcome, country, records }
    enum Sheet { case main, controls, touch, performance }
    let metrics = DrivingMetrics()
    private var tickStarted = 0.0, metricID: Int?
    @Published private(set) var mode = Mode.loading
    @Published var page = Page.menu
    @Published var sheet = Sheet.main
    @Published var languageOpen = false
    @Published var radioOpen = false
    @Published private(set) var progress = 0.0
    @Published private(set) var failure: String?
    @Published private(set) var toast = ""
    @Published private(set) var hint = 0        // increments to replay the Pioneer hint
    @Published private(set) var hintOn = false
    @Published private(set) var invite: String?
    @Published private(set) var fade = 1.0
    @Published private(set) var impact = false
    @Published private(set) var atGrid = false
    @Published private(set) var route = GameMode.rally
    @Published private(set) var end = (tag: "", total: "", text: "")
    @Published private(set) var showStatus = 0   // refreshes the picture size line
    let hud = HUDModel(), book = DriverBook(), controls = Controls(), resolution = Resolution(), haptics = HapticsManager(enabled: Game.pref("haptics", true)), movie = Movie()
    private(set) var audio: AudioHost!, radio: RadioDeck!, guide: SprintGuide?

    // settings
    private static let store = UserDefaults.standard
    private static func pref<T>(_ k: String, _ v: T) -> T { store.object(forKey: "m34." + k) as? T ?? v }
    private func keep(_ k: String, _ v: Any) { Self.store.set(v, forKey: "m34." + k) }
    @Published var steering = SteeringStyle(rawValue: Game.pref("steeringStyle", "Slider")) ?? .slider { didSet { keep("steeringStyle", steering.rawValue); controls.release(); controls.style = steering } }
    @Published var assist = Game.pref("assist", true) { didSet { keep("assist", assist); if started && mode != .ready { practice = true }; loadBest() } }
    @Published var showHUD = Game.pref("hud", true) { didSet { keep("hud", showHUD) } }
    @Published var frameLimit = Game.pref("fps", 60) { didSet { keep("fps", frameLimit); link?.preferredFrameRateRange = range; resolution.restart() } }
    @Published var cabinAA = Game.pref("cabinAA", 0) { didSet { keep("cabinAA", cabinAA); drive?.frame.cabin.samples = cabinAA; dirty = true; resolution.restart() } }
    @Published var volume = Game.pref("volume80", 80.0) { didSet { keep("volume80", volume); mix() } }
    @Published var surface = Game.pref("surface", 41.0) { didSet { keep("surface", surface) } }
    @Published var motor = Game.pref("engineLevel", 0.0) { didSet { keep("engineLevel", motor) } }
    @Published var exhaust = Game.pref("exhaust", 78.0) { didSet { keep("exhaust", exhaust) } }
    @Published var muted = Game.pref("mute", false) { didSet { keep("mute", muted); mix() } }
    @Published var hapticsOn = Game.pref("haptics", true) { didSet { keep("haptics", hapticsOn); haptics.setEnabled(hapticsOn) } }
    @Published var seat = DriverCamera() { didSet { keep("seat", [seat.lean, seat.shake, seat.focal, seat.x, seat.y, seat.forward, seat.pitch]); applySeat() } }
    @Published var lens = SpeedLens() { didSet { keep("lens", [lens.enabled ? 1 : 0, lens.start, lens.end, lens.wide]); applySeat() } }
    @Published var lensPreview: Double? { didSet { applySeat() } }
    struct SpeedLens: Equatable { var enabled = true, start = 75.0, end = 120.0, wide = 16.0 }

    // drawing
    weak var layer: CAMetalLayer?
    private var link: CADisplayLink?, gpu: GPU?, assets: Assets?, face: RadioFace?
    private(set) var drive: Drive?
    private var last = 0.0, titleLast = 0.0, carry = 0.0, dirty = true, mirrorAt = 0.0, crashDrawn = 0.0, meterAt = 0.0, lastPresent = 0.0
    private let paceLock = NSLock()
    private var paceInFlight = 0, paceGpuFreeAt = 0.0, paceGpuDur = 0.014, paceEncDur = 0.005
    private var returnMode = Mode.ready
    // run
    private var started = false, practice = false, previousBest: Double?, highWater = 0.0, savedAt = 0.0, online: OnlineBoard.Run?, soundReset = true, entering = false
    private var drag: (x: Double, y: Double, yaw: Double, pitch: Double)?, sense = HapticSense(), toastTask: DispatchWorkItem?, hintTask: DispatchWorkItem?, inviteTask: DispatchWorkItem?
    var debugThrottle: Double?
    // Auto Drive: `chrome` is whether the round buttons show while the driver only watches
    @Published private(set) var autopilot = false
    @Published private(set) var chrome = true
    private var pilot = AutoDriver(), takeover = Takeover(), hudBefore = true, chromeTask: DispatchWorkItem?, encore: DispatchWorkItem?

    init() {
        if let a = Self.store.array(forKey: "m34.seat") as? [Double], a.count == 7 { seat = DriverCamera(lean: a[0], shake: a[1], focal: a[2], x: a[3], y: a[4], forward: a[5], pitch: a[6]) }
        if let a = Self.store.array(forKey: "m34.lens") as? [Double], a.count == 4 { lens = SpeedLens(enabled: a[0] > 0, start: a[1], end: a[2], wide: a[3]) }
        controls.style = steering
        controls.onPause = { [weak self] in self?.pause() }
        controls.onRestart = { [weak self] in self?.restart(toGrid: true) }
        controls.onConfirm = { [weak self] in if self?.mode == .crash { self?.restart(toGrid: true) } }
        controls.onWipe = { [weak self] in self?.wipe() }
        page = book.name == nil ? .welcome : .menu
    }

    // MARK: start-up
    func load(_ layer: CAMetalLayer) {
        self.layer = layer
        guard gpu == nil, let device = MTLCreateSystemDefaultDevice() else { if gpu == nil { failure = "Metal" }; return }
        let g = GPU(device); gpu = g
        layer.device = device; layer.pixelFormat = .bgra8Unorm; layer.framebufferOnly = true; layer.maximumDrawableCount = 3; layer.contentsGravity = .resizeAspectFill
        audio = AudioHost(folder: Bundle.minus34); radio = RadioDeck(host: audio); audio.start(); mix()
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let a = try Assets(gpu: g, folder: Bundle.minus34) { p in DispatchQueue.main.async { self.progress = p * 0.9 } }
                Forest.configure(a.doc["forest"])
                let d = Self.build(.rally, UInt32.random(in: 0...UInt32.max), a)
                DispatchQueue.main.async {
                    self.assets = a; self.face = RadioFace(assets: a, glyphs: Lang.glyphs)
                    self.install(d, .rally); d.startTitle(); self.mode = .ready; self.startLink(); self.launchArguments()
                }
            } catch { DispatchQueue.main.async { self.failure = "\(error)" } }
        }
    }
    private static func build(_ m: GameMode, _ seed: UInt32, _ a: Assets) -> Drive {
        let road = RoadSystem(mode: m, seed: seed)
        return Drive(road: road, side: Roadside(road: road, sprintLampHeights: a.doc["forest"]["lampHeights"].ds), assets: a, language: Lang.code)
    }
    private func install(_ d: Drive, _ m: GameMode) {
        movie.routeChanged(); drive = d; route = m; guide = m == .sprint ? SprintGuide(d.road) : nil
        d.frame.reducedMotion = UIAccessibility.isReduceMotionEnabled; d.frame.cabin.samples = cabinAA
        applySeat(); loadBest(); dirty = true
    }
    private func applySeat() {
        guard let f = drive?.frame else { return }
        f.cabin.seat = seat; f.speedLens = (lens.enabled, lens.start, lens.end, min(lens.wide, seat.focal)); f.previewKmh = lensPreview; dirty = true
    }
    private var range: CAFrameRateRange { let f = Float(frameLimit == 0 ? 120 : frameLimit); return CAFrameRateRange(minimum: min(f, 30), maximum: f, preferred: f) }
    private func startLink() {
        let l = CADisplayLink(target: self, selector: #selector(tick(_:))); l.preferredFrameRateRange = range; l.add(to: .main, forMode: .common); link = l
    }

    // MARK: flow
    private func set(_ m: Mode) {
        metrics.split()
        mode = m; carry = 0; if m != .run { controls.release(); drag = nil; hideHints() }
        if m == .run { sheet = .main; lensPreview = nil; resolution.restart() }
        if m != .run && m != .crash { haptics.silence() }
        mix(); dirty = true
    }
    func choose(_ m: GameMode) {
        guard mode == .ready, page == .menu, movie.panel == .closed, let a = assets else { return }
        haptics.tap()
        if m == route, let d = drive { d.reset(); go(); return }
        mode = .loading; progress = 0.95
        gpu?.queue.makeCommandBuffer().map { $0.commit(); $0.waitUntilCompleted() }
        drive = nil
        let seed = UInt32.random(in: 0...UInt32.max)
        DispatchQueue.global(qos: .userInitiated).async {
            let d = Self.build(m, m == .sprint ? 0 : seed, a)
            DispatchQueue.main.async { self.install(d, m); self.go() }
        }
    }
    private func go() {
        newRun(); atGrid = true; entering = true; set(.run); refresh()
        if route == .rally, let i = Lang.invites.randomElement() {
            invite = i; inviteTask?.cancel()
            let t = DispatchWorkItem { [weak self] in self?.invite = nil }; inviteTask = t; DispatchQueue.main.asyncAfter(deadline: .now() + 7, execute: t)
        }
    }
    private func newRun() {
        guard let d = drive else { return }
        movie.newRun(); d.reset(metres: 0); d.frame.userYaw = 0; d.frame.lookUp = 0; d.frame.userRoll = 0
        started = false; practice = false; highWater = 0; savedAt = 0; online = nil; soundReset = true; impact = false; fade = 1; haptics.prepare()
        pilot = AutoDriver(); encore?.cancel(); if autopilot { unrank() }
        loadBest(); hud.splits.reset(route == .sprint ? book.splits(assist: assist) : nil); mirrorAt = 0; audio.stopEntry()
    }
    private func loadBest() { previousBest = book.best(route, assist: assist) }
    func restart(toGrid: Bool) {
        guard drive != nil, mode != .loading, movie.panel == .closed else { return }
        if movie.active { finishMovie(); return }
        saveDistance(force: true); if !toGrid { setAutopilot(false); toast = "" }; newRun()
        if toGrid { atGrid = true; set(.run); refresh(); showHint() } else { drive?.startTitle(); titleLast = 0; page = .menu; set(.ready); refreshTitleSeed() }
    }
    private func refreshTitleSeed() { fade = 1 }
    func pause() {
        switch mode {
        case .run: returnMode = .run; saveDistance(force: true); sheet = .main; set(.pause)
        case .ready: returnMode = .ready; sheet = .main; set(.pause)
        case .done: returnMode = .done; sheet = .main; set(.pause)
        case .pause: resume()
        case .audio, .seat: lensPreview = nil; set(.pause)
        default: break
        }
    }
    func resume() { if radioOpen { radioOpen = false }; set(returnMode); if returnMode == .ready { titleLast = 0 } }
    var fromTitle: Bool { returnMode == .ready }
    var fromFinish: Bool { returnMode == .done }
    func openAudio() { set(.audio) }
    func openSeat() { if returnMode == .ready { leaveTitle() }; set(.seat) }
    private func leaveTitle() { drive?.reset(metres: 18) }
    func openRadio() { if mode == .run { pause() }; radioOpen = true }
    func background() { if movie.busy { movie.cancel() }; if mode == .run { pause() }; radio?.pause(); saveDistance(force: true); audio?.suspend(); link?.isPaused = true }
    func foreground() { audio?.resume(); link?.isPaused = false; last = 0; titleLast = 0 }
    func say(_ s: String) {
        toast = s; toastTask?.cancel(); let t = DispatchWorkItem { [weak self] in self?.toast = "" }; toastTask = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.65, execute: t)
    }
    private func showHint() {
        guard showHUD, mode == .run, !autopilot else { return }
        hintOn = true; hint += 1; hintTask?.cancel()
        let t = DispatchWorkItem { [weak self] in self?.hintOn = false }; hintTask = t; DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: t)
    }
    private func hideHints() { hintTask?.cancel(); inviteTask?.cancel(); hintOn = false; invite = nil }
    func wipe() { if let d = drive, mode == .run { if d.frame.glass.wipe(d.car.t) { movie.wipe(); haptics.tap() } } }
    func languageChanged() { objectWillChange.send(); if mode == .run || mode == .pause { refresh() } }
    func resolutionChanged() { objectWillChange.send(); dirty = true }

    // MARK: looking around
    func look(_ dx: Double, _ dy: Double, _ w: Double, began: Bool) {
        if began { showChrome() }
        guard let f = drive?.frame, let c = drive?.car, [.run, .seat].contains(mode), !c.crashing, c.wakeAge >= 0.62 else { drag = nil; return }
        if began || drag == nil { drag = (0, 0, f.userYaw, f.lookUp) }
        f.userYaw = max(-0.8, min(0.68, drag!.yaw + dx * 1.78 / w)); f.lookUp = max(-0.36, min(0.235, drag!.pitch - dy * 1.16 / (w * 9 / 16))); dirty = true
    }
    func endLook() { drag = nil }

    // MARK: recorded run
    var canRecord: Bool { let m = mode == .pause ? returnMode : mode; return m == .ready || m == .run }
    func toggleMovie() {
        guard movie.panel == .closed else { return }
        if movie.writing { finishMovie(); return }
        let home = mode == .pause ? returnMode : mode
        guard home == .ready || home == .run else { return }
        movie.start()
        say(tr(home == .ready ? "Запись начнётся со стартом · V для отмены" : "Запись · V для завершения").components(separatedBy: " · ")[0]); objectWillChange.send()
    }
    private func finishMovie() {
        if movie.stop() { if mode == .run { pause() }; exportMovie() } else { say(tr("Запись отменена")) }
        objectWillChange.send()
    }
    func exportMovie() {
        guard let d = drive, let g = gpu else { return }
        let title = mode == .ready || (returnMode == .ready && mode == .pause)
        func view(_ v: Movie.View) { let f = d.frame; f.cabin.seat = v.seat; f.speedLens = (v.lens.enabled, v.lens.start, v.lens.end, min(v.lens.wide, v.seat.focal)) }
        d.frame.previewKmh = nil
        movie.export(d, gpu: g, sounds: Bundle.minus34, apply: view) { [weak self] in
            guard let self else { return }
            if title { d.startTitle() }
            self.applySeat(); self.mirrorAt = 0; self.dirty = true; self.carry = 0; self.refresh()
        }
    }
    func closeMovie() { if movie.busy { movie.cancel() } else { movie.panel = .closed; last = 0; dirty = true } }

    // MARK: auto drive
    /// May be switched at any moment of a run; from the grid it sets off at once, from the pause menu it carries on driving.
    func toggleAutopilot() {
        guard mode == .run || (mode == .pause && returnMode == .run) else { return }
        haptics.tap()
        setAutopilot(!autopilot)
        if autopilot && mode == .pause { resume() }
        refresh()
    }
    private func setAutopilot(_ on: Bool) {
        guard on != autopilot else { return }
        autopilot = on; pilot = AutoDriver(); takeover = Takeover(); controls.release()
        if on {
            hudBefore = showHUD; unrank(); haptics.silence(); hideHints(); showChrome()
            UIApplication.shared.isIdleTimerDisabled = true
        } else { encore?.cancel(); chromeTask?.cancel(); chrome = true; if hudBefore { showHUD = true } }
        say(tr(on ? "Автопилот · без рекорда" : "Автопилот выключен"))
    }
    /// a run Auto Drive has touched never counts, whoever finishes it
    private func unrank() { practice = true; online = nil }
    /// with the HUD off the buttons leave the windscreen too; a touch brings them back
    func showChrome() {
        chromeTask?.cancel(); chrome = true
        guard autopilot else { return }
        let t = DispatchWorkItem { [weak self] in if let self, self.autopilot { self.chrome = false } }
        chromeTask = t; DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: t)
    }
    /// nobody is holding the phone, so after a crash the drive starts over by itself
    private func scheduleEncore() {
        let t = DispatchWorkItem { [weak self] in if let self, self.autopilot, self.mode == .crash { self.restart(toGrid: true) } }
        encore?.cancel(); encore = t; DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: t)
    }

    // MARK: records
    private func saveDistance(force: Bool) {
        guard route == .rally, started, !practice else { return }
        let m = floor(highWater)
        if force || m >= savedAt + 100 { savedAt = m; if m > 0 { book.improve(.rally, assist: assist, m) } }
        if let c = drive?.car { online?.progress(highWater, c.t, force: force) }
    }

    // MARK: simulation
    private func step(_ manual: CarInput) {
        guard let d = drive else { return }
        let c = d.car, struck = c.crashing, f = d.frame
        var input = manual
        if autopilot && mode == .run {
            input = pilot.drive(c, d.road, Drive.step)
            if pilot.wantsWipe(f.glass, c.t), f.glass.wipe(c.t) { movie.wipe() }
        }
        movie.add(input, yaw: f.userYaw, pitch: f.lookUp, roll: f.userRoll, view: .init(seat: seat, lens: lens, surface: surface, exhaust: exhaust, motor: motor, volume: muted ? 0 : volume), running: mode == .run, radio: radio.sounding)
        if d.tick(input) { mirrorAt = 0; impact = false }
        if route == .sprint { online?.checkpoint(c.distance, c.t, input); if !c.crashing { hud.splits.cross(c.distance, c.t) } }
        highWater = max(highWater, c.distance); saveDistance(force: false)
        if c.crashing && !struck { impact = true; saveDistance(force: true); hideHints() }
        sense.step(c, wiperAge: c.t - f.glass.start, Drive.step)
        if route == .sprint && c.distance >= 2500 && !c.crashing { finish(); return }
        if autopilot && pilot.trapped { DispatchQueue.main.async { if self.autopilot && self.pilot.trapped && self.mode == .run { self.restart(toGrid: true) } } }
        if mode == .run && c.crashed && !c.recoverableHit && c.crashAge >= 1.08 { crash() }
    }
    private func finish() {
        guard let c = drive?.car else { return }
        let t = floor(c.t * 1000) / 1000; var record = false
        if !practice {
            record = book.improve(.sprint, assist: assist, t); online?.finish(c.t)
            if let s = hud.splits.full(c.t), record || book.splits(assist: assist) == nil { book.saveSplits(s, assist: assist) }
        }
        let best = book.best(.sprint, assist: assist)
        var parts = practice ? [tr("Тренировка · без рекорда")] : [tr("Рекорд {0}", clock(best ?? t))]
        parts.append(c.maxSlide > 1 ? tr("Занос {0}", Lang.unit(String(format: "%.1f", c.maxSlide), "м")) : tr("Без длинного заноса"))
        if c.bestAngle > 0.1 { parts.append(tr("Угол до {0}°", String(Int((c.bestAngle * 180 / .pi).rounded())))) }
        end = (tr(practice ? "Тренировка завершена" : record ? "Лучшее время" : "Финиш") + "  /  " + Lang.unit("2.5", "км"), clock(t), parts.joined(separator: "   ·   "))
        set(.done); if !autopilot { haptics.success() }
    }
    private func crash() {
        guard let c = drive?.car else { return }
        saveDistance(force: true)
        let time = "  /  " + clock(c.t)
        let text = route == .rally ? (floor(highWater) > (previousBest ?? 0) && !practice ? tr("Новый рекорд") + " · " + Lang.distance(highWater) : tr("Пройдено {0}", Lang.distance(highWater))) + time
            : tr("Пройдено {0} из {1}", String(Int(max(0, min(2500, c.distance)))), Lang.unit("2500", "м"))
        end = (text, tr("Удар в дерево"), ""); set(.crash)
        if autopilot { scheduleEncore() }
    }
    func refresh() {
        guard let d = drive else { return }
        let c = d.car, m = route == .rally ? max(0, c.distance) : max(0, min(2500, c.distance)), v = c.speed * 3.6
        var h = HUDState()
        h.kmh = Int(v.rounded()); h.gear = c.gear; h.rev = (min(1, c.rpm / 6750) * 100).rounded() / 100; h.metres = m; h.time = c.t
        h.fill = route == .rally ? m.truncatingRemainder(dividingBy: 1000) / 1000 : m / 2500
        if route == .rally {
            h.caption = practice ? tr(autopilot ? "Автопилот · без рекорда" : "Тренировка · без рекорда") : previousBest.map { highWater >= $0 + 1 ? tr("Новый рекорд") : tr("Рекорд {0}", Lang.distance($0)) } ?? tr("Бесконечное ралли")
            if let n = d.road.upcomingNote(m) {
                h.icon = n.direction == 0 ? SprintGuide.paths[.finish]! : n.speed > 60 ? "M9 29V24Q9 18 15 13L24 4M14 4H24V14" : SprintGuide.paths[.tight]!
                h.mirrored = n.direction < 0; h.over = n.direction != 0 && v > Double(n.speed) + 5
                h.advice = n.direction != 0 ? "~ " + Lang.unit(String(n.speed), "км/ч") : tr("Финиш")
                h.distance = m >= n.apex - 6 && n.direction != 0 ? tr(n.direction > 0 ? "Вправо" : "Влево") : Lang.unit(String(Int(ceil(max(0, n.apex - m)))), "м")
            }
        } else if let g = guide {
            let q = g.cue(m)
            h.icon = SprintGuide.paths[q.grade]!; h.mirrored = q.side < 0; h.over = q.side != 0 && v > Double(q.speed) + 5
            h.advice = q.side != 0 ? "≈ " + Lang.unit(String(q.speed), "км/ч") : tr("Финиш")
            h.distance = q.side != 0 && m >= q.start ? tr(q.side > 0 ? "Вправо" : "Влево") : Lang.unit(String(Int(ceil(max(0, q.start - m)))), "м")
            if q.grade == .tight || q.grade == .medium { h.tint = SprintGuide.colour(q.grade).0 }
        }
        if h != hud.s { hud.s = h }
    }

    // MARK: sound
    private func mix() { audio?.post(nil, level: mode == .run && !muted ? volume / 100 : 0); radio?.mix(muted: muted, master: volume / 100) }
    private func sendSound() {
        guard let d = drive, mode == .run else { return }
        var s = driveSound(d.car, glass: d.frame.glass, seed: d.road.seed, endless: route == .rally, surface: surface / 100, exhaust: exhaust / 100, reset: soundReset)
        s.mix.engineLevel = motor; soundReset = false
        audio.post(s, level: muted ? 0 : volume / 100)
    }

    // MARK: touch
    private func feel(_ c: CarState) {
        guard mode == .run || mode == .crash, !autopilot else { return }     // the phone may be lying on a table
        haptics.feed(HapticFrame(active: mode == .run && !atGrid && !c.crashing, speed: c.speed, rpm: c.rpm, gear: c.gear,
                                 rough: sense.rough, slip: sense.slip, snow: sense.snow, load: sense.load, brake: sense.brake, hand: sense.hand,
                                 hits: sense.hits, hit: sense.hit.rawValue, hitLevel: sense.hitLevel, strokes: sense.strokes))
    }

    // MARK: frame
    @objc private func tick(_ l: CADisplayLink) {
        tickStarted = CACurrentMediaTime()
        metricID = nil
        defer { metrics.update(metricID) { $0.tick = (CACurrentMediaTime() - tickStarted) * 1000 } }
        let now = l.timestamp, dt = last == 0 ? 0 : max(0, min(0.083, now - last)); last = now
        if now - meterAt >= 0.033 {
            meterAt = now; radio.tick(now: now, rattle: radioOpen)
            if face?.update(message: radio.display, playing: radio.playing, loaded: radio.current != nil, muted: muted, level: radio.level, peak: radio.crest, now: now) == true, mode == .run { dirty = true }
        }
        guard let d = drive else { return }
        if movie.panel != .closed { last = 0; titleLast = 0; return }
        switch mode {
        case .ready:
            if titleLast != 0 && now - titleLast < 1 / 30.0 - 0.002 { return }
            let step = titleLast == 0 ? 0 : max(0, min(0.08, now - titleLast)); titleLast = now
            let (m, a) = d.titleFrame(step); if a != fade { fade = a }
            present { cb, out in d.drawTitle(cb, m, out: out) }
        case .run, .crash:
            let f = d.frame
            if drag == nil && !d.car.crashing { let k = exp(-5.2 * dt), rest = autopilot && !f.reducedMotion ? pilot.glance : 0; f.userYaw = rest + (f.userYaw - rest) * k; f.lookUp *= k; f.userRoll *= k }
            var input = controls.read(assist: assist)
            if let t = debugThrottle { input.throttle = t }
            if mode == .crash { input = CarInput(assist: assist) }
            // a firm hand on the pedals or wheel takes the car back; a tilted phone does not
            if autopilot && mode == .run && takeover.step(gas: input.throttle, brake: input.brake, steer: steering == .tilt ? 0 : input.steer, hand: input.handbrake > 0.5, dt) { let held = controls.held; setAutopilot(false); controls.held = held }
            if atGrid && autopilot { atGrid = false; started = true; unrank() }
            if atGrid && (input.throttle > 0.05 || input.brake > 0.05) { atGrid = false; started = true; online = OnlineBoard.Run(route, book) }
            if !atGrid {
                carry += dt
                while carry >= Drive.step { carry -= Drive.step; step(input); if mode != .run && mode != .crash { carry = 0; break } }
            }
            feel(d.car)
            if mode == .crash && now - crashDrawn < 1 / 30.0 - 0.002 { return }
            crashDrawn = now
            let s = d.sample(carry / Drive.step); draw(s.now, s.prior, now)
            if mode == .run { refresh(); sendSound() }
            if entering { entering = false; if !radio.playing && !muted { audio.playEntry() }; showHint() }
        default:
            if dirty { dirty = false; let s = d.sample(1); mirrorAt = 0; draw(s.now, s.prior, now) }
        }
    }
    private func draw(_ st: Motion, _ prior: Motion, _ now: Double) {
        guard let d = drive else { return }
        let mirror = now - mirrorAt >= 1 / 30.0 - 0.002
        if present(mirror: mirror, { cb, out in d.frame.draw(cb, st: st, prior: prior, out: out, mirror: mirror) }), mirror { mirrorAt = now }
    }
    /// never waits for the GPU: caps queue depth to 2 and submits just-in-time for minimal steering latency
    @discardableResult private func present(mirror: Bool = false, _ paint: (MTLCommandBuffer, MTLTexture) -> Void) -> Bool {
        guard let g = gpu, let layer, let d = drive, layer.bounds.width > 1 else { return false }
        let nowMedia = CACurrentMediaTime()
        let maxHz = Double(max(30, UIScreen.main.maximumFramesPerSecond))
        let tickDt = 1.0 / (frameLimit > 0 ? min(Double(frameLimit), maxHz) : maxHz)
        paceLock.lock()
        let live = paceInFlight, freeAt = paceGpuFreeAt, enc = paceEncDur
        paceLock.unlock()
        // Keep at most 2 frames in flight (1 on GPU + 1 queued) so CAMetalLayer (3 drawables)
        // never stalls the main thread on nextDrawable() and input lag never piles up 3 frames deep.
        if live >= 2 { dirty = true; return false }
        // Just-In-Time pacing: if waiting one display tick still finishes CPU encoding before the
        // currently running GPU frame completes, wait so we sample fresher steering input without losing FPS.
        if live == 1 && (nowMedia + tickDt + enc + 0.0015) < freeAt { dirty = true; return false }
        let k = layer.contentsScale; resolution.setPanel(CGSize(width: layer.bounds.width * k, height: layer.bounds.height * k))
        let (w, h) = resolution.size, size = CGSize(width: w, height: h)
        let measured = mode == .run && !atGrid
        if measured {
            metricID = metrics.begin(now: tickStarted, route: route.rawValue, seed: d.road.seed, graphics: resolution.mode.rawValue,
                                     width: w, height: h, fpsLimit: frameLimit, cabinAA: cabinAA, recording: movie.writing,
                                     metres: Int(d.car.distance), kmh: Int(d.car.speed * 3.6), mirror: mirror, wiping: d.frame.glass.phase(d.car.t) > 0)
        }
        let id = metricID
        guard g.gate.wait(timeout: .now()) == .success else {
            metrics.update(id) { $0.issue = "inFlightLimit" }
            dirty = true; return false
        }
        if layer.drawableSize != size { layer.drawableSize = size }
        let waitStart = CACurrentMediaTime()
        guard let drawable = layer.nextDrawable(), let cb = g.queue.makeCommandBuffer() else {
            metrics.update(id) { $0.issue = "noDrawableOrBuffer"; $0.wait = (CACurrentMediaTime() - waitStart) * 1000 }
            g.gate.signal(); dirty = true; return false
        }
        let encodeStart = CACurrentMediaTime()
        g.nextFrame(); d.frame.resize(w, h); face?.flush(cb); paint(cb, drawable.texture)
        let commitAt = CACurrentMediaTime()
        if let id {
            metrics.update(id) {
                $0.wait = (encodeStart - waitStart) * 1000
                $0.encode = (commitAt - encodeStart) * 1000
                $0.draws = g.draws
            }
            #if !targetEnvironment(simulator)
            drawable.addPresentedHandler { [metrics] frame in
                let t = frame.presentedTime
                DispatchQueue.main.async { metrics.update(id) { $0.shown = t } }
            }
            #endif
        }
        paceLock.lock()
        paceInFlight += 1
        paceEncDur = paceEncDur * 0.8 + min(0.03, max(0.001, commitAt - encodeStart)) * 0.2
        paceGpuFreeAt = max(commitAt, paceGpuFreeAt) + paceGpuDur
        paceLock.unlock()
        cb.present(drawable)
        cb.addCompletedHandler { [weak self] b in
            g.gate.signal()
            let gpuDur = (b.gpuEndTime > b.gpuStartTime && b.gpuEndTime.isFinite && b.gpuStartTime.isFinite) ? (b.gpuEndTime - b.gpuStartTime) : 0
            let doneAt = CACurrentMediaTime()
            if let self {
                self.paceLock.lock()
                self.paceInFlight = max(0, self.paceInFlight - 1)
                if gpuDur > 0.001 && gpuDur < 0.08 { self.paceGpuDur = self.paceGpuDur * 0.8 + gpuDur * 0.2 }
                self.paceGpuFreeAt = self.paceInFlight == 0 ? doneAt : max(doneAt + 0.001, doneAt + self.paceGpuDur)
                self.paceLock.unlock()
            }
            guard measured else { return }
            let ms = gpuDur * 1000, at = b.gpuEndTime
            let failed = b.status == .error
            DispatchQueue.main.async {
                guard let self else { return }
                self.metrics.update(id) {
                    if failed { $0.issue = "gpuError" }
                    else if ms > 0 && ms.isFinite { $0.gpu = ms }
                }
                guard self.mode == .run, !failed, ms > 0, ms.isFinite else { return }
                let gap = self.lastPresent > 0 ? (at - self.lastPresent) * 1000 : 0; self.lastPresent = at
                if self.resolution.record(gpuMs: ms, gap: gap, limit: Double(self.frameLimit)) { self.dirty = true }
            }
        }
        cb.commit()
        return true
    }

    /// simulator checks: -m34 rally|sprint|pause|audio|seat|controls|touch|radio|records|welcome|lang -throttle x -at metres -lang xx
    private func launchArguments() {
        let a = ProcessInfo.processInfo.arguments
        func value(_ k: String) -> String? { a.firstIndex(of: k).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
        guard let what = value("-m34") else { return }
        if book.name == nil { page = .menu }
        if let g = value("-graphics").flatMap(GraphicsMode.init) { resolution.mode = g }
        debugThrottle = value("-throttle").flatMap(Double.init)
        #if targetEnvironment(simulator)
        if let t = value("-track") { radio.add([URL(fileURLWithPath: t)]); DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if !self.radio.playing { self.radio.toggle() } } }
        if a.contains("-meter") {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("meter.txt"); try? "".write(to: f, atomically: true, encoding: .utf8)
            Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
                let m = self.audio.meter; self.audio.meter = (0, 0, 0)
                let s = String(format: "%@ frames %d peak %.4f rms %.4f radio %d %.1f size %dx%d\n", "\(self.mode)", m.2, m.0, (m.1 / Float(max(1, m.2))).squareRoot(), self.radio.playing ? 1 : 0, self.radio.position, self.resolution.size.0, self.resolution.size.1)
                if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(Data(s.utf8)); try? h.close() }
            }
        }
        #endif
        func later(_ t: Double, _ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        switch what {
        case "sprint", "rally":
            choose(what == "sprint" ? .sprint : .rally)
            if let m = value("-at").flatMap(Double.init) { later(what == "sprint" ? 3 : 0.3) { self.drive?.reset(metres: m) } }
        case "auto":
            choose(.rally); later(2) { self.toggleAutopilot(); if a.contains("-clean") { self.showHUD = false } }
        case "pause", "audio", "seat", "controls", "touch", "radio":
            choose(.rally)
            later(2) { self.pause(); switch what { case "audio": self.openAudio(); case "seat": self.openSeat(); case "controls": self.sheet = .controls; case "touch": self.sheet = .touch; case "radio": self.radioOpen = true; default: break } }
        #if targetEnvironment(simulator)
        case "performance":
            debugThrottle = 0.7
            choose(.rally)
            later(4) {
                self.pause()
                later(0.3) {
                    self.sheet = .performance
                    if let report = self.metrics.snapshot() { _ = try? report.file() }
                }
            }
        #endif
        case "movie":     // records, exports, checks that the replay ends in the same state
            movie.start(); choose(.rally)
            later(value("-secs").flatMap(Double.init) ?? 10) {
                let c = self.drive!.car, f = self.drive!.frame.glass
                func mark() -> String { "\(c.t) \(c.distance) \(c.x) \(c.speed) \(c.rpm) \(f.count) \(f.threads) \(f.drops[0].x)" }
                self.pause(); let a = mark(), from = Date(); self.toggleMovie()
                Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { t in
                    guard !self.movie.busy else { return }
                    t.invalidate(); let b = mark()
                    try? "\(a == b ? "SAME" : "DIFFERENT")\n\(a)\n\(b)\nexport seconds \(Date().timeIntervalSince(from))\n\(self.movie.panel)".write(to: FileManager.default.temporaryDirectory.appendingPathComponent("movie.txt"), atomically: true, encoding: .utf8)
                }
            }
        case "records": page = .records
        case "welcome": page = .welcome
        case "lang": languageOpen = true
        default: break
        }
    }
}
