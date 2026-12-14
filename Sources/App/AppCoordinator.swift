import AppKit
import Foundation
import KeyboardSounderCore
import OSLog
import Observation
import UniformTypeIdentifiers
import os

private struct RuntimeTriggerConfig: Sendable {
    var activeKeyboardPackID: String
    var mouseSoundsEnabled: Bool
    var isEffectivelyMuted: Bool
}

private final class CaptureRuntimeState: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<RuntimeTriggerConfig>

    init(initial: RuntimeTriggerConfig) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    func set(activeKeyboardPackID: String, mouseSoundsEnabled: Bool, isEffectivelyMuted: Bool) {
        lock.withLock { state in
            state.activeKeyboardPackID = activeKeyboardPackID
            state.mouseSoundsEnabled = mouseSoundsEnabled
            state.isEffectivelyMuted = isEffectivelyMuted
        }
    }

    func setActiveKeyboardPackID(_ id: String) {
        lock.withLock { $0.activeKeyboardPackID = id }
    }

    func setMouseSoundsEnabled(_ enabled: Bool) {
        lock.withLock { $0.mouseSoundsEnabled = enabled }
    }

    func setEffectivelyMuted(_ muted: Bool) {
        lock.withLock { $0.isEffectivelyMuted = muted }
    }

    func snapshot() -> RuntimeTriggerConfig {
        lock.withLock { $0 }
    }
}

/// Central @MainActor coordinator wiring audio engine, sound packs, input capture,
/// HID tracking, automation rules, statistics, and external commands.
@MainActor
@Observable
public final class AppCoordinator: AppCommandDispatching {
    public let settings: AppSettings
    public let statsStore: TypingStatsStore

    private let logger = Logger(subsystem: "com.keyboardsounder.app", category: "AppCoordinator")
    private let audioEngine: LockFreeAudioEngine
    private let audioDeviceService: AudioDeviceService
    private let soundPackManager: SoundPackManager
    private let hidTracker: HIDDeviceTracker
    private let inputCapture: InputCaptureService
    private let permissionManager: PermissionManager
    private let automationEngine: AutomationRuleEngine
    private let runtimeState: CaptureRuntimeState

    public private(set) var keyboardPacks: [SoundPackSummary] = []
    public private(set) var mousePacks: [MousePackSummary] = []
    public private(set) var outputDevices: [AudioOutputDevice] = []
    public private(set) var connectedKeyboards: [ConnectedKeyboardInfo] = []
    public private(set) var activeMuteReasons: Set<MuteReason> = []
    public private(set) var statsSnapshot: TypingStatsSnapshot
    public private(set) var switchUsage: [String: Int]

    public private(set) var hasInputMonitoringPermission: Bool = false
    public private(set) var hasAccessibilityPermission: Bool = false
    public private(set) var isCaptureRunning: Bool = false
    public private(set) var isLaunchAtLoginEnabled: Bool = false
    public private(set) var isImportingPack: Bool = false

    public var packActionMessage: String?
    public var packActionIsError: Bool = false
    public var hotkeyErrorMessage: String?
    public var launchAtLoginErrorMessage: String?
    public var audioErrorMessage: String?

    @ObservationIgnored
    public var onKeystrokePulse: (() -> Void)?

    @ObservationIgnored
    public var onStatusNeedsRefresh: (() -> Void)?

    @ObservationIgnored
    private var hasStarted = false

    @ObservationIgnored
    private var captureAllowed = true

    @ObservationIgnored
    private var maintenanceTask: Task<Void, Never>?

    @ObservationIgnored
    private var initialPackLoadTask: Task<Void, Never>?

    @ObservationIgnored
    private var keyboardPackLoadGeneration: UInt64 = 0

    @ObservationIgnored
    private var mousePackLoadGeneration: UInt64 = 0

