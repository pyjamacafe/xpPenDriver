import Foundation

/// Decoded stylus report emitted on vendor usage page 0xFF0A (Report ID 0x02).
public struct PenReport: Sendable, Equatable {
    public let rawX: UInt32
    public let rawY: UInt32
    public let rawPressure: UInt16
    public let tiltX: Int8
    public let tiltY: Int8
    public let tipSwitch: Bool
    public let button1: Bool
    public let button2: Bool
    public let eraser: Bool
    public let inRange: Bool
    public let statusByte: UInt8

    public init(
        rawX: UInt32,
        rawY: UInt32,
        rawPressure: UInt16,
        tiltX: Int8,
        tiltY: Int8,
        tipSwitch: Bool,
        button1: Bool,
        button2: Bool,
        eraser: Bool,
        inRange: Bool,
        statusByte: UInt8
    ) {
        self.rawX = rawX
        self.rawY = rawY
        self.rawPressure = rawPressure
        self.tiltX = tiltX
        self.tiltY = tiltY
        self.tipSwitch = tipSwitch
        self.button1 = button1
        self.button2 = button2
        self.eraser = eraser
        self.inRange = inRange
        self.statusByte = statusByte
    }
}

/// Decoded auxiliary express key report emitted on Report ID 0x02 (status 0xF0 / bit 4 set).
public struct AuxReport: Sendable, Equatable {
    /// Bitmask of express keys K1..K8 in bits 0..7 (and optional extended bits).
    public let buttonMask: UInt32
    public let statusByte: UInt8

    public init(buttonMask: UInt32, statusByte: UInt8) {
        self.buttonMask = buttonMask
        self.statusByte = statusByte
    }

    public func isPressed(keyIndex: Int) -> Bool {
        guard (0..<20).contains(keyIndex) else { return false }
        return (buttonMask & (UInt32(1) << keyIndex)) != 0
    }

    public func pressedIndices(count: Int = 8) -> [Int] {
        (0..<min(count, 20)).filter { isPressed(keyIndex: $0) }
    }
}

/// Decoded USB/BLE HID keyboard report (e.g. Deco MW Bluetooth Report ID `0x06`).
public struct HIDKeyboardReport: Sendable, Equatable {
    /// Standard USB HID modifier bitmask (bits 0..7 = LCtrl, LShift, LAlt, LGUI, RCtrl, RShift, RAlt, RGUI).
    public let modifierMask: UInt8
    /// Non-zero USB HID Keyboard/Keypad usage codes (Usage Page `0x07`).
    public let usageCodes: [UInt8]
    public let reportID: UInt8

    public init(modifierMask: UInt8, usageCodes: [UInt8], reportID: UInt8 = 0x06) {
        self.modifierMask = modifierMask
        self.usageCodes = usageCodes.filter { $0 != 0 }
        self.reportID = reportID
    }

    public var isEmpty: Bool {
        modifierMask == 0 && usageCodes.isEmpty
    }

    /// Converts this USB HID keyboard report into a macOS `KeyShortcut` if its modifiers/primary key are mappable.
    public func toKeyShortcut() -> KeyShortcut? {
        var mods: [ModifierKey] = []
        if (modifierMask & 0x11) != 0 { mods.append(.control) }
        if (modifierMask & 0x44) != 0 { mods.append(.option) }
        if (modifierMask & 0x22) != 0 { mods.append(.shift) }
        if (modifierMask & 0x88) != 0 { mods.append(.command) }

        let keyCode = usageCodes.first.flatMap { HIDReportParser.macVirtualKeyCode(forUSBHIDUsage: $0) }
        let shortcut = KeyShortcut(keyCode: keyCode, modifiers: mods)
        return shortcut.isEmpty ? nil : shortcut
    }
}

/// Decoded XP-Pen vendor battery telemetry report (`02 F2 01 <percent> <charging>`).
public struct BatteryReport: Sendable, Equatable {
    public let percentage: Int
    public let isCharging: Bool
    public let statusByte: UInt8

