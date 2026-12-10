import Foundation

/// Normalized rectangle inside `[0, 1] x [0, 1]` with top-left origin.
public struct NormalizedRect: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// Clamps coordinates and enforces a minimum size (`0.05` = 5%).
    public func clamped(minSize: Double = 0.05) -> NormalizedRect {
        let w = min(max(width, minSize), 1.0)
        let h = min(max(height, minSize), 1.0)
        let cx = min(max(x, 0.0), 1.0 - w)
        let cy = min(max(y, 0.0), 1.0 - h)
        return NormalizedRect(x: cx, y: cy, width: w, height: h)
    }

    /// Computes a centered sub-rectangle matching `targetAspect` (`width / height`)
    /// inside a physical surface whose aspect ratio is `surfaceAspect`.
    public static func aspectMatched(surfaceAspect: Double, targetAspect: Double) -> NormalizedRect {
        guard surfaceAspect > 0, targetAspect > 0 else { return .full }
        if surfaceAspect > targetAspect {
            // Surface is wider than target: crop horizontally.
            let w = targetAspect / surfaceAspect
            return NormalizedRect(x: (1.0 - w) * 0.5, y: 0.0, width: w, height: 1.0)
        } else {
            // Surface is taller than target: crop vertically.
            let h = surfaceAspect / targetAspect
            return NormalizedRect(x: 0.0, y: (1.0 - h) * 0.5, width: 1.0, height: h)
        }
    }
}

/// Clockwise physical rotation of the tablet.
public enum TabletRotation: Int, Codable, Sendable, CaseIterable, Identifiable {
    case deg0 = 0
    case deg90 = 90
    case deg180 = 180
    case deg270 = 270

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .deg0: return "0° (Right-Handed)"
        case .deg90: return "90° (Portrait CW)"
        case .deg180: return "180° (Left-Handed)"
        case .deg270: return "270° (Portrait CCW)"
        }
    }

    public var isPortrait: Bool {
        self == .deg90 || self == .deg270
    }
}

/// Pointer tracking mode.
public enum MappingMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case absolute
    case relative

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .absolute: return "Absolute (Pen)"
        case .relative: return "Relative (Mouse / Trackpad)"
        }
    }
}

/// Which display(s) the tablet area maps onto.
public enum DisplayTarget: Codable, Sendable, Equatable, Hashable {
    case primary
    case allDisplays
    case display(id: UInt32, name: String)

    private enum CodingKeys: String, CodingKey {
        case kind, id, name
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "allDisplays":
            self = .allDisplays
        case "display":
            let id = try container.decode(UInt32.self, forKey: .id)
            let name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Display \(id)"
            self = .display(id: id, name: name)
        default:
            self = .primary
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .primary:
            try container.encode("primary", forKey: .kind)
        case .allDisplays:
            try container.encode("allDisplays", forKey: .kind)
        case .display(let id, let name):
            try container.encode("display", forKey: .kind)
            try container.encode(id, forKey: .id)
            try container.encode(name, forKey: .name)
        }
    }

    public var displayName: String {
        switch self {
        case .primary: return "Primary Display"
        case .allDisplays: return "All Displays (Combined)"
        case .display(_, let name): return name
        }
    }
}

/// Controls when pen barrel button mouse clicks fire.
public enum PenButtonTriggerMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case hoverClick
    case tipContactClick

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .hoverClick: return "Hover Click (Immediate)"
        case .tipContactClick: return "Click & Tap (Requires Tip Contact)"
        }
    }
}

/// Tablet & display coordinate mapping configuration.
public struct AreaMappingConfig: Codable, Sendable, Equatable {
    public var mode: MappingMode
    public var rotation: TabletRotation
    public var displayTarget: DisplayTarget
    public var lockAspectRatio: Bool
    /// Active region on the tablet surface (normalized 0..1, in logical/rotated tablet space).
    public var tabletArea: NormalizedRect
    /// Target region inside the selected display(s) (normalized 0..1).
    public var screenArea: NormalizedRect
    /// Speed multiplier used in relative mode (points per mm of pen movement).
    public var relativeSensitivity: Double
    /// Factor applied when holding a key bound to `precisionMode` (0.1..0.8).
    public var precisionScale: Double
    /// 1-Euro smoothing strength in `[0.0, 1.0]` (`0` = raw unfiltered input).
    public var smoothing: Double

