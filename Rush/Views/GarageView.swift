import SceneKit
import SwiftUI

private final class GarageAudioHolder: ObservableObject {
    let engine = EngineAudioEngine()
}

struct GarageView: View {
    @ObservedObject var settings: GameSettings
    let onStartDrive: () -> Void
    @State private var showSettings = false
    @State private var isRevving = false
    @State private var didStartDrive = false
    @StateObject private var audioHolder = GarageAudioHolder()

    private var selectedCar: CarSpec { settings.selectedCar }
    private var selectedPaint: PaintSwatch { settings.paintSwatch(for: selectedCar) }

    var body: some View {
        ZStack {
            // Live 3D Studio Showroom Background
            GarageShowroom3DView(
                car: selectedCar,
                paint: selectedPaint,
                timeOfDay: settings.timeOfDay
            )
            .ignoresSafeArea()

            // Balanced cinematic studio vignette for effortless text contrast
            LinearGradient(
                colors: [
                    Color.black.opacity(0.56),
                    Color.black.opacity(0.06),
                    Color.clear,
                    Color.black.opacity(0.68)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            HStack(spacing: 16) {
                // LEFT SIDE: Brand header, active vehicle info, Liquid Glass paint bar & 3-car selector
                VStack(alignment: .leading, spacing: 10) {
                    // Header
                    HStack(spacing: 10) {
                        Text("RUSH")
                            .font(.system(size: 28, weight: .black, design: .rounded))
                            .italic()
                            .tracking(3.2)
                            .foregroundStyle(.white)

                        Text("HIGHWAY")
                            .font(.system(size: 9.5, weight: .heavy))
                            .tracking(1.8)
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .glassEffect(.clear, in: .capsule)

                        Spacer()
                    }

                    // Active car badge + headline + Liquid Glass Rev button
                    VStack(alignment: .leading, spacing: 3) {
                        Text(selectedCar.categoryTag)
                            .font(.system(size: 9.5, weight: .heavy))
                            .tracking(2.0)
                            .foregroundStyle(Color(red: 1.0, green: 0.46, blue: 0.24))

                        Text(selectedCar.displayName)
                            .font(.system(size: 27, weight: .black, design: .rounded))
                            .italic()
                            .foregroundStyle(.white)
                            .shadow(color: .black.opacity(0.45), radius: 6, y: 2)

                        HStack(spacing: 10) {
                            Text(selectedCar.engineLabel)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.76))

                            Button {
                                audioHolder.engine.playShowroomRev(for: selectedCar, volume: settings.soundVolume)
                                isRevving = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
                                    isRevving = false
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 10, weight: .bold))
                                    Text("REV")
                                        .font(.system(size: 10, weight: .black))
                                        .tracking(1.1)
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 7)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(
                                .regular.tint(Color(red: 0.96, green: 0.34, blue: 0.14)).interactive(),
                                in: .capsule
                            )
                            .scaleEffect(isRevving ? 1.07 : 1.0)
                            .animation(.spring(response: 0.22), value: isRevving)
                        }
                    }

                    Spacer()

                    // Liquid Glass Paint Swatches Bar
                    HStack(spacing: 8) {
                        Text("FINISH")
                            .font(.system(size: 9, weight: .heavy))
                            .tracking(1.6)
                            .foregroundStyle(.white.opacity(0.58))

                        ForEach(Array(selectedCar.paints.enumerated()), id: \.element.id) { idx, swatch in
                            let isSelected = (settings.selectedPaintIndices[selectedCar.id] ?? 0) == idx
                            Button {
                                settings.setPaintIndex(idx, for: selectedCar.id)
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(swatch.swiftUIColor)
                                        .frame(width: 24, height: 24)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8)
                                        )
                                    if isSelected {
                                        Circle()
                                            .strokeBorder(Color.white, lineWidth: 2.0)
                                            .frame(width: 30, height: 30)
                                    }
                                }
                                .frame(width: 34, height: 34)
                                .contentShape(Circle())
                                .animation(.spring(response: 0.24), value: isSelected)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(swatch.name)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }

                        Text(selectedPaint.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.leading, 2)
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 5)
                    .glassEffect(.clear, in: .capsule)

