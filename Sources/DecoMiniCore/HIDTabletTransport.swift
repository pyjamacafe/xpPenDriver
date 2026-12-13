import Foundation
import IOKit
import IOKit.hid

/// Callbacks emitted by `HIDTabletTransport` on its dedicated high-priority HID RunLoop thread.
public protocol HIDTabletTransportDelegate: AnyObject, Sendable {
    func transport(_ transport: HIDTabletTransport, didConnect info: ConnectedDeviceInfo)
    func transportDidDisconnect(_ transport: HIDTabletTransport)
    func transport(_ transport: HIDTabletTransport, didReceiveReport report: [UInt8], reportID: UInt8, timestamp: TimeInterval)
    func transport(_ transport: HIDTabletTransport, didEncounterMessage message: String, isError: Bool)
    func transport(_ transport: HIDTabletTransport, didUpdateAccessDenied denied: Bool)
    func transport(_ transport: HIDTabletTransport, didUpdateBattery status: BatteryStatus)
}

public extension HIDTabletTransportDelegate {
    func transport(_ transport: HIDTabletTransport, didUpdateAccessDenied denied: Bool) {}
    func transport(_ transport: HIDTabletTransport, didUpdateBattery status: BatteryStatus) {}
}

/// Manages the native `IOHIDManager` connection to supported XP-Pen Deco HID interfaces
/// (both USB vendor `UsagePage = 0xFF0A` and Bluetooth LE HOGP `UsagePage = 0x0001 / Usage = 0x02`)
/// on a dedicated high-priority `CFRunLoop` thread.
public final class HIDTabletTransport: @unchecked Sendable {
    public weak var delegate: HIDTabletTransportDelegate?

    private let specs: [DeviceSpec]
    private var shouldSeizeDevice: Bool
    private var autoSeizePreferredDevices: Bool
    private var sendInitOnConnect: Bool

    private let stateLock = NSLock()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var isRunning = false

    // Accessed strictly on the HID RunLoop thread.
    private var manager: IOHIDManager?
    private var matchedDevices: [(device: IOHIDDevice, spec: DeviceSpec)] = []
    private var activeDevice: IOHIDDevice?
    private var activeSpec: DeviceSpec?
    private var activeInfo: ConnectedDeviceInfo?
    private var inputBuffer: UnsafeMutablePointer<UInt8>?
    private var inputBufferCapacity: Int = 0
    private var retainedSelf: Unmanaged<HIDTabletTransport>?

    public init(
        specs: [DeviceSpec] = DeviceSpec.supportedDevices,
        seizeDevice: Bool = false,
        autoSeizePreferredDevices: Bool = true,
        sendInitOnConnect: Bool = true
    ) {
        self.specs = specs
        self.shouldSeizeDevice = seizeDevice
        self.autoSeizePreferredDevices = autoSeizePreferredDevices
        self.sendInitOnConnect = sendInitOnConnect
    }

    deinit {
        stop()
    }

    public func setSeizeDevice(_ seize: Bool) {
        stateLock.lock()
        let auto = autoSeizePreferredDevices
        stateLock.unlock()
        setSeizePolicy(explicitSeize: seize, autoSeizePreferredDevices: auto)
    }

