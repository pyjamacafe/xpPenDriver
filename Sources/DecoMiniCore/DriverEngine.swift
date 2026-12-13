import Foundation
import CoreGraphics
import os

/// Snapshot of live decoded tablet telemetry consumed by the UI at display refresh rate.
public struct LiveTelemetrySnapshot: Sendable, Equatable {
    public var connectedDevice: ConnectedDeviceInfo?
    public var inRange: Bool = false
    public var tipDown: Bool = false
    public var rawX: UInt32 = 0
    public var rawY: UInt32 = 0
    /// Normalized pen coordinates in `[0, 1] x [0, 1]` AFTER applying active tablet rotation.
    public var normalizedX: Double = 0
    public var normalizedY: Double = 0
    public var screenX: Double = 0
    public var screenY: Double = 0
    public var rawPressure: UInt16 = 0
    public var normalizedPressure: Double = 0
    public var curvedPressure: Double = 0
    public var rawTiltX: Int8 = 0
    public var rawTiltY: Int8 = 0
    /// Effective normalized tilt in `[-1, 1]` sent to macOS.
    public var effectiveTiltX: Double = 0
    public var effectiveTiltY: Double = 0
    public var penButton1Pressed: Bool = false
    public var penButton2Pressed: Bool = false
    public var hardwareEraser: Bool = false
    public var effectiveEraser: Bool = false
    public var expressKeyMask: UInt32 = 0
    public var precisionModeActive: Bool = false
    public var panScrollActive: Bool = false
    public var reportRateHz: Double = 0
    public var totalPackets: UInt64 = 0
    /// Number of decoded user input packets (`.pen`, `.aux`, `.outOfRange`), excluding firmware init echoes.
    public var inputPackets: UInt64 = 0
    /// Live battery level reported by wireless-capable tablets (via Vendor HID, IOKit, or Bluetooth GATT).
    public var battery: BatteryStatus? = nil
    /// `true` if `IOHIDManager` / `IOHIDDevice` reported `kIOReturnNotPermitted`.
    public var hidAccessDenied: Bool = false
    /// `true` if CoreBluetooth reported `.unauthorized` while reading BLE tablet battery.
    public var bluetoothPermissionDenied: Bool = false
    public var lastStatusMessage: String?
    public var lastStatusIsError: Bool = false

    public var hasReceivedInputPackets: Bool {
        inputPackets > 0
    }

    public init() {}

    public func isExpressKeyPressed(_ index: Int) -> Bool {
        guard (0..<8).contains(index) else { return false }
        return (expressKeyMask & (UInt32(1) << index)) != 0
    }
}

/// High-level callbacks for driver commands triggered by tablet express keys or pen buttons.
public enum DriverCommand: Sendable {
    case cycleDisplay
    case toggleMappingMode
}

/// Coordinates raw HID reports, coordinate mapping, 1-Euro smoothing, pressure curve evaluation,
/// synthetic `CGEvent` injection, and lock-protected telemetry snapshots.
public final class DriverEngine: @unchecked Sendable, HIDTabletTransportDelegate {
    private struct SharedInputs: Sendable {
        var config: DriverConfig
        var activeProfile: TabletProfile
        var displays: [DisplayDescriptor]
        var packetCaptureEnabled: Bool
        var doubleClickInterval: TimeInterval
    }

    private struct SharedOutputs: Sendable {
        var telemetry: LiveTelemetrySnapshot
        var packetLog: [RawPacketLogEntry]
    }

    private let inputsLock: OSAllocatedUnfairLock<SharedInputs>
    private let outputsLock: OSAllocatedUnfairLock<SharedOutputs>
    private let transport: HIDTabletTransport
    private let injector = EventInjector()
    private let bleBatteryReader = BluetoothBatteryReader()

