import SwiftUI

struct PauseView: View {
    @ObservedObject var game: Game; let p: Stage
    var body: some View {
        let h = 348.0, x = p.w / 2 - 370, y = (p.h - h) / 2
        ZStack(alignment: .topLeading) {
            Veil().onTapGesture { game.resume() }
            ZStack(alignment: .topLeading) {
                SheetBack()
                switch game.sheet {
                case .main: main
                case .controls: ControlsSheet(game: game)
                case .touch: TouchSheet(game: game)
                case .performance: PerformanceSheet(game: game)
                }
            }.frame(width: 740, height: h).scaleEffect(min(1, (p.w - 24) / 740, (p.h - 10) / h)).at(x, y, 740, h)
        }
    }
    private var main: some View {
        let r = game.resolution, (w, hh) = r.size
        return ZStack(alignment: .topLeading) {
            Text(tr(game.fromTitle || game.fromFinish ? "Настройки" : "Пауза")).css(25, 350, .paper, ls: -0.625).at(19, 8, 300, 40)
            if !game.fromTitle && !game.fromFinish {
                Button { game.toggleAutopilot() } label: {
                    HStack(spacing: 9) { Toggle34(on: game.autopilot, w: 24, h: 14); Text(tr("Автопилот")).lineLimit(1).minimumScaleFactor(0.7).css(13, 450, .paper) }
                        .frame(width: 158, height: 40).background(Glass(r: 7))
                }.buttonStyle(Press()).accessibilityValue(tr(game.autopilot ? "Вкл." : "Выкл.")).at(335, 8, 158, 40)
            }
            Button { game.sheet = .performance } label: {
                Label("FPS", systemImage: "chart.xyaxis.line").css(13, 450, .paper)
                    .frame(width: 80, height: 40).background(Glass(r: 7))
            }.buttonStyle(Press()).accessibilityLabel(tr("Отчёт FPS")).at(502, 8, 80, 40)
            Button { game.languageOpen = true } label: { HStack(spacing: 7) { Text(Lang.short[Lang.index]).css(13, 450, Color(0xf4f4f2), ls: 0.52); Icon(d: Art.down).frame(width: 13, height: 13).foregroundColor(.ink) }.frame(minWidth: 59, minHeight: 40).background(Glass(r: 7)) }.buttonStyle(Press()).at(591, 8, 80, 40, .trailing)
            RoundClose { game.resume() }.at(681, 8, 40, 40)
            Hair().at(19, 63, 355, 1)
            // picture size: the original's two sizes and scale, the panel's own pixels, or automatic
            Text(tr("Масштаб рендера")).css(15).at(19, 68, 170, 24)
            Text(verbatim: "\(w) × \(hh)").css(12, 400, .quiet, ls: 0.48, digits: true).at(180, 69, 142, 22, .trailing)
            Text(r.mode == .native ? "1:1" : "\(r.shownPercent)%").css(15, 400, .ink, digits: true).at(320, 68, 54, 24, .trailing)
            Range(value: Binding(get: { Double(r.shownPercent) }, set: { r.percent = Int($0); if r.mode != .custom { r.mode = .custom }; game.resolutionChanged() }), lo: 50, hi: 100, step: 1, label: tr("Масштаб рендера")).at(19, 90, 355, 28)
            Segments(items: [.auto, .hd, .full, .native].map { ($0, $0.label) }, value: r.mode, size: 34) { r.mode = $0; game.resolutionChanged() }.at(19, 119, 355, 34, .trailing)
            Text(tr("Графика")).css(13).at(19, 119, 70, 34)
            Text(tr("Лимит FPS")).css(13).at(19, 158, 150, 34)
            Segments(items: [(30, "30"), (60, "60"), (0, tr("Без лимита"))], value: game.frameLimit, size: 34) { game.frameLimit = $0 }.at(74, 158, 300, 34, .trailing)
            Text(tr("Сглаживание салона")).css(13).at(19, 197, 200, 34)
            Segments(items: [(0, tr("Выкл.")), (2, "2×"), (4, "4×")], value: game.cabinAA, size: 34) { game.cabinAA = $0 }.at(174, 197, 200, 34, .trailing)
            if let s = r.current { Text(String(format: "GPU %.1f ms · P95 %.1f ms", s.median, s.p95)).css(10, 400, .quiet, ls: 0.3, digits: true).at(19, 232, 355, 15) }
            MovieTools(game: game, movie: game.movie).at(19, 250, 355, 38)
            Hair().at(398, 52, 323, 1)
            row(0, Art.phone, "Управление", .ink) { game.sheet = .controls }
            row(1, Art.touch, "Управление на экране", Color(0xffc48b)) { game.sheet = .touch }
            row(2, Art.bars, "Звук", .ink) { game.openAudio() }
            row(3, Art.note, "Pioneer", .ink) { game.radioOpen = true }
            row(4, Art.camera, "Посадка и объектив", .ink) { game.openSeat() }
            Button { game.showHUD.toggle() } label: { HStack(spacing: 8) { Toggle34(on: game.showHUD, w: 20, h: 12); Text(tr("Интерфейс")).css(13, 450, Color(0xcfd3da)) }.frame(height: 42) }.buttonStyle(Press()).at(398, 248, 160, 42)
            Button { game.hapticsOn.toggle() } label: { HStack(spacing: 8) { Toggle34(on: game.hapticsOn, w: 20, h: 12); Text(tr("Вибрация")).lineLimit(1).css(13, 450, Color(0xcfd3da)) }.frame(height: 42) }.buttonStyle(Press()).accessibilityValue(tr(game.hapticsOn ? "Вкл." : "Выкл.")).at(566, 248, 155, 42)
            if game.fromTitle { PanelButton(text: tr("Назад"), primary: true) { game.resume() }.at(19, 296, 702, 42) } else if game.fromFinish {
                PanelButton(text: tr("Назад"), primary: true) { game.resume() }.at(19, 296, 480, 42); PanelButton(text: tr("Меню")) { game.restart(toGrid: false) }.at(512, 296, 209, 42)
            } else {
                PanelButton(text: tr("Продолжить"), primary: true) { game.resume() }.at(19, 296, 275, 42)
                PanelButton(text: tr("На старт")) { game.restart(toGrid: true) }.at(299, 296, 208.6, 42)
                PanelButton(text: tr("Меню")) { game.restart(toGrid: false) }.at(512.4, 296, 208.6, 42)
            }
        }
    }
    private func row(_ i: Int, _ d: String, _ t: String, _ c: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { HStack(spacing: 15) { Icon(d: d, line: 1.5).frame(width: 20, height: 20).foregroundColor(c); Text(tr(t)).css(15, 400, Color(0xeef0f4)); Spacer(); Icon(d: Art.chevron, line: 1.6).frame(width: 16, height: 16).foregroundColor(.quiet) }.padding(.horizontal, 2).frame(height: 38).overlay(Hair(), alignment: .bottom) }.buttonStyle(Press()).at(398, 53 + Double(i) * 39, 323, 39)
    }
}
struct ControlsSheet: View {
    @ObservedObject var game: Game
    var body: some View {
        let steer = game.steering == .slider ? "Веди влево или вправо" : "Кнопки со стрелками"
        let list = [("Руль", steer), ("Газ", "Веди вверх для разгона"), ("Тормоз", "Удерживай для заднего хода"), ("Обзор", "Веди пальцем по стеклу"), ("Дворники", "Нажми на значок щёток")]
        ZStack(alignment: .topLeading) {
            Text(tr("Сенсорное управление")).css(25, 350, .paper, ls: -0.625).at(19, 14, 500, 40)
            RoundClose { game.sheet = .main }.at(681, 14, 40, 40)
            ForEach(list.indices, id: \.self) { i in
                HStack { Text(tr(list[i].0)).css(14); Spacer(); Text(i == 0 && game.steering == .tilt ? "Tilt" : tr(list[i].1)).css(14, 400, Color(0xc6cbd3)) }.frame(height: 42).overlay(Hair(), alignment: .top).at(19, 64 + Double(i) * 42, 702, 42)
            }
            Button { game.assist.toggle() } label: { HStack { Text(tr("Помощь в управлении")).css(15); Spacer(); Toggle34(on: game.assist) }.padding(.horizontal, 15).frame(maxHeight: .infinity).background(Glass(r: 7, fill: .white.opacity(0.043), line: .white.opacity(0.133))) }.buttonStyle(Press()).at(19, 288, 702, 44)
        }
    }
}
struct TouchSheet: View {
    @ObservedObject var game: Game
    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(tr("Управление на экране")).css(25, 350, .paper, ls: -0.625).at(19, 14, 500, 40)
            RoundClose { game.sheet = .main }.at(681, 14, 40, 40)
            Hair().at(19, 64, 702, 1)
            ForEach(Array(SteeringStyle.allCases.enumerated()), id: \.element) { i, s in
                Button { game.steering = s } label: {
                    VStack(spacing: 16) { Image(systemName: ["slider.horizontal.below.rectangle", "arrow.left.and.right.square", "gyroscope"][i]).font(.system(size: 30, weight: .light)); Text(s == .slider ? tr("Слайдер руля") : s == .buttons ? tr("Кнопки со стрелками") : "Tilt").css(15, 450, .paper) }
                        .foregroundColor(game.steering == s ? Color(0xffc48b) : .ink).frame(maxWidth: .infinity, maxHeight: .infinity).background(Glass(r: 10, fill: .white.opacity(game.steering == s ? 0.08 : 0.03), line: game.steering == s ? Color(0xffc48b, 0.61) : .white.opacity(0.133)))
                }.buttonStyle(Press()).at(19 + Double(i) * 238, 84, 226, 180)
            }
            PanelButton(text: tr("Готово"), primary: true) { game.sheet = .main }.at(19, 290, 702, 42)
        }
    }
}
struct AudioView: View {
    @ObservedObject var game: Game; let p: Stage
    var body: some View {
        ZStack(alignment: .topLeading) {
            Veil().onTapGesture { game.pause() }
            ZStack(alignment: .topLeading) {
                SheetBack(); Text(tr("Звук")).css(25, 350, .paper, ls: -0.625).at(25, 15, 300, 40); RoundClose { game.pause() }.at(425, 15, 40, 40); Hair().at(25, 65, 440, 1)
                row(0, "Общая громкость", $game.volume, 80); row(1, "Колёса и снег", $game.surface, 41); row(2, "Мотор", $game.motor, 0); row(3, "Выхлоп", $game.exhaust, 78)
            }.at((p.w - 490) / 2, (p.h - 343) / 2, 490, 343)
        }
    }
    private func row(_ i: Int, _ t: String, _ v: Binding<Double>, _ home: Double) -> some View {
        ZStack(alignment: .topLeading) { HStack { Text(tr(t)).css(15, 400, Color(0xe3e3e5)); Spacer(); Text("\(Int(v.wrappedValue))%").css(15, 400, .paper, digits: true) }.at(0, 0, 440, 17); Range(value: v, lo: 0, hi: 100, step: 1, home: home, label: tr(t)).at(0, 20, 440, 34) }.at(25, 82 + Double(i) * 63, 440, 57)
    }
}
struct SeatView: View {
    @ObservedObject var game: Game; let p: Stage; @State private var speed = false
    private func signed(_ v: Double, _ u: String) -> String { (v > 0 ? "+" : v < 0 ? "−" : "") + Lang.number(abs(v)) + u }
    var body: some View {
        ZStack(alignment: .topLeading) {
            SheetBack()
            HStack(spacing: 3) { tab("Посадка", false); tab("На скорости", true) }.padding(4).background(Glass(r: 10, fill: Color(0x07080b, 0.467), line: .white.opacity(0.133))).at(15, 15, 310, 46)
            if speed { lens } else { base }
            Rectangle().fill(.white.opacity(0.125)).at(15, 303, 310, 1)
            PanelButton(text: tr("Сбросить"), size: 13) { if speed { game.lens = .init() } else { game.seat = DriverCamera(lean: game.seat.lean, shake: game.seat.shake) } }.frame(width: 56).at(15, 308, 56, 38)
            PanelButton(text: tr("Готово"), primary: true, size: 13) { game.pause() }.at(274, 308, 51, 38)
        }.frame(width: 340, height: 360.7).at(p.w - p.r - 340, (p.h - 360.7) / 2, 340, 360.7).onDisappear { game.lensPreview = nil }
    }
    private var base: some View {
        ZStack(alignment: .topLeading) {
            row(0, "Фокусное расстояние", $game.seat.focal, 14, 35, 0.5, 18, Lang.unit(Lang.number(game.seat.focal), "мм"))
            row(1, "Влево / вправо", $game.seat.x, -10, 10, 0.5, 0, signed(game.seat.x, " " + tr("см"))); row(2, "Ниже / выше", $game.seat.y, -8, 8, 0.5, 0, signed(game.seat.y, " " + tr("см")))
            row(3, "Назад / вперёд", $game.seat.forward, -12, 10, 0.5, 0, signed(game.seat.forward, " " + tr("см"))); row(4, "Наклон взгляда", $game.seat.pitch, -8, 8, 0.5, 4, signed(game.seat.pitch, "°"))
        }
    }
    private var lens: some View {
        ZStack(alignment: .topLeading) {
            Button { game.lens.enabled.toggle() } label: { HStack { Text(tr("Расширение кадра")).css(13); Spacer(); Toggle34(on: game.lens.enabled) }.frame(height: 40) }.buttonStyle(Press()).at(15, 65, 310, 40)
            row(1, "Начало", Binding(get: { game.lens.start }, set: { game.lens.start = $0; game.lens.end = max(game.lens.end, $0 + 5) }), 0, 155, 5, 75, Lang.unit(Lang.number(game.lens.start), "км/ч"))
            row(2, "Полное расширение", Binding(get: { game.lens.end }, set: { game.lens.end = max($0, game.lens.start + 5) }), 5, 160, 5, 120, Lang.unit(Lang.number(game.lens.end), "км/ч"))
            row(3, "Конечное фокусное", $game.lens.wide, 14, max(14.5, min(18, game.seat.focal)), 0.5, 16, Lang.unit(Lang.number(min(game.lens.wide, game.seat.focal)), "мм"))
            row(4, "Предпросмотр", Binding(get: { game.lensPreview ?? 120 }, set: { game.lensPreview = $0 }), 0, 160, 1, 120, Lang.unit(Lang.number(game.lensPreview ?? 120), "км/ч"))
        }
    }
    private func tab(_ t: String, _ v: Bool) -> some View { Button { speed = v; game.lensPreview = v ? 120 : nil } label: { Text(tr(t)).css(12, 450, speed == v ? .white : Color(0xc5c6cb)).frame(maxWidth: .infinity, maxHeight: .infinity).background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(speed == v ? 0.133 : 0))) }.buttonStyle(Press()) }
    private func row(_ i: Int, _ t: String, _ v: Binding<Double>, _ lo: Double, _ hi: Double, _ step: Double, _ home: Double, _ text: String) -> some View {
        ZStack(alignment: .topLeading) { HStack { Text(tr(t)).css(13); Spacer(); Text(text).css(13, 400, .paper, digits: true) }.at(0, 0, 310, 17.5); Range(value: v, lo: lo, hi: hi, step: step, home: home, label: tr(t)).at(0, 20.5, 310, 24) }.at(15, 65 + Double(i) * 47.6, 310, 45)
    }
}
