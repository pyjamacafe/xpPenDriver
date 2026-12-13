import Foundation
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import DecoMiniCore

enum SettingsTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case areaMapping = "Area & Mapping"
    case penPressure = "Pen & Pressure"
    case expressKeys = "Express Keys"
    case profiles = "Profiles"
    case diagnostics = "Diagnostics"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.bottom.50percent"
        case .areaMapping: return "rectangle.dashed.badge.record"
        case .penPressure: return "pencil.tip.crop.circle"
        case .expressKeys: return "keyboard"
        case .profiles: return "square.stack.3d.up"
        case .diagnostics: return "waveform.path.ecg"
        }
    }
}

@MainActor
@Observable
final class DriverViewModel {
    let configStore: ConfigStore
    let engine: DriverEngine
    let updateManager = UpdateManager()

    var config: DriverConfig
    var selectedTab: SettingsTab = .overview
    var editingProfileID: UUID
    var frontmostBundleID: String?
    var frontmostAppName: String?

    var displays: [DisplayDescriptor] = []
    var telemetry = LiveTelemetrySnapshot()
    var packetLog: [RawPacketLogEntry] = []
    var packetCaptureEnabled: Bool = false {
        didSet {
            engine.setPacketCaptureEnabled(packetCaptureEnabled)
        }
    }

    var permissions = PermissionManager.currentStatus()
    var awaitingInputMonitoringRelaunch: Bool = false
    var conflicts: [ConflictingDriver] = []
    var configBannerMessage: String?
    var configBannerIsError: Bool = false
    var launchAtLoginEnabled: Bool = false
    var launchAtLoginAvailable: Bool = false

    private var telemetryTimer: Timer?
    private var slowPollTimer: Timer?
    private var slowPollTickCount: Int = 0
    private var pendingSaveTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var screenObserver: NSObjectProtocol?
    private var isSettingsWindowVisible = false
    private var hasStarted = false