                    // 3 Liquid Glass Car Selector Cards
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 8) {
                            ForEach(CarSpec.allCars) { car in
                                let active = car.id == selectedCar.id
                                Button {
                                    settings.selectedCarID = car.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(car.categoryTag)
                                                .font(.system(size: 8.5, weight: .heavy))
                                                .tracking(1.1)
                                                .foregroundStyle(active ? Color(red: 1.0, green: 0.56, blue: 0.30) : .white.opacity(0.55))
                                            Spacer()
                                            if active {
                                                Circle()
                                                    .fill(Color(red: 1.0, green: 0.44, blue: 0.22))
                                                    .frame(width: 5.5, height: 5.5)
                                            }
                                        }
                                        Text(car.displayName)
                                            .font(.system(size: 12.5, weight: .black, design: .rounded))
                                            .italic()
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.85)
                                        Text("\(Int(car.topSpeedKmh)) KM/H  •  \(car.zeroToHundred)")
                                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.72))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .glassEffect(
                                    active
                                        ? .regular.tint(Color(red: 1.0, green: 0.40, blue: 0.18).opacity(0.28)).interactive()
                                        : .clear.interactive(),
                                    in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                                )
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                // RIGHT SIDE: iOS 26 Liquid Glass Telemetry, Session Options & Hero DRIVE Button
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 9) {
                        // Top bar: Best Score + Settings
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("BEST • \(settings.trafficMode.title)")
                                    .font(.system(size: 8.5, weight: .heavy))
                                    .tracking(1.3)
                                    .foregroundStyle(.white.opacity(0.58))
                                Text("\(RunHUDState.bestScore(for: settings.trafficMode).formatted())")
                                    .font(.system(size: 17, weight: .black, design: .monospaced))
                                    .foregroundStyle(.white)
                            }
                            Spacer()
                            Button {
                                showSettings = true
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 42, height: 42)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.clear.interactive(), in: .circle)
                        }

                        // Compact Liquid Glass Performance Card
                        VStack(spacing: 6) {
                            HStack {
                                specPill(label: "0–100", value: selectedCar.zeroToHundred)
                                Divider().frame(height: 18).overlay(Color.white.opacity(0.16))
                                specPill(label: "TOP KM/H", value: "\(Int(selectedCar.topSpeedKmh))")
                                Divider().frame(height: 18).overlay(Color.white.opacity(0.16))
                                specPill(label: "POWER", value: "\(selectedCar.horsepower)")
                            }
                            statRow(label: "ACCEL", value: selectedCar.accelRating)
                            statRow(label: "SPEED", value: selectedCar.topSpeedRating)
                            statRow(label: "AGILITY", value: selectedCar.agilityRating)
                        }
                        .padding(11)
                        .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        // Traffic Density Picker
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("TRAFFIC")
                                    .font(.system(size: 8.5, weight: .heavy))
                                    .tracking(1.4)
                                    .foregroundStyle(.white.opacity(0.62))
                                Spacer()
                                Text(settings.trafficMode.subtitle)
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.76))
                                    .lineLimit(1)
                            }
                            HStack(spacing: 5) {
                                ForEach(TrafficMode.allCases) { mode in
                                    let active = settings.trafficMode == mode
                                    Button {
                                        settings.trafficMode = mode
                                    } label: {
                                        Text(mode.title)
                                            .font(.system(size: 10.5, weight: .black))
                                            .tracking(0.8)
                                            .foregroundStyle(active ? .black : .white.opacity(0.84))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                            .background(active ? Color.white : Color.white.opacity(0.10), in: Capsule())
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(10)
                        .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                        // Lives + Time of Day + Camera POV quick-toggle row
                        HStack(spacing: 6) {
                            // Lives (3 or 5)
                            HStack(spacing: 3) {
                                Image(systemName: "heart.fill")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(Color(red: 1.0, green: 0.24, blue: 0.30))
                                ForEach([3, 5], id: \.self) { count in
                                    let active = settings.maxLives == count
                                    Button {
                                        settings.maxLives = count
                                    } label: {
                                        Text("\(count)")
                                            .font(.system(size: 11, weight: .black, design: .monospaced))
                                            .foregroundStyle(active ? .white : .white.opacity(0.58))
                                            .frame(width: 28, height: 28)
                                            .background(active ? Color(red: 0.92, green: 0.20, blue: 0.28) : Color.white.opacity(0.08), in: Circle())
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 7)
                            .frame(height: 36)
                            .glassEffect(.clear, in: .capsule)

                            // Time of Day (DAY / DUSK / NIGHT)
                            HStack(spacing: 2) {
                                ForEach(TimeOfDay.allCases) { tod in
                                    let active = settings.timeOfDay == tod
                                    Button {
                                        settings.timeOfDay = tod
                                    } label: {
                                        Text(tod.title)
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(active ? .black : .white.opacity(0.80))
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 30)
                                            .background(active ? Color.white : Color.clear, in: Capsule())
                                            .contentShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(3)
                            .frame(height: 36)
                            .glassEffect(.clear, in: .capsule)

                            // Camera POV quick button
                            Button {
                                settings.cameraPreset = settings.cameraPreset.next
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: settings.cameraPreset.symbolName)
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(settings.cameraPreset.shortLabel)
                                        .font(.system(size: 9.5, weight: .black))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .frame(height: 36)
                                .contentShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .glassEffect(.clear.interactive(), in: .capsule)
                        }

                        // Flagship iOS 26 Tinted Liquid Glass DRIVE CTA
                        Button {
                            guard !didStartDrive else { return }
                            didStartDrive = true
                            audioHolder.engine.stop()
                            onStartDrive()
                        } label: {
                            HStack(spacing: 8) {
                                Text("DRIVE")
                                    .font(.system(size: 19, weight: .black, design: .rounded))
                                    .italic()
                                    .tracking(2.6)
                                Image(systemName: "chevron.right.2")
                                    .font(.system(size: 15, weight: .black))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .glassEffect(
                            .regular.tint(Color(red: 0.96, green: 0.28, blue: 0.14)).interactive(),
                            in: .capsule
                        )
                    }
                    .frame(width: 296)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .onAppear {
            didStartDrive = false
        }
        .onDisappear {
            audioHolder.engine.stop()
        }
        .sheet(isPresented: $showSettings) {
            SettingsSheetView(settings: settings)
        }
    }

    private func specPill(label: String, value: String) -> some View {
        VStack(spacing: 1) {
            Text(label)
                .font(.system(size: 7.5, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(.white.opacity(0.55))
            Text(value)
                .font(.system(size: 12, weight: .black, design: .monospaced))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity)
    }

    private func statRow(label: String, value: Double) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(.white.opacity(0.62))
                .frame(width: 44, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.14))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.98, green: 0.46, blue: 0.18), Color(red: 0.94, green: 0.20, blue: 0.30)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: geo.size.width * CGFloat(value))
                        .animation(.easeOut(duration: 0.25), value: value)
                }
            }
            .frame(height: 4.5)
        }
    }
}

/// Interactive 3D Automotive Showroom (clean realistic studio lighting, instant cached car switching, touch-orbitable!)
private struct GarageShowroom3DView: UIViewRepresentable {
    let car: CarSpec
    let paint: PaintSwatch
    let timeOfDay: TimeOfDay

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling4X
        view.preferredFramesPerSecond = 60
        view.isPlaying = true
        view.loops = true
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false

        let scene = SCNScene()
        view.scene = scene
        context.coordinator.setupShowroom(scene: scene)
        context.coordinator.updateCar(car: car, paint: paint, timeOfDay: timeOfDay)

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.updateCar(car: car, paint: paint, timeOfDay: timeOfDay)
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.teardown()
        uiView.isPlaying = false
        uiView.rendersContinuously = false
        uiView.scene = nil
    }

    final class Coordinator: NSObject {
        private var scene: SCNScene?
        private let camNode = SCNNode()
        private let turntableNode = SCNNode()
        private var currentCarID: String = ""
        private var currentPaintID: String = ""
        private var currentRig: LoadedVehicleRig?
        private var cachedRigs: [String: LoadedVehicleRig] = [:]
        private var currentTimeOfDay: TimeOfDay?

        func setupShowroom(scene: SCNScene) {
            self.scene = scene

            let cam = SCNCamera()
            cam.fieldOfView = 40
            cam.zNear = 0.1
            cam.zFar = 120
            cam.wantsHDR = true
            cam.bloomIntensity = 0.20
            cam.bloomThreshold = 1.20
            cam.wantsExposureAdaptation = false
            camNode.camera = cam
            camNode.position = SCNVector3(3.15, 1.50, 5.20)
            camNode.look(at: SCNVector3(0.75, 0.56, 0.0))
            scene.rootNode.addChildNode(camNode)

            let key = SCNLight()
            key.type = .directional
            key.color = UIColor(red: 1.0, green: 0.96, blue: 0.90, alpha: 1.0)
            key.intensity = 1650
            key.castsShadow = true
            key.shadowRadius = 4.0
            key.shadowSampleCount = 8
            let keyNode = SCNNode()
            keyNode.light = key
            keyNode.position = SCNVector3(5, 9, 6)
            keyNode.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(keyNode)

            let rim = SCNLight()
            rim.type = .directional
            rim.color = UIColor(red: 1.0, green: 0.84, blue: 0.68, alpha: 1.0)
            rim.intensity = 720
            let rimNode = SCNNode()
            rimNode.light = rim
            rimNode.position = SCNVector3(-6, 4.5, -5)
            rimNode.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(rimNode)

            let fill = SCNLight()
            fill.type = .ambient
            fill.color = UIColor(red: 0.44, green: 0.48, blue: 0.56, alpha: 1.0)
            fill.intensity = 440
            let fillNode = SCNNode()
            fillNode.light = fill
            scene.rootNode.addChildNode(fillNode)

            let floor = SCNFloor()
            floor.reflectivity = 0.22
            floor.reflectionFalloffEnd = 4.2
            let floorMat = SCNMaterial()
            floorMat.lightingModel = .physicallyBased
            floorMat.diffuse.contents = UIColor(red: 0.09, green: 0.095, blue: 0.105, alpha: 1.0)
            floorMat.roughness.contents = 0.28
            floorMat.metalness.contents = 0.14
            floor.materials = [floorMat]
            scene.rootNode.addChildNode(SCNNode(geometry: floor))

            let ring = SCNTorus(ringRadius: 3.55, pipeRadius: 0.018)
            let ringMat = SCNMaterial()
            ringMat.lightingModel = .physicallyBased
            ringMat.diffuse.contents = UIColor(red: 0.46, green: 0.48, blue: 0.52, alpha: 1.0)
            ringMat.metalness.contents = 0.82
            ringMat.roughness.contents = 0.28
            ring.materials = [ringMat]
            let ringNode = SCNNode(geometry: ring)
            ringNode.position = SCNVector3(0, 0.012, 0)
            scene.rootNode.addChildNode(ringNode)

            turntableNode.eulerAngles.y = -0.58
            let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 24.0))
            turntableNode.runAction(spin, forKey: "spin")
            scene.rootNode.addChildNode(turntableNode)
        }

        func teardown() {
            turntableNode.removeAllActions()
            cachedRigs.removeAll()
            currentRig = nil
            scene = nil
        }

        func updateCar(car: CarSpec, paint: PaintSwatch, timeOfDay: TimeOfDay) {
            guard let scene = scene else { return }

            if currentTimeOfDay != timeOfDay {
                currentTimeOfDay = timeOfDay
                let envImg = HighwaySceneController.skyEnvironmentTexture(for: timeOfDay)
                scene.lightingEnvironment.contents = envImg
                scene.lightingEnvironment.intensity = 1.25
                scene.background.contents = envImg
            }

            if currentCarID != car.id {
                currentCarID = car.id
                currentPaintID = paint.id
                currentRig?.rootNode.isHidden = true

                let rig: LoadedVehicleRig
                if let cached = cachedRigs[car.id] {
                    rig = cached
                } else {
                    let rimTint: UIColor?
                    switch car.id {
                    case "raptor":  rimTint = UIColor(red: 0.44, green: 0.38, blue: 0.30, alpha: 1.0)
                    case "megacar": rimTint = UIColor(red: 0.62, green: 0.66, blue: 0.74, alpha: 1.0)
                    default:        rimTint = nil
                    }
                    let built = ModelLoader.shared.instantiateVehicle(
                        modelName: car.modelName,
                        isPlayer: true,
                        rimTint: rimTint,
                        includeCockpit: false
                    )
                    built.setCockpitMode(false)
                    built.setBrakeLights(active: false)
                    turntableNode.addChildNode(built.rootNode)
                    cachedRigs[car.id] = built
                    rig = built
                }

                rig.applyPaint(paint)
                rig.rootNode.isHidden = false
                currentRig = rig

                // Tailor showroom framing to each vehicle's stature (massive Raptor vs low Megacar!)
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0.35
                if car.id == "raptor" {
                    camNode.position = SCNVector3(3.85, 1.98, 6.25)
                    camNode.look(at: SCNVector3(0.85, 0.88, 0.0))
                } else if car.id == "megacar" {
                    camNode.position = SCNVector3(3.30, 1.44, 5.45)
                    camNode.look(at: SCNVector3(0.78, 0.50, 0.0))
                } else {
                    camNode.position = SCNVector3(3.15, 1.50, 5.20)
                    camNode.look(at: SCNVector3(0.75, 0.56, 0.0))
                }
                SCNTransaction.commit()
            } else if currentPaintID != paint.id {
                currentPaintID = paint.id
                currentRig?.applyPaint(paint)
            }
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let trans = gesture.translation(in: gesture.view)
            let deltaYaw = Float(trans.x) * 0.012
            turntableNode.eulerAngles.y += deltaYaw
            gesture.setTranslation(.zero, in: gesture.view)
        }
    }
}
