import Foundation
import DecoMiniCore

/// Lightweight CLI diagnostic utility to inspect connected XP-Pen HID interfaces and dump live packets.
/// Usage:
///   deco-probe --list                List all attached XP-Pen HID interfaces and exit
///   deco-probe [--no-init] [--seize] [--seconds N]
final class ProbeDelegate: HIDTabletTransportDelegate, @unchecked Sendable {
    private var count: UInt64 = 0
    private var activeSpec: DeviceSpec = .decoMini7V2
    private let bleBatteryReader = BluetoothBatteryReader()

    init() {
        bleBatteryReader.onBatteryUpdate = { status in
            print("[BATTERY] \(status.displayText) (\(status.source.rawValue))")
            fflush(stdout)
        }
        bleBatteryReader.onAuthorizationDenied = { denied in
            if denied {
                print("[BATTERY] Bluetooth permission denied")
                fflush(stdout)
            }
        }
    }

    func transport(_ transport: HIDTabletTransport, didConnect info: ConnectedDeviceInfo) {
        activeSpec = info.spec
        print("CONNECTED: \(info.productString) (\(info.manufacturerString)) \(info.spec.hexIdentifier) [\(info.transportString)]")
        print("  Protocol    : \(info.spec.protocolKind.rawValue) | \(info.spec.usageSummary)")
        print("  Logical Max : \(info.spec.maxX) x \(info.spec.maxY) (\(info.spec.widthMM) x \(info.spec.heightMM) mm)")
        print("  Max Pressure: \(info.spec.maxPressure) (mask 0x\(String(info.spec.pressureMask, radix: 16))) | MaxIn: \(info.maxInputReportSize) | MaxOut: \(info.maxOutputReportSize)")
        print("  Seized: \(info.seized) | InitReportOK: \(info.spec.requiresInitReport ? String(info.initReportSucceeded) : "N/A (BLE HOGP)")")
        if let err = info.initReportErrorCode {
            print("  InitReportErr: \(HIDTabletTransport.formatIOReturn(err))")
        }
        if info.spec.hasBattery && info.spec.transport == .bluetoothLE {
            bleBatteryReader.startMonitoring(productName: info.productString, physicalDeviceUniqueID: info.physicalDeviceUniqueID)
        }
        print("Listening for HID reports (move pen or press express keys)...")
        fflush(stdout)
    }

    func transportDidDisconnect(_ transport: HIDTabletTransport) {
        bleBatteryReader.stop()
        print("DISCONNECTED")
        fflush(stdout)
    }

    func transport(_ transport: HIDTabletTransport, didReceiveReport report: [UInt8], reportID: UInt8, timestamp: TimeInterval) {
        count += 1
        let hex = report.map { String(format: "%02X", $0) }.joined(separator: " ")
        let packet = HIDReportParser.parse(report, spec: activeSpec)
        print(String(format: "[%5llu] %@  |  %@", count, hex, HIDReportParser.describe(packet)))
        fflush(stdout)
    }

    func transport(_ transport: HIDTabletTransport, didEncounterMessage message: String, isError: Bool) {
        let prefix = isError ? "ERROR" : "INFO"
        print("[\(prefix)] \(message)")
        fflush(stdout)
    }

    func transport(_ transport: HIDTabletTransport, didUpdateBattery status: BatteryStatus) {
        print("[BATTERY] \(status.displayText) (\(status.source.rawValue))")
        fflush(stdout)
    }
}

let args = CommandLine.arguments.dropFirst()
let listOnly = args.contains("--list")
let noInit = args.contains("--no-init")
let seize = args.contains("--seize")
var durationSeconds: Double? = nil
if let idx = args.firstIndex(of: "--seconds"), args.index(after: idx) < args.endIndex {
    durationSeconds = Double(args[args.index(after: idx)])
}

print("=== Permissions ===")
let perms = PermissionManager.currentStatus()
print("  Accessibility   : \(perms.accessibilityGranted ? "GRANTED" : "NOT GRANTED")")
print("  Input Monitoring: \(perms.inputMonitoringGranted ? "GRANTED" : (perms.inputMonitoringDenied ? "DENIED" : "UNKNOWN"))")

print("=== Conflicting Drivers ===")
let conflicts = ConflictDetector.detectRunningConflicts()
if conflicts.isEmpty {
    print("  None running")
} else {
    for c in conflicts {
        print("  PID \(c.pid): \(c.name) \(c.executablePath ?? "")")
    }
}

print("=== XP-Pen HID Interfaces (VID 0x28BD) ===")
let interfaces = HIDTabletTransport.enumerateVendorInterfaces()
if interfaces.isEmpty {
    print("  No XP-Pen HID devices found.")
} else {
    for (i, dict) in interfaces.enumerated() {
        print("  [\(i)] \(dict["product"] ?? "") [\(dict["transport"] ?? "?")] | VID=\(dict["vid"] ?? "") PID=\(dict["pid"] ?? "") | UsagePage=\(dict["usagePage"] ?? "") Usage=\(dict["usage"] ?? "") | In=\(dict["maxIn"] ?? "") Out=\(dict["maxOut"] ?? "")")
    }
}

if listOnly {
    exit(0)
}

let delegate = ProbeDelegate()
let transport = HIDTabletTransport(seizeDevice: seize, autoSeizePreferredDevices: false, sendInitOnConnect: !noInit)
transport.delegate = delegate
transport.start()

if let seconds = durationSeconds {
    Thread.sleep(forTimeInterval: seconds)
    transport.stop()
    exit(0)
} else {
    signal(SIGINT) { _ in
        print("\nExiting deco-probe.")
        exit(0)
    }
    dispatchMain()
}
