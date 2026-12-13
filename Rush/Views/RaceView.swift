import SceneKit
import SwiftUI

struct RaceView: View {
    @ObservedObject var settings: GameSettings
    @StateObject private var hud = RunHUDState()
    @State private var controller: HighwaySceneController?
    @State private var showSettings = false
    @Environment(\.scenePhase) private var scenePhase

    let onExitToGarage: () -> Void

    var body: some View {
        ZStack {
            // 1. Fullscreen 120 FPS SceneKit 3D Viewport
            if let controller = controller {
                RaceSceneViewRepresentable(controller: controller)
                    .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }

            // 2. High-Speed Radial Speed Lines Overlay (> 210 km/h)
            if hud.speedLineIntensity > 0.02 {
                SpeedLinesOverlay(intensity: hud.speedLineIntensity, isSurge: hud.isBoostSurge)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            }

            // 3. Collision Damage Edge Vignette Flash
            if hud.damageFlashAlpha > 0.01 {
                RadialGradient(
                    colors: [.clear, .clear, Color.red.opacity(hud.damageFlashAlpha * 0.72)],
                    center: .center,
                    startRadius: 120,
                    endRadius: 520
                )
                .ignoresSafeArea()
                .allowsHitTesting(false)
            }

            // 4. Active Racing HUD + Multi-Touch Controls (responsive for iPhone SE 667pt landscape!)
            if !hud.isGameOver {
                GeometryReader { geo in
                    let isCompact = geo.size.width < 740
                    ZStack {
                        VStack(spacing: 0) {
                            topHUDBar
                            Spacer()
                            bottomControlsAndTelemetry(isCompact: isCompact)
                        }
                        .padding(.horizontal, isCompact ? 10 : 14)
                        .padding(.vertical, isCompact ? 8 : 10)

                        // Eye-level Clean Cut / Thread the Needle Callout right above telemetry!
                        if let callout = hud.activeCallout {
                            calloutBanner(callout)
                                .offset(y: isCompact ? 34 : 44)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }

            // 5. Pause Overlay
            if hud.isPaused && !hud.isGameOver {
                pauseOverlay
            }

            // 6. Game Over Summary Overlay (uses captured run mode, never mutable pause settings!)
            if hud.isGameOver {
                GameOverView(
                    hud: hud,
                    car: settings.selectedCar,
                    trafficMode: hud.activeTrafficMode,
                    onRestart: {
                        controller?.startNewRun()
                    },
                    onGarage: {
                        controller?.stopSession()
                        onExitToGarage()
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .defersSystemGestures(on: .all)
        .onChange(of: scenePhase) { newPhase in
            if newPhase != .active && !hud.isGameOver && !hud.isPaused {
                controller?.pauseRun()
            }
        }
        .onAppear {
            if controller == nil {
                let ctrl = HighwaySceneController(settings: settings, hud: hud)
                controller = ctrl
                ctrl.startNewRun()
            }
        }
        .onDisappear {
            controller?.stopSession()
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if let ctrl = controller, !hud.isPaused {
                ctrl.resumeRun()
            }
        }) {
            SettingsSheetView(settings: settings)
        }
    }

    // MARK: - Top HUD Bar

    private var topHUDBar: some View {
        HStack(alignment: .top) {
            // Left: Pause, Camera Cycle, Lives
            HStack(spacing: 8) {
                Button {
                    controller?.pauseRun()
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.45))
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                }

                Button {
                    let next = settings.cameraPreset.next
                    settings.cameraPreset = next
                    controller?.updateCameraPreset(next)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "video.fill")
                            .font(.system(size: 11))
                        Text(settings.cameraPreset.shortLabel)
                            .font(.system(size: 10, weight: .black))
                            .tracking(0.8)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .background(Color.black.opacity(0.45))
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                }

                // Lives Shields/Hearts (3 or 5)
                HStack(spacing: 5) {
                    ForEach(0..<hud.maxLives, id: \.self) { idx in
                        let alive = idx < hud.livesRemaining
                        Image(systemName: alive ? "heart.fill" : "heart")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(
                                alive
                                    ? Color(red: 1.0, green: 0.24, blue: 0.34)
                                    : Color.white.opacity(0.24)
                            )
                            .scaleEffect(alive ? 1.0 : 0.85)
                            .animation(.spring(response: 0.25), value: hud.livesRemaining)
                    }
                }
                .padding(.horizontal, 11)
                .frame(height: 36)
                .background(Color.black.opacity(0.45))
                .clipShape(Capsule())
                .overlay(
                    Capsule().strokeBorder(
                        hud.isInvulnerable ? Color.yellow.opacity(0.75) : Color.white.opacity(0.16),
                        lineWidth: hud.isInvulnerable ? 1.5 : 1
                    )
                )
            }

            Spacer()

            // Right: Score + Combo + Distance
            VStack(alignment: .trailing, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if hud.comboCount > 0 {
                        Text(String(format: "x%.2f", hud.comboMultiplier))
                            .font(.system(size: 13, weight: .black, design: .monospaced))
                            .foregroundColor(.black)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(red: 1.0, green: 0.72, blue: 0.16))
                            .clipShape(Capsule())
                    }

                    Text("\(hud.score.formatted())")
                        .font(.system(size: 26, weight: .black, design: .monospaced))
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.8), radius: 4, y: 2)
                }

                // Combo decay bar
                if hud.comboCount > 0 {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.18))
                        Capsule()
                            .fill(Color(red: 1.0, green: 0.62, blue: 0.16))
                            .frame(width: max(4, 110 * CGFloat(hud.comboTimeRemaining)))
                    }
                    .frame(width: 110, height: 4)
                }

                HStack(spacing: 10) {
                    Text(String(format: "%.2f KM", hud.distanceKm))
                    Text("•")
                    Text(hud.activeTrafficMode.title)
                        .foregroundColor(Color(red: 1.0, green: 0.55, blue: 0.30))
                }
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.72))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.black.opacity(0.42))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func calloutBanner(_ callout: CalloutEvent) -> some View {
        let accent = Color(
            red: Double((callout.accentHex >> 16) & 0xFF) / 255.0,
            green: Double((callout.accentHex >> 8) & 0xFF) / 255.0,
            blue: Double(callout.accentHex & 0xFF) / 255.0
        )
        return VStack(spacing: 1) {
            Text(callout.title)
                .font(.system(size: 22, weight: .black, design: .rounded))
                .italic()
                .tracking(1.8)
                .foregroundColor(accent)
            Text("+\(callout.points)")
                .font(.system(size: 15, weight: .black, design: .monospaced))
                .foregroundColor(.white)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
        .background(Color.black.opacity(0.66))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(accent.opacity(0.85), lineWidth: 1.6))
        .shadow(color: accent.opacity(0.55), radius: 12)
        .transition(.scale(scale: 0.82).combined(with: .opacity))
        .id(callout.id)
    }

    // MARK: - Bottom Controls & Telemetry Cluster (Adapts cleanly down to iPhone SE 667pt landscape!)

    private func bottomControlsAndTelemetry(isCompact: Bool) -> some View {
        let sideWidth: CGFloat = isCompact ? 168 : 220
        return HStack(alignment: .bottom, spacing: isCompact ? 6 : 12) {
            // LEFT: Steering Controls
            steeringControls(isCompact: isCompact)
                .frame(width: sideWidth, height: isCompact ? 96 : 112, alignment: .bottom)

            Spacer(minLength: 4)

            // CENTER: Digital Speedometer + Gear + LED Shift Bar
            telemetryCluster(isCompact: isCompact)

            Spacer(minLength: 4)

            // RIGHT: Brake + Gas (+ optional Manual Shift Paddles)
            pedalControls(isCompact: isCompact)
                .frame(width: sideWidth, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func steeringControls(isCompact: Bool) -> some View {
        switch settings.controlScheme {
        case .buttons:
            UnifiedSteerButtonsPad { val in
                controller?.setButtonSteer(val)
            }
            .frame(width: isCompact ? 166 : 216, height: isCompact ? 82 : 96)

        case .drag:
            MultiTouchDragSteerPad { val in
                controller?.setDragSteer(val)
            }
            .frame(width: isCompact ? 166 : 218, height: isCompact ? 92 : 108)

        case .tilt:
            HStack(spacing: 6) {
                Image(systemName: "iphone.gen3.landscape")
                    .font(.system(size: isCompact ? 13 : 15, weight: .bold))
                Text("TILT STEER")
                    .font(.system(size: isCompact ? 10 : 11, weight: .black))
                    .tracking(1.0)
            }
            .foregroundColor(.white.opacity(0.65))
            .padding(.horizontal, isCompact ? 10 : 14)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.32))
            .clipShape(Capsule())
        }
    }

    private func telemetryCluster(isCompact: Bool) -> some View {
        VStack(spacing: isCompact ? 4 : 5) {
            // Sweeping 16-segment LED Shift Bar
            HStack(spacing: isCompact ? 2 : 3) {
                ForEach(0..<16, id: \.self) { seg in
                    let threshold = Double(seg) / 16.0
                    let lit = hud.rpmNormalized >= threshold
                    let segColor: Color = {
                        if seg >= 13 { return Color(red: 1.0, green: 0.16, blue: 0.24) }
                        if seg >= 9  { return Color(red: 1.0, green: 0.62, blue: 0.12) }
                        return Color(red: 0.22, green: 0.92, blue: 0.56)
                    }()
                    RoundedRectangle(cornerRadius: 2)
                        .fill(lit ? segColor : Color.white.opacity(0.14))
                        .frame(width: isCompact ? 8 : 11, height: seg >= 13 ? 9 : 7)
                }
            }
            .drawingGroup()

            HStack(alignment: .center, spacing: isCompact ? 8 : 12) {
                // Bold Gear Indicator Box
                VStack(spacing: 0) {
                    Text("GEAR")
                        .font(.system(size: 7, weight: .bold))
                        .tracking(1.0)
                        .foregroundColor(.white.opacity(0.55))
                    Text("\(hud.gear)")
                        .font(.system(size: isCompact ? 22 : 28, weight: .black, design: .rounded))
                        .italic()
                        .foregroundColor(
                            hud.isShifting
                                ? Color(red: 1.0, green: 0.78, blue: 0.24)
                                : (hud.isRedline ? Color(red: 1.0, green: 0.22, blue: 0.28) : .white)
                        )
                }
                .frame(width: isCompact ? 38 : 48, height: isCompact ? 40 : 48)
                .background(hud.isShifting ? Color.white.opacity(0.22) : Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            hud.isRedline ? Color(red: 1.0, green: 0.22, blue: 0.28) : Color.white.opacity(0.22),
                            lineWidth: 1.5
                        )
                )

                // Digital Speedometer
                VStack(alignment: .leading, spacing: -4) {
                    Text("\(hud.speedKmh)")
                        .font(.system(size: isCompact ? 32 : 40, weight: .black, design: .rounded))
                        .italic()
                        .monospacedDigit()
                        .foregroundColor(hud.isBoostSurge ? Color(red: 0.35, green: 0.94, blue: 1.0) : .white)
                        .frame(minWidth: isCompact ? 72 : 92, alignment: .leading)
                    HStack(spacing: 5) {
                        Text("KM/H")
                            .font(.system(size: 9, weight: .black))
                            .tracking(1.2)
                            .foregroundColor(.white.opacity(0.58))
                        if hud.isBoostSurge {
                            Text("SURGE")
                                .font(.system(size: 8, weight: .black))
                                .tracking(0.8)
                                .foregroundColor(.black)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color(red: 0.35, green: 0.94, blue: 1.0))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
        .padding(.horizontal, isCompact ? 10 : 14)
        .padding(.vertical, isCompact ? 6 : 8)
        .background(Color.black.opacity(0.50))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    hud.isBoostSurge ? Color(red: 0.35, green: 0.94, blue: 1.0).opacity(0.65) : Color.white.opacity(0.14),
                    lineWidth: 1.2
                )
        )
    }

    private func pedalControls(isCompact: Bool) -> some View {
        VStack(alignment: .trailing, spacing: isCompact ? 6 : 8) {
            if settings.manualShifting {
                HStack(spacing: 6) {
                    Button {
                        controller?.requestShiftDown()
                    } label: {
                        Text("− GEAR")
                            .font(.system(size: isCompact ? 10 : 11, weight: .black))
                            .foregroundColor(.white)
                            .padding(.horizontal, isCompact ? 9 : 12)
                            .padding(.vertical, 6)
                            .background(Color.black.opacity(0.52))
                            .clipShape(Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
                    }
                    Button {
                        controller?.requestShiftUp()
                    } label: {
                        Text("+ GEAR")
                            .font(.system(size: isCompact ? 10 : 11, weight: .black))
                            .foregroundColor(.black)
                            .padding(.horizontal, isCompact ? 9 : 12)
                            .padding(.vertical, 6)
                            .background(Color(red: 1.0, green: 0.72, blue: 0.16))
                            .clipShape(Capsule())
                    }
                }
            }

            HStack(alignment: .bottom, spacing: isCompact ? 8 : 12) {
                // BRAKE Pedal
                MultiTouchHoldPad { pressed in
                    controller?.setBrake(pressed)
                } content: { pressed in
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(pressed ? Color(red: 0.95, green: 0.15, blue: 0.22).opacity(0.75) : Color.black.opacity(0.38))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(
                                    pressed ? Color(red: 1.0, green: 0.35, blue: 0.40) : Color(red: 1.0, green: 0.24, blue: 0.30).opacity(0.55),
                                    lineWidth: pressed ? 2.2 : 1.5
                                )
                        )
                        .overlay(
                            VStack(spacing: 4) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: isCompact ? 12 : 14, weight: .bold))
                                Text("BRAKE")
                                    .font(.system(size: isCompact ? 9 : 10, weight: .black))
                                    .tracking(1.0)
                            }
                            .foregroundColor(.white)
                        )
                        .scaleEffect(pressed ? 0.94 : 1.0)
                }
                .frame(width: isCompact ? 68 : 82, height: isCompact ? 66 : 76)

                // GAS Pedal
                if settings.autoGas {
                    VStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 16, weight: .black))
                            .foregroundColor(Color(red: 0.30, green: 0.96, blue: 0.56))
                        Text("AUTO\nGAS")
                            .font(.system(size: 9, weight: .black))
                            .multilineTextAlignment(.center)
                            .foregroundColor(.white.opacity(0.8))
                    }
                    .frame(width: isCompact ? 64 : 72, height: isCompact ? 66 : 76)
                    .background(Color.black.opacity(0.32))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color(red: 0.30, green: 0.96, blue: 0.56).opacity(0.45), lineWidth: 1.2)
                    )
                } else {
                    MultiTouchHoldPad { pressed in
                        controller?.setGas(pressed)
                    } content: { pressed in
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(
                                pressed
                                    ? LinearGradient(
                                        colors: [Color(red: 1.0, green: 0.44, blue: 0.16).opacity(0.88), Color(red: 0.96, green: 0.18, blue: 0.34).opacity(0.88)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                    : LinearGradient(
                                        colors: [Color.black.opacity(0.42), Color.black.opacity(0.54)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(
                                        pressed ? Color.white : Color(red: 1.0, green: 0.44, blue: 0.22).opacity(0.70),
                                        lineWidth: pressed ? 2.4 : 1.6
                                    )
                            )
                            .overlay(
                                VStack(spacing: 5) {
                                    Image(systemName: "flame.fill")
                                        .font(.system(size: isCompact ? 18 : 22, weight: .black))
                                    Text("GAS")
                                        .font(.system(size: isCompact ? 11 : 13, weight: .black))
                                        .tracking(1.4)
                                }
                                .foregroundColor(.white)
                            )
                            .scaleEffect(pressed ? 0.95 : 1.0)
                    }
                    .frame(width: isCompact ? 86 : 102, height: isCompact ? 94 : 110)
                }
            }
        }
    }

    // MARK: - Pause Overlay

    private var pauseOverlay: some View {
        ZStack {
            Color.black.opacity(0.68).ignoresSafeArea()

            VStack(spacing: 14) {
                Text("PAUSED")
                    .font(.system(size: 28, weight: .black, design: .rounded))
                    .italic()
                    .tracking(3)
                    .foregroundColor(.white)

                VStack(spacing: 10) {
                    pauseButton(title: "RESUME", accent: true) {
                        controller?.resumeRun()
                    }
                    pauseButton(title: "RESTART RUN", accent: false) {
                        controller?.startNewRun()
                    }
                    pauseButton(title: "SETTINGS", accent: false) {
                        showSettings = true
                    }
                    pauseButton(title: "GARAGE", accent: false) {
                        controller?.stopSession()
                        onExitToGarage()
                    }
                }
                .frame(width: 240)
            }
            .padding(24)
            .background(Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.95))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
        }
    }

    private func pauseButton(title: String, accent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .black))
                .tracking(1.4)
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    accent
                        ? AnyShapeStyle(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.38, blue: 0.16), Color(red: 0.94, green: 0.14, blue: 0.32)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        : AnyShapeStyle(Color.white.opacity(0.12))
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

