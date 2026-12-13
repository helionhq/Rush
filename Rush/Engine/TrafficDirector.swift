import Foundation
import UIKit

enum TrafficVehicleType: String, CaseIterable {
    case sedan = "traffic_sedan"
    case coupe = "traffic_coupe"
    case suv = "traffic_suv"
    case truck = "traffic_truck"

    var halfWidth: Float {
        switch self {
        case .sedan: return 0.90
        case .coupe: return 0.91
        case .suv: return 0.94
        case .truck: return 1.08
        }
    }

    var halfLength: Float {
        switch self {
        case .sedan: return 2.28
        case .coupe: return 2.22
        case .suv: return 2.38
        case .truck: return 3.16
        }
    }

    var wheelRadius: Float {
        switch self {
        case .sedan: return 0.33
        case .coupe: return 0.34
        case .suv: return 0.38
        case .truck: return 0.44
        }
    }
}

struct TrafficCarState {
    let id: Int
    let type: TrafficVehicleType
    let paintColor: UIColor
    var laneIndex: Int
    var targetLaneIndex: Int
    var posX: Float
    var posZ: Float             // Negative = ahead of player, Positive = behind player
    var speedMPS: Float
    var visualYawRad: Float = 0.0
    var wheelSpinRad: Float = 0.0
    var laneChangeTimer: Float = 0.0
    var blinkerDirection: Int = 0 // -1 left, +1 right, 0 off
    var blinkerPhase: Float = 0.0
    var isBraking: Bool = false

    // Hit impulse when struck by player
    var hitLatVel: Float = 0.0
    var hitYawKick: Float = 0.0

    var passedPlayer: Bool = false
    var dopplerTriggered: Bool = false
    var collidedWithPlayer: Bool = false
    var crossedCollisionThreshold: Bool = false
    var startedOverlapFromBehind: Bool = false
    var closestLatGapWhilePassing: Float = 999.0
    var wasOverlappingZ: Bool = false
    var isCurrentlyOverlappingZ: Bool = false
    var passSide: Int = 0 // -1 = traffic on player's left, +1 = traffic on player's right
}

struct TrafficPassEvent {
    enum Kind {
        case cleanCut
        case closeCall
        case threadTheNeedle
        case fastFlyby
    }
    let kind: Kind
    let stereoPan: Float        // -1.0 (left) ... +1.0 (right)
    let relativeSpeedMPS: Float
    let lateralGap: Float
    let basePoints: Int
}

struct TrafficStepResult {
    var collidedCar: TrafficCarState?
    var passEvents: [TrafficPassEvent] = []
    var dopplerWhooshes: [(pan: Float, relSpeed: Float)] = []
    var spawnedCars: [TrafficCarState] = []
    var removedCarIDs: [Int] = []
    var hasCarAheadSoon: Bool = false
    var isInOpenSprint: Bool = false
}

final class TrafficDirector {
    private(set) var cars: [TrafficCarState] = []
    private var nextCarID: Int = 1

    private var mode: TrafficMode = .balanced
    private var distanceUntilNextWave: Float = 150.0
    private var lastOpenLane: Int = 1

    // Time-based rhythmic pacing (Sprint Patch <-> Weave Cluster)
    private enum PacingPhase {
        case sprintPatch
        case weaveCluster
    }
    private var pacingPhase: PacingPhase = .sprintPatch
    private var phaseTimeRemaining: Float = 4.0

    // Thread-the-needle tracking (works for BOTH classic 2-lane-apart splits AND rapid slaloms!)
    private var lastLeftPassTime: TimeInterval = -10.0
    private var lastLeftPassGap: Float = 99.0
    private var lastRightPassTime: TimeInterval = -10.0
    private var lastRightPassGap: Float = 99.0
    private var elapsedTime: TimeInterval = 0.0

