import Foundation
import simd

enum HighwayLayout {
    static let laneCount: Int = 4
    static let laneWidth: Float = 3.75
    // Lane centers: -5.625, -1.875, +1.875, +5.625
    static let laneCenters: [Float] = [-5.625, -1.875, 1.875, 5.625]
    static let roadAsphaltHalfWidth: Float = 9.05
    static let shoulderStartX: Float = 7.45
    static let barrierX: Float = 9.35
    static let barrierInnerFaceX: Float = 9.04
}

struct ControlInput {
    var steer: Float = 0.0          // -1.0 (left) ... +1.0 (right)
    var throttle: Float = 0.0       // 0.0 ... 1.0
    var brake: Float = 0.0          // 0.0 ... 1.0
    var shiftUpRequested: Bool = false
    var shiftDownRequested: Bool = false
}

struct PhysicsEvents {
    var upshiftOccurred: Bool = false
    var downshiftOccurred: Bool = false
    var overrunPop: Bool = false
    var barrierScrape: Bool = false
    var onRumbleStrip: Bool = false
    var isOnRevLimiter: Bool = false
    var shiftIntensity: Float = 0.0
}

final class DrivingPhysics {
    private(set) var car: CarSpec

    // Longitudinal kinematics
    private(set) var speedMPS: Float = 0.0
    private(set) var distanceMeters: Double = 0.0
    private(set) var longitudinalAccel: Float = 0.0

    // Lateral kinematics
    private(set) var posX: Float = -1.875
    private(set) var lateralVel: Float = 0.0
    private(set) var lateralAccelSmoothed: Float = 0.0
    private var smoothedSteer: Float = 0.0
    private var steerHoldTime: Float = 0.0
    private var lastSteerSign: Float = 0.0

    // Powertrain state
    private(set) var currentGear: Int = 1
    private(set) var rpm: Float = 900.0
    private(set) var rpmNormalized: Float = 0.1
    private(set) var throttleLoad: Float = 0.0
    private(set) var isBraking: Bool = false
    private(set) var isShifting: Bool = false
    private var shiftTimer: Float = 0.0
    private var shiftStartRPM: Float = 0.0
    private var shiftTargetRPM: Float = 0.0
    private var shiftCooldown: Float = 0.0
    private var postShiftBoostTimer: Float = 0.0
    private var postShiftIntensity: Float = 0.0
    private var bufferedManualShiftDir: Int = 0 // -1 down, +1 up, 0 none
    private var bufferedManualShiftTTL: Float = 0.0
    private var lastThrottle: Float = 0.0

    // Clean-cut momentum surge
    private(set) var surgeTimer: Float = 0.0
    private(set) var surgeStrength: Float = 0.0

    // Chassis spring-damper & visual feel
    private(set) var visualYawRad: Float = 0.0
    private(set) var bodyRollRad: Float = 0.0
    private var rollVelocity: Float = 0.0
    private(set) var bodyPitchRad: Float = 0.0
    private var pitchVelocity: Float = 0.0
    private(set) var frontWheelSteerRad: Float = 0.0
    private(set) var steeringWheelNormalized: Float = 0.0
    private(set) var wheelSpinRad: Float = 0.0
    private(set) var exhaustFlameIntensity: Float = 0.0
    private(set) var shiftCameraNodRad: Float = 0.0
    private(set) var shiftFovPulseDeg: Float = 0.0
    private(set) var tireScrubIntensity: Float = 0.0

    // Collision impulse & recovery state
    private(set) var invulnerabilityTimer: Float = 0.0
    private var impactLateralVel: Float = 0.0
    private var impactYawKickRad: Float = 0.0
    private var impactSteerCutTimer: Float = 0.0
    private var wheelKickNormalized: Float = 0.0

    var speedKmh: Float { speedMPS * 3.6 }
    var isInvulnerable: Bool { invulnerabilityTimer > 0.0 }
    var isSurgeActive: Bool { surgeTimer > 0.0 }
    var isOnShoulder: Bool { abs(posX) > HighwayLayout.shoulderStartX - 0.18 }

