import Foundation
import CoreBluetooth

/// Passively reads battery level from an already-connected Bluetooth Low Energy tablet via:
/// 1. XP-Pen / UGEE vendor BLE GATT service `FFE0`, notify characteristic `0003`
///    (streams `02 F2 01 <percent 0..100> <charging 0/1> ...` packets, empirically verified on Deco MW), and
/// 2. Standard Bluetooth SIG GATT Battery Service (`0x180F`) / Battery Level Characteristic (`0x2A19`) as fallback.
///
/// Only initializes `CBCentralManager` when a Bluetooth LE tablet connects so wired-only
/// users never trigger a macOS Bluetooth permission prompt.
public final class BluetoothBatteryReader: NSObject, @unchecked Sendable, CBCentralManagerDelegate, CBPeripheralDelegate {
    public static var batteryServiceUUID: CBUUID { CBUUID(string: "180F") }
    public static var batteryLevelCharacteristicUUID: CBUUID { CBUUID(string: "2A19") }
    public static var xpPenVendorServiceUUID: CBUUID { CBUUID(string: "FFE0") }
    public static var xpPenVendorNotifyCharacteristicUUID: CBUUID { CBUUID(string: "0003") }
    public static var deviceInfoServiceUUID: CBUUID { CBUUID(string: "180A") }
    public static var hidServiceUUID: CBUUID { CBUUID(string: "1812") }

    private let queue = DispatchQueue(label: "com.decominidriver.ble-battery", qos: .utility)
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var batteryCharacteristic: CBCharacteristic?
    private var vendorNotifyCharacteristic: CBCharacteristic?
    private var pollTimer: DispatchSourceTimer?

    private var targetProductName: String?
    private var targetUUID: UUID?
    private var isMonitoring = false

    public var onBatteryUpdate: (@Sendable (BatteryStatus) -> Void)?
    public var onAuthorizationDenied: (@Sendable (Bool) -> Void)?

    public override init() {
        super.init()
    }

    deinit {
        stop()
    }

    /// Parses the 1-byte standard GATT Battery Level (`0x2A19`) characteristic payload (`0...100%`).
    public static func parseBatteryLevelData(_ data: Data) -> Int? {
        guard let raw = data.first, raw <= 100 else { return nil }
        return Int(raw)
    }

