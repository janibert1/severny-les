import SwiftUI
import UIKit

// Shared warm amber/sand accent matching drive-v87.jpg
enum M34Palette {
    static let accent = Color(red: 0.85, green: 0.69, blue: 0.53)
    static let accentUI = UIColor(red: 0.85, green: 0.69, blue: 0.53, alpha: 1.0)
    static let glassFill = Color.black.opacity(0.42)
    static let borderStroke = Color(red: 0.85, green: 0.69, blue: 0.53).opacity(0.62)
    static let danger = Color(red: 0.94, green: 0.30, blue: 0.24)
}

// MARK: - True Multi-Touch Horizontal Steering Slider

struct SteeringSliderControl: UIViewRepresentable {
    var onChange: (Double) -> Void

    func makeUIView(context: Context) -> HorizontalSteerSliderView {
        let v = HorizontalSteerSliderView()
        v.onChange = onChange
        return v
    }

    func updateUIView(_ uiView: HorizontalSteerSliderView, context: Context) {
        uiView.onChange = onChange
    }
}

final class HorizontalSteerSliderView: UIView {
    var onChange: ((Double) -> Void)?
    private var value: CGFloat = 0 // -1..+1
    private var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouch == nil, let t = touches.first {
            activeTouch = t
            updateFromTouch(t)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let active = activeTouch, touches.contains(active) {
            updateFromTouch(active)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let active = activeTouch, touches.contains(active) {
            activeTouch = nil
            value = 0
            onChange?(0)
            setNeedsDisplay()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private func updateFromTouch(_ touch: UITouch) {
        let pt = touch.location(in: self)
        let pad: CGFloat = 34
        let usable = max(1, bounds.width - pad * 2)
        let norm = ((pt.x - pad) / usable) * 2.0 - 1.0
        value = max(-1.0, min(1.0, norm))
        onChange?(Double(value))
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let r = rect.insetBy(dx: 1.5, dy: 1.5)
        let path = UIBezierPath(roundedRect: r, cornerRadius: 16)
        UIColor.black.withAlphaComponent(0.40).setFill()
        path.fill()
        M34Palette.accentUI.withAlphaComponent(0.68).setStroke()
        path.lineWidth = 1.4
        path.stroke()

        let cy = r.midY
        let pad: CGFloat = 34
        let trackLeft = r.minX + pad
        let trackRight = r.maxX - pad
        let midX = r.midX

        // Track rail
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.24).cgColor)
        ctx.setLineWidth(3.0)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: trackLeft, y: cy))
        ctx.addLine(to: CGPoint(x: trackRight, y: cy))
        ctx.strokePath()

        // Active fill from center to thumb
        let thumbX = midX + value * ((trackRight - trackLeft) * 0.5)
        ctx.setStrokeColor(M34Palette.accentUI.withAlphaComponent(0.85).cgColor)
        ctx.setLineWidth(3.5)
        ctx.move(to: CGPoint(x: midX, y: cy))
        ctx.addLine(to: CGPoint(x: thumbX, y: cy))
        ctx.strokePath()

        // Center notch tick
        ctx.setStrokeColor(M34Palette.accentUI.withAlphaComponent(0.8).cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: midX, y: cy - 11))
        ctx.addLine(to: CGPoint(x: midX, y: cy + 11))
        ctx.strokePath()

        // Left / right chevrons (< >)
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(1.6)
        ctx.move(to: CGPoint(x: r.minX + 18, y: cy - 5))
        ctx.addLine(to: CGPoint(x: r.minX + 12, y: cy))
        ctx.addLine(to: CGPoint(x: r.minX + 18, y: cy + 5))
        ctx.move(to: CGPoint(x: r.maxX - 18, y: cy - 5))
        ctx.addLine(to: CGPoint(x: r.maxX - 12, y: cy))
        ctx.addLine(to: CGPoint(x: r.maxX - 18, y: cy + 5))
        ctx.strokePath()

        // Circular warm amber thumb with two vertical grip bars (identical to drive-v87.jpg!)
        let thumbR: CGFloat = 19
        let thumbRect = CGRect(x: thumbX - thumbR, y: cy - thumbR, width: thumbR * 2, height: thumbR * 2)
        M34Palette.accentUI.setFill()
        ctx.fillEllipse(in: thumbRect)
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.65).cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: thumbX - 3.5, y: cy - 6))
        ctx.addLine(to: CGPoint(x: thumbX - 3.5, y: cy + 6))
        ctx.move(to: CGPoint(x: thumbX + 3.5, y: cy - 6))
        ctx.addLine(to: CGPoint(x: thumbX + 3.5, y: cy + 6))
        ctx.strokePath()
    }
}

// MARK: - True Multi-Touch Vertical Throttle Slider

struct ThrottleSliderControl: UIViewRepresentable {
    var onChange: (Double) -> Void

    func makeUIView(context: Context) -> VerticalThrottleSliderView {
        let v = VerticalThrottleSliderView()
        v.onChange = onChange
        return v
    }

    func updateUIView(_ uiView: VerticalThrottleSliderView, context: Context) {
        uiView.onChange = onChange
    }
}

