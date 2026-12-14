import AudioToolbox
import AVFoundation
import CAudioAtomics
import CoreAudio
import Foundation
import os

/// Real-time lock-free audio engine combining `AVAudioEngine` + `AVAudioSourceNode`
/// with a C11 SPSC ring buffer and 16-slot safe bank retirement.
public final class LockFreeAudioEngine: AudioTriggering, @unchecked Sendable {
    public static let sampleRate: Double = 48_000.0
    public static let defaultPitchJitter: Float = 0.035

    private struct ProducerState: @unchecked Sendable {
        var isRunning: Bool = false
        var isMuted: Bool = false
        var masterVolume: Float = 0.75
        var pitchJitter: Float = LockFreeAudioEngine.defaultPitchJitter
        var selectedOutputDeviceUID: String?
        var keyboardBank: SoundBankPayload?
        var keyboardBankSlot: UInt16 = UInt16(KS_INVALID_BANK_SLOT)
        var mouseBank: SoundBankPayload?
        var mouseBankSlot: UInt16 = UInt16(KS_INVALID_BANK_SLOT)
        var prngState: UInt64 = 0x9E37_79B9_7F4A_7C15
        var lastKeySampleByCode: [UInt16: Int] = [:]
        var lastMouseSampleByButton: [MouseButtonKind: Int] = [:]
    }

    private struct EngineState: @unchecked Sendable {
        var engine: AVAudioEngine?
        var sourceNode: AVAudioSourceNode?
        var configObserver: NSObjectProtocol?
        var engineGeneration: UInt64 = 0
        var isRunning: Bool = false
        var desiredRunning: Bool = false
        var pendingRecoveryRetry: Bool = false
    }

    private let ring: OpaquePointer
    private let params: OpaquePointer
    private let bankTable: BankSlotTable
    private let renderKernel: AudioRenderKernel

    private let producerLock = OSAllocatedUnfairLock(initialState: ProducerState())
    private let engineLock = OSAllocatedUnfairLock(initialState: EngineState())
    private let recoveryQueue = DispatchQueue(label: "com.keyboardsounder.audio-engine-recovery")

    public var isRunning: Bool {
        engineLock.withLockUnchecked { state in
            state.isRunning && (state.engine?.isRunning ?? false)
        }
    }

    public init() {
        guard let createdRing = ks_ring_create(),
              let createdParams = ks_params_create() else {
            fatalError("Failed to allocate CAudioAtomics lock-free ring or params")
        }

        self.ring = createdRing
        self.params = createdParams

        ks_params_set_master_volume(createdParams, 0.75)
        ks_params_set_key_up_volume_ratio(createdParams, 0.75)
        ks_params_set_tone_x(createdParams, 0.0)
        ks_params_set_tone_y(createdParams, 0.0)
        ks_params_set_spatial_enabled(createdParams, true)
        ks_params_set_spatial_width(createdParams, 0.75)

        let table = BankSlotTable()
        self.bankTable = table
        self.renderKernel = AudioRenderKernel(
            sampleRate: Float(Self.sampleRate),
            bankTable: table,
            ring: createdRing,
            params: createdParams
        )
    }

    deinit {
        stop()
        ks_ring_destroy(ring)
        ks_params_destroy(params)
    }

    // MARK: - Lifecycle

    public func start() throws {
        try engineLock.withLockUnchecked { state in
            if state.isRunning, let engine = state.engine, engine.isRunning {
                return
            }
            state.desiredRunning = true
            do {
                try configureAndStartEngineLocked(state: &state)
                producerLock.withLockUnchecked { $0.isRunning = true }
            } catch {
                tearDownEngineLocked(state: &state)
                state.desiredRunning = false
                producerLock.withLockUnchecked { $0.isRunning = false }
                throw error
            }
        }
    }

    public func stop() {
        engineLock.withLockUnchecked { state in
            state.desiredRunning = false
            state.pendingRecoveryRetry = false
            tearDownEngineLocked(state: &state)
        }
        producerLock.withLockUnchecked { state in
            state.isRunning = false
        }
        renderKernel.resetState()
        bankTable.reclaimRetiredSlots(params: params, ring: ring, engineIsRunning: false)
    }

