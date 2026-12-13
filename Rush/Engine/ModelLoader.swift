import Foundation
import ModelIO
import SceneKit
import SceneKit.ModelIO
import UIKit

struct WheelMeta: Codable {
    let center: [Float]
    let radius: Float
}

struct VehicleModelMeta: Codable {
    let dimensions: [String: Float]
    let wheels: [String: WheelMeta]
    let exhaust_tips: [[Float]]
    let triangle_count: Int?
}

final class LoadedVehicleRig {
    let modelName: String
    let rootNode: SCNNode
    let bodyTiltNode: SCNNode
    let frontLeftSteerNode: SCNNode?
    let frontRightSteerNode: SCNNode?
    let frontWheelSpinNodes: [SCNNode]
    let rearWheelSpinNodes: [SCNNode]
    let frontWheelRadius: Float?
    let rearWheelRadius: Float?
    let brakeLightMaterials: [SCNMaterial]
    let paintMaterials: [SCNMaterial]
    let exhaustFlameNodes: [SCNNode]
    let leftBlinkerNode: SCNNode?
    let rightBlinkerNode: SCNNode?
    let cockpitRig: CockpitRig?
    let cockpitHiddenExteriorNodes: [SCNNode]
    let meta: VehicleModelMeta?

    private var lastBrakeActive: Bool?
    private var lastBlinkerDir: Int = 0
    private var lastBlinkerOn: Bool = false
    private var lastCockpitActive: Bool = false

    private static let brakeOnColor = UIColor(red: 1.0, green: 0.06, blue: 0.04, alpha: 1.0)
    private static let brakeOffColor = UIColor(red: 0.26, green: 0.01, blue: 0.01, alpha: 1.0)

    init(
        modelName: String,
        rootNode: SCNNode,
        bodyTiltNode: SCNNode,
        frontLeftSteerNode: SCNNode?,
        frontRightSteerNode: SCNNode?,
        frontWheelSpinNodes: [SCNNode],
        rearWheelSpinNodes: [SCNNode],
        frontWheelRadius: Float?,
        rearWheelRadius: Float?,
        brakeLightMaterials: [SCNMaterial],
        paintMaterials: [SCNMaterial],
        exhaustFlameNodes: [SCNNode],
        leftBlinkerNode: SCNNode?,
        rightBlinkerNode: SCNNode?,
        cockpitRig: CockpitRig?,
        cockpitHiddenExteriorNodes: [SCNNode],
        meta: VehicleModelMeta?
    ) {
        self.modelName = modelName
        self.rootNode = rootNode
        self.bodyTiltNode = bodyTiltNode
        self.frontLeftSteerNode = frontLeftSteerNode
        self.frontRightSteerNode = frontRightSteerNode
        self.frontWheelSpinNodes = frontWheelSpinNodes
        self.rearWheelSpinNodes = rearWheelSpinNodes
        self.frontWheelRadius = frontWheelRadius
        self.rearWheelRadius = rearWheelRadius
        self.brakeLightMaterials = brakeLightMaterials
        self.paintMaterials = paintMaterials
        self.exhaustFlameNodes = exhaustFlameNodes
        self.leftBlinkerNode = leftBlinkerNode
        self.rightBlinkerNode = rightBlinkerNode
        self.cockpitRig = cockpitRig
        self.cockpitHiddenExteriorNodes = cockpitHiddenExteriorNodes
        self.meta = meta
    }

    func setCockpitMode(_ enabled: Bool) {
        guard lastCockpitActive != enabled else { return }
        lastCockpitActive = enabled
        cockpitRig?.rootNode.isHidden = !enabled
        for node in cockpitHiddenExteriorNodes {
            node.isHidden = enabled
        }
    }

    func applyPaint(_ swatch: PaintSwatch) {
        for mat in paintMaterials {
            mat.diffuse.contents = swatch.uiColor
            mat.metalness.contents = swatch.metalness
            mat.roughness.contents = swatch.roughness
        }
    }

    func applyTrafficPaint(_ color: UIColor) {
        for mat in paintMaterials {
            mat.diffuse.contents = color
            mat.metalness.contents = 0.34
            mat.roughness.contents = 0.28
        }
    }

    func setBrakeLights(active: Bool) {
        guard lastBrakeActive != active else { return }
        lastBrakeActive = active
        let color = active ? Self.brakeOnColor : Self.brakeOffColor
        let intensity: CGFloat = active ? 2.5 : 0.35
        for mat in brakeLightMaterials {
            mat.emission.contents = color
            mat.emission.intensity = intensity
        }
    }