    // Owned strictly on the HID processing thread.
    private var mapper = CoordinateMapper()
    private var smoother = PointSmoother()
    private var currentSpec: DeviceSpec = .decoMini7V2
    private var prevExpressMask: UInt32 = 0
    private var prevHIDKeyboard: HIDKeyboardReport?
    private var prevPenButton1Raw = false
    private var prevPenButton2Raw = false
    private var penButton1ActionActive = false
    private var penButton2ActionActive = false
    private var toggledEraser = false
    private var holdEraserSlots = Set<BindingSlot>()
    private var precisionSlots = Set<BindingSlot>()
    private var panScrollSlots = Set<BindingSlot>()
    private var lastPanPoint: (x: Double, y: Double)?
    private var packetCounter: UInt64 = 0
    private var inputPacketCounter: UInt64 = 0
    private var rateWindowStart: TimeInterval = 0
    private var rateWindowCount: Int = 0
    private var measuredRateHz: Double = 0
    private var lastPacketWasInjecting = false
    private var lastActiveProfileID: UUID

    private let maxPacketLogEntries = 2000
    private let onCommandLock = OSAllocatedUnfairLock<(@Sendable (DriverCommand) -> Void)?>(initialState: nil)
    private let onDeviceChangeLock = OSAllocatedUnfairLock<(@Sendable (ConnectedDeviceInfo?) -> Void)?>(initialState: nil)

    public init(initialConfig: DriverConfig, initialDisplays: [DisplayDescriptor] = []) {
        let profile = initialConfig.activeProfile()
        self.lastActiveProfileID = profile.id
        self.inputsLock = OSAllocatedUnfairLock(initialState: SharedInputs(
            config: initialConfig,
            activeProfile: profile,
            displays: initialDisplays,
            packetCaptureEnabled: false,
            doubleClickInterval: 0.5
        ))
        self.outputsLock = OSAllocatedUnfairLock(initialState: SharedOutputs(
            telemetry: LiveTelemetrySnapshot(),
            packetLog: []
        ))
        self.transport = HIDTabletTransport(
            specs: DeviceSpec.supportedDevices,
            seizeDevice: initialConfig.seizeDevice,
            autoSeizePreferredDevices: initialConfig.driverEnabled && !initialConfig.dryRunMode,
            sendInitOnConnect: true
        )
        self.transport.delegate = self
        self.bleBatteryReader.onBatteryUpdate = { [weak self] status in
            self?.applyBatteryUpdate(status)
        }
        self.bleBatteryReader.onAuthorizationDenied = { [weak self] denied in
            self?.outputsLock.withLock { state in
                state.telemetry.bluetoothPermissionDenied = denied
            }
        }
    }

    public func setCommandHandler(_ handler: (@Sendable (DriverCommand) -> Void)?) {
        onCommandLock.withLock { $0 = handler }
    }

    public func setDeviceChangeHandler(_ handler: (@Sendable (ConnectedDeviceInfo?) -> Void)?) {
        onDeviceChangeLock.withLock { $0 = handler }
    }

    public func start() {
        transport.start()
    }

    public func stop() {
        bleBatteryReader.stop()
        transport.stop()
        injector.releaseAll()
    }

    public func restartTransport() {
        bleBatteryReader.stop()
        transport.restart()
    }

    public func reinitializeDevice() {
        transport.reinitializeDevice()
    }

    /// Re-queries IOKit and Bluetooth GATT battery services for the currently connected tablet.
    public func refreshBattery() {
        transport.refreshBattery()
        bleBatteryReader.refresh()
    }

    public func updateConfiguration(_ config: DriverConfig, activeProfile: TabletProfile) {
        let prev = inputsLock.withLock { state -> (seize: Bool, autoSeize: Bool) in
            let oldSeize = state.config.seizeDevice
            let oldAuto = state.config.driverEnabled && !state.config.dryRunMode
            state.config = config
            state.activeProfile = activeProfile
            return (oldSeize, oldAuto)
        }
        let nextAuto = config.driverEnabled && !config.dryRunMode
        if prev.seize != config.seizeDevice || prev.autoSeize != nextAuto {
            transport.setSeizePolicy(explicitSeize: config.seizeDevice, autoSeizePreferredDevices: nextAuto)
        }
    }

