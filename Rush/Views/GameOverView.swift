import SwiftUI

struct GameOverView: View {
    @ObservedObject var hud: RunHUDState
    let car: CarSpec
    let trafficMode: TrafficMode
    let onRestart: () -> Void
    let onGarage: () -> Void
    @State private var didTriggerAction = false

    var body: some View {
        ZStack {
            Color.black.opacity(0.52).ignoresSafeArea()

            VStack(spacing: 16) {
                // Header
                VStack(spacing: 4) {
                    if hud.isNewBest {
                        Text("NEW HIGH SCORE!")
                            .font(.system(size: 11, weight: .black))
                            .tracking(2.0)
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .background(Color(red: 1.0, green: 0.76, blue: 0.18), in: Capsule())
                    }
                    Text("RUN OVER")
                        .font(.system(size: 30, weight: .black, design: .rounded))
                        .italic()
                        .tracking(3)
                        .foregroundStyle(.white)
                    Text("\(car.displayName)  •  \(trafficMode.title) TRAFFIC")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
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
                        .foregroundStyle(.white.opacity(0.60))
                }

                // Liquid Glass Telemetry Breakdown Grid
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        statCard(label: "TOP SPEED", value: "\(hud.topSpeedKmh)", unit: "KM/H")
                        statCard(label: "DISTANCE", value: String(format: "%.2f", hud.distanceKm), unit: "KM")
                        statCard(label: "CLEAN CUTS", value: "\(hud.cleanCutsCount)", unit: "PASSES")
                        if hud.threadNeedlesCount > 0 {
                            statCard(label: "SPLIT PASS", value: "\(hud.threadNeedlesCount)", unit: "THREADED")
                        } else {
                            statCard(label: "BEST COMBO", value: "x\(hud.bestCombo)", unit: "STREAK")
                        }
                    }
                }

                // Liquid Glass Action Buttons (Full-pill hit areas + 1-tap instant response!)
                GlassEffectContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        Button {
                            guard !didTriggerAction else { return }
                            didTriggerAction = true
                            onGarage()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "car.fill")
                                Text("GARAGE")
                            }
                            .font(.system(size: 14, weight: .black))
                            .tracking(1.4)
                            .foregroundStyle(.white)
                            .frame(width: 156, height: 50)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.clear.interactive(), in: .capsule)

                        Button {
                            guard !didTriggerAction else { return }
                            didTriggerAction = true
                            onRestart()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.counterclockwise")
                                Text("RACE AGAIN")
                            }
                            .font(.system(size: 16, weight: .black))
                            .tracking(1.6)
                            .foregroundStyle(.white)
                            .frame(width: 224, height: 50)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            .regular.tint(Color(red: 0.96, green: 0.28, blue: 0.14)).interactive(),
                            in: .capsule
                        )
                    }
                }
            }
            .padding(26)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(.horizontal, 36)
        }
    }

    private func statCard(label: String, value: String, unit: String) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 20, weight: .black, design: .monospaced))
                .foregroundStyle(.white)
            Text(unit)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(Color(red: 1.0, green: 0.52, blue: 0.28))
        }
        .frame(width: 96)
        .padding(.vertical, 10)
        .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