    func setExhaustFlames(intensity: Float) {
        let clamped = min(max(intensity, 0.0), 1.0)
        let hide = clamped < 0.04
        for flame in exhaustFlameNodes {
            flame.isHidden = hide
            if !hide {
                let jitter = Float.random(in: 0.85...1.18)
                flame.opacity = CGFloat(clamped)
                flame.scale = SCNVector3(
                    0.85 + clamped * 0.45,
                    0.85 + clamped * 0.45,
                    (0.55 + clamped * 1.15) * jitter
                )
            }
        }
    }

    func updateWheels(spinRad: Float, frontSteerRad: Float) {
        updateWheels(frontSpinRad: spinRad, rearSpinRad: spinRad, frontSteerRad: frontSteerRad)
    }

    func updateWheels(frontSpinRad: Float, rearSpinRad: Float, frontSteerRad: Float) {
        for wheel in frontWheelSpinNodes {
            wheel.eulerAngles.x = -frontSpinRad
        }
        for wheel in rearWheelSpinNodes {
            wheel.eulerAngles.x = -rearSpinRad
        }
        frontLeftSteerNode?.eulerAngles.y = frontSteerRad
        frontRightSteerNode?.eulerAngles.y = frontSteerRad
    }

    func setBlinker(direction: Int, phase: Float) {
        // direction: -1 = left, +1 = right, 2 = both hazards, 0 = off
        let blinkOn = (direction != 0) && (sin(phase * Float.pi) > 0.0)
        guard direction != lastBlinkerDir || blinkOn != lastBlinkerOn else { return }
        lastBlinkerDir = direction
        lastBlinkerOn = blinkOn
        let leftOn = (direction < 0 || direction == 2) && blinkOn
        let rightOn = (direction > 0) && blinkOn
        leftBlinkerNode?.isHidden = !leftOn
        rightBlinkerNode?.isHidden = !rightOn
    }
}

final class ModelLoader {
    static let shared = ModelLoader()

    private let cacheCondition = NSCondition()
    private var metadataMap: [String: VehicleModelMeta] = [:]
    private var templateCache: [String: SCNNode] = [:]
    private var loadingModels: Set<String> = []
    private var hasPreloaded = false

    private init() {
        loadMetadata()
    }

    private func loadMetadata() {
        let url = Bundle.main.url(forResource: "model_metadata", withExtension: "json", subdirectory: "Models")
            ?? Bundle.main.url(forResource: "model_metadata", withExtension: "json")
        guard let url = url, let data = try? Data(contentsOf: url) else { return }
        if let decoded = try? JSONDecoder().decode([String: VehicleModelMeta].self, from: data) {
            metadataMap = decoded
        }
    }

    /// Preloads all 7 OBJ/MTL templates off the critical frame path so mid-run spawns NEVER stall!
    func preloadAllTemplates() {
        cacheCondition.lock()
        let already = hasPreloaded
        hasPreloaded = true
        cacheCondition.unlock()
        guard !already else { return }

        let allNames = [
            "car_raptor", "car_hypercar", "car_megacar",
            "traffic_sedan", "traffic_coupe", "traffic_suv", "traffic_truck"
        ]
        for name in allNames {
            _ = loadTemplateNode(named: name)
        }
    }

    func metadata(for modelName: String) -> VehicleModelMeta? {
        metadataMap[modelName]
    }

