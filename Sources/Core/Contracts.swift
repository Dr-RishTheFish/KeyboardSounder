import Carbon.HIToolbox
import Foundation

// MARK: - Input & Sound Classification

/// Logical category of a physical key used to select appropriate mechanical switch recordings.
public enum KeyCategory: String, CaseIterable, Codable, Hashable, Sendable {
    case alpha
    case space
    case enter
    case backspace
    case modifier
    case capslock
}

/// Mouse button classification for optional mouse click sound packs.
public enum MouseButtonKind: String, CaseIterable, Codable, Hashable, Sendable {
    case left
    case right
    case other
    case button4, button5, wheelUp, wheelDown

    public var isWheel: Bool { self == .wheelUp || self == .wheelDown }
}

/// Phase of a keystroke or mouse click.
public enum StrokePhase: String, CaseIterable, Codable, Hashable, Sendable {
    case down
    case up
}

/// Normalized physical keyboard position (`x` in -1...1 left-to-right, `y` in -1...1 bottom-to-top).
public struct KeyboardCoordinate: Codable, Hashable, Sendable {
    public let x: Float
    public let y: Float

    public init(x: Float, y: Float) {
        self.x = x
        self.y = y
    }

    public static let center = KeyboardCoordinate(x: 0, y: 0)
}

// MARK: - Audio Buffers & Sound Banks

/// Decoded mono floating-point PCM buffer for a single sound sample.
public struct AudioSampleBuffer: Hashable, Sendable {
    public let samples: [Float]
    public let sampleRate: Double

    public init(samples: [Float], sampleRate: Double) {
        self.samples = samples
        self.sampleRate = sampleRate
    }

    public var frameCount: Int { samples.count }
    public var isEmpty: Bool { samples.isEmpty }
}

/// Immutable, thread-safe sound bank payload shared with the real-time audio engine.
///
/// All stored properties are initialized once and remain immutable for lock-free concurrent reads.
public final class SoundBankPayload: @unchecked Sendable {
    public let id: String
    public let samples: [AudioSampleBuffer]
    public let categoryIndices: [KeyCategory: [StrokePhase: [Int]]]
    public let keyOverrideIndices: [UInt16: [StrokePhase: [Int]]]
    public let mouseIndices: [MouseButtonKind: [StrokePhase: [Int]]]

    public init(
        id: String,
        samples: [AudioSampleBuffer],
        categoryIndices: [KeyCategory: [StrokePhase: [Int]]] = [:],
        keyOverrideIndices: [UInt16: [StrokePhase: [Int]]] = [:],
        mouseIndices: [MouseButtonKind: [StrokePhase: [Int]]] = [:]
    ) {
        self.id = id
        self.samples = samples
        self.categoryIndices = categoryIndices
        self.keyOverrideIndices = keyOverrideIndices
        self.mouseIndices = mouseIndices
    }

    public var isEmpty: Bool { samples.isEmpty }
    public var totalSampleCount: Int { samples.count }

    /// Returns sample indices directly mapped to the given category and stroke phase.
    public func sampleIndices(for category: KeyCategory, phase: StrokePhase) -> [Int] {
        categoryIndices[category]?[phase] ?? []
    }

    /// Resolves sample indices with precedence: key override -> category -> alpha fallback.
    public func sampleIndices(
        forKeyCode keyCode: UInt16,
        category: KeyCategory,
        phase: StrokePhase
    ) -> [Int] {
        if let override = keyOverrideIndices[keyCode]?[phase], !override.isEmpty {
            return override
        }
        if let cat = categoryIndices[category]?[phase], !cat.isEmpty {
            return cat
        }
        if category != .alpha, let alpha = categoryIndices[.alpha]?[phase], !alpha.isEmpty {
            return alpha
        }
        return []
    }

    /// Resolves mouse sample indices with precedence: exact button -> left button fallback.
    public func mouseSampleIndices(for button: MouseButtonKind, phase: StrokePhase) -> [Int] {
        if let exact = mouseIndices[button]?[phase], !exact.isEmpty {
            return exact
        }
        guard !button.isWheel, mouseIndices[button] == nil else { return [] }
        if button == .button4 || button == .button5 {
            return mouseIndices[.other]?[phase] ?? []
        }
        if button != .left, let left = mouseIndices[.left]?[phase], !left.isEmpty {
            return left
        }
        return []
    }

    /// Bounds-checked lookup for a decoded sample buffer.
    public func sample(at index: Int) -> AudioSampleBuffer? {
        guard samples.indices.contains(index) else { return nil }
        return samples[index]
    }
}

// MARK: - Pack Metadata

/// Metadata describing an available keyboard sound pack.
public struct SoundPackSummary: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let accentHex: String
    public let isBuiltIn: Bool
    public let directoryURL: URL?

    public init(
        id: String,
        name: String,
        subtitle: String,
        accentHex: String,
        isBuiltIn: Bool,
        directoryURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.accentHex = accentHex
        self.isBuiltIn = isBuiltIn
        self.directoryURL = directoryURL
    }
}

