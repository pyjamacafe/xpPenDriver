import SwiftUI
import AppKit
import DecoMiniCore

struct SettingsView: View {
    @Bindable var viewModel: DriverViewModel
    @State private var showResetConfirm = false

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                List(SettingsTab.allCases, selection: $viewModel.selectedTab) { tab in
                    sidebarRow(for: tab)
                        .tag(tab)
                }
                .listStyle(.sidebar)

                Divider()

                sidebarStatusFooter
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .navigationSplitViewColumnWidth(min: 192, ideal: 208, max: 236)
        } detail: {
            VStack(spacing: 0) {
                if let banner = viewModel.configBannerMessage {
                    HStack(spacing: 8) {
                        Image(systemName: viewModel.configBannerIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(viewModel.configBannerIsError ? .red : .green)
                        Text(banner)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                viewModel.configBannerMessage = nil
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Dismiss")
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background((viewModel.configBannerIsError ? Color.red : Color.green).opacity(0.11))
                    .transition(.move(edge: .top).combined(with: .opacity))
                    Divider()
                }

                // Shared profile selector bar on profile-scoped tabs.
                if isProfileScopedTab(viewModel.selectedTab) {
                    editingProfileBar
                    Divider()
                }

                ScrollView {
                    Group {
                        switch viewModel.selectedTab {
                        case .overview:
                            OverviewTabView(viewModel: viewModel, showResetConfirm: $showResetConfirm)
                        case .areaMapping:
                            AreaMappingTabView(viewModel: viewModel)
                        case .penPressure:
                            PenPressureTabView(viewModel: viewModel)
                        case .expressKeys:
                            ExpressKeysTabView(viewModel: viewModel)
                        case .profiles:
                            ProfilesTabView(viewModel: viewModel)
                        case .diagnostics:
                            DiagnosticsTabView(viewModel: viewModel)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: 880, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
            }
            .animation(.snappy(duration: 0.22), value: viewModel.configBannerMessage)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 840, minHeight: 600)
        .confirmationDialog(
            "Reset all settings to factory defaults?",
            isPresented: $showResetConfirm,
            titleVisibility: .visible
        ) {
            Button("Reset Everything", role: .destructive) {
                viewModel.resetConfigToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This replaces all profiles, area mappings, pressure curves, and keybindings in config.json.")
        }
    }

    private func sidebarRow(for tab: SettingsTab) -> some View {
        HStack(spacing: 6) {
            Label(tab.rawValue, systemImage: tab.systemImage)
            Spacer(minLength: 4)
            switch tab {
            case .overview:
                if viewModel.updateManager.hasAvailableUpdate {
                    StatusBadgePill(text: "UPDATE", color: .accentColor)
                } else if viewModel.hasOverviewAttentionAlert {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                        .help("Permissions or driver conflicts need attention")
                }
            case .profiles:
                if viewModel.config.profiles.count > 1 {
                    Text("\(viewModel.config.profiles.count)")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                }
            case .diagnostics:
                if viewModel.packetCaptureEnabled {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                        .help("Packet capture active")
                }
            case .areaMapping, .penPressure, .expressKeys:
                EmptyView()
            }
        }
    }

    private func isProfileScopedTab(_ tab: SettingsTab) -> Bool {
        switch tab {
        case .areaMapping, .penPressure, .expressKeys:
            return true
        case .overview, .profiles, .diagnostics:
            return false
        }
    }

    private var editingProfileBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Editing Profile")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Picker("Editing Profile", selection: $viewModel.editingProfileID) {
                ForEach(viewModel.config.profiles) { p in
                    Text(p.id == viewModel.activeRuntimeProfile.id ? "\(p.name) (Active)" : p.name)
                        .tag(p.id)
                }
            }
            .labelsHidden()
            .frame(width: 210)

            if viewModel.isAutoSwitchedProfile && viewModel.editingProfileID == viewModel.activeRuntimeProfile.id {
                StatusBadgePill(text: "AUTO", color: .accentColor)
            }

            if viewModel.editingProfileID != viewModel.config.activeProfileID {
                Button("Set as Default") {
                    viewModel.selectActiveProfile(viewModel.editingProfileID)
                }
                .controlSize(.small)
            }

            Spacer()

            if !viewModel.config.driverEnabled {
                Button {
                    viewModel.updateDriverEnabled(true)
                } label: {
                    Label("Paused", systemImage: "pause.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.secondary.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help("Click to resume driver input injection")
            } else if viewModel.config.dryRunMode {
                Button {
                    viewModel.updateDryRunMode(false)
                } label: {
                    Label("Monitor-Only", systemImage: "eye.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.orange.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .help("Packets are decoded without injecting events. Click to resume live injection.")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
    }

    private var sidebarStatusColor: Color {
        if viewModel.telemetry.hidAccessDenied { return .red }
        guard let dev = viewModel.telemetry.connectedDevice else { return .secondary }
        if !viewModel.config.driverEnabled { return .gray }
        if viewModel.config.dryRunMode { return .orange }
        if !dev.initReportSucceeded { return .red }
        return .green
    }

    private var sidebarStatusLabel: String {
        if viewModel.telemetry.hidAccessDenied { return "HID blocked" }
        guard let dev = viewModel.telemetry.connectedDevice else { return "Waiting for USB…" }
        if !viewModel.config.driverEnabled { return "Paused" }
        if viewModel.config.dryRunMode { return "Monitor-Only" }
        if !dev.initReportSucceeded { return "Init failed" }
        if viewModel.telemetry.reportRateHz > 5 {
            return "Active • \(Int(viewModel.telemetry.reportRateHz.rounded())) Hz"
        }
        return "Connected • Ready"
    }

    private var sidebarStatusFooter: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(sidebarStatusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(viewModel.telemetry.connectedDevice?.spec.name ?? "No Tablet")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(sidebarStatusLabel)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Toggle("", isOn: Binding(
                get: { viewModel.config.driverEnabled },
                set: { viewModel.updateDriverEnabled($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
            .help(viewModel.config.driverEnabled ? "Pause driver input injection" : "Enable driver input injection")

            if !viewModel.config.showMenuBarIcon {
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help("Quit DecoMiniDriver (⌘Q)")
            }
        }
    }
}

// MARK: - Reusable Settings Chrome

struct SettingsPageHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let trailing: Trailing

    init(title: String, subtitle: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.title2.weight(.bold))
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.bottom, 2)
    }
}

extension SettingsPageHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = EmptyView()
    }
}

struct SettingsCard<HeaderAccessory: View, Content: View>: View {
    let title: String
    var subtitle: String? = nil
    var systemImage: String? = nil
    var tint: Color = .accentColor
    var accentBorder: Color? = nil
    @ViewBuilder let headerAccessory: HeaderAccessory
    @ViewBuilder let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        tint: Color = .accentColor,
        accentBorder: Color? = nil,
        @ViewBuilder headerAccessory: () -> HeaderAccessory,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.accentBorder = accentBorder
        self.headerAccessory = headerAccessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                        .frame(width: 18)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.headline)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                headerAccessory
            }
            content
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.88))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(accentBorder ?? Color.primary.opacity(0.08), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.04), radius: 2, y: 1)
        )
    }
}

