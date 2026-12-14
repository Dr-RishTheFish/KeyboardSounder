import CAudioAtomics
@testable import KeyboardSounderCore
import XCTest

final class AudioDSPTests: XCTestCase {
    // MARK: - Helpers

    private func makeSineSamples(frequency: Double, sampleRate: Double = 48_000, frameCount: Int, amplitude: Float = 0.5) -> [Float] {
        (0..<frameCount).map { i in
            let phase = 2.0 * Double.pi * frequency * Double(i) / sampleRate
            return amplitude * Float(sin(phase))
        }
    }

    private func rms(_ samples: [Float]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let sumSquares = samples.reduce(0.0) { acc, s in
            acc + Double(s) * Double(s)
        }
        return sqrt(sumSquares / Double(samples.count))
    }

    private func zeroCrossings(_ samples: [Float]) -> Int {
        guard samples.count > 1 else { return 0 }
        var count = 0
        for i in 1..<samples.count {
            if samples[i - 1] <= 0 && samples[i] > 0 {
                count += 1
            }
        }
        return count
    }

    // MARK: - SPSC Ring Buffer Wraparound

    func testSPSCRingWraparoundOrderingAndBounds() {
        guard let ring = ks_ring_create() else {
            XCTFail("ks_ring_create returned nil")
            return
        }
        defer { ks_ring_destroy(ring) }

        // Phase 1: push 200, pop 150 (leaves 50 items at indices 150..<200).
        for i in 0..<200 {
            let cmd = KSVoiceCommand(
                bankSlot: UInt16(i % 16),
                sampleIndex: UInt16(i),
                isMouse: 0,
                pad: (0, 0, 0),
                playbackRate: 1.0,
                gain: 1.0,
                panX: 0.0,
                posY: 0.0
            )
            XCTAssertTrue(ks_ring_push(ring, cmd))
        }
        XCTAssertEqual(ks_ring_count(ring), 200)

        for i in 0..<150 {
            var popped = KSVoiceCommand()
            XCTAssertTrue(ks_ring_pop(ring, &popped))
            XCTAssertEqual(popped.sampleIndex, UInt16(i))
        }
        XCTAssertEqual(ks_ring_count(ring), 50)

        // Phase 2: push 206 more -> wraps around capacity 256 (head crosses 256 -> 406).
        for i in 200..<406 {
            let cmd = KSVoiceCommand(
                bankSlot: UInt16(i % 16),
                sampleIndex: UInt16(i),
                isMouse: 1,
                pad: (0, 0, 0),
                playbackRate: 1.05,
                gain: 0.8,
                panX: -0.25,
                posY: 0.5
            )
            XCTAssertTrue(ks_ring_push(ring, cmd), "Failed wraparound push at \(i)")
        }
        XCTAssertEqual(ks_ring_count(ring), KS_RING_CAPACITY)

        // Full ring must reject another push.
        let overflow = KSVoiceCommand(
            bankSlot: 0,
            sampleIndex: 999,
            isMouse: 0,
            pad: (0, 0, 0),
            playbackRate: 1.0,
            gain: 1.0,
            panX: 0.0,
            posY: 0.0
        )
        XCTAssertFalse(ks_ring_push(ring, overflow))

        // Drain all 256 items and verify exact FIFO sequence 150..<406.
        for expected in 150..<406 {
            var popped = KSVoiceCommand()
            XCTAssertTrue(ks_ring_pop(ring, &popped))
            XCTAssertEqual(popped.sampleIndex, UInt16(expected))
            XCTAssertEqual(popped.bankSlot, UInt16(expected % 16))
        }
        XCTAssertEqual(ks_ring_count(ring), 0)

        var empty = KSVoiceCommand()
        XCTAssertFalse(ks_ring_pop(ring, &empty))
    }

    // MARK: - Biquad Stability & Tone Pad Response

