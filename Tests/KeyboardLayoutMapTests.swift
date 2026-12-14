import Carbon.HIToolbox
import CoreGraphics
import IOKit.hidsystem
@testable import KeyboardSounderCore
import XCTest

final class KeyboardLayoutMapTests: XCTestCase {
    func testCategoryMappingsForAllSpecialAndAlphaKeys() {
        XCTAssertEqual(KeyboardLayoutMap.category(for: 49), .space)
        XCTAssertEqual(KeyboardLayoutMap.category(for: UInt16(kVK_Space)), .space)

        XCTAssertEqual(KeyboardLayoutMap.category(for: 36), .enter)
        XCTAssertEqual(KeyboardLayoutMap.category(for: 76), .enter)
        XCTAssertEqual(KeyboardLayoutMap.category(for: UInt16(kVK_Return)), .enter)
        XCTAssertEqual(KeyboardLayoutMap.category(for: UInt16(kVK_ANSI_KeypadEnter)), .enter)

        XCTAssertEqual(KeyboardLayoutMap.category(for: 51), .backspace)
        XCTAssertEqual(KeyboardLayoutMap.category(for: 117), .backspace)
        XCTAssertEqual(KeyboardLayoutMap.category(for: UInt16(kVK_Delete)), .backspace)
        XCTAssertEqual(KeyboardLayoutMap.category(for: UInt16(kVK_ForwardDelete)), .backspace)

        XCTAssertEqual(KeyboardLayoutMap.category(for: 57), .capslock)
        XCTAssertEqual(KeyboardLayoutMap.category(for: UInt16(kVK_CapsLock)), .capslock)

        let modifierCodes: [UInt16] = [54, 55, 56, 58, 59, 60, 61, 62, 63]
        for code in modifierCodes {
            XCTAssertEqual(KeyboardLayoutMap.category(for: code), .modifier, "Expected .modifier for keyCode \(code)")
            XCTAssertTrue(KeyboardLayoutMap.isModifierKeyCode(code))
        }
        XCTAssertTrue(KeyboardLayoutMap.isModifierKeyCode(57))

        let alphaCodes: [UInt16] = [
            UInt16(kVK_ANSI_A),
            UInt16(kVK_ANSI_G),
            UInt16(kVK_ANSI_H),
            UInt16(kVK_ANSI_Q),
            UInt16(kVK_ANSI_P),
            UInt16(kVK_ANSI_Z),
            UInt16(kVK_ANSI_1),
            UInt16(kVK_ANSI_0),
            UInt16(kVK_Tab),
            UInt16(kVK_Escape),
            UInt16(kVK_LeftArrow),
            UInt16(kVK_RightArrow),
            UInt16(kVK_F1),
            UInt16(kVK_F12)
        ]
        for code in alphaCodes {
            XCTAssertEqual(KeyboardLayoutMap.category(for: code), .alpha, "Expected .alpha for keyCode \(code)")
            XCTAssertFalse(KeyboardLayoutMap.isModifierKeyCode(code))
        }

        // Unassigned key codes fall back safely to .alpha and center coordinate.
        let unknown = KeyboardLayoutMap.classify(keyCode: 0x00FF)
        XCTAssertEqual(unknown.category, .alpha)
        XCTAssertEqual(unknown.coordinate, .center)
    }

    func testAllVirtualKeyCodesHaveBoundedCoordinates() {
        for rawCode in UInt16(0x00)...UInt16(0x7E) {
            let (category, coord) = KeyboardLayoutMap.classify(keyCode: rawCode)
            XCTAssertTrue(coord.x.isFinite && coord.y.isFinite)
            XCTAssertGreaterThanOrEqual(coord.x, -1.0, "x out of bounds for keyCode \(rawCode)")
            XCTAssertLessThanOrEqual(coord.x, 1.0, "x out of bounds for keyCode \(rawCode)")
            XCTAssertGreaterThanOrEqual(coord.y, -1.0, "y out of bounds for keyCode \(rawCode)")
            XCTAssertLessThanOrEqual(coord.y, 1.0, "y out of bounds for keyCode \(rawCode)")
            XCTAssertTrue(KeyCategory.allCases.contains(category))
        }
    }

