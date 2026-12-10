import SwiftUI
import AppKit
import DecoMiniCore

/// Native keystroke capture control supporting both key+modifier shortcuts (e.g. `⇧⌘Z`)
/// and standalone modifier holds (tap & release `⇧`, `⌥`, `⌘`, `⌃`).
struct ShortcutRecorderView: View {
    @Binding var shortcut: KeyShortcut
    @State private var isRecording = false
    @State private var liveModifiers: [ModifierKey] = []

    private var buttonLabel: String {
        if !isRecording {
            return shortcut.displayString
        }
        if !liveModifiers.isEmpty {
            return liveModifiers.map(\.symbol).joined() + " …"
        }
        return "Press keys or modifier… (Esc)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                isRecording.toggle()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isRecording ? "record.circle.fill" : "command")
                        .foregroundStyle(isRecording ? .red : .secondary)
                    Text(buttonLabel)
                        .font(.system(.callout, design: .rounded).weight(.medium))
                        .lineLimit(1)
                        .frame(minWidth: 120, alignment: .center)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isRecording ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: isRecording ? 1.5 : 1)
                )
            }
            .buttonStyle(.plain)
            .help("Click, then press a key shortcut or tap a modifier key (⇧ ⌥ ⌘ ⌃) for a modifier-only hold. Press Esc to cancel.")
            .background(
                ShortcutKeyCaptureBridge(
                    isRecording: $isRecording,
                    liveModifiers: $liveModifiers,
                    onCaptured: { captured in
                        shortcut = captured
                        liveModifiers = []
                        isRecording = false
                    }
                )
            )

            if !shortcut.isEmpty {
                Button {
                    shortcut = KeyShortcut()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear shortcut")
            }
        }
    }
}

private struct ShortcutKeyCaptureBridge: NSViewRepresentable {
    @Binding var isRecording: Bool
    @Binding var liveModifiers: [ModifierKey]
    let onCaptured: (KeyShortcut) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isRecording: $isRecording, liveModifiers: $liveModifiers, onCaptured: onCaptured)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.anchorView = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.anchorView = nsView
        context.coordinator.onCaptured = onCaptured
        if isRecording {
            context.coordinator.startMonitoring()
        } else {
            context.coordinator.stopMonitoring()
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stopMonitoring()
    }

    @MainActor
    final class Coordinator {
        var isRecording: Binding<Bool>
        var liveModifiers: Binding<[ModifierKey]>
        var onCaptured: (KeyShortcut) -> Void
        weak var anchorView: NSView?

        private var eventMonitor: Any?
        private var resignObserver: NSObjectProtocol?
        private var peakModifiers: [ModifierKey] = []

        init(
            isRecording: Binding<Bool>,
            liveModifiers: Binding<[ModifierKey]>,
            onCaptured: @escaping (KeyShortcut) -> Void
        ) {
            self.isRecording = isRecording
            self.liveModifiers = liveModifiers
            self.onCaptured = onCaptured
        }

        func startMonitoring() {
            guard eventMonitor == nil else { return }
            peakModifiers = []
            liveModifiers.wrappedValue = []

            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self else { return event }

                // Clicking anywhere outside the recorder cancels cleanly so keystrokes aren't swallowed.
                if event.type == .leftMouseDown || event.type == .rightMouseDown {
                    if let view = self.anchorView, let win = view.window, event.window === win {
                        let local = view.convert(event.locationInWindow, from: nil)
                        if !view.bounds.insetBy(dx: -4, dy: -4).contains(local) {
                            self.cancelRecording()
                        }
                    } else {
                        self.cancelRecording()
                    }
                    return event
                }

                if event.type == .flagsChanged {
                    let mods = Self.extractModifiers(from: event.modifierFlags)
                    self.liveModifiers.wrappedValue = mods
                    if mods.count > self.peakModifiers.count {
                        self.peakModifiers = mods
                    } else if mods.isEmpty && !self.peakModifiers.isEmpty {
                        // Released standalone modifier(s) without pressing a regular key -> modifier-only hold.
                        let captured = KeyShortcut(keyCode: nil, modifiers: self.peakModifiers)
                        self.stopMonitoring()
                        self.onCaptured(captured)
                    }
                    return nil
                }

                // .keyDown
                let keyCode = event.keyCode
                let mods = Self.extractModifiers(from: event.modifierFlags)

                // Bare Escape cancels recording cleanly.
                if keyCode == VirtualKeyCode.escape && mods.isEmpty {
                    self.cancelRecording()
                    return nil
                }

                // Ignore standalone modifier keyDown if macOS ever emits one.
                if VirtualKeyCode.isModifier(keyCode) {
                    return nil
                }

                let captured = KeyShortcut(keyCode: keyCode, modifiers: mods)
                self.stopMonitoring()
                self.onCaptured(captured)
                return nil
            }

            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: anchorView?.window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.cancelRecording()
                }
            }
        }

        func cancelRecording() {
            stopMonitoring()
            if isRecording.wrappedValue {
                isRecording.wrappedValue = false
            }
        }

        func stopMonitoring() {
            if let eventMonitor {
                NSEvent.removeMonitor(eventMonitor)
                self.eventMonitor = nil
            }
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
            peakModifiers = []
            if !liveModifiers.wrappedValue.isEmpty {
                liveModifiers.wrappedValue = []
            }
        }

        private static func extractModifiers(from rawFlags: NSEvent.ModifierFlags) -> [ModifierKey] {
            let flags = rawFlags.intersection(.deviceIndependentFlagsMask)
            var mods: [ModifierKey] = []
            if flags.contains(.control) { mods.append(.control) }
            if flags.contains(.option) { mods.append(.option) }
            if flags.contains(.shift) { mods.append(.shift) }
            if flags.contains(.command) { mods.append(.command) }
            return mods
        }
    }
}