    func instantiateVehicle(
        modelName: String,
        isPlayer: Bool,
        rimTint: UIColor? = nil,
        includeCockpit: Bool = true
    ) -> LoadedVehicleRig {
        let template = loadTemplateNode(named: modelName)
        let clonedContent = template.clone()

        let rootNode = SCNNode()
        rootNode.name = "vehicle_\(modelName)"

        let bodyTiltNode = SCNNode()
        bodyTiltNode.name = "bodyTilt"
        rootNode.addChildNode(bodyTiltNode)
        bodyTiltNode.addChildNode(clonedContent)

        let meta = metadataMap[modelName]
        var frontWheelSpinNodes: [SCNNode] = []
        var rearWheelSpinNodes: [SCNNode] = []
        var frontLeftSteer: SCNNode?
        var frontRightSteer: SCNNode?
        var brakeMats: [SCNMaterial] = []
        var paintMats: [SCNMaterial] = []
        var cockpitHiddenNodes: [SCNNode] = []

        let wheelNames = ["wheel_fl", "wheel_fr", "wheel_rl", "wheel_rr"]
        var foundWheelBuckets: [String: [SCNNode]] = [:]
        var foundCaliperBuckets: [String: [SCNNode]] = [:]

        clonedContent.enumerateHierarchy { node, _ in
            if let name = node.name?.lowercased() {
                if isPlayer && (name == "glass" || name.hasPrefix("glass_") || name == "interior" || name.hasPrefix("interior_")) {
                    cockpitHiddenNodes.append(node)
                }
                for wName in wheelNames {
                    let calName = "caliper_\(wName)"
                    if name == calName || name.hasPrefix(calName + "_") {
                        foundCaliperBuckets[wName, default: []].append(node)
                    } else if name == wName || name.hasPrefix(wName + "_") {
                        foundWheelBuckets[wName, default: []].append(node)
                    }
                }
            }

            guard let geom = node.geometry else { return }
            let clonedGeom = geom.copy() as? SCNGeometry ?? geom
            let upgradedMats: [SCNMaterial] = clonedGeom.materials.map { origMat in
                let mat = origMat.copy() as? SCNMaterial ?? SCNMaterial()
                let matName = (mat.name ?? "").lowercased()
                self.upgradePBRMaterial(
                    mat,
                    name: matName,
                    isPlayer: isPlayer,
                    rimTint: rimTint,
                    brakeCollector: &brakeMats,
                    paintCollector: &paintMats
                )
                return mat
            }
            clonedGeom.materials = upgradedMats
            node.geometry = clonedGeom
            node.castsShadow = isPlayer
        }

        // Reparent wheels & per-wheel calipers onto non-rolling hub nodes pivoted at exact hub center
        for wName in wheelNames {
            guard let nodes = foundWheelBuckets[wName], !nodes.isEmpty else { continue }
            let primary = nodes[0]
            let hubCenter: SCNVector3
            if let wMeta = meta?.wheels[wName], wMeta.center.count == 3 {
                hubCenter = SCNVector3(wMeta.center[0], wMeta.center[1], wMeta.center[2])
            } else {
                let (bMin, bMax) = primary.boundingBox
                hubCenter = SCNVector3(
                    (bMin.x + bMax.x) * 0.5,
                    (bMin.y + bMax.y) * 0.5,
                    (bMin.z + bMax.z) * 0.5
                )
            }

            // Hub node stays outside bodyTiltNode; front hub nodes steer around Y (moving both wheel + caliper!)
            let hubNode = SCNNode()
            hubNode.name = "\(wName)_hub"
            hubNode.position = hubCenter
            rootNode.addChildNode(hubNode)

            // Mount stationary per-wheel caliper directly under hubNode (steers on front, never spins!)
            if let caliperNodes = foundCaliperBuckets[wName] {
                for calNode in caliperNodes {
                    if let p = calNode.parent, caliperNodes.contains(p) { continue }
                    calNode.removeFromParentNode()
                    calNode.pivot = SCNMatrix4MakeTranslation(hubCenter.x, hubCenter.y, hubCenter.z)
                    calNode.position = SCNVector3Zero
                    hubNode.addChildNode(calNode)
                }
            }

            // Mount spinning tire + rim + rotor inside spinPivot under hubNode
            let spinPivot = SCNNode()
            spinPivot.name = "\(wName)_spin"
            spinPivot.position = SCNVector3Zero

            for wheelNode in nodes {
                if let p = wheelNode.parent, nodes.contains(p) { continue }
                wheelNode.removeFromParentNode()
                wheelNode.pivot = SCNMatrix4MakeTranslation(hubCenter.x, hubCenter.y, hubCenter.z)
                wheelNode.position = SCNVector3Zero
                spinPivot.addChildNode(wheelNode)
            }

            hubNode.addChildNode(spinPivot)
            if wName == "wheel_fl" {
                frontLeftSteer = hubNode
                frontWheelSpinNodes.append(spinPivot)
            } else if wName == "wheel_fr" {
                frontRightSteer = hubNode
                frontWheelSpinNodes.append(spinPivot)
            } else {
                rearWheelSpinNodes.append(spinPivot)
            }
        }

        // Exhaust flame cones on player cars (blue-white jet afterburner on Megacar!)
        var flameNodes: [SCNNode] = []
        let isBlueJet = modelName.contains("megacar")
        if isPlayer, let tips = meta?.exhaust_tips, !tips.isEmpty {
            for tip in tips where tip.count == 3 {
                let flame = makeExhaustFlameNode(isBlueAfterburner: isBlueJet)
                flame.position = SCNVector3(tip[0], tip[1], tip[2] + 0.08)
                bodyTiltNode.addChildNode(flame)
                flameNodes.append(flame)
            }
        }

        // Traffic turn-signal blinkers
        var leftBlinker: SCNNode?
        var rightBlinker: SCNNode?
        if !isPlayer {
            let width = meta?.dimensions["width"] ?? 1.85
            let length = meta?.dimensions["length"] ?? 4.6
            let yPos: Float = (modelName == "traffic_truck") ? 0.92 : 0.72
            let lb = makeBlinkerNode()
            lb.position = SCNVector3(-width * 0.42, yPos, length * 0.5 + 0.02)
            bodyTiltNode.addChildNode(lb)
            leftBlinker = lb

            let rb = makeBlinkerNode()
            rb.position = SCNVector3(width * 0.42, yPos, length * 0.5 + 0.02)
            bodyTiltNode.addChildNode(rb)
            rightBlinker = rb
        }

        // Ground contact shadow blob (lifted to y = 0.032 to eliminate distant z-fighting!)
        let dimW = CGFloat(meta?.dimensions["width"] ?? 1.92)
        let dimL = CGFloat(meta?.dimensions["length"] ?? 4.75)
        let shadowPlane = SCNPlane(width: dimW * 1.15, height: dimL * 1.06)
        let shadowMat = SCNMaterial()
        shadowMat.lightingModel = .constant
        shadowMat.diffuse.contents = Self.contactShadowImage
        shadowMat.transparent.contents = Self.contactShadowImage
        shadowMat.transparencyMode = .aOne
        shadowMat.writesToDepthBuffer = false
        shadowMat.readsFromDepthBuffer = true
        shadowPlane.materials = [shadowMat]
        let shadowNode = SCNNode(geometry: shadowPlane)
        shadowNode.eulerAngles.x = -Float.pi / 2
        shadowNode.position = SCNVector3(0, 0.032, 0)
        shadowNode.renderingOrder = 2
        shadowNode.castsShadow = false
        rootNode.addChildNode(shadowNode)

        // Build bespoke 3D Driver Cockpit inside playable race vehicles (skip for Garage previews!)
        var cockpit: CockpitRig?
        if isPlayer && includeCockpit {
            let carID: String
            if modelName.contains("megacar") {
                carID = "megacar"
            } else if modelName.contains("raptor") {
                carID = "raptor"
            } else {
                carID = "hypercar"
            }
            let rig = CockpitRig(carID: carID)
            bodyTiltNode.addChildNode(rig.rootNode)
            cockpit = rig
        }

        let frontRadius = meta?.wheels["wheel_fl"]?.radius ?? meta?.wheels["wheel_fr"]?.radius
        let rearRadius = meta?.wheels["wheel_rl"]?.radius ?? meta?.wheels["wheel_rr"]?.radius

        return LoadedVehicleRig(
            modelName: modelName,
            rootNode: rootNode,
            bodyTiltNode: bodyTiltNode,
            frontLeftSteerNode: frontLeftSteer,
            frontRightSteerNode: frontRightSteer,
            frontWheelSpinNodes: frontWheelSpinNodes,
            rearWheelSpinNodes: rearWheelSpinNodes,
            frontWheelRadius: frontRadius,
            rearWheelRadius: rearRadius,
            brakeLightMaterials: brakeMats,
            paintMaterials: paintMats,
            exhaustFlameNodes: flameNodes,
            leftBlinkerNode: leftBlinker,
            rightBlinkerNode: rightBlinker,
            cockpitRig: cockpit,
            cockpitHiddenExteriorNodes: cockpitHiddenNodes,
            meta: meta
        )
    }

