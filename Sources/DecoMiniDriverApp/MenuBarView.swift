import SwiftUI
import DecoMiniCore

struct MenuBarView: View {
    @Bindable var viewModel: DriverViewModel
    let openSettings: (SettingsTab?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if let update = viewModel.updateManager.availableUpdateInfo, viewModel.updateManager.hasAvailableUpdate {
                updateAvailableBanner(update)
            }

            if !viewModel.conflicts.isEmpty && !viewModel.config.dryRunMode {
                conflictBanner
            }

            if viewModel.showPermissionAttentionBanner {
                permissionBanner
            }

            Divider()

            controlsSection

            if viewModel.telemetry.connectedDevice != nil {
                liveStrip
            }

            Divider()

            footerSection
        }
        .padding(14)
        .frame(width: 320)
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.16))
                    .frame(width: 34, height: 34)
                Image(systemName: viewModel.menuBarSymbolName)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(statusColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.telemetry.connectedDevice?.spec.name ?? "XP-Pen Deco Tablet")
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                    Text(statusSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let bat = viewModel.telemetry.battery {
                        HStack(spacing: 3) {
                            Image(systemName: bat.symbolName)
                            Text(bat.compactText)
                                .monospacedDigit()
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(batteryTint(for: bat).opacity(0.16)))
                        .foregroundStyle(batteryTint(for: bat))
                        .help("Battery: \(bat.displayText) via \(bat.source.rawValue)")
                    }
                    if viewModel.telemetry.reportRateHz > 5 {
                        Text("\(Int(viewModel.telemetry.reportRateHz.rounded())) Hz")
                            .font(.caption2.monospacedDigit())
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.14)))
                    }
                }
            }

            Spacer(minLength: 4)

            Toggle("", isOn: Binding(
                get: { viewModel.config.driverEnabled },
                set: { viewModel.updateDriverEnabled($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .labelsHidden()
            .help("Enable or pause tablet input")
        }
    }

    private func updateAvailableBanner(_ info: ReleaseUpdateInfo) -> some View {
        Button {
            openSettings(.overview)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update Available — v\(info.version.description)")
                        .font(.caption.weight(.semibold))
                    Text("Open Overview to download and install")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    private var conflictBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Another tablet driver is running")
                        .font(.caption.weight(.semibold))
                    Text(viewModel.conflicts.map(\.name).joined(separator: ", "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
            }
            HStack(spacing: 6) {
                Button("Monitor-Only") {
                    viewModel.updateDryRunMode(true)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.mini)

                Button("How to Stop…") {
                    openSettings(.overview)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.orange.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
        )
    }

    private var permissionBanner: some View {
        Button {
            openSettings(.overview)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "lock.shield.fill")
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 1) {
                    Text("macOS Permissions Needed")
                        .font(.caption.weight(.semibold))
                    Text(missingPermissionsText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.yellow.opacity(0.10))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.yellow.opacity(0.35), lineWidth: 1))
            )
        }
        .buttonStyle(.plain)
    }

    private var controlsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Profile")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if viewModel.isAutoSwitchedProfile {
                    Text("AUTO")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Picker("", selection: Binding(
                    get: { viewModel.activeRuntimeProfile.id },
                    set: { viewModel.selectActiveProfile($0) }
                )) {
                    ForEach(viewModel.config.profiles) { profile in
                        Text(profile.name).tag(profile.id)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
            }

            HStack {
                Text("Display")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: activeDisplayBinding) {
                    Text("Primary Display").tag(DisplayTarget.primary)
                    if viewModel.displays.count > 1 {
                        Text("All Displays").tag(DisplayTarget.allDisplays)
                        Divider()
                        ForEach(viewModel.displays) { d in
                            Text(d.name).tag(DisplayTarget.display(id: d.id, name: d.name))
                        }
                    }
                    let current = activeDisplayBinding.wrappedValue
                    if viewModel.isDisconnectedDisplayTarget(current) {
                        Divider()
                        Text("\(current.displayName) (Disconnected)").tag(current)
                    }
                }
                .labelsHidden()
                .frame(width: 170)
            }

            Picker("Mode", selection: activeModeBinding) {
                Text("Absolute").tag(MappingMode.absolute)
                Text("Relative").tag(MappingMode.relative)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Toggle(isOn: Binding(
                get: { viewModel.config.dryRunMode },
                set: { viewModel.updateDryRunMode($0) }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Monitor-Only (Dry Run)")
                        .font(.subheadline)
                    Text("Decode packets without injecting cursor/key events")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
        }
    }

    private var liveStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Pressure")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if viewModel.telemetry.effectiveEraser {
                    pill("ERASER", color: .pink)
                }
                if viewModel.telemetry.precisionModeActive {
                    pill("PRECISION", color: .blue)
                }
                if viewModel.telemetry.panScrollActive {
                    pill("SCROLL", color: .purple)
                }
                Spacer()
                Text(String(format: "%.0f%%", viewModel.telemetry.curvedPressure * 100))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.18))
                    Capsule()
                        .fill(viewModel.telemetry.tipDown ? Color.accentColor : Color.secondary.opacity(0.4))
                        .frame(width: geo.size.width * min(max(viewModel.telemetry.curvedPressure, 0), 1))
                }
            }
            .frame(height: 6)

            if viewModel.telemetry.expressKeyMask != 0 {
                HStack(spacing: 4) {
                    Text("Keys:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(0..<8, id: \.self) { i in
                        if viewModel.telemetry.isExpressKeyPressed(i) {
                            pill("K\(i + 1)", color: .green)
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
        )
    }

    private var footerSection: some View {
        VStack(spacing: 4) {
            menuRowButton("Settings…", systemImage: "slider.horizontal.3", shortcut: "⌘,") {
                openSettings(nil)
            }
            menuRowButton("Diagnostics & Test Pad", systemImage: "waveform.path.ecg", shortcut: nil) {
                openSettings(.diagnostics)
            }
            menuRowButton("Reveal config.json", systemImage: "doc.text", shortcut: nil) {
                viewModel.revealConfigInFinder()
            }
            Divider().padding(.vertical, 2)
            menuRowButton("Quit DecoMiniDriver", systemImage: "power", shortcut: "⌘Q") {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func menuRowButton(_ title: String, systemImage: String, shortcut: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 16)
                    .foregroundStyle(.secondary)
                Text(title)
                    .font(.subheadline)
                Spacer()
                if let shortcut {
                    Text(shortcut)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(HoverHighlightButtonStyle())
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .bold, design: .rounded))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.2)))
            .foregroundStyle(color)
    }

    private var statusColor: Color {
        if viewModel.telemetry.connectedDevice == nil { return .secondary }
        if !viewModel.config.driverEnabled { return .gray }
        if viewModel.config.dryRunMode { return .orange }
        if viewModel.telemetry.connectedDevice?.initReportSucceeded == false { return .red }
        return .green
    }

    private func batteryTint(for status: BatteryStatus) -> Color {
        if status.isCharging == true { return .green }
        if status.isCritical { return .red }
        if status.isLow { return .orange }
        return .green
    }

    private var statusSubtitle: String {
        guard let dev = viewModel.telemetry.connectedDevice else {
            return "Disconnected — waiting for USB / Bluetooth"
        }
        if !viewModel.config.driverEnabled { return "Paused" }
        if viewModel.config.dryRunMode { return "Connected • Monitor-Only" }
        if dev.spec.requiresInitReport && !dev.initReportSucceeded { return "Connected • Init failed" }
        let transportTag = dev.spec.transport.isWireless ? "Bluetooth • " : ""
        return viewModel.telemetry.inRange
            ? (viewModel.telemetry.tipDown ? "\(transportTag)Drawing" : "\(transportTag)Pen hovering")
            : "\(transportTag)Connected • Ready"
    }

    private var missingPermissionsText: String {
        var list: [String] = []
        switch viewModel.inputMonitoringState {
        case .blocked:
            list.append("Input Monitoring (blocked)")
        case .denied, .unknown:
            list.append("Input Monitoring")
        case .granted, .activeViaVendorHID:
            break
        }
        if !viewModel.permissions.accessibilityGranted {
            list.append("Accessibility")
        }
        return list.joined(separator: " & ")
    }

    private var activeDisplayBinding: Binding<DisplayTarget> {
        Binding(
            get: { viewModel.resolvedPickerDisplayTarget(for: viewModel.activeRuntimeProfile.mapping.displayTarget) },
            set: { newTarget in
                let targetID = viewModel.activeRuntimeProfile.id
                if let idx = viewModel.config.profiles.firstIndex(where: { $0.id == targetID }) {
                    viewModel.config.profiles[idx].mapping.displayTarget = newTarget
                    viewModel.didMutateConfig(immediate: true)
                }
            }
        )
    }

    private var activeModeBinding: Binding<MappingMode> {
        Binding(
            get: { viewModel.activeRuntimeProfile.mapping.mode },
            set: { newMode in
                let targetID = viewModel.activeRuntimeProfile.id
                if let idx = viewModel.config.profiles.firstIndex(where: { $0.id == targetID }) {
                    viewModel.config.profiles[idx].mapping.mode = newMode
                    viewModel.didMutateConfig(immediate: true)
                }
            }
        )
    }
}

private struct HoverHighlightButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(configuration.isPressed ? Color.accentColor.opacity(0.22) : (hovering ? Color.primary.opacity(0.08) : Color.clear))
            )
            .onHover { hovering = $0 }
    }
}
