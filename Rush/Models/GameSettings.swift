import Foundation
import Combine

enum TrafficMode: String, CaseIterable, Identifiable, Codable {
    case light = "light"
    case balanced = "balanced"
    case heavy = "heavy"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .light: return "LIGHT"
        case .balanced: return "RUSH"
        case .heavy: return "HEAVY"
        }
    }

    var subtitle: String {
        switch self {
        case .light: return "Sprints + Clean Cuts"
        case .balanced: return "Dense Packs • Fast Weaving"
        case .heavy: return "Maximum Density • Tight Gaps"
        }
    }

    var scoreMultiplier: Double {
        switch self {
        case .light: return 1.0
        case .balanced: return 1.4
        case .heavy: return 2.0
        }
    }
}

enum ControlScheme: String, CaseIterable, Identifiable, Codable {
    case buttons = "buttons"
    case drag = "drag"
    case tilt = "tilt"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .buttons: return "Touch Buttons"
        case .drag: return "Thumb Slider"
        case .tilt: return "Tilt Steer"
        }
    }

    var description: String {
        switch self {
        case .buttons: return "Crisp left/right pads with progressive speed curve"
        case .drag: return "Slide left thumb for direct analog weaving precision"
        case .tilt: return "Steer by tilting your iPhone like a wheel"
        }
    }
}

enum CameraPreset: String, CaseIterable, Identifiable, Codable {
    case cockpit = "cockpit"
    case hood = "hood"
    case chaseClose = "chaseClose"
    case chaseFar = "chaseFar"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .cockpit: return "POV"
        case .hood: return "HOOD"
        case .chaseClose: return "CHASE"
        case .chaseFar: return "WIDE"
        }
    }

    var displayName: String {
        switch self {
        case .cockpit: return "Driver POV"
        case .hood: return "Hood"
        case .chaseClose: return "Chase"
        case .chaseFar: return "Wide"
        }
    }

    var symbolName: String {
        switch self {
        case .cockpit: return "steeringwheel"
        case .hood: return "car.fill"
        case .chaseClose: return "video.fill"
        case .chaseFar: return "viewfinder"
        }
    }

    var next: CameraPreset {
        switch self {
        case .cockpit: return .hood
        case .hood: return .chaseClose
        case .chaseClose: return .chaseFar
        case .chaseFar: return .cockpit
        }
    }
}

enum TimeOfDay: String, CaseIterable, Identifiable, Codable {
    case daylight = "daylight"
    case sunset = "sunset"
    case midnight = "midnight"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .daylight: return "DAY"
        case .sunset: return "DUSK"
        case .midnight: return "NIGHT"
        }
    }
}

final class GameSettings: ObservableObject {
    @Published var selectedCarID: String {
        didSet { UserDefaults.standard.set(selectedCarID, forKey: "rush.carID") }
    }
    @Published var selectedPaintIndices: [String: Int] {
        didSet {
            if let data = try? JSONEncoder().encode(selectedPaintIndices) {
                UserDefaults.standard.set(data, forKey: "rush.paintIndices")
            }
        }
    }
    @Published var trafficMode: TrafficMode {
        didSet { UserDefaults.standard.set(trafficMode.rawValue, forKey: "rush.trafficMode") }
    }
    @Published var maxLives: Int {
        didSet { UserDefaults.standard.set(maxLives, forKey: "rush.maxLives") }
    }
    @Published var controlScheme: ControlScheme {
        didSet { UserDefaults.standard.set(controlScheme.rawValue, forKey: "rush.controlScheme") }
    }
    @Published var cameraPreset: CameraPreset {
        didSet { UserDefaults.standard.set(cameraPreset.rawValue, forKey: "rush.cameraPresetV2") }
    }
    @Published var timeOfDay: TimeOfDay {
        didSet { UserDefaults.standard.set(timeOfDay.rawValue, forKey: "rush.timeOfDayV2") }
    }
    @Published var autoGas: Bool {
        didSet { UserDefaults.standard.set(autoGas, forKey: "rush.autoGas") }
    }
    @Published var manualShifting: Bool {
        didSet { UserDefaults.standard.set(manualShifting, forKey: "rush.manualShifting") }
    }
    @Published var soundVolume: Float {
        didSet { UserDefaults.standard.set(soundVolume, forKey: "rush.soundVolume") }
    }
    @Published var hapticsEnabled: Bool {
        didSet { UserDefaults.standard.set(hapticsEnabled, forKey: "rush.hapticsEnabled") }
    }
    @Published var steeringSensitivity: Float {
        didSet { UserDefaults.standard.set(steeringSensitivity, forKey: "rush.steerSens") }
    }

    var selectedCar: CarSpec {
        CarSpec.car(for: selectedCarID)
    }

    func paintSwatch(for car: CarSpec) -> PaintSwatch {
        let idx = selectedPaintIndices[car.id] ?? 0
        guard idx >= 0 && idx < car.paints.count else { return car.paints[0] }
        return car.paints[idx]
    }

    func setPaintIndex(_ index: Int, for carID: String) {
        selectedPaintIndices[carID] = index
    }

    init() {
        let defaults = UserDefaults.standard
        let savedCar = defaults.string(forKey: "rush.carID") ?? "hypercar"
        let validIDs = Set(CarSpec.allCars.map(\.id))
        self.selectedCarID = validIDs.contains(savedCar) ? savedCar : "hypercar"

        if let data = defaults.data(forKey: "rush.paintIndices"),
           let decoded = try? JSONDecoder().decode([String: Int].self, from: data) {
            self.selectedPaintIndices = decoded
        } else {
            self.selectedPaintIndices = ["raptor": 0, "hypercar": 0, "megacar": 0]
        }

        self.trafficMode = TrafficMode(rawValue: defaults.string(forKey: "rush.trafficMode") ?? "") ?? .balanced
        let savedLives = defaults.integer(forKey: "rush.maxLives")
        self.maxLives = (savedLives == 3 || savedLives == 5) ? savedLives : 3
        self.controlScheme = ControlScheme(rawValue: defaults.string(forKey: "rush.controlScheme") ?? "") ?? .buttons
        self.cameraPreset = CameraPreset(rawValue: defaults.string(forKey: "rush.cameraPresetV2") ?? "")
            ?? CameraPreset(rawValue: defaults.string(forKey: "rush.cameraPreset") ?? "")
            ?? .cockpit
        self.timeOfDay = TimeOfDay(rawValue: defaults.string(forKey: "rush.timeOfDayV2") ?? "")
            ?? TimeOfDay(rawValue: defaults.string(forKey: "rush.timeOfDay") ?? "")
            ?? .daylight
        self.autoGas = defaults.bool(forKey: "rush.autoGas")
        self.manualShifting = defaults.bool(forKey: "rush.manualShifting")
        self.soundVolume = defaults.object(forKey: "rush.soundVolume") != nil ? defaults.float(forKey: "rush.soundVolume") : 0.88
        self.hapticsEnabled = defaults.object(forKey: "rush.hapticsEnabled") != nil ? defaults.bool(forKey: "rush.hapticsEnabled") : true
        self.steeringSensitivity = defaults.object(forKey: "rush.steerSens") != nil ? defaults.float(forKey: "rush.steerSens") : 1.0
    }
}
