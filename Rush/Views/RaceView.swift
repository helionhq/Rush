import SceneKit
import SwiftUI

private final class RaceSessionHolder: ObservableObject {
    let hud = RunHUDState()
}

struct RaceView: View {
    @ObservedObject var settings: GameSettings
    let onExitToGarage: () -> Void
    @StateObject private var session = RaceSessionHolder()

    var body: some View {
        RaceContentView(
            settings: settings,
            hud: session.hud,
            overlay: session.hud.overlay,
            onExitToGarage: onExitToGarage
        )
    }
}

private struct RaceContentView: View {
    @ObservedObject var settings: GameSettings
    let hud: RunHUDState
    @ObservedObject var overlay: RunOverlayState
    let onExitToGarage: () -> Void

    @State private var controller: HighwaySceneController?
    @State private var showSettings = false
    @State private var isExiting = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            // 1. Fullscreen 120 FPS SceneKit 3D Viewport
            if let controller = controller {
                RaceSceneViewRepresentable(controller: controller)
                    .ignoresSafeArea()
            } else {
                Color.black.ignoresSafeArea()
            }

            // 2. Peripheral High-Speed Air Wisps & Collision Vignette (isolated from button tree!)
            RaceEffectsOverlayView(hud: hud)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            // 3. Clean iOS 26 Liquid Glass HUD + Multi-Touch Controls
            if !overlay.isGameOver {
                GeometryReader { geo in
                    let isCompact = geo.size.width < 740
                    VStack(spacing: 0) {
                        topHUDBar(isCompact: isCompact)
                        Spacer()
                        bottomControlsAndTelemetry(isCompact: isCompact)
                    }
                    .padding(.horizontal, isCompact ? 10 : 16)
                    .padding(.vertical, isCompact ? 8 : 12)
                }
            }

            // 4. Pause Overlay
            if overlay.isPaused && !overlay.isGameOver {
                pauseOverlay
            }

            // 5. Game Over Summary Overlay
            if overlay.isGameOver {
                GameOverView(
                    hud: hud,
                    car: settings.selectedCar,
                    trafficMode: hud.activeTrafficMode,
                    onRestart: {
                        controller?.startNewRun()
                    },
                    onGarage: {
                        exitToGarage()
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .defersSystemGestures(on: .all)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active && !overlay.isGameOver && !overlay.isPaused {
                controller?.pauseRun()
            }
        }
        .onAppear {
            if controller == nil && !isExiting {
                let ctrl = HighwaySceneController(settings: settings, hud: hud)
                controller = ctrl
                ctrl.startNewRun()
            }
        }
        .onDisappear {
            controller?.stopSession()
            controller = nil
        }
        .sheet(isPresented: $showSettings, onDismiss: {
            if let ctrl = controller, !overlay.isPaused {
                ctrl.resumeRun()
            }
        }) {
            SettingsSheetView(settings: settings)
        }
    }

    private func exitToGarage() {
        guard !isExiting else { return }
        isExiting = true
        controller?.stopSession()
        controller = nil
        onExitToGarage()
    }

    // MARK: - Top Liquid Glass HUD Bar (Unobstructed Center Windshield!)

    private func topHUDBar(isCompact: Bool) -> some View {
        HStack(alignment: .top) {
            // Left: Grouped Liquid Glass Controls (Pause, Camera POV, Lives)
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        controller?.pauseRun()
                    } label: {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 42, height: 42)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.clear.interactive(), in: .circle)

                    Button {
                        let next = settings.cameraPreset.next
                        settings.cameraPreset = next
                        controller?.updateCameraPreset(next)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: settings.cameraPreset.symbolName)
                                .font(.system(size: 11.5, weight: .semibold))
                            Text(settings.cameraPreset.shortLabel)
                                .font(.system(size: 11, weight: .heavy))
                                .tracking(0.9)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.clear.interactive(), in: .capsule)