final class VerticalThrottleSliderView: UIView {
    var onChange: ((Double) -> Void)?
    private var value: CGFloat = 0 // 0..1
    private var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        isOpaque = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouch == nil, let t = touches.first {
            activeTouch = t
            updateFromTouch(t)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let active = activeTouch, touches.contains(active) {
            updateFromTouch(active)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let active = activeTouch, touches.contains(active) {
            activeTouch = nil
            value = 0
            onChange?(0)
            setNeedsDisplay()
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private func updateFromTouch(_ touch: UITouch) {
        let pt = touch.location(in: self)
        let topPad: CGFloat = 30
        let botPad: CGFloat = 24
        let usable = max(1, bounds.height - topPad - botPad)
        let norm = 1.0 - (pt.y - topPad) / usable
        value = max(0.0, min(1.0, norm))
        onChange?(Double(value))
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let r = rect.insetBy(dx: 1.5, dy: 1.5)
        let path = UIBezierPath(roundedRect: r, cornerRadius: 16)
        UIColor.black.withAlphaComponent(0.40).setFill()
        path.fill()
        M34Palette.accentUI.withAlphaComponent(0.68).setStroke()
        path.lineWidth = 1.4
        path.stroke()

        let cx = r.midX
        let topY = r.minY + 30
        let botY = r.maxY - 24
        let thumbY = botY - value * (botY - topY)

        // Track background
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(3.5)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: cx, y: topY))
        ctx.addLine(to: CGPoint(x: cx, y: botY))
        ctx.strokePath()

        // Active amber fill up to thumb
        ctx.setStrokeColor(M34Palette.accentUI.cgColor)
        ctx.setLineWidth(4.0)
        ctx.move(to: CGPoint(x: cx, y: botY))
        ctx.addLine(to: CGPoint(x: cx, y: thumbY))
        ctx.strokePath()

        // Up chevron at top
        ctx.setStrokeColor(UIColor.white.withAlphaComponent(0.62).cgColor)
        ctx.setLineWidth(1.6)
        ctx.move(to: CGPoint(x: cx - 6, y: r.minY + 17))
        ctx.addLine(to: CGPoint(x: cx, y: r.minY + 11))
        ctx.addLine(to: CGPoint(x: cx + 6, y: r.minY + 17))
        ctx.strokePath()

        // Circular warm amber thumb with two horizontal grip bars
        let thumbR: CGFloat = 17
        let thumbRect = CGRect(x: cx - thumbR, y: thumbY - thumbR, width: thumbR * 2, height: thumbR * 2)
        M34Palette.accentUI.setFill()
        ctx.fillEllipse(in: thumbRect)
        ctx.setStrokeColor(UIColor.black.withAlphaComponent(0.65).cgColor)
        ctx.setLineWidth(2.0)
        ctx.move(to: CGPoint(x: cx - 6, y: thumbY - 3))
        ctx.addLine(to: CGPoint(x: cx + 6, y: thumbY - 3))
        ctx.move(to: CGPoint(x: cx - 6, y: thumbY + 3))
        ctx.addLine(to: CGPoint(x: cx + 6, y: thumbY + 3))
        ctx.strokePath()
    }
}

// MARK: - True Multi-Touch Hold Button (Handbrake / Brake / Steer Left-Right)

struct MultiTouchHoldButton: UIViewRepresentable {
    let iconName: String
    let label: String
    var onPressedChange: (Bool) -> Void

    func makeUIView(context: Context) -> HoldControlView {
        let v = HoldControlView()
        v.configure(iconName: iconName, label: label, onChange: onPressedChange)
        return v
    }

    func updateUIView(_ uiView: HoldControlView, context: Context) {
        uiView.configure(iconName: iconName, label: label, onChange: onPressedChange)
    }
}

final class HoldControlView: UIView {
    private var iconName = ""
    private var labelText = ""
    private var onChange: ((Bool) -> Void)?
    private var isHeld = false
    private var activeTouch: UITouch?

    private let iconView = UIImageView()
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        layer.cornerRadius = 15
        layer.borderWidth = 1.2
        layer.borderColor = UIColor.white.withAlphaComponent(0.28).cgColor
        backgroundColor = UIColor.black.withAlphaComponent(0.42)

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .white
        iconView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 11, weight: .medium)
        titleLabel.textColor = UIColor.white.withAlphaComponent(0.86)
        titleLabel.textAlignment = .center
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [iconView, titleLabel])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 22),
            iconView.heightAnchor.constraint(equalToConstant: 22),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(iconName: String, label: String, onChange: @escaping (Bool) -> Void) {
        self.iconName = iconName
        self.labelText = label
        self.onChange = onChange
        let cfg = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        iconView.image = UIImage(systemName: iconName, withConfiguration: cfg)
        titleLabel.text = label
        titleLabel.isHidden = label.isEmpty
    }

    private func setHeld(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        backgroundColor = held ? M34Palette.accentUI.withAlphaComponent(0.32) : UIColor.black.withAlphaComponent(0.42)
        layer.borderColor = held ? M34Palette.accentUI.cgColor : UIColor.white.withAlphaComponent(0.28).cgColor
        onChange?(held)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouch == nil, let t = touches.first {
            activeTouch = t
            setHeld(true)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let active = activeTouch, touches.contains(active) {
            activeTouch = nil
            setHeld(false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }
}
