import SwiftUI
import AppKit
import UniformTypeIdentifiers
import DecoMiniCore

// MARK: - 4. Express Keys Tab

struct ExpressKeysTabView: View {
    @Bindable var viewModel: DriverViewModel
    @State private var selectedKeyIndex: Int = 0
    @State private var hoveredSummaryIndex: Int?
    @State private var showResetKeysConfirm = false

    private var profile: TabletProfile {
        viewModel.editingProfile
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsPageHeader(
                title: "Express Keys",
                subtitle: "Assign shortcuts, clicks, modifier holds, or tool toggles to K1–K8"
            ) {
                HStack(spacing: 10) {
                    Toggle("Enabled", isOn: Binding(
                        get: { profile.expressKeysEnabled },
                        set: { enabled in
                            var p = profile
                            p.expressKeysEnabled = enabled
                            viewModel.editingProfile = p
                        }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    Button("Reset Keys…") {
                        showResetKeysConfirm = true
                    }
                    .controlSize(.small)
                }
            }

            SettingsCard(
                title: "Interactive Layout",
                subtitle: "Orientation: \(profile.mapping.rotation.displayName)",
                systemImage: "rectangle.leftthird.inset.filled"
            ) {
                if !profile.expressKeysEnabled {
                    StatusBadgePill(text: "DISABLED", color: .secondary)
                }
            } content: {
                HStack(alignment: .top, spacing: 16) {
                    TabletDiagramView(
                        deviceName: viewModel.currentSpec.shortDisplayName,
                        rotation: profile.mapping.rotation,
                        expressKeys: profile.expressKeys,
                        activeMask: viewModel.telemetry.expressKeyMask,
                        penCursor: (
                            viewModel.telemetry.normalizedX,
                            viewModel.telemetry.normalizedY,
                            viewModel.telemetry.inRange,
                            viewModel.telemetry.tipDown
                        ),
                        selectedKeyIndex: $selectedKeyIndex
                    )
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 6) {
                            Text("Key K\(selectedKeyIndex + 1)")
                                .font(.title3.weight(.bold))
                            if viewModel.telemetry.isExpressKeyPressed(selectedKeyIndex) {
                                StatusBadgePill(text: "PRESSED", color: .green)
                            }
                            Spacer()
                            Text(selectedKeyIndex < 4 ? "Upper bank" : "Lower bank")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Divider()

                        ActionEditorView(action: Binding(
                            get: {
                                let keys = TabletProfile.normalizedExpressKeys(profile.expressKeys)
                                return keys[selectedKeyIndex]
                            },
                            set: { newAction in
                                var p = profile
                                var keys = TabletProfile.normalizedExpressKeys(p.expressKeys)
                                keys[selectedKeyIndex] = newAction
                                p.expressKeys = keys
                                viewModel.editingProfile = p
                            }
                        ))
                    }
                    .padding(13)
                    .frame(width: 274)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.75))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                            )
                    )
                }
                .disabled(!profile.expressKeysEnabled)
                .opacity(profile.expressKeysEnabled ? 1.0 : 0.52)
            }

            SettingsCard(title: "All Bindings Summary", systemImage: "list.bullet.rectangle") {
                let keys = TabletProfile.normalizedExpressKeys(profile.expressKeys)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(0..<8, id: \.self) { idx in
                        let pressed = viewModel.telemetry.isExpressKeyPressed(idx)
                        let selected = selectedKeyIndex == idx
                        let hovered = hoveredSummaryIndex == idx
                        Button {
                            selectedKeyIndex = idx
                        } label: {
                            HStack(spacing: 10) {
                                Text("K\(idx + 1)")
                                    .font(.system(.caption, design: .rounded).weight(.bold))
                                    .frame(width: 28, height: 22)
                                    .background(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .fill(pressed ? Color.green : (selected ? Color.accentColor : Color.secondary.opacity(0.18)))
                                    )
                                    .foregroundStyle(pressed || selected ? .white : .primary)

                                Text(keys[idx].summary)
                                    .font(.subheadline.weight(selected ? .medium : .regular))
                                    .lineLimit(1)

                                Spacer(minLength: 4)

                                Text(keys[idx].category.rawValue)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.12) : (hovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.03)))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(selected ? Color.accentColor.opacity(0.65) : Color.primary.opacity(hovered ? 0.16 : 0.08), lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .onHover { isHovering in
                            hoveredSummaryIndex = isHovering ? idx : (hoveredSummaryIndex == idx ? nil : hoveredSummaryIndex)
                        }
                    }
                }
                .opacity(profile.expressKeysEnabled ? 1.0 : 0.55)
            }
        }
        .confirmationDialog(
            "Reset K1–K8 to default bindings?",
            isPresented: $showResetKeysConfirm,
            titleVisibility: .visible
        ) {
            Button("Reset Keys", role: .destructive) {
                viewModel.resetExpressKeysToDefaults()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This only resets Express Keys on the \"\(profile.name)\" profile.")
        }
        .onChange(of: viewModel.telemetry.expressKeyMask) { _, newMask in
            // Auto-select the physical key if the user presses a single key while on this tab.
            if newMask != 0 && (newMask & (newMask - 1)) == 0 {
                let idx = newMask.trailingZeroBitCount
                if (0..<8).contains(idx) {
                    selectedKeyIndex = idx
                }
            }
        }
    }
}