                    RaceLivesPillView(hud: hud)
                }
            }

            Spacer()

            // Right: Score + Combo + Distance + Non-Blocking Pass Toast (isolated 60Hz subview!)
            RaceScorePanelView(hud: hud, isCompact: isCompact)
        }
    }

    // MARK: - Bottom Liquid Glass Controls & Telemetry

    private func bottomControlsAndTelemetry(isCompact: Bool) -> some View {
        let sideWidth: CGFloat = isCompact ? 164 : 210
        let isCockpit = (settings.cameraPreset == .cockpit)
        return HStack(alignment: .bottom, spacing: isCompact ? 6 : 12) {
            // LEFT: Steering Controls
            steeringControls(isCompact: isCompact)
                .frame(width: sideWidth, height: isCompact ? 88 : 102, alignment: .bottomLeading)

            Spacer(minLength: 4)

            // CENTER: Low-Profile Liquid Glass Speedometer (isolated 60Hz subview!)
            RaceTelemetryClusterView(hud: hud, isCompact: isCompact, slimForCockpit: isCockpit)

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
            .frame(width: isCompact ? 158 : 204, height: isCompact ? 76 : 88)

        case .drag:
            MultiTouchDragSteerPad { val in
                controller?.setDragSteer(val)
            }
            .frame(width: isCompact ? 162 : 210, height: isCompact ? 84 : 96)

        case .tilt:
            HStack(spacing: 6) {
                Image(systemName: "iphone.gen3.landscape")
                    .font(.system(size: isCompact ? 12 : 14, weight: .semibold))
                Text("TILT STEER")
                    .font(.system(size: isCompact ? 9.5 : 10.5, weight: .heavy))
                    .tracking(1.0)
            }
            .foregroundStyle(.white.opacity(0.84))
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .glassEffect(.clear, in: .capsule)
        }
    }

    private func pedalControls(isCompact: Bool) -> some View {
        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .trailing, spacing: isCompact ? 6 : 8) {
                if settings.manualShifting {
                    HStack(spacing: 6) {
                        Button {
                            controller?.requestShiftDown()
                        } label: {
                            Text("− GEAR")
                                .font(.system(size: isCompact ? 10 : 11, weight: .black))
                                .foregroundStyle(.white)
                                .padding(.horizontal, isCompact ? 12 : 14)
                                .padding(.vertical, 9)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.clear.interactive(), in: .capsule)

                        Button {
                            controller?.requestShiftUp()
                        } label: {
                            Text("+ GEAR")
                                .font(.system(size: isCompact ? 10 : 11, weight: .black))
                                .foregroundStyle(.white)
                                .padding(.horizontal, isCompact ? 12 : 14)
                                .padding(.vertical, 9)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(.regular.tint(Color(red: 0.96, green: 0.56, blue: 0.12)).interactive(), in: .capsule)
                    }
                }

                HStack(alignment: .bottom, spacing: isCompact ? 8 : 10) {
                    // Liquid Glass BRAKE Pedal
                    MultiTouchHoldPad { pressed in
                        controller?.setBrake(pressed)
                    } content: { pressed in
                        VStack(spacing: 3) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: isCompact ? 11 : 13, weight: .bold))
                            Text("BRAKE")
                                .font(.system(size: isCompact ? 8.5 : 9.5, weight: .heavy))
                                .tracking(1.0)
                        }
                        .foregroundStyle(.white.opacity(pressed ? 1.0 : 0.90))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .glassEffect(
                            pressed
                                ? .regular.tint(Color(red: 0.92, green: 0.14, blue: 0.22)).interactive()
                                : .clear.tint(Color(red: 0.92, green: 0.16, blue: 0.24).opacity(0.24)).interactive(),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                        )
                        .scaleEffect(pressed ? 0.95 : 1.0)
                    }
                    .frame(width: isCompact ? 64 : 76, height: isCompact ? 60 : 68)

                    // Liquid Glass GAS Pedal
                    if settings.autoGas {
                        VStack(spacing: 3) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(Color(red: 0.28, green: 0.94, blue: 0.56))
                            Text("AUTO")
                                .font(.system(size: 9, weight: .heavy))
                                .tracking(0.8)
                                .foregroundStyle(.white.opacity(0.86))
                        }
                        .frame(width: isCompact ? 60 : 68, height: isCompact ? 60 : 68)
                        .glassEffect(.clear.tint(Color(red: 0.22, green: 0.85, blue: 0.48).opacity(0.22)), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    } else {
                        MultiTouchHoldPad { pressed in
                            controller?.setGas(pressed)
                        } content: { pressed in
                            VStack(spacing: 4) {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: isCompact ? 17 : 20, weight: .black))
                                Text("GAS")
                                    .font(.system(size: isCompact ? 10.5 : 12, weight: .heavy))
                                    .tracking(1.3)
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .glassEffect(
                                pressed
                                    ? .regular.tint(Color(red: 0.98, green: 0.34, blue: 0.14)).interactive()
                                    : .clear.interactive(),
                                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                            )
                            .scaleEffect(pressed ? 0.95 : 1.0)
                        }
                        .frame(width: isCompact ? 80 : 94, height: isCompact ? 86 : 98)
                    }
                }
            }
        }
    }

    // MARK: - Liquid Glass Pause Overlay

    private var pauseOverlay: some View {
        ZStack {
            Color.black.opacity(0.48).ignoresSafeArea()

            VStack(spacing: 18) {
                VStack(spacing: 3) {
                    Text("PAUSED")
                        .font(.system(size: 24, weight: .black, design: .rounded))
                        .italic()
                        .tracking(2.6)
                        .foregroundStyle(.white)
                    Text("\(settings.selectedCar.displayName)  •  \(settings.cameraPreset.displayName.uppercased())")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.62))
                }

                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 9) {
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
                            exitToGarage()
                        }
                    }
                    .frame(width: 248)
                }
            }
            .padding(26)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
    }

    private func pauseButton(title: String, accent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .black))
                .tracking(1.4)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .glassEffect(
            accent
                ? .regular.tint(Color(red: 0.96, green: 0.30, blue: 0.16)).interactive()
                : .clear.interactive(),
            in: .capsule
        )
    }
}

