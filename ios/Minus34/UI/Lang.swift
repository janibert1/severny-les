import Foundation

/// The original's nine languages; keys are its Russian source strings.
enum Lang {
    static let codes = ["ru", "en", "de", "fr", "es", "pt", "ar", "ja", "zh"]
    static let names = ["Русский", "English", "Deutsch", "Français", "Español", "Português (Brasil)", "العربية", "日本語", "简体中文"]
    static let short = ["РУС", "EN", "DE", "FR", "ES", "PT", "عربي", "日本語", "中文"]
    private static let doc: [String: Any] = {
        let d = (try? Data(contentsOf: Bundle.minus34.appendingPathComponent("strings.json"))) ?? Data()
        return (try? JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }()
    private static let text = doc["text"] as? [String: [String]] ?? [:], radioText = doc["radio"] as? [String: [String]] ?? [:]
    static let glyphs = doc["glyphs"] as? [String: [Int]] ?? [:]
    static let countries = doc["countries"] as? [String: String] ?? [:]
    static let invites = doc["invites"] as? [String] ?? []
    static var help: String { (doc["help"] as? [String])?[index] ?? "" }
    /// nil follows the device
    static var chosen: String? = UserDefaults.standard.string(forKey: "minus34.language") { didSet { UserDefaults.standard.set(chosen, forKey: "minus34.language"); refresh() } }
    private static var device: String {
        for l in Locale.preferredLanguages { let c = String(l.prefix(2)).lowercased(); if codes.contains(c) { return c } }
        return "en"
    }
    private(set) static var code = chosen ?? device
    private(set) static var index = codes.firstIndex(of: chosen ?? device) ?? 1
    static func refresh() { code = chosen ?? device; index = codes.firstIndex(of: code) ?? 1 }
    static var rtl: Bool { code == "ar" }
    static var locale: Locale { Locale(identifier: ["ru": "ru_RU", "en": "en_US", "de": "de_DE", "fr": "fr_FR", "es": "es_ES", "pt": "pt_BR", "ar": "ar", "ja": "ja_JP", "zh": "zh_CN"][code]!) }

    static func tr(_ key: String, _ args: String...) -> String {
        var s = key
        if index > 0, let t = text[key], t.count >= index { s = t[index - 1] }
        for (i, a) in args.enumerated() { s = s.replacingOccurrences(of: "{\(i)}", with: a) }
        return s
    }
    static func radio(_ key: String) -> String { radioText[key].flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? key }
    static var decimal: String { ["ru", "de", "fr", "es", "pt"].contains(code) ? "," : "." }
    static func number(_ s: String) -> String { s.replacingOccurrences(of: ".", with: decimal) }
    static func number(_ v: Double) -> String { number(v == v.rounded() ? String(Int(v)) : String(format: "%g", v)) }
    static func unit(_ n: String, _ u: String) -> String { number(n) + (code == "ja" || code == "zh" ? "" : " ") + tr(u) }
    static func distance(_ m: Double) -> String { m < 1000 ? unit(String(Int(max(0, m))), "м") : unit(String(format: "%.3f", floor(m) / 1000), "км") }
    static func country(_ c: String) -> String { locale.localizedString(forRegionCode: c) ?? countries[c] ?? c }
}
@inline(__always) func tr(_ k: String, _ a: String...) -> String {
    var s = Lang.tr(k)
    for (i, x) in a.enumerated() { s = s.replacingOccurrences(of: "{\(i)}", with: x) }
    return s
}
/// m:ss.cc, always rounded down like the original's timer
func clock(_ t: Double) -> String { let c = Int(floor(max(0, t) * 100 + 1e-6)); return String(format: "%d:%02d.%02d", c / 6000, c / 100 % 60, c % 100) }