/// Metadata describing an available mouse sound pack.
public struct MousePackSummary: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let isBuiltIn: Bool
    public let directoryURL: URL?

    public init(
        id: String,
        name: String,
        subtitle: String,
        isBuiltIn: Bool,
        directoryURL: URL? = nil
    ) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.isBuiltIn = isBuiltIn
        self.directoryURL = directoryURL
    }
}

// MARK: - Automation, Devices & Preferences

/// Active reasons why audio playback is temporarily or manually muted.
public enum MuteReason: String, CaseIterable, Codable, Hashable, Sendable {
    case manualOff
    case sleeping
    case activeMicrophone
    case excludedApp
    case headphonesRequired
    case externalKeyboard

    public var displayLabel: String {
        switch self {
        case .manualOff:
            return "Paused manually"
        case .sleeping:
            return "System sleeping"
        case .activeMicrophone:
            return "Microphone active"
        case .excludedApp:
            return "Muted in current app"
        case .headphonesRequired:
            return "Waiting for headphones"
        case .externalKeyboard:
            return "External keyboard connected"
        }
    }
}

/// Information about a connected HID keyboard discovered via IOKit.
public struct ConnectedKeyboardInfo: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let transport: String
    public let isBuiltIn: Bool

    public init(id: String, name: String, transport: String, isBuiltIn: Bool) {
        self.id = id
        self.name = name
        self.transport = transport
        self.isBuiltIn = isBuiltIn
    }
}

/// Information about a CoreAudio output device.
public struct AudioOutputDevice: Identifiable, Codable, Hashable, Sendable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let transportType: String
    public let isHeadphonesOrExternal: Bool
    public let isDefault: Bool

    public init(
        id: UInt32,
        uid: String,
        name: String,
        transportType: String,
        isHeadphonesOrExternal: Bool,
        isDefault: Bool
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.transportType = transportType
        self.isHeadphonesOrExternal = isHeadphonesOrExternal
        self.isDefault = isDefault
    }
}

/// Global Carbon hotkey binding configuration (defaults to Cmd+Shift+K).
public struct HotkeyBinding: Codable, Hashable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    public let displayString: String

    public init(
        keyCode: UInt32 = 0x28,
        modifiers: UInt32 = UInt32(cmdKey | shiftKey),
        displayString: String = "⌘⇧K"
    ) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.displayString = displayString
    }

    public static let `default` = HotkeyBinding()
}

/// Display style for the macOS menu bar status item.
public enum MenuBarIconStyle: String, CaseIterable, Codable, Hashable, Sendable {
    case staticIcon
    case pulseOnType
    case wpmBadge

    public var displayLabel: String {
        switch self {
        case .staticIcon:
            return "Static Icon"
        case .pulseOnType:
            return "Pulse on Type"
        case .wpmBadge:
            return "Live WPM"
        }
    }
}

/// Snapshot of typing velocity and stroke counts.
public struct TypingStatsSnapshot: Codable, Hashable, Sendable {
    public let currentWPM: Double
    public let peakWPM: Double
    public let sessionKeystrokes: Int
    public let todayKeystrokes: Int
    public let totalKeystrokes: Int
    public let sessionMouseClicks: Int
    public let todayMouseClicks: Int
    public let totalMouseClicks: Int
    public let lastEventTimestamp: Date?

    public init(
        currentWPM: Double = 0,
        peakWPM: Double = 0,
        sessionKeystrokes: Int = 0,
        todayKeystrokes: Int = 0,
        totalKeystrokes: Int = 0,
        sessionMouseClicks: Int = 0,
        todayMouseClicks: Int = 0,
        totalMouseClicks: Int = 0,
        lastEventTimestamp: Date? = nil
    ) {
        self.currentWPM = currentWPM
        self.peakWPM = peakWPM
        self.sessionKeystrokes = sessionKeystrokes
        self.todayKeystrokes = todayKeystrokes
        self.totalKeystrokes = totalKeystrokes
        self.sessionMouseClicks = sessionMouseClicks
        self.todayMouseClicks = todayMouseClicks
        self.totalMouseClicks = totalMouseClicks
        self.lastEventTimestamp = lastEventTimestamp
    }

    public static let empty = TypingStatsSnapshot()
}

// MARK: - External Commands & URL Actions

/// Parsed action dispatched from `keyboardsounder://` URLs, AppIntents, or hotkeys.
public enum AppURLAction: Equatable, Hashable, Sendable {
    case toggle
    case enable
    case disable
    case setPack(String)
    case setVolume(Double)
    case setSpatial(Bool?)
    case setMouse(Bool?)
}

// MARK: - Core Service Protocols

