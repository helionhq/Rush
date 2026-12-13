import AVFoundation
import Foundation
import os

struct AudioTelemetry {
    var rpm: Float = 900
    var rpmNormalized: Float = 0.1
    var throttle: Float = 0.0
    var speedKmh: Float = 0.0
    var isShifting: Bool = false
    var isOnRevLimiter: Bool = false
    var tireScrub: Float = 0.0
    var onRumbleStrip: Bool = false
    var profile: EngineSoundProfile = .twinTurboV8
    var masterVolume: Float = 0.85
    var isMuted: Bool = false
}

private struct PendingWhoosh {
    var active: Bool = false
    var pan: Float = 0.0
    var intensity: Float = 0.0
    var chimeFreq: Float = 0.0
    var relSpeed: Float = 35.0
}

private struct WhooshVoice {
    var active: Bool = false
    var age: Float = 0.0
    var duration: Float = 0.28
    var pan: Float = 0.0
    var intensity: Float = 0.0
    var filterState: Float = 0.0
    var tonePhase: Float = 0.0
    var baseToneHz: Float = 135.0
    var relSpeed: Float = 35.0
    var chimeFreq: Float = 0.0
    var chimePhase: Float = 0.0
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

final class EngineAudioEngine {
    private var engine = AVAudioEngine()
    private var sourceNode: AVAudioSourceNode?
    private var configChangeObserver: NSObjectProtocol?
    private var isRunning = false
    private var shouldBeRunning = false
    private var isBuiltInSpeaker = true

    // Heap-allocated unfair lock (safe against Swift exclusivity checks across render & game threads)
    private let lockPtr: UnsafeMutablePointer<os_unfair_lock_s> = {
        let ptr = UnsafeMutablePointer<os_unfair_lock_s>.allocate(capacity: 1)
        ptr.initialize(to: os_unfair_lock_s())
        return ptr
    }()

    // Thread-safe shared command/telemetry block (fixed inline storage -> ZERO audio-thread allocations!)
    private var telemetry = AudioTelemetry()
    private var pendingUpshift: Float = 0.0
    private var pendingDownshift: Float = 0.0
    private var pendingOverrun: Bool = false
    private var pendingBOV: Bool = false
    private var pendingCrash: Float = 0.0
    private var pendingWhoosh0 = PendingWhoosh()
    private var pendingWhoosh1 = PendingWhoosh()
    private var pendingWhoosh2 = PendingWhoosh()
    private var pendingWhoosh3 = PendingWhoosh()

    // Render-thread-only DSP state
    private var enginePhase: Double = 0.0
    private var subPhase: Double = 0.0
    private var turboPhase: Double = 0.0
    private var bovPhase: Double = 0.0
    private var rumblePhase: Double = 0.0
    private var limiterPhase: Float = 0.0
    private var smoothedRPM: Float = 900.0
    private var smoothedRPMNorm: Float = 0.1
    private var smoothedThrottle: Float = 0.0
    private var smoothedSpeed: Float = 0.0
    private var smoothedMaster: Float = 0.0
    private var smoothedShiftCut: Float = 1.0
    private var smoothedRumble: Float = 0.0
    private var smoothedScrub: Float = 0.0
    private var postShiftSwell: Float = 0.0
    private var bovEnvelope: Float = 0.0

    // Filter states
    private var lp1: Float = 0.0
    private var lp2: Float = 0.0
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

    // Crash envelope
    private var crashAge: Float = 99.0
    private var crashIntensity: Float = 0.0

    // Exhaust pop & Doppler pass voices
    private var pops: [PopEvent] = Array(repeating: PopEvent(), count: 8)
    private var whooshes: [WhooshVoice] = Array(repeating: WhooshVoice(), count: 4)

    // Fast xorshift PRNG for noise (no allocations, audio-thread safe)
    private var rngState: UInt32 = 0x5EED_CAFE

    // Observers & showroom preview state (properties -> Sendable-safe in Xcode 16!)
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
        if let cfgObs = configChangeObserver {
            NotificationCenter.default.removeObserver(cfgObs)
        }
        for obs in observers {
            NotificationCenter.default.removeObserver(obs)
        }
        stop()
        lockPtr.deinitialize(count: 1)
        lockPtr.deallocate()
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
        os_unfair_lock_lock(lockPtr)
        isBuiltInSpeaker = builtIn
        os_unfair_lock_unlock(lockPtr)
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
            // Media services reset invalidates the old AVAudioEngine; recreate it, clear running state,
            // and defer audio-session activation & playback until the next user action (resume/start/rev).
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

