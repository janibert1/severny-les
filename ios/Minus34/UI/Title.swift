import SwiftUI

struct TitleView: View {
    @ObservedObject var game: Game
    @ObservedObject var book: DriverBook
    let p: Stage
    @Environment(\.openURL) private var open
    var body: some View {
        ZStack(alignment: .topLeading) {
            if game.page == .menu { menu } else {
                Color(0x080b11, 0.6); LinearGradient(colors: [Color(0x06090e, 0.35), .clear, Color(0x06090e, 0.35)], startPoint: .top, endPoint: .bottom)
                Logo(height: 26).at(0, p.t + 9, p.w, 26, .center)
                LanguageButton(game: game, framed: true).at(p.l, p.t, 120, 44)
                switch game.page {
                case .welcome: Welcome(game: game, book: book, p: p)
                case .country: CountryPicker(game: game, book: book, p: p)
                default: RecordsView(game: game, book: book, p: p)
                }
            }
        }
    }
    private var menu: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(stops: [.init(color: Color(0x03060a, 0.46), location: 0), .init(color: .clear, location: 0.31), .init(color: Color(0x03060a, 0.196), location: 0.6), .init(color: Color(0x03060a, 0.525), location: 1)], startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
            half(.rally, Art.rally, "Бесконечное ралли", p.l); half(.sprint, Art.sprint, "Спринт", p.w / 2)
            divider(true).at(p.w / 2 - 0.5, p.h * 0.262, 1, p.h * 0.137); divider(false).at(p.w / 2 - 0.5, p.h * 0.612, 1, p.h * 0.1)
            Logo(height: 24).at(0, p.h * 0.46 - 12, p.w, 24, .center).textShadow().allowsHitTesting(false)
            LanguageButton(game: game, framed: false).at(p.w / 2 - 40, p.h * 0.5, 80, 44, .center)
            HStack(spacing: 0) {
                dock(Art.person, (book.name ?? "").isEmpty ? tr("Гость") : book.name!, flag: book.country()) { game.page = .welcome }
                Rectangle().fill(.white.opacity(0.3)).frame(width: 1, height: 16).padding(.horizontal, 4)
                dock(Art.trophy, tr("Таблица рекордов"), flag: "") { game.page = .records }
            }.at(0, p.h * 0.7413, p.w, 44, .center)
            Button { game.pause() } label: { Icon(d: "M4 3h22M4 18h22M4 33h22", box: CGSize(width: 30, height: 36), line: 1.6).frame(width: 26, height: 30).foregroundColor(Color(0xf7f6f2)).opacity(0.88).frame(width: 44, height: 44) }.buttonStyle(Press()).accessibilityLabel(tr("Настройки")).at(p.l, p.h - p.b - 44, 44, 44)
            Button { open(URL(string: "https://www.instagram.com/mamon.xx/")!) } label: { HStack(spacing: 9) { Icon(d: Art.instagram, line: 1.7).frame(width: 17, height: 17); Text("mamon.xx").css(13, 450, .paper, ls: 0.455) }.foregroundColor(.paper).opacity(0.84).frame(height: 44) }.buttonStyle(Press()).at(p.w - p.r - 120, p.h - p.b - 44, 120, 44, .trailing)
            TitleMovieButton(game: game, movie: game.movie).at(p.w - p.r - 90 - 21 - 150, p.h - p.b - 44, 150, 44, .trailing)
            Button { game.openRadio() } label: { HStack(spacing: 6) { Text("♫").css(17, 600, Color(0xfe7955)); Text("Pioneer").css(14, 650, .white, ls: 0.2) }.frame(width: 100, height: 44).background(Glass(fill: Color(0x0a0c11, 0.686), line: .white.opacity(0.41))) }.buttonStyle(Press()).at(p.l, p.t, 100, 44)
        }
    }
    private func divider(_ up: Bool) -> some View { LinearGradient(colors: up ? [.clear, .white.opacity(0.5)] : [.white.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom).allowsHitTesting(false) }
    private func half(_ m: GameMode, _ d: String, _ t: String, _ x: Double) -> some View {
        Button { game.choose(m) } label: {
            VStack(spacing: 15) { Icon(d: d, box: Art.routeBox, line: 1.9).frame(width: 87.4, height: 49.2); Text(tr(t)).textCase(.uppercase).lineLimit(1).minimumScaleFactor(0.6).css(18.35, 300, .paper, ls: 0.826) }.foregroundColor(.paper).textShadow().frame(maxWidth: .infinity, maxHeight: .infinity)
        }.buttonStyle(Press()).at(x, p.h * 0.26, p.w / 2 - p.l, p.h * 0.4, .center)
    }
    private func dock(_ d: String, _ t: String, flag: String, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { HStack(spacing: 7) { if flag.isEmpty { Icon(d: d, line: 1.7).frame(width: 18, height: 18) } else { Flag(code: flag) }; Text(t).css(15, 440, Color(0xf3f4f6), ls: 0.15) }.foregroundColor(Color(0xf3f4f6)).textShadow().padding(.horizontal, 12).frame(height: 44) }.buttonStyle(Press())
    }
}
struct LanguageButton: View {
    @ObservedObject var game: Game; let framed: Bool
    var body: some View {
        Button { game.languageOpen = true } label: {
            HStack(spacing: framed ? 6 : 4) { Icon(d: Art.globe, line: 1.5).frame(width: framed ? 19 : 17, height: framed ? 19 : 17); Text(Lang.short[Lang.index]).css(13, 500, Color(0xf4f4f2), ls: framed ? 1.04 : 0.26); Icon(d: Art.down).frame(width: 13, height: 13).opacity(0.82) }
                .foregroundColor(Color(0xf4f4f2)).padding(.horizontal, framed ? 10 : 5).frame(height: 44).background { if framed { Glass(r: 8) } }
        }.buttonStyle(Press()).accessibilityLabel(tr("Язык"))
    }
}
struct LanguageMenu: View {
    @ObservedObject var game: Game; let p: Stage
    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(0x010309, 0.376).onTapGesture { game.languageOpen = false }
            ScrollView {
                VStack(spacing: 0) {
                    row(nil, tr("Как в браузере").isEmpty ? "" : (Lang.index == 1 ? "Device language" : tr("Как в браузере")), Lang.short[Lang.index]); Color.clear.frame(height: 5)
                    ForEach(Lang.codes.indices, id: \.self) { i in row(Lang.codes[i], Lang.names[i], Lang.codes[i].uppercased()) }
                }.padding(6)
            }.background(SheetBack()).clipShape(RoundedRectangle(cornerRadius: 13)).at(p.w / 2 - 145, p.t, 290, p.h - p.t - p.b)
        }
    }
    private func row(_ c: String?, _ t: String, _ code: String) -> some View {
        let on = Lang.chosen == c
        return Button { Lang.chosen = c; game.languageOpen = false; game.languageChanged() } label: {
            HStack(spacing: 8) { Circle().fill(on ? Color.ember : .clear).frame(width: 5, height: 5); Text(t).css(14, 430, .paper); Spacer(); Text(code).css(10, 450, .quiet, ls: 1) }.padding(.horizontal, 9).frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 7).fill(on ? Color.white.opacity(0.07) : .clear))
        }.buttonStyle(Press())
    }
}
struct Welcome: View {
    @ObservedObject var game: Game; @ObservedObject var book: DriverBook; let p: Stage
    @State private var name = ""; @State private var share = false; @FocusState private var focus: Bool
    private var clean: String { DriverBook.clean(name) }
    var body: some View {
        let x = p.w / 2 - 240, y = focus ? p.t + 46 : p.h * 0.327
        ZStack(alignment: .topLeading) {
            Text(tr("Как тебя называть?")).css(22, 340, .white, ls: 0.18).textShadow().at(x, y, 480, 27, .center)
            Text(tr("В таблице рекордов — твоё лучшее время в спринте и максимальная дистанция в бесконечном ралли.")).css(13, 400, Color(0xe3e5e9), ls: 0.2).multilineTextAlignment(.center).textShadow().at(x + 85, y + 30, 310, 38, .center)
            TextField("", text: $name, prompt: Text(tr("Имя или ник")).foregroundColor(.white.opacity(0.62))).font(.css(18, 400)).foregroundColor(.white).tint(.ember).focused($focus).submitLabel(.continue).autocorrectionDisabled().onSubmit(go).at(x, y + 74, 344, 44)
            Rectangle().fill(focus ? Color(0xff7863) : .white.opacity(0.4)).at(x, y + 122, 480, 1)
            Button(action: go) { HStack(spacing: 14) { Text(tr("Дальше")).lineLimit(1).minimumScaleFactor(0.7).css(14, 520, Color(0xeaeff3)); Icon(d: Art.arrow, line: 1.7).frame(width: 19, height: 19) }.foregroundColor(Color(0xeaeff3)).frame(width: 122, height: 44).background(Glass(r: 7, line: .white.opacity(0.32))) }
                .buttonStyle(Press()).disabled(!DriverBook.valid(clean)).opacity(DriverBook.valid(clean) ? 1 : 0.77).at(x + 358, y + 74, 122, 44)
            Button { share.toggle() } label: { HStack(spacing: 9) { Toggle34(on: share); Text(tr("Публиковать мои рекорды")).css(13, 450, Color(0xe3e5e9)) }.frame(height: 36) }.buttonStyle(Press()).at(x, y + 126, 300, 36)
            Button { book.choose(""); game.page = .menu } label: { Text(tr("Ехать без имени")).css(14, 450, Color(0xd0d5da), ls: 0.14).textShadow().frame(height: 36) }.buttonStyle(Press()).at(x + 300, y + 126, 180, 36, .trailing)
            Text(share ? tr("Имя, флаг и рекорды видны всем. Для проверки спринта сервер получает запись управления машиной.") : tr("Результат сохранён только на устройстве.")).css(11, 400, Color(0xc5cbd1), ls: 0.27).multilineTextAlignment(.center).textShadow().at(x, y + 164, 480, 30, .center)
        }.onAppear { name = book.name ?? ""; share = book.name.map { book.consent($0) } ?? false }.animation(.easeOut(duration: 0.2), value: focus)
    }
    private func go() { guard DriverBook.valid(clean) else { return }; let fresh = clean != book.name; book.choose(clean); book.setConsent(clean, share); focus = false; game.page = fresh || book.country().isEmpty ? .country : .menu }
}
struct CountryPicker: View {
    @ObservedObject var game: Game; @ObservedObject var book: DriverBook; let p: Stage
    @State private var query = ""
    private var list: [(String, String)] { Lang.countries.keys.map { ($0, Lang.country($0)) }.filter { query.isEmpty || $0.1.localizedCaseInsensitiveContains(query) || $0.0.caseInsensitiveCompare(query) == .orderedSame }.sorted { $0.1.localizedCompare($1.1) == .orderedAscending } }
    var body: some View {
        let x = p.w / 2 - 240, y = p.t + 50
        ZStack(alignment: .topLeading) {
            Text(tr("Откуда ты?")).css(22, 340, .white, ls: 0.18).textShadow().at(x, y, 480, 27, .center)
            Text(tr("Выбери страну. Её флаг появится рядом с именем в таблице рекордов.")).css(13, 400, Color(0xe3e5e9), ls: 0.2).textShadow().at(x, y + 28, 480, 20, .center)
            TextField("", text: $query, prompt: Text(tr("Поиск страны")).foregroundColor(.white.opacity(0.62))).font(.css(16)).foregroundColor(.white).tint(.ember).autocorrectionDisabled().at(x, y + 52, 480, 36)
            Rectangle().fill(.white.opacity(0.4)).at(x, y + 88, 480, 1)
            ScrollView { LazyVStack(spacing: 0) {
                if list.isEmpty { Text(tr("Ничего не найдено")).css(14, 400, .quiet).frame(height: 44) }
                ForEach(list, id: \.0) { c, n in
                    Button { book.setCountry(c); game.page = .menu } label: { HStack(spacing: 12) { Flag(code: c); Text(n).css(15, 400, .paper); Spacer(); Text(c).css(11, 450, .quiet, ls: 1) }.padding(.horizontal, 8).frame(height: 42).background(book.country() == c ? Color.white.opacity(0.08) : .clear) }.buttonStyle(Press())
                }
            } }.at(x, y + 92, 480, p.h - y - 92 - p.b - 38)
            HStack { link("Назад") { game.page = .welcome }; Spacer(); link("Без флага") { book.setCountry(""); game.page = .menu } }.at(x, p.h - p.b - 36, 480, 36)
        }
    }
    private func link(_ t: String, _ act: @escaping () -> Void) -> some View { Button(action: act) { Text(tr(t)).css(14, 450, Color(0xd0d5da), ls: 0.14).textShadow().frame(height: 36) }.buttonStyle(Press()) }
}
struct RecordsView: View {
    @ObservedObject var game: Game; @ObservedObject var book: DriverBook; let p: Stage
    @State private var mode = GameMode.rally; @State private var world = true
    @State private var rows: [DriverBook.Row] = []; @State private var total = 0; @State private var own: DriverBook.Row?; @State private var busy = false; @State private var failed = false; @State private var from = 0
    var body: some View {
        let w = min(590, p.w - p.l - p.r), x = (p.w - w) / 2, y = p.t + 48, bottom = p.h - p.b - 36
        ZStack(alignment: .topLeading) {
            Text(tr("Таблица рекордов")).css(19, 340, .white, ls: 0.15).textShadow().at(x, y, 220, 26)
            HStack(spacing: 16) {
                scope("В мире", true); scope("На устройстве", false)
                if world { Button { load(0) } label: { Icon(d: Art.refresh, line: 1.7).frame(width: 16, height: 16).foregroundColor(.quiet).frame(width: 30, height: 30) }.buttonStyle(Press()).accessibilityLabel(tr("Обновить таблицу")) }
            }.at(x + 220, y - 2, w - 220, 30, .trailing)
            tab(.rally, Art.rally, "Бесконечное ралли").at(x, y + 27, w * 0.485, 38); tab(.sprint, Art.sprint, "Спринт").at(x + w * 0.515, y + 27, w * 0.485, 38)
            HStack { Text("#").frame(width: 58, alignment: .leading); Text(tr("Имя")); Spacer(); Text(tr(mode == .rally ? "Дистанция" : "Время")) }.font(.css(11.34, 500)).tracking(0.45).foregroundColor(Color(0xc3c9ce)).padding(.horizontal, 6).frame(height: 22.5).background(Color(0x12191f)).at(x, y + 71, w, 22.5)
            ScrollView { LazyVStack(spacing: 0) {
                if from > 0 { more("К лидерам") { load(0) } }
                ForEach(rows) { line($0) }
                if rows.isEmpty { Text(tr(busy ? "Загружаем рекорды…" : failed ? "Нет связи с рейтингом. Личные рекорды доступны на устройстве." : world ? "Здесь пока нет результатов." : mode == .rally ? "Пока нет заездов в ралли." : "Пока никто не финишировал в спринте.")).css(14, 400, Color(0xced3d7)).multilineTextAlignment(.center).padding(.top, 12) }
                if world && !rows.isEmpty && from + rows.count < total { more("Показать ещё") { load(from + rows.count, append: true) } }
            } }.at(x, y + 93.5, w, bottom - y - 93.5 - (own == nil ? 0 : 34))
            if let o = own { Button { load(0, near: true) } label: { HStack { Text(tr("Ваше место")).css(12, 500, Color(0xffab95)); Text("\(o.rank)").css(14, 550, .white, digits: true); Spacer(); Text(value(o)).css(14, 450, .white, digits: true) }.padding(.horizontal, 6).frame(height: 32).background(Color(0x12191f, 0.95)) }.buttonStyle(Press()).at(x, bottom - 33, w, 32) }
            Button { game.page = .menu } label: { Text(tr("Назад")).css(14, 450, Color(0xd0d5da), ls: 0.14).textShadow().frame(width: 100, height: 36) }.buttonStyle(Press()).at(0, bottom, p.w, 36, .center)
        }.onAppear { load(0) }
    }
    private func value(_ r: DriverBook.Row) -> String { mode == .rally ? Lang.distance(r.score) : clock(r.score) }
    private func line(_ r: DriverBook.Row) -> some View {
        HStack(spacing: 8) { Text("\(r.rank)").css(13, 400, .quiet, digits: true).frame(width: 50, alignment: .leading); if !r.country.isEmpty { Flag(code: r.country) }; Text(r.name).lineLimit(1).css(14, r.own ? 550 : 420, r.own ? Color(0xffab95) : .paper); Spacer(); Text(value(r)).css(14, 420, r.own ? Color(0xffab95) : .paper, digits: true) }
            .padding(.horizontal, 6).frame(height: 32).background(r.own ? Color.white.opacity(0.055) : .clear).overlay(Hair(), alignment: .bottom)
    }
    private func more(_ t: String, _ act: @escaping () -> Void) -> some View { Button(action: act) { Text(tr(t)).css(13, 450, Color(0xd0d5da)).frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(Press()) }
    private func scope(_ t: String, _ v: Bool) -> some View { Button { world = v; load(0) } label: { Text(tr(t)).css(13, 450, world == v ? .white : Color(0xb9c1cb)).frame(height: 30) }.buttonStyle(Press()) }
    private func tab(_ m: GameMode, _ d: String, _ t: String) -> some View {
        Button { mode = m; load(0) } label: { HStack(spacing: 6) { Icon(d: d, box: Art.routeBox, line: 3).frame(width: 36, height: 20); Text(tr(t)).css(14, 450, mode == m ? .white : Color(0xb9c1cb)) }.foregroundColor(mode == m ? .white : Color(0xb9c1cb)).frame(maxWidth: .infinity, maxHeight: .infinity).overlay(Rectangle().fill(mode == m ? Color.ember : .white.opacity(0.2)).frame(height: 1), alignment: .bottom) }.buttonStyle(Press())
    }
    private func load(_ offset: Int, append: Bool = false, near: Bool = false) {
        let m = mode, w = world
        failed = false; if !append { rows = []; own = nil; from = 0 }
        guard w else { rows = book.local(m); total = rows.count; return }
        busy = true
        let id = book.name.flatMap { book.consent($0) ? book.playerId : nil }
        Task { @MainActor in
            let r = try? await OnlineBoard.list(m, offset: offset, near: near, player: id)
            guard m == mode, w == world else { return }
            busy = false
            if let r { rows = append ? rows + r.rows : r.rows; total = r.total; if !append { from = r.offset }; own = r.own } else { failed = rows.isEmpty }
        }
    }
}
