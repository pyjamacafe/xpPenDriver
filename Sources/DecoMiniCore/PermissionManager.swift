import Foundation
import ApplicationServices
import CoreGraphics
import IOKit.hid
import AppKit

/// Targeted macOS TCC services used by DecoMiniDriver (never resets `All`).
public enum TCCService: String, Sendable {
    case listenEvent = "ListenEvent"
    case accessibility = "Accessibility"
}

/// Effective runtime state for Input Monitoring combining macOS TCC queries with live vendor HID status.
public enum InputMonitoringState: Sendable, Equatable {
    /// macOS reports Input Monitoring (`kTCCServiceListenEvent`) granted.
    case granted
    /// `IOHIDManager` / `IOHIDDevice` returned `kIOReturnNotPermitted`.
    case blocked
    /// macOS still reports not granted (often cached per-process until relaunch),
    /// but live pen/express-key HID reports are actively arriving over vendor page `0xFF0A`.
    case activeViaVendorHID
    /// Previously denied or invalidated by a rebuilt ad-hoc signature; macOS suppresses repeat prompts.
    case denied
    /// Not yet determined; requesting will trigger the native macOS permission dialog.
    case unknown
}

/// Outcome of requesting macOS Input Monitoring access.
public enum InputMonitoringRequestResult: Sendable, Equatable {
    case alreadyGranted
    case prompted
    case requiresManualSettings
}

/// Current macOS privacy permission state required by the driver.
public struct PermissionStatus: Sendable, Equatable {
    public let accessibilityGranted: Bool
    public let inputMonitoringGranted: Bool
    public let inputMonitoringDenied: Bool

    public init(
        accessibilityGranted: Bool,
        inputMonitoringGranted: Bool,
        inputMonitoringDenied: Bool
    ) {
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
        self.inputMonitoringDenied = inputMonitoringDenied
    }

    public var allGranted: Bool {
        accessibilityGranted && inputMonitoringGranted
    }

    public func inputMonitoringState(hasReceivedInputPackets: Bool, hidAccessDenied: Bool) -> InputMonitoringState {
        if hidAccessDenied {
            return .blocked
        }
        if inputMonitoringGranted {
            return .granted
        }
        if hasReceivedInputPackets {
            return .activeViaVendorHID
        }
        return inputMonitoringDenied ? .denied : .unknown
    }

    public func needsAttentionBanner(hasReceivedInputPackets: Bool, hidAccessDenied: Bool) -> Bool {
        if !accessibilityGranted || hidAccessDenied {
            return true
        }
        return !inputMonitoringGranted && !hasReceivedInputPackets
    }
}

/// Checks and requests macOS Accessibility (CGEvent injection) and Input Monitoring (HID reading).
public enum PermissionManager {
    public static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    public static var canResetTCCEntries: Bool {
        !isSandboxed && Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    public static func currentStatus() -> PermissionStatus {
        let axGranted = AXIsProcessTrusted()
        let hidAccess = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        // Check CoreGraphics preflight as well: IOHIDCheckAccess caches its initial value per process.
        let listenGranted = (hidAccess == kIOHIDAccessTypeGranted) || CGPreflightListenEventAccess()
        return PermissionStatus(
            accessibilityGranted: axGranted,
            inputMonitoringGranted: listenGranted,
            inputMonitoringDenied: !listenGranted && hidAccess == kIOHIDAccessTypeDenied
        )
    }

    /// Triggers the macOS Accessibility prompt if not already trusted.
    @discardableResult
    public static func requestAccessibilityPrompt() -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: kCFBooleanTrue as Any] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    /// Requests Input Monitoring access (prompts user on first run).
    @discardableResult
    public static func requestInputMonitoring() -> Bool {
        requestInputMonitoringDetailed() == .alreadyGranted
    }

    /// Requests Input Monitoring access and distinguishes between already granted,
    /// freshly prompted, and previously denied (where macOS suppresses repeat prompts).
    public static func requestInputMonitoringDetailed() -> InputMonitoringRequestResult {
        if currentStatus().inputMonitoringGranted {
            return .alreadyGranted
        }
        let hidAccess = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)
        if hidAccess == kIOHIDAccessTypeDenied {
            return .requiresManualSettings
        }
        if IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) || CGPreflightListenEventAccess() {
            return .alreadyGranted
        }
        return .prompted
    }

    /// Resets a single macOS TCC service entry for this app bundle via `/usr/bin/tccutil`.
    /// Useful when an ad-hoc rebuild leaves a stale CDHash entry in System Settings.
    @discardableResult
    public static func resetTCCEntry(
        for service: TCCService,
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        guard !isSandboxed, let bundleID, !bundleID.isEmpty else {
            return false
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", service.rawValue, bundleID]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Spawns a detached helper that waits for the current process to exit and relaunches the `.app` bundle.
    /// Returns `true` if the relaunch helper started (caller should flush state first and exit immediately).
    @discardableResult
    public static func spawnRelaunchHelper(
        appBundleURL: URL = Bundle.main.bundleURL,
        openSettings: Bool = true
    ) -> Bool {
        guard appBundleURL.pathExtension == "app" else { return false }
        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        PID="$1"
        APP="$2"
        OPEN_SETTINGS="$3"
        while kill -0 "$PID" 2>/dev/null; do sleep 0.1; done
        sleep 0.2
        if [ "$OPEN_SETTINGS" = "1" ]; then
          /usr/bin/open "$APP" --args --open-settings
        else
          /usr/bin/open "$APP"
        fi
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "decomini-relaunch", "\(pid)", appBundleURL.path, openSettings ? "1" : "0"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return true
        } catch {
            return false
        }
    }

    @MainActor
    public static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    public static func openInputMonitoringSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}
