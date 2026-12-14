import AVFoundation
import CAudioAtomics
import Foundation
import os

// MARK: - Lock-Free Bank Slot Table

/// Pre-extracted raw PCM slice descriptor pointing into a retained `SoundBankPayload`.
public struct RawSampleSlice: @unchecked Sendable {
    public var pointer: UnsafePointer<Float>?
    public var frameCount: Int32
    public var sampleRate: Float

    public init(pointer: UnsafePointer<Float>?, frameCount: Int32, sampleRate: Float) {
        self.pointer = pointer
        self.frameCount = frameCount
        self.sampleRate = sampleRate
    }
}

/// Fixed-layout bank slot descriptor read without locks or ARC on the real-time audio thread.
public struct RawBankSlot: @unchecked Sendable {
    public var slices: UnsafePointer<RawSampleSlice>?
    public var sampleCount: Int32

    public init(slices: UnsafePointer<RawSampleSlice>? = nil, sampleCount: Int32 = 0) {
        self.slices = slices
        self.sampleCount = sampleCount
    }
}

/// Fixed 16-slot sound bank registry providing lock-free raw pointer lookup for the audio thread
/// and safe deferred retirement of `SoundBankPayload` memory on control threads.
public final class BankSlotTable: @unchecked Sendable {
    public static let capacity = 16
    public static let renderInFlightMaskBit: UInt32 = 0x8000_0000
    private static let retirementGraceNanoseconds: UInt64 = 25_000_000

    private struct ControlState: @unchecked Sendable {
        var retainedPayloads: [SoundBankPayload?] = Array(repeating: nil, count: BankSlotTable.capacity)
        var sliceBuffers: [UnsafeMutableBufferPointer<RawSampleSlice>?] = Array(repeating: nil, count: BankSlotTable.capacity)
        var retiredAt: [UInt64?] = Array(repeating: nil, count: BankSlotTable.capacity)
        var activeKeyboardSlot: Int?
        var activeMouseSlot: Int?
    }

    private let stateLock = OSAllocatedUnfairLock(initialState: ControlState())
    private let rawSlots: UnsafeMutablePointer<RawBankSlot>

    public var rawSlotsPointer: UnsafePointer<RawBankSlot> {
        UnsafePointer(rawSlots)
    }

    public init() {
        rawSlots = UnsafeMutablePointer<RawBankSlot>.allocate(capacity: Self.capacity)
        rawSlots.initialize(repeating: RawBankSlot(), count: Self.capacity)
    }

    deinit {
        stateLock.withLockUnchecked { state in
            for slot in 0..<Self.capacity {
                rawSlots[slot] = RawBankSlot()
                if let buffer = state.sliceBuffers[slot] {
                    buffer.deallocate()
                    state.sliceBuffers[slot] = nil
                }
                state.retainedPayloads[slot] = nil
                state.retiredAt[slot] = nil
            }
        }
        rawSlots.deinitialize(count: Self.capacity)
        rawSlots.deallocate()
    }

