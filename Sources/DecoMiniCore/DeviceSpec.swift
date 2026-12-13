import Foundation

/// Physical or wireless transport over which a tablet HID interface is connected.
public enum DeviceTransportKind: String, Codable, Sendable, Equatable, Hashable {
    case usb
    case bluetoothLE

    public var displayName: String {
        switch self {
        case .usb: return "USB"
        case .bluetoothLE: return "Bluetooth LE"
        }
    }

    public var symbolName: String {
        switch self {
        case .usb: return "cable.connector"
        case .bluetoothLE: return "dot.radiowaves.left.and.right"
        }
    }

    public var isWireless: Bool {
        self == .bluetoothLE
    }
}

/// Wire report format emitted by a supported tablet HID interface.
public enum HIDProtocolKind: String, Codable, Sendable, Equatable, Hashable {
    /// XP-Pen / UGEE vendor HID protocol on Usage Page `0xFF0A` (Report ID `0x02`).
    case xpPenVendor
    /// Standard HID-over-GATT (BLE HOGP) digitizer + keyboard + pointer protocol
    /// (Report IDs `0x07` pen, `0x06` keyboard express keys, `0x09` pointer fallback).
    case standardHIDDigitizer
}

/// Source that reported a tablet's battery telemetry.
public enum BatterySource: String, Codable, Sendable, Equatable, Hashable {
    case vendorHID = "Vendor HID"
    case ioKit = "IOKit HID"
    case bluetoothGATT = "Bluetooth GATT"
}

/// Live battery level telemetry for battery-powered tablets (e.g. XP-Pen Deco MW).
public struct BatteryStatus: Sendable, Equatable, Hashable {
    /// Remaining charge percentage (`0...100`).
    public let percentage: Int
    /// `true` when charging, `false` when discharging, or `nil` if the source only exposes percentage.
    public let isCharging: Bool?
    /// Transport/source that produced this reading.
    public let source: BatterySource
    /// `ProcessInfo.processInfo.systemUptime` timestamp of the reading.
    public let updatedAt: TimeInterval

    public init(
        percentage: Int,
        isCharging: Bool? = nil,
        source: BatterySource,
        updatedAt: TimeInterval = 0
    ) {
        self.percentage = min(max(percentage, 0), 100)
        self.isCharging = isCharging
        self.source = source
        self.updatedAt = updatedAt
    }

    public var isLow: Bool {
        percentage <= 20 && isCharging != true
    }

    public var isCritical: Bool {
        percentage <= 10 && isCharging != true
    }

    /// SF Symbol name compatible with macOS 14+.
    public var symbolName: String {
        if isCharging == true {
            return "battery.100.bolt"
        }
        switch percentage {
        case 88...100: return "battery.100"
        case 63..<88: return "battery.75"
        case 38..<63: return "battery.50"
        case 13..<38: return "battery.25"
        default: return "battery.0"
        }
    }

    public var displayText: String {
        if isCharging == true {
            return "\(percentage)% (Charging)"
        }
        return "\(percentage)%"
    }

    public var compactText: String {
        "\(percentage)%"
    }
}

/// Static hardware specifications for supported XP-Pen Deco models (USB and Bluetooth LE).
public struct DeviceSpec: Sendable, Equatable, Hashable, Codable {
    public let name: String
    public let shortDisplayName: String
    public let vendorID: Int
    public let productID: Int
    public let usagePage: Int
    public let usage: Int
    public let transport: DeviceTransportKind
    public let protocolKind: HIDProtocolKind
    public let inputReportLength: Int
    public let outputReportLength: Int
    public let outputReportID: UInt8
    public let initReportBytes: [UInt8]
    public let prefersExclusiveSeize: Bool
    public let hasBattery: Bool

    /// Physical active drawing area in millimeters.
    public let widthMM: Double
    public let heightMM: Double

    /// Logical digitizer bounds reported by the active interface.
    public let maxX: UInt32
    public let maxY: UInt32

    /// Maximum raw pressure value reported by the stylus.
    public let maxPressure: UInt16

    /// Bitmask applied to raw 16-bit pressure words (e.g. `0x1FFF` for Deco MW pressure-offset reports).
    public let pressureMask: UInt16

    /// Nominal maximum tilt angle in degrees (typically ±60°).
    public let maxTiltDegrees: Double

    public let penButtonCount: Int
    public let expressKeyCount: Int

