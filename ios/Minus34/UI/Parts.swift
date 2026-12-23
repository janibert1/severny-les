import SwiftUI
import UIKit

struct Glass: View { var r = 9.0, fill = Color(0x0b0f14, 0.38), line = Color(0xeef4fa, 0.27); var body: some View { RoundedRectangle(cornerRadius: r).fill(fill).overlay(RoundedRectangle(cornerRadius: r).strokeBorder(line, lineWidth: 1)) } }
struct SheetBack: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16).fill(LinearGradient(stops: [.init(color: Color(0x191e24, 0.933), location: 0), .init(color: Color(0x101318, 0.96), location: 0.58), .init(color: Color(0x0d0f12, 0.96), location: 1)], startPoint: UnitPoint(x: 0.25, y: 0), endPoint: UnitPoint(x: 0.75, y: 1)))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color(0xeef5ff, 0.133), lineWidth: 1))
    }
}
/// the darkened, blurred picture behind a panel
struct Veil: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let v = PlainBlur(effect: UIBlurEffect(style: .dark)), t = UIView()
        t.backgroundColor = UIColor(red: 3 / 255, green: 6 / 255, blue: 10 / 255, alpha: 0.41); t.autoresizingMask = [.flexibleWidth, .flexibleHeight]; v.contentView.addSubview(t); return v
    }
    func updateUIView(_ v: UIView, context: Context) {}
    /// system blur reduced to the original's blur(16px) saturate(.8): no grey tint layer
    private final class PlainBlur: UIVisualEffectView {
        override func layoutSubviews() { super.layoutSubviews(); strip() }
        override func didMoveToWindow() { super.didMoveToWindow(); strip() }
        private func strip() {
            for s in subviews where s !== contentView {
                let kept = (s.layer.filters ?? []).compactMap { $0 as? NSObject }.filter { f in
                    let n = f.value(forKey: "name") as? String ?? ""
                    if n == "gaussianBlur" { f.setValue(16, forKey: "inputRadius"); return true }
                    if n == "colorSaturate" { f.setValue(0.8, forKey: "inputAmount"); return true }
                    return false
                }
                if kept.isEmpty { s.isHidden = true } else { s.layer.filters = kept }
            }
        }
    }
}
struct RoundClose: View {
    let act: () -> Void
    var body: some View { Button(action: act) { ZStack { Circle().fill(Color.white.opacity(0.043)); Icon(d: Art.close, line: 1.7).frame(width: 18, height: 18).foregroundColor(.ink) }.frame(width: 40, height: 40) }.buttonStyle(Press()).accessibilityLabel(tr("Закрыть")) }
}
/// thin white track with a round thumb; double tap restores the default
struct Range: View {
    @Binding var value: Double
    let lo: Double, hi: Double, step: Double; var home: Double? = nil, label = "", accent = Color.paper, thumb = 18.0, track = 3.0, enabled = true
    var body: some View {
        GeometryReader { g in
            let w = g.size.width - thumb, f = max(0, min(1, (value - lo) / (hi - lo)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color(0xebf1f8, 0.24)).frame(height: track)
                Capsule().fill(accent).frame(width: max(0, thumb / 2 + w * f), height: track)
                Circle().fill(accent == .paper ? Color.white : accent).frame(width: thumb, height: thumb).offset(x: w * f)
            }
            .frame(maxHeight: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { e in
                guard enabled else { return }
                let v = lo + Double(max(0, min(1, (e.location.x - thumb / 2) / w))) * (hi - lo), q = max(lo, min(hi, lo + ((v - lo) / step).rounded() * step))
                if q != value { value = q }
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { if let h = home, enabled { value = h } })
        }
        .opacity(enabled ? 1 : 0.55).environment(\.layoutDirection, .leftToRight)
        .accessibilityElement().accessibilityLabel(label).accessibilityValue(Lang.number(value)).accessibilityAdjustableAction { d in value = max(lo, min(hi, value + (d == .increment ? step : -step))) }
    }
}
struct Toggle34: View { let on: Bool; var w = 30.0, h = 17.0; var body: some View { ZStack(alignment: on ? .trailing : .leading) { Capsule().fill(on ? Color(0xd9534a) : Color.white.opacity(0.18)); Circle().fill(.white).padding(2.5) }.frame(width: w, height: h) } }
struct Segments<T: Hashable>: View {
    let items: [(T, String)], value: T, size: Double; let act: (T) -> Void
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items, id: \.0) { v, t in
                Button { act(v) } label: { Text(t).lineLimit(1).css(13, 450, v == value ? .white : Color(0xaab1bb)).padding(.horizontal, 9).frame(minWidth: 40, maxHeight: .infinity).background(RoundedRectangle(cornerRadius: 7).fill(v == value ? Color(0xe8eef5, 0.15) : .clear)) }
                    .buttonStyle(Press()).accessibilityAddTraits(v == value ? .isSelected : [])
            }
        }.padding(3).frame(height: size).background(RoundedRectangle(cornerRadius: 8).fill(Color(0x050609, 0.467)))
    }
}
struct PanelButton: View {
    let text: String; var primary = false, size = 15.0, weight = 450.0, r = 7.0; let act: () -> Void
    var body: some View {
        Button(action: act) {
            Text(text).lineLimit(1).minimumScaleFactor(0.7).css(size, primary && weight == 450 ? 450 : weight, primary ? Color(0x14181e) : .ink).padding(.horizontal, 6).frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: r).fill(primary ? Color(0xeeefed) : Color.white.opacity(0.043)).overlay(RoundedRectangle(cornerRadius: r).strokeBorder(Color.white.opacity(primary ? 0 : 0.133), lineWidth: 1)))
        }.buttonStyle(Press())
    }
}
struct Hair: View { var body: some View { Rectangle().fill(Color.hair).frame(height: 1) } }
struct Logo: View {
    let height: Double
    var body: some View {
        ZStack {
            Icon(d: "M9 43H36", box: CGSize(width: 208, height: 84), line: 5)
            Icon(d: "M50 18C53 9 61 5 72 5C85 5 93.5 12 93.5 23C93.5 33 86 40 73 40H68M73 40C88 40 96 47 96 59C96 71 86 79 72 79C60 79 51 74 48 64M144 5L112 55.5H163M151 30V78", box: CGSize(width: 208, height: 84), line: 5.6)
            Icon(d: "M181 5.5a8.5 8.5 0 1 0 0 17a8.5 8.5 0 1 0 0-17", box: CGSize(width: 208, height: 84), line: 4.3)
        }.foregroundColor(Color(0xfffefa)).frame(width: height * 208 / 84, height: height).accessibilityLabel("−34°")
    }
}
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ v: UIActivityViewController, context: Context) {}
}
