import CoreMotion
import Foundation
import GameController

enum SteeringStyle: String, CaseIterable, Identifiable {
    case slider = "Slider", buttons = "Buttons", tilt = "Tilt"
    var id: String { rawValue }
}
/// Touch, tilt, controller and keyboard merged the way the original merges its devices.
final class Controls {
    var steer = 0.0, throttle = 0.0, brake = 0.0, handbrake = 0.0, digitalSteer = false
    var style = SteeringStyle.slider { didSet { tiltUpdates() } }
    var waitForTriggers = false
    /// controller buttons: pause, restart, confirm, wipers
    var onPause: () -> Void = {}, onRestart: () -> Void = {}, onConfirm: () -> Void = {}, onWipe: () -> Void = {}
    private let motion = CMMotionManager()
    private var tilt = 0.0, last: [Bool] = [false, false, false, false]

    /// what fingers on the screen are holding, so a change of driver need not drop it
    var held: (steer: Double, throttle: Double, brake: Double, handbrake: Double) {
        get { (steer, throttle, brake, handbrake) }
        set { (steer, throttle, brake, handbrake) = newValue; waitForTriggers = false }
    }
    func release() { steer = 0; throttle = 0; brake = 0; handbrake = 0; waitForTriggers = true }
    private func tiltUpdates() {
        guard style == .tilt, motion.isDeviceMotionAvailable else { motion.stopDeviceMotionUpdates(); tilt = 0; return }
        motion.deviceMotionUpdateInterval = 1 / 60
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let self, let g = m?.gravity else { return }
            let raw = max(-1, min(1, g.y * 2.1))
            self.tilt = abs(raw) < 0.05 ? 0 : raw
        }
    }
    func read(assist: Bool) -> CarInput {
        var a = style == .tilt && tilt != 0 ? tilt : steer, gas = throttle, stop = brake, hand = handbrake, digital = style == .buttons && digitalSteer
        if let g = GCController.current?.extendedGamepad ?? GCController.controllers().first?.extendedGamepad {
            let now = [g.buttonMenu.isPressed, g.buttonY.isPressed, g.buttonA.isPressed, g.buttonB.isPressed], act = [onPause, onRestart, onConfirm, onWipe]
            for i in 0..<4 where now[i] && !last[i] { act[i]() }
            last = now
            let v = Double(g.leftThumbstick.xAxis.value), k = max(0, min(1, (abs(v) - 0.092) / 0.908))
            if k > 0 { a = v < 0 ? -k : k; digital = false }
            var r = Double(g.rightTrigger.value), l = Double(g.leftTrigger.value)
            if waitForTriggers { if r <= 0.05 && l <= 0.05 { waitForTriggers = false } else { r = 0; l = 0 } }
            gas = max(gas, r); stop = max(stop, l); hand = max(hand, Double(g.rightShoulder.value))
        }
        if let k = GCKeyboard.coalesced?.keyboardInput {
            func on(_ c: GCKeyCode...) -> Double { c.contains { k.button(forKeyCode: $0)?.isPressed ?? false } ? 1 : 0 }
            let d = on(.keyD, .rightArrow) - on(.keyA, .leftArrow)
            if d != 0 { a = d; digital = true }
            gas = max(gas, on(.keyW, .upArrow)); stop = max(stop, on(.keyS, .downArrow)); hand = max(hand, on(.spacebar))
        }
        func unit(_ x: Double) -> Double { max(0, min(1, x)) }
        return CarInput(throttle: unit(gas), brake: unit(stop), steer: digital ? a.rounded() : max(-1, min(1, a)), handbrake: unit(hand), digital: digital, assist: assist)
    }
}