    /// Installs a keyboard or mouse sound bank into a free slot in `0..<16`, atomically switches
    /// the active bank slot in `params`, and retires the previous slot once zero voices reference it.
    @discardableResult
    public func installBank(
        _ payload: SoundBankPayload,
        isMouse: Bool,
        params: OpaquePointer,
        ring: OpaquePointer,
        engineIsRunning: Bool
    ) -> UInt16? {
        let sampleCount = payload.samples.count
        let sliceAllocationCount = max(1, sampleCount)
        let slicePtr = UnsafeMutablePointer<RawSampleSlice>.allocate(capacity: sliceAllocationCount)
        slicePtr.initialize(
            repeating: RawSampleSlice(pointer: nil, frameCount: 0, sampleRate: 48_000),
            count: sliceAllocationCount
        )
        let sliceBuffer = UnsafeMutableBufferPointer(start: slicePtr, count: sliceAllocationCount)

        for index in 0..<sampleCount {
            let sample = payload.samples[index]
            let frameCount = sample.samples.count
            let sampleRate = Float(sample.sampleRate > 0 ? sample.sampleRate : 48_000)
            if frameCount > 0 {
                let rawPtr = sample.samples.withUnsafeBufferPointer { $0.baseAddress }
                sliceBuffer[index] = RawSampleSlice(
                    pointer: rawPtr,
                    frameCount: Int32(min(frameCount, Int(Int32.max))),
                    sampleRate: sampleRate
                )
            } else {
                sliceBuffer[index] = RawSampleSlice(pointer: nil, frameCount: 0, sampleRate: sampleRate)
            }
        }

        let installedSlot: Int? = stateLock.withLockUnchecked { state in
            reclaimRetiredSlotsLocked(
                state: &state,
                params: params,
                ring: ring,
                engineIsRunning: engineIsRunning,
                forceDrainElapsed: false
            )

            let renderMask = ks_params_get_active_render_slot_mask(params)
            var chosenSlot = findFreeSlotLocked(state: state, renderMask: renderMask)

            if chosenSlot == nil {
                reclaimRetiredSlotsLocked(
                    state: &state,
                    params: params,
                    ring: ring,
                    engineIsRunning: engineIsRunning,
                    forceDrainElapsed: true
                )
                let refreshedMask = ks_params_get_active_render_slot_mask(params)
                chosenSlot = findFreeSlotLocked(state: state, renderMask: refreshedMask)
            }

            guard let slot = chosenSlot else {
                return nil
            }

            state.retainedPayloads[slot] = payload
            state.sliceBuffers[slot] = sliceBuffer
            state.retiredAt[slot] = nil
            rawSlots[slot] = RawBankSlot(
                slices: UnsafePointer(sliceBuffer.baseAddress),
                sampleCount: Int32(min(sampleCount, Int(Int32.max)))
            )

            let previousSlot = isMouse ? state.activeMouseSlot : state.activeKeyboardSlot
            if isMouse {
                state.activeMouseSlot = slot
                ks_params_set_active_mouse_bank_slot(params, UInt16(slot))
            } else {
                state.activeKeyboardSlot = slot
                ks_params_set_active_keyboard_bank_slot(params, UInt16(slot))
            }

            if let previousSlot, previousSlot != slot {
                let stillInOtherRole = isMouse
                    ? (state.activeKeyboardSlot == previousSlot)
                    : (state.activeMouseSlot == previousSlot)
                if !stillInOtherRole {
                    state.retiredAt[previousSlot] = DispatchTime.now().uptimeNanoseconds
                }
            }

            return slot
        }

        guard let installedSlot else {
            sliceBuffer.deallocate()
            return nil
        }

        return UInt16(installedSlot)
    }

    /// Clears the active mouse bank slot and marks the previous mouse slot for safe retirement.
    public func clearMouseBank(
        params: OpaquePointer,
        ring: OpaquePointer,
        engineIsRunning: Bool
    ) {
        stateLock.withLockUnchecked { state in
            ks_params_set_active_mouse_bank_slot(params, UInt16(KS_INVALID_BANK_SLOT))
            if let previousSlot = state.activeMouseSlot {
                state.activeMouseSlot = nil
                if state.activeKeyboardSlot != previousSlot {
                    state.retiredAt[previousSlot] = DispatchTime.now().uptimeNanoseconds
                }
            }
            reclaimRetiredSlotsLocked(
                state: &state,
                params: params,
                ring: ring,
                engineIsRunning: engineIsRunning,
                forceDrainElapsed: false
            )
        }
    }

    /// Releases any retired bank slots whose active voice bit in `activeRenderSlotMask` is zero
    /// and whose queued commands have drained.
    public func reclaimRetiredSlots(
        params: OpaquePointer,
        ring: OpaquePointer,
        engineIsRunning: Bool
    ) {
        stateLock.withLockUnchecked { state in
            reclaimRetiredSlotsLocked(
                state: &state,
                params: params,
                ring: ring,
                engineIsRunning: engineIsRunning,
                forceDrainElapsed: false
            )
        }
    }

    /// Snapshot helper for diagnostics and unit tests.
    public func occupiedSlotCount() -> Int {
        stateLock.withLockUnchecked { state in
            var count = 0
            for slot in 0..<Self.capacity where state.retainedPayloads[slot] != nil {
                count += 1
            }
            return count
        }
    }

