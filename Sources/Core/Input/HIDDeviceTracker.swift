import Foundation
import IOKit.hid
import os

/// Tracks connected HID keyboards via `IOHIDManager` and monitors whether an external
/// (non-built-in) keyboard has recently produced keystrokes.
public final class HIDDeviceTracker: @unchecked Sendable {
    private final class CallbackContext: @unchecked Sendable {
        weak var tracker: HIDDeviceTracker?
        let manager: IOHIDManager
        private let cancelled = OSAllocatedUnfairLock(initialState: false)

        init(tracker: HIDDeviceTracker, manager: IOHIDManager) {
            self.tracker = tracker
            self.manager = manager
        }

        var isCancelled: Bool {
            cancelled.withLock { $0 }
        }

        func markCancelled() {
            cancelled.withLock { $0 = true }
        }
    }

    private struct UnmanagedContextBox: @unchecked Sendable {
        let pointer: UnsafeMutableRawPointer
    }

    private struct TrackerState: @unchecked Sendable {
        var callbackContext: CallbackContext?
        var onChange: (@Sendable ([ConnectedKeyboardInfo]) -> Void)?
        var cachedKeyboards: [ConnectedKeyboardInfo] = []
        var lastExternalKeyUptime: TimeInterval?
        var isRunning: Bool = false
    }

    private let queue = DispatchQueue(label: "com.keyboardsounder.hid-device-tracker", qos: .userInteractive)
    private let stateLock = OSAllocatedUnfairLock(initialState: TrackerState())

    public init() {}

    deinit {
        stop()
    }

    /// Starts observing keyboard plug/unplug events and external key activity.
    public func start(onChange: @escaping @Sendable ([ConnectedKeyboardInfo]) -> Void) {
        stop()

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        Self.configureKeyboardMatching(on: manager)

        let inputMatching: [String: Any] = [
            kIOHIDElementUsagePageKey: kHIDPage_KeyboardOrKeypad
        ]
        IOHIDManagerSetInputValueMatching(manager, inputMatching as CFDictionary)

        let context = CallbackContext(tracker: self, manager: manager)
        let box = UnmanagedContextBox(pointer: Unmanaged.passRetained(context).toOpaque())

        IOHIDManagerRegisterDeviceMatchingCallback(manager, Self.deviceChangedCallback, box.pointer)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, Self.deviceChangedCallback, box.pointer)
        IOHIDManagerRegisterInputValueCallback(manager, Self.inputValueCallback, box.pointer)

        IOHIDManagerSetDispatchQueue(manager, queue)
        IOHIDManagerSetCancelHandler(manager) {
            Unmanaged<CallbackContext>.fromOpaque(box.pointer).release()
        }

        // Open may return kIOReturnNotPermitted before Input Monitoring is granted;
        // device matching/removal callbacks still operate even when input capture is unavailable.
        _ = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

        let initialKeyboards = Self.extractKeyboards(from: manager)
        stateLock.withLock { state in
            state.callbackContext = context
            state.onChange = onChange
            state.cachedKeyboards = initialKeyboards
            state.isRunning = true
        }

        IOHIDManagerActivate(manager)