    func testANSISpatialLeftRightSymmetryAndRowOrdering() {
        // Left side keys are strictly negative.
        let leftKeys: [Int] = [
            kVK_Escape, kVK_Tab, kVK_ANSI_Q, kVK_ANSI_A, kVK_ANSI_Z,
            kVK_Shift, kVK_Control, kVK_Option, kVK_Command
        ]
        for key in leftKeys {
            let coord = KeyboardLayoutMap.coordinate(for: UInt16(key))
            XCTAssertLessThan(coord.x, -0.35, "Expected negative x for left key \(key)")
        }

        // Center keys (G, H, Space) are near 0.
        XCTAssertLessThan(abs(KeyboardLayoutMap.coordinate(for: UInt16(kVK_ANSI_G)).x), 0.25)
        XCTAssertLessThan(abs(KeyboardLayoutMap.coordinate(for: UInt16(kVK_ANSI_H)).x), 0.25)
        XCTAssertEqual(KeyboardLayoutMap.coordinate(for: UInt16(kVK_Space)).x, 0.0, accuracy: 0.01)

        // Right side keys are strictly positive.
        let rightKeys: [Int] = [
            kVK_ANSI_P, kVK_Return, kVK_Delete, kVK_ForwardDelete,
            kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
            kVK_RightShift, kVK_RightCommand, kVK_RightOption, kVK_RightControl
        ]
        for key in rightKeys {
            let coord = KeyboardLayoutMap.coordinate(for: UInt16(key))
            XCTAssertGreaterThan(coord.x, 0.35, "Expected positive x for right key \(key)")
        }

        // Symmetric left/right modifier and ANSI key pairs share row y and opposite-sign x.
        let symmetricPairs: [(Int, Int, Float)] = [
            (kVK_Command, kVK_RightCommand, 0.01),
            (kVK_Option, kVK_RightOption, 0.01),
            (kVK_Control, kVK_RightControl, 0.01),
            (kVK_Shift, kVK_RightShift, 0.05),
            (kVK_Tab, kVK_ANSI_Backslash, 0.01),
            (kVK_ANSI_Q, kVK_ANSI_RightBracket, 0.01),
            (kVK_ANSI_W, kVK_ANSI_LeftBracket, 0.01),
            (kVK_ANSI_E, kVK_ANSI_P, 0.01),
            (kVK_ANSI_R, kVK_ANSI_O, 0.01),
            (kVK_ANSI_T, kVK_ANSI_I, 0.01),
            (kVK_ANSI_Y, kVK_ANSI_U, 0.01)
        ]
        for (left, right, tolerance) in symmetricPairs {
            let l = KeyboardLayoutMap.coordinate(for: UInt16(left))
            let r = KeyboardLayoutMap.coordinate(for: UInt16(right))
            XCTAssertEqual(l.y, r.y, accuracy: 0.001, "Expected equal row y for \(left) and \(right)")
            XCTAssertEqual(l.x + r.x, 0.0, accuracy: tolerance, "Expected horizontal symmetry for \(left) and \(right)")
        }

        // Horizontal monotonic ordering across rows.
        let qwertyRow = [
            kVK_Tab, kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E, kVK_ANSI_R, kVK_ANSI_T,
            kVK_ANSI_Y, kVK_ANSI_U, kVK_ANSI_I, kVK_ANSI_O, kVK_ANSI_P,
            kVK_ANSI_LeftBracket, kVK_ANSI_RightBracket, kVK_ANSI_Backslash
        ]
        for pair in zip(qwertyRow, qwertyRow.dropFirst()) {
            let lhs = KeyboardLayoutMap.coordinate(for: UInt16(pair.0))
            let rhs = KeyboardLayoutMap.coordinate(for: UInt16(pair.1))
            XCTAssertLessThan(lhs.x, rhs.x)
        }

        // Vertical bottom-to-top ordering.
        let spaceY = KeyboardLayoutMap.coordinate(for: UInt16(kVK_Space)).y
        let zY = KeyboardLayoutMap.coordinate(for: UInt16(kVK_ANSI_Z)).y
        let aY = KeyboardLayoutMap.coordinate(for: UInt16(kVK_ANSI_A)).y
        let qY = KeyboardLayoutMap.coordinate(for: UInt16(kVK_ANSI_Q)).y
        let oneY = KeyboardLayoutMap.coordinate(for: UInt16(kVK_ANSI_1)).y
        let escY = KeyboardLayoutMap.coordinate(for: UInt16(kVK_Escape)).y

        XCTAssertLessThan(spaceY, zY)
        XCTAssertLessThan(zY, aY)
        XCTAssertLessThan(aY, qY)
        XCTAssertLessThan(qY, oneY)
        XCTAssertLessThan(oneY, escY)
    }

