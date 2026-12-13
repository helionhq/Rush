import CoreMotion
import Foundation
import SceneKit
import UIKit

private struct RunConfig {
    let car: CarSpec
    let paint: PaintSwatch
    let trafficMode: TrafficMode
    let maxLives: Int
    var controlScheme: ControlScheme
    var cameraPreset: CameraPreset
    var timeOfDay: TimeOfDay
    var autoGas: Bool
    var manualShifting: Bool
    var soundVolume: Float
    var hapticsEnabled: Bool
    var steeringSensitivity: Float

    init(from settings: GameSettings) {
        let c = settings.selectedCar
        self.car = c
        self.paint = settings.paintSwatch(for: c)
        self.trafficMode = settings.trafficMode
        self.maxLives = settings.maxLives
        self.controlScheme = settings.controlScheme
        self.cameraPreset = settings.cameraPreset
        self.timeOfDay = settings.timeOfDay
        self.autoGas = settings.autoGas
        self.manualShifting = settings.manualShifting
        self.soundVolume = settings.soundVolume
        self.hapticsEnabled = settings.hapticsEnabled
        self.steeringSensitivity = settings.steeringSensitivity
    }
}

final class HighwaySceneController: NSObject, SCNSceneRendererDelegate {
    let scene = SCNScene()
    weak var scnView: SCNView?

    private let settings: GameSettings
    private let hud: RunHUDState
    private let physics: DrivingPhysics
    private let traffic = TrafficDirector()
    private let audio = EngineAudioEngine()
    private let haptics = HapticsManager()
    private let motionManager = CMMotionManager()

    // Thread-safe render-thread command queue (fixes P0 restart/settings races!)
    private let cmdLock = NSLock()
    private var pendingCommands: [() -> Void] = []
    private var activeConfig: RunConfig

    // Thread-safe live touch input state
    private let inputLock = NSLock()
    private var buttonSteerValue: Float = 0.0
    private var dragSteerValue: Float = 0.0
    private var gasPressed: Bool = false
    private var brakePressed: Bool = false
    private var queuedShiftUp: Bool = false
    private var queuedShiftDown: Bool = false
    private var tiltSteerValue: Float = 0.0
    private var tiltNeutral: Float = 0.0
    private var tiltCalibrated: Bool = false
    private var tiltFiltered: Float = 0.0
    private var cachedLandscapeSign: Float = -1.0
    private var orientationObserver: NSObjectProtocol?

    // Scene nodes
    private let cameraNode = SCNNode()
    private let cameraObj = SCNCamera()
    private let sunLightNode = SCNNode()
    private let ambientLightNode = SCNNode()
    private let playerHeadlightNode = SCNNode()

    private var playerRig: LoadedVehicleRig?
    private var trafficRigs: [Int: LoadedVehicleRig] = [:]
    private var trafficPool: [TrafficVehicleType: [LoadedVehicleRig]] = [:]
    private var appliedTimeOfDay: TimeOfDay?

    // Endless pooled flattened highway
    private let chunkLength: Float = 44.0
    private let chunkCount: Int = 13
    private var roadChunks: [SCNNode] = []

    // Timing, Scoring & Crash Reveal
    private var lastFrameTime: TimeInterval = 0
    private var isActiveRun: Bool = false
    private var isPausedFlag: Bool = false
    private var isGameOverPending: Bool = false
    private var isGameOverShown: Bool = false
    private var gameOverDelayTimer: Float = 0.0
    private var hitStopTimer: Float = 0.0

    private var scoreAccumulator: Double = 0.0
    private var comboCount: Int = 0
    private var comboTimer: Float = 0.0
    private let comboDuration: Float = 4.4
    private var cleanCutsCount: Int = 0
    private var threadNeedlesCount: Int = 0
    private var bestCombo: Int = 0
    private var topSpeedKmh: Float = 0.0
    private var livesRemaining: Int = 3

    // Camera smoothing state
    private var camX: Float = 0.0
    private var camY: Float = 2.2
    private var camZ: Float = 6.5
    private var camRoll: Float = 0.0
    private var camFov: CGFloat = 78.0
    private var crashShakeIntensity: Float = 0.0
    private var damageFlash: Float = 0.0
    private var slowMoFactor: Float = 1.0
    private var hudSyncAccumulator: TimeInterval = 0.0

    // Cached procedural textures (generated once!)
    private lazy var asphaltTexture: UIImage = Self.makeAsphaltTexture()
    private lazy var skylineTexture: UIImage = Self.makeBuildingWindowTexture()
    private lazy var lampPoolTexture: UIImage = Self.makeLampPoolTexture()
    private static var cachedSkyTextures: [TimeOfDay: UIImage] = [:]

    init(settings: GameSettings, hud: RunHUDState) {
        self.settings = settings
        self.hud = hud
        self.activeConfig = RunConfig(from: settings)
        self.physics = DrivingPhysics(car: settings.selectedCar)
        super.init()
        ModelLoader.shared.preloadAllTemplates()
        setupScene()
        prewarmTrafficPool()
        observeOrientationChanges()
    }

    deinit {
        if let obs = orientationObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        stopSession()
    }

