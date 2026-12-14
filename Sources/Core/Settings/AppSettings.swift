import Foundation
import Observation

/// Persistent, observable application preferences backed by `UserDefaults`.
@MainActor
@Observable
public final class AppSettings {
    private enum Keys {
        static let isEnabled = "ks.isEnabled"
        static let selectedKeyboardPackID = "ks.selectedKeyboardPackID"
        static let selectedMousePackID = "ks.selectedMousePackID"
        static let masterVolume = "ks.masterVolume"
        static let keyUpVolumeRatio = "ks.keyUpVolumeRatio"
        static let pitchJitter = "ks.pitchJitter"
        static let toneX = "ks.toneX"
        static let toneY = "ks.toneY"
        static let spatialAudioEnabled = "ks.spatialAudioEnabled"
        static let spatialWidth = "ks.spatialWidth"
        static let mouseSoundsEnabled = "ks.mouseSoundsEnabled"
        static let keyRepeatSoundEnabled = "ks.keyRepeatSoundEnabled"
        static let requireHeadphones = "ks.requireHeadphones"
        static let muteWhenMicActive = "ks.muteWhenMicActive"
        static let muteOnExternalKeyboard = "ks.muteOnExternalKeyboard"
        static let pauseOnSleep = "ks.pauseOnSleep"
        static let excludedBundleIdentifiers = "ks.excludedBundleIdentifiers"
        static let selectedOutputDeviceUID = "ks.selectedOutputDeviceUID"
        static let hotkeyBinding = "ks.hotkeyBinding"
        static let menuBarIconStyle = "ks.menuBarIconStyle"
    }

    private enum Defaults {
        static let isEnabled = true
        static let selectedKeyboardPackID = "crystal_purple"
        static let selectedMousePackID = "omron_d2f"
        static let masterVolume = 0.75
        static let keyUpVolumeRatio = 0.75
        static let pitchJitter = 0.035
        static let toneX = 0.0
        static let toneY = 0.0
        static let spatialAudioEnabled = true
        static let spatialWidth = 0.75
        static let mouseSoundsEnabled = false
        static let keyRepeatSoundEnabled = false
        static let requireHeadphones = false
        static let muteWhenMicActive = true
        static let muteOnExternalKeyboard = false
        static let pauseOnSleep = true
        static let excludedBundleIdentifiers: Set<String> = []
        static let selectedOutputDeviceUID: String? = nil
        static let hotkeyBinding = HotkeyBinding.default
        static let menuBarIconStyle = MenuBarIconStyle.pulseOnType
    }

    private let defaults: UserDefaults