    init(car: CarSpec) {
        self.car = car
        reset(for: car)
    }

    func reset(for newCar: CarSpec) {
        self.car = newCar
        self.speedMPS = 0.0
        self.distanceMeters = 0.0
        self.longitudinalAccel = 0.0

        self.posX = HighwayLayout.laneCenters[1]
        self.lateralVel = 0.0
        self.lateralAccelSmoothed = 0.0
        self.smoothedSteer = 0.0
        self.steerHoldTime = 0.0
        self.lastSteerSign = 0.0

        self.currentGear = 1
        self.rpm = newCar.idleRPM
        self.rpmNormalized = 0.08
        self.throttleLoad = 0.0
        self.isBraking = false
        self.isShifting = false
        self.shiftTimer = 0.0
        self.shiftCooldown = 0.0
        self.postShiftBoostTimer = 0.0
        self.postShiftIntensity = 0.0
        self.bufferedManualShiftDir = 0
        self.bufferedManualShiftTTL = 0.0
        self.lastThrottle = 0.0

        self.surgeTimer = 0.0
        self.surgeStrength = 0.0

        self.visualYawRad = 0.0
        self.bodyRollRad = 0.0
        self.rollVelocity = 0.0
        self.bodyPitchRad = 0.0
        self.pitchVelocity = 0.0
        self.frontWheelSteerRad = 0.0
        self.steeringWheelNormalized = 0.0
        self.wheelSpinRad = 0.0
        self.exhaustFlameIntensity = 0.0
        self.shiftCameraNodRad = 0.0
        self.shiftFovPulseDeg = 0.0
        self.tireScrubIntensity = 0.0

        self.invulnerabilityTimer = 0.0
        self.impactLateralVel = 0.0
        self.impactYawKickRad = 0.0
        self.impactSteerCutTimer = 0.0
        self.wheelKickNormalized = 0.0
    }

    func triggerCleanCutSurge(intensity: Float = 1.0) {
        surgeTimer = max(surgeTimer, 1.55)
        surgeStrength = min(1.35, max(surgeStrength, intensity))
        exhaustFlameIntensity = max(exhaustFlameIntensity, 0.55)
        shiftFovPulseDeg = max(shiftFovPulseDeg, 1.8 * intensity)
    }

    /// Subtle aerodynamic wake tug when slicing inches past traffic at 220+ km/h
    func applyAerodynamicBuffet(side: Float, intensity: Float) {
        let clamped = min(max(intensity, 0.0), 1.0) * car.wakeSensitivity
        wheelKickNormalized += side * 0.075 * clamped
        rollVelocity += side * 0.18 * clamped
        if car.wakeSensitivity > 1.25 && speedKmh > 380.0 {
            // At 400–600 km/h in the Megacar, slicing inches past a truck imparts a real tactile lateral air tug!
            impactLateralVel += side * 0.65 * min(clamped, 1.4)
        }
    }

    func applyCollision(impact: CollisionImpactInfo) {
        // Momentum-conserving speed loss scaled by impact overlap (sideswipe vs square hit) & traffic vehicle mass!
        let massFactor = min(1.35, max(0.75, impact.trafficMass * 0.65))
        let severity = min(1.0, (0.24 + 0.62 * impact.overlapRatio) * massFactor)
        let retainedFrac = max(0.42, 1.0 - severity * 0.52)
        let floorSpeed = max(impact.car.speedMPS * 0.65, 16.0)
        speedMPS = max(speedMPS * retainedFrac, min(speedMPS, floorSpeed))

        let pushDir: Float = (posX >= impact.car.posX) ? 1.0 : -1.0
        impactLateralVel = pushDir * (6.2 + 3.4 * (1.0 - impact.overlapRatio * 0.5)) * sqrt(massFactor)
        impactYawKickRad = -pushDir * ((7.5 + 6.5 * impact.overlapRatio) * Float.pi / 180.0)
        wheelKickNormalized = -pushDir * (0.48 + 0.32 * impact.overlapRatio)
        impactSteerCutTimer = 0.16
        invulnerabilityTimer = 1.85
        surgeTimer = 0.0
        surgeStrength = 0.0

        // Cancel any in-progress shift & pending post-shift boost so recovery RPM/gear stays accurate
        isShifting = false
        shiftTimer = 0.0
        shiftCooldown = 0.0
        postShiftBoostTimer = 0.0
        postShiftIntensity = 0.0
        bufferedManualShiftDir = 0
        bufferedManualShiftTTL = 0.0

        pitchVelocity -= (0.95 + 1.15 * impact.overlapRatio)
        rollVelocity += pushDir * (1.45 + 0.9 * (1.0 - impact.overlapRatio))
        selectBestGearForCurrentSpeed()
    }