// MARK: - 5. Profiles Tab

struct ProfilesTabView: View {
    @Bindable var viewModel: DriverViewModel
    @State private var manualBundleID: String = ""
    @State private var profilePendingDelete: TabletProfile?

    private var runningApps: [(name: String, bundleID: String)] {
        let myBundle = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        var list: [(String, String)] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular,
                  let bid = app.bundleIdentifier,
                  bid != myBundle,
                  seen.insert(bid).inserted else { continue }
            list.append((app.localizedName ?? bid, bid))
        }
        return list.sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsPageHeader(
                title: "Profiles",
                subtitle: "Save distinct mappings, pressure curves, and keybindings per app"
            ) {
                HStack(spacing: 8) {
                    Button("+ Illustration Preset") {
                        viewModel.addProfile(preset: .makeDrawingPreset())
                    }
                    .controlSize(.small)
                    Button("+ New Profile") {
                        viewModel.addProfile()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            SettingsCard(title: "Automatic App Switching", systemImage: "app.connected.to.app.below.fill") {
                Toggle("Switch profile automatically when a linked app comes to the foreground", isOn: Binding(
                    get: { viewModel.config.autoSwitchProfiles },
                    set: { viewModel.updateAutoSwitchProfiles($0) }
                ))
                if let appName = viewModel.frontmostAppName, let bid = viewModel.frontmostBundleID {
                    HStack(spacing: 6) {
                        Text("Frontmost:")
                            .foregroundStyle(.secondary)
                        Text("\(appName) (\(bid))")
                            .font(.caption.monospaced())
                        Text("•")
                            .foregroundStyle(.tertiary)
                        Text("Active: \(viewModel.activeRuntimeProfile.name)")
                            .fontWeight(.medium)
                    }
                    .font(.caption)
                }
            }

            HStack(alignment: .top, spacing: 14) {
                SettingsCard(title: "Saved Profiles", systemImage: "square.stack.3d.up") {
                    VStack(spacing: 6) {
                        ForEach(viewModel.config.profiles) { profile in
                            let isSelected = profile.id == viewModel.editingProfileID
                            let isDefault = profile.id == viewModel.config.activeProfileID
                            let isActiveRuntime = profile.id == viewModel.activeRuntimeProfile.id
                            HStack(spacing: 6) {
                                Button {
                                    viewModel.editingProfileID = profile.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 5) {
                                            Text(profile.name)
                                                .font(.subheadline.weight(.semibold))
                                                .lineLimit(1)
                                            if isDefault {
                                                StatusBadgePill(text: "DEFAULT", color: .accentColor)
                                            }
                                            if isActiveRuntime && !isDefault {
                                                StatusBadgePill(text: "ACTIVE", color: .green)
                                            }
                                        }
                                        Text(profileSummary(profile))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button {
                                    viewModel.duplicateProfile(profile.id)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .help("Duplicate profile")

                                Button(role: .destructive) {
                                    profilePendingDelete = profile
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .disabled(viewModel.config.profiles.count <= 1)
                                .help("Delete profile")
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.03))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(isSelected ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.08), lineWidth: 1)
                                    )
                            )
                        }
                    }
                }
                .frame(width: 248)

                SettingsCard(title: "Profile Details", systemImage: "pencil") {
                    let selected = viewModel.editingProfile

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Text("Name")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            TextField("Profile name", text: Binding(
                                get: { selected.name },
                                set: { newName in
                                    var p = selected
                                    p.name = newName
                                    viewModel.editingProfile = p
                                }
                            ))
                            .textFieldStyle(.roundedBorder)

                            if selected.id != viewModel.config.activeProfileID {
                                Button("Make Default") {
                                    viewModel.selectActiveProfile(selected.id)
                                }
                                .controlSize(.small)
                            }
                        }

                        Divider()

                        HStack {
                            Text("Linked macOS Apps (Bundle IDs)")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            if !selected.associatedBundleIDs.isEmpty {
                                Text("\(selected.associatedBundleIDs.count) linked")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if selected.associatedBundleIDs.isEmpty {
                            Text("No apps linked. Add apps below to auto-activate \"\(selected.name)\" whenever you switch to them.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            VStack(spacing: 5) {
                                ForEach(selected.associatedBundleIDs, id: \.self) { bid in
                                    HStack(spacing: 8) {
                                        Text(appDisplayLabel(for: bid))
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        Text(bid)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Button {
                                            var p = selected
                                            p.associatedBundleIDs.removeAll { $0 == bid }
                                            viewModel.editingProfile = p
                                        } label: {
                                            Image(systemName: "minus.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Unlink \(bid)")
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 6)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.045)))
                                }
                            }
                        }

                        HStack(spacing: 8) {
                            Menu("Add Running App…") {
                                let apps = runningApps
                                if apps.isEmpty {
                                    Text("No other apps running")
                                } else {
                                    ForEach(apps, id: \.bundleID) { item in
                                        Button("\(item.name) (\(item.bundleID))") {
                                            addBundleID(item.bundleID)
                                        }
                                        .disabled(selected.associatedBundleIDs.contains(item.bundleID))
                                    }
                                }
                            }
                            .controlSize(.small)

                            Button("Choose .app…") {
                                pickApplicationBundle()
                            }
                            .controlSize(.small)
                        }

                        HStack(spacing: 6) {
                            TextField("Manual bundle ID (e.g. org.krita)", text: $manualBundleID)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.caption, design: .monospaced))
                                .onSubmit { commitManualBundleID() }
                            Button("Add") {
                                commitManualBundleID()
                            }
                            .controlSize(.small)
                            .disabled(manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "Delete profile \"\(profilePendingDelete?.name ?? "")\"?",
            isPresented: Binding(
                get: { profilePendingDelete != nil },
                set: { if !$0 { profilePendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Profile", role: .destructive) {
                if let target = profilePendingDelete {
                    viewModel.deleteProfile(target.id)
                }
                profilePendingDelete = nil
            }
            Button("Cancel", role: .cancel) {
                profilePendingDelete = nil
            }
        } message: {
            Text("Its area mapping, pressure curve, and express key bindings will be removed from config.json.")
        }
    }

    private func profileSummary(_ profile: TabletProfile) -> String {
        let mode = profile.mapping.mode == .absolute ? "Abs" : "Rel"
        let rot = "\(profile.mapping.rotation.rawValue)°"
        let linked = profile.associatedBundleIDs.isEmpty
            ? "No apps"
            : "\(profile.associatedBundleIDs.count) app\(profile.associatedBundleIDs.count == 1 ? "" : "s")"
        return "\(mode) • \(rot) • \(linked)"
    }

    private func commitManualBundleID() {
        let trimmed = manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        addBundleID(trimmed)
        manualBundleID = ""
    }

    private func addBundleID(_ bid: String) {
        var p = viewModel.editingProfile
        guard !p.associatedBundleIDs.contains(bid) else { return }
        p.associatedBundleIDs.append(bid)
        viewModel.editingProfile = p
    }

    private func pickApplicationBundle() {
        let panel = NSOpenPanel()
        panel.title = "Choose Application"
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url), let bid = bundle.bundleIdentifier {
            addBundleID(bid)
        }
    }

    private func appDisplayLabel(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return url.deletingPathExtension().lastPathComponent
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }
}

// MARK: - 6. Diagnostics & Test Pad Tab

struct DiagnosticsTabView: View {
    @Bindable var viewModel: DriverViewModel
    @State private var hideHoverPackets = false