    /// Updates both explicit user seize and automatic seize for devices that prefer exclusive access (e.g. BLE HOGP).
    /// Re-opens the active device only when its effective seize state actually changes.
    public func setSeizePolicy(explicitSeize: Bool, autoSeizePreferredDevices: Bool) {
        stateLock.lock()
        let prevExplicit = shouldSeizeDevice
        let prevAuto = self.autoSeizePreferredDevices
        shouldSeizeDevice = explicitSeize
        self.autoSeizePreferredDevices = autoSeizePreferredDevices
        let running = isRunning
        let rl = runLoop
        stateLock.unlock()

        guard running, let rl, (prevExplicit != explicitSeize || prevAuto != autoSeizePreferredDevices) else {
            return
        }

        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            guard let self, let device = self.activeDevice, let spec = self.activeSpec else { return }
            let wantSeize = explicitSeize || (autoSeizePreferredDevices && spec.prefersExclusiveSeize)
            let currentlySeized = self.activeInfo?.seized ?? false
            guard wantSeize != currentlySeized else { return }
            self.detachActiveDevice(notify: false)
            self.activateDevice(device, spec: spec)
        }
        CFRunLoopWakeUp(rl)
    }

    public func start() {
        stateLock.lock()
        guard !isRunning else {
            stateLock.unlock()
            return
        }
        isRunning = true
        let worker = Thread { [weak self] in
            self?.runLoopMain()
        }
        worker.name = "com.decominidriver.hid-loop"
        worker.qualityOfService = .userInteractive
        self.thread = worker
        stateLock.unlock()
        worker.start()
    }

    public func stop() {
        stateLock.lock()
        guard isRunning else {
            stateLock.unlock()
            return
        }
        isRunning = false
        let rl = runLoop
        let worker = thread
        stateLock.unlock()

        if let rl {
            let isOnWorker = (worker != nil && Thread.current == worker)
            if isOnWorker {
                teardownOnRunLoop()
                CFRunLoopStop(rl)
            } else {
                let done = DispatchSemaphore(value: 0)
                CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
                    self?.teardownOnRunLoop()
                    CFRunLoopStop(rl)
                    done.signal()
                }
                CFRunLoopWakeUp(rl)
                _ = done.wait(timeout: .now() + 0.5)
            }
        }
    }

    public func restart() {
        stateLock.lock()
        let rl = runLoop
        let running = isRunning
        stateLock.unlock()

        guard running, let rl else {
            start()
            return
        }

        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            self?.teardownOnRunLoop()
            self?.setupManagerOnRunLoop(rl)
        }
        CFRunLoopWakeUp(rl)
    }

    /// Re-sends the vendor initialization packet (`[0x02, 0xB0, 0x04]`) to the active tablet
    /// (for example after macOS wakes from sleep or via manual diagnostics action).
    public func reinitializeDevice() {
        stateLock.lock()
        let rl = runLoop
        stateLock.unlock()
        guard let rl else { return }

        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            guard let self, let device = self.activeDevice, let spec = self.activeSpec else { return }
            guard spec.requiresInitReport else {
                self.delegate?.transport(
                    self,
                    didEncounterMessage: "\(spec.name) uses native \(spec.transport.displayName) HID (no vendor init report required).",
                    isError: false
                )
                return
            }
            let maxOut = self.intProperty(device, key: kIOHIDMaxOutputReportSizeKey) ?? spec.outputReportLength
            let (ok, err) = self.sendInitReport(device: device, spec: spec, maxOutputSize: maxOut)
            if ok {
                self.delegate?.transport(self, didEncounterMessage: "Re-sent vendor init report (02 B0 04).", isError: false)
            } else {
                let code = err ?? -1
                self.delegate?.transport(self, didEncounterMessage: "Re-init failed (\(Self.formatIOReturn(code))).", isError: true)
            }
            if let old = self.activeInfo {
                let updated = ConnectedDeviceInfo(
                    spec: old.spec,
                    productString: old.productString,
                    manufacturerString: old.manufacturerString,
                    transportString: old.transportString,
                    physicalDeviceUniqueID: old.physicalDeviceUniqueID,
                    locationID: old.locationID,
                    maxInputReportSize: old.maxInputReportSize,
                    maxOutputReportSize: old.maxOutputReportSize,
                    reportIntervalMicroseconds: old.reportIntervalMicroseconds,
                    seized: old.seized,
                    initReportSucceeded: ok,
                    initReportErrorCode: err
                )
                self.activeInfo = updated
                self.delegate?.transport(self, didConnect: updated)
            }
        }
        CFRunLoopWakeUp(rl)
    }

    /// Queries the active IOHIDDevice / IORegistry tree for macOS-exposed `"BatteryPercent"` telemetry.
    public func refreshBattery() {
        stateLock.lock()
        let rl = runLoop
        stateLock.unlock()
        guard let rl else { return }

        CFRunLoopPerformBlock(rl, CFRunLoopMode.defaultMode.rawValue) { [weak self] in
            guard let self, let device = self.activeDevice else { return }
            if let battery = self.readIOKitBatteryStatus(for: device) {
                self.delegate?.transport(self, didUpdateBattery: battery)
            }
        }
        CFRunLoopWakeUp(rl)
    }

    /// Enumerates all attached XP-Pen HID interfaces without opening or modifying them (useful for CLI diagnostics).
    public static func enumerateVendorInterfaces(vendorID: Int = DeviceSpec.xpPenVendorID) -> [[String: String]] {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [kIOHIDVendorIDKey as String: vendorID]
        IOHIDManagerSetDeviceMatching(mgr, match as CFDictionary)
        IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let cfSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else { return [] }
        return cfSet.map { dev in
            func str(_ key: String) -> String {
                (IOHIDDeviceGetProperty(dev, key as CFString) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            }
            func num(_ key: String) -> Int {
                (IOHIDDeviceGetProperty(dev, key as CFString) as? NSNumber)?.intValue ?? 0
            }
            let vid = num(kIOHIDVendorIDKey)
            let pid = num(kIOHIDProductIDKey)
            let up = num(kIOHIDPrimaryUsagePageKey)
            let u = num(kIOHIDPrimaryUsageKey)
            return [
                "product": str(kIOHIDProductKey),
                "manufacturer": str(kIOHIDManufacturerKey),
                "transport": str(kIOHIDTransportKey),
                "vid": String(format: "0x%04X (%d)", vid, vid),
                "pid": String(format: "0x%04X (%d)", pid, pid),
                "usagePage": String(format: "0x%04X (%d)", up, up),
                "usage": String(format: "0x%02X (%d)", u, u),
                "maxIn": "\(num(kIOHIDMaxInputReportSizeKey))",
                "maxOut": "\(num(kIOHIDMaxOutputReportSizeKey))",
                "maxFeat": "\(num(kIOHIDMaxFeatureReportSizeKey))",
                "location": String(format: "0x%08X", num(kIOHIDLocationIDKey)),
                "intervalUs": "\(num(kIOHIDReportIntervalKey))"
            ]
        }.sorted {
            let lhs = ($0["transport"] ?? "", $0["usagePage"] ?? "")
            let rhs = ($1["transport"] ?? "", $1["usagePage"] ?? "")
            return lhs < rhs
        }
    }

    // MARK: - RunLoop Thread Lifecycle

    private func runLoopMain() {
        let rl = CFRunLoopGetCurrent()!
        stateLock.lock()
        self.runLoop = rl
        let stillRunning = self.isRunning
        stateLock.unlock()

        guard stillRunning else { return }

        setupManagerOnRunLoop(rl)
        CFRunLoopRun()
        teardownOnRunLoop()

        stateLock.lock()
        self.runLoop = nil
        self.thread = nil
        stateLock.unlock()
    }

    private func setupManagerOnRunLoop(_ rl: CFRunLoop) {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = mgr

        let matchCriteria: [[String: Any]] = specs.map { spec in
            [
                kIOHIDVendorIDKey as String: spec.vendorID,
                kIOHIDProductIDKey as String: spec.productID,
                kIOHIDPrimaryUsagePageKey as String: spec.usagePage,
                kIOHIDPrimaryUsageKey as String: spec.usage
            ]
        }
        IOHIDManagerSetDeviceMatchingMultiple(mgr, matchCriteria as CFArray)

        let contextPtr = Unmanaged.passRetained(self)
        self.retainedSelf = contextPtr

        IOHIDManagerRegisterDeviceMatchingCallback(mgr, hidDeviceMatchedCallback, contextPtr.toOpaque())
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, hidDeviceRemovedCallback, contextPtr.toOpaque())
        IOHIDManagerScheduleWithRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)

        let openResult = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            let denied = openResult == kIOReturnNotPermitted
            delegate?.transport(self, didUpdateAccessDenied: denied)
            delegate?.transport(
                self,
                didEncounterMessage: "IOHIDManagerOpen failed (\(Self.formatIOReturn(openResult))). Grant Input Monitoring permission if blocked.",
                isError: true
            )
        } else {
            delegate?.transport(self, didUpdateAccessDenied: false)
        }
    }

    private func teardownOnRunLoop() {
        matchedDevices.removeAll()
        detachActiveDevice(notify: true)

        if let mgr = manager {
            if let rl = CFRunLoopGetCurrent() {
                IOHIDManagerUnscheduleFromRunLoop(mgr, rl, CFRunLoopMode.defaultMode.rawValue)
            }
            IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
            manager = nil
        }

        if let retained = retainedSelf {
            retainedSelf = nil
            retained.release()
        }
    }

    fileprivate func handleDeviceMatched(_ device: IOHIDDevice) {
        let vid = intProperty(device, key: kIOHIDVendorIDKey) ?? 0
        let pid = intProperty(device, key: kIOHIDProductIDKey) ?? 0
        let usagePage = intProperty(device, key: kIOHIDPrimaryUsagePageKey) ?? 0
        let usage = intProperty(device, key: kIOHIDPrimaryUsageKey) ?? 0
        let transportStr = stringProperty(device, key: kIOHIDTransportKey)

        guard let spec = DeviceSpec.match(
            vendorID: vid,
            productID: pid,
            usagePage: usagePage,
            usage: usage,
            transportString: transportStr,
            in: specs
        ) else {
            return
        }

        if !matchedDevices.contains(where: { CFEqual($0.device, device) }) {
            matchedDevices.append((device: device, spec: spec))
        }

        if let currentSpec = activeSpec {
            // Upgrade cleanly if a higher-priority transport attaches (e.g. USB vendor mode while BLE is active).
            guard spec.connectionPriority > currentSpec.connectionPriority else { return }
            detachActiveDevice(notify: false)
        }

        activateDevice(device, spec: spec)
    }

    private func selectBestAvailableDevice() {
        guard activeDevice == nil else { return }
        guard let best = matchedDevices.max(by: { $0.spec.connectionPriority < $1.spec.connectionPriority }) else {
            return
        }
        activateDevice(best.device, spec: best.spec)
    }

    private func activateDevice(_ device: IOHIDDevice, spec: DeviceSpec) {
        stateLock.lock()
        let explicitSeize = shouldSeizeDevice
        let autoSeize = autoSeizePreferredDevices
        let wantInit = sendInitOnConnect
        stateLock.unlock()

        let wantSeize = explicitSeize || (autoSeize && spec.prefersExclusiveSeize)

        var didSeize = false
        var openStatus: IOReturn
        if wantSeize {
            openStatus = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            if openStatus == kIOReturnSuccess {
                didSeize = true
            } else {
                delegate?.transport(
                    self,
                    didEncounterMessage: "Exclusive seize failed (\(Self.formatIOReturn(openStatus))); falling back to shared open.",
                    isError: false
                )
                openStatus = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            }
        } else {
            openStatus = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        guard openStatus == kIOReturnSuccess else {
            let denied = openStatus == kIOReturnNotPermitted
            if denied {
                delegate?.transport(self, didUpdateAccessDenied: true)
            }
            let hint = denied
                ? " Enable Input Monitoring for DecoMiniDriver in System Settings, then Quit & Relaunch."
                : ""
            delegate?.transport(
                self,
                didEncounterMessage: "Unable to open \(spec.name) (\(Self.formatIOReturn(openStatus))).\(hint)",
                isError: true
            )
            return
        }
        delegate?.transport(self, didUpdateAccessDenied: false)

        let maxIn = max(intProperty(device, key: kIOHIDMaxInputReportSizeKey) ?? spec.inputReportLength, spec.inputReportLength)
        let maxOut = intProperty(device, key: kIOHIDMaxOutputReportSizeKey) ?? spec.outputReportLength
        let product = stringProperty(device, key: kIOHIDProductKey) ?? spec.name
        let manufacturer = stringProperty(device, key: kIOHIDManufacturerKey) ?? "UGTABLET"
        let transportStr = stringProperty(device, key: kIOHIDTransportKey) ?? spec.transport.displayName
        let uniqueID = stringProperty(device, key: kIOHIDPhysicalDeviceUniqueIDKey)
        let locationID = intProperty(device, key: kIOHIDLocationIDKey) ?? 0
        let reportInterval = intProperty(device, key: kIOHIDReportIntervalKey) ?? 0

        if let rl = CFRunLoopGetCurrent() {
            IOHIDDeviceScheduleWithRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
        }

        allocateInputBuffer(capacity: max(maxIn, 64))
        if let buffer = inputBuffer, let ctx = retainedSelf?.toOpaque() {
            IOHIDDeviceRegisterInputReportCallback(
                device,
                buffer,
                inputBufferCapacity,
                hidInputReportCallback,
                ctx
            )
        }

        var initOK = true
        var initErr: Int32? = nil
        if wantInit && spec.requiresInitReport {
            let result = sendInitReport(device: device, spec: spec, maxOutputSize: maxOut)
            initOK = result.succeeded
            initErr = result.errorCode
            if !initOK, let err = initErr {
                delegate?.transport(
                    self,
                    didEncounterMessage: "Connected to \(product), but vendor init report returned \(Self.formatIOReturn(err)).",
                    isError: true
                )
            }
        }

        activeDevice = device
        activeSpec = spec

        let info = ConnectedDeviceInfo(
            spec: spec,
            productString: product,
            manufacturerString: manufacturer,
            transportString: transportStr,
            physicalDeviceUniqueID: uniqueID,
            locationID: locationID,
            maxInputReportSize: maxIn,
            maxOutputReportSize: maxOut,
            reportIntervalMicroseconds: reportInterval,
            seized: didSeize,
            initReportSucceeded: initOK,
            initReportErrorCode: initErr
        )
        activeInfo = info
        delegate?.transport(self, didConnect: info)
        if let battery = readIOKitBatteryStatus(for: device) {
            delegate?.transport(self, didUpdateBattery: battery)
        }
    }

    fileprivate func handleDeviceRemoved(_ device: IOHIDDevice) {
        matchedDevices.removeAll { CFEqual($0.device, device) }
        guard let active = activeDevice, CFEqual(active, device) else { return }
        detachActiveDevice(notify: true)
        selectBestAvailableDevice()
    }

    fileprivate func handleInputReport(
        result: IOReturn,
        reportID: UInt32,
        reportPtr: UnsafeMutablePointer<UInt8>,
        reportLength: CFIndex
    ) {
        if result == kIOReturnNotPermitted {
            delegate?.transport(self, didUpdateAccessDenied: true)
            delegate?.transport(
                self,
                didEncounterMessage: "HID input report blocked (kIOReturnNotPermitted). Enable Input Monitoring and Quit & Relaunch.",
                isError: true
            )
            return
        }
        guard result == kIOReturnSuccess, reportLength > 0 else { return }
        let timestamp = ProcessInfo.processInfo.systemUptime
        let expected = activeSpec?.inputReportLength ?? 12
        let protocolKind = activeSpec?.protocolKind ?? .xpPenVendor
        let buf = UnsafeBufferPointer(start: reportPtr, count: Int(reportLength))
        let normalized = HIDReportParser.normalizeReport(
            reportID: Int(reportID),
            bytes: buf,
            expectedLength: expected,
            protocolKind: protocolKind
        )
        guard !normalized.isEmpty else { return }
        delegate?.transport(self, didReceiveReport: normalized, reportID: normalized[0], timestamp: timestamp)
    }

    private func detachActiveDevice(notify: Bool) {
        if let device = activeDevice {
            if let buffer = inputBuffer {
                IOHIDDeviceRegisterInputReportCallback(device, buffer, inputBufferCapacity, nil, nil)
            }
            if let rl = CFRunLoopGetCurrent() {
                IOHIDDeviceUnscheduleFromRunLoop(device, rl, CFRunLoopMode.defaultMode.rawValue)
            }
            IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
            activeDevice = nil
            activeSpec = nil
            activeInfo = nil
            if notify {
                delegate?.transportDidDisconnect(self)
            }
        }
        deallocateInputBuffer()
    }

    private func sendInitReport(device: IOHIDDevice, spec: DeviceSpec, maxOutputSize: Int) -> (succeeded: Bool, errorCode: Int32?) {
        let targetLen = max(maxOutputSize, spec.initReportBytes.count)
        var padded = [UInt8](repeating: 0, count: targetLen)
        for (i, byte) in spec.initReportBytes.enumerated() {
            padded[i] = byte
        }

        let status = padded.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(
                device,
                kIOHIDReportTypeOutput,
                CFIndex(spec.outputReportID),
                base,
                padded.count
            )
        }

        if status == kIOReturnSuccess {
            return (true, nil)
        }

        // Fallback: try compact unpadded init payload in case firmware descriptor size differs.
        if spec.initReportBytes.count != padded.count {
            let compactStatus = spec.initReportBytes.withUnsafeBufferPointer { ptr -> IOReturn in
                guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
                return IOHIDDeviceSetReport(
                    device,
                    kIOHIDReportTypeOutput,
                    CFIndex(spec.outputReportID),
                    base,
                    spec.initReportBytes.count
                )
            }
            if compactStatus == kIOReturnSuccess {
                return (true, nil)
            }
        }

        return (false, status)
    }

    private func allocateInputBuffer(capacity: Int) {
        deallocateInputBuffer()
        inputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
        inputBuffer?.initialize(repeating: 0, count: capacity)
        inputBufferCapacity = capacity
    }

    private func deallocateInputBuffer() {
        if let buffer = inputBuffer {
            buffer.deinitialize(count: inputBufferCapacity)
            buffer.deallocate()
            inputBuffer = nil
            inputBufferCapacity = 0
        }
    }

    private func intProperty(_ device: IOHIDDevice, key: String) -> Int? {
        (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue
    }

    private func stringProperty(_ device: IOHIDDevice, key: String) -> String? {
        (IOHIDDeviceGetProperty(device, key as CFString) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func readIOKitBatteryStatus(for device: IOHIDDevice) -> BatteryStatus? {
        var percent: Int? = intProperty(device, key: "BatteryPercent")
        var charging: Bool? = (IOHIDDeviceGetProperty(device, "BatteryCharging" as CFString) as? NSNumber)?.boolValue
            ?? (IOHIDDeviceGetProperty(device, "Charging" as CFString) as? NSNumber)?.boolValue

        let service = IOHIDDeviceGetService(device)
        if service != IO_OBJECT_NULL {
            if percent == nil {
                let searchOptions: [IOOptionBits] = [
                    IOOptionBits(kIORegistryIterateRecursively),
                    IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
                ]
                for opt in searchOptions {
                    if let val = IORegistryEntrySearchCFProperty(
                        service,
                        kIOServicePlane,
                        "BatteryPercent" as CFString,
                        kCFAllocatorDefault,
                        opt
                    ) as? NSNumber {
                        percent = val.intValue
                        break
                    }
                }
            }
            if charging == nil {
                for key in ["BatteryCharging", "Charging"] {
                    if let val = IORegistryEntrySearchCFProperty(
                        service,
                        kIOServicePlane,
                        key as CFString,
                        kCFAllocatorDefault,
                        IOOptionBits(kIORegistryIterateRecursively)
                    ) as? NSNumber {
                        charging = val.boolValue
                        break
                    }
                }
            }
        }

        guard let pct = percent, (0...100).contains(pct) else { return nil }
        return BatteryStatus(
            percentage: pct,
            isCharging: charging,
            source: .ioKit,
            updatedAt: ProcessInfo.processInfo.systemUptime
        )
    }

    public static func formatIOReturn(_ code: IOReturn) -> String {
        switch code {
        case kIOReturnSuccess: return "kIOReturnSuccess"
        case kIOReturnNotPermitted: return "kIOReturnNotPermitted (0x\(String(UInt32(bitPattern: code), radix: 16)))"
        case kIOReturnExclusiveAccess: return "kIOReturnExclusiveAccess (0x\(String(UInt32(bitPattern: code), radix: 16)))"
        case kIOReturnNotOpen: return "kIOReturnNotOpen"
        case kIOReturnNoDevice: return "kIOReturnNoDevice"
        case kIOReturnUnsupported: return "kIOReturnUnsupported"
        default: return String(format: "IOReturn 0x%08X", UInt32(bitPattern: code))
        }
    }
}

// MARK: - C Trampolines for IOHIDManager / IOHIDDevice

private func hidDeviceMatchedCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    let transport = Unmanaged<HIDTabletTransport>.fromOpaque(context).takeUnretainedValue()
    transport.handleDeviceMatched(device)
}

private func hidDeviceRemovedCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    device: IOHIDDevice
) {
    guard let context else { return }
    let transport = Unmanaged<HIDTabletTransport>.fromOpaque(context).takeUnretainedValue()
    transport.handleDeviceRemoved(device)
}

private func hidInputReportCallback(
    context: UnsafeMutableRawPointer?,
    result: IOReturn,
    sender: UnsafeMutableRawPointer?,
    type: IOHIDReportType,
    reportID: UInt32,
    report: UnsafeMutablePointer<UInt8>,
    reportLength: CFIndex
) {
    guard let context else { return }
    let transport = Unmanaged<HIDTabletTransport>.fromOpaque(context).takeUnretainedValue()
    transport.handleInputReport(result: result, reportID: reportID, reportPtr: report, reportLength: reportLength)
}