    public func updateDisplays(_ displays: [DisplayDescriptor]) {
        inputsLock.withLock { state in
            state.displays = displays
        }
    }

    public func updateDoubleClickInterval(_ interval: TimeInterval) {
        inputsLock.withLock { state in
            state.doubleClickInterval = max(0.15, min(interval, 2.0))
        }
    }

    public func setPacketCaptureEnabled(_ enabled: Bool) {
        inputsLock.withLock { state in
            state.packetCaptureEnabled = enabled
        }
    }

    public func clearPacketLog() {
        outputsLock.withLock { state in
            state.packetLog.removeAll(keepingCapacity: true)
        }
    }

    public func readSnapshot() -> (telemetry: LiveTelemetrySnapshot, packetLog: [RawPacketLogEntry]) {
        outputsLock.withLock { ($0.telemetry, $0.packetLog) }
    }

    // MARK: - HIDTabletTransportDelegate (HID Thread)

    public func transport(_ transport: HIDTabletTransport, didConnect info: ConnectedDeviceInfo) {
        currentSpec = info.spec
        resetInteractionState(releaseSyntheticEvents: true)

        outputsLock.withLock { state in
            state.telemetry.connectedDevice = info
            state.telemetry.battery = nil
            state.telemetry.hidAccessDenied = false
            state.telemetry.bluetoothPermissionDenied = false
            if !info.spec.requiresInitReport {
                state.telemetry.lastStatusMessage = "Connected to \(info.spec.name) via \(info.transportString) (\(info.spec.hexIdentifier))"
                state.telemetry.lastStatusIsError = false
            } else {
                state.telemetry.lastStatusMessage = info.initReportSucceeded
                    ? "Connected to \(info.productString) (\(info.spec.hexIdentifier))"
                    : "Connected to \(info.productString) — vendor init failed"
                state.telemetry.lastStatusIsError = !info.initReportSucceeded
            }
        }

        if info.spec.hasBattery && info.spec.transport == .bluetoothLE {
            bleBatteryReader.startMonitoring(
                productName: info.productString,
                physicalDeviceUniqueID: info.physicalDeviceUniqueID
            )
        } else {
            bleBatteryReader.stop()
        }

        let handler = onDeviceChangeLock.withLock { $0 }
        handler?(info)
    }

    public func transportDidDisconnect(_ transport: HIDTabletTransport) {
        bleBatteryReader.stop()
        resetInteractionState(releaseSyntheticEvents: true)
        outputsLock.withLock { state in
            state.telemetry.connectedDevice = nil
            state.telemetry.battery = nil
            state.telemetry.inRange = false
            state.telemetry.tipDown = false
            state.telemetry.rawPressure = 0
            state.telemetry.normalizedPressure = 0
            state.telemetry.curvedPressure = 0
            state.telemetry.penButton1Pressed = false
            state.telemetry.penButton2Pressed = false
            state.telemetry.expressKeyMask = 0
            state.telemetry.reportRateHz = 0
            state.telemetry.lastStatusMessage = "Tablet disconnected — waiting for USB or Bluetooth device"
            state.telemetry.lastStatusIsError = false
        }
        let handler = onDeviceChangeLock.withLock { $0 }
        handler?(nil)
    }

    public func transport(_ transport: HIDTabletTransport, didEncounterMessage message: String, isError: Bool) {
        outputsLock.withLock { state in
            state.telemetry.lastStatusMessage = message
            state.telemetry.lastStatusIsError = isError
        }
    }

    public func transport(_ transport: HIDTabletTransport, didUpdateAccessDenied denied: Bool) {
        outputsLock.withLock { state in
            state.telemetry.hidAccessDenied = denied
        }
    }

    public func transport(_ transport: HIDTabletTransport, didUpdateBattery status: BatteryStatus) {
        applyBatteryUpdate(status)
    }

