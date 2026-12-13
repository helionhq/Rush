import Foundation
import SceneKit
import UIKit

/// Bespoke 3D Driver Cockpit interior rig mounted inside the player's car.
/// Features a rotating sculpted sport steering wheel, shift paddles, live RPM shift LEDs,
/// recessed digital gauge cluster, stitched leather/carbon dashboard, A-pillars, and rearview mirror.
final class CockpitRig {
    let rootNode = SCNNode()
    let steeringWheelPivot = SCNNode()
    let eyeLocalPosition: SCNVector3

    private let leftPaddleNode: SCNNode
    private let rightPaddleNode: SCNNode
    private let wheelShiftLEDs: [SCNMaterial]
    private let clusterRPMBars: [SCNMaterial]
    private let clusterScreenMat: SCNMaterial

    private var lastLitLEDCount: Int = -1
    private var lastLitBarCount: Int = -1
    private var paddleKickTimer: Float = 0.0
    private var paddleKickSide: Int = 0 // +1 right (upshift), -1 left (downshift)

    init(carID: String) {
        // Per-car ergonomic eye anchor aligned directly with each OBJ model's real hood & windshield
        let driverX: Float
        let eyeY: Float
        let eyeZ: Float
        let wheelRadius: CGFloat
        let accentColor: UIColor
        let isHypercar = (carID == "hypercar")
        let isMegacar = (carID == "megacar")
        let isRaptor = (carID == "raptor")

        if isMegacar {
            driverX = -0.22
            eyeY = 0.95
            eyeZ = 0.04
            wheelRadius = 0.132
            accentColor = UIColor(red: 0.14, green: 0.80, blue: 1.0, alpha: 1.0)
        } else if isHypercar {
            driverX = -0.24
            eyeY = 1.01
            eyeZ = 0.12
            wheelRadius = 0.138
            accentColor = UIColor(red: 1.0, green: 0.36, blue: 0.10, alpha: 1.0)
        } else if isRaptor {
            // GOLIATH RAPTOR-X: Elevated commanding mega-truck seating overlooking the power-dome hood!
            driverX = -0.34
            eyeY = 1.72
            eyeZ = -0.22
            wheelRadius = 0.156
            accentColor = UIColor(red: 0.98, green: 0.34, blue: 0.08, alpha: 1.0)
        } else {
            driverX = -0.24
            eyeY = 1.01
            eyeZ = 0.12
            wheelRadius = 0.138
            accentColor = UIColor(red: 1.0, green: 0.36, blue: 0.10, alpha: 1.0)
        }

        self.eyeLocalPosition = SCNVector3(driverX, eyeY, eyeZ)
        rootNode.name = "cockpit_interior_\(carID)"

        // MARK: - Materials (Tactile Automotive Leather, Alcantara, Carbon, Brushed Aluminum)

        let leatherMat = SCNMaterial()
        leatherMat.lightingModel = .physicallyBased
        leatherMat.diffuse.contents = UIColor(red: 0.09, green: 0.095, blue: 0.108, alpha: 1.0)
        leatherMat.roughness.contents = 0.72
        leatherMat.metalness.contents = 0.04

        let alcantaraMat = SCNMaterial()
        alcantaraMat.lightingModel = .physicallyBased
        alcantaraMat.diffuse.contents = UIColor(red: 0.07, green: 0.072, blue: 0.082, alpha: 1.0)
        alcantaraMat.roughness.contents = 0.92
        alcantaraMat.metalness.contents = 0.02

        let carbonMat = SCNMaterial()
        carbonMat.lightingModel = .physicallyBased
        carbonMat.diffuse.contents = Self.makeCarbonWeaveTexture()
        carbonMat.diffuse.wrapS = .repeat
        carbonMat.diffuse.wrapT = .repeat
        carbonMat.diffuse.contentsTransform = SCNMatrix4MakeScale(6, 6, 1)
        carbonMat.roughness.contents = 0.26
        carbonMat.metalness.contents = 0.22
        carbonMat.clearCoat.contents = 0.75
        carbonMat.clearCoatRoughness.contents = 0.08

        let metalMat = SCNMaterial()
        metalMat.lightingModel = .physicallyBased
        metalMat.diffuse.contents = UIColor(red: 0.68, green: 0.70, blue: 0.74, alpha: 1.0)
        metalMat.metalness.contents = 0.88
        metalMat.roughness.contents = 0.24

        let darkMetalMat = SCNMaterial()
        darkMetalMat.lightingModel = .physicallyBased
        darkMetalMat.diffuse.contents = UIColor(red: 0.20, green: 0.21, blue: 0.24, alpha: 1.0)
        darkMetalMat.metalness.contents = 0.72
        darkMetalMat.roughness.contents = 0.34

        let accentMat = SCNMaterial()
        accentMat.lightingModel = .physicallyBased
        accentMat.diffuse.contents = accentColor
        accentMat.roughness.contents = 0.35
        accentMat.metalness.contents = 0.15

        let stitchMat = SCNMaterial()
        stitchMat.lightingModel = .physicallyBased
        stitchMat.diffuse.contents = accentColor
        stitchMat.emission.contents = accentColor
        stitchMat.emission.intensity = 0.22
        stitchMat.roughness.contents = 0.55

        // Wheel center relative to eye: comfortably centered horizontally, lower third vertically
        // so the wheel, gauges, painted hood, and full highway horizon are ALL unobstructed!
        let wheelX = driverX
        let wheelY = eyeY - 0.225
        let wheelZ = eyeZ - 0.50
        let dashTopY = eyeY - 0.215
        let dashZ = eyeZ - 0.82

        // MARK: - 1. Dashboard & Center Console

        // Main upper dash pad spanning cabin width
        let dashWidth: CGFloat = isRaptor ? 1.78 : ((isHypercar || isMegacar) ? 1.44 : 1.56)
        let dashPad = SCNBox(width: dashWidth, height: 0.14, length: 0.44, chamferRadius: 0.032)
        dashPad.materials = [leatherMat]
        let dashNode = SCNNode(geometry: dashPad)
        dashNode.position = SCNVector3(0.0, dashTopY - 0.068, dashZ)
        rootNode.addChildNode(dashNode)

        // Lower firewall knee bolster (prevents seeing road underneath the dash)
        let firewall = SCNBox(width: dashWidth, height: 0.45, length: 0.24, chamferRadius: 0.01)
        firewall.materials = [alcantaraMat]
        let firewallNode = SCNNode(geometry: firewall)
        firewallNode.position = SCNVector3(0.0, dashTopY - 0.30, dashZ + 0.08)
        rootNode.addChildNode(firewallNode)

        // Sculpted carbon-fiber decorative trim inlay across passenger & center dash
        let trimInlay = SCNBox(width: dashWidth * 0.92, height: 0.042, length: 0.03, chamferRadius: 0.008)
        trimInlay.materials = [carbonMat]
        let trimNode = SCNNode(geometry: trimInlay)
        trimNode.position = SCNVector3(0.0, dashTopY - 0.095, dashZ + 0.215)
        rootNode.addChildNode(trimNode)

        // Subtle contrasting stitch / hairline accent above carbon trim
        let accentLine = SCNBox(width: dashWidth * 0.88, height: 0.005, length: 0.012, chamferRadius: 0.002)
        accentLine.materials = [stitchMat]
        let accentLineNode = SCNNode(geometry: accentLine)
        accentLineNode.position = SCNVector3(0.0, dashTopY - 0.070, dashZ + 0.222)
        rootNode.addChildNode(accentLineNode)

        // Center console bridge sloping back between driver & passenger
        let console = SCNBox(width: 0.28, height: 0.26, length: 0.62, chamferRadius: 0.025)
        console.materials = [carbonMat]
        let consoleNode = SCNNode(geometry: console)
        consoleNode.position = SCNVector3(0.08, dashTopY - 0.21, dashZ + 0.42)
        consoleNode.eulerAngles.x = 0.22
        rootNode.addChildNode(consoleNode)

        // Center infotainment display bezel (clean matte dark screen with subtle subtle UI linework)
        let infoBezel = SCNBox(width: 0.26, height: 0.115, length: 0.024, chamferRadius: 0.012)
        infoBezel.materials = [darkMetalMat]
        let infoBezelNode = SCNNode(geometry: infoBezel)
        infoBezelNode.position = SCNVector3(0.14, dashTopY + 0.012, dashZ + 0.14)
        infoBezelNode.eulerAngles.y = -0.18
        rootNode.addChildNode(infoBezelNode)

        let infoScreen = SCNPlane(width: 0.235, height: 0.092)
        let infoMat = SCNMaterial()
        infoMat.lightingModel = .constant
        infoMat.diffuse.contents = Self.makeInfotainmentTexture(accent: accentColor)
        infoScreen.materials = [infoMat]
        let infoScreenNode = SCNNode(geometry: infoScreen)
        infoScreenNode.position = SCNVector3(0, 0, 0.013)
        infoBezelNode.addChildNode(infoScreenNode)

        // Pair of sculpted center HVAC air vents
        for vx in [0.05, 0.21] as [Float] {
            let vent = SCNBox(width: 0.11, height: 0.038, length: 0.025, chamferRadius: 0.006)
            vent.materials = [darkMetalMat]
            let ventNode = SCNNode(geometry: vent)
            ventNode.position = SCNVector3(vx, dashTopY - 0.088, dashZ + 0.225)
            rootNode.addChildNode(ventNode)
        }

        // MARK: - 2. Hooded Driver Instrument Cluster (Live Digital Tachometer behind wheel!)

        let binnacleW: CGFloat = 0.34
        let binnacleH: CGFloat = 0.135
        let binnacleZ = dashZ + 0.165
        let binnacleY = dashTopY + 0.015

        // Binnacle top brow hood
        let hoodRoof = SCNBox(width: binnacleW + 0.03, height: 0.026, length: 0.16, chamferRadius: 0.012)
        hoodRoof.materials = [leatherMat]
        let hoodRoofNode = SCNNode(geometry: hoodRoof)
        hoodRoofNode.position = SCNVector3(driverX, binnacleY + Float(binnacleH * 0.5) + 0.006, binnacleZ + 0.025)
        rootNode.addChildNode(hoodRoofNode)

        // Binnacle left/right cheeks
        for side in [-1.0, 1.0] as [Float] {
            let cheek = SCNBox(width: 0.022, height: binnacleH, length: 0.14, chamferRadius: 0.008)
            cheek.materials = [leatherMat]
            let cheekNode = SCNNode(geometry: cheek)
            cheekNode.position = SCNVector3(driverX + side * Float(binnacleW * 0.5 + 0.005), binnacleY, binnacleZ + 0.02)
            rootNode.addChildNode(cheekNode)
        }

        // Dark recessed OLED gauge cluster backplate
        let clusterBack = SCNPlane(width: binnacleW - 0.015, height: binnacleH - 0.015)
        let clusterMat = SCNMaterial()
        clusterMat.lightingModel = .constant
        clusterMat.diffuse.contents = Self.makeClusterBackdropTexture(accent: accentColor)
        clusterBack.materials = [clusterMat]
        let clusterNode = SCNNode(geometry: clusterBack)
        clusterNode.position = SCNVector3(driverX, binnacleY - 0.005, binnacleZ - 0.015)
        clusterNode.eulerAngles.x = -0.14
        rootNode.addChildNode(clusterNode)
        self.clusterScreenMat = clusterMat

        // Live 12-segment glowing RPM tachometer arc/bar inside the instrument binnacle
        var bars: [SCNMaterial] = []
        let barCount = 12
        let barSpan: Float = Float(binnacleW) - 0.075
        let barStep = barSpan / Float(barCount)
        for i in 0..<barCount {
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = UIColor(white: 0.18, alpha: 1.0)
            bars.append(mat)

            let barFrac = Float(i) / Float(barCount - 1)
            let h = CGFloat(0.014 + 0.014 * barFrac)
            let barGeom = SCNBox(width: CGFloat(barStep * 0.72), height: h, length: 0.004, chamferRadius: 0.001)
            barGeom.materials = [mat]
            let barNode = SCNNode(geometry: barGeom)
            let bx = -barSpan * 0.5 + (Float(i) + 0.5) * barStep
            let by = 0.020 + sin(barFrac * Float.pi) * 0.010
            barNode.position = SCNVector3(bx, by, 0.004)
            clusterNode.addChildNode(barNode)
        }
        self.clusterRPMBars = bars

        // Steering column stalk behind the wheel
        let column = SCNCylinder(radius: 0.036, height: 0.24)
        column.radialSegmentCount = 12
        column.materials = [darkMetalMat]
        let colNode = SCNNode(geometry: column)
        colNode.eulerAngles.x = Float.pi / 2 - 0.28
        colNode.position = SCNVector3(wheelX, wheelY - 0.025, wheelZ - 0.12)
        rootNode.addChildNode(colNode)

        // MARK: - 3. Sculpted 3D Sport Steering Wheel (Rotates smoothly with input!)

        // Tilt mount aligns the wheel face toward the driver; steeringWheelPivot spins around local Z!
        let wheelMount = SCNNode()
        wheelMount.position = SCNVector3(wheelX, wheelY, wheelZ)
        wheelMount.eulerAngles.x = -0.28 // Natural ergonomic driver rake (~16 deg)
        rootNode.addChildNode(wheelMount)

        steeringWheelPivot.name = "steering_wheel_pivot"
        wheelMount.addChildNode(steeringWheelPivot)

        // Main padded rim (torus in XY plane)
        let rim = SCNTorus(ringRadius: wheelRadius, pipeRadius: 0.0165)
        rim.ringSegmentCount = 36
        rim.pipeSegmentCount = 14
        rim.materials = [(isHypercar || isMegacar) ? alcantaraMat : leatherMat]
        let rimNode = SCNNode(geometry: rim)
        rimNode.eulerAngles.x = Float.pi / 2
        steeringWheelPivot.addChildNode(rimNode)

        // 12 o'clock centering racing stripe on top of rim
        let topBand = SCNBox(width: 0.020, height: 0.036, length: 0.036, chamferRadius: 0.008)
        topBand.materials = [accentMat]
        let topBandNode = SCNNode(geometry: topBand)
        topBandNode.position = SCNVector3(0, Float(wheelRadius), 0)
        steeringWheelPivot.addChildNode(topBandNode)

        // Sculpted 9-and-3-o'clock thumb grips / bolsters (adds unmistakable motorsport silhouette!)
        for side in [-1.0, 1.0] as [Float] {
            let grip = SCNCapsule(capRadius: 0.020, height: 0.072)
            grip.materials = [alcantaraMat]
            let gripNode = SCNNode(geometry: grip)
            gripNode.position = SCNVector3(side * Float(wheelRadius) * 0.965, 0.024, 0.002)
            gripNode.eulerAngles.z = side * 0.18
            steeringWheelPivot.addChildNode(gripNode)
        }

        // Carbon upper rim insert + 7 integrated RPM shift-light LEDs right on top of the wheel!
        var ledMats: [SCNMaterial] = []
        let ledCount = 7
        for i in 0..<ledCount {
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = UIColor(white: 0.14, alpha: 1.0)
            ledMats.append(mat)

            let t = Float(i) / Float(ledCount - 1) - 0.5 // -0.5 ... +0.5
            let angle = t * 0.58 // spans top arc cleanly
            let lx = sin(angle) * Float(wheelRadius)
            let ly = cos(angle) * Float(wheelRadius)
            let led = SCNBox(width: 0.009, height: 0.006, length: 0.006, chamferRadius: 0.002)
            led.materials = [mat]
            let ledNode = SCNNode(geometry: led)
            ledNode.position = SCNVector3(lx, ly, 0.016)
            ledNode.eulerAngles.z = -angle
            steeringWheelPivot.addChildNode(ledNode)
        }
        self.wheelShiftLEDs = ledMats

        // Center airbag / horn hub boss (octagonal/cylindrical sculpted pad + metallic bezel + center badge)
        let hubPad = SCNCylinder(radius: 0.052, height: 0.036)
        hubPad.radialSegmentCount = 20
        hubPad.materials = [leatherMat]
        let hubNode = SCNNode(geometry: hubPad)
        hubNode.eulerAngles.x = Float.pi / 2
        hubNode.position = SCNVector3(0, -0.004, 0.004)
        steeringWheelPivot.addChildNode(hubNode)

        let hubRing = SCNTorus(ringRadius: 0.044, pipeRadius: 0.0035)
        hubRing.materials = [metalMat]
        let hubRingNode = SCNNode(geometry: hubRing)
        hubRingNode.eulerAngles.x = Float.pi / 2
        hubRingNode.position = SCNVector3(0, -0.004, 0.022)
        steeringWheelPivot.addChildNode(hubRingNode)

        let badge = SCNCylinder(radius: 0.016, height: 0.005)
        badge.radialSegmentCount = 16
        badge.materials = [accentMat]
        let badgeNode = SCNNode(geometry: badge)
        badgeNode.eulerAngles.x = Float.pi / 2
        badgeNode.position = SCNVector3(0, -0.004, 0.022)
        steeringWheelPivot.addChildNode(badgeNode)

        // Left & Right horizontal sculpted spokes (carbon + brushed aluminum edge)
        let spokeLen = CGFloat(Float(wheelRadius) - 0.042)
        for side in [-1.0, 1.0] as [Float] {
            let spoke = SCNBox(width: spokeLen, height: 0.028, length: 0.018, chamferRadius: 0.006)
            spoke.materials = [carbonMat]
            let spokeNode = SCNNode(geometry: spoke)
            spokeNode.position = SCNVector3(side * Float(spokeLen * 0.5 + 0.038), -0.006, 0.0)
            spokeNode.eulerAngles.z = side * 0.06
            steeringWheelPivot.addChildNode(spokeNode)

            // Brushed metal accent button cluster on each spoke
            let btnPod = SCNBox(width: 0.032, height: 0.022, length: 0.010, chamferRadius: 0.004)
            btnPod.materials = [darkMetalMat]
            let btnNode = SCNNode(geometry: btnPod)
            btnNode.position = SCNVector3(side * 0.078, -0.004, 0.011)
            steeringWheelPivot.addChildNode(btnNode)
        }

        // Bottom twin-strut 6-o'clock spoke
        for side in [-1.0, 1.0] as [Float] {
            let bSpoke = SCNBox(width: 0.016, height: spokeLen, length: 0.016, chamferRadius: 0.004)
            bSpoke.materials = [metalMat]
            let bSpokeNode = SCNNode(geometry: bSpoke)
            bSpokeNode.position = SCNVector3(side * 0.018, -Float(spokeLen * 0.5 + 0.036), 0.0)
            bSpokeNode.eulerAngles.z = -side * 0.08
            steeringWheelPivot.addChildNode(bSpokeNode)
        }

        // Metallic Shift Paddles behind spokes (left = downshift, right = upshift)
        let paddleGeom = SCNBox(width: 0.026, height: 0.072, length: 0.006, chamferRadius: 0.003)
        paddleGeom.materials = [metalMat]

        let lp = SCNNode(geometry: paddleGeom)
        lp.position = SCNVector3(-0.082, 0.038, -0.024)
        lp.eulerAngles.z = 0.14
        steeringWheelPivot.addChildNode(lp)
        self.leftPaddleNode = lp

        let rp = SCNNode(geometry: paddleGeom)
        rp.position = SCNVector3(0.082, 0.038, -0.024)
        rp.eulerAngles.z = -0.14
        steeringWheelPivot.addChildNode(rp)
        self.rightPaddleNode = rp

        // MARK: - 4. Windshield A-Pillars, Headliner Brow & Rearview Mirror (Slim, Realistic Framing)

        let pillarTopY = eyeY + 0.255
        let pillarBotY = dashTopY - 0.02
        let pillarBotZ = dashZ - 0.14
        let pillarTopZ = eyeZ - 0.22
        let pillarLen = hypot(pillarTopY - pillarBotY, pillarTopZ - pillarBotZ)
        let pillarRake = atan2(pillarTopZ - pillarBotZ, pillarTopY - pillarBotY)

        // Slim dark Alcantara A-pillars positioned wide enough to frame authentically without blocking traffic
        let leftPillarX: Float = driverX - 0.56
        let rightPillarX: Float = 0.76
        for px in [leftPillarX, rightPillarX] {
            let pillar = SCNBox(width: 0.052, height: CGFloat(pillarLen), length: 0.056, chamferRadius: 0.014)
            pillar.materials = [alcantaraMat]
            let pNode = SCNNode(geometry: pillar)
            pNode.position = SCNVector3(
                px,
                (pillarBotY + pillarTopY) * 0.5,
                (pillarBotZ + pillarTopZ) * 0.5
            )
            pNode.eulerAngles.x = pillarRake
            // Slight inward tumblehome toward roof
            pNode.eulerAngles.z = (px < 0) ? -0.14 : 0.14
            rootNode.addChildNode(pNode)
        }

        // Upper windshield headliner brow (sits high at the very top edge)
        let brow = SCNBox(width: 1.70, height: 0.055, length: 0.22, chamferRadius: 0.01)
        brow.materials = [alcantaraMat]
        let browNode = SCNNode(geometry: brow)
        browNode.position = SCNVector3(0.0, pillarTopY + 0.015, pillarTopZ + 0.06)
        rootNode.addChildNode(browNode)

        // Compact frameless rearview mirror mounted to upper windshield right of center
        let mirrorStalk = SCNCylinder(radius: 0.008, height: 0.055)
        mirrorStalk.materials = [darkMetalMat]
        let stalkNode = SCNNode(geometry: mirrorStalk)
        stalkNode.position = SCNVector3(0.06, pillarTopY - 0.025, pillarTopZ - 0.06)
        rootNode.addChildNode(stalkNode)

        let mirrorHousing = SCNBox(width: 0.185, height: 0.048, length: 0.018, chamferRadius: 0.012)
        mirrorHousing.materials = [darkMetalMat]
        let mirrorNode = SCNNode(geometry: mirrorHousing)
        mirrorNode.position = SCNVector3(0.06, pillarTopY - 0.052, pillarTopZ - 0.045)
        mirrorNode.eulerAngles.y = -0.16
        rootNode.addChildNode(mirrorNode)

        let mirrorGlass = SCNPlane(width: 0.172, height: 0.038)
        let mirrorGlassMat = SCNMaterial()
        mirrorGlassMat.lightingModel = .physicallyBased
        mirrorGlassMat.diffuse.contents = UIColor(red: 0.14, green: 0.16, blue: 0.20, alpha: 1.0)
        mirrorGlassMat.metalness.contents = 0.92
        mirrorGlassMat.roughness.contents = 0.06
        mirrorGlass.materials = [mirrorGlassMat]
        let mirrorGlassNode = SCNNode(geometry: mirrorGlass)
        mirrorGlassNode.position = SCNVector3(0, 0, 0.010)
        mirrorNode.addChildNode(mirrorGlassNode)

        // Driver door sill & side mirror frame peeking outside the left A-pillar
        let doorSill = SCNBox(width: 0.09, height: 0.12, length: 0.85, chamferRadius: 0.02)
        doorSill.materials = [leatherMat]
        let doorNode = SCNNode(geometry: doorSill)
        doorNode.position = SCNVector3(leftPillarX - 0.02, dashTopY - 0.07, eyeZ - 0.36)
        rootNode.addChildNode(doorNode)

        // Disable shadow casting on interior parts for crisp clean lighting & zero shadow acne
        rootNode.enumerateHierarchy { node, _ in
            node.castsShadow = false
        }
        rootNode.isHidden = true
    }

