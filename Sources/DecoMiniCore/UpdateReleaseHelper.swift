import Foundation

/// Semantic version supporting `v`/`V` prefix, 1–3 numeric parts, `-prerelease`, and `+build` metadata.
public struct SemVer: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = max(major, 0)
        self.minor = max(minor, 0)
        self.patch = max(patch, 0)
        let trimmed = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prerelease = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public init?(_ raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("v") || s.hasPrefix("V") {
            s.removeFirst()
        }
        guard !s.isEmpty else { return nil }

        // Strip +build metadata (ignored for precedence per SemVer 2.0.0).
        if let plusIdx = s.firstIndex(of: "+") {
            s = String(s[..<plusIdx])
        }

        // Split -prerelease suffix if present.
        let corePart: String
        let prePart: String?
        if let dashIdx = s.firstIndex(of: "-") {
            corePart = String(s[..<dashIdx])
            let suffix = String(s[s.index(after: dashIdx)...])
            guard !suffix.isEmpty else { return nil }
            prePart = suffix
        } else {
            corePart = s
            prePart = nil
        }

        let parts = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }

        var nums: [Int] = []
        nums.reserveCapacity(3)
        for p in parts {
            guard !p.isEmpty, p.allSatisfy(\.isASCII), p.allSatisfy(\.isNumber), let n = Int(p) else {
                return nil
            }
            nums.append(n)
        }
        while nums.count < 3 {
            nums.append(0)
        }

        self.init(major: nums[0], minor: nums[1], patch: nums[2], prerelease: prePart)
    }

    public var description: String {
        if let prerelease {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (_?, nil):
            // Prerelease always precedes the stable release (`1.2.0-beta < 1.2.0`).
            return true
        case (nil, _?):
            return false
        case (let lPre?, let rPre?):
            return comparePrerelease(lPre, rPre)
        }
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".", omittingEmptySubsequences: false)
        let rParts = rhs.split(separator: ".", omittingEmptySubsequences: false)
        let count = min(lParts.count, rParts.count)
        for i in 0..<count {
            let l = String(lParts[i])
            let r = String(rParts[i])
            if l == r { continue }
            let lInt = Int(l)
            let rInt = Int(r)
            switch (lInt, rInt) {
            case (let li?, let ri?):
                return li < ri
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return l.localizedStandardCompare(r) == .orderedAscending
            }
        }
        return lParts.count < rParts.count
    }
}

/// Asset attached to a GitHub Release.
public struct GitHubAsset: Codable, Sendable, Equatable {
    public let name: String
    public let browserDownloadURL: URL
    public let size: Int64

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
    }

    public init(name: String, browserDownloadURL: URL, size: Int64) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
    }
}

/// Subset of the GitHub Releases REST payload needed for update checks.
public struct GitHubRelease: Codable, Sendable, Equatable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let draft: Bool
    public let prerelease: Bool
    public let publishedAt: String?
    public let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case draft
        case prerelease
        case publishedAt = "published_at"
        case assets
    }

    public init(
        tagName: String,
        name: String? = nil,
        body: String? = nil,
        htmlURL: URL,
        draft: Bool = false,
        prerelease: Bool = false,
        publishedAt: String? = nil,
        assets: [GitHubAsset] = []
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.draft = draft
        self.prerelease = prerelease
        self.publishedAt = publishedAt
        self.assets = assets
    }
}

/// Normalized release metadata presented to the user and consumed by `UpdateManager`.
public struct ReleaseUpdateInfo: Sendable, Equatable {
    public let version: SemVer
    public let tagName: String
    public let title: String
    public let releaseNotes: String
    public let releasePageURL: URL
    public let zipAsset: GitHubAsset?
    public let dmgAsset: GitHubAsset?
    public let checksumAsset: GitHubAsset?
    public let publishedAt: String?

    public init(
        version: SemVer,
        tagName: String,
        title: String,
        releaseNotes: String,
        releasePageURL: URL,
        zipAsset: GitHubAsset?,
        dmgAsset: GitHubAsset?,
        checksumAsset: GitHubAsset?,
        publishedAt: String?
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.releaseNotes = releaseNotes
        self.releasePageURL = releasePageURL
        self.zipAsset = zipAsset
        self.dmgAsset = dmgAsset
        self.checksumAsset = checksumAsset
        self.publishedAt = publishedAt
    }
}

/// Pure, cross-platform testable helpers for GitHub Releases discovery, SHA-256 parsing, and shell quoting.
public enum UpdateReleaseHelper {
    public static let owner = "pyjamacafe"
    public static let repo = "xpPenDriver"
    public static let appName = "DecoMiniDriver"
    public static let assetPrefix = "DecoMiniDriver"
    public static let bundleID = "com.decominidriver.app"
    public static let fallbackVersion = "1.1.1"
    public static let tccServices: [TCCService] = [.accessibility, .listenEvent]

    public static var latestReleaseAPIURL: URL {
        URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases/latest")!
    }

    public static var releasesPageURL: URL {
        URL(string: "https://github.com/\(owner)/\(repo)/releases")!
    }