/// Real-time lock-free audio synthesizer and CoreAudio output engine.
public protocol AudioTriggering: Sendable {
    var isRunning: Bool { get }
    func start() throws
    func stop()
    func triggerKey(
        keyCode: UInt16,
        category: KeyCategory,
        phase: StrokePhase,
        coordinate: KeyboardCoordinate
    )
    func triggerMouse(button: MouseButtonKind, phase: StrokePhase)
    func loadKeyboardBank(_ payload: SoundBankPayload)
    func loadMouseBank(_ payload: SoundBankPayload?)
    func setMuted(_ muted: Bool)
    func setMasterVolume(_ volume: Float)
    func setKeyUpVolumeRatio(_ ratio: Float)
    func setTone(x: Float, y: Float)
    func setSpatial(enabled: Bool, width: Float)
    func setOutputDevice(uid: String?)
}

/// CoreAudio output device discovery and microphone activity monitor.
public protocol AudioDeviceManaging: Sendable {
    func outputDevices() -> [AudioOutputDevice]
    func defaultOutputDevice() -> AudioOutputDevice?
    func isHeadphonesOrExternalActive() -> Bool
    func isMicrophoneActive() -> Bool
    func startMonitoring(onChange: @escaping @Sendable () -> Void)
    func stopMonitoring()
}

/// Discovery, decoding, and management of built-in and custom sound packs.
public protocol SoundPackProviding: Sendable {
    func availableKeyboardPacks() async -> [SoundPackSummary]
    func availableMousePacks() async -> [MousePackSummary]
    func loadKeyboardPack(id: String) async throws -> SoundBankPayload
    func loadMousePack(id: String) async throws -> SoundBankPayload
    func importKeyboardPack(from url: URL) async throws -> SoundPackSummary
    func deleteCustomKeyboardPack(id: String) async throws
    func refreshPacks() async
}

/// Global keyboard/mouse event capture, key categorization, and WPM tracking.
public protocol InputCapturing: Sendable {
    var isRunning: Bool { get }
    func start(
        onKeyEvent: @escaping @Sendable (
            _ keyCode: UInt16,
            _ category: KeyCategory,
            _ phase: StrokePhase,
            _ coordinate: KeyboardCoordinate
        ) -> Void,
        onMouseEvent: @escaping @Sendable (
            _ button: MouseButtonKind,
            _ phase: StrokePhase
        ) -> Void,
        onStatsUpdated: @escaping @Sendable (TypingStatsSnapshot) -> Void,
        onKeyboardsChanged: @escaping @Sendable ([ConnectedKeyboardInfo]) -> Void
    ) throws
    func stop()
    func connectedKeyboards() -> [ConnectedKeyboardInfo]
    func currentStats() -> TypingStatsSnapshot
    func resetSessionStats()
}

/// System privacy permission checks and Settings deep links.
public protocol PermissionChecking: Sendable {
    func hasInputMonitoringPermission() -> Bool
    @discardableResult
    func requestInputMonitoringPermission() -> Bool
    func openInputMonitoringSettings()
    func hasAccessibilityPermission() -> Bool
    func openAccessibilitySettings()
}

/// Coordinator for smart mute rules, global Carbon hotkeys, sleep/wake, and Login Items.
@MainActor
public protocol AutomationCoordinating: AnyObject, Sendable {
    var activeMuteReasons: Set<MuteReason> { get }
    var isEffectivelyMuted: Bool { get }
    var isLaunchAtLoginEnabled: Bool { get }
    func setManualEnabled(_ enabled: Bool)
    func setMuteWhenMicActive(_ enabled: Bool)
    func setRequireHeadphones(_ enabled: Bool)
    func setMuteOnExternalKeyboard(_ enabled: Bool)
    func setExcludedBundleIdentifiers(_ bundleIDs: Set<String>)
    func setLaunchAtLogin(_ enabled: Bool) throws
    func updateGlobalHotkey(_ binding: HotkeyBinding?) throws
    func refreshConditions()
    func startObserving(
        onMuteReasonsChanged: @escaping @MainActor @Sendable (Set<MuteReason>) -> Void,
        onHotkeyTriggered: @escaping @MainActor @Sendable () -> Void
    )
    func stopObserving()
}

/// Receiver for external commands from URL schemes and AppIntents.
@MainActor
public protocol AppCommandDispatching: AnyObject, Sendable {
    func handle(_ action: AppURLAction) async
    func isSoundEnabled() async -> Bool
    func activeKeyboardPackID() async -> String?
    func availableKeyboardPacks() async -> [SoundPackSummary]
    func currentVolume() async -> Double
}

/// Shared router connecting AppIntents and URL scheme handlers to the active app coordinator.
public final class AppCommandRouter: Sendable {
    public static let shared = AppCommandRouter()

    @MainActor
    public var handler: (any AppCommandDispatching)?

    private init() {}

    @MainActor
    public func dispatch(_ action: AppURLAction) async {
        await handler?.handle(action)
    }
}