    public init(
        name: String,
        shortDisplayName: String? = nil,
        vendorID: Int,
        productID: Int,
        usagePage: Int = 0xFF0A,
        usage: Int = 0x01,
        transport: DeviceTransportKind = .usb,
        protocolKind: HIDProtocolKind = .xpPenVendor,
        inputReportLength: Int = 12,
        outputReportLength: Int = 20,
        outputReportID: UInt8 = 0x02,
        initReportBytes: [UInt8] = [0x02, 0xB0, 0x04],
        prefersExclusiveSeize: Bool = false,
        hasBattery: Bool = false,
        widthMM: Double,
        heightMM: Double,
        maxX: UInt32,
        maxY: UInt32,
        maxPressure: UInt16,
        pressureMask: UInt16 = 0xFFFF,
        maxTiltDegrees: Double = 60.0,
        penButtonCount: Int = 2,
        expressKeyCount: Int = 8
    ) {
        self.name = name
        self.shortDisplayName = shortDisplayName ?? name.replacingOccurrences(of: "XP-Pen ", with: "")
        self.vendorID = vendorID
        self.productID = productID
        self.usagePage = usagePage
        self.usage = usage
        self.transport = transport
        self.protocolKind = protocolKind
        self.inputReportLength = inputReportLength
        self.outputReportLength = outputReportLength
        self.outputReportID = outputReportID
        self.initReportBytes = initReportBytes
        self.prefersExclusiveSeize = prefersExclusiveSeize
        self.hasBattery = hasBattery
        self.widthMM = widthMM
        self.heightMM = heightMM
        self.maxX = maxX
        self.maxY = maxY
        self.maxPressure = maxPressure
        self.pressureMask = pressureMask
        self.maxTiltDegrees = maxTiltDegrees
        self.penButtonCount = penButtonCount
        self.expressKeyCount = expressKeyCount
    }

    public var aspectRatio: Double {
        heightMM > 0 ? widthMM / heightMM : 1.6
    }

    public var hexIdentifier: String {
        String(format: "0x%04X:0x%04X", vendorID, productID)
    }

    public var requiresInitReport: Bool {
        !initReportBytes.isEmpty
    }

    public var usageSummary: String {
        String(format: "Page 0x%04X / Usage %d", usagePage, usage)
    }

    public var packetLogSubtitle: String {
        switch protocolKind {
        case .xpPenVendor:
            return String(format: "Usage Page 0x%04X • Report ID 0x02 (newest first)", usagePage)
        case .standardHIDDigitizer:
            return "Bluetooth LE HOGP • Report IDs 0x07 / 0x06 / 0x09 (newest first)"
        }
    }

    /// Priority when multiple supported tablets/transports are simultaneously attached (USB vendor mode preferred over BLE).
    public var connectionPriority: Int {
        switch (transport, protocolKind) {
        case (.usb, .xpPenVendor): return 100
        case (.usb, .standardHIDDigitizer): return 80
        case (.bluetoothLE, .xpPenVendor): return 70
        case (.bluetoothLE, .standardHIDDigitizer): return 50
        }
    }

    /// XP-Pen / Hanvon Ugee USB Vendor ID.
    public static let xpPenVendorID = 0x28BD // 10429

    /// XP-Pen Deco mini7 V2 (wired USB, 16,384 pressure levels).
    public static let decoMini7V2 = DeviceSpec(
        name: "XP-Pen Deco mini7 V2",
        shortDisplayName: "Deco mini7 V2",
        vendorID: xpPenVendorID,
        productID: 0x0948, // 2376
        widthMM: 177.975,
        heightMM: 111.095,
        maxX: 35595,
        maxY: 22219,
        maxPressure: 16383
    )

    /// XP-Pen Deco mini7 (original wired USB revision, 8,192 pressure levels).
    public static let decoMini7 = DeviceSpec(
        name: "XP-Pen Deco mini7",
        shortDisplayName: "Deco mini7",
        vendorID: xpPenVendorID,
        productID: 0x0928, // 2344
        widthMM: 177.8,
        heightMM: 111.095,
        maxX: 35560,
        maxY: 22219,
        maxPressure: 8191
    )

