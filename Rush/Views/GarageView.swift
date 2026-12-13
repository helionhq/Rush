import SceneKit
import SwiftUI

private final class GarageAudioHolder: ObservableObject {
    let engine = EngineAudioEngine()
}

struct GarageView: View {
    @ObservedObject var settings: GameSettings
    let onStartDrive: () -> Void
    @State private var showSettings = false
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

            // Subtle dark vignette framing the 3D car for crisp text legibility
            LinearGradient(
                colors: [
                    Color.black.opacity(0.65),
                    Color.clear,
                    Color.clear,
                    Color.black.opacity(0.78)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            HStack(spacing: 16) {
                // LEFT SIDE: Brand header + Car showcase info + Car & Paint pickers
                VStack(alignment: .leading, spacing: 10) {
                    // Header
                    HStack(spacing: 10) {
                        Text("RUSH")
                            .font(.system(size: 30, weight: .black, design: .rounded))
                            .italic()
                            .tracking(3)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [.white, Color(red: 1.0, green: 0.42, blue: 0.24)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )

                        Text("ENDLESS HIGHWAY")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.6)
                            .foregroundColor(.white.opacity(0.65))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Capsule())

                        Spacer()
                    }

                    // Active car badge + headline
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedCar.categoryTag)
                            .font(.system(size: 10, weight: .heavy))
                            .tracking(1.8)
                            .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.25))

                        Text(selectedCar.displayName)
                            .font(.system(size: 26, weight: .black, design: .rounded))
                            .italic()
                            .foregroundColor(.white)

                        HStack(spacing: 10) {
                            Text(selectedCar.engineLabel)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundColor(.white.opacity(0.72))

                            Button {
                                audioHolder.engine.playShowroomRev(for: selectedCar, volume: settings.soundVolume)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 10, weight: .bold))
                                    Text("REV")
                                        .font(.system(size: 10, weight: .black))
                                        .tracking(1.0)
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color(red: 1.0, green: 0.36, blue: 0.16).opacity(0.85))
                                .clipShape(Capsule())
                            }
                        }
                    }

                    Spacer()

                    // Paint Swatches (all unlocked!)
                    HStack(spacing: 8) {
                        Text("PAINT")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.4)
                            .foregroundColor(.white.opacity(0.55))

                        ForEach(Array(selectedCar.paints.enumerated()), id: \.element.id) { idx, swatch in
                            let isSelected = (settings.selectedPaintIndices[selectedCar.id] ?? 0) == idx
                            Button {
                                settings.setPaintIndex(idx, for: selectedCar.id)
                            } label: {
                                Circle()
                                    .fill(swatch.swiftUIColor)
                                    .frame(width: 24, height: 24)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.white, lineWidth: isSelected ? 2.5 : 0.8)
                                    )
                                    .scaleEffect(isSelected ? 1.15 : 1.0)
                                    .animation(.spring(response: 0.25), value: isSelected)
                            }
                            .accessibilityLabel(swatch.name)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }

                        Text(selectedPaint.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.white.opacity(0.75))
                            .padding(.leading, 4)
                    }

                    // 3 Car Cards (All 3 unlocked immediately, zero grind!)
                    HStack(spacing: 8) {
                        ForEach(CarSpec.allCars) { car in
                            let active = car.id == selectedCar.id
                            Button {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                                    settings.selectedCarID = car.id
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(car.categoryTag)
                                        .font(.system(size: 9, weight: .bold))
                                        .tracking(1.0)
                                        .foregroundColor(active ? Color(red: 1.0, green: 0.50, blue: 0.28) : .white.opacity(0.5))
                                    Text(car.displayName)
                                        .font(.system(size: 13, weight: .black, design: .rounded))
                                        .italic()
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text("\(car.horsepower) HP • \(car.zeroToHundred)")
                                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                        .foregroundColor(.white.opacity(0.7))
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(active ? Color.white.opacity(0.18) : Color.black.opacity(0.45))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .strokeBorder(
                                            active ? Color(red: 1.0, green: 0.40, blue: 0.22) : Color.white.opacity(0.14),
                                            lineWidth: active ? 2 : 1
                                        )
                                )
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)

                // RIGHT SIDE: Specs, Traffic Mode, 3/5 Lives, Time of Day, DRIVE button
                VStack(spacing: 9) {
                    // Top bar: Best Score + Settings button
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("BEST (\(settings.trafficMode.title))")
                                .font(.system(size: 9, weight: .bold))
                                .tracking(1.2)
                                .foregroundColor(.white.opacity(0.55))
                            Text("\(RunHUDState.bestScore(for: settings.trafficMode).formatted())")
                                .font(.system(size: 17, weight: .black, design: .monospaced))
                                .foregroundColor(.white)
                        }
                        Spacer()
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(.white)
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.14))
                                .clipShape(Circle())
                        }
                    }

                    // Compact Car Specs Card
                    VStack(spacing: 6) {
                        HStack {
                            specPill(label: "0-100", value: selectedCar.zeroToHundred)
                            specPill(label: "TOP", value: "\(Int(selectedCar.topSpeedKmh))")
                            specPill(label: "POWER", value: "\(selectedCar.horsepower) HP")
                        }
                        statRow(label: "ACCEL", value: selectedCar.accelRating)
                        statRow(label: "SPEED", value: selectedCar.topSpeedRating)
                        statRow(label: "AGILITY", value: selectedCar.agilityRating)
                    }
                    .padding(10)
                    .background(Color.black.opacity(0.52))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                    )

                    // Traffic Density Picker (LIGHT / RUSH / HEAVY)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("TRAFFIC")
                                .font(.system(size: 9, weight: .bold))
                                .tracking(1.3)
                                .foregroundColor(.white.opacity(0.6))
                            Spacer()
                            Text(settings.trafficMode.subtitle)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(Color(red: 1.0, green: 0.62, blue: 0.34))
                                .lineLimit(1)
                        }
                        HStack(spacing: 6) {
                            ForEach(TrafficMode.allCases) { mode in
                                let active = settings.trafficMode == mode
                                Button {
                                    settings.trafficMode = mode
                                } label: {
                                    Text(mode.title)
                                        .font(.system(size: 11, weight: .black))
                                        .tracking(0.8)
                                        .foregroundColor(active ? .black : .white.opacity(0.8))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                        .background(active ? Color.white : Color.white.opacity(0.10))
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                            }
                        }
                    }
                    .padding(9)
                    .background(Color.black.opacity(0.52))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    // Lives (3 or 5) + Time of Day inline row
                    HStack(spacing: 8) {
                        // Lives picker (3 or 5)
                        HStack(spacing: 4) {
                            Image(systemName: "heart.fill")
                                .font(.system(size: 10))
                                .foregroundColor(Color(red: 1.0, green: 0.25, blue: 0.35))
                            ForEach([3, 5], id: \.self) { count in
                                let active = settings.maxLives == count
                                Button {
                                    settings.maxLives = count
                                } label: {
                                    Text("\(count)")
                                        .font(.system(size: 12, weight: .black, design: .monospaced))
                                        .foregroundColor(active ? .white : .white.opacity(0.5))
                                        .frame(width: 28, height: 24)
                                        .background(active ? Color(red: 0.95, green: 0.22, blue: 0.32) : Color.white.opacity(0.08))
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.52))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        // Time of day picker
                        HStack(spacing: 3) {
                            ForEach(TimeOfDay.allCases) { tod in
                                let active = settings.timeOfDay == tod
                                Button {
                                    settings.timeOfDay = tod
                                } label: {
                                    Text(tod.title)
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(active ? .black : .white.opacity(0.75))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(active ? Color.white : Color.clear)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                            }
                        }
                        .padding(3)
                        .background(Color.black.opacity(0.52))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    // Giant DRIVE Launch Button
                    Button {
                        audioHolder.engine.stop()
                        onStartDrive()
                    } label: {
                        HStack(spacing: 8) {
                            Text("DRIVE")
                                .font(.system(size: 20, weight: .black, design: .rounded))
                                .italic()
                                .tracking(2.5)
                            Image(systemName: "chevron.right.2")
                                .font(.system(size: 16, weight: .black))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 1.0, green: 0.38, blue: 0.14),
                                    Color(red: 0.94, green: 0.14, blue: 0.32)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .shadow(color: Color(red: 1.0, green: 0.25, blue: 0.22).opacity(0.5), radius: 14, y: 4)
                    }
                }
                .frame(width: 280)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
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
                .font(.system(size: 8, weight: .bold))
                .tracking(1.0)
                .foregroundColor(.white.opacity(0.5))
            Text(value)
                .font(.system(size: 12, weight: .black, design: .monospaced))
                .foregroundColor(.white)
        }
        .frame(maxWidth: .infinity)
    }

    private func statRow(label: String, value: Double) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(1.0)
                .foregroundColor(.white.opacity(0.6))
                .frame(width: 46, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.48, blue: 0.18), Color(red: 1.0, green: 0.22, blue: 0.36)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: geo.size.width * CGFloat(value))
                }
            }
            .frame(height: 5)
        }
    }
}