    public init(
        mode: MappingMode = .absolute,
        rotation: TabletRotation = .deg0,
        displayTarget: DisplayTarget = .primary,
        lockAspectRatio: Bool = false,
        tabletArea: NormalizedRect = .full,
        screenArea: NormalizedRect = .full,
        relativeSensitivity: Double = 10.0,
        precisionScale: Double = 0.35,
        smoothing: Double = 0.0
    ) {
        self.mode = mode
        self.rotation = rotation
        self.displayTarget = displayTarget
        self.lockAspectRatio = lockAspectRatio
        self.tabletArea = tabletArea.clamped()
        self.screenArea = screenArea.clamped()
        self.relativeSensitivity = min(max(relativeSensitivity, 1.0), 40.0)
        self.precisionScale = min(max(precisionScale, 0.1), 0.8)
        self.smoothing = min(max(smoothing, 0.0), 1.0)
    }
}

/// Stylus pressure, tilt, and barrel button configuration.
public struct PenConfig: Codable, Sendable, Equatable {
    public var tipEnabled: Bool
    public var emitTabletEvents: Bool
    public var pressureEnabled: Bool
    public var tiltEnabled: Bool
    public var invertTiltX: Bool
    /// macOS Cocoa NSEvent.tilt.y is +1 toward the top of the screen; XP-Pen raw Y tilt is + toward user.
    public var invertTiltY: Bool
    public var pressureCurve: PressureCurveConfig
    public var buttonTriggerMode: PenButtonTriggerMode
    /// Lower barrel button (closer to nib).
    public var button1Action: ButtonAction
    /// Upper barrel button.
    public var button2Action: ButtonAction
    /// Pan/drag-scroll speed multiplier when a button is bound to `panScroll`.
    public var panScrollSensitivity: Double
    /// Reverses pan-scroll direction (natural scrolling feel).
    public var naturalPanScroll: Bool

    public init(
        tipEnabled: Bool = true,
        emitTabletEvents: Bool = true,
        pressureEnabled: Bool = true,
        tiltEnabled: Bool = true,
        invertTiltX: Bool = false,
        invertTiltY: Bool = true,
        pressureCurve: PressureCurveConfig = PressureCurveConfig(),
        buttonTriggerMode: PenButtonTriggerMode = .hoverClick,
        button1Action: ButtonAction = .mouseButton(.right),
        button2Action: ButtonAction = .toggleEraser,
        panScrollSensitivity: Double = 1.0,
        naturalPanScroll: Bool = true
    ) {
        self.tipEnabled = tipEnabled
        self.emitTabletEvents = emitTabletEvents
        self.pressureEnabled = pressureEnabled
        self.tiltEnabled = tiltEnabled
        self.invertTiltX = invertTiltX
        self.invertTiltY = invertTiltY
        self.pressureCurve = pressureCurve
        self.buttonTriggerMode = buttonTriggerMode
        self.button1Action = button1Action
        self.button2Action = button2Action
        self.panScrollSensitivity = min(max(panScrollSensitivity, 0.2), 5.0)
        self.naturalPanScroll = naturalPanScroll
    }
}

