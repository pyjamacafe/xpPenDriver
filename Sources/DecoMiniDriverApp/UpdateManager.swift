import Foundation
import CryptoKit
import AppKit
import Observation
import DecoMiniCore

/// Zero-dependency GitHub Releases self-updater with incremental SHA-256 verification,
/// atomic `ditto`-based bundle replacement, Gatekeeper quarantine removal, and ad-hoc TCC repair.
@MainActor
@Observable
final class UpdateManager {
    enum State: Equatable {
        case idle
        case checking
        case upToDate(currentVersion: String)
        case available(ReleaseUpdateInfo)
        case downloading(ReleaseUpdateInfo, progress: Double, bytesReceived: Int64, totalBytes: Int64)
        case verifying(ReleaseUpdateInfo)
        case readyToInstallDMG(ReleaseUpdateInfo, fileURL: URL, checksumVerified: Bool)
        case installing(ReleaseUpdateInfo)
        case error(String)
    }

    private enum DefaultsKey {
        static let lastCheckDate = "DecoMiniDriver.Update.LastCheckDate"
        static let skippedVersion = "DecoMiniDriver.Update.SkippedVersion"
        static let autoCheckEnabled = "DecoMiniDriver.Update.AutoCheckEnabled"
        static let lastBuildMarker = "DecoMiniDriver.Update.LastBuildMarker"
    }

    private static let backgroundCheckInterval: TimeInterval = 3600 // 1 hour

