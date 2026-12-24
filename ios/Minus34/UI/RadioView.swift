import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RadioView: View {
    @ObservedObject var game: Game; @ObservedObject var deck: RadioDeck; let p: Stage
    @State private var pick = false; @State private var sound = false; @State private var note = ""
    private let hot = Color(0xf96141)
    private func time(_ t: Double) -> String { String(format: "%d:%02d", Int(t) / 60, Int(t) % 60) }
    var body: some View {
        let w = min(sound ? 948 : 510, p.w - 2 * max(p.l, p.r)), h = min(p.h - p.t - p.b, sound ? 420 : 363)
        ZStack(alignment: .topLeading) {
            Veil().onTapGesture { close() }
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Text("Pioneer").font(.system(size: 22, weight: .heavy).italic()).tracking(-0.6).foregroundColor(.white); Text("MVH-150UB").css(10, 450, .quiet, ls: 1.2); Spacer()
                    Button { sound.toggle(); if !sound { deck.bypass = false } } label: { HStack(spacing: 7) { Icon(d: Art.tune, line: 1.75).frame(width: 17, height: 17); Text(Lang.radio("sound")).css(13, 600, sound ? Color(0xff997d) : .ink) }.foregroundColor(sound ? Color(0xff997d) : .ink).padding(.horizontal, 13).frame(height: 42).background(Glass(fill: sound ? Color(0xff7946, 0.11) : .white.opacity(0.05), line: .white.opacity(0.12))) }.buttonStyle(Press())
                    Button(action: close) { Icon(d: Art.close, line: 2.2).frame(width: 15, height: 15).foregroundColor(.white).frame(width: 42, height: 42).background(Glass(fill: .white.opacity(0.05), line: .white.opacity(0.12))) }.buttonStyle(Press()).accessibilityLabel(Lang.radio("close"))
                }.padding(.horizontal, 14).frame(height: 54).background(Color(0x212224))
                ScrollView { HStack(alignment: .top, spacing: 22) { library; if sound { room } }.padding(.horizontal, 14).padding(.vertical, 6) }
            }
            .background(LinearGradient(colors: [Color(0x262729), Color(0x111315)], startPoint: UnitPoint(x: 0.3, y: 0), endPoint: UnitPoint(x: 0.7, y: 1)))
            .clipShape(RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.16))).at((p.w - w) / 2, (p.h - h) / 2, w, h)
        }.sheet(isPresented: $pick) {
            AudioPicker { urls in
                pick = false
                deck.add(urls)
            } onCancel: {
                pick = false
            }.ignoresSafeArea()
        }
    }
    private func close() { deck.bypass = false; game.radioOpen = false }
    private var library: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 8) {
                HStack { Text(Lang.radio(deck.broken ? "error" : deck.playing ? "playing" : deck.current != nil ? "pause" : "library")).foregroundColor(Color(0xff8259)); Spacer(); Text(deck.current == nil ? "USB" : String(format: "%02d / %02d", deck.index + 1, deck.list.count)).foregroundColor(.quiet) }.font(.system(size: 12, design: .monospaced))
                Text(deck.current?.name ?? Lang.radio("empty")).lineLimit(1).css(20, 600, .white)
                HStack(spacing: 3) { ForEach(0..<28, id: \.self) { i in RoundedRectangle(cornerRadius: 1).fill(i < deck.level ? Color(i > 23 ? 0xff483e : 0xff8259) : i + 1 == deck.crest ? Color(0xffe5cb) : Color(0x272e32)).frame(height: 7) } }.frame(height: 25).environment(\.layoutDirection, .leftToRight)
                HStack(spacing: 12) { Range(value: Binding(get: { deck.duration > 0 ? deck.position / deck.duration : 0 }, set: { deck.seek($0) }), lo: 0, hi: 1, step: 0.001, label: Lang.radio("seek"), accent: deck.duration > 0 ? hot : Color(0x4a4d50), thumb: 15, track: 7, enabled: deck.duration > 0).frame(height: 33); Text(time(deck.position) + " / " + time(deck.duration)).font(.system(size: 12, design: .monospaced)).foregroundColor(Color(0xd6d9dc)) }
            }.padding(.horizontal, 16).padding(.vertical, 10).background(RoundedRectangle(cornerRadius: 9).fill(LinearGradient(colors: [Color(0x080b0d), Color(0x0d1316)], startPoint: .top, endPoint: .bottom)).overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.09))))
            HStack(spacing: 6) {
                key("M7 5H5v14h2zM19 5 8 12l11 7z", 42, "prev", false) { deck.step(-1) }; key(deck.playing ? "M6 4h4v16H6zM14 4h4v16h-4z" : "M6 3l15 9-15 9z", 48, deck.playing ? "pause" : "play", true) { deck.current == nil ? (pick = true) : deck.toggle() }; key("M17 5h2v14h-2zM5 5l11 7-11 7z", 42, "next", false) {
                    var autoHandled = false
                    if !autoHandled { deck.step(1) }
                }
                Spacer(); Text(Lang.radio("volume")).css(13, 400, Color(0xd6d9dc)); Range(value: $deck.gain, lo: 0, hi: 100, step: 1, home: 45, label: Lang.radio("volume"), accent: hot, thumb: 15, track: 7).frame(width: 80, height: 28); Text("\(Int(deck.gain))%").css(13, 400, Color(0xd6d9dc), digits: true).frame(width: 40, alignment: .trailing).padding(.trailing, 10)
            }.environment(\.layoutDirection, .leftToRight).padding(.top, -3).padding(.bottom, 5)
            if deck.muted || deck.master == 0 { Text(Lang.radio("mute")).css(13, 400, Color(0xffad85)) }
            HStack(spacing: 8) {
                Button { pick = true } label: { Text("＋ " + Lang.radio("add")).css(14, 600, .white).frame(maxWidth: .infinity, minHeight: 42).background(Glass(fill: .white.opacity(0.05), line: .white.opacity(0.12))) }.buttonStyle(Press())
            }
            if !deck.notice.isEmpty { Text(deck.notice).css(13, 400, Color(0xffad85)) }
            ForEach(Array(deck.list.enumerated()), id: \.element.id) { i, t in
                HStack(spacing: 8) { Button { i == deck.index ? deck.toggle() : deck.select(i, go: true) } label: { HStack(spacing: 10) { Text(String(format: "%02d", i + 1)).css(12, 400, .quiet, digits: true); Text(t.name).lineLimit(1).css(14, i == deck.index ? 600 : 400, i == deck.index ? Color(0xff997d) : .ink); Spacer() }.frame(height: 40) }.buttonStyle(Press()); Button { deck.remove(i) } label: { Text("×").css(18, 400, .quiet).frame(width: 40, height: 40) }.buttonStyle(Press()).accessibilityLabel(Lang.radio("remove")) }.overlay(Hair(), alignment: .bottom)
            }
            Text(Lang.radio("storage")).css(12, 400, Color(0xaaaaaa)).padding(.top, 13)
        }.frame(maxWidth: .infinity)
    }
    private func key(_ d: String, _ s: Double, _ l: String, _ main: Bool, _ act: @escaping () -> Void) -> some View { let on = main || deck.current != nil; return Button(action: act) { ZStack { Circle().fill(main ? hot : .white.opacity(0.05)).overlay(Circle().strokeBorder(.white.opacity(main ? 0 : 0.12))); Icon(d: d, fill: true).frame(width: main ? 21 : 18, height: main ? 21 : 18).foregroundColor(main ? Color(0x1a0d09) : .ink) }.frame(width: s, height: s).opacity(on ? 1 : 0.5) }.buttonStyle(Press()).disabled(!on).accessibilityLabel(Lang.radio(l)) }

    // cabin sound page
    private var room: some View {
        let saved = deck.preset == deck.tuning, factory = deck.tuning == RadioTuning()
        return VStack(alignment: .leading, spacing: 8) {
            HStack { Text(Lang.radio("cabin")).css(17, 600, .white); Spacer(); small(Lang.radio(deck.bypass ? "restore" : "compare"), deck.bypass) { deck.bypass.toggle() } }
            HStack(spacing: 7) { small(Lang.radio("driver"), factory && !saved && !deck.bypass) { deck.tuning = RadioTuning(); deck.bypass = false }; small(Lang.radio("mine"), saved && !deck.bypass) { if let t = deck.preset { deck.tuning = t; deck.bypass = false } }.opacity(deck.preset == nil ? 0.52 : 1) }
            Text(Lang.radio("eq")).textCase(.uppercase).css(11, 600, Color(0xbbbfc3), ls: 1.2)
            band("80 Hz", \.bass); band("250 Hz", \.low); band("1 kHz", \.mid); band(Lang.number("3.15") + " kHz", \.voice); band("10 kHz", \.air)
            Text(Lang.radio("acoustics")).textCase(.uppercase).css(11, 600, Color(0xbbbfc3), ls: 1.2).padding(.top, 4)
            slide("body", \.body, 0, 100, "\(Int(deck.tuning.body))%"); slide("space", \.space, 0, 100, "\(Int(deck.tuning.space))%"); slide("rear", \.rear, 0, 100, "\(100 - Int(deck.tuning.rear)) / \(Int(deck.tuning.rear))")
            slide("pan", \.pan, -100, 100, deck.tuning.pan == 0 ? Lang.radio("center") : Lang.radio(deck.tuning.pan < 0 ? "left" : "right") + " \(abs(Int(deck.tuning.pan)))")
            HStack { Text(Lang.radio("trunk")).textCase(.uppercase).css(11, 600, Color(0xbbbfc3), ls: 1.2); Spacer(); ZStack(alignment: .leading) { Capsule().fill(Color(0x292d31)); Capsule().fill(Color(0xff895f)).frame(width: 53 * deck.shake) }.frame(width: 53, height: 7) }.padding(.top, 4)
            slide("sub", \.sub, 0, 100, deck.tuning.sub == 0 ? Lang.radio("off") : "\(Int(deck.tuning.sub))%"); slide("rattle", \.rattle, 0, 100, deck.tuning.rattle == 0 ? Lang.radio("off") : "\(Int(deck.tuning.rattle))%"); slide("threshold", \.threshold, 0, 100, "\(Int(deck.tuning.threshold))%")
            Button { deck.keepPreset() } label: { Text(Lang.radio("save")).css(14, 650, Color(0x1a0d09)).frame(maxWidth: .infinity, minHeight: 39).background(RoundedRectangle(cornerRadius: 8).fill(Color(0xfa724f))) }.buttonStyle(Press()).disabled(deck.bypass)
            Text(Lang.radio(deck.bypass ? "original" : saved ? "active" : factory ? "live" : "keep")).css(12, 400, saved ? Color(0xff9a78) : Color(0xb9babc))
        }.frame(maxWidth: .infinity)
    }
    private func small(_ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View { Button(action: act) { Text(t).lineLimit(1).minimumScaleFactor(0.7).css(13, 500, on ? Color(0x111419) : .ink).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 36).background(RoundedRectangle(cornerRadius: 8).fill(on ? Color(0xe2e4e6) : .white.opacity(0.06))) }.buttonStyle(Press()) }
    private func line(_ t: String, _ v: Binding<Double>, _ lo: Double, _ hi: Double, _ step: Double, _ home: Double, _ out: String) -> some View { HStack(spacing: 10) { Text(t).lineLimit(1).minimumScaleFactor(0.7).css(13, 400, Color(0xe3e5e7)).frame(width: 92, alignment: .leading); Range(value: v, lo: lo, hi: hi, step: step, home: home, label: t, accent: Color(0xfc7651), thumb: 15, track: 5).frame(height: 26); Text(out).css(12, 400, Color(0xc5c6c8), digits: true).frame(width: 66, alignment: .trailing) } }
    private func bind(_ k: WritableKeyPath<RadioTuning, Double>) -> Binding<Double> { Binding(get: { deck.tuning[keyPath: k] }, set: { deck.tuning[keyPath: k] = $0; deck.bypass = false }) }
    private func band(_ t: String, _ k: WritableKeyPath<RadioTuning, Double>) -> some View { let v = deck.tuning[keyPath: k]; return line(t, bind(k), -9, 9, 0.5, 0, (v > 0 ? "+" : "") + Lang.number(v) + " dB") }
    private func slide(_ id: String, _ k: WritableKeyPath<RadioTuning, Double>, _ lo: Double, _ hi: Double, _ out: String) -> some View { line(Lang.radio(id), bind(k), lo, hi, 1, RadioTuning()[keyPath: k], out) }
}

private struct AudioPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void
    let onCancel: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick, onCancel: onCancel) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let vc = UIDocumentPickerViewController(forOpeningContentTypes: [.audio, .mp3, .mpeg4Audio, .wav, .aiff], asCopy: true)
        vc.allowsMultipleSelection = true
        vc.shouldShowFileExtensions = true
        vc.delegate = context.coordinator
        return vc
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void
        let onCancel: () -> Void
        init(onPick: @escaping ([URL]) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick; self.onCancel = onCancel
        }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}