/// Complete named profile (optionally auto-activated for specific macOS application bundle IDs).
public struct TabletProfile: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    /// Bundle identifiers (e.g. `org.krita`, `com.adobe.Photoshop`) that auto-activate this profile.
    public var associatedBundleIDs: [String]
    public var mapping: AreaMappingConfig
    public var pen: PenConfig
    /// Express keys K1..K8 (index 0 = top-most key in 0° orientation).
    public var expressKeys: [ButtonAction]
    public var expressKeysEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        associatedBundleIDs: [String] = [],
        mapping: AreaMappingConfig = AreaMappingConfig(),
        pen: PenConfig = PenConfig(),
        expressKeys: [ButtonAction] = TabletProfile.defaultExpressKeys,
        expressKeysEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.associatedBundleIDs = associatedBundleIDs
        self.mapping = mapping
        self.pen = pen
        self.expressKeys = Self.normalizedExpressKeys(expressKeys)
        self.expressKeysEnabled = expressKeysEnabled
    }

    public static func normalizedExpressKeys(_ keys: [ButtonAction]) -> [ButtonAction] {
        var result = Array(keys.prefix(8))
        while result.count < 8 {
            result.append(defaultExpressKeys[result.count])
        }
        return result
    }

    /// Sensible drawing defaults matching XP-Pen Deco mini7's 8 express keys (K1–K8).
    public static let defaultExpressKeys: [ButtonAction] = [
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.b, modifiers: [])),                     // K1: Brush
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.e, modifiers: [])),                     // K2: Eraser
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.equal, modifiers: [.command])),         // K3: Zoom In
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.minus, modifiers: [.command])),         // K4: Zoom Out
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command])),             // K5: Undo
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command, .shift])),     // K6: Redo
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.leftBracket, modifiers: [])),           // K7: Brush Smaller
        .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.rightBracket, modifiers: []))           // K8: Brush Larger
    ]

    public static func makeDefault() -> TabletProfile {
        TabletProfile(
            name: "Default",
            associatedBundleIDs: [],
            mapping: AreaMappingConfig(),
            pen: PenConfig(),
            expressKeys: defaultExpressKeys,
            expressKeysEnabled: true
        )
    }

    public static func makeDrawingPreset() -> TabletProfile {
        TabletProfile(
            name: "Illustration",
            associatedBundleIDs: ["org.krita", "com.adobe.Photoshop", "jp.co.celsys.CLIPSTUDIOPAINT"],
            mapping: AreaMappingConfig(lockAspectRatio: true, smoothing: 0.28),
            pen: PenConfig(
                pressureCurve: .preset(.soft),
                button1Action: .mouseButton(.right),
                button2Action: .panScroll
            ),
            expressKeys: [
                .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command])),
                .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.z, modifiers: [.command, .shift])),
                .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.leftBracket, modifiers: [])),
                .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.rightBracket, modifiers: [])),
                .keyShortcut(KeyShortcut(keyCode: VirtualKeyCode.space, modifiers: [])),
                .keyShortcut(KeyShortcut(keyCode: nil, modifiers: [.shift])),
                .keyShortcut(KeyShortcut(keyCode: nil, modifiers: [.option])),
                .toggleEraser
            ]
        )
    }
}

