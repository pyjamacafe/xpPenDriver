import SwiftUI
import AppKit
import DecoMiniCore

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var viewModel: DriverViewModel?

    func show(viewModel: DriverViewModel, tab: SettingsTab? = nil) {
        self.viewModel = viewModel
        if let tab {
            viewModel.selectedTab = tab
        }

        if let existing = window {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            NSApp.setActivationPolicy(.regular)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            viewModel.setSettingsWindowVisible(true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView(viewModel: viewModel))
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "DecoMiniDriver Settings"
        win.titlebarAppearsTransparent = true
        win.toolbarStyle = .unified
        win.minSize = NSSize(width: 840, height: 600)
        win.contentViewController = hosting
        win.center()
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("DecoMiniDriverSettingsWindow")
        win.delegate = self

        self.window = win
        NSApp.setActivationPolicy(.regular)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        viewModel.setSettingsWindowVisible(true)
    }

    func bringToFront() {
        guard let existing = window else { return }
        if existing.isMiniaturized {
            existing.deminiaturize(nil)
        }
        NSApp.setActivationPolicy(.regular)
        existing.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        viewModel?.setSettingsWindowVisible(false)
        // Return cleanly to background accessory mode when the settings window closes.
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    private static let openSettingsNotification = Notification.Name("com.decominidriver.app.openSettings")

    let viewModel = DriverViewModel(autoStart: false)
    let settingsController = SettingsWindowController()

    private var isPrimaryInstance = false
    private var openSettingsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Single-instance guard: if another instance is already running, focus its Settings window and exit.
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first { $0.processIdentifier != currentPID && !$0.isTerminated }
            if let existing {
                DistributedNotificationCenter.default().postNotificationName(
                    Self.openSettingsNotification,
                    object: bundleID,
                    userInfo: nil,
                    deliverImmediately: true
                )
                existing.activate()
                NSApp.terminate(nil)
                return
            }

            openSettingsObserver = DistributedNotificationCenter.default().addObserver(
                forName: Self.openSettingsNotification,
                object: bundleID,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.openSettings(tab: nil)
                }
            }
        }

        isPrimaryInstance = true
        // Run as a background accessory app until Settings is opened.
        NSApp.setActivationPolicy(.accessory)
        viewModel.start()

        let forceOpen = CommandLine.arguments.contains("--open-settings")
        let forceBackground = CommandLine.arguments.contains("--background")
        let shouldShowForHiddenIcon = !forceBackground && !viewModel.config.showMenuBarIcon && !Self.wasLaunchedAsLoginItem()

        if forceOpen || shouldShowForHiddenIcon {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                self?.openSettings(tab: nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard isPrimaryInstance else { return false }
        if !flag {
            openSettings(tab: nil)
        } else {
            settingsController.bringToFront()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let openSettingsObserver {
            DistributedNotificationCenter.default().removeObserver(openSettingsObserver)
            self.openSettingsObserver = nil
        }
        if isPrimaryInstance {
            viewModel.shutdown()
        }
    }

    func openSettings(tab: SettingsTab?) {
        settingsController.show(viewModel: viewModel, tab: tab)
    }

    private static func wasLaunchedAsLoginItem() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == AEEventID(kAEOpenApplication) else {
            return false
        }
        return event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == DescType(keyAELaunchedAsLogInItem)
    }
}

@main
struct DecoMiniDriverApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra(isInserted: menuBarInsertedBinding) {
            MenuBarView(viewModel: appDelegate.viewModel) { tab in
                appDelegate.openSettings(tab: tab)
            }
            .onAppear {
                appDelegate.viewModel.refreshSystemChecks()
            }
        } label: {
            Image(systemName: appDelegate.viewModel.menuBarSymbolName)
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    appDelegate.openSettings(tab: .overview)
                    appDelegate.viewModel.updateManager.checkForUpdates(userInitiated: true)
                }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appDelegate.openSettings(tab: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }

    private var menuBarInsertedBinding: Binding<Bool> {
        let vm = appDelegate.viewModel
        // Read during body evaluation so Observation tracks changes to showMenuBarIcon.
        _ = vm.config.showMenuBarIcon
        return Binding(
            get: { vm.config.showMenuBarIcon },
            set: { vm.updateShowMenuBarIcon($0) }
        )
    }
}