    func step(
        dt rawDt: Float,
        input: ControlInput,
        manualShifting: Bool,
        steerSensitivity: Float,
        isDragOrTilt: Bool
    ) -> PhysicsEvents {
        let dt = min(max(rawDt, 0.001), 0.05)
        var events = PhysicsEvents()

        // Timers & exponential decays (frame-rate independent!)
        if invulnerabilityTimer > 0 { invulnerabilityTimer = max(0, invulnerabilityTimer - dt) }
        if shiftCooldown > 0 { shiftCooldown = max(0, shiftCooldown - dt) }
        if bufferedManualShiftTTL > 0 {
            bufferedManualShiftTTL = max(0, bufferedManualShiftTTL - dt)
            if bufferedManualShiftTTL == 0 { bufferedManualShiftDir = 0 }
        }
        if impactSteerCutTimer > 0 { impactSteerCutTimer = max(0, impactSteerCutTimer - dt) }
        if postShiftBoostTimer > 0 { postShiftBoostTimer = max(0, postShiftBoostTimer - dt) }
        if surgeTimer > 0 {
            surgeTimer = max(0, surgeTimer - dt)
            if surgeTimer == 0 { surgeStrength = 0 }
        }

        exhaustFlameIntensity = max(0, exhaustFlameIntensity - dt * 6.5)
        shiftCameraNodRad *= exp(-dt * 12.0)
        shiftFovPulseDeg *= exp(-dt * 7.5)
        impactLateralVel *= exp(-dt * 3.8)
        impactYawKickRad *= exp(-dt * 5.6)
        wheelKickNormalized *= exp(-dt * 8.5)

        let throttle = min(max(input.throttle, 0.0), 1.0)
        let brake = min(max(input.brake, 0.0), 1.0)
        isBraking = brake > 0.05

        // Detect sharp throttle lift at high RPM -> exhaust overrun crackles/pops!
        if lastThrottle > 0.65 && throttle < 0.15 && rpm > car.redlineRPM * 0.50 && speedKmh > 65 {
            events.overrunPop = true
            exhaustFlameIntensity = max(exhaustFlameIntensity, 0.50)
        }
        lastThrottle = throttle

        // 1. Gear & RPM computation
        let topSpeedMPS = car.topSpeedKmh / 3.6
        let wheelRPM = theoreticalRPM(forSpeed: speedMPS, gear: currentGear)

        if isShifting {
            shiftTimer -= dt
            let progress = 1.0 - max(0, shiftTimer / max(car.shiftDuration, 0.01))
            let smooth = progress * progress * (3.0 - 2.0 * progress)
            rpm = shiftStartRPM + (shiftTargetRPM - shiftStartRPM) * smooth
            if shiftTimer <= 0 {
                isShifting = false
                rpm = theoreticalRPM(forSpeed: speedMPS, gear: currentGear)
            }
        } else {
            let launchSlipBlend = min(max(speedMPS / 6.5, 0.0), 1.0)
            let launchRPM = car.idleRPM + throttle * (car.redlineRPM * 0.50)
            let targetRPM = launchRPM * (1.0 - launchSlipBlend) + wheelRPM * launchSlipBlend
            rpm += (targetRPM - rpm) * alphaExp(26.0, dt)
            rpm = min(max(rpm, car.idleRPM), car.redlineRPM * 1.02)
        }

        // Buffer manual paddle requests briefly (0.28s) so rapid taps during shift/cooldown are never dropped!
        if manualShifting {
            if input.shiftUpRequested {
                bufferedManualShiftDir = 1
                bufferedManualShiftTTL = 0.28
            } else if input.shiftDownRequested {
                bufferedManualShiftDir = -1
                bufferedManualShiftTTL = 0.28
            }
        } else {
            bufferedManualShiftDir = 0
            bufferedManualShiftTTL = 0
        }

        // Shift logic (Automatic racing DCT/Sequential or Manual Paddles)
        if !isShifting && shiftCooldown <= 0 {
            if manualShifting {
                if bufferedManualShiftDir > 0 && currentGear < car.gearRatios.count {
                    bufferedManualShiftDir = 0
                    bufferedManualShiftTTL = 0
                    beginShift(to: currentGear + 1, isUpshift: true, events: &events)
                } else if bufferedManualShiftDir < 0 && currentGear > 1 {
                    bufferedManualShiftDir = 0
                    bufferedManualShiftTTL = 0
                    beginShift(to: currentGear - 1, isUpshift: false, events: &events)
                } else if bufferedManualShiftDir != 0 {
                    // Already at gear boundary (1st or top gear); consume request
                    bufferedManualShiftDir = 0
                    bufferedManualShiftTTL = 0
                }
            } else {
                if currentGear < car.gearRatios.count && rpm >= car.shiftUpRPM && throttle > 0.25 {
                    beginShift(to: currentGear + 1, isUpshift: true, events: &events)
                } else if currentGear > 1 {
                    let downThreshold = isBraking ? car.shiftDownRPM * 1.24 : car.shiftDownRPM
                    let lowerGearRPM = theoreticalRPM(forSpeed: speedMPS, gear: currentGear - 1)
                    if rpm <= downThreshold && lowerGearRPM < car.redlineRPM * 0.88 {
                        beginShift(to: currentGear - 1, isUpshift: false, events: &events)
                    } else if throttle > 0.85 && rpm < car.redlineRPM * 0.48 && lowerGearRPM < car.redlineRPM * 0.86 {
                        beginShift(to: currentGear - 1, isUpshift: false, events: &events)
                    }
                }
            }
        }

        rpmNormalized = min(max((rpm - car.idleRPM) / max(car.redlineRPM - car.idleRPM, 1.0), 0.0), 1.0)
        throttleLoad = isShifting ? 0.05 : throttle

        // 2. Longitudinal Acceleration (explosive pickup + crisp shift kick + smooth asymptotic top speed!)
        let torqueCurve = engineTorqueFactor(rpmNorm: rpmNormalized)
        let gearRatio = car.gearRatios[currentGear - 1]
        let firstRatio = car.gearRatios[0]
        let gearLeverage = pow(gearRatio / firstRatio, 0.64)

        let speedFrac = min(speedMPS / max(topSpeedMPS, 1.0), 1.15)
        let highSpeedBoost = 1.0 + (car.highSpeedPullFactor - 1.0) * smoothstep(0.32, 0.90, speedFrac)
        let surgeMultiplier: Float = 1.0 + (surgeTimer > 0 ? 0.11 * surgeStrength : 0.0)

        // True ignition cut during shift (0.0 torque) followed by crisp post-shift clutch-lock kick!
        let shiftTorqueFactor: Float
        if isShifting {
            shiftTorqueFactor = 0.0
        } else if postShiftBoostTimer > 0 {
            let kick = (postShiftBoostTimer / 0.16) * 0.15 * postShiftIntensity
            shiftTorqueFactor = 1.0 + kick
        } else {
            shiftTorqueFactor = 1.0
        }

        // Rev limiter in manual mode
        let onRevLimiter = manualShifting && rpm > car.redlineRPM * 0.992 && throttle > 0.2
        events.isOnRevLimiter = onRevLimiter
        let revLimiterFactor: Float = onRevLimiter ? 0.08 : 1.0

        var driveAccel = throttle * car.peakAccelMPS2 * torqueCurve * gearLeverage * highSpeedBoost * surgeMultiplier * shiftTorqueFactor * revLimiterFactor

        let aeroDrag = car.aeroDragCoeff * speedMPS * speedMPS
        let rollingDrag: Float = (speedMPS > 0.1) ? (0.45 + (1.0 - throttle) * car.engineBrakeMPS2 * (0.45 + 0.55 * rpmNormalized)) : 0.0
        let brakeForce = brake * car.brakeDecelMPS2 * (0.85 + 0.25 * min(speedFrac, 1.0))

        let onShoulder = abs(posX) > HighwayLayout.shoulderStartX
        events.onRumbleStrip = onShoulder && speedMPS > 10.0
        let shoulderDrag: Float = onShoulder ? (2.6 + speedMPS * 0.065) : 0.0

        // Smooth asymptotic top-speed taper (90% -> 100% of vmax) — eliminates brick-wall speed jitter!
        let maxAllowedMPS = topSpeedMPS * (surgeTimer > 0 ? 1.032 : 1.0)
        let totalResist = aeroDrag + rollingDrag + shoulderDrag
        let surplus = driveAccel - totalResist
        if surplus > 0 {
            let taper = smoothstep(0.89, 1.0, speedMPS / max(maxAllowedMPS, 1.0))
            driveAccel -= surplus * taper
        }

        let netAccel = driveAccel - totalResist - brakeForce
        longitudinalAccel = netAccel
        speedMPS = max(0.0, speedMPS + netAccel * dt)
        distanceMeters += Double(speedMPS * dt)

        // Wheel spin using exact vehicle wheel radius
        wheelSpinRad += (speedMPS / max(car.wheelRadius, 0.25)) * dt
        if wheelSpinRad > Float.pi * 200 { wheelSpinRad -= Float.pi * 200 }

        // 3. Weighted, Razor-Precise Lateral Steering (frame-rate independent!)
        let clampedInput = min(max(input.steer, -1.0), 1.0)
        let shapedInput: Float
        if isDragOrTilt {
            let sign: Float = clampedInput >= 0 ? 1.0 : -1.0
            shapedInput = sign * pow(abs(clampedInput), 1.35) * steerSensitivity
            steerHoldTime = 0
        } else {
            // Progressive button hold ramp: short taps = surgical micro-adjust, full hold = lightning lane carve!
            let curSign: Float = (clampedInput > 0.05) ? 1.0 : (clampedInput < -0.05 ? -1.0 : 0.0)
            if curSign == 0 || curSign != lastSteerSign {
                steerHoldTime = 0
            } else {
                steerHoldTime += dt
            }
            lastSteerSign = curSign
            let ramp = 0.36 + 0.64 * smoothstep(0.0, 0.15, steerHoldTime)
            shapedInput = curSign * ramp * steerSensitivity
        }

        let steerAuth: Float = (impactSteerCutTimer > 0) ? 0.40 : 1.0
        let targetSteer = min(max(shapedInput * steerAuth, -1.15), 1.15)

        let steerRate = (abs(targetSteer) > abs(smoothedSteer)) ? car.steerResponsiveness : car.steerDamping
        smoothedSteer += (targetSteer - smoothedSteer) * alphaExp(steerRate, dt)

        let lowSpeedScale = smoothstep(0.0, 14.0, speedMPS)
        let highSpeedStability: Float = 1.0 - car.highSpeedStabilityFactor * smoothstep(55.0, 145.0, speedMPS)
        let targetLatVel = smoothedSteer * car.maxLateralSpeed * lowSpeedScale * highSpeedStability

        // Accel-limited lateral velocity with snappy 1.45x counter-steer bite (scaled for extreme megacar agility!)
        let prevLatVel = lateralVel
        let reversing = (targetLatVel * lateralVel) < 0
        let agilityScale = max(0.95, car.maxLateralSpeed / 13.5)
        let latAccelLim: Float = 34.0 * agilityScale * (reversing ? 1.48 : 1.0)
        let latTracking: Float = (abs(targetLatVel) > abs(lateralVel)) ? (15.5 * agilityScale) : 19.0
        let desiredDelta = (targetLatVel - lateralVel) * alphaExp(latTracking, dt)
        lateralVel += min(max(desiredDelta, -latAccelLim * dt), latAccelLim * dt)

        let rawLatAccel = (lateralVel - prevLatVel) / dt
        lateralAccelSmoothed += (rawLatAccel - lateralAccelSmoothed) * alphaExp(14.0, dt)

        let effectiveLatVel = lateralVel + impactLateralVel
        posX += effectiveLatVel * dt

        // Exact Jersey barrier inner-face collision clamp (zero wall clipping!)
        let limitX = HighwayLayout.barrierInnerFaceX - car.hitboxHalfWidth - 0.04
        if posX > limitX {
            posX = limitX
            if effectiveLatVel > 1.2 {
                events.barrierScrape = true
                speedMPS *= 0.965
            }
            lateralVel = min(0, -lateralVel * 0.22)
            impactLateralVel = min(0, impactLateralVel)
        } else if posX < -limitX {
            posX = -limitX
            if effectiveLatVel < -1.2 {
                events.barrierScrape = true
                speedMPS *= 0.965
            }
            lateralVel = max(0, -lateralVel * 0.22)
            impactLateralVel = max(0, impactLateralVel)
        }

        // 4. Authentic Physics-Driven Chassis Motion (Heading Yaw, Spring-Damper Roll & Pitch, Realistic Wheel Lock)
        let maxYawRad = car.maxVisualYawDeg * Float.pi / 180.0
        let headingYaw = -atan2(effectiveLatVel, max(speedMPS, 8.0)) * 1.15
        let clampedYaw = min(max(headingYaw + impactYawKickRad, -maxYawRad * 1.35), maxYawRad * 1.35)
        visualYawRad += (clampedYaw - visualYawRad) * alphaExp(18.0, dt)

        // Second-order spring-damper body roll driven by lateral acceleration (G-load weight transfer + rebound!)
        let latG = min(max(lateralAccelSmoothed / 9.81, -3.5), 3.5)
        let targetRoll = latG * car.bodyRollFactor * 0.048
        let rollOmega: Float = 9.5
        let rollZeta: Float = 0.54
        let rollForce = (targetRoll - bodyRollRad) * (rollOmega * rollOmega) - 2.0 * rollZeta * rollOmega * rollVelocity
        rollVelocity += rollForce * dt
        bodyRollRad += rollVelocity * dt

        // Second-order spring-damper pitch driven by longitudinal acceleration / braking + shift dip!
        let targetPitch: Float
        if brake > 0.08 && speedMPS > 5.0 {
            targetPitch = -brake * car.brakePitchFactor * 0.085
        } else {
            let accelNorm = min(max(netAccel / max(car.peakAccelMPS2, 1.0), -0.5), 1.1)
            targetPitch = accelNorm * car.accelPitchFactor * 0.075
        }
        let pitchOmega: Float = 10.5
        let pitchZeta: Float = 0.58
        let pitchForce = (targetPitch - bodyPitchRad) * (pitchOmega * pitchOmega) - 2.0 * pitchZeta * pitchOmega * pitchVelocity
        pitchVelocity += pitchForce * dt
        bodyPitchRad += pitchVelocity * dt

        // Realistic speed-scaled front wheel steer angle (~20 deg low speed -> ~4 deg at 300+ km/h!)
        let maxWheelLockDeg: Float = 4.2 + 16.0 * (1.0 - smoothstep(10.0, 68.0, speedMPS))
        let targetWheelSteer = -smoothedSteer * (maxWheelLockDeg * Float.pi / 180.0)
        frontWheelSteerRad += (targetWheelSteer - frontWheelSteerRad) * alphaExp(20.0, dt)

        // Cockpit steering wheel angle (-1..+1): tactile driver input + subtle impact/wake kickback
        let targetWheelNorm = min(max(smoothedSteer * 0.88 + wheelKickNormalized, -1.15), 1.15)
        steeringWheelNormalized += (targetWheelNorm - steeringWheelNormalized) * alphaExp(19.0, dt)

        // Tire scrub intensity during aggressive high-speed lateral carving
        let latRatio = abs(lateralVel / max(car.maxLateralSpeed, 1.0))
        let carveLoad = latRatio * smoothstep(25.0, 75.0, speedMPS)
        let targetScrub = max(0.0, (carveLoad - 0.56) * 2.2)
        tireScrubIntensity += (min(targetScrub, 1.0) - tireScrubIntensity) * alphaExp(12.0, dt)

        return events
    }