    private func applyBatteryUpdate(_ status: BatteryStatus) {
        outputsLock.withLock { state in
            guard state.telemetry.connectedDevice != nil else { return }
            // Keep fresher vendor HID battery readings (which also include charging state)
            // ahead of polled IOKit / GATT readings when both arrive concurrently.
            if let existing = state.telemetry.battery,
               existing.source == .vendorHID,
               status.source != .vendorHID,
               (status.updatedAt - existing.updatedAt) < 15.0 {
                return
            }
            state.telemetry.battery = status
        }
    }

    public func transport(_ transport: HIDTabletTransport, didReceiveReport report: [UInt8], reportID: UInt8, timestamp: TimeInterval) {
        let inputs = inputsLock.withLock { $0 }
        injector.doubleClickInterval = inputs.doubleClickInterval

        let shouldInject = inputs.config.driverEnabled && !inputs.config.dryRunMode
        if lastPacketWasInjecting && !shouldInject {
            resetInteractionState(releaseSyntheticEvents: true)
        }
        if lastActiveProfileID != inputs.activeProfile.id {
            lastActiveProfileID = inputs.activeProfile.id
            if shouldInject {
                resetInteractionState(releaseSyntheticEvents: true)
            }
        }
        lastPacketWasInjecting = shouldInject

        packetCounter += 1
        updateReportRate(timestamp: timestamp)

        let packet = HIDReportParser.parse(report, spec: currentSpec)

        if inputs.packetCaptureEnabled {
            let entry = RawPacketLogEntry(
                id: packetCounter,
                timestamp: timestamp,
                reportID: reportID,
                bytes: report,
                summary: HIDReportParser.describe(packet)
            )
            outputsLock.withLock { state in
                state.packetLog.append(entry)
                if state.packetLog.count > maxPacketLogEntries {
                    state.packetLog.removeFirst(state.packetLog.count - maxPacketLogEntries)
                }
            }
        }

        switch packet {
        case .pen(let pen):
            inputPacketCounter += 1
            processPenReport(pen, timestamp: timestamp, profile: inputs.activeProfile, displays: inputs.displays, shouldInject: shouldInject)

        case .aux(let aux):
            inputPacketCounter += 1
            processAuxReport(aux, timestamp: timestamp, profile: inputs.activeProfile, shouldInject: shouldInject)

        case .hidKeyboard(let kb):
            inputPacketCounter += 1
            processHIDKeyboardReport(kb, timestamp: timestamp, profile: inputs.activeProfile, shouldInject: shouldInject)

        case .battery(let report):
            let status = BatteryStatus(
                percentage: report.percentage,
                isCharging: report.isCharging,
                source: .vendorHID,
                updatedAt: timestamp
            )
            outputsLock.withLock { state in
                state.telemetry.battery = status
                state.telemetry.totalPackets = packetCounter
                state.telemetry.inputPackets = inputPacketCounter
                state.telemetry.hidAccessDenied = false
                state.telemetry.reportRateHz = measuredRateHz
            }

        case .outOfRange:
            inputPacketCounter += 1
            processOutOfRange(profile: inputs.activeProfile, shouldInject: shouldInject)

        case .initEcho, .idle, .ignored:
            outputsLock.withLock { state in
                state.telemetry.totalPackets = packetCounter
                state.telemetry.inputPackets = inputPacketCounter
                state.telemetry.hidAccessDenied = false
                state.telemetry.reportRateHz = measuredRateHz
            }
        }
    }

    // MARK: - Packet Processing