    var body: some View {
        let t = viewModel.telemetry
        let spec = viewModel.currentSpec
        let displayedPackets = DiagnosticLogFormatter.filter(viewModel.packetLog, hideHover: hideHoverPackets)

        VStack(alignment: .leading, spacing: 16) {
            SettingsPageHeader(
                title: "Diagnostics & Test Pad",
                subtitle: "Inspect live decoded telemetry, verify pressure/tilt injection, and capture raw reports"
            ) {
                HStack(spacing: 8) {
                    if spec.hasBattery {
                        Button("Refresh Battery") {
                            viewModel.refreshBattery()
                        }
                    }
                    if spec.requiresInitReport {
                        Button("Re-send Init (02 B0 04)") {
                            viewModel.reinitializeDevice()
                        }
                    }
                }
                .controlSize(.small)
            }

            SettingsCard(title: "Live Decoded Telemetry", systemImage: "dot.radiowaves.left.and.right") {
                if let bat = t.battery {
                    HStack(spacing: 4) {
                        Image(systemName: bat.symbolName)
                        Text(bat.displayText)
                            .monospacedDigit()
                    }
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill((bat.isCritical ? Color.red : (bat.isLow ? Color.orange : Color.green)).opacity(0.16)))
                    .foregroundStyle(bat.isCritical ? .red : (bat.isLow ? .orange : .green))
                    .help("Battery via \(bat.source.rawValue)")
                }
            } content: {
                HStack(alignment: .center, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        LazyVGrid(columns: [
                            GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())
                        ], alignment: .leading, spacing: 8) {
                            metric("Raw X / Y", "\(t.rawX) , \(t.rawY)")
                            metric("Normalized", String(format: "%.3f , %.3f", t.normalizedX, t.normalizedY))
                            metric("Mapped Screen", String(format: "%.0f , %.0f pt", t.screenX, t.screenY))
                            metric("Raw Pressure", "\(t.rawPressure) / \(spec.maxPressure)")
                            metric("Curved Output", String(format: "%.1f%%", t.curvedPressure * 100))
                            metric("Poll Rate / Total", String(format: "%.0f Hz • %llu", t.reportRateHz, t.totalPackets))
                        }

                        // Split into two clean rows so pills never overflow at minimum window width.
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text("Stylus")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 40, alignment: .leading)
                                statePill("IN RANGE", active: t.inRange, color: .blue)
                                statePill("TIP", active: t.tipDown, color: .green)
                                statePill("B1", active: t.penButton1Pressed, color: .orange)
                                statePill("B2", active: t.penButton2Pressed, color: .orange)
                                statePill("ERASER", active: t.effectiveEraser, color: .pink)
                                Spacer()
                            }
                            HStack(spacing: 5) {
                                Text("Keys")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 40, alignment: .leading)
                                ForEach(0..<8, id: \.self) { i in
                                    statePill("K\(i + 1)", active: t.isExpressKeyPressed(i), color: .green)
                                }
                                Spacer()
                            }
                        }
                    }

                    TiltReticleView(
                        rawTiltX: t.rawTiltX,
                        rawTiltY: t.rawTiltY,
                        effectiveTiltX: t.effectiveTiltX,
                        effectiveTiltY: t.effectiveTiltY,
                        inRange: t.inRange
                    )
                }
            }

            SettingsCard(title: "Pressure & Tilt Test Canvas", systemImage: "paintbrush.pointed") {
                SketchTestCanvas(telemetry: t)
            }

            SettingsCard(
                title: "Raw HID Packet Log",
                subtitle: viewModel.currentSpec.packetLogSubtitle,
                systemImage: "terminal"
            ) {
                Text(hideHoverPackets
                     ? "\(displayedPackets.count) shown • \(viewModel.packetLog.count) buffered"
                     : "\(viewModel.packetLog.count) buffered")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            } content: {
                HStack(spacing: 8) {
                    Toggle(isOn: $viewModel.packetCaptureEnabled) {
                        Label(
                            viewModel.packetCaptureEnabled ? "Capturing…" : "Capture Packets",
                            systemImage: viewModel.packetCaptureEnabled ? "record.circle.fill" : "record.circle"
                        )
                    }
                    .toggleStyle(.button)
                    .tint(viewModel.packetCaptureEnabled ? .red : .accentColor)
                    .controlSize(.small)

                    Toggle(isOn: $hideHoverPackets) {
                        Label("Hide Hover", systemImage: hideHoverPackets ? "eye.slash.fill" : "eye.slash")
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Hide plain pen hover packets so button presses and Express Keys stand out")

                    Button {
                        viewModel.savePacketLogToFile(hideHover: hideHoverPackets)
                    } label: {
                        Label("Save Log…", systemImage: "square.and.arrow.down")
                    }
                    .controlSize(.small)
                    .disabled(displayedPackets.isEmpty)

                    Button("Copy Log") {
                        viewModel.copyPacketLogToClipboard(hideHover: hideHoverPackets)
                    }
                    .controlSize(.small)
                    .disabled(displayedPackets.isEmpty)

                    Button("Clear") {
                        viewModel.clearPacketLog()
                    }
                    .controlSize(.small)
                    .disabled(viewModel.packetLog.isEmpty)

                    Spacer()
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if viewModel.packetLog.isEmpty {
                            Text(viewModel.packetCaptureEnabled
                                 ? "Waiting for packets — hover pen over tablet or press K1–K8…"
                                 : "Click \"Capture Packets\" to inspect raw HID hex reports.")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .padding(12)
                        } else if displayedPackets.isEmpty {
                            Text("All \(viewModel.packetLog.count) buffered packets are hover packets. Press a pen button or Express Key, or turn off \"Hide Hover\".")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .padding(12)
                        } else {
                            ForEach(displayedPackets.reversed()) { entry in
                                HStack(spacing: 10) {
                                    Text(String(format: "#%-6llu", entry.id))
                                        .foregroundStyle(.tertiary)
                                    Text(entry.hexString)
                                        .foregroundStyle(.primary)
                                        .frame(width: 268, alignment: .leading)
                                    Text(entry.summary)
                                        .foregroundStyle(packetSummaryColor(entry.summary))
                                        .lineLimit(1)
                                    Spacer()
                                }
                                .font(.system(size: 10.5, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
                .frame(height: 196)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        )
                )
            }
        }
    }

    private func packetSummaryColor(_ summary: String) -> Color {
        if summary.hasPrefix("AUX") { return .green }
        if summary.hasPrefix("BLE_KEY") { return .green }
        if summary.hasPrefix("BATTERY") { return .teal }
        if summary.hasPrefix("PEN") { return .accentColor }
        if summary.hasPrefix("OUT") { return .orange }
        if summary.hasPrefix("INIT") { return .purple }
        return .secondary
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    private func statePill(_ label: String, active: Bool, color: Color) -> some View {
        Text(label)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(active ? color : Color.secondary.opacity(0.14)))
            .foregroundStyle(active ? .white : .secondary)
    }
}