    // Realistic highway traffic paint palette
    private static let trafficPalette: [UIColor] = [
        UIColor(red: 0.88, green: 0.89, blue: 0.91, alpha: 1.0),
        UIColor(red: 0.68, green: 0.71, blue: 0.75, alpha: 1.0),
        UIColor(red: 0.28, green: 0.30, blue: 0.35, alpha: 1.0),
        UIColor(red: 0.14, green: 0.15, blue: 0.19, alpha: 1.0),
        UIColor(red: 0.14, green: 0.26, blue: 0.50, alpha: 1.0),
        UIColor(red: 0.66, green: 0.13, blue: 0.16, alpha: 1.0),
        UIColor(red: 0.18, green: 0.40, blue: 0.32, alpha: 1.0),
        UIColor(red: 0.62, green: 0.52, blue: 0.40, alpha: 1.0),
        UIColor(red: 0.20, green: 0.48, blue: 0.72, alpha: 1.0)
    ]

    private static let truckPalette: [UIColor] = [
        UIColor(red: 0.90, green: 0.91, blue: 0.93, alpha: 1.0),
        UIColor(red: 0.82, green: 0.84, blue: 0.87, alpha: 1.0),
        UIColor(red: 0.24, green: 0.34, blue: 0.48, alpha: 1.0)
    ]

    func reset(mode: TrafficMode) -> [Int] {
        let oldIDs = cars.map(\.id)
        cars.removeAll()
        self.mode = mode
        self.elapsedTime = 0.0
        self.lastLeftPassTime = -10.0
        self.lastRightPassTime = -10.0
        self.lastLeftPassGap = 99.0
        self.lastRightPassGap = 99.0
        self.lastOpenLane = 1
        self.pacingPhase = .sprintPatch

        switch mode {
        case .light:
            self.distanceUntilNextWave = 160.0
            self.phaseTimeRemaining = 6.5
        case .balanced:
            self.distanceUntilNextWave = 135.0
            self.phaseTimeRemaining = 3.5
        case .heavy:
            self.distanceUntilNextWave = 90.0
            self.phaseTimeRemaining = 1.8
        }
        return oldIDs
    }

    func prewarmInitialTraffic(mode: TrafficMode) -> [TrafficCarState] {
        _ = reset(mode: mode)
        var spawned: [TrafficCarState] = []
        let initialZones: [Float]
        switch mode {
        case .light:    initialZones = [-210.0, -330.0]
        case .balanced: initialZones = [-175.0, -255.0, -335.0]
        case .heavy:    initialZones = [-145.0, -210.0, -275.0, -340.0]
        }
        for z in initialZones {
            let wave = spawnWave(atBaseZ: z, playerSpeedMPS: 55.0, forceSparse: mode == .light)
            spawned.append(contentsOf: wave)
        }
        return spawned
    }

