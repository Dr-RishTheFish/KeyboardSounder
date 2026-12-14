import Carbon.HIToolbox
@testable import KeyboardSounderCore
import XCTest

final class AutomationAndURLTests: XCTestCase {
    private var suiteNames: [String] = []

    override func tearDown() {
        for suiteName in suiteNames {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }
        suiteNames.removeAll()
        super.tearDown()
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let name = "com.keyboardsounder.tests.\(UUID().uuidString)"
        suiteNames.append(name)
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    // MARK: - URLCommandHandler Tests

    func testURLCommandHandlerParseValidCommands() {
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://toggle")!), .toggle)
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "KEYBOARDSOUNDER://TOGGLE/")!), .toggle)
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://enable")!), .enable)
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://disable")!), .disable)

        XCTAssertEqual(
            URLCommandHandler.parse(URL(string: "keyboardsounder://pack/crystal_purple")!),
            .setPack("crystal_purple")
        )
        XCTAssertEqual(
            URLCommandHandler.parse(URL(string: "keyboardsounder://pack/My%20Switch")!),
            .setPack("My Switch")
        )

        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://volume/0")!), .setVolume(0.0))
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://volume/75")!), .setVolume(0.75))
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://volume/100")!), .setVolume(1.0))
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://volume/62.5")!), .setVolume(0.625))

        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://spatial/on")!), .setSpatial(true))
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://spatial/off")!), .setSpatial(false))
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://spatial/toggle")!), .setSpatial(nil))

        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://mouse/on")!), .setMouse(true))
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://mouse/off")!), .setMouse(false))
        XCTAssertEqual(URLCommandHandler.parse(URL(string: "keyboardsounder://mouse/toggle")!), .setMouse(nil))
    }

    func testURLCommandHandlerParseRejectsInvalidURLs() {
        let invalidURLs = [
            "https://toggle",
            "otherapp://pack/oreo",
            "keyboardsounder://",
            "keyboardsounder://unknown",
            "keyboardsounder://toggle/extra",
            "keyboardsounder://pack",
            "keyboardsounder://pack/",
            "keyboardsounder://pack/a/b",
            "keyboardsounder://volume",
            "keyboardsounder://volume/-1",
            "keyboardsounder://volume/101",
            "keyboardsounder://volume/abc",
            "keyboardsounder://volume/nan",
            "keyboardsounder://spatial",
            "keyboardsounder://spatial/maybe",
            "keyboardsounder://mouse",
            "keyboardsounder://mouse/invalid"
        ]

        for raw in invalidURLs {
            if let url = URL(string: raw) {
                XCTAssertNil(URLCommandHandler.parse(url), "Expected nil for \(raw)")
            }
        }
    }

    @MainActor
    func testURLCommandHandlerAndIntentsDispatchThroughRouter() async {
        let dispatcher = MockCommandDispatcher()
        AppCommandRouter.shared.handler = dispatcher
        defer { AppCommandRouter.shared.handler = nil }

        let handledValid = await URLCommandHandler.handle(URL(string: "keyboardsounder://volume/80")!)
        let handledPack = await URLCommandHandler.handle(URL(string: "keyboardsounder://pack/oreo")!)
        let handledInvalid = await URLCommandHandler.handle(URL(string: "keyboardsounder://bad/cmd")!)

        XCTAssertTrue(handledValid)
        XCTAssertTrue(handledPack)
        XCTAssertFalse(handledInvalid)
        XCTAssertEqual(dispatcher.actions, [.setVolume(0.8), .setPack("oreo")])

        _ = try? await ToggleKeyboardSoundIntent().perform()
        _ = try? await SetSoundVolumeIntent(volumePercent: 45).perform()
        _ = try? await ToggleSpatialAudioIntent().perform()
        _ = try? await ToggleMouseSoundsIntent().perform()
        _ = try? await SetKeyboardSwitchIntent(
            switchPack: SwitchAppEntity(id: "mx_blue", name: "Clicky Blue", subtitle: "Clicky")
        ).perform()

        XCTAssertEqual(
            Array(dispatcher.actions.dropFirst(2)),
            [.toggle, .setVolume(0.45), .setSpatial(nil), .setMouse(nil), .setPack("mx_blue")]
        )

        let queryMatches = try? await SwitchEntityQuery().entities(matching: "oreo")
        XCTAssertEqual(queryMatches?.map(\.id), ["oreo"])
    }

    // MARK: - AutomationRuleEngine Tests

    @MainActor
    func testEvaluateReasonsPureLogic() {
        XCTAssertTrue(
            AutomationRuleEngine.evaluateReasons(isManuallyEnabled: true).isEmpty
        )

        XCTAssertEqual(
            AutomationRuleEngine.evaluateReasons(isManuallyEnabled: false),
            [.manualOff]
        )

        XCTAssertEqual(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: true,
                pauseOnSleep: true,
                isSystemSleeping: true
            ),
            [.sleeping]
        )

        XCTAssertTrue(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: true,
                pauseOnSleep: false,
                isSystemSleeping: true
            ).isEmpty
        )

        XCTAssertEqual(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: true,
                muteWhenMicActive: true,
                isMicrophoneActive: true
            ),
            [.activeMicrophone]
        )

        XCTAssertEqual(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: true,
                requireHeadphones: true,
                isHeadphonesOrExternalActive: false
            ),
            [.headphonesRequired]
        )

        XCTAssertTrue(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: true,
                requireHeadphones: true,
                isHeadphonesOrExternalActive: true
            ).isEmpty
        )

        XCTAssertEqual(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: true,
                muteOnExternalKeyboard: true,
                isExternalKeyboardActive: true
            ),
            [.externalKeyboard]
        )

        XCTAssertEqual(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: true,
                excludedBundleIdentifiers: ["us.zoom.xos"],
                frontmostBundleIdentifier: "us.zoom.xos"
            ),
            [.excludedApp]
        )

        XCTAssertEqual(
            AutomationRuleEngine.evaluateReasons(
                isManuallyEnabled: false,
                pauseOnSleep: true,
                isSystemSleeping: true,
                muteWhenMicActive: true,
                isMicrophoneActive: true,
                requireHeadphones: true,
                isHeadphonesOrExternalActive: false,
                muteOnExternalKeyboard: true,
                isExternalKeyboardActive: true,
                excludedBundleIdentifiers: ["com.apple.Terminal"],
                frontmostBundleIdentifier: "com.apple.Terminal"
            ),
            Set(MuteReason.allCases)
        )
    }

    @MainActor
    func testAutomationRuleEngineStatefulMonitoring() {
        let devices = MockAudioDeviceService()
        let extFlag = AtomicBoolBox(false)
        let engine = AutomationRuleEngine(
            audioDevices: devices,
            isExternalKeyboardRecentlyActive: { extFlag.get() }
        )
        var frontmostID = "com.apple.TextEdit"
        engine.frontmostBundleIdentifierProvider = { frontmostID }

        var observedReasons: [Set<MuteReason>] = []
        engine.startObserving(
            onMuteReasonsChanged: { observedReasons.append($0) },
            onHotkeyTriggered: {}
        )
        defer { engine.stopObserving() }

        XCTAssertEqual(observedReasons.last, [])
        XCTAssertFalse(engine.isEffectivelyMuted)

        devices.setMicrophoneActive(true)
        devices.emitChange()
        engine.refreshConditions()
        XCTAssertTrue(engine.activeMuteReasons.contains(.activeMicrophone))
        XCTAssertTrue(engine.isEffectivelyMuted)

        engine.setMuteWhenMicActive(false)
        XCTAssertFalse(engine.activeMuteReasons.contains(.activeMicrophone))

        engine.setRequireHeadphones(true)
        XCTAssertTrue(engine.activeMuteReasons.contains(.headphonesRequired))
        devices.setHeadphonesActive(true)
        engine.refreshConditions()
        XCTAssertFalse(engine.activeMuteReasons.contains(.headphonesRequired))

        extFlag.set(true)
        engine.setMuteOnExternalKeyboard(true)
        XCTAssertTrue(engine.activeMuteReasons.contains(.externalKeyboard))

        engine.setExcludedBundleIdentifiers(["us.zoom.xos"])
        frontmostID = "us.zoom.xos"
        engine.refreshConditions()
        XCTAssertTrue(engine.activeMuteReasons.contains(.excludedApp))

        engine.setSystemSleepingForTesting(true)
        XCTAssertTrue(engine.activeMuteReasons.contains(.sleeping))
        engine.setPauseOnSleep(false)
        XCTAssertFalse(engine.activeMuteReasons.contains(.sleeping))

        engine.setManualEnabled(false)
        XCTAssertTrue(engine.activeMuteReasons.contains(.manualOff))

        let hotkeyManager = GlobalHotkeyManager()
        hotkeyManager.unregister()
        XCTAssertNoThrow(try engine.updateGlobalHotkey(nil))
    }

    // MARK: - AppSettings Tests

    @MainActor
    func testAppSettingsDefaultsAndIsolatedPersistence() {
        let defaults = makeIsolatedDefaults()
        let settings = AppSettings(defaults: defaults)

        XCTAssertTrue(settings.isEnabled)
        XCTAssertEqual(settings.selectedKeyboardPackID, "crystal_purple")
        XCTAssertEqual(settings.selectedMousePackID, "omron_d2f")
        XCTAssertEqual(settings.masterVolume, 0.75, accuracy: 0.0001)
        XCTAssertEqual(settings.keyUpVolumeRatio, 0.75, accuracy: 0.0001)
        XCTAssertEqual(settings.pitchJitter, 0.035, accuracy: 0.0001)
        XCTAssertEqual(settings.toneX, 0.0, accuracy: 0.0001)
        XCTAssertEqual(settings.toneY, 0.0, accuracy: 0.0001)
        XCTAssertTrue(settings.spatialAudioEnabled)
        XCTAssertEqual(settings.spatialWidth, 0.75, accuracy: 0.0001)
        XCTAssertFalse(settings.mouseSoundsEnabled)
        XCTAssertFalse(settings.keyRepeatSoundEnabled)
        XCTAssertFalse(settings.requireHeadphones)
        XCTAssertTrue(settings.muteWhenMicActive)
        XCTAssertFalse(settings.muteOnExternalKeyboard)
        XCTAssertTrue(settings.pauseOnSleep)
        XCTAssertTrue(settings.excludedBundleIdentifiers.isEmpty)
        XCTAssertNil(settings.selectedOutputDeviceUID)
        XCTAssertEqual(settings.hotkeyBinding, .default)
        XCTAssertEqual(settings.menuBarIconStyle, .pulseOnType)

        let customHotkey = HotkeyBinding(
            keyCode: 0x24,
            modifiers: UInt32(cmdKey | optionKey),
            displayString: "⌘⌥↩"
        )
        settings.isEnabled = false
        settings.selectedKeyboardPackID = "oreo"
        settings.selectedMousePackID = "kailh_gm8"
        settings.masterVolume = 1.4 // clamps to 1.0
        settings.keyUpVolumeRatio = 0.4
        settings.pitchJitter = 0.08
        settings.toneX = -1.5 // clamps to -1.0
        settings.toneY = 0.6
        settings.spatialAudioEnabled = false
        settings.spatialWidth = 0.25
        settings.mouseSoundsEnabled = true
        settings.keyRepeatSoundEnabled = true
        settings.requireHeadphones = true
        settings.muteWhenMicActive = false
        settings.muteOnExternalKeyboard = true
        settings.pauseOnSleep = false
        settings.excludedBundleIdentifiers = ["com.apple.Terminal", "us.zoom.xos"]
        settings.selectedOutputDeviceUID = "BuiltInHeadphoneOutput"
        settings.hotkeyBinding = customHotkey
        settings.menuBarIconStyle = .wpmBadge

        let reloaded = AppSettings(defaults: defaults)
        XCTAssertFalse(reloaded.isEnabled)
        XCTAssertEqual(reloaded.selectedKeyboardPackID, "oreo")
        XCTAssertEqual(reloaded.selectedMousePackID, "kailh_gm8")
        XCTAssertEqual(reloaded.masterVolume, 1.0, accuracy: 0.0001)
        XCTAssertEqual(reloaded.keyUpVolumeRatio, 0.4, accuracy: 0.0001)
        XCTAssertEqual(reloaded.pitchJitter, 0.08, accuracy: 0.0001)
        XCTAssertEqual(reloaded.toneX, -1.0, accuracy: 0.0001)
        XCTAssertEqual(reloaded.toneY, 0.6, accuracy: 0.0001)
        XCTAssertFalse(reloaded.spatialAudioEnabled)
        XCTAssertEqual(reloaded.spatialWidth, 0.25, accuracy: 0.0001)
        XCTAssertTrue(reloaded.mouseSoundsEnabled)
        XCTAssertTrue(reloaded.keyRepeatSoundEnabled)
        XCTAssertTrue(reloaded.requireHeadphones)
        XCTAssertFalse(reloaded.muteWhenMicActive)
        XCTAssertTrue(reloaded.muteOnExternalKeyboard)
        XCTAssertFalse(reloaded.pauseOnSleep)
        XCTAssertEqual(reloaded.excludedBundleIdentifiers, ["com.apple.Terminal", "us.zoom.xos"])
        XCTAssertEqual(reloaded.selectedOutputDeviceUID, "BuiltInHeadphoneOutput")
        XCTAssertEqual(reloaded.hotkeyBinding, customHotkey)
        XCTAssertEqual(reloaded.menuBarIconStyle, .wpmBadge)

        reloaded.resetToDefaults()
        XCTAssertTrue(reloaded.isEnabled)
        XCTAssertNil(reloaded.selectedOutputDeviceUID)
        XCTAssertEqual(reloaded.masterVolume, 0.75, accuracy: 0.0001)
    }

    // MARK: - TypingStatsStore Tests

    func testTypingStatsStorePersistenceAndMidnightRollover() {
        let defaults = makeIsolatedDefaults()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let dayOne = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 23, minute: 50))!
        let dayTwo = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 0, minute: 5))!
        let clock = MutableDateBox(dayOne)

        let store = TypingStatsStore(defaults: defaults, calendar: calendar) {
            clock.get()
        }

        store.recordKeystroke(packID: "crystal_purple")
        store.recordKeystroke(packID: "crystal_purple")
        store.recordKeystroke(packID: "oreo")
        store.recordMouseClick()
        store.updateWPM(current: 82.0, peak: 95.0)
        store.updateWPM(current: 64.0, peak: 70.0) // peak should not regress

        let dayOneSnap = store.snapshot()
        XCTAssertEqual(dayOneSnap.sessionKeystrokes, 3)
        XCTAssertEqual(dayOneSnap.todayKeystrokes, 3)
        XCTAssertEqual(dayOneSnap.totalKeystrokes, 3)
        XCTAssertEqual(dayOneSnap.sessionMouseClicks, 1)
        XCTAssertEqual(dayOneSnap.todayMouseClicks, 1)
        XCTAssertEqual(dayOneSnap.totalMouseClicks, 1)
        XCTAssertEqual(dayOneSnap.currentWPM, 64.0, accuracy: 0.001)
        XCTAssertEqual(dayOneSnap.peakWPM, 95.0, accuracy: 0.001)
        XCTAssertEqual(store.switchUsage(), ["crystal_purple": 2, "oreo": 1])

        // Advance past midnight: today counters reset while all-time and switch usage remain.
        clock.set(dayTwo)
        let rolledSnap = store.snapshot()
        XCTAssertEqual(rolledSnap.todayKeystrokes, 0)
        XCTAssertEqual(rolledSnap.todayMouseClicks, 0)
        XCTAssertEqual(rolledSnap.totalKeystrokes, 3)
        XCTAssertEqual(rolledSnap.totalMouseClicks, 1)
        XCTAssertEqual(rolledSnap.peakWPM, 95.0, accuracy: 0.001)

        store.recordKeystroke(packID: "oreo")
        store.recordMouseClick()

        // Reload on day two from UserDefaults.
        let reloaded = TypingStatsStore(defaults: defaults, calendar: calendar) {
            clock.get()
        }
        let reloadedSnap = reloaded.snapshot()
        XCTAssertEqual(reloadedSnap.todayKeystrokes, 1)
        XCTAssertEqual(reloadedSnap.totalKeystrokes, 4)
        XCTAssertEqual(reloadedSnap.todayMouseClicks, 1)
        XCTAssertEqual(reloadedSnap.totalMouseClicks, 2)
        XCTAssertEqual(reloaded.switchUsage(), ["crystal_purple": 2, "oreo": 2])

        reloaded.resetAll()
        let cleared = reloaded.snapshot()
        XCTAssertEqual(cleared.todayKeystrokes, 0)
        XCTAssertEqual(cleared.totalKeystrokes, 0)
        XCTAssertEqual(cleared.todayMouseClicks, 0)
        XCTAssertEqual(cleared.totalMouseClicks, 0)
        XCTAssertEqual(cleared.peakWPM, 0.0, accuracy: 0.001)
        XCTAssertEqual(cleared.currentWPM, 0.0, accuracy: 0.001)
        XCTAssertTrue(reloaded.switchUsage().isEmpty)
    }

    func testTypingStatsStoreThreadSafety() {
        let defaults = makeIsolatedDefaults()
        let store = TypingStatsStore(defaults: defaults)

        DispatchQueue.concurrentPerform(iterations: 200) { index in
            store.recordKeystroke(packID: index.isMultiple(of: 2) ? "crystal_purple" : "nk_cream")
            if index.isMultiple(of: 4) {
                store.recordMouseClick()
            }
            store.updateWPM(current: Double(40 + (index % 50)), peak: 90.0)
        }

        let snap = store.snapshot()
        XCTAssertEqual(snap.sessionKeystrokes, 200)
        XCTAssertEqual(snap.todayKeystrokes, 200)
        XCTAssertEqual(snap.totalKeystrokes, 200)
        XCTAssertEqual(snap.todayMouseClicks, 50)
        XCTAssertEqual(snap.totalMouseClicks, 50)
        XCTAssertEqual(store.switchUsage()["crystal_purple"], 100)
        XCTAssertEqual(store.switchUsage()["nk_cream"], 100)
        XCTAssertEqual(snap.peakWPM, 90.0, accuracy: 0.001)
    }
}