    func triggerShiftPaddle(isUpshift: Bool) {
        paddleKickSide = isUpshift ? 1 : -1
        paddleKickTimer = 0.14
    }

    /// Advances/expires the paddle pull timer without touching RPM LED or tachometer materials.
    func stepPaddleDecay(dt: Float) {
        if paddleKickTimer > 0 {
            paddleKickTimer = max(0, paddleKickTimer - dt)
            let pull = (paddleKickTimer / 0.14) * 0.012
            rightPaddleNode.position.z = -0.024 + (paddleKickSide > 0 ? pull : 0)
            leftPaddleNode.position.z = -0.024 + (paddleKickSide < 0 ? pull : 0)
        } else {
            rightPaddleNode.position.z = -0.024
            leftPaddleNode.position.z = -0.024
        }
    }

    func update(
        dt: Float,
        steerInputNormalized: Float,
        rpmNormalized: Float,
        isRedline: Bool,
        time: TimeInterval
    ) {
        // Responsive steering wheel rotation (-132 deg ... +132 deg)
        let wheelAngle = -steerInputNormalized * (132.0 * Float.pi / 180.0)
        steeringWheelPivot.eulerAngles.z = wheelAngle

        // Subtle shift paddle pull animation
        stepPaddleDecay(dt: dt)

        // Update 7 top-rim steering wheel RPM shift LEDs (only touch materials when count changes!)
        let ledCount = wheelShiftLEDs.count
        let litLEDs: Int
        if rpmNormalized < 0.52 {
            litLEDs = 0
        } else {
            let frac = (rpmNormalized - 0.52) / 0.45
            litLEDs = min(ledCount, max(0, Int((frac * Float(ledCount)).rounded(.up))))
        }
        let flashBlink = isRedline && (sin(time * 26.0) > 0.0)
        let effectiveLEDKey = flashBlink ? 99 : litLEDs
        if effectiveLEDKey != lastLitLEDCount {
            lastLitLEDCount = effectiveLEDKey
            for i in 0..<ledCount {
                let on = flashBlink || (i < litLEDs)
                if on {
                    let color: UIColor
                    if i >= 5 || flashBlink {
                        color = UIColor(red: 1.0, green: 0.14, blue: 0.18, alpha: 1.0)
                    } else if i >= 3 {
                        color = UIColor(red: 1.0, green: 0.64, blue: 0.10, alpha: 1.0)
                    } else {
                        color = UIColor(red: 0.16, green: 0.94, blue: 0.48, alpha: 1.0)
                    }
                    wheelShiftLEDs[i].diffuse.contents = color
                    wheelShiftLEDs[i].emission.contents = color
                    wheelShiftLEDs[i].emission.intensity = 1.6
                } else {
                    wheelShiftLEDs[i].diffuse.contents = UIColor(white: 0.14, alpha: 1.0)
                    wheelShiftLEDs[i].emission.contents = UIColor.black
                    wheelShiftLEDs[i].emission.intensity = 0.0
                }
            }
        }

        // Update 12 recessed instrument cluster tachometer bars
        let barCount = clusterRPMBars.count
        let litBars = min(barCount, max(1, Int((rpmNormalized * Float(barCount)).rounded())))
        if litBars != lastLitBarCount {
            lastLitBarCount = litBars
            for i in 0..<barCount {
                let on = i < litBars
                if on {
                    let color: UIColor
                    if i >= 10 {
                        color = UIColor(red: 1.0, green: 0.16, blue: 0.22, alpha: 1.0)
                    } else if i >= 7 {
                        color = UIColor(red: 1.0, green: 0.60, blue: 0.12, alpha: 1.0)
                    } else {
                        color = UIColor(red: 0.88, green: 0.94, blue: 1.0, alpha: 1.0)
                    }
                    clusterRPMBars[i].diffuse.contents = color
                    clusterRPMBars[i].emission.contents = color
                    clusterRPMBars[i].emission.intensity = 1.3
                } else {
                    clusterRPMBars[i].diffuse.contents = UIColor(white: 0.16, alpha: 1.0)
                    clusterRPMBars[i].emission.contents = UIColor.black
                    clusterRPMBars[i].emission.intensity = 0.0
                }
            }
        }
    }