    // MARK: - Triggering

    public func triggerKey(
        keyCode: UInt16,
        category: KeyCategory,
        phase: StrokePhase,
        coordinate: KeyboardCoordinate
    ) {
        producerLock.withLockUnchecked { state in
            if state.isMuted { return }

            bankTable.reclaimRetiredSlots(
                params: params,
                ring: ring,
                engineIsRunning: state.isRunning
            )

            guard state.keyboardBankSlot != UInt16(KS_INVALID_BANK_SLOT),
                  let bank = state.keyboardBank else {
                return
            }

            let candidates = bank.sampleIndices(forKeyCode: keyCode, category: category, phase: phase)
            guard !candidates.isEmpty else { return }

            let previous = state.lastKeySampleByCode[keyCode]
            let chosenSampleIndex = pickSampleIndex(
                from: candidates,
                previousIndex: previous,
                prng: &state.prngState
            )
            guard chosenSampleIndex >= 0, chosenSampleIndex < bank.samples.count else { return }
            state.lastKeySampleByCode[keyCode] = chosenSampleIndex

            let jitter = max(0.0, min(0.5, state.pitchJitter))
            let unitRandom = nextUnitSignedFloat(&state.prngState)
            let playbackRate = max(0.25, 1.0 + unitRandom * jitter)

            let gain: Float
            switch phase {
            case .down:
                gain = 1.0
            case .up:
                gain = max(0.0, min(2.0, ks_params_get_key_up_volume_ratio(params)))
            }

            let command = KSVoiceCommand(
                bankSlot: state.keyboardBankSlot,
                sampleIndex: UInt16(chosenSampleIndex),
                isMouse: 0,
                pad: (0, 0, 0),
                playbackRate: playbackRate,
                gain: gain,
                panX: max(-1.0, min(1.0, coordinate.x)),
                posY: max(-1.0, min(1.0, coordinate.y))
            )
            _ = ks_ring_push(ring, command)
        }
    }

    public func triggerMouse(button: MouseButtonKind, phase: StrokePhase) {
        producerLock.withLockUnchecked { state in
            if state.isMuted { return }

            bankTable.reclaimRetiredSlots(
                params: params,
                ring: ring,
                engineIsRunning: state.isRunning
            )

            guard state.mouseBankSlot != UInt16(KS_INVALID_BANK_SLOT),
                  let bank = state.mouseBank else {
                return
            }

            let candidates = bank.mouseSampleIndices(for: button, phase: phase)
            guard !candidates.isEmpty else { return }

            let previous = state.lastMouseSampleByButton[button]
            let chosenSampleIndex = pickSampleIndex(
                from: candidates,
                previousIndex: previous,
                prng: &state.prngState
            )
            guard chosenSampleIndex >= 0, chosenSampleIndex < bank.samples.count else { return }
            state.lastMouseSampleByButton[button] = chosenSampleIndex

            let jitter = max(0.0, min(0.5, state.pitchJitter)) * 0.5
            let unitRandom = nextUnitSignedFloat(&state.prngState)
            let playbackRate = max(0.25, 1.0 + unitRandom * jitter)

            let gain: Float = phase == .down
                ? 1.0
                : max(0.0, min(2.0, ks_params_get_key_up_volume_ratio(params)))

            let command = KSVoiceCommand(
                bankSlot: state.mouseBankSlot,
                sampleIndex: UInt16(chosenSampleIndex),
                isMouse: 1,
                pad: (0, 0, 0),
                playbackRate: playbackRate,
                gain: gain,
                panX: 0.0,
                posY: 0.0
            )
            _ = ks_ring_push(ring, command)
        }
    }

    // MARK: - Bank Loading & Safe Retirement

    public func loadKeyboardBank(_ payload: SoundBankPayload) {
        producerLock.withLockUnchecked { state in
            guard let slot = bankTable.installBank(
                payload,
                isMouse: false,
                params: params,
                ring: ring,
                engineIsRunning: state.isRunning
            ) else {
                return
            }
            state.keyboardBank = payload
            state.keyboardBankSlot = slot
            state.lastKeySampleByCode.removeAll(keepingCapacity: true)
        }
    }

