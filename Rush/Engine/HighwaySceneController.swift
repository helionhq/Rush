import CoreMotion
import Foundation
import os
import SceneKit
import UIKit
import simd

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

private struct SparkParticle {
    let node: SCNNode
    var active: Bool = false
    var age: Float = 0.0
    var maxAge: Float = 0.42
    var vx: Float = 0.0
    var vy: Float = 0.0
    var vz: Float = 0.0
}

final class HighwaySceneController: NSObject, SCNSceneRendererDelegate {
    let scene = SCNScene()
    let cameraNode = SCNNode()
    weak var scnView: SCNView?

    private let settings: GameSettings
    private let hud: RunHUDState
    private let physics: DrivingPhysics
    private let traffic = TrafficDirector()
    private let audio = EngineAudioEngine()
    private let haptics = HapticsManager()
    private let motionManager = CMMotionManager()

    // Thread-safe render-thread command queue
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
    private let cameraObj = SCNCamera()
    private let sunLightNode = SCNNode()
    private let ambientLightNode = SCNNode()
    private let playerHeadlightNode = SCNNode()

    private var playerRig: LoadedVehicleRig?
    private var trafficRigs: [Int: LoadedVehicleRig] = [:]
    private var trafficPool: [TrafficVehicleType: [LoadedVehicleRig]] = [:]
    private var appliedTimeOfDay: TimeOfDay?

    // Pooled metallic impact sparks (zero mid-run allocations!)
    private var sparkPool: [SparkParticle] = []

    // Dynamic realistic environment materials updated cleanly per TimeOfDay
    private let grassMat = SCNMaterial()
    private let vergeMat = SCNMaterial()
    private let hillMat = SCNMaterial()
    private let foliageMatA = SCNMaterial()
    private let foliageMatB = SCNMaterial()
    private let lampGlowMat = SCNMaterial()
    private let lampPoolMat = SCNMaterial()
    private let reflectorMat = SCNMaterial()
    private var signBoardMats: [SCNMaterial] = []

    // Endless pooled realistic highway chunks (16 chunks = 704m sightline for 600 km/h!)
    private let chunkLength: Float = 44.0
    private let chunkCount: Int = 16
    private var roadChunks: [SCNNode] = []
    private var overpassChunkIndices: Set<Int> = [4, 10]

    // Thread-safe active session lock (eliminates render-thread/deinit races!)
    private let sessionActiveLock = OSAllocatedUnfairLock(initialState: false)

    // Timing, Scoring & Crash Reveal
    private var lastFrameTime: TimeInterval = 0
    private var isPausedFlag: Bool = false
    private var isGameOverPending: Bool = false
    private var isGameOverShown: Bool = false
    private var gameOverDelayTimer: Float = 0.0

    private var scoreAccumulator: Double = 0.0
    private var comboCount: Int = 0
    private var comboTimer: Float = 0.0
    private let comboDuration: Float = 4.4
    private var cleanCutsCount: Int = 0
    private var threadNeedlesCount: Int = 0
    private var bestCombo: Int = 0
    private var topSpeedKmh: Float = 0.0
    private var livesRemaining: Int = 3

    // Bulletproof level-horizon camera smoothing state (ZERO roll, ZERO 90-degree flips!)
    private var camX: Float = 0.0
    private var camY: Float = 1.2
    private var camZ: Float = 0.1
    private var camFov: CGFloat = 84.0
    private var seatGOffsetZ: Float = 0.0
    private var crashShakeIntensity: Float = 0.0
    private var damageFlash: Float = 0.0
    private var slowMoFactor: Float = 1.0
    private var hudSyncAccumulator: TimeInterval = 0.0
    private var overpassEchoBlend: Float = 0.0
    private var playerFrontWheelSpinRad: Float = 0.0
    private var playerRearWheelSpinRad: Float = 0.0