    public init(percentage: Int, isCharging: Bool, statusByte: UInt8 = 0xF2) {
        self.percentage = min(max(percentage, 0), 100)
        self.isCharging = isCharging
        self.statusByte = statusByte
    }
}

/// High-level packet classification produced by `HIDReportParser`.
public enum TabletPacket: Sendable, Equatable {
    case pen(PenReport)
    case aux(AuxReport)
    case hidKeyboard(HIDKeyboardReport)
    case battery(BatteryReport)
    case outOfRange
    case initEcho(status: UInt8)
    case idle(status: UInt8)
    case ignored(reason: String)
}

/// Timestamped raw packet entry used for live diagnostics logging.
public struct RawPacketLogEntry: Sendable, Identifiable, Equatable {
    public let id: UInt64
    public let timestamp: TimeInterval
    public let reportID: UInt8
    public let bytes: [UInt8]
    public let summary: String

    public init(id: UInt64, timestamp: TimeInterval, reportID: UInt8, bytes: [UInt8], summary: String) {
        self.id = id
        self.timestamp = timestamp
        self.reportID = reportID
        self.bytes = bytes
        self.summary = summary
    }

    public var hexString: String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    /// `true` when this packet represents a plain pen hover report with no tip/button/eraser flags.
    public var isHoverPacket: Bool {
        summary.hasSuffix("[HOVER]")
    }

    public var formattedLine: String {
        String(format: "#%llu [%.3f] %@ | %@", id, timestamp, hexString, summary)
    }
}

/// Metadata snapshot written at the top of saved HID diagnostic log files.
public struct DiagnosticLogMetadata: Sendable, Equatable {
    public var generatedAt: Date
    public var appVersion: String
    public var buildNumber: String
    public var osVersion: String
    public var deviceSummary: String
    public var batterySummary: String?
    public var accessibilityGranted: Bool
    public var inputMonitoringGranted: Bool
    public var profileSummary: String

    public init(
        generatedAt: Date = Date(),
        appVersion: String,
        buildNumber: String,
        osVersion: String,
        deviceSummary: String,
        batterySummary: String? = nil,
        accessibilityGranted: Bool,
        inputMonitoringGranted: Bool,
        profileSummary: String
    ) {
        self.generatedAt = generatedAt
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.osVersion = osVersion
        self.deviceSummary = deviceSummary
        self.batterySummary = batterySummary
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
        self.profileSummary = profileSummary
    }
}

/// Formats buffered raw HID packet entries into plain text for clipboard copying or `.log` export.
public enum DiagnosticLogFormatter {
    public static func filter(_ entries: [RawPacketLogEntry], hideHover: Bool) -> [RawPacketLogEntry] {
        hideHover ? entries.filter { !$0.isHoverPacket } : entries
    }

    public static func format(
        entries: [RawPacketLogEntry],
        hideHover: Bool = false,
        metadata: DiagnosticLogMetadata? = nil
    ) -> String {
        let filtered = filter(entries, hideHover: hideHover)
        var lines: [String] = []
        lines.reserveCapacity(filtered.count + 14)

        if let meta = metadata {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime]
            lines.append("DecoMiniDriver HID Diagnostic Log")
            lines.append("Generated: \(iso.string(from: meta.generatedAt))")
            lines.append("App Version: \(meta.appVersion) (build \(meta.buildNumber))")
            lines.append("macOS: \(meta.osVersion)")
            lines.append("Device: \(meta.deviceSummary)")
            if let battery = meta.batterySummary {
                lines.append("Battery: \(battery)")
            }
            lines.append("Permissions: Accessibility=\(meta.accessibilityGranted ? "granted" : "missing"), InputMonitoring=\(meta.inputMonitoringGranted ? "granted" : "missing")")
            lines.append("Active Profile: \(meta.profileSummary)")
            lines.append("Packets: \(filtered.count) exported (\(entries.count) buffered, hideHover=\(hideHover ? "true" : "false"))")
            lines.append(String(repeating: "-", count: 72))
        }

        for entry in filtered {
            lines.append(entry.formattedLine)
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }
}