/// Interactive 3D Showroom using SceneKit (auto-spins smoothly + touch-orbitable!)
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
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.updateCar(car: car, paint: paint, timeOfDay: timeOfDay)
    }

    final class Coordinator: NSObject {
        private var scene: SCNScene?
        private let turntableNode = SCNNode()
        private var currentCarID: String = ""
        private var currentRig: LoadedVehicleRig?
        private var currentTimeOfDay: TimeOfDay?
        private var userYawOffset: Float = 0.0

        func setupShowroom(scene: SCNScene) {
            self.scene = scene

            // Camera offset slightly right so car sits heroically in left-center of widescreen!
            let camNode = SCNNode()
            let cam = SCNCamera()
            cam.fieldOfView = 40
            cam.zNear = 0.1
            cam.zFar = 120
            cam.wantsHDR = true
            cam.bloomIntensity = 0.42
            cam.bloomThreshold = 1.05
            cam.wantsExposureAdaptation = false
            camNode.camera = cam
            camNode.position = SCNVector3(3.15, 1.55, 5.15)
            camNode.look(at: SCNVector3(0.75, 0.58, 0.0))
            scene.rootNode.addChildNode(camNode)

            // Studio Key Light
            let key = SCNLight()
            key.type = .directional
            key.color = UIColor(red: 1.0, green: 0.94, blue: 0.86, alpha: 1.0)
            key.intensity = 1550
            key.castsShadow = true
            key.shadowRadius = 4.0
            key.shadowSampleCount = 8
            let keyNode = SCNNode()
            keyNode.light = key
            keyNode.position = SCNVector3(5, 9, 6)
            keyNode.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(keyNode)

            // Rim Accent Light (warm sunset orange/crimson edge highlight!)
            let rim = SCNLight()
            rim.type = .directional
            rim.color = UIColor(red: 1.0, green: 0.45, blue: 0.25, alpha: 1.0)
            rim.intensity = 850
            let rimNode = SCNNode()
            rimNode.light = rim
            rimNode.position = SCNVector3(-6, 4, -5)
            rimNode.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(rimNode)

            // Cool Fill Light
            let fill = SCNLight()
            fill.type = .ambient
            fill.color = UIColor(red: 0.36, green: 0.42, blue: 0.56, alpha: 1.0)
            fill.intensity = 420
            let fillNode = SCNNode()
            fillNode.light = fill
            scene.rootNode.addChildNode(fillNode)

            // Glossy Dark Studio Showroom Floor
            let floor = SCNFloor()
            floor.reflectivity = 0.24
            floor.reflectionFalloffEnd = 4.5
            let floorMat = SCNMaterial()
            floorMat.lightingModel = .physicallyBased
            floorMat.diffuse.contents = UIColor(red: 0.06, green: 0.065, blue: 0.085, alpha: 1.0)
            floorMat.roughness.contents = 0.24
            floorMat.metalness.contents = 0.20
            floor.materials = [floorMat]
            scene.rootNode.addChildNode(SCNNode(geometry: floor))

            // Subtle glowing showroom ring under car
            let ring = SCNTorus(ringRadius: 3.1, pipeRadius: 0.025)
            let ringMat = SCNMaterial()
            ringMat.lightingModel = .constant
            ringMat.diffuse.contents = UIColor(red: 1.0, green: 0.36, blue: 0.18, alpha: 0.75)
            ringMat.emission.contents = UIColor(red: 1.0, green: 0.32, blue: 0.16, alpha: 1.0)
            ring.materials = [ringMat]
            let ringNode = SCNNode(geometry: ring)
            ringNode.position = SCNVector3(0, 0.015, 0)
            scene.rootNode.addChildNode(ringNode)

            // Turntable
            turntableNode.eulerAngles.y = -0.58 // Start showing sexy rear/front 3/4!
            let spin = SCNAction.repeatForever(SCNAction.rotateBy(x: 0, y: CGFloat.pi * 2, z: 0, duration: 22.0))
            turntableNode.runAction(spin, forKey: "spin")
            scene.rootNode.addChildNode(turntableNode)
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
                currentRig?.rootNode.removeFromParentNode()
                let rimTint: UIColor? = (car.id == "m5") ? UIColor(red: 0.76, green: 0.64, blue: 0.42, alpha: 1.0) : nil
                let rig = ModelLoader.shared.instantiateVehicle(modelName: car.modelName, isPlayer: true, rimTint: rimTint)
                rig.applyPaint(paint)
                rig.setBrakeLights(active: false)
                turntableNode.addChildNode(rig.rootNode)
                currentRig = rig
            } else {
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
