import Carbon
import CoreGraphics
import Foundation
import os

/// Errors thrown when global input event capture cannot start.
public enum InputCaptureError: Error, LocalizedError, Sendable {
    case eventTapCreationFailed

    public var errorDescription: String? {
        switch self {
        case .eventTapCreationFailed:
            return "Unable to create global CGEvent tap. Check Input Monitoring permission."
        }
    }
}

/// Global keyboard and mouse event capture service backed by a listen-only `CGEvent` tap
/// running on a dedicated background `Thread` / `CFRunLoop`.
///
/// Privacy guarantee: never reads or stores typed characters; only key codes, categories,
/// coordinates, and monotonic timestamps for WPM calculation are observed.
public final class InputCaptureService: InputCapturing, @unchecked Sendable {
    private struct MouseButtonToken: Hashable, Sendable {
        let kind: MouseButtonKind
        let buttonNumber: Int64
    }

    private final class TapContext: @unchecked Sendable {
        weak var service: InputCaptureService?
        var eventTap: CFMachPort?
        var runLoopSource: CFRunLoopSource?
        var runLoop: CFRunLoop?
        private let stoppedFlag = OSAllocatedUnfairLock(initialState: false)

        init(service: InputCaptureService) {
            self.service = service
        }

        var isStopped: Bool {
            stoppedFlag.withLock { $0 }
        }

        func invalidateAndStop() {
            let shouldStop = stoppedFlag.withLock { flag -> Bool in
                if flag { return false }
                flag = true
                return true
            }
            guard shouldStop else { return }

            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            if let rl = runLoop, let source = runLoopSource {
                CFRunLoopRemoveSource(rl, source, .commonModes)
            }
            if let tap = eventTap {
                CFMachPortInvalidate(tap)
            }
            if let rl = runLoop {
                CFRunLoopStop(rl)
            }
        }
    }

    private final class StartupSignal: @unchecked Sendable {
        let semaphore = DispatchSemaphore(value: 0)
        private let lock = OSAllocatedUnfairLock<InputCaptureError?>(initialState: nil)

        func finish(error: InputCaptureError?) {
            lock.withLock { $0 = error }
            semaphore.signal()
        }

        var error: InputCaptureError? {
            lock.withLock { $0 }
        }
    }

    private struct CaptureState: @unchecked Sendable {
        var isRunning: Bool = false
        var keyRepeatSoundEnabled: Bool = false
        var onKeyEvent: (@Sendable (UInt16, KeyCategory, StrokePhase, KeyboardCoordinate) -> Void)?
        var onMouseEvent: (@Sendable (MouseButtonKind, StrokePhase) -> Void)?
        var onStatsUpdated: (@Sendable (TypingStatsSnapshot) -> Void)?
        var onKeyboardsChanged: (@Sendable ([ConnectedKeyboardInfo]) -> Void)?
        var tapContext: TapContext?

        var pressedKeyCodes: Set<UInt16> = []
        var pressedMouseButtons: Set<MouseButtonToken> = []
        var modifierTracker = ModifierStateTracker()

        var recentKeyTimestamps: [TimeInterval] = []
        var peakWPM: Double = 0
        var sessionKeystrokes: Int = 0
        var todayKeystrokes: Int = 0
        var totalKeystrokes: Int = 0
        var sessionMouseClicks: Int = 0
        var todayMouseClicks: Int = 0
        var totalMouseClicks: Int = 0
        var lastEventTimestamp: Date?
    }

    private static let wpmWindowSeconds: TimeInterval = 10.0
    private static let wpmMinimumWindowSeconds: TimeInterval = 3.0

    private let hidTracker: HIDDeviceTracker
    private let stateLock = OSAllocatedUnfairLock(initialState: CaptureState())

    public init(hidTracker: HIDDeviceTracker? = nil) {
        self.hidTracker = hidTracker ?? HIDDeviceTracker()
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        stateLock.withLock { $0.isRunning }
    }

    /// Enables or disables sound triggers for OS key-repeat events (`keyboardEventAutorepeat != 0`).
    public func setKeyRepeatSoundEnabled(_ enabled: Bool) {
        stateLock.withLock { state in
            state.keyRepeatSoundEnabled = enabled
        }
    }