extension SettingsCard where HeaderAccessory == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        systemImage: String? = nil,
        tint: Color = .accentColor,
        accentBorder: Color? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.tint = tint
        self.accentBorder = accentBorder
        self.headerAccessory = EmptyView()
        self.content = content()
    }
}

struct StatusBadgePill: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.16)))
            .foregroundStyle(color)
    }
}

/// Numeric millimeter input that commits on Return or focus loss so live clamping never interrupts typing.
private struct MillimeterInputField: View {
    let label: String
    let value: Double
    let range: ClosedRange<Double>
    let onCommit: (Double) -> Void

    @State private var draft: String = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                TextField("", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .focused($isFocused)
                    .onSubmit { commit() }
                    .onChange(of: isFocused) { _, focused in
                        if !focused { commit() }
                    }
                    .onAppear {
                        draft = format(value)
                    }
                    .onChange(of: value) { _, newVal in
                        if !isFocused {
                            draft = format(newVal)
                        }
                    }
                Text("mm")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func format(_ v: Double) -> String {
        String(format: "%.1f", (v * 10).rounded() / 10)
    }

    private func commit() {
        let cleaned = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        if let parsed = Double(cleaned), parsed.isFinite {
            let clamped = min(max(parsed, range.lowerBound), range.upperBound)
            onCommit(clamped)
            draft = format(clamped)
        } else {
            draft = format(value)
        }
    }
}

// MARK: - 1. Overview Tab

struct OverviewTabView: View {
    @Bindable var viewModel: DriverViewModel
    @Binding var showResetConfirm: Bool
    @State private var showTechnicalSpecs = false

    private var stopCommand: String {
        if let plist = ConflictDetector.xpPenLaunchAgentPath {
            return "launchctl bootout gui/$(id -u) \"\(plist)\" && killall XPPenDriver XPPenTablet 2>/dev/null || true"
        }
        return "killall XPPenDriver XPPenTablet OpenTabletDriver.Daemon 2>/dev/null || true"
    }

    private var restartOfficialCommand: String? {
        guard let plist = ConflictDetector.xpPenLaunchAgentPath else { return nil }
        return "launchctl bootstrap gui/$(id -u) \"\(plist)\""
    }

