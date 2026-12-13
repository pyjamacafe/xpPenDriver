import Foundation
import CoreGraphics

/// Identifies the source physical control currently holding a synthetic action.
public enum BindingSlot: Hashable, Sendable {
    case penButton(Int)
    case expressKey(Int)
    case hidKeyboard
}

/// Optional tablet metadata attached to synthesized pointer `CGEvent`s.
public struct TabletPointMetadata: Sendable {
    public let rawX: Int64
    public let rawY: Int64
    public let pressure: Double
    public let tiltX: Double
    public let tiltY: Double
    public let buttonMask: Int64
    public let isEraser: Bool

    public init(
        rawX: Int64,
        rawY: Int64,
        pressure: Double,
        tiltX: Double,
        tiltY: Double,
        buttonMask: Int64,
        isEraser: Bool
    ) {
        self.rawX = rawX
        self.rawY = rawY
        self.pressure = min(max(pressure, 0.0), 1.0)
        self.tiltX = min(max(tiltX, -1.0), 1.0)
        self.tiltY = min(max(tiltY, -1.0), 1.0)
        self.buttonMask = buttonMask
        self.isEraser = isEraser
    }
}

/// Single `flagsChanged` emission produced by `SyntheticModifierTracker`.
public struct ModifierFlagsTransition: Sendable, Equatable {
    public let modifier: ModifierKey
    public let keyDown: Bool
    public let flags: CGEventFlags

    public init(modifier: ModifierKey, keyDown: Bool, flags: CGEventFlags) {
        self.modifier = modifier
        self.keyDown = keyDown
        self.flags = flags
    }
}

/// Pure, deterministic state machine for tracking synthetically injected modifier keys
/// without feeding stale `.combinedSessionState` flags back into modifier release events.
public struct SyntheticModifierTracker: Sendable {
    public static let trackedModifierMask: CGEventFlags = [
        .maskCommand, .maskShift, .maskAlternate, .maskControl, .maskSecondaryFn, .maskAlphaShift
    ]

    /// Grace period to ignore a just-released synthetic modifier bit while WindowServer
    /// asynchronously flushes the `flagsChanged` clear into `.combinedSessionState`.
    public let pendingClearWindow: TimeInterval

    /// Reference count of active synthetic holds per modifier key.
    private(set) public var heldModifiers: [ModifierKey: Int] = [:]

    /// Modifiers that `EventInjector` itself synthetically pressed (and therefore owns releasing).
    private(set) public var syntheticallyPressed: Set<ModifierKey> = []

    /// Recently released synthetic modifiers keyed by expiration timestamp.
    /// Entries drop as soon as `rawSystemFlags` clears that bit or `now >= deadline`.
    private var pendingClearedDeadlines: [ModifierKey: TimeInterval] = [:]

    public init(pendingClearWindow: TimeInterval = 0.08) {
        self.pendingClearWindow = max(0, pendingClearWindow)
    }

    public var hasHeldModifiers: Bool {
        !heldModifiers.isEmpty || !syntheticallyPressed.isEmpty
    }

    /// Effective flags for key, mouse, and scroll events: physical modifiers plus currently held synthetic modifiers.
    public mutating func activeEventFlags(rawSystemFlags: CGEventFlags, now: TimeInterval) -> CGEventFlags {
        let external = externalSystemFlags(rawSystemFlags: rawSystemFlags, now: now)
        return external.union(heldModifierFlags())
    }

    /// Reference-counted synthetic modifier press.
    /// Returns a `flagsChanged` transition when this press should assert the modifier synthetically.
    public mutating func press(
        _ modifier: ModifierKey,
        rawSystemFlags: CGEventFlags,
        now: TimeInterval
    ) -> ModifierFlagsTransition? {
        let external = externalSystemFlags(rawSystemFlags: rawSystemFlags, now: now)
        let prev = heldModifiers[modifier, default: 0]
        heldModifiers[modifier] = prev + 1
        guard prev == 0 else { return nil }

        // If the modifier is already held physically on an external keyboard, don't claim synthetic ownership.
        guard !external.contains(modifier.cgFlag) else { return nil }

        pendingClearedDeadlines.removeValue(forKey: modifier)
        syntheticallyPressed.insert(modifier)
        let flags = external.union(syntheticallyPressedFlags())
        return ModifierFlagsTransition(modifier: modifier, keyDown: true, flags: flags)
    }