/// Stateless parser for XP-Pen Deco mini7 / mini7 V2 vendor HID reports (Usage Page 0xFF0A, Report ID 0x02).
///
/// Expected 12-byte layout (Report ID included at byte 0):
/// - `byte[0]`: Report ID (`0x02`)
/// - `byte[1]`: Status byte
///   - `0xC0`: Pen out of proximity
///   - `0xB0` / `0xB4`: Init response / firmware echo
///   - `0xF2`: Idle heartbeat
///   - `0xF8`: Wireless power-on notification
///   - Bit 4 set (e.g. `0xF0`): Express keys report (`byte[2]` bits 0..7 = K1..K8)
///   - Otherwise (e.g. `0xA0..0xAF`): Pen report
///     - Bit 0: Tip switch
///     - Bit 1: Barrel button 1 (lower)
///     - Bit 2: Barrel button 2 (upper)
///     - Bit 3: Eraser flag
///     - Bit 5: In range
/// - `byte[2..3]`: X low 16 bits (little-endian)
/// - `byte[4..5]`: Y low 16 bits (little-endian)
/// - `byte[6..7]`: Pressure 16 bits (little-endian, 0..16383 on V2, 0..8191 on V1)
/// - `byte[8]`: Tilt X (signed Int8, degrees)
/// - `byte[9]`: Tilt Y (signed Int8, degrees)
/// - `byte[10]`: X overflow high byte (bits 16..23) when length >= 12
/// - `byte[11]`: Y overflow high byte (bits 16..23) when length >= 12
public enum HIDReportParser {
    /// Normalizes a callback buffer in case the HID stack omits the leading Report ID byte.
    public static func normalizeReport(
        reportID: Int,
        bytes: UnsafeBufferPointer<UInt8>,
        expectedLength: Int = 12,
        protocolKind: HIDProtocolKind = .xpPenVendor
    ) -> [UInt8] {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return [] }

        let shouldPrependID: Bool
        switch protocolKind {
        case .xpPenVendor:
            shouldPrependID = (reportID == 0x02 && bytes.count == expectedLength - 1)
        case .standardHIDDigitizer:
            switch reportID {
            case 0x07:
                shouldPrependID = (bytes.count == 9)
            case 0x06, 0x09:
                shouldPrependID = (bytes.count == 7)
            default:
                shouldPrependID = (reportID > 0 && bytes.count == expectedLength - 1 && base[0] != UInt8(truncatingIfNeeded: reportID))
            }
        }