    func testBiquadStabilityAcrossTonePadSweep() {
        guard let ring = ks_ring_create(),
              let params = ks_params_create() else {
            XCTFail("Failed to allocate CAudioAtomics")
            return
        }
        defer {
            ks_ring_destroy(ring)
            ks_params_destroy(params)
        }

        ks_params_set_master_volume(params, 1.0)
        ks_params_set_spatial_enabled(params, false)

        let bankTable = BankSlotTable()
        let kernel = AudioRenderKernel(sampleRate: 48_000, bankTable: bankTable, ring: ring, params: params)

        let sine = makeSineSamples(frequency: 440, frameCount: 4096, amplitude: 0.6)
        let bank = SoundBankPayload(
            id: "sweep-bank",
            samples: [AudioSampleBuffer(samples: sine, sampleRate: 48_000)],
            categoryIndices: [.alpha: [.down: [0]]]
        )
        guard let slot = bankTable.installBank(bank, isMouse: false, params: params, ring: ring, engineIsRunning: false) else {
            XCTFail("Failed to install bank")
            return
        }

        _ = ks_ring_push(
            ring,
            KSVoiceCommand(bankSlot: slot, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: 0.0, posY: 0.0)
        )

        var left = [Float](repeating: 0, count: 256)
        var right = [Float](repeating: 0, count: 256)
        let toneValues: [Float] = [-1.0, -0.75, -0.25, 0.0, 0.25, 0.75, 1.0, -1.0, 1.0, 0.0]

        for toneY in toneValues {
            ks_params_set_tone_y(params, toneY)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 256)
                }
            }
            for sample in left + right {
                XCTAssertTrue(sample.isFinite, "Non-finite output detected at toneY=\(toneY)")
                XCTAssertGreaterThanOrEqual(sample, -1.0)
                XCTAssertLessThanOrEqual(sample, 1.0)
            }
        }

        // Render past sample completion + tail and ensure filter settles cleanly without oscillation.
        for _ in 0..<20 {
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 256)
                }
            }
        }
        XCTAssertLessThan(rms(left), 1e-4)
        XCTAssertLessThan(rms(right), 1e-4)
    }

    func testTonePadYLowshelfAndHighshelfSpectralTilt() {
        func measureRMS(frequency: Double, toneY: Float) -> Double {
            guard let ring = ks_ring_create(), let params = ks_params_create() else {
                XCTFail("Failed to allocate CAudioAtomics")
                return 0
            }
            defer {
                ks_ring_destroy(ring)
                ks_params_destroy(params)
            }

            ks_params_set_master_volume(params, 1.0)
            ks_params_set_tone_y(params, toneY)
            ks_params_set_spatial_enabled(params, false)

            let bankTable = BankSlotTable()
            let kernel = AudioRenderKernel(sampleRate: 48_000, bankTable: bankTable, ring: ring, params: params)

            let sine = makeSineSamples(frequency: frequency, frameCount: 2048, amplitude: 0.25)
            let bank = SoundBankPayload(
                id: "eq-test",
                samples: [AudioSampleBuffer(samples: sine, sampleRate: 48_000)],
                categoryIndices: [.alpha: [.down: [0]]]
            )
            let slot = bankTable.installBank(bank, isMouse: false, params: params, ring: ring, engineIsRunning: false)!
            _ = ks_ring_push(
                ring,
                KSVoiceCommand(bankSlot: slot, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: 0.0, posY: 0.0)
            )

            var left = [Float](repeating: 0, count: 2048)
            var right = [Float](repeating: 0, count: 2048)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 2048)
                }
            }
            return rms(Array(left.dropFirst(512)))
        }

        let deepLowRMS = measureRMS(frequency: 120, toneY: -1.0)
        let crispLowRMS = measureRMS(frequency: 120, toneY: 1.0)
        XCTAssertGreaterThan(deepLowRMS, crispLowRMS * 1.5, "Deep (-1) must boost 120 Hz lows relative to Crisp (+1)")

        let deepHighRMS = measureRMS(frequency: 6_000, toneY: -1.0)
        let crispHighRMS = measureRMS(frequency: 6_000, toneY: 1.0)
        XCTAssertGreaterThan(crispHighRMS, deepHighRMS * 1.5, "Crisp (+1) must boost 6000 Hz highs relative to Deep (-1)")
    }

    func testTonePadXPitchResampling() {
        func measureZeroCrossings(toneX: Float) -> Int {
            guard let ring = ks_ring_create(), let params = ks_params_create() else {
                XCTFail("Failed to allocate CAudioAtomics")
                return 0
            }
            defer {
                ks_ring_destroy(ring)
                ks_params_destroy(params)
            }

            ks_params_set_master_volume(params, 1.0)
            ks_params_set_tone_x(params, toneX)
            ks_params_set_tone_y(params, 0.0)
            ks_params_set_spatial_enabled(params, false)

            let bankTable = BankSlotTable()
            let kernel = AudioRenderKernel(sampleRate: 48_000, bankTable: bankTable, ring: ring, params: params)

            let sine = makeSineSamples(frequency: 440, frameCount: 8192, amplitude: 0.4)
            let bank = SoundBankPayload(
                id: "pitch-test",
                samples: [AudioSampleBuffer(samples: sine, sampleRate: 48_000)],
                categoryIndices: [.alpha: [.down: [0]]]
            )
            let slot = bankTable.installBank(bank, isMouse: false, params: params, ring: ring, engineIsRunning: false)!
            _ = ks_ring_push(
                ring,
                KSVoiceCommand(bankSlot: slot, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: 0.0, posY: 0.0)
            )

            var left = [Float](repeating: 0, count: 4096)
            var right = [Float](repeating: 0, count: 4096)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 4096)
                }
            }
            return zeroCrossings(left)
        }

        let lowPitchZC = measureZeroCrossings(toneX: -1.0)
        let neutralZC = measureZeroCrossings(toneX: 0.0)
        let highPitchZC = measureZeroCrossings(toneX: 1.0)

        XCTAssertLessThan(lowPitchZC, neutralZC)
        XCTAssertGreaterThan(highPitchZC, neutralZC)
    }

    // MARK: - Binaural Spatial Audio Asymmetry (ILD + ITD)

    func testBinauralStereoAsymmetryAndITD() {
        func renderImpulse(panX: Float, spatialEnabled: Bool) -> (left: [Float], right: [Float]) {
            guard let ring = ks_ring_create(), let params = ks_params_create() else {
                XCTFail("Failed to allocate CAudioAtomics")
                return ([], [])
            }
            defer {
                ks_ring_destroy(ring)
                ks_params_destroy(params)
            }

            ks_params_set_master_volume(params, 1.0)
            ks_params_set_tone_x(params, 0.0)
            ks_params_set_tone_y(params, 0.0)
            ks_params_set_spatial_enabled(params, spatialEnabled)
            ks_params_set_spatial_width(params, 1.0)

            let bankTable = BankSlotTable()
            let kernel = AudioRenderKernel(sampleRate: 48_000, bankTable: bankTable, ring: ring, params: params)

            var pulse = [Float](repeating: 0, count: 64)
            pulse[0] = 0.8

            let bank = SoundBankPayload(
                id: "binaural-test",
                samples: [AudioSampleBuffer(samples: pulse, sampleRate: 48_000)],
                categoryIndices: [.alpha: [.down: [0]]]
            )
            let slot = bankTable.installBank(bank, isMouse: false, params: params, ring: ring, engineIsRunning: false)!
            _ = ks_ring_push(
                ring,
                KSVoiceCommand(bankSlot: slot, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: panX, posY: 0.0)
            )

            var left = [Float](repeating: 0, count: 128)
            var right = [Float](repeating: 0, count: 128)
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 128)
                }
            }
            return (left, right)
        }

        let leftKey = renderImpulse(panX: -1.0, spatialEnabled: true)
        XCTAssertGreaterThan(rms(leftKey.left), rms(leftKey.right) * 2.0, "Left key must have higher left energy (ILD)")
        let peakIndexL1 = leftKey.left.enumerated().max(by: { abs($0.element) < abs($1.element) })!.offset
        let peakIndexR1 = leftKey.right.enumerated().max(by: { abs($0.element) < abs($1.element) })!.offset
        XCTAssertEqual(peakIndexL1, 0)
        XCTAssertGreaterThanOrEqual(peakIndexR1 - peakIndexL1, 12, "Right ear must be delayed by ~16-sample ITD")
        XCTAssertLessThanOrEqual(peakIndexR1 - peakIndexL1, 20)

        let rightKey = renderImpulse(panX: 1.0, spatialEnabled: true)
        XCTAssertGreaterThan(rms(rightKey.right), rms(rightKey.left) * 2.0, "Right key must have higher right energy (ILD)")
        let peakIndexL2 = rightKey.left.enumerated().max(by: { abs($0.element) < abs($1.element) })!.offset
        let peakIndexR2 = rightKey.right.enumerated().max(by: { abs($0.element) < abs($1.element) })!.offset
        XCTAssertEqual(peakIndexR2, 0)
        XCTAssertGreaterThanOrEqual(peakIndexL2 - peakIndexR2, 12)

        let disabled = renderImpulse(panX: -1.0, spatialEnabled: false)
        for i in 0..<disabled.left.count {
            XCTAssertEqual(disabled.left[i], disabled.right[i], accuracy: 1e-6)
        }
    }

    // MARK: - Polyphonic Mixing & Soft Limiter Clamping

    func testPolyphonicMixingClampedToUnitRange() {
        guard let ring = ks_ring_create(), let params = ks_params_create() else {
            XCTFail("Failed to allocate CAudioAtomics")
            return
        }
        defer {
            ks_ring_destroy(ring)
            ks_params_destroy(params)
        }

        ks_params_set_master_volume(params, 1.0)
        ks_params_set_tone_y(params, -1.0)
        ks_params_set_spatial_enabled(params, true)
        ks_params_set_spatial_width(params, 0.75)

        let bankTable = BankSlotTable()
        let kernel = AudioRenderKernel(sampleRate: 48_000, bankTable: bankTable, ring: ring, params: params)

        let loud = makeSineSamples(frequency: 300, frameCount: 512, amplitude: 1.0)
        let bank = SoundBankPayload(
            id: "poly-test",
            samples: [AudioSampleBuffer(samples: loud, sampleRate: 48_000)],
            categoryIndices: [.alpha: [.down: [0]]]
        )
        let slot = bankTable.installBank(bank, isMouse: false, params: params, ring: ring, engineIsRunning: false)!

        // Trigger 72 overlapping loud voices (> 64 pool capacity to exercise voice stealing).
        for i in 0..<72 {
            let panX = Float(i % 11) / 5.0 - 1.0
            _ = ks_ring_push(
                ring,
                KSVoiceCommand(bankSlot: slot, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: panX, posY: 0.0)
            )
        }

        var left = [Float](repeating: 0, count: 512)
        var right = [Float](repeating: 0, count: 512)
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 512)
            }
        }

        var peak: Float = 0
        for i in 0..<512 {
            XCTAssertTrue(left[i].isFinite && right[i].isFinite)
            XCTAssertGreaterThanOrEqual(left[i], -1.0)
            XCTAssertLessThanOrEqual(left[i], 1.0)
            XCTAssertGreaterThanOrEqual(right[i], -1.0)
            XCTAssertLessThanOrEqual(right[i], 1.0)
            peak = max(peak, max(abs(left[i]), abs(right[i])))
        }
        XCTAssertGreaterThan(peak, 0.9, "Polyphonic sum should engage soft limiter near unit range")
    }

    // MARK: - Active Slot Mask & Safe Bank Retirement

    func testActiveSlotMaskTrackingAndSafeRetirement() {
        guard let ring = ks_ring_create(), let params = ks_params_create() else {
            XCTFail("Failed to allocate CAudioAtomics")
            return
        }
        defer {
            ks_ring_destroy(ring)
            ks_params_destroy(params)
        }

        ks_params_set_master_volume(params, 0.8)
        ks_params_set_spatial_enabled(params, false)

        let bankTable = BankSlotTable()
        let kernel = AudioRenderKernel(sampleRate: 48_000, bankTable: bankTable, ring: ring, params: params)

        final class WeakBox {
            weak var value: SoundBankPayload?
            init(_ value: SoundBankPayload?) {
                self.value = value
            }
        }

        let (slotA, boxA): (UInt16, WeakBox) = {
            let bankA = SoundBankPayload(
                id: "bank-a",
                samples: [AudioSampleBuffer(samples: makeSineSamples(frequency: 500, frameCount: 1024), sampleRate: 48_000)],
                categoryIndices: [.alpha: [.down: [0]]]
            )
            let slot = bankTable.installBank(bankA, isMouse: false, params: params, ring: ring, engineIsRunning: false)!
            return (slot, WeakBox(bankA))
        }()
        XCTAssertEqual(ks_params_get_active_keyboard_bank_slot(params), slotA)

        let bankB = SoundBankPayload(
            id: "bank-b",
            samples: [AudioSampleBuffer(samples: makeSineSamples(frequency: 700, frameCount: 1024), sampleRate: 48_000)],
            categoryIndices: [.alpha: [.down: [0]]]
        )

        // Start a voice in slotA before switching to bankB.
        _ = ks_ring_push(
            ring,
            KSVoiceCommand(bankSlot: slotA, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: 0.0, posY: 0.0)
        )

        var left = [Float](repeating: 0, count: 256)
        var right = [Float](repeating: 0, count: 256)
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 256)
            }
        }
        XCTAssertNotEqual(ks_params_get_active_render_slot_mask(params) & (UInt32(1) << UInt32(slotA)), 0)

        // Switch keyboard bank to bankB while slotA voice is still rendering.
        let slotB = bankTable.installBank(bankB, isMouse: false, params: params, ring: ring, engineIsRunning: false)!
        XCTAssertNotEqual(slotB, slotA)
        XCTAssertEqual(ks_params_get_active_keyboard_bank_slot(params), slotB)

        // Even after reclaiming while slotA voice is active, bankA must stay retained.
        bankTable.reclaimRetiredSlots(params: params, ring: ring, engineIsRunning: false)
        XCTAssertNotNil(boxA.value, "Retired bank must remain alive while activeRenderSlotMask has its bit set")

        // Trigger slotB too and verify both slots appear simultaneously in the active mask.
        _ = ks_ring_push(
            ring,
            KSVoiceCommand(bankSlot: slotB, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: 0.0, posY: 0.0)
        )
        left.withUnsafeMutableBufferPointer { lBuf in
            right.withUnsafeMutableBufferPointer { rBuf in
                _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 256)
            }
        }
        let combinedMask = ks_params_get_active_render_slot_mask(params)
        XCTAssertNotEqual(combinedMask & (UInt32(1) << UInt32(slotA)), 0)
        XCTAssertNotEqual(combinedMask & (UInt32(1) << UInt32(slotB)), 0)

        // Render remaining frames so both voices complete.
        for _ in 0..<8 {
            left.withUnsafeMutableBufferPointer { lBuf in
                right.withUnsafeMutableBufferPointer { rBuf in
                    _ = kernel.render(left: lBuf.baseAddress!, right: rBuf.baseAddress!, frameCount: 256)
                }
            }
        }
        XCTAssertEqual(ks_params_get_active_render_slot_mask(params), 0)

        // Now zero active voices remain in slotA, so reclamation releases bankA cleanly.
        bankTable.reclaimRetiredSlots(params: params, ring: ring, engineIsRunning: false)
        XCTAssertNil(boxA.value, "Retired bank must be released once activeRenderSlotMask confirms zero active voices")
        XCTAssertEqual(bankTable.occupiedSlotCount(), 1)
    }

    func testReclaimRetiredSlotsRespectsInFlightRenderBitAndRingDrain() {
        guard let ring = ks_ring_create(), let params = ks_params_create() else {
            XCTFail("Failed to allocate CAudioAtomics")
            return
        }
        defer {
            ks_ring_destroy(ring)
            ks_params_destroy(params)
        }

        final class WeakBox {
            weak var value: SoundBankPayload?
            init(_ value: SoundBankPayload?) {
                self.value = value
            }
        }

        let bankTable = BankSlotTable()
        let (slotA, boxA): (UInt16, WeakBox) = {
            let bankA = SoundBankPayload(
                id: "inflight-a",
                samples: [AudioSampleBuffer(samples: makeSineSamples(frequency: 440, frameCount: 256), sampleRate: 48_000)],
                categoryIndices: [.alpha: [.down: [0]]]
            )
            let slot = bankTable.installBank(bankA, isMouse: false, params: params, ring: ring, engineIsRunning: true)!
            return (slot, WeakBox(bankA))
        }()

        // Retire slotA by installing bankB, then fill remaining slots while render in-flight bit is active.
        let bankB = SoundBankPayload(
            id: "inflight-b",
            samples: [AudioSampleBuffer(samples: makeSineSamples(frequency: 550, frameCount: 256), sampleRate: 48_000)],
            categoryIndices: [.alpha: [.down: [0]]]
        )
        _ = bankTable.installBank(bankB, isMouse: false, params: params, ring: ring, engineIsRunning: true)

        // Simulate render thread currently inside render() after popping commands (ring empty, slotA bit 0, in-flight bit 1).
        ks_params_set_active_render_slot_mask(params, BankSlotTable.renderInFlightMaskBit)
        bankTable.reclaimRetiredSlots(params: params, ring: ring, engineIsRunning: false)
        XCTAssertNotNil(boxA.value, "Retired bank must not be freed while render in-flight bit (bit 31) is set")

        // Even installing 16+ banks (which triggers forceDrainElapsed) must NOT reclaim slotA while in-flight bit is set.
        for i in 0..<BankSlotTable.capacity {
            let filler = SoundBankPayload(
                id: "filler-\(i)",
                samples: [AudioSampleBuffer(samples: [0.1, 0.2], sampleRate: 48_000)],
                categoryIndices: [.alpha: [.down: [0]]]
            )
            _ = bankTable.installBank(filler, isMouse: false, params: params, ring: ring, engineIsRunning: true)
        }
        XCTAssertNotNil(boxA.value, "Force-drain path must still respect in-flight render bit")

        // Clear in-flight bit, but push a queued command onto ring: non-empty ring must also block reclamation.
        ks_params_set_active_render_slot_mask(params, 0)
        _ = ks_ring_push(
            ring,
            KSVoiceCommand(bankSlot: slotA, sampleIndex: 0, isMouse: 0, pad: (0, 0, 0), playbackRate: 1.0, gain: 1.0, panX: 0.0, posY: 0.0)
        )
        bankTable.reclaimRetiredSlots(params: params, ring: ring, engineIsRunning: false)
        XCTAssertNotNil(boxA.value, "Retired bank must not be freed while queued ring commands remain")

        // Drain the ring and reclaim: now boxA must be safely released.
        var popped = KSVoiceCommand()
        XCTAssertTrue(ks_ring_pop(ring, &popped))
        bankTable.reclaimRetiredSlots(params: params, ring: ring, engineIsRunning: false)
        XCTAssertNil(boxA.value, "Retired bank must release once ring is empty, in-flight bit is clear, and voice bit is 0")
    }

    // MARK: - Engine Controls & Device Metadata

    func testEngineConcurrentTriggersAndDeviceEnumeration() {
        let engine = LockFreeAudioEngine()
        let bank = SoundBankPayload(
            id: "concurrent-pack",
            samples: [
                AudioSampleBuffer(samples: makeSineSamples(frequency: 600, frameCount: 256), sampleRate: 48_000),
                AudioSampleBuffer(samples: makeSineSamples(frequency: 900, frameCount: 256), sampleRate: 48_000)
            ],
            categoryIndices: [.alpha: [.down: [0], .up: [1]]],
            mouseIndices: [.left: [.down: [0], .up: [1]]]
        )

        engine.loadKeyboardBank(bank)
        engine.loadMouseBank(bank)
        engine.setPitchJitter(0.035)
        engine.setMasterVolume(0.75)
        engine.setKeyUpVolumeRatio(0.75)
        engine.setTone(x: 0.2, y: -0.3)
        engine.setSpatial(enabled: true, width: 0.8)
        engine.setMuted(false)

        DispatchQueue.concurrentPerform(iterations: 64) { index in
            engine.triggerKey(
                keyCode: UInt16(index % 12),
                category: .alpha,
                phase: index % 2 == 0 ? .down : .up,
                coordinate: KeyboardCoordinate(x: -0.5, y: 0.25)
            )
            engine.triggerMouse(button: .left, phase: index % 2 == 0 ? .down : .up)
        }

        engine.loadMouseBank(nil)
        engine.reclaimRetiredBanks()
        XCTAssertFalse(engine.isRunning)

        let deviceService = AudioDeviceService()
        _ = deviceService.outputDevices()
        _ = deviceService.isHeadphonesOrExternalActive()
        _ = deviceService.isMicrophoneActive()
    }
}