    private func processPenReport(
        _ pen: PenReport,
        timestamp: TimeInterval,
        profile: TabletProfile,
        displays: [DisplayDescriptor],
        shouldInject: Bool
    ) {
        let spec = currentSpec
        let rawNormX = spec.maxX > 0 ? Double(pen.rawX) / Double(spec.maxX) : 0
        let rawNormY = spec.maxY > 0 ? Double(pen.rawY) / Double(spec.maxY) : 0
        let rotatedNorm = CoordinateMapper.rotateNormalized(x: rawNormX, y: rawNormY, rotation: profile.mapping.rotation)

        let rawNormPressure = spec.maxPressure > 0 ? min(Double(pen.rawPressure) / Double(spec.maxPressure), 1.0) : 0
        let curvedPressure: Double
        let tipContact: Bool
        if profile.pen.pressureEnabled {
            curvedPressure = profile.pen.pressureCurve.evaluate(rawPressure: pen.rawPressure, maxPressure: spec.maxPressure)
            tipContact = pen.tipSwitch && curvedPressure > 0.0
        } else {
            let thresholdPass = rawNormPressure > profile.pen.pressureCurve.tipThreshold
            tipContact = pen.tipSwitch && (pen.rawPressure == 0 || thresholdPass)
            curvedPressure = tipContact ? 1.0 : 0.0
        }

        // Tilt normalization, rotation, and optional axis inversion.
        var effTiltX = 0.0
        var effTiltY = 0.0
        if profile.pen.tiltEnabled {
            let maxTilt = max(spec.maxTiltDegrees, 1.0)
            let tx = min(max(Double(pen.tiltX) / maxTilt, -1.0), 1.0)
            let ty = min(max(Double(pen.tiltY) / maxTilt, -1.0), 1.0)
            let rotTilt = CoordinateMapper.rotateTilt(x: tx, y: ty, rotation: profile.mapping.rotation)
            effTiltX = profile.pen.invertTiltX ? -rotTilt.x : rotTilt.x
            effTiltY = profile.pen.invertTiltY ? -rotTilt.y : rotTilt.y
        }

        // Pen barrel button state evaluation (hover-click vs click-and-tap).
        let desiredB1Active: Bool
        let desiredB2Active: Bool
        switch profile.pen.buttonTriggerMode {
        case .hoverClick:
            desiredB1Active = pen.button1
            desiredB2Active = pen.button2
        case .tipContactClick:
            // Keep non-mouse utility actions responsive even when hovering; require tip contact for mouse clicks.
            desiredB1Active = requiresTipContact(profile.pen.button1Action) ? (pen.button1 && (pen.tipSwitch || penButton1ActionActive)) : pen.button1
            desiredB2Active = requiresTipContact(profile.pen.button2Action) ? (pen.button2 && (pen.tipSwitch || penButton2ActionActive)) : pen.button2
        }

        let effectiveEraser = pen.eraser || toggledEraser || !holdEraserSlots.isEmpty
        let effectiveTipDown = profile.pen.tipEnabled
            && tipContact
            && panScrollSlots.isEmpty
            && !(profile.pen.buttonTriggerMode == .tipContactClick && (
                (desiredB1Active && requiresTipContact(profile.pen.button1Action)) ||
                (desiredB2Active && requiresTipContact(profile.pen.button2Action))
            ))

        var buttonMask: Int64 = 0
        if effectiveTipDown { buttonMask |= 0x01 }
        if pen.button1 { buttonMask |= 0x02 }
        if pen.button2 { buttonMask |= 0x04 }

        let metadata: TabletPointMetadata? = profile.pen.emitTabletEvents
            ? TabletPointMetadata(
                rawX: Int64(pen.rawX),
                rawY: Int64(pen.rawY),
                pressure: effectiveTipDown ? curvedPressure : 0.0,
                tiltX: effTiltX,
                tiltY: effTiltY,
                buttonMask: buttonMask,
                isEraser: effectiveEraser
            )
            : nil

        let currentCursor = injector.readSystemCursorLocation()
        var mappedPoint = mapper.map(
            rawX: pen.rawX,
            rawY: pen.rawY,
            spec: spec,
            config: profile.mapping,
            displays: displays,
            currentCursor: currentCursor,
            precisionActive: !precisionSlots.isEmpty
        )

        if profile.mapping.smoothing > 0.001 && profile.mapping.mode == .absolute {
            let filtered = smoother.filter(
                x: Double(mappedPoint.x),
                y: Double(mappedPoint.y),
                timestamp: timestamp,
                strength: profile.mapping.smoothing
            )
            mappedPoint = CGPoint(x: filtered.x, y: filtered.y)
        } else {
            smoother.reset()
        }

        if shouldInject {
            injector.updateProximity(
                inRange: pen.inRange,
                isEraser: effectiveEraser,
                vendorID: spec.vendorID,
                productID: spec.productID,
                emitTabletEvents: profile.pen.emitTabletEvents
            )

            // Handle pan-scroll mode (hold bound button + drag pen to scroll).
            if !panScrollSlots.isEmpty {
                injector.releaseTipIfNeeded(tabletMetadata: metadata)
                if let prev = lastPanPoint {
                    let phys = CoordinateMapper.rotatedPhysicalSize(spec: spec, rotation: profile.mapping.rotation)
                    let dxMM = (rotatedNorm.x - prev.x) * phys.widthMM
                    let dyMM = (rotatedNorm.y - prev.y) * phys.heightMM
                    let sign = profile.pen.naturalPanScroll ? 1.0 : -1.0
                    let gain = 14.0 * profile.pen.panScrollSensitivity * sign
                    injector.postSmoothScroll(deltaX: dxMM * gain, deltaY: dyMM * gain)
                }
                lastPanPoint = rotatedNorm
            } else {
                lastPanPoint = nil
                injector.movePointer(
                    to: mappedPoint,
                    tipDown: effectiveTipDown,
                    timestamp: timestamp,
                    tabletMetadata: metadata
                )
            }

            // Fire pen barrel button transitions after updating cursor location so clicks land at the pen's coordinates.
            if desiredB1Active != penButton1ActionActive {
                penButton1ActionActive = desiredB1Active
                handleSlotTransition(
                    slot: .penButton(0),
                    pressed: desiredB1Active,
                    action: profile.pen.button1Action,
                    timestamp: timestamp,
                    tabletMetadata: metadata,
                    shouldInject: true
                )
            }
            if desiredB2Active != penButton2ActionActive {
                penButton2ActionActive = desiredB2Active
                handleSlotTransition(
                    slot: .penButton(1),
                    pressed: desiredB2Active,
                    action: profile.pen.button2Action,
                    timestamp: timestamp,
                    tabletMetadata: metadata,
                    shouldInject: true
                )
            }
        } else {
            penButton1ActionActive = false
            penButton2ActionActive = false
            lastPanPoint = nil
        }

        prevPenButton1Raw = pen.button1
        prevPenButton2Raw = pen.button2

        let updatedEffectiveEraser = pen.eraser || toggledEraser || !holdEraserSlots.isEmpty
        let finalPoint = mappedPoint
        let finalTiltX = effTiltX
        let finalTiltY = effTiltY
        let precisionActive = !precisionSlots.isEmpty
        let panActive = !panScrollSlots.isEmpty
        let rate = measuredRateHz
        let total = packetCounter
        let inputTotal = inputPacketCounter
        outputsLock.withLock { state in
            state.telemetry.inRange = pen.inRange
            state.telemetry.tipDown = effectiveTipDown
            state.telemetry.rawX = pen.rawX
            state.telemetry.rawY = pen.rawY
            state.telemetry.normalizedX = rotatedNorm.x
            state.telemetry.normalizedY = rotatedNorm.y
            state.telemetry.screenX = Double(finalPoint.x)
            state.telemetry.screenY = Double(finalPoint.y)
            state.telemetry.rawPressure = pen.rawPressure
            state.telemetry.normalizedPressure = rawNormPressure
            state.telemetry.curvedPressure = curvedPressure
            state.telemetry.rawTiltX = pen.tiltX
            state.telemetry.rawTiltY = pen.tiltY
            state.telemetry.effectiveTiltX = finalTiltX
            state.telemetry.effectiveTiltY = finalTiltY
            state.telemetry.penButton1Pressed = pen.button1
            state.telemetry.penButton2Pressed = pen.button2
            state.telemetry.hardwareEraser = pen.eraser
            state.telemetry.effectiveEraser = updatedEffectiveEraser
            state.telemetry.precisionModeActive = precisionActive
            state.telemetry.panScrollActive = panActive
            state.telemetry.reportRateHz = rate
            state.telemetry.totalPackets = total
            state.telemetry.inputPackets = inputTotal
            state.telemetry.hidAccessDenied = false
        }
    }

