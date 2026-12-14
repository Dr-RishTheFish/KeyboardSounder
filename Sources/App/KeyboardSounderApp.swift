import AppKit
import Carbon.HIToolbox
import KeyboardSounderCore
import OSLog

@main
@MainActor
enum KeyboardSounderApp {
    private static let appDelegate = AppDelegate()

    static func main() {
        let application = NSApplication.shared
        application.delegate = appDelegate
        withExtendedLifetime(appDelegate) {
            _ = NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let logger = Logger(subsystem: "com.keyboardsounder.app", category: "AppDelegate")
    private let coordinator = AppCoordinator()
    private var statusBarController: StatusBarController?
    private var settingsWindowController: SettingsWindowController?
    private var pendingURLs: [URL] = []
    private var hasFinishedLaunching = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
        configureMainMenu()

        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

        let settingsController = SettingsWindowController(coordinator: coordinator)
        self.settingsWindowController = settingsController

        if !isRunningTests {
            let statusController = StatusBarController(
                coordinator: coordinator,
                onOpenSettings: { [weak settingsController] in
                    settingsController?.showWindow(nil)
                },
                onQuit: {
                    NSApplication.shared.terminate(nil)
                }
            )
            self.statusBarController = statusController
        }

        coordinator.start(enableInputCapture: !isRunningTests)
        hasFinishedLaunching = true

        if !pendingURLs.isEmpty {
            let queued = pendingURLs
            pendingURLs.removeAll()
            for url in queued {
                dispatchIncomingURL(url)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSAppleEventManager.shared().removeEventHandler(
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )
        coordinator.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            statusBarController?.showPopover()
        }
        return true
    }

    @objc
    private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let rawURL = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: rawURL) else {
            logger.warning("Ignoring kAEGetURL event without valid URL string")
            return
        }

        if !hasFinishedLaunching {
            pendingURLs.append(url)
            return
        }

        dispatchIncomingURL(url)
    }

    private func dispatchIncomingURL(_ url: URL) {
        Task { @MainActor [weak self] in
            let handled = await URLCommandHandler.handle(url)
            if !handled {
                self?.logger.notice("Unhandled URL command: \(url.absoluteString, privacy: .public)")
            }
        }
    }

    @objc
    private func openSettingsFromMenu(_ sender: Any?) {
        settingsWindowController?.showWindow(nil)
    }

    private func configureMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let settingsItem = NSMenuItem(
            title: "Settings…",
            action: #selector(openSettingsFromMenu(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            NSMenuItem(
                title: "Quit KeyboardSounder",
                action: #selector(NSApplication.terminate(_:)),
                keyEquivalent: "q"
            )
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
    }
}
