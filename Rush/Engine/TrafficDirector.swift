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

    var mass: Float {
        switch self {
        case .coupe: return 0.95
        case .sedan: return 1.05
        case .suv: return 1.42
        case .truck: return 2.45
        }
    }
}

struct CollisionImpactInfo {
    let car: TrafficCarState
    let contactX: Float
    let contactZ: Float
    let overlapRatio: Float      // 0.08 (sideswipe) ... 1.0 (square rear-end)
    let relativeSpeedMPS: Float
    let trafficMass: Float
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

    // Real collision physics state when struck by player (spin-out, skid, bounce, roll/pitch!)
    var isWrecked: Bool = false
    var wreckTimer: Float = 0.0
    var hitLatVel: Float = 0.0
    var hitYawAngle: Float = 0.0
    var hitYawVel: Float = 0.0
    var hitRollRad: Float = 0.0
    var hitRollVel: Float = 0.0
    var hitPitchRad: Float = 0.0
    var hitPitchVel: Float = 0.0
    var hitBounceY: Float = 0.0
    var hitVelY: Float = 0.0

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
    var collisionImpact: CollisionImpactInfo?
    var secondarySparkPoints: [(x: Float, y: Float, z: Float)] = []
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
            // Previously RUSH: signature sprints + clean cuts
            self.distanceUntilNextWave = 135.0
            self.phaseTimeRemaining = 3.5
        case .balanced:
            // Previously HEAVY: dense packs + fast weaving
            self.distanceUntilNextWave = 90.0
            self.phaseTimeRemaining = 1.8
        case .heavy:
            // NEW HEAVY: maximum expressway density with guaranteed passable lane
            self.distanceUntilNextWave = 58.0
            self.phaseTimeRemaining = 1.0
        }
        return oldIDs
    }

    func prewarmInitialTraffic(mode: TrafficMode) -> [TrafficCarState] {
        _ = reset(mode: mode)
        var spawned: [TrafficCarState] = []
        let initialZones: [Float]
        switch mode {
        case .light:    initialZones = [-175.0, -255.0, -335.0]
        case .balanced: initialZones = [-145.0, -210.0, -275.0, -340.0]
        case .heavy:    initialZones = [-130.0, -182.0, -236.0, -290.0, -348.0]
        }
        for z in initialZones {
            let wave = spawnWave(atBaseZ: z, playerSpeedMPS: 55.0, forceSparse: false)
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

        // 2. Spawn new formation-locked waves ahead (horizon scales dynamically up to 600 km/h!)
        distanceUntilNextWave = max(0, distanceUntilNextWave - travelStep)
        let maxActiveCars: Int
        switch mode {
        case .light:    maxActiveCars = 20
        case .balanced: maxActiveCars = Int(18 + min(18, playerSpeedMPS / 6.0))
        case .heavy:    maxActiveCars = Int(28 + min(18, playerSpeedMPS / 5.2))
        }

        if distanceUntilNextWave <= 0 && cars.count < maxActiveCars {
            let highSpeedHorizon = min(135.0, max(0.0, (playerSpeedMPS - 90.0) * 1.75))
            let spawnZ: Float = -320.0 - highSpeedHorizon - Float.random(in: 0...25.0)
            let forceSparse = (pacingPhase == .sprintPatch)
            let newCars = spawnWave(atBaseZ: spawnZ, playerSpeedMPS: max(playerSpeedMPS, 40.0), forceSparse: forceSparse)
            result.spawnedCars.append(contentsOf: newCars)
            distanceUntilNextWave = nextWaveSpacing(playerSpeedMPS: playerSpeedMPS)
        }

        // 3. Move traffic, step wreck/spin-out physics, enforce safe headway, handle TTA-gated lane changes
        for i in cars.indices {
            if cars[i].isWrecked {
                cars[i].wreckTimer += dt
                cars[i].blinkerDirection = 2 // Hazard flashers!
                cars[i].blinkerPhase += dt * 7.5
                cars[i].isBraking = true

                // Tire skid deceleration increases dramatically when car slides sideways!
                let sidewaysFactor = abs(sin(cars[i].hitYawAngle))
                let skidDecel: Float = 9.5 + sidewaysFactor * 16.5
                cars[i].speedMPS = max(0.0, cars[i].speedMPS - skidDecel * dt)

                let relVel = playerSpeedMPS - cars[i].speedMPS
                cars[i].posZ += relVel * dt
                cars[i].wheelSpinRad += (cars[i].speedMPS / cars[i].type.wheelRadius) * dt * max(0.15, 1.0 - sidewaysFactor * 0.85)

                // Lateral slide + angular spin integration with realistic tire friction damping
                cars[i].posX += cars[i].hitLatVel * dt
                cars[i].hitLatVel *= exp(-dt * (1.85 + sidewaysFactor * 0.9))
                cars[i].hitYawAngle += cars[i].hitYawVel * dt
                cars[i].hitYawVel *= exp(-dt * 1.95)
                cars[i].visualYawRad = cars[i].hitYawAngle

                // Spring-damper suspension roll & pitch response
                let rollForce = -cars[i].hitRollRad * 42.0 - cars[i].hitRollVel * 5.8
                cars[i].hitRollVel += rollForce * dt
                cars[i].hitRollRad += cars[i].hitRollVel * dt

                let pitchForce = -cars[i].hitPitchRad * 48.0 - cars[i].hitPitchVel * 6.5
                cars[i].hitPitchVel += pitchForce * dt
                cars[i].hitPitchRad += cars[i].hitPitchVel * dt

                // Vertical suspension hop & settle
                if cars[i].hitBounceY > 0.0 || cars[i].hitVelY != 0.0 {
                    cars[i].hitVelY -= 18.0 * dt
                    cars[i].hitBounceY += cars[i].hitVelY * dt
                    if cars[i].hitBounceY <= 0.0 {
                        cars[i].hitBounceY = 0.0
                        if abs(cars[i].hitVelY) > 0.45 {
                            cars[i].hitVelY = -cars[i].hitVelY * 0.25
                        } else {
                            cars[i].hitVelY = 0.0
                        }
                    }
                }

                // Jersey barrier wall ricochet + sparks! Use rotated half-width so sideways wrecks never clip through the wall.
                let effHalfW = rotatedHalfWidth(for: cars[i])
                let wallLim = max(0.5, HighwayLayout.barrierInnerFaceX - effHalfW - 0.06)
                if cars[i].posX > wallLim {
                    cars[i].posX = wallLim
                    if cars[i].hitLatVel > 1.8 {
                        result.secondarySparkPoints.append((x: HighwayLayout.barrierInnerFaceX - 0.1, y: 0.65, z: cars[i].posZ))
                        cars[i].hitLatVel = -cars[i].hitLatVel * 0.46
                        cars[i].hitYawVel = -cars[i].hitYawVel * 0.45 - 1.5
                        cars[i].hitRollVel += 2.8
                    } else {
                        cars[i].hitLatVel = min(0, cars[i].hitLatVel)
                    }
                } else if cars[i].posX < -wallLim {
                    cars[i].posX = -wallLim
                    if cars[i].hitLatVel < -1.8 {
                        result.secondarySparkPoints.append((x: -HighwayLayout.barrierInnerFaceX + 0.1, y: 0.65, z: cars[i].posZ))
                        cars[i].hitLatVel = -cars[i].hitLatVel * 0.46
                        cars[i].hitYawVel = -cars[i].hitYawVel * 0.45 + 1.5
                        cars[i].hitRollVel -= 2.8
                    } else {
                        cars[i].hitLatVel = max(0, cars[i].hitLatVel)
                    }
                }

                // Secondary traffic-to-traffic bump using rotated 2D OBB footprint so sideways wrecks trigger accurate contacts!
                let effHalfL = rotatedHalfLength(for: cars[i])
                for j in cars.indices where j != i && !cars[j].isWrecked {
                    let otherHalfW = rotatedHalfWidth(for: cars[j])
                    let otherHalfL = rotatedHalfLength(for: cars[j])
                    let dz = abs(cars[i].posZ - cars[j].posZ)
                    let dx = cars[j].posX - cars[i].posX
                    // Fast rotated AABB broadphase followed by exact 2D OBB SAT check
                    if dz < (effHalfL + otherHalfL - 0.20)
                        && abs(dx) < (effHalfW + otherHalfW - 0.12)
                        && obbOverlaps(
                            ax: cars[i].posX, az: cars[i].posZ, ahw: cars[i].type.halfWidth - 0.06, ahl: cars[i].type.halfLength - 0.10, aYaw: cars[i].visualYawRad,
                            bx: cars[j].posX, bz: cars[j].posZ, bhw: cars[j].type.halfWidth - 0.06, bhl: cars[j].type.halfLength - 0.10, bYaw: cars[j].visualYawRad
                        )
                    {
                        let pushDir: Float = (dx >= 0) ? 1.0 : -1.0
                        cars[j].isWrecked = true
                        // Do NOT set collidedWithPlayer here: player has not struck cars[j], so it stays collidable after invulnerability ends!
                        cars[j].passedPlayer = true
                        cars[j].hitYawAngle = cars[j].visualYawRad
                        cars[j].hitLatVel = pushDir * max(5.5, abs(cars[i].hitLatVel) * 0.72)
                        cars[j].hitYawVel = pushDir * Float.random(in: 2.2...4.2)
                        cars[j].hitRollVel = -pushDir * 2.4
                        cars[j].speedMPS = max(10.0, cars[j].speedMPS + (cars[i].speedMPS - cars[j].speedMPS) * 0.45)
                        cars[i].hitLatVel = -pushDir * max(2.2, abs(cars[i].hitLatVel) * 0.35)
                        result.secondarySparkPoints.append((x: (cars[i].posX + cars[j].posX) * 0.5, y: 0.68, z: (cars[i].posZ + cars[j].posZ) * 0.5))
                    }
                }
                continue
            }

            let relVel = playerSpeedMPS - cars[i].speedMPS
            cars[i].posZ += relVel * dt
            cars[i].wheelSpinRad += (cars[i].speedMPS / cars[i].type.wheelRadius) * dt

            // Headway braking (matches BOTH laneIndex & targetLaneIndex, plus spatial occupancy for wrecks!)
            var braking = false
            if let leadIdx = closestCarAheadInLane(forIndex: i) {
                let leadHalfL = rotatedHalfLength(for: cars[leadIdx])
                let gap = (cars[i].posZ - cars[i].type.halfLength) - (cars[leadIdx].posZ + leadHalfL)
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

        // Continuous Anti-Wall Deconfliction: guarantees at least ONE clean passable lane ALWAYS stays open!
        preventFourLaneWalls(dt: dt, playerSpeedMPS: playerSpeedMPS)

        // 4. Anticipatory Doppler, Collision & Clean-Cut / Close-Call / Thread-the-Needle Detection
        let playerHalfW = playerCar.hitboxHalfWidth
        let playerHalfL = playerCar.hitboxHalfLength

        for i in cars.indices {
            let car = cars[i]
            let relSpeed = playerSpeedMPS - car.speedMPS
            let carHalfW = rotatedHalfWidth(for: car)
            let carHalfL = rotatedHalfLength(for: car)
            let latCenterDist = abs(playerX - car.posX)
            let latGap = latCenterDist - (playerHalfW + carHalfW)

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

            let zOverlap = abs(car.posZ) < (playerHalfL + carHalfL - 0.16)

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

                // Exact rotated OBB overlap check when a traffic car is visibly turned/spinning;
                // preserves crisp standard lateral threshold for straight-ahead traffic.
                let isCollidingBody: Bool
                if latGap < -0.06 {
                    if abs(car.visualYawRad) > 0.08 {
                        isCollidingBody = obbOverlaps(
                            ax: playerX, az: 0.0, ahw: playerHalfW - 0.03, ahl: playerHalfL - 0.08, aYaw: 0.0,
                            bx: car.posX, bz: car.posZ, bhw: car.type.halfWidth - 0.03, bhl: car.type.halfLength - 0.08, bYaw: car.visualYawRad
                        )
                    } else {
                        isCollidingBody = true
                    }
                } else {
                    isCollidingBody = false
                }

                // Always mark body-overlapping passes as unscorable even while invulnerable!
                if isCollidingBody {
                    cars[i].crossedCollisionThreshold = true
                    if !cars[i].collidedWithPlayer && !playerInvulnerable && !cars[i].startedOverlapFromBehind {
                        cars[i].collidedWithPlayer = true
                        cars[i].passedPlayer = true
                        cars[i].isWrecked = true
                        cars[i].isBraking = true
                        cars[i].blinkerDirection = 2
                        cars[i].hitYawAngle = cars[i].visualYawRad

                        let latDiff = car.posX - playerX
                        let shoveDir: Float = (latDiff >= 0) ? 1.0 : -1.0
                        let combinedW = playerHalfW + carHalfW
                        let overlapRatio = min(1.0, max(0.08, 1.0 - abs(latDiff) / max(combinedW, 0.1)))
                        let closing = max(relSpeed, 8.0)
                        let mass = car.type.mass

                        // Real forward shunt momentum transfer (rear-ending launches traffic car forward before it skids out!)
                        let forwardImpulse = (closing * (0.46 + 0.44 * overlapRatio)) / mass
                        cars[i].speedMPS = min(car.speedMPS + min(forwardImpulse, 32.0), playerSpeedMPS * 1.12)

                        // Lateral shove + authentic PIT-maneuver spin torque!
                        let offCenterFactor: Float = 0.45 + (1.0 - overlapRatio) * 1.15
                        cars[i].hitLatVel = shoveDir * (7.2 + closing * 0.22 * offCenterFactor) / sqrt(mass)
                        // Corner clip spins traffic car aggressively across the road; rear-end kicks a dramatic fishtail!
                        let spinDir: Float = (car.posZ < 0.4) ? -shoveDir : shoveDir
                        cars[i].hitYawVel = spinDir * (2.6 + closing * 0.085 * offCenterFactor) / sqrt(mass)
                        cars[i].hitRollVel = -shoveDir * (3.6 + closing * 0.05) / sqrt(mass)
                        cars[i].hitPitchVel = -(1.8 + overlapRatio * 2.2) / sqrt(mass)
                        cars[i].hitVelY = min(1.85, (0.55 + closing * 0.024 * overlapRatio) / mass)

                        let contactX = playerX + shoveDir * min(playerHalfW, abs(latDiff) * 0.52)
                        let contactZ = max(-playerHalfL, min(playerHalfL, car.posZ * 0.5))
                        result.collisionImpact = CollisionImpactInfo(
                            car: cars[i],
                            contactX: contactX,
                            contactZ: contactZ,
                            overlapRatio: overlapRatio,
                            relativeSpeedMPS: closing,
                            trafficMass: mass
                        )
                    }
                }
            } else {
                if cars[i].isCurrentlyOverlappingZ {
                    cars[i].isCurrentlyOverlappingZ = false
                    cars[i].startedOverlapFromBehind = false
                }
                if !cars[i].passedPlayer && car.posZ > (playerHalfL + carHalfL * 0.35) {
                    cars[i].passedPlayer = true
                    // Anti-shoulder-farming & exclude any pass that crossed the collision threshold or involved a wreck!
                    if !cars[i].collidedWithPlayer && !cars[i].isWrecked && !cars[i].crossedCollisionThreshold && cars[i].wasOverlappingZ && !playerOnShoulder {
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
            if car.posZ > 36.0 || car.posZ < -560.0 {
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
            // Former RUSH rhythm: open 3.8–5.4s full-throttle sprints alternating with 5.5–7.5s weave clusters
            if pacingPhase == .sprintPatch {
                pacingPhase = .weaveCluster
                phaseTimeRemaining = Float.random(in: 5.5...7.5)
            } else {
                pacingPhase = .sprintPatch
                phaseTimeRemaining = Float.random(in: 3.8...5.4)
            }
        case .balanced:
            // Former HEAVY rhythm: dense packs with brief 1.5–2.4s breathers
            if pacingPhase == .sprintPatch {
                pacingPhase = .weaveCluster
                phaseTimeRemaining = Float.random(in: 7.0...10.0)
            } else {
                pacingPhase = .sprintPatch
                phaseTimeRemaining = Float.random(in: 1.5...2.4)
            }
        case .heavy:
            // NEW HEAVY: relentless thick expressway packs with guaranteed passable corridor!
            if pacingPhase == .sprintPatch {
                pacingPhase = .weaveCluster
                phaseTimeRemaining = Float.random(in: 9.0...13.5)
            } else {
                pacingPhase = .sprintPatch
                phaseTimeRemaining = Float.random(in: 0.8...1.4)
            }
        }
    }

    private func nextWaveSpacing(playerSpeedMPS: Float) -> Float {
        let speedBonus = max(0, (playerSpeedMPS - 45.0) * 0.48)
        switch (mode, pacingPhase) {
        case (.light, .sprintPatch):
            return Float.random(in: 185...265) + speedBonus * 1.15
        case (.light, .weaveCluster):
            return Float.random(in: 66...96) + speedBonus * 0.72
        case (.balanced, .sprintPatch):
            return Float.random(in: 85...120) + speedBonus * 0.75
        case (.balanced, .weaveCluster):
            return Float.random(in: 48...74) + speedBonus * 0.58
        case (.heavy, .sprintPatch):
            return Float.random(in: 56...80) + speedBonus * 0.62
        case (.heavy, .weaveCluster):
            return Float.random(in: 36...56) + speedBonus * 0.50
        }
    }

    private func spawnWave(atBaseZ baseZ: Float, playerSpeedMPS: Float, forceSparse: Bool) -> [TrafficCarState] {
        // Dynamic arrival-time (TTA) validation against actual furthest-ahead active car at CURRENT player speed!
        let clusterKmh: Float = Float.random(in: 102...126)
        let clusterSpeedMPS = clusterKmh / 3.6
        let closingSpeed = max(playerSpeedMPS - clusterSpeedMPS, 10.0)
        let newWaveTTA = -baseZ / closingSpeed

        let sameLaneClearance: Float = 28.0 + max(0, playerSpeedMPS - 40.0) * 0.24
        let wallWindowZ: Float = 28.0 + max(0, playerSpeedMPS - 40.0) * 0.28

        // In weave clusters, restrict corridor jumps to <= 1 lane (always cleanly weaveable even at 580 km/h!)
        let maxJump = (pacingPhase == .weaveCluster) ? 1 : 2
        let reachableLanes = (0..<HighwayLayout.laneCount).filter { abs($0 - lastOpenLane) <= maxJump }
        // Prefer an open lane that is genuinely clear both NOW and at predicted player arrival!
        let cleanReachable = reachableLanes.filter { lane in
            isCorridorClearForArrival(
                openLane: lane,
                waveZ: baseZ,
                waveSpeedMPS: clusterSpeedMPS,
                playerSpeedMPS: playerSpeedMPS,
                wallWindowZ: wallWindowZ
            )
        }
        let openLane = cleanReachable.randomElement()
            ?? reachableLanes.randomElement()
            ?? Int.random(in: 0..<HighwayLayout.laneCount)

        let lanesToMove = abs(openLane - lastOpenLane)
        let minTimeNeeded: Float = Float(lanesToMove) * 0.38 + (mode == .heavy ? 0.26 : 0.32)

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
            case .light:    count = Float.random(in: 0...1) < 0.55 ? 1 : 0
            case .balanced: count = Int.random(in: 1...2)
            case .heavy:    count = 2
            }
        } else {
            switch mode {
            case .light:    count = Float.random(in: 0...1) < 0.54 ? 3 : 2
            case .balanced: count = Float.random(in: 0...1) < 0.72 ? 3 : 2
            case .heavy:    count = Float.random(in: 0...1) < 0.88 ? 3 : 2
            }
        }
        guard count > 0 else { return [] }

        var availableLanes = (0..<HighwayLayout.laneCount).filter { $0 != openLane }
        availableLanes.shuffle()
        let chosenLanes = Array(availableLanes.prefix(count))

        var spawned: [TrafficCarState] = []

        for (idx, lane) in chosenLanes.enumerated() {
            // Bounded stagger (±10m max) so formations stay crisp and never bleed into adjacent waves
            let stagger = (idx == 0) ? 0.0 : Float.random(in: -10.0...10.0)
            let z = baseZ + stagger

            if !isLaneClear(lane: lane, nearZ: z, clearance: sameLaneClearance) {
                continue
            }

            let type = pickVehicleType(forLane: lane)
            // Formation-locked cluster speed (keeps subtle left-is-faster flavor WITHOUT dissolving gates before arrival!)
            let speed: Float
            if forceSparse {
                speed = soloLaneSpeedMPS(lane: lane, type: type)
            } else {
                let laneDelta = Float(3 - lane) * 2.0 + Float.random(in: -1.2...1.2)
                let capKmh: Float = (type == .truck) ? 104.0 : 148.0
                speed = min(clusterKmh + laneDelta, capKmh) / 3.6
            }

            // Hard Anti-Wall Guard: verify this spawn leaves at least ONE full lane open both now AND at arrival!
            if !wouldLeaveOpenLane(addingLane: lane, atZ: z, speedMPS: speed, playerSpeedMPS: playerSpeedMPS, wallWindowZ: wallWindowZ) {
                continue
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

    private func isCorridorClearForArrival(
        openLane: Int,
        waveZ: Float,
        waveSpeedMPS: Float,
        playerSpeedMPS: Float,
        wallWindowZ: Float
    ) -> Bool {
        let closing = max(playerSpeedMPS - waveSpeedMPS, 12.0)
        let tta = min(6.0, max(0.0, -waveZ / closing))
        for c in cars where !c.isWrecked {
            guard c.laneIndex == openLane || c.targetLaneIndex == openLane else { continue }
            if abs(c.posZ - waveZ) < wallWindowZ {
                return false
            }
            // Also check predicted Z separation when the player reaches the wave!
            let predDeltaZ = (c.posZ - waveZ) + (waveSpeedMPS - c.speedMPS) * tta
            if abs(predDeltaZ) < wallWindowZ * 0.92 {
                return false
            }
        }
        return true
    }

    private func wouldLeaveOpenLane(
        addingLane: Int,
        atZ z: Float,
        speedMPS: Float,
        playerSpeedMPS: Float,
        wallWindowZ: Float
    ) -> Bool {
        let closing = max(playerSpeedMPS - speedMPS, 12.0)
        let tta = min(6.0, max(0.0, -z / closing))

        var occupiedNow = Set<Int>([addingLane])
        var occupiedAtArrival = Set<Int>([addingLane])

        for c in cars where !c.isWrecked {
            if abs(c.posZ - z) < wallWindowZ {
                occupiedNow.insert(c.laneIndex)
                occupiedNow.insert(c.targetLaneIndex)
            }
            let predDeltaZ = (c.posZ - z) + (speedMPS - c.speedMPS) * tta
            if abs(predDeltaZ) < wallWindowZ * 0.92 {
                occupiedAtArrival.insert(c.laneIndex)
                occupiedAtArrival.insert(c.targetLaneIndex)
            }
        }

        return occupiedNow.count < HighwayLayout.laneCount
            && occupiedAtArrival.count < HighwayLayout.laneCount
    }

    /// Continuous safety valve: if speed drift ever brings 4 non-wrecked cars across all 4 lanes
    /// into the same Z band ahead of the player, gently separate one lane so a passable gap ALWAYS exists.
    private func preventFourLaneWalls(dt: Float, playerSpeedMPS: Float) {
        let blockBand: Float = max(24.0, 18.0 + max(0, playerSpeedMPS - 45.0) * 0.22)
        let count = cars.count
        guard count >= HighwayLayout.laneCount else { return }

        for i in 0..<count {
            guard !cars[i].isWrecked, cars[i].posZ < -6.0, cars[i].posZ > -440.0 else { continue }
            let refZ = cars[i].posZ
            var occupied = Set<Int>()
            var clusterIndices: [Int] = []
            clusterIndices.reserveCapacity(6)

            for j in 0..<count {
                guard !cars[j].isWrecked else { continue }
                if abs(cars[j].posZ - refZ) < blockBand {
                    occupied.insert(cars[j].laneIndex)
                    occupied.insert(cars[j].targetLaneIndex)
                    clusterIndices.append(j)
                }
            }

            if occupied.count >= HighwayLayout.laneCount {
                // First cancel any telegraphed lane change that hasn't started moving yet!
                var abortedShift = false
                for idx in clusterIndices {
                    if cars[idx].targetLaneIndex != cars[idx].laneIndex && cars[idx].laneChangeTimer > 0 {
                        cars[idx].targetLaneIndex = cars[idx].laneIndex
                        cars[idx].blinkerDirection = 0
                        cars[idx].laneChangeTimer = 0
                        abortedShift = true
                    }
                }
                if abortedShift { continue }

                // Separate the rearmost car (closest to player) gently backward and the frontmost car slightly forward
                if let rearIdx = clusterIndices.max(by: { cars[$0].posZ < cars[$1].posZ }) {
                    if cars[rearIdx].speedMPS > 18.0 {
                        cars[rearIdx].speedMPS = max(18.0, cars[rearIdx].speedMPS - 9.0 * dt)
                    }
                    cars[rearIdx].isBraking = true
                }
                if let frontIdx = clusterIndices.min(by: { cars[$0].posZ < cars[$1].posZ }),
                   closestCarAheadInLane(forIndex: frontIdx) == nil {
                    let cap: Float = (cars[frontIdx].type == .truck) ? 31.0 : 44.0
                    cars[frontIdx].speedMPS = min(cap, cars[frontIdx].speedMPS + 4.5 * dt)
                }
            }
        }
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
        let myHalfW = me.type.halfWidth
        let myTargetX = HighwayLayout.laneCenters[me.targetLaneIndex]
        var bestIdx: Int?
        var bestDist: Float = 999.0
        for j in cars.indices where j != idx {
            let other = cars[j]
            guard other.posZ < me.posZ else { continue }
            let sharesLane: Bool
            if other.isWrecked {
                // Wrecks slide across lanes & spin, so check actual spatial lateral occupancy rather than pre-crash lane indices!
                let wreckHalfW = rotatedHalfWidth(for: other)
                let minClearX = myHalfW + wreckHalfW + 0.25
                sharesLane = abs(other.posX - me.posX) < minClearX
                    || (me.targetLaneIndex != me.laneIndex && abs(other.posX - myTargetX) < minClearX)
            } else {
                sharesLane = (other.laneIndex == me.laneIndex)
                    || (other.targetLaneIndex == me.laneIndex)
                    || (other.laneIndex == me.targetLaneIndex)
            }
            if sharesLane {
                let d = me.posZ - other.posZ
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
                cars[i].visualYawRad = -step / max(dt, 0.001) * 0.032
                if abs(targetX - cars[i].posX) < 0.04 {
                    cars[i].posX = targetX
                    cars[i].laneIndex = cars[i].targetLaneIndex
                    cars[i].blinkerDirection = 0
                    cars[i].visualYawRad = 0.0
                }
            }
            return
        }

        cars[i].visualYawRad = cars[i].visualYawRad * exp(-dt * 10.0)

        // TTA-gated lane changes: must complete blinker (1.45s) + shift (1.47s) + 1.3s safety buffer BEFORE player arrives!
        guard cars[i].type != .truck, cars[i].posZ < -120.0, cars[i].posZ > -280.0 else { return }
        let closing = max(playerSpeedMPS - cars[i].speedMPS, 4.0)
        guard (-cars[i].posZ / closing) > (1.45 + 1.47 + 1.30) else { return }

        let changeRate: Float
        switch mode {
        case .light:    changeRate = 0.045
        case .balanced: changeRate = 0.068
        case .heavy:    changeRate = 0.085
        }
        guard Float.random(in: 0...1) < changeRate * dt else { return }

        let dir = Bool.random() ? 1 : -1
        let candidate = cars[i].laneIndex + dir
        guard candidate >= 0 && candidate < HighwayLayout.laneCount else { return }

        let z = cars[i].posZ
        let wallBand: Float = max(38.0, 26.0 + max(0, playerSpeedMPS - 40.0) * 0.28)
        guard isLaneClear(lane: candidate, nearZ: z, clearance: wallBand) else { return }
        var occupiedNow = Set<Int>([candidate])
        var occupiedFuture = Set<Int>([candidate])
        let mySpeed = cars[i].speedMPS
        for (j, other) in cars.enumerated() where j != i && !other.isWrecked {
            if abs(other.posZ - z) < wallBand {
                occupiedNow.insert(other.laneIndex)
                occupiedNow.insert(other.targetLaneIndex)
            }
            let predDelta = (other.posZ - z) + (mySpeed - other.speedMPS) * 2.5
            if abs(predDelta) < wallBand {
                occupiedFuture.insert(other.laneIndex)
                occupiedFuture.insert(other.targetLaneIndex)
            }
        }
        if occupiedNow.count >= HighwayLayout.laneCount || occupiedFuture.count >= HighwayLayout.laneCount { return }

        cars[i].targetLaneIndex = candidate
        cars[i].blinkerDirection = dir
        cars[i].laneChangeTimer = 1.45
    }

    // MARK: - Rotated 2D Vehicle Footprint & OBB SAT Overlap Helpers

    private func rotatedHalfWidth(for car: TrafficCarState) -> Float {
        let yaw = car.visualYawRad
        if abs(yaw) < 0.001 { return car.type.halfWidth }
        return car.type.halfWidth * abs(cos(yaw)) + car.type.halfLength * abs(sin(yaw))
    }

    private func rotatedHalfLength(for car: TrafficCarState) -> Float {
        let yaw = car.visualYawRad
        if abs(yaw) < 0.001 { return car.type.halfLength }
        return car.type.halfWidth * abs(sin(yaw)) + car.type.halfLength * abs(cos(yaw))
    }

    /// Exact 2D Separating Axis Theorem overlap test between two yaw-rotated XZ rectangles.
    private func obbOverlaps(
        ax: Float, az: Float, ahw: Float, ahl: Float, aYaw: Float,
        bx: Float, bz: Float, bhw: Float, bhl: Float, bYaw: Float
    ) -> Bool {
        let ca = cos(aYaw), sa = sin(aYaw)
        let cb = cos(bYaw), sb = sin(bYaw)

        // Local +X (right) and +Z (back) unit axes in XZ for SceneKit eulerAngles.y
        let arx = ca,  arz = -sa
        let abx = sa,  abz = ca
        let brx = cb,  brz = -sb
        let bbx = sb,  bbz = cb

        let dx = bx - ax
        let dz = bz - az

        func overlapsOnAxis(_ ux: Float, _ uz: Float) -> Bool {
            let dist = abs(dx * ux + dz * uz)
            let rA = ahw * abs(arx * ux + arz * uz) + ahl * abs(abx * ux + abz * uz)
            let rB = bhw * abs(brx * ux + brz * uz) + bhl * abs(bbx * ux + bbz * uz)
            return dist < (rA + rB)
        }

        return overlapsOnAxis(arx, arz)
            && overlapsOnAxis(abx, abz)
            && overlapsOnAxis(brx, brz)
            && overlapsOnAxis(bbx, bbz)
    }
}
