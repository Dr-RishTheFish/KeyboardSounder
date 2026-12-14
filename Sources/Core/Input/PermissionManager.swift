import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Privacy permission checks and System Settings deep links for Input Monitoring and Accessibility.
public final class PermissionManager: PermissionChecking, Sendable {
    private static let inputMonitoringURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
    )!
    private static let accessibilityURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    public init() {}

    public func hasInputMonitoringPermission() -> Bool {
        CGPreflightListenEventAccess()
    }

    @discardableResult
    public func requestInputMonitoringPermission() -> Bool {
        CGRequestListenEventAccess()
    }

    public func openInputMonitoringSettings() {
        NSWorkspace.shared.open(Self.inputMonitoringURL)
    }

    public func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    public func openAccessibilitySettings() {
        NSWorkspace.shared.open(Self.accessibilityURL)
    }
}
