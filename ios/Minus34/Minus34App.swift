import SwiftUI
import UIKit

@main
struct Minus34App: App {
    @StateObject private var game = Game()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            RootView(game: game).statusBarHidden(true).persistentSystemOverlays(.hidden).preferredColorScheme(.dark)
                .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
                .onChange(of: phase) { p in if p == .active { game.foreground() } else if p == .background { game.background() } else if game.mode == .run { game.pause() } }
        }
    }
}
/// the drawable may be smaller than the screen; the layer scales it up
struct Viewport: UIViewRepresentable {
    let game: Game
    final class MetalView: UIView {
        override class var layerClass: AnyClass { CAMetalLayer.self }
        weak var game: Game?; private var began = CGPoint.zero
        override func didMoveToWindow() { super.didMoveToWindow(); if let w = window { layer.contentsScale = w.screen.nativeScale; game?.load(layer as! CAMetalLayer) } }
        override func layoutSubviews() { super.layoutSubviews(); game?.resolutionChanged() }
        override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent?) { began = t.first!.location(in: self); game?.look(0, 0, bounds.width, began: true) }
        override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent?) { let q = t.first!.location(in: self); game?.look(q.x - began.x, q.y - began.y, bounds.width, began: false) }
        override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent?) { game?.endLook() }
        override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent?) { game?.endLook() }
    }
    func makeUIView(context: Context) -> MetalView { let v = MetalView(); v.backgroundColor = .black; v.game = game; return v }
    func updateUIView(_ v: MetalView, context: Context) {}
}
struct RootView: View {
    @ObservedObject var game: Game
    var body: some View {
        GeometryReader { g in
            let p = Stage(g)
            ZStack(alignment: .topLeading) {
                Color.black
                Viewport(game: game).opacity(game.mode == .ready ? game.fade : 1)
                switch game.mode {
                case .loading:
                    Color.black
                    if let f = game.failure { Text(f).css(13, 400, .quiet).at(40, 0, p.w - 80, p.h, .center) } else {
                        Text(tr("Подготовка трассы…")).css(14, 400, .quiet).at(0, 0, p.w, p.h, .center)
                        Rectangle().fill(Color.ember).frame(width: 160 * game.progress, height: 1).at(p.w / 2 - 80, p.h / 2 + 22, 160, 1)
                    }
                case .ready: TitleView(game: game, book: game.book, p: p)
                case .run: HUDView(game: game, hud: game.hud, p: p)
                case .pause: PauseView(game: game, p: p)
                case .audio: AudioView(game: game, p: p)
                case .seat: SeatView(game: game, p: p)
                case .crash, .done: EndView(game: game, p: p)
                }
                if game.radioOpen, let r = game.radio { RadioView(game: game, deck: r, p: p) }
                MoviePanel(game: game, movie: game.movie, p: p)
                if game.languageOpen { LanguageMenu(game: game, p: p) }
                if !game.toast.isEmpty { Text(game.toast).css(13).padding(.horizontal, 14).frame(height: 36).background(RoundedRectangle(cornerRadius: 8).fill(Color(0x101216, 0.78))).at(0, p.h - p.b - 46, p.w, 36, .center).allowsHitTesting(false) }
            }.frame(width: p.w, height: p.h).offset(x: -g.safeAreaInsets.leading, y: -g.safeAreaInsets.top)
        }.environment(\.layoutDirection, .leftToRight).ignoresSafeArea(.keyboard)
    }
}