    /// Reference-counted synthetic modifier release.
    /// Returns a `flagsChanged` transition clearing the modifier bit when we synthetically pressed it.
    public mutating func release(
        _ modifier: ModifierKey,
        rawSystemFlags: CGEventFlags,
        now: TimeInterval
    ) -> ModifierFlagsTransition? {
        guard let current = heldModifiers[modifier], current > 0 else { return nil }
        let next = current - 1
        if next > 0 {
            heldModifiers[modifier] = next
            return nil
        }

        heldModifiers.removeValue(forKey: modifier)
        guard syntheticallyPressed.remove(modifier) != nil else {
            return nil
        }

        if pendingClearWindow > 0 {
            pendingClearedDeadlines[modifier] = now + pendingClearWindow
        }
        let external = externalSystemFlags(rawSystemFlags: rawSystemFlags, now: now, extraExcluded: modifier.cgFlag)
        let flags = external.union(syntheticallyPressedFlags())
        return ModifierFlagsTransition(modifier: modifier, keyDown: false, flags: flags)
    }

    /// Releases every remaining held or synthetically pressed modifier in reverse canonical order.
    public mutating func releaseAll(
        rawSystemFlags: CGEventFlags,
        now: TimeInterval
    ) -> [ModifierFlagsTransition] {
        heldModifiers.removeAll()
        let toRelease = ModifierKey.displayOrder.reversed().filter { syntheticallyPressed.contains($0) }
        guard !toRelease.isEmpty else { return [] }

        var transitions: [ModifierFlagsTransition] = []
        transitions.reserveCapacity(toRelease.count)
        var releasedThisSweep = CGEventFlags()

        for modifier in toRelease {
            syntheticallyPressed.remove(modifier)
            releasedThisSweep.insert(modifier.cgFlag)
            if pendingClearWindow > 0 {
                pendingClearedDeadlines[modifier] = now + pendingClearWindow
            }
            let external = externalSystemFlags(rawSystemFlags: rawSystemFlags, now: now, extraExcluded: releasedThisSweep)
            let flags = external.union(syntheticallyPressedFlags())
            transitions.append(ModifierFlagsTransition(modifier: modifier, keyDown: false, flags: flags))
        }
        return transitions
    }

    private mutating func externalSystemFlags(
        rawSystemFlags: CGEventFlags,
        now: TimeInterval,
        extraExcluded: CGEventFlags = []
    ) -> CGEventFlags {
        let cleanSystem = rawSystemFlags.intersection(Self.trackedModifierMask)

        if !pendingClearedDeadlines.isEmpty {
            for (mod, deadline) in pendingClearedDeadlines {
                if !cleanSystem.contains(mod.cgFlag) || now >= deadline {
                    pendingClearedDeadlines.removeValue(forKey: mod)
                }
            }
        }

        var excluded = extraExcluded
        for mod in syntheticallyPressed {
            excluded.insert(mod.cgFlag)
        }
        for mod in pendingClearedDeadlines.keys {
            excluded.insert(mod.cgFlag)
        }
        return cleanSystem.subtracting(excluded)
    }

    private func heldModifierFlags() -> CGEventFlags {
        var flags = CGEventFlags()
        for (mod, count) in heldModifiers where count > 0 {
            flags.insert(mod.cgFlag)
        }
        return flags
    }

    private func syntheticallyPressedFlags() -> CGEventFlags {
        var flags = CGEventFlags()
        for mod in syntheticallyPressed {
            flags.insert(mod.cgFlag)
        }
        return flags
    }
}

/// Synthesizes macOS `CGEvent`s for absolute/relative tablet pointers (with pressure, tilt,
/// eraser, and proximity metadata), mouse buttons, scrolling, and keyboard shortcuts.
///
/// Instances are driven serially from the HID processing thread.
public final class EventInjector {
    private let eventSource: CGEventSource?
    private let tapLocation: CGEventTapLocation = .cghidEventTap
    private let deviceID: Int64 = 1

    /// Capability mask: DeviceID | AbsX | AbsY | Buttons | TiltX | TiltY | Pressure.
    private let capabilityMask: Int64 = 0x0001 | 0x0002 | 0x0004 | 0x0040 | 0x0080 | 0x0100 | 0x0400