    // Cached procedural realistic textures (generated once!)
    private lazy var asphaltTexture: UIImage = Self.makeAsphaltTexture()
    private lazy var concreteTexture: UIImage = Self.makeConcreteTexture()
    private lazy var grassTexture: UIImage = Self.makeGrassTexture()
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
        prewarmSparkPool()
        observeOrientationChanges()
    }

    deinit {
        if let obs = orientationObserver {
            NotificationCenter.default.removeObserver(obs)
            orientationObserver = nil
        }
        sessionActiveLock.withLock { $0 = false }
        cmdLock.lock()
        pendingCommands.removeAll()
        cmdLock.unlock()
        motionManager.stopDeviceMotionUpdates()
        audio.stop()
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
        cameraObj.zNear = 0.08
        cameraObj.zFar = 640.0
        cameraObj.projectionDirection = .horizontal
        cameraObj.fieldOfView = 84.0
        cameraObj.wantsHDR = true
        // Subtle natural bloom only on bright specular/brake lights (never sci-fi glow!)
        cameraObj.bloomIntensity = 0.16
        cameraObj.bloomThreshold = 1.25
        cameraObj.bloomBlurRadius = 5.0
        cameraObj.wantsExposureAdaptation = false
        cameraObj.exposureOffset = 0.0
        cameraNode.camera = cameraObj
        cameraNode.position = SCNVector3(0, 1.2, 0.1)
        scene.rootNode.addChildNode(cameraNode)

        let sun = SCNLight()
        sun.type = .directional
        sun.castsShadow = true
        sun.shadowRadius = 2.5
        sun.shadowSampleCount = 4
        sun.shadowMapSize = CGSize(width: 1024, height: 1024)
        sun.automaticallyAdjustsShadowProjection = false
        sun.orthographicScale = 24.0
        sun.zNear = 1.0
        sun.zFar = 95.0
        sunLightNode.light = sun
        scene.rootNode.addChildNode(sunLightNode)

        let ambient = SCNLight()
        ambient.type = .ambient
        ambientLightNode.light = ambient
        scene.rootNode.addChildNode(ambientLightNode)

        let headSpot = SCNLight()
        headSpot.type = .spot
        headSpot.spotInnerAngle = 24
        headSpot.spotOuterAngle = 60
        headSpot.attenuationStartDistance = 4
        headSpot.attenuationEndDistance = 88
        headSpot.color = UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 1.0)
        headSpot.intensity = 600
        playerHeadlightNode.light = headSpot
        playerHeadlightNode.eulerAngles = SCNVector3(-0.07, 0, 0)
        scene.rootNode.addChildNode(playerHeadlightNode)

        buildHighwayPool()
        applyTimeOfDayIfNeeded(activeConfig.timeOfDay)
    }

    private func prewarmTrafficPool() {
        let counts: [TrafficVehicleType: Int] = [
            .sedan: 14,
            .coupe: 12,
            .suv: 12,
            .truck: 6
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

    private func prewarmSparkPool() {
        let sparkMat = SCNMaterial()
        sparkMat.lightingModel = .constant
        sparkMat.diffuse.contents = UIColor(red: 1.0, green: 0.80, blue: 0.34, alpha: 1.0)
        sparkMat.emission.contents = UIColor(red: 1.0, green: 0.65, blue: 0.18, alpha: 1.0)
        sparkMat.emission.intensity = 2.4

        let sparkGeom = SCNBox(width: 0.045, height: 0.045, length: 0.34, chamferRadius: 0.01)
        sparkGeom.materials = [sparkMat]

        sparkPool.reserveCapacity(28)
        for _ in 0..<28 {
            let node = SCNNode(geometry: sparkGeom)
            node.castsShadow = false
            node.isHidden = true
            scene.rootNode.addChildNode(node)
            sparkPool.append(SparkParticle(node: node))
        }
    }

    private func emitSparks(atX x: Float, y: Float, z: Float, count: Int, baseSpeedMPS: Float) {
        var spawned = 0
        for i in sparkPool.indices {
            if !sparkPool[i].active {
                sparkPool[i].active = true
                sparkPool[i].age = 0.0
                sparkPool[i].maxAge = Float.random(in: 0.28...0.52)
                sparkPool[i].vx = Float.random(in: -7.5...7.5)
                sparkPool[i].vy = Float.random(in: 2.2...7.8)
                sparkPool[i].vz = Float.random(in: 5.0...16.0) + max(0, baseSpeedMPS * 0.22)
                let node = sparkPool[i].node
                node.position = SCNVector3(x + Float.random(in: -0.25...0.25), y + Float.random(in: -0.1...0.25), z + Float.random(in: -0.3...0.3))
                node.opacity = 1.0
                node.isHidden = false
                spawned += 1
                if spawned >= count { break }
            }
        }
    }

    private func stepSparks(dt: Float) {
        for i in sparkPool.indices where sparkPool[i].active {
            sparkPool[i].age += dt
            if sparkPool[i].age >= sparkPool[i].maxAge {
                sparkPool[i].active = false
                sparkPool[i].node.isHidden = true
                continue
            }
            sparkPool[i].vy -= 18.0 * dt
            let node = sparkPool[i].node
            node.position.x += sparkPool[i].vx * dt
            node.position.y = max(0.05, node.position.y + sparkPool[i].vy * dt)
            node.position.z += sparkPool[i].vz * dt
            let lifeFrac = 1.0 - (sparkPool[i].age / sparkPool[i].maxAge)
            node.opacity = CGFloat(lifeFrac)
        }
    }

    // MARK: - Realistic Modern Expressway Builder (Zero Sci-Fi Neon!)

    private func buildHighwayPool() {
        for chunk in roadChunks { chunk.removeFromParentNode() }
        roadChunks.removeAll()
        signBoardMats.removeAll()

        // 1. Photorealistic Aggregate Asphalt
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
        asphaltMat.roughness.contents = 0.78
        asphaltMat.metalness.contents = 0.04

        // 2. Weathered Poured Concrete (Jersey Barriers & Overpass Bridges)
        let barrierMat = SCNMaterial()
        barrierMat.lightingModel = .physicallyBased
        barrierMat.diffuse.contents = concreteTexture
        barrierMat.diffuse.wrapS = .repeat
        barrierMat.diffuse.wrapT = .repeat
        barrierMat.diffuse.contentsTransform = SCNMatrix4MakeScale(1, 4.0, 1)
        barrierMat.roughness.contents = 0.90
        barrierMat.metalness.contents = 0.02

        let bridgeConcreteMat = SCNMaterial()
        bridgeConcreteMat.lightingModel = .physicallyBased
        bridgeConcreteMat.diffuse.contents = concreteTexture
        bridgeConcreteMat.diffuse.wrapS = .repeat
        bridgeConcreteMat.diffuse.wrapT = .repeat
        bridgeConcreteMat.diffuse.contentsTransform = SCNMatrix4MakeScale(3, 1.5, 1)
        bridgeConcreteMat.roughness.contents = 0.88
        bridgeConcreteMat.metalness.contents = 0.02

        // 3. Galvanized Highway Steel (Guardrails, Light Poles, Gantries)
        let steelMat = SCNMaterial()
        steelMat.lightingModel = .physicallyBased
        steelMat.diffuse.contents = UIColor(red: 0.50, green: 0.53, blue: 0.56, alpha: 1.0)
        steelMat.metalness.contents = 0.65
        steelMat.roughness.contents = 0.42

        let darkHousingMat = SCNMaterial()
        darkHousingMat.lightingModel = .physicallyBased
        darkHousingMat.diffuse.contents = UIColor(red: 0.24, green: 0.26, blue: 0.28, alpha: 1.0)
        darkHousingMat.metalness.contents = 0.45
        darkHousingMat.roughness.contents = 0.50

        // 4. Shared Time-of-Day Reactive Materials (Grass, Gravel Verge, Trees, Hills, Streetlights)
        grassMat.lightingModel = .physicallyBased
        grassMat.diffuse.contents = grassTexture
        grassMat.diffuse.wrapS = .repeat
        grassMat.diffuse.wrapT = .repeat
        grassMat.diffuse.contentsTransform = SCNMatrix4MakeScale(6, 4, 1)
        grassMat.roughness.contents = 0.96
        grassMat.metalness.contents = 0.0

        vergeMat.lightingModel = .physicallyBased
        vergeMat.diffuse.contents = UIColor(red: 0.42, green: 0.39, blue: 0.34, alpha: 1.0)
        vergeMat.roughness.contents = 0.95
        vergeMat.metalness.contents = 0.0

        hillMat.lightingModel = .physicallyBased
        hillMat.diffuse.contents = UIColor(red: 0.24, green: 0.32, blue: 0.25, alpha: 1.0)
        hillMat.roughness.contents = 0.96
        hillMat.metalness.contents = 0.0

        foliageMatA.lightingModel = .physicallyBased
        foliageMatA.diffuse.contents = UIColor(red: 0.16, green: 0.29, blue: 0.15, alpha: 1.0)
        foliageMatA.roughness.contents = 0.92

        foliageMatB.lightingModel = .physicallyBased
        foliageMatB.diffuse.contents = UIColor(red: 0.22, green: 0.35, blue: 0.18, alpha: 1.0)
        foliageMatB.roughness.contents = 0.90

        let trunkMat = SCNMaterial()
        trunkMat.lightingModel = .physicallyBased
        trunkMat.diffuse.contents = UIColor(red: 0.26, green: 0.19, blue: 0.13, alpha: 1.0)
        trunkMat.roughness.contents = 0.94

        lampGlowMat.lightingModel = .physicallyBased
        lampGlowMat.diffuse.contents = UIColor(red: 0.96, green: 0.94, blue: 0.88, alpha: 1.0)
        lampGlowMat.roughness.contents = 0.25

        lampPoolMat.lightingModel = .constant
        lampPoolMat.diffuse.contents = lampPoolTexture
        lampPoolMat.blendMode = .add
        lampPoolMat.writesToDepthBuffer = false
        lampPoolMat.transparency = 0.0 // Off in daylight, enabled softly in Dusk/Night!

        reflectorMat.lightingModel = .physicallyBased
        reflectorMat.diffuse.contents = UIColor(red: 0.92, green: 0.68, blue: 0.18, alpha: 1.0)
        reflectorMat.roughness.contents = 0.25

        // Authentic FHWA Interstate Green Sign Boards (with readable route shields, exits, arrows!)
        let signConfigs: [(route: String, title: String, sub: String)] = [
            ("I-95", "NORTHBOUND", "EXPRESS LANES"),
            ("101", "DOWNTOWN", "EXIT 42  •  2 MI"),
            ("I-80", "COASTAL HWY", "KEEP LEFT"),
            ("280", "AIRPORT", "EXIT 18  •  1 MI")
        ]
        for cfg in signConfigs {
            let mat = SCNMaterial()
            mat.lightingModel = .physicallyBased
            let img = Self.makeHighwaySignTexture(route: cfg.route, title: cfg.title, subtitle: cfg.sub)
            mat.diffuse.contents = img
            mat.emission.contents = img
            mat.emission.intensity = 0.0 // Adjusted per time of day
            mat.roughness.contents = 0.40
            mat.metalness.contents = 0.05
            signBoardMats.append(mat)
        }

        let roadWidth = CGFloat(HighwayLayout.roadAsphaltHalfWidth * 2.0)

        for idx in 0..<chunkCount {
            let chunk = SCNNode()

            // Main 4-lane asphalt deck
            let roadPlane = SCNPlane(width: roadWidth, height: CGFloat(chunkLength))
            roadPlane.materials = [asphaltMat]
            let roadNode = SCNNode(geometry: roadPlane)
            roadNode.eulerAngles.x = -Float.pi / 2
            chunk.addChildNode(roadNode)

            // Soft realistic overhead streetlight pool on asphalt (only visible at Dusk/Night!)
            let poolPlane = SCNPlane(width: roadWidth * 0.86, height: 18.0)
            poolPlane.materials = [lampPoolMat]
            let poolNode = SCNNode(geometry: poolPlane)
            poolNode.eulerAngles.x = -Float.pi / 2
            poolNode.position = SCNVector3(0, 0.015, 0)
            chunk.addChildNode(poolNode)

            // Flanking gravel shoulder verges + expansive sloped green highway embankments
            for side in [-1.0, 1.0] as [Float] {
                let verge = SCNPlane(width: 4.4, height: CGFloat(chunkLength))
                verge.materials = [vergeMat]
                let vergeNode = SCNNode(geometry: verge)
                vergeNode.eulerAngles.x = -Float.pi / 2
                vergeNode.position = SCNVector3(side * (HighwayLayout.roadAsphaltHalfWidth + 2.2), -0.02, 0)
                chunk.addChildNode(vergeNode)

                // Grassy terrain ground extending to horizon
                let ground = SCNPlane(width: 150.0, height: CGFloat(chunkLength))
                ground.materials = [grassMat]
                let groundNode = SCNNode(geometry: ground)
                groundNode.eulerAngles.x = -Float.pi / 2
                groundNode.position = SCNVector3(side * (HighwayLayout.roadAsphaltHalfWidth + 78.0), -0.06, 0)
                chunk.addChildNode(groundNode)

                // Gently sloped grassy berm right outside the gravel shoulder
                let berm = SCNBox(width: 14.0, height: 2.2, length: CGFloat(chunkLength), chamferRadius: 0.4)
                berm.materials = [grassMat]
                let bermNode = SCNNode(geometry: berm)
                bermNode.position = SCNVector3(side * (HighwayLayout.roadAsphaltHalfWidth + 10.5), 0.35, 0)
                bermNode.eulerAngles.z = side * 0.14
                chunk.addChildNode(bermNode)
            }

            // Realistic Sloped Concrete Jersey Barriers + Passive Reflector Tabs + Cobra-Head Streetlights
            for side in [-1.0, 1.0] as [Float] {
                let bx = side * HighwayLayout.barrierX

                // Tapered two-tier New Jersey concrete barrier silhouette (wide foot + slim wall)
                let baseTier = SCNBox(width: 0.68, height: 0.42, length: CGFloat(chunkLength), chamferRadius: 0.04)
                baseTier.materials = [barrierMat]
                let baseNode = SCNNode(geometry: baseTier)
                baseNode.position = SCNVector3(bx + side * 0.04, 0.21, 0)
                chunk.addChildNode(baseNode)

                let topTier = SCNBox(width: 0.36, height: 0.64, length: CGFloat(chunkLength), chamferRadius: 0.05)
                topTier.materials = [barrierMat]
                let topNode = SCNNode(geometry: topTier)
                topNode.position = SCNVector3(bx + side * 0.12, 0.72, 0)
                chunk.addChildNode(topNode)

                // Galvanized steel top rail behind concrete barrier
                let rail = SCNBox(width: 0.08, height: 0.20, length: CGFloat(chunkLength), chamferRadius: 0.01)
                rail.materials = [steelMat]
                let railNode = SCNNode(geometry: rail)
                railNode.position = SCNVector3(bx + side * 0.56, 0.68, 0)
                chunk.addChildNode(railNode)

                // Small realistic passive amber/white barrier reflectors every 14.6m (NOT neon bollards!)
                for r in 0..<3 {
                    let rz = -chunkLength * 0.5 + 7.3 + Float(r) * 14.6
                    let tab = SCNBox(width: 0.04, height: 0.09, length: 0.18, chamferRadius: 0.01)
                    tab.materials = [reflectorMat]
                    let tabNode = SCNNode(geometry: tab)
                    tabNode.position = SCNVector3(bx - side * 0.07, 0.86, rz)
                    chunk.addChildNode(tabNode)
                }

                // Realistic tapered galvanized highway cobra-head light pole
                let pole = SCNCylinder(radius: 0.095, height: 9.2)
                pole.radialSegmentCount = 6
                pole.materials = [steelMat]
                let poleNode = SCNNode(geometry: pole)
                poleNode.position = SCNVector3(bx + side * 0.85, 4.6, 0)
                chunk.addChildNode(poleNode)

                let arm = SCNBox(width: 2.8, height: 0.11, length: 0.11, chamferRadius: 0.02)
                arm.materials = [steelMat]
                let armNode = SCNNode(geometry: arm)
                armNode.position = SCNVector3(bx - side * 0.48, 9.1, 0)
                armNode.eulerAngles.z = side * -0.06
                chunk.addChildNode(armNode)

                let housing = SCNBox(width: 0.72, height: 0.12, length: 0.28, chamferRadius: 0.03)
                housing.materials = [darkHousingMat]
                let housingNode = SCNNode(geometry: housing)
                housingNode.position = SCNVector3(bx - side * 1.72, 9.20, 0)
                chunk.addChildNode(housingNode)

                let lens = SCNBox(width: 0.56, height: 0.04, length: 0.20, chamferRadius: 0.01)
                lens.materials = [lampGlowMat]
                let lensNode = SCNNode(geometry: lens)
                lensNode.position = SCNVector3(bx - side * 1.72, 9.13, 0)
                chunk.addChildNode(lensNode)
            }

            // Realistic Concrete Highway Overpass Bridge (every 6 chunks -> awesome speed sensation!)
            if overpassChunkIndices.contains(idx) {
                let bridgeSpan = CGFloat(HighwayLayout.barrierX * 2.0 + 18.0)
                let deck = SCNBox(width: bridgeSpan, height: 1.55, length: 11.5, chamferRadius: 0.06)
                deck.materials = [bridgeConcreteMat]
                let deckNode = SCNNode(geometry: deck)
                deckNode.position = SCNVector3(0, 7.6, 0)
                chunk.addChildNode(deckNode)

                // Bridge parapet walls on both edges of the overpass deck
                for edgeZ in [-5.4, 5.4] as [Float] {
                    let parapet = SCNBox(width: bridgeSpan, height: 1.05, length: 0.45, chamferRadius: 0.04)
                    parapet.materials = [barrierMat]
                    let pNode = SCNNode(geometry: parapet)
                    pNode.position = SCNVector3(0, 8.85, edgeZ)
                    chunk.addChildNode(pNode)
                }

                // Concrete abutment support columns flanking both outer shoulders
                for side in [-1.0, 1.0] as [Float] {
                    for colZ in [-3.4, 3.4] as [Float] {
                        let pier = SCNCylinder(radius: 0.62, height: 7.4)
                        pier.radialSegmentCount = 10
                        pier.materials = [bridgeConcreteMat]
                        let pierNode = SCNNode(geometry: pier)
                        pierNode.position = SCNVector3(side * (HighwayLayout.barrierX + 2.2), 3.7, colZ)
                        chunk.addChildNode(pierNode)
                    }
                }
            } else if idx % 4 == 1 {
                // Authentic Overhead Interstate Sign Gantry with Real Green Highway Sign Boards!
                let gantrySpan = CGFloat(HighwayLayout.barrierX * 2.0 + 2.4)
                let topChord = SCNBox(width: gantrySpan, height: 0.24, length: 0.24, chamferRadius: 0.03)
                topChord.materials = [steelMat]
                let topChordNode = SCNNode(geometry: topChord)
                topChordNode.position = SCNVector3(0, 8.45, -chunkLength * 0.22)
                chunk.addChildNode(topChordNode)

                let botChord = SCNBox(width: gantrySpan, height: 0.24, length: 0.24, chamferRadius: 0.03)
                botChord.materials = [steelMat]
                let botChordNode = SCNNode(geometry: botChord)
                botChordNode.position = SCNVector3(0, 7.35, -chunkLength * 0.22)
                chunk.addChildNode(botChordNode)

                for side in [-1.0, 1.0] as [Float] {
                    let leg = SCNCylinder(radius: 0.24, height: 8.7)
                    leg.radialSegmentCount = 8
                    leg.materials = [steelMat]
                    let legNode = SCNNode(geometry: leg)
                    legNode.position = SCNVector3(side * (HighwayLayout.barrierX + 1.15), 4.35, -chunkLength * 0.22)
                    chunk.addChildNode(legNode)
                }

                // Two readable green highway signs mounted to gantry
                let leftMat = signBoardMats[(idx / 4) % signBoardMats.count]
                let rightMat = signBoardMats[((idx / 4) + 1) % signBoardMats.count]
                for (sx, sMat) in [(-4.2, leftMat), (4.2, rightMat)] as [(Float, SCNMaterial)] {
                    let frame = SCNBox(width: 6.2, height: 2.3, length: 0.14, chamferRadius: 0.03)
                    frame.materials = [sMat, steelMat, steelMat, steelMat, steelMat, steelMat]
                    let boardNode = SCNNode(geometry: frame)
                    boardNode.position = SCNVector3(sx, 7.85, -chunkLength * 0.22 + 0.24)
                    chunk.addChildNode(boardNode)
                }
            }

            // Realistic Roadside Pine & Broadleaf Trees along Both Embankments
            let seed = idx * 31 + 7
            for side in [-1.0, 1.0] as [Float] {
                for t in 0..<5 {
                    let hSeed = seed + t * 13 + (side > 0 ? 5 : 0)
                    let treeZ = -chunkLength * 0.5 + 4.0 + Float(t) * 8.6 + Float((hSeed % 5) - 2) * 0.9
                    let treeX = side * (HighwayLayout.roadAsphaltHalfWidth + 5.6 + Float(hSeed % 16) * 1.15)
                    let scale = 0.85 + Float(hSeed % 7) * 0.14
                    let isPine = (hSeed % 3 != 0)
                    let canopyMat = (hSeed % 2 == 0) ? foliageMatA : foliageMatB

                    let trunkH = CGFloat(2.2 * scale)
                    let trunk = SCNCylinder(radius: CGFloat(0.24 * scale), height: trunkH)
                    trunk.radialSegmentCount = 6
                    trunk.materials = [trunkMat]
                    let trunkNode = SCNNode(geometry: trunk)
                    trunkNode.position = SCNVector3(treeX, Float(trunkH * 0.5), treeZ)
                    chunk.addChildNode(trunkNode)

                    if isPine {
                        // Layered conifer pine silhouette
                        let lowerCone = SCNCone(topRadius: CGFloat(0.45 * scale), bottomRadius: CGFloat(2.05 * scale), height: CGFloat(4.2 * scale))
                        lowerCone.radialSegmentCount = 7
                        lowerCone.materials = [canopyMat]
                        let lcNode = SCNNode(geometry: lowerCone)
                        lcNode.position = SCNVector3(treeX, Float(trunkH) + 1.6 * scale, treeZ)
                        chunk.addChildNode(lcNode)

                        let upperCone = SCNCone(topRadius: 0.05, bottomRadius: CGFloat(1.45 * scale), height: CGFloat(3.4 * scale))
                        upperCone.radialSegmentCount = 7
                        upperCone.materials = [canopyMat]
                        let ucNode = SCNNode(geometry: upperCone)
                        ucNode.position = SCNVector3(treeX, Float(trunkH) + 4.1 * scale, treeZ)
                        chunk.addChildNode(ucNode)
                    } else {
                        // Natural rounded deciduous oak/maple canopy
                        let crown = SCNSphere(radius: CGFloat(2.15 * scale))
                        crown.segmentCount = 10
                        crown.materials = [canopyMat]
                        let crownNode = SCNNode(geometry: crown)
                        crownNode.scale = SCNVector3(1.15, 0.88, 1.05)
                        crownNode.position = SCNVector3(treeX, Float(trunkH) + 1.85 * scale, treeZ)
                        chunk.addChildNode(crownNode)
                    }
                }

                // Distant Rolling Foothills & Mountain Ridges flanking the expressway horizon
                let hillH = Float(18 + ((seed + (side > 0 ? 11 : 0)) % 24))
                let hillR = Float(28 + ((seed * 3) % 18))
                let hillX = side * (48.0 + Float((seed * 7) % 24))
                let hill = SCNCone(topRadius: CGFloat(hillR * 0.28), bottomRadius: CGFloat(hillR), height: CGFloat(hillH))
                hill.radialSegmentCount = 8
                hill.materials = [hillMat]
                let hillNode = SCNNode(geometry: hill)
                hillNode.scale = SCNVector3(1.0, 1.0, 1.55)
                hillNode.position = SCNVector3(hillX, hillH * 0.42 - 1.5, Float((seed % 16) - 8))
                chunk.addChildNode(hillNode)
            }

            // Flatten each chunk to slash draw calls while keeping shared material references live!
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
        case .daylight:
            scene.lightingEnvironment.intensity = 1.35
            scene.fogStartDistance = 210
            scene.fogEndDistance = 590
            scene.fogColor = UIColor(red: 0.78, green: 0.86, blue: 0.94, alpha: 1.0)
            sunLightNode.light?.color = UIColor(red: 1.0, green: 0.97, blue: 0.91, alpha: 1.0)
            sunLightNode.light?.intensity = 2050
            sunLightNode.eulerAngles = SCNVector3(-0.76, 0.44, 0)
            ambientLightNode.light?.color = UIColor(red: 0.68, green: 0.78, blue: 0.92, alpha: 1.0)
            ambientLightNode.light?.intensity = 620
            playerHeadlightNode.light?.intensity = 220

            grassMat.multiply.contents = UIColor.white
            vergeMat.diffuse.contents = UIColor(red: 0.44, green: 0.41, blue: 0.36, alpha: 1.0)
            hillMat.diffuse.contents = UIColor(red: 0.25, green: 0.35, blue: 0.27, alpha: 1.0)
            foliageMatA.diffuse.contents = UIColor(red: 0.16, green: 0.30, blue: 0.15, alpha: 1.0)
            foliageMatB.diffuse.contents = UIColor(red: 0.23, green: 0.37, blue: 0.19, alpha: 1.0)
            lampGlowMat.emission.contents = UIColor.black
            lampGlowMat.emission.intensity = 0.0
            lampPoolMat.transparency = 0.0
            reflectorMat.emission.contents = UIColor.black
            reflectorMat.emission.intensity = 0.0
            for m in signBoardMats { m.emission.intensity = 0.0 }

        case .sunset:
            // Realistic warm California / Alpine Golden Hour (NO purple sci-fi tint!)
            scene.lightingEnvironment.intensity = 1.18
            scene.fogStartDistance = 175
            scene.fogEndDistance = 540
            scene.fogColor = UIColor(red: 0.86, green: 0.64, blue: 0.46, alpha: 1.0)
            sunLightNode.light?.color = UIColor(red: 1.0, green: 0.76, blue: 0.46, alpha: 1.0)
            sunLightNode.light?.intensity = 1650
            sunLightNode.eulerAngles = SCNVector3(-0.28, 0.45, 0)
            ambientLightNode.light?.color = UIColor(red: 0.56, green: 0.48, blue: 0.44, alpha: 1.0)
            ambientLightNode.light?.intensity = 460
            playerHeadlightNode.light?.intensity = 1250

            grassMat.multiply.contents = UIColor(red: 0.92, green: 0.80, blue: 0.66, alpha: 1.0)
            vergeMat.diffuse.contents = UIColor(red: 0.38, green: 0.33, blue: 0.27, alpha: 1.0)
            hillMat.diffuse.contents = UIColor(red: 0.28, green: 0.26, blue: 0.22, alpha: 1.0)
            foliageMatA.diffuse.contents = UIColor(red: 0.14, green: 0.23, blue: 0.12, alpha: 1.0)
            foliageMatB.diffuse.contents = UIColor(red: 0.20, green: 0.29, blue: 0.14, alpha: 1.0)
            lampGlowMat.emission.contents = UIColor(red: 1.0, green: 0.86, blue: 0.62, alpha: 1.0)
            lampGlowMat.emission.intensity = 1.1
            lampPoolMat.transparency = 0.35
            reflectorMat.emission.contents = UIColor(red: 0.95, green: 0.58, blue: 0.12, alpha: 1.0)
            reflectorMat.emission.intensity = 0.45
            for m in signBoardMats { m.emission.intensity = 0.10 }

        case .midnight:
            // Realistic dark motorway night with warm sodium/LED streetlights & crisp headlights
            scene.lightingEnvironment.intensity = 0.75
            scene.fogStartDistance = 135
            scene.fogEndDistance = 460
            scene.fogColor = UIColor(red: 0.06, green: 0.08, blue: 0.13, alpha: 1.0)
            sunLightNode.light?.color = UIColor(red: 0.68, green: 0.78, blue: 0.94, alpha: 1.0)
            sunLightNode.light?.intensity = 520
            sunLightNode.eulerAngles = SCNVector3(-0.65, -0.35, 0)
            ambientLightNode.light?.color = UIColor(red: 0.18, green: 0.22, blue: 0.32, alpha: 1.0)
            ambientLightNode.light?.intensity = 320
            playerHeadlightNode.light?.intensity = 2800

            grassMat.multiply.contents = UIColor(red: 0.22, green: 0.25, blue: 0.30, alpha: 1.0)
            vergeMat.diffuse.contents = UIColor(red: 0.12, green: 0.12, blue: 0.11, alpha: 1.0)
            hillMat.diffuse.contents = UIColor(red: 0.05, green: 0.07, blue: 0.09, alpha: 1.0)
            foliageMatA.diffuse.contents = UIColor(red: 0.05, green: 0.09, blue: 0.05, alpha: 1.0)
            foliageMatB.diffuse.contents = UIColor(red: 0.07, green: 0.11, blue: 0.06, alpha: 1.0)
            lampGlowMat.emission.contents = UIColor(red: 1.0, green: 0.88, blue: 0.68, alpha: 1.0)
            lampGlowMat.emission.intensity = 1.65
            lampPoolMat.transparency = 0.85
            reflectorMat.emission.contents = UIColor(red: 1.0, green: 0.62, blue: 0.14, alpha: 1.0)
            reflectorMat.emission.intensity = 0.85
            for m in signBoardMats { m.emission.intensity = 0.24 }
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
        let rimTint: UIColor?
        switch config.car.id {
        case "raptor":  rimTint = UIColor(red: 0.44, green: 0.38, blue: 0.30, alpha: 1.0)
        case "megacar": rimTint = UIColor(red: 0.62, green: 0.66, blue: 0.74, alpha: 1.0)
        default:        rimTint = nil
        }
        let rig = ModelLoader.shared.instantiateVehicle(modelName: config.car.modelName, isPlayer: true, rimTint: rimTint)
        rig.applyPaint(config.paint)
        rig.setCockpitMode(config.cameraPreset == .cockpit)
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

        // Clear any lingering sparks
        for i in sparkPool.indices {
            sparkPool[i].active = false
            sparkPool[i].node.isHidden = true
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
        gameOverDelayTimer = 0
        seatGOffsetZ = 0
        overpassEchoBlend = 0
        playerFrontWheelSpinRad = 0
        playerRearWheelSpinRad = 0

        snapCameraToPreset(config.cameraPreset)

        inputLock.lock()
        buttonSteerValue = 0
        dragSteerValue = 0
        gasPressed = false
        brakePressed = false
        queuedShiftUp = false
        queuedShiftDown = false
        tiltCalibrated = false
        inputLock.unlock()

        sessionActiveLock.withLock { $0 = true }
        isPausedFlag = false
        isGameOverPending = false
        isGameOverShown = false

        updateAudio(muted: false, onRumble: false, onLimiter: false, volumeScale: 1.0)
    }

    private func snapCameraToPreset(_ preset: CameraPreset) {
        let car = physics.car
        playerRig?.setCockpitMode(preset == .cockpit)
        if preset == .cockpit {
            playerRig?.rootNode.opacity = 1.0
        }
        switch preset {
        case .cockpit:
            let eye = playerRig?.cockpitRig?.eyeLocalPosition ?? SCNVector3(-0.28, car.visualHeight * 0.84, 0.08)
            camX = physics.posX + eye.x
            camY = eye.y
            camZ = eye.z
            camFov = 84.0
            cameraObj.zNear = 0.08
        case .hood:
            camX = physics.posX
            camY = car.visualHeight * 0.78
            camZ = -(car.hitboxHalfLength - 0.84)
            camFov = 84.0
            cameraObj.zNear = 0.25
        case .chaseClose:
            camX = physics.posX
            camY = car.cameraHeightOffset
            camZ = car.cameraDistanceOffset
            camFov = 78.0
            cameraObj.zNear = 0.35
        case .chaseFar:
            camX = physics.posX
            camY = car.cameraHeightOffset + 0.95
            camZ = car.cameraDistanceOffset + 2.35
            camFov = 74.0
            cameraObj.zNear = 0.35
        }
        cameraObj.fieldOfView = camFov
        cameraNode.position = SCNVector3(camX, camY, camZ)
        cameraNode.simdOrientation = simd_quatf(angle: 0, axis: SIMD3<Float>(0, 1, 0))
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
            let camChanged = (self.activeConfig.cameraPreset != cam)
            self.activeConfig.controlScheme = scheme
            self.activeConfig.cameraPreset = cam
            self.activeConfig.timeOfDay = tod
            self.activeConfig.autoGas = autoGas
            self.activeConfig.manualShifting = manual
            self.activeConfig.soundVolume = vol
            self.activeConfig.hapticsEnabled = hapticsOn
            self.activeConfig.steeringSensitivity = sens
            self.applyTimeOfDayIfNeeded(tod)
            if camChanged {
                self.snapCameraToPreset(cam)
            }
            self.lastFrameTime = 0
            self.isPausedFlag = false
            self.updateAudio(muted: false, onRumble: false, onLimiter: false, volumeScale: 1.0)
        }
    }

    func updateCameraPreset(_ preset: CameraPreset) {
        enqueueOnRenderThread { [weak self] in
            guard let self = self else { return }
            self.activeConfig.cameraPreset = preset
            self.snapCameraToPreset(preset)
        }
    }

    func stopSession() {
        sessionActiveLock.withLock { $0 = false }
        cmdLock.lock()
        pendingCommands.removeAll()
        cmdLock.unlock()

        motionManager.stopDeviceMotionUpdates()
        audio.stop()

        let view = scnView
        scnView = nil
        let cleanupUI = {
            UIApplication.shared.isIdleTimerDisabled = false
            view?.isPlaying = false
            view?.rendersContinuously = false
            view?.delegate = nil
        }
        if Thread.isMainThread {
            cleanupUI()
        } else {
            DispatchQueue.main.async(execute: cleanupUI)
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
        // 1. Drain queued lifecycle commands cleanly on render thread
        cmdLock.lock()
        let cmds = pendingCommands
        pendingCommands.removeAll(keepingCapacity: true)
        cmdLock.unlock()
        for cmd in cmds { cmd() }

        guard sessionActiveLock.withLock({ $0 }) else { return }

        if lastFrameTime == 0 {
            lastFrameTime = time
            return
        }
        let rawDt = Float(min(max(time - lastFrameTime, 0.001), 0.05))
        lastFrameTime = time

        if isPausedFlag || isGameOverShown { return }

        // Smooth dramatic slow-mo crash reveal (1.25s) ONLY on final life Game Over!
        let dt: Float
        if isGameOverPending {
            slowMoFactor = max(0.18, slowMoFactor - rawDt * 1.10)
            dt = rawDt * slowMoFactor
            gameOverDelayTimer -= rawDt
            if gameOverDelayTimer <= 0 && !isGameOverShown {
                presentGameOverOverlay()
                return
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
                playerRig?.cockpitRig?.triggerShiftPaddle(isUpshift: true)
                audio.triggerUpshift(intensity: physEvents.shiftIntensity)
                haptics.playUpshift(intensity: physEvents.shiftIntensity)
            }
            if physEvents.downshiftOccurred {
                playerRig?.cockpitRig?.triggerShiftPaddle(isUpshift: false)
                audio.triggerDownshift(intensity: physEvents.shiftIntensity)
                haptics.playDownshift()
            }
            if physEvents.overrunPop {
                audio.triggerOverrunCrackles(withBOV: physics.car.engineProfile == .hyperJetV12)
            }
            if physEvents.onRumbleStrip {
                haptics.playRumblePulse(now: time)
            }
            if physEvents.barrierScrape {
                crashShakeIntensity = max(crashShakeIntensity, 0.35)
                let side: Float = physics.posX >= 0 ? 1.0 : -1.0
                emitSparks(atX: side * (HighwayLayout.barrierInnerFaceX - 0.12), y: 0.55, z: -0.6, count: 6, baseSpeedMPS: physics.speedMPS)
                haptics.playCleanCut(isCloseCall: true)
            }
        }

        // 4. Advance highway chunks & detect overpass passage for subtle acoustic exhaust echo!
        let dz = physics.speedMPS * dt
        var isUnderOverpass = false
        for (idx, chunk) in roadChunks.enumerated() {
            chunk.position.z += dz
            if overpassChunkIndices.contains(idx) && abs(chunk.position.z) < 8.5 {
                isUnderOverpass = true
            }
        }
        overpassEchoBlend += ((isUnderOverpass ? 1.0 : 0.0) - overpassEchoBlend) * (1.0 - exp(-14.0 * dt))

        var minZ = roadChunks.map(\.position.z).min() ?? 0.0
        let recycleThreshold = chunkLength * 1.5
        for chunk in roadChunks where chunk.position.z > recycleThreshold {
            minZ -= chunkLength
            chunk.position.z = minZ
        }

        // 5. Step formation-locked traffic director (with real collision & spin-out physics!)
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
        for sp in trafficResult.secondarySparkPoints {
            emitSparks(atX: sp.x, y: sp.y, z: sp.z, count: 10, baseSpeedMPS: physics.speedMPS * 0.5)
        }

        // Anticipatory Doppler whooshes + subtle aerodynamic wake buffeting at high speeds!
        if !isGameOverPending {
            for w in trafficResult.dopplerWhooshes {
                audio.triggerDopplerPass(pan: w.pan, relativeSpeedMPS: w.relSpeed, combo: comboCount, isScoringPass: false)
                if w.relSpeed > 32.0 {
                    let wakeStrength = min(1.0, (w.relSpeed - 32.0) / 48.0)
                    physics.applyAerodynamicBuffet(side: (w.pan < 0 ? 1.0 : -1.0), intensity: wakeStrength)
                }
            }
        }

        // Handle real physical collision! (Zero awkward stop/respawn freeze!)
        if let impact = trafficResult.collisionImpact, !isGameOverPending {
            handleCollision(impact: impact)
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
                    newCallout = CalloutEvent(title: "CLOSE CALL", points: pts, accentHex: 0xFF9F1C, createdAt: time)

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
                    newCallout = CalloutEvent(title: "SPLIT PASS", points: pts, accentHex: 0xFF3366, createdAt: time)
                }
            }
        }

        // 6. Balanced Distance Scoring & Sprint-Friendly Combo Decay
        if !isGameOverPending {
            let speedKmh = physics.speedKmh
            topSpeedKmh = max(topSpeedKmh, speedKmh)
            if speedKmh > 60 && !physics.isOnShoulder {
                let speedBonus = Double(pow(speedKmh / 100.0, 1.35))
                let distPoints = Double(physics.speedMPS * dt) * 0.42 * speedBonus * activeConfig.trafficMode.scoreMultiplier
                scoreAccumulator += distPoints
            }
            if comboTimer > 0 && trafficResult.hasCarAheadSoon {
                comboTimer = max(0, comboTimer - dt)
                if comboTimer == 0 {
                    comboCount = 0
                }
            }
        }

        // 7. Update Player 3D Rig + Live Driver Cockpit Interior
        let isCockpit = (activeConfig.cameraPreset == .cockpit)
        if let rig = playerRig {
            rig.setCockpitMode(isCockpit)
            rig.rootNode.position = SCNVector3(physics.posX, 0, 0)
            // In cockpit POV keep car chassis yaw gentle so interior stays natural and aligned with level camera
            rig.rootNode.eulerAngles.y = isCockpit ? physics.visualYawRad * 0.35 : physics.visualYawRad
            rig.bodyTiltNode.eulerAngles.z = isCockpit ? physics.bodyRollRad * 0.45 : physics.bodyRollRad
            rig.bodyTiltNode.eulerAngles.x = isCockpit ? physics.bodyPitchRad * 0.55 : physics.bodyPitchRad
            let frontR = max(rig.frontWheelRadius ?? physics.car.wheelRadius, 0.25)
            let rearR = max(rig.rearWheelRadius ?? physics.car.wheelRadius, 0.25)
            playerFrontWheelSpinRad += (physics.speedMPS / frontR) * dt
            playerRearWheelSpinRad += (physics.speedMPS / rearR) * dt
            if playerFrontWheelSpinRad > Float.pi * 200 { playerFrontWheelSpinRad -= Float.pi * 200 }
            if playerRearWheelSpinRad > Float.pi * 200 { playerRearWheelSpinRad -= Float.pi * 200 }
            rig.updateWheels(
                frontSpinRad: playerFrontWheelSpinRad,
                rearSpinRad: playerRearWheelSpinRad,
                frontSteerRad: physics.frontWheelSteerRad
            )
            rig.setBrakeLights(active: physics.isBraking)
            rig.setExhaustFlames(intensity: physics.exhaustFlameIntensity)

            if isCockpit {
                rig.cockpitRig?.update(
                    dt: dt,
                    steerInputNormalized: physics.steeringWheelNormalized,
                    rpmNormalized: physics.rpmNormalized,
                    isRedline: physics.rpm >= physics.car.redlineRPM * 0.91,
                    time: time
                )
                rig.rootNode.opacity = 1.0
            } else {
                rig.cockpitRig?.stepPaddleDecay(dt: dt)
                if physics.isInvulnerable && !isGameOverPending {
                    let blink = sin(time * 24.0) > -0.25
                    rig.rootNode.opacity = blink ? 1.0 : 0.45
                } else {
                    rig.rootNode.opacity = 1.0
                }
            }
        }

        playerHeadlightNode.position = SCNVector3(physics.posX, 0.85, -1.6)
        sunLightNode.position = SCNVector3(physics.posX + 10, 22, 6)

        // 8. Update Active Traffic 3D Rigs (with real spin-out, roll, pitch, hop & hazard flashers!)
        for state in traffic.cars {
            guard let tRig = trafficRigs[state.id] else { continue }
            tRig.rootNode.position = SCNVector3(state.posX, state.hitBounceY, state.posZ)
            tRig.rootNode.eulerAngles.y = state.visualYawRad
            tRig.bodyTiltNode.eulerAngles.z = state.hitRollRad
            tRig.bodyTiltNode.eulerAngles.x = state.hitPitchRad
            if state.posZ > -260.0 || state.isWrecked {
                tRig.updateWheels(spinRad: state.wheelSpinRad, frontSteerRad: 0)
                tRig.setBlinker(direction: state.blinkerDirection, phase: state.blinkerPhase)
                tRig.setBrakeLights(active: state.isBraking)
            }
        }

        stepSparks(dt: dt)

        // 9. Update Bulletproof Level-Horizon Camera & Real-Time Audio Engine
        updateCamera(dt: dt, time: time)

        let audioFade: Float = isGameOverPending ? max(0.0, gameOverDelayTimer / 1.25) : 1.0
        updateAudio(
            muted: isGameOverShown,
            onRumble: physEvents.onRumbleStrip,
            onLimiter: physEvents.isOnRevLimiter,
            volumeScale: audioFade
        )

        crashShakeIntensity *= exp(-rawDt * 6.5)
        damageFlash = max(0, damageFlash - rawDt * 2.4)

        hudSyncAccumulator += TimeInterval(rawDt)
        if hudSyncAccumulator >= (1.0 / 60.0) || newCallout != nil {
            hudSyncAccumulator = 0
            syncHUD(callout: newCallout, now: time)
        }
    }

    private func handleCollision(impact: CollisionImpactInfo) {
        livesRemaining = max(0, livesRemaining - 1)
        comboCount = 0
        comboTimer = 0
        let impactStrength = min(1.0, 0.55 + impact.overlapRatio * 0.45)
        crashShakeIntensity = max(crashShakeIntensity, 0.72 + impact.overlapRatio * 0.38)
        damageFlash = 0.72

        // Burst bright metallic sparks right at the exact 3D impact corner!
        emitSparks(
            atX: impact.contactX,
            y: 0.68,
            z: impact.contactZ,
            count: 16,
            baseSpeedMPS: impact.relativeSpeedMPS
        )

        physics.applyCollision(impact: impact)
        audio.triggerCrash(intensity: impactStrength)
        haptics.playCollision()

        if livesRemaining <= 0 {
            isGameOverPending = true
            gameOverDelayTimer = 1.25
        }
    }

    private func presentGameOverOverlay() {
        isGameOverShown = true
        updateAudio(muted: true, onRumble: false, onLimiter: false, volumeScale: 0.0)
        let finalScore = Int(scoreAccumulator)
        let mode = activeConfig.trafficMode
        let isNewBest = RunHUDState.saveBestScore(finalScore, for: mode)
        let best = RunHUDState.bestScore(for: mode)
        let topSpd = Int(topSpeedKmh.rounded())
        let distKm = physics.distanceMeters / 1000.0
        let cuts = cleanCutsCount
        let threads = threadNeedlesCount
        let bCombo = bestCombo

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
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
            self.hud.damageFlashAlpha = 0.0
            self.hud.speedLineIntensity = 0.0
            self.hud.isGameOver = true
        }
    }

    // MARK: - Bulletproof Quaternion Level-Horizon Camera (ZERO Roll, ZERO 90-Deg Twists!)

    private func updateCamera(dt: Float, time: TimeInterval) {
        let car = physics.car
        let speedKmh = physics.speedKmh
        let speedFrac = min(max(speedKmh / max(car.topSpeedKmh, 1.0), 0.0), 1.1)

        let targetX: Float
        let targetY: Float
        let targetZ: Float
        let lookTargetX: Float
        let lookAheadY: Float
        let lookAheadZ: Float
        let baseHorizontalFov: Float
        let followSpeed: Float

        switch activeConfig.cameraPreset {
        case .cockpit:
            // Seated directly behind the 3D steering wheel with crisp longitudinal G-force seat response!
            let eye = playerRig?.cockpitRig?.eyeLocalPosition ?? SCNVector3(-0.28, car.visualHeight * 0.84, 0.08)
            let desiredSeatG = min(max(physics.longitudinalAccel / 18.0, -0.55), 0.85) * 0.048
            seatGOffsetZ += (desiredSeatG - seatGOffsetZ) * (1.0 - exp(-10.0 * dt))

            targetX = physics.posX + eye.x
            targetY = eye.y
            targetZ = eye.z + seatGOffsetZ
            // Look straight down the highway from driver eye — rock-steady horizon, zero sideways swing!
            lookTargetX = targetX
            lookAheadY = eye.y - 0.55
            lookAheadZ = -42.0
            baseHorizontalFov = 84.0 + speedFrac * 11.5 + (physics.isSurgeActive ? 2.4 : 0.0)
            followSpeed = 65.0
            cameraObj.zNear = 0.08

        case .hood:
            targetX = physics.posX
            targetY = car.visualHeight * 0.78
            targetZ = -(car.hitboxHalfLength - 0.84)
            lookTargetX = targetX
            lookAheadY = car.visualHeight * 0.66
            lookAheadZ = -40.0
            baseHorizontalFov = 84.0 + speedFrac * 12.5
            followSpeed = 55.0
            cameraObj.zNear = 0.25

        case .chaseClose:
            let accelPull = min(max(physics.longitudinalAccel / 14.0, -0.35), 1.0) * 0.52
            let surgePull: Float = physics.isSurgeActive ? 0.30 : 0.0
            targetX = physics.posX * 0.96
            targetY = car.cameraHeightOffset - speedFrac * 0.12
            targetZ = car.cameraDistanceOffset + accelPull + surgePull
            lookTargetX = physics.posX
            lookAheadY = car.visualHeight * 0.62
            lookAheadZ = -26.0
            baseHorizontalFov = 78.0 + speedFrac * 12.5 + (physics.isSurgeActive ? 2.6 : 0.0)
            followSpeed = 16.0
            cameraObj.zNear = 0.35

        case .chaseFar:
            let accelPull = min(max(physics.longitudinalAccel / 14.0, -0.3), 1.0) * 0.42
            targetX = physics.posX * 0.92
            targetY = car.cameraHeightOffset + 0.95
            targetZ = car.cameraDistanceOffset + 2.35 + accelPull
            lookTargetX = physics.posX
            lookAheadY = car.visualHeight * 0.54
            lookAheadZ = -32.0
            baseHorizontalFov = 74.0 + speedFrac * 11.0
            followSpeed = 15.0
            cameraObj.zNear = 0.35
        }

        if activeConfig.cameraPreset == .cockpit {
            // Firmly seated behind the 3D steering wheel: zero lateral drift relative to cockpit interior!
            camX = targetX
            camY = targetY
            camZ = targetZ
        } else {
            let aPos = 1.0 - exp(-followSpeed * dt)
            camX += (targetX - camX) * aPos
            camY += (targetY - camY) * (1.0 - exp(-16.0 * dt))
            camZ += (targetZ - camZ) * (1.0 - exp(-14.0 * dt))
        }

        let desiredFov = CGFloat(baseHorizontalFov + physics.shiftFovPulseDeg)
        camFov += (desiredFov - camFov) * CGFloat(1.0 - exp(-14.0 * dt))
        cameraObj.fieldOfView = camFov

        // Subtle realistic road tremor + impact shake (strictly bounded, NEVER rotates camera sideways!)
        let isCockpit = (activeConfig.cameraPreset == .cockpit)
        let highSpeedShake = min(1.35, max(0.0, (speedKmh - 210.0) / 220.0)) * (isCockpit ? 0.0075 : 0.016)
        let totalShake = highSpeedShake + crashShakeIntensity * (isCockpit ? 0.085 : 0.24)
        let nx = valueNoise1D(Float(time * 24.0)) * totalShake
        let ny = valueNoise1D(Float(time * 29.0 + 37.3)) * totalShake * 0.72
        let roadPitch = sin(Float(time * 5.2)) * (isCockpit ? 0.0014 : 0.0020) * speedFrac

        cameraNode.position = SCNVector3(camX + nx, camY + ny, camZ)

        // Direct closed-form quaternion orientation: strictly Yaw(Y) * Pitch(X) with ZERO Roll(Z)!
        // Mathematically impossible to accumulate roll or flip 90 degrees!
        let dx = lookTargetX - camX
        let dy = lookAheadY - camY
        let dz = lookAheadZ - camZ // Always strictly negative (-24..-44)
        let horizDist = max(sqrt(dx * dx + dz * dz), 1.0)
        let yaw = -atan2(dx, -dz)
        let pitch = atan2(dy, horizDist) + physics.shiftCameraNodRad + roadPitch

        let qYaw = simd_quatf(angle: yaw, axis: SIMD3<Float>(0, 1, 0))
        let qPitch = simd_quatf(angle: pitch, axis: SIMD3<Float>(1, 0, 0))
        cameraNode.simdOrientation = qYaw * qPitch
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
            isCockpit: activeConfig.cameraPreset == .cockpit,
            overpassResonance: overpassEchoBlend,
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
        let speedLines = Double(min(max((physics.speedKmh - 235.0) / 260.0, 0.0), 1.0))
        let cCount = comboCount
        let cMult = currentComboMultiplier()
        let cTimerFrac = Double(comboTimer / comboDuration)
        let cuts = cleanCutsCount

        let freezeFinalStats = isGameOverShown

        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.sessionActiveLock.withLock({ $0 }) else { return }
            if self.hud.speedKmh != speedInt { self.hud.speedKmh = speedInt }
            if abs(self.hud.rpmNormalized - rpmNorm) > 0.008 { self.hud.rpmNormalized = rpmNorm }
            if self.hud.rpmValue != rpmVal { self.hud.rpmValue = rpmVal }
            if self.hud.gear != gear { self.hud.gear = gear }
            if self.hud.isShifting != shifting { self.hud.isShifting = shifting }
            if self.hud.isRedline != redline { self.hud.isRedline = redline }
            if self.hud.isBraking != braking { self.hud.isBraking = braking }
            if self.hud.isBoostSurge != surge { self.hud.isBoostSurge = surge }
            if !freezeFinalStats {
                if abs(self.hud.damageFlashAlpha - dmgAlpha) > 0.015 { self.hud.damageFlashAlpha = dmgAlpha }
                if abs(self.hud.speedLineIntensity - speedLines) > 0.015 { self.hud.speedLineIntensity = speedLines }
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
            } else if let existing = self.hud.activeCallout, now - existing.createdAt > 1.15 {
                self.hud.activeCallout = nil
            }
        }
    }

    private func currentComboMultiplier() -> Double {
        return min(5.0, 1.0 + Double(comboCount) * 0.25)
    }

    // MARK: - Pooled Traffic Rig Checkout/Return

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
        rig.bodyTiltNode.eulerAngles = SCNVector3Zero
        rig.rootNode.isHidden = false
        trafficRigs[state.id] = rig
    }

    private func returnTrafficRigToPool(_ rig: LoadedVehicleRig) {
        rig.rootNode.isHidden = true
        rig.rootNode.eulerAngles = SCNVector3Zero
        rig.bodyTiltNode.eulerAngles = SCNVector3Zero
        rig.setBlinker(direction: 0, phase: 0)
        rig.setBrakeLights(active: false)
        if let type = TrafficVehicleType(rawValue: rig.modelName) {
            trafficPool[type, default: []].append(rig)
        } else {
            rig.rootNode.removeFromParentNode()
        }
    }

    // MARK: - Realistic Procedural Textures (Asphalt, Concrete, Grass, Highway Signs, Natural Sky)

    private static func makeAsphaltTexture() -> UIImage {
        let w = 1024
        let h = 1024
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h))
        return renderer.image { ctx in
            let cg = ctx.cgContext

            // Natural weathered dark charcoal tarmac base
            cg.setFillColor(UIColor(red: 0.165, green: 0.170, blue: 0.178, alpha: 1.0).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: h))

            // Fine mineral aggregate stone grain (organic multi-scale asphalt texture)
            var rng: UInt32 = 0x1234_5678
            func randF() -> CGFloat {
                rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                return CGFloat(rng & 0xFFFF) / 65535.0
            }
            for _ in 0..<4500 {
                let x = randF() * CGFloat(w)
                let y = randF() * CGFloat(h)
                let shade = 0.12 + randF() * 0.12
                cg.setFillColor(UIColor(red: shade, green: shade * 1.01, blue: shade * 1.02, alpha: 0.34).cgColor)
                cg.fill(CGRect(x: x, y: y, width: 1.5 + randF() * 3.0, height: 3.0 + randF() * 9.0))
            }

            let totalW = HighwayLayout.roadAsphaltHalfWidth * 2.0
            func xPx(_ meters: Float) -> CGFloat {
                CGFloat((meters + HighwayLayout.roadAsphaltHalfWidth) / totalW) * CGFloat(w)
            }

            // Realistic darkened tire-wear paths + faint center oil-drip darkening per lane
            for laneCenter in HighwayLayout.laneCenters {
                let cx = xPx(laneCenter)
                cg.setFillColor(UIColor(white: 0.10, alpha: 0.14).cgColor)
                cg.fill(CGRect(x: cx - 34, y: 0, width: 68, height: CGFloat(h)))
                for offset in [-0.74, 0.74] as [Float] {
                    let tx = xPx(laneCenter + offset)
                    cg.setFillColor(UIColor(white: 0.09, alpha: 0.24).cgColor)
                    cg.fill(CGRect(x: tx - 14, y: 0, width: 28, height: CGFloat(h)))
                }
            }

            // Subtle paving-lane longitudinal tar joints
            cg.setFillColor(UIColor(white: 0.08, alpha: 0.34).cgColor)
            for divX in [-3.75, 0.0, 3.75] as [Float] {
                cg.fill(CGRect(x: xPx(divX) - 1.5, y: 0, width: 3, height: CGFloat(h)))
            }

            // Transverse expansion seam lines
            cg.setFillColor(UIColor(white: 0.09, alpha: 0.30).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: w, height: 3))
            cg.fill(CGRect(x: 0, y: h / 2, width: w, height: 3))

            // Solid highway-yellow left shoulder line & solid white right shoulder line
            cg.setFillColor(UIColor(red: 0.90, green: 0.68, blue: 0.14, alpha: 0.90).cgColor)
            cg.fill(CGRect(x: xPx(-7.50) - 5, y: 0, width: 10, height: CGFloat(h)))

            cg.setFillColor(UIColor(red: 0.90, green: 0.91, blue: 0.92, alpha: 0.90).cgColor)
            cg.fill(CGRect(x: xPx(7.50) - 5, y: 0, width: 10, height: CGFloat(h)))

            // Milled shoulder rumble strip indentations
            for yStep in stride(from: 0, to: h, by: 28) {
                cg.setFillColor(UIColor(white: 0.08, alpha: 0.52).cgColor)
                cg.fill(CGRect(x: xPx(-7.92) - 10, y: CGFloat(yStep), width: 20, height: 12))
                cg.fill(CGRect(x: xPx(7.92) - 10, y: CGFloat(yStep), width: 20, height: 12))
            }

            // Standard FHWA 3m-dash / 9m-gap white highway lane dividers
            cg.setFillColor(UIColor(red: 0.91, green: 0.92, blue: 0.93, alpha: 0.90).cgColor)
            for dividerX in [-3.75, 0.0, 3.75] as [Float] {
                let px = xPx(dividerX) - 4.0
                for dash in 0..<2 {
                    let y0 = CGFloat(dash) * CGFloat(h) * 0.5 + 110
                    cg.fill(CGRect(x: px, y: y0, width: 8, height: 165))
                }
            }
        }
    }

    private static func makeConcreteTexture() -> UIImage {
        let size = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor(red: 0.58, green: 0.57, blue: 0.54, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            var rng: UInt32 = 0x51A7_BEEF
            func randF() -> CGFloat {
                rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                return CGFloat(rng & 0xFFFF) / 65535.0
            }
            for _ in 0..<900 {
                let v = 0.46 + randF() * 0.18
                cg.setFillColor(UIColor(red: v, green: v * 0.99, blue: v * 0.95, alpha: 0.35).cgColor)
                cg.fill(CGRect(x: randF() * 256, y: randF() * 256, width: 2 + randF() * 6, height: 2 + randF() * 6))
            }
            // Subtle concrete form panel joint lines
            cg.setFillColor(UIColor(white: 0.34, alpha: 0.45).cgColor)
            cg.fill(CGRect(x: 0, y: 0, width: 256, height: 3))
            cg.fill(CGRect(x: 0, y: 128, width: 256, height: 2))
        }
    }

    private static func makeGrassTexture() -> UIImage {
        let size = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor(red: 0.23, green: 0.34, blue: 0.17, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            var rng: UInt32 = 0x7712_9834
            func randF() -> CGFloat {
                rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                return CGFloat(rng & 0xFFFF) / 65535.0
            }
            for _ in 0..<1200 {
                let g = 0.24 + randF() * 0.18
                let r = g * (0.64 + randF() * 0.22)
                let b = g * 0.46
                cg.setFillColor(UIColor(red: r, green: g, blue: b, alpha: 0.45).cgColor)
                cg.fill(CGRect(x: randF() * 256, y: randF() * 256, width: 3 + randF() * 8, height: 3 + randF() * 10))
            }
        }
    }

    private static func makeHighwaySignTexture(route: String, title: String, subtitle: String) -> UIImage {
        let size = CGSize(width: 512, height: 192)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            // Authentic FHWA Interstate Green
            cg.setFillColor(UIColor(red: 0.02, green: 0.36, blue: 0.21, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            // Reflective crisp white border
            let borderRect = CGRect(x: 10, y: 10, width: size.width - 20, height: size.height - 20)
            let borderPath = UIBezierPath(roundedRect: borderRect, cornerRadius: 12)
            cg.setStrokeColor(UIColor(white: 0.94, alpha: 1.0).cgColor)
            cg.setLineWidth(6)
            cg.addPath(borderPath.cgPath)
            cg.strokePath()

            // Route badge pill on left
            let shieldRect = CGRect(x: 28, y: 34, width: 104, height: 74)
            let shieldPath = UIBezierPath(roundedRect: shieldRect, cornerRadius: 12)
            cg.setFillColor(UIColor(red: 0.08, green: 0.24, blue: 0.56, alpha: 1.0).cgColor)
            cg.addPath(shieldPath.cgPath)
            cg.fillPath()
            cg.setStrokeColor(UIColor.white.cgColor)
            cg.setLineWidth(3)
            cg.addPath(shieldPath.cgPath)
            cg.strokePath()

            let routeAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 30, weight: .black),
                .foregroundColor: UIColor.white
            ]
            let rStr = NSAttributedString(string: route, attributes: routeAttrs)
            let rSize = rStr.size()
            rStr.draw(at: CGPoint(
                x: shieldRect.midX - rSize.width * 0.5,
                y: shieldRect.midY - rSize.height * 0.5
            ))

            // Primary destination text
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 38, weight: .heavy),
                .foregroundColor: UIColor(white: 0.96, alpha: 1.0)
            ]
            NSAttributedString(string: title, attributes: titleAttrs)
                .draw(at: CGPoint(x: 150, y: 36))

            // Subtitle / distance line
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .bold),
                .foregroundColor: UIColor(red: 0.96, green: 0.94, blue: 0.84, alpha: 1.0)
            ]
            NSAttributedString(string: subtitle, attributes: subAttrs)
                .draw(at: CGPoint(x: 150, y: 92))

            // Downward lane arrows along bottom
            cg.setFillColor(UIColor(white: 0.94, alpha: 1.0).cgColor)
            for ax in [145.0, 256.0, 367.0] as [CGFloat] {
                cg.move(to: CGPoint(x: ax, y: 168))
                cg.addLine(to: CGPoint(x: ax - 18, y: 146))
                cg.addLine(to: CGPoint(x: ax - 7, y: 146))
                cg.addLine(to: CGPoint(x: ax - 7, y: 132))
                cg.addLine(to: CGPoint(x: ax + 7, y: 132))
                cg.addLine(to: CGPoint(x: ax + 7, y: 146))
                cg.addLine(to: CGPoint(x: ax + 18, y: 146))
                cg.closePath()
                cg.fillPath()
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
                UIColor(red: 1.0, green: 0.86, blue: 0.64, alpha: 0.14).cgColor,
                UIColor(red: 1.0, green: 0.80, blue: 0.56, alpha: 0.04).cgColor,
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
            case .daylight:
                // Natural crisp daytime Rayleigh sky -> soft atmospheric horizon haze -> earth bounce
                colors = [
                    UIColor(red: 0.16, green: 0.44, blue: 0.82, alpha: 1.0).cgColor,
                    UIColor(red: 0.42, green: 0.68, blue: 0.93, alpha: 1.0).cgColor,
                    UIColor(red: 0.74, green: 0.85, blue: 0.95, alpha: 1.0).cgColor,
                    UIColor(red: 0.86, green: 0.90, blue: 0.93, alpha: 1.0).cgColor,
                    UIColor(red: 0.34, green: 0.37, blue: 0.34, alpha: 1.0).cgColor,
                    UIColor(red: 0.16, green: 0.17, blue: 0.18, alpha: 1.0).cgColor
                ]
                locations = [0.0, 0.25, 0.44, 0.51, 0.56, 1.0]

            case .sunset:
                // Realistic Golden Hour: cobalt upper zenith -> soft peach -> warm amber horizon (NO sci-fi purple!)
                colors = [
                    UIColor(red: 0.16, green: 0.28, blue: 0.48, alpha: 1.0).cgColor,
                    UIColor(red: 0.46, green: 0.48, blue: 0.56, alpha: 1.0).cgColor,
                    UIColor(red: 0.84, green: 0.58, blue: 0.40, alpha: 1.0).cgColor,
                    UIColor(red: 0.96, green: 0.74, blue: 0.48, alpha: 1.0).cgColor,
                    UIColor(red: 0.24, green: 0.20, blue: 0.17, alpha: 1.0).cgColor,
                    UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1.0).cgColor
                ]
                locations = [0.0, 0.24, 0.42, 0.50, 0.56, 1.0]

            case .midnight:
                // Realistic clear dark motorway night with subtle cool moonlit sky & warm distant horizon glow
                colors = [
                    UIColor(red: 0.015, green: 0.025, blue: 0.06, alpha: 1.0).cgColor,
                    UIColor(red: 0.035, green: 0.055, blue: 0.12, alpha: 1.0).cgColor,
                    UIColor(red: 0.075, green: 0.10, blue: 0.18, alpha: 1.0).cgColor,
                    UIColor(red: 0.11, green: 0.12, blue: 0.16, alpha: 1.0).cgColor,
                    UIColor(red: 0.04, green: 0.045, blue: 0.055, alpha: 1.0).cgColor,
                    UIColor(red: 0.02, green: 0.02, blue: 0.03, alpha: 1.0).cgColor
                ]
                locations = [0.0, 0.26, 0.44, 0.50, 0.56, 1.0]
            }

            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
                cg.drawLinearGradient(
                    grad,
                    start: CGPoint(x: 0, y: 0),
                    end: CGPoint(x: 0, y: size.height),
                    options: []
                )
            }

            // Natural atmospheric wispy cumulus/cirrus clouds in Day & Golden Hour
            if tod != .midnight {
                var rng: UInt32 = (tod == .daylight) ? 0xA1B2_C3D4 : 0xD4C3_B2A1
                func randF() -> CGFloat {
                    rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                    return CGFloat(rng & 0xFFFF) / 65535.0
                }
                let cloudTint = (tod == .daylight)
                    ? UIColor(red: 1.0, green: 0.99, blue: 0.98, alpha: 0.22)
                    : UIColor(red: 1.0, green: 0.82, blue: 0.62, alpha: 0.22)
                for _ in 0..<28 {
                    let cx = randF() * size.width
                    let cy = 65 + randF() * 145
                    let rw = 48 + randF() * 125
                    let rh = 10 + randF() * 24
                    let cColors = [cloudTint.cgColor, UIColor.clear.cgColor] as CFArray
                    if let cGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cColors, locations: [0.0, 1.0]) {
                        cg.saveGState()
                        cg.translateBy(x: cx, y: cy)
                        cg.scaleBy(x: 1.0, y: rh / rw)
                        cg.drawRadialGradient(cGrad, startCenter: .zero, startRadius: 2, endCenter: .zero, endRadius: rw, options: [])
                        cg.restoreGState()
                    }
                }
            }

            // Natural Sun Glow or Subtle Stars
            if tod == .sunset {
                let sunColors = [
                    UIColor(red: 1.0, green: 0.95, blue: 0.80, alpha: 0.95).cgColor,
                    UIColor(red: 1.0, green: 0.68, blue: 0.34, alpha: 0.32).cgColor,
                    UIColor.clear.cgColor
                ] as CFArray
                if let sunGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sunColors, locations: [0.0, 0.36, 1.0]) {
                    let center = CGPoint(x: size.width * 0.54, y: size.height * 0.45)
                    cg.drawRadialGradient(sunGrad, startCenter: center, startRadius: 6, endCenter: center, endRadius: 105, options: [])
                }
            } else if tod == .daylight {
                let sunColors = [
                    UIColor(red: 1.0, green: 0.99, blue: 0.94, alpha: 0.85).cgColor,
                    UIColor(red: 1.0, green: 0.97, blue: 0.88, alpha: 0.20).cgColor,
                    UIColor.clear.cgColor
                ] as CFArray
                if let sunGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: sunColors, locations: [0.0, 0.32, 1.0]) {
                    let center = CGPoint(x: size.width * 0.62, y: size.height * 0.22)
                    cg.drawRadialGradient(sunGrad, startCenter: center, startRadius: 8, endCenter: center, endRadius: 90, options: [])
                }
            } else {
                var rng: UInt32 = 0x9E37_79B9
                for _ in 0..<110 {
                    rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                    let sx = CGFloat(rng % 1024)
                    rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5
                    let sy = CGFloat(rng % 195)
                    let a = 0.22 + CGFloat(rng & 0xFF) / 680.0
                    cg.setFillColor(UIColor(white: 1.0, alpha: a).cgColor)
                    cg.fill(CGRect(x: sx, y: sy, width: 1.8, height: 1.8))
                }
            }
        }
    }
}