    public func start(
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
    ) throws {
        stop()

        let initialFlags = CGEventSource.flagsState(.hidSystemState)
        let tapContext = TapContext(service: self)
        let startup = StartupSignal()

        stateLock.withLock { state in
            state.onKeyEvent = onKeyEvent
            state.onMouseEvent = onMouseEvent
            state.onStatsUpdated = onStatsUpdated
            state.onKeyboardsChanged = onKeyboardsChanged
            state.tapContext = tapContext
            state.pressedKeyCodes.removeAll()
            state.pressedMouseButtons.removeAll()
            state.modifierTracker.reset(initialFlags: initialFlags)
            state.isRunning = true
        }

        let thread = Thread { [weak self] in
            Self.runEventTapLoop(service: self, context: tapContext, startup: startup)
        }
        thread.name = "com.keyboardsounder.input-capture"
        thread.qualityOfService = .userInteractive
        thread.start()
        startup.semaphore.wait()

        if let error = startup.error {
            stateLock.withLock { state in
                state.isRunning = false
                state.onKeyEvent = nil
                state.onMouseEvent = nil
                state.onStatsUpdated = nil
                state.onKeyboardsChanged = nil
                state.tapContext = nil
            }
            throw error
        }

        hidTracker.start(onChange: onKeyboardsChanged)
    }

    public func stop() {
        let contextToStop: TapContext? = stateLock.withLock { state in
            let ctx = state.tapContext
            state.isRunning = false
            state.onKeyEvent = nil
            state.onMouseEvent = nil
            state.onStatsUpdated = nil
            state.onKeyboardsChanged = nil
            state.tapContext = nil
            state.pressedKeyCodes.removeAll()
            state.pressedMouseButtons.removeAll()
            state.modifierTracker.reset()
            return ctx
        }

        contextToStop?.invalidateAndStop()
        hidTracker.stop()
    }

    public func connectedKeyboards() -> [ConnectedKeyboardInfo] {
        hidTracker.currentKeyboards()
    }

