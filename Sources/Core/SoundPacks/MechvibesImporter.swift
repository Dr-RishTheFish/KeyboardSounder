import Carbon.HIToolbox
import Foundation
import ZIPFoundation

// MARK: - Mechvibes Manifest Models

/// Definition layout mode in a Mechvibes `config.json` file.
public enum MechvibesKeyDefineType: String, Codable, Sendable {
    case single
    case multi
}

/// Value inside Mechvibes `defines`: `[offsetMs, durationMs]`, `"file.wav"`, or `null`.
public enum MechvibesDefineValue: Decodable, Hashable, Sendable {
    case sprite(offsetMs: Double, durationMs: Double)
    case file(String)
    case none

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .none
            return
        }
        if let stringValue = try? container.decode(String.self) {
            let trimmed = stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            self = trimmed.isEmpty || trimmed == "null" ? .none : .file(trimmed)
            return
        }
        if let numbers = try? container.decode([Double].self), numbers.count >= 2 {
            self = .sprite(offsetMs: numbers[0], durationMs: numbers[1])
            return
        }
        self = .none
    }
}

/// Subset of Mechvibes `config.json` fields required for importing sound packs.
public struct MechvibesConfig: Decodable, Sendable {
    public let id: String?
    public let name: String?
    public let keyDefineType: MechvibesKeyDefineType?
    public let sound: String?
    public let defines: [String: MechvibesDefineValue]
    public let definesUp: [String: MechvibesDefineValue]?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case keyDefineType = "key_define_type"
        case sound
        case defines
        case definesUp = "defines_up"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = (try? container.decode(String.self, forKey: .id))
            ?? (try? container.decode(Int64.self, forKey: .id)).map(String.init)
        self.name = try container.decodeIfPresent(String.self, forKey: .name)
        self.keyDefineType = try container.decodeIfPresent(MechvibesKeyDefineType.self, forKey: .keyDefineType)
        self.sound = try? container.decode(String.self, forKey: .sound)
        self.defines = try container.decodeIfPresent([String: MechvibesDefineValue].self, forKey: .defines) ?? [:]
        self.definesUp = try container.decodeIfPresent([String: MechvibesDefineValue].self, forKey: .definesUp)
    }
}

// MARK: - Scan Code & Key Category Mapping

/// Maps Mechvibes / libuiohook / Linux evdev / AT Set 1 scan codes to macOS `CGKeyCode` and `KeyCategory`.
public enum MechvibesKeyMapper: Sendable {
    private static let modifierKeyCodes: Set<UInt16> = [
        UInt16(kVK_RightCommand),
        UInt16(kVK_Command),
        UInt16(kVK_Shift),
        UInt16(kVK_Option),
        UInt16(kVK_Control),
        UInt16(kVK_RightShift),
        UInt16(kVK_RightOption),
        UInt16(kVK_RightControl),
        UInt16(kVK_Function)
    ]

    /// Maps Mechvibes / Linux evdev / Windows XT scan codes (or symbolic key names) to macOS `CGKeyCode`.
    public static func cgKeyCode(forMechvibesCode rawCode: String) -> UInt16? {
        let trimmed = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let numericCode = parseIntegerCode(trimmed) {
            return scanCodeToMacKeyCode[numericCode]
        }

        return symbolicNameToMacKeyCode[trimmed.lowercased()]
    }