    private var heroStatus: (label: String, color: Color) {
        if viewModel.telemetry.hidAccessDenied { return ("Blocked", .red) }
        guard let dev = viewModel.telemetry.connectedDevice else { return ("Disconnected", .secondary) }
        if !viewModel.config.driverEnabled { return ("Paused", .gray) }
        if viewModel.config.dryRunMode { return ("Monitor-Only", .orange) }
        if !dev.initReportSucceeded { return ("Init Failed", .red) }
        return ("Connected", .green)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsPageHeader(
                title: "Overview",
                subtitle: "Hardware status, privacy permissions, updates, startup, and configuration"
            )

            if viewModel.updateManager.postUpdateTCCRepairNeeded {
                SettingsCard(
                    title: "Permissions Need Refresh After Update",
                    subtitle: "Ad-hoc signed builds change code signature on upgrade",
                    systemImage: "arrow.triangle.2.circlepath.circle.fill",
                    tint: .orange,
                    accentBorder: Color.orange.opacity(0.45)
                ) {
                    Text("macOS keeps previous Accessibility & Input Monitoring toggles checked even though the updated binary has a new signature. Resetting DecoMiniDriver's entries lets you re-grant cleanly.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Reset & Re-grant Permissions") {
                            viewModel.updateManager.repairPostUpdateTCCPermissions()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        Button("Dismiss") {
                            viewModel.updateManager.dismissPostUpdateTCCBanner()
                        }
                        Spacer()
                    }
                    .controlSize(.small)
                }
            }

            // Hero Device Status Card
            SettingsCard(
                title: viewModel.telemetry.connectedDevice?.spec.name ?? "XP-Pen Deco Tablet",
                subtitle: viewModel.telemetry.connectedDevice.map { "\($0.spec.transport.displayName) \($0.spec.hexIdentifier) • \($0.manufacturerString)" } ?? "Supports Deco mini7 / V2 (USB) and Deco MW (Bluetooth & USB)",
                systemImage: viewModel.telemetry.connectedDevice?.spec.transport.isWireless == true ? "dot.radiowaves.left.and.right" : "rectangle.and.pencil.and.ellipsis",
                tint: heroStatus.color == .secondary ? .accentColor : heroStatus.color
            ) {
                HStack(spacing: 10) {
                    if let bat = viewModel.telemetry.battery {
                        HStack(spacing: 4) {
                            Image(systemName: bat.symbolName)
                            Text(bat.compactText)
                                .monospacedDigit()
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(batteryTint(for: bat).opacity(0.16)))
                        .foregroundStyle(batteryTint(for: bat))
                        .help("Battery: \(bat.displayText) via \(bat.source.rawValue)")
                    }
                    StatusBadgePill(text: heroStatus.label.uppercased(), color: heroStatus.color)
                    Toggle("Enable driver", isOn: Binding(
                        get: { viewModel.config.driverEnabled },
                        set: { viewModel.updateDriverEnabled($0) }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .help("Enable or pause tablet input injection")
                }
            } content: {
                if let dev = viewModel.telemetry.connectedDevice {
                    VStack(alignment: .leading, spacing: 10) {
                        LazyVGrid(columns: [
                            GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())
                        ], alignment: .leading, spacing: 8) {
                            specCell("Active Area", String(format: "%.1f × %.1f mm", dev.spec.widthMM, dev.spec.heightMM))
                            specCell("Logical Max", "\(dev.spec.maxX) × \(dev.spec.maxY)")
                            specCell("Pressure Levels", "\(Int(dev.spec.maxPressure) + 1) levels")
                            if dev.spec.requiresInitReport {
                                specCell("Vendor Init", dev.initReportSucceeded ? "OK (02 B0 04)" : "Failed", tint: dev.initReportSucceeded ? .green : .red)
                            } else {
                                specCell("HID Mode", "BLE HOGP (Native)", tint: .green)
                            }
                            specCell("Open Mode", dev.seized ? "Exclusive (Seized)" : "Shared")
                            specCell("Live Poll Rate", viewModel.telemetry.reportRateHz > 1 ? String(format: "%.0f Hz", viewModel.telemetry.reportRateHz) : "Idle")
                            if dev.spec.hasBattery || viewModel.telemetry.battery != nil {
                                if let bat = viewModel.telemetry.battery {
                                    specCell("Battery", bat.displayText, tint: batteryTint(for: bat))
                                } else if viewModel.telemetry.bluetoothPermissionDenied {
                                    specCell("Battery", "Bluetooth Denied", tint: .orange)
                                } else {
                                    specCell("Battery", "Reading…")
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            DisclosureGroup("HID interface details", isExpanded: $showTechnicalSpecs) {
                                LazyVGrid(columns: [
                                    GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())
                                ], alignment: .leading, spacing: 8) {
                                    specCell("\(dev.spec.transport.displayName) VID:PID", dev.spec.hexIdentifier)
                                    specCell("HID Usage", dev.spec.usageSummary)
                                    specCell("Report Sizes", "In \(dev.maxInputReportSize)B • Out \(dev.maxOutputReportSize)B")
                                    if let bat = viewModel.telemetry.battery {
                                        specCell("Battery Source", bat.source.rawValue)
                                    }
                                }
                                .padding(.top, 6)
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            if dev.spec.requiresInitReport {
                                Button("Re-send Init Packet") {
                                    viewModel.reinitializeDevice()
                                }
                            }
                            if dev.spec.hasBattery {
                                Button("Refresh Battery") {
                                    viewModel.refreshBattery()
                                }
                            }
                            Button("Reconnect HID") {
                                viewModel.restartHIDTransport()
                            }
                            Spacer()
                            if let statusMsg = viewModel.telemetry.lastStatusMessage {
                                Text(statusMsg)
                                    .font(.caption)
                                    .foregroundStyle(viewModel.telemetry.lastStatusIsError ? .red : .secondary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 12) {
                        Image(systemName: "cable.connector.slash")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No tablet connected")
                                .font(.subheadline.weight(.semibold))
                            Text("Connect your XP-Pen Deco mini7 (USB) or Deco MW (Bluetooth LE or USB) to begin receiving HID reports.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Scan Again") {
                            viewModel.restartHIDTransport()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)

                    if let statusMsg = viewModel.telemetry.lastStatusMessage {
                        Text(statusMsg)
                            .font(.caption)
                            .foregroundStyle(viewModel.telemetry.lastStatusIsError ? .red : .secondary)
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    toggleRow(
                        title: "Monitor-Only (Dry Run)",
                        detail: "Decode and visualize live HID packets without moving the cursor or sending shortcuts.",
                        isOn: Binding(
                            get: { viewModel.config.dryRunMode },
                            set: { viewModel.updateDryRunMode($0) }
                        )
                    )
                    toggleRow(
                        title: "Exclusive HID seize on connect",
                        detail: "Requests dedicated USB HID access (Bluetooth LE tablets seize automatically while active to prevent duplicate macOS input).",
                        isOn: Binding(
                            get: { viewModel.config.seizeDevice },
                            set: { viewModel.updateSeizeDevice($0) }
                        )
                    )
                }
            }

            // Permissions Card
            SettingsCard(
                title: "macOS Privacy Permissions",
                systemImage: "lock.shield",
                tint: viewModel.showPermissionAttentionBanner ? .orange : .green
            ) {
                StatusBadgePill(
                    text: viewModel.showPermissionAttentionBanner ? "ACTION NEEDED" : "READY",
                    color: viewModel.showPermissionAttentionBanner ? .orange : .green
                )
            } content: {
                inputMonitoringPermissionRow
                Divider()
                permissionRow(
                    title: "Accessibility",
                    detail: "Required by macOS to inject cursor position, pen pressure/tilt, and express-key shortcuts.",
                    granted: viewModel.permissions.accessibilityGranted,
                    onRequest: { viewModel.requestAccessibility() },
                    onOpenSettings: { PermissionManager.openAccessibilitySettings() }
                )

                if !viewModel.permissions.inputMonitoringGranted || viewModel.telemetry.hidAccessDenied || viewModel.awaitingInputMonitoringRelaunch {
                    Text("macOS caches Input Monitoring per process — after toggling it on in System Settings, click Quit & Relaunch. If a rebuilt app shows a stuck toggle, use Reset & Relaunch.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    if viewModel.canResetTCCEntries && (!viewModel.permissions.allGranted || viewModel.telemetry.hidAccessDenied) {
                        Menu("Reset Stale Entry…") {
                            Button("Reset Input Monitoring & Relaunch") {
                                viewModel.resetInputMonitoringAndRelaunch()
                            }
                            Button("Reset Accessibility Entry") {
                                viewModel.resetAccessibilityEntry()
                            }
                        }
                        .controlSize(.small)
                    }
                    if viewModel.isRunningFromAppBundle && (viewModel.awaitingInputMonitoringRelaunch || !viewModel.permissions.inputMonitoringGranted || viewModel.telemetry.hidAccessDenied) {
                        Button("Quit & Relaunch") {
                            viewModel.relaunchApp(openSettings: true)
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                    Button("Refresh Status") {
                        viewModel.refreshSystemChecks()
                    }
                    .controlSize(.small)
                }
            }

            // Conflicting Drivers — compact strip when clear, expanded actionable card when detected.
            if viewModel.conflicts.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("No conflicting tablet drivers running (XP-Pen / Ugee / OpenTabletDriver).")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Recheck") {
                        viewModel.refreshSystemChecks()
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                )
            } else {
                SettingsCard(
                    title: "Driver Conflicts Detected",
                    subtitle: "\(viewModel.conflicts.count) competing process(es) active",
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .orange,
                    accentBorder: Color.orange.opacity(0.45)
                ) {
                    if !viewModel.config.dryRunMode {
                        Button("Enable Monitor-Only") {
                            viewModel.updateDryRunMode(true)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                } content: {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Running two tablet drivers simultaneously causes double cursor jumps and duplicate shortcut presses. Stop the official driver before disabling Monitor-Only mode.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        ForEach(viewModel.conflicts) { c in
                            HStack {
                                Image(systemName: "app.badge.fill")
                                    .foregroundStyle(.orange)
                                Text(c.name)
                                    .font(.subheadline.weight(.medium))
                                Text("PID \(c.pid)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                        }

                        commandRow(label: "Temporarily stop official XP-Pen driver in Terminal:", command: stopCommand, copyLabel: "stop command")

                        if let restartCmd = restartOfficialCommand {
                            commandRow(label: "Re-enable official XP-Pen driver later:", command: restartCmd, copyLabel: "restart command")
                        }
                    }
                }
            }

            // Software Updates
            softwareUpdatesCard

            // Startup & App Visibility
            SettingsCard(title: "Startup & Menu Bar", systemImage: "menubar.rectangle") {
                VStack(alignment: .leading, spacing: 10) {
                    toggleRow(
                        title: "Show menu bar icon",
                        detail: "Turn off to hide the status icon. The driver keeps running in the background — reopen DecoMiniDriver from Applications or Spotlight to open Settings.",
                        isOn: Binding(
                            get: { viewModel.config.showMenuBarIcon },
                            set: { viewModel.updateShowMenuBarIcon($0) }
                        )
                    )
                    Divider()
                    toggleRow(
                        title: "Launch DecoMiniDriver at login",
                        detail: viewModel.launchAtLoginAvailable
                            ? "Automatically starts the driver quietly when you sign in to macOS."
                            : "Run from the packaged DecoMiniDriver.app bundle to enable Launch at Login.",
                        isOn: Binding(
                            get: { viewModel.launchAtLoginEnabled },
                            set: { viewModel.setLaunchAtLogin($0) }
                        )
                    )
                    .disabled(!viewModel.launchAtLoginAvailable)
                }
            }

            // Configuration File
            SettingsCard(
                title: "Configuration File",
                subtitle: "Pretty-printed JSON • auto-reloads when edited externally",
                systemImage: "doc.badge.gearshape"
            ) {
                HStack(spacing: 8) {
                    Text(viewModel.configStore.fileURL.path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                    Button {
                        viewModel.copyToClipboard(viewModel.configStore.fileURL.path, label: "config path")
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .controlSize(.small)
                    .help("Copy config.json path")
                }

                HStack(spacing: 8) {
                    Button("Open in Editor") { viewModel.openConfigInDefaultEditor() }
                    Button("Reveal in Finder") { viewModel.revealConfigInFinder() }
                    Button("Import…") { viewModel.importConfigPanel() }
                    Button("Export…") { viewModel.exportConfigPanel() }
                    Spacer()
                    Button("Reset Defaults…", role: .destructive) {
                        showResetConfirm = true
                    }
                }
                .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var softwareUpdatesCard: some View {
        let updater = viewModel.updateManager
        SettingsCard(
            title: "Software Updates",
            subtitle: "Current version: v\(updater.currentVersionString) (build \(updater.currentBuildString))",
            systemImage: "arrow.down.circle"
        ) {
            switch updater.state {
            case .available(let info):
                StatusBadgePill(text: "v\(info.version.description) AVAILABLE", color: .accentColor)
            case .upToDate:
                StatusBadgePill(text: "UP TO DATE", color: .green)
            case .checking:
                ProgressView()
                    .controlSize(.small)
            default:
                EmptyView()
            }
        } content: {
            toggleRow(
                title: "Automatically check for updates",
                detail: "Checks GitHub Releases (pyjamacafe/xpPenDriver) quietly on launch with SHA-256 verification.",
                isOn: Binding(
                    get: { updater.autoCheckEnabled },
                    set: { updater.autoCheckEnabled = $0 }
                )
            )

            switch updater.state {
            case .idle, .upToDate:
                HStack(spacing: 8) {
                    Button("Check for Updates") {
                        updater.checkForUpdates(userInitiated: true)
                    }
                    .controlSize(.small)
                    Button("View Releases") {
                        updater.openReleasesPage()
                    }
                    .controlSize(.small)
                    Spacer()
                    if case .upToDate(let v) = updater.state {
                        Text("DecoMiniDriver v\(v) is the latest version.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let last = updater.lastCheckDate {
                        Text("Last checked \(last.formatted(.relative(presentation: .named)))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

            case .checking:
                HStack(spacing: 8) {
                    Text("Checking GitHub Releases…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") {
                        updater.cancelActiveOperation()
                    }
                    .controlSize(.small)
                }

            case .available(let info):
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    HStack {
                        Text(info.title)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(info.tagName)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    if !info.releaseNotes.isEmpty {
                        ScrollView {
                            Text(info.releaseNotes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 96)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.04)))
                    }
                    HStack(spacing: 8) {
                        Button(updater.canSelfReplaceApp && info.zipAsset != nil ? "Download & Install" : "Download Update") {
                            updater.downloadAndInstall(info)
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Release Notes") {
                            updater.openReleasesPage()
                        }
                        Button("Skip Version") {
                            updater.skipVersion(info)
                        }
                        Spacer()
                    }
                    .controlSize(.small)
                }

            case .downloading(let info, let progress, let received, let total):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Downloading \(info.tagName)…")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text(formatByteProgress(received: received, total: total))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: progress, total: 1.0)
                    HStack {
                        Spacer()
                        Button("Cancel") {
                            updater.cancelActiveOperation()
                        }
                        .controlSize(.small)
                    }
                }

            case .verifying(let info):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Verifying SHA-256 checksum for \(info.tagName)…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .installing(let info):
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Extracting and installing \(info.tagName) — app will relaunch shortly…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .readyToInstallDMG(let info, let fileURL, let verified):
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    HStack(spacing: 6) {
                        Image(systemName: verified ? "checkmark.seal.fill" : "arrow.down.doc.fill")
                            .foregroundStyle(verified ? .green : .accentColor)
                        Text("Downloaded \(info.tagName)\(verified ? " (SHA-256 verified)" : "")")
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button("Reveal Installer") {
                            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        }
                        .controlSize(.small)
                    }
                    Text("Drag DecoMiniDriver.app into Applications, then clear macOS Gatekeeper quarantine if prompted:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    commandRow(label: "Clear Gatekeeper quarantine:", command: updater.manualQuarantineCommand, copyLabel: "quarantine command")
                }

            case .error(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Try Again") {
                            updater.checkForUpdates(userInitiated: true)
                        }
                        Button("Open Releases Page") {
                            updater.openReleasesPage()
                        }
                        Spacer()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private func formatByteProgress(received: Int64, total: Int64) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        if total > 0 {
            return "\(fmt.string(fromByteCount: received)) / \(fmt.string(fromByteCount: total))"
        }
        return fmt.string(fromByteCount: received)
    }

    private func toggleRow(title: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }

    private func commandRow(label: String, command: String, copyLabel: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.weight(.medium))
            HStack {
                Text(command)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                Button("Copy") {
                    viewModel.copyToClipboard(command, label: copyLabel)
                }
                .controlSize(.small)
            }
        }
    }

    private func specCell(_ label: String, _ value: String, tint: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint ?? .primary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    @ViewBuilder
    private var inputMonitoringPermissionRow: some View {
        let state = viewModel.inputMonitoringState
        HStack(spacing: 12) {
            Image(systemName: inputMonitoringSymbol(for: state))
                .font(.title3)
                .foregroundStyle(inputMonitoringColor(for: state))
            VStack(alignment: .leading, spacing: 2) {
                Text("Input Monitoring")
                    .font(.subheadline.weight(.semibold))
                Text(inputMonitoringDetail(for: state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            switch state {
            case .granted:
                StatusBadgePill(text: "GRANTED", color: .green)
            case .activeViaVendorHID:
                StatusBadgePill(text: "ACTIVE (OPTIONAL)", color: .teal)
                Button("Open Settings") {
                    viewModel.openInputMonitoringSettings()
                }
                .controlSize(.small)
            case .blocked, .denied:
                if viewModel.canResetTCCEntries {
                    Button("Reset & Relaunch") {
                        viewModel.resetInputMonitoringAndRelaunch()
                    }
                    .controlSize(.small)
                }
                Button("Open Settings") {
                    viewModel.openInputMonitoringSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            case .unknown:
                Button("Request") {
                    viewModel.requestInputMonitoring()
                }
                .controlSize(.small)
                Button("Open Settings") {
                    viewModel.openInputMonitoringSettings()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
    }

    private func batteryTint(for status: BatteryStatus) -> Color {
        if status.isCharging == true { return .green }
        if status.isCritical { return .red }
        if status.isLow { return .orange }
        return .green
    }

    private func inputMonitoringSymbol(for state: InputMonitoringState) -> String {
        switch state {
        case .granted: return "checkmark.seal.fill"
        case .activeViaVendorHID: return "checkmark.circle.fill"
        case .blocked: return "xmark.shield.fill"
        case .denied, .unknown: return "exclamationmark.circle.fill"
        }
    }

    private func inputMonitoringColor(for state: InputMonitoringState) -> Color {
        switch state {
        case .granted: return .green
        case .activeViaVendorHID: return .teal
        case .blocked: return .red
        case .denied, .unknown: return .orange
        }
    }

    private func inputMonitoringDetail(for state: InputMonitoringState) -> String {
        switch state {
        case .granted:
            return "macOS allows reading raw USB and Bluetooth HID reports from the tablet."
        case .activeViaVendorHID:
            return "Receiving live HID input from the tablet. macOS reports Input Monitoring as ungranted (or cached until relaunch) — optional unless input stops."
        case .blocked:
            return "Blocked by macOS (kIOReturnNotPermitted). Enable DecoMiniDriver in Input Monitoring, then Quit & Relaunch."
        case .denied:
            return "Previously denied or invalidated by a rebuild (macOS won't re-prompt). Enable it in System Settings and relaunch, or reset the entry."
        case .unknown:
            return "Reads raw USB / Bluetooth HID reports from the tablet (often covered automatically once Accessibility is granted and the app relaunches)."
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                .font(.title3)
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if granted {
                StatusBadgePill(text: "GRANTED", color: .green)
            } else {
                Button("Request") { onRequest() }
                    .controlSize(.small)
                Button("Open Settings") { onOpenSettings() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - 2. Area & Mapping Tab

struct AreaMappingTabView: View {
    @Bindable var viewModel: DriverViewModel

    private var mappingBinding: Binding<AreaMappingConfig> {
        Binding(
            get: { viewModel.editingProfile.mapping },
            set: { newVal in
                var p = viewModel.editingProfile
                p.mapping = newVal
                viewModel.editingProfile = p
            }
        )
    }

    private var displayPickerBinding: Binding<DisplayTarget> {
        Binding(
            get: { viewModel.resolvedPickerDisplayTarget(for: viewModel.editingProfile.mapping.displayTarget) },
            set: { newVal in
                var p = viewModel.editingProfile
                p.mapping.displayTarget = newVal
                viewModel.editingProfile = p
            }
        )
    }

    var body: some View {
        let mapping = viewModel.editingProfile.mapping
        let spec = viewModel.currentSpec
        let phys = CoordinateMapper.rotatedPhysicalSize(spec: spec, rotation: mapping.rotation)
        let targetScreenRect = CoordinateMapper.resolveTargetScreenRect(
            target: mapping.displayTarget,
            screenArea: mapping.screenArea,
            displays: viewModel.displays
        )
        let baseDisplayBounds = resolveBaseDisplayBounds(target: mapping.displayTarget)
        let effTablet = CoordinateMapper.effectiveTabletArea(
            config: mapping,
            spec: spec,
            targetScreenRect: targetScreenRect
        )
        let selectedDisplay = displayPickerBinding.wrappedValue
        let isDisplayDisconnected = viewModel.isDisconnectedDisplayTarget(selectedDisplay)

        VStack(alignment: .leading, spacing: 16) {
            SettingsPageHeader(
                title: "Area & Mapping",
                subtitle: "Map the tablet surface to your displays, physical rotation, and smoothing"
            )

            SettingsCard(title: "Tracking Mode & Orientation", systemImage: "rotate.right") {
                HStack(spacing: 16) {
                    Picker("Mode", selection: mappingBinding.mode) {
                        ForEach(MappingMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 340)

                    Spacer()

                    Picker("Rotation", selection: mappingBinding.rotation) {
                        ForEach(TabletRotation.allCases) { r in
                            Text(r.displayName).tag(r)
                        }
                    }
                    .frame(width: 235)
                }

                if mapping.mode == .absolute {
                    Divider()
                    HStack(spacing: 16) {
                        Picker("Target Display", selection: displayPickerBinding) {
                            Text("Primary Display").tag(DisplayTarget.primary)
                            if viewModel.displays.count > 1 {
                                Text("All Displays (Combined)").tag(DisplayTarget.allDisplays)
                                Divider()
                                ForEach(viewModel.displays) { d in
                                    Text("\(d.name) — \(d.resolutionLabel)")
                                        .tag(DisplayTarget.display(id: d.id, name: d.name))
                                }
                            }
                            if isDisplayDisconnected {
                                Divider()
                                Text("\(selectedDisplay.displayName) (Disconnected)")
                                    .tag(selectedDisplay)
                            }
                        }
                        .frame(maxWidth: 370)

                        Spacer()

                        Toggle("Lock aspect ratio", isOn: mappingBinding.lockAspectRatio)
                            .help("Forces tablet proportions to match the target screen so circles stay circular.")
                    }

                    if isDisplayDisconnected {
                        Label("Saved display \"\(selectedDisplay.displayName)\" is currently disconnected; falling back to Primary Display until reconnected.", systemImage: "display.trianglebadge.exclamationmark")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            if mapping.mode == .absolute {
                HStack(alignment: .top, spacing: 14) {
                    // Display Target Area
                    SettingsCard(
                        title: "Screen Area",
                        subtitle: "Drag edges or corners to crop",
                        systemImage: "display",
                        tint: .blue
                    ) {
                        AreaEditorCanvas(
                            rect: mappingBinding.screenArea,
                            surfaceAspect: baseDisplayBounds.height > 0 ? Double(baseDisplayBounds.width / baseDisplayBounds.height) : 16.0 / 9.0,
                            monitorFrames: monitorSubFrames(baseBounds: baseDisplayBounds, target: mapping.displayTarget),
                            accentColor: .blue,
                            footerCaption: String(
                                format: "%.0f × %.0f pt  (offset %.0f, %.0f)",
                                targetScreenRect.width, targetScreenRect.height,
                                targetScreenRect.origin.x, targetScreenRect.origin.y
                            )
                        )
                        HStack(spacing: 6) {
                            areaPresetButton("Full", active: rectMatches(mapping.screenArea, .full)) {
                                mappingBinding.screenArea.wrappedValue = .full
                            }
                            areaPresetButton("Left Half", active: rectMatches(mapping.screenArea, NormalizedRect(x: 0, y: 0, width: 0.5, height: 1))) {
                                mappingBinding.screenArea.wrappedValue = NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
                            }
                            areaPresetButton("Right Half", active: rectMatches(mapping.screenArea, NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1))) {
                                mappingBinding.screenArea.wrappedValue = NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1)
                            }
                            Spacer()
                        }
                        .controlSize(.small)
                    }

                    // Tablet Active Area
                    SettingsCard(
                        title: "Tablet Active Area",
                        subtitle: "Shows live stylus position",
                        systemImage: "rectangle.dashed"
                    ) {
                        AreaEditorCanvas(
                            rect: mappingBinding.tabletArea,
                            effectiveRect: mapping.lockAspectRatio ? effTablet : nil,
                            surfaceAspect: phys.widthMM / max(phys.heightMM, 1),
                            liveCursor: viewModel.telemetry.inRange
                                ? (viewModel.telemetry.normalizedX, viewModel.telemetry.normalizedY, viewModel.telemetry.tipDown)
                                : nil,
                            expressKeyEdge: expressEdge(for: mapping.rotation),
                            activeExpressMask: viewModel.telemetry.expressKeyMask,
                            accentColor: .accentColor,
                            footerCaption: String(
                                format: "Effective: %.1f × %.1f mm (of %.1f × %.1f mm)",
                                effTablet.width * phys.widthMM, effTablet.height * phys.heightMM,
                                phys.widthMM, phys.heightMM
                            )
                        )
                        let fitted = NormalizedRect.aspectMatched(
                            surfaceAspect: phys.widthMM / max(phys.heightMM, 1),
                            targetAspect: Double(targetScreenRect.width / max(targetScreenRect.height, 1))
                        )
                        HStack(spacing: 6) {
                            areaPresetButton("Full", active: rectMatches(mapping.tabletArea, .full)) {
                                mappingBinding.tabletArea.wrappedValue = .full
                            }
                            areaPresetButton("75%", active: rectMatches(mapping.tabletArea, NormalizedRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75))) {
                                mappingBinding.tabletArea.wrappedValue = NormalizedRect(x: 0.125, y: 0.125, width: 0.75, height: 0.75)
                            }
                            areaPresetButton("50%", active: rectMatches(mapping.tabletArea, NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))) {
                                mappingBinding.tabletArea.wrappedValue = NormalizedRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
                            }
                            areaPresetButton("Fit Ratio", active: rectMatches(mapping.tabletArea, fitted) && !rectMatches(mapping.tabletArea, .full)) {
                                mappingBinding.tabletArea.wrappedValue = fitted
                            }
                            Spacer()
                        }
                        .controlSize(.small)
                    }
                }

                // Exact millimeter coordinates
                SettingsCard(
                    title: "Exact Tablet Area (mm)",
                    subtitle: "Press Return or tab out to apply",
                    systemImage: "ruler"
                ) {
                    Button("Center Crop") {
                        var r = mapping.tabletArea.clamped()
                        r.x = (1.0 - r.width) * 0.5
                        r.y = (1.0 - r.height) * 0.5
                        mappingBinding.tabletArea.wrappedValue = r
                    }
                    .controlSize(.small)
                    .disabled(rectMatches(mapping.tabletArea, .full))
                } content: {
                    let curW = mapping.tabletArea.width * phys.widthMM
                    let curH = mapping.tabletArea.height * phys.heightMM
                    HStack(spacing: 14) {
                        MillimeterInputField(label: "Width", value: curW, range: 10...phys.widthMM) { newW in
                            var r = mapping.tabletArea
                            r.width = newW / phys.widthMM
                            mappingBinding.tabletArea.wrappedValue = r.clamped()
                        }
                        MillimeterInputField(label: "Height", value: curH, range: 10...phys.heightMM) { newH in
                            var r = mapping.tabletArea
                            r.height = newH / phys.heightMM
                            mappingBinding.tabletArea.wrappedValue = r.clamped()
                        }
                        MillimeterInputField(label: "Offset X", value: mapping.tabletArea.x * phys.widthMM, range: 0...max(phys.widthMM - curW, 0)) { newX in
                            var r = mapping.tabletArea
                            r.x = newX / phys.widthMM
                            mappingBinding.tabletArea.wrappedValue = r.clamped()
                        }
                        MillimeterInputField(label: "Offset Y", value: mapping.tabletArea.y * phys.heightMM, range: 0...max(phys.heightMM - curH, 0)) { newY in
                            var r = mapping.tabletArea
                            r.y = newY / phys.heightMM
                            mappingBinding.tabletArea.wrappedValue = r.clamped()
                        }
                    }
                    if mapping.lockAspectRatio && effTablet != mapping.tabletArea {
                        Label("Dashed orange frame shows the active aspect-matched crop so circles drawn on the tablet stay circular on screen.", systemImage: "aspectratio")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                SettingsCard(title: "Relative Mode Sensitivity", systemImage: "cursorarrow.motionlines") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Cursor Speed")
                            Spacer()
                            Text(String(format: "%.1f pt/mm", mapping.relativeSensitivity))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: mappingBinding.relativeSensitivity, in: 1...35, step: 0.5)
                        Text("Lift and reposition the stylus just like a mouse or trackpad.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SettingsCard(title: "Smoothing & Precision", systemImage: "scribble.variable") {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("Adaptive Smoothing (1-Euro Filter)")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            if mapping.smoothing >= 0.01 {
                                Button("Off") {
                                    mappingBinding.smoothing.wrappedValue = 0
                                }
                                .buttonStyle(.link)
                                .controlSize(.small)
                            }
                            Text(mapping.smoothing < 0.01 ? "Off (Raw)" : "\(Int((mapping.smoothing * 100).rounded()))%")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 62, alignment: .trailing)
                        }
                        Slider(value: mappingBinding.smoothing, in: 0...1)
                        Text("Reduces hand jitter during slow line art while staying responsive on fast flicks (active in Absolute mode).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Precision Mode Scale")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("\(Int((mapping.precisionScale * 100).rounded()))% speed")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: mappingBinding.precisionScale, in: 0.1...0.8, step: 0.05)
                        Text("Pointer speed multiplier while holding a key or pen button bound to Precision (Hold).")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func areaPresetButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        if active {
            Button(title, action: action)
                .buttonStyle(.borderedProminent)
        } else {
            Button(title, action: action)
                .buttonStyle(.bordered)
        }
    }

    private func rectMatches(_ a: NormalizedRect, _ b: NormalizedRect) -> Bool {
        let eps = 0.004
        return abs(a.x - b.x) < eps && abs(a.y - b.y) < eps && abs(a.width - b.width) < eps && abs(a.height - b.height) < eps
    }

    private func resolveBaseDisplayBounds(target: DisplayTarget) -> CGRect {
        CoordinateMapper.resolveTargetScreenRect(target: target, screenArea: .full, displays: viewModel.displays)
    }

    private func monitorSubFrames(baseBounds: CGRect, target: DisplayTarget) -> [(label: String, rect: NormalizedRect, isPrimary: Bool)] {
        guard case .allDisplays = target, viewModel.displays.count > 1,
              baseBounds.width > 0, baseBounds.height > 0 else { return [] }
        return viewModel.displays.map { d in
            let nr = NormalizedRect(
                x: Double((d.bounds.minX - baseBounds.minX) / baseBounds.width),
                y: Double((d.bounds.minY - baseBounds.minY) / baseBounds.height),
                width: Double(d.bounds.width / baseBounds.width),
                height: Double(d.bounds.height / baseBounds.height)
            )
            return (d.name, nr, d.isPrimary)
        }
    }

    private func expressEdge(for rotation: TabletRotation) -> AreaEditorCanvas.ExpressKeyEdge {
        switch rotation {
        case .deg0: return .left
        case .deg90: return .top
        case .deg180: return .right
        case .deg270: return .bottom
        }
    }
}

// MARK: - 3. Pen & Pressure Tab

struct PenPressureTabView: View {
    @Bindable var viewModel: DriverViewModel

    private var penBinding: Binding<PenConfig> {
        Binding(
            get: { viewModel.editingProfile.pen },
            set: { newVal in
                var p = viewModel.editingProfile
                p.pen = newVal
                viewModel.editingProfile = p
            }
        )
    }

    private func activePreset(for curve: PressureCurveConfig) -> PressureCurvePreset? {
        let eps = 0.004
        return PressureCurvePreset.allCases.first { preset in
            let pts = preset.controlPoints
            return abs(curve.controlPoint1.x - pts.p1.x) < eps
                && abs(curve.controlPoint1.y - pts.p1.y) < eps
                && abs(curve.controlPoint2.x - pts.p2.x) < eps
                && abs(curve.controlPoint2.y - pts.p2.y) < eps
        }
    }

    var body: some View {
        let pen = viewModel.editingProfile.pen
        let spec = viewModel.currentSpec
        let matchedPreset = activePreset(for: pen.pressureCurve)

        VStack(alignment: .leading, spacing: 16) {
            SettingsPageHeader(
                title: "Pen & Pressure",
                subtitle: "Tune stylus pressure curve, tilt orientation, and barrel button actions"
            )

            SettingsCard(
                title: "Pressure Response Curve",
                subtitle: "Drag the two Bézier handles or pick a preset",
                systemImage: "point.topleft.down.to.point.bottomright.curvepath"
            ) {
                StatusBadgePill(
                    text: (matchedPreset?.displayName ?? "Custom").uppercased(),
                    color: matchedPreset == nil ? .purple : .accentColor
                )
            } content: {
                HStack(alignment: .top, spacing: 16) {
                    PressureCurveCanvas(
                        curve: penBinding.pressureCurve,
                        liveInputPressure: viewModel.telemetry.normalizedPressure,
                        liveOutputPressure: viewModel.telemetry.curvedPressure,
                        isPenActive: viewModel.telemetry.inRange
                    )
                    .frame(minWidth: 280)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Presets")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        VStack(spacing: 5) {
                            ForEach(PressureCurvePreset.allCases) { preset in
                                presetButton(preset: preset, isSelected: matchedPreset == preset, pen: pen)
                            }
                        }

                        Divider()

                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text("Live Pressure")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.0f%%", viewModel.telemetry.curvedPressure * 100))
                                    .font(.caption.monospacedDigit().weight(.semibold))
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.18))
                                    Capsule()
                                        .fill(viewModel.telemetry.tipDown ? Color.green : Color.accentColor.opacity(0.45))
                                        .frame(width: geo.size.width * min(max(viewModel.telemetry.curvedPressure, 0), 1))
                                }
                            }
                            .frame(height: 6)

                            Text("\(viewModel.telemetry.rawPressure) / \(spec.maxPressure)")
                                .font(.caption2.monospacedDigit().weight(.medium))
                            Text(String(format: "In %.1f%% → Out %.1f%%", viewModel.telemetry.normalizedPressure * 100, viewModel.telemetry.curvedPressure * 100))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
                    }
                    .frame(width: 172)
                }

                Divider()

                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle().fill(Color.orange).frame(width: 6, height: 6)
                            Text("Tip Activation Threshold")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(String(format: "%.1f%%", pen.pressureCurve.tipThreshold * 100))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: penBinding.pressureCurve.tipThreshold, in: 0...0.30, step: 0.005)
                        Text("Ignores ultra-light nib contact below this level (orange band).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle().fill(Color.purple).frame(width: 6, height: 6)
                            Text("Max Pressure Clamp")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(String(format: "%.0f%%", pen.pressureCurve.maxClamp * 100))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: penBinding.pressureCurve.maxClamp, in: 0.35...1.0, step: 0.01)
                        Text("Reaches 100% output at lighter pressing force (purple band).")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SettingsCard(title: "Stylus Output & Tilt", systemImage: "pencil.and.outline") {
                HStack(alignment: .center, spacing: 20) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Pen Output")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Toggle("Enable pen tip click", isOn: penBinding.tipEnabled)
                        Toggle("Emit macOS tablet metadata", isOn: penBinding.emitTabletEvents)
                            .help("Includes pressure, tilt, and proximity subtype fields on CoreGraphics events.")
                        Toggle("Pressure sensitivity", isOn: penBinding.pressureEnabled)
                            .disabled(!pen.emitTabletEvents)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider()
                        .frame(height: 86)

                    VStack(alignment: .leading, spacing: 9) {
                        Text("Tilt (±60°)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Toggle("Tilt sensitivity", isOn: penBinding.tiltEnabled)
                            .disabled(!pen.emitTabletEvents)
                        Toggle("Invert Tilt X axis", isOn: penBinding.invertTiltX)
                            .disabled(!pen.tiltEnabled || !pen.emitTabletEvents)
                        Toggle("Invert Tilt Y (Cocoa)", isOn: penBinding.invertTiltY)
                            .disabled(!pen.tiltEnabled || !pen.emitTabletEvents)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    TiltReticleView(
                        rawTiltX: viewModel.telemetry.rawTiltX,
                        rawTiltY: viewModel.telemetry.rawTiltY,
                        effectiveTiltX: viewModel.telemetry.effectiveTiltX,
                        effectiveTiltY: viewModel.telemetry.effectiveTiltY,
                        inRange: viewModel.telemetry.inRange
                    )
                    .padding(.horizontal, 6)
                }
            }

            SettingsCard(title: "Pen Barrel Buttons", systemImage: "capsule.portrait") {
                HStack(spacing: 12) {
                    Text("Click Behavior")
                        .font(.subheadline.weight(.medium))
                    Picker("Click Behavior", selection: penBinding.buttonTriggerMode) {
                        ForEach(PenButtonTriggerMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                    Spacer()
                }

                HStack(alignment: .top, spacing: 14) {
                    barrelButtonPanel(
                        title: "Lower Button (B1)",
                        subtitle: "Closer to nib",
                        isPressed: viewModel.telemetry.penButton1Pressed,
                        action: penBinding.button1Action
                    )
                    barrelButtonPanel(
                        title: "Upper Button (B2)",
                        subtitle: "Further from nib",
                        isPressed: viewModel.telemetry.penButton2Pressed,
                        action: penBinding.button2Action
                    )
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 20) {
                        HStack(spacing: 8) {
                            Text("Pan-Scroll Speed")
                                .font(.subheadline)
                            Slider(value: penBinding.panScrollSensitivity, in: 0.2...4.0, step: 0.1)
                                .frame(width: 150)
                            Text(String(format: "%.1f×", pen.panScrollSensitivity))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 34, alignment: .leading)
                        }
                        Spacer()
                        Toggle("Natural pan-scroll direction", isOn: penBinding.naturalPanScroll)
                    }
                    Text("Applies whenever a barrel button or express key is bound to Pan / Scroll.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func presetButton(preset: PressureCurvePreset, isSelected: Bool, pen: PenConfig) -> some View {
        let action = {
            penBinding.pressureCurve.wrappedValue = .preset(
                preset,
                tipThreshold: pen.pressureCurve.tipThreshold,
                maxClamp: pen.pressureCurve.maxClamp
            )
        }
        if isSelected {
            Button(action: action) {
                Text(preset.displayName)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        } else {
            Button(action: action) {
                Text(preset.displayName)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func barrelButtonPanel(
        title: String,
        subtitle: String,
        isPressed: Bool,
        action: Binding<ButtonAction>
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isPressed {
                    StatusBadgePill(text: "PRESSED", color: .green)
                }
            }
            Divider()
            ActionEditorView(action: action, compact: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isPressed ? Color.green.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }
}