    private func processAuxReport(
        _ aux: AuxReport,
        timestamp: TimeInterval,
        profile: TabletProfile,
        shouldInject: Bool
    ) {
        let newMask = aux.buttonMask & 0xFF
        let changed = newMask ^ prevExpressMask

        if shouldInject && profile.expressKeysEnabled && changed != 0 {
            let keys = TabletProfile.normalizedExpressKeys(profile.expressKeys)
            for idx in 0..<8 {
                let bit = UInt32(1) << idx
                guard (changed & bit) != 0 else { continue }
                let pressed = (newMask & bit) != 0
                handleSlotTransition(
                    slot: .expressKey(idx),
                    pressed: pressed,
                    action: keys[idx],
                    timestamp: timestamp,
                    tabletMetadata: nil,
                    shouldInject: true
                )
            }
        }

        prevExpressMask = newMask
        if newMask == 0 && prevHIDKeyboard != nil {
            prevHIDKeyboard = nil
            if shouldInject {
                injector.endAction(for: .hidKeyboard)
            }
        }

        outputsLock.withLock { state in
            state.telemetry.expressKeyMask = newMask
            state.telemetry.precisionModeActive = !precisionSlots.isEmpty
            state.telemetry.panScrollActive = !panScrollSlots.isEmpty
            state.telemetry.effectiveEraser = state.telemetry.hardwareEraser || toggledEraser || !holdEraserSlots.isEmpty
            state.telemetry.reportRateHz = measuredRateHz
            state.telemetry.totalPackets = packetCounter
            state.telemetry.inputPackets = inputPacketCounter
            state.telemetry.hidAccessDenied = false
        }
    }