    var state: State = .idle
    var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: DefaultsKey.autoCheckEnabled)
        }
    }
    var lastCheckDate: Date?
    var postUpdateTCCRepairNeeded: Bool = false

    /// Called synchronously before replacing the bundle and exiting (`exit(0)`).
    var onBeforeQuit: (() -> Void)?
    /// Called if a privileged admin swap is cancelled so the running app resumes cleanly.
    var onResumeAfterCancel: (() -> Void)?

    private var activeTask: Task<Void, Never>?
    private var currentBuildMarker: String?

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: DefaultsKey.autoCheckEnabled) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = defaults.bool(forKey: DefaultsKey.autoCheckEnabled)
        }
        self.lastCheckDate = defaults.object(forKey: DefaultsKey.lastCheckDate) as? Date
    }

    // MARK: - Environment & Version Metadata

    var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? UpdateReleaseHelper.fallbackVersion
    }

    var currentBuildString: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "1"
    }

    var currentSemVer: SemVer {
        SemVer(currentVersionString) ?? SemVer(major: 1, minor: 0, patch: 0)
    }

    var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    var canSelfReplaceApp: Bool {
        !isSandboxed && Bundle.main.bundleURL.pathExtension == "app"
    }

    var isAppParentWritable: Bool {
        FileManager.default.isWritableFile(
            atPath: Bundle.main.bundleURL.deletingLastPathComponent().path
        )
    }

    var hasAvailableUpdate: Bool {
        if case .available = state { return true }
        if case .readyToInstallDMG = state { return true }
        return false
    }

    var availableUpdateInfo: ReleaseUpdateInfo? {
        switch state {
        case .available(let info),
             .downloading(let info, _, _, _),
             .verifying(let info),
             .readyToInstallDMG(let info, _, _),
             .installing(let info):
            return info
        default:
            return nil
        }
    }

    var manualQuarantineCommand: String {
        "xattr -dr com.apple.quarantine \"/Applications/\(UpdateReleaseHelper.appName).app\""
    }

    // MARK: - Post-Update Ad-Hoc TCC Guard

    /// Detects when the packaged ad-hoc binary changed across launches and permissions are missing,
    /// surfacing a one-time non-blocking repair banner without ever entering a reset loop.
    func evaluatePostUpdatePermissions(permissions: PermissionStatus) {
        guard canSelfReplaceApp else { return }
        let execURL = Bundle.main.executableURL
        let fallbackMarker = "\(currentVersionString)-\(currentBuildString)"
        let needsPerms = !permissions.accessibilityGranted || !permissions.inputMonitoringGranted

        Task {
            let marker = await Task.detached(priority: .utility) {
                Self.computeBuildMarker(executableURL: execURL, fallback: fallbackMarker)
            }.value
            self.currentBuildMarker = marker

            let defaults = UserDefaults.standard
            let stored = defaults.string(forKey: DefaultsKey.lastBuildMarker)
            if stored == nil {
                // First run: record baseline marker without showing an update-repair prompt.
                defaults.set(marker, forKey: DefaultsKey.lastBuildMarker)
                return
            }
            if stored != marker {
                if needsPerms {
                    self.postUpdateTCCRepairNeeded = true
                } else {
                    defaults.set(marker, forKey: DefaultsKey.lastBuildMarker)
                }
            }
        }
    }

    func dismissPostUpdateTCCBanner() {
        recordCurrentBuildMarker()
        postUpdateTCCRepairNeeded = false
    }

    func repairPostUpdateTCCPermissions() {
        recordCurrentBuildMarker()
        postUpdateTCCRepairNeeded = false

        let bundleID = Bundle.main.bundleIdentifier ?? UpdateReleaseHelper.bundleID
        let services = UpdateReleaseHelper.tccServices
        let inAppBundle = canSelfReplaceApp
        Task {
            await Task.detached(priority: .userInitiated) {
                for svc in services {
                    PermissionManager.resetTCCEntry(for: svc, bundleID: bundleID)
                }
            }.value
            if inAppBundle {
                onBeforeQuit?()
                if PermissionManager.spawnRelaunchHelper(openSettings: true) {
                    exit(0)
                } else {
                    onResumeAfterCancel?()
                }
            } else {
                PermissionManager.openAccessibilitySettings()
            }
        }
    }

    private func recordCurrentBuildMarker() {
        let marker = currentBuildMarker ?? "\(currentVersionString)-\(currentBuildString)"
        UserDefaults.standard.set(marker, forKey: DefaultsKey.lastBuildMarker)
    }

    private nonisolated static func computeBuildMarker(executableURL: URL?, fallback: String) -> String {
        guard let url = executableURL,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return fallback
        }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return digest.isEmpty ? fallback : digest
    }

    // MARK: - Update Checking

    func checkForUpdatesInBackgroundIfNeeded() {
        guard autoCheckEnabled else { return }
        if let last = lastCheckDate, Date().timeIntervalSince(last) < Self.backgroundCheckInterval {
            return
        }
        checkForUpdates(userInitiated: false, suppressPopup: true)
    }

    func checkForUpdates(userInitiated: Bool, suppressPopup: Bool = false) {
        switch state {
        case .checking, .downloading, .verifying, .installing:
            return
        default:
            break
        }

        if userInitiated {
            state = .checking
        }

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.performCheck(userInitiated: userInitiated, suppressPopup: suppressPopup)
        }
    }

    func skipVersion(_ info: ReleaseUpdateInfo) {
        UserDefaults.standard.set(info.version.description, forKey: DefaultsKey.skippedVersion)
        state = .idle
    }

    func cancelActiveOperation() {
        activeTask?.cancel()
        activeTask = nil
        if case .downloading(let info, _, _, _) = state {
            state = .available(info)
        } else if case .checking = state {
            state = .idle
        }
    }

    func openReleasesPage() {
        let url = availableUpdateInfo?.releasePageURL ?? UpdateReleaseHelper.releasesPageURL
        NSWorkspace.shared.open(url)
    }

    // MARK: - Download, Verify & Install

    func downloadAndInstall(_ info: ReleaseUpdateInfo) {
        let chosenAsset: GitHubAsset?
        let useSelfReplace: Bool
        if canSelfReplaceApp, let zip = info.zipAsset {
            chosenAsset = zip
            useSelfReplace = true
        } else if let dmg = info.dmgAsset {
            chosenAsset = dmg
            useSelfReplace = false
        } else if let zip = info.zipAsset {
            chosenAsset = zip
            useSelfReplace = false
        } else {
            state = .error("No macOS installer asset found in release \(info.tagName).")
            return
        }

        guard let asset = chosenAsset else { return }
        activeTask?.cancel()
        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.performDownloadAndInstall(info: info, asset: asset, useSelfReplace: useSelfReplace)
        }
    }

    // MARK: - Private Network & Swap Implementation

    private func performCheck(userInitiated: Bool, suppressPopup: Bool) async {
        _ = suppressPopup
        var request = URLRequest(url: UpdateReleaseHelper.latestReleaseAPIURL)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("\(UpdateReleaseHelper.assetPrefix)-macOS/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !Task.isCancelled else { return }
            guard let http = response as? HTTPURLResponse else {
                if userInitiated {
                    state = .error("Invalid response from GitHub Releases.")
                }
                return
            }

            if http.statusCode == 404 {
                let now = Date()
                lastCheckDate = now
                UserDefaults.standard.set(now, forKey: DefaultsKey.lastCheckDate)
                if userInitiated {
                    state = .upToDate(currentVersion: currentVersionString)
                }
                return
            }

            guard (200...299).contains(http.statusCode) else {
                if userInitiated {
                    state = .error("GitHub API returned HTTP \(http.statusCode).")
                }
                return
            }

            let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
            let now = Date()
            lastCheckDate = now
            UserDefaults.standard.set(now, forKey: DefaultsKey.lastCheckDate)

            let skipped = UserDefaults.standard.string(forKey: DefaultsKey.skippedVersion)
            if let update = UpdateReleaseHelper.evaluateLatestRelease(
                release,
                currentVersion: currentSemVer,
                skippedVersion: skipped,
                ignoreSkipped: userInitiated
            ) {
                state = .available(update)
            } else if userInitiated {
                state = .upToDate(currentVersion: currentVersionString)
            }
        } catch {
            guard !Task.isCancelled else { return }
            if userInitiated {
                state = .error("Update check failed: \(error.localizedDescription)")
            }
        }
    }

    private func performDownloadAndInstall(
        info: ReleaseUpdateInfo,
        asset: GitHubAsset,
        useSelfReplace: Bool
    ) async {
        let updatesDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(UpdateReleaseHelper.assetPrefix)Updates", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: updatesDir, withIntermediateDirectories: true)
        } catch {
            state = .error("Could not prepare temporary download folder: \(error.localizedDescription)")
            return
        }

        let destURL = updatesDir.appendingPathComponent(asset.name)
        try? FileManager.default.removeItem(at: destURL)

        var req = URLRequest(url: asset.browserDownloadURL)
        req.timeoutInterval = 120
        req.setValue("\(UpdateReleaseHelper.assetPrefix)-macOS/\(currentVersionString)", forHTTPHeaderField: "User-Agent")

        state = .downloading(info, progress: 0, bytesReceived: 0, totalBytes: asset.size)

        let computedDigest: String
        do {
            computedDigest = try await streamDownloadWithSHA256(
                request: req,
                destination: destURL,
                expectedBytes: asset.size,
                info: info
            )
        } catch {
            try? FileManager.default.removeItem(at: destURL)
            if !Task.isCancelled {
                state = .error("Download failed: \(error.localizedDescription)")
            }
            return
        }

        // Verify incremental SHA-256 against SHA256SUMS.txt if present.
        var checksumVerified = false
        if let checksumAsset = info.checksumAsset {
            state = .verifying(info)
            do {
                let table = try await fetchSHA256Table(from: checksumAsset.browserDownloadURL)
                guard let expected = table[asset.name] ?? table[(asset.name as NSString).lastPathComponent] else {
                    try? FileManager.default.removeItem(at: destURL)
                    state = .error("SHA256SUMS.txt does not contain an entry for \(asset.name).")
                    return
                }
                guard expected == computedDigest else {
                    try? FileManager.default.removeItem(at: destURL)
                    state = .error("SHA-256 checksum mismatch for \(asset.name). The downloaded file was deleted for safety.")
                    return
                }
                checksumVerified = true
            } catch {
                try? FileManager.default.removeItem(at: destURL)
                state = .error("Checksum verification failed: \(error.localizedDescription)")
                return
            }
        }

        if !useSelfReplace {
            NSWorkspace.shared.open(destURL)
            state = .readyToInstallDMG(info, fileURL: destURL, checksumVerified: checksumVerified)
            return
        }

        // Stage extraction off the main actor using /usr/bin/ditto.
        state = .installing(info)
        let stageDir = updatesDir.appendingPathComponent("stage-\(UUID().uuidString)", isDirectory: true)
        let stagedAppURL: URL
        do {
            stagedAppURL = try await Task.detached(priority: .userInitiated) {
                try Self.extractAndPrepareBundle(zipURL: destURL, stageDir: stageDir)
            }.value
        } catch {
            try? FileManager.default.removeItem(at: stageDir)
            try? FileManager.default.removeItem(at: destURL)
            state = .error("Failed to extract update: \(error.localizedDescription)")
            return
        }

        let currentAppURL = Bundle.main.bundleURL
        let bundleID = Bundle.main.bundleIdentifier ?? UpdateReleaseHelper.bundleID
        let tccNames = UpdateReleaseHelper.tccServices.map(\.rawValue)

        if isAppParentWritable {
            // Path A: Writable install directory — atomic swap in detached helper with zero prompts.
            onBeforeQuit?()
            let started = Self.spawnWritableSwapHelper(
                currentAppURL: currentAppURL,
                stagedAppURL: stagedAppURL,
                stageDir: stageDir,
                zipURL: destURL,
                bundleID: bundleID,
                tccServiceNames: tccNames
            )
            if started {
                exit(0)
            } else {
                onResumeAfterCancel?()
                state = .error("Could not start update helper process.")
            }
        } else {
            // Path B: Non-writable install directory — privileged swap via AppleScript,
            // then unprivileged relaunch + per-user TCC reset helper.
            let backupPath = "\(currentAppURL.path).backup.\(ProcessInfo.processInfo.processIdentifier)"
            let source = UpdateReleaseHelper.buildPrivilegedAppleScriptSource(
                appPath: currentAppURL.path,
                backupPath: backupPath,
                newAppPath: stagedAppURL.path,
                stagePath: stageDir.path,
                zipPath: destURL.path
            )

            onBeforeQuit?()
            var errDict: NSDictionary?
            let script = NSAppleScript(source: source)
            _ = script?.executeAndReturnError(&errDict)
            if let errDict {
                onResumeAfterCancel?()
                try? FileManager.default.removeItem(at: stageDir)
                try? FileManager.default.removeItem(at: destURL)
                let errNum = (errDict[NSAppleScript.errorNumber] as? Int) ?? 0
                if errNum == -128 {
                    // User cancelled Touch ID / administrator dialog.
                    state = .available(info)
                } else {
                    let msg = (errDict[NSAppleScript.errorMessage] as? String) ?? "Administrator swap failed."
                    state = .error(msg)
                }
                return
            }

            let started = Self.spawnUnprivilegedPostSwapRelaunchHelper(
                appURL: currentAppURL,
                bundleID: bundleID,
                tccServiceNames: tccNames
            )
            if started {
                exit(0)
            } else {
                onResumeAfterCancel?()
                state = .error("Update installed, but automatic relaunch failed. Please quit and reopen DecoMiniDriver.")
            }
        }
    }

    private func streamDownloadWithSHA256(
        request: URLRequest,
        destination: URL,
        expectedBytes: Int64,
        info: ReleaseUpdateInfo
    ) async throws -> String {
        let (asyncBytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "UpdateManager", code: code, userInfo: [NSLocalizedDescriptionKey: "HTTP \(code) while downloading update."])
        }

        let totalBytes = max(response.expectedContentLength, expectedBytes)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var hasher = SHA256()
        var buffer = Data()
        buffer.reserveCapacity(65_536)
        var received: Int64 = 0
        var lastUIUpdate = ProcessInfo.processInfo.systemUptime

        for try await byte in asyncBytes {
            try Task.checkCancellation()
            buffer.append(byte)
            if buffer.count >= 65_536 {
                hasher.update(data: buffer)
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)

                let now = ProcessInfo.processInfo.systemUptime
                if now - lastUIUpdate >= 0.08 {
                    lastUIUpdate = now
                    let progress = totalBytes > 0 ? min(Double(received) / Double(totalBytes), 1.0) : 0.0
                    state = .downloading(info, progress: progress, bytesReceived: received, totalBytes: totalBytes)
                }
            }
        }

        if !buffer.isEmpty {
            hasher.update(data: buffer)
            try handle.write(contentsOf: buffer)
            received += Int64(buffer.count)
        }
        try handle.synchronize()

        let progress = totalBytes > 0 ? min(Double(received) / Double(totalBytes), 1.0) : 1.0
        state = .downloading(info, progress: progress, bytesReceived: received, totalBytes: totalBytes)

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func fetchSHA256Table(from url: URL) async throws -> [String: String] {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("\(UpdateReleaseHelper.assetPrefix)-macOS/\(currentVersionString)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "UpdateManager", code: code, userInfo: [NSLocalizedDescriptionKey: "Could not download SHA256SUMS.txt (HTTP \(code))."])
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "UpdateManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid UTF-8 in SHA256SUMS.txt."])
        }
        return UpdateReleaseHelper.parseSHA256Sums(text)
    }

    private nonisolated static func extractAndPrepareBundle(zipURL: URL, stageDir: URL) throws -> URL {
        let fm = FileManager.default
        try? fm.removeItem(at: stageDir)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)

        // MUST use /usr/bin/ditto to preserve resource forks, symlinks, and bundle metadata.
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-xk", zipURL.path, stageDir.path]
        ditto.standardInput = FileHandle.nullDevice
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw NSError(domain: "UpdateManager", code: Int(ditto.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "ditto extraction failed (exit \(ditto.terminationStatus))."])
        }

        guard let stagedApp = findFirstAppBundle(in: stageDir) else {
            throw NSError(domain: "UpdateManager", code: -1, userInfo: [NSLocalizedDescriptionKey: "No .app bundle found inside downloaded archive."])
        }

        // Pre-clear quarantine on staged bundle.
        let xattr = Process()
        xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        xattr.arguments = ["-dr", "com.apple.quarantine", stagedApp.path]
        xattr.standardInput = FileHandle.nullDevice
        xattr.standardOutput = FileHandle.nullDevice
        xattr.standardError = FileHandle.nullDevice
        try? xattr.run()
        xattr.waitUntilExit()

        // Restore executable bits (0o755) on Contents/MacOS/* and Contents/Helpers/*.
        for subdir in ["Contents/MacOS", "Contents/Helpers"] {
            let dirURL = stagedApp.appendingPathComponent(subdir, isDirectory: true)
            if let items = try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil) {
                for item in items {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path)
                }
            }
        }

        return stagedApp
    }

    private nonisolated static func findFirstAppBundle(in dir: URL) -> URL? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return nil
        }
        if let direct = entries.first(where: { $0.pathExtension == "app" }) {
            return direct
        }
        for sub in entries {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: sub.path, isDirectory: &isDir), isDir.boolValue {
                if let nested = try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
                   let found = nested.first(where: { $0.pathExtension == "app" }) {
                    return found
                }
            }
        }
        return nil
    }

    private static func spawnWritableSwapHelper(
        currentAppURL: URL,
        stagedAppURL: URL,
        stageDir: URL,
        zipURL: URL,
        bundleID: String,
        tccServiceNames: [String]
    ) -> Bool {
        let pid = ProcessInfo.processInfo.processIdentifier
        let tccList = tccServiceNames.joined(separator: " ")
        let script = """
        APP="$1"
        NEW_APP="$2"
        STAGE="$3"
        ZIP="$4"
        BUNDLE_ID="$5"
        BACKUP="${APP}.backup.$$"
        while kill -0 \(pid) 2>/dev/null; do sleep 0.15; done
        mv "$APP" "$BACKUP" || exit 1
        if mv "$NEW_APP" "$APP" 2>/dev/null || /usr/bin/ditto "$NEW_APP" "$APP"; then
          rm -rf "$BACKUP"
        else
          mv "$BACKUP" "$APP"
          exit 1
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$APP" 2>/dev/null || true
        chmod +x "$APP/Contents/MacOS/"* "$APP/Contents/Helpers/"* 2>/dev/null || true
        for svc in \(tccList); do
          /usr/bin/tccutil reset "$svc" "$BUNDLE_ID" 2>/dev/null || true
        done
        sleep 0.2
        /usr/bin/open "$APP" --args --open-settings
        rm -rf "$STAGE" "$ZIP"
        """

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "update-helper", currentAppURL.path, stagedAppURL.path, stageDir.path, zipURL.path, bundleID]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
            return true
        } catch {
            return false
        }
    }

    private static func spawnUnprivilegedPostSwapRelaunchHelper(
        appURL: URL,
        bundleID: String,
        tccServiceNames: [String]
    ) -> Bool {
        let pid = ProcessInfo.processInfo.processIdentifier
        let tccList = tccServiceNames.joined(separator: " ")
        let script = """
        APP="$1"
        BUNDLE_ID="$2"
        while kill -0 \(pid) 2>/dev/null; do sleep 0.15; done
        for svc in \(tccList); do
          /usr/bin/tccutil reset "$svc" "$BUNDLE_ID" 2>/dev/null || true
        done
        sleep 0.2
        /usr/bin/open "$APP" --args --open-settings
        """

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "relaunch-helper", appURL.path, bundleID]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
            return true
        } catch {
            return false
        }
    }
}
