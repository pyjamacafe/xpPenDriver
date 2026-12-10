import Foundation
import AppKit

/// Represents another running tablet driver that may conflict with `DecoMiniDriver`.
public struct ConflictingDriver: Sendable, Equatable, Identifiable {
    public let pid: Int32
    public let name: String
    public let bundleIdentifier: String?
    public let executablePath: String?

    public var id: Int32 { pid }

    public init(pid: Int32, name: String, bundleIdentifier: String?, executablePath: String?) {
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.executablePath = executablePath
    }
}

/// Scans running processes for official XP-Pen / Ugee / OpenTabletDriver daemons.
public enum ConflictDetector {
    private static let knownProcessPatterns = [
        "xppendriver",
        "xppentablet",
        "pentablet",
        "ugeedriver",
        "opentabletdriver"
    ]

    public static func detectRunningConflicts() -> [ConflictingDriver] {
        var seenPIDs = Set<Int32>()
        var results: [ConflictingDriver] = []
        let myPID = ProcessInfo.processInfo.processIdentifier

        // Check NSWorkspace running apps first (fast, no subprocess).
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            guard pid != myPID, pid > 0 else { continue }
            let path = app.executableURL?.path ?? ""
            if isAppleSystemHelper(path: path) { continue }
            let name = app.localizedName ?? ""
            let bid = app.bundleIdentifier ?? ""
            let hay = "\(name) \(bid) \(path)".lowercased()
            if matchesKnownConflict(hay) {
                if seenPIDs.insert(pid).inserted {
                    results.append(ConflictingDriver(
                        pid: pid,
                        name: name.isEmpty ? (app.executableURL?.lastPathComponent ?? "Tablet Driver") : name,
                        bundleIdentifier: bid.isEmpty ? nil : bid,
                        executablePath: path.isEmpty ? nil : path
                    ))
                }
            }
        }

        // Also query `ps` to catch headless LaunchAgent daemons that aren't registered as NSRunningApplications.
        if let psOutput = runPS() {
            for line in psOutput.split(separator: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard let spaceIdx = trimmed.firstIndex(of: " ") else { continue }
                let pidStr = String(trimmed[..<spaceIdx])
                guard let pid = Int32(pidStr), pid != myPID, pid > 0 else { continue }
                let command = trimmed[spaceIdx...].trimmingCharacters(in: .whitespaces)
                if isAppleSystemHelper(path: command) { continue }
                let lower = command.lowercased()
                if matchesKnownConflict(lower) && !lower.contains("decominidriver") {
                    if seenPIDs.insert(pid).inserted {
                        let baseName = URL(fileURLWithPath: command.split(separator: " ").first.map(String.init) ?? command).lastPathComponent
                        results.append(ConflictingDriver(
                            pid: pid,
                            name: baseName,
                            bundleIdentifier: nil,
                            executablePath: command
                        ))
                    }
                }
            }
        }

        return results.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static var xpPenLaunchAgentPath: String? {
        let candidates = [
            "/Library/LaunchAgents/com.ugee.Pentablet2.0.plist",
            "/Library/LaunchAgents/com.xppen.Pentablet.plist",
            NSHomeDirectory() + "/Library/LaunchAgents/com.ugee.Pentablet2.0.plist"
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func isAppleSystemHelper(path: String) -> Bool {
        path.hasPrefix("/System/Library/")
            || path.hasPrefix("/System/Volumes/Preboot/")
            || path.contains(".xpc/")
    }

    private static func matchesKnownConflict(_ lowercasedText: String) -> Bool {
        if lowercasedText.contains("decominidriver") || lowercasedText.contains("deco-probe") {
            return false
        }
        return knownProcessPatterns.contains { lowercasedText.contains($0) }
    }

    private static func runPS() -> String? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,command="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
