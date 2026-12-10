import Foundation

/// Atomic JSON configuration store with automatic external-edit file watching.
public final class ConfigStore: @unchecked Sendable {
    public let fileURL: URL

    private let queue = DispatchQueue(label: "com.decominidriver.configstore", qos: .utility)
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var directoryFD: Int32 = -1
    private var lastSavedData: Data?
    private var onExternalReload: (@Sendable (DriverConfig) -> Void)?
    private var pendingReloadWorkItem: DispatchWorkItem?

    public static var defaultFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("DecoMiniDriver", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    public init(fileURL: URL = ConfigStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    deinit {
        stopWatching()
    }

    public func ensureDirectoryExists() throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    /// Loads config from disk, or creates and saves a default configuration if missing.
    public func loadOrCreate() -> (config: DriverConfig, error: String?) {
        do {
            try ensureDirectoryExists()
            if !FileManager.default.fileExists(atPath: fileURL.path) {
                let fresh = DriverConfig.makeDefault()
                try save(fresh)
                return (fresh, nil)
            }
            let data = try Data(contentsOf: fileURL)
            var decoded = try makeDecoder().decode(DriverConfig.self, from: data)
            decoded.sanitize()
            queue.sync { self.lastSavedData = data }
            return (decoded, nil)
        } catch {
            // Preserve corrupted config as backup before returning defaults.
            let backupMessage = "Failed to load config (\(error.localizedDescription)); using defaults."
            return (DriverConfig.makeDefault(), backupMessage)
        }
    }

    /// Encodes `config` as pretty-printed, deterministic JSON.
    public func encode(_ config: DriverConfig) throws -> Data {
        var sanitized = config
        sanitized.sanitize()
        let encoder = makeEncoder()
        var data = try encoder.encode(sanitized)
        data.append(0x0A) // trailing newline for clean editor diffs
        return data
    }

    /// Atomically writes `config` to `fileURL`.
    public func save(_ config: DriverConfig) throws {
        try ensureDirectoryExists()
        let data = try encode(config)
        queue.sync {
            self.lastSavedData = data
        }
        try data.write(to: fileURL, options: .atomic)
    }

    /// Exports `config` to an arbitrary destination URL.
    public func export(_ config: DriverConfig, to destinationURL: URL) throws {
        let data = try encode(config)
        try data.write(to: destinationURL, options: .atomic)
    }

    /// Imports and sanitizes a `DriverConfig` from an arbitrary URL.
    public func importConfig(from sourceURL: URL) throws -> DriverConfig {
        let data = try Data(contentsOf: sourceURL)
        var decoded = try makeDecoder().decode(DriverConfig.self, from: data)
        decoded.sanitize()
        return decoded
    }

    /// Watches the config directory so external edits (e.g., atomic saves in VS Code/vim) auto-reload.
    public func startWatching(onReload: @escaping @Sendable (DriverConfig) -> Void) {
        stopWatching()
        do {
            try ensureDirectoryExists()
        } catch {
            return
        }

        let dirPath = fileURL.deletingLastPathComponent().path
        let fd = open(dirPath, O_EVTONLY)
        guard fd >= 0 else { return }

        queue.sync {
            self.onExternalReload = onReload
            self.directoryFD = fd
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend],
                queue: self.queue
            )
            source.setEventHandler { [weak self] in
                self?.scheduleReloadCheck()
            }
            source.setCancelHandler {
                close(fd)
            }
            self.directoryWatcher = source
            source.resume()
        }
    }

    public func stopWatching() {
        queue.sync {
            pendingReloadWorkItem?.cancel()
            pendingReloadWorkItem = nil
            directoryWatcher?.cancel()
            directoryWatcher = nil
            directoryFD = -1
            onExternalReload = nil
        }
    }

    private func scheduleReloadCheck() {
        pendingReloadWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard let data = try? Data(contentsOf: self.fileURL) else { return }
            if data == self.lastSavedData { return }
            guard var decoded = try? self.makeDecoder().decode(DriverConfig.self, from: data) else {
                return
            }
            decoded.sanitize()
            self.lastSavedData = data
            self.onExternalReload?(decoded)
        }
        pendingReloadWorkItem = item
        queue.asyncAfter(deadline: .now() + 0.25, execute: item)
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        JSONDecoder()
    }
}