    private func beginShift(to newGear: Int, isUpshift: Bool, events: inout PhysicsEvents) {
        currentGear = newGear
        isShifting = true
        shiftTimer = isUpshift ? car.shiftDuration : car.shiftDuration * 1.15
        shiftCooldown = 0.18
        shiftStartRPM = rpm
        shiftTargetRPM = min(car.redlineRPM * 0.96, max(car.idleRPM * 1.1, theoreticalRPM(forSpeed: speedMPS, gear: newGear)))

        if isUpshift {
            let intensity = min(1.0, max(0.40, rpmNormalized))
            events.upshiftOccurred = true
            events.shiftIntensity = intensity
            postShiftBoostTimer = 0.16
            postShiftIntensity = intensity
            exhaustFlameIntensity = 1.0
            // Crisp synchronized shift feel: camera nod + FOV pulse + brief chassis nose dip!
            shiftCameraNodRad = -0.011 * intensity
            shiftFovPulseDeg = 2.4 * intensity
            pitchVelocity -= 0.42 * intensity
        } else {
            events.downshiftOccurred = true
            events.shiftIntensity = 0.65
            shiftStartRPM = min(car.redlineRPM * 0.92, shiftTargetRPM * 1.08)
            exhaustFlameIntensity = max(exhaustFlameIntensity, 0.55)
            shiftCameraNodRad = 0.006
            pitchVelocity -= 0.25
        }
    }

