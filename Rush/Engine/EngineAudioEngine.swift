import AVFoundation
import Foundation
import os

struct AudioTelemetry: Sendable {
    var rpm: Float = 900
    var rpmNormalized: Float = 0.1
    var throttle: Float = 0.0
    var speedKmh: Float = 0.0
    var isShifting: Bool = false
    var isOnRevLimiter: Bool = false
    var tireScrub: Float = 0.0
    var onRumbleStrip: Bool = false
    var isCockpit: Bool = true
    var overpassResonance: Float = 0.0
    var profile: EngineSoundProfile = .highRevV10
    var masterVolume: Float = 0.85
    var isMuted: Bool = false
}

private struct PendingWhoosh: Sendable {
    var active: Bool = false
    var pan: Float = 0.0
    var intensity: Float = 0.0
    var relSpeed: Float = 35.0
}

private struct WhooshVoice {
    var active: Bool = false
    var age: Float = 0.0
    var duration: Float = 0.28
    var pan: Float = 0.0
    var intensity: Float = 0.0
    var filterState: Float = 0.0
    var filterState2: Float = 0.0
    var tonePhase: Float = 0.0
    var baseToneHz: Float = 128.0
    var relSpeed: Float = 35.0
}

private struct PopEvent {
    var active: Bool = false
    var age: Float = 0.0
    var duration: Float = 0.075
    var intensity: Float = 1.0
    var delay: Float = 0.0
    var centerFreq: Float = 420.0
    var bp1: Float = 0.0
    var bp2: Float = 0.0
}

private struct AudioSharedState: Sendable {
    var isBuiltInSpeaker: Bool = true
    var telemetry = AudioTelemetry()
    var pendingUpshift: Float = 0.0
    var pendingDownshift: Float = 0.0
    var pendingOverrun: Bool = false
    var pendingBOV: Bool = false
    var pendingCrash: Float = 0.0
    var pendingWhoosh0 = PendingWhoosh()
    var pendingWhoosh1 = PendingWhoosh()
    var pendingWhoosh2 = PendingWhoosh()
    var pendingWhoosh3 = PendingWhoosh()
}

final class EngineAudioEngine {
    private var engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var configChangeObserver: NSObjectProtocol?
    private var isRunning = false
    private var shouldBeRunning = false

    // Thread-safe shared state protected by OSAllocatedUnfairLock (zero manual deallocation!)
    private let shared = OSAllocatedUnfairLock(initialState: AudioSharedState())

    // Render-thread-only DSP state
    private var enginePhase: Double = 0.0
    private var subPhase: Double = 0.0
    private var cyclePhase: Double = 0.0
    private var turboPhase: Double = 0.0
    private var gearWhinePhase: Double = 0.0
    private var bovPhase: Double = 0.0
    private var rumblePhase: Double = 0.0
    private var limiterPhase: Float = 0.0
    private var cylJitter: Float = 1.0

    // Big-block dual-bank exhaust waveguide state for Goliath Raptor-X (zero audio-thread allocations!)
    private var cycle720Phase: Double = 0.0
    private var pipeL: [Float] = Array(repeating: 0.0, count: 256)
    private var pipeR: [Float] = Array(repeating: 0.0, count: 256)
    private var pipeIdx: Int = 0
    private var pipeLPL: Float = 0.0
    private var pipeLPR: Float = 0.0
    private var raptorDCHP: Float = 0.0
    private var gasLP: Float = 0.0
    private var gasHP: Float = 0.0
    private var raptorCylJit: [Float] = Array(repeating: 1.0, count: 8)
    private static let raptorLeftFires: [Float] = [0.000, 0.125, 0.375, 0.750]
    private static let raptorRightFires: [Float] = [0.250, 0.500, 0.625, 0.875]
    private static let raptorAmpL: [Float] = [1.08, 0.94, 1.04, 0.96]
    private static let raptorAmpR: [Float] = [1.05, 0.93, 1.07, 0.95]

    private var smoothedRPM: Float = 900.0
    private var smoothedRPMNorm: Float = 0.1
    private var smoothedThrottle: Float = 0.0
    private var smoothedSpeed: Float = 0.0
    private var smoothedMaster: Float = 0.0
    private var smoothedShiftCut: Float = 1.0
    private var smoothedRumble: Float = 0.0
    private var smoothedScrub: Float = 0.0
    private var smoothedOverpass: Float = 0.0
    private var postShiftSwell: Float = 0.0
    private var shiftBrapEnv: Float = 0.0
    private var bovEnvelope: Float = 0.0

    // Multi-band exhaust formant & acoustic filter states
    private var lp1: Float = 0.0
    private var lp2: Float = 0.0
    private var bodyBP1: Float = 0.0
    private var bodyBP2: Float = 0.0
    private var midBP1: Float = 0.0
    private var midBP2: Float = 0.0
    private var raspBP1: Float = 0.0
    private var raspBP2: Float = 0.0
    private var intakeBP1: Float = 0.0
    private var intakeBP2: Float = 0.0
    private var speakerHP: Float = 0.0
    private var windLP: Float = 0.0
    private var windHP: Float = 0.0
    private var roadLP: Float = 0.0
    private var roadHP: Float = 0.0
    private var scrubBP1: Float = 0.0
    private var scrubBP2: Float = 0.0
    private var crashLP: Float = 0.0
    private var crashMetal1: Float = 0.0
    private var crashMetal2: Float = 0.0
    private var crashSkid1: Float = 0.0
    private var crashSkid2: Float = 0.0

    // Crash envelope
    private var crashAge: Float = 99.0
    private var crashIntensity: Float = 0.0

    // Exhaust pop & Doppler pass voices
    private var pops: [PopEvent] = Array(repeating: PopEvent(), count: 8)
    private var whooshes: [WhooshVoice] = Array(repeating: WhooshVoice(), count: 4)

    // Fast xorshift PRNG for noise (no allocations, audio-thread safe)
    private var rngState: UInt32 = 0x5EED_CAFE

    // Observers & showroom preview state
    private var observers: [NSObjectProtocol] = []
    private var revTimer: Timer?
    private var showroomTriggeredPop: Bool = false

    init() {
        setupAudioSession()
        detectOutputRoute()
        rebuildGraph()
        observeSystemEvents()
    }