    func testModifierBitmaskTableAndSimultaneousLeftRightTransitions() {
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 55), UInt64(NX_DEVICELCMDKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 54), UInt64(NX_DEVICERCMDKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 56), UInt64(NX_DEVICELSHIFTKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 60), UInt64(NX_DEVICERSHIFTKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 58), UInt64(NX_DEVICELALTKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 61), UInt64(NX_DEVICERALTKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 59), UInt64(NX_DEVICELCTLKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 62), UInt64(NX_DEVICERCTLKEYMASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 57), UInt64(NX_DEVICE_ALPHASHIFT_STATELESS_MASK))
        XCTAssertEqual(KeyboardLayoutMap.deviceFlagMask(forModifierKeyCode: 63), UInt64(NX_SECONDARYFNMASK))

        var tracker = ModifierStateTracker()

        // Press Left Shift, then Right Shift simultaneously, then release Left Shift first.
        let lShiftDown = CGEventFlags(rawValue: UInt64(NX_DEVICELSHIFTKEYMASK | NX_SHIFTMASK))
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 56, flags: lShiftDown), .down)
        XCTAssertEqual(tracker.pressedModifiers, [56])

        // Duplicate flagsChanged while still held is ignored.
        XCTAssertNil(tracker.processFlagsChanged(keyCode: 56, flags: lShiftDown))

        let bothShifts = CGEventFlags(rawValue: UInt64(NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK | NX_SHIFTMASK))
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 60, flags: bothShifts), .down)
        XCTAssertEqual(tracker.pressedModifiers, [56, 60])

        // Releasing LShift while RShift remains held keeps NX_SHIFTMASK set,
        // so device-dependent NX_DEVICELSHIFTKEYMASK must detect LShift up.
        let onlyRShift = CGEventFlags(rawValue: UInt64(NX_DEVICERSHIFTKEYMASK | NX_SHIFTMASK))
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 56, flags: onlyRShift), .up)
        XCTAssertEqual(tracker.pressedModifiers, [60])

        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 60, flags: []), .up)
        XCTAssertTrue(tracker.pressedModifiers.isEmpty)

        // Command, Option, Control, and Fn pairs.
        let rCmdFlags = CGEventFlags(rawValue: UInt64(NX_DEVICERCMDKEYMASK | NX_COMMANDMASK))
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 54, flags: rCmdFlags), .down)
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 54, flags: []), .up)

        let lOptFlags = CGEventFlags(rawValue: UInt64(NX_DEVICELALTKEYMASK | NX_ALTERNATEMASK))
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 58, flags: lOptFlags), .down)
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 58, flags: []), .up)

        let rCtrlFlags = CGEventFlags(rawValue: UInt64(NX_DEVICERCTLKEYMASK | NX_CONTROLMASK))
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 62, flags: rCtrlFlags), .down)
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 62, flags: []), .up)

        let fnFlags = CGEventFlags(rawValue: UInt64(NX_SECONDARYFNMASK))
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 63, flags: fnFlags), .down)
        XCTAssertEqual(tracker.processFlagsChanged(keyCode: 63, flags: []), .up)
        XCTAssertTrue(tracker.pressedModifiers.isEmpty)
    }

    func testCapsLockNeverGetsStuckInBothStatelessAndToggleModes() {
        // 1. Stateless physical press/release flags (modern Apple keyboards).
        var statelessTracker = ModifierStateTracker()
        let statelessPress = CGEventFlags(
            rawValue: UInt64(NX_DEVICE_ALPHASHIFT_STATELESS_MASK | NX_ALPHASHIFTMASK)
        )
        let lockStillOnRelease = CGEventFlags(rawValue: UInt64(NX_ALPHASHIFTMASK))

        XCTAssertEqual(statelessTracker.processFlagsChanged(keyCode: 57, flags: statelessPress), .down)
        XCTAssertTrue(statelessTracker.pressedModifiers.contains(57))
        XCTAssertEqual(statelessTracker.processFlagsChanged(keyCode: 57, flags: lockStillOnRelease), .up)
        XCTAssertFalse(statelessTracker.pressedModifiers.contains(57))

        // 2. Toggle-only keyboards (only NX_ALPHASHIFTMASK flips without stateless release).
        var toggleTracker = ModifierStateTracker()
        let alphaOn = CGEventFlags(rawValue: UInt64(NX_ALPHASHIFTMASK))
        XCTAssertEqual(toggleTracker.processFlagsChanged(keyCode: 57, flags: alphaOn), .down)
        XCTAssertFalse(toggleTracker.pressedModifiers.contains(57), "CapsLock toggle must not remain pinned")

        // Redundant event with identical AlphaShift state is suppressed.
        XCTAssertNil(toggleTracker.processFlagsChanged(keyCode: 57, flags: alphaOn))

        // Second tap turning CapsLock off emits .down and stays unpinned.
        XCTAssertEqual(toggleTracker.processFlagsChanged(keyCode: 57, flags: []), .down)
        XCTAssertFalse(toggleTracker.pressedModifiers.contains(57))

        // 3. Initial CapsLock already active on startup.
        var preLockedTracker = ModifierStateTracker(initialFlags: alphaOn)
        XCTAssertEqual(preLockedTracker.processFlagsChanged(keyCode: 57, flags: []), .down)
        XCTAssertFalse(preLockedTracker.pressedModifiers.contains(57))
    }

    func testInputServiceSafeInitializationWithoutEventTap() {
        let tracker = HIDDeviceTracker()
        XCTAssertFalse(tracker.isExternalKeyboardRecentlyActive(within: 5.0))
        _ = tracker.currentKeyboards()

        let capture = InputCaptureService(hidTracker: tracker)
        XCTAssertFalse(capture.isRunning)
        XCTAssertEqual(capture.currentStats().sessionKeystrokes, 0)
        XCTAssertEqual(capture.currentStats().currentWPM, 0)

        capture.setKeyRepeatSoundEnabled(true)
        capture.setKeyRepeatSoundEnabled(false)
        capture.resetSessionStats()

        let permissions = PermissionManager()
        // Smoke check protocol conformance without invoking interactive OS prompts.
        _ = permissions.hasInputMonitoringPermission()
        _ = permissions.hasAccessibilityPermission()
    }
}
