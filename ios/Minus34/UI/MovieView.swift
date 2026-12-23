import SwiftUI
import UIKit

private func label(_ m: Movie) -> String { tr(!m.writing ? "Записать заезд" : m.waiting ? "Отменить запись" : "Завершить запись") }
private struct RecordDot: View {
    let on: Bool; var size = 10.0
    var body: some View { RoundedRectangle(cornerRadius: on ? 2 : size / 2).fill(Color(0xff6357)).frame(width: size, height: size).padding(3).overlay(Circle().strokeBorder(.white.opacity(on ? 0 : 0.22), lineWidth: 1)).shadow(color: Color(0xfe4a3b, on ? 0.4 : 0), radius: 5) }
}
/// row in the pause menu
struct MovieTools: View {
    let game: Game; @ObservedObject var movie: Movie
    var body: some View {
        HStack(spacing: 7) {
            if game.canRecord { Button { game.toggleMovie() } label: { HStack(spacing: 11) { RecordDot(on: movie.writing); Text(label(movie)).css(13, 700); Spacer(minLength: 0) }.padding(.horizontal, 9).frame(maxWidth: .infinity, maxHeight: .infinity).background(Glass(r: 7, fill: .white.opacity(0.043), line: .white.opacity(0.133))) }.buttonStyle(Press()) }
            if movie.retry && !movie.writing { PanelButton(text: tr("Повторить экспорт"), size: 13) { game.exportMovie() }.frame(maxWidth: 130) }
            if let l = movie.last { PanelButton(text: tr("Последний MP4"), size: 13) { movie.panel = l }.frame(maxWidth: 110) }
            if !game.canRecord { Spacer(minLength: 0) }
        }
    }
}
/// title page, next to the author's name
struct TitleMovieButton: View {
    let game: Game; @ObservedObject var movie: Movie
    var body: some View {
        Button { game.toggleMovie() } label: { HStack(spacing: 7) { Circle().fill(Color.ember).frame(width: 8, height: 8).shadow(color: Color(0xff5548, 0.56), radius: 5).overlay { if movie.writing { Circle().strokeBorder(Color.ember, lineWidth: 1).frame(width: 16, height: 16) } }.padding(.horizontal, 3.5); Text(movie.writing ? tr("Жду старта") : tr("Записать заезд")).lineLimit(1).css(12, 450, Color(0xf7f6f2)) }.padding(.horizontal, 5).frame(height: 44).opacity(0.88) }.buttonStyle(Press()).accessibilityLabel(label(movie))
    }
}
/// round stop button while driving
struct HUDMovieButton: View {
    let game: Game; @ObservedObject var movie: Movie
    var body: some View { if movie.writing { Button { game.toggleMovie() } label: { ZStack { Circle().fill(Color(0x080b10, 0.35)).overlay(Circle().strokeBorder(.white.opacity(0.145), lineWidth: 1)); RecordDot(on: true) }.frame(width: 44, height: 44) }.buttonStyle(Press()).accessibilityLabel(label(movie)) } }
}
/// export progress and the finished file
struct MoviePanel: View {
    let game: Game; @ObservedObject var movie: Movie; let p: Stage
    var body: some View {
        if movie.panel != .closed {
            ZStack {
                Veil()
                VStack(alignment: .leading, spacing: 0) {
                    Text("MP4   /   1920 × 1080   /   " + tr("30 кадров/с")).css(11, 400, Color(0xf7f6f2), ls: 1.65)
                    Text(title).css(28, 400, Color(0xf7f6f2), ls: -0.84).lineLimit(1).minimumScaleFactor(0.6).padding(.top, 12)
                    Text(detail).css(14, 400, Color(0xc5c6cb), digits: true).fixedSize(horizontal: false, vertical: true).padding(.top, 5).padding(.bottom, 22)
                    if movie.busy { ZStack(alignment: .leading) { Capsule().fill(.white.opacity(0.125)); Capsule().fill(Color.paper).frame(width: 376 * Double(percent) / 100).animation(.linear(duration: 0.12), value: percent) }.frame(width: 376, height: 5).padding(.bottom, 20).accessibilityValue("\(percent)%") }
                    HStack(spacing: 10) {
                        if case .done(let u, _, _) = movie.panel { PanelButton(text: tr("Скачать MP4"), primary: true, r: 9) { share(u) } }
                        if case .failed = movie.panel { PanelButton(text: tr("Повторить экспорт"), primary: true, r: 9) { game.exportMovie() } }
                        PanelButton(text: tr(movie.cancelling ? "Отменяем…" : movie.busy ? "Отменить" : "Закрыть"), r: 9) { game.closeMovie() }.frame(width: 120).disabled(movie.cancelling)
                        if movie.busy { Spacer(minLength: 0) }
                    }.frame(height: 42)
                }.padding(26).frame(width: 428)
                .background(RoundedRectangle(cornerRadius: 16).fill(LinearGradient(colors: [Color(0x1b1e22), Color(0x0b0d11)], startPoint: UnitPoint(x: 0.1, y: 0), endPoint: UnitPoint(x: 0.9, y: 1))).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.133))))
            }.frame(width: p.w, height: p.h)
        }
    }
    private var percent: Int { switch movie.panel { case .exporting(let n, _, _): return n; case .assembling: return 100; default: return 0 } }
    private var title: String {
        switch movie.panel {
        case .exporting(let n, _, _): return tr("Экспорт · {0}%", String(n))
        case .assembling: return tr("Сборка MP4")
        case .done: return tr("Заезд готов")
        case .failed(let stopped): return tr(stopped ? "Экспорт остановлен" : "Не удалось собрать видео")
        default: return tr("Подготовка видео")
        }
    }
    private func time(_ s: Int) -> String { String(format: "%d:%02d", s / 60, s % 60) }
    private var detail: String {
        switch movie.panel {
        case .exporting(_, let a, let b): return time(a) + " / " + time(b)
        case .done(_, let s, let mb): return tr("{0} · {1} МБ · Стерео · Без интерфейса", time(Int(s)), Lang.number((mb * 10).rounded() / 10))
        case .failed: return tr("Заезд сохранён до следующей записи или закрытия вкладки. Можно повторить экспорт.")
        default: return tr("Заезд {0} · Без интерфейса и пауз", movie.clock)
        }
    }
    private func share(_ u: URL) {
        guard let top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        let s = UIActivityViewController(activityItems: [u], applicationActivities: nil)
        s.popoverPresentationController?.sourceView = top.view; s.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        top.present(s, animated: true)
    }
}