    /// Parses XP-Pen / UGEE vendor BLE GATT `FFE0/0003` battery notifications:
    /// `02 F2 01 <percent 0..100> <charging 0/1> ...` (e.g. `02 F2 01 63 00 00 00 08 01 40` = 99%, discharging).
    public static func parseVendorBatteryData(_ data: Data) -> (percentage: Int, isCharging: Bool)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 5,
              bytes[0] == 0x02,
              bytes[1] == 0xF2,
              bytes[2] == 0x01,
              bytes[3] <= 100 else {
            return nil
        }
        return (Int(bytes[3]), bytes[4] != 0)
    }

    /// Begins monitoring the connected BLE tablet's GATT Battery / Vendor Telemetry services.
    public func startMonitoring(productName: String, physicalDeviceUniqueID: String?) {
        queue.async { [weak self] in
            guard let self else { return }
            self.targetProductName = productName.trimmingCharacters(in: .whitespacesAndNewlines)
            self.targetUUID = physicalDeviceUniqueID.flatMap { UUID(uuidString: $0) }
            self.isMonitoring = true

            if self.central == nil {
                self.central = CBCentralManager(
                    delegate: self,
                    queue: self.queue,
                    options: [CBCentralManagerOptionShowPowerAlertKey: false]
                )
            } else if self.central?.state == .poweredOn {
                self.onAuthorizationDenied?(false)
                self.attachAndReadIfAvailable()
            } else if self.central?.state == .unauthorized {
                self.onAuthorizationDenied?(true)
            }
        }
    }

    /// Triggers an immediate GATT battery read or re-subscribes/re-discovers if not yet attached.
    public func refresh() {
        queue.async { [weak self] in
            guard let self, self.isMonitoring else { return }
            if let peripheral = self.peripheral, peripheral.state == .connected {
                if let vendorChar = self.vendorNotifyCharacteristic {
                    if !vendorChar.isNotifying {
                        peripheral.setNotifyValue(true, for: vendorChar)
                    }
                }
                if let stdChar = self.batteryCharacteristic {
                    peripheral.readValue(for: stdChar)
                }
                if self.vendorNotifyCharacteristic == nil && self.batteryCharacteristic == nil {
                    peripheral.discoverServices([Self.xpPenVendorServiceUUID, Self.batteryServiceUUID])
                }
            } else if self.central?.state == .poweredOn {
                self.attachAndReadIfAvailable()
            } else if self.central?.state == .unauthorized {
                self.onAuthorizationDenied?(true)
            }
        }
    }

    /// Stops polling and detaches any active GATT client connection.
    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.isMonitoring = false
            self.targetProductName = nil
            self.targetUUID = nil
            self.cancelPollTimer()
            self.batteryCharacteristic = nil
            self.vendorNotifyCharacteristic = nil
            if let p = self.peripheral {
                p.delegate = nil
                self.central?.cancelPeripheralConnection(p)
                self.peripheral = nil
            }
        }
    }

    // MARK: - Discovery & Polling (runs on `queue`)

    private func attachAndReadIfAvailable() {
        guard isMonitoring, let central, central.state == .poweredOn else { return }

        if let existing = peripheral {
            if existing.state == .connected {
                if let vendorChar = vendorNotifyCharacteristic, !vendorChar.isNotifying {
                    existing.setNotifyValue(true, for: vendorChar)
                }
                if let stdChar = batteryCharacteristic {
                    existing.readValue(for: stdChar)
                }
                if vendorNotifyCharacteristic == nil && batteryCharacteristic == nil {
                    existing.discoverServices([Self.xpPenVendorServiceUUID, Self.batteryServiceUUID])
                }
                return
            }
            if existing.state == .connecting {
                return
            }
        }

        guard let matched = findConnectedPeripheral(in: central) else { return }
        peripheral = matched
        matched.delegate = self
        central.connect(matched, options: nil)
    }

    private func findConnectedPeripheral(in central: CBCentralManager) -> CBPeripheral? {
        // 1. Exact CoreBluetooth identifier match using IOKit's `PhysicalDeviceUniqueID`.
        if let uuid = targetUUID {
            let byID = central.retrievePeripherals(withIdentifiers: [uuid])
            if let exact = byID.first {
                return exact
            }
        }

        // 2. Match among currently connected BLE peripherals advertising Vendor (FFE0), Battery (180F),
        // Device Info (180A), or HID (1812). Note: macOS hides 1812 from CoreBluetooth, while 180A/FFE0 remain visible.
        let candidates = central.retrieveConnectedPeripherals(withServices: [
            Self.xpPenVendorServiceUUID,
            Self.batteryServiceUUID,
            Self.deviceInfoServiceUUID,
            Self.hidServiceUUID
        ])
        if let uuid = targetUUID, let exact = candidates.first(where: { $0.identifier == uuid }) {
            return exact
        }

        if let expectedName = targetProductName?.lowercased(), !expectedName.isEmpty {
            if let exactName = candidates.first(where: { ($0.name ?? "").lowercased() == expectedName }) {
                return exactName
            }
            if let partial = candidates.first(where: { candidate in
                let lower = (candidate.name ?? "").lowercased()
                return !lower.isEmpty && (lower.contains(expectedName) || expectedName.contains(lower))
            }) {
                return partial
            }
        }

        return candidates.first { ($0.name ?? "").localizedCaseInsensitiveContains("deco") }
    }

    private func startPollTimer() {
        cancelPollTimer()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            guard let self, self.isMonitoring else { return }
            if let p = self.peripheral, p.state == .connected {
                if let vendorChar = self.vendorNotifyCharacteristic, !vendorChar.isNotifying {
                    p.setNotifyValue(true, for: vendorChar)
                }
                if let stdChar = self.batteryCharacteristic {
                    p.readValue(for: stdChar)
                }
            } else if self.central?.state == .poweredOn {
                self.attachAndReadIfAvailable()
            }
        }
        pollTimer = timer
        timer.resume()
    }

    private func cancelPollTimer() {
        pollTimer?.cancel()
        pollTimer = nil
    }

    // MARK: - CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard isMonitoring else { return }
        switch central.state {
        case .poweredOn:
            onAuthorizationDenied?(false)
            attachAndReadIfAvailable()
        case .unauthorized:
            onAuthorizationDenied?(true)
            cancelPollTimer()
            batteryCharacteristic = nil
            vendorNotifyCharacteristic = nil
        default:
            cancelPollTimer()
            batteryCharacteristic = nil
            vendorNotifyCharacteristic = nil
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isMonitoring, peripheral.identifier == self.peripheral?.identifier else { return }
        peripheral.delegate = self
        peripheral.discoverServices([Self.xpPenVendorServiceUUID, Self.batteryServiceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        batteryCharacteristic = nil
        vendorNotifyCharacteristic = nil
        cancelPollTimer()
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        batteryCharacteristic = nil
        vendorNotifyCharacteristic = nil
        cancelPollTimer()
        if isMonitoring {
            queue.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.attachAndReadIfAvailable()
            }
        }
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isMonitoring, error == nil, let services = peripheral.services else { return }
        for service in services {
            if service.uuid == Self.xpPenVendorServiceUUID {
                peripheral.discoverCharacteristics([Self.xpPenVendorNotifyCharacteristicUUID], for: service)
            } else if service.uuid == Self.batteryServiceUUID {
                peripheral.discoverCharacteristics([Self.batteryLevelCharacteristicUUID], for: service)
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard isMonitoring, error == nil, let chars = service.characteristics else { return }
        for char in chars {
            if char.uuid == Self.xpPenVendorNotifyCharacteristicUUID {
                vendorNotifyCharacteristic = char
                if char.properties.contains(.notify) || char.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: char)
                }
                startPollTimer()
            } else if char.uuid == Self.batteryLevelCharacteristicUUID {
                batteryCharacteristic = char
                peripheral.readValue(for: char)
                if char.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: char)
                }
                startPollTimer()
            }
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isMonitoring, error == nil, let data = characteristic.value else { return }

        if characteristic.uuid == Self.xpPenVendorNotifyCharacteristicUUID {
            guard let parsed = Self.parseVendorBatteryData(data) else { return }
            let status = BatteryStatus(
                percentage: parsed.percentage,
                isCharging: parsed.isCharging,
                source: .bluetoothGATT,
                updatedAt: ProcessInfo.processInfo.systemUptime
            )
            onBatteryUpdate?(status)
            return
        }

        if characteristic.uuid == Self.batteryLevelCharacteristicUUID {
            guard let percent = Self.parseBatteryLevelData(data) else { return }
            let status = BatteryStatus(
                percentage: percent,
                isCharging: nil,
                source: .bluetoothGATT,
                updatedAt: ProcessInfo.processInfo.systemUptime
            )
            onBatteryUpdate?(status)
        }
    }
}
