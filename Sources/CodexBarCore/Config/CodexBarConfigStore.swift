import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public enum CodexBarConfigStoreError: LocalizedError {
    case configChanged
    case invalidURL
    case decodeFailed(String)
    case encodeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .configChanged:
            "config changed, retry"
        case .invalidURL:
            "Invalid CodexBar config path."
        case let .decodeFailed(details):
            "Failed to decode CodexBar config: \(details)"
        case let .encodeFailed(details):
            "Failed to encode CodexBar config: \(details)"
        }
    }
}

public struct CodexBarConfigStore: @unchecked Sendable {
    public static let pathEnvironmentKey = "CODEXBAR_CONFIG"
    public static let xdgConfigHomeEnvironmentKey = "XDG_CONFIG_HOME"

    public let fileURL: URL
    private let fileManager: FileManager

    public init(fileURL: URL = Self.defaultURL(), fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public func load() throws -> CodexBarConfig? {
        try self.loadSnapshot().config
    }

    package func loadSnapshot() throws -> (config: CodexBarConfig?, data: Data?) {
        guard let data = try self.readData() else { return (nil, nil) }
        guard !data.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D }) else { return (nil, data) }
        do {
            return try (CodexBarConfig.decode(from: data).normalized(), data)
        } catch {
            throw CodexBarConfigStoreError.decodeFailed(error.localizedDescription)
        }
    }

    private func readData() throws -> Data? {
        guard self.fileManager.fileExists(atPath: self.fileURL.path) else { return nil }
        return try Data(contentsOf: self.fileURL)
    }

    public func save(_ config: CodexBarConfig) throws {
        try self.saveEncodedData(self.encodedData(for: config))
    }

    /// Compare and publish under the same interprocess lock used by app saves.
    @discardableResult
    package func save(_ config: CodexBarConfig, ifUnchanged baseline: Data?) throws -> Data {
        let data = try self.encodedData(for: config)
        try self.saveEncodedData(data, ifUnchanged: baseline)
        return data
    }

    package func saveEncodedData(_ data: Data, ifUnchanged baseline: Data?) throws {
        try self.saveEncodedData(data) {
            guard try self.readData() == baseline else {
                throw CodexBarConfigStoreError.configChanged
            }
        }
    }

    public func encodedData(for config: CodexBarConfig) throws -> Data {
        do {
            return try config.normalized().encodedData()
        } catch {
            throw CodexBarConfigStoreError.encodeFailed(error.localizedDescription)
        }
    }

    public func saveEncodedData(_ data: Data) throws {
        try self.saveEncodedData(data, beforePublish: {})
    }

    /// App writers can revalidate a snapshot after staging, while still holding the file lock.
    package func saveEncodedData(_ data: Data, beforePublish: @escaping () throws -> Void) throws {
        try PrivateFileWriteLock.withLock(for: self.fileURL, fileManager: self.fileManager) {
            try CredentialFileWriter.writePrivate(data, to: self.fileURL) { _ in
                try beforePublish()
            }
        }
    }

    /// Best-effort refreshes must compare and publish under the same lock as ordinary config writes.
    /// Skip contention rather than delaying an interactive writer or publishing a stale credential.
    package func updateIfAvailable(_ update: (inout CodexBarConfig) throws -> Bool) throws {
        try PrivateFileWriteLock.withLock(for: self.fileURL, fileManager: self.fileManager, wait: false) {
            guard var config = try self.load(), try update(&config) else { return }
            try CredentialFileWriter.writePrivate(self.encodedData(for: config), to: self.fileURL)
        }
    }

    public static func defaultURL(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default) -> URL
    {
        if let override = environment[pathEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty
        {
            let expanded = (override as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded)
        }

        if let xdgConfigHome = environment[xdgConfigHomeEnvironmentKey]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !xdgConfigHome.isEmpty
        {
            let expanded = (xdgConfigHome as NSString).expandingTildeInPath
            if (expanded as NSString).isAbsolutePath {
                return URL(fileURLWithPath: expanded, isDirectory: true)
                    .appendingPathComponent("codexbar", isDirectory: true)
                    .appendingPathComponent("config.json")
            }
        }

        let xdgDefault = home
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("codexbar", isDirectory: true)
            .appendingPathComponent("config.json")
        if fileManager.fileExists(atPath: xdgDefault.path) {
            return xdgDefault
        }

        let legacy = home
            .appendingPathComponent(".codexbar", isDirectory: true)
            .appendingPathComponent("config.json")
        if fileManager.fileExists(atPath: legacy.path) {
            return legacy
        }

        return xdgDefault
    }
}

/// Serializes compare-and-replace across processes without locking the inode replaced by rename.
enum PrivateFileWriteLock {
    static func withLock(
        for fileURL: URL,
        fileManager: FileManager = .default,
        wait: Bool = true,
        timeout: TimeInterval? = nil,
        checkCancellation: (() throws -> Void)? = nil,
        _ body: () throws -> Void) throws
    {
        try checkCancellation?()
        try fileManager.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        // Keep this inode: unlinking the lock could give simultaneous writers different locks.
        let descriptor = open(
            fileURL.appendingPathExtension("lock").path,
            O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK,
            0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0,
              metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), metadata.st_uid == geteuid()
        else { throw POSIXError(.EINVAL) }
        let useNonBlocking = !wait || checkCancellation != nil || timeout != nil
        let deadline = timeout.map { ProcessInfo.processInfo.systemUptime + max(0, $0) }
        while flock(descriptor, LOCK_EX | (useNonBlocking ? LOCK_NB : 0)) != 0 {
            if errno == EINTR {
                try checkCancellation?()
                continue
            }
            if errno == EWOULDBLOCK || errno == EAGAIN {
                if !wait { return }
                if let deadline {
                    try checkCancellation?()
                    let remaining = deadline - ProcessInfo.processInfo.systemUptime
                    guard remaining > 0 else { throw POSIXError(.ETIMEDOUT) }
                    Thread.sleep(forTimeInterval: min(0.01, remaining))
                    continue
                }
                if let checkCancellation {
                    try checkCancellation()
                    Thread.sleep(forTimeInterval: 0.01)
                    continue
                }
            }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        try checkCancellation?()
        try body()
    }
}
