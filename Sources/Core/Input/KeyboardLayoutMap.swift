import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit.hidsystem

/// Stateful modifier key transition tracker for `CGEventType.flagsChanged` events.
///
/// Uses device-dependent `IOKit.hidsystem` modifier masks so simultaneous left/right modifiers
/// (e.g., holding Left Shift while releasing Right Shift) report accurate `.down`/`.up` transitions,
/// and handles CapsLock toggles without ever leaving keyCode `57` stuck in `pressedModifiers`.
public struct ModifierStateTracker: Sendable {
    public private(set) var pressedModifiers: Set<UInt16> = []
    private var lastAlphaShiftActive: Bool
    private var lastCapsLockStatelessActive: Bool = false

    public init(initialFlags: CGEventFlags = []) {
        let raw = initialFlags.rawValue
        self.lastAlphaShiftActive = (raw & UInt64(NX_ALPHASHIFTMASK)) != 0
        let statelessMask = UInt64(NX_DEVICE_ALPHASHIFT_STATELESS_MASK) | UInt64(NX_ALPHASHIFT_STATELESS_MASK)
        self.lastCapsLockStatelessActive = (raw & statelessMask) != 0
    }

    /// Evaluates a `flagsChanged` event for `keyCode` and returns the transition phase, or `nil`
    /// if the event represents no state change for that modifier key.
    public mutating func processFlagsChanged(keyCode: UInt16, flags: CGEventFlags) -> StrokePhase? {
        guard let spec = KeyboardLayoutMap.modifierMasks[keyCode] else {
            return nil
        }

        if spec.isCapsLock {
            let raw = flags.rawValue
            let statelessMask = UInt64(NX_DEVICE_ALPHASHIFT_STATELESS_MASK) | UInt64(NX_ALPHASHIFT_STATELESS_MASK)
            let statelessNow = (raw & statelessMask) != 0
            let alphaShiftNow = (raw & UInt64(NX_ALPHASHIFTMASK)) != 0

            if statelessNow != lastCapsLockStatelessActive {
                lastCapsLockStatelessActive = statelessNow
                lastAlphaShiftActive = alphaShiftNow
                if statelessNow {
                    pressedModifiers.insert(keyCode)
                    return .down
                } else {
                    pressedModifiers.remove(keyCode)
                    return .up
                }
            }

            // Ensure CapsLock never remains stuck in `pressedModifiers` if stateless bits stop arriving.
            if pressedModifiers.contains(keyCode) {
                pressedModifiers.remove(keyCode)
                lastAlphaShiftActive = alphaShiftNow
                return .up
            }

            if alphaShiftNow != lastAlphaShiftActive {
                lastAlphaShiftActive = alphaShiftNow
                // Classic lock toggle emits a single `.down` click without pinning `57` as held.
                return .down
            }

            return nil
        }

        let isDown = KeyboardLayoutMap.isModifierPressed(keyCode: keyCode, flags: flags)
        if isDown {
            guard !pressedModifiers.contains(keyCode) else { return nil }
            pressedModifiers.insert(keyCode)
            return .down
        } else {
            guard pressedModifiers.remove(keyCode) != nil else { return nil }
            return .up
        }
    }

    /// Resets tracked modifier state, optionally seeding CapsLock from current system flags.
    public mutating func reset(initialFlags: CGEventFlags = []) {
        pressedModifiers.removeAll()
        let raw = initialFlags.rawValue
        lastAlphaShiftActive = (raw & UInt64(NX_ALPHASHIFTMASK)) != 0
        let statelessMask = UInt64(NX_DEVICE_ALPHASHIFT_STATELESS_MASK) | UInt64(NX_ALPHASHIFT_STATELESS_MASK)
        lastCapsLockStatelessActive = (raw & statelessMask) != 0
    }
}

/// Maps macOS virtual `CGKeyCode` values (`0x00`..`0x7E`) to switch categories,
/// normalized spatial coordinates, and `IOKit.hidsystem` modifier flag masks.
public enum KeyboardLayoutMap: Sendable {
    /// Device-dependent and fallback device-independent flag masks for a modifier keyCode.
    public struct ModifierMaskSpec: Hashable, Sendable {
        public let keyCode: UInt16
        public let deviceMask: UInt64
        public let familyDeviceMask: UInt64
        public let genericMask: UInt64
        public let isCapsLock: Bool

