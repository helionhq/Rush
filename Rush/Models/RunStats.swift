import Foundation
import Combine

struct CalloutEvent: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let points: Int
    let accentHex: UInt32
    let createdAt: TimeInterval
}

final class RunOverlayState: ObservableObject {
    @Published var isPaused: Bool = false
    @Published var isGameOver: Bool = false
}

final class RunHUDState: ObservableObject {
    let overlay = RunOverlayState()

    @Published var speedKmh: Int = 0
    @Published var rpmNormalized: Double = 0.12     // 0.0 ... 1.0
    @Published var rpmValue: Int = 900
    @Published var gear: Int = 1
    @Published var isShifting: Bool = false
    @Published var isRedline: Bool = false
    @Published var isBraking: Bool = false
    @Published var isBoostSurge: Bool = false

    @Published var score: Int = 0
    @Published var bestScore: Int = 0
    @Published var distanceKm: Double = 0.0
    @Published var topSpeedKmh: Int = 0

    @Published var livesRemaining: Int = 3
    @Published var maxLives: Int = 3
    @Published var activeTrafficMode: TrafficMode = .balanced
    @Published var isInvulnerable: Bool = false
    @Published var damageFlashAlpha: Double = 0.0
    @Published var speedLineIntensity: Double = 0.0

    @Published var comboCount: Int = 0
    @Published var comboMultiplier: Double = 1.0
    @Published var comboTimeRemaining: Double = 0.0 // 0.0 ... 1.0

    @Published var cleanCutsCount: Int = 0
    @Published var threadNeedlesCount: Int = 0
    @Published var bestCombo: Int = 0
    @Published var activeCallout: CalloutEvent?

    @Published var isNewBest: Bool = false

    var isPaused: Bool {
        get { overlay.isPaused }
        set {
            if overlay.isPaused != newValue {
                overlay.isPaused = newValue
            }
        }
    }

    var isGameOver: Bool {
        get { overlay.isGameOver }
        set {
            if overlay.isGameOver != newValue {
                overlay.isGameOver = newValue
            }
        }
    }

    // High score storage per traffic mode
    static func bestScore(for mode: TrafficMode) -> Int {
        UserDefaults.standard.integer(forKey: "rush.best.\(mode.rawValue)")
    }

    static func saveBestScore(_ score: Int, for mode: TrafficMode) -> Bool {
        let current = bestScore(for: mode)
        if score > current {
            UserDefaults.standard.set(score, forKey: "rush.best.\(mode.rawValue)")
            return true
        }
        return false
    }

    func reset(maxLives: Int, mode: TrafficMode) {
        self.speedKmh = 0
        self.rpmNormalized = 0.12
        self.rpmValue = 900
        self.gear = 1
        self.isShifting = false
        self.isRedline = false
        self.isBraking = false
        self.isBoostSurge = false

        self.score = 0
        self.bestScore = Self.bestScore(for: mode)
        self.distanceKm = 0.0
        self.topSpeedKmh = 0

        self.livesRemaining = maxLives
        self.maxLives = maxLives
        self.activeTrafficMode = mode
        self.isInvulnerable = false
        self.damageFlashAlpha = 0.0
        self.speedLineIntensity = 0.0

        self.comboCount = 0
        self.comboMultiplier = 1.0
        self.comboTimeRemaining = 0.0

        self.cleanCutsCount = 0
        self.threadNeedlesCount = 0
        self.bestCombo = 0
        self.activeCallout = nil

        self.isPaused = false
        self.isGameOver = false
        self.isNewBest = false
    }
}
