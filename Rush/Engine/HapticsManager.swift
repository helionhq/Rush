import Foundation
import UIKit

final class HapticsManager {
    private let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
    private let notification = UINotificationFeedbackGenerator()

    private var lastRumbleTime: TimeInterval = 0
    var isEnabled: Bool = true

    func prepare() {
        DispatchQueue.main.async {
            self.lightImpact.prepare()
            self.mediumImpact.prepare()
            self.heavyImpact.prepare()
            self.rigidImpact.prepare()
            self.notification.prepare()
        }
    }

    func playUpshift(intensity: Float) {
        guard isEnabled else { return }
        let clamped = CGFloat(min(max(intensity, 0.35), 1.0))
        DispatchQueue.main.async {
            self.rigidImpact.impactOccurred(intensity: clamped * 0.72)
            self.rigidImpact.prepare()
        }
    }

    func playDownshift() {
        guard isEnabled else { return }
        DispatchQueue.main.async {
            self.lightImpact.impactOccurred(intensity: 0.55)
            self.lightImpact.prepare()
        }
    }

    func playCleanCut(isCloseCall: Bool) {
        guard isEnabled else { return }
        DispatchQueue.main.async {
            if isCloseCall {
                self.mediumImpact.impactOccurred(intensity: 0.85)
                self.mediumImpact.prepare()
            } else {
                self.lightImpact.impactOccurred(intensity: 0.65)
                self.lightImpact.prepare()
            }
        }
    }

    func playThreadTheNeedle() {
        guard isEnabled else { return }
        DispatchQueue.main.async {
            self.notification.notificationOccurred(.success)
            self.notification.prepare()
        }
    }

    func playCollision() {
        guard isEnabled else { return }
        DispatchQueue.main.async {
            self.heavyImpact.impactOccurred(intensity: 1.0)
            self.notification.notificationOccurred(.error)
            self.heavyImpact.prepare()
        }
    }

    func playRumblePulse(now: TimeInterval) {
        guard isEnabled, now - lastRumbleTime > 0.085 else { return }
        lastRumbleTime = now
        DispatchQueue.main.async {
            self.lightImpact.impactOccurred(intensity: 0.35)
        }
    }

    func playUITap() {
        guard isEnabled else { return }
        DispatchQueue.main.async {
            self.lightImpact.impactOccurred(intensity: 0.5)
        }
    }
}