    /// Classifies a macOS virtual `CGKeyCode` into its logical `KeyCategory`.
    public static func category(forCGKeyCode keyCode: UInt16) -> KeyCategory {
        switch keyCode {
        case UInt16(kVK_Space):
            return .space
        case UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter):
            return .enter
        case UInt16(kVK_Delete), UInt16(kVK_ForwardDelete):
            return .backspace
        case UInt16(kVK_CapsLock):
            return .capslock
        case let code where modifierKeyCodes.contains(code):
            return .modifier
        default:
            return .alpha
        }
    }

    static func webKeyCode(_ name: String) -> UInt16? {
        webKeyCodes[name]
    }

    private static let webKeyCodes: [String: UInt16] = [
        "AltLeft": UInt16(kVK_Option),
        "AltRight": UInt16(kVK_RightOption),
        "ArrowDown": UInt16(kVK_DownArrow),
        "ArrowLeft": UInt16(kVK_LeftArrow),
        "ArrowRight": UInt16(kVK_RightArrow),
        "ArrowUp": UInt16(kVK_UpArrow),
        "Backquote": UInt16(kVK_ANSI_Grave),
        "Backslash": UInt16(kVK_ANSI_Backslash),
        "Backspace": UInt16(kVK_Delete),
        "BracketLeft": UInt16(kVK_ANSI_LeftBracket),
        "BracketRight": UInt16(kVK_ANSI_RightBracket),
        "CapsLock": UInt16(kVK_CapsLock),
        "Clear": UInt16(kVK_ANSI_KeypadClear),
        "Comma": UInt16(kVK_ANSI_Comma),
        "ContextMenu": UInt16(kVK_ContextualMenu),
        "ControlLeft": UInt16(kVK_Control),
        "ControlRight": UInt16(kVK_RightControl),
        "Delete": UInt16(kVK_ForwardDelete),
        "Digit0": UInt16(kVK_ANSI_0),
        "Digit1": UInt16(kVK_ANSI_1),
        "Digit2": UInt16(kVK_ANSI_2),
        "Digit3": UInt16(kVK_ANSI_3),
        "Digit4": UInt16(kVK_ANSI_4),
        "Digit5": UInt16(kVK_ANSI_5),
        "Digit6": UInt16(kVK_ANSI_6),
        "Digit7": UInt16(kVK_ANSI_7),
        "Digit8": UInt16(kVK_ANSI_8),
        "Digit9": UInt16(kVK_ANSI_9),
        "End": UInt16(kVK_End),
        "Enter": UInt16(kVK_Return),
        "Equal": UInt16(kVK_ANSI_Equal),
        "Escape": UInt16(kVK_Escape),
        "F1": UInt16(kVK_F1),
        "F10": UInt16(kVK_F10),
        "F11": UInt16(kVK_F11),
        "F12": UInt16(kVK_F12),
        "F13": UInt16(kVK_F13),
        "F14": UInt16(kVK_F14),
        "F15": UInt16(kVK_F15),
        "F16": UInt16(kVK_F16),
        "F17": UInt16(kVK_F17),
        "F18": UInt16(kVK_F18),
        "F19": UInt16(kVK_F19),
        "F2": UInt16(kVK_F2),
        "F20": UInt16(kVK_F20),
        "F3": UInt16(kVK_F3),
        "F4": UInt16(kVK_F4),
        "F5": UInt16(kVK_F5),
        "F6": UInt16(kVK_F6),
        "F7": UInt16(kVK_F7),
        "F8": UInt16(kVK_F8),
        "F9": UInt16(kVK_F9),
        "Fn": UInt16(kVK_Function),
        "Home": UInt16(kVK_Home),
        "Insert": UInt16(kVK_Help),
        "IntlBackslash": UInt16(kVK_ISO_Section),
        "IntlRo": UInt16(kVK_JIS_Underscore),
        "IntlYen": UInt16(kVK_JIS_Yen),
        "KeyA": UInt16(kVK_ANSI_A),
        "KeyB": UInt16(kVK_ANSI_B),
        "KeyC": UInt16(kVK_ANSI_C),
        "KeyD": UInt16(kVK_ANSI_D),
        "KeyE": UInt16(kVK_ANSI_E),
        "KeyF": UInt16(kVK_ANSI_F),
        "KeyG": UInt16(kVK_ANSI_G),
        "KeyH": UInt16(kVK_ANSI_H),
        "KeyI": UInt16(kVK_ANSI_I),
        "KeyJ": UInt16(kVK_ANSI_J),
        "KeyK": UInt16(kVK_ANSI_K),
        "KeyL": UInt16(kVK_ANSI_L),
        "KeyM": UInt16(kVK_ANSI_M),
        "KeyN": UInt16(kVK_ANSI_N),
        "KeyO": UInt16(kVK_ANSI_O),
        "KeyP": UInt16(kVK_ANSI_P),
        "KeyQ": UInt16(kVK_ANSI_Q),
        "KeyR": UInt16(kVK_ANSI_R),
        "KeyS": UInt16(kVK_ANSI_S),
        "KeyT": UInt16(kVK_ANSI_T),
        "KeyU": UInt16(kVK_ANSI_U),
        "KeyV": UInt16(kVK_ANSI_V),
        "KeyW": UInt16(kVK_ANSI_W),
        "KeyX": UInt16(kVK_ANSI_X),
        "KeyY": UInt16(kVK_ANSI_Y),
        "KeyZ": UInt16(kVK_ANSI_Z),
        "Lang1": UInt16(kVK_JIS_Kana),
        "Lang2": UInt16(kVK_JIS_Eisu),
        "MetaLeft": UInt16(kVK_Command),
        "MetaRight": UInt16(kVK_RightCommand),
        "Minus": UInt16(kVK_ANSI_Minus),
        "NumLock": UInt16(kVK_ANSI_KeypadClear),
        "Numpad0": UInt16(kVK_ANSI_Keypad0),
        "Numpad1": UInt16(kVK_ANSI_Keypad1),
        "Numpad2": UInt16(kVK_ANSI_Keypad2),
        "Numpad3": UInt16(kVK_ANSI_Keypad3),
        "Numpad4": UInt16(kVK_ANSI_Keypad4),
        "Numpad5": UInt16(kVK_ANSI_Keypad5),
        "Numpad6": UInt16(kVK_ANSI_Keypad6),
        "Numpad7": UInt16(kVK_ANSI_Keypad7),
        "Numpad8": UInt16(kVK_ANSI_Keypad8),
        "Numpad9": UInt16(kVK_ANSI_Keypad9),
        "NumpadAdd": UInt16(kVK_ANSI_KeypadPlus),
        "NumpadComma": UInt16(kVK_JIS_KeypadComma),
        "NumpadDecimal": UInt16(kVK_ANSI_KeypadDecimal),
        "NumpadDivide": UInt16(kVK_ANSI_KeypadDivide),
        "NumpadEnter": UInt16(kVK_ANSI_KeypadEnter),
        "NumpadEqual": UInt16(kVK_ANSI_KeypadEquals),
        "NumpadMultiply": UInt16(kVK_ANSI_KeypadMultiply),
        "NumpadSubtract": UInt16(kVK_ANSI_KeypadMinus),
        "OSLeft": UInt16(kVK_Command),
        "OSRight": UInt16(kVK_RightCommand),
        "PageDown": UInt16(kVK_PageDown),
        "PageUp": UInt16(kVK_PageUp),
        "Pause": UInt16(kVK_F15),
        "Period": UInt16(kVK_ANSI_Period),
        "PrintScreen": UInt16(kVK_F13),
        "Quote": UInt16(kVK_ANSI_Quote),
        "ScrollLock": UInt16(kVK_F14),
        "Semicolon": UInt16(kVK_ANSI_Semicolon),
        "ShiftLeft": UInt16(kVK_Shift),
        "ShiftRight": UInt16(kVK_RightShift),
        "Slash": UInt16(kVK_ANSI_Slash),
        "Space": UInt16(kVK_Space),
        "Tab": UInt16(kVK_Tab),
    ]

    private static func parseIntegerCode(_ string: String) -> Int? {
        if string.hasPrefix("0x") || string.hasPrefix("0X") {
            return Int(string.dropFirst(2), radix: 16)
        }
        return Int(string, radix: 10)
    }

    private static let symbolicNameToMacKeyCode: [String: UInt16] = [
        "space": UInt16(kVK_Space),
        "vk_space": UInt16(kVK_Space),
        "enter": UInt16(kVK_Return),
        "return": UInt16(kVK_Return),
        "vk_return": UInt16(kVK_Return),
        "backspace": UInt16(kVK_Delete),
        "delete": UInt16(kVK_Delete),
        "vk_back": UInt16(kVK_Delete),
        "capslock": UInt16(kVK_CapsLock),
        "caps_lock": UInt16(kVK_CapsLock),
        "vk_capital": UInt16(kVK_CapsLock),
        "shift": UInt16(kVK_Shift),
        "lshift": UInt16(kVK_Shift),
        "rshift": UInt16(kVK_RightShift),
        "vk_shift": UInt16(kVK_Shift),
        "ctrl": UInt16(kVK_Control),
        "control": UInt16(kVK_Control),
        "vk_control": UInt16(kVK_Control),
        "alt": UInt16(kVK_Option),
        "option": UInt16(kVK_Option),
        "vk_menu": UInt16(kVK_Option),
        "cmd": UInt16(kVK_Command),
        "command": UInt16(kVK_Command),
        "esc": UInt16(kVK_Escape),
        "escape": UInt16(kVK_Escape),
        "vk_escape": UInt16(kVK_Escape),
        "tab": UInt16(kVK_Tab),
        "vk_tab": UInt16(kVK_Tab)
    ]

    /// AT Set 1 / Linux evdev / Mechvibes (libuiohook) scan code table -> macOS `CGKeyCode`.
    private static let scanCodeToMacKeyCode: [Int: UInt16] = [
        // Row 1 / Escape & Function Row
        1: UInt16(kVK_Escape),
        59: UInt16(kVK_F1),
        60: UInt16(kVK_F2),
        61: UInt16(kVK_F3),
        62: UInt16(kVK_F4),
        63: UInt16(kVK_F5),
        64: UInt16(kVK_F6),
        65: UInt16(kVK_F7),
        66: UInt16(kVK_F8),
        67: UInt16(kVK_F9),
        68: UInt16(kVK_F10),
        87: UInt16(kVK_F11),
        88: UInt16(kVK_F12),
        91: UInt16(kVK_F13),
        92: UInt16(kVK_F14),
        93: UInt16(kVK_F15),

        // Number Row
        41: UInt16(kVK_ANSI_Grave),
        2: UInt16(kVK_ANSI_1),
        3: UInt16(kVK_ANSI_2),
        4: UInt16(kVK_ANSI_3),
        5: UInt16(kVK_ANSI_4),
        6: UInt16(kVK_ANSI_5),
        7: UInt16(kVK_ANSI_6),
        8: UInt16(kVK_ANSI_7),
        9: UInt16(kVK_ANSI_8),
        10: UInt16(kVK_ANSI_9),
        11: UInt16(kVK_ANSI_0),
        12: UInt16(kVK_ANSI_Minus),
        13: UInt16(kVK_ANSI_Equal),
        14: UInt16(kVK_Delete),

        // Top Alpha Row
        15: UInt16(kVK_Tab),
        16: UInt16(kVK_ANSI_Q),
        17: UInt16(kVK_ANSI_W),
        18: UInt16(kVK_ANSI_E),
        19: UInt16(kVK_ANSI_R),
        20: UInt16(kVK_ANSI_T),
        21: UInt16(kVK_ANSI_Y),
        22: UInt16(kVK_ANSI_U),
        23: UInt16(kVK_ANSI_I),
        24: UInt16(kVK_ANSI_O),
        25: UInt16(kVK_ANSI_P),
        26: UInt16(kVK_ANSI_LeftBracket),
        27: UInt16(kVK_ANSI_RightBracket),
        43: UInt16(kVK_ANSI_Backslash),

        // Home Row
        58: UInt16(kVK_CapsLock),
        30: UInt16(kVK_ANSI_A),
        31: UInt16(kVK_ANSI_S),
        32: UInt16(kVK_ANSI_D),
        33: UInt16(kVK_ANSI_F),
        34: UInt16(kVK_ANSI_G),
        35: UInt16(kVK_ANSI_H),
        36: UInt16(kVK_ANSI_J),
        37: UInt16(kVK_ANSI_K),
        38: UInt16(kVK_ANSI_L),
        39: UInt16(kVK_ANSI_Semicolon),
        40: UInt16(kVK_ANSI_Quote),
        28: UInt16(kVK_Return),

        // Bottom Alpha Row
        42: UInt16(kVK_Shift),
        86: UInt16(kVK_ISO_Section),
        44: UInt16(kVK_ANSI_Z),
        45: UInt16(kVK_ANSI_X),
        46: UInt16(kVK_ANSI_C),
        47: UInt16(kVK_ANSI_V),
        48: UInt16(kVK_ANSI_B),
        49: UInt16(kVK_ANSI_N),
        50: UInt16(kVK_ANSI_M),
        51: UInt16(kVK_ANSI_Comma),
        52: UInt16(kVK_ANSI_Period),
        53: UInt16(kVK_ANSI_Slash),
        54: UInt16(kVK_RightShift),

        // Bottom Modifiers & Space
        29: UInt16(kVK_Control),
        56: UInt16(kVK_Option),
        57: UInt16(kVK_Space),

        // Keypad & Locks
        55: UInt16(kVK_ANSI_KeypadMultiply),
        69: UInt16(kVK_ANSI_KeypadClear),
        70: UInt16(kVK_F14),
        71: UInt16(kVK_ANSI_Keypad7),
        72: UInt16(kVK_ANSI_Keypad8),
        73: UInt16(kVK_ANSI_Keypad9),
        74: UInt16(kVK_ANSI_KeypadMinus),
        75: UInt16(kVK_ANSI_Keypad4),
        76: UInt16(kVK_ANSI_Keypad5),
        77: UInt16(kVK_ANSI_Keypad6),
        78: UInt16(kVK_ANSI_KeypadPlus),
        79: UInt16(kVK_ANSI_Keypad1),
        80: UInt16(kVK_ANSI_Keypad2),
        81: UInt16(kVK_ANSI_Keypad3),
        82: UInt16(kVK_ANSI_Keypad0),
        83: UInt16(kVK_ANSI_KeypadDecimal),

        // Linux evdev extended codes
        96: UInt16(kVK_ANSI_KeypadEnter),
        97: UInt16(kVK_RightControl),
        98: UInt16(kVK_ANSI_KeypadDivide),
        99: UInt16(kVK_F13),
        100: UInt16(kVK_RightOption),
        102: UInt16(kVK_Home),
        103: UInt16(kVK_UpArrow),
        104: UInt16(kVK_PageUp),
        105: UInt16(kVK_LeftArrow),
        106: UInt16(kVK_RightArrow),
        107: UInt16(kVK_End),
        108: UInt16(kVK_DownArrow),
        109: UInt16(kVK_PageDown),
        110: UInt16(kVK_Help),
        111: UInt16(kVK_ForwardDelete),
        125: UInt16(kVK_Command),
        126: UInt16(kVK_RightCommand),
        127: UInt16(kVK_ContextualMenu),

        // Mechvibes / libuiohook 0x0E00 extended codes
        3612: UInt16(kVK_ANSI_KeypadEnter),
        3613: UInt16(kVK_RightControl),
        3637: UInt16(kVK_ANSI_KeypadDivide),
        3639: UInt16(kVK_F13),
        3640: UInt16(kVK_RightOption),
        3653: UInt16(kVK_F15),
        3655: UInt16(kVK_Home),
        3657: UInt16(kVK_PageUp),
        3663: UInt16(kVK_End),
        3665: UInt16(kVK_PageDown),
        3666: UInt16(kVK_Help),
        3667: UInt16(kVK_ForwardDelete),
        3675: UInt16(kVK_Command),
        3676: UInt16(kVK_RightCommand),
        3677: UInt16(kVK_ContextualMenu),

        // Mechvibes / iohook 0xE000 extended codes
        57372: UInt16(kVK_ANSI_KeypadEnter),
        57373: UInt16(kVK_RightControl),
        57397: UInt16(kVK_ANSI_KeypadDivide),
        57399: UInt16(kVK_F13),
        57400: UInt16(kVK_RightOption),
        57415: UInt16(kVK_Home),
        57416: UInt16(kVK_UpArrow),
        57417: UInt16(kVK_PageUp),
        57419: UInt16(kVK_LeftArrow),
        57421: UInt16(kVK_RightArrow),
        57423: UInt16(kVK_End),
        57424: UInt16(kVK_DownArrow),
        57425: UInt16(kVK_PageDown),
        57426: UInt16(kVK_Help),
        57427: UInt16(kVK_ForwardDelete),
        57435: UInt16(kVK_Command),
        57436: UInt16(kVK_RightCommand),
        57437: UInt16(kVK_ContextualMenu),

        // Mechvibes v2 / uiohook-napi 0xEE00 navigation codes
        60999: UInt16(kVK_Home),
        61000: UInt16(kVK_UpArrow),
        61001: UInt16(kVK_PageUp),
        61003: UInt16(kVK_LeftArrow),
        61005: UInt16(kVK_RightArrow),
        61007: UInt16(kVK_End),
        61008: UInt16(kVK_DownArrow),
        61009: UInt16(kVK_PageDown),
        61010: UInt16(kVK_Help),
        61011: UInt16(kVK_ForwardDelete)
    ]
}