        public init(
            keyCode: UInt16,
            deviceMask: UInt64,
            familyDeviceMask: UInt64,
            genericMask: UInt64,
            isCapsLock: Bool = false
        ) {
            self.keyCode = keyCode
            self.deviceMask = deviceMask
            self.familyDeviceMask = familyDeviceMask
            self.genericMask = genericMask
            self.isCapsLock = isCapsLock
        }
    }

    private struct KeyDescriptor: Sendable {
        let category: KeyCategory
        let coordinate: KeyboardCoordinate

        init(_ category: KeyCategory, _ x: Float, _ y: Float) {
            self.category = category
            self.coordinate = KeyboardCoordinate(
                x: min(1.0, max(-1.0, x)),
                y: min(1.0, max(-1.0, y))
            )
        }
    }

    /// Mapping from `flagsChanged` keyCodes (`54...63`) to `IOKit.hidsystem` flag masks.
    public static let modifierMasks: [UInt16: ModifierMaskSpec] = {
        let shiftFamily = UInt64(NX_DEVICELSHIFTKEYMASK) | UInt64(NX_DEVICERSHIFTKEYMASK)
        let cmdFamily = UInt64(NX_DEVICELCMDKEYMASK) | UInt64(NX_DEVICERCMDKEYMASK)
        let optFamily = UInt64(NX_DEVICELALTKEYMASK) | UInt64(NX_DEVICERALTKEYMASK)
        let ctrlFamily = UInt64(NX_DEVICELCTLKEYMASK) | UInt64(NX_DEVICERCTLKEYMASK)
        let capsStateless = UInt64(NX_DEVICE_ALPHASHIFT_STATELESS_MASK) | UInt64(NX_ALPHASHIFT_STATELESS_MASK)

        return [
            UInt16(kVK_RightCommand): ModifierMaskSpec(
                keyCode: UInt16(kVK_RightCommand),
                deviceMask: UInt64(NX_DEVICERCMDKEYMASK),
                familyDeviceMask: cmdFamily,
                genericMask: UInt64(NX_COMMANDMASK)
            ),
            UInt16(kVK_Command): ModifierMaskSpec(
                keyCode: UInt16(kVK_Command),
                deviceMask: UInt64(NX_DEVICELCMDKEYMASK),
                familyDeviceMask: cmdFamily,
                genericMask: UInt64(NX_COMMANDMASK)
            ),
            UInt16(kVK_Shift): ModifierMaskSpec(
                keyCode: UInt16(kVK_Shift),
                deviceMask: UInt64(NX_DEVICELSHIFTKEYMASK),
                familyDeviceMask: shiftFamily,
                genericMask: UInt64(NX_SHIFTMASK)
            ),
            UInt16(kVK_RightShift): ModifierMaskSpec(
                keyCode: UInt16(kVK_RightShift),
                deviceMask: UInt64(NX_DEVICERSHIFTKEYMASK),
                familyDeviceMask: shiftFamily,
                genericMask: UInt64(NX_SHIFTMASK)
            ),
            UInt16(kVK_Option): ModifierMaskSpec(
                keyCode: UInt16(kVK_Option),
                deviceMask: UInt64(NX_DEVICELALTKEYMASK),
                familyDeviceMask: optFamily,
                genericMask: UInt64(NX_ALTERNATEMASK)
            ),
            UInt16(kVK_RightOption): ModifierMaskSpec(
                keyCode: UInt16(kVK_RightOption),
                deviceMask: UInt64(NX_DEVICERALTKEYMASK),
                familyDeviceMask: optFamily,
                genericMask: UInt64(NX_ALTERNATEMASK)
            ),
            UInt16(kVK_Control): ModifierMaskSpec(
                keyCode: UInt16(kVK_Control),
                deviceMask: UInt64(NX_DEVICELCTLKEYMASK),
                familyDeviceMask: ctrlFamily,
                genericMask: UInt64(NX_CONTROLMASK)
            ),
            UInt16(kVK_RightControl): ModifierMaskSpec(
                keyCode: UInt16(kVK_RightControl),
                deviceMask: UInt64(NX_DEVICERCTLKEYMASK),
                familyDeviceMask: ctrlFamily,
                genericMask: UInt64(NX_CONTROLMASK)
            ),
            UInt16(kVK_CapsLock): ModifierMaskSpec(
                keyCode: UInt16(kVK_CapsLock),
                deviceMask: UInt64(NX_DEVICE_ALPHASHIFT_STATELESS_MASK),
                familyDeviceMask: capsStateless,
                genericMask: UInt64(NX_ALPHASHIFTMASK),
                isCapsLock: true
            ),
            UInt16(kVK_Function): ModifierMaskSpec(
                keyCode: UInt16(kVK_Function),
                deviceMask: UInt64(NX_SECONDARYFNMASK),
                familyDeviceMask: UInt64(NX_SECONDARYFNMASK),
                genericMask: UInt64(NX_SECONDARYFNMASK)
            )
        ]
    }()