    public init(defaults: UserDefaults = .standard) {
        let settings = AppSettings(defaults: defaults)
        let statsStore = TypingStatsStore(defaults: defaults)
        let audioEngine = LockFreeAudioEngine()
        let audioDeviceService = AudioDeviceService()
        let soundPackManager = SoundPackManager()
        let hidTracker = HIDDeviceTracker()
        let inputCapture = InputCaptureService(hidTracker: hidTracker)
        let permissionManager = PermissionManager()
        let automationEngine = AutomationRuleEngine(
            audioDevices: audioDeviceService,
            isExternalKeyboardRecentlyActive: {
                hidTracker.isExternalKeyboardRecentlyActive(within: 4.0)
            }
        )

        self.settings = settings
        self.statsStore = statsStore
        self.audioEngine = audioEngine
        self.audioDeviceService = audioDeviceService
        self.soundPackManager = soundPackManager
        self.hidTracker = hidTracker
        self.inputCapture = inputCapture
        self.permissionManager = permissionManager
        self.automationEngine = automationEngine
        self.runtimeState = CaptureRuntimeState(
            initial: RuntimeTriggerConfig(
                activeKeyboardPackID: settings.selectedKeyboardPackID,
                mouseSoundsEnabled: settings.mouseSoundsEnabled,
                isEffectivelyMuted: !settings.isEnabled
            )
        )
        self.statsSnapshot = statsStore.snapshot()
        self.switchUsage = statsStore.switchUsage()
        self.isLaunchAtLoginEnabled = automationEngine.isLaunchAtLoginEnabled

        AppCommandRouter.shared.handler = self
    }

    // MARK: - Computed Properties

    public var isEffectivelyMuted: Bool {
        !activeMuteReasons.isEmpty
    }

    public var primaryMuteReason: MuteReason? {
        let priority: [MuteReason] = [
            .manualOff,
            .sleeping,
            .activeMicrophone,
            .excludedApp,
            .headphonesRequired,
            .externalKeyboard
        ]
        return priority.first(where: { activeMuteReasons.contains($0) })
    }

    public var selectedKeyboardPack: SoundPackSummary? {
        keyboardPacks.first(where: { $0.id == settings.selectedKeyboardPackID }) ?? keyboardPacks.first
    }

    public var selectedMousePack: MousePackSummary? {
        mousePacks.first(where: { $0.id == settings.selectedMousePackID }) ?? mousePacks.first
    }

    public var activeAccentHex: String {
        selectedKeyboardPack?.accentHex ?? "#9B6BFF"
    }

    // MARK: - Lifecycle

    public func start(enableInputCapture: Bool = true) {
        guard !hasStarted else { return }
        hasStarted = true
        captureAllowed = enableInputCapture

        syncSettingsToServices()
        refreshPermissions()
        outputDevices = audioDeviceService.outputDevices()

        automationEngine.startObserving(
            onMuteReasonsChanged: { [weak self] reasons in
                self?.handleMuteReasonsChanged(reasons)
            },
            onHotkeyTriggered: { [weak self] in
                self?.toggleEnabled()
            }
        )
        handleMuteReasonsChanged(automationEngine.activeMuteReasons)

        audioDeviceService.startMonitoring { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleAudioDevicesChanged()
            }
        }

        do {
            try audioEngine.start()
            audioErrorMessage = nil
        } catch {
            audioErrorMessage = error.localizedDescription
            logger.error("Failed to start audio engine: \(error.localizedDescription, privacy: .public)")
        }

        initialPackLoadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshSoundPacks()
            await self.loadInitialSoundBanks()
        }

        if enableInputCapture {
            let tracker = self.hidTracker
            tracker.start { [weak self] keyboards in
                Task { @MainActor [weak self] in
                    self?.handleKeyboardsChanged(keyboards)
                }
            }
            connectedKeyboards = tracker.currentKeyboards()
            startInputCaptureIfPermitted()
        }

        startMaintenanceLoop()
        onStatusNeedsRefresh?()
    }

    public func stop() {
        initialPackLoadTask?.cancel()
        initialPackLoadTask = nil
        maintenanceTask?.cancel()
        maintenanceTask = nil
        inputCapture.stop()
        isCaptureRunning = false
        hidTracker.stop()
        audioDeviceService.stopMonitoring()
        automationEngine.stopObserving()
        audioEngine.stop()
        hasStarted = false
    }

    private func syncSettingsToServices() {
        audioEngine.setMasterVolume(Float(settings.masterVolume))
        audioEngine.setKeyUpVolumeRatio(Float(settings.keyUpVolumeRatio))
        audioEngine.setPitchJitter(Float(settings.pitchJitter))
        audioEngine.setTone(x: Float(settings.toneX), y: Float(settings.toneY))
        audioEngine.setSpatial(enabled: settings.spatialAudioEnabled, width: Float(settings.spatialWidth))
        audioEngine.setOutputDevice(uid: settings.selectedOutputDeviceUID)

        inputCapture.setKeyRepeatSoundEnabled(settings.keyRepeatSoundEnabled)

        automationEngine.setManualEnabled(settings.isEnabled)
        automationEngine.setMuteWhenMicActive(settings.muteWhenMicActive)
        automationEngine.setRequireHeadphones(settings.requireHeadphones)
        automationEngine.setMuteOnExternalKeyboard(settings.muteOnExternalKeyboard)
        automationEngine.setPauseOnSleep(settings.pauseOnSleep)
        automationEngine.setExcludedBundleIdentifiers(settings.excludedBundleIdentifiers)

        do {
            try automationEngine.updateGlobalHotkey(settings.hotkeyBinding)
            hotkeyErrorMessage = nil
        } catch {
            hotkeyErrorMessage = error.localizedDescription
            logger.warning("Failed to register global hotkey: \(error.localizedDescription, privacy: .public)")
        }

        runtimeState.set(
            activeKeyboardPackID: settings.selectedKeyboardPackID,
            mouseSoundsEnabled: settings.mouseSoundsEnabled,
            isEffectivelyMuted: automationEngine.isEffectivelyMuted
        )
    }

    private func startMaintenanceLoop() {
        maintenanceTask?.cancel()
        maintenanceTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }

                if self.settings.muteOnExternalKeyboard {
                    self.automationEngine.refreshConditions()
                }

                if self.captureAllowed && !self.isCaptureRunning {
                    self.refreshPermissions()
                    if self.hasInputMonitoringPermission {
                        self.startInputCaptureIfPermitted()
                    }
                }

                if self.isCaptureRunning {
                    let liveStats = self.inputCapture.currentStats()
                    self.statsStore.updateWPM(current: liveStats.currentWPM, peak: liveStats.peakWPM)
                    let updated = self.statsStore.snapshot()
                    if updated != self.statsSnapshot {
                        self.statsSnapshot = updated
                        self.onStatusNeedsRefresh?()
                    }
                }
            }
        }
    }

    private func startInputCaptureIfPermitted() {
        guard captureAllowed, !isCaptureRunning else { return }
        refreshPermissions()
        guard hasInputMonitoringPermission else { return }

        let engine = self.audioEngine
        let stats = self.statsStore
        let runtime = self.runtimeState

        do {
            try inputCapture.start(
                onKeyEvent: { [weak self] keyCode, category, phase, coordinate in
                    engine.triggerKey(
                        keyCode: keyCode,
                        category: category,
                        phase: phase,
                        coordinate: coordinate
                    )
                    let config = runtime.snapshot()
                    if phase == .down {
                        stats.recordKeystroke(packID: config.activeKeyboardPackID)
                        let shouldPulse = !config.isEffectivelyMuted
                        Task { @MainActor in
                            self?.handleKeystrokeOnMain(pulse: shouldPulse)
                        }
                    }
                },
                onMouseEvent: { [weak self] button, phase in
                    let config = runtime.snapshot()
                    guard config.mouseSoundsEnabled else { return }
                    engine.triggerMouse(button: button, phase: phase)
                    if phase == .down && !button.isWheel {
                        stats.recordMouseClick()
                        Task { @MainActor in
                            self?.refreshStatsFromStore()
                        }
                    }
                },
                onStatsUpdated: { [weak self] snapshot in
                    stats.updateWPM(current: snapshot.currentWPM, peak: snapshot.peakWPM)
                    Task { @MainActor in
                        self?.refreshStatsFromStore()
                    }
                },
                onKeyboardsChanged: { [weak self] keyboards in
                    Task { @MainActor in
                        self?.handleKeyboardsChanged(keyboards)
                    }
                }
            )
            isCaptureRunning = inputCapture.isRunning
        } catch {
            isCaptureRunning = false
            logger.error("Failed to start input capture: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Event Callbacks

    private func handleMuteReasonsChanged(_ reasons: Set<MuteReason>) {
        activeMuteReasons = reasons
        let muted = !reasons.isEmpty
        audioEngine.setMuted(muted)
        runtimeState.setEffectivelyMuted(muted)
        onStatusNeedsRefresh?()
    }

    private func handleAudioDevicesChanged() {
        outputDevices = audioDeviceService.outputDevices()
        automationEngine.refreshConditions()
        onStatusNeedsRefresh?()
    }

    private func handleKeyboardsChanged(_ keyboards: [ConnectedKeyboardInfo]) {
        connectedKeyboards = keyboards
        if settings.muteOnExternalKeyboard {
            automationEngine.refreshConditions()
        }
    }

    private func handleKeystrokeOnMain(pulse: Bool) {
        if pulse {
            onKeystrokePulse?()
        }
        refreshStatsFromStore()
    }

    private func refreshStatsFromStore() {
        statsSnapshot = statsStore.snapshot()
        switchUsage = statsStore.switchUsage()
        onStatusNeedsRefresh?()
    }

    // MARK: - Sound Packs

    public func refreshSoundPacks() async {
        await soundPackManager.refreshPacks()
        keyboardPacks = await soundPackManager.availableKeyboardPacks()
        mousePacks = await soundPackManager.availableMousePacks()
    }

    private func loadInitialSoundBanks() async {
        let initialKeyboardID = keyboardPacks.contains(where: { $0.id == settings.selectedKeyboardPackID })
            ? settings.selectedKeyboardPackID
            : (keyboardPacks.first?.id ?? settings.selectedKeyboardPackID)
        await selectKeyboardPack(id: initialKeyboardID, audition: false)

        let initialMouseID = mousePacks.contains(where: { $0.id == settings.selectedMousePackID })
            ? settings.selectedMousePackID
            : (mousePacks.first?.id ?? settings.selectedMousePackID)
        await selectMousePack(id: initialMouseID, audition: false)
    }

    public func selectKeyboardPack(id: String, audition: Bool = false) async {
        keyboardPackLoadGeneration &+= 1
        let generation = keyboardPackLoadGeneration

        do {
            let payload = try await soundPackManager.loadKeyboardPack(id: id)
            guard generation == keyboardPackLoadGeneration else { return }

            audioEngine.loadKeyboardBank(payload)
            settings.selectedKeyboardPackID = id
            runtimeState.setActiveKeyboardPackID(id)
            if packActionIsError {
                packActionMessage = nil
                packActionIsError = false
            }
            if audition {
                auditionKey(category: .alpha)
            }
        } catch {
            guard generation == keyboardPackLoadGeneration else { return }
            logger.error("Failed to load keyboard pack \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            packActionMessage = "Could not load sound pack \"\(id)\": \(error.localizedDescription)"
            packActionIsError = true
        }
        onStatusNeedsRefresh?()
    }

    public func selectMousePack(id: String, audition: Bool = false) async {
        mousePackLoadGeneration &+= 1
        let generation = mousePackLoadGeneration

        do {
            let payload = try await soundPackManager.loadMousePack(id: id)
            guard generation == mousePackLoadGeneration else { return }

            audioEngine.loadMouseBank(payload)
            settings.selectedMousePackID = id
            if audition {
                let preview = MouseButtonKind.allCases.first { payload.mouseIndices[$0] != nil }
                auditionMouse(button: preview ?? .left)
            }
        } catch {
            guard generation == mousePackLoadGeneration else { return }
            packActionMessage = error.localizedDescription
            packActionIsError = true
            logger.error("Failed to load mouse pack \(id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        onStatusNeedsRefresh?()
    }

    public func importPackInteractive(_ kind: SoundPackKind) async {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Import Sound Pack"
        panel.message = kind == .mouse
            ? "Choose a Mechvibes mouse ZIP, folder, or config.json."
            : "Choose a keyboard pack ZIP, folder, config.json, or pack.json."
        panel.prompt = "Import"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.folder, .json, .zip]

        let response = await panel.begin()
        guard response == .OK, let chosenURL = panel.url else { return }
        if kind == .keyboard {
            await importKeyboardPack(from: chosenURL)
            return
        }

        isImportingPack = true
        defer { isImportingPack = false }
        do {
            let pack = try await soundPackManager.importMousePack(from: chosenURL)
            await refreshSoundPacks()
            await selectMousePack(id: pack.id, audition: true)
            guard settings.selectedMousePackID == pack.id else { return }
            setMouseSoundsEnabled(true)
            packActionMessage = "Imported and enabled “\(pack.name)” for mouse sounds."
            packActionIsError = false
        } catch {
            packActionMessage = error.localizedDescription
            packActionIsError = true
        }
    }

    public func importKeyboardPack(from url: URL) async {
        isImportingPack = true
        defer { isImportingPack = false }

        do {
            let summary = try await soundPackManager.importKeyboardPack(from: url)
            await refreshSoundPacks()
            await selectKeyboardPack(id: summary.id, audition: true)
            packActionMessage = "Imported \"\(summary.name)\"."
            packActionIsError = false
        } catch {
            packActionMessage = error.localizedDescription
            packActionIsError = true
            logger.error("Pack import failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func deleteCustomKeyboardPack(id: String) async {
        do {
            let deletedName = keyboardPacks.first(where: { $0.id == id })?.name ?? id
            try await soundPackManager.deleteCustomKeyboardPack(id: id)
            await refreshSoundPacks()

            if settings.selectedKeyboardPackID == id, let fallback = keyboardPacks.first {
                await selectKeyboardPack(id: fallback.id, audition: false)
            }
            packActionMessage = "Removed custom pack \"\(deletedName)\"."
            packActionIsError = false
        } catch {
            packActionMessage = error.localizedDescription
            packActionIsError = true
            logger.error("Pack deletion failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func revealCustomPacksFolder() {
        let dir = SoundPackManager.customPacksDirectoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    // MARK: - Audition

    public func auditionKey(category: KeyCategory) {
        let (keyCode, coordinate) = Self.auditionDescriptor(for: category)
        audioEngine.triggerKey(keyCode: keyCode, category: category, phase: .down, coordinate: coordinate)
        if !isEffectivelyMuted {
            onKeystrokePulse?()
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(65))
            guard let self else { return }
            self.audioEngine.triggerKey(keyCode: keyCode, category: category, phase: .up, coordinate: coordinate)
        }
    }

    public func auditionMouse(button: MouseButtonKind = .left) {
        audioEngine.triggerMouse(button: button, phase: .down)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(55))
            guard let self else { return }
            self.audioEngine.triggerMouse(button: button, phase: .up)
        }
    }

    private static func auditionDescriptor(for category: KeyCategory) -> (UInt16, KeyboardCoordinate) {
        switch category {
        case .alpha:
            return (0, KeyboardCoordinate(x: -0.45, y: 0.05))
        case .space:
            return (49, KeyboardCoordinate(x: 0.0, y: -0.9))
        case .enter:
            return (36, KeyboardCoordinate(x: 0.78, y: 0.0))
        case .backspace:
            return (51, KeyboardCoordinate(x: 0.82, y: 0.65))
        case .modifier:
            return (56, KeyboardCoordinate(x: -0.82, y: -0.5))
        case .capslock:
            return (57, KeyboardCoordinate(x: -0.86, y: 0.0))
        }
    }

    // MARK: - Settings Mutators

    public func setEnabled(_ enabled: Bool) {
        settings.isEnabled = enabled
        automationEngine.setManualEnabled(enabled)
        onStatusNeedsRefresh?()
    }

    public func toggleEnabled() {
        setEnabled(!settings.isEnabled)
    }

    public func setMasterVolume(_ volume: Double) {
        let clamped = min(max(volume, 0.0), 1.0)
        settings.masterVolume = clamped
        audioEngine.setMasterVolume(Float(clamped))
    }

    public func setKeyUpVolumeRatio(_ ratio: Double) {
        let clamped = min(max(ratio, 0.0), 1.0)
        settings.keyUpVolumeRatio = clamped
        audioEngine.setKeyUpVolumeRatio(Float(clamped))
    }

    public func setPitchJitter(_ jitter: Double) {
        let clamped = min(max(jitter, 0.0), 0.15)
        settings.pitchJitter = clamped
        audioEngine.setPitchJitter(Float(clamped))
    }

    public func setTone(x: Double, y: Double) {
        let clampedX = min(max(x, -1.0), 1.0)
        let clampedY = min(max(y, -1.0), 1.0)
        settings.toneX = clampedX
        settings.toneY = clampedY
        audioEngine.setTone(x: Float(clampedX), y: Float(clampedY))
    }

    public func resetTone() {
        setTone(x: 0, y: 0)
    }

    public func setSpatialEnabled(_ enabled: Bool) {
        settings.spatialAudioEnabled = enabled
        audioEngine.setSpatial(enabled: enabled, width: Float(settings.spatialWidth))
    }

    public func setSpatialWidth(_ width: Double) {
        let clamped = min(max(width, 0.0), 1.0)
        settings.spatialWidth = clamped
        audioEngine.setSpatial(enabled: settings.spatialAudioEnabled, width: Float(clamped))
    }

    public func setMouseSoundsEnabled(_ enabled: Bool) {
        settings.mouseSoundsEnabled = enabled
        runtimeState.setMouseSoundsEnabled(enabled)
    }

    public func setKeyRepeatSoundEnabled(_ enabled: Bool) {
        settings.keyRepeatSoundEnabled = enabled
        inputCapture.setKeyRepeatSoundEnabled(enabled)
    }

    public func setRequireHeadphones(_ enabled: Bool) {
        settings.requireHeadphones = enabled
        automationEngine.setRequireHeadphones(enabled)
    }

    public func setMuteWhenMicActive(_ enabled: Bool) {
        settings.muteWhenMicActive = enabled
        automationEngine.setMuteWhenMicActive(enabled)
    }

    public func setMuteOnExternalKeyboard(_ enabled: Bool) {
        settings.muteOnExternalKeyboard = enabled
        automationEngine.setMuteOnExternalKeyboard(enabled)
    }

    public func setPauseOnSleep(_ enabled: Bool) {
        settings.pauseOnSleep = enabled
        automationEngine.setPauseOnSleep(enabled)
    }

    public func addExcludedBundleIdentifier(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = settings.excludedBundleIdentifiers
        updated.insert(trimmed)
        settings.excludedBundleIdentifiers = updated
        automationEngine.setExcludedBundleIdentifiers(updated)
    }

    public func removeExcludedBundleIdentifier(_ bundleID: String) {
        var updated = settings.excludedBundleIdentifiers
        updated.remove(bundleID)
        settings.excludedBundleIdentifiers = updated
        automationEngine.setExcludedBundleIdentifiers(updated)
    }

    public func setOutputDevice(uid: String?) {
        settings.selectedOutputDeviceUID = uid
        audioEngine.setOutputDevice(uid: uid)
    }

    public func setHotkeyBinding(_ binding: HotkeyBinding) {
        do {
            try automationEngine.updateGlobalHotkey(binding)
            settings.hotkeyBinding = binding
            hotkeyErrorMessage = nil
        } catch {
            hotkeyErrorMessage = "Could not register \(binding.displayString): \(error.localizedDescription)"
        }
    }

    public func resetHotkeyBinding() {
        setHotkeyBinding(HotkeyBinding.default)
    }

    public func setMenuBarIconStyle(_ style: MenuBarIconStyle) {
        settings.menuBarIconStyle = style
        onStatusNeedsRefresh?()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try automationEngine.setLaunchAtLogin(enabled)
            isLaunchAtLoginEnabled = automationEngine.isLaunchAtLoginEnabled
            launchAtLoginErrorMessage = nil
        } catch {
            isLaunchAtLoginEnabled = automationEngine.isLaunchAtLoginEnabled
            launchAtLoginErrorMessage = error.localizedDescription
        }
    }

    public func refreshAutomationConditions() {
        outputDevices = audioDeviceService.outputDevices()
        connectedKeyboards = hidTracker.currentKeyboards()
        automationEngine.refreshConditions()
        refreshPermissions()
    }

    // MARK: - Permissions & Stats

    public func refreshPermissions() {
        hasInputMonitoringPermission = permissionManager.hasInputMonitoringPermission()
        hasAccessibilityPermission = permissionManager.hasAccessibilityPermission()
    }

    public func requestInputMonitoringPermission() {
        let granted = permissionManager.requestInputMonitoringPermission()
        hasInputMonitoringPermission = granted
        if granted {
            startInputCaptureIfPermitted()
        } else {
            permissionManager.openInputMonitoringSettings()
        }
    }

    public func openInputMonitoringSettings() {
        permissionManager.openInputMonitoringSettings()
    }

    public func openAccessibilitySettings() {
        permissionManager.openAccessibilitySettings()
    }

    public func resetStats() {
        statsStore.resetAll()
        inputCapture.resetSessionStats()
        refreshStatsFromStore()
    }

    // MARK: - AppCommandDispatching

    public func handle(_ action: AppURLAction) async {
        switch action {
        case .toggle:
            toggleEnabled()
        case .enable:
            setEnabled(true)
        case .disable:
            setEnabled(false)
        case .setPack(let rawID):
            await initialPackLoadTask?.value
            if keyboardPacks.isEmpty {
                await refreshSoundPacks()
            }
            let normalized = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var resolvedID = keyboardPacks.first(where: {
                $0.id.lowercased() == normalized ||
                $0.name.lowercased() == normalized
            })?.id
            if resolvedID == nil {
                await refreshSoundPacks()
                resolvedID = keyboardPacks.first(where: {
                    $0.id.lowercased() == normalized ||
                    $0.name.lowercased() == normalized
                })?.id
            }
            guard let resolvedID else {
                logger.notice("Ignoring unknown keyboard pack in command: \(rawID, privacy: .public)")
                return
            }
            await selectKeyboardPack(id: resolvedID, audition: false)
        case .setVolume(let volume):
            setMasterVolume(volume)
        case .setSpatial(let enabled):
            setSpatialEnabled(enabled ?? !settings.spatialAudioEnabled)
        case .setMouse(let enabled):
            setMouseSoundsEnabled(enabled ?? !settings.mouseSoundsEnabled)
        }
    }

    public func isSoundEnabled() async -> Bool {
        settings.isEnabled
    }

    public func activeKeyboardPackID() async -> String? {
        settings.selectedKeyboardPackID
    }

    public func availableKeyboardPacks() async -> [SoundPackSummary] {
        await initialPackLoadTask?.value
        if keyboardPacks.isEmpty {
            await refreshSoundPacks()
        }
        return keyboardPacks
    }

    public func currentVolume() async -> Double {
        settings.masterVolume
    }
}
