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

/// High-level packet classification produced by `HIDReportParser`.
public enum TabletPacket: Sendable, Equatable {
    case pen(PenReport)
    case aux(AuxReport)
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
        expectedLength: Int = 12
    ) -> [UInt8] {
        guard let base = bytes.baseAddress, bytes.count > 0 else { return [] }
        if bytes.count == expectedLength - 1 && reportID == 0x02 {
            var out = [UInt8]()
            out.reserveCapacity(expectedLength)
            out.append(UInt8(truncatingIfNeeded: reportID))
            out.append(contentsOf: UnsafeBufferPointer(start: base, count: bytes.count))
            return out
        }
        return Array(UnsafeBufferPointer(start: base, count: bytes.count))
    }

    public static func parse(_ report: [UInt8]) -> TabletPacket {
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
        case 0xF2, 0xF8:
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
        let rawPressure = UInt16(report[6]) | (UInt16(report[7]) << 8)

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
}