    private var currentLocation: CGPoint
    private var lastReportedLocation: CGPoint?

    // Reference-counted mouse buttons so tip + express/pen bindings never conflict.
    private var leftButtonRefs = 0
    private var rightButtonRefs = 0
    private var middleButtonRefs = 0
    private var button4Refs = 0
    private var button5Refs = 0

    // Tracks whether the pen tip itself currently holds a left-click reference.
    private var tipHoldingLeft = false

    // Reference-counted synthetic keyboard modifiers and key codes.
    private var modifierTracker = SyntheticModifierTracker()
    private var heldKeyCodes: [UInt16: Int] = [:]

    // Double-click tracking for stylus tip taps.
    private var lastLeftDownTime: TimeInterval = 0
    private var lastLeftDownLocation: CGPoint = .zero
    private var leftClickCount: Int64 = 0
    public var doubleClickInterval: TimeInterval = 0.5
    public var doubleClickMaxDistance: CGFloat = 8.0

    // Proximity state.
    private var isInProximity = false
    private var proximityIsEraser = false
    private var proximityVendorID: Int = DeviceSpec.xpPenVendorID
    private var proximityProductID: Int = DeviceSpec.decoMini7V2.productID

    // Active bound actions keyed by physical slot so release is always exact.
    private var activeSlotActions: [BindingSlot: ButtonAction] = [:]

    // Accumulated sub-pixel deltas for smooth pan-scrolling.
    private var scrollRemainderX: Double = 0
    private var scrollRemainderY: Double = 0

    public init() {
        self.eventSource = CGEventSource(stateID: .hidSystemState)
        if let probe = CGEvent(source: nil) {
            self.currentLocation = probe.location
        } else {
            self.currentLocation = .zero
        }
    }

    public func readSystemCursorLocation() -> CGPoint {
        if let probe = CGEvent(source: nil) {
            let loc = probe.location
            currentLocation = loc
            return loc
        }
        return currentLocation
    }

    public func resetMovementDelta() {
        lastReportedLocation = nil
        scrollRemainderX = 0
        scrollRemainderY = 0
    }

    // MARK: - Proximity

    public func updateProximity(
        inRange: Bool,
        isEraser: Bool,
        vendorID: Int,
        productID: Int,
        emitTabletEvents: Bool
    ) {
        guard emitTabletEvents else {
            if isInProximity {
                postProximity(entering: false, isEraser: proximityIsEraser, vendorID: proximityVendorID, productID: proximityProductID)
                isInProximity = false
            }
            return
        }

        if inRange {
            if !isInProximity {
                proximityVendorID = vendorID
                proximityProductID = productID
                proximityIsEraser = isEraser
                isInProximity = true
                postProximity(entering: true, isEraser: isEraser, vendorID: vendorID, productID: productID)
            } else if proximityIsEraser != isEraser {
                // Transition cleanly between pen tip and eraser transducer.
                postProximity(entering: false, isEraser: proximityIsEraser, vendorID: proximityVendorID, productID: proximityProductID)
                proximityIsEraser = isEraser
                proximityVendorID = vendorID
                proximityProductID = productID
                postProximity(entering: true, isEraser: isEraser, vendorID: vendorID, productID: productID)
            }
        } else if isInProximity {
            postProximity(entering: false, isEraser: proximityIsEraser, vendorID: proximityVendorID, productID: proximityProductID)
            isInProximity = false
        }
    }