    private func processHIDKeyboardReport(
        _ kb: HIDKeyboardReport,
        timestamp: TimeInterval,
        profile: TabletProfile,
        shouldInject: Bool
    ) {
        if kb != prevHIDKeyboard {
            prevHIDKeyboard = kb
            if shouldInject && profile.expressKeysEnabled {
                if kb.isEmpty {
                    injector.endAction(for: .hidKeyboard)
                } else if let shortcut = kb.toKeyShortcut() {
                    injector.beginAction(.keyShortcut(shortcut), for: .hidKeyboard, timestamp: timestamp)
                } else {
                    injector.endAction(for: .hidKeyboard)
                }
            }
        }

        outputsLock.withLock { state in
            state.telemetry.reportRateHz = measuredRateHz
            state.telemetry.totalPackets = packetCounter
            state.telemetry.inputPackets = inputPacketCounter
            state.telemetry.hidAccessDenied = false
        }
    }

    private func processOutOfRange(profile: TabletProfile, shouldInject: Bool) {
        mapper.resetTracking()
        smoother.reset()
        lastPanPoint = nil

        if shouldInject {
            if penButton1ActionActive {
                penButton1ActionActive = false
                handleSlotTransition(slot: .penButton(0), pressed: false, action: profile.pen.button1Action, timestamp: 0, tabletMetadata: nil, shouldInject: true)
            }
            if penButton2ActionActive {
                penButton2ActionActive = false
                handleSlotTransition(slot: .penButton(1), pressed: false, action: profile.pen.button2Action, timestamp: 0, tabletMetadata: nil, shouldInject: true)
            }
            injector.releaseTipIfNeeded()
            injector.resetMovementDelta()
            injector.updateProximity(
                inRange: false,
                isEraser: false,
                vendorID: currentSpec.vendorID,
                productID: currentSpec.productID,
                emitTabletEvents: profile.pen.emitTabletEvents
            )
        }

        prevPenButton1Raw = false
        prevPenButton2Raw = false

        outputsLock.withLock { state in
            state.telemetry.inRange = false
            state.telemetry.tipDown = false
            state.telemetry.rawPressure = 0
            state.telemetry.normalizedPressure = 0
            state.telemetry.curvedPressure = 0
            state.telemetry.penButton1Pressed = false
            state.telemetry.penButton2Pressed = false
            state.telemetry.hardwareEraser = false
            state.telemetry.effectiveEraser = toggledEraser || !holdEraserSlots.isEmpty
            state.telemetry.panScrollActive = !panScrollSlots.isEmpty
            state.telemetry.precisionModeActive = !precisionSlots.isEmpty
            state.telemetry.totalPackets = packetCounter
            state.telemetry.inputPackets = inputPacketCounter
            state.telemetry.hidAccessDenied = false
        }
    }