    private static let keyTable: [UInt16: KeyDescriptor] = [
        // Row 5 (Function & Esc row, top: y = 0.90)
        UInt16(kVK_Escape): KeyDescriptor(.alpha, -0.93, 0.90),
        UInt16(kVK_F1): KeyDescriptor(.alpha, -0.80, 0.90),
        UInt16(kVK_F2): KeyDescriptor(.alpha, -0.67, 0.90),
        UInt16(kVK_F3): KeyDescriptor(.alpha, -0.53, 0.90),
        UInt16(kVK_F4): KeyDescriptor(.alpha, -0.39, 0.90),
        UInt16(kVK_F5): KeyDescriptor(.alpha, -0.25, 0.90),
        UInt16(kVK_F6): KeyDescriptor(.alpha, -0.11, 0.90),
        UInt16(kVK_F7): KeyDescriptor(.alpha, 0.03, 0.90),
        UInt16(kVK_F8): KeyDescriptor(.alpha, 0.17, 0.90),
        UInt16(kVK_F9): KeyDescriptor(.alpha, 0.31, 0.90),
        UInt16(kVK_F10): KeyDescriptor(.alpha, 0.45, 0.90),
        UInt16(kVK_F11): KeyDescriptor(.alpha, 0.59, 0.90),
        UInt16(kVK_F12): KeyDescriptor(.alpha, 0.73, 0.90),
        UInt16(kVK_F13): KeyDescriptor(.alpha, 0.76, 0.90),
        UInt16(kVK_F14): KeyDescriptor(.alpha, 0.78, 0.90),
        UInt16(kVK_F15): KeyDescriptor(.alpha, 0.80, 0.90),
        UInt16(kVK_F16): KeyDescriptor(.alpha, 0.82, 0.90),
        UInt16(kVK_F17): KeyDescriptor(.alpha, 0.84, 0.90),
        UInt16(kVK_F18): KeyDescriptor(.alpha, 0.88, 0.90),
        UInt16(kVK_F19): KeyDescriptor(.alpha, 0.92, 0.90),
        UInt16(kVK_F20): KeyDescriptor(.alpha, 0.96, 0.90),
        UInt16(kVK_Mute): KeyDescriptor(.alpha, 0.84, 0.90),
        UInt16(kVK_VolumeDown): KeyDescriptor(.alpha, 0.88, 0.90),
        UInt16(kVK_VolumeUp): KeyDescriptor(.alpha, 0.92, 0.90),

        // Row 4 (Number row: y = 0.60)
        UInt16(kVK_ANSI_Grave): KeyDescriptor(.alpha, -0.93, 0.60),
        UInt16(kVK_ANSI_1): KeyDescriptor(.alpha, -0.80, 0.60),
        UInt16(kVK_ANSI_2): KeyDescriptor(.alpha, -0.67, 0.60),
        UInt16(kVK_ANSI_3): KeyDescriptor(.alpha, -0.53, 0.60),
        UInt16(kVK_ANSI_4): KeyDescriptor(.alpha, -0.40, 0.60),
        UInt16(kVK_ANSI_5): KeyDescriptor(.alpha, -0.27, 0.60),
        UInt16(kVK_ANSI_6): KeyDescriptor(.alpha, -0.13, 0.60),
        UInt16(kVK_ANSI_7): KeyDescriptor(.alpha, 0.00, 0.60),
        UInt16(kVK_ANSI_8): KeyDescriptor(.alpha, 0.13, 0.60),
        UInt16(kVK_ANSI_9): KeyDescriptor(.alpha, 0.27, 0.60),
        UInt16(kVK_ANSI_0): KeyDescriptor(.alpha, 0.40, 0.60),
        UInt16(kVK_ANSI_Minus): KeyDescriptor(.alpha, 0.53, 0.60),
        UInt16(kVK_ANSI_Equal): KeyDescriptor(.alpha, 0.67, 0.60),
        UInt16(kVK_Delete): KeyDescriptor(.backspace, 0.87, 0.60),

        // Row 3 (Top alpha row: y = 0.25)
        UInt16(kVK_Tab): KeyDescriptor(.alpha, -0.90, 0.25),
        UInt16(kVK_ANSI_Q): KeyDescriptor(.alpha, -0.73, 0.25),
        UInt16(kVK_ANSI_W): KeyDescriptor(.alpha, -0.60, 0.25),
        UInt16(kVK_ANSI_E): KeyDescriptor(.alpha, -0.47, 0.25),
        UInt16(kVK_ANSI_R): KeyDescriptor(.alpha, -0.33, 0.25),
        UInt16(kVK_ANSI_T): KeyDescriptor(.alpha, -0.20, 0.25),
        UInt16(kVK_ANSI_Y): KeyDescriptor(.alpha, -0.07, 0.25),
        UInt16(kVK_ANSI_U): KeyDescriptor(.alpha, 0.07, 0.25),
        UInt16(kVK_ANSI_I): KeyDescriptor(.alpha, 0.20, 0.25),
        UInt16(kVK_ANSI_O): KeyDescriptor(.alpha, 0.33, 0.25),
        UInt16(kVK_ANSI_P): KeyDescriptor(.alpha, 0.47, 0.25),
        UInt16(kVK_ANSI_LeftBracket): KeyDescriptor(.alpha, 0.60, 0.25),
        UInt16(kVK_ANSI_RightBracket): KeyDescriptor(.alpha, 0.73, 0.25),
        UInt16(kVK_ANSI_Backslash): KeyDescriptor(.alpha, 0.90, 0.25),

        // Row 2 (Home row: y = -0.10)
        UInt16(kVK_CapsLock): KeyDescriptor(.capslock, -0.88, -0.10),
        UInt16(kVK_ANSI_A): KeyDescriptor(.alpha, -0.70, -0.10),
        UInt16(kVK_ANSI_S): KeyDescriptor(.alpha, -0.57, -0.10),
        UInt16(kVK_ANSI_D): KeyDescriptor(.alpha, -0.43, -0.10),
        UInt16(kVK_ANSI_F): KeyDescriptor(.alpha, -0.30, -0.10),
        UInt16(kVK_ANSI_G): KeyDescriptor(.alpha, -0.17, -0.10),
        UInt16(kVK_ANSI_H): KeyDescriptor(.alpha, -0.03, -0.10),
        UInt16(kVK_ANSI_J): KeyDescriptor(.alpha, 0.10, -0.10),
        UInt16(kVK_ANSI_K): KeyDescriptor(.alpha, 0.23, -0.10),
        UInt16(kVK_ANSI_L): KeyDescriptor(.alpha, 0.37, -0.10),
        UInt16(kVK_ANSI_Semicolon): KeyDescriptor(.alpha, 0.50, -0.10),
        UInt16(kVK_ANSI_Quote): KeyDescriptor(.alpha, 0.63, -0.10),
        UInt16(kVK_Return): KeyDescriptor(.enter, 0.85, -0.10),

        // Row 1 (Bottom alpha row: y = -0.45)
        UInt16(kVK_Shift): KeyDescriptor(.modifier, -0.85, -0.45),
        UInt16(kVK_ISO_Section): KeyDescriptor(.alpha, -0.85, -0.45),
        UInt16(kVK_ANSI_Z): KeyDescriptor(.alpha, -0.63, -0.45),
        UInt16(kVK_ANSI_X): KeyDescriptor(.alpha, -0.50, -0.45),
        UInt16(kVK_ANSI_C): KeyDescriptor(.alpha, -0.37, -0.45),
        UInt16(kVK_ANSI_V): KeyDescriptor(.alpha, -0.23, -0.45),
        UInt16(kVK_ANSI_B): KeyDescriptor(.alpha, -0.10, -0.45),
        UInt16(kVK_ANSI_N): KeyDescriptor(.alpha, 0.03, -0.45),
        UInt16(kVK_ANSI_M): KeyDescriptor(.alpha, 0.17, -0.45),
        UInt16(kVK_ANSI_Comma): KeyDescriptor(.alpha, 0.30, -0.45),
        UInt16(kVK_ANSI_Period): KeyDescriptor(.alpha, 0.43, -0.45),
        UInt16(kVK_ANSI_Slash): KeyDescriptor(.alpha, 0.57, -0.45),
        UInt16(kVK_RightShift): KeyDescriptor(.modifier, 0.82, -0.45),

        // Row 0 (Bottom modifier & Space row: y = -0.85)
        UInt16(kVK_Function): KeyDescriptor(.modifier, -0.93, -0.85),
        UInt16(kVK_Control): KeyDescriptor(.modifier, -0.80, -0.85),
        UInt16(kVK_Option): KeyDescriptor(.modifier, -0.65, -0.85),
        UInt16(kVK_Command): KeyDescriptor(.modifier, -0.48, -0.85),
        UInt16(kVK_JIS_Eisu): KeyDescriptor(.alpha, -0.35, -0.85),
        UInt16(kVK_Space): KeyDescriptor(.space, 0.00, -0.85),
        UInt16(kVK_JIS_Kana): KeyDescriptor(.alpha, 0.35, -0.85),
        UInt16(kVK_RightCommand): KeyDescriptor(.modifier, 0.48, -0.85),
        UInt16(kVK_RightOption): KeyDescriptor(.modifier, 0.65, -0.85),
        UInt16(kVK_RightControl): KeyDescriptor(.modifier, 0.80, -0.85),
        UInt16(kVK_ContextualMenu): KeyDescriptor(.alpha, 0.75, -0.85),

        // Arrow cluster (bottom-right)
        UInt16(kVK_LeftArrow): KeyDescriptor(.alpha, 0.83, -0.88),
        UInt16(kVK_DownArrow): KeyDescriptor(.alpha, 0.90, -0.92),
        UInt16(kVK_UpArrow): KeyDescriptor(.alpha, 0.90, -0.78),
        UInt16(kVK_RightArrow): KeyDescriptor(.alpha, 0.97, -0.88),

        // Extended navigation cluster
        UInt16(kVK_Help): KeyDescriptor(.alpha, 0.76, 0.60),
        UInt16(kVK_Home): KeyDescriptor(.alpha, 0.84, 0.60),
        UInt16(kVK_PageUp): KeyDescriptor(.alpha, 0.94, 0.60),
        UInt16(kVK_ForwardDelete): KeyDescriptor(.backspace, 0.76, 0.25),
        UInt16(kVK_End): KeyDescriptor(.alpha, 0.84, 0.25),
        UInt16(kVK_PageDown): KeyDescriptor(.alpha, 0.94, 0.25),

        // Numeric keypad cluster (right side)
        UInt16(kVK_ANSI_KeypadClear): KeyDescriptor(.alpha, 0.72, 0.60),
        UInt16(kVK_ANSI_KeypadEquals): KeyDescriptor(.alpha, 0.78, 0.60),
        UInt16(kVK_ANSI_KeypadDivide): KeyDescriptor(.alpha, 0.84, 0.60),
        UInt16(kVK_ANSI_KeypadMultiply): KeyDescriptor(.alpha, 0.90, 0.60),
        UInt16(kVK_ANSI_Keypad7): KeyDescriptor(.alpha, 0.72, 0.25),
        UInt16(kVK_ANSI_Keypad8): KeyDescriptor(.alpha, 0.80, 0.25),
        UInt16(kVK_ANSI_Keypad9): KeyDescriptor(.alpha, 0.88, 0.25),
        UInt16(kVK_ANSI_KeypadMinus): KeyDescriptor(.alpha, 0.96, 0.25),
        UInt16(kVK_ANSI_Keypad4): KeyDescriptor(.alpha, 0.72, -0.10),
        UInt16(kVK_ANSI_Keypad5): KeyDescriptor(.alpha, 0.80, -0.10),
        UInt16(kVK_ANSI_Keypad6): KeyDescriptor(.alpha, 0.88, -0.10),
        UInt16(kVK_ANSI_KeypadPlus): KeyDescriptor(.alpha, 0.96, -0.10),
        UInt16(kVK_ANSI_Keypad1): KeyDescriptor(.alpha, 0.72, -0.45),
        UInt16(kVK_ANSI_Keypad2): KeyDescriptor(.alpha, 0.80, -0.45),
        UInt16(kVK_ANSI_Keypad3): KeyDescriptor(.alpha, 0.88, -0.45),
        UInt16(kVK_ANSI_KeypadEnter): KeyDescriptor(.enter, 0.96, -0.65),
        UInt16(kVK_ANSI_Keypad0): KeyDescriptor(.alpha, 0.76, -0.85),
        UInt16(kVK_ANSI_KeypadDecimal): KeyDescriptor(.alpha, 0.88, -0.85),

        // JIS extras
        UInt16(kVK_JIS_Yen): KeyDescriptor(.alpha, 0.76, 0.60),
        UInt16(kVK_JIS_Underscore): KeyDescriptor(.alpha, 0.68, -0.45),
        UInt16(kVK_JIS_KeypadComma): KeyDescriptor(.alpha, 0.90, -0.85)
    ]