    /// XP-Pen Deco MW (wired USB vendor mode, 8" × 5", 8,192 pressure levels with 0x1FFF mask).
    public static let decoMW = DeviceSpec(
        name: "XP-Pen Deco MW",
        shortDisplayName: "Deco MW",
        vendorID: xpPenVendorID,
        productID: 0x0936, // 2358
        usagePage: 0xFF0A,
        usage: 0x01,
        transport: .usb,
        protocolKind: .xpPenVendor,
        inputReportLength: 14,
        outputReportLength: 33,
        outputReportID: 0x02,
        initReportBytes: [0x02, 0xB0, 0x04],
        prefersExclusiveSeize: false,
        hasBattery: true,
        widthMM: 203.2,
        heightMM: 127.0,
        maxX: 40640,
        maxY: 25400,
        maxPressure: 8191,
        pressureMask: 0x1FFF
    )

    /// XP-Pen Deco MW over Bluetooth Low Energy (HOGP digitizer Report ID 0x07, 22352 × 13970, 8,192 pressure levels).
    public static let decoMWBluetooth = DeviceSpec(
        name: "XP-Pen Deco MW (Bluetooth)",
        shortDisplayName: "Deco MW",
        vendorID: xpPenVendorID,
        productID: 0x0936, // 2358
        usagePage: 0x0001,
        usage: 0x02,
        transport: .bluetoothLE,
        protocolKind: .standardHIDDigitizer,
        inputReportLength: 10,
        outputReportLength: 1,
        outputReportID: 0x00,
        initReportBytes: [],
        prefersExclusiveSeize: true,
        hasBattery: true,
        widthMM: 203.2,
        heightMM: 127.0,
        maxX: 22352, // 0x5750 from BLE HID report descriptor
        maxY: 13970, // 0x3692 from BLE HID report descriptor
        maxPressure: 8191, // 0x1FFF from BLE HID report descriptor
        pressureMask: 0x1FFF
    )

    /// All directly supported hardware specifications (ordered with USB vendor mode ahead of BLE fallback).
    public static let supportedDevices: [DeviceSpec] = [
        .decoMini7V2,
        .decoMini7,
        .decoMW,
        .decoMWBluetooth
    ]

    public static func match(vendorID: Int, productID: Int) -> DeviceSpec? {
        supportedDevices.first { $0.vendorID == vendorID && $0.productID == productID }
    }

    /// Matches a HID interface strictly by VID, PID, primary UsagePage/Usage, and IOKit transport string.
    public static func match(
        vendorID: Int,
        productID: Int,
        usagePage: Int,
        usage: Int,
        transportString: String?,
        in specs: [DeviceSpec] = supportedDevices
    ) -> DeviceSpec? {
        let isBluetooth = transportString?.localizedCaseInsensitiveContains("bluetooth") ?? false
        return specs.first { spec in
            guard spec.vendorID == vendorID,
                  spec.productID == productID,
                  spec.usagePage == usagePage,
                  spec.usage == usage else {
                return false
            }
            switch spec.transport {
            case .bluetoothLE:
                return isBluetooth
            case .usb:
                return !isBluetooth
            }
        }
    }
}

/// Runtime metadata describing a currently attached HID tablet interface.
public struct ConnectedDeviceInfo: Sendable, Equatable {
    public let spec: DeviceSpec
    public let productString: String
    public let manufacturerString: String
    public let transportString: String
    public let physicalDeviceUniqueID: String?
    public let locationID: Int
    public let maxInputReportSize: Int
    public let maxOutputReportSize: Int
    public let reportIntervalMicroseconds: Int
    public let seized: Bool
    public let initReportSucceeded: Bool
    public let initReportErrorCode: Int32?

    public init(
        spec: DeviceSpec,
        productString: String,
        manufacturerString: String,
        transportString: String? = nil,
        physicalDeviceUniqueID: String? = nil,
        locationID: Int,
        maxInputReportSize: Int,
        maxOutputReportSize: Int,
        reportIntervalMicroseconds: Int,
        seized: Bool,
        initReportSucceeded: Bool,
        initReportErrorCode: Int32?
    ) {
        self.spec = spec
        self.productString = productString
        self.manufacturerString = manufacturerString
        self.transportString = transportString ?? spec.transport.displayName
        self.physicalDeviceUniqueID = physicalDeviceUniqueID
        self.locationID = locationID
        self.maxInputReportSize = maxInputReportSize
        self.maxOutputReportSize = maxOutputReportSize
        self.reportIntervalMicroseconds = reportIntervalMicroseconds
        self.seized = seized
        self.initReportSucceeded = initReportSucceeded
        self.initReportErrorCode = initReportErrorCode
    }
}