    /// Plays a punchy 1.9s showroom rev-blip (idle -> near redline -> exhaust overrun crackles -> fade out).
    func playShowroomRev(for car: CarSpec, volume: Float) {
        revTimer?.invalidate()
        showroomTriggeredPop = false
        start()
        let startTime = Date()
        let duration: TimeInterval = 1.95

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
                    profile: car.engineProfile,
                    masterVolume: volume,
                    isMuted: true
                ))
                self.stop()
                return
            }

            let rpm: Float
            let load: Float
            if t < 0.55 {
                let p = Float(t / 0.55)
                let eased = 1.0 - (1.0 - p) * (1.0 - p)
                rpm = car.idleRPM + (car.redlineRPM * 0.91 - car.idleRPM) * eased
                load = 1.0
            } else if t < 0.72 {
                rpm = car.redlineRPM * 0.91
                load = 0.85
            } else {
                if !self.showroomTriggeredPop {
                    self.showroomTriggeredPop = true
                    self.triggerOverrunCrackles(withBOV: car.engineProfile == .twinTurboV8)
                }
                let p = Float((t - 0.72) / (duration - 0.72))
                rpm = car.idleRPM + (car.redlineRPM * 0.91 - car.idleRPM) * expf(-p * 3.1)
                load = 0.04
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
                profile: car.engineProfile,
                masterVolume: volume * fadeOut * 0.88,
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
        let twoPi = Double.pi * 2.0

        let node = AVAudioSourceNode(format: format) { [weak self] _, _, frameCount, audioBufferList -> OSStatus in
            guard let self = self else { return noErr }

            // Lock-free snapshot of fixed-size telemetry + pending events (ZERO heap allocations!)
            os_unfair_lock_lock(self.lockPtr)
            let snap = self.telemetry
            let speakerMode = self.isBuiltInSpeaker
            let upKick = self.pendingUpshift
            let downKick = self.pendingDownshift
            let overrun = self.pendingOverrun
            let bov = self.pendingBOV
            let crashKick = self.pendingCrash
            let pw0 = self.pendingWhoosh0
            let pw1 = self.pendingWhoosh1
            let pw2 = self.pendingWhoosh2
            let pw3 = self.pendingWhoosh3
            self.pendingUpshift = 0.0
            self.pendingDownshift = 0.0
            self.pendingOverrun = false
            self.pendingBOV = false
            self.pendingCrash = 0.0
            self.pendingWhoosh0.active = false
            self.pendingWhoosh1.active = false
            self.pendingWhoosh2.active = false
            self.pendingWhoosh3.active = false
            os_unfair_lock_unlock(self.lockPtr)

            // Queue triggered one-shots on audio thread
            if upKick > 0.01 {
                // Crisp DCT upshift double-crack brap + post-shift load swell!
                self.spawnPop(intensity: upKick * 1.25, duration: 0.072, delay: 0.0, centerFreq: 320.0 + self.randUnit() * 140.0)
                self.spawnPop(intensity: upKick * 0.78, duration: 0.055, delay: 0.028, centerFreq: 520.0 + self.randUnit() * 180.0)
                self.postShiftSwell = min(1.0, upKick * 0.9)
            }
            if downKick > 0.01 {
                self.spawnPop(intensity: downKick * 0.85, duration: 0.062, delay: 0.018, centerFreq: 380.0 + self.randUnit() * 160.0)
            }
            if overrun {
                // Stochastic overrun exhaust crackle train (irregular bursts & doublets!)
                let count = 4 + Int(self.randUnit() * 3.0)
                var d: Float = 0.025
                for _ in 0..<count {
                    let freq = 280.0 + self.randUnit() * 540.0
                    let inten = 0.34 + self.randUnit() * 0.42
                    self.spawnPop(intensity: inten, duration: 0.042, delay: d, centerFreq: freq)
                    d += 0.055 + self.randUnit() * 0.115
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
            let targetShiftCut: Float = snap.isShifting ? 0.10 : 1.0
            let targetRumble: Float = snap.onRumbleStrip ? 1.0 : 0.0

            // Smooth coefficients calibrated to actual sample rate
            let rpmSmooth = min(1.0, 200.0 * invSR)
            let ctrlSmooth = min(1.0, 160.0 * invSR)
            let cutSmooth = min(1.0, 480.0 * invSR)  // crisp ~2ms DCT ignition cut ramp!

            for frame in 0..<Int(frameCount) {
                self.smoothedRPM += (snap.rpm - self.smoothedRPM) * rpmSmooth
                self.smoothedRPMNorm += (snap.rpmNormalized - self.smoothedRPMNorm) * ctrlSmooth
                self.smoothedThrottle += (snap.throttle - self.smoothedThrottle) * ctrlSmooth
                self.smoothedSpeed += (snap.speedKmh - self.smoothedSpeed) * (90.0 * invSR)
                self.smoothedMaster += (targetMaster - self.smoothedMaster) * ctrlSmooth
                self.smoothedShiftCut += (targetShiftCut - self.smoothedShiftCut) * cutSmooth
                self.smoothedRumble += (targetRumble - self.smoothedRumble) * ctrlSmooth
                self.smoothedScrub += (snap.tireScrub - self.smoothedScrub) * ctrlSmooth
                self.postShiftSwell *= (1.0 - 7.5 * invSR)
                self.bovEnvelope *= (1.0 - 5.2 * invSR)

                if self.smoothedMaster < 0.0005 {
                    // Advance & retire one-shot envelopes while muted so stale effects never resume after unmuting!
                    if self.crashAge < 0.52 {
                        self.crashAge += invSR
                    }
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
                    leftPtr[frame] = 0
                    rightPtr[frame] = 0
                    continue
                }

                let rpm = max(self.smoothedRPM, 650.0)
                let rpmNorm = self.smoothedRPMNorm
                let load = self.smoothedThrottle
                let speed = self.smoothedSpeed
                let noise = self.nextNoise()

                // --- 1. CORE MULTI-HARMONIC + FIRING-PULSE ENGINE SYNTHESIS ---
                let firingMult: Double
                switch snap.profile {
                case .twinTurboV8:    firingMult = 4.0 / 60.0
                case .highRevV10:     firingMult = 5.0 / 60.0
                case .superchargedV8: firingMult = 4.0 / 60.0
                }
                let fundamentalHz = Double(rpm) * firingMult
                self.enginePhase += twoPi * fundamentalHz * Double(invSR)
                if self.enginePhase > twoPi * 1024.0 { self.enginePhase -= twoPi * 1024.0 }

                self.subPhase += twoPi * (fundamentalHz * 0.5) * Double(invSR)
                if self.subPhase > twoPi * 1024.0 { self.subPhase -= twoPi * 1024.0 }

                let p = self.enginePhase
                let sp = self.subPhase
                var engSample: Float = 0.0
                var forcedInductionPostLPF: Float = 0.0
                var intakeSample: Float = 0.0

                switch snap.profile {
                case .twinTurboV8:
                    // Cross-plane V8 bank irregularity (L-R-L-L-R-L-R-R uneven pulse burble!)
                    let bankMod = Float(0.78 + 0.16 * sin(sp) + 0.09 * sin(sp * 0.5 + 0.8))
                    let h05 = Float(sin(sp)) * (0.44 - 0.10 * load)
                    let h1  = Float(sin(p)) * 0.54
                    let h15 = Float(sin(p * 1.5 + 0.4)) * (0.30 + 0.24 * load)
                    let h2  = Float(sin(p * 2.0)) * (0.36 + 0.26 * load)
                    let h3  = Float(sin(p * 3.0 + 0.7)) * (0.18 + 0.24 * load)
                    let h4  = Float(sin(p * 4.0)) * (0.09 + 0.16 * load)
                    engSample = (h05 + h1 + h15 + h2 + h3 + h4) * bankMod

                    // Twin-turbo spool whistle mixed AFTER exhaust LPF so it actually cuts through!
                    let turboHz = Double(2100.0 + rpm * 0.42 + load * 750.0)
                    self.turboPhase += twoPi * turboHz * Double(invSR)
                    if self.turboPhase > twoPi * 1024.0 { self.turboPhase -= twoPi * 1024.0 }
                    let spoolAmt = max(0, (rpm - 2200.0) / 5200.0) * load * 0.042
                    forcedInductionPostLPF += Float(sin(self.turboPhase)) * spoolAmt

                    // Subtle wastegate/BOV flutter on throttle lift
                    if self.bovEnvelope > 0.02 {
                        self.bovPhase += twoPi * 14.0 * Double(invSR)
                        let flutter = max(0.0, Float(sin(self.bovPhase)))
                        forcedInductionPostLPF += Float(sin(self.turboPhase * 1.15)) * self.bovEnvelope * flutter * 0.065
                    }

                case .highRevV10:
                    // 72-degree even-fire exotic V10 howl screaming to 9,200 RPM + resonant intake bark!
                    let h05 = Float(sin(sp)) * 0.18
                    let h1  = Float(sin(p)) * 0.56
                    let h15 = Float(sin(p * 1.5)) * (0.32 + 0.24 * load)
                    let h2  = Float(sin(p * 2.0 + 0.2)) * (0.38 + 0.28 * load)
                    let h25 = Float(sin(p * 2.5)) * (0.22 + 0.25 * load)
                    let h3  = Float(sin(p * 3.0)) * (0.20 + 0.26 * load)
                    let h4  = Float(sin(p * 4.0)) * (0.11 + 0.18 * load)
                    let h5  = Float(sin(p * 5.0)) * (0.06 + 0.12 * load)
                    engSample = (h05 + h1 + h15 + h2 + h25 + h3 + h4 + h5) * 0.90

                    // Intake induction howl formant (1.1 - 1.9 kHz)
                    let barkF = 2.0 * Float.pi * (1100.0 + rpmNorm * 850.0) * invSR
                    let barkIn = (Float(sin(p * 2.0)) + noise * 0.25) * load
                    self.intakeBP1 += barkF * (barkIn - self.intakeBP1 - 0.35 * self.intakeBP2)
                    self.intakeBP2 += barkF * self.intakeBP1
                    intakeSample = self.intakeBP1 * (0.08 + 0.14 * rpmNorm) * load

                case .superchargedV8:
                    // Heavy cross-plane Super-SUV V8 thunder + UNMISTAKABLE rising supercharger whine (post-LPF!)
                    let thump = Float(0.76 + 0.18 * sin(sp) + 0.08 * sin(sp * 0.5))
                    let h05 = Float(sin(sp)) * 0.56
                    let h1  = Float(sin(p)) * 0.58
                    let h15 = Float(sin(p * 1.5 + 0.3)) * (0.28 + 0.22 * load)
                    let h2  = Float(sin(p * 2.0)) * (0.32 + 0.24 * load)
                    let h3  = Float(sin(p * 3.0)) * (0.16 + 0.20 * load)
                    engSample = (h05 + h1 + h15 + h2 + h3) * thump

                    // Supercharger whine harmonic (tracks RPM cleanly AFTER exhaust LPF so you hear it scream!)
                    let scHz = Double(780.0 + rpm * 0.48)
                    self.turboPhase += twoPi * scHz * Double(invSR)
                    if self.turboPhase > twoPi * 1024.0 { self.turboPhase -= twoPi * 1024.0 }
                    let scGain = (0.018 + 0.095 * load) * min(1.0, rpm / 3800.0)
                    forcedInductionPostLPF += (Float(sin(self.turboPhase)) * 0.72 + Float(sin(self.turboPhase * 2.0)) * 0.28) * scGain
                }

                // Exhaust combustion grit + warm soft-clip saturation
                engSample += noise * (0.04 + 0.08 * load)
                let drive = 1.15 + 1.35 * load
                engSample = tanhf(engSample * drive)

                // Dynamic resonant exhaust tone filter
                let cutoffHz: Float
                switch snap.profile {
                case .twinTurboV8:    cutoffHz = 380.0 + load * 1200.0 + rpmNorm * 1050.0
                case .highRevV10:     cutoffHz = 540.0 + load * 1950.0 + rpmNorm * 1750.0
                case .superchargedV8: cutoffHz = 340.0 + load * 1100.0 + rpmNorm * 950.0
                }
                let alpha = min(0.85, max(0.02, 2.0 * Float.pi * cutoffHz * invSR / (1.0 + 2.0 * Float.pi * cutoffHz * invSR)))
                self.lp1 += alpha * (engSample - self.lp1)
                self.lp2 += alpha * (self.lp1 - self.lp2)

                // Rev limiter bounce (~19 Hz ignition cut in manual mode)
                var limiterGate: Float = 1.0
                if snap.isOnRevLimiter {
                    self.limiterPhase += 19.0 * invSR
                    if self.limiterPhase >= 1.0 { self.limiterPhase -= 1.0 }
                    limiterGate = self.limiterPhase < 0.55 ? 1.0 : 0.08
                }

                let swell = 1.0 + self.postShiftSwell * 0.22
                let engGain: Float = (0.20 + 0.18 * load + 0.10 * rpmNorm) * self.smoothedShiftCut * limiterGate * swell
                var engineOut = self.lp2 * engGain + intakeSample * self.smoothedShiftCut + forcedInductionPostLPF

                // Built-in iPhone Speaker EQ: roll off inaudible sub-bass <150 Hz so harmonics hit harder!
                if speakerMode {
                    let hpAlpha = min(0.25, 2.0 * Float.pi * 150.0 * invSR)
                    self.speakerHP += hpAlpha * (engineOut - self.speakerHP)
                    engineOut = (engineOut - self.speakerHP) * 1.18
                }

                var mono = engineOut

                // --- 2. RESONANT EXHAUST UPSHIFT BANGS & OVERRUN CRACKLES (band-passed punch, zero hiss!) ---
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
                        let attack = min(1.0, self.pops[idx].age / 0.0015)
                        let env = attack * expf(-t * 6.2) * self.pops[idx].intensity
                        // Resonant exhaust chamber crack + 85 Hz chest thump!
                        let pf = min(0.85, 2.0 * Float.pi * self.pops[idx].centerFreq * invSR)
                        self.pops[idx].bp1 += pf * (noise - self.pops[idx].bp1 - 0.26 * self.pops[idx].bp2)
                        self.pops[idx].bp2 += pf * self.pops[idx].bp1
                        let thump = sinf(self.pops[idx].age * 2.0 * Float.pi * 88.0) * expf(-t * 9.0)
                        mono += (self.pops[idx].bp1 * 0.72 + thump * 0.55) * env * 0.44
                    }
                }

                // --- 3. TIRE / ASPHALT ROAD ROAR + HIGH-SPEED WIND RUSH ---
                let speedNorm = min(1.3, speed / 320.0)
                if speedNorm > 0.05 {
                    let rAlpha = min(0.35, 0.03 + speedNorm * 0.06)
                    self.roadLP += rAlpha * (noise - self.roadLP)
                    self.roadHP += 0.014 * (self.roadLP - self.roadHP)
                    let roadLevel = powf(speedNorm, 1.3) * (speakerMode ? 0.075 : 0.11)
                    mono += (self.roadLP - self.roadHP) * roadLevel
                }

                let windNorm = max(0.0, (speed - 105.0) / 280.0)
                let windLevel = windNorm * windNorm * (speakerMode ? 0.15 : 0.22)
                if windLevel > 0.001 {
                    let wAlpha = min(0.45, 0.04 + windNorm * 0.16)
                    self.windLP += wAlpha * (noise - self.windLP)
                    self.windHP += 0.008 * (self.windLP - self.windHP)
                    mono += (self.windLP - self.windHP) * windLevel
                }

                // --- 4. SHOULDER RUMBLE STRIP (smoothed, zero clicks!) ---
                if self.smoothedRumble > 0.005 {
                    let rumbleHz = Double(28.0 + speed * 0.16)
                    self.rumblePhase += twoPi * rumbleHz * Double(invSR)
                    if self.rumblePhase > twoPi * 1024.0 { self.rumblePhase -= twoPi * 1024.0 }
                    mono += Float(sin(self.rumblePhase)) * 0.14 * self.smoothedRumble
                }

                // --- 5. HIGH-SPEED TIRE SCRUB ---
                if self.smoothedScrub > 0.015 {
                    let f = 2.0 * Float.pi * (920.0 + self.smoothedScrub * 340.0) * invSR
                    self.scrubBP1 += f * (noise - self.scrubBP1 - 0.18 * self.scrubBP2)
                    self.scrubBP2 += f * self.scrubBP1
                    mono += self.scrubBP1 * self.smoothedScrub * 0.10
                }

                // --- 6. COLLISION IMPACT (sub boom + multi-pulse crunch) ---
                if self.crashAge < 0.52 {
                    self.crashAge += invSR
                    let env = expf(-self.crashAge * 8.5) * self.crashIntensity
                    let subBoom = sinf(self.crashAge * 2.0 * Float.pi * max(32.0, 86.0 - self.crashAge * 105.0))
                    let crunchPulse = 0.65 + 0.35 * sinf(self.crashAge * 145.0)
                    self.crashLP += 0.22 * (noise - self.crashLP)
                    mono += (subBoom * 0.65 + self.crashLP * crunchPulse * 0.90) * env * 0.55
                }

                var outL = mono
                var outR = mono

                // --- 7. STEREO DOPPLER TRAFFIC PASS (real pitch ratio sweep + air swoosh + clean-cut chime!) ---
                for idx in 0..<self.whooshes.count where self.whooshes[idx].active {
                    self.whooshes[idx].age += invSR
                    let t = self.whooshes[idx].age / self.whooshes[idx].duration
                    if t >= 1.0 {
                        self.whooshes[idx].active = false
                    } else {
                        let env = sinf(t * Float.pi) * self.whooshes[idx].intensity
                        // Air swoosh sweeping downward
                        let cutoff = 0.24 * (1.0 - t * 0.72)
                        self.whooshes[idx].filterState += cutoff * (noise - self.whooshes[idx].filterState)

                        // Tonal Doppler pitch shift: approaches above baseFreq, drops sharply passing mirror!
                        let dopplerRatio = 1.0 + (0.5 - t) * min(0.55, self.whooshes[idx].relSpeed / 120.0)
                        let toneHz = self.whooshes[idx].baseToneHz * dopplerRatio
                        self.whooshes[idx].tonePhase += Float(twoPi) * toneHz * invSR
                        let toneSig = sinf(self.whooshes[idx].tonePhase) * 0.16

                        var sig = (self.whooshes[idx].filterState * 0.44 + toneSig) * env

                        if self.whooshes[idx].chimeFreq > 0 {
                            self.whooshes[idx].chimePhase += Float(twoPi) * self.whooshes[idx].chimeFreq * invSR
                            let chimeEnv = expf(-t * 7.2) * 0.11
                            sig += sinf(self.whooshes[idx].chimePhase) * chimeEnv
                        }

                        // Pan widens sharply as the car passes alongside!
                        let pan = self.whooshes[idx].pan * (0.45 + 0.55 * sinf(t * Float.pi))
                        let lGain = sqrtf(max(0.0, 0.5 * (1.0 - pan)))
                        let rGain = sqrtf(max(0.0, 0.5 * (1.0 + pan)))
                        outL += sig * lGain
                        outR += sig * rGain
                    }
                }

                // Clean soft limiter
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
        os_unfair_lock_lock(lockPtr)
        telemetry = newTelemetry
        os_unfair_lock_unlock(lockPtr)
    }

    func triggerUpshift(intensity: Float) {
        os_unfair_lock_lock(lockPtr)
        pendingUpshift = max(pendingUpshift, intensity)
        os_unfair_lock_unlock(lockPtr)
    }

    func triggerDownshift(intensity: Float) {
        os_unfair_lock_lock(lockPtr)
        pendingDownshift = max(pendingDownshift, intensity)
        os_unfair_lock_unlock(lockPtr)
    }

    func triggerOverrunCrackles(withBOV: Bool = false) {
        os_unfair_lock_lock(lockPtr)
        pendingOverrun = true
        if withBOV { pendingBOV = true }
        os_unfair_lock_unlock(lockPtr)
    }

    func triggerCrash(intensity: Float = 1.0) {
        os_unfair_lock_lock(lockPtr)
        pendingCrash = max(pendingCrash, intensity)
        os_unfair_lock_unlock(lockPtr)
    }

    func triggerDopplerPass(pan: Float, relativeSpeedMPS: Float, combo: Int, isScoringPass: Bool) {
        let intensity = min(1.2, max(0.35, relativeSpeedMPS / 48.0))
        let notes: [Float] = [523.25, 587.33, 659.25, 783.99, 880.0, 1046.5]
        let chime: Float = isScoringPass ? notes[min(max(combo - 1, 0), notes.count - 1)] : 0.0
        let item = PendingWhoosh(
            active: true,
            pan: min(max(pan, -1.0), 1.0),
            intensity: intensity,
            chimeFreq: chime,
            relSpeed: relativeSpeedMPS
        )
        os_unfair_lock_lock(lockPtr)
        if !pendingWhoosh0.active { pendingWhoosh0 = item }
        else if !pendingWhoosh1.active { pendingWhoosh1 = item }
        else if !pendingWhoosh2.active { pendingWhoosh2 = item }
        else if !pendingWhoosh3.active { pendingWhoosh3 = item }
        os_unfair_lock_unlock(lockPtr)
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
                    tonePhase: 0.0,
                    baseToneHz: 115.0 + randUnit() * 40.0,
                    relSpeed: pw.relSpeed,
                    chimeFreq: pw.chimeFreq,
                    chimePhase: 0.0
                )
                return
            }
        }
    }
}