    public func loadMouseBank(_ payload: SoundBankPayload?) {
        producerLock.withLockUnchecked { state in
            guard let payload else {
                state.mouseBank = nil
                state.mouseBankSlot = UInt16(KS_INVALID_BANK_SLOT)
                state.lastMouseSampleByButton.removeAll(keepingCapacity: true)
                bankTable.clearMouseBank(params: params, ring: ring, engineIsRunning: state.isRunning)
                return
            }

            guard let slot = bankTable.installBank(
                payload,
                isMouse: true,
                params: params,
                ring: ring,
                engineIsRunning: state.isRunning
            ) else {
                return
            }
            state.mouseBank = payload
            state.mouseBankSlot = slot
            state.lastMouseSampleByButton.removeAll(keepingCapacity: true)
        }
    }

    /// Reclaims any retired bank slots whose `activeRenderSlotMask` bits have cleared.
    public func reclaimRetiredBanks() {
        let running = producerLock.withLockUnchecked { $0.isRunning }
        bankTable.reclaimRetiredSlots(params: params, ring: ring, engineIsRunning: running)
    }

    // MARK: - Real-Time Parameters

    public func setMuted(_ muted: Bool) {
        producerLock.withLockUnchecked { state in
            state.isMuted = muted
            ks_params_set_master_volume(params, muted ? 0.0 : state.masterVolume)
        }
    }

    public func setMasterVolume(_ volume: Float) {
        let clamped = max(0.0, min(1.0, volume))
        producerLock.withLockUnchecked { state in
            state.masterVolume = clamped
            if !state.isMuted {
                ks_params_set_master_volume(params, clamped)
            }
        }
    }

    public func setKeyUpVolumeRatio(_ ratio: Float) {
        let clamped = max(0.0, min(1.5, ratio))
        ks_params_set_key_up_volume_ratio(params, clamped)
    }

    public func setTone(x: Float, y: Float) {
        let clampedX = max(-1.0, min(1.0, x))
        let clampedY = max(-1.0, min(1.0, y))
        ks_params_set_tone_x(params, clampedX)
        ks_params_set_tone_y(params, clampedY)
    }

    public func setSpatial(enabled: Bool, width: Float) {
        let clampedWidth = max(0.0, min(1.0, width))
        ks_params_set_spatial_enabled(params, enabled)
        ks_params_set_spatial_width(params, clampedWidth)
    }

    public func setPitchJitter(_ jitter: Float) {
        let clamped = max(0.0, min(0.5, jitter))
        producerLock.withLockUnchecked { state in
            state.pitchJitter = clamped
        }
    }

    public func setOutputDevice(uid: String?) {
        let normalizedUID: String? = (uid?.isEmpty == false) ? uid : nil
        let previousUID = producerLock.withLockUnchecked { state -> String? in
            let prev = state.selectedOutputDeviceUID
            state.selectedOutputDeviceUID = normalizedUID
            return prev
        }

        if previousUID == normalizedUID {
            return
        }

        engineLock.withLockUnchecked { state in
            guard state.desiredRunning else { return }
            tearDownEngineLocked(state: &state)
            producerLock.withLockUnchecked { $0.isRunning = false }

            do {
                try configureAndStartEngineLocked(state: &state)
                producerLock.withLockUnchecked { $0.isRunning = true }
            } catch {
                // Fall back to system default output if a specific UID fails to initialize.
                if normalizedUID != nil {
                    producerLock.withLockUnchecked { $0.selectedOutputDeviceUID = nil }
                    tearDownEngineLocked(state: &state)
                    try? configureAndStartEngineLocked(state: &state)
                    let recovered = state.isRunning
                    producerLock.withLockUnchecked { $0.isRunning = recovered }
                }
            }
        }
    }

    // MARK: - Engine Graph & Recovery