    deinit {
        revTimer?.invalidate()
        revTimer = nil
        if let cfgObs = configChangeObserver {
            NotificationCenter.default.removeObserver(cfgObs)
        }
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        observers.removeAll()
        engine.stop()
        if let node = sourceNode {
            engine.detach(node)
            sourceNode = nil
        }
        isRunning = false
        shouldBeRunning = false
    }

    private func setupAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
        } catch {
            // Non-fatal on restricted environments
        }
    }

    private func detectOutputRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let builtIn = outputs.isEmpty || outputs.contains(where: { $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver })
        shared.withLock { $0.isBuiltInSpeaker = builtIn }
    }

    private func observeSystemEvents() {
        let nc = NotificationCenter.default

        observers.append(nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self,
                  let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            if type == .began {
                self.engine.pause()
                self.isRunning = false
            } else if type == .ended && self.shouldBeRunning {
                self.restartAfterRouteOrConfigChange()
            }
        })

        observers.append(nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.detectOutputRoute()
            if self.shouldBeRunning {
                self.restartAfterRouteOrConfigChange()
            }
        })

        attachEngineConfigObserver()

        observers.append(nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.revTimer?.invalidate()
            self.engine.stop()
            self.isRunning = false
            self.shouldBeRunning = false
            self.sourceNode = nil
            self.engine = AVAudioEngine()
            self.attachEngineConfigObserver()
            self.detectOutputRoute()
            self.rebuildGraph()
        })
    }

    private func attachEngineConfigObserver() {
        let nc = NotificationCenter.default
        if let existing = configChangeObserver {
            nc.removeObserver(existing)
        }
        configChangeObserver = nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.detectOutputRoute()
            if self.shouldBeRunning {
                self.restartAfterRouteOrConfigChange()
            }
        }
    }

    private func restartAfterRouteOrConfigChange() {
        engine.stop()
        isRunning = false
        rebuildGraph()
        start()
    }

    /// Plays a punchy showroom rev-blip (idle -> sharp bark to redline -> overrun crackles -> idle).
    func playShowroomRev(for car: CarSpec, volume: Float) {
        revTimer?.invalidate()
        showroomTriggeredPop = false
        start()
        let startTime = Date()
        let isRaptor = (car.engineProfile == .superchargedV8)
        let duration: TimeInterval = isRaptor ? 2.45 : 2.05

        revTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self = self else { timer.invalidate(); return }
            let t = Date().timeIntervalSince(startTime)
            if t >= duration {
                timer.invalidate()
                self.update(telemetry: AudioTelemetry(
                    rpm: car.idleRPM,
                    rpmNormalized: 0.05,
                    throttle: 0,
                    speedKmh: 0,
                    isShifting: false,
                    isOnRevLimiter: false,
                    tireScrub: 0,
                    onRumbleStrip: false,
                    isCockpit: false,
                    overpassResonance: 0,
                    profile: car.engineProfile,
                    masterVolume: volume,
                    isMuted: true
                ))
                self.stop()
                return
            }

            let rpm: Float
            let load: Float
            if isRaptor {
                // Big-block Raptor showcase: brief menacing cam-lope idle -> explosive roar to redline -> shotgun overrun!
                if t < 0.32 {
                    rpm = car.idleRPM
                    load = 0.06
                } else if t < 1.04 {
                    let p = Float((t - 0.32) / 0.72)
                    let eased = 1.0 - powf(1.0 - p, 1.7)
                    rpm = car.idleRPM + (car.redlineRPM * 0.96 - car.idleRPM) * eased
                    load = 1.0
                } else if t < 1.22 {
                    rpm = car.redlineRPM * 0.96
                    load = 0.88
                } else {
                    if !self.showroomTriggeredPop {
                        self.showroomTriggeredPop = true
                        self.triggerOverrunCrackles(withBOV: false)
                    }
                    let p = Float((t - 1.22) / (duration - 1.22))
                    rpm = car.idleRPM + (car.redlineRPM * 0.96 - car.idleRPM) * expf(-p * 2.9)
                    load = 0.04
                }
            } else {
                if t < 0.52 {
                    let p = Float(t / 0.52)
                    let eased = 1.0 - (1.0 - p) * (1.0 - p)
                    rpm = car.idleRPM + (car.redlineRPM * 0.93 - car.idleRPM) * eased
                    load = 1.0
                } else if t < 0.72 {
                    rpm = car.redlineRPM * 0.93
                    load = 0.85
                } else {
                    if !self.showroomTriggeredPop {
                        self.showroomTriggeredPop = true
                        self.triggerOverrunCrackles(withBOV: car.engineProfile == .hyperJetV12)
                    }
                    let p = Float((t - 0.72) / (duration - 0.72))
                    rpm = car.idleRPM + (car.redlineRPM * 0.93 - car.idleRPM) * expf(-p * 3.0)
                    load = 0.04
                }
            }

            let fadeOut: Float = t > (duration - 0.35) ? Float((duration - t) / 0.35) : 1.0
            let rpmNorm = min(max((rpm - car.idleRPM) / max(car.redlineRPM - car.idleRPM, 1.0), 0.0), 1.0)
            self.update(telemetry: AudioTelemetry(
                rpm: rpm,
                rpmNormalized: rpmNorm,
                throttle: load,
                speedKmh: 0,
                isShifting: false,
                isOnRevLimiter: false,
                tireScrub: 0,
                onRumbleStrip: false,
                isCockpit: false,
                overpassResonance: isRaptor ? 0.22 : 0.15,
                profile: car.engineProfile,
                masterVolume: volume * fadeOut * (isRaptor ? 0.96 : 0.92),
                isMuted: false
            ))
        }
    }

    private func rebuildGraph() {
        if let existing = sourceNode {
            engine.detach(existing)
            sourceNode = nil
        }

        let mainMixer = engine.mainMixerNode
        let outFormat = engine.outputNode.outputFormat(forBus: 0)
        let sampleRate = outFormat.sampleRate > 8000 ? outFormat.sampleRate : 44100.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            return
        }

        let invSR = Float(1.0 / sampleRate)
        let sampleRateF = Float(sampleRate)
        let srScale = Float(44100.0 / sampleRate)
        let twoPi = Double.pi * 2.0
        let twoPiF = Float.pi * 2.0

        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }

            let snapshot: AudioSharedState = self.shared.withLock { state in
                let copy = state
                state.pendingUpshift = 0.0
                state.pendingDownshift = 0.0
                state.pendingOverrun = false
                state.pendingBOV = false
                state.pendingCrash = 0.0
                state.pendingWhoosh0.active = false
                state.pendingWhoosh1.active = false
                state.pendingWhoosh2.active = false
                state.pendingWhoosh3.active = false
                return copy
            }
            let snap = snapshot.telemetry
            let speakerMode = snapshot.isBuiltInSpeaker
            let upKick = snapshot.pendingUpshift
            let downKick = snapshot.pendingDownshift
            let overrun = snapshot.pendingOverrun
            let bov = snapshot.pendingBOV
            let crashKick = snapshot.pendingCrash
            let pw0 = snapshot.pendingWhoosh0
            let pw1 = snapshot.pendingWhoosh1
            let pw2 = snapshot.pendingWhoosh2
            let pw3 = snapshot.pendingWhoosh3

            // Queue triggered one-shots on audio thread
            if upKick > 0.01 {
                // Visceral DCT / Sequential upshift BRAP + crisp exhaust crack!
                self.shiftBrapEnv = min(1.0, upKick * 1.1)
                if snap.profile == .superchargedV8 {
                    self.spawnPop(intensity: upKick * 1.50, duration: 0.088, delay: 0.0, centerFreq: 155.0 + self.randUnit() * 95.0)
                    self.spawnPop(intensity: upKick * 1.00, duration: 0.058, delay: 0.025, centerFreq: 380.0 + self.randUnit() * 140.0)
                } else {
                    self.spawnPop(intensity: upKick * 1.30, duration: 0.068, delay: 0.0, centerFreq: 260.0 + self.randUnit() * 140.0)
                    self.spawnPop(intensity: upKick * 0.85, duration: 0.052, delay: 0.024, centerFreq: 480.0 + self.randUnit() * 200.0)
                }
                self.postShiftSwell = min(1.0, upKick * 0.95)
                if snap.profile == .hyperJetV12 {
                    self.bovEnvelope = max(self.bovEnvelope, 0.85)
                }
            }
            if downKick > 0.01 {
                // Aggressive rev-matched downshift bark + burble pops
                if snap.profile == .superchargedV8 {
                    self.spawnPop(intensity: downKick * 1.10, duration: 0.072, delay: 0.014, centerFreq: 190.0 + self.randUnit() * 140.0)
                    self.spawnPop(intensity: downKick * 0.70, duration: 0.054, delay: 0.058, centerFreq: 340.0 + self.randUnit() * 160.0)
                } else {
                    self.spawnPop(intensity: downKick * 1.05, duration: 0.064, delay: 0.014, centerFreq: 310.0 + self.randUnit() * 160.0)
                    self.spawnPop(intensity: downKick * 0.65, duration: 0.048, delay: 0.058, centerFreq: 460.0 + self.randUnit() * 180.0)
                }
            }
            if overrun {
                // Organic overrun exhaust crackle train (deeper rolling big-block burbles for Raptor!)
                let isRaptor = (snap.profile == .superchargedV8)
                let count = (isRaptor ? 5 : 4) + Int(self.randUnit() * 3.0)
                var d: Float = 0.022
                for _ in 0..<count {
                    let freq = isRaptor ? (145.0 + self.randUnit() * 280.0) : (240.0 + self.randUnit() * 520.0)
                    let inten = isRaptor ? (0.52 + self.randUnit() * 0.46) : (0.36 + self.randUnit() * 0.48)
                    self.spawnPop(intensity: inten, duration: isRaptor ? 0.068 : 0.046, delay: d, centerFreq: freq)
                    d += isRaptor ? (0.046 + self.randUnit() * 0.095) : (0.048 + self.randUnit() * 0.105)
                }
            }
            if bov {
                self.bovEnvelope = 1.0
            }
            if crashKick > 0.01 {
                self.crashAge = 0.0
                self.crashIntensity = crashKick
            }
            if pw0.active { self.spawnWhoosh(pw0) }
            if pw1.active { self.spawnWhoosh(pw1) }
            if pw2.active { self.spawnWhoosh(pw2) }
            if pw3.active { self.spawnWhoosh(pw3) }

            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard abl.count >= 2,
                  let leftPtr = abl[0].mData?.assumingMemoryBound(to: Float.self),
                  let rightPtr = abl[1].mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }

            let targetMaster: Float = snap.isMuted ? 0.0 : snap.masterVolume
            let targetShiftCut: Float = snap.isShifting ? 0.16 : 1.0
            let targetRumble: Float = snap.onRumbleStrip ? 1.0 : 0.0

            let rpmSmooth = min(1.0, 210.0 * invSR)
            let ctrlSmooth = min(1.0, 165.0 * invSR)
            let cutSmooth = min(1.0, 440.0 * invSR)

            for frame in 0..<Int(frameCount) {
                self.smoothedRPM += (snap.rpm - self.smoothedRPM) * rpmSmooth
                self.smoothedRPMNorm += (snap.rpmNormalized - self.smoothedRPMNorm) * ctrlSmooth
                self.smoothedThrottle += (snap.throttle - self.smoothedThrottle) * ctrlSmooth
                self.smoothedSpeed += (snap.speedKmh - self.smoothedSpeed) * (90.0 * invSR)
                self.smoothedMaster += (targetMaster - self.smoothedMaster) * ctrlSmooth
                self.smoothedShiftCut += (targetShiftCut - self.smoothedShiftCut) * cutSmooth
                self.smoothedRumble += (targetRumble - self.smoothedRumble) * ctrlSmooth
                self.smoothedScrub += (snap.tireScrub - self.smoothedScrub) * ctrlSmooth
                self.smoothedOverpass += (snap.overpassResonance - self.smoothedOverpass) * (60.0 * invSR)
                self.postShiftSwell *= (1.0 - 7.0 * invSR)
                self.shiftBrapEnv *= (1.0 - 24.0 * invSR)
                self.bovEnvelope *= (1.0 - 4.8 * invSR)

                if self.smoothedMaster < 0.0005 {
                    if self.crashAge < 0.78 { self.crashAge += invSR }
                    for idx in 0..<self.pops.count where self.pops[idx].active {
                        if self.pops[idx].delay > 0 {
                            self.pops[idx].delay -= invSR
                        } else {
                            self.pops[idx].age += invSR
                            if self.pops[idx].age >= self.pops[idx].duration {
                                self.pops[idx].active = false
                            }
                        }
                    }
                    for idx in 0..<self.whooshes.count where self.whooshes[idx].active {
                        self.whooshes[idx].age += invSR
                        if self.whooshes[idx].age >= self.whooshes[idx].duration {
                            self.whooshes[idx].active = false
                        }
                    }
                    self.pipeL[self.pipeIdx] = 0
                    self.pipeR[self.pipeIdx] = 0
                    self.pipeIdx = (self.pipeIdx + 1) & 255
                    self.pipeLPL = 0
                    self.pipeLPR = 0
                    self.raptorDCHP = 0
                    leftPtr[frame] = 0
                    rightPtr[frame] = 0
                    continue
                }

                let rpm = max(self.smoothedRPM, 650.0)
                let rpmNorm = self.smoothedRPMNorm
                let load = self.smoothedThrottle
                let speed = self.smoothedSpeed
                let noise = self.nextNoise()

                // --- 1. COMBUSTION PULSE + MULTI-CHAMBER FORMANT ENGINE SYNTHESIS ---
                let firingMult: Double
                switch snap.profile {
                case .superchargedV8: firingMult = 4.0 / 60.0
                case .highRevV10:     firingMult = 5.0 / 60.0
                case .hyperJetV12:    firingMult = 6.0 / 60.0
                }

                let fundamentalHz = Double(rpm) * firingMult
                self.enginePhase += twoPi * fundamentalHz * Double(invSR)
                if self.enginePhase > twoPi * 1024.0 { self.enginePhase -= twoPi * 1024.0 }

                self.subPhase += twoPi * (fundamentalHz * 0.5) * Double(invSR)
                // Wrap at 1000 full cycles so 1.0x, 0.5x, and V10 0.4x multipliers stay phase-continuous!
                if self.subPhase > twoPi * 1000.0 { self.subPhase -= twoPi * 1000.0 }

                // Per-firing-event normalized cycle [0, 1) for realistic asymmetric cylinder combustion spikes!
                self.cyclePhase += fundamentalHz * Double(invSR)
                if self.cyclePhase >= 1.0 {
                    self.cyclePhase -= floor(self.cyclePhase)
                    // Subtle organic cylinder-to-cylinder pressure jitter (real mechanical life!)
                    let jitterAmt: Float = 0.08 + (1.0 - rpmNorm) * 0.12
                    self.cylJitter = 1.0 + (self.nextNoise() * jitterAmt)
                }

                let p = self.enginePhase
                let sp = self.subPhase
                let cf = Float(self.cyclePhase) // 0..1 within each cylinder firing event!
                // Asymmetric combustion pressure impulse (sharp ignition front, resonant tail!)
                let combustionPulse = (expf(-cf * 4.8) * sinf(cf * Float.pi * 2.0) * 1.45 - 0.18) * self.cylJitter

                var engRaw: Float = 0.0
                var forcedInductionPost: Float = 0.0
                var intakeSig: Float = 0.0

                switch snap.profile {
                case .hyperJetV12:
                    // 6.5L Stratospheric 10,800 RPM Twin-Turbo Hybrid V12: spine-chilling F1/Jesko shriek + high-boost turbine jet spool!
                    let v12Scream = Float(0.88 + 0.12 * sin(sp * 0.5))
                    let h05 = Float(sin(sp)) * (0.18 - 0.06 * rpmNorm)
                    let h1  = Float(sin(p)) * 0.52
                    let h15 = Float(sin(p * 1.5 + 0.12)) * (0.28 + 0.28 * load)
                    let h2  = Float(sin(p * 2.0 + 0.22)) * (0.42 + 0.34 * load)
                    let h3  = Float(sin(p * 3.0)) * (0.26 + 0.32 * load * (0.45 + 0.55 * rpmNorm))
                    let h4  = Float(sin(p * 4.0 + 0.25)) * (0.16 + 0.24 * load * rpmNorm)
                    let h5  = Float(sin(p * 5.0)) * (0.08 + 0.18 * load * rpmNorm)
                    let harmonicBed = (h05 + h1 + h15 + h2 + h3 + h4 + h5) * v12Scream
                    engRaw = harmonicBed * 0.62 + combustionPulse * (0.38 + 0.36 * load)

                    // Carbon airbox induction roar + high-RPM shriek
                    let barkF = min(0.82, 2.0 * Float.pi * (1100.0 + rpmNorm * 1350.0) * invSR)
                    let barkIn = (combustionPulse * 0.60 + Float(sin(p * 3.0)) * 0.45 + noise * 0.26) * load
                    self.intakeBP1 += barkF * (barkIn - self.intakeBP1 - 0.28 * self.intakeBP2)
                    self.intakeBP2 += barkF * self.intakeBP1
                    intakeSig = self.intakeBP1 * (0.12 + 0.22 * rpmNorm) * load

                    // Twin-turbo high-pressure jet turbine spool + sharp compressor-surge flutter on upshift/lift!
                    let turboHz = Double(2400.0 + rpm * 0.54 + load * 1150.0)
                    self.turboPhase += twoPi * turboHz * Double(invSR)
                    if self.turboPhase > twoPi * 1024.0 { self.turboPhase -= twoPi * 1024.0 }
                    let spoolAmt = max(0, (rpm - 2200.0) / 5600.0) * load * 0.068
                    forcedInductionPost += Float(sin(self.turboPhase)) * spoolAmt

                    // Straight-cut sequential transmission whine at extreme 350–600 km/h speeds
                    let whineHz = Double(580.0 + speed * 4.6 + rpm * 0.08)
                    self.gearWhinePhase += twoPi * whineHz * Double(invSR)
                    if self.gearWhinePhase > twoPi * 1024.0 { self.gearWhinePhase -= twoPi * 1024.0 }
                    let whineAmt = min(1.0, speed / 240.0) * (0.014 + 0.026 * load) * (snap.isCockpit ? 1.25 : 0.72)
                    forcedInductionPost += Float(sin(self.gearWhinePhase)) * whineAmt

                    if self.bovEnvelope > 0.015 {
                        self.bovPhase += twoPi * 18.5 * Double(invSR)
                        if self.bovPhase > twoPi * 1024.0 { self.bovPhase -= twoPi * 1024.0 }
                        let flutter = max(0.0, Float(sin(self.bovPhase)))
                        let airChirp = (Float(sin(self.turboPhase * 1.15)) * 0.65 + noise * 0.35)
                        forcedInductionPost += airChirp * self.bovEnvelope * (0.35 + 0.65 * flutter) * 0.105
                    }

                case .highRevV10:
                    // 5.2L Screaming Exotic V10: raw low-mid growl -> spine-tingling singing 9200 RPM howl!
                    let v10Ripple = Float(0.86 + 0.14 * sin(sp * 0.4))
                    let h05 = Float(sin(sp)) * (0.24 - 0.06 * rpmNorm)
                    let h1  = Float(sin(p)) * 0.50
                    let h15 = Float(sin(p * 1.5 + 0.15)) * (0.34 + 0.30 * load)
                    let h2  = Float(sin(p * 2.0 + 0.25)) * (0.38 + 0.32 * load)
                    let h25 = Float(sin(p * 2.5 + 0.4)) * (0.24 + 0.30 * load * (0.5 + 0.5 * rpmNorm))
                    let h3  = Float(sin(p * 3.0)) * (0.22 + 0.28 * load)
                    let h4  = Float(sin(p * 4.0 + 0.3)) * (0.12 + 0.22 * load * rpmNorm)
                    let h5  = Float(sin(p * 5.0)) * (0.06 + 0.16 * load * rpmNorm)
                    let harmonicBed = (h05 + h1 + h15 + h2 + h25 + h3 + h4 + h5) * v10Ripple
                    engRaw = harmonicBed * 0.62 + combustionPulse * (0.40 + 0.34 * load)

                    // Carbon airbox induction roar (opens fiercely under WOT!)
                    let barkF = min(0.80, 2.0 * Float.pi * (950.0 + rpmNorm * 1150.0) * invSR)
                    let barkIn = (combustionPulse * 0.65 + Float(sin(p * 2.5)) * 0.45 + noise * 0.28) * load
                    self.intakeBP1 += barkF * (barkIn - self.intakeBP1 - 0.30 * self.intakeBP2)
                    self.intakeBP2 += barkF * self.intakeBP1
                    intakeSig = self.intakeBP1 * (0.11 + 0.19 * rpmNorm) * load

                    // Subtle racing sequential gearbox straight-cut whine!
                    let whineHz = Double(520.0 + speed * 5.8 + rpm * 0.09)
                    self.gearWhinePhase += twoPi * whineHz * Double(invSR)
                    if self.gearWhinePhase > twoPi * 1024.0 { self.gearWhinePhase -= twoPi * 1024.0 }
                    let whineAmt = min(1.0, speed / 180.0) * (0.012 + 0.022 * load) * (snap.isCockpit ? 1.25 : 0.70)
                    forcedInductionPost += Float(sin(self.gearWhinePhase)) * whineAmt

                case .superchargedV8:
                    // Goliath Raptor-X: Physical-modeling big-block monster engine!
                    // Dual-bank uneven 720-deg cross-plane firing + cylinder-gated turbulent exhaust gas + dual metal tailpipe waveguides.
                    self.cycle720Phase += Double(rpm / 120.0) * Double(invSR)
                    if self.cycle720Phase >= 1.0 {
                        self.cycle720Phase -= floor(self.cycle720Phase)
                        let jAmt: Float = 0.10 + (1.0 - rpmNorm) * 0.16
                        for k in 0..<8 {
                            self.raptorCylJit[k] = 1.0 + self.nextNoise() * jAmt
                        }
                    }
                    let c720 = Float(self.cycle720Phase)

                    // Shaped turbulent hot exhaust gas (raw breathing roar modulated by every cylinder valve opening!)
                    self.gasLP += min(0.85, (0.18 + 0.30 * load + 0.16 * rpmNorm) * srScale) * (noise - self.gasLP)
                    self.gasHP += min(0.50, 0.024 * srScale) * (self.gasLP - self.gasHP)
                    let turb = self.gasLP - self.gasHP

                    let decay: Float = 28.0 - 11.0 * rpmNorm
                    var pulseL: Float = 0.0
                    var envL: Float = 0.0
                    for idx in 0..<4 {
                        var dtC = c720 - Self.raptorLeftFires[idx]
                        if dtC < 0.0 { dtC += 1.0 }
                        if dtC < 0.24 {
                            let amp = Self.raptorAmpL[idx] * self.raptorCylJit[idx]
                            let e = expf(-dtC * decay)
                            let w = sinf(dtC * twoPiF * 7.2) * 0.72 + sinf(dtC * twoPiF * 14.4 + 0.4) * 0.28
                            pulseL += (e * (0.48 + 0.90 * w)) * amp
                            envL += e * amp
                        }
                    }

                    var pulseR: Float = 0.0
                    var envR: Float = 0.0
                    for idx in 0..<4 {
                        var dtC = c720 - Self.raptorRightFires[idx]
                        if dtC < 0.0 { dtC += 1.0 }
                        if dtC < 0.24 {
                            let amp = Self.raptorAmpR[idx] * self.raptorCylJit[idx + 4]
                            let e = expf(-dtC * decay)
                            let w = sinf(dtC * twoPiF * 7.6 + 0.2) * 0.72 + sinf(dtC * twoPiF * 15.2 + 0.5) * 0.28
                            pulseR += (e * (0.48 + 0.90 * w)) * amp
                            envR += e * amp
                        }
                    }

                    // Deep crankshaft weight + rich multi-cylinder firing harmonic swell on rev-up!
                    let crankThump =
                        sinf(c720 * twoPiF * 4.0) * (0.36 + 0.24 * load)
                        + sinf(c720 * twoPiF * 2.0 + 0.3) * (0.30 - 0.08 * rpmNorm)
                        + sinf(c720 * twoPiF * 8.0 + 0.15) * (0.28 + 0.30 * load)
                        + sinf(c720 * twoPiF * 12.0 + 0.4) * (0.12 + 0.24 * load * (0.35 + 0.65 * rpmNorm))
                        + sinf(c720 * twoPiF * 16.0 + 0.2) * (0.05 + 0.18 * load * rpmNorm)

                    let gasMix = 0.52 + 1.05 * load + 0.42 * rpmNorm
                    let bankLIn = pulseL * (0.76 + 0.46 * load) + turb * envL * gasMix + crankThump * 0.58
                    let bankRIn = pulseR * (0.76 + 0.46 * load) + turb * envR * gasMix + crankThump * 0.58

                    // Dual metal exhaust-pipe waveguide resonators (Left ~2.68ms, Right ~3.17ms + H-pipe cross-coupling!)
                    let dL = min(250, max(12, Int((0.00268 - 0.00041 * rpmNorm) * sampleRateF)))
                    let dR = min(250, max(12, Int((0.00317 - 0.00045 * rpmNorm) * sampleRateF)))
                    let tapL = self.pipeL[(self.pipeIdx - dL) & 255]
                    let tapR = self.pipeR[(self.pipeIdx - dR) & 255]
                    let pipeDamp = min(0.85, 0.38 * srScale)
                    self.pipeLPL += pipeDamp * (tapL - self.pipeLPL)
                    self.pipeLPR += pipeDamp * (tapR - self.pipeLPR)
                    let fbGain: Float = 0.45 + 0.14 * load
                    let pipeValL = bankLIn + self.pipeLPL * fbGain + self.pipeLPR * 0.12
                    let pipeValR = bankRIn + self.pipeLPR * fbGain + self.pipeLPL * 0.12
                    self.pipeL[self.pipeIdx] = min(3.2, max(-3.2, pipeValL))
                    self.pipeR[self.pipeIdx] = min(3.2, max(-3.2, pipeValR))
                    self.pipeIdx = (self.pipeIdx + 1) & 255

                    // Strip inaudible <36Hz DC offset so soft-limiter stays punchy and clean!
                    let rawSum = (pipeValL + pipeValR) * 0.54
                    let dcAlpha = min(0.25, twoPiF * 36.0 * invSR)
                    self.raptorDCHP += dcAlpha * (rawSum - self.raptorDCHP)
                    engRaw = rawSum - self.raptorDCHP

                    // Deep cavernous open-hood intake roar under throttle!
                    let inF = min(0.72, twoPiF * (380.0 + rpmNorm * 860.0) * invSR)
                    let inSrc = ((pulseL + pulseR) * 0.38 + turb * (0.70 + 0.60 * (envL + envR) * 0.5)) * load
                    self.intakeBP1 += inF * (inSrc - self.intakeBP1 - 0.42 * self.intakeBP2)
                    self.intakeBP2 += inF * self.intakeBP1
                    intakeSig = self.intakeBP1 * (0.24 + 0.28 * rpmNorm) * load
                }

                // Shift ignition-retard BRAP grit + asymmetric exhaust soft-clipping saturation
                let isRaptor = (snap.profile == .superchargedV8)
                let brapGrit = self.shiftBrapEnv * (isRaptor ? 0.58 : 0.42) * (Float(sin(sp)) + noise * 0.6)
                if !isRaptor {
                    engRaw += noise * (0.045 + 0.095 * load)
                }
                engRaw += brapGrit
                let drive = isRaptor ? (1.42 + 1.85 * load + 0.42 * rpmNorm) : (1.25 + 1.55 * load + 0.35 * rpmNorm)
                let asymBias: Float = isRaptor ? (0.14 * load) : (0.12 * load)
                // Asymmetric waveshaping adds rich even + odd real-world exhaust harmonics!
                let saturated = tanhf((engRaw + asymBias) * drive) - tanhf(asymBias * drive)

                // Three-band Resonant Exhaust Formant Shaping (Chest Boom + Mid Growl + High Metallic Rasp!)
                let bodyHz: Float
                let midHz: Float
                let raspHz: Float
                let baseCutoffHz: Float
                switch snap.profile {
                case .hyperJetV12:
                    bodyHz = 215.0 + rpmNorm * 145.0
                    midHz = 640.0 + load * 480.0 + rpmNorm * 560.0
                    raspHz = 1750.0 + rpmNorm * 1250.0
                    baseCutoffHz = 720.0 + load * 2400.0 + rpmNorm * 2200.0
                case .highRevV10:
                    bodyHz = 195.0 + rpmNorm * 120.0
                    midHz = 560.0 + load * 420.0 + rpmNorm * 480.0
                    raspHz = 1550.0 + rpmNorm * 1100.0
                    baseCutoffHz = 620.0 + load * 2100.0 + rpmNorm * 1950.0
                case .superchargedV8:
                    bodyHz = 128.0 + rpmNorm * 72.0
                    midHz = 380.0 + load * 290.0 + rpmNorm * 360.0
                    raspHz = 1120.0 + rpmNorm * 920.0
                    baseCutoffHz = 620.0 + load * 2100.0 + rpmNorm * 1850.0
                }

                // Main warm exhaust body low-pass
                let lpfCut = baseCutoffHz * (snap.isCockpit ? (isRaptor ? 0.94 : 0.88) : 1.04)
                let alpha = min(0.84, max(0.02, 2.0 * Float.pi * lpfCut * invSR / (1.0 + 2.0 * Float.pi * lpfCut * invSR)))
                self.lp1 += alpha * (saturated - self.lp1)
                self.lp2 += alpha * (self.lp1 - self.lp2)

                // Exhaust chamber resonance bandpass 1 (deep chest punch)
                let fBody = min(0.45, 2.0 * Float.pi * bodyHz * invSR)
                self.bodyBP1 += fBody * (saturated - self.bodyBP1 - (isRaptor ? 0.48 : 0.52) * self.bodyBP2)
                self.bodyBP2 += fBody * self.bodyBP1

                // Exhaust pipe growl formant bandpass 2 (signature throatiness!)
                let fMid = min(0.65, 2.0 * Float.pi * midHz * invSR)
                self.midBP1 += fMid * (saturated - self.midBP1 - 0.46 * self.midBP2)
                self.midBP2 += fMid * self.midBP1

                // Upper metallic exhaust rasp (opens up cleanly under high-RPM load!)
                let fRasp = min(0.78, 2.0 * Float.pi * raspHz * invSR)
                self.raspBP1 += fRasp * (saturated - self.raspBP1 - 0.42 * self.raspBP2)
                self.raspBP2 += fRasp * self.raspBP1

                let raspMix = isRaptor
                    ? (0.08 + 0.28 * load * (0.25 + 0.75 * rpmNorm))
                    : ((0.04 + 0.16 * load * rpmNorm) * 1.48)
                let overpassBoost = 1.0 + self.smoothedOverpass * 0.36
                let shapedExhaust: Float
                if isRaptor {
                    shapedExhaust = self.lp2 * 0.78 + self.bodyBP1 * 0.56 + self.midBP1 * 0.42 * overpassBoost + self.raspBP1 * raspMix
                } else {
                    shapedExhaust = self.lp2 * 0.72 + self.bodyBP1 * 0.36 + self.midBP1 * 0.30 * overpassBoost + self.raspBP1 * raspMix
                }

                // Rev limiter bounce (~19 Hz ignition cut in manual mode)
                var limiterGate: Float = 1.0
                if snap.isOnRevLimiter {
                    self.limiterPhase += 19.0 * invSR
                    if self.limiterPhase >= 1.0 { self.limiterPhase -= 1.0 }
                    limiterGate = self.limiterPhase < 0.55 ? 1.0 : 0.08
                }

                let swell = 1.0 + self.postShiftSwell * 0.24
                let baseEngGain: Float = isRaptor
                    ? (0.38 + 0.30 * load + 0.15 * rpmNorm)
                    : (0.24 + 0.20 * load + 0.11 * rpmNorm)
                let engGain: Float = baseEngGain * self.smoothedShiftCut * limiterGate * swell * (1.0 + self.smoothedOverpass * 0.14)
                var engineOut = shapedExhaust * engGain + intakeSig * self.smoothedShiftCut * (snap.isCockpit ? 1.25 : 0.95) + forcedInductionPost

                // Built-in iPhone Speaker EQ: lower 92Hz cutoff for Raptor keeps full chest punch; 135Hz for hypercars!
                if speakerMode {
                    let spkCutHz: Float = isRaptor ? 92.0 : 135.0
                    let hpAlpha = min(0.25, 2.0 * Float.pi * spkCutHz * invSR)
                    self.speakerHP += hpAlpha * (engineOut - self.speakerHP)
                    engineOut = (engineOut - self.speakerHP) * (isRaptor ? 1.24 : 1.18)
                }

                var mono = engineOut

                // --- 2. RESONANT EXHAUST UPSHIFT BANGS & OVERRUN CRACKLES ---
                let popThumpHz: Float = isRaptor ? 68.0 : 84.0
                let popGain: Float = isRaptor ? 0.56 : 0.46
                for idx in 0..<self.pops.count where self.pops[idx].active {
                    if self.pops[idx].delay > 0 {
                        self.pops[idx].delay -= invSR
                        continue
                    }
                    self.pops[idx].age += invSR
                    let t = self.pops[idx].age / self.pops[idx].duration
                    if t >= 1.0 {
                        self.pops[idx].active = false
                    } else {
                        let attack = min(1.0, self.pops[idx].age / 0.0014)
                        let env = attack * expf(-t * (isRaptor ? 5.0 : 5.8)) * self.pops[idx].intensity
                        let pf = min(0.82, 2.0 * Float.pi * self.pops[idx].centerFreq * invSR)
                        self.pops[idx].bp1 += pf * (noise - self.pops[idx].bp1 - 0.26 * self.pops[idx].bp2)
                        self.pops[idx].bp2 += pf * self.pops[idx].bp1
                        let thump = sinf(self.pops[idx].age * 2.0 * Float.pi * popThumpHz) * expf(-t * (isRaptor ? 7.0 : 8.5))
                        mono += (self.pops[idx].bp1 * (isRaptor ? 0.76 : 0.74) + thump * (isRaptor ? 0.72 : 0.58)) * env * popGain
                    }
                }

                // --- 3. TIRE / ASPHALT ROAD ROAR + HIGH-SPEED WIND RUSH (scales cleanly up to 600 km/h!) ---
                let speedNorm = min(1.55, speed / 340.0)
                if speedNorm > 0.05 {
                    let rAlpha = min(0.35, 0.028 + speedNorm * 0.055)
                    self.roadLP += rAlpha * (noise - self.roadLP)
                    self.roadHP += 0.014 * (self.roadLP - self.roadHP)
                    let roadLevel = powf(speedNorm, 1.25) * (speakerMode ? 0.068 : 0.10) * (snap.isCockpit ? 0.85 : 1.0)
                    mono += (self.roadLP - self.roadHP) * roadLevel
                }

                let windNorm = min(1.65, max(0.0, (speed - 110.0) / 310.0))
                let windLevel = windNorm * windNorm * (speakerMode ? 0.11 : 0.17) * (snap.isCockpit ? 0.75 : 1.05)
                if windLevel > 0.001 {
                    let wAlpha = min(0.42, 0.036 + windNorm * 0.14)
                    self.windLP += wAlpha * (noise - self.windLP)
                    self.windHP += 0.008 * (self.windLP - self.windHP)
                    mono += (self.windLP - self.windHP) * windLevel
                }

                // --- 4. SHOULDER RUMBLE STRIP ---
                if self.smoothedRumble > 0.005 {
                    let rumbleHz = Double(28.0 + speed * 0.16)
                    self.rumblePhase += twoPi * rumbleHz * Double(invSR)
                    if self.rumblePhase > twoPi * 1024.0 { self.rumblePhase -= twoPi * 1024.0 }
                    mono += Float(sin(self.rumblePhase)) * 0.14 * self.smoothedRumble
                }

                // --- 5. HIGH-SPEED TIRE SCRUB ---
                if self.smoothedScrub > 0.015 {
                    let f = min(0.75, 2.0 * Float.pi * (900.0 + self.smoothedScrub * 340.0) * invSR)
                    self.scrubBP1 += f * (noise - self.scrubBP1 - 0.18 * self.scrubBP2)
                    self.scrubBP2 += f * self.scrubBP1
                    mono += self.scrubBP1 * self.smoothedScrub * 0.11
                }

                // --- 6. REALISTIC MULTI-LAYER COLLISION IMPACT (Sub Thud + Metallic Crumple + Tire Skid!) ---
                if self.crashAge < 0.78 {
                    self.crashAge += invSR
                    let env = expf(-self.crashAge * 7.2) * self.crashIntensity
                    let subBoom = sinf(self.crashAge * 2.0 * Float.pi * max(30.0, 92.0 - self.crashAge * 115.0))
                    let crunchPulse = 0.60 + 0.40 * sinf(self.crashAge * 160.0)
                    self.crashLP += 0.24 * (noise - self.crashLP)

                    // Metallic chassis crunch resonator (~720 Hz)
                    let mf = min(0.70, 2.0 * Float.pi * 720.0 * invSR)
                    self.crashMetal1 += mf * (noise * crunchPulse - self.crashMetal1 - 0.22 * self.crashMetal2)
                    self.crashMetal2 += mf * self.crashMetal1

                    // Post-impact locked-tire screech tail (~1050 Hz, fades over 0.75s)
                    let skidEnv = max(0.0, min(1.0, (self.crashAge - 0.04) * 8.0)) * expf(-self.crashAge * 3.8) * self.crashIntensity
                    let sf = min(0.75, 2.0 * Float.pi * (1080.0 - self.crashAge * 180.0) * invSR)
                    self.crashSkid1 += sf * (noise - self.crashSkid1 - 0.14 * self.crashSkid2)
                    self.crashSkid2 += sf * self.crashSkid1

                    mono += (subBoom * 0.62 + self.crashLP * crunchPulse * 0.72 + self.crashMetal1 * 0.48) * env * 0.56
                    mono += self.crashSkid1 * skidEnv * 0.18
                }

                var outL = mono
                var outR = mono

                // --- 7. REALISTIC STEREO DOPPLER TRAFFIC FLYBY (Pure Air-Wake Blast + Pitch-Drop Rumble, Zero Arcade Chime!) ---
                for idx in 0..<self.whooshes.count where self.whooshes[idx].active {
                    self.whooshes[idx].age += invSR
                    let t = self.whooshes[idx].age / self.whooshes[idx].duration
                    if t >= 1.0 {
                        self.whooshes[idx].active = false
                    } else {
                        let env = sinf(t * Float.pi) * self.whooshes[idx].intensity
                        // Realistic air-pressure swoosh sweeping downward in frequency as car passes
                        let cutoff = 0.28 * (1.0 - t * 0.76)
                        self.whooshes[idx].filterState += cutoff * (noise - self.whooshes[idx].filterState)
                        self.whooshes[idx].filterState2 += (cutoff * 0.55) * (self.whooshes[idx].filterState - self.whooshes[idx].filterState2)

                        // Realistic passing car exhaust/tire Doppler rumble dropping smoothly across the mirror
                        let dopplerRatio = 1.0 + (0.45 - t) * min(0.62, self.whooshes[idx].relSpeed / 110.0)
                        let toneHz = self.whooshes[idx].baseToneHz * dopplerRatio
                        self.whooshes[idx].tonePhase += Float(twoPi) * toneHz * invSR
                        let toneSig = (sinf(self.whooshes[idx].tonePhase) * 0.65 + sinf(self.whooshes[idx].tonePhase * 2.0) * 0.35) * 0.16

                        let sig = (self.whooshes[idx].filterState * 0.36 + self.whooshes[idx].filterState2 * 0.24 + toneSig) * env

                        let pan = self.whooshes[idx].pan * (0.45 + 0.55 * sinf(t * Float.pi))
                        let lGain = sqrtf(max(0.0, 0.5 * (1.0 - pan)))
                        let rGain = sqrtf(max(0.0, 0.5 * (1.0 + pan)))
                        outL += sig * lGain
                        outR += sig * rGain
                    }
                }

                // Clean warm mastering soft limiter
                let master = self.smoothedMaster
                leftPtr[frame] = tanhf(outL * master) * 0.90
                rightPtr[frame] = tanhf(outR * master) * 0.90
            }

            return noErr
        }

        self.sourceNode = node
        engine.attach(node)
        engine.connect(node, to: mainMixer, format: format)
        engine.prepare()
    }

    func start() {
        shouldBeRunning = true
        guard !isRunning else { return }
        setupAudioSession()
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            isRunning = true
        } catch {
            // Graceful fallback
        }
    }

    func stop() {
        shouldBeRunning = false
        revTimer?.invalidate()
        guard isRunning else { return }
        engine.stop()
        isRunning = false
    }

    func update(telemetry newTelemetry: AudioTelemetry) {
        shared.withLock { $0.telemetry = newTelemetry }
    }

    func triggerUpshift(intensity: Float) {
        shared.withLock { $0.pendingUpshift = max($0.pendingUpshift, intensity) }
    }

    func triggerDownshift(intensity: Float) {
        shared.withLock { $0.pendingDownshift = max($0.pendingDownshift, intensity) }
    }

    func triggerOverrunCrackles(withBOV: Bool = false) {
        shared.withLock { state in
            state.pendingOverrun = true
            if withBOV { state.pendingBOV = true }
        }
    }

    func triggerCrash(intensity: Float = 1.0) {
        shared.withLock { $0.pendingCrash = max($0.pendingCrash, intensity) }
    }

    func triggerDopplerPass(pan: Float, relativeSpeedMPS: Float, combo: Int, isScoringPass: Bool) {
        let boost: Float = isScoringPass ? 1.15 : 0.90
        let intensity = min(1.25, max(0.35, (relativeSpeedMPS / 44.0) * boost))
        let item = PendingWhoosh(
            active: true,
            pan: min(max(pan, -1.0), 1.0),
            intensity: intensity,
            relSpeed: relativeSpeedMPS
        )
        shared.withLock { state in
            if !state.pendingWhoosh0.active { state.pendingWhoosh0 = item }
            else if !state.pendingWhoosh1.active { state.pendingWhoosh1 = item }
            else if !state.pendingWhoosh2.active { state.pendingWhoosh2 = item }
            else if !state.pendingWhoosh3.active { state.pendingWhoosh3 = item }
        }
    }

    // Audio-thread helpers
    private func nextNoise() -> Float {
        var x = rngState
        x ^= x << 13
        x ^= x >> 17
        x ^= x << 5
        rngState = x
        return Float(Int32(bitPattern: x)) * (1.0 / Float(Int32.max))
    }

    private func randUnit() -> Float {
        0.5 * (nextNoise() + 1.0)
    }

    private func spawnPop(intensity: Float, duration: Float, delay: Float, centerFreq: Float) {
        for i in 0..<pops.count {
            if !pops[i].active {
                pops[i] = PopEvent(
                    active: true,
                    age: 0,
                    duration: duration,
                    intensity: intensity,
                    delay: delay,
                    centerFreq: centerFreq,
                    bp1: 0,
                    bp2: 0
                )
                return
            }
        }
    }

    private func spawnWhoosh(_ pw: PendingWhoosh) {
        let dur = min(0.34, max(0.16, 11.5 / max(pw.relSpeed, 15.0)))
        for i in 0..<whooshes.count {
            if !whooshes[i].active {
                whooshes[i] = WhooshVoice(
                    active: true,
                    age: 0.0,
                    duration: dur,
                    pan: pw.pan,
                    intensity: pw.intensity,
                    filterState: 0.0,
                    filterState2: 0.0,
                    tonePhase: 0.0,
                    baseToneHz: 112.0 + randUnit() * 38.0,
                    relSpeed: pw.relSpeed
                )
                return
            }
        }
    }
}
