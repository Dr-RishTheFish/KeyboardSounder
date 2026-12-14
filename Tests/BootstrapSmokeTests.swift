import CAudioAtomics
import Carbon.HIToolbox
@testable import KeyboardSounderCore
import XCTest

final class BootstrapSmokeTests: XCTestCase {
    func testSPSCRingPushPopAndCapacity() {
        guard let ring = ks_ring_create() else {
            XCTFail("ks_ring_create returned nil")
            return
        }
        defer { ks_ring_destroy(ring) }

        var emptyCmd = KSVoiceCommand()
        XCTAssertFalse(ks_ring_pop(ring, &emptyCmd))
        XCTAssertEqual(ks_ring_count(ring), 0)

        for i in 0..<Int(KS_RING_CAPACITY) {
            let cmd = KSVoiceCommand(
                bankSlot: UInt16(i % 4),
                sampleIndex: UInt16(i),
                isMouse: i % 2 == 0 ? 0 : 1,
                pad: (0, 0, 0),
                playbackRate: 1.0 + Float(i) * 0.001,
                gain: 0.75,
                panX: -0.5,
                posY: 0.25
            )
            XCTAssertTrue(ks_ring_push(ring, cmd), "Failed to push at index \(i)")
        }

        XCTAssertEqual(ks_ring_count(ring), KS_RING_CAPACITY)

        // 257th push must fail when full.
        let overflowCmd = KSVoiceCommand(
            bankSlot: 0,
            sampleIndex: 999,
            isMouse: 0,
            pad: (0, 0, 0),
            playbackRate: 1.0,
            gain: 1.0,
            panX: 0.0,
            posY: 0.0
        )
        XCTAssertFalse(ks_ring_push(ring, overflowCmd))

        for i in 0..<Int(KS_RING_CAPACITY) {
            var popped = KSVoiceCommand()
            XCTAssertTrue(ks_ring_pop(ring, &popped), "Failed to pop at index \(i)")
            XCTAssertEqual(popped.sampleIndex, UInt16(i))
            XCTAssertEqual(popped.bankSlot, UInt16(i % 4))
            XCTAssertEqual(popped.isMouse, UInt8(i % 2 == 0 ? 0 : 1))
        }

        XCTAssertEqual(ks_ring_count(ring), 0)
        XCTAssertFalse(ks_ring_pop(ring, &emptyCmd))
    }

    func testAudioParamsAtomicAccessors() {
        guard let params = ks_params_create() else {
            XCTFail("ks_params_create returned nil")
            return
        }
        defer { ks_params_destroy(params) }

        XCTAssertEqual(ks_params_get_active_keyboard_bank_slot(params), UInt16(KS_INVALID_BANK_SLOT))
        XCTAssertEqual(ks_params_get_active_mouse_bank_slot(params), UInt16(KS_INVALID_BANK_SLOT))
        XCTAssertEqual(ks_params_get_active_render_slot_mask(params), 0)

        ks_params_set_master_volume(params, 0.92)
        ks_params_set_key_up_volume_ratio(params, 0.42)
        ks_params_set_tone_x(params, -0.35)
        ks_params_set_tone_y(params, 0.65)
        ks_params_set_spatial_width(params, 0.85)
        ks_params_set_spatial_enabled(params, false)
        ks_params_set_active_keyboard_bank_slot(params, 2)
        ks_params_set_active_mouse_bank_slot(params, 3)
        ks_params_set_active_render_slot_mask(params, 0b1100)

        XCTAssertEqual(ks_params_get_master_volume(params), 0.92, accuracy: 0.0001)
        XCTAssertEqual(ks_params_get_key_up_volume_ratio(params), 0.42, accuracy: 0.0001)
        XCTAssertEqual(ks_params_get_tone_x(params), -0.35, accuracy: 0.0001)
        XCTAssertEqual(ks_params_get_tone_y(params), 0.65, accuracy: 0.0001)
        XCTAssertEqual(ks_params_get_spatial_width(params), 0.85, accuracy: 0.0001)
        XCTAssertFalse(ks_params_get_spatial_enabled(params))
        XCTAssertEqual(ks_params_get_active_keyboard_bank_slot(params), 2)
        XCTAssertEqual(ks_params_get_active_mouse_bank_slot(params), 3)
        XCTAssertEqual(ks_params_get_active_render_slot_mask(params), 0b1100)
    }

    func testContractsSoundBankLookupAndDefaults() {
        let samples = [
            AudioSampleBuffer(samples: [0.1, 0.2], sampleRate: 48_000),
            AudioSampleBuffer(samples: [0.3, 0.4], sampleRate: 48_000),
            AudioSampleBuffer(samples: [0.5, 0.6], sampleRate: 48_000),
            AudioSampleBuffer(samples: [0.7, 0.8], sampleRate: 48_000)
        ]
        let bank = SoundBankPayload(
            id: "test-pack",
            samples: samples,
            categoryIndices: [
                .alpha: [.down: [0], .up: [1]],
                .space: [.down: [2]]
            ],
            keyOverrideIndices: [
                0x24: [.down: [3]]
            ],
            mouseIndices: [
                .left: [.down: [0], .up: [1]]
            ]
        )

        // Override wins over category
        XCTAssertEqual(bank.sampleIndices(forKeyCode: 0x24, category: .enter, phase: .down), [3])
        // Category wins when present
        XCTAssertEqual(bank.sampleIndices(forKeyCode: 0x31, category: .space, phase: .down), [2])
        // Falls back to alpha when category missing
        XCTAssertEqual(bank.sampleIndices(forKeyCode: 0x33, category: .backspace, phase: .down), [0])
        // Mouse falls back to left button
        XCTAssertEqual(bank.mouseSampleIndices(for: .right, phase: .up), [1])
        // Bounds-checked access
        XCTAssertNotNil(bank.sample(at: 0))
        XCTAssertNil(bank.sample(at: 99))

        let hotkey = HotkeyBinding.default
        XCTAssertEqual(hotkey.keyCode, 0x28)
        XCTAssertEqual(hotkey.modifiers, UInt32(cmdKey | shiftKey))
        XCTAssertEqual(hotkey.displayString, "⌘⇧K")

        for reason in MuteReason.allCases {
            XCTAssertFalse(reason.displayLabel.isEmpty)
        }
        XCTAssertEqual(TypingStatsSnapshot.empty.totalKeystrokes, 0)
    }

    @MainActor
    func testAppCommandRouterDispatch() async {
        final class MockDispatcher: AppCommandDispatching {
            var actions: [AppURLAction] = []
            func handle(_ action: AppURLAction) async { actions.append(action) }
            func isSoundEnabled() async -> Bool { true }
            func activeKeyboardPackID() async -> String? { "cherry" }
            func availableKeyboardPacks() async -> [SoundPackSummary] { [] }
            func currentVolume() async -> Double { 0.8 }
        }

        let mock = MockDispatcher()
        let router = AppCommandRouter.shared
        router.handler = mock
        defer { router.handler = nil }

        await router.dispatch(.setPack("topre"))
        await router.dispatch(.setVolume(0.65))
        XCTAssertEqual(mock.actions, [.setPack("topre"), .setVolume(0.65)])
    }
}
