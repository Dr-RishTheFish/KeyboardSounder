import AppIntents
import Foundation

/// AppEntity representing a keyboard sound pack for Shortcuts and Spotlight.
public struct SwitchAppEntity: AppEntity, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String

    public init(id: String, name: String, subtitle: String) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
    }

    public init(summary: SoundPackSummary) {
        self.id = summary.id
        self.name = summary.name
        self.subtitle = summary.subtitle
    }

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Keyboard Switch Pack")
    public static let defaultQuery = SwitchEntityQuery()

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(subtitle)")
    }
}

/// Entity query resolving installed keyboard sound packs through `AppCommandRouter.shared`.
public struct SwitchEntityQuery: EntityStringQuery {
    public init() {}

    public func entities(for identifiers: [SwitchAppEntity.ID]) async throws -> [SwitchAppEntity] {
        let packs = await Self.fetchAvailablePacks()
        let idSet = Set(identifiers)
        return packs.filter { idSet.contains($0.id) }.map(SwitchAppEntity.init(summary:))
    }

    public func entities(matching string: String) async throws -> [SwitchAppEntity] {
        let packs = await Self.fetchAvailablePacks()
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return packs.map(SwitchAppEntity.init(summary:))
        }
        return packs
            .filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.subtitle.localizedCaseInsensitiveContains(query)
                    || $0.id.localizedCaseInsensitiveContains(query)
            }
            .map(SwitchAppEntity.init(summary:))
    }

    public func suggestedEntities() async throws -> [SwitchAppEntity] {
        let packs = await Self.fetchAvailablePacks()
        return packs.map(SwitchAppEntity.init(summary:))
    }

    @MainActor
    private static func fetchAvailablePacks() async -> [SoundPackSummary] {
        guard let handler = AppCommandRouter.shared.handler else { return [] }
        return await handler.availableKeyboardPacks()
    }
}

/// Toggles mechanical keyboard sound effects on or off.
public struct ToggleKeyboardSoundIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Keyboard Sound"
    public static let description = IntentDescription("Turns mechanical keyboard sound effects on or off.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        await AppCommandRouter.shared.dispatch(.toggle)
        let isEnabled = await Self.fetchEnabledState()
        if let isEnabled {
            return .result(dialog: isEnabled ? "Keyboard sounds enabled." : "Keyboard sounds muted.")
        }
        return .result(dialog: "Toggled keyboard sounds.")
    }

    @MainActor
    private static func fetchEnabledState() async -> Bool? {
        guard let handler = AppCommandRouter.shared.handler else { return nil }
        return await handler.isSoundEnabled()
    }
}

/// Switches the active mechanical keyboard sound pack.
public struct SetKeyboardSwitchIntent: AppIntent {
    public static let title: LocalizedStringResource = "Set Keyboard Switch"
    public static let description = IntentDescription("Selects the active mechanical keyboard sound pack.")
    public static let openAppWhenRun: Bool = false

    @Parameter(title: "Switch Pack")
    public var switchPack: SwitchAppEntity

    public init() {}

    public init(switchPack: SwitchAppEntity) {
        self.switchPack = switchPack
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        await AppCommandRouter.shared.dispatch(.setPack(switchPack.id))
        return .result(dialog: "Switched keyboard sound to \(switchPack.name).")
    }
}

/// Sets keyboard sound master volume (0–100%).
public struct SetSoundVolumeIntent: AppIntent {
    public static let title: LocalizedStringResource = "Set Sound Volume"
    public static let description = IntentDescription("Sets the keyboard sound master volume percentage (0–100).")
    public static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Volume (%)",
        description: "Master volume percentage from 0 to 100.",
        controlStyle: .slider,
        inclusiveRange: (0, 100)
    )
    public var volumePercent: Double

    public init() {}

    public init(volumePercent: Double) {
        self.volumePercent = volumePercent
    }

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let clamped = min(max(volumePercent, 0.0), 100.0)
        await AppCommandRouter.shared.dispatch(.setVolume(clamped / 100.0))
        return .result(dialog: "Set keyboard sound volume to \(Int(clamped.rounded()))%.")
    }
}

/// Toggles binaural spatial keyboard audio on or off.
public struct ToggleSpatialAudioIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Spatial Audio"
    public static let description = IntentDescription("Toggles binaural spatial positioning for keyboard sounds.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        await AppCommandRouter.shared.dispatch(.setSpatial(nil))
        return .result(dialog: "Toggled spatial keyboard audio.")
    }
}

/// Toggles optional mouse click sound effects on or off.
public struct ToggleMouseSoundsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Toggle Mouse Sounds"
    public static let description = IntentDescription("Toggles mechanical mouse click sound effects on or off.")
    public static let openAppWhenRun: Bool = false

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        await AppCommandRouter.shared.dispatch(.setMouse(nil))
        return .result(dialog: "Toggled mouse click sounds.")
    }
}

/// Registers KeyboardSounder actions with macOS Shortcuts and Spotlight.
public struct KeyboardSounderShortcuts: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleKeyboardSoundIntent(),
            phrases: [
                "Toggle keyboard sound in \(.applicationName)",
                "Toggle \(.applicationName)"
            ],
            shortTitle: "Toggle Sound",
            systemImageName: "keyboard"
        )
        AppShortcut(
            intent: SetKeyboardSwitchIntent(),
            phrases: [
                "Change switch in \(.applicationName)",
                "Switch keyboard sound to \(\.$switchPack) in \(.applicationName)"
            ],
            shortTitle: "Set Switch",
            systemImageName: "pianokeys"
        )
        AppShortcut(
            intent: ToggleSpatialAudioIntent(),
            phrases: [
                "Toggle spatial audio in \(.applicationName)"
            ],
            shortTitle: "Toggle Spatial Audio",
            systemImageName: "headphones"
        )
        AppShortcut(
            intent: ToggleMouseSoundsIntent(),
            phrases: [
                "Toggle mouse sounds in \(.applicationName)"
            ],
            shortTitle: "Toggle Mouse Sounds",
            systemImageName: "computermouse"
        )
    }
}
