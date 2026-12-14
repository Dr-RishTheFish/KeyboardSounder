import AppKit
import KeyboardSounderCore
import Observation
import SwiftUI

/// Manages the menu bar `NSStatusItem`, `NSPopover`, dynamic icon styles
/// (`staticIcon`, `pulseOnType`, `wpmBadge`), and right-click context menu.
@MainActor
final class StatusBarController: NSObject {
    private let coordinator: AppCoordinator
    private let onOpenSettings: () -> Void
    private let onQuit: () -> Void

    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private var pulseResetTask: Task<Void, Never>?
    private var isPulsing = false
    private var isTornDown = false

    init(
        coordinator: AppCoordinator,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.onOpenSettings = onOpenSettings
        self.onQuit = onQuit
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()

        super.init()

        configurePopover()
        configureStatusButton()

        coordinator.onKeystrokePulse = { [weak self] in
            self?.triggerPulse()
        }
        coordinator.onStatusNeedsRefresh = { [weak self] in
            self?.updateStatusButtonAppearance()
        }

        updateStatusButtonAppearance()
        observeCoordinatorState()
    }

    func tearDown() {
        isTornDown = true
        pulseResetTask?.cancel()
        pulseResetTask = nil
        NSStatusBar.system.removeStatusItem(statusItem)
    }

    func showPopover() {
        guard let button = statusItem.button else { return }
        if !popover.isShown {
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    // MARK: - Setup

    private func configurePopover() {
        let rootView = MenuBarPopoverView(
            coordinator: coordinator,
            onOpenSettings: { [weak self] in
                self?.closePopover()
                self?.onOpenSettings()
            },
            onQuit: { [weak self] in
                self?.onQuit()
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        hostingController.sizingOptions = [.preferredContentSize]

        popover.contentViewController = hostingController
        popover.behavior = .transient
        popover.animates = true
    }

    private func configureStatusButton() {
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(handleStatusButtonAction(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    }

    // MARK: - Click Handling & Context Menu

    @objc
    private func handleStatusButtonAction(_ sender: NSStatusBarButton) {
        let currentEvent = NSApp.currentEvent
        let isRightClick = currentEvent?.type == .rightMouseUp
            || (currentEvent?.modifierFlags.contains(.control) ?? false)

        if isRightClick {
            closePopover()
            showContextMenu(from: sender)
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()

        let toggleItem = NSMenuItem(
            title: "Toggle Sound",
            action: #selector(handleToggleSound(_:)),
            keyEquivalent: ""
        )
        toggleItem.target = self
        toggleItem.state = coordinator.settings.isEnabled ? .on : .off
        menu.addItem(toggleItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(handleOpenSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "Quit",
            action: #selector(handleQuit(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        button.performClick(nil)
        statusItem.menu = nil
    }

    @objc
    private func handleToggleSound(_ sender: Any?) {
        coordinator.toggleEnabled()
    }

    @objc
    private func handleOpenSettings(_ sender: Any?) {
        onOpenSettings()
    }

    @objc
    private func handleQuit(_ sender: Any?) {
        onQuit()
    }

    // MARK: - Dynamic Icon & Pulse

    private func observeCoordinatorState() {
        withObservationTracking {
            _ = coordinator.settings.menuBarIconStyle
            _ = coordinator.activeMuteReasons
            _ = coordinator.statsSnapshot.currentWPM
            _ = coordinator.selectedKeyboardPack?.name
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else { return }
                self.updateStatusButtonAppearance()
                self.observeCoordinatorState()
            }
        }
    }

    private func triggerPulse() {
        guard coordinator.settings.menuBarIconStyle == .pulseOnType,
              !coordinator.isEffectivelyMuted else {
            return
        }

        isPulsing = true
        updateStatusButtonAppearance()

        pulseResetTask?.cancel()
        pulseResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(85))
            guard !Task.isCancelled, let self else { return }
            self.isPulsing = false
            self.updateStatusButtonAppearance()
        }
    }

    private func updateStatusButtonAppearance() {
        guard let button = statusItem.button else { return }

        let style = coordinator.settings.menuBarIconStyle
        let muted = coordinator.isEffectivelyMuted

        let symbolName: String
        let pointSize: CGFloat
        let weight: NSFont.Weight

        if muted {
            symbolName = "speaker.slash"
            pointSize = 13
            weight = .regular
        } else if style == .pulseOnType && isPulsing {
            symbolName = "keyboard.fill"
            pointSize = 14.5
            weight = .semibold
        } else {
            symbolName = "keyboard"
            pointSize = 13.5
            weight = .medium
        }

        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "KeyboardSounder")?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        button.image = image
        button.appearsDisabled = muted

        switch style {
        case .staticIcon, .pulseOnType:
            button.imagePosition = .imageOnly
            button.title = ""
        case .wpmBadge:
            if muted {
                button.imagePosition = .imageOnly
                button.title = ""
            } else {
                let wpm = Int(round(coordinator.statsSnapshot.currentWPM))
                button.imagePosition = .imageLeading
                button.title = " \(wpm) WPM"
            }
        }

        if muted {
            let reason = coordinator.primaryMuteReason?.displayLabel ?? "Paused"
            button.toolTip = "KeyboardSounder — \(reason)"
        } else if let packName = coordinator.selectedKeyboardPack?.name {
            button.toolTip = "KeyboardSounder — Active (\(packName))"
        } else {
            button.toolTip = "KeyboardSounder — Active"
        }
    }
}

/// Manages the foreground native Preferences/Settings window for KeyboardSounder.
@MainActor
final class SettingsWindowController: NSWindowController {
    private let coordinator: AppCoordinator

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator

        let hostingController = NSHostingController(rootView: SettingsWindowView(coordinator: coordinator))
        let window = NSWindow(contentViewController: hostingController)
        window.title = "KeyboardSounder Settings"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 680, height: 540))
        window.minSize = NSSize(width: 620, height: 460)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func showWindow(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }
}
