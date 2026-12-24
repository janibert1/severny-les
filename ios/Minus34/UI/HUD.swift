import SwiftUI

struct HUDView: View {
    @ObservedObject var game: Game
    @ObservedObject var hud: HUDModel
    let p: Stage
    var body: some View {
        let h = hud.s
        ZStack(alignment: .topLeading) {
            if game.showHUD && !game.impact { readouts(h).allowsHitTesting(false) }
            if !game.impact {
                let hidden = game.autopilot && !game.showHUD && !game.chrome
                buttons.opacity(hidden ? 0 : 1).allowsHitTesting(!hidden).animation(.easeInOut(duration: 0.6), value: hidden)
                if game.showHUD { if game.autopilot { speedo(h).hudShadow().at(p.l, 0, 300, p.h - p.b, .bottomLeading).allowsHitTesting(false) } else { controls(h) } }
            }
            if let i = game.invite, game.showHUD, !game.impact { InviteView(text: i, p: p) }
            if game.hintOn && !game.impact {
                Text(Lang.help).css(14.86, 450, Color(0xfffaf6), ls: 0.15).padding(.horizontal, 14).frame(height: 38)
                    .background(RoundedRectangle(cornerRadius: 11).fill(LinearGradient(colors: [Color(0x15191e, 0.86), Color(0x0c1015, 0.79)], startPoint: .leading, endPoint: .trailing)).overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.153))))
                    .at(0, 0.67 * p.h, p.w, 38, .center).allowsHitTesting(false).transition(.opacity).id(game.hint)
            }
        }.animation(.easeOut(duration: 0.25), value: game.hintOn)
    }
    private func readouts(_ h: HUDState) -> some View {
        let x = p.l, y = p.t + 4, rally = game.route == .rally
        return ZStack(alignment: .topLeading) {
            Icon(d: rally ? Art.rally : Art.sprint, box: Art.routeBox, line: 4.2).frame(width: 30, height: 16.9).opacity(0.97).foregroundColor(.paper).at(x, y + 6.6, 30, 16.9)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(rally ? Lang.distance(h.metres) : String(Int(h.metres))).css(15, 380, Color(0xeef1f4), ls: 0.375, digits: true)
                if !rally { Text("/ " + Lang.unit("2500", "м")).css(12, 400, Color(0xc6cdd4), ls: 0.4, digits: true) }
            }.at(x + 39, y + 5, 130, 20)
            Text(clock(h.time)).css(13, 380, Color(0xc6cdd4), ls: 0.65, digits: true).at(x + 115, y + 5, 100, 20, .trailing)
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(0xd3dce5, 0.29)); Rectangle().fill(Color(0xeef1f4)).frame(width: 215 * h.fill)
            }.frame(width: 215, height: 1).overlay(alignment: .leading) { Rectangle().fill(Color.ember).frame(width: 2, height: 5).offset(x: 215 * h.fill) }.at(x, y + 35, 215, 1)
            if rally { Text(h.caption).textCase(.uppercase).css(10, 430, Color(0xc6cdd4), ls: 0.4, digits: true).at(x, y + 42, 260, 16) }
            else if let s = hud.splits.readout(h.time) { Text(s.0).css(13, 450, s.1, digits: true).opacity(s.2).at(x + 95, y + 42, 120, 17, .trailing) }
            if !h.icon.isEmpty {
                let nx = p.w * 0.4445
                Icon(d: h.icon, box: CGSize(width: 32, height: 32), line: 1.9).scaleEffect(x: h.mirrored ? -1 : 1).foregroundColor(rally ? .paper : h.tint).at(nx, y + 2.9, rally ? 29 : 22, rally ? 29 : 32)
                Text(h.distance).css(rally ? 17 : 15, 410, Color(0xeff5fb), ls: rally ? 0.51 : 0.3, digits: true).at(nx + (rally ? 41 : 32), y - 1, 150, 21)
                Text(h.advice).css(11, 410, h.over ? Color(rally ? 0xffab70 : 0xffa18b) : Color(rally ? 0xc6cdd4 : 0xd8e2ed, rally ? 1 : 0.8), ls: 0.825, digits: true).at(nx + (rally ? 41 : 32), y + 20.5, 150, 15)
            }
            if let g = game.guide, h.metres < 2500 {
                let mh = max(56, min(76, 0.17 * p.h)), mw = mh * 100 / 116, cx = max(0.14 * p.w + mw / 2, p.w * 0.5 - max(0.192 * p.w, 0.3413 * p.h))
                Canvas { c, s in g.draw(&c, s, h.metres) }
                    .mask(LinearGradient(stops: [(0, 0), (0.4, 0.14), (0.73, 0.36), (0.93, 0.6), (1, 0.79), (0.93, 0.85), (0.2, 0.92), (0, 1)].map { Gradient.Stop(color: .black.opacity($0.0), location: $0.1) }, startPoint: .top, endPoint: .bottom))
                    .at(cx - mw / 2, 0.56 * p.h - mh / 2, mw, mh)
            }
        }.hudShadow().environment(\.layoutDirection, .leftToRight)
    }
    private func round(_ d: String, _ label: String, _ s: Double, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { ZStack { Circle().fill(Color(0x080b10, 0.35)).overlay(Circle().strokeBorder(.white.opacity(0.145), lineWidth: 1)); Icon(d: d, line: 1.8).frame(width: s, height: s).foregroundColor(Color(0xf7f6f2)) }.frame(width: 44, height: 44) }.buttonStyle(Press()).accessibilityLabel(label)
    }
    private var buttons: some View {
        HStack(spacing: 2) { if game.autopilot { round(game.showHUD ? Art.eye : Art.eyeOff, tr("Интерфейс"), 21) { game.showHUD.toggle(); game.showChrome() } }; autoPill; HUDMovieButton(game: game, movie: game.movie); round(Art.wiper, tr("Взмах щёток"), 23) { game.wipe() }; round(Art.pause, tr("Пауза"), 21) { game.pause() } }
            .at(p.w - p.r - 260, p.t, 260, 44, .trailing)
    }
    private var autoPill: some View {
        let on = game.autopilot
        return Button { game.toggleAutopilot() } label: {
            Text(verbatim: "AUTO").css(12, on ? 700 : 520, on ? Color(0x14181e) : Color(0xf7f6f2), ls: 1.1).frame(width: 58, height: 32)
                .background(Capsule().fill(on ? Color(0xffc48b) : Color(0x080b10, 0.35)).overlay(Capsule().strokeBorder(.white.opacity(on ? 0 : 0.145), lineWidth: 1))).frame(width: 62, height: 44)
        }.buttonStyle(Press()).accessibilityLabel(tr("Автопилот")).accessibilityAddTraits(on ? .isSelected : [])
    }
    /// Jan's steering controls, unchanged from the first version
    private func controls(_ h: HUDState) -> some View {
        let c = game.controls
        return ZStack(alignment: .topLeading) {
            VStack(alignment: .leading, spacing: 10) {
                speedo(h).hudShadow().allowsHitTesting(false)
                switch game.steering {
                case .slider: SteeringSliderControl { c.digitalSteer = false; c.steer = $0; game.haptics.steer($0) }.frame(width: 236, height: 68)
                case .buttons:
                    HStack(spacing: 12) {
                        MultiTouchHoldButton(iconName: "chevron.left", label: "") { on in c.digitalSteer = true; c.steer = on ? -1 : (c.steer < 0 ? 0 : c.steer) }.frame(width: 96, height: 68)
                        MultiTouchHoldButton(iconName: "chevron.right", label: "") { on in c.digitalSteer = true; c.steer = on ? 1 : (c.steer > 0 ? 0 : c.steer) }.frame(width: 96, height: 68)
                    }
                case .tilt:
                    HStack(spacing: 8) { Image(systemName: "gyroscope"); Text("TILT STEERING").font(.system(size: 11, weight: .semibold)).tracking(1.1) }
                        .foregroundStyle(.white.opacity(0.75)).padding(.horizontal, 14).padding(.vertical, 10).background(Color.black.opacity(0.38), in: Capsule()).overlay(Capsule().stroke(M34Palette.borderStroke, lineWidth: 1))
                }
            }.at(p.l, 0, 300, p.h - p.b, .bottomLeading)
            HStack(alignment: .bottom, spacing: 10) {
                MultiTouchHoldButton(iconName: "parkingsign.circle", label: tr("Ручник")) { c.handbrake = $0 ? 1 : 0; game.haptics.handbrake($0) }.frame(width: 74, height: 68)
                MultiTouchHoldButton(iconName: "chevron.down", label: tr("Тормоз")) { c.brake = $0 ? 1 : 0 }.frame(width: 74, height: 68)
                ThrottleSliderControl { c.throttle = $0 }.frame(width: 72, height: 176)
            }.at(p.w - p.r - 260, 0, 260, p.h - p.b, .bottomTrailing)
        }.environment(\.layoutDirection, .leftToRight)
    }
    private func speedo(_ h: HUDState) -> some View {
        HStack(alignment: .center, spacing: 8) {
            ZStack {
                let arc = VectorPath.path("M10 40A21.26 21.26 0 1 1 38 40").applying(CGAffineTransform(scaleX: 29 / 48, y: 29 / 48))
                arc.stroke(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                arc.trimmedPath(from: 0, to: max(0.001, h.rev)).stroke(Color.ember, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                Text(h.gear < 0 ? "R" : String(h.gear)).css(16, 380, Color(0xeef1f4), digits: true)
            }.frame(width: 29, height: 29)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(String(h.kmh)).css(34.17, 240, .paper, ls: -1.37, digits: true)
                Text(tr("км/ч")).textCase(.uppercase).css(10, 480, Color(0xc6cdd4), ls: 1.7)
            }
        }.frame(height: 34)
    }
}
private struct InviteView: View {
    let text: String, p: Stage
    @State private var on = false
    var body: some View {
        VStack(spacing: 4) {
            Text(tr(text).replacingOccurrences(of: "|", with: " ").replacingOccurrences(of: "{0}", with: "@mamon.xx")).css(13.63, 360, .paper, ls: 0.245).multilineTextAlignment(.center).lineSpacing(1)
            Text("@mamon.xx").css(13.63, 420, Color(0xe3e3e3), ls: 0.61)
        }.shadow(color: .black, radius: 1.5, y: 1).shadow(color: .black, radius: 4.5, y: 1).frame(width: max(180, p.w - p.l - p.r - 236 - 240 - 28))
            .at(p.l + 236 + 14, 0, p.w - p.l - p.r - 236 - 240 - 28, p.h - max(10, p.b - 8), .bottom).allowsHitTesting(false).opacity(on ? 0.97 : 0)
            .onAppear { withAnimation(.easeOut(duration: 0.8).delay(1.2)) { on = true }; withAnimation(.easeIn(duration: 0.8).delay(5.8)) { on = false } }
    }
}
/// crash and finish screens
struct EndView: View {
    @ObservedObject var game: Game
    let p: Stage; @State private var shown = false
    var body: some View {
        let crash = game.mode == .crash
        ZStack(alignment: .topLeading) {
            if crash {
                LinearGradient(stops: [.init(color: Color(0x100306, 0.92), location: 0), .init(color: Color(0x210609, 0.3), location: 0.39), .init(color: .clear, location: 0.72)], startPoint: .bottom, endPoint: .top)
                RadialGradient(colors: [.clear, Color(0x3a0508, 0.45)], center: .center, startRadius: p.h * 0.45, endRadius: p.w * 0.62)
            } else { LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: Color(0x010203, 0.376), location: 0.43), .init(color: Color(0x010203, 0.855), location: 1)], startPoint: .top, endPoint: .bottom) }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) { Rectangle().fill(crash ? Color.ember : .paper).frame(width: 22, height: 1); Text(game.end.tag).textCase(.uppercase).css(10, 650, .paper, ls: 2.1, digits: true) }.textShadow()
                Text(game.end.total).css(40.2, 330, Color(0xf7f6f2), ls: -1, digits: true).textShadow().padding(.top, 8)
                if !game.end.text.isEmpty { Text(game.end.text).css(15, 400, Color(0xe2e2e2)).padding(.top, 14) }
                HStack(spacing: 8) {
                    PanelButton(text: tr(crash ? "На старт" : "Ещё заезд"), primary: true, weight: 620, r: 9) { game.restart(toGrid: true) }.frame(width: 118, height: 44)
                    PanelButton(text: tr("Меню"), size: 14, weight: 400, r: 9) { game.restart(toGrid: false) }.frame(width: 72, height: 44)
                }.padding(.top, 20)
            }.at(p.l, 0, p.w * 0.7, p.h - p.b - 6, .bottomLeading)
            HStack(spacing: 5) {
                square(game.muted ? Art.mute : Art.sound, tr(game.muted ? "Включить звук" : "Выключить звук"), game.muted ? .ink : Color(0xffb27a)) { game.muted.toggle() }
                square(Art.menu, tr("Настройки"), .ink) { if game.mode == .done { game.pause() } else { game.restart(toGrid: false) } }
            }.at(p.w - p.r - 95, p.t, 95, 44, .trailing)
        }.opacity(shown ? 1 : 0).onAppear { withAnimation(.easeOut(duration: 0.55)) { shown = true } }
    }
    private func square(_ d: String, _ l: String, _ c: Color, _ act: @escaping () -> Void) -> some View { Button(action: act) { Icon(d: d).frame(width: 19, height: 19).foregroundColor(c).frame(width: 44, height: 44).background(Glass(fill: Color(0x101115, 0.54), line: .white.opacity(0.133))) }.buttonStyle(Press()).accessibilityLabel(l) }
}
