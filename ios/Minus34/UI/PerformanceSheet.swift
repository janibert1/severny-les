import SwiftUI

struct PerformanceSheet: View {
    let game: Game
    private struct Export: Identifiable { let url: URL; var id: URL { url } }
    @State private var report: DrivingMetrics.Report?
    @State private var export: Export?
    @State private var failed = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(tr("Отчёт FPS")).css(25, 350, .paper, ls: -0.625).at(19, 12, 550, 40)
            RoundClose { game.sheet = .main }.at(681, 12, 40, 40)
            Hair().at(19, 64, 702, 1)
            if let r = report {
                let s = r.summary
                HStack(spacing: 0) {
                    metric("FPS", number(s.displayedFPS))
                    metric(tr("Кадр") + " P95", number(s.displayIntervalMs?.p95, " ms"))
                    metric("GPU P95", number(s.gpuMs?.p95, " ms"))
                    metric("> 50 ms", s.over50ms.map(String.init) ?? "—")
                }.at(19, 78, 702, 77)
                Hair().at(19, 167, 702, 1)
                if let w = r.windows.last {
                    Text(verbatim: "\(clock(s.activeSeconds))   /   \(r.machine)   /   \(r.maximumHz) Hz   /   \(w.settings.width) × \(w.settings.height)   /   \(w.settings.thermal)")
                        .css(14, 450, .paper, digits: true).at(19, 181, 702, 24)
                }
                Text(tr("До 2 минут езды. Отчёт содержит модель устройства, настройки и время кадров.")).css(14, 400, .quiet)
                    .lineLimit(2).minimumScaleFactor(0.85).at(19, 210, 702, 48)
                PanelButton(text: tr("Поделиться отчётом"), primary: true) {
                    do { export = Export(url: try r.file()) } catch { failed = true }
                }.at(19, 284, 480, 46)
                PanelButton(text: tr("Назад")) { game.sheet = .main }.at(512, 284, 209, 46)
            } else {
                Text(tr("Начните заезд и откройте паузу, чтобы увидеть FPS.")).css(16, 400, .paper)
                    .multilineTextAlignment(.center).at(40, 116, 660, 80, .center)
                PanelButton(text: tr("Назад"), primary: true) { game.sheet = .main }.at(19, 284, 702, 46)
            }
        }
        .onAppear {
            report = game.metrics.snapshot()
            #if targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-shareFPS"), let report {
                if let url = try? report.file() { export = Export(url: url) }
            }
            #endif
        }
        .sheet(item: $export) { file in ShareSheet(url: file.url).ignoresSafeArea() }
        .alert(tr("Не удалось создать отчёт"), isPresented: $failed) { Button("OK") {} }
    }

    private func number(_ value: Double?, _ unit: String = "") -> String {
        guard let value else { return "—" }
        return Lang.number(String(format: "%.1f", value)) + unit
    }
    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).css(13, 450, .quiet)
            Text(value).lineLimit(1).minimumScaleFactor(0.7).css(26, 400, .paper, digits: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