// MARK: - Mechvibes & Native Pack Importer

/// Imports Mechvibes (`config.json`) or native (`pack.json`) keyboard packs into custom storage.
public enum MechvibesImporter: Sendable {
    private static let accentPalette = [
        "#9B6BFF", "#38BDF8", "#F59E0B", "#10B981",
        "#F472B6", "#6366F1", "#FB7185", "#2DD4BF"
    ]

    /// Imports either a Mechvibes pack (`config.json`) or native `pack.json` folder into `customPacksDirectory`.
    public static func importPack(
        from sourceURL: URL,
        into customPacksDirectory: URL,
        reservedIDs: Set<String> = []
    ) throws -> SoundPackSummary {
        let (manifest, destination) = try install(from: sourceURL, into: customPacksDirectory) { source, stagingDir in
            let manifest: KeyboardPackManifest
            switch source {
            case .native(let directory, let manifestURL):
                manifest = try prepareNativePack(
                    manifestURL: manifestURL, sourceDirectory: directory, stagingDirectory: stagingDir,
                    customPacksDirectory: customPacksDirectory, reservedIDs: reservedIDs
                )
            case .mechvibes(let directory, let configURL):
                manifest = try prepareMechvibesPack(
                    configURL: configURL, sourceDirectory: directory, stagingDirectory: stagingDir,
                    customPacksDirectory: customPacksDirectory, reservedIDs: reservedIDs
                )
            }
            return (manifest, manifest.id)
        }
        return manifest.toSummary(isBuiltIn: false, directoryURL: destination)
    }