    // MARK: - Procedural Cockpit Textures (Carbon Weave, Instrument Cluster, Infotainment)

    private static let cachedCarbonTexture: UIImage = {
        let size = CGSize(width: 64, height: 64)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor(red: 0.075, green: 0.080, blue: 0.092, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))
            for y in stride(from: 0, to: 64, by: 8) {
                for x in stride(from: 0, to: 64, by: 8) {
                    let alt = ((x + y) / 8) % 2 == 0
                    cg.setFillColor(
                        UIColor(white: alt ? 0.15 : 0.10, alpha: 1.0).cgColor
                    )
                    cg.fill(CGRect(x: x + 1, y: y + 1, width: 6, height: 3))
                    cg.setFillColor(
                        UIColor(white: alt ? 0.09 : 0.14, alpha: 1.0).cgColor
                    )
                    cg.fill(CGRect(x: x + 1, y: y + 4, width: 6, height: 3))
                }
            }
        }
    }()

    private static func makeCarbonWeaveTexture() -> UIImage {
        cachedCarbonTexture
    }

    private static func makeClusterBackdropTexture(accent: UIColor) -> UIImage {
        let size = CGSize(width: 256, height: 104)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor(red: 0.04, green: 0.045, blue: 0.06, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            // Subtle horizontal motorsport horizon grid line + redline zone tick marks
            cg.setStrokeColor(UIColor(white: 1.0, alpha: 0.14).cgColor)
            cg.setLineWidth(1.5)
            cg.move(to: CGPoint(x: 16, y: 76))
            cg.addLine(to: CGPoint(x: 240, y: 76))
            cg.strokePath()

            // Accent corner brackets
            cg.setStrokeColor(accent.withAlphaComponent(0.75).cgColor)
            cg.setLineWidth(2.5)
            cg.stroke(CGRect(x: 4, y: 4, width: 248, height: 96))
        }
    }

    private static func makeInfotainmentTexture(accent: UIColor) -> UIImage {
        let size = CGSize(width: 256, height: 100)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.setFillColor(UIColor(red: 0.05, green: 0.06, blue: 0.085, alpha: 1.0).cgColor)
            cg.fill(CGRect(origin: .zero, size: size))

            // Subtle highway nav line graphic
            cg.setStrokeColor(UIColor(white: 1.0, alpha: 0.12).cgColor)
            cg.setLineWidth(2)
            for x in stride(from: 24, to: 140, by: 28) {
                cg.move(to: CGPoint(x: x, y: 12))
                cg.addLine(to: CGPoint(x: x, y: 88))
            }
            cg.strokePath()

            cg.setStrokeColor(accent.withAlphaComponent(0.85).cgColor)
            cg.setLineWidth(4)
            cg.move(to: CGPoint(x: 80, y: 88))
            cg.addLine(to: CGPoint(x: 80, y: 16))
            cg.strokePath()

            // Telemetry cards on right half of infotainment display
            cg.setFillColor(UIColor(white: 1.0, alpha: 0.08).cgColor)
            cg.fill(CGRect(x: 150, y: 14, width: 92, height: 32))
            cg.fill(CGRect(x: 150, y: 54, width: 92, height: 32))
            cg.setFillColor(accent.withAlphaComponent(0.7).cgColor)
            cg.fill(CGRect(x: 158, y: 34, width: 64, height: 5))
            cg.fill(CGRect(x: 158, y: 74, width: 52, height: 5))
        }
    }
}