    func step(
        dt rawDt: Float,
        playerX: Float,
        playerSpeedMPS: Float,
        playerCar: CarSpec,
        playerInvulnerable: Bool,
        playerOnShoulder: Bool
    ) -> TrafficStepResult {
        let dt = min(max(rawDt, 0.001), 0.05)
        elapsedTime += TimeInterval(dt)

        var result = TrafficStepResult()
        result.isInOpenSprint = (pacingPhase == .sprintPatch)
        let travelStep = max(playerSpeedMPS, 12.0) * dt

        // 1. Time-based rhythmic pacing (keeps Sprint Patches truly open at ANY speed!)
        phaseTimeRemaining -= dt
        if phaseTimeRemaining <= 0 {
            advancePacingPhase()
        }

        // 2. Spawn new formation-locked waves ahead
        distanceUntilNextWave = max(0, distanceUntilNextWave - travelStep)
        let maxActiveCars: Int
        switch mode {
        case .light:    maxActiveCars = 10
        case .balanced: maxActiveCars = 20
        case .heavy:    maxActiveCars = Int(18 + min(14, playerSpeedMPS / 6.0))
        }

        if distanceUntilNextWave <= 0 && cars.count < maxActiveCars {
            let spawnZ: Float = -320.0 - Float.random(in: 0...25.0)
            let forceSparse = (pacingPhase == .sprintPatch)
            let newCars = spawnWave(atBaseZ: spawnZ, playerSpeedMPS: max(playerSpeedMPS, 40.0), forceSparse: forceSparse)
            result.spawnedCars.append(contentsOf: newCars)
            distanceUntilNextWave = nextWaveSpacing(playerSpeedMPS: playerSpeedMPS)
        }

        // 3. Move traffic, enforce safe headway (with real brake lights!), handle TTA-gated lane changes
        for i in cars.indices {
            let relVel = playerSpeedMPS - cars[i].speedMPS
            cars[i].posZ += relVel * dt
            cars[i].wheelSpinRad += (cars[i].speedMPS / cars[i].type.wheelRadius) * dt

            // Apply knockback drift if this traffic car was recently struck
            if abs(cars[i].hitLatVel) > 0.05 || abs(cars[i].hitYawKick) > 0.005 {
                cars[i].posX += cars[i].hitLatVel * dt
                cars[i].posX = min(max(cars[i].posX, -HighwayLayout.shoulderStartX), HighwayLayout.shoulderStartX)
                cars[i].hitLatVel *= exp(-dt * 4.0)
                cars[i].hitYawKick *= exp(-dt * 4.5)
            }

            // Headway braking (matches BOTH laneIndex & targetLaneIndex so merging cars never overlap!)
            var braking = false
            if let leadIdx = closestCarAheadInLane(forIndex: i) {
                let gap = (cars[i].posZ - cars[i].type.halfLength) - (cars[leadIdx].posZ + cars[leadIdx].type.halfLength)
                let desiredGap: Float = 15.0
                if gap < desiredGap {
                    let targetSpeed = min(cars[i].speedMPS, cars[leadIdx].speedMPS * 0.94)
                    if cars[i].speedMPS - targetSpeed > 1.2 {
                        braking = true
                    }
                    cars[i].speedMPS += (targetSpeed - cars[i].speedMPS) * (1.0 - exp(-6.5 * dt))
                }
            }
            cars[i].isBraking = braking

            // TTA-gated telegraphed lane changes (guaranteed complete well before player arrives!)
            updateLaneChange(forIndex: i, dt: dt, playerSpeedMPS: playerSpeedMPS)

            // Check if any car is ahead within 155m (pauses combo decay during empty sprint patches!)
            if cars[i].posZ < 0 && cars[i].posZ > -155.0 {
                result.hasCarAheadSoon = true
            }
        }

        // 4. Anticipatory Doppler, Collision & Clean-Cut / Close-Call / Thread-the-Needle Detection
        let playerHalfW = playerCar.hitboxHalfWidth
        let playerHalfL = playerCar.hitboxHalfLength

        for i in cars.indices {
            let car = cars[i]
            let relSpeed = playerSpeedMPS - car.speedMPS
            let latCenterDist = abs(playerX - car.posX)
            let latGap = latCenterDist - (playerHalfW + car.type.halfWidth)

            // Anticipatory Doppler whoosh trigger ~0.12s BEFORE arriving alongside so peak hits right at mirror!
            if !cars[i].dopplerTriggered && relSpeed > 18.0 && latGap < 3.8 && latGap > -0.1 {
                let triggerZ = -relSpeed * 0.12
                if car.posZ >= triggerZ && car.posZ < 2.0 {
                    cars[i].dopplerTriggered = true
                    let side: Float = (car.posX < playerX) ? -1.0 : 1.0
                    let pan = side * min(1.0, max(0.35, 1.0 - max(0, latGap) * 0.18))
                    result.dopplerWhooshes.append((pan: pan, relSpeed: relSpeed))
                }
            }

            let zOverlap = abs(car.posZ) < (playerHalfL + car.type.halfLength - 0.16)

            if zOverlap {
                // Classify rear approaches on overlap entry and preserve exemption until full separation!
                if !cars[i].isCurrentlyOverlappingZ {
                    cars[i].isCurrentlyOverlappingZ = true
                    cars[i].startedOverlapFromBehind = (car.posZ > 0.0 && car.speedMPS > playerSpeedMPS)
                }
                cars[i].wasOverlappingZ = true
                if latGap < cars[i].closestLatGapWhilePassing {
                    cars[i].closestLatGapWhilePassing = latGap
                    cars[i].passSide = (car.posX < playerX) ? -1 : 1
                }

                // Always mark body-overlapping passes as unscorable even while invulnerable!
                if latGap < -0.06 {
                    cars[i].crossedCollisionThreshold = true
                    if !cars[i].collidedWithPlayer && !playerInvulnerable && !cars[i].startedOverlapFromBehind {
                        cars[i].collidedWithPlayer = true
                        cars[i].passedPlayer = true
                        let shoveDir: Float = (car.posX >= playerX) ? 1.0 : -1.0
                        cars[i].hitLatVel = shoveDir * 4.5
                        cars[i].hitYawKick = shoveDir * 0.24
                        cars[i].speedMPS = max(12.0, cars[i].speedMPS - 5.5)
                        result.collidedCar = cars[i]
                    }
                }
            } else {
                if cars[i].isCurrentlyOverlappingZ {
                    cars[i].isCurrentlyOverlappingZ = false
                    cars[i].startedOverlapFromBehind = false
                }
                if !cars[i].passedPlayer && car.posZ > (playerHalfL + car.type.halfLength * 0.35) {
                    cars[i].passedPlayer = true
                    // Anti-shoulder-farming & exclude any pass that crossed the collision threshold!
                    if !cars[i].collidedWithPlayer && !cars[i].crossedCollisionThreshold && cars[i].wasOverlappingZ && !playerOnShoulder {
                        let minGap = max(0.0, cars[i].closestLatGapWhilePassing)
                        let pan: Float = Float(cars[i].passSide) * min(1.0, max(0.35, 1.0 - minGap * 0.18))

                        if playerSpeedMPS >= 30.0 && relSpeed >= 7.0 {
                            if minGap < 0.65 {
                                recordSidePass(side: cars[i].passSide, gap: minGap, result: &result, pan: pan, relSpeed: relSpeed, kind: .closeCall)
                            } else if minGap < 1.55 {
                                recordSidePass(side: cars[i].passSide, gap: minGap, result: &result, pan: pan, relSpeed: relSpeed, kind: .cleanCut)
                            } else if minGap < 2.38 {
                                checkClassicThreadTheNeedle(side: cars[i].passSide, gap: minGap, result: &result, relSpeed: relSpeed)
                            }
                        }
                    }
                }
            }
        }

        // 5. Despawn cars behind camera or far ahead
        var kept: [TrafficCarState] = []
        kept.reserveCapacity(cars.count)
        for car in cars {
            if car.posZ > 36.0 || car.posZ < -430.0 {
                result.removedCarIDs.append(car.id)
            } else {
                kept.append(car)
            }
        }
        cars = kept

        return result
    }

