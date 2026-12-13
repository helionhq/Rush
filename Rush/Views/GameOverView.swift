import SwiftUI

struct GameOverView: View {
    @ObservedObject var hud: RunHUDState
    let car: CarSpec
    let trafficMode: TrafficMode
    let onRestart: () -> Void
    let onGarage: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.74).ignoresSafeArea()

            VStack(spacing: 16) {
                // Header
                VStack(spacing: 4) {
                    if hud.isNewBest {
                        Text("NEW HIGH SCORE!")
                            .font(.system(size: 11, weight: .black))
                            .tracking(2.0)
                            .foregroundColor(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color(red: 1.0, green: 0.74, blue: 0.16))
                            .clipShape(Capsule())
                    }
                    Text("RUN OVER")
                        .font(.system(size: 32, weight: .black, design: .rounded))
                        .italic()
                        .tracking(3)
                        .foregroundColor(.white)
                    Text("\(car.displayName)  •  \(trafficMode.title) TRAFFIC")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.65))
                }

                // Primary Score Readout
                VStack(spacing: 2) {
                    Text("\(hud.score.formatted())")
                        .font(.system(size: 46, weight: .black, design: .monospaced))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.white, Color(red: 1.0, green: 0.56, blue: 0.28)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    Text("BEST: \(hud.bestScore.formatted())")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                }

                // Telemetry Breakdown Grid
                HStack(spacing: 10) {
                    statCard(label: "TOP SPEED", value: "\(hud.topSpeedKmh)", unit: "KM/H")
                    statCard(label: "DISTANCE", value: String(format: "%.2f", hud.distanceKm), unit: "KM")
                    statCard(label: "CLEAN CUTS", value: "\(hud.cleanCutsCount)", unit: "PASSES")
                    if hud.threadNeedlesCount > 0 {
                        statCard(label: "NEEDLES", value: "\(hud.threadNeedlesCount)", unit: "THREADED")
                    } else {
                        statCard(label: "BEST COMBO", value: "x\(hud.bestCombo)", unit: "STREAK")
                    }
                }

                // Action Buttons (Instant 1-Tap Restart!)
                HStack(spacing: 12) {
                    Button(action: onGarage) {
                        HStack(spacing: 6) {
                            Image(systemName: "car.fill")
                            Text("GARAGE")
                        }
                        .font(.system(size: 14, weight: .black))
                        .tracking(1.4)
                        .foregroundColor(.white)
                        .frame(width: 150, height: 48)
                        .background(Color.white.opacity(0.14))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
                        )
                    }

                    Button(action: onRestart) {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.counterclockwise")
                            Text("RACE AGAIN")
                        }
                        .font(.system(size: 16, weight: .black))
                        .tracking(1.6)
                        .foregroundColor(.white)
                        .frame(width: 220, height: 48)
                        .background(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.38, blue: 0.14), Color(red: 0.94, green: 0.14, blue: 0.32)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: Color(red: 1.0, green: 0.24, blue: 0.24).opacity(0.45), radius: 12, y: 4)
                    }
                }
            }
            .padding(24)
            .background(Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.96))
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.15), lineWidth: 1.2)
            )
            .padding(.horizontal, 36)
        }
    }

    private func statCard(label: String, value: String, unit: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(1.0)
                .foregroundColor(.white.opacity(0.5))
            Text(value)
                .font(.system(size: 20, weight: .black, design: .monospaced))
                .foregroundColor(.white)
            Text(unit)
                .font(.system(size: 8, weight: .bold))
                .foregroundColor(Color(red: 1.0, green: 0.52, blue: 0.28))
        }
        .frame(width: 96)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