    /// Selects macOS `.zip` and `.dmg` installers (ignoring iOS `.zip`/`.ipa` artifacts) plus `SHA256SUMS.txt`.
    public static func selectMacAssets(
        from assets: [GitHubAsset]
    ) -> (zip: GitHubAsset?, dmg: GitHubAsset?, checksum: GitHubAsset?) {
        let checksum = assets.first { $0.name.lowercased() == "sha256sums.txt" }
            ?? assets.first { $0.name.lowercased().contains("sha256") }

        let macCandidates = assets.filter { asset in
            let lower = asset.name.lowercased()
            if lower.hasSuffix(".ipa") || lower.contains("ios") {
                return false
            }
            return lower.contains("macos")
        }

        let zips = macCandidates.filter { $0.name.lowercased().hasSuffix(".zip") }
        let dmgs = macCandidates.filter { $0.name.lowercased().hasSuffix(".dmg") }

        let preferredZip = pickPreferredArchAsset(from: zips)
        let preferredDmg = pickPreferredArchAsset(from: dmgs)
        return (zip: preferredZip, dmg: preferredDmg, checksum: checksum)
    }

    private static func pickPreferredArchAsset(from assets: [GitHubAsset]) -> GitHubAsset? {
        #if arch(arm64)
        let preferredToken = "arm64"
        #else
        let preferredToken = "x86_64"
        #endif
        if let exact = assets.first(where: { $0.name.lowercased().contains(preferredToken) }) {
            return exact
        }
        if let universal = assets.first(where: { $0.name.lowercased().contains("universal") }) {
            return universal
        }
        return assets.first
    }

    /// Parses `SHA256SUMS.txt` lines (`<64-hex>  <filename>`, tabs, single spaces, optional `*` binary prefix).
    public static func parseSHA256Sums(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            // Split first whitespace run between hash and filename.
            guard let sepIdx = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else { continue }
            let hashPart = String(line[..<sepIdx]).lowercased()
            guard hashPart.count == 64, hashPart.allSatisfy(isLowerHexDigit) else { continue }

            var filePart = String(line[sepIdx...]).trimmingCharacters(in: .whitespaces)
            if filePart.hasPrefix("*") {
                filePart.removeFirst()
            }
            guard !filePart.isEmpty else { continue }

            result[filePart] = hashPart
            let baseName = (filePart as NSString).lastPathComponent
            if !baseName.isEmpty && result[baseName] == nil {
                result[baseName] = hashPart
            }
        }
        return result
    }

    /// Evaluates a `GitHubRelease` against `currentVersion`, filtering out drafts, prereleases,
    /// non-newer versions, and optionally a user-skipped version.
    public static func evaluateLatestRelease(
        _ release: GitHubRelease,
        currentVersion: SemVer,
        skippedVersion: String? = nil,
        ignoreSkipped: Bool = false
    ) -> ReleaseUpdateInfo? {
        guard !release.draft, !release.prerelease else { return nil }
        guard let latestVersion = SemVer(release.tagName), latestVersion > currentVersion else {
            return nil
        }
        if !ignoreSkipped, let skipped = skippedVersion, let skippedVer = SemVer(skipped), skippedVer == latestVersion {
            return nil
        }

        let selected = selectMacAssets(from: release.assets)
        let title = (release.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? "Version \(latestVersion.description)"
        let notes = release.body?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return ReleaseUpdateInfo(
            version: latestVersion,
            tagName: release.tagName,
            title: title,
            releaseNotes: notes,
            releasePageURL: release.htmlURL,
            zipAsset: selected.zip,
            dmgAsset: selected.dmg,
            checksumAsset: selected.checksum,
            publishedAt: release.publishedAt
        )
    }

    /// Safely POSIX single-quotes a string for `/bin/sh`.
    public static func shellSingleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes a command string for embedding inside an AppleScript double-quoted string literal.
    public static func escapeForAppleScript(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Builds the atomic backup-and-swap privileged shell one-liner (for non-writable install directories).
    public static func buildPrivilegedSwapCommand(
        appPath: String,
        backupPath: String,
        newAppPath: String,
        stagePath: String,
        zipPath: String
    ) -> String {
        let appQ = shellSingleQuote(appPath)
        let backupQ = shellSingleQuote(backupPath)
        let newQ = shellSingleQuote(newAppPath)
        let stageQ = shellSingleQuote(stagePath)
        let zipQ = shellSingleQuote(zipPath)
        return "mv \(appQ) \(backupQ) && ((mv \(newQ) \(appQ) 2>/dev/null || /usr/bin/ditto \(newQ) \(appQ)) && rm -rf \(backupQ) || (mv \(backupQ) \(appQ); exit 1)) && (/usr/bin/xattr -dr com.apple.quarantine \(appQ) 2>/dev/null || true) && (chmod +x \(appQ)/Contents/MacOS/* \(appQ)/Contents/Helpers/* 2>/dev/null || true) && rm -rf \(stageQ) \(zipQ)"
    }

    /// Builds the full AppleScript source string invoking `do shell script ... with administrator privileges`.
    public static func buildPrivilegedAppleScriptSource(
        appPath: String,
        backupPath: String,
        newAppPath: String,
        stagePath: String,
        zipPath: String
    ) -> String {
        let cmd = buildPrivilegedSwapCommand(
            appPath: appPath,
            backupPath: backupPath,
            newAppPath: newAppPath,
            stagePath: stagePath,
            zipPath: zipPath
        )
        return "do shell script \"\(escapeForAppleScript(cmd))\" with administrator privileges"
    }

    private static func isLowerHexDigit(_ ch: Character) -> Bool {
        ("0"..."9").contains(ch) || ("a"..."f").contains(ch)
    }
}