    private func postProximity(entering: Bool, isEraser: Bool, vendorID: Int, productID: Int) {
        guard let event = CGEvent(source: eventSource) else { return }
        event.type = .tabletProximity
        event.location = currentLocation
        event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletProximity.rawValue))
        event.setIntegerValueField(.tabletProximityEventVendorID, value: Int64(vendorID))
        event.setIntegerValueField(.tabletProximityEventTabletID, value: Int64(productID))
        event.setIntegerValueField(.tabletProximityEventPointerID, value: isEraser ? 2 : 1)
        event.setIntegerValueField(.tabletProximityEventDeviceID, value: deviceID)
        event.setIntegerValueField(.tabletProximityEventSystemTabletID, value: 1)
        event.setIntegerValueField(.tabletProximityEventVendorPointerType, value: isEraser ? 0x080A : 0x0802)
        event.setIntegerValueField(.tabletProximityEventVendorPointerSerialNumber, value: 1)
        event.setIntegerValueField(.tabletProximityEventVendorUniqueID, value: 1)
        event.setIntegerValueField(.tabletProximityEventCapabilityMask, value: capabilityMask)
        event.setIntegerValueField(.tabletProximityEventPointerType, value: isEraser ? 3 : 1)
        event.setIntegerValueField(.tabletProximityEventEnterProximity, value: entering ? 1 : 0)
        event.post(tap: tapLocation)
    }

    // MARK: - Pointer & Tip

    public func movePointer(
        to location: CGPoint,
        tipDown: Bool,
        timestamp: TimeInterval,
        tabletMetadata: TabletPointMetadata?,
        suppressMove: Bool = false
    ) {
        let deltaX: Double
        let deltaY: Double
        if let prev = lastReportedLocation {
            deltaX = Double(location.x - prev.x)
            deltaY = Double(location.y - prev.y)
        } else {
            deltaX = 0
            deltaY = 0
        }

        currentLocation = location
        lastReportedLocation = location

        // Handle tip state transitions (primary pen contact).
        if tipDown != tipHoldingLeft {
            tipHoldingLeft = tipDown
            if tipDown {
                let becamePressed = incrementButtonRef(.left)
                if becamePressed {
                    let clickState = nextLeftClickState(at: location, timestamp: timestamp)
                    postMouseEvent(
                        type: .leftMouseDown,
                        button: .left,
                        buttonNumber: 0,
                        location: location,
                        deltaX: deltaX,
                        deltaY: deltaY,
                        clickState: clickState,
                        tabletMetadata: tabletMetadata
                    )
                    return
                }
            } else {
                let becameReleased = decrementButtonRef(.left)
                if becameReleased {
                    postMouseEvent(
                        type: .leftMouseUp,
                        button: .left,
                        buttonNumber: 0,
                        location: location,
                        deltaX: deltaX,
                        deltaY: deltaY,
                        clickState: max(leftClickCount, 1),
                        tabletMetadata: tabletMetadata
                    )
                    return
                }
            }
        }

        guard !suppressMove else { return }

        // Post move or drag matching whichever mouse button is currently active.
        if leftButtonRefs > 0 {
            postMouseEvent(
                type: .leftMouseDragged,
                button: .left,
                buttonNumber: 0,
                location: location,
                deltaX: deltaX,
                deltaY: deltaY,
                clickState: max(leftClickCount, 1),
                tabletMetadata: tabletMetadata
            )
        } else if rightButtonRefs > 0 {
            postMouseEvent(
                type: .rightMouseDragged,
                button: .right,
                buttonNumber: 1,
                location: location,
                deltaX: deltaX,
                deltaY: deltaY,
                clickState: 1,
                tabletMetadata: tabletMetadata
            )
        } else if middleButtonRefs > 0 {
            postMouseEvent(
                type: .otherMouseDragged,
                button: .center,
                buttonNumber: 2,
                location: location,
                deltaX: deltaX,
                deltaY: deltaY,
                clickState: 1,
                tabletMetadata: tabletMetadata
            )
        } else if button4Refs > 0 {
            postMouseEvent(
                type: .otherMouseDragged,
                button: CGMouseButton(rawValue: 3) ?? .center,
                buttonNumber: 3,
                location: location,
                deltaX: deltaX,
                deltaY: deltaY,
                clickState: 1,
                tabletMetadata: tabletMetadata
            )
        } else if button5Refs > 0 {
            postMouseEvent(
                type: .otherMouseDragged,
                button: CGMouseButton(rawValue: 4) ?? .center,
                buttonNumber: 4,
                location: location,
                deltaX: deltaX,
                deltaY: deltaY,
                clickState: 1,
                tabletMetadata: tabletMetadata
            )
        } else {
            postMouseEvent(
                type: .mouseMoved,
                button: .left,
                buttonNumber: 0,
                location: location,
                deltaX: deltaX,
                deltaY: deltaY,
                clickState: 0,
                tabletMetadata: tabletMetadata
            )
        }
    }

    public func releaseTipIfNeeded(tabletMetadata: TabletPointMetadata? = nil) {
        guard tipHoldingLeft else { return }
        tipHoldingLeft = false
        if decrementButtonRef(.left) {
            postMouseEvent(
                type: .leftMouseUp,
                button: .left,
                buttonNumber: 0,
                location: currentLocation,
                deltaX: 0,
                deltaY: 0,
                clickState: max(leftClickCount, 1),
                tabletMetadata: tabletMetadata
            )
        }
    }

    // MARK: - Smooth Pan-Scroll

    public func postSmoothScroll(deltaX: Double, deltaY: Double) {
        scrollRemainderX += deltaX
        scrollRemainderY += deltaY
        let ix = Int32(scrollRemainderX.rounded(.towardZero))
        let iy = Int32(scrollRemainderY.rounded(.towardZero))
        guard ix != 0 || iy != 0 else { return }
        scrollRemainderX -= Double(ix)
        scrollRemainderY -= Double(iy)

        guard let event = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: iy,
            wheel2: ix,
            wheel3: 0
        ) else { return }
        event.flags = activeEventFlags()
        event.post(tap: tapLocation)
    }

    // MARK: - Bound Actions (Express Keys & Pen Barrel Buttons)

    public func beginAction(_ action: ButtonAction, for slot: BindingSlot, timestamp: TimeInterval, tabletMetadata: TabletPointMetadata? = nil) {
        // If this slot already held a different action, release it first.
        if activeSlotActions[slot] != nil {
            endAction(for: slot, tabletMetadata: tabletMetadata)
        }
        activeSlotActions[slot] = action

        switch action {
        case .disabled, .panScroll, .toggleEraser, .holdEraser, .cycleDisplay, .toggleMappingMode, .precisionMode:
            break

        case .keyShortcut(let shortcut):
            pressShortcut(shortcut)

        case .mouseButton(let button):
            switch button {
            case .left:
                if incrementButtonRef(.left) {
                    let count = nextLeftClickState(at: currentLocation, timestamp: timestamp)
                    postMouseEvent(type: .leftMouseDown, button: .left, buttonNumber: 0, location: currentLocation, deltaX: 0, deltaY: 0, clickState: count, tabletMetadata: tabletMetadata)
                }
            case .right:
                if incrementButtonRef(.right) {
                    postMouseEvent(type: .rightMouseDown, button: .right, buttonNumber: 1, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .middle:
                if incrementButtonRef(.middle) {
                    postMouseEvent(type: .otherMouseDown, button: .center, buttonNumber: 2, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .button4Back:
                if incrementButtonRef(.button4Back) {
                    postMouseEvent(type: .otherMouseDown, button: CGMouseButton(rawValue: 3) ?? .center, buttonNumber: 3, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .button5Forward:
                if incrementButtonRef(.button5Forward) {
                    postMouseEvent(type: .otherMouseDown, button: CGMouseButton(rawValue: 4) ?? .center, buttonNumber: 4, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .doubleLeft:
                for clickIndex in Int64(1)...Int64(2) {
                    postMouseEvent(type: .leftMouseDown, button: .left, buttonNumber: 0, location: currentLocation, deltaX: 0, deltaY: 0, clickState: clickIndex, tabletMetadata: tabletMetadata)
                    postMouseEvent(type: .leftMouseUp, button: .left, buttonNumber: 0, location: currentLocation, deltaX: 0, deltaY: 0, clickState: clickIndex, tabletMetadata: tabletMetadata)
                }
            }

        case .scroll(let direction, let lines):
            let amount = Int32(max(1, min(lines, 24)))
            let (dx, dy): (Int32, Int32) = switch direction {
            case .up: (0, amount)
            case .down: (0, -amount)
            case .left: (amount, 0)
            case .right: (-amount, 0)
            }
            if let event = CGEvent(
                scrollWheelEvent2Source: eventSource,
                units: .line,
                wheelCount: 2,
                wheel1: dy,
                wheel2: dx,
                wheel3: 0
            ) {
                event.flags = activeEventFlags()
                event.post(tap: tapLocation)
            }
        }
    }

    public func endAction(for slot: BindingSlot, tabletMetadata: TabletPointMetadata? = nil) {
        guard let action = activeSlotActions.removeValue(forKey: slot) else { return }

        switch action {
        case .keyShortcut(let shortcut):
            releaseShortcut(shortcut)

        case .mouseButton(let button):
            switch button {
            case .left:
                if decrementButtonRef(.left) {
                    postMouseEvent(type: .leftMouseUp, button: .left, buttonNumber: 0, location: currentLocation, deltaX: 0, deltaY: 0, clickState: max(leftClickCount, 1), tabletMetadata: tabletMetadata)
                }
            case .right:
                if decrementButtonRef(.right) {
                    postMouseEvent(type: .rightMouseUp, button: .right, buttonNumber: 1, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .middle:
                if decrementButtonRef(.middle) {
                    postMouseEvent(type: .otherMouseUp, button: .center, buttonNumber: 2, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .button4Back:
                if decrementButtonRef(.button4Back) {
                    postMouseEvent(type: .otherMouseUp, button: CGMouseButton(rawValue: 3) ?? .center, buttonNumber: 3, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .button5Forward:
                if decrementButtonRef(.button5Forward) {
                    postMouseEvent(type: .otherMouseUp, button: CGMouseButton(rawValue: 4) ?? .center, buttonNumber: 4, location: currentLocation, deltaX: 0, deltaY: 0, clickState: 1, tabletMetadata: tabletMetadata)
                }
            case .doubleLeft:
                break
            }

        default:
            break
        }
    }

    /// Releases every currently held synthetic key, modifier, mouse button, and proximity state.
    /// Called on unplug, pause, dry-run toggle, profile switch, or app quit to prevent stuck inputs.
    public func releaseAll() {
        let slots = Array(activeSlotActions.keys)
        for slot in slots {
            endAction(for: slot)
        }
        releaseTipIfNeeded()

        // Safety sweep in case any counter remained positive.
        let now = ProcessInfo.processInfo.systemUptime
        for (keyCode, count) in heldKeyCodes where count > 0 {
            postKeyEvent(virtualKey: keyCode, keyDown: false, flags: activeEventFlags(now: now))
        }
        heldKeyCodes.removeAll()

        if modifierTracker.hasHeldModifiers {
            let transitions = modifierTracker.releaseAll(rawSystemFlags: systemModifierFlags(), now: now)
            for transition in transitions {
                postFlagsChanged(modifier: transition.modifier, keyDown: transition.keyDown, flags: transition.flags)
            }
        }

        if isInProximity {
            postProximity(entering: false, isEraser: proximityIsEraser, vendorID: proximityVendorID, productID: proximityProductID)
            isInProximity = false
        }

        resetMovementDelta()
    }

    // MARK: - Keyboard Helpers

    private func pressShortcut(_ shortcut: KeyShortcut) {
        guard !shortcut.isEmpty else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let orderedModifiers = ModifierKey.displayOrder.filter { shortcut.modifiers.contains($0) }
        for mod in orderedModifiers {
            if let transition = modifierTracker.press(mod, rawSystemFlags: systemModifierFlags(), now: now) {
                postFlagsChanged(modifier: transition.modifier, keyDown: transition.keyDown, flags: transition.flags)
            }
        }

        if let keyCode = shortcut.keyCode {
            let prev = heldKeyCodes[keyCode, default: 0]
            heldKeyCodes[keyCode] = prev + 1
            if prev == 0 {
                postKeyEvent(virtualKey: keyCode, keyDown: true, flags: activeEventFlags(now: now))
            }
        }
    }

    private func releaseShortcut(_ shortcut: KeyShortcut) {
        guard !shortcut.isEmpty else { return }

        let now = ProcessInfo.processInfo.systemUptime
        if let keyCode = shortcut.keyCode {
            let next = max(heldKeyCodes[keyCode, default: 0] - 1, 0)
            if next == 0 {
                heldKeyCodes.removeValue(forKey: keyCode)
                postKeyEvent(virtualKey: keyCode, keyDown: false, flags: activeEventFlags(now: now))
            } else {
                heldKeyCodes[keyCode] = next
            }
        }

        let orderedModifiers = ModifierKey.displayOrder.filter { shortcut.modifiers.contains($0) }
        for mod in orderedModifiers.reversed() {
            if let transition = modifierTracker.release(mod, rawSystemFlags: systemModifierFlags(), now: now) {
                postFlagsChanged(modifier: transition.modifier, keyDown: transition.keyDown, flags: transition.flags)
            }
        }
    }

    private func postKeyEvent(virtualKey: UInt16, keyDown: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: virtualKey, keyDown: keyDown) else { return }
        event.flags = flags
        event.post(tap: tapLocation)
    }

    private func postFlagsChanged(modifier: ModifierKey, keyDown: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: modifier.virtualKeyCode, keyDown: keyDown) else { return }
        event.type = .flagsChanged
        event.flags = flags
        event.post(tap: tapLocation)
    }

    private func systemModifierFlags() -> CGEventFlags {
        CGEventSource.flagsState(.combinedSessionState).intersection(SyntheticModifierTracker.trackedModifierMask)
    }

    private func activeEventFlags(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> CGEventFlags {
        modifierTracker.activeEventFlags(rawSystemFlags: systemModifierFlags(), now: now)
    }

    // MARK: - Mouse Helpers

    private func postMouseEvent(
        type: CGEventType,
        button: CGMouseButton,
        buttonNumber: Int64,
        location: CGPoint,
        deltaX: Double,
        deltaY: Double,
        clickState: Int64,
        tabletMetadata: TabletPointMetadata?
    ) {
        guard let event = CGEvent(
            mouseEventSource: eventSource,
            mouseType: type,
            mouseCursorPosition: location,
            mouseButton: button
        ) else { return }

        event.flags = activeEventFlags()
        event.setIntegerValueField(.mouseEventButtonNumber, value: buttonNumber)
        event.setDoubleValueField(.mouseEventDeltaX, value: deltaX)
        event.setDoubleValueField(.mouseEventDeltaY, value: deltaY)

        if clickState > 0 {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }

        if let meta = tabletMetadata {
            event.setIntegerValueField(.mouseEventSubtype, value: Int64(CGEventMouseSubtype.tabletPoint.rawValue))
            event.setIntegerValueField(.tabletEventPointX, value: meta.rawX)
            event.setIntegerValueField(.tabletEventPointY, value: meta.rawY)
            event.setIntegerValueField(.tabletEventPointZ, value: 0)
            event.setIntegerValueField(.tabletEventPointButtons, value: meta.buttonMask)
            event.setDoubleValueField(.tabletEventPointPressure, value: meta.pressure)
            event.setDoubleValueField(.tabletEventTiltX, value: meta.tiltX)
            event.setDoubleValueField(.tabletEventTiltY, value: meta.tiltY)
            event.setIntegerValueField(.tabletEventDeviceID, value: deviceID)
        }

        event.post(tap: tapLocation)
    }

    private func nextLeftClickState(at location: CGPoint, timestamp: TimeInterval) -> Int64 {
        let dt = timestamp - lastLeftDownTime
        let dist = hypot(location.x - lastLeftDownLocation.x, location.y - lastLeftDownLocation.y)
        if dt > 0 && dt <= doubleClickInterval && dist <= doubleClickMaxDistance {
            leftClickCount = min(leftClickCount + 1, 3)
        } else {
            leftClickCount = 1
        }
        lastLeftDownTime = timestamp
        lastLeftDownLocation = location
        return leftClickCount
    }

    private func incrementButtonRef(_ button: MouseButtonAction) -> Bool {
        switch button {
        case .left:
            leftButtonRefs += 1
            return leftButtonRefs == 1
        case .right:
            rightButtonRefs += 1
            return rightButtonRefs == 1
        case .middle:
            middleButtonRefs += 1
            return middleButtonRefs == 1
        case .button4Back:
            button4Refs += 1
            return button4Refs == 1
        case .button5Forward:
            button5Refs += 1
            return button5Refs == 1
        case .doubleLeft:
            return false
        }
    }

    private func decrementButtonRef(_ button: MouseButtonAction) -> Bool {
        switch button {
        case .left:
            guard leftButtonRefs > 0 else { return false }
            leftButtonRefs -= 1
            return leftButtonRefs == 0
        case .right:
            guard rightButtonRefs > 0 else { return false }
            rightButtonRefs -= 1
            return rightButtonRefs == 0
        case .middle:
            guard middleButtonRefs > 0 else { return false }
            middleButtonRefs -= 1
            return middleButtonRefs == 0
        case .button4Back:
            guard button4Refs > 0 else { return false }
            button4Refs -= 1
            return button4Refs == 0
        case .button5Forward:
            guard button5Refs > 0 else { return false }
            button5Refs -= 1
            return button5Refs == 0
        case .doubleLeft:
            return false
        }
    }
}