    private func selectBestGearForCurrentSpeed() {
        var best = 1
        for g in 1...car.gearRatios.count {
            let r = theoreticalRPM(forSpeed: speedMPS, gear: g)
            if r < car.shiftUpRPM * 0.92 {
                best = g
                break
            }
            best = g
        }
        currentGear = best
        rpm = max(car.idleRPM, theoreticalRPM(forSpeed: speedMPS, gear: best))
    }

    private func theoreticalRPM(forSpeed speed: Float, gear: Int) -> Float {
        let topSpeedMPS = max(car.topSpeedKmh / 3.6, 1.0)
        let topRatio = car.gearRatios.last ?? 0.75
        let ratio = car.gearRatios[min(max(gear - 1, 0), car.gearRatios.count - 1)]
        let gearFactor = ratio / topRatio
        let rpmSpan = car.redlineRPM - car.idleRPM
        return car.idleRPM + (speed / topSpeedMPS) * gearFactor * rpmSpan * 0.965
    }

    private func engineTorqueFactor(rpmNorm: Float) -> Float {
        switch car.engineProfile {
        case .superchargedV8:
            return 0.90 + 0.22 * sin(min(max(rpmNorm, 0.0), 1.0) * Float.pi * 0.82 + 0.35)
        case .highRevV10:
            return 0.72 + 0.40 * pow(min(max(rpmNorm, 0.0), 1.0), 0.75)
        case .hyperJetV12:
            return 0.78 + 0.42 * pow(min(max(rpmNorm, 0.0), 1.0), 0.68)
        }
    }

    private func alphaExp(_ rate: Float, _ dt: Float) -> Float {
        1.0 - exp(-rate * dt)
    }

    private func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / max(edge1 - edge0, 0.0001), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }
}