    private func checkClassicThreadTheNeedle(
        side: Int,
        gap: Float,
        result: inout TrafficStepResult,
        relSpeed: Float
    ) {
        let now = elapsedTime
        let threadWindow: TimeInterval = 0.50
        if side < 0 {
            if (now - lastRightPassTime) <= threadWindow && lastRightPassGap < 2.38 {
                lastRightPassTime = -10.0
                result.passEvents.append(
                    TrafficPassEvent(kind: .threadTheNeedle, stereoPan: 0.0, relativeSpeedMPS: relSpeed, lateralGap: min(gap, lastRightPassGap), basePoints: 1000)
                )
            }
            lastLeftPassTime = now
            lastLeftPassGap = gap
        } else {
            if (now - lastLeftPassTime) <= threadWindow && lastLeftPassGap < 2.38 {
                lastLeftPassTime = -10.0
                result.passEvents.append(
                    TrafficPassEvent(kind: .threadTheNeedle, stereoPan: 0.0, relativeSpeedMPS: relSpeed, lateralGap: min(gap, lastLeftPassGap), basePoints: 1000)
                )
            }
            lastRightPassTime = now
            lastRightPassGap = gap
        }
    }

    private func recordSidePass(
        side: Int,
        gap: Float,
        result: inout TrafficStepResult,
        pan: Float,
        relSpeed: Float,
        kind: TrafficPassEvent.Kind
    ) {
        let now = elapsedTime
        let threadWindow: TimeInterval = 0.50
        var isThread = false

        if side < 0 {
            if (now - lastRightPassTime) <= threadWindow && lastRightPassGap < 2.38 {
                isThread = true
                lastRightPassTime = -10.0
            }
            lastLeftPassTime = now
            lastLeftPassGap = gap
        } else {
            if (now - lastLeftPassTime) <= threadWindow && lastLeftPassGap < 2.38 {
                isThread = true
                lastLeftPassTime = -10.0
            }
            lastRightPassTime = now
            lastRightPassGap = gap
        }

        if isThread {
            result.passEvents.append(
                TrafficPassEvent(kind: .threadTheNeedle, stereoPan: 0.0, relativeSpeedMPS: relSpeed, lateralGap: gap, basePoints: 1000)
            )
        } else if kind == .closeCall {
            result.passEvents.append(
                TrafficPassEvent(kind: .closeCall, stereoPan: pan, relativeSpeedMPS: relSpeed, lateralGap: gap, basePoints: 500)
            )
        } else {
            result.passEvents.append(
                TrafficPassEvent(kind: .cleanCut, stereoPan: pan, relativeSpeedMPS: relSpeed, lateralGap: gap, basePoints: 250)
            )
        }
    }

