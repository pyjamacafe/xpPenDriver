import Foundation

/// Static hardware specifications for supported XP-Pen Deco mini7 models.
public struct DeviceSpec: Sendable, Equatable, Hashable, Codable {
    public let name: String
    public let vendorID: Int
    public let productID: Int
    public let usagePage: Int
    public let usage: Int
    public let inputReportLength: Int
    public let outputReportID: UInt8
    public let initReportBytes: [UInt8]

    /// Physical active drawing area in millimeters.
    public let widthMM: Double
    public let heightMM: Double

    /// Logical digitizer bounds in vendor mode (5080 LPI).
    public let maxX: UInt32
    public let maxY: UInt32

    /// Maximum raw pressure value reported by the stylus.
    public let maxPressure: UInt16

    /// Nominal maximum tilt angle in degrees (typically ±60°).
    public let maxTiltDegrees: Double

    public let penButtonCount: Int
    public let expressKeyCount: Int

    public init(
        name: String,
        vendorID: Int,
        productID: Int,
        usagePage: Int = 0xFF0A,
        usage: Int = 0x01,
        inputReportLength: Int = 12,
        outputReportID: UInt8 = 0x02,
        initReportBytes: [UInt8] = [0x02, 0xB0, 0x04],
        widthMM: Double,
        heightMM: Double,
        maxX: UInt32,
        maxY: UInt32,
        maxPressure: UInt16,
        maxTiltDegrees: Double = 60.0,
        penButtonCount: Int = 2,
        expressKeyCount: Int = 8
    ) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.usagePage = usagePage
        self.usage = usage
        self.inputReportLength = inputReportLength
        self.outputReportID = outputReportID
        self.initReportBytes = initReportBytes
        self.widthMM = widthMM
        self.heightMM = heightMM
        self.maxX = maxX
        self.maxY = maxY
        self.maxPressure = maxPressure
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

    /// XP-Pen / Hanvon Ugee USB Vendor ID.
    public static let xpPenVendorID = 0x28BD // 10429

    /// XP-Pen Deco mini7 V2 (wired, 16,384 pressure levels).
    public static let decoMini7V2 = DeviceSpec(
        name: "XP-Pen Deco mini7 V2",
        vendorID: xpPenVendorID,
        productID: 0x0948, // 2376
        widthMM: 177.975,
        heightMM: 111.095,
        maxX: 35595,
        maxY: 22219,
        maxPressure: 16383
    )

    /// XP-Pen Deco mini7 (original wired revision, 8,192 pressure levels).
    public static let decoMini7 = DeviceSpec(
        name: "XP-Pen Deco mini7",
        vendorID: xpPenVendorID,
        productID: 0x0928, // 2344
        widthMM: 177.8,
        heightMM: 111.095,
        maxX: 35560,
        maxY: 22219,
        maxPressure: 8191
    )

    /// All directly supported hardware specifications.
    public static let supportedDevices: [DeviceSpec] = [
        .decoMini7V2,
        .decoMini7
    ]

    public static func match(vendorID: Int, productID: Int) -> DeviceSpec? {
        supportedDevices.first { $0.vendorID == vendorID && $0.productID == productID }
    }
}

/// Runtime metadata describing a currently attached HID tablet interface.
public struct ConnectedDeviceInfo: Sendable, Equatable {
    public let spec: DeviceSpec
    public let productString: String
    public let manufacturerString: String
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
        self.locationID = locationID
        self.maxInputReportSize = maxInputReportSize
        self.maxOutputReportSize = maxOutputReportSize
        self.reportIntervalMicroseconds = reportIntervalMicroseconds
        self.seized = seized
        self.initReportSucceeded = initReportSucceeded
        self.initReportErrorCode = initReportErrorCode
    }
}
