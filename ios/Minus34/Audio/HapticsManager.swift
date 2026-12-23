import Foundation
import CoreHaptics
import UIKit

final class HapticsManager {
    private var engine: CHHapticEngine?
    private let lightGen = UIImpactFeedbackGenerator(style: .light)
    private let medGen = UIImpactFeedbackGenerator(style: .medium)
    private let heavyGen = UIImpactFeedbackGenerator(style: .heavy)
    private let notifGen = UINotificationFeedbackGenerator()

    init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            engine = try CHHapticEngine()
            engine?.playsHapticsOnly = true
            try engine?.start()
            engine?.resetHandler = { [weak self] in
                try? self?.engine?.start()
            }
        } catch {
            engine = nil
        }
    }

    func tapLight() {
        lightGen.impactOccurred(intensity: 0.65)
    }

    func tapMedium() {
        medGen.impactOccurred(intensity: 0.8)
    }

    func tapShift() {
        guard let engine else {
            lightGen.impactOccurred(intensity: 0.45)
            return
        }
        let intensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42)
        let sharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.72)
        let ev = CHHapticEvent(eventType: .hapticTransient, parameters: [intensity, sharpness], relativeTime: 0)
        if let pattern = try? CHHapticPattern(events: [ev], parameters: []),
           let player = try? engine.makePlayer(with: pattern) {
            try? player.start(atTime: 0)
        }
    }

    func impact(intensity level: Float) {
        guard let engine else {
            heavyGen.impactOccurred(intensity: CGFloat(level))
            return
        }
        let pInt = CHHapticEventParameter(parameterID: .hapticIntensity, value: min(1.0, max(0.15, level)))
        let pShp = CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.55)
        let ev = CHHapticEvent(eventType: .hapticContinuous, parameters: [pInt, pShp], relativeTime: 0, duration: 0.14)
        if let pattern = try? CHHapticPattern(events: [ev], parameters: []),
           let player = try? engine.makePlayer(with: pattern) {
            try? player.start(atTime: 0)
        }
    }

    func impactHeavy() {
        impact(intensity: 1.0)
        heavyGen.impactOccurred(intensity: 1.0)
    }

    func notifySuccess() {
        notifGen.notificationOccurred(.success)
    }
}