    private func advancePacingPhase() {
        switch mode {
        case .light:
            if pacingPhase == .sprintPatch {
                pacingPhase = .weaveCluster
                phaseTimeRemaining = Float.random(in: 3.0...4.5)
            } else {
                pacingPhase = .sprintPatch
                phaseTimeRemaining = Float.random(in: 6.5...9.5)
            }
        case .balanced:
            // Signature RUSH rhythm: truly open 3.8–5.4s full-throttle sprints alternating with 5.5–7.5s weave clusters!
            if pacingPhase == .sprintPatch {
                pacingPhase = .weaveCluster
                phaseTimeRemaining = Float.random(in: 5.5...7.5)
            } else {
                pacingPhase = .sprintPatch
                phaseTimeRemaining = Float.random(in: 3.8...5.4)
            }
        case .heavy:
            if pacingPhase == .sprintPatch {
                pacingPhase = .weaveCluster
                phaseTimeRemaining = Float.random(in: 7.0...10.0)
            } else {
                pacingPhase = .sprintPatch
                phaseTimeRemaining = Float.random(in: 1.5...2.4)
            }
        }
    }

    private func nextWaveSpacing(playerSpeedMPS: Float) -> Float {
        let speedBonus = max(0, (playerSpeedMPS - 45.0) * 0.48)
        switch (mode, pacingPhase) {
        case (.light, .sprintPatch):
            return Float.random(in: 180...270) + speedBonus * 1.2
        case (.light, .weaveCluster):
            return Float.random(in: 105...150) + speedBonus * 0.9
        case (.balanced, .sprintPatch):
            // Genuinely open highway stretch to drop the hammer and hit 330+ km/h!
            return Float.random(in: 185...265) + speedBonus * 1.15
        case (.balanced, .weaveCluster):
            return Float.random(in: 66...96) + speedBonus * 0.72
        case (.heavy, .sprintPatch):
            return Float.random(in: 85...120) + speedBonus * 0.75
        case (.heavy, .weaveCluster):
            return Float.random(in: 48...74) + speedBonus * 0.58
        }
    }

