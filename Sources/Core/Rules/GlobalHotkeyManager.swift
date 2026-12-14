import Carbon.HIToolbox
import Foundation

/// Errors thrown while registering a global Carbon keyboard shortcut.
public enum GlobalHotkeyError: Error, LocalizedError, Sendable {
    case handlerInstallationFailed(OSStatus)
    case registrationFailed(OSStatus)

    public var errorDescription: String? {
        switch self {
        case let .handlerInstallationFailed(status):
            return "Failed to install Carbon hotkey event handler (OSStatus \(status))."
        case let .registrationFailed(status):
            return "Failed to register global hotkey (OSStatus \(status)). The shortcut may already be in use."
        }
    }
}

/// Manages a single application-wide Carbon hotkey registration under Swift 6 concurrency.
@MainActor
public final class GlobalHotkeyManager {
    fileprivate nonisolated static let hotKeySignature: OSType = 0x4B534E44 // "KSND"

    private static var nextID: UInt32 = 1
    private static var activeHandlers: [UInt32: @MainActor @Sendable () -> Void] = [:]

    private final class Registration: @unchecked Sendable {
        let id: UInt32
        var hotKeyRef: EventHotKeyRef?
        var handlerRef: EventHandlerRef?

        init(id: UInt32, hotKeyRef: EventHotKeyRef?, handlerRef: EventHandlerRef?) {
            self.id = id
            self.hotKeyRef = hotKeyRef
            self.handlerRef = handlerRef
        }

        func teardown() {
            if let hotKeyRef {
                UnregisterEventHotKey(hotKeyRef)
                self.hotKeyRef = nil
            }
            if let handlerRef {
                RemoveEventHandler(handlerRef)
                self.handlerRef = nil
            }
        }
    }

    private var registration: Registration?

    public init() {}

    deinit {
        if let reg = registration {
            let id = reg.id
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    _ = GlobalHotkeyManager.activeHandlers.removeValue(forKey: id)
                }
                reg.teardown()
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        _ = GlobalHotkeyManager.activeHandlers.removeValue(forKey: id)
                    }
                    reg.teardown()
                }
            }
        }
    }

    /// Registers a global hotkey, replacing any previously active registration on this manager.
    public func register(
        _ binding: HotkeyBinding,
        handler: @escaping @MainActor @Sendable () -> Void
    ) throws {
        unregister()

        let id = Self.allocateID()
        Self.activeHandlers[id] = handler

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            globalHotKeyCarbonCallback,
            1,
            &eventSpec,
            nil,
            &handlerRef
        )
        guard installStatus == noErr, let installedHandler = handlerRef else {
            Self.activeHandlers.removeValue(forKey: id)
            throw GlobalHotkeyError.handlerInstallationFailed(installStatus)
        }

        let hotKeyID = EventHotKeyID(signature: Self.hotKeySignature, id: id)
        var hotKeyRef: EventHotKeyRef?
        let registerStatus = RegisterEventHotKey(
            binding.keyCode,
            binding.modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard registerStatus == noErr, let installedHotKey = hotKeyRef else {
            RemoveEventHandler(installedHandler)
            Self.activeHandlers.removeValue(forKey: id)
            throw GlobalHotkeyError.registrationFailed(registerStatus)
        }

        registration = Registration(
            id: id,
            hotKeyRef: installedHotKey,
            handlerRef: installedHandler
        )
    }

    /// Unregisters the active global hotkey and releases its Carbon event handler.
    public func unregister() {
        guard let reg = registration else { return }
        registration = nil
        Self.activeHandlers.removeValue(forKey: reg.id)
        reg.teardown()
    }

    private static func allocateID() -> UInt32 {
        let current = nextID
        nextID &+= 1
        if nextID == 0 {
            nextID = 1
        }
        return current
    }

    fileprivate static func invokeHandler(for id: UInt32) {
        activeHandlers[id]?()
    }
}

private func globalHotKeyCarbonCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr, hotKeyID.signature == GlobalHotkeyManager.hotKeySignature else {
        return OSStatus(eventNotHandledErr)
    }

    let targetID = hotKeyID.id
    if Thread.isMainThread {
        MainActor.assumeIsolated {
            GlobalHotkeyManager.invokeHandler(for: targetID)
        }
    } else {
        Task { @MainActor in
            GlobalHotkeyManager.invokeHandler(for: targetID)
        }
    }
    return noErr
}