    /// Returns the switch category for a virtual `CGKeyCode`.
    public static func category(for keyCode: UInt16) -> KeyCategory {
        keyTable[keyCode]?.category ?? .alpha
    }

    /// Returns the normalized spatial coordinate `x ∈ [-1, 1]`, `y ∈ [-1, 1]` for a virtual `CGKeyCode`.
    public static func coordinate(for keyCode: UInt16) -> KeyboardCoordinate {
        keyTable[keyCode]?.coordinate ?? .center
    }

    /// Returns both switch category and normalized keyboard coordinate for a virtual `CGKeyCode`.
    public static func classify(keyCode: UInt16) -> (category: KeyCategory, coordinate: KeyboardCoordinate) {
        if let descriptor = keyTable[keyCode] {
            return (descriptor.category, descriptor.coordinate)
        }
        return (.alpha, .center)
    }

    /// Returns `true` if `keyCode` corresponds to a modifier or CapsLock reported via `flagsChanged`.
    public static func isModifierKeyCode(_ keyCode: UInt16) -> Bool {
        modifierMasks[keyCode] != nil
    }

    /// Returns the device-dependent `IOKit.hidsystem` flag mask for a `flagsChanged` modifier keyCode.
    public static func deviceFlagMask(forModifierKeyCode keyCode: UInt16) -> UInt64? {
        modifierMasks[keyCode]?.deviceMask
    }

    /// Evaluates whether the specified modifier keyCode is currently down given `flags`.
    ///
    /// Prefers device-dependent masks whenever any device bit for that modifier family is present
    /// so left/right keys are distinguished cleanly, falling back to device-independent masks when
    /// device-specific bits are omitted (e.g. synthetic events).
    public static func isModifierPressed(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        guard let spec = modifierMasks[keyCode] else {
            return false
        }
        let raw = flags.rawValue
        if spec.isCapsLock {
            return (raw & (spec.familyDeviceMask | spec.genericMask)) != 0
        }
        if (raw & spec.familyDeviceMask) != 0 {
            return (raw & spec.deviceMask) != 0
        }
        return (raw & spec.genericMask) != 0
    }
}