/// Reusable action configuration editor used for Express Keys (K1–K8) and Pen Barrel Buttons (B1–B2).
struct ActionEditorView: View {
    @Binding var action: ButtonAction
    var compact: Bool = false

    private let quickShortcuts: [(label: String, shortcut: KeyShortcut)] = [
        ("⌘Z", KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command])),
        ("⇧⌘Z", KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command, .shift])),
        ("Space", KeyShortcut(keyCode: VirtualKeyCode.space, modifiers: [])),
        ("[", KeyShortcut(keyCode: VirtualKeyCode.leftBracket, modifiers: [])),
        ("]", KeyShortcut(keyCode: VirtualKeyCode.rightBracket, modifiers: [])),
        ("⌘+", KeyShortcut(keyCode: VirtualKeyCode.equal, modifiers: [.command])),
        ("⌘-", KeyShortcut(keyCode: VirtualKeyCode.minus, modifiers: [.command])),
        ("B", KeyShortcut(keyCode: VirtualKeyCode.b, modifiers: [])),
        ("E", KeyShortcut(keyCode: VirtualKeyCode.e, modifiers: [])),
        ("⇧ Hold", KeyShortcut(keyCode: nil, modifiers: [.shift])),
        ("⌥ Hold", KeyShortcut(keyCode: nil, modifiers: [.option])),
        ("⌘ Hold", KeyShortcut(keyCode: nil, modifiers: [.command]))
    ]

    private let compactQuickShortcuts: [(label: String, shortcut: KeyShortcut)] = [
        ("Space", KeyShortcut(keyCode: VirtualKeyCode.space, modifiers: [])),
        ("⌘Z", KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command])),
        ("⇧ Hold", KeyShortcut(keyCode: nil, modifiers: [.shift])),
        ("⌥ Hold", KeyShortcut(keyCode: nil, modifiers: [.option])),
        ("⌘ Hold", KeyShortcut(keyCode: nil, modifiers: [.command]))
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Action", selection: categoryBinding) {
                ForEach(ButtonAction.Category.allCases) { cat in
                    Text(cat.rawValue).tag(cat)
                }
            }
            .pickerStyle(.menu)

            switch action {
            case .keyShortcut(let shortcut):
                HStack {
                    Text("Shortcut")
                        .foregroundStyle(.secondary)
                    Spacer()
                    ShortcutRecorderView(shortcut: Binding(
                        get: { shortcut },
                        set: { action = .keyShortcut($0) }
                    ))
                }

                let presets = compact ? compactQuickShortcuts : quickShortcuts
                VStack(alignment: .leading, spacing: 5) {
                    Text(compact ? "Quick presets" : "Quick presets & modifier holds")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 5)], spacing: 5) {
                        ForEach(presets, id: \.label) { item in
                            Button(item.label) {
                                action = .keyShortcut(item.shortcut)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }

            case .mouseButton(let btn):
                Picker("Button", selection: Binding(
                    get: { btn },
                    set: { action = .mouseButton($0) }
                )) {
                    ForEach(MouseButtonAction.allCases) { m in
                        Text(m.displayName).tag(m)
                    }
                }

            case .scroll(let dir, let lines):
                HStack {
                    Picker("Direction", selection: Binding(
                        get: { dir },
                        set: { action = .scroll(direction: $0, lines: lines) }
                    )) {
                        ForEach(ScrollDirection.allCases) { d in
                            Text(d.displayName).tag(d)
                        }
                    }
                    Stepper("\(lines) lines", value: Binding(
                        get: { lines },
                        set: { action = .scroll(direction: dir, lines: $0) }
                    ), in: 1...24)
                    .fixedSize()
                }

            case .panScroll:
                Text("Hold this button and slide the pen to smoothly pan/scroll the window under the cursor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .toggleEraser:
                Text("Toggles the stylus proximity transducer between Pen and Eraser.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .holdEraser:
                Text("Switches the stylus to Eraser mode while held.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .precisionMode:
                Text("Slows pointer tracking while held for fine detail work (scale set in Area & Mapping).")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .cycleDisplay:
                Text("Cycles the mapped target between your connected displays.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .toggleMappingMode:
                Text("Switches between Absolute (Pen) and Relative (Mouse) tracking.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

            case .disabled:
                EmptyView()
            }
        }
    }

    private var categoryBinding: Binding<ButtonAction.Category> {
        Binding(
            get: { action.category },
            set: { newCat in
                if newCat != action.category {
                    action = ButtonAction.defaultFor(category: newCat)
                }
            }
        )
    }
}