// MARK: - Test Doubles

private final class AtomicBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ value: Bool) {
        self.value = value
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private final class MutableDateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) {
        self.value = value
    }

    func get() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ newValue: Date) {
        lock.lock()
        value = newValue
        lock.unlock()
    }
}

private final class MockAudioDeviceService: AudioDeviceManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var micActive = false
    private var headphonesActive = false
    private var onChange: (@Sendable () -> Void)?

    func setMicrophoneActive(_ active: Bool) {
        lock.lock()
        micActive = active
        lock.unlock()
    }

    func setHeadphonesActive(_ active: Bool) {
        lock.lock()
        headphonesActive = active
        lock.unlock()
    }

    func emitChange() {
        lock.lock()
        let callback = onChange
        lock.unlock()
        callback?()
    }

    func outputDevices() -> [AudioOutputDevice] { [] }
    func defaultOutputDevice() -> AudioOutputDevice? { nil }

    func isHeadphonesOrExternalActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return headphonesActive
    }

    func isMicrophoneActive() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return micActive
    }

    func startMonitoring(onChange: @escaping @Sendable () -> Void) {
        lock.lock()
        self.onChange = onChange
        lock.unlock()
    }

    func stopMonitoring() {
        lock.lock()
        onChange = nil
        lock.unlock()
    }
}

@MainActor
private final class MockCommandDispatcher: AppCommandDispatching {
    var actions: [AppURLAction] = []

    func handle(_ action: AppURLAction) async {
        actions.append(action)
    }

    func isSoundEnabled() async -> Bool { true }
    func activeKeyboardPackID() async -> String? { "crystal_purple" }

    func availableKeyboardPacks() async -> [SoundPackSummary] {
        [
            SoundPackSummary(
                id: "crystal_purple",
                name: "Crystal Purple",
                subtitle: "Tactile • Crisp",
                accentHex: "#9B6BFF",
                isBuiltIn: true
            ),
            SoundPackSummary(
                id: "oreo",
                name: "Oreo",
                subtitle: "Tactile • Deep Thock",
                accentHex: "#D4D4D8",
                isBuiltIn: true
            )
        ]
    }

    func currentVolume() async -> Double { 0.75 }
}