private struct RaceSceneViewRepresentable: UIViewRepresentable {
    let controller: HighwaySceneController

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = controller.scene
        view.delegate = controller
        view.isPlaying = true
        view.loops = true
        view.rendersContinuously = true
        view.preferredFramesPerSecond = ProcessInfo.processInfo.thermalState == .nominal ? 120 : 60
        view.contentScaleFactor = min(UIScreen.main.scale, 2.0)
        view.antialiasingMode = .multisampling2X
        view.autoenablesDefaultLighting = false
        view.backgroundColor = .black
        controller.scnView = view
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {}
}

/// Sleek, zero-overhead peripheral speed streaks kicking in above 210 km/h
private struct SpeedLinesOverlay: View {
    let intensity: Double
    let isSurge: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.46)
                let maxR = hypot(size.width, size.height) * 0.62
                let lineCount = 24
                let tint = isSurge
                    ? Color(red: 0.45, green: 0.95, blue: 1.0)
                    : Color.white

                for i in 0..<lineCount {
                    let seed = Double(i) * 1.6180339
                    let angle = (Double(i) / Double(lineCount)) * Double.pi * 2.0 + sin(t * 2.2 + seed) * 0.04
                    let phase = (t * 2.6 + seed).truncatingRemainder(dividingBy: 1.0)
                    let innerR = maxR * (0.48 + phase * 0.18)
                    let outerR = maxR * (0.78 + phase * 0.25)

                    let p0 = CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR)
                    let p1 = CGPoint(x: center.x + cos(angle) * outerR, y: center.y + sin(angle) * outerR)

                    var path = Path()
                    path.move(to: p0)
                    path.addLine(to: p1)
                    let alpha = intensity * (isSurge ? 0.34 : 0.22) * (1.0 - abs(phase - 0.5) * 1.4)
                    context.stroke(path, with: .color(tint.opacity(max(0, alpha))), lineWidth: isSurge ? 2.2 : 1.4)
                }
            }
        }
    }
}
