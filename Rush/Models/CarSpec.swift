import Foundation
import SwiftUI
import UIKit

enum EngineSoundProfile: String, Codable, CaseIterable {
    case twinTurboV8       // M5-R: deep cross-plane V8 burble, crisp DCT ignition-cut bangs, turbo spool & BOV flutter
    case highRevV10        // Apex V10-X: screaming 9200 RPM 72-deg V10 howl, razor intake bark, millisecond sequential cracks
    case superchargedV8    // Titan RS-Q: heavy cross-plane V8 thunder + unmistakable rising supercharger whine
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

    // Powertrain & Acceleration tuning (all 3 are VERY fast with explosive pickup!)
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
    let maxLateralSpeed: Float       // Max lane-cutting speed (m/s)
    let steerResponsiveness: Float   // How briskly lateral velocity tracks input
    let steerDamping: Float          // Return-to-straight crispness
    let maxVisualYawDeg: Float       // Visual yaw clamp
    let bodyRollFactor: Float        // Chassis roll angle per lateral G
    let accelPitchFactor: Float      // Nose-up squat on full throttle
    let brakePitchFactor: Float      // Nose-dive on braking

    // Chase Camera offset relative to car
    let cameraHeightOffset: Float
    let cameraDistanceOffset: Float

    // Paint swatches (realistic clearcoat PBR metalness 0.28..0.48 so colors gleam instead of turning dark!)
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
        // 1. VALKYRIE M5-R — BMW M5 CS / F90 Competition inspired executive super-sedan
        CarSpec(
            id: "m5",
            displayName: "VALKYRIE M5-R",
            subtitle: "Twin-Turbo V8 Super-Sedan",
            categoryTag: "SPORT SEDAN",
            modelName: "car_m5",
            engineLabel: "4.4L TT V8 • 8-SPD DCT",
            horsepower: 740,
            zeroToHundred: "2.2s",
            topSpeedKmh: 342,
            engineProfile: .twinTurboV8,
            hitboxHalfWidth: 0.94,
            hitboxHalfLength: 2.34,
            visualHeight: 1.41,
            wheelbase: 2.96,
            wheelRadius: 0.355,
            idleRPM: 900,
            redlineRPM: 7500,
            shiftUpRPM: 7320,
            shiftDownRPM: 3700,
            gearRatios: [4.25, 2.95, 2.18, 1.66, 1.31, 1.05, 0.87, 0.74],
            peakAccelMPS2: 15.2,
            highSpeedPullFactor: 1.28,
            aeroDragCoeff: 0.00056,
            brakeDecelMPS2: 26.5,
            engineBrakeMPS2: 3.4,
            shiftDuration: 0.068,
            maxLateralSpeed: 12.6,
            steerResponsiveness: 14.5,
            steerDamping: 16.5,
            maxVisualYawDeg: 11.5,
            bodyRollFactor: 0.30,
            accelPitchFactor: 0.24,
            brakePitchFactor: 0.32,
            cameraHeightOffset: 2.18,
            cameraDistanceOffset: 6.45,
            paints: [
                PaintSwatch(id: "m5_emerald", name: "Frozen Emerald", rgb: (0.08, 0.38, 0.27), metalness: 0.38, roughness: 0.26),
                PaintSwatch(id: "m5_sapphire", name: "Midnight Sapphire", rgb: (0.09, 0.22, 0.52), metalness: 0.42, roughness: 0.22),
                PaintSwatch(id: "m5_chalk", name: "Alpine Chalk", rgb: (0.86, 0.88, 0.90), metalness: 0.18, roughness: 0.20),
                PaintSwatch(id: "m5_stealth", name: "Stealth Graphite", rgb: (0.22, 0.24, 0.28), metalness: 0.40, roughness: 0.32)
            ],
            accelRating: 0.92,
            topSpeedRating: 0.88,
            agilityRating: 0.93,
            presenceRating: 0.84
        ),

        // 2. APEX V10-X — Track Hypercar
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
            accelRating: 1.0,
            topSpeedRating: 1.0,
            agilityRating: 0.98,
            presenceRating: 0.90
        ),

        // 3. TITAN RS-Q — Super-SUV / Slightly Bigger Muscle Beast
        CarSpec(
            id: "suv",
            displayName: "TITAN RS-Q",
            subtitle: "Supercharged V8 Super-SUV",
            categoryTag: "SUPER SUV",
            modelName: "car_suv",
            engineLabel: "4.5L SC V8 • 8-SPD PERF",
            horsepower: 820,
            zeroToHundred: "2.3s",
            topSpeedKmh: 324,
            engineProfile: .superchargedV8,
            hitboxHalfWidth: 0.99,
            hitboxHalfLength: 2.42,
            visualHeight: 1.65,
            wheelbase: 3.00,
            wheelRadius: 0.405,
            idleRPM: 820,
            redlineRPM: 6900,
            shiftUpRPM: 6720,
            shiftDownRPM: 3300,
            gearRatios: [4.55, 3.12, 2.28, 1.72, 1.35, 1.08, 0.89, 0.75],
            peakAccelMPS2: 15.0,
            highSpeedPullFactor: 1.24,
            aeroDragCoeff: 0.00059,
            brakeDecelMPS2: 25.0,
            engineBrakeMPS2: 3.1,
            shiftDuration: 0.078,
            maxLateralSpeed: 11.8,
            steerResponsiveness: 12.8,
            steerDamping: 14.5,
            maxVisualYawDeg: 10.5,
            bodyRollFactor: 0.44,
            accelPitchFactor: 0.32,
            brakePitchFactor: 0.40,
            cameraHeightOffset: 2.62,
            cameraDistanceOffset: 6.95,
            paints: [
                PaintSwatch(id: "suv_graphite", name: "Satin Titanium", rgb: (0.28, 0.31, 0.36), metalness: 0.38, roughness: 0.30),
                PaintSwatch(id: "suv_burgundy", name: "Royal Crimson", rgb: (0.58, 0.07, 0.14), metalness: 0.38, roughness: 0.22),
                PaintSwatch(id: "suv_pearl", name: "Glacier White", rgb: (0.91, 0.92, 0.94), metalness: 0.20, roughness: 0.18),
                PaintSwatch(id: "suv_cobalt", name: "Electric Cobalt", rgb: (0.10, 0.34, 0.86), metalness: 0.42, roughness: 0.20)
            ],
            accelRating: 0.90,
            topSpeedRating: 0.84,
            agilityRating: 0.85,
            presenceRating: 1.0
        )
    ]

    static func car(for id: String) -> CarSpec {
        allCars.first(where: { $0.id == id }) ?? allCars[0]
    }
}
