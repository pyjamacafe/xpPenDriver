import Foundation
import CoreBluetooth

/// Passively reads battery level from an already-connected Bluetooth Low Energy tablet
/// via the standard Bluetooth SIG GATT Battery Service (`0x180F`) and Battery Level
/// Characteristic (`0x2A19`).
///
/// Only initializes `CBCentralManager` when a Bluetooth LE tablet connects so wired-only
/// users never trigger a macOS Bluetooth permission prompt.
public final class BluetoothBatteryReader: NSObject, @unchecked Sendable, CBCentralManagerDelegate, CBPeripheralDelegate {
    public static var batteryServiceUUID: CBUUID { CBUUID(string: "180F") }
    public static var batteryLevelCharacteristicUUID: CBUUID { CBUUID(string: "2A19") }
    public static var hidServiceUUID: CBUUID { CBUUID(string: "1812") }

    private let queue = DispatchQueue(label: "com.decominidriver.ble-battery", qos: .utility)
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var batteryCharacteristic: CBCharacteristic?
    private var pollTimer: DispatchSourceTimer?

    private var targetProductName: String?
    private var targetUUID: UUID?
    private var isMonitoring = false

    public var onBatteryUpdate: (@Sendable (BatteryStatus) -> Void)?

    public override init() {
        super.init()
    }

    deinit {
        stop()
    }

    /// Parses the 1-byte GATT Battery Level (`0x2A19`) characteristic payload (`0...100%`).
    public static func parseBatteryLevelData(_ data: Data) -> Int? {
        guard let raw = data.first, raw <= 100 else { return nil }
        return Int(raw)
    }

    /// Begins monitoring the connected BLE tablet's GATT Battery Service.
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
                self.attachAndReadIfAvailable()
            }
        }
    }

    /// Triggers an immediate GATT battery read (or re-discovery if not yet attached).
    public func refresh() {
        queue.async { [weak self] in
            guard let self, self.isMonitoring else { return }
            if let peripheral = self.peripheral,
               peripheral.state == .connected,
               let characteristic = self.batteryCharacteristic {
                peripheral.readValue(for: characteristic)
            } else if self.central?.state == .poweredOn {
                self.attachAndReadIfAvailable()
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
                if let char = batteryCharacteristic {
                    existing.readValue(for: char)
                } else {
                    existing.discoverServices([Self.batteryServiceUUID])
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

        // 2. Match among currently connected BLE peripherals advertising Battery (0x180F) or HID (0x1812).
        let candidates = central.retrieveConnectedPeripherals(withServices: [Self.batteryServiceUUID, Self.hidServiceUUID])
        if let uuid = targetUUID, let exact = candidates.first(where: { $0.identifier == uuid }) {
            return exact
        }

        if let expectedName = targetProductName?.lowercased(), !expectedName.isEmpty {
            if let exactName = candidates.first(where: { ($0.name ?? "").lowercased() == expectedName }) {
                return exactName
            }
            if let partial = candidates.first(where: { name in
                let lower = (name.name ?? "").lowercased()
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
            if let p = self.peripheral, p.state == .connected, let char = self.batteryCharacteristic {
                p.readValue(for: char)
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
        if central.state == .poweredOn {
            attachAndReadIfAvailable()
        } else {
            cancelPollTimer()
            batteryCharacteristic = nil
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard isMonitoring, peripheral.identifier == self.peripheral?.identifier else { return }
        peripheral.delegate = self
        peripheral.discoverServices([Self.batteryServiceUUID])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        batteryCharacteristic = nil
        cancelPollTimer()
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        batteryCharacteristic = nil
        cancelPollTimer()
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isMonitoring, error == nil, let services = peripheral.services else { return }
        for service in services where service.uuid == Self.batteryServiceUUID {
            peripheral.discoverCharacteristics([Self.batteryLevelCharacteristicUUID], for: service)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard isMonitoring, error == nil, let chars = service.characteristics else { return }
        for char in chars where char.uuid == Self.batteryLevelCharacteristicUUID {
            batteryCharacteristic = char
            peripheral.readValue(for: char)
            if char.properties.contains(.notify) {
                peripheral.setNotifyValue(true, for: char)
            }
            startPollTimer()
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard isMonitoring,
              error == nil,
              characteristic.uuid == Self.batteryLevelCharacteristicUUID,
              let data = characteristic.value,
              let percent = Self.parseBatteryLevelData(data) else {
            return
        }

        let status = BatteryStatus(
            percentage: percent,
            isCharging: nil,
            source: .bluetoothGATT,
            updatedAt: ProcessInfo.processInfo.systemUptime
        )
        onBatteryUpdate?(status)
    }
}
