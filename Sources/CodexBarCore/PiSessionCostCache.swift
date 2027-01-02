import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

enum PiSessionCostCacheIO {
    /// Artifact schema version. Pricing changes are tracked separately by `pricingKey`.
    /// v11 packs the replies, which requires one full reparse. Releases up to 0.88.3 keep using their v10 file.
    static let artifactVersion = 11

    private static func defaultCacheRoot() -> URL {
        let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return root.appendingPathComponent("CodexBar", isDirectory: true)
    }

    static func cacheFileURL(cacheRoot: URL? = nil, version: Int = Self.artifactVersion) -> URL {
        let root = cacheRoot ?? self.defaultCacheRoot()
        return root
            .appendingPathComponent("cost-usage", isDirectory: true)
            .appendingPathComponent("pi-sessions-v\(version).json", isDirectory: false)
    }

    static func load(cacheRoot: URL? = nil) -> PiSessionCostCache {
        let url = self.cacheFileURL(cacheRoot: cacheRoot)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PiSessionCostCache.self, from: data),
              decoded.version == Self.artifactVersion
        else {
            return self.scopeOfReleasedCache(cacheRoot: cacheRoot)
        }
        return decoded
    }

    /// Only the last cache still knows the session folders of processes that have ended.
    private static func scopeOfReleasedCache(cacheRoot: URL?) -> PiSessionCostCache {
        struct Scope: Decodable {
            let timeZoneIdentifier: String?
            let sessionRootsFingerprint: String?
        }
        var cache = PiSessionCostCache()
        if let data = try? Data(contentsOf: self.cacheFileURL(cacheRoot: cacheRoot, version: 10)),
           let scope = try? JSONDecoder().decode(Scope.self, from: data)
        {
            cache.timeZoneIdentifier = scope.timeZoneIdentifier
            cache.sessionRootsFingerprint = scope.sessionRootsFingerprint
        }
        return cache
    }

    @discardableResult
    static func save(
        cache: PiSessionCostCache,
        cacheRoot: URL? = nil,
        calendar: Calendar = .current) -> Bool
    {
        var cache = cache
        cache.timeZoneIdentifier = calendar.timeZone.identifier
        let completeURL = self.cacheFileURL(cacheRoot: cacheRoot)
        var saved = false
        try? PrivateFileWriteLock.withLock(
            for: self.unfinishedScanURL(cacheRoot: cacheRoot),
            timeout: self.lockTimeout)
        {
            saved = self.write(cache, to: completeURL)
        }
        return saved
    }

    enum RevalidationOutcome: Equatable {
        case valid
        case revalidationFailed(rejectedPaths: Set<String>)
        case validationUnavailable
        case cancelled
    }

    enum CompleteSaveOutcome: Equatable {
        case saved
        case revalidationFailed(rejectedPaths: Set<String>)
        case validationUnavailable
        case lockTimedOut
        case cancelled
        case writeFailed
    }

    static let defaultLockTimeout: TimeInterval = 2.0
    @TaskLocal static var lockTimeoutForTesting: TimeInterval?

    private static var lockTimeout: TimeInterval {
        self.lockTimeoutForTesting ?? self.defaultLockTimeout
    }

    @TaskLocal static var beforeCompleteSaveLockForTesting: (@Sendable () -> Void)?
    @TaskLocal static var afterCompleteSaveBeforePruneForTesting: (@Sendable () -> Void)?
    @TaskLocal static var contentSHA256ObserverForTesting: (@Sendable (String) -> Void)?

    struct UnfinishedFileEntry: Codable, Equatable {
        var usage: PiSessionFileUsage
        var contentSHA256: String
        var hasCrossDayDuplicateEntryID: Bool
        var scannedSinceKey: String?
        var scannedUntilKey: String?

        init(
            usage: PiSessionFileUsage,
            contentSHA256: String,
            hasCrossDayDuplicateEntryID: Bool = false,
            scannedSinceKey: String? = nil,
            scannedUntilKey: String? = nil)
        {
            self.usage = usage
            self.contentSHA256 = contentSHA256
            self.hasCrossDayDuplicateEntryID = hasCrossDayDuplicateEntryID
            self.scannedSinceKey = scannedSinceKey
            self.scannedUntilKey = scannedUntilKey
        }

        private enum CodingKeys: String, CodingKey {
            case usage
            case contentSHA256
            case hasCrossDayDuplicateEntryID
            case scannedSinceKey
            case scannedUntilKey
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.usage = try container.decode(PiSessionFileUsage.self, forKey: .usage)
            self.contentSHA256 = try container.decode(String.self, forKey: .contentSHA256)
            self.hasCrossDayDuplicateEntryID = try container.decodeIfPresent(
                Bool.self, forKey: .hasCrossDayDuplicateEntryID) ?? false
            self.scannedSinceKey = try container.decodeIfPresent(String.self, forKey: .scannedSinceKey)
            self.scannedUntilKey = try container.decodeIfPresent(String.self, forKey: .scannedUntilKey)
        }
    }

    /// Files parsed by scans that did not finish (for example because a retained session folder is missing or a
    /// transcript is damaged). The main cache holds only complete scans, so these live beside it and remain valid
    /// only for one pricing key and time zone.
    private struct UnfinishedScan: Codable {
        var version: Int
        var pricingKey: String
        var timeZoneIdentifier: String
        var files: [String: UnfinishedFileEntry]
    }

    struct ParsedContentHasher {
        private var hasher = SHA256()

        mutating func update(line: CostUsageJsonl.Line) {
            guard !line.bytes.isEmpty else { return }
            self.hasher.update(data: line.bytes)
            var separator: UInt8 = 0x0A
            withUnsafeBytes(of: &separator) { self.hasher.update(bufferPointer: $0) }
        }

        func finalizeHex() -> String {
            self.hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
    }

    static func fileContentSHA256(
        atPath path: String,
        maxLineBytes: Int = PiSessionCostScanner.maxLineBytes,
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) throws -> String?
    {
        try checkCancellation?()
        self.contentSHA256ObserverForTesting?(path)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let expectedSize = (attrs[.size] as? NSNumber)?.int64Value,
              expectedSize >= 0
        else { return nil }
        var hasher = ParsedContentHasher()
        var sawTruncatedLine = false
        let committedOffset: Int64
        do {
            committedOffset = try CostUsageJsonl.scan(
                fileURL: URL(fileURLWithPath: path),
                offset: 0,
                maxLineBytes: maxLineBytes,
                prefixBytes: maxLineBytes,
                checkCancellation: checkCancellation,
                onLine: { line in
                    if line.wasTruncated {
                        sawTruncatedLine = true
                        return
                    }
                    hasher.update(line: line)
                })
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        guard !sawTruncatedLine, committedOffset == expectedSize else { return nil }
        return hasher.finalizeHex()
    }

    static func unfinishedScanURL(cacheRoot: URL? = nil) -> URL {
        self.cacheFileURL(cacheRoot: cacheRoot)
            .deletingLastPathComponent()
            .appendingPathComponent("pi-sessions-v\(self.artifactVersion)-unfinished.json", isDirectory: false)
    }

    static func loadUnfinishedEntries(
        pricingKey: String,
        cacheRoot: URL? = nil,
        calendar: Calendar = .current) -> [String: UnfinishedFileEntry]
    {
        self.decodeUnfinishedEntries(
            from: self.unfinishedScanURL(cacheRoot: cacheRoot),
            pricingKey: pricingKey,
            timeZoneIdentifier: calendar.timeZone.identifier)
    }

    static func loadUnfinishedFiles(
        pricingKey: String,
        cacheRoot: URL? = nil,
        calendar: Calendar = .current) -> [String: PiSessionFileUsage]
    {
        self.loadUnfinishedEntries(pricingKey: pricingKey, cacheRoot: cacheRoot, calendar: calendar)
            .mapValues(\.usage)
    }

    private static func completeCacheCovers(
        _ completeCache: PiSessionCostCache,
        path: String,
        entry: UnfinishedFileEntry) -> Bool
    {
        guard let completed = completeCache.files[path],
              completed.matchesSnapshot(of: entry.usage),
              completed.coversParsedContent(of: entry.usage)
        else { return false }
        if entry.hasCrossDayDuplicateEntryID {
            return completeCache.scanSinceKey == entry.scannedSinceKey
                && completeCache.scanUntilKey == entry.scannedUntilKey
        }
        return true
    }

    // swiftlint:disable:next function_parameter_count
    private static func revalidateReusedUnfinishedLocked(
        reusedUnfinished: [String: UnfinishedFileEntry],
        existingScan: UnfinishedScan?,
        hasMatchingHeader: Bool,
        pricingKey: String,
        cacheRoot: URL?,
        timeZoneIdentifier: String,
        unfinishedURL: URL,
        fileMatchesCurrentDisk: (String, PiSessionFileUsage) -> Bool,
        currentDiskContentSHA256: (String, CostUsageScanner.CancellationCheck?) throws -> String?,
        checkCancellation: CostUsageScanner.CancellationCheck?) throws -> Set<String>
    {
        let diskUnfinishedFiles = hasMatchingHeader ? (existingScan?.files ?? [:]) : [:]
        let diskComplete = self.loadCompatibleCompleteCache(
            cacheRoot: cacheRoot,
            pricingKey: pricingKey,
            timeZoneIdentifier: timeZoneIdentifier)
        var rejected: [String: UnfinishedFileEntry] = [:]
        for (path, borrowed) in reusedUnfinished {
            try checkCancellation?()
            let backedByUnfinished = diskUnfinishedFiles[path].map {
                $0.contentSHA256 == borrowed.contentSHA256
                    && $0.usage.matchesSnapshot(of: borrowed.usage)
            } ?? false
            let backedByComplete = diskComplete.map {
                self.completeCacheCovers($0, path: path, entry: borrowed)
            } ?? false
            guard backedByUnfinished || backedByComplete,
                  fileMatchesCurrentDisk(path, borrowed.usage),
                  try currentDiskContentSHA256(path, checkCancellation) == borrowed.contentSHA256
            else {
                rejected[path] = borrowed
                continue
            }
        }
        guard !rejected.isEmpty else { return [] }
        try checkCancellation?()
        if hasMatchingHeader, let existingFiles = existingScan?.files {
            var cleaned = existingFiles
            var removedAny = false
            for (path, borrowed) in rejected {
                guard let diskEntry = cleaned[path],
                      diskEntry.contentSHA256 == borrowed.contentSHA256,
                      diskEntry.usage.matchesSnapshot(of: borrowed.usage)
                else { continue }
                cleaned.removeValue(forKey: path)
                removedAny = true
            }
            if removedAny {
                if cleaned.isEmpty {
                    self.removeAuxiliaryFileOnly(at: unfinishedURL)
                } else {
                    self.write(
                        UnfinishedScan(
                            version: Self.artifactVersion,
                            pricingKey: pricingKey,
                            timeZoneIdentifier: timeZoneIdentifier,
                            files: cleaned),
                        to: unfinishedURL)
                }
            }
        }
        return Set(rejected.keys)
    }

    static func revalidateReusedUnfinished(
        reusedUnfinished: [String: UnfinishedFileEntry],
        pricingKey: String,
        cacheRoot: URL? = nil,
        calendar: Calendar = .current,
        fileMatchesCurrentDisk: (String, PiSessionFileUsage) -> Bool = { path, _ in
            FileManager.default.fileExists(atPath: path)
        },
        currentDiskContentSHA256: (String, CostUsageScanner.CancellationCheck?) throws -> String? = {
            try Self.fileContentSHA256(atPath: $0, checkCancellation: $1)
        },
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) -> RevalidationOutcome
    {
        guard !reusedUnfinished.isEmpty else { return .valid }
        let timeZoneIdentifier = calendar.timeZone.identifier
        let unfinishedURL = self.unfinishedScanURL(cacheRoot: cacheRoot)
        var outcome: RevalidationOutcome = .validationUnavailable
        do {
            try PrivateFileWriteLock.withLock(
                for: unfinishedURL,
                timeout: self.lockTimeout,
                checkCancellation: checkCancellation)
            {
                let existingScan = self.decodeUnfinishedScan(from: unfinishedURL)
                let hasMatchingHeader = existingScan.map {
                    $0.version == Self.artifactVersion
                        && $0.pricingKey == pricingKey
                        && $0.timeZoneIdentifier == timeZoneIdentifier
                } ?? false
                let rejected = try self.revalidateReusedUnfinishedLocked(
                    reusedUnfinished: reusedUnfinished,
                    existingScan: existingScan,
                    hasMatchingHeader: hasMatchingHeader,
                    pricingKey: pricingKey,
                    cacheRoot: cacheRoot,
                    timeZoneIdentifier: timeZoneIdentifier,
                    unfinishedURL: unfinishedURL,
                    fileMatchesCurrentDisk: fileMatchesCurrentDisk,
                    currentDiskContentSHA256: currentDiskContentSHA256,
                    checkCancellation: checkCancellation)
                outcome = rejected.isEmpty ? .valid : .revalidationFailed(rejectedPaths: rejected)
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .validationUnavailable
        }
        return outcome
    }

    static func saveCompleteAndPruneUnfinished(
        cache: PiSessionCostCache,
        reusedUnfinished: [String: UnfinishedFileEntry],
        pricingKey: String,
        cacheRoot: URL? = nil,
        calendar: Calendar = .current,
        fileMatchesCurrentDisk: (String, PiSessionFileUsage) -> Bool = { path, _ in
            FileManager.default.fileExists(atPath: path)
        },
        currentDiskContentSHA256: (String, CostUsageScanner.CancellationCheck?) throws -> String? = {
            try Self.fileContentSHA256(atPath: $0, checkCancellation: $1)
        },
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) -> CompleteSaveOutcome
    {
        var cache = cache
        let timeZoneIdentifier = calendar.timeZone.identifier
        cache.timeZoneIdentifier = timeZoneIdentifier
        let completeURL = self.cacheFileURL(cacheRoot: cacheRoot)
        let unfinishedURL = self.unfinishedScanURL(cacheRoot: cacheRoot)

        Self.beforeCompleteSaveLockForTesting?()

        var outcome: CompleteSaveOutcome = .writeFailed
        do {
            try PrivateFileWriteLock.withLock(
                for: unfinishedURL,
                timeout: self.lockTimeout,
                checkCancellation: checkCancellation)
            {
                let existingScan = self.decodeUnfinishedScan(from: unfinishedURL)
                let hasDifferentContext = existingScan.map {
                    $0.version == Self.artifactVersion
                        && ($0.pricingKey != pricingKey || $0.timeZoneIdentifier != timeZoneIdentifier)
                } ?? false
                let hasMatchingHeader = existingScan.map {
                    $0.version == Self.artifactVersion
                        && $0.pricingKey == pricingKey
                        && $0.timeZoneIdentifier == timeZoneIdentifier
                } ?? false

                if !reusedUnfinished.isEmpty {
                    let rejected = try self.revalidateReusedUnfinishedLocked(
                        reusedUnfinished: reusedUnfinished,
                        existingScan: existingScan,
                        hasMatchingHeader: hasMatchingHeader,
                        pricingKey: pricingKey,
                        cacheRoot: cacheRoot,
                        timeZoneIdentifier: timeZoneIdentifier,
                        unfinishedURL: unfinishedURL,
                        fileMatchesCurrentDisk: fileMatchesCurrentDisk,
                        currentDiskContentSHA256: currentDiskContentSHA256,
                        checkCancellation: checkCancellation)
                    if !rejected.isEmpty {
                        outcome = .revalidationFailed(rejectedPaths: rejected)
                        return
                    }
                }

                try checkCancellation?()
                guard self.write(cache, to: completeURL) else {
                    outcome = .writeFailed
                    return
                }
                Self.afterCompleteSaveBeforePruneForTesting?()

                if !hasDifferentContext, FileManager.default.fileExists(atPath: unfinishedURL.path) {
                    if hasMatchingHeader, let existingFiles = existingScan?.files {
                        let pruned = existingFiles.filter { path, entry in
                            guard entry.usage.isFullyParsed else { return false }
                            if self.completeCacheCovers(cache, path: path, entry: entry) {
                                return false
                            }
                            guard fileMatchesCurrentDisk(path, entry.usage) else { return false }
                            // On same-metadata disagreement, prune the unfinished entry only when
                            // current disk bytes prove it stale; keep it on cancel or read failure.
                            if let completed = cache.files[path],
                               completed.matchesSnapshot(of: entry.usage),
                               completed.skippedDays.covers(entry.usage.skippedDays)
                            {
                                let diskDigest = (try? currentDiskContentSHA256(path, checkCancellation))
                                    .flatMap(\.self)
                                if let diskDigest, diskDigest != entry.contentSHA256 {
                                    return false
                                }
                            }
                            return true
                        }
                        if pruned.isEmpty {
                            self.removeAuxiliaryFileOnly(at: unfinishedURL)
                        } else if pruned != existingFiles {
                            self.write(
                                UnfinishedScan(
                                    version: Self.artifactVersion,
                                    pricingKey: pricingKey,
                                    timeZoneIdentifier: timeZoneIdentifier,
                                    files: pruned),
                                to: unfinishedURL)
                        }
                    } else {
                        self.removeAuxiliaryFileOnly(at: unfinishedURL)
                    }
                }

                outcome = .saved
            }
        } catch is CancellationError {
            return .cancelled
        } catch let error as POSIXError where error.code == .ETIMEDOUT {
            return .lockTimedOut
        } catch {
            return reusedUnfinished.isEmpty ? .writeFailed : .validationUnavailable
        }
        return outcome
    }

    static func updateUnfinishedFiles(
        newlyParsed: [String: UnfinishedFileEntry],
        invalidatedPaths: Set<String> = [],
        pricingKey: String,
        cacheRoot: URL? = nil,
        calendar: Calendar = .current,
        fileMatchesCurrentDisk: (String, PiSessionFileUsage) -> Bool = { path, _ in
            FileManager.default.fileExists(atPath: path)
        },
        currentDiskContentSHA256: (String, CostUsageScanner.CancellationCheck?) throws -> String? = {
            try Self.fileContentSHA256(atPath: $0, checkCancellation: $1)
        },
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) throws
    {
        let url = self.unfinishedScanURL(cacheRoot: cacheRoot)
        let auxiliaryExists = FileManager.default.fileExists(atPath: url.path)
        let validIncoming = newlyParsed.filter(\.value.usage.isFullyParsed)
        guard !validIncoming.isEmpty || (!invalidatedPaths.isEmpty && auxiliaryExists) else { return }

        let timeZoneIdentifier = calendar.timeZone.identifier
        // Serialize read-merge-write across both in-process tasks and separate processes
        // so concurrent Claude/Codex refreshes cannot overwrite each other's reusable entries.
        do {
            try PrivateFileWriteLock.withLock(
                for: url,
                timeout: self.lockTimeout,
                checkCancellation: checkCancellation)
            {
                let existingScan = self.decodeUnfinishedScan(from: url)
                let hasDifferentContext = existingScan.map {
                    $0.version == Self.artifactVersion
                        && ($0.pricingKey != pricingKey || $0.timeZoneIdentifier != timeZoneIdentifier)
                } ?? false
                // Never let an invalidation from a stale pricing/timezone context
                // delete or overwrite a valid unfinished cache belonging to another context.
                if hasDifferentContext, validIncoming.isEmpty {
                    return
                }
                let hasMatchingHeader = existingScan.map {
                    $0.version == Self.artifactVersion
                        && $0.pricingKey == pricingKey
                        && $0.timeZoneIdentifier == timeZoneIdentifier
                } ?? false
                var merged = hasMatchingHeader
                    ? (existingScan?.files.filter(\.value.usage.isFullyParsed) ?? [:])
                    : [:]

                var diskSHA256ByPath: [String: String?] = [:]
                func diskSHA256(for path: String) throws -> String? {
                    if let cached = diskSHA256ByPath[path] {
                        return cached
                    }
                    try checkCancellation?()
                    let digest = try currentDiskContentSHA256(path, checkCancellation)
                    diskSHA256ByPath[path] = digest
                    return digest
                }
                func entryMatchesCurrentDisk(_ path: String, _ entry: UnfinishedFileEntry) throws -> Bool {
                    guard fileMatchesCurrentDisk(path, entry.usage) else { return false }
                    return try diskSHA256(for: path) == entry.contentSHA256
                }

                for path in invalidatedPaths {
                    try checkCancellation?()
                    guard let existing = merged[path] else { continue }
                    if try !entryMatchesCurrentDisk(path, existing) {
                        merged.removeValue(forKey: path)
                    }
                }

                for (path, incoming) in validIncoming {
                    try checkCancellation?()
                    guard try entryMatchesCurrentDisk(path, incoming) else {
                        if let existing = merged[path], try !entryMatchesCurrentDisk(path, existing) {
                            merged.removeValue(forKey: path)
                        }
                        continue
                    }
                    // Preserve wider window coverage only when both rows describe the exact same parsed revision
                    // and the existing row does not have cross-day duplicate entry IDs that require an exact window.
                    if let existing = merged[path],
                       !existing.hasCrossDayDuplicateEntryID,
                       existing.contentSHA256 == incoming.contentSHA256,
                       existing.usage.matchesSnapshot(of: incoming.usage),
                       existing.usage.skippedDays.covers(incoming.usage.skippedDays),
                       !incoming.usage.skippedDays.covers(existing.usage.skippedDays)
                    {
                        continue
                    }
                    merged[path] = incoming
                }

                merged = merged.filter { path, entry in
                    fileMatchesCurrentDisk(path, entry.usage)
                }

                try checkCancellation?()
                if merged.isEmpty {
                    if !hasDifferentContext,
                       existingScan != nil || FileManager.default.fileExists(atPath: url.path)
                    {
                        self.removeAuxiliaryFileOnly(at: url)
                    }
                    return
                }
                if hasMatchingHeader, merged == existingScan?.files {
                    return
                }
                self.write(
                    UnfinishedScan(
                        version: Self.artifactVersion,
                        pricingKey: pricingKey,
                        timeZoneIdentifier: timeZoneIdentifier,
                        files: merged),
                    to: url)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // Best-effort auxiliary cache persistence when the lock cannot be opened.
        }
    }

    private static func loadCompatibleCompleteCache(
        cacheRoot: URL?,
        pricingKey: String,
        timeZoneIdentifier: String) -> PiSessionCostCache?
    {
        let completeURL = self.cacheFileURL(cacheRoot: cacheRoot)
        guard let data = try? Data(contentsOf: completeURL),
              let cache = try? JSONDecoder().decode(PiSessionCostCache.self, from: data),
              cache.version == Self.artifactVersion,
              cache.pricingKey == pricingKey,
              cache.timeZoneIdentifier == timeZoneIdentifier
        else { return nil }
        return cache
    }

    private static func isDirectory(at url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func removeAuxiliaryFileOnly(at url: URL) {
        _ = unlink(url.path)
    }

    private static func decodeUnfinishedScan(from url: URL) -> UnfinishedScan? {
        guard !self.isDirectory(at: url),
              let data = try? Data(contentsOf: url),
              let scan = try? JSONDecoder().decode(UnfinishedScan.self, from: data)
        else { return nil }
        return scan
    }

    private static func decodeUnfinishedEntries(
        from url: URL,
        pricingKey: String,
        timeZoneIdentifier: String) -> [String: UnfinishedFileEntry]
    {
        guard let scan = self.decodeUnfinishedScan(from: url),
              scan.version == Self.artifactVersion,
              scan.pricingKey == pricingKey,
              scan.timeZoneIdentifier == timeZoneIdentifier
        else { return [:] }
        return scan.files.filter(\.value.usage.isFullyParsed)
    }

    @discardableResult
    private static func write(_ artifact: some Encodable, to url: URL) -> Bool {
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard !self.isDirectory(at: url) else { return false }
            let data = try JSONEncoder().encode(artifact)
            // Write at the final path: FileManager replacement can lose the destination on Linux.
            try data.write(to: url, options: [.atomic])
            return true
        } catch {
            return false
        }
    }
}

struct PiSessionCostCache: Codable {
    var version: Int
    var lastScanUnixMs: Int64 = 0
    var scanSinceKey: String?
    var scanUntilKey: String?
    var timeZoneIdentifier: String?
    var pricingKey: String?
    var sessionRootsFingerprint: String?
    var daysByProvider: [String: [String: [String: PiPackedUsage]]] = [:]
    /// Deduped usage per session key; written only by the rebuild that writes `daysByProvider`.
    var sessions: [String: PiSessionUsage] = [:]
    var files: [String: PiSessionFileUsage] = [:]

    init(version: Int = PiSessionCostCacheIO.artifactVersion) {
        self.version = version
    }
}

struct PiSessionUsage: Codable, Equatable {
    var projectPath: String?
    /// Pi `--…--` project folder name, kept only when the header has no usable `cwd`.
    var projectSlug: String?
    var title: String?
    var lastActivityUnixMs: Int64
    var contributions: [String: [String: [String: PiPackedUsage]]]
}

/// The replies of a file that a scan left out, as the days closest to its period. A later scan has to read the file
/// again only if its period reaches one of them.
struct PiSkippedDays: Codable, Equatable {
    var lastBefore: String?
    var firstAfter: String?

    mutating func skip(_ day: String, outside range: CostUsageScanner.CostUsageDayRange) {
        if day < range.scanSinceKey {
            self.lastBefore = max(self.lastBefore ?? day, day)
        } else {
            self.firstAfter = min(self.firstAfter ?? day, day)
        }
    }

    func isReached(by range: CostUsageScanner.CostUsageDayRange) -> Bool {
        if let lastBefore, lastBefore >= range.scanSinceKey { return true }
        if let firstAfter, firstAfter <= range.scanUntilKey { return true }
        return false
    }

    func excludes(_ day: String) -> Bool {
        (self.lastBefore.map { day <= $0 } ?? false)
            || (self.firstAfter.map { day >= $0 } ?? false)
    }

    /// Returns whether every day covered by `other` is also covered by `self`.
    func covers(_ other: PiSkippedDays) -> Bool {
        let coversBefore = switch (self.lastBefore, other.lastBefore) {
        case (nil, _): true
        case let (lhs?, rhs?): lhs <= rhs
        case (_?, nil): false
        }
        let coversAfter = switch (self.firstAfter, other.firstAfter) {
        case (nil, _): true
        case let (lhs?, rhs?): lhs >= rhs
        case (_?, nil): false
        }
        return coversBefore && coversAfter
    }
}

struct PiSessionFileUsage: Codable, Equatable {
    var mtimeUnixMs: Int64
    var size: Int64
    var parsedBytes: Int64
    var fileIdentity: String
    var sessionID: String?
    var projectPath: String?
    var title: String?
    var lastModelContext: PiModelContext?
    /// Newest assistant reply in the scan window; nil when no reply has a timestamp.
    var lastAssistantUnixMs: Int64?
    /// What the file adds as the only one of its session.
    var contributions: [String: [String: [String: PiPackedUsage]]] = [:]
    /// The part of it without entry IDs.
    var unkeyedContributions: [String: [String: [String: PiPackedUsage]]] = [:]
    var replies = PiSessionReplies([:])
    var unsupportedAssistantDayKeys: Set<String> = []
    var hasUndatedUnsupportedAssistant = false
    var skippedDays = PiSkippedDays()

    var isFullyParsed: Bool {
        self.parsedBytes == self.size
    }

    func matchesSnapshot(of other: PiSessionFileUsage) -> Bool {
        self.fileIdentity == other.fileIdentity
            && self.mtimeUnixMs == other.mtimeUnixMs
            && self.size == other.size
    }

    func hasMatchingParsedContent(with other: PiSessionFileUsage) -> Bool {
        self.parsedBytes == other.parsedBytes
            && self.sessionID == other.sessionID
            && self.projectPath == other.projectPath
            && self.title == other.title
            && self.lastModelContext == other.lastModelContext
            && self.lastAssistantUnixMs == other.lastAssistantUnixMs
            && self.contributions == other.contributions
            && self.unkeyedContributions == other.unkeyedContributions
            && self.replies == other.replies
            && self.unsupportedAssistantDayKeys == other.unsupportedAssistantDayKeys
            && self.hasUndatedUnsupportedAssistant == other.hasUndatedUnsupportedAssistant
            && self.skippedDays == other.skippedDays
    }

    /// Returns whether `self` covers `other`'s scan window and agrees on all parsed
    /// content within the days not excluded by `other.skippedDays`.
    func coversParsedContent(of other: PiSessionFileUsage) -> Bool {
        guard self.skippedDays.covers(other.skippedDays) else { return false }
        if self.skippedDays == other.skippedDays {
            return self.hasMatchingParsedContent(with: other)
        }
        guard self.parsedBytes == other.parsedBytes,
              self.sessionID == other.sessionID,
              self.projectPath == other.projectPath,
              self.title == other.title,
              self.hasUndatedUnsupportedAssistant == other.hasUndatedUnsupportedAssistant
        else { return false }
        if other.skippedDays.firstAfter == nil,
           self.lastAssistantUnixMs != other.lastAssistantUnixMs
           || self.lastModelContext != other.lastModelContext
        {
            return false
        }
        guard Self.filterContributions(self.contributions, excluding: other.skippedDays) == other.contributions,
              Self.filterContributions(self.unkeyedContributions, excluding: other.skippedDays)
              == other.unkeyedContributions,
              self.unsupportedAssistantDayKeys.filter({ !other.skippedDays.excludes($0) })
              == other.unsupportedAssistantDayKeys,
              let selfReplies = self.replies.byEntryID(),
              let otherReplies = other.replies.byEntryID()
        else { return false }
        return selfReplies.filter { !other.skippedDays.excludes($0.value.dayKey) } == otherReplies
    }

    private static func filterContributions(
        _ contributions: [String: [String: [String: PiPackedUsage]]],
        excluding skippedDays: PiSkippedDays) -> [String: [String: [String: PiPackedUsage]]]
    {
        var filtered: [String: [String: [String: PiPackedUsage]]] = [:]
        for (provider, days) in contributions {
            let kept = days.filter { !skippedDays.excludes($0.key) }
            if !kept.isEmpty {
                filtered[provider] = kept
            }
        }
        return filtered
    }

    var requiresFullReparseOnChange: Bool {
        self.hasUndatedUnsupportedAssistant || !self.unsupportedAssistantDayKeys.isEmpty ||
            self.contributions.values.contains { days in
                days.values.contains { models in
                    models.values.contains { ($0.usageSampleCount ?? 0) > $0.costSampleCount }
                }
            }
    }
}

struct PiModelContext: Codable, Equatable {
    var providerRawValue: String
    var modelName: String
    var isUnsupportedBackend: Bool = false
}

struct PiPackedUsage: Codable, Equatable {
    var inputTokens: Int = 0
    var cacheReadTokens: Int = 0
    var cacheWriteTokens: Int = 0
    var outputTokens: Int = 0
    var totalTokens: Int = 0
    var costNanos: Int64 = 0
    var costSampleCount: Int = 0
    var usageSampleCount: Int?

    var isZero: Bool {
        self.inputTokens == 0
            && self.cacheReadTokens == 0
            && self.cacheWriteTokens == 0
            && self.outputTokens == 0
            && self.totalTokens == 0
            && self.costNanos == 0
            && self.costSampleCount == 0
            && (self.usageSampleCount ?? 0) == 0
    }
}