// MARK: - Isolated High-Frequency HUD Subviews (Prevents 60Hz Button Tree Invalidations!)

private struct RaceEffectsOverlayView: View {
    @ObservedObject var hud: RunHUDState

    var body: some View {
        ZStack {
            if hud.speedLineIntensity > 0.02 {
                SpeedLinesOverlay(intensity: hud.speedLineIntensity)
            }
            if hud.damageFlashAlpha > 0.01 {
                RadialGradient(
                    colors: [.clear, .clear, Color.red.opacity(hud.damageFlashAlpha * 0.58)],
                    center: .center,
                    startRadius: 150,
                    endRadius: 520
                )
            }
        }
    }
}

private struct RaceLivesPillView: View {
    @ObservedObject var hud: RunHUDState

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<hud.maxLives, id: \.self) { idx in
                let alive = idx < hud.livesRemaining
                Image(systemName: alive ? "heart.fill" : "heart")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(
                        alive
                            ? Color(red: 1.0, green: 0.24, blue: 0.30)
                            : Color.white.opacity(0.24)
                    )
                    .scaleEffect(alive ? 1.0 : 0.86)
                    .animation(.spring(response: 0.25), value: hud.livesRemaining)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 42)
        .glassEffect(
            hud.isInvulnerable
                ? .clear.tint(Color(red: 1.0, green: 0.74, blue: 0.18).opacity(0.32))
                : .clear,
            in: .capsule
        )
    }
}