    private func loadTemplateNode(named modelName: String) -> SCNNode {
        cacheCondition.lock()
        while true {
            if let cached = templateCache[modelName] {
                cacheCondition.unlock()
                return cached
            }
            if !loadingModels.contains(modelName) {
                loadingModels.insert(modelName)
                cacheCondition.unlock()
                break
            }
            // Another thread is already parsing this exact OBJ; wait for it instead of duplicating work!
            cacheCondition.wait()
        }

        let url = Bundle.main.url(forResource: modelName, withExtension: "obj", subdirectory: "Models")
            ?? Bundle.main.url(forResource: modelName, withExtension: "obj")

        let built: SCNNode
        if let url = url {
            let asset = MDLAsset(url: url)
            asset.loadTextures()
            let container = SCNNode()
            container.name = "template_\(modelName)"
            for i in 0..<asset.count {
                let obj = asset.object(at: i)
                let scnNode = SCNNode(mdlObject: obj)
                container.addChildNode(scnNode)
            }
            built = container
        } else {
            let fallback = SCNNode()
            let box = SCNBox(width: 1.9, height: 1.3, length: 4.6, chamferRadius: 0.25)
            let mat = SCNMaterial()
            mat.name = "paint"
            mat.diffuse.contents = UIColor.systemRed
            box.materials = [mat]
            let body = SCNNode(geometry: box)
            body.position = SCNVector3(0, 0.75, 0)
            fallback.addChildNode(body)
            built = fallback
        }

        cacheCondition.lock()
        templateCache[modelName] = built
        loadingModels.remove(modelName)
        cacheCondition.broadcast()
        cacheCondition.unlock()
        return built
    }