        queue.async { [weak self] in
            guard let self else { return }
            let callback = self.stateLock.withLock { $0.isRunning ? $0.onChange : nil }
            callback?(initialKeyboards)
        }
    }

    /// Stops observing HID keyboard events and releases the underlying `IOHIDManager`.
    public func stop() {
        let activeContext: CallbackContext? = stateLock.withLock { state in
            guard state.isRunning, let context = state.callbackContext else {
                state.isRunning = false
                state.onChange = nil
                state.callbackContext = nil
                return nil
            }
            state.isRunning = false
            state.onChange = nil
            state.callbackContext = nil
            return context
        }

        guard let activeContext else { return }
        activeContext.markCancelled()
        IOHIDManagerClose(activeContext.manager, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerCancel(activeContext.manager)
    }

    /// Returns currently connected HID keyboards/keypads.
    public func currentKeyboards() -> [ConnectedKeyboardInfo] {
        let runningSnapshot: [ConnectedKeyboardInfo]? = stateLock.withLock { state in
            state.isRunning ? state.cachedKeyboards : nil
        }
        if let runningSnapshot {
            return runningSnapshot
        }
        return Self.enumerateKeyboardsSnapshot()
    }

    /// Alias matching `connectedKeyboards()` naming in `InputCapturing`.
    public func connectedKeyboards() -> [ConnectedKeyboardInfo] {
        currentKeyboards()
    }

    /// Returns `true` if a non-built-in keyboard has sent a key event within `interval` seconds.
    public func isExternalKeyboardRecentlyActive(within interval: TimeInterval) -> Bool {
        guard interval > 0 else { return false }
        let lastUptime = stateLock.withLock { $0.lastExternalKeyUptime }
        guard let lastUptime else { return false }
        return (ProcessInfo.processInfo.systemUptime - lastUptime) <= interval
    }

    // MARK: - HID Helpers

    private static func configureKeyboardMatching(on manager: IOHIDManager) {
        let matching: [[String: Any]] = [
            [
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard
            ],
            [
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_Keypad
            ]
        ]
        IOHIDManagerSetDeviceMatchingMultiple(manager, matching as CFArray)
    }

    private static func enumerateKeyboardsSnapshot() -> [ConnectedKeyboardInfo] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        configureKeyboardMatching(on: manager)
        return extractKeyboards(from: manager)
    }

    private static func extractKeyboards(from manager: IOHIDManager) -> [ConnectedKeyboardInfo] {
        guard let rawDevices = IOHIDManagerCopyDevices(manager),
              let devices = rawDevices as? Set<IOHIDDevice> else {
            return []
        }

        var result: [ConnectedKeyboardInfo] = []
        var seenIDs: Set<String> = []
        result.reserveCapacity(devices.count)

        for device in devices {
            let info = keyboardInfo(for: device)
            var uniqueID = info.id
            if seenIDs.contains(uniqueID) {
                let ptr = UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque())
                uniqueID = "\(info.id)-\(ptr)"
            }
            seenIDs.insert(uniqueID)
            result.append(
                ConnectedKeyboardInfo(
                    id: uniqueID,
                    name: info.name,
                    transport: info.transport,
                    isBuiltIn: info.isBuiltIn
                )
            )
        }

        return result.sorted { lhs, rhs in
            if lhs.isBuiltIn != rhs.isBuiltIn {
                return lhs.isBuiltIn && !rhs.isBuiltIn
            }
            if lhs.name != rhs.name {
                return lhs.name < rhs.name
            }
            return lhs.id < rhs.id
        }
    }

    private static func keyboardInfo(for device: IOHIDDevice) -> ConnectedKeyboardInfo {
        let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (name?.isEmpty == false) ? name! : "Unknown Keyboard"

        let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTransport = (transport?.isEmpty == false) ? transport! : "Unknown"

        let isBuiltIn = isBuiltInDevice(device)

        let vendorID = (IOHIDDeviceGetProperty(device, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let productID = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let locationID = (IOHIDDeviceGetProperty(device, kIOHIDLocationIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let physicalID = IOHIDDeviceGetProperty(device, kIOHIDPhysicalDeviceUniqueIDKey as CFString) as? String
        let serial = IOHIDDeviceGetProperty(device, kIOHIDSerialNumberKey as CFString) as? String

        let idParts: [String] = [
            String(vendorID, radix: 16),
            String(productID, radix: 16),
            String(locationID, radix: 16),
            physicalID ?? serial ?? resolvedTransport,
            resolvedName
        ]

        return ConnectedKeyboardInfo(
            id: idParts.joined(separator: ":"),
            name: resolvedName,
            transport: resolvedTransport,
            isBuiltIn: isBuiltIn
        )
    }

    private static func isBuiltInDevice(_ device: IOHIDDevice) -> Bool {
        if let builtInBool = IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? Bool {
            return builtInBool
        }
        if let builtInNumber = IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? NSNumber {
            return builtInNumber.boolValue
        }
        return false
    }

    private func handleDevicesChanged(from context: CallbackContext) {
        guard !context.isCancelled else { return }
        let updated = Self.extractKeyboards(from: context.manager)

        let callback: (@Sendable ([ConnectedKeyboardInfo]) -> Void)? = stateLock.withLock { state in
            guard state.isRunning else { return nil }
            guard updated != state.cachedKeyboards else { return nil }
            state.cachedKeyboards = updated
            return state.onChange
        }

        callback?(updated)
    }

    private func handleInputValue(_ value: IOHIDValue, from context: CallbackContext) {
        guard !context.isCancelled else { return }

        let element = IOHIDValueGetElement(value)
        let usagePage = IOHIDElementGetUsagePage(element)
        guard usagePage == UInt32(kHIDPage_KeyboardOrKeypad) else { return }

        let usage = IOHIDElementGetUsage(element)
        // Standard HID Keyboard/Keypad key usages begin at 0x04 ('A') and exclude rollover/error codes (0x00..0x03).
        guard usage >= 0x04 && usage <= 0xE7 else { return }
        guard IOHIDValueGetIntegerValue(value) != 0 else { return }

        let device = IOHIDElementGetDevice(element)
        guard !Self.isBuiltInDevice(device) else { return }

        let now = ProcessInfo.processInfo.systemUptime
        stateLock.withLock { state in
            guard state.isRunning else { return }
            state.lastExternalKeyUptime = now
        }
    }

    // MARK: - C Callbacks

    private static let deviceChangedCallback: IOHIDDeviceCallback = { contextPtr, _, _, _ in
        guard let contextPtr else { return }
        let context = Unmanaged<CallbackContext>.fromOpaque(contextPtr).takeUnretainedValue()
        guard !context.isCancelled, let tracker = context.tracker else { return }
        tracker.handleDevicesChanged(from: context)
    }

    private static let inputValueCallback: IOHIDValueCallback = { contextPtr, _, _, value in
        guard let contextPtr else { return }
        let context = Unmanaged<CallbackContext>.fromOpaque(contextPtr).takeUnretainedValue()
        guard !context.isCancelled, let tracker = context.tracker else { return }
        tracker.handleInputValue(value, from: context)
    }
}
