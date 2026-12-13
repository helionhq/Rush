import Foundation
import SwiftUI
import UIKit

enum EngineSoundProfile: String, Codable, CaseIterable, Sendable {
    case superchargedV8    // Goliath Raptor-X: thunderous 7.0L big-block cross-plane V8 + roaring twin-screw supercharger whine
    case highRevV10        // Apex V10-X: screaming 9200 RPM 72-deg V10 howl, razor intake bark, millisecond sequential cracks
    case hyperJetV12       // Phantom Mach-X: stratospheric 10,800 RPM twin-turbo hybrid V12 jet shriek + violent sequential bangs
}

struct PaintSwatch: Identifiable, Hashable {
    let id: String
    let name: String
    let rgb: (CGFloat, CGFloat, CGFloat)
    let metalness: CGFloat
    let roughness: CGFloat

    var uiColor: UIColor {
        UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1.0)
    }

    var swiftUIColor: Color {
        Color(red: Double(rgb.0), green: Double(rgb.1), blue: Double(rgb.2))
    }

    static func == (lhs: PaintSwatch, rhs: PaintSwatch) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct CarSpec: Identifiable, Hashable {
    let id: String
    let displayName: String
    let subtitle: String
    let categoryTag: String
    let modelName: String
    let engineLabel: String
    let horsepower: Int
    let zeroToHundred: String
    let topSpeedKmh: Float
    let engineProfile: EngineSoundProfile

    // Dimensions (meters) for physics & collision hitbox
    let hitboxHalfWidth: Float
    let hitboxHalfLength: Float
    let visualHeight: Float
    let wheelbase: Float
    let wheelRadius: Float

    // Powertrain & Acceleration tuning
    let idleRPM: Float
    let redlineRPM: Float
    let shiftUpRPM: Float
    let shiftDownRPM: Float
    let gearRatios: [Float]          // Effective overall gear ratios
    let peakAccelMPS2: Float         // Launch & low-gear peak acceleration (m/s^2)
    let highSpeedPullFactor: Float   // Relentless pull above 200 km/h
    let aeroDragCoeff: Float         // Calibrated for smooth natural top-speed curve
    let brakeDecelMPS2: Float        // Braking deceleration (m/s^2)
    let engineBrakeMPS2: Float       // Lift-off engine braking (m/s^2)
    let shiftDuration: Float         // Seconds of ignition/torque cut during shift

    // Handling & Chassis Feel
    let maxLateralSpeed: Float            // Max lane-cutting speed (m/s)
    let steerResponsiveness: Float        // How briskly lateral velocity tracks input
    let steerDamping: Float               // Return-to-straight crispness
    let highSpeedStabilityFactor: Float   // Lateral speed damping at extreme speeds (lower = rawer/harder to tame!)
    let wakeSensitivity: Float            // Aero buffet kickback when slicing inches past traffic
    let maxVisualYawDeg: Float            // Visual yaw clamp
    let bodyRollFactor: Float             // Chassis roll angle per lateral G
    let accelPitchFactor: Float           // Nose-up squat on full throttle
    let brakePitchFactor: Float           // Nose-dive on braking

    // Chase Camera offset relative to car
    let cameraHeightOffset: Float
    let cameraDistanceOffset: Float

    // Paint swatches (realistic clearcoat PBR metalness so colors gleam cleanly)
    let paints: [PaintSwatch]

    // Stat bar ratings (0.0...1.0) for Garage display
    let accelRating: Double
    let topSpeedRating: Double
    let agilityRating: Double
    let presenceRating: Double

    static func == (lhs: CarSpec, rhs: CarSpec) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static let allCars: [CarSpec] = [
        // 1. GOLIATH RAPTOR-X — Super Big Mega Raptor-Style Baja Trophy Truck (Fast, Lifted, Commanding!)
        CarSpec(
            id: "raptor",
            displayName: "GOLIATH RAPTOR-X",
            subtitle: "Supercharged V8 Mega Baja Truck",
            categoryTag: "MEGA TRUCK",
            modelName: "car_raptor",
            engineLabel: "7.0L SC V8 • 8-SPD PERF",
            horsepower: 1150,
            zeroToHundred: "2.1s",
            topSpeedKmh: 362,
            engineProfile: .superchargedV8,
            hitboxHalfWidth: 1.07,
            hitboxHalfLength: 2.74,
            visualHeight: 2.04,
            wheelbase: 3.52,
            wheelRadius: 0.475,
            idleRPM: 780,
            redlineRPM: 6850,
            shiftUpRPM: 6680,
            shiftDownRPM: 3200,
            gearRatios: [4.45, 3.08, 2.24, 1.70, 1.33, 1.07, 0.88, 0.74],
            peakAccelMPS2: 16.5,
            highSpeedPullFactor: 1.32,
            aeroDragCoeff: 0.00048,
            brakeDecelMPS2: 26.8,
            engineBrakeMPS2: 3.2,
            shiftDuration: 0.072,
            maxLateralSpeed: 12.5,
            steerResponsiveness: 13.4,
            steerDamping: 15.0,
            highSpeedStabilityFactor: 0.18,
            wakeSensitivity: 0.62,
            maxVisualYawDeg: 10.5,
            bodyRollFactor: 0.48,
            accelPitchFactor: 0.36,
            brakePitchFactor: 0.42,
            cameraHeightOffset: 3.08,
            cameraDistanceOffset: 7.85,
            paints: [
                PaintSwatch(id: "raptor_orange", name: "Code Orange", rgb: (0.95, 0.30, 0.06), metalness: 0.36, roughness: 0.24),
                PaintSwatch(id: "raptor_avalanche", name: "Avalanche White", rgb: (0.90, 0.92, 0.94), metalness: 0.20, roughness: 0.20),
                PaintSwatch(id: "raptor_shadow", name: "Tactical Matte", rgb: (0.17, 0.19, 0.22), metalness: 0.34, roughness: 0.36),
                PaintSwatch(id: "raptor_cobalt", name: "Velocity Cobalt", rgb: (0.09, 0.34, 0.86), metalness: 0.42, roughness: 0.22)
            ],
            accelRating: 0.78,
            topSpeedRating: 0.65,
            agilityRating: 0.74,
            presenceRating: 1.0
        ),

        // 2. APEX V10-X — Track Hypercar (Balanced 405+ km/h Icon, Right in the Middle!)
        CarSpec(
            id: "hypercar",
            displayName: "APEX V10-X",
            subtitle: "Mid-Engine Aero Hypercar",
            categoryTag: "HYPERCAR",
            modelName: "car_hypercar",
            engineLabel: "5.2L V10 HYBRID • 7-SPD SEQ",
            horsepower: 1180,
            zeroToHundred: "1.7s",
            topSpeedKmh: 405,
            engineProfile: .highRevV10,
            hitboxHalfWidth: 0.99,
            hitboxHalfLength: 2.26,
            visualHeight: 1.15,
            wheelbase: 2.76,
            wheelRadius: 0.355,
            idleRPM: 1200,
            redlineRPM: 9200,
            shiftUpRPM: 9020,
            shiftDownRPM: 4800,
            gearRatios: [3.95, 2.76, 2.04, 1.56, 1.23, 0.99, 0.81],
            peakAccelMPS2: 18.0,
            highSpeedPullFactor: 1.32,
            aeroDragCoeff: 0.00068,
            brakeDecelMPS2: 31.5,
            engineBrakeMPS2: 4.1,
            shiftDuration: 0.048,
            maxLateralSpeed: 14.2,
            steerResponsiveness: 17.5,
            steerDamping: 19.5,
            highSpeedStabilityFactor: 0.16,
            wakeSensitivity: 1.0,
            maxVisualYawDeg: 13.0,
            bodyRollFactor: 0.16,
            accelPitchFactor: 0.17,
            brakePitchFactor: 0.24,
            cameraHeightOffset: 1.92,
            cameraDistanceOffset: 6.20,
            paints: [
                PaintSwatch(id: "hc_volcanic", name: "Volcanic Orange", rgb: (0.98, 0.31, 0.07), metalness: 0.36, roughness: 0.20),
                PaintSwatch(id: "hc_liquid", name: "Liquid Silver", rgb: (0.78, 0.82, 0.88), metalness: 0.52, roughness: 0.18),
                PaintSwatch(id: "hc_crimson", name: "Corsa Crimson", rgb: (0.86, 0.08, 0.14), metalness: 0.36, roughness: 0.20),
                PaintSwatch(id: "hc_obsidian", name: "Carbon Obsidian", rgb: (0.14, 0.15, 0.19), metalness: 0.38, roughness: 0.28)
            ],
            accelRating: 0.85,
            topSpeedRating: 0.74,
            agilityRating: 0.94,
            presenceRating: 0.88
        ),

        // 3. PHANTOM MACH-X — 580–600 km/h Extreme Speed-Record Prototype (Skill-Ceiling Monster!)
        CarSpec(
            id: "megacar",
            displayName: "PHANTOM MACH-X",
            subtitle: "Extreme 580+ KM/H Speed Prototype",
            categoryTag: "MEGACAR",
            modelName: "car_megacar",
            engineLabel: "6.5L TT V12 HYBRID • 8-SPD SEQ",
            horsepower: 1920,
            zeroToHundred: "1.1s",
            topSpeedKmh: 580,
            engineProfile: .hyperJetV12,
            hitboxHalfWidth: 1.01,
            hitboxHalfLength: 2.46,
            visualHeight: 1.10,
            wheelbase: 2.86,
            wheelRadius: 0.358,
            idleRPM: 1350,
            redlineRPM: 10800,
            shiftUpRPM: 10560,
            shiftDownRPM: 5600,
            gearRatios: [4.15, 2.95, 2.22, 1.72, 1.36, 1.10, 0.91, 0.76],
            peakAccelMPS2: 24.8,
            highSpeedPullFactor: 1.54,
            aeroDragCoeff: 0.00039,
            brakeDecelMPS2: 38.5,
            engineBrakeMPS2: 4.8,
            shiftDuration: 0.036,
            maxLateralSpeed: 17.4,
            steerResponsiveness: 20.8,
            steerDamping: 17.2,
            highSpeedStabilityFactor: 0.03,
            wakeSensitivity: 1.65,
            maxVisualYawDeg: 13.5,
            bodyRollFactor: 0.12,
            accelPitchFactor: 0.15,
            brakePitchFactor: 0.22,
            cameraHeightOffset: 1.84,
            cameraDistanceOffset: 6.45,
            paints: [
                PaintSwatch(id: "mega_titanium", name: "Mach Titanium", rgb: (0.76, 0.81, 0.89), metalness: 0.50, roughness: 0.16),
                PaintSwatch(id: "mega_cobalt", name: "Hyperion Blue", rgb: (0.06, 0.32, 0.92), metalness: 0.44, roughness: 0.18),
                PaintSwatch(id: "mega_stealth", name: "Exposed Carbon", rgb: (0.11, 0.12, 0.16), metalness: 0.38, roughness: 0.26),
                PaintSwatch(id: "mega_solar", name: "Solar Pearl", rgb: (0.94, 0.95, 0.97), metalness: 0.26, roughness: 0.16)
            ],
            accelRating: 1.0,
            topSpeedRating: 1.0,
            agilityRating: 1.0,
            presenceRating: 0.96
        )
    ]

    static func car(for id: String) -> CarSpec {
        allCars.first(where: { $0.id == id }) ?? allCars[1]
    }
}