    private func observeOrientationChanges() {
        orientationObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.orientationDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshLandscapeOrientation(resetCalibrationIfChanged: true)
        }
    }

    private func enqueueOnRenderThread(_ block: @escaping () -> Void) {
        cmdLock.lock()
        pendingCommands.append(block)
        cmdLock.unlock()
    }

    // MARK: - Scene Construction

    private func setupScene() {
        cameraObj.zNear = 0.35
        cameraObj.zFar = 500.0
        // Horizontal FOV ensures identical cinematic framing across all iPhone aspect ratios (zero fisheye!)
        cameraObj.projectionDirection = .horizontal
        cameraObj.fieldOfView = 78.0
        cameraObj.wantsHDR = true
        cameraObj.bloomIntensity = 0.32
        cameraObj.bloomThreshold = 1.08
        cameraObj.bloomBlurRadius = 7.0
        cameraObj.wantsExposureAdaptation = false
        cameraObj.exposureOffset = 0.0
        cameraNode.camera = cameraObj
        cameraNode.position = SCNVector3(0, 2.2, 6.5)
        scene.rootNode.addChildNode(cameraNode)

        let sun = SCNLight()
        sun.type = .directional
        sun.castsShadow = true
        sun.shadowRadius = 2.5
        sun.shadowSampleCount = 4
        sun.shadowMapSize = CGSize(width: 1024, height: 1024)
        sun.automaticallyAdjustsShadowProjection = false
        sun.orthographicScale = 22.0
        sun.zNear = 1.0
        sun.zFar = 90.0
        sunLightNode.light = sun
        scene.rootNode.addChildNode(sunLightNode)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambientLightNode.light = ambient
        scene.rootNode.addChildNode(ambientLightNode)

        let headSpot = SCNLight()
        headSpot.type = .spot
        headSpot.spotInnerAngle = 22
        headSpot.spotOuterAngle = 56
        headSpot.attenuationStartDistance = 4
        headSpot.attenuationEndDistance = 78
        headSpot.color = UIColor(red: 0.94, green: 0.97, blue: 1.0, alpha: 1.0)
        headSpot.intensity = 1400
        playerHeadlightNode.light = headSpot
        playerHeadlightNode.eulerAngles = SCNVector3(-0.08, 0, 0)
        scene.rootNode.addChildNode(playerHeadlightNode)

        buildHighwayPool()
        applyTimeOfDayIfNeeded(activeConfig.timeOfDay)
    }

    private func prewarmTrafficPool() {
        let counts: [TrafficVehicleType: Int] = [
            .sedan: 9,
            .coupe: 8,
            .suv: 8,
            .truck: 4
        ]
        for (type, count) in counts {
            var pool: [LoadedVehicleRig] = []
            pool.reserveCapacity(count)
            for _ in 0..<count {
                let rig = ModelLoader.shared.instantiateVehicle(modelName: type.rawValue, isPlayer: false)
                rig.rootNode.isHidden = true
                scene.rootNode.addChildNode(rig.rootNode)
                pool.append(rig)
            }
            trafficPool[type] = pool
        }
    }

    private func buildHighwayPool() {
        for chunk in roadChunks { chunk.removeFromParentNode() }
        roadChunks.removeAll()

        let asphaltMat = SCNMaterial()
        asphaltMat.lightingModel = .physicallyBased
        asphaltMat.diffuse.contents = asphaltTexture
        asphaltMat.diffuse.wrapS = .clamp
        asphaltMat.diffuse.wrapT = .repeat
        asphaltMat.diffuse.contentsTransform = SCNMatrix4MakeScale(1, 2.0, 1)
        asphaltMat.diffuse.mipFilter = .linear
        asphaltMat.diffuse.minificationFilter = .linear
        asphaltMat.diffuse.magnificationFilter = .linear
        asphaltMat.diffuse.maxAnisotropy = 16
        asphaltMat.roughness.contents = 0.62
        asphaltMat.metalness.contents = 0.08

        let barrierMat = SCNMaterial()
        barrierMat.lightingModel = .physicallyBased
        barrierMat.diffuse.contents = UIColor(red: 0.34, green: 0.36, blue: 0.40, alpha: 1.0)
        barrierMat.roughness.contents = 0.85

        let poleMat = SCNMaterial()
        poleMat.lightingModel = .physicallyBased
        poleMat.diffuse.contents = UIColor(red: 0.22, green: 0.24, blue: 0.28, alpha: 1.0)
        poleMat.metalness.contents = 0.68
        poleMat.roughness.contents = 0.35

        let lampGlowMat = SCNMaterial()
        lampGlowMat.lightingModel = .constant
        lampGlowMat.diffuse.contents = UIColor(red: 1.0, green: 0.92, blue: 0.76, alpha: 1.0)
        lampGlowMat.emission.contents = UIColor(red: 1.0, green: 0.90, blue: 0.72, alpha: 1.0)
        lampGlowMat.emission.intensity = 2.0

        let reflectorMat = SCNMaterial()
        reflectorMat.lightingModel = .constant
        reflectorMat.diffuse.contents = UIColor(red: 1.0, green: 0.42, blue: 0.12, alpha: 1.0)
        reflectorMat.emission.contents = UIColor(red: 1.0, green: 0.36, blue: 0.08, alpha: 1.0)
        reflectorMat.emission.intensity = 1.6

        let laneStudMat = SCNMaterial()
        laneStudMat.lightingModel = .constant
        laneStudMat.diffuse.contents = UIColor(red: 0.95, green: 0.98, blue: 1.0, alpha: 1.0)
        laneStudMat.emission.contents = UIColor(red: 0.82, green: 0.92, blue: 1.0, alpha: 1.0)
        laneStudMat.emission.intensity = 1.25

        let lampPoolMat = SCNMaterial()
        lampPoolMat.lightingModel = .constant
        lampPoolMat.diffuse.contents = lampPoolTexture
        lampPoolMat.blendMode = .add
        lampPoolMat.writesToDepthBuffer = false

        let groundMat = SCNMaterial()
        groundMat.lightingModel = .physicallyBased
        groundMat.diffuse.contents = UIColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
        groundMat.roughness.contents = 0.95

        let gantrySignMat = SCNMaterial()
        gantrySignMat.lightingModel = .physicallyBased
        gantrySignMat.diffuse.contents = UIColor(red: 0.04, green: 0.34, blue: 0.20, alpha: 1.0)
        gantrySignMat.emission.contents = UIColor(red: 0.04, green: 0.22, blue: 0.12, alpha: 1.0)
        gantrySignMat.roughness.contents = 0.35

        let buildingMat = SCNMaterial()
        buildingMat.lightingModel = .physicallyBased
        buildingMat.diffuse.contents = UIColor(red: 0.08, green: 0.09, blue: 0.13, alpha: 1.0)
        buildingMat.emission.contents = skylineTexture
        buildingMat.emission.intensity = 0.85
        buildingMat.roughness.contents = 0.55

        let roadWidth = CGFloat(HighwayLayout.roadAsphaltHalfWidth * 2.0)

        for idx in 0..<chunkCount {
            let chunk = SCNNode()

            // Main asphalt deck
            let roadPlane = SCNPlane(width: roadWidth, height: CGFloat(chunkLength))
            roadPlane.materials = [asphaltMat]
            let roadNode = SCNNode(geometry: roadPlane)
            roadNode.eulerAngles.x = -Float.pi / 2
            chunk.addChildNode(roadNode)

            // Subtle overhead streetlamp light pools on the asphalt (strong 2 Hz speed rhythm at 300 km/h!)
            let poolPlane = SCNPlane(width: roadWidth * 0.92, height: 15.0)
            poolPlane.materials = [lampPoolMat]
            let poolNode = SCNNode(geometry: poolPlane)
            poolNode.eulerAngles.x = -Float.pi / 2
            poolNode.position = SCNVector3(0, 0.014, 0)
            chunk.addChildNode(poolNode)

            // Raised glowing cat's-eye pavement studs along lane dividers every 11m
            for r in 0..<4 {
                let rz = -chunkLength * 0.5 + 5.5 + Float(r) * 11.0
                for divX in [-3.75, 0.0, 3.75] as [Float] {
                    let cat = SCNBox(width: 0.14, height: 0.04, length: 0.24, chamferRadius: 0.01)
                    cat.materials = [laneStudMat]
                    let catNode = SCNNode(geometry: cat)
                    catNode.position = SCNVector3(divX, 0.02, rz)
                    chunk.addChildNode(catNode)
                }
            }

            // Flanking ground skirts
            for side in [-1.0, 1.0] {
                let skirt = SCNPlane(width: 90.0, height: CGFloat(chunkLength))
                skirt.materials = [groundMat]
                let skirtNode = SCNNode(geometry: skirt)
                skirtNode.eulerAngles.x = -Float.pi / 2
                skirtNode.position = SCNVector3(Float(side) * (HighwayLayout.roadAsphaltHalfWidth + 45.0), -0.05, 0)
                chunk.addChildNode(skirtNode)
            }

            // Concrete Jersey barriers + reflectors + delineator posts + light poles
            for side in [-1.0, 1.0] {
                let bx = Float(side) * HighwayLayout.barrierX
                let barrier = SCNBox(width: 0.62, height: 1.05, length: CGFloat(chunkLength), chamferRadius: 0.08)
                barrier.materials = [barrierMat]
                let barrierNode = SCNNode(geometry: barrier)
                barrierNode.position = SCNVector3(bx, 0.50, 0)
                chunk.addChildNode(barrierNode)

                for r in 0..<4 {
                    let rz = -chunkLength * 0.5 + 5.5 + Float(r) * 11.0
                    let stud = SCNBox(width: 0.06, height: 0.14, length: 0.35, chamferRadius: 0.01)
                    stud.materials = [reflectorMat]
                    let studNode = SCNNode(geometry: stud)
                    studNode.position = SCNVector3(bx - Float(side) * 0.32, 0.72, rz)
                    chunk.addChildNode(studNode)

                    if r % 2 == 0 {
                        let post = SCNBox(width: 0.07, height: 0.52, length: 0.07, chamferRadius: 0.01)
                        post.materials = [reflectorMat]
                        let postNode = SCNNode(geometry: post)
                        postNode.position = SCNVector3(bx, 1.24, rz)
                        chunk.addChildNode(postNode)
                    }
                }

                let pole = SCNCylinder(radius: 0.10, height: 8.4)
                pole.radialSegmentCount = 6
                pole.materials = [poleMat]
                let poleNode = SCNNode(geometry: pole)
                poleNode.position = SCNVector3(bx + Float(side) * 0.35, 4.2, 0)
                chunk.addChildNode(poleNode)

                let arm = SCNBox(width: 3.1, height: 0.14, length: 0.16, chamferRadius: 0.03)
                arm.materials = [poleMat]
                let armNode = SCNNode(geometry: arm)
                armNode.position = SCNVector3(bx - Float(side) * 1.15, 8.3, 0)
                chunk.addChildNode(armNode)

                let lamp = SCNBox(width: 0.95, height: 0.09, length: 0.32, chamferRadius: 0.02)
                lamp.materials = [lampGlowMat]
                let lampNode = SCNNode(geometry: lamp)
                lampNode.position = SCNVector3(bx - Float(side) * 2.25, 8.2, 0)
                chunk.addChildNode(lampNode)
            }

            // Overhead Highway Sign Gantry every 4 chunks
            if idx % 4 == 2 {
                let gantrySpan = CGFloat(HighwayLayout.barrierX * 2.0 + 1.4)
                let truss = SCNBox(width: gantrySpan, height: 0.55, length: 0.55, chamferRadius: 0.05)
                truss.materials = [poleMat]
                let trussNode = SCNNode(geometry: truss)
                trussNode.position = SCNVector3(0, 7.6, -chunkLength * 0.25)
                chunk.addChildNode(trussNode)

                for side in [-1.0, 1.0] {
                    let leg = SCNBox(width: 0.45, height: 7.8, length: 0.45, chamferRadius: 0.04)
                    leg.materials = [poleMat]
                    let legNode = SCNNode(geometry: leg)
                    legNode.position = SCNVector3(Float(side) * (HighwayLayout.barrierX + 0.65), 3.9, -chunkLength * 0.25)
                    chunk.addChildNode(legNode)
                }

                for sx in [-4.0, 4.0] as [Float] {
                    let board = SCNBox(width: 5.8, height: 1.9, length: 0.18, chamferRadius: 0.05)
                    board.materials = [gantrySignMat]
                    let boardNode = SCNNode(geometry: board)
                    boardNode.position = SCNVector3(sx, 7.35, -chunkLength * 0.25 + 0.34)
                    chunk.addChildNode(boardNode)
                }
            }

            // Distant urban expressway skyline silhouettes
            let seed = idx * 17 + 3
            for side in [-1.0, 1.0] {
                let bHeight = Float(14 + ((seed + (side > 0 ? 7 : 0)) % 26))
                let bWidth = Float(10 + ((seed * 3) % 12))
                let bDepth = Float(14 + ((seed * 5) % 16))
                let xDist = Float(22 + ((seed * 11 + (side > 0 ? 5 : 0)) % 24))
                let bldg = SCNBox(width: CGFloat(bWidth), height: CGFloat(bHeight), length: CGFloat(bDepth), chamferRadius: 0.0)
                bldg.materials = [buildingMat]
                let bNode = SCNNode(geometry: bldg)
                bNode.position = SCNVector3(Float(side) * xDist, bHeight * 0.5 - 0.1, Float((seed % 20) - 10))
                chunk.addChildNode(bNode)
            }

            // Flatten each chunk to slash draw calls ~10x & disable environment shadow casting!
            let flattened = chunk.flattenedClone()
            flattened.name = "chunk_\(idx)"
            flattened.castsShadow = false
            flattened.enumerateHierarchy { node, _ in
                node.castsShadow = false
            }
            flattened.position = SCNVector3(0, 0, Float(1 - idx) * chunkLength)
            scene.rootNode.addChildNode(flattened)
            roadChunks.append(flattened)
        }
    }

    private func applyTimeOfDayIfNeeded(_ tod: TimeOfDay) {
        guard appliedTimeOfDay != tod else { return }
        appliedTimeOfDay = tod

        let skyImg = Self.skyEnvironmentTexture(for: tod)
        scene.background.contents = skyImg
        scene.lightingEnvironment.contents = skyImg

        switch tod {
        case .sunset:
            scene.lightingEnvironment.intensity = 1.25
            scene.fogStartDistance = 135
            scene.fogEndDistance = 420
            // Matches sky horizon band cleanly — zero purple fog seam!
            scene.fogColor = UIColor(red: 0.78, green: 0.44, blue: 0.32, alpha: 1.0)
            sunLightNode.light?.color = UIColor(red: 1.0, green: 0.76, blue: 0.52, alpha: 1.0)
            sunLightNode.light?.intensity = 1550
            sunLightNode.eulerAngles = SCNVector3(-0.34, 0.48, 0)
            ambientLightNode.light?.color = UIColor(red: 0.44, green: 0.36, blue: 0.52, alpha: 1.0)
            ambientLightNode.light?.intensity = 460
            playerHeadlightNode.light?.intensity = 1400

        case .midnight:
            scene.lightingEnvironment.intensity = 0.95
            scene.fogStartDistance = 105
            scene.fogEndDistance = 370
            scene.fogColor = UIColor(red: 0.10, green: 0.13, blue: 0.25, alpha: 1.0)
            sunLightNode.light?.color = UIColor(red: 0.62, green: 0.76, blue: 1.0, alpha: 1.0)
            sunLightNode.light?.intensity = 720
            sunLightNode.eulerAngles = SCNVector3(-0.62, -0.35, 0)
            ambientLightNode.light?.color = UIColor(red: 0.22, green: 0.28, blue: 0.48, alpha: 1.0)
            ambientLightNode.light?.intensity = 380
            playerHeadlightNode.light?.intensity = 2500

        case .daylight:
            scene.lightingEnvironment.intensity = 1.40
            scene.fogStartDistance = 175
            scene.fogEndDistance = 465
            scene.fogColor = UIColor(red: 0.80, green: 0.86, blue: 0.92, alpha: 1.0)
            sunLightNode.light?.color = UIColor(red: 1.0, green: 0.97, blue: 0.92, alpha: 1.0)
            sunLightNode.light?.intensity = 1950
            sunLightNode.eulerAngles = SCNVector3(-0.78, 0.42, 0)
            ambientLightNode.light?.color = UIColor(red: 0.64, green: 0.76, blue: 0.94, alpha: 1.0)
            ambientLightNode.light?.intensity = 600
            playerHeadlightNode.light?.intensity = 450
        }
    }

    // MARK: - Thread-Safe Run Lifecycle (Main Thread -> Render Thread Queue)

    func startNewRun() {
        let config = RunConfig(from: settings)
        let maxLives = config.maxLives
        let mode = config.trafficMode

        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = true
            self.hud.reset(maxLives: maxLives, mode: mode)
            self.refreshLandscapeOrientation(resetCalibrationIfChanged: true)
        }
        haptics.isEnabled = config.hapticsEnabled
        haptics.prepare()
        configureMotionInput(scheme: config.controlScheme)
        audio.start()

        enqueueOnRenderThread { [weak self] in
            self?.performStartNewRunOnRenderThread(config: config)
        }
    }

    private func performStartNewRunOnRenderThread(config: RunConfig) {
        activeConfig = config
        applyTimeOfDayIfNeeded(config.timeOfDay)

        // Rebuild player vehicle rig cleanly on render thread
        playerRig?.rootNode.removeFromParentNode()
        let rimTint: UIColor? = (config.car.id == "m5") ? UIColor(red: 0.76, green: 0.64, blue: 0.42, alpha: 1.0) : nil
        let rig = ModelLoader.shared.instantiateVehicle(modelName: config.car.modelName, isPlayer: true, rimTint: rimTint)
        rig.applyPaint(config.paint)
        rig.rootNode.position = SCNVector3(HighwayLayout.laneCenters[1], 0, 0)
        scene.rootNode.addChildNode(rig.rootNode)
        playerRig = rig

        // Return all active traffic rigs to pool & prewarm initial wave
        for (_, tRig) in trafficRigs {
            returnTrafficRigToPool(tRig)
        }
        trafficRigs.removeAll()
        let initialTraffic = traffic.prewarmInitialTraffic(mode: config.trafficMode)
        for state in initialTraffic {
            attachTrafficRigFromPool(for: state)
        }

        // Reset physics, road chunk layout, scoring, camera
        physics.reset(for: config.car)
        for idx in 0..<roadChunks.count {
            roadChunks[idx].position.z = Float(1 - idx) * chunkLength
        }
        scoreAccumulator = 0
        comboCount = 0
        comboTimer = 0
        cleanCutsCount = 0
        threadNeedlesCount = 0
        bestCombo = 0
        topSpeedKmh = 0
        livesRemaining = config.maxLives
        crashShakeIntensity = 0
        damageFlash = 0
        slowMoFactor = 1.0
        lastFrameTime = 0
        hitStopTimer = 0
        gameOverDelayTimer = 0

        camX = physics.posX
        camY = config.car.cameraHeightOffset
        camZ = config.car.cameraDistanceOffset
        camRoll = 0
        camFov = 78.0

        inputLock.lock()
        buttonSteerValue = 0
        dragSteerValue = 0
        gasPressed = false
        brakePressed = false
        queuedShiftUp = false
        queuedShiftDown = false
        tiltCalibrated = false
        inputLock.unlock()

        isActiveRun = true
        isPausedFlag = false
        isGameOverPending = false
        isGameOverShown = false

        updateAudio(muted: false, onRumble: false, onLimiter: false, volumeScale: 1.0)
    }

    func pauseRun() {
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false
            self.hud.isPaused = true
        }
        enqueueOnRenderThread { [weak self] in
            guard let self = self else { return }
            self.isPausedFlag = true
            self.updateAudio(muted: true, onRumble: false, onLimiter: false, volumeScale: 0.0)
        }
    }

    func resumeRun() {
        // Snapshot only safe live settings (NEVER change trafficMode or maxLives mid-run to prevent exploits!)
        let scheme = settings.controlScheme
        let cam = settings.cameraPreset
        let tod = settings.timeOfDay
        let autoGas = settings.autoGas
        let manual = settings.manualShifting
        let vol = settings.soundVolume
        let hapticsOn = settings.hapticsEnabled
        let sens = settings.steeringSensitivity

        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = true
            self.hud.isPaused = false
            self.refreshLandscapeOrientation(resetCalibrationIfChanged: true)
        }
        haptics.isEnabled = hapticsOn
        configureMotionInput(scheme: scheme)
        audio.start()

        enqueueOnRenderThread { [weak self] in
            guard let self = self else { return }
            self.activeConfig.controlScheme = scheme
            self.activeConfig.cameraPreset = cam
            self.activeConfig.timeOfDay = tod
            self.activeConfig.autoGas = autoGas
            self.activeConfig.manualShifting = manual
            self.activeConfig.soundVolume = vol
            self.activeConfig.hapticsEnabled = hapticsOn
            self.activeConfig.steeringSensitivity = sens
            self.applyTimeOfDayIfNeeded(tod)
            self.lastFrameTime = 0
            self.isPausedFlag = false
            self.updateAudio(muted: false, onRumble: false, onLimiter: false, volumeScale: 1.0)
        }
    }

    func updateCameraPreset(_ preset: CameraPreset) {
        enqueueOnRenderThread { [weak self] in
            self?.activeConfig.cameraPreset = preset
        }
    }

    func stopSession() {
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        motionManager.stopDeviceMotionUpdates()
        audio.stop()
        enqueueOnRenderThread { [weak self] in
            self?.isActiveRun = false
        }
    }

    // MARK: - Thread-Safe Control Input Hooks

    func setButtonSteer(_ value: Float) {
        inputLock.lock()
        buttonSteerValue = min(max(value, -1.0), 1.0)
        inputLock.unlock()
    }

    func setDragSteer(_ value: Float) {
        inputLock.lock()
        dragSteerValue = min(max(value, -1.0), 1.0)
        inputLock.unlock()
    }

    func setGas(_ pressed: Bool) {
        inputLock.lock()
        gasPressed = pressed
        inputLock.unlock()
    }

    func setBrake(_ pressed: Bool) {
        inputLock.lock()
        brakePressed = pressed
        inputLock.unlock()
    }

    func requestShiftUp() {
        inputLock.lock()
        queuedShiftUp = true
        inputLock.unlock()
    }

    func requestShiftDown() {
        inputLock.lock()
        queuedShiftDown = true
        inputLock.unlock()
    }

    private func refreshLandscapeOrientation(resetCalibrationIfChanged: Bool) {
        let scenes = UIApplication.shared.connectedScenes
        let windowScene = scenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene
            ?? scenes.first as? UIWindowScene
        guard let orient = windowScene?.interfaceOrientation,
              orient == .landscapeLeft || orient == .landscapeRight else { return }
        let sign: Float = (orient == .landscapeLeft) ? -1.0 : 1.0
        inputLock.lock()
        let changed = (cachedLandscapeSign != sign)
        cachedLandscapeSign = sign
        if changed && resetCalibrationIfChanged {
            tiltCalibrated = false
            tiltFiltered = 0
            tiltSteerValue = 0
        }
        inputLock.unlock()
    }

    private func configureMotionInput(scheme: ControlScheme) {
        if scheme == .tilt && motionManager.isDeviceMotionAvailable {
            motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
            motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let self = self, let g = motion?.gravity else { return }
                self.inputLock.lock()
                let sign = self.cachedLandscapeSign
                let raw = Float(g.y) * sign
                if !self.tiltCalibrated {
                    self.tiltNeutral = raw
                    self.tiltCalibrated = true
                }
                let centered = raw - self.tiltNeutral
                // Smooth low-pass filter (immune to haptic impulses thanks to sensor-fused gravity!)
                self.tiltFiltered += (centered - self.tiltFiltered) * 0.24
                let dead: Float = 0.04
                if abs(self.tiltFiltered) < dead {
                    self.tiltSteerValue = 0
                } else {
                    let norm = (abs(self.tiltFiltered) - dead) / 0.34
                    self.tiltSteerValue = min(max(norm, 0.0), 1.0) * (self.tiltFiltered >= 0 ? 1.0 : -1.0)
                }
                self.inputLock.unlock()
            }
        } else {
            motionManager.stopDeviceMotionUpdates()
            inputLock.lock()
            tiltSteerValue = 0
            tiltFiltered = 0
            tiltCalibrated = false
            inputLock.unlock()
        }
    }

    // MARK: - SCNSceneRendererDelegate (60/120Hz Render Thread Loop)

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        // 1. Drain queued lifecycle commands cleanly on render thread!
        cmdLock.lock()
        let cmds = pendingCommands
        pendingCommands.removeAll(keepingCapacity: true)
        cmdLock.unlock()
        for cmd in cmds { cmd() }

        guard isActiveRun else { return }

        if lastFrameTime == 0 {
            lastFrameTime = time
            return
        }
        let rawDt = Float(min(max(time - lastFrameTime, 0.001), 0.05))
        lastFrameTime = time

        if isPausedFlag { return }

        // Brief tactile hit-stop freeze on collision impact (65ms)
        if hitStopTimer > 0 {
            hitStopTimer = max(0, hitStopTimer - rawDt)
            updateCamera(dt: rawDt, time: time)
            return
        }

        // Smooth dramatic slow-mo crash reveal (1.25s) before presenting Game Over card!
        let dt: Float
        if isGameOverPending {
            slowMoFactor = max(0.14, slowMoFactor - rawDt * 1.15)
            dt = rawDt * slowMoFactor
            gameOverDelayTimer -= rawDt
            if gameOverDelayTimer <= 0 && !isGameOverShown {
                presentGameOverOverlay()
            }
        } else {
            dt = rawDt
        }

        // 2. Snapshot player inputs safely
        var input = ControlInput()
        if !isGameOverPending {
            inputLock.lock()
            let btn = buttonSteerValue
            let drg = dragSteerValue
            let tlt = tiltSteerValue
            let gas = gasPressed
            let brk = brakePressed
            let sUp = queuedShiftUp
            let sDn = queuedShiftDown
            queuedShiftUp = false
            queuedShiftDown = false
            inputLock.unlock()

            switch activeConfig.controlScheme {
            case .buttons: input.steer = btn
            case .drag:    input.steer = drg
            case .tilt:    input.steer = tlt
            }
            input.brake = brk ? 1.0 : 0.0
            input.throttle = activeConfig.autoGas ? (brk ? 0.0 : 1.0) : ((gas && !brk) ? 1.0 : 0.0)
            input.shiftUpRequested = sUp
            input.shiftDownRequested = sDn
        } else {
            input.brake = 0.55
        }

        // 3. Step vehicle powertrain & chassis physics
        let physEvents = physics.step(
            dt: dt,
            input: input,
            manualShifting: activeConfig.manualShifting,
            steerSensitivity: activeConfig.steeringSensitivity,
            isDragOrTilt: activeConfig.controlScheme != .buttons
        )

        if !isGameOverPending {
            if physEvents.upshiftOccurred {
                audio.triggerUpshift(intensity: physEvents.shiftIntensity)
                haptics.playUpshift(intensity: physEvents.shiftIntensity)
            }
            if physEvents.downshiftOccurred {
                audio.triggerDownshift(intensity: physEvents.shiftIntensity)
                haptics.playDownshift()
            }
            if physEvents.overrunPop {
                audio.triggerOverrunCrackles(withBOV: physics.car.engineProfile == .twinTurboV8)
            }
            if physEvents.onRumbleStrip {
                haptics.playRumblePulse(now: time)
            }
            if physEvents.barrierScrape {
                crashShakeIntensity = max(crashShakeIntensity, 0.35)
                haptics.playCleanCut(isCloseCall: true)
            }
        }

        // 4. Advance every visible highway chunk smoothly; recycle only chunks that passed behind the camera!
        let dz = physics.speedMPS * dt
        for chunk in roadChunks {
            chunk.position.z += dz
        }
        var minZ = roadChunks.map(\.position.z).min() ?? 0.0
        let recycleThreshold = chunkLength * 1.5
        for chunk in roadChunks where chunk.position.z > recycleThreshold {
            minZ -= chunkLength
            chunk.position.z = minZ
        }

        // 5. Step formation-locked traffic director
        let trafficResult = traffic.step(
            dt: dt,
            playerX: physics.posX,
            playerSpeedMPS: physics.speedMPS,
            playerCar: physics.car,
            playerInvulnerable: physics.isInvulnerable || isGameOverPending,
            playerOnShoulder: physics.isOnShoulder
        )

        for spawned in trafficResult.spawnedCars {
            attachTrafficRigFromPool(for: spawned)
        }
        for removedID in trafficResult.removedCarIDs {
            if let rig = trafficRigs.removeValue(forKey: removedID) {
                returnTrafficRigToPool(rig)
            }
        }

        // Anticipatory Doppler whooshes (peaks right as car flashes past the mirror!)
        if !isGameOverPending {
            for w in trafficResult.dopplerWhooshes {
                audio.triggerDopplerPass(pan: w.pan, relativeSpeedMPS: w.relSpeed, combo: comboCount, isScoringPass: false)
            }
        }

        // Handle collision!
        if let hitCar = trafficResult.collidedCar, !isGameOverPending {
            handleCollision(with: hitCar)
        }

        // Handle Clean Cut / Razor Cut / Thread the Needle scoring!
        var newCallout: CalloutEvent?
        if !isGameOverPending {
            for pass in trafficResult.passEvents {
                let speedBonus = 1.0 + Double(max(0, pass.relativeSpeedMPS)) / 32.0
                let proximityBonus = 1.0 + Double(max(0, 1.55 - min(pass.lateralGap, 1.55))) * 0.45
                switch pass.kind {
                case .fastFlyby:
                    break
                case .cleanCut:
                    comboCount += 1
                    comboTimer = comboDuration
                    cleanCutsCount += 1
                    bestCombo = max(bestCombo, comboCount)
                    let mult = currentComboMultiplier() * activeConfig.trafficMode.scoreMultiplier
                    let pts = Int(Double(pass.basePoints) * speedBonus * proximityBonus * mult)
                    scoreAccumulator += Double(pts)
                    physics.triggerCleanCutSurge(intensity: 0.78)
                    audio.triggerDopplerPass(pan: pass.stereoPan, relativeSpeedMPS: pass.relativeSpeedMPS, combo: comboCount, isScoringPass: true)
                    haptics.playCleanCut(isCloseCall: false)
                    newCallout = CalloutEvent(title: "CLEAN CUT", points: pts, accentHex: 0x38E5FF, createdAt: time)

                case .closeCall:
                    comboCount += 1
                    comboTimer = comboDuration
                    cleanCutsCount += 1
                    bestCombo = max(bestCombo, comboCount)
                    let mult = currentComboMultiplier() * activeConfig.trafficMode.scoreMultiplier
                    let pts = Int(Double(pass.basePoints) * speedBonus * proximityBonus * mult)
                    scoreAccumulator += Double(pts)
                    physics.triggerCleanCutSurge(intensity: 1.08)
                    audio.triggerDopplerPass(pan: pass.stereoPan, relativeSpeedMPS: pass.relativeSpeedMPS, combo: comboCount, isScoringPass: true)
                    haptics.playCleanCut(isCloseCall: true)
                    newCallout = CalloutEvent(title: "RAZOR CUT", points: pts, accentHex: 0xFF9F1C, createdAt: time)

                case .threadTheNeedle:
                    comboCount += 2
                    comboTimer = comboDuration
                    cleanCutsCount += 1
                    threadNeedlesCount += 1
                    bestCombo = max(bestCombo, comboCount)
                    let mult = currentComboMultiplier() * activeConfig.trafficMode.scoreMultiplier
                    let pts = Int(Double(pass.basePoints) * speedBonus * mult)
                    scoreAccumulator += Double(pts)
                    physics.triggerCleanCutSurge(intensity: 1.35)
                    audio.triggerDopplerPass(pan: 0.0, relativeSpeedMPS: pass.relativeSpeedMPS * 1.2, combo: comboCount, isScoringPass: true)
                    haptics.playThreadTheNeedle()
                    newCallout = CalloutEvent(title: "THREAD THE NEEDLE!", points: pts, accentHex: 0xFF3366, createdAt: time)
                }
            }
        }

        // 6. Balanced Distance Scoring (rewards weaving over passive cruising!) & Sprint-Friendly Combo Decay
        if !isGameOverPending {
            let speedKmh = physics.speedKmh
            topSpeedKmh = max(topSpeedKmh, speedKmh)
            if speedKmh > 60 && !physics.isOnShoulder {
                let speedBonus = Double(pow(speedKmh / 100.0, 1.35))
                let distPoints = Double(physics.speedMPS * dt) * 0.42 * speedBonus * activeConfig.trafficMode.scoreMultiplier
                scoreAccumulator += distPoints
            }
            // Freeze combo timer across empty open sprint patches so sprinting NEVER punishes your streak!
            if comboTimer > 0 && trafficResult.hasCarAheadSoon {
                comboTimer = max(0, comboTimer - dt)
                if comboTimer == 0 {
                    comboCount = 0
                }
            }
        }

        // 7. Update Player 3D Rig
        if let rig = playerRig {
            rig.rootNode.position = SCNVector3(physics.posX, 0, 0)
            rig.rootNode.eulerAngles.y = physics.visualYawRad
            rig.bodyTiltNode.eulerAngles.z = physics.bodyRollRad
            rig.bodyTiltNode.eulerAngles.x = physics.bodyPitchRad
            rig.updateWheels(spinRad: physics.wheelSpinRad, frontSteerRad: physics.frontWheelSteerRad)
            rig.setBrakeLights(active: physics.isBraking)
            rig.setExhaustFlames(intensity: physics.exhaustFlameIntensity)

            if physics.isInvulnerable && !isGameOverPending {
                let blink = sin(time * 28.0) > -0.25
                rig.rootNode.opacity = blink ? 1.0 : 0.38
            } else {
                rig.rootNode.opacity = 1.0
            }
        }

        playerHeadlightNode.position = SCNVector3(physics.posX, 0.85, -1.6)
        sunLightNode.position = SCNVector3(physics.posX + 10, 22, 6)

        // 8. Update Active Traffic 3D Rigs (with real headway brake lights!)
        for state in traffic.cars {
            guard let tRig = trafficRigs[state.id] else { continue }
            tRig.rootNode.position = SCNVector3(state.posX, 0, state.posZ)
            tRig.rootNode.eulerAngles.y = state.visualYawRad
            if state.posZ > -260.0 {
                tRig.updateWheels(spinRad: state.wheelSpinRad, frontSteerRad: 0)
                tRig.setBlinker(direction: state.blinkerDirection, phase: state.blinkerPhase)
                tRig.setBrakeLights(active: state.isBraking)
            }
        }

        // 9. Update Camera & Real-Time Audio Engine
        updateCamera(dt: dt, time: time)

        let audioFade: Float = isGameOverPending ? max(0.0, gameOverDelayTimer / 1.25) : 1.0
        updateAudio(
            muted: isGameOverShown,
            onRumble: physEvents.onRumbleStrip,
            onLimiter: physEvents.isOnRevLimiter,
            volumeScale: audioFade
        )

        crashShakeIntensity *= exp(-rawDt * 7.0)
        damageFlash = max(0, damageFlash - rawDt * 2.2)

        hudSyncAccumulator += TimeInterval(rawDt)
        if hudSyncAccumulator >= (1.0 / 60.0) || newCallout != nil {
            hudSyncAccumulator = 0
            syncHUD(callout: newCallout, now: time)
        }
    }

    private func handleCollision(with hitCar: TrafficCarState) {
        livesRemaining = max(0, livesRemaining - 1)
        comboCount = 0
        comboTimer = 0
        crashShakeIntensity = 1.0
        damageFlash = 0.88
        hitStopTimer = 0.065 // 65ms tactile impact freeze-frame!

        physics.applyCollision(trafficX: hitCar.posX, trafficSpeedMPS: hitCar.speedMPS)
        audio.triggerCrash(intensity: 1.0)
        haptics.playCollision()

        if livesRemaining <= 0 {
            isGameOverPending = true
            gameOverDelayTimer = 1.25 // Let dramatic slow-mo crash play out before showing Game Over!
        }
    }

    private func presentGameOverOverlay() {
        isGameOverShown = true
        // Capture all render-thread stats BEFORE dispatching to main thread!
        let finalScore = Int(scoreAccumulator)
        let mode = activeConfig.trafficMode
        let isNewBest = RunHUDState.saveBestScore(finalScore, for: mode)
        let best = RunHUDState.bestScore(for: mode)
        let topSpd = Int(topSpeedKmh.rounded())
        let distKm = physics.distanceMeters / 1000.0
        let cuts = cleanCutsCount
        let threads = threadNeedlesCount
        let bCombo = bestCombo

        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false
            self.hud.livesRemaining = 0
            self.hud.score = finalScore
            self.hud.bestScore = best
            self.hud.topSpeedKmh = topSpd
            self.hud.distanceKm = distKm
            self.hud.cleanCutsCount = cuts
            self.hud.threadNeedlesCount = threads
            self.hud.bestCombo = bCombo
            self.hud.isNewBest = isNewBest
            self.hud.isGameOver = true
        }
    }

    private func updateCamera(dt: Float, time: TimeInterval) {
        let car = physics.car
        let speedKmh = physics.speedKmh
        let speedFrac = min(max(speedKmh / max(car.topSpeedKmh, 1.0), 0.0), 1.1)

        let targetX: Float
        let targetY: Float
        let targetZ: Float
        let lookAheadY: Float
        let lookAheadZ: Float
        let baseHorizontalFov: Float

        switch activeConfig.cameraPreset {
        case .chaseClose:
            let accelPull = min(max(physics.longitudinalAccel / 14.0, -0.35), 1.0) * 0.55
            let surgePull: Float = physics.isSurgeActive ? 0.35 : 0.0
            targetX = physics.posX * 0.94 + physics.lateralVel * 0.042
            targetY = car.cameraHeightOffset - speedFrac * 0.14
            targetZ = car.cameraDistanceOffset + accelPull + surgePull
            lookAheadY = car.visualHeight * 0.62
            lookAheadZ = -24.0
            baseHorizontalFov = 78.0 + speedFrac * 14.0 + (physics.isSurgeActive ? 3.2 : 0.0)

        case .chaseFar:
            let accelPull = min(max(physics.longitudinalAccel / 14.0, -0.3), 1.0) * 0.45
            targetX = physics.posX * 0.88 + physics.lateralVel * 0.05
            targetY = car.cameraHeightOffset + 0.95
            targetZ = car.cameraDistanceOffset + 2.35 + accelPull
            lookAheadY = car.visualHeight * 0.54
            lookAheadZ = -30.0
            baseHorizontalFov = 74.0 + speedFrac * 12.0

        case .hood:
            // Positioned cleanly on forward hood outside cabin glass!
            targetX = physics.posX
            targetY = car.visualHeight * 0.78
            targetZ = -(car.hitboxHalfLength - 0.82)
            lookAheadY = car.visualHeight * 0.68
            lookAheadZ = -38.0
            baseHorizontalFov = 86.0 + speedFrac * 14.0
        }

        let followSpeed: Float = (activeConfig.cameraPreset == .hood) ? 40.0 : 13.0
        let aPos = 1.0 - exp(-followSpeed * dt)
        camX += (targetX - camX) * aPos
        camY += (targetY - camY) * (1.0 - exp(-10.0 * dt))
        camZ += (targetZ - camZ) * (1.0 - exp(-9.5 * dt))

        let targetRoll = (activeConfig.cameraPreset == .hood ? -0.022 : -0.040) * (physics.lateralVel / max(car.maxLateralSpeed, 1.0))
        camRoll += (targetRoll - camRoll) * (1.0 - exp(-9.0 * dt))

        // Direct un-filtered shift FOV pulse so every upshift visibly kicks!
        let desiredFov = CGFloat(baseHorizontalFov + physics.shiftFovPulseDeg)
        camFov += (desiredFov - camFov) * CGFloat(1.0 - exp(-14.0 * dt))
        cameraObj.fieldOfView = camFov

        // Organic non-periodic road tremor + subtle low-frequency undulation + crash shake
        let highSpeedShake = max(0.0, (speedKmh - 215.0) / 185.0) * 0.016
        let totalShake = highSpeedShake + crashShakeIntensity * 0.28
        let nx = valueNoise1D(Float(time * 24.0)) * totalShake
        let ny = valueNoise1D(Float(time * 29.0 + 37.3)) * totalShake * 0.75
        let roadUndulationPitch = sin(Float(time * 4.8)) * 0.0022 * speedFrac

        cameraNode.position = SCNVector3(camX + nx, camY + ny, camZ)
        cameraNode.look(at: SCNVector3(physics.posX + physics.lateralVel * 0.14, lookAheadY, lookAheadZ))
        // Apply synchronized upshift camera pitch nod + road undulation + banking roll!
        cameraNode.eulerAngles.x += physics.shiftCameraNodRad + roadUndulationPitch
        cameraNode.eulerAngles.z += camRoll
    }

    private func valueNoise1D(_ x: Float) -> Float {
        let i = floor(x)
        let f = x - i
        let u = f * f * (3.0 - 2.0 * f)
        func hash(_ n: Float) -> Float {
            let s = sin(n * 127.1) * 43758.5453
            return (s - floor(s)) * 2.0 - 1.0
        }
        return hash(i) * (1.0 - u) + hash(i + 1.0) * u
    }

    private func updateAudio(muted: Bool, onRumble: Bool, onLimiter: Bool, volumeScale: Float) {
        let t = AudioTelemetry(
            rpm: physics.rpm,
            rpmNormalized: physics.rpmNormalized,
            throttle: physics.throttleLoad,
            speedKmh: physics.speedKmh,
            isShifting: physics.isShifting,
            isOnRevLimiter: onLimiter,
            tireScrub: physics.tireScrubIntensity,
            onRumbleStrip: onRumble,
            profile: physics.car.engineProfile,
            masterVolume: activeConfig.soundVolume * volumeScale,
            isMuted: muted
        )
        audio.update(telemetry: t)
    }

    private func syncHUD(callout: CalloutEvent?, now: TimeInterval) {
        let speedInt = Int(physics.speedKmh.rounded())
        let rpmNorm = Double(physics.rpmNormalized)
        let rpmVal = Int(physics.rpm.rounded())
        let gear = physics.currentGear
        let shifting = physics.isShifting
        let redline = physics.rpm >= physics.car.redlineRPM * 0.91
        let braking = physics.isBraking
        let surge = physics.isSurgeActive
        let scoreVal = Int(scoreAccumulator)
        let distKm = physics.distanceMeters / 1000.0
        let topSpd = Int(topSpeedKmh.rounded())
        let lives = livesRemaining
        let invuln = physics.isInvulnerable
        let dmgAlpha = Double(damageFlash)
        let speedLines = Double(min(max((physics.speedKmh - 205.0) / 175.0, 0.0), 1.0))
        let cCount = comboCount
        let cMult = currentComboMultiplier()
        let cTimerFrac = Double(comboTimer / comboDuration)
        let cuts = cleanCutsCount

        // Freeze Game Over result snapshot once Game Over card is shown (slow-mo crash continues in 3D!)
        let freezeFinalStats = isGameOverShown

        // Diff-checked updates to avoid redundant SwiftUI body invalidations!
        DispatchQueue.main.async {
            if self.hud.speedKmh != speedInt { self.hud.speedKmh = speedInt }
            if abs(self.hud.rpmNormalized - rpmNorm) > 0.008 { self.hud.rpmNormalized = rpmNorm }
            if self.hud.rpmValue != rpmVal { self.hud.rpmValue = rpmVal }
            if self.hud.gear != gear { self.hud.gear = gear }
            if self.hud.isShifting != shifting { self.hud.isShifting = shifting }
            if self.hud.isRedline != redline { self.hud.isRedline = redline }
            if self.hud.isBraking != braking { self.hud.isBraking = braking }
            if self.hud.isBoostSurge != surge { self.hud.isBoostSurge = surge }
            if abs(self.hud.damageFlashAlpha - dmgAlpha) > 0.015 { self.hud.damageFlashAlpha = dmgAlpha }
            if abs(self.hud.speedLineIntensity - speedLines) > 0.015 { self.hud.speedLineIntensity = speedLines }

            if !freezeFinalStats {
                if self.hud.score != scoreVal { self.hud.score = scoreVal }
                if abs(self.hud.distanceKm - distKm) > 0.009 { self.hud.distanceKm = distKm }
                if self.hud.topSpeedKmh != topSpd { self.hud.topSpeedKmh = topSpd }
                if self.hud.livesRemaining != lives { self.hud.livesRemaining = lives }
                if self.hud.isInvulnerable != invuln { self.hud.isInvulnerable = invuln }
                if self.hud.comboCount != cCount { self.hud.comboCount = cCount }
                if abs(self.hud.comboMultiplier - cMult) > 0.01 { self.hud.comboMultiplier = cMult }
                if abs(self.hud.comboTimeRemaining - cTimerFrac) > 0.015 { self.hud.comboTimeRemaining = cTimerFrac }
                if self.hud.cleanCutsCount != cuts { self.hud.cleanCutsCount = cuts }
            }

            if let callout = callout {
                self.hud.activeCallout = callout
            } else if let existing = self.hud.activeCallout, now - existing.createdAt > 1.25 {
                self.hud.activeCallout = nil
            }
        }
    }

    private func currentComboMultiplier() -> Double {
        return min(5.0, 1.0 + Double(comboCount) * 0.25)
    }

    // MARK: - Pooled Traffic Rig Checkout/Return (Zero Mid-Run Allocation!)

    private func attachTrafficRigFromPool(for state: TrafficCarState) {
        let rig: LoadedVehicleRig
        if var bucket = trafficPool[state.type], let recycled = bucket.popLast() {
            trafficPool[state.type] = bucket
            rig = recycled
        } else {
            rig = ModelLoader.shared.instantiateVehicle(modelName: state.type.rawValue, isPlayer: false)
            scene.rootNode.addChildNode(rig.rootNode)
        }
        rig.applyTrafficPaint(state.paintColor)
        rig.setBrakeLights(active: false)
        rig.setBlinker(direction: 0, phase: 0)
        rig.rootNode.position = SCNVector3(state.posX, 0, state.posZ)
        rig.rootNode.eulerAngles = SCNVector3Zero
        rig.rootNode.isHidden = false
        trafficRigs[state.id] = rig
    }

    private func returnTrafficRigToPool(_ rig: LoadedVehicleRig) {
        rig.rootNode.isHidden = true
        rig.setBlinker(direction: 0, phase: 0)
        rig.setBrakeLights(active: false)
        if let type = TrafficVehicleType(rawValue: rig.modelName) {
            trafficPool[type, default: []].append(rig)
        } else {
            rig.rootNode.removeFromParentNode()
        }
    }

    // MARK: - Procedural Textures (Asphalt, Lamp Pools, Softbox Sky Reflections, City Windows)

    private static func makeAsphaltTexture() -> UIImage {
        let w = 1024
        let h = 1024
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h))
        return renderer.image { ctx in
            let cg = ctx.cgContext

            cg.setFillColor(UIColor(red: 0.145, green: 0.150, blue: 0.165, alpha: 1.0).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))

            var rng: UInt32 = 0x1234_5678
            func randF() -> CGFloat {
                rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                return CGFloat(rng & 0xFFFF) / 65535.0
            }
            for _ in 0..<2800 {
                let x = randF() * CGFloat(w)
                let y = randF() * CGFloat(h)
                let v = 0.11 + randF() * 0.08
                cg.setFillColor(UIColor(white: v, alpha: 0.32).cgColor)
                cg.fill(CGRect(x: x, y: y, width: 2 + randF() * 3, height: 6 + randF() * 14))
            }

            let totalW = HighwayLayout.roadAsphaltHalfWidth * 2.0
            func xPx(_ meters: Float) -> CGFloat {
                CGFloat((meters + HighwayLayout.roadAsphaltHalfWidth) / totalW) * CGFloat(w)
            }

            // Tire wear tracks
            for laneCenter in HighwayLayout.laneCenters {
                for offset in [-0.72, 0.72] as [Float] {
                    let tx = xPx(laneCenter + offset)
                    cg.setFillColor(UIColor(white: 0.08, alpha: 0.28).cgColor)
                    cg.fill(CGRect(x: tx - 14, y: 0, width: 28, height: CGFloat(h)))
                }
            }

            // Subtle transverse expansion joint seam lines (near-field speed texture!)
            cg.setFillColor(UIColor(white: 0.07, alpha: 0.36).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: 4))
            cg.fill(CGRect(x: 0, y: h / 2, width: w, height: 4))

            // Solid amber left shoulder line & solid white right shoulder line
            cg.setFillColor(UIColor(red: 0.96, green: 0.72, blue: 0.14, alpha: 0.94).cgColor)
            cg.fill(CGRect(x: xPx(-7.50) - 5, y: 0, width: 10, height: CGFloat(h)))

            cg.setFillColor(UIColor(red: 0.94, green: 0.95, blue: 0.98, alpha: 0.94).cgColor)
            cg.fill(CGRect(x: xPx(7.50) - 5, y: 0, width: 10, height: CGFloat(h)))

            // Rumble strip grooves
            for yStep in stride(from: 0, to: h, by: 32) {
                cg.setFillColor(UIColor(white: 0.06, alpha: 0.65).cgColor)
                cg.fill(CGRect(x: xPx(-7.88) - 10, y: CGFloat(yStep), width: 20, height: 14))
                cg.fill(CGRect(x: xPx(7.88) - 10, y: CGFloat(yStep), width: 20, height: 14))
            }

            // Crisp dashed white lane dividers
            cg.setFillColor(UIColor(red: 0.94, green: 0.95, blue: 0.98, alpha: 0.94).cgColor)
            for dividerX in [-3.75, 0.0, 3.75] as [Float] {
                let px = xPx(dividerX) - 4.5
                for dash in 0..<2 {
                    let y0 = CGFloat(dash) * CGFloat(h) * 0.5 + 80
                    cg.fill(CGRect(x: px, y: y0, width: 9, height: 220))
                }
            }
        }
    }

    private static func makeLampPoolTexture() -> UIImage {
        let size = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.clear(CGRect(origin: .zero, size: size))
            let colors = [
                UIColor(red: 1.0, green: 0.88, blue: 0.68, alpha: 0.16).cgColor,
                UIColor(red: 1.0, green: 0.82, blue: 0.60, alpha: 0.05).cgColor,
                UIColor.clear.cgColor
            ] as CFArray
            let locs: [CGFloat] = [0.0, 0.55, 1.0]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
                cg.drawRadialGradient(
                    grad,
                    startCenter: CGPoint(x: 128, y: 128),
                    startRadius: 4,
                    endCenter: CGPoint(x: 128, y: 128),
                    endRadius: 124,
                    options: []
                )
            }
        }
    }

    private static func makeBuildingWindowTexture() -> UIImage {
        let size = CGSize(width: 256, height: 512)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor.black.cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            var rng: UInt32 = 0xCAFE_BABE
            func nextRand() -> UInt32 {
                rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                return rng
            }
            for row in stride(from: 12, to: 496, by: 20) {
                for col in stride(from: 10, to: 244, by: 18) {
                    let r = nextRand() % 100
                    if r < 34 {
                        let warm = (r % 3 != 0)
                        let color = warm
                            ? UIColor(red: 1.0, green: 0.82, blue: 0.52, alpha: 0.72)
                            : UIColor(red: 0.55, green: 0.84, blue: 1.0, alpha: 0.65)
                        cg.setFillColor(color.cgColor)
                        cg.fill(CGRect(x: col, y: row, width: 10, height: 8))
                    }
                }
            }
        }
    }

    static func skyEnvironmentTexture(for tod: TimeOfDay) -> UIImage {
        if let cached = cachedSkyTextures[tod] {
            return cached
        }
        let img = makeSkyEnvironmentTexture(for: tod)
        cachedSkyTextures[tod] = img
        return img
    }

    static func makeSkyEnvironmentTexture(for tod: TimeOfDay) -> UIImage {
        let size = CGSize(width: 1024, height: 512)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            let colors: [CGColor]
            let locations: [CGFloat]
            switch tod {
            case .sunset:
                colors = [
                    UIColor(red: 0.08, green: 0.09, blue: 0.22, alpha: 1.0).cgColor,
                    UIColor(red: 0.28, green: 0.15, blue: 0.36, alpha: 1.0).cgColor,
                    UIColor(red: 0.82, green: 0.36, blue: 0.26, alpha: 1.0).cgColor,
                    UIColor(red: 1.00, green: 0.68, blue: 0.38, alpha: 1.0).cgColor,
                    UIColor(red: 0.20, green: 0.14, blue: 0.18, alpha: 1.0).cgColor,
                    UIColor(red: 0.08, green: 0.08, blue: 0.10, alpha: 1.0).cgColor
                ]
                locations = [0.0, 0.24, 0.42, 0.50, 0.57, 1.0]
            case .midnight:
                colors = [
                    UIColor(red: 0.02, green: 0.03, blue: 0.09, alpha: 1.0).cgColor,
                    UIColor(red: 0.05, green: 0.08, blue: 0.20, alpha: 1.0).cgColor,
                    UIColor(red: 0.12, green: 0.17, blue: 0.35, alpha: 1.0).cgColor,
                    UIColor(red: 0.22, green: 0.18, blue: 0.36, alpha: 1.0).cgColor,
                    UIColor(red: 0.06, green: 0.07, blue: 0.12, alpha: 1.0).cgColor,
                    UIColor(red: 0.02, green: 0.02, blue: 0.04, alpha: 1.0).cgColor
                ]
                locations = [0.0, 0.25, 0.43, 0.50, 0.56, 1.0]
            case .daylight:
                colors = [
                    UIColor(red: 0.18, green: 0.48, blue: 0.88, alpha: 1.0).cgColor,
                    UIColor(red: 0.44, green: 0.70, blue: 0.95, alpha: 1.0).cgColor,
                    UIColor(red: 0.78, green: 0.87, blue: 0.96, alpha: 1.0).cgColor,
                    UIColor(red: 0.95, green: 0.93, blue: 0.88, alpha: 1.0).cgColor,
                    UIColor(red: 0.34, green: 0.36, blue: 0.40, alpha: 1.0).cgColor,
                    UIColor(red: 0.15, green: 0.16, blue: 0.19, alpha: 1.0).cgColor
                ]
                locations = [0.0, 0.26, 0.45, 0.51, 0.56, 1.0]
            }
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
                cg.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: size.height),
                    options: []
                )
            }

            // Subtle overhead bright highlight bands so metallic clearcoat car paint gleams dynamically!
            cg.setFillColor(UIColor(white: 1.0, alpha: tod == .midnight ? 0.14 : 0.22).cgColor)
            cg.fill(CGRect(x: 0, y: size.height * 0.16, width: size.width, height: 14))
            cg.setFillColor(UIColor(white: 1.0, alpha: tod == .midnight ? 0.10 : 0.16).cgColor)
            cg.fill(CGRect(x: 0, y: size.height * 0.32, width: size.width, height: 10))

            // Dusk sun disc / Night stars
            if tod == .sunset {
                let sunColors = [
                    UIColor(red: 1.0, green: 0.94, blue: 0.78, alpha: 0.95).cgColor,
                    UIColor(red: 1.0, green: 0.62, blue: 0.26, alpha: 0.35).cgColor,
                    UIColor.clear.cgColor
                ] as CFArray
                if let sunGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sunColors, locations: [0.0, 0.35, 1.0]) {
                    let center = CGPoint(x: size.width * 0.5, y: size.height * 0.47)
                    cg.drawRadialGradient(sunGrad, startCenter: center, startRadius: 6, endCenter: center, endRadius: 95, options: [])
                }
            } else if tod == .midnight {
                var rng: UInt32 = 0x9E37_79B9
                for _ in 0..<140 {
                    rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                    let sx = CGFloat(rng % 1024)
                    rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                    let sy = CGFloat(rng % 210)
                    let a = 0.35 + CGFloat(rng & 0xFF) / 512.0
                    cg.setFillColor(UIColor(white: 1.0, alpha: a).cgColor)
                    cg.fill(CGRect(x: sx, y: sy, width: 2, height: 2))
                }
            }
        }
    }
}