    private func findFreeSlotLocked(state: ControlState, renderMask: UInt32) -> Int? {
        for slot in 0..<Self.capacity {
            if state.activeKeyboardSlot == slot || state.activeMouseSlot == slot {
                continue
            }
            if state.retiredAt[slot] != nil || state.retainedPayloads[slot] != nil {
                continue
            }
            if (renderMask & (UInt32(1) << UInt32(slot))) == 0 {
                return slot
            }
        }
        return nil
    }

    private func reclaimRetiredSlotsLocked(
        state: inout ControlState,
        params: OpaquePointer,
        ring: OpaquePointer,
        engineIsRunning: Bool,
        forceDrainElapsed: Bool
    ) {
        // Read ringCount BEFORE activeRenderSlotMask so ks_ring_pop's release on tail
        // orders before the in-flight render bit / voice slot mask check.
        let ringCount = ks_ring_count(ring)
        let renderMask = ks_params_get_active_render_slot_mask(params)
        if ringCount > 0 || (renderMask & Self.renderInFlightMaskBit) != 0 {
            return
        }

        let now = DispatchTime.now().uptimeNanoseconds

        for slot in 0..<Self.capacity {
            guard let retiredTime = state.retiredAt[slot] else { continue }
            if state.activeKeyboardSlot == slot || state.activeMouseSlot == slot {
                state.retiredAt[slot] = nil
                continue
            }
            let hasActiveVoice = (renderMask & (UInt32(1) << UInt32(slot))) != 0
            if hasActiveVoice {
                continue
            }
            if engineIsRunning && !forceDrainElapsed {
                let elapsed = now &- retiredTime
                if elapsed < Self.retirementGraceNanoseconds {
                    continue
                }
            }

            rawSlots[slot] = RawBankSlot()
            if let buffer = state.sliceBuffers[slot] {
                buffer.deallocate()
                state.sliceBuffers[slot] = nil
            }
            state.retainedPayloads[slot] = nil
            state.retiredAt[slot] = nil
        }
    }
}

// MARK: - Real-Time DSP Building Blocks

/// Single voice slot in the fixed 64-voice polyphonic pool.
public struct VoiceSlot: Sendable {
    public var isActive: Bool = false
    public var bankSlot: UInt16 = 0
    public var sampleIndex: UInt16 = 0
    public var position: Double = 0.0
    public var basePlaybackRate: Float = 1.0
    public var gain: Float = 1.0
    public var panX: Float = 0.0
    public var posY: Float = 0.0
    public var age: UInt64 = 0
    public var itdWriteIndex: UInt32 = 0
    public var tailRemaining: Int32 = 0
    public var farEarLPState: Float = 0.0
    public var rowTiltLPState: Float = 0.0

    public init() {}
}

/// Transposed Direct Form II double-precision biquad filter for Tone Pad shelf EQ.
public struct BiquadFilter: Sendable {
    private var b0: Double = 1.0
    private var b1: Double = 0.0
    private var b2: Double = 0.0
    private var a1: Double = 0.0
    private var a2: Double = 0.0
    private var z1: Double = 0.0
    private var z2: Double = 0.0

    public init() {}

    public mutating func reset() {
        z1 = 0.0
        z2 = 0.0
    }