private struct RaceScorePanelView: View {
    @ObservedObject var hud: RunHUDState
    let isCompact: Bool

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .trailing, spacing: 6) {
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        if hud.comboCount > 0 {
                            Text(String(format: "x%.2f", hud.comboMultiplier))
                                .font(.system(size: 11, weight: .black, design: .monospaced))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color(red: 1.0, green: 0.78, blue: 0.22), in: Capsule())
                        }

                        Text("\(hud.score.formatted())")
                            .font(.system(size: isCompact ? 20 : 23, weight: .heavy, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }

                    if hud.comboCount > 0 {
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.18))
                            Capsule()
                                .fill(Color(red: 1.0, green: 0.68, blue: 0.18))
                                .frame(width: max(4, 96 * CGFloat(hud.comboTimeRemaining)))
                        }
                        .frame(width: 96, height: 3)
                    }

                    HStack(spacing: 6) {
                        Text(String(format: "%.2f KM", hud.distanceKm))
                        Text("•")
                            .foregroundStyle(.white.opacity(0.35))
                        Text(hud.activeTrafficMode.title)
                            .foregroundStyle(.white.opacity(0.86))
                    }
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.68))
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 7)
                .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                if let callout = hud.activeCallout {
                    compactCalloutPill(callout)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private func compactCalloutPill(_ callout: CalloutEvent) -> some View {
        let accent = Color(
            red: Double((callout.accentHex >> 16) & 0xFF) / 255.0,
            green: Double((callout.accentHex >> 8) & 0xFF) / 255.0,
            blue: Double(callout.accentHex & 0xFF) / 255.0
        )
        return HStack(spacing: 6) {
            Circle()
                .fill(accent)
                .frame(width: 6, height: 6)
            Text(callout.title)
                .font(.system(size: 10, weight: .black))
                .tracking(1.0)
                .foregroundStyle(.white)
            Text("+\(callout.points)")
                .font(.system(size: 11, weight: .black, design: .monospaced))
                .foregroundStyle(accent)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .glassEffect(.clear.tint(accent.opacity(0.24)), in: .capsule)
        .transition(.move(edge: .top).combined(with: .opacity))
        .id(callout.id)
    }
}

private struct RaceTelemetryClusterView: View {
    @ObservedObject var hud: RunHUDState
    let isCompact: Bool
    let slimForCockpit: Bool

    var body: some View {
        VStack(spacing: slimForCockpit ? 3 : 5) {
            if slimForCockpit {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.16))
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.25, green: 0.90, blue: 0.56),
                                        Color(red: 1.0, green: 0.68, blue: 0.14),
                                        Color(red: 1.0, green: 0.20, blue: 0.24)
                                    ],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(4, g.size.width * CGFloat(hud.rpmNormalized)))
                    }
                }
                .frame(width: isCompact ? 114 : 138, height: 3.5)
            } else {
                HStack(spacing: isCompact ? 2 : 2.5) {
                    ForEach(0..<16, id: \.self) { seg in
                        let threshold = Double(seg) / 16.0
                        let lit = hud.rpmNormalized >= threshold
                        let segColor: Color = {
                            if seg >= 13 { return Color(red: 1.0, green: 0.18, blue: 0.24) }
                            if seg >= 9  { return Color(red: 1.0, green: 0.64, blue: 0.14) }
                            return Color(red: 0.24, green: 0.90, blue: 0.56)
                        }()
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(lit ? segColor : Color.white.opacity(0.16))
                            .frame(width: isCompact ? 7.5 : 9.5, height: seg >= 13 ? 7 : 5.5)
                    }
                }
                .drawingGroup()
            }

            HStack(alignment: .center, spacing: isCompact ? 8 : 10) {
                Text("\(hud.gear)")
                    .font(.system(size: slimForCockpit ? (isCompact ? 18 : 21) : (isCompact ? 21 : 25), weight: .black, design: .rounded))
                    .italic()
                    .foregroundStyle(
                        hud.isShifting
                            ? Color(red: 1.0, green: 0.78, blue: 0.24)
                            : (hud.isRedline ? Color(red: 1.0, green: 0.22, blue: 0.28) : .white)
                    )
                    .frame(width: slimForCockpit ? 30 : 38, height: slimForCockpit ? 30 : 38)
                    .background(hud.isShifting ? Color.white.opacity(0.22) : Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(hud.speedKmh)")
                        .font(.system(size: slimForCockpit ? (isCompact ? 24 : 28) : (isCompact ? 28 : 34), weight: .black, design: .rounded))
                        .italic()
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .frame(minWidth: slimForCockpit ? 58 : 74, alignment: .leading)
                    Text("KM/H")
                        .font(.system(size: 8.5, weight: .heavy))
                        .tracking(0.8)
                        .foregroundStyle(.white.opacity(0.62))
                }
            }
        }
        .padding(.horizontal, slimForCockpit ? 12 : 14)
        .padding(.vertical, slimForCockpit ? 6 : 8)
        .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct RaceSceneViewRepresentable: UIViewRepresentable {
    let controller: HighwaySceneController

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = controller.scene
        view.pointOfView = controller.cameraNode
        view.delegate = controller
        view.allowsCameraControl = false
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

    static func dismantleUIView(_ uiView: SCNView, coordinator: ()) {
        uiView.isPlaying = false
        uiView.rendersContinuously = false
        uiView.delegate = nil
        uiView.scene = nil
    }
}

/// Subtle, realistic peripheral wind wisps kicking in gently above 235 km/h
private struct SpeedLinesOverlay: View {
    let intensity: Double

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate
                let center = CGPoint(x: size.width * 0.5, y: size.height * 0.46)
                let maxR = hypot(size.width, size.height) * 0.64
                let lineCount = 16

                for i in 0..<lineCount {
                    let seed = Double(i) * 1.6180339
                    let angle = (Double(i) / Double(lineCount)) * Double.pi * 2.0 + sin(t * 1.8 + seed) * 0.03
                    let phase = (t * 2.4 + seed).truncatingRemainder(dividingBy: 1.0)
                    let innerR = maxR * (0.58 + phase * 0.16)
                    let outerR = maxR * (0.84 + phase * 0.20)

                    let p0 = CGPoint(x: center.x + cos(angle) * innerR, y: center.y + sin(angle) * innerR)
                    let p1 = CGPoint(x: center.x + cos(angle) * outerR, y: center.y + sin(angle) * outerR)

                    var path = Path()
                    path.move(to: p0)
                    path.addLine(to: p1)
                    let alpha = intensity * 0.14 * (1.0 - abs(phase - 0.5) * 1.5)
                    context.stroke(path, with: .color(Color.white.opacity(max(0, alpha))), lineWidth: 1.1)
                }
            }
        }
    }
}
