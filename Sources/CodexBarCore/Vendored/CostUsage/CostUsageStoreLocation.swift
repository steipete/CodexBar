#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
#if os(macOS)
import SQLite3
#endif

/// A compressed rollout's last parsed usage can exist only in this database.
/// Keep it out of purgeable storage on macOS, including the dashboard's account stores.
package struct CostUsageStoreLocation: Sendable {
    static let filename = "cost-usage.sqlite"
    let databaseURL: URL
    let cacheURL: URL

    var cacheRoot: URL {
        self.cacheURL.deletingLastPathComponent().deletingLastPathComponent()
    }

    init(cacheRoot: URL?, fileManager: FileManager = .default) {
        let defaultRoot = Self.defaultCacheRoot(fileManager)
        let root = cacheRoot ?? defaultRoot
        self.cacheURL = Self.directory(root).appendingPathComponent(Self.filename)
        #if os(macOS)
        if let support = Self.supportDirectory(fileManager) {
            if root.standardizedFileURL.path == defaultRoot.standardizedFileURL.path {
                self.databaseURL = support.appendingPathComponent(Self.filename)
                return
            }
            let accounts = Self.directory(defaultRoot).appendingPathComponent("accounts", isDirectory: true)
            let normalized = root.standardizedFileURL
            if normalized.deletingLastPathComponent().path == accounts.standardizedFileURL.path {
                let accountRoot = support.appendingPathComponent("accounts", isDirectory: true)
                    .appendingPathComponent(normalized.lastPathComponent, isDirectory: true)
                self.databaseURL = Self.directory(accountRoot).appendingPathComponent(Self.filename)
                return
            }
        }
        #endif
        self.databaseURL = self.cacheURL
    }

    private static func defaultCacheRoot(_ fileManager: FileManager) -> URL {
        fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("CodexBar", isDirectory: true)
    }

    private static func directory(_ root: URL) -> URL {
        root.appendingPathComponent("cost-usage", isDirectory: true)
    }

    private static func supportDirectory(_ fileManager: FileManager) -> URL? {
        #if os(macOS)
        if let root = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return self.directory(root.appendingPathComponent("CodexBar", isDirectory: true))
        }
        #endif
        return nil
    }

    package static func cacheDirectory(fileManager: FileManager) -> URL {
        self.directory(self.defaultCacheRoot(fileManager))
    }

    /// Clear the old location first so the next open cannot restore explicitly cleared usage.
    @discardableResult
    package static func clear(fileManager: FileManager) throws -> Bool {
        var cleared = false
        let directories = [self.cacheDirectory(fileManager: fileManager), self.supportDirectory(fileManager)]
        for case let url? in directories {
            do {
                try fileManager.removeItem(at: url)
                cleared = true
            } catch CocoaError.fileNoSuchFile {
                continue
            }
        }
        return cleared
    }

    /// Never replace a destination link. Follow source links just as SQLite did before migration.
    /// Only ENOENT means absent.
    static func fileType(at url: URL, followLinks: Bool = false) throws -> FileAttributeType? {
        var info = stat()
        let result = followLinks ? stat(url.path, &info) : lstat(url.path, &info)
        guard result == 0 else {
            let error = errno
            if error == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return .typeRegular
        case S_IFLNK: return .typeSymbolicLink
        case S_IFDIR: return .typeDirectory
        default: return .typeUnknown
        }
    }

    #if os(macOS)
    func importLegacyStoreIfNeeded(
        fileManager fm: FileManager = .default,
        availableCapacity: (URL) -> Int64? = Self.availableCapacity) throws
    {
        guard self.databaseURL != self.cacheURL else { return }
        let directory = self.databaseURL.deletingLastPathComponent()
        Self.removeAbandonedImports(in: directory, fileManager: fm)
        guard try Self.fileType(at: self.databaseURL) == nil,
              let source = try Self.fileType(at: self.cacheURL) else { return }
        if source == .typeSymbolicLink {
            // An offline target must not be masked by creating an empty replacement.
            guard try Self.fileType(at: self.cacheURL, followLinks: true) == .typeRegular else {
                throw CocoaError(.fileReadUnknown)
            }
        } else if source != .typeRegular {
            return
        }

        // The snapshot is a full copy. Retry on a later open rather than fill the disk.
        if let available = availableCapacity(directory),
           available < Self.legacyBytes(at: self.cacheURL) + Self.importHeadroomBytes
        {
            throw CocoaError(.fileWriteOutOfSpace)
        }

        // A live app can still have committed rows in the WAL. Publish a complete snapshot
        // with an exclusive link so a concurrent first launch never replaces the winner.
        let staging = directory
            .appendingPathComponent(Self.importPrefix + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let snapshot = staging.appendingPathComponent(Self.filename)
        guard try self.snapshot(to: snapshot) else { return }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: snapshot.path)
        do {
            try fm.linkItem(at: snapshot, to: self.databaseURL)
        } catch CocoaError.fileWriteFileExists {
            // Another first launch published its snapshot first.
        }
        guard (try? Self.fileType(at: self.databaseURL)) == .typeRegular else {
            CostUsageStore.log.debug("Skipping legacy ledger cleanup without a regular destination")
            return
        }

        // unlink never follows a database link or recursively removes a directory.
        let suffixes = source == .typeSymbolicLink ? [""] : ["", "-wal", "-shm"]
        for suffix in suffixes {
            guard unlink(self.cacheURL.path + suffix) != 0 else { continue }
            let code = errno
            if code != ENOENT {
                CostUsageStore.log.debug("Could not remove legacy \(Self.filename)\(suffix) (errno \(code))")
            }
            // Keep the WAL with the original if the database could not be removed.
            if suffix.isEmpty { break }
        }
    }

    static let importPrefix = ".import-"
    static let importHeadroomBytes: Int64 = 256 * 1024 * 1024
    /// A running import keeps writing its snapshot, so an untouched staging folder belongs to an import that died.
    static let abandonedImportAge: TimeInterval = 60 * 60

    static func availableCapacity(_ url: URL) -> Int64? {
        try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }

    private static func legacyBytes(at url: URL) -> Int64 {
        ["", "-wal"].reduce(0) { total, suffix in
            var info = stat()
            guard stat(url.path + suffix, &info) == 0 else { return total }
            return total + Int64(info.st_size)
        }
    }

    static func removeAbandonedImports(in directory: URL, fileManager fm: FileManager, now: Date = Date()) {
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix(self.importPrefix) {
            guard (try? self.fileType(at: entry)) == .typeDirectory else { continue }
            let contents = (try? fm.contentsOfDirectory(
                at: entry,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [])) ?? []
            let modified = ([entry] + contents).compactMap {
                try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            guard let latest = modified.max(), now.timeIntervalSince(latest) > self.abandonedImportAge else {
                continue
            }
            try? fm.removeItem(at: entry)
        }
    }

    private func snapshot(to url: URL) throws -> Bool {
        var source: OpaquePointer?
        var destination: OpaquePointer?
        defer {
            if let source { sqlite3_close_v2(source) }
            if let destination { sqlite3_close_v2(destination) }
        }
        // SQLite may have to recreate the WAL and shared-memory files after a clean shutdown.
        // Open the existing source without CREATE. Only the destination receives backup writes.
        guard sqlite3_open_v2(self.cacheURL.path, &source, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              // Another process can hold the lock for a moment while it closes or checkpoints.
              sqlite3_busy_timeout(source, 2000) == SQLITE_OK,
              sqlite3_open_v2(url.path, &destination, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let backup = sqlite3_backup_init(destination, "main", source, "main")
        else { throw CocoaError(.fileReadUnknown) }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        // An invalid legacy cache is disposable. Leave it intact and let the store initialize
        // a fresh database. Retry I/O and contention errors on the next open instead.
        if result == SQLITE_NOTADB || result == SQLITE_CORRUPT { return false }
        guard result == SQLITE_DONE, finish == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        return true
    }
    #endif
}