    public mutating func configureLowShelf(frequency: Double, sampleRate: Double, gainDB: Double, slope: Double = 0.85) {
        let clampedFreq = max(10.0, min(frequency, sampleRate * 0.45))
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * clampedFreq / sampleRate
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let alpha = sinw0 * 0.5 * sqrt(max(0.0, (a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0))
        let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha

        let rawB0 = a * ((a + 1.0) - (a - 1.0) * cosw0 + twoSqrtAAlpha)
        let rawB1 = 2.0 * a * ((a - 1.0) - (a + 1.0) * cosw0)
        let rawB2 = a * ((a + 1.0) - (a - 1.0) * cosw0 - twoSqrtAAlpha)
        let rawA0 = (a + 1.0) + (a - 1.0) * cosw0 + twoSqrtAAlpha
        let rawA1 = -2.0 * ((a - 1.0) + (a + 1.0) * cosw0)
        let rawA2 = (a + 1.0) + (a - 1.0) * cosw0 - twoSqrtAAlpha

        normalize(b0: rawB0, b1: rawB1, b2: rawB2, a0: rawA0, a1: rawA1, a2: rawA2)
    }

    public mutating func configureHighShelf(frequency: Double, sampleRate: Double, gainDB: Double, slope: Double = 0.85) {
        let clampedFreq = max(10.0, min(frequency, sampleRate * 0.45))
        let a = pow(10.0, gainDB / 40.0)
        let w0 = 2.0 * Double.pi * clampedFreq / sampleRate
        let cosw0 = cos(w0)
        let sinw0 = sin(w0)
        let alpha = sinw0 * 0.5 * sqrt(max(0.0, (a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0))
        let twoSqrtAAlpha = 2.0 * sqrt(a) * alpha

        let rawB0 = a * ((a + 1.0) + (a - 1.0) * cosw0 + twoSqrtAAlpha)
        let rawB1 = -2.0 * a * ((a - 1.0) + (a + 1.0) * cosw0)
        let rawB2 = a * ((a + 1.0) + (a - 1.0) * cosw0 - twoSqrtAAlpha)
        let rawA0 = (a + 1.0) - (a - 1.0) * cosw0 + twoSqrtAAlpha
        let rawA1 = 2.0 * ((a - 1.0) - (a + 1.0) * cosw0)
        let rawA2 = (a + 1.0) - (a - 1.0) * cosw0 - twoSqrtAAlpha

        normalize(b0: rawB0, b1: rawB1, b2: rawB2, a0: rawA0, a1: rawA1, a2: rawA2)
    }

    @inline(__always)
    public mutating func process(_ input: Float) -> Float {
        let x = Double(input)
        let y = b0 * x + z1
        var nextZ1 = b1 * x - a1 * y + z2
        var nextZ2 = b2 * x - a2 * y

        // Flush tiny denormals to zero to avoid subnormal CPU stalls in sustained silence.
        if abs(nextZ1) < 1e-20 { nextZ1 = 0.0 }
        if abs(nextZ2) < 1e-20 { nextZ2 = 0.0 }
        z1 = nextZ1
        z2 = nextZ2

        return y.isFinite ? Float(y) : 0.0
    }

    public var hasAudibleTail: Bool {
        abs(z1) > 1e-7 || abs(z2) > 1e-7
    }

    private mutating func normalize(b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double) {
        guard a0 != 0.0, a0.isFinite else { return }
        let invA0 = 1.0 / a0
        self.b0 = b0 * invA0
        self.b1 = b1 * invA0
        self.b2 = b2 * invA0
        self.a1 = a1 * invA0
        self.a2 = a2 * invA0
    }
}

// MARK: - Zero-Allocation Audio Render Kernel

/// Real-time lock-free, zero-allocation polyphonic DSP render kernel shared by
/// `AVAudioSourceNode` and unit tests.
public final class AudioRenderKernel: @unchecked Sendable {
    public static let maxVoices = 64
    public static let maxITDDelaySamples = 16
    private static let itdBufferCapacity = 32
    private static let itdBufferMask: UInt32 = 31
    private static let scratchFrameCapacity = 4096

    public let sampleRate: Float
    private let bankTable: BankSlotTable
    private let rawSlots: UnsafePointer<RawBankSlot>
    private let ring: OpaquePointer
    private let params: OpaquePointer

    private let voices: UnsafeMutablePointer<VoiceSlot>
    private let itdDelayLines: UnsafeMutablePointer<Float>
    private let scratchLeft: UnsafeMutablePointer<Float>
    private let scratchRight: UnsafeMutablePointer<Float>

    private var nextVoiceAge: UInt64 = 1
    private var hasRenderedFirstPass: Bool = false

    private var lowShelfLeft = BiquadFilter()
    private var lowShelfRight = BiquadFilter()
    private var highShelfLeft = BiquadFilter()
    private var highShelfRight = BiquadFilter()
    private var lastBiquadToneY: Float = Float.nan

    private var smoothedToneY: Float = 0.0
    private var smoothedVolume: Float = 0.8

    public init(
        sampleRate: Float = 48_000.0,
        bankTable: BankSlotTable,
        ring: OpaquePointer,
        params: OpaquePointer
    ) {
        self.sampleRate = sampleRate > 0 ? sampleRate : 48_000.0
        self.bankTable = bankTable
        self.rawSlots = bankTable.rawSlotsPointer
        self.ring = ring
        self.params = params

        self.voices = UnsafeMutablePointer<VoiceSlot>.allocate(capacity: Self.maxVoices)
        self.voices.initialize(repeating: VoiceSlot(), count: Self.maxVoices)

        self.itdDelayLines = UnsafeMutablePointer<Float>.allocate(
            capacity: Self.maxVoices * Self.itdBufferCapacity
        )
        self.itdDelayLines.initialize(repeating: 0.0, count: Self.maxVoices * Self.itdBufferCapacity)

        self.scratchLeft = UnsafeMutablePointer<Float>.allocate(capacity: Self.scratchFrameCapacity)
        self.scratchLeft.initialize(repeating: 0.0, count: Self.scratchFrameCapacity)

        self.scratchRight = UnsafeMutablePointer<Float>.allocate(capacity: Self.scratchFrameCapacity)
        self.scratchRight.initialize(repeating: 0.0, count: Self.scratchFrameCapacity)
    }

    deinit {
        voices.deinitialize(count: Self.maxVoices)
        voices.deallocate()
        itdDelayLines.deinitialize(count: Self.maxVoices * Self.itdBufferCapacity)
        itdDelayLines.deallocate()
        scratchLeft.deinitialize(count: Self.scratchFrameCapacity)
        scratchLeft.deallocate()
        scratchRight.deinitialize(count: Self.scratchFrameCapacity)
        scratchRight.deallocate()
    }

    /// Resets all active voices, delay lines, and filter states (only call when audio thread is stopped).
    public func resetState() {
        for i in 0..<Self.maxVoices {
            voices[i] = VoiceSlot()
        }
        itdDelayLines.update(repeating: 0.0, count: Self.maxVoices * Self.itdBufferCapacity)
        lowShelfLeft.reset()
        lowShelfRight.reset()
        highShelfLeft.reset()
        highShelfRight.reset()
        hasRenderedFirstPass = false
        lastBiquadToneY = Float.nan
    }

    /// Renders `AVAudioSourceNode` output into `AudioBufferList` without heap allocation or locks.
    @discardableResult
    public func renderAudioBufferList(
        _ outputData: UnsafeMutablePointer<AudioBufferList>,
        frameCount: AVAudioFrameCount,
        isSilence: UnsafeMutablePointer<ObjCBool>
    ) -> OSStatus {
        let frames = Int(frameCount)
        let abl = UnsafeMutableAudioBufferListPointer(outputData)

        guard frames > 0, !abl.isEmpty else {
            isSilence.pointee = ObjCBool(true)
            updateActiveRenderSlotMask(inFlight: false)
            return noErr
        }

        if abl.count >= 2,
           let leftData = abl[0].mData?.assumingMemoryBound(to: Float.self),
           let rightData = abl[1].mData?.assumingMemoryBound(to: Float.self) {
            let silent = render(left: leftData, right: rightData, frameCount: frames)
            isSilence.pointee = ObjCBool(silent)
            return noErr
        }

        if abl.count == 1, let singleData = abl[0].mData?.assumingMemoryBound(to: Float.self) {
            let channels = Int(abl[0].mNumberChannels)
            var remaining = frames
            var offset = 0
            var allSilent = true

            while remaining > 0 {
                let chunk = min(remaining, Self.scratchFrameCapacity)
                let chunkSilent = render(left: scratchLeft, right: scratchRight, frameCount: chunk)
                allSilent = allSilent && chunkSilent

                if channels >= 2 {
                    for i in 0..<chunk {
                        let base = (offset + i) * channels
                        singleData[base] = scratchLeft[i]
                        singleData[base + 1] = scratchRight[i]
                        if channels > 2 {
                            for ch in 2..<channels {
                                singleData[base + ch] = 0.0
                            }
                        }
                    }
                } else {
                    for i in 0..<chunk {
                        singleData[offset + i] = 0.5 * (scratchLeft[i] + scratchRight[i])
                    }
                }

                offset += chunk
                remaining -= chunk
            }

            isSilence.pointee = ObjCBool(allSilent)
            return noErr
        }

        isSilence.pointee = ObjCBool(true)
        updateActiveRenderSlotMask(inFlight: false)
        return noErr
    }

    /// Renders `frameCount` stereo Float32 frames into `left` and `right` buffers.
    /// Returns `true` when the rendered block is entirely silent.
    @discardableResult
    public func render(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) -> Bool {
        // Publish in-flight render bit before popping from ring so retired slots cannot be freed mid-pass.
        updateActiveRenderSlotMask(inFlight: true)
        drainRingCommands()

        guard frameCount > 0 else {
            updateActiveRenderSlotMask(inFlight: false)
            return true
        }

        for i in 0..<frameCount {
            left[i] = 0.0
            right[i] = 0.0
        }

        let targetVolume = max(0.0, min(1.5, ks_params_get_master_volume(params)))
        let toneX = max(-1.0, min(1.0, ks_params_get_tone_x(params)))
        let targetToneY = max(-1.0, min(1.0, ks_params_get_tone_y(params)))
        let spatialEnabled = ks_params_get_spatial_enabled(params)
        let spatialWidth = max(0.0, min(1.0, ks_params_get_spatial_width(params)))

        if !hasRenderedFirstPass {
            smoothedVolume = targetVolume
            smoothedToneY = targetToneY
            hasRenderedFirstPass = true
            updateShelfBiquads(forToneY: smoothedToneY)
        }

        let pitchMultiplier = powf(2.0, (toneX * 4.0) / 12.0)
        let headShadowAlpha = 1.0 - expf(-2.0 * Float.pi * 4_000.0 / sampleRate)
        let rowTiltAlpha = 1.0 - expf(-2.0 * Float.pi * 1_600.0 / sampleRate)

        var anyVoiceActive = false
        for voiceIdx in 0..<Self.maxVoices {
            if !voices[voiceIdx].isActive {
                continue
            }

            let bankSlotIndex = Int(voices[voiceIdx].bankSlot)
            guard bankSlotIndex >= 0, bankSlotIndex < BankSlotTable.capacity else {
                voices[voiceIdx].isActive = false
                continue
            }

            let slotDesc = rawSlots[bankSlotIndex]
            let sampleIdx = Int(voices[voiceIdx].sampleIndex)
            guard sampleIdx >= 0,
                  sampleIdx < Int(slotDesc.sampleCount),
                  let slicesPtr = slotDesc.slices else {
                voices[voiceIdx].isActive = false
                continue
            }

            let slice = slicesPtr[sampleIdx]
            let sampleFrames = Int(slice.frameCount)
            guard sampleFrames > 0, let samplePtr = slice.pointer else {
                voices[voiceIdx].isActive = false
                continue
            }

            anyVoiceActive = true
            let rateRatio = (slice.sampleRate > 0 ? slice.sampleRate : sampleRate) / sampleRate
            let step = Double(max(0.1, min(8.0, voices[voiceIdx].basePlaybackRate * pitchMultiplier * rateRatio)))
            let voiceGain = voices[voiceIdx].gain

            let rawPan = spatialEnabled ? (voices[voiceIdx].panX * spatialWidth) : 0.0
            let clampedPan = max(-1.0, min(1.0, rawPan))
            let absPan = abs(clampedPan)

            // Equal-power ILD keeping far-ear signal audible for ITD & head-shadow localization cues.
            let ildPan = clampedPan * 0.65
            let angle = (ildPan + 1.0) * (Float.pi * 0.25)
            let gainL = cosf(angle) * voiceGain
            let gainR = sinf(angle) * voiceGain

            let delaySamples = spatialEnabled
                ? min(Self.maxITDDelaySamples, max(0, Int(roundf(absPan * Float(Self.maxITDDelaySamples)))))
                : 0
            let isSourceLeft = clampedPan < 0.0
            let tiltFactor: Float = spatialEnabled ? (0.14 * voices[voiceIdx].posY * spatialWidth) : 0.0
            let rowAttenuation: Float = spatialEnabled ? (1.0 - 0.04 * voices[voiceIdx].posY * spatialWidth) : 1.0

            let delayBase = itdDelayLines + (voiceIdx * Self.itdBufferCapacity)
            var position = voices[voiceIdx].position
            var writeIdx = voices[voiceIdx].itdWriteIndex
            var tailRemaining = voices[voiceIdx].tailRemaining
            var farLP = voices[voiceIdx].farEarLPState
            var rowLP = voices[voiceIdx].rowTiltLPState

            for frame in 0..<frameCount {
                var monoSample: Float = 0.0

                let idx = Int(position)
                if idx >= 0 && idx < sampleFrames {
                    let t = Float(position - Double(idx))
                    let y0 = idx > 0 ? samplePtr[idx - 1] : samplePtr[0]
                    let y1 = samplePtr[idx]
                    let y2 = (idx + 1 < sampleFrames) ? samplePtr[idx + 1] : 0.0
                    let y3 = (idx + 2 < sampleFrames) ? samplePtr[idx + 2] : 0.0

                    // 4-point Catmull-Rom cubic Hermite interpolation.
                    let c0 = y1
                    let c1 = 0.5 * (y2 - y0)
                    let c2 = y0 - 2.5 * y1 + 2.0 * y2 - 0.5 * y3
                    let c3 = 0.5 * (y3 - y0) + 1.5 * (y1 - y2)
                    monoSample = ((c3 * t + c2) * t + c1) * t + c0

                    position += step
                    if position >= Double(sampleFrames) {
                        tailRemaining = spatialEnabled ? Int32(delaySamples) : 0
                    }
                } else if tailRemaining > 0 {
                    tailRemaining -= 1
                } else {
                    voices[voiceIdx].isActive = false
                    break
                }

                if spatialEnabled {
                    rowLP += rowTiltAlpha * (monoSample - rowLP)
                    monoSample = (monoSample + tiltFactor * (monoSample - rowLP)) * rowAttenuation
                }

                delayBase[Int(writeIdx & Self.itdBufferMask)] = monoSample

                if !spatialEnabled || (delaySamples == 0 && absPan < 1e-5) {
                    left[frame] += monoSample * gainL
                    right[frame] += monoSample * gainR
                } else {
                    let farDelayed = delayBase[Int((writeIdx &- UInt32(delaySamples)) & Self.itdBufferMask)]
                    farLP += headShadowAlpha * (farDelayed - farLP)
                    let shadowedFar = farDelayed + absPan * (farLP - farDelayed)

                    if isSourceLeft {
                        left[frame] += monoSample * gainL
                        right[frame] += shadowedFar * gainR
                    } else {
                        left[frame] += shadowedFar * gainL
                        right[frame] += monoSample * gainR
                    }
                }

                writeIdx &+= 1
                if position >= Double(sampleFrames) && tailRemaining <= 0 {
                    voices[voiceIdx].isActive = false
                    break
                }
            }

            voices[voiceIdx].position = position
            voices[voiceIdx].itdWriteIndex = writeIdx
            voices[voiceIdx].tailRemaining = tailRemaining
            voices[voiceIdx].farEarLPState = farLP
            voices[voiceIdx].rowTiltLPState = rowLP
            if position >= Double(sampleFrames) && tailRemaining <= 0 {
                voices[voiceIdx].isActive = false
            }
        }

        let hasFilterTail = lowShelfLeft.hasAudibleTail
            || lowShelfRight.hasAudibleTail
            || highShelfLeft.hasAudibleTail
            || highShelfRight.hasAudibleTail

        let blockSilent = !anyVoiceActive && !hasFilterTail

        if anyVoiceActive || hasFilterTail {
            // ~2 ms exponential parameter smoothing prevents zipper artifacts on rapid drags.
            let smoothCoeff = 1.0 - expf(-1.0 / (0.002 * sampleRate))

            for frame in 0..<frameCount {
                smoothedVolume += smoothCoeff * (targetVolume - smoothedVolume)
                smoothedToneY += smoothCoeff * (targetToneY - smoothedToneY)

                if (frame & 31) == 0 && abs(smoothedToneY - lastBiquadToneY) > 1e-4 {
                    updateShelfBiquads(forToneY: smoothedToneY)
                }

                var l = lowShelfLeft.process(left[frame])
                var r = lowShelfRight.process(right[frame])
                l = highShelfLeft.process(l)
                r = highShelfRight.process(r)

                l *= smoothedVolume
                r *= smoothedVolume

                if !l.isFinite { l = 0.0 }
                if !r.isFinite { r = 0.0 }

                left[frame] = max(-1.0, min(1.0, tanhf(l * 0.92)))
                right[frame] = max(-1.0, min(1.0, tanhf(r * 0.92)))
            }
        } else {
            smoothedVolume = targetVolume
            smoothedToneY = targetToneY
            if abs(smoothedToneY - lastBiquadToneY) > 1e-4 {
                updateShelfBiquads(forToneY: smoothedToneY)
            }
        }

        updateActiveRenderSlotMask(inFlight: false)
        return blockSilent
    }

    private func drainRingCommands() {
        var command = KSVoiceCommand()
        while ks_ring_pop(ring, &command) {
            activateVoice(with: command)
        }
    }

    private func activateVoice(with command: KSVoiceCommand) {
        let bankSlotIdx = Int(command.bankSlot)
        guard bankSlotIdx >= 0, bankSlotIdx < BankSlotTable.capacity else { return }

        let slotDesc = rawSlots[bankSlotIdx]
        let sampleIdx = Int(command.sampleIndex)
        guard sampleIdx >= 0,
              sampleIdx < Int(slotDesc.sampleCount),
              let slices = slotDesc.slices else {
            return
        }
        let slice = slices[sampleIdx]
        guard slice.frameCount > 0, slice.pointer != nil else { return }

        var targetIndex = -1
        var oldestAge = UInt64.max
        var oldestIndex = 0

        for i in 0..<Self.maxVoices {
            if !voices[i].isActive {
                targetIndex = i
                break
            }
            if voices[i].age < oldestAge {
                oldestAge = voices[i].age
                oldestIndex = i
            }
        }

        if targetIndex < 0 {
            targetIndex = oldestIndex
        }

        let delayBase = itdDelayLines + (targetIndex * Self.itdBufferCapacity)
        delayBase.update(repeating: 0.0, count: Self.itdBufferCapacity)

        var slot = VoiceSlot()
        slot.isActive = true
        slot.bankSlot = command.bankSlot
        slot.sampleIndex = command.sampleIndex
        slot.position = 0.0
        slot.basePlaybackRate = command.playbackRate.isFinite && command.playbackRate > 0 ? command.playbackRate : 1.0
        slot.gain = command.gain.isFinite ? max(0.0, min(2.0, command.gain)) : 1.0
        slot.panX = command.panX.isFinite ? max(-1.0, min(1.0, command.panX)) : 0.0
        slot.posY = command.posY.isFinite ? max(-1.0, min(1.0, command.posY)) : 0.0
        slot.age = nextVoiceAge
        nextVoiceAge &+= 1

        voices[targetIndex] = slot
    }

    private func updateShelfBiquads(forToneY toneY: Float) {
        let clampedY = Double(max(-1.0, min(1.0, toneY)))
        let lowGainDB = -clampedY * 6.0
        let highGainDB = clampedY * 6.0
        let fs = Double(sampleRate)

        lowShelfLeft.configureLowShelf(frequency: 280.0, sampleRate: fs, gainDB: lowGainDB)
        lowShelfRight.configureLowShelf(frequency: 280.0, sampleRate: fs, gainDB: lowGainDB)
        highShelfLeft.configureHighShelf(frequency: 3_200.0, sampleRate: fs, gainDB: highGainDB)
        highShelfRight.configureHighShelf(frequency: 3_200.0, sampleRate: fs, gainDB: highGainDB)
        lastBiquadToneY = toneY
    }

    private func updateActiveRenderSlotMask(inFlight: Bool) {
        var mask: UInt32 = inFlight ? BankSlotTable.renderInFlightMaskBit : 0
        for i in 0..<Self.maxVoices where voices[i].isActive {
            let slot = voices[i].bankSlot
            if slot < UInt16(BankSlotTable.capacity) {
                mask |= (UInt32(1) << UInt32(slot))
            }
        }
        ks_params_set_active_render_slot_mask(params, mask)
    }
}