    init(configStore: ConfigStore = ConfigStore(), autoStart: Bool = true) {
        self.configStore = configStore
        let loaded = configStore.loadOrCreate()
        self.config = loaded.config
        self.editingProfileID = loaded.config.activeProfileID
        if let err = loaded.error {
            self.configBannerMessage = err
            self.configBannerIsError = true
        }

        let initialDisplays = DisplayManager.currentDisplays()
        self.displays = initialDisplays
        self.engine = DriverEngine(initialConfig: loaded.config, initialDisplays: initialDisplays)
        self.engine.updateDoubleClickInterval(NSEvent.doubleClickInterval)

        self.frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        self.frontmostAppName = NSWorkspace.shared.frontmostApplication?.localizedName
        self.conflicts = ConflictDetector.detectRunningConflicts()

        refreshLaunchAtLoginState()
        configureCallbacks()
        syncConfigToEngine()

        if autoStart {
            start()
        }
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        startObservers()
        startTimers()
        syncConfigToEngine()

        // Start HID monitoring immediately.
        engine.start()

        // Watch config.json for external edits (VS Code, vim, scripts, etc.).
        configStore.startWatching { [weak self] reloaded in
            Task { @MainActor [weak self] in
                self?.applyExternallyReloadedConfig(reloaded)
            }
        }

        // Wire native GitHub Releases self-updater callbacks and check quietly after startup settles.
        updateManager.onBeforeQuit = { [weak self] in
            self?.shutdown()
        }
        updateManager.onResumeAfterCancel = { [weak self] in
            self?.start()
        }
        updateManager.evaluatePostUpdatePermissions(permissions: permissions)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.updateManager.checkForUpdatesInBackgroundIfNeeded()
        }
    }

    func shutdown() {
        guard hasStarted else { return }
        hasStarted = false
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        slowPollTimer?.invalidate()
        slowPollTimer = nil
        pendingSaveTask?.cancel()
        saveConfigImmediately()
        configStore.stopWatching()
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers {
            nc.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        engine.stop()
    }

    func setSettingsWindowVisible(_ visible: Bool) {
        isSettingsWindowVisible = visible
        restartTelemetryTimer()
        if !visible && packetCaptureEnabled {
            packetCaptureEnabled = false
        }
        if visible {
            refreshSystemChecks()
        }
    }

    // MARK: - Computed Properties

    var currentSpec: DeviceSpec {
        telemetry.connectedDevice?.spec ?? .decoMini7V2
    }

    var activeRuntimeProfile: TabletProfile {
        config.activeProfile(forFrontmostBundleID: frontmostBundleID)
    }

    var isAutoSwitchedProfile: Bool {
        config.autoSwitchProfiles && activeRuntimeProfile.id != config.activeProfileID
    }

    var editingProfileIndex: Int {
        if let idx = config.profiles.firstIndex(where: { $0.id == editingProfileID }) {
            return idx
        }
        if let idx = config.profiles.firstIndex(where: { $0.id == config.activeProfileID }) {
            return idx
        }
        return 0
    }

    var editingProfile: TabletProfile {
        get {
            config.profiles[editingProfileIndex]
        }
        set {
            let idx = editingProfileIndex
            config.profiles[idx] = newValue
            didMutateConfig()
        }
    }

    var inputMonitoringState: InputMonitoringState {
        permissions.inputMonitoringState(
            hasReceivedInputPackets: telemetry.hasReceivedInputPackets,
            hidAccessDenied: telemetry.hidAccessDenied
        )
    }

    var showPermissionAttentionBanner: Bool {
        permissions.needsAttentionBanner(
            hasReceivedInputPackets: telemetry.hasReceivedInputPackets,
            hidAccessDenied: telemetry.hidAccessDenied
        )
    }

    var hasOverviewAttentionAlert: Bool {
        showPermissionAttentionBanner || (!conflicts.isEmpty && !config.dryRunMode)
    }

    /// Normalizes a saved `DisplayTarget` against the current display list so SwiftUI `Picker`
    /// selections never reference an invalid tag when displays connect, disconnect, or rename.
    func resolvedPickerDisplayTarget(for target: DisplayTarget) -> DisplayTarget {
        switch target {
        case .primary:
            return .primary
        case .allDisplays:
            return displays.count > 1 ? .allDisplays : .primary
        case .display(let id, _):
            if displays.count > 1, let matched = displays.first(where: { $0.id == id }) {
                return .display(id: matched.id, name: matched.name)
            }
            if displays.count == 1, let only = displays.first, only.id == id {
                return .primary
            }
            return target
        }
    }

    func isDisconnectedDisplayTarget(_ target: DisplayTarget) -> Bool {
        guard case .display(let id, _) = target else { return false }
        return !displays.contains(where: { $0.id == id })
    }

    var isRunningFromAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    var canResetTCCEntries: Bool {
        PermissionManager.canResetTCCEntries
    }

    var menuBarSymbolName: String {
        if telemetry.connectedDevice == nil {
            return "pencil.slash"
        }
        if !config.driverEnabled {
            return "pause.circle"
        }
        if config.dryRunMode {
            return "eye"
        }
        if telemetry.effectiveEraser {
            return "eraser.line.dashed"
        }
        return "pencil.tip"
    }

    // MARK: - Config Mutations

    func didMutateConfig(immediate: Bool = false) {
        config.sanitize()
        if !config.profiles.contains(where: { $0.id == editingProfileID }) {
            editingProfileID = config.activeProfileID
        }
        syncConfigToEngine()
        if immediate {
            saveConfigImmediately()
        } else {
            scheduleDebouncedSave()
        }
    }

    func selectActiveProfile(_ id: UUID) {
        guard config.profiles.contains(where: { $0.id == id }) else { return }
        config.activeProfileID = id
        editingProfileID = id
        didMutateConfig(immediate: true)
    }

    func updateDriverEnabled(_ enabled: Bool) {
        config.driverEnabled = enabled
        didMutateConfig(immediate: true)
    }

    func updateDryRunMode(_ dryRun: Bool) {
        config.dryRunMode = dryRun
        didMutateConfig(immediate: true)
    }

    func updateSeizeDevice(_ seize: Bool) {
        config.seizeDevice = seize
        didMutateConfig(immediate: true)
    }

    func updateAutoSwitchProfiles(_ enabled: Bool) {
        config.autoSwitchProfiles = enabled
        didMutateConfig(immediate: true)
    }

    func updateShowMenuBarIcon(_ show: Bool) {
        guard config.showMenuBarIcon != show else { return }
        config.showMenuBarIcon = show
        didMutateConfig(immediate: true)
        restartTelemetryTimer()
        if !show {
            showBanner("Menu bar icon hidden. Reopen DecoMiniDriver from Applications or Spotlight anytime to open Settings.", isError: false)
        }
    }

    func cycleActiveDisplay() {
        var options: [DisplayTarget] = [.primary]
        if displays.count > 1 {
            options.append(.allDisplays)
            for d in displays {
                options.append(.display(id: d.id, name: d.name))
            }
        }
        let targetProfileID = activeRuntimeProfile.id
        guard let idx = config.profiles.firstIndex(where: { $0.id == targetProfileID }) else { return }
        let current = config.profiles[idx].mapping.displayTarget
        let nextIndex: Int
        if let pos = options.firstIndex(of: current) {
            nextIndex = (pos + 1) % options.count
        } else {
            nextIndex = 0
        }
        config.profiles[idx].mapping.displayTarget = options[nextIndex]
        didMutateConfig(immediate: true)
    }

    func toggleActiveMappingMode() {
        let targetProfileID = activeRuntimeProfile.id
        guard let idx = config.profiles.firstIndex(where: { $0.id == targetProfileID }) else { return }
        let cur = config.profiles[idx].mapping.mode
        config.profiles[idx].mapping.mode = (cur == .absolute) ? .relative : .absolute
        didMutateConfig(immediate: true)
    }

    func addProfile(preset: TabletProfile? = nil) {
        let baseName = preset?.name ?? "Profile \(config.profiles.count + 1)"
        let uniqueName = makeUniqueProfileName(baseName)
        var profile = preset ?? TabletProfile.makeDefault()
        profile.id = UUID()
        profile.name = uniqueName
        config.profiles.append(profile)
        editingProfileID = profile.id
        config.activeProfileID = profile.id
        didMutateConfig(immediate: true)
    }

    func duplicateProfile(_ id: UUID) {
        guard let source = config.profiles.first(where: { $0.id == id }) else { return }
        var copy = source
        copy.id = UUID()
        copy.name = makeUniqueProfileName("\(source.name) Copy")
        copy.associatedBundleIDs = []
        config.profiles.append(copy)
        editingProfileID = copy.id
        didMutateConfig(immediate: true)
    }

    func deleteProfile(_ id: UUID) {
        guard config.profiles.count > 1 else { return }
        config.profiles.removeAll { $0.id == id }
        if config.activeProfileID == id {
            config.activeProfileID = config.profiles[0].id
        }
        if editingProfileID == id {
            editingProfileID = config.activeProfileID
        }
        didMutateConfig(immediate: true)
    }

    func resetConfigToDefaults() {
        let fresh = DriverConfig.makeDefault()
        config = fresh
        editingProfileID = fresh.activeProfileID
        didMutateConfig(immediate: true)
        showBanner("Reset configuration to factory defaults.", isError: false)
    }

    func resetExpressKeysToDefaults() {
        var profile = editingProfile
        profile.expressKeys = TabletProfile.defaultExpressKeys
        editingProfile = profile
    }

    // MARK: - Config File Actions

    func revealConfigInFinder() {
        saveConfigImmediately()
        NSWorkspace.shared.activateFileViewerSelecting([configStore.fileURL])
    }

    func openConfigInDefaultEditor() {
        saveConfigImmediately()
        NSWorkspace.shared.open(configStore.fileURL)
    }

    func exportConfigPanel() {
        let panel = NSSavePanel()
        panel.title = "Export DecoMiniDriver Configuration"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "decomini-config.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try configStore.export(config, to: url)
                showBanner("Exported config to \(url.lastPathComponent).", isError: false)
            } catch {
                showBanner("Export failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    func importConfigPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import DecoMiniDriver Configuration"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let imported = try configStore.importConfig(from: url)
                config = imported
                editingProfileID = imported.activeProfileID
                didMutateConfig(immediate: true)
                showBanner("Imported config from \(url.lastPathComponent).", isError: false)
            } catch {
                showBanner("Import failed: \(error.localizedDescription)", isError: true)
            }
        }
    }

    // MARK: - Hardware & System Actions

    func reinitializeDevice() {
        engine.reinitializeDevice()
    }

    func restartHIDTransport() {
        engine.restartTransport()
    }

    func clearPacketLog() {
        engine.clearPacketLog()
        packetLog.removeAll()
    }

    func copyPacketLogToClipboard(hideHover: Bool = false) {
        let filtered = DiagnosticLogFormatter.filter(packetLog, hideHover: hideHover)
        let text = filtered.map(\.formattedLine).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        let suffix = hideHover ? " (hover hidden)" : ""
        showBanner("Copied \(filtered.count) packets to clipboard\(suffix).", isError: false)
    }

    func savePacketLogToFile(hideHover: Bool = false) {
        let snapshot = packetLog
        let filtered = DiagnosticLogFormatter.filter(snapshot, hideHover: hideHover)
        guard !filtered.isEmpty else {
            showBanner("No packets to save.", isError: true)
            return
        }

        let now = Date()
        let stampFormatter = DateFormatter()
        stampFormatter.locale = Locale(identifier: "en_US_POSIX")
        stampFormatter.dateFormat = "yyyyMMdd-HHmmss"

        let panel = NSSavePanel()
        panel.title = "Save DecoMiniDriver HID Packet Log"
        panel.allowedContentTypes = [.log, .plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "DecoMiniDriver-HID-Log-\(stampFormatter.string(from: now)).log"

        guard panel.runModal() == .OK, let url = panel.url else { return }

        let metadata = makeDiagnosticLogMetadata(generatedAt: now)
        let contents = DiagnosticLogFormatter.format(entries: snapshot, hideHover: hideHover, metadata: metadata)
        do {
            try contents.write(to: url, atomically: true, encoding: .utf8)
            let suffix = hideHover ? " (hover hidden)" : ""
            showBanner("Saved \(filtered.count) packets to \(url.lastPathComponent)\(suffix).", isError: false)
        } catch {
            showBanner("Failed to save log: \(error.localizedDescription)", isError: true)
        }
    }

    private func makeDiagnosticLogMetadata(generatedAt: Date) -> DiagnosticLogMetadata {
        let info = Bundle.main.infoDictionary
        let appVersion = (info?["CFBundleShortVersionString"] as? String) ?? UpdateReleaseHelper.fallbackVersion
        let buildNumber = (info?["CFBundleVersion"] as? String) ?? "1"
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString

        let deviceSummary: String
        if let dev = telemetry.connectedDevice {
            let vidHex = String(format: "0x%04X", dev.spec.vendorID)
            let pidHex = String(format: "0x%04X", dev.spec.productID)
            deviceSummary = "\(dev.spec.name) (\(vidHex):\(pidHex), \(dev.transportString), \(dev.spec.usageSummary), seized=\(dev.seized ? "yes" : "no"))"
        } else {
            deviceSummary = "Not connected"
        }

        let batterySummary = telemetry.battery.map { "\($0.displayText) (\($0.source.rawValue))" }

        let active = activeRuntimeProfile
        let keys = TabletProfile.normalizedExpressKeys(active.expressKeys)
            .enumerated()
            .map { "K\($0.offset + 1)=\($0.element.summary)" }
            .joined(separator: ", ")
        let profileSummary = "\(active.name) [ExpressKeys=\(active.expressKeysEnabled ? "on" : "off"), B1=\(active.pen.button1Action.summary), B2=\(active.pen.button2Action.summary), \(keys)]"

        return DiagnosticLogMetadata(
            generatedAt: generatedAt,
            appVersion: appVersion,
            buildNumber: buildNumber,
            osVersion: osVersion,
            deviceSummary: deviceSummary,
            batterySummary: batterySummary,
            accessibilityGranted: permissions.accessibilityGranted,
            inputMonitoringGranted: permissions.inputMonitoringGranted,
            profileSummary: profileSummary
        )
    }

    func copyToClipboard(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showBanner("Copied \(label) to clipboard.", isError: false)
    }

    func refreshSystemChecks() {
        permissions = PermissionManager.currentStatus()
        if permissions.inputMonitoringGranted {
            awaitingInputMonitoringRelaunch = false
        }
        conflicts = ConflictDetector.detectRunningConflicts()
        displays = DisplayManager.currentDisplays()
        engine.updateDisplays(displays)
        engine.updateDoubleClickInterval(NSEvent.doubleClickInterval)
        if telemetry.connectedDevice?.spec.hasBattery == true {
            engine.refreshBattery()
        }
        refreshLaunchAtLoginState()
    }

    func refreshBattery() {
        engine.refreshBattery()
    }

    func requestAccessibility() {
        PermissionManager.requestAccessibilityPrompt()
        refreshSystemChecks()
    }

    func requestInputMonitoring() {
        let result = PermissionManager.requestInputMonitoringDetailed()
        refreshSystemChecks()
        switch result {
        case .alreadyGranted:
            awaitingInputMonitoringRelaunch = false
            showBanner("Input Monitoring permission is granted.", isError: false)
        case .prompted:
            awaitingInputMonitoringRelaunch = true
            showBanner("Input Monitoring requested. After allowing it in System Settings, click Quit & Relaunch.", isError: false)
        case .requiresManualSettings:
            awaitingInputMonitoringRelaunch = true
            PermissionManager.openInputMonitoringSettings()
            showBanner("macOS suppresses repeat prompts after a denial or rebuild. Enable DecoMiniDriver in Input Monitoring and click Quit & Relaunch, or use Reset & Relaunch if stuck.", isError: false)
        }
    }

    func openInputMonitoringSettings() {
        awaitingInputMonitoringRelaunch = true
        PermissionManager.openInputMonitoringSettings()
    }

    func resetInputMonitoringAndRelaunch() {
        let bundleID = Bundle.main.bundleIdentifier
        let inAppBundle = isRunningFromAppBundle
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                PermissionManager.resetTCCEntry(for: .listenEvent, bundleID: bundleID)
            }.value
            if !ok {
                showBanner("Could not reset Input Monitoring entry via tccutil. Remove DecoMiniDriver (−) in System Settings and re-add it.", isError: true)
                PermissionManager.openInputMonitoringSettings()
                return
            }
            if inAppBundle {
                relaunchApp(openSettings: true)
            } else {
                refreshSystemChecks()
                showBanner("Reset Input Monitoring TCC entry. Relaunch DecoMiniDriver to re-prompt.", isError: false)
            }
        }
    }

    func resetAccessibilityEntry() {
        let bundleID = Bundle.main.bundleIdentifier
        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                PermissionManager.resetTCCEntry(for: .accessibility, bundleID: bundleID)
            }.value
            refreshSystemChecks()
            if ok {
                PermissionManager.requestAccessibilityPrompt()
                PermissionManager.openAccessibilitySettings()
                showBanner("Reset Accessibility TCC entry. Re-enable DecoMiniDriver in System Settings.", isError: false)
            } else {
                showBanner("Could not reset Accessibility entry via tccutil.", isError: true)
                PermissionManager.openAccessibilitySettings()
            }
        }
    }

    func relaunchApp(openSettings: Bool = true) {
        guard isRunningFromAppBundle else {
            showBanner("Quit and reopen manually when running outside DecoMiniDriver.app.", isError: false)
            return
        }
        shutdown()
        if PermissionManager.spawnRelaunchHelper(openSettings: openSettings) {
            exit(0)
        } else {
            start()
            showBanner("Could not launch relaunch helper. Please quit and reopen DecoMiniDriver manually.", isError: true)
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        guard launchAtLoginAvailable else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLaunchAtLoginState()
        } catch {
            showBanner("Launch at Login error: \(error.localizedDescription)", isError: true)
            refreshLaunchAtLoginState()
        }
    }

    // MARK: - Private Setup

    private func configureCallbacks() {
        engine.setCommandHandler { [weak self] command in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch command {
                case .cycleDisplay:
                    self.cycleActiveDisplay()
                case .toggleMappingMode:
                    self.toggleActiveMappingMode()
                }
            }
        }

        engine.setDeviceChangeHandler { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let snap = self.engine.readSnapshot()
                self.telemetry = snap.telemetry
            }
        }
    }

    private func startObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        let appObs = wsCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bid = app?.bundleIdentifier
            let name = app?.localizedName
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.frontmostBundleID = bid
                self.frontmostAppName = name
                self.syncConfigToEngine()
            }
        }
        workspaceObservers.append(appObs)

        // Re-send vendor init packet after waking from sleep (USB tablets often reset to mouse fallback).
        let wakeObs = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(800))
                self?.engine.reinitializeDevice()
                if self?.telemetry.connectedDevice?.spec.hasBattery == true {
                    self?.engine.refreshBattery()
                }
            }
        }
        workspaceObservers.append(wakeObs)

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.displays = DisplayManager.currentDisplays()
                self.engine.updateDisplays(self.displays)
            }
        }
    }

    private func startTimers() {
        restartTelemetryTimer()
        slowPollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.slowPollTickCount += 1
                if self.isSettingsWindowVisible || !self.permissions.accessibilityGranted {
                    self.permissions = PermissionManager.currentStatus()
                    if self.permissions.inputMonitoringGranted {
                        self.awaitingInputMonitoringRelaunch = false
                    }
                }
                if self.isSettingsWindowVisible {
                    self.conflicts = ConflictDetector.detectRunningConflicts()
                }
                if self.slowPollTickCount % 10 == 0,
                   self.telemetry.connectedDevice?.spec.hasBattery == true {
                    self.engine.refreshBattery()
                }
            }
        }
    }

    private func restartTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
        guard hasStarted else { return }
        // Poll at 60 Hz while Settings window is visible (smooth live curve/cursor/sketch),
        // 6 Hz when only the menu bar icon is visible, and pause polling when running headless.
        guard isSettingsWindowVisible || config.showMenuBarIcon else { return }
        let interval: TimeInterval = isSettingsWindowVisible ? (1.0 / 60.0) : (1.0 / 6.0)
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let snap = self.engine.readSnapshot()
                if snap.telemetry != self.telemetry {
                    self.telemetry = snap.telemetry
                }
                if self.packetCaptureEnabled && snap.packetLog.last?.id != self.packetLog.last?.id || snap.packetLog.count != self.packetLog.count {
                    self.packetLog = snap.packetLog
                }
            }
        }
    }

    private func syncConfigToEngine() {
        engine.updateConfiguration(config, activeProfile: activeRuntimeProfile)
    }

    private func scheduleDebouncedSave() {
        pendingSaveTask?.cancel()
        pendingSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.saveConfigImmediately()
        }
    }

    private func saveConfigImmediately() {
        do {
            try configStore.save(config)
        } catch {
            showBanner("Could not save config: \(error.localizedDescription)", isError: true)
        }
    }

    private func applyExternallyReloadedConfig(_ reloaded: DriverConfig) {
        guard reloaded != config else { return }
        config = reloaded
        if !config.profiles.contains(where: { $0.id == editingProfileID }) {
            editingProfileID = config.activeProfileID
        }
        syncConfigToEngine()
        restartTelemetryTimer()
        showBanner("Reloaded config.json from disk.", isError: false)
    }

    private func refreshLaunchAtLoginState() {
        let isBundled = Bundle.main.bundleURL.pathExtension == "app"
        launchAtLoginAvailable = isBundled
        if isBundled {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        } else {
            launchAtLoginEnabled = false
        }
    }

    private func makeUniqueProfileName(_ base: String) -> String {
        let existing = Set(config.profiles.map(\.name))
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base) \(n)") {
            n += 1
        }
        return "\(base) \(n)"
    }

    private func showBanner(_ message: String, isError: Bool) {
        configBannerMessage = message
        configBannerIsError = isError
        let duration: Duration = isError ? .seconds(8) : .seconds(5.5)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            if self?.configBannerMessage == message {
                self?.configBannerMessage = nil
            }
        }
    }
}