    private func configureAndStartEngineLocked(state: inout EngineState) throws {
        tearDownEngineLocked(state: &state)

        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 2,
            interleaved: false
        ) else {
            throw NSError(
                domain: "com.keyboardsounder.audio",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Unable to create 48 kHz stereo audio format."]
            )
        }

        let engine = AVAudioEngine()
        let selectedUID = producerLock.withLockUnchecked { $0.selectedOutputDeviceUID }
        if let selectedUID, let targetDeviceID = AudioDeviceService.deviceID(forOutputUID: selectedUID) {
            setOutputAudioUnitDevice(deviceID: targetDeviceID, on: engine)
        }

        let kernel = self.renderKernel
        let sourceNode = AVAudioSourceNode(format: format) { isSilence, _, frameCount, outputData -> OSStatus in
            kernel.renderAudioBufferList(outputData, frameCount: frameCount, isSilence: isSilence)
        }

        engine.attach(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: format)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)

        state.engineGeneration &+= 1
        let generation = state.engineGeneration
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.scheduleConfigurationRecovery(forGeneration: generation)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            NotificationCenter.default.removeObserver(observer)
            engine.stop()
            throw error
        }

        state.engine = engine
        state.sourceNode = sourceNode
        state.configObserver = observer
        state.isRunning = true
    }

    private func tearDownEngineLocked(state: inout EngineState) {
        if let observer = state.configObserver {
            NotificationCenter.default.removeObserver(observer)
            state.configObserver = nil
        }
        if let engine = state.engine {
            engine.stop()
            if let sourceNode = state.sourceNode {
                engine.detach(sourceNode)
            }
        }
        state.sourceNode = nil
        state.engine = nil
        state.isRunning = false
    }

    private func setOutputAudioUnitDevice(deviceID: AudioDeviceID, on engine: AVAudioEngine) {
        guard let audioUnit = engine.outputNode.audioUnit else { return }
        var mutableDeviceID = deviceID
        AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }

    private func scheduleConfigurationRecovery(forGeneration generation: UInt64) {
        recoveryQueue.async { [weak self] in
            self?.recoverFromConfigurationChange(matchingGeneration: generation, allowDelayedRetry: true)
        }
    }

    private func recoverFromConfigurationChange(matchingGeneration generation: UInt64?, allowDelayedRetry: Bool) {
        var shouldScheduleRetry = false

        engineLock.withLockUnchecked { state in
            guard state.desiredRunning else { return }
            if let generation, state.engineGeneration != generation {
                return
            }

            tearDownEngineLocked(state: &state)
            producerLock.withLockUnchecked { $0.isRunning = false }

            do {
                try configureAndStartEngineLocked(state: &state)
                state.pendingRecoveryRetry = false
                producerLock.withLockUnchecked { $0.isRunning = true }
            } catch {
                if allowDelayedRetry && !state.pendingRecoveryRetry {
                    state.pendingRecoveryRetry = true
                    shouldScheduleRetry = true
                }
            }
        }

        if shouldScheduleRetry {
            recoveryQueue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
                guard let self else { return }
                self.engineLock.withLockUnchecked { $0.pendingRecoveryRetry = false }
                self.recoverFromConfigurationChange(matchingGeneration: nil, allowDelayedRetry: false)
            }
        }
    }

    // MARK: - Producer Helpers

    private func pickSampleIndex(
        from candidates: [Int],
        previousIndex: Int?,
        prng: inout UInt64
    ) -> Int {
        if candidates.count == 1 {
            return candidates[0]
        }
        let rawChoice = Int(nextRandomUInt64(&prng) % UInt64(candidates.count))
        var chosen = candidates[rawChoice]
        if let previousIndex, chosen == previousIndex {
            chosen = candidates[(rawChoice + 1) % candidates.count]
        }
        return chosen
    }

    private func nextRandomUInt64(_ state: inout UInt64) -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private func nextUnitSignedFloat(_ state: inout UInt64) -> Float {
        let bits = nextRandomUInt64(&state) >> 40
        let unit = Float(bits) / Float(1 << 24) // [0, 1)
        return (unit * 2.0) - 1.0 // [-1, 1)
    }
}