    public var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.isEnabled) }
    }

    public var selectedKeyboardPackID: String {
        didSet { defaults.set(selectedKeyboardPackID, forKey: Keys.selectedKeyboardPackID) }
    }

    public var selectedMousePackID: String {
        didSet { defaults.set(selectedMousePackID, forKey: Keys.selectedMousePackID) }
    }

    public var masterVolume: Double {
        didSet {
            let clamped = Self.clamp(masterVolume, to: 0.0...1.0, fallback: Defaults.masterVolume)
            if masterVolume != clamped {
                masterVolume = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.masterVolume)
        }
    }

    public var keyUpVolumeRatio: Double {
        didSet {
            let clamped = Self.clamp(keyUpVolumeRatio, to: 0.0...1.0, fallback: Defaults.keyUpVolumeRatio)
            if keyUpVolumeRatio != clamped {
                keyUpVolumeRatio = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.keyUpVolumeRatio)
        }
    }

    public var pitchJitter: Double {
        didSet {
            let clamped = Self.clamp(pitchJitter, to: 0.0...1.0, fallback: Defaults.pitchJitter)
            if pitchJitter != clamped {
                pitchJitter = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.pitchJitter)
        }
    }

    public var toneX: Double {
        didSet {
            let clamped = Self.clamp(toneX, to: -1.0...1.0, fallback: Defaults.toneX)
            if toneX != clamped {
                toneX = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.toneX)
        }
    }

    public var toneY: Double {
        didSet {
            let clamped = Self.clamp(toneY, to: -1.0...1.0, fallback: Defaults.toneY)
            if toneY != clamped {
                toneY = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.toneY)
        }
    }

    public var spatialAudioEnabled: Bool {
        didSet { defaults.set(spatialAudioEnabled, forKey: Keys.spatialAudioEnabled) }
    }

    public var spatialWidth: Double {
        didSet {
            let clamped = Self.clamp(spatialWidth, to: 0.0...1.0, fallback: Defaults.spatialWidth)
            if spatialWidth != clamped {
                spatialWidth = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.spatialWidth)
        }
    }

    public var mouseSoundsEnabled: Bool {
        didSet { defaults.set(mouseSoundsEnabled, forKey: Keys.mouseSoundsEnabled) }
    }

    public var keyRepeatSoundEnabled: Bool {
        didSet { defaults.set(keyRepeatSoundEnabled, forKey: Keys.keyRepeatSoundEnabled) }
    }

    public var requireHeadphones: Bool {
        didSet { defaults.set(requireHeadphones, forKey: Keys.requireHeadphones) }
    }

    public var muteWhenMicActive: Bool {
        didSet { defaults.set(muteWhenMicActive, forKey: Keys.muteWhenMicActive) }
    }

    public var muteOnExternalKeyboard: Bool {
        didSet { defaults.set(muteOnExternalKeyboard, forKey: Keys.muteOnExternalKeyboard) }
    }

    public var pauseOnSleep: Bool {
        didSet { defaults.set(pauseOnSleep, forKey: Keys.pauseOnSleep) }
    }

    public var excludedBundleIdentifiers: Set<String> {
        didSet {
            defaults.set(Array(excludedBundleIdentifiers).sorted(), forKey: Keys.excludedBundleIdentifiers)
        }
    }

    public var selectedOutputDeviceUID: String? {
        didSet {
            if let uid = selectedOutputDeviceUID, !uid.isEmpty {
                defaults.set(uid, forKey: Keys.selectedOutputDeviceUID)
            } else {
                defaults.removeObject(forKey: Keys.selectedOutputDeviceUID)
            }
        }
    }

    public var hotkeyBinding: HotkeyBinding {
        didSet {
            if let data = try? JSONEncoder().encode(hotkeyBinding) {
                defaults.set(data, forKey: Keys.hotkeyBinding)
            }
        }
    }

    public var menuBarIconStyle: MenuBarIconStyle {
        didSet { defaults.set(menuBarIconStyle.rawValue, forKey: Keys.menuBarIconStyle) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.isEnabled = Self.readBool(defaults, key: Keys.isEnabled, default: Defaults.isEnabled)

        if let keyboardID = defaults.string(forKey: Keys.selectedKeyboardPackID), !keyboardID.isEmpty {
            self.selectedKeyboardPackID = keyboardID
        } else {
            self.selectedKeyboardPackID = Defaults.selectedKeyboardPackID
        }

        if let mouseID = defaults.string(forKey: Keys.selectedMousePackID), !mouseID.isEmpty {
            self.selectedMousePackID = mouseID
        } else {
            self.selectedMousePackID = Defaults.selectedMousePackID
        }

        self.masterVolume = Self.clamp(
            Self.readDouble(defaults, key: Keys.masterVolume, default: Defaults.masterVolume),
            to: 0.0...1.0,
            fallback: Defaults.masterVolume
        )
        self.keyUpVolumeRatio = Self.clamp(
            Self.readDouble(defaults, key: Keys.keyUpVolumeRatio, default: Defaults.keyUpVolumeRatio),
            to: 0.0...1.0,
            fallback: Defaults.keyUpVolumeRatio
        )
        self.pitchJitter = Self.clamp(
            Self.readDouble(defaults, key: Keys.pitchJitter, default: Defaults.pitchJitter),
            to: 0.0...1.0,
            fallback: Defaults.pitchJitter
        )
        self.toneX = Self.clamp(
            Self.readDouble(defaults, key: Keys.toneX, default: Defaults.toneX),
            to: -1.0...1.0,
            fallback: Defaults.toneX
        )
        self.toneY = Self.clamp(
            Self.readDouble(defaults, key: Keys.toneY, default: Defaults.toneY),
            to: -1.0...1.0,
            fallback: Defaults.toneY
        )

        self.spatialAudioEnabled = Self.readBool(
            defaults,
            key: Keys.spatialAudioEnabled,
            default: Defaults.spatialAudioEnabled
        )
        self.spatialWidth = Self.clamp(
            Self.readDouble(defaults, key: Keys.spatialWidth, default: Defaults.spatialWidth),
            to: 0.0...1.0,
            fallback: Defaults.spatialWidth
        )
        self.mouseSoundsEnabled = Self.readBool(
            defaults,
            key: Keys.mouseSoundsEnabled,
            default: Defaults.mouseSoundsEnabled
        )
        self.keyRepeatSoundEnabled = Self.readBool(
            defaults,
            key: Keys.keyRepeatSoundEnabled,
            default: Defaults.keyRepeatSoundEnabled
        )
        self.requireHeadphones = Self.readBool(
            defaults,
            key: Keys.requireHeadphones,
            default: Defaults.requireHeadphones
        )
        self.muteWhenMicActive = Self.readBool(
            defaults,
            key: Keys.muteWhenMicActive,
            default: Defaults.muteWhenMicActive
        )
        self.muteOnExternalKeyboard = Self.readBool(
            defaults,
            key: Keys.muteOnExternalKeyboard,
            default: Defaults.muteOnExternalKeyboard
        )
        self.pauseOnSleep = Self.readBool(
            defaults,
            key: Keys.pauseOnSleep,
            default: Defaults.pauseOnSleep
        )

        self.excludedBundleIdentifiers = Set(
            defaults.stringArray(forKey: Keys.excludedBundleIdentifiers) ?? []
        )

        let storedUID = defaults.string(forKey: Keys.selectedOutputDeviceUID)
        self.selectedOutputDeviceUID = (storedUID?.isEmpty == false) ? storedUID : nil

        if let data = defaults.data(forKey: Keys.hotkeyBinding),
           let decoded = try? JSONDecoder().decode(HotkeyBinding.self, from: data) {
            self.hotkeyBinding = decoded
        } else {
            self.hotkeyBinding = Defaults.hotkeyBinding
        }

        if let rawStyle = defaults.string(forKey: Keys.menuBarIconStyle),
           let style = MenuBarIconStyle(rawValue: rawStyle) {
            self.menuBarIconStyle = style
        } else {
            self.menuBarIconStyle = Defaults.menuBarIconStyle
        }
    }

    /// Restores every preference to its default value and persists the reset.
    public func resetToDefaults() {
        isEnabled = Defaults.isEnabled
        selectedKeyboardPackID = Defaults.selectedKeyboardPackID
        selectedMousePackID = Defaults.selectedMousePackID
        masterVolume = Defaults.masterVolume
        keyUpVolumeRatio = Defaults.keyUpVolumeRatio
        pitchJitter = Defaults.pitchJitter
        toneX = Defaults.toneX
        toneY = Defaults.toneY
        spatialAudioEnabled = Defaults.spatialAudioEnabled
        spatialWidth = Defaults.spatialWidth
        mouseSoundsEnabled = Defaults.mouseSoundsEnabled
        keyRepeatSoundEnabled = Defaults.keyRepeatSoundEnabled
        requireHeadphones = Defaults.requireHeadphones
        muteWhenMicActive = Defaults.muteWhenMicActive
        muteOnExternalKeyboard = Defaults.muteOnExternalKeyboard
        pauseOnSleep = Defaults.pauseOnSleep
        excludedBundleIdentifiers = Defaults.excludedBundleIdentifiers
        selectedOutputDeviceUID = Defaults.selectedOutputDeviceUID
        hotkeyBinding = Defaults.hotkeyBinding
        menuBarIconStyle = Defaults.menuBarIconStyle
    }

    private static func readBool(_ defaults: UserDefaults, key: String, default fallback: Bool) -> Bool {
        if let value = defaults.object(forKey: key) as? Bool {
            return value
        }
        if let number = defaults.object(forKey: key) as? NSNumber {
            return number.boolValue
        }
        return fallback
    }

    private static func readDouble(_ defaults: UserDefaults, key: String, default fallback: Double) -> Double {
        if let value = defaults.object(forKey: key) as? Double {
            return value
        }
        if let number = defaults.object(forKey: key) as? NSNumber {
            return number.doubleValue
        }
        return fallback
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