/// Top-level persisted JSON configuration file (`config.json`).
public struct DriverConfig: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var driverEnabled: Bool
    /// Monitor-only mode reads & decodes live HID packets without injecting macOS mouse/keyboard events.
    public var dryRunMode: Bool
    /// Attempts exclusive access (`kIOHIDOptionsTypeSeizeDevice`) when opening the 0xFF0A HID interface.
    public var seizeDevice: Bool
    /// Automatically switches profiles based on the frontmost macOS application.
    public var autoSwitchProfiles: Bool
    /// Shows the status icon in the macOS menu bar. When `false`, the driver runs headless until reopened.
    public var showMenuBarIcon: Bool
    /// Fallback/manually selected profile ID.
    public var activeProfileID: UUID
    public var profiles: [TabletProfile]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case driverEnabled
        case dryRunMode
        case seizeDevice
        case autoSwitchProfiles
        case showMenuBarIcon
        case activeProfileID
        case profiles
    }

    public init(
        schemaVersion: Int = DriverConfig.currentSchemaVersion,
        driverEnabled: Bool = true,
        dryRunMode: Bool = false,
        seizeDevice: Bool = false,
        autoSwitchProfiles: Bool = true,
        showMenuBarIcon: Bool = true,
        activeProfileID: UUID? = nil,
        profiles: [TabletProfile]? = nil
    ) {
        let initialProfiles = (profiles?.isEmpty == false) ? profiles! : [TabletProfile.makeDefault()]
        self.schemaVersion = schemaVersion
        self.driverEnabled = driverEnabled
        self.dryRunMode = dryRunMode
        self.seizeDevice = seizeDevice
        self.autoSwitchProfiles = autoSwitchProfiles
        self.showMenuBarIcon = showMenuBarIcon
        self.profiles = initialProfiles.map { profile in
            var copy = profile
            copy.expressKeys = TabletProfile.normalizedExpressKeys(profile.expressKeys)
            return copy
        }
        if let id = activeProfileID, self.profiles.contains(where: { $0.id == id }) {
            self.activeProfileID = id
        } else {
            self.activeProfileID = self.profiles[0].id
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        let driverEnabled = try container.decodeIfPresent(Bool.self, forKey: .driverEnabled) ?? true
        let dryRunMode = try container.decodeIfPresent(Bool.self, forKey: .dryRunMode) ?? false
        let seizeDevice = try container.decodeIfPresent(Bool.self, forKey: .seizeDevice) ?? false
        let autoSwitchProfiles = try container.decodeIfPresent(Bool.self, forKey: .autoSwitchProfiles) ?? true
        let showMenuBarIcon = try container.decodeIfPresent(Bool.self, forKey: .showMenuBarIcon) ?? true
        let activeProfileID = try container.decodeIfPresent(UUID.self, forKey: .activeProfileID)
        let profiles = try container.decodeIfPresent([TabletProfile].self, forKey: .profiles)
        self.init(
            schemaVersion: schemaVersion,
            driverEnabled: driverEnabled,
            dryRunMode: dryRunMode,
            seizeDevice: seizeDevice,
            autoSwitchProfiles: autoSwitchProfiles,
            showMenuBarIcon: showMenuBarIcon,
            activeProfileID: activeProfileID,
            profiles: profiles
        )
    }

    public static func makeDefault() -> DriverConfig {
        let defaultProfile = TabletProfile.makeDefault()
        return DriverConfig(
            driverEnabled: true,
            dryRunMode: false,
            seizeDevice: false,
            autoSwitchProfiles: true,
            showMenuBarIcon: true,
            activeProfileID: defaultProfile.id,
            profiles: [defaultProfile]
        )
    }

    public func activeProfile(forFrontmostBundleID bundleID: String? = nil) -> TabletProfile {
        if autoSwitchProfiles, let bid = bundleID, !bid.isEmpty {
            if let matched = profiles.first(where: { $0.associatedBundleIDs.contains(bid) }) {
                return matched
            }
        }
        if let selected = profiles.first(where: { $0.id == activeProfileID }) {
            return selected
        }
        return profiles.first ?? TabletProfile.makeDefault()
    }

    public mutating func sanitize() {
        schemaVersion = Self.currentSchemaVersion
        if profiles.isEmpty {
            profiles = [TabletProfile.makeDefault()]
        }
        for index in profiles.indices {
            profiles[index].expressKeys = TabletProfile.normalizedExpressKeys(profiles[index].expressKeys)
            profiles[index].mapping.tabletArea = profiles[index].mapping.tabletArea.clamped()
            profiles[index].mapping.screenArea = profiles[index].mapping.screenArea.clamped()
            profiles[index].mapping.smoothing = min(max(profiles[index].mapping.smoothing, 0.0), 1.0)
            profiles[index].mapping.relativeSensitivity = min(max(profiles[index].mapping.relativeSensitivity, 1.0), 40.0)
            profiles[index].mapping.precisionScale = min(max(profiles[index].mapping.precisionScale, 0.1), 0.8)
        }
        if !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = profiles[0].id
        }
    }
}