    private func handleSlotTransition(
        slot: BindingSlot,
        pressed: Bool,
        action: ButtonAction,
        timestamp: TimeInterval,
        tabletMetadata: TabletPointMetadata?,
        shouldInject: Bool
    ) {
        switch action {
        case .toggleEraser:
            if pressed {
                toggledEraser.toggle()
            }
        case .holdEraser:
            if pressed {
                holdEraserSlots.insert(slot)
            } else {
                holdEraserSlots.remove(slot)
            }
        case .precisionMode:
            if pressed {
                precisionSlots.insert(slot)
            } else {
                precisionSlots.remove(slot)
                if precisionSlots.isEmpty {
                    mapper.endPrecisionMode()
                }
            }
        case .panScroll:
            if pressed {
                panScrollSlots.insert(slot)
            } else {
                panScrollSlots.remove(slot)
                if panScrollSlots.isEmpty {
                    lastPanPoint = nil
                }
            }
        case .cycleDisplay:
            if pressed {
                let handler = onCommandLock.withLock { $0 }
                handler?(.cycleDisplay)
            }
        case .toggleMappingMode:
            if pressed {
                let handler = onCommandLock.withLock { $0 }
                handler?(.toggleMappingMode)
            }
        default:
            guard shouldInject else { return }
            if pressed {
                injector.beginAction(action, for: slot, timestamp: timestamp, tabletMetadata: tabletMetadata)
            } else {
                injector.endAction(for: slot, tabletMetadata: tabletMetadata)
            }
        }
    }

    private func requiresTipContact(_ action: ButtonAction) -> Bool {
        if case .mouseButton = action {
            return true
        }
        return false
    }

    private func resetInteractionState(releaseSyntheticEvents: Bool) {
        mapper.resetTracking()
        smoother.reset()
        prevExpressMask = 0
        prevHIDKeyboard = nil
        prevPenButton1Raw = false
        prevPenButton2Raw = false
        penButton1ActionActive = false
        penButton2ActionActive = false
        holdEraserSlots.removeAll()
        precisionSlots.removeAll()
        panScrollSlots.removeAll()
        lastPanPoint = nil
        rateWindowStart = 0
        rateWindowCount = 0
        measuredRateHz = 0
        if releaseSyntheticEvents {
            injector.releaseAll()
        }
    }

    private func updateReportRate(timestamp: TimeInterval) {
        if rateWindowStart == 0 {
            rateWindowStart = timestamp
            rateWindowCount = 1
            return
        }
        rateWindowCount += 1
        let elapsed = timestamp - rateWindowStart
        if elapsed >= 0.4 {
            measuredRateHz = Double(rateWindowCount) / elapsed
            rateWindowStart = timestamp
            rateWindowCount = 0
        }
    }
}
