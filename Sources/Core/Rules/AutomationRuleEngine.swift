import AppKit
import Foundation
import Observation
import ServiceManagement

/// Evaluates smart mute rules, sleep/wake state, active app exclusions, global hotkeys, and Login Items.
@MainActor
@Observable
public final class AutomationRuleEngine: AutomationCoordinating {
    private final class ObserverBag: @unchecked Sendable {
        var tokens: [NSObjectProtocol] = []

        func removeAll() {
            guard !tokens.isEmpty else { return }
            let center = NSWorkspace.shared.notificationCenter
            for token in tokens {
                center.removeObserver(token)
            }
            tokens.removeAll()
        }
    }

    private let audioDevices: any AudioDeviceManaging
    private let isExternalKeyboardRecentlyActive: @Sendable () -> Bool
    private let hotkeyManager = GlobalHotkeyManager()
    private let observerBag = ObserverBag()

    internal var frontmostBundleIdentifierProvider: () -> String? = {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    private var isManualEnabled = true
    private var pauseOnSleep = true
    private var muteWhenMicActive = true
    private var requireHeadphones = false
    private var muteOnExternalKeyboard = false
    private var excludedBundleIdentifiers: Set<String> = []

    private var isWorkspaceSleeping = false
    private var isScreenSleeping = false
    private var isObservingSystem = false

    private var onMuteReasonsChanged: (@MainActor @Sendable (Set<MuteReason>) -> Void)?
    private var onHotkeyTriggered: (@MainActor @Sendable () -> Void)?

    public private(set) var activeMuteReasons: Set<MuteReason> = []

    public var isEffectivelyMuted: Bool {
        !activeMuteReasons.isEmpty
    }

    public var isLaunchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public init(
        audioDevices: any AudioDeviceManaging,
        isExternalKeyboardRecentlyActive: @escaping @Sendable () -> Bool = { false }
    ) {
        self.audioDevices = audioDevices
        self.isExternalKeyboardRecentlyActive = isExternalKeyboardRecentlyActive
        refreshConditions()
    }

    deinit {
        let bag = observerBag
        let devices = audioDevices
        if Thread.isMainThread {
            bag.removeAll()
        } else {
            DispatchQueue.main.async {
                bag.removeAll()
            }
        }
        devices.stopMonitoring()
    }

    /// Deterministic rule evaluation helper used both internally and by unit tests.
    public static func evaluateReasons(
        isManuallyEnabled: Bool,
        pauseOnSleep: Bool = true,
        isSystemSleeping: Bool = false,
        muteWhenMicActive: Bool = true,
        isMicrophoneActive: Bool = false,
        requireHeadphones: Bool = false,
        isHeadphonesOrExternalActive: Bool = false,
        muteOnExternalKeyboard: Bool = false,
        isExternalKeyboardActive: Bool = false,
        excludedBundleIdentifiers: Set<String> = [],
        frontmostBundleIdentifier: String? = nil
    ) -> Set<MuteReason> {
        var reasons: Set<MuteReason> = []

        if !isManuallyEnabled {
            reasons.insert(.manualOff)
        }
        if pauseOnSleep && isSystemSleeping {
            reasons.insert(.sleeping)
        }
        if muteWhenMicActive && isMicrophoneActive {
            reasons.insert(.activeMicrophone)
        }
        if requireHeadphones && !isHeadphonesOrExternalActive {
            reasons.insert(.headphonesRequired)
        }
        if muteOnExternalKeyboard && isExternalKeyboardActive {
            reasons.insert(.externalKeyboard)
        }
        if let frontmostBundleIdentifier,
           !frontmostBundleIdentifier.isEmpty,
           excludedBundleIdentifiers.contains(frontmostBundleIdentifier) {
            reasons.insert(.excludedApp)
        }

        return reasons
    }

    public func setManualEnabled(_ enabled: Bool) {
        isManualEnabled = enabled
        refreshConditions()
    }

    public func setPauseOnSleep(_ enabled: Bool) {
        pauseOnSleep = enabled
        refreshConditions()
    }

    public func setMuteWhenMicActive(_ enabled: Bool) {
        muteWhenMicActive = enabled
        refreshConditions()
    }

    public func setRequireHeadphones(_ enabled: Bool) {
        requireHeadphones = enabled
        refreshConditions()
    }

    public func setMuteOnExternalKeyboard(_ enabled: Bool) {
        muteOnExternalKeyboard = enabled
        refreshConditions()
    }

    public func setExcludedBundleIdentifiers(_ bundleIDs: Set<String>) {
        excludedBundleIdentifiers = bundleIDs
        refreshConditions()
    }

    public func setLaunchAtLogin(_ enabled: Bool) throws {
        let status = SMAppService.mainApp.status
        if enabled {
            if status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else if status == .enabled || status == .requiresApproval {
            try SMAppService.mainApp.unregister()
        }
    }

    public func updateGlobalHotkey(_ binding: HotkeyBinding?) throws {
        guard let binding else {
            hotkeyManager.unregister()
            return
        }
        try hotkeyManager.register(binding) { [weak self] in
            self?.onHotkeyTriggered?()
        }
    }

    public func refreshConditions() {
        evaluateAndPublish(frontmostOverride: nil)
    }

    public func startObserving(
        onMuteReasonsChanged: @escaping @MainActor @Sendable (Set<MuteReason>) -> Void,
        onHotkeyTriggered: @escaping @MainActor @Sendable () -> Void
    ) {
        removeSystemObservers()

        self.onMuteReasonsChanged = onMuteReasonsChanged
        self.onHotkeyTriggered = onHotkeyTriggered
        self.isObservingSystem = true

        let center = NSWorkspace.shared.notificationCenter
        observerBag.tokens = [
            center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isWorkspaceSleeping = true
                    self?.refreshConditions()
                }
            },
            center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isWorkspaceSleeping = false
                    self?.refreshConditions()
                }
            },
            center.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isScreenSleeping = true
                    self?.refreshConditions()
                }
            },
            center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isScreenSleeping = false
                    self?.refreshConditions()
                }
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] notification in
                let bundleID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    self?.evaluateAndPublish(frontmostOverride: bundleID)
                }
            }
        ]

        audioDevices.startMonitoring { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshConditions()
            }
        }

        evaluateAndPublish(frontmostOverride: nil)
        onMuteReasonsChanged(activeMuteReasons)
    }

    public func stopObserving() {
        removeSystemObservers()
        hotkeyManager.unregister()
        onMuteReasonsChanged = nil
        onHotkeyTriggered = nil
    }

    internal func setSystemSleepingForTesting(_ sleeping: Bool) {
        isWorkspaceSleeping = sleeping
        isScreenSleeping = false
        refreshConditions()
    }

    private func removeSystemObservers() {
        observerBag.removeAll()
        if isObservingSystem {
            audioDevices.stopMonitoring()
            isObservingSystem = false
        }
    }

    private func evaluateAndPublish(frontmostOverride: String?) {
        let isMicActive = muteWhenMicActive ? audioDevices.isMicrophoneActive() : false
        let hasHeadphones = requireHeadphones ? audioDevices.isHeadphonesOrExternalActive() : true
        let hasExternalKeyboard = muteOnExternalKeyboard ? isExternalKeyboardRecentlyActive() : false
        let frontmostBundleID = frontmostOverride ?? frontmostBundleIdentifierProvider()

        let nextReasons = Self.evaluateReasons(
            isManuallyEnabled: isManualEnabled,
            pauseOnSleep: pauseOnSleep,
            isSystemSleeping: isWorkspaceSleeping || isScreenSleeping,
            muteWhenMicActive: muteWhenMicActive,
            isMicrophoneActive: isMicActive,
            requireHeadphones: requireHeadphones,
            isHeadphonesOrExternalActive: hasHeadphones,
            muteOnExternalKeyboard: muteOnExternalKeyboard,
            isExternalKeyboardActive: hasExternalKeyboard,
            excludedBundleIdentifiers: excludedBundleIdentifiers,
            frontmostBundleIdentifier: frontmostBundleID
        )

        if nextReasons != activeMuteReasons {
            activeMuteReasons = nextReasons
            onMuteReasonsChanged?(nextReasons)
        }
    }
}