    private func upgradePBRMaterial(
        _ mat: SCNMaterial,
        name: String,
        isPlayer: Bool,
        rimTint: UIColor?,
        brakeCollector: inout [SCNMaterial],
        paintCollector: inout [SCNMaterial]
    ) {
        mat.lightingModel = .physicallyBased
        mat.isDoubleSided = false

        if name.contains("paint") {
            // Balanced automotive clearcoat metalness so rich paint colors pop vividly in PBR!
            mat.metalness.contents = isPlayer ? 0.38 : 0.32
            mat.roughness.contents = isPlayer ? 0.24 : 0.30
            mat.clearCoat.contents = isPlayer ? 1.0 : 0.65
            mat.clearCoatRoughness.contents = 0.05
            paintCollector.append(mat)
        } else if name.contains("glass") {
            mat.diffuse.contents = UIColor(red: 0.04, green: 0.06, blue: 0.10, alpha: 1.0)
            mat.metalness.contents = 0.28
            mat.roughness.contents = 0.06
            mat.clearCoat.contents = 1.0
            // Opaque reflective dark tint on traffic cars eliminates 26x transparent overdraw!
            mat.transparency = isPlayer ? 0.84 : 1.0
        } else if name.contains("headlight") {
            mat.diffuse.contents = UIColor(red: 0.96, green: 0.98, blue: 1.0, alpha: 1.0)
            mat.emission.contents = UIColor(red: 0.94, green: 0.98, blue: 1.0, alpha: 1.0)
            mat.emission.intensity = isPlayer ? 2.2 : 1.7
            mat.roughness.contents = 0.10
        } else if name.contains("brake_light") {
            mat.diffuse.contents = UIColor(red: 0.75, green: 0.04, blue: 0.04, alpha: 1.0)
            mat.emission.contents = UIColor(red: 0.30, green: 0.01, blue: 0.01, alpha: 1.0)
            mat.emission.intensity = 0.35
            mat.roughness.contents = 0.12
            brakeCollector.append(mat)
        } else if name.contains("taillight") {
            mat.diffuse.contents = UIColor(red: 0.90, green: 0.05, blue: 0.06, alpha: 1.0)
            mat.emission.contents = UIColor(red: 1.0, green: 0.07, blue: 0.05, alpha: 1.0)
            mat.emission.intensity = isPlayer ? 2.0 : 1.65
            mat.roughness.contents = 0.12
        } else if name.contains("carbon") {
            mat.diffuse.contents = UIColor(red: 0.10, green: 0.11, blue: 0.14, alpha: 1.0)
            mat.metalness.contents = 0.26
            mat.roughness.contents = 0.28
            mat.clearCoat.contents = 0.75
        } else if name.contains("trim") || name.contains("grille") {
            mat.diffuse.contents = UIColor(red: 0.08, green: 0.085, blue: 0.10, alpha: 1.0)
            mat.metalness.contents = 0.22
            mat.roughness.contents = 0.38
        } else if name.contains("chrome") {
            mat.diffuse.contents = UIColor(red: 0.86, green: 0.88, blue: 0.92, alpha: 1.0)
            mat.metalness.contents = 0.92
            mat.roughness.contents = 0.12
        } else if name.contains("rim") {
            if let tint = rimTint {
                mat.diffuse.contents = tint
            }
            mat.metalness.contents = 0.82
            mat.roughness.contents = 0.20
        } else if name.contains("rotor") {
            mat.diffuse.contents = UIColor(red: 0.56, green: 0.58, blue: 0.62, alpha: 1.0)
            mat.metalness.contents = 0.76
            mat.roughness.contents = 0.35
        } else if name.contains("caliper") {
            mat.metalness.contents = 0.38
            mat.roughness.contents = 0.28
        } else if name.contains("tire") {
            mat.diffuse.contents = UIColor(red: 0.10, green: 0.105, blue: 0.115, alpha: 1.0)
            mat.metalness.contents = 0.02
            mat.roughness.contents = 0.82
        } else if name.contains("interior") {
            mat.diffuse.contents = UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1.0)
            mat.metalness.contents = 0.05
            mat.roughness.contents = 0.78
        }
    }

    private func makeExhaustFlameNode(isBlueAfterburner: Bool) -> SCNNode {
        let outerCone = SCNCone(topRadius: 0.005, bottomRadius: isBlueAfterburner ? 0.082 : 0.075, height: isBlueAfterburner ? 0.58 : 0.48)
        outerCone.radialSegmentCount = 10
        let outerMat = SCNMaterial()
        outerMat.lightingModel = .constant
        outerMat.diffuse.contents = isBlueAfterburner
            ? UIColor(red: 0.24, green: 0.62, blue: 1.0, alpha: 0.94)
            : UIColor(red: 1.0, green: 0.48, blue: 0.12, alpha: 0.92)
        outerMat.blendMode = .add
        outerMat.writesToDepthBuffer = false
        outerCone.materials = [outerMat]

        let innerCone = SCNCone(topRadius: 0.003, bottomRadius: 0.044, height: isBlueAfterburner ? 0.38 : 0.30)
        innerCone.radialSegmentCount = 8
        let innerMat = SCNMaterial()
        innerMat.lightingModel = .constant
        innerMat.diffuse.contents = isBlueAfterburner
            ? UIColor(red: 0.86, green: 0.96, blue: 1.0, alpha: 0.98)
            : UIColor(red: 0.55, green: 0.82, blue: 1.0, alpha: 0.95)
        innerMat.blendMode = .add
        innerMat.writesToDepthBuffer = false
        innerCone.materials = [innerMat]

        let holder = SCNNode()
        let outerNode = SCNNode(geometry: outerCone)
        outerNode.eulerAngles.x = Float.pi / 2
        outerNode.position = SCNVector3(0, 0, 0.24)
        outerNode.castsShadow = false
        holder.addChildNode(outerNode)

        let innerNode = SCNNode(geometry: innerCone)
        innerNode.eulerAngles.x = Float.pi / 2
        innerNode.position = SCNVector3(0, 0, 0.15)
        innerNode.castsShadow = false
        holder.addChildNode(innerNode)

        holder.isHidden = true
        return holder
    }

    private func makeBlinkerNode() -> SCNNode {
        let box = SCNBox(width: 0.22, height: 0.09, length: 0.06, chamferRadius: 0.02)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = UIColor(red: 1.0, green: 0.64, blue: 0.05, alpha: 1.0)
        mat.emission.contents = UIColor(red: 1.0, green: 0.64, blue: 0.05, alpha: 1.0)
        box.materials = [mat]
        let node = SCNNode(geometry: box)
        node.castsShadow = false
        node.isHidden = true
        return node
    }

    private static let contactShadowImage: UIImage = {
        let size = CGSize(width: 128, height: 256)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { ctx in
            let cg = ctx.cgContext
            cg.clear(CGRect(origin: .zero, size: size))
            let colors = [
                UIColor(white: 0.0, alpha: 0.78).cgColor,
                UIColor(white: 0.0, alpha: 0.55).cgColor,
                UIColor(white: 0.0, alpha: 0.0).cgColor
            ] as CFArray
            let locs: [CGFloat] = [0.0, 0.55, 1.0]
            if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locs) {
                cg.saveGState()
                cg.translateBy(x: size.width * 0.5, y: size.height * 0.5)
                cg.scaleBy(x: 1.0, y: size.height / size.width)
                cg.drawRadialGradient(
                    grad,
                    startCenter: .zero,
                    startRadius: 0,
                    endCenter: .zero,
                    endRadius: size.width * 0.48,
                    options: []
                )
                cg.restoreGState()
            }
        }
    }()
}