    private func spawnWave(atBaseZ baseZ: Float, playerSpeedMPS: Float, forceSparse: Bool) -> [TrafficCarState] {
        // In weave clusters, restrict corridor jumps to <= 1 lane (always cleanly weaveable at 340 km/h!)
        let maxJump = (pacingPhase == .weaveCluster) ? 1 : 2
        let candidateOpenLanes = (0..<HighwayLayout.laneCount).filter { abs($0 - lastOpenLane) <= maxJump }
        let openLane = candidateOpenLanes.randomElement() ?? Int.random(in: 0..<HighwayLayout.laneCount)

        // Dynamic arrival-time (TTA) validation against actual furthest-ahead active car at CURRENT player speed!
        let clusterKmh: Float = Float.random(in: 102...126)
        let clusterSpeedMPS = clusterKmh / 3.6
        let closingSpeed = max(playerSpeedMPS - clusterSpeedMPS, 10.0)
        let newWaveTTA = -baseZ / closingSpeed
        let lanesToMove = abs(openLane - lastOpenLane)
        let minTimeNeeded: Float = Float(lanesToMove) * 0.42 + 0.32

        if let furthestAheadCar = cars.filter({ $0.posZ < 0 }).min(by: { $0.posZ < $1.posZ }) {
            let prevClosing = max(playerSpeedMPS - furthestAheadCar.speedMPS, 10.0)
            let prevLiveTTA = -furthestAheadCar.posZ / prevClosing
            if (newWaveTTA - prevLiveTTA) < minTimeNeeded {
                return []
            }
        }

        let count: Int
        if forceSparse {
            switch mode {
            case .light:    count = Float.random(in: 0...1) < 0.45 ? 1 : 0
            case .balanced: count = Float.random(in: 0...1) < 0.55 ? 1 : 0  // Truly open sprint patches!
            case .heavy:    count = Int.random(in: 1...2)
            }
        } else {
            switch mode {
            case .light:    count = Int.random(in: 1...2)
            case .balanced: count = Float.random(in: 0...1) < 0.54 ? 3 : 2
            case .heavy:    count = Float.random(in: 0...1) < 0.72 ? 3 : 2
            }
        }
        guard count > 0 else { return [] }

        var availableLanes = (0..<HighwayLayout.laneCount).filter { $0 != openLane }
        availableLanes.shuffle()
        let chosenLanes = Array(availableLanes.prefix(count))

        let sameLaneClearance: Float = 30.0 + max(0, playerSpeedMPS - 40.0) * 0.25
        let wallWindowZ: Float = 26.0 + max(0, playerSpeedMPS - 40.0) * 0.28

        var spawned: [TrafficCarState] = []

        for (idx, lane) in chosenLanes.enumerated() {
            // Bounded stagger (±11m max) so formations stay tight and never bleed into adjacent waves
            let stagger = (idx == 0) ? 0.0 : Float.random(in: -11.0...11.0)
            let z = baseZ + stagger

            if !isLaneClear(lane: lane, nearZ: z, clearance: sameLaneClearance) {
                continue
            }
            if !isLaneClear(lane: openLane, nearZ: z, clearance: wallWindowZ) {
                continue
            }

            let type = pickVehicleType(forLane: lane)
            // Formation-locked cluster speed (keeps subtle left-is-faster flavor WITHOUT dissolving gates before arrival!)
            let speed: Float
            if forceSparse {
                speed = soloLaneSpeedMPS(lane: lane, type: type)
            } else {
                let laneDelta = Float(3 - lane) * 2.2 + Float.random(in: -1.4...1.4)
                let capKmh: Float = (type == .truck) ? 104.0 : 148.0
                speed = min(clusterKmh + laneDelta, capKmh) / 3.6
            }

            let color = (type == .truck)
                ? (Self.truckPalette.randomElement() ?? .white)
                : (Self.trafficPalette.randomElement() ?? .gray)

            let state = TrafficCarState(
                id: nextCarID,
                type: type,
                paintColor: color,
                laneIndex: lane,
                targetLaneIndex: lane,
                posX: HighwayLayout.laneCenters[lane],
                posZ: z,
                speedMPS: speed
            )
            nextCarID += 1
            cars.append(state)
            spawned.append(state)
        }

        if !spawned.isEmpty {
            lastOpenLane = openLane
        }

        return spawned
    }

    private func isLaneClear(lane: Int, nearZ z: Float, clearance: Float) -> Bool {
        for c in cars {
            if c.laneIndex == lane || c.targetLaneIndex == lane {
                if abs(c.posZ - z) < clearance {
                    return false
                }
            }
        }
        return true
    }

    private func pickVehicleType(forLane lane: Int) -> TrafficVehicleType {
        let r = Float.random(in: 0...1)
        if lane == 3 {
            if r < 0.28 { return .truck }
            if r < 0.62 { return .suv }
            return .sedan
        } else if lane == 2 {
            if r < 0.10 { return .truck }
            if r < 0.46 { return .suv }
            if r < 0.82 { return .sedan }
            return .coupe
        } else if lane == 1 {
            if r < 0.38 { return .coupe }
            if r < 0.78 { return .sedan }
            return .suv
        } else {
            if r < 0.52 { return .coupe }
            if r < 0.86 { return .sedan }
            return .suv
        }
    }