    private static let mouseCodes: [String: MouseButtonKind] = [
        "MouseLeft": .left, "MouseRight": .right, "MouseMiddle": .other,
        "Mouse4": .button4, "Mouse5": .button5,
        "MouseWheelUp": .wheelUp, "MouseWheelDown": .wheelDown
    ]

    public static func importMousePack(
        from url: URL, into directory: URL, reservedIDs: Set<String> = []
    ) throws -> MousePackSummary {
        let (manifest, destination) = try install(from: url, into: directory) { source, staging in
            guard case .mechvibes(let folder, let configURL) = source else {
                throw SoundPackError.invalidManifest("Choose a Mechvibes mouse pack containing config.json.")
            }
            let config = try JSONDecoder().decode(MechvibesV2Config.self, from: Data(contentsOf: configURL))
            guard config.soundpack_type?.lowercased() != "keyboard" else {
                throw SoundPackError.invalidManifest("Use Import Keyboard for this pack.")
            }
            let buttons = try extractV2Sounds(config, sourceDirectory: folder, stagingDirectory: staging) {
                mouseCodes[$0]?.rawValue
            }
            guard !buttons.isEmpty else {
                throw SoundPackError.invalidManifest("No playable mouse buttons or wheel sounds in config.json.")
            }
            let name = config.name ?? folder.lastPathComponent
            let id = uniquePackID(from: name, customPacksDirectory: directory, reservedIDs: reservedIDs)
            let manifest = MousePackManifest(id: id, name: name, subtitle: "Mechvibes • Custom", buttons: buttons)
            return (manifest, id)
        }
        return manifest.toSummary(isBuiltIn: false, directoryURL: destination)
    }

    private static func install<Manifest: Encodable>(
        from sourceURL: URL, into customPacksDirectory: URL,
        prepare: (PackSource, URL) throws -> (Manifest, String)
    ) throws -> (Manifest, URL) {
        if sourceURL.pathExtension.lowercased() == "zip", !sourceURL.hasDirectoryPath {
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let manifest = try extractArchivedPack(sourceURL, into: temporary)
            return try install(from: manifest, into: customPacksDirectory, prepare: prepare)
        }
        let resolvedSource = try resolvePackSource(at: sourceURL)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: customPacksDirectory, withIntermediateDirectories: true)

        let stagingDir = customPacksDirectory.appendingPathComponent(
            ".import-staging-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: stagingDir) }
        let (manifest, id) = try prepare(resolvedSource, stagingDir)
        let manifestOutURL = stagingDir.appendingPathComponent("pack.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: manifestOutURL, options: .atomic)

        let destinationDir = customPacksDirectory.appendingPathComponent(id, isDirectory: true)
        try fileManager.moveItem(at: stagingDir, to: destinationDir)
        return (manifest, destinationDir)
    }

    // MARK: - Source Detection

    private static func extractArchivedPack(_ url: URL, into root: URL) throws -> URL {
        let archive = try Archive(url: url, accessMode: .read)
        var manifests: [URL] = []
        var remainingBytes = 512 * 1024 * 1024
        for (index, entry) in archive.enumerated() {
            guard index < 8192 else { throw SoundPackError.importFailed("Too many files in ZIP.") }
            let components = entry.path.split(separator: "/")
            guard !components.contains("__MACOSX"), !components.contains(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }) else { continue }
            guard entry.type == .file else { continue }
            let destination = try SoundPackPathValidator.resolveSafeFileURL(relativePath: entry.path, inside: root)
            guard entry.uncompressedSize <= UInt64(remainingBytes) else {
                throw SoundPackError.importFailed("Expanded ZIP exceeds 512 MB.")
            }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: destination, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            let checksum = try archive.extract(entry) { data in
                guard data.count <= remainingBytes else { throw SoundPackError.importFailed("Expanded ZIP exceeds 512 MB.") }
                remainingBytes -= data.count
                try output.write(contentsOf: data)
            }
            guard checksum == entry.checksum else { throw SoundPackError.importFailed("Damaged ZIP entry: \(entry.path)") }
            if ["pack.json", "config.json"].contains(destination.lastPathComponent.lowercased()) {
                manifests.append(destination)
            }
        }
        guard manifests.count == 1, let manifest = manifests.first else {
            throw SoundPackError.invalidManifest("Choose a ZIP containing one keyboard pack, or select its config.json directly.")
        }
        return manifest
    }