        if shouldPrependID {
            var out = [UInt8]()
            out.reserveCapacity(bytes.count + 1)
            out.append(UInt8(truncatingIfNeeded: reportID))
            out.append(contentsOf: UnsafeBufferPointer(start: base, count: bytes.count))
            return out
        }
        return Array(UnsafeBufferPointer(start: base, count: bytes.count))
    }

    public static func parse(_ report: [UInt8]) -> TabletPacket {
        parse(
            report,
            protocolKind: .xpPenVendor,
            pressureMask: 0xFFFF,
            maxX: DeviceSpec.decoMini7V2.maxX,
            maxY: DeviceSpec.decoMini7V2.maxY,
            maxPressure: DeviceSpec.decoMini7V2.maxPressure
        )
    }

    public static func parse(_ report: [UInt8], spec: DeviceSpec) -> TabletPacket {
        parse(
            report,
            protocolKind: spec.protocolKind,
            pressureMask: spec.pressureMask,
            maxX: spec.maxX,
            maxY: spec.maxY,
            maxPressure: spec.maxPressure
        )
    }

    public static func parse(
        _ report: [UInt8],
        protocolKind: HIDProtocolKind,
        pressureMask: UInt16 = 0xFFFF,
        maxX: UInt32 = DeviceSpec.decoMini7V2.maxX,
        maxY: UInt32 = DeviceSpec.decoMini7V2.maxY,
        maxPressure: UInt16 = DeviceSpec.decoMini7V2.maxPressure
    ) -> TabletPacket {
        switch protocolKind {
        case .xpPenVendor:
            return parseXPPenVendor(report, pressureMask: pressureMask)
        case .standardHIDDigitizer:
            return parseStandardHIDDigitizer(report, pressureMask: pressureMask, maxX: maxX, maxY: maxY, maxPressure: maxPressure)
        }
    }

    private static func parseXPPenVendor(_ report: [UInt8], pressureMask: UInt16) -> TabletPacket {
        guard report.count >= 8 else {
            return .ignored(reason: "Short report (\(report.count) bytes)")
        }

        let reportID = report[0]
        guard reportID == 0x02 else {
            return .ignored(reason: String(format: "Unexpected report ID 0x%02X", reportID))
        }

        let status = report[1]

        // All 0xB0..0xBF packets are vendor init / command ACK echoes (e.g. Deco mini7 V2 replies `02 B1 04 ...`).
        if (status & 0xF0) == 0xB0 {
            return .initEcho(status: status)
        }

        switch status {
        case 0xC0, 0x80:
            return .outOfRange
        case 0xF2:
            // Wireless XP-Pen models (Deco MW / Deco LW / Deco Pro Wireless) broadcast battery
            // telemetry every ~5s as `02 F2 01 <percent 0..100> <charging 0/1> ...`.
            if report.count >= 5 && report[2] == 0x01 && report[3] <= 100 {
                return .battery(BatteryReport(percentage: Int(report[3]), isCharging: report[4] != 0, statusByte: status))
            }
            return .idle(status: status)
        case 0xF8:
            return .idle(status: status)
        case 0xF0, 0xF1:
            var mask = UInt32(report[2])
            if report.count > 3 {
                mask |= UInt32(report[3]) << 8
            }
            if report.count > 4 {
                mask |= UInt32(report[4] & 0x0F) << 16
            }
            return .aux(AuxReport(buttonMask: mask, statusByte: status))
        default:
            break
        }

        // Pen digitizer reports carry status 0xA0..0xAF (bit 7 = report valid, bit 5 = in range).
        guard (status & 0xF0) == 0xA0 else {
            return .ignored(reason: String(format: "Unknown status 0x%02X", status))
        }
        let xLow = UInt32(report[2]) | (UInt32(report[3]) << 8)
        let yLow = UInt32(report[4]) | (UInt32(report[5]) << 8)
        let xHigh: UInt32 = report.count >= 12 ? (UInt32(report[10]) << 16) : 0
        let yHigh: UInt32 = report.count >= 12 ? (UInt32(report[11]) << 16) : 0

        let rawX = xLow | xHigh
        let rawY = yLow | yHigh
        let rawPressure = (UInt16(report[6]) | (UInt16(report[7]) << 8)) & pressureMask

        let tiltX: Int8 = report.count >= 10 ? Int8(bitPattern: report[8]) : 0
        let tiltY: Int8 = report.count >= 10 ? Int8(bitPattern: report[9]) : 0

        let tipSwitch = (status & 0x01) != 0
        let button1 = (status & 0x02) != 0
        let button2 = (status & 0x04) != 0
        let eraser = (status & 0x08) != 0
        let inRange = (status & 0x20) != 0 || tipSwitch || rawPressure > 0

        return .pen(
            PenReport(
                rawX: rawX,
                rawY: rawY,
                rawPressure: rawPressure,
                tiltX: tiltX,
                tiltY: tiltY,
                tipSwitch: tipSwitch,
                button1: button1,
                button2: button2,
                eraser: eraser,
                inRange: inRange,
                statusByte: status
            )
        )
    }

    /// Parses standard BLE HOGP reports emitted by XP-Pen Deco MW (`0x28BD:0x0936`):
    /// - Report ID `0x07` (10 bytes): Standard HID Pen Digitizer (`UsagePage 0x0D / Usage 0x02`)
    /// - Report ID `0x06` (8 bytes): Standard HID Keyboard (`UsagePage 0x01 / Usage 0x06`)
    /// - Report ID `0x09` (8 bytes): Standard HID Mouse / Pointer fallback (`UsagePage 0x01 / Usage 0x02`)
    private static func parseStandardHIDDigitizer(
        _ report: [UInt8],
        pressureMask: UInt16,
        maxX: UInt32,
        maxY: UInt32,
        maxPressure: UInt16
    ) -> TabletPacket {
        guard report.count >= 8 else {
            return .ignored(reason: "Short BLE report (\(report.count) bytes)")
        }

        let reportID = report[0]
        switch reportID {
        case 0x07:
            let status = report[1]
            let tipSwitch = (status & 0x01) != 0     // Usage 0x42 Tip Switch
            let barrelBit = (status & 0x02) != 0     // Usage 0x44 Barrel Switch
            let eraserBit = (status & 0x04) != 0     // Usage 0x45 Eraser
            let invertBit = (status & 0x08) != 0     // Usage 0x3C Invert
            let inRange = (status & 0x20) != 0       // Usage 0x32 In Range

            if status == 0xC0 || status == 0x80 || (!inRange && !tipSwitch && !barrelBit && !eraserBit && !invertBit) {
                return .outOfRange
            }

            let rawX = UInt32(report[2]) | (UInt32(report[3]) << 8)
            let rawY = UInt32(report[4]) | (UInt32(report[5]) << 8)
            let rawPressure = (UInt16(report[6]) | (UInt16(report[7]) << 8)) & pressureMask
            let tiltX: Int8 = report.count >= 10 ? Int8(bitPattern: report[8]) : 0
            let tiltY: Int8 = report.count >= 10 ? Int8(bitPattern: report[9]) : 0

            // Empirically verified on XP-Pen Deco MW BLE (Report ID 0x07):
            // - Physical B1 (lower barrel) sets eraser/invert (0x04/0x08) without bit 1 (0x02).
            // - Physical B2 (upper barrel) sets BOTH bit 1 (0x02) and eraser/invert (0x04/0x08).
            let secondaryBits = eraserBit || invertBit
            let button1: Bool
            let button2: Bool
            if barrelBit && secondaryBits {
                button1 = false
                button2 = true
            } else if secondaryBits || barrelBit {
                button1 = true
                button2 = false
            } else {
                button1 = false
                button2 = false
            }
            let effectiveInRange = inRange || tipSwitch || rawPressure > 0

            return .pen(
                PenReport(
                    rawX: rawX,
                    rawY: rawY,
                    rawPressure: rawPressure,
                    tiltX: tiltX,
                    tiltY: tiltY,
                    tipSwitch: tipSwitch,
                    button1: button1,
                    button2: button2,
                    eraser: false,
                    inRange: effectiveInRange,
                    statusByte: status
                )
            )

        case 0x09:
            // Mouse/pointer fallback collection (X/Y in 0..32767, pressure in 0..2047).
            let status = report[1]
            let tipSwitch = (status & 0x01) != 0
            let button1 = (status & 0x02) != 0
            let button2 = (status & 0x04) != 0
            let rawX15 = min(UInt32(report[2]) | (UInt32(report[3]) << 8), 32767)
            let rawY15 = min(UInt32(report[4]) | (UInt32(report[5]) << 8), 32767)
            let rawP11 = min((UInt16(report[6]) | (UInt16(report[7]) << 8)) & 0x07FF, 2047)

            let scaledX = UInt32((UInt64(rawX15) * UInt64(maxX)) / 32767)
            let scaledY = UInt32((UInt64(rawY15) * UInt64(maxY)) / 32767)
            let scaledP = UInt16((UInt32(rawP11) * UInt32(maxPressure)) / 2047)

            return .pen(
                PenReport(
                    rawX: scaledX,
                    rawY: scaledY,
                    rawPressure: scaledP,
                    tiltX: 0,
                    tiltY: 0,
                    tipSwitch: tipSwitch,
                    button1: button1,
                    button2: button2,
                    eraser: false,
                    inRange: true,
                    statusByte: status
                )
            )

        case 0x06:
            let modMask = report[1]
            let keySlice = Array(report[2..<min(report.count, 8)]).filter { $0 != 0 }
            if let auxMask = Self.decoMWBluetoothExpressKeyMask(modifierMask: modMask, usageCodes: keySlice) {
                return .aux(AuxReport(buttonMask: auxMask, statusByte: 0x06))
            }
            return .hidKeyboard(HIDKeyboardReport(modifierMask: modMask, usageCodes: keySlice, reportID: 0x06))

        default:
            return .ignored(reason: String(format: "Unexpected BLE report ID 0x%02X", reportID))
        }
    }

    /// Maps empirically captured XP-Pen Deco MW BLE Report ID `0x06` keyboard signatures to Express Key bitmasks (K1–K8).
    /// Returns `0` for the all-zero release report, `1 << index` for K1–K8, or `nil` for unknown/custom keyboard reports.
    public static func decoMWBluetoothExpressKeyMask(modifierMask: UInt8, usageCodes: [UInt8]) -> UInt32? {
        if modifierMask == 0x00 && usageCodes.isEmpty {
            return 0
        }
        switch (modifierMask, usageCodes) {
        case (0x00, [0x05]): return 1 << 0 // K1: B
        case (0x00, [0x08]): return 1 << 1 // K2: E
        case (0x04, []):     return 1 << 2 // K3: Left Alt / Option
        case (0x00, [0x2C]): return 1 << 3 // K4: Space
        case (0x01, [0x16]): return 1 << 4 // K5: Ctrl + S
        case (0x01, [0x1D]): return 1 << 5 // K6: Ctrl + Z
        case (0x01, [0x57]): return 1 << 6 // K7: Ctrl + Keypad +
        case (0x01, [0x56]): return 1 << 7 // K8: Ctrl + Keypad -
        default:
            return nil
        }
    }

    public static func describe(_ packet: TabletPacket) -> String {
        switch packet {
        case .pen(let p):
            var flags: [String] = []
            if p.tipSwitch { flags.append("TIP") }
            if p.button1 { flags.append("B1") }
            if p.button2 { flags.append("B2") }
            if p.eraser { flags.append("ERA") }
            let flagStr = flags.isEmpty ? "HOVER" : flags.joined(separator: "+")
            return "PEN x=\(p.rawX) y=\(p.rawY) p=\(p.rawPressure) tilt=(\(p.tiltX),\(p.tiltY)) [\(flagStr)]"
        case .aux(let a):
            let keys = a.pressedIndices(count: 8).map { "K\($0 + 1)" }
            return keys.isEmpty ? "AUX release" : "AUX \(keys.joined(separator: "+"))"
        case .hidKeyboard(let kb):
            if kb.isEmpty {
                return "BLE_KEY release"
            }
            if let shortcut = kb.toKeyShortcut() {
                let rawCodes = kb.usageCodes.map { String(format: "0x%02X", $0) }.joined(separator: ",")
                return String(format: "BLE_KEY %@ (mod=0x%02X keys=[%@])", shortcut.displayString, kb.modifierMask, rawCodes)
            }
            let rawCodes = kb.usageCodes.map { String(format: "0x%02X", $0) }.joined(separator: ",")
            return String(format: "BLE_KEY mod=0x%02X keys=[%@]", kb.modifierMask, rawCodes)
        case .battery(let b):
            return "BATTERY \(b.percentage)%\(b.isCharging ? " (charging)" : "")"
        case .outOfRange:
            return "OUT_OF_RANGE"
        case .initEcho(let s):
            return String(format: "INIT_ECHO (0x%02X)", s)
        case .idle(let s):
            return String(format: "IDLE (0x%02X)", s)
        case .ignored(let reason):
            return "IGNORED: \(reason)"
        }
    }

    /// Maps standard USB HID Keyboard/Keypad usage codes (Usage Page 0x07) to macOS Carbon virtual key codes.
    public static func macVirtualKeyCode(forUSBHIDUsage usage: UInt8) -> UInt16? {
        switch usage {
        case 0x04: return VirtualKeyCode.a
        case 0x05: return VirtualKeyCode.b
        case 0x06: return VirtualKeyCode.c
        case 0x07: return VirtualKeyCode.d
        case 0x08: return VirtualKeyCode.e
        case 0x09: return VirtualKeyCode.f
        case 0x0A: return VirtualKeyCode.g
        case 0x0B: return VirtualKeyCode.h
        case 0x0C: return VirtualKeyCode.i
        case 0x0D: return VirtualKeyCode.j
        case 0x0E: return VirtualKeyCode.k
        case 0x0F: return VirtualKeyCode.l
        case 0x10: return VirtualKeyCode.m
        case 0x11: return VirtualKeyCode.n
        case 0x12: return VirtualKeyCode.o
        case 0x13: return VirtualKeyCode.p
        case 0x14: return VirtualKeyCode.q
        case 0x15: return VirtualKeyCode.r
        case 0x16: return VirtualKeyCode.s
        case 0x17: return VirtualKeyCode.t
        case 0x18: return VirtualKeyCode.u
        case 0x19: return VirtualKeyCode.v
        case 0x1A: return VirtualKeyCode.w
        case 0x1B: return VirtualKeyCode.x
        case 0x1C: return VirtualKeyCode.y
        case 0x1D: return VirtualKeyCode.z
        case 0x1E: return VirtualKeyCode.one
        case 0x1F: return VirtualKeyCode.two
        case 0x20: return VirtualKeyCode.three
        case 0x21: return VirtualKeyCode.four
        case 0x22: return VirtualKeyCode.five
        case 0x23: return VirtualKeyCode.six
        case 0x24: return VirtualKeyCode.seven
        case 0x25: return VirtualKeyCode.eight
        case 0x26: return VirtualKeyCode.nine
        case 0x27: return VirtualKeyCode.zero
        case 0x28: return VirtualKeyCode.returnKey
        case 0x29: return VirtualKeyCode.escape
        case 0x2A: return VirtualKeyCode.delete
        case 0x2B: return VirtualKeyCode.tab
        case 0x2C: return VirtualKeyCode.space
        case 0x2D: return VirtualKeyCode.minus
        case 0x2E: return VirtualKeyCode.equal
        case 0x2F: return VirtualKeyCode.leftBracket
        case 0x30: return VirtualKeyCode.rightBracket
        case 0x31: return VirtualKeyCode.backslash
        case 0x33: return VirtualKeyCode.semicolon
        case 0x34: return VirtualKeyCode.quote
        case 0x35: return VirtualKeyCode.grave
        case 0x36: return VirtualKeyCode.comma
        case 0x37: return VirtualKeyCode.period
        case 0x38: return VirtualKeyCode.slash
        case 0x3A: return VirtualKeyCode.f1
        case 0x3B: return VirtualKeyCode.f2
        case 0x3C: return VirtualKeyCode.f3
        case 0x3D: return VirtualKeyCode.f4
        case 0x3E: return VirtualKeyCode.f5
        case 0x3F: return VirtualKeyCode.f6
        case 0x40: return VirtualKeyCode.f7
        case 0x41: return VirtualKeyCode.f8
        case 0x42: return VirtualKeyCode.f9
        case 0x43: return VirtualKeyCode.f10
        case 0x44: return VirtualKeyCode.f11
        case 0x45: return VirtualKeyCode.f12
        case 0x4A: return VirtualKeyCode.home
        case 0x4B: return VirtualKeyCode.pageUp
        case 0x4C: return VirtualKeyCode.forwardDelete
        case 0x4D: return VirtualKeyCode.end
        case 0x4E: return VirtualKeyCode.pageDown
        case 0x4F: return VirtualKeyCode.rightArrow
        case 0x50: return VirtualKeyCode.leftArrow
        case 0x51: return VirtualKeyCode.downArrow
        case 0x52: return VirtualKeyCode.upArrow
        case 0x56: return VirtualKeyCode.minus // Keypad -
        case 0x57: return VirtualKeyCode.equal // Keypad +
        default: return nil
        }
    }
}