    private func soloLaneSpeedMPS(lane: Int, type: TrafficVehicleType) -> Float {
        let baseKmh: Float
        switch lane {
        case 0: baseKmh = Float.random(in: 128...152)
        case 1: baseKmh = Float.random(in: 112...134)
        case 2: baseKmh = Float.random(in: 98...118)
        default: baseKmh = Float.random(in: 86...104)
        }
        let typeCap: Float = (type == .truck) ? 100.0 : 158.0
        return min(baseKmh, typeCap) / 3.6
    }

    private func closestCarAheadInLane(forIndex idx: Int) -> Int? {
        let me = cars[idx]
        var bestIdx: Int?
        var bestDist: Float = 999.0
        for j in cars.indices where j != idx {
            let sharesLane = (cars[j].laneIndex == me.laneIndex)
                || (cars[j].targetLaneIndex == me.laneIndex)
                || (cars[j].laneIndex == me.targetLaneIndex)
            if sharesLane && cars[j].posZ < me.posZ {
                let d = me.posZ - cars[j].posZ
                if d < bestDist {
                    bestDist = d
                    bestIdx = j
                }
            }
        }
        return bestIdx
    }

    private func updateLaneChange(forIndex i: Int, dt: Float, playerSpeedMPS: Float) {
        if cars[i].targetLaneIndex != cars[i].laneIndex {
            cars[i].blinkerPhase += dt * 5.2
            cars[i].laneChangeTimer -= dt
            if cars[i].laneChangeTimer <= 0 {
                let targetX = HighwayLayout.laneCenters[cars[i].targetLaneIndex]
                let diff = targetX - cars[i].posX
                let step = min(abs(diff), 2.55 * dt) * (diff >= 0 ? 1.0 : -1.0)
                cars[i].posX += step
                cars[i].visualYawRad = -step / max(dt, 0.001) * 0.032 + cars[i].hitYawKick
                if abs(targetX - cars[i].posX) < 0.04 {
                    cars[i].posX = targetX
                    cars[i].laneIndex = cars[i].targetLaneIndex
                    cars[i].blinkerDirection = 0
                    cars[i].visualYawRad = cars[i].hitYawKick
                }
            }
            return
        }

        cars[i].visualYawRad = cars[i].visualYawRad * exp(-dt * 10.0) + cars[i].hitYawKick * 0.2

        // TTA-gated lane changes: must complete blinker (1.45s) + shift (1.47s) + 1.3s safety buffer BEFORE player arrives!
        guard cars[i].type != .truck, cars[i].posZ < -120.0, cars[i].posZ > -280.0 else { return }
        let closing = max(playerSpeedMPS - cars[i].speedMPS, 4.0)
        guard (-cars[i].posZ / closing) > (1.45 + 1.47 + 1.30) else { return }

        let changeRate: Float
        switch mode {
        case .light:    changeRate = 0.015
        case .balanced: changeRate = 0.045
        case .heavy:    changeRate = 0.070
        }
        guard Float.random(in: 0...1) < changeRate * dt else { return }

        let dir = Bool.random() ? 1 : -1
        let candidate = cars[i].laneIndex + dir
        guard candidate >= 0 && candidate < HighwayLayout.laneCount else { return }

        let z = cars[i].posZ
        guard isLaneClear(lane: candidate, nearZ: z, clearance: 36.0) else { return }
        var occupiedAfterShift = Set<Int>([candidate])
        for (j, other) in cars.enumerated() where j != i {
            if abs(other.posZ - z) < 34.0 {
                occupiedAfterShift.insert(other.laneIndex)
                occupiedAfterShift.insert(other.targetLaneIndex)
            }
        }
        if occupiedAfterShift.count >= HighwayLayout.laneCount { return }

        cars[i].targetLaneIndex = candidate
        cars[i].blinkerDirection = dir
        cars[i].laneChangeTimer = 1.45
    }
}