    private enum PackSource {
        case native(directory: URL, manifestURL: URL)
        case mechvibes(directory: URL, configURL: URL)
    }

    private static func resolvePackSource(at url: URL) throws -> PackSource {
        let fileManager = FileManager.default
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw SoundPackError.importFailed("Selected path does not exist: \(url.lastPathComponent)")
        }

        if !isDir.boolValue {
            let fileName = url.lastPathComponent.lowercased()
            let parent = url.deletingLastPathComponent()
            if fileName == "pack.json" {
                return .native(directory: parent, manifestURL: url)
            }
            if fileName == "config.json" {
                return .mechvibes(directory: parent, configURL: url)
            }
            throw SoundPackError.invalidManifest("Expected a pack folder, pack.json, or config.json")
        }

        if let direct = directPackSource(in: url, fileManager: fileManager) {
            return direct
        }

        // Check if user selected a wrapper directory containing a single nested pack directory.
        let children = try fileManager.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
        let nestedSources = children.compactMap { child -> PackSource? in
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true, child.lastPathComponent != "__MACOSX" else {
                return nil
            }
            return directPackSource(in: child, fileManager: fileManager)
        }

        if nestedSources.count == 1, let single = nestedSources.first {
            return single
        }

        throw SoundPackError.invalidManifest("No pack.json or config.json found in '\(url.lastPathComponent)'")
    }

    private static func directPackSource(in directory: URL, fileManager: FileManager) -> PackSource? {
        let packJSON = directory.appendingPathComponent("pack.json")
        if fileManager.fileExists(atPath: packJSON.path) {
            return .native(directory: directory, manifestURL: packJSON)
        }
        let configJSON = directory.appendingPathComponent("config.json")
        if fileManager.fileExists(atPath: configJSON.path) {
            return .mechvibes(directory: directory, configURL: configJSON)
        }
        return nil
    }

    // MARK: - Native pack.json Import

    private static func prepareNativePack(
        manifestURL: URL,
        sourceDirectory: URL,
        stagingDirectory: URL,
        customPacksDirectory: URL,
        reservedIDs: Set<String>
    ) throws -> KeyboardPackManifest {
        let data = try Data(contentsOf: manifestURL)
        let manifest: KeyboardPackManifest
        do {
            manifest = try JSONDecoder().decode(KeyboardPackManifest.self, from: data)
        } catch {
            throw SoundPackError.invalidManifest(error.localizedDescription)
        }

        var fileMap: [String: String] = [:]
        var usedDestNames: Set<String> = ["pack.json"]

        let remappedCategories = try remapPhaseDictionary(
            manifest.categories,
            sourceDirectory: sourceDirectory,
            stagingDirectory: stagingDirectory,
            fileMap: &fileMap,
            usedDestNames: &usedDestNames
        )

        let remappedOverrides: [String: StrokeSoundFiles]?
        if let overrides = manifest.keyOverrides {
            remappedOverrides = try remapPhaseDictionary(
                overrides,
                sourceDirectory: sourceDirectory,
                stagingDirectory: stagingDirectory,
                fileMap: &fileMap,
                usedDestNames: &usedDestNames
            )
        } else {
            remappedOverrides = nil
        }

        guard !fileMap.isEmpty else {
            throw SoundPackError.importFailed("Native pack.json contains no audio files.")
        }

        let candidateID = manifest.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? sourceDirectory.lastPathComponent
            : manifest.id
        let finalID = uniquePackID(
            from: candidateID,
            customPacksDirectory: customPacksDirectory,
            reservedIDs: reservedIDs
        )
        let displayName = manifest.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? sourceDirectory.lastPathComponent
            : manifest.name

        return KeyboardPackManifest(
            id: finalID,
            name: displayName,
            subtitle: manifest.subtitle.isEmpty ? "Custom Pack" : manifest.subtitle,
            accentHex: manifest.accentHex.isEmpty ? deterministicAccentHex(for: finalID) : manifest.accentHex,
            kind: .keyboard,
            categories: remappedCategories,
            keyOverrides: remappedOverrides
        )
    }

    private static func remapPhaseDictionary(
        _ input: [String: StrokeSoundFiles],
        sourceDirectory: URL,
        stagingDirectory: URL,
        fileMap: inout [String: String],
        usedDestNames: inout Set<String>
    ) throws -> [String: StrokeSoundFiles] {
        var result: [String: StrokeSoundFiles] = [:]
        for key in input.keys.sorted() {
            guard let phaseFiles = input[key] else { continue }
            let mappedDown = try phaseFiles.down.map {
                try stageAudioFile(
                    relativePath: $0,
                    sourceDirectory: sourceDirectory,
                    stagingDirectory: stagingDirectory,
                    fileMap: &fileMap,
                    usedDestNames: &usedDestNames
                )
            }
            let mappedUp = try phaseFiles.up.map {
                try stageAudioFile(
                    relativePath: $0,
                    sourceDirectory: sourceDirectory,
                    stagingDirectory: stagingDirectory,
                    fileMap: &fileMap,
                    usedDestNames: &usedDestNames
                )
            }
            result[key] = StrokeSoundFiles(down: mappedDown, up: mappedUp)
        }
        return result
    }

    // MARK: - Mechvibes config.json Import

    private static func prepareMechvibesPack(
        configURL: URL,
        sourceDirectory: URL,
        stagingDirectory: URL,
        customPacksDirectory: URL,
        reservedIDs: Set<String>
    ) throws -> KeyboardPackManifest {
        let data = try Data(contentsOf: configURL)
        let header = try JSONDecoder().decode(MechvibesV2Config.self, from: data)
        if header.soundpack_type?.lowercased() == "mouse" {
            throw SoundPackError.invalidManifest("This is a mouse pack. Use Import Mouse.")
        }
        if header.definitions != nil || header.defs != nil {
            return try prepareV2Pack(header, sourceDirectory: sourceDirectory, stagingDirectory: stagingDirectory,
                                     customPacksDirectory: customPacksDirectory, reservedIDs: reservedIDs)
        }
        let config: MechvibesConfig
        do {
            config = try JSONDecoder().decode(MechvibesConfig.self, from: data)
        } catch {
            throw SoundPackError.invalidManifest("Failed to parse Mechvibes config.json: \(error.localizedDescription)")
        }

        let defineType = inferDefineType(for: config)
        var overrideBuckets: [UInt16: StrokeSoundFiles] = [:]
        var categoryDown: [KeyCategory: [String]] = [:]
        var categoryUp: [KeyCategory: [String]] = [:]
        var unmappedDown: [String] = []
        var unmappedUp: [String] = []

        switch defineType {
        case .single:
            let namedSound = config.sound?.trimmingCharacters(in: .whitespacesAndNewlines)
            let spriteRelPath: String?
            if let namedSound, !namedSound.isEmpty {
                spriteRelPath = namedSound
            } else {
                let files = try FileManager.default.contentsOfDirectory(atPath: sourceDirectory.path)
                spriteRelPath = files.sorted().first {
                    ["ogg", "wav", "mp3", "flac"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased())
                }
            }
            guard let spriteRelPath else {
                throw SoundPackError.invalidManifest("Mechvibes 'single' pack is missing 'sound' audio file.")
            }
            let spriteBuffer = try decodePossiblyOGGSprite(
                relativePath: spriteRelPath,
                sourceDirectory: sourceDirectory,
                stagingDirectory: stagingDirectory
            )

            var sliceFileCache: [SliceCacheKey: String] = [:]
            var nextSliceIndex = 0

            try processSpriteDefines(
                config.defines,
                phase: .down,
                spriteBuffer: spriteBuffer,
                stagingDirectory: stagingDirectory,
                sliceFileCache: &sliceFileCache,
                nextSliceIndex: &nextSliceIndex,
                overrideBuckets: &overrideBuckets,
                categoryBuckets: &categoryDown,
                unmappedSamples: &unmappedDown
            )

            if let definesUp = config.definesUp {
                try processSpriteDefines(
                    definesUp,
                    phase: .up,
                    spriteBuffer: spriteBuffer,
                    stagingDirectory: stagingDirectory,
                    sliceFileCache: &sliceFileCache,
                    nextSliceIndex: &nextSliceIndex,
                    overrideBuckets: &overrideBuckets,
                    categoryBuckets: &categoryUp,
                    unmappedSamples: &unmappedUp
                )
            }

        case .multi:
            var fileMap: [String: String] = [:]
            var usedDestNames: Set<String> = ["pack.json"]

            try processMultiDefines(
                config.defines,
                phase: .down,
                sourceDirectory: sourceDirectory,
                stagingDirectory: stagingDirectory,
                fileMap: &fileMap,
                usedDestNames: &usedDestNames,
                overrideBuckets: &overrideBuckets,
                categoryBuckets: &categoryDown,
                unmappedSamples: &unmappedDown
            )

            if let definesUp = config.definesUp {
                try processMultiDefines(
                    definesUp,
                    phase: .up,
                    sourceDirectory: sourceDirectory,
                    stagingDirectory: stagingDirectory,
                    fileMap: &fileMap,
                    usedDestNames: &usedDestNames,
                    overrideBuckets: &overrideBuckets,
                    categoryBuckets: &categoryUp,
                    unmappedSamples: &unmappedUp
                )
            }
        }

        // Ensure `alpha` fallback bucket is populated if any sounds exist.
        if (categoryDown[.alpha] ?? []).isEmpty {
            let allDown = collectAllUniqueFiles(from: categoryDown, extras: unmappedDown)
            categoryDown[.alpha] = allDown
        }
        if (categoryUp[.alpha] ?? []).isEmpty {
            let allUp = collectAllUniqueFiles(from: categoryUp, extras: unmappedUp)
            if !allUp.isEmpty {
                categoryUp[.alpha] = allUp
            }
        }

        let alphaDown = categoryDown[.alpha] ?? []
        let alphaUp = categoryUp[.alpha] ?? []

        guard !alphaDown.isEmpty else {
            throw SoundPackError.importFailed("No valid sound entries could be imported from Mechvibes config.json.")
        }

        var categoriesJSON: [String: StrokeSoundFiles] = [:]
        for category in KeyCategory.allCases {
            let down = (categoryDown[category] ?? []).isEmpty ? alphaDown : (categoryDown[category] ?? [])
            let up = (categoryUp[category] ?? []).isEmpty ? alphaUp : (categoryUp[category] ?? [])
            categoriesJSON[category.rawValue] = StrokeSoundFiles(down: down, up: up)
        }

        var keyOverridesJSON: [String: StrokeSoundFiles] = [:]
        for keyCode in overrideBuckets.keys.sorted() {
            if let files = overrideBuckets[keyCode], !files.isEmpty {
                keyOverridesJSON[String(keyCode)] = files
            }
        }

        let candidateID = [config.id, config.name, sourceDirectory.lastPathComponent]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "mechvibes_pack"
        let finalID = uniquePackID(
            from: candidateID,
            customPacksDirectory: customPacksDirectory,
            reservedIDs: reservedIDs
        )
        let displayName = [config.name, config.id, sourceDirectory.lastPathComponent]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? finalID

        return KeyboardPackManifest(
            id: finalID,
            name: displayName,
            subtitle: "Mechvibes • Custom",
            accentHex: deterministicAccentHex(for: finalID),
            kind: .keyboard,
            categories: categoriesJSON,
            keyOverrides: keyOverridesJSON
        )
    }

    private struct MechvibesV2Config: Decodable {
        struct Definition: Decodable {
            let audio_file: String?
            let timing: [[Double]]?
        }
        let name: String?
        let audio_file: String?
        let definition_method: String?
        let soundpack_type: String?
        let definitions: [String: Definition]?
        let defs: [String: Definition]?
    }

    private static func prepareV2Pack(
        _ config: MechvibesV2Config, sourceDirectory: URL, stagingDirectory: URL,
        customPacksDirectory: URL, reservedIDs: Set<String>
    ) throws -> KeyboardPackManifest {
        let overrides = try extractV2Sounds(config, sourceDirectory: sourceDirectory, stagingDirectory: stagingDirectory) {
            MechvibesKeyMapper.webKeyCode($0).map(String.init)
        }
        guard !overrides.isEmpty else { throw SoundPackError.importFailed("No playable keyboard definitions in config.json.") }
        let name = config.name ?? sourceDirectory.lastPathComponent
        let id = uniquePackID(from: name, customPacksDirectory: customPacksDirectory, reservedIDs: reservedIDs)
        return KeyboardPackManifest(id: id, name: name, subtitle: "Mechvibes • Custom",
                                    accentHex: deterministicAccentHex(for: id), categories: [:], keyOverrides: overrides)
    }

    private static func extractV2Sounds(
        _ config: MechvibesV2Config, sourceDirectory: URL, stagingDirectory: URL,
        mapCode: (String) -> String?
    ) throws -> [String: StrokeSoundFiles] {
        let definitions = config.definitions ?? config.defs ?? [:]
        let multi = config.definition_method == "multi"
        var byFile: [String: [String]] = [:]
        for (key, definition) in definitions {
            guard mapCode(key) != nil else { continue }
            let specific = definition.audio_file ?? ""
            let path = multi && !specific.isEmpty ? specific : config.audio_file
            if let path, !path.isEmpty { byFile[path, default: []].append(key) }
        }
        var overrides: [String: StrokeSoundFiles] = [:]
        var index = 0
        for path in byFile.keys.sorted() {
            let audio = try decodePossiblyOGGSprite(relativePath: path, sourceDirectory: sourceDirectory,
                                                    stagingDirectory: stagingDirectory)
            var cache: [Range<Int>: String] = [:]
            for key in byFile[path, default: []].sorted() {
                guard let code = mapCode(key) else { continue }
                var segments = definitions[key]?.timing ?? []
                let duration = Double(audio.frameCount) * 1000 / audio.sampleRate
                if multi && segments.isEmpty { segments = [[0, duration]] }
                guard (1...2).contains(segments.count) else { continue }
                var sounds = StrokeSoundFiles()
                for (phase, pair) in segments.enumerated() {
                    guard pair.count == 2, pair[0] >= 0, pair[1] > pair[0] else { continue }
                    let start = Int((min(duration, pair[0]) * audio.sampleRate / 1000).rounded())
                    let end = Int((min(duration, pair[1]) * audio.sampleRate / 1000).rounded())
                    guard start < end else { continue }
                    let range = start..<end
                    let file: String
                    if let cached = cache[range] {
                        file = cached
                    } else {
                        file = "slice_\(index).wav"
                        index += 1
                        let clip = AudioSampleBuffer(samples: Array(audio.samples[range]), sampleRate: audio.sampleRate)
                        try AudioDecoder.writePCM16WAV(buffer: clip, to: stagingDirectory.appendingPathComponent(file))
                        cache[range] = file
                    }
                    if phase == 0 { sounds.down = [file] } else { sounds.up = [file] }
                }
                if !sounds.isEmpty { overrides[code] = sounds }
            }
        }
        return overrides
    }

    private struct SliceCacheKey: Hashable {
        let offsetMs: Double
        let durationMs: Double
    }

    private static func inferDefineType(for config: MechvibesConfig) -> MechvibesKeyDefineType {
        if let explicit = config.keyDefineType {
            return explicit
        }
        if config.defines.values.contains(where: { if case .file = $0 { return true }; return false }) {
            return .multi
        }
        return .single
    }

    private static func decodePossiblyOGGSprite(
        relativePath: String,
        sourceDirectory: URL,
        stagingDirectory: URL
    ) throws -> AudioSampleBuffer {
        let spriteURL = try SoundPackPathValidator.resolveSafeFileURL(
            relativePath: relativePath,
            inside: sourceDirectory
        )
        guard FileManager.default.fileExists(atPath: spriteURL.path) else {
            throw SoundPackError.importFailed("Sprite audio file not found: \(relativePath)")
        }
        if spriteURL.pathExtension.lowercased() == "ogg" {
            let tempWAV = stagingDirectory.appendingPathComponent("_sprite_decode_\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: tempWAV) }
            try transcodeOGGToWAV(sourceURL: spriteURL, destinationURL: tempWAV)
            return try AudioDecoder.decode(url: tempWAV)
        }
        return try AudioDecoder.decode(url: spriteURL)
    }

    private static func processSpriteDefines(
        _ defines: [String: MechvibesDefineValue],
        phase: StrokePhase,
        spriteBuffer: AudioSampleBuffer,
        stagingDirectory: URL,
        sliceFileCache: inout [SliceCacheKey: String],
        nextSliceIndex: inout Int,
        overrideBuckets: inout [UInt16: StrokeSoundFiles],
        categoryBuckets: inout [KeyCategory: [String]],
        unmappedSamples: inout [String]
    ) throws {
        for rawKey in defines.keys.sorted() {
            guard case .sprite(let offsetMs, let durationMs) = defines[rawKey],
                  offsetMs >= 0, durationMs > 0 else {
                continue
            }

            let cacheKey = SliceCacheKey(offsetMs: offsetMs, durationMs: durationMs)
            let fileName: String
            if let existing = sliceFileCache[cacheKey] {
                fileName = existing
            } else {
                let sliced = AudioDecoder.slice(buffer: spriteBuffer, offsetMs: offsetMs, durationMs: durationMs)
                guard !sliced.isEmpty else { continue }
                let candidateName = "slice_\(nextSliceIndex).wav"
                nextSliceIndex += 1
                try AudioDecoder.writePCM16WAV(
                    buffer: sliced,
                    to: stagingDirectory.appendingPathComponent(candidateName)
                )
                sliceFileCache[cacheKey] = candidateName
                fileName = candidateName
            }

            recordMappedSample(
                fileName: fileName,
                rawKey: rawKey,
                phase: phase,
                overrideBuckets: &overrideBuckets,
                categoryBuckets: &categoryBuckets,
                unmappedSamples: &unmappedSamples
            )
        }
    }

    private static func processMultiDefines(
        _ defines: [String: MechvibesDefineValue],
        phase: StrokePhase,
        sourceDirectory: URL,
        stagingDirectory: URL,
        fileMap: inout [String: String],
        usedDestNames: inout Set<String>,
        overrideBuckets: inout [UInt16: StrokeSoundFiles],
        categoryBuckets: inout [KeyCategory: [String]],
        unmappedSamples: inout [String]
    ) throws {
        for rawKey in defines.keys.sorted() {
            guard case .file(let relPath) = defines[rawKey] else {
                continue
            }
            let stagedName = try stageAudioFile(
                relativePath: relPath,
                sourceDirectory: sourceDirectory,
                stagingDirectory: stagingDirectory,
                fileMap: &fileMap,
                usedDestNames: &usedDestNames
            )
            recordMappedSample(
                fileName: stagedName,
                rawKey: rawKey,
                phase: phase,
                overrideBuckets: &overrideBuckets,
                categoryBuckets: &categoryBuckets,
                unmappedSamples: &unmappedSamples
            )
        }
    }

    private static func recordMappedSample(
        fileName: String,
        rawKey: String,
        phase: StrokePhase,
        overrideBuckets: inout [UInt16: StrokeSoundFiles],
        categoryBuckets: inout [KeyCategory: [String]],
        unmappedSamples: inout [String]
    ) {
        guard let cgKeyCode = MechvibesKeyMapper.cgKeyCode(forMechvibesCode: rawKey) else {
            appendUnique(fileName, to: &unmappedSamples)
            return
        }

        var overrideEntry = overrideBuckets[cgKeyCode] ?? StrokeSoundFiles()
        switch phase {
        case .down:
            appendUnique(fileName, to: &overrideEntry.down)
        case .up:
            appendUnique(fileName, to: &overrideEntry.up)
        }
        overrideBuckets[cgKeyCode] = overrideEntry

        let category = MechvibesKeyMapper.category(forCGKeyCode: cgKeyCode)
        var bucket = categoryBuckets[category] ?? []
        appendUnique(fileName, to: &bucket)
        categoryBuckets[category] = bucket
    }

    // MARK: - Audio Staging & OGG Transcoding

    private static func stageAudioFile(
        relativePath: String,
        sourceDirectory: URL,
        stagingDirectory: URL,
        fileMap: inout [String: String],
        usedDestNames: inout Set<String>
    ) throws -> String {
        let sourceFileURL = try SoundPackPathValidator.resolveSafeFileURL(
            relativePath: relativePath,
            inside: sourceDirectory
        )
        let canonicalKey = sourceFileURL.path
        if let cached = fileMap[canonicalKey] {
            return cached
        }

        guard FileManager.default.fileExists(atPath: sourceFileURL.path) else {
            throw SoundPackError.importFailed("Missing referenced audio file '\(relativePath)'")
        }

        let ext = sourceFileURL.pathExtension.lowercased()
        let baseName = sanitizeFileStem(sourceFileURL.deletingPathExtension().lastPathComponent)

        let stagedFileName: String
        if ext == "ogg" {
            stagedFileName = allocateUniqueFilename(stem: baseName, ext: "wav", used: &usedDestNames)
            let destURL = stagingDirectory.appendingPathComponent(stagedFileName)
            try transcodeOGGToWAV(sourceURL: sourceFileURL, destinationURL: destURL)
        } else if AudioDecoder.supportedExtensions.contains(ext) {
            // Verify the audio decodes cleanly via AVAudioFile before importing.
            _ = try AudioDecoder.decode(url: sourceFileURL)
            stagedFileName = allocateUniqueFilename(stem: baseName, ext: ext, used: &usedDestNames)
            let destURL = stagingDirectory.appendingPathComponent(stagedFileName)
            try FileManager.default.copyItem(at: sourceFileURL, to: destURL)
        } else {
            throw SoundPackError.unsupportedAudioFormat(ext.isEmpty ? relativePath : ext)
        }

        fileMap[canonicalKey] = stagedFileName
        return stagedFileName
    }

    /// Transcodes an `.ogg` audio file into 48 kHz mono 16-bit PCM `.wav` using `ffmpeg`.
    public static func transcodeOGGToWAV(sourceURL: URL, destinationURL: URL) throws {
        guard let ffmpegURL = findFFmpegURL() else {
            throw SoundPackError.ffmpegUnavailable
        }

        let process = Process()
        process.executableURL = ffmpegURL
        process.arguments = [
            "-y",
            "-loglevel", "error",
            "-nostdin", "-f", "ogg",
            "-i", sourceURL.path,
            "-ar", "48000",
            "-ac", "1",
            "-c:a", "pcm_s16le",
            destinationURL.path
        ]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = Pipe()

        do {
            try process.run()
        } catch {
            throw SoundPackError.transcodingFailed("Unable to launch ffmpeg: \(error.localizedDescription)")
        }

        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown ffmpeg error"
            throw SoundPackError.transcodingFailed(errText)
        }
    }

    private static func findFFmpegURL() -> URL? {
        let fileManager = FileManager.default
        let fixedCandidates = [
            "/opt/homebrew/bin/ffmpeg",
            "/usr/local/bin/ffmpeg",
            "/usr/bin/ffmpeg"
        ]
        for path in fixedCandidates where fileManager.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for component in pathEnv.split(separator: ":") {
                let candidate = URL(fileURLWithPath: String(component))
                    .appendingPathComponent("ffmpeg").path
                if fileManager.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }
        return nil
    }

    // MARK: - Helpers

    private static func uniquePackID(
        from raw: String,
        customPacksDirectory: URL,
        reservedIDs: Set<String>
    ) -> String {
        let base = sanitizeIdentifier(raw)
        var taken = reservedIDs
        if let existing = try? FileManager.default.contentsOfDirectory(
            at: customPacksDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            for url in existing {
                taken.insert(url.lastPathComponent)
            }
        }

        if !taken.contains(base) {
            return base
        }
        var suffix = 2
        while taken.contains("\(base)-\(suffix)") {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }

    private static func sanitizeIdentifier(_ raw: String) -> String {
        let lower = raw.lowercased()
        var result = ""
        var lastWasSeparator = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                result.unicodeScalars.append(scalar)
                lastWasSeparator = false
            } else if (scalar == "-" || scalar == "_") && !lastWasSeparator && !result.isEmpty {
                result.unicodeScalars.append(scalar)
                lastWasSeparator = true
            } else if !lastWasSeparator && !result.isEmpty {
                result.append("_")
                lastWasSeparator = true
            }
        }
        while result.last == "_" || result.last == "-" {
            result.removeLast()
        }
        return result.isEmpty ? "custom_pack" : result
    }

    private static func sanitizeFileStem(_ stem: String) -> String {
        let cleaned = sanitizeIdentifier(stem)
        return cleaned.isEmpty ? "sound" : cleaned
    }

    private static func allocateUniqueFilename(
        stem: String,
        ext: String,
        used: inout Set<String>
    ) -> String {
        let baseCandidate = "\(stem).\(ext)"
        if !used.contains(baseCandidate) {
            used.insert(baseCandidate)
            return baseCandidate
        }
        var index = 2
        while used.contains("\(stem)_\(index).\(ext)") {
            index += 1
        }
        let unique = "\(stem)_\(index).\(ext)"
        used.insert(unique)
        return unique
    }

    private static func appendUnique(_ value: String, to array: inout [String]) {
        if !array.contains(value) {
            array.append(value)
        }
    }

    private static func collectAllUniqueFiles(
        from categoryBuckets: [KeyCategory: [String]],
        extras: [String]
    ) -> [String] {
        var collected: [String] = []
        for category in KeyCategory.allCases {
            for file in categoryBuckets[category] ?? [] {
                appendUnique(file, to: &collected)
            }
        }
        for file in extras {
            appendUnique(file, to: &collected)
        }
        return collected
    }

    private static func deterministicAccentHex(for id: String) -> String {
        var hash: UInt64 = 5381
        for byte in id.utf8 {
            hash = ((hash &<< 5) &+ hash) &+ UInt64(byte)
        }
        return accentPalette[Int(hash % UInt64(accentPalette.count))]
    }
}