    public func currentStats() -> TypingStatsSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        return stateLock.withLock { state in
            Self.makeSnapshot(state: &state, now: now)
        }
    }

    public func resetSessionStats() {
        stateLock.withLock { state in
            state.recentKeyTimestamps.removeAll()
            state.peakWPM = 0
            state.sessionKeystrokes = 0
            state.sessionMouseClicks = 0
        }
    }

    // MARK: - Event Tap RunLoop

    private static func runEventTapLoop(
        service: InputCaptureService?,
        context: TapContext,
        startup: StartupSignal
    ) {
        let eventMask: CGEventMask = [
            CGEventType.keyDown,
            .keyUp,
            .flagsChanged,
            .leftMouseDown,
            .leftMouseUp,
            .rightMouseDown,
            .rightMouseUp,
            .otherMouseDown,
            .otherMouseUp, .scrollWheel
        ].reduce(0) { $0 | (1 << $1.rawValue) }

        let userInfo = Unmanaged.passRetained(context).toOpaque()
        defer {
            context.invalidateAndStop()
            Unmanaged<TapContext>.fromOpaque(userInfo).release()
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: eventMask,
            callback: Self.eventTapCallback,
            userInfo: userInfo
        ) else {
            startup.finish(error: .eventTapCreationFailed)
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            startup.finish(error: .eventTapCreationFailed)
            return
        }

        let currentRunLoop = CFRunLoopGetCurrent()
        context.eventTap = tap
        context.runLoopSource = source
        context.runLoop = currentRunLoop

        CFRunLoopAddSource(currentRunLoop, source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        if context.isStopped || service == nil {
            startup.finish(error: nil)
            return
        }

        startup.finish(error: nil)
        CFRunLoopRun()
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let context = Unmanaged<TapContext>.fromOpaque(userInfo).takeUnretainedValue()

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if !context.isStopped, let tap = context.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        guard !context.isStopped, let service = context.service else {
            return Unmanaged.passUnretained(event)
        }

        if IsSecureEventInputEnabled() {
            service.clearPressedStateForSecureInput()
            return Unmanaged.passUnretained(event)
        }

        service.handleCGEvent(type: type, event: event)
        return Unmanaged.passUnretained(event)
    }

    // MARK: - Event Dispatch & Deduplication

    private func clearPressedStateForSecureInput() {
        stateLock.withLock { state in
            if !state.pressedKeyCodes.isEmpty {
                state.pressedKeyCodes.removeAll()
            }
            if !state.pressedMouseButtons.isEmpty {
                state.pressedMouseButtons.removeAll()
            }
            if !state.modifierTracker.pressedModifiers.isEmpty {
                state.modifierTracker.reset(initialFlags: CGEventSource.flagsState(.hidSystemState))
            }
        }
    }

    private func handleCGEvent(type: CGEventType, event: CGEvent) {
        switch type {
        case .keyDown:
            handleKeyDown(event)
        case .keyUp:
            handleKeyUp(event)
        case .flagsChanged:
            handleFlagsChanged(event)
        case .leftMouseDown:
            handleMouseEvent(button: .left, phase: .down, event: event)
        case .leftMouseUp:
            handleMouseEvent(button: .left, phase: .up, event: event)
        case .rightMouseDown:
            handleMouseEvent(button: .right, phase: .down, event: event)
        case .rightMouseUp:
            handleMouseEvent(button: .right, phase: .up, event: event)
        case .otherMouseDown, .otherMouseUp:
            let button: MouseButtonKind = switch event.getIntegerValueField(.mouseEventButtonNumber) {
            case 3: .button4
            case 4: .button5
            default: .other
            }
            handleMouseEvent(button: button, phase: type == .otherMouseDown ? .down : .up, event: event)
        case .scrollWheel:
            // Only discrete wheel ticks, excluding continuous trackpad and momentum gestures.
            guard event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0 else { return }
            let delta = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
            guard delta != 0 else { return }
            let button: MouseButtonKind = delta > 0 ? .wheelUp : .wheelDown
            let callback = stateLock.withLock { $0.onMouseEvent }
            callback?(button, .down)
            callback?(button, .up)
        default:
            break
        }
    }

    private func handleKeyDown(_ event: CGEvent) {
        let rawCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard rawCode >= 0 && rawCode <= Int64(UInt16.max) else { return }
        let keyCode = UInt16(rawCode)
        let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let (category, coordinate) = KeyboardLayoutMap.classify(keyCode: keyCode)

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowDate = Date()

        typealias DispatchPayload = (
            onKey: (@Sendable (UInt16, KeyCategory, StrokePhase, KeyboardCoordinate) -> Void)?,
            onStats: (@Sendable (TypingStatsSnapshot) -> Void)?,
            snapshot: TypingStatsSnapshot?
        )

        let payload: DispatchPayload? = stateLock.withLock { state in
            guard state.isRunning else { return nil }

            if isAutoRepeat {
                guard state.keyRepeatSoundEnabled else { return nil }
                return (state.onKeyEvent, nil, nil)
            }

            guard !state.pressedKeyCodes.contains(keyCode) else { return nil }
            state.pressedKeyCodes.insert(keyCode)

            state.sessionKeystrokes += 1
            state.todayKeystrokes += 1
            state.totalKeystrokes += 1
            state.lastEventTimestamp = nowDate

            if category != .modifier && category != .capslock {
                state.recentKeyTimestamps.append(nowUptime)
            }

            let snapshot = Self.makeSnapshot(state: &state, now: nowUptime)
            return (state.onKeyEvent, state.onStatsUpdated, snapshot)
        }

        guard let payload else { return }
        payload.onKey?(keyCode, category, .down, coordinate)
        if let snapshot = payload.snapshot {
            payload.onStats?(snapshot)
        }
    }

    private func handleKeyUp(_ event: CGEvent) {
        let rawCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard rawCode >= 0 && rawCode <= Int64(UInt16.max) else { return }
        let keyCode = UInt16(rawCode)

        let onKey: (@Sendable (UInt16, KeyCategory, StrokePhase, KeyboardCoordinate) -> Void)? = stateLock.withLock { state in
            guard state.isRunning else { return nil }
            guard state.pressedKeyCodes.remove(keyCode) != nil else { return nil }
            return state.onKeyEvent
        }

        guard let onKey else { return }
        let (category, coordinate) = KeyboardLayoutMap.classify(keyCode: keyCode)
        onKey(keyCode, category, .up, coordinate)
    }

    private func handleFlagsChanged(_ event: CGEvent) {
        let rawCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard rawCode >= 0 && rawCode <= Int64(UInt16.max) else { return }
        let keyCode = UInt16(rawCode)
        let flags = event.flags

        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowDate = Date()

        typealias DispatchPayload = (
            phase: StrokePhase,
            onKey: (@Sendable (UInt16, KeyCategory, StrokePhase, KeyboardCoordinate) -> Void)?,
            onStats: (@Sendable (TypingStatsSnapshot) -> Void)?,
            snapshot: TypingStatsSnapshot?
        )

        let payload: DispatchPayload? = stateLock.withLock { state in
            guard state.isRunning else { return nil }
            guard let phase = state.modifierTracker.processFlagsChanged(keyCode: keyCode, flags: flags) else {
                return nil
            }

            if phase == .down {
                state.sessionKeystrokes += 1
                state.todayKeystrokes += 1
                state.totalKeystrokes += 1
                state.lastEventTimestamp = nowDate
                let snapshot = Self.makeSnapshot(state: &state, now: nowUptime)
                return (phase, state.onKeyEvent, state.onStatsUpdated, snapshot)
            } else {
                return (phase, state.onKeyEvent, nil, nil)
            }
        }

        guard let payload else { return }
        let (category, coordinate) = KeyboardLayoutMap.classify(keyCode: keyCode)
        payload.onKey?(keyCode, category, payload.phase, coordinate)
        if let snapshot = payload.snapshot {
            payload.onStats?(snapshot)
        }
    }

    private func handleMouseEvent(button: MouseButtonKind, phase: StrokePhase, event: CGEvent) {
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        let token = MouseButtonToken(kind: button, buttonNumber: buttonNumber)
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowDate = Date()

        typealias DispatchPayload = (
            onMouse: (@Sendable (MouseButtonKind, StrokePhase) -> Void)?,
            onStats: (@Sendable (TypingStatsSnapshot) -> Void)?,
            snapshot: TypingStatsSnapshot?
        )

        let payload: DispatchPayload? = stateLock.withLock { state in
            guard state.isRunning else { return nil }

            switch phase {
            case .down:
                guard !state.pressedMouseButtons.contains(token) else { return nil }
                state.pressedMouseButtons.insert(token)
                state.sessionMouseClicks += 1
                state.todayMouseClicks += 1
                state.totalMouseClicks += 1
                state.lastEventTimestamp = nowDate
                let snapshot = Self.makeSnapshot(state: &state, now: nowUptime)
                return (state.onMouseEvent, state.onStatsUpdated, snapshot)

            case .up:
                guard state.pressedMouseButtons.remove(token) != nil else { return nil }
                return (state.onMouseEvent, nil, nil)
            }
        }

        guard let payload else { return }
        payload.onMouse?(button, phase)
        if let snapshot = payload.snapshot {
            payload.onStats?(snapshot)
        }
    }

    // MARK: - Rolling WPM

    private static func makeSnapshot(state: inout CaptureState, now: TimeInterval) -> TypingStatsSnapshot {
        state.recentKeyTimestamps.removeAll { (now - $0) > wpmWindowSeconds }

        let currentWPM: Double
        if state.recentKeyTimestamps.count >= 2, let oldest = state.recentKeyTimestamps.first {
            let elapsed = max(now - oldest, wpmMinimumWindowSeconds)
            let words = Double(state.recentKeyTimestamps.count) / 5.0
            currentWPM = (words / elapsed) * 60.0
        } else {
            currentWPM = 0
        }

        if currentWPM > state.peakWPM {
            state.peakWPM = currentWPM
        }

        return TypingStatsSnapshot(
            currentWPM: currentWPM,
            peakWPM: state.peakWPM,
            sessionKeystrokes: state.sessionKeystrokes,
            todayKeystrokes: state.todayKeystrokes,
            totalKeystrokes: state.totalKeystrokes,
            sessionMouseClicks: state.sessionMouseClicks,
            todayMouseClicks: state.todayMouseClicks,
            totalMouseClicks: state.totalMouseClicks,
            lastEventTimestamp: state.lastEventTimestamp
        )
    }
}
