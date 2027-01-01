import Crypto
import Foundation

/// Bounds cover all decoded source timestamps, including rows excluded by the current report window.
struct CostUsageClaudeDayBounds: Codable, Equatable {
    var first: String?
    var last: String?

    mutating func include(_ day: String) {
        self.first = self.first.map { min($0, day) } ?? day
        self.last = self.last.map { max($0, day) } ?? day
    }

    func isOutside(since: String, until: String) -> Bool {
        guard let first = self.first, let last = self.last else { return true }
        return last < since || first > until
    }

    func isInside(since: String, until: String) -> Bool {
        guard let first = self.first, let last = self.last else { return true }
        return first >= since && last <= until
    }
}

struct CostUsageClaudeFileStamp: Equatable, Sendable, Codable {
    struct VolumeHint: Sendable {
        let device: dev_t
        let volumeID: String
    }

    #if DEBUG
    /// Overrides `st_dev` seen by `CostUsageClaudeFileStamp` so tests can simulate a reboot-changed device number.
    @TaskLocal static var deviceOverrideForTesting: (@Sendable (dev_t) -> dev_t)?
    /// Overrides volume-ID resolution in tests (returning nil falls back to numeric `st_dev`).
    @TaskLocal static var volumeIdentityOverrideForTesting: (@Sendable (String, dev_t) -> String?)?
    #endif

    let fileID: String
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    var mtimeUnixMs: Int64 {
        self.modifiedSeconds * 1000 + self.modifiedNanoseconds / 1_000_000
    }

    static func read(at url: URL) -> Self? {
        try? self.readIfPresent(at: url)
    }

    /// Returns nil for a missing path, but throws when an existing source cannot be stat'ed.
    /// Uses persistent volume-UUID identities on Darwin when available.
    static func readIfPresent(at url: URL) throws -> Self? {
        try self.readPersistent(atPath: url.path)
    }

    /// Single-`stat` numeric `st_dev:st_ino` stamp with no `getattrlist` lookup.
    /// Used by hot Codex history/archive paths that must avoid extra syscalls and preserve existing digests.
    static func readIfPresent(atPath path: String) throws -> Self? {
        try self.status(of: path).flatMap { Self($0, path: path, usesVolumeUUID: false) }
    }

    private static func readPersistent(atPath path: String) throws -> Self? {
        try self.status(of: path).flatMap { Self($0, path: path, usesVolumeUUID: true) }
    }

    /// Like `readIfPresent(at:)`. Files hidden in Finder count as missing.
    static func readVisible(_ path: String, volumeHint: VolumeHint? = nil) throws -> Self? {
        guard let info = try self.status(of: path) else { return nil }
        #if canImport(Darwin)
        guard info.st_flags & UInt32(UF_HIDDEN) == 0 else { return nil }
        #endif
        return Self(info, path: path, usesVolumeUUID: true, volumeHint: volumeHint)
    }

    /// Resolves a root-level volume hint for regular files directly under `path`.
    ///
    /// On macOS, paths mounted on the sealed System volume (`/`, `/usr`, `/System`) share a logical `st_dev`
    /// with firmlinked Data directories (`/usr/local`, `/Users`), so hints are disabled when `statfs` reports
    /// mount point `"/"`. Non-root mounts (`/System/Volumes/Data`, `/Volumes/...`) cannot firmlink back into
    /// a different volume with the same `st_dev`, and subdirectories on a distinct mount expose a different
    /// `st_dev` that bypasses the hint automatically.
    static func volumeHint(forFolderAtPath path: String, device: dev_t) -> VolumeHint? {
        #if canImport(Darwin)
        guard !self.isMountedAtRoot(path) else { return nil }
        #endif
        let effectiveDevice = Self.effectiveDevice(device)
        return VolumeHint(
            device: effectiveDevice,
            volumeID: Self.volumeIdentity(atPath: path, device: effectiveDevice))
    }

    /// Returns true only when `path` itself is a regular file (not a symbolic link).
    /// Legacy numeric `st_dev:st_ino` migration rejects symlinks so a retargeted link to another
    /// volume with a colliding inode always reparses.
    static func isRegularNonSymlink(atPath path: String) -> Bool {
        var info = stat()
        guard path.withCString({ lstat($0, &info) }) == 0 else { return false }
        return info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
    }

    /// Matches an exact stamp, or a legacy numeric `st_dev:st_ino` stamp from before volume-UUID identities
    /// when inode, size, and nanosecond modification time are all unchanged.
    ///
    /// Note: a legacy numeric `st_dev` alone cannot prove the original volume if an entire filesystem was
    /// replaced in place at the same mount path with identical inode, size, and nanosecond mtime. Passing
    /// `path` additionally rejects symbolic links so retargeted cross-volume links always reparse.
    func matchesPersisted(_ prior: Self, atPath path: String? = nil) -> Bool {
        if self == prior { return true }
        guard self.size == prior.size,
              self.modifiedSeconds == prior.modifiedSeconds,
              self.modifiedNanoseconds == prior.modifiedNanoseconds,
              Self.isLegacyDeviceFileIDMatch(cachedFileID: prior.fileID, currentFileID: self.fileID)
        else {
            return false
        }
        if let path {
            return Self.isRegularNonSymlink(atPath: path)
        }
        return true
    }

    /// Matches a legacy numeric `st_dev:st_ino` identity against a persistent `vol-<UUID>:st_ino` identity
    /// for the same inode during migration from older caches. Never matches two distinct volume UUIDs or
    /// two distinct numeric devices.
    static func isLegacyDeviceFileIDMatch(cachedFileID: String?, currentFileID: String) -> Bool {
        guard let cachedFileID,
              let cached = splitFileID(cachedFileID),
              let current = splitFileID(currentFileID),
              Int64(cached.volume) != nil,
              current.volume.hasPrefix("vol-"),
              cached.inode == current.inode
        else {
            return false
        }
        return true
    }

    private static func splitFileID(_ fileID: String) -> (volume: Substring, inode: Substring)? {
        guard let separator = fileID.firstIndex(of: ":") else { return nil }
        let volume = fileID[..<separator]
        let inode = fileID[fileID.index(after: separator)...]
        guard !volume.isEmpty, !inode.isEmpty, !inode.contains(":") else { return nil }
        return (volume, inode)
    }

    private static func effectiveDevice(_ device: dev_t) -> dev_t {
        #if DEBUG
        return self.deviceOverrideForTesting?(device) ?? device
        #else
        return device
        #endif
    }

    static func volumeIdentity(atPath path: String, device: dev_t) -> String {
        #if DEBUG
        if let override = volumeIdentityOverrideForTesting {
            return override(path, device) ?? String(device)
        }
        #endif
        #if canImport(Darwin)
        return Self.darwinVolumeUUID(atPath: path).map { "vol-\($0)" } ?? String(device)
        #else
        return String(device)
        #endif
    }

    #if canImport(Darwin)
    private struct VolumeUUIDAttributeBuffer {
        var length: UInt32 = 0
        var uuid: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private static func isMountedAtRoot(_ path: String) -> Bool {
        var info = statfs()
        guard path.withCString({ statfs($0, &info) }) == 0 else { return true }
        let mountPoint = withUnsafeBytes(of: &info.f_mntonname) { bytes in
            String(cString: bytes.baseAddress!.assumingMemoryBound(to: CChar.self))
        }
        return mountPoint == "/"
    }

    private static func darwinVolumeUUID(atPath path: String) -> String? {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.volattr = attrgroup_t(ATTR_VOL_INFO) | attrgroup_t(ATTR_VOL_UUID)
        var buffer = VolumeUUIDAttributeBuffer()
        let result = path.withCString { cPath in
            getattrlist(cPath, &attributes, &buffer, MemoryLayout<VolumeUUIDAttributeBuffer>.size, 0)
        }
        guard result == 0, Int(buffer.length) >= MemoryLayout<VolumeUUIDAttributeBuffer>.size else {
            return nil
        }
        let uuid = UUID(uuid: buffer.uuid)
        guard uuid != UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) else {
            return nil
        }
        return uuid.uuidString
    }
    #endif

    private static func status(of path: String) throws -> stat? {
        var info = stat()
        guard path.withCString({ fstatat(AT_FDCWD, $0, &info, 0) }) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
        }
        return info
    }

    static func isMissingFileError(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain { return error.code == Int(ENOENT) || error.code == Int(ENOTDIR) }
        if error.domain == NSCocoaErrorDomain,
           error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
        {
            return true
        }
        guard let underlying = error.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return self.isMissingFileError(underlying)
    }
}

extension CostUsageClaudeFileStamp {
    fileprivate init?(
        _ info: stat,
        path: String,
        usesVolumeUUID: Bool,
        volumeHint: VolumeHint? = nil)
    {
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return nil }
        #if os(Linux)
        let modifiedTime = info.st_mtim
        #else
        let modifiedTime = info.st_mtimespec
        #endif
        let device = Self.effectiveDevice(info.st_dev)
        let volumeID: String
        if usesVolumeUUID {
            #if DEBUG
            let allowsHint = Self.volumeIdentityOverrideForTesting == nil
            #else
            let allowsHint = true
            #endif
            if allowsHint, let volumeHint, volumeHint.device == device {
                volumeID = volumeHint.volumeID
            } else {
                volumeID = Self.volumeIdentity(atPath: path, device: device)
            }
        } else {
            volumeID = String(device)
        }
        self.init(
            fileID: "\(volumeID):\(info.st_ino)",
            size: Int64(info.st_size),
            modifiedSeconds: Int64(modifiedTime.tv_sec),
            modifiedNanoseconds: Int64(modifiedTime.tv_nsec))
    }
}

struct CostUsageClaudeReportMemoKey: Equatable, Sendable, Codable {
    let provider: UsageProvider
    let providerFilter: String
    let sinceKey: String
    let untilKey: String
    let scanSinceKey: String
    let scanUntilKey: String
    let timeZoneIdentifier: String
    let roots: [String]
    var accountDeclarations: [String: [String]]?
    var cacheArtifactStamp: CostUsageClaudeFileStamp?
    let pricingArtifactStamp: CostUsageClaudeFileStamp?

    var scanConfiguration: ScanConfiguration {
        ScanConfiguration(
            provider: self.provider,
            providerFilter: self.providerFilter,
            timeZoneIdentifier: self.timeZoneIdentifier,
            roots: self.roots)
    }

    struct ScanConfiguration: Equatable, Sendable, Codable {
        let provider: UsageProvider
        let providerFilter: String
        let timeZoneIdentifier: String
        let roots: [String]
    }
}

final class CostUsageClaudeReportMemo: @unchecked Sendable {
    struct Entry {
        let sourceInventory: [String: CostUsageClaudeFileStamp]
        let reportKey: CostUsageClaudeReportMemoKey
        let report: CostUsageDailyReport
        let breakdowns: ClaudeReportBreakdowns?
        /// Established by a full rebuild or continuation of certified rows for this memo's scan window.
        let hasWindowScopedRows: Bool
        var persistedStamp: CostUsageClaudeFileStamp?
        var metadataStamp: CostUsageClaudeFileStamp?
        var needsMetadataSave = false
        var contentFingerprint: Data?

        /// Caches saved up to 0.88.1 keep the certificate here only.
        func certifiesStoredWindow(reportKey: CostUsageClaudeReportMemoKey, cache: CostUsageCache) -> Bool {
            self.hasWindowScopedRows
                && self.reportKey.cacheArtifactStamp == reportKey.cacheArtifactStamp
                && self.reportKey.scanConfiguration == reportKey.scanConfiguration
                && cache.scanSinceKey == self.reportKey.scanSinceKey
                && cache.scanUntilKey == self.reportKey.scanUntilKey
        }
    }

    #if DEBUG
    @TaskLocal static var shared = CostUsageClaudeReportMemo()
    @TaskLocal static var observeWireEntriesForTesting: (@Sendable (Int) -> Void)?
    #else
    static let shared = CostUsageClaudeReportMemo()
    #endif
    static let persistedVersion = 1
    /// Bump when bundled pricing, model aliases, daily-report aggregation, or the persisted session/project
    /// breakdown attribution changes without new artifact stamps. Also bump it with the transcript cache
    /// `schemaVersion`: an unchanged inventory serves the memo before the stale cache is loaded and rejected.
    static let reportSemanticsVersion = 14

    private struct PersistedEnvelope: Codable {
        var version: Int
        var reportSemanticsVersion: Int
        var sourceInventory: [String: CostUsageClaudeFileStamp]
        var reportKey: CostUsageClaudeReportMemoKey
        var report: CostUsageDailyReport
        var hourly: [CostUsageCodexPreviousReport.HourlyEntry]?
        var quotaSlices: QuotaSlices?
        var hasWindowScopedRows: Bool?
        var breakdowns: ClaudeReportBreakdowns?
    }

    private struct RefreshMetadata: Codable {
        var version = 1
        let reportStamp: CostUsageClaudeFileStamp
        let reportKey: CostUsageClaudeReportMemoKey
        let hasWindowScopedRows: Bool
    }

    private struct ReportContent: Encodable {
        let report: CostUsageDailyReport
        let hourly: [CostUsageCodexPreviousReport.HourlyEntry]
        let breakdowns: ClaudeReportBreakdowns?
    }

    private struct QuotaSlices: Codable {
        let values: [CostUsageTimedEntry]

        init(values: [CostUsageTimedEntry]) {
            self.values = values
        }

        init(from decoder: Decoder) throws {
            guard var container = try? decoder.unkeyedContainer() else {
                self.values = try Packed(from: decoder).unpack()
                return
            }
            var values: [CostUsageTimedEntry] = []
            values.reserveCapacity(container.count ?? 0)
            while !container.isAtEnd {
                let wire = try container.decode(CostUsageCodexPreviousReport.QuotaSlice.self)
                #if DEBUG
                CostUsageClaudeReportMemo.observeWireEntriesForTesting?(1)
                #endif
                values.append(wire.timedValue)
            }
            self.values = values
        }

        func encode(to encoder: Encoder) throws {
            if self.values.count > 4096 {
                try Packed(self.values).encode(to: encoder)
                return
            }
            #if DEBUG
            CostUsageScanner.recordClaudeScanWork(.quotaEncodingBatch(self.values.count))
            #endif
            var container = encoder.unkeyedContainer()
            for value in self.values {
                let wire = CostUsageCodexPreviousReport.QuotaSlice(value)
                #if DEBUG
                CostUsageClaudeReportMemo.observeWireEntriesForTesting?(1)
                #endif
                try container.encode(wire)
            }
        }

        /// Keep the existing JSON array for small reports. A large array builds a JSON object index per
        /// event on every launch. Pack just those events, preserving the original millisecond and cost bits.
        private struct Packed: Codable {
            let eventsV1: Data
            let checksum: Data

            static let stride = 25

            init(_ values: [CostUsageTimedEntry]) throws {
                var data = Data(count: values.count * Self.stride)
                try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                    for (index, value) in values.enumerated() {
                        guard value.costUSD?.isFinite != false,
                              let milliseconds = Int64(exactly: (value.timestamp.timeIntervalSince1970 * 1000)
                                  .rounded())
                        else { throw CocoaError(.fileWriteUnknown) }
                        let offset = index * Self.stride
                        bytes.storeBytes(of: milliseconds.littleEndian, toByteOffset: offset, as: Int64.self)
                        bytes.storeBytes(
                            of: Int64(value.totalTokens ?? 0).littleEndian,
                            toByteOffset: offset + 8,
                            as: Int64.self)
                        bytes.storeBytes(
                            of: (value.costUSD ?? 0).bitPattern.littleEndian,
                            toByteOffset: offset + 16,
                            as: UInt64.self)
                        var flags: UInt8 = 0
                        if value.totalTokens != nil { flags |= 1 }
                        if value.costUSD != nil { flags |= 2 }
                        if value.tokensAreComplete { flags |= 4 }
                        if value.costIsComplete { flags |= 8 }
                        bytes[offset + 24] = flags
                    }
                }
                self.eventsV1 = data
                self.checksum = Data(SHA256.hash(data: data))
            }

            func unpack() throws -> [CostUsageTimedEntry] {
                guard self.eventsV1.count.isMultiple(of: Self.stride),
                      self.checksum == Data(SHA256.hash(data: self.eventsV1))
                else { throw CocoaError(.fileReadCorruptFile) }
                return try self.eventsV1.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                    var values: [CostUsageTimedEntry] = []
                    values.reserveCapacity(bytes.count / Self.stride)
                    for offset in Swift.stride(from: 0, to: bytes.count, by: Self.stride) {
                        let flags = bytes[offset + 24]
                        let time = Int64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int64.self))
                        let tokens = Int64(littleEndian: bytes.loadUnaligned(
                            fromByteOffset: offset + 8,
                            as: Int64.self))
                        let bits = UInt64(littleEndian: bytes.loadUnaligned(
                            fromByteOffset: offset + 16,
                            as: UInt64.self))
                        let cost = Double(bitPattern: bits)
                        guard flags < 16, cost.isFinite else { throw CocoaError(.fileReadCorruptFile) }
                        values.append(CostUsageTimedEntry(
                            timestamp: Date(timeIntervalSince1970: Double(time) / 1000),
                            totalTokens: flags & 1 == 0 ? nil : Int(tokens),
                            costUSD: flags & 2 == 0 ? nil : cost,
                            tokensAreComplete: flags & 4 != 0,
                            costIsComplete: flags & 8 != 0))
                    }
                    return values
                }
            }
        }
    }

    private let lock = NSLock()
    private let capacity = 8
    private var entries: [(key: String, entry: Entry)] = []

    func entry(provider: UsageProvider, canonicalCachePath: String) -> Entry? {
        let key = "\(provider.rawValue)|\(canonicalCachePath)"
        if let memory = self.lock.withLock({ self.entries.first(where: { $0.key == key })?.entry }) {
            return memory
        }
        guard let persisted = Self.loadPersisted(canonicalCachePath: canonicalCachePath) else { return nil }
        return self.lock.withLock {
            if let memory = self.entries.first(where: { $0.key == key })?.entry { return memory }
            return self.installUnlocked(key: key, entry: persisted)
        }
    }

    @discardableResult
    func store(
        provider: UsageProvider,
        canonicalCachePath: String,
        sourceInventory: [String: CostUsageClaudeFileStamp],
        reportKey: CostUsageClaudeReportMemoKey,
        report: CostUsageDailyReport,
        breakdowns: ClaudeReportBreakdowns? = nil,
        hasWindowScopedRows: Bool = false) -> Entry
    {
        let key = "\(provider.rawValue)|\(canonicalCachePath)"
        let entry = Entry(
            sourceInventory: sourceInventory,
            reportKey: reportKey,
            report: report,
            breakdowns: breakdowns,
            hasWindowScopedRows: hasWindowScopedRows)
        let url = Self.reportMemoFileURL(cacheFileURL: URL(fileURLWithPath: canonicalCachePath))
        let metadataURL = url.appendingPathExtension("metadata")
        let shared = self.lock.withLock {
            let prior = self.entries.first(where: { $0.key == key })?.entry
            let reportIsCurrent = prior?.persistedStamp != nil
                && prior?.persistedStamp == CostUsageClaudeFileStamp.read(at: url)
            let metadataIsCurrent = prior?.metadataStamp.map {
                $0 == CostUsageClaudeFileStamp.read(at: metadataURL)
            } ?? true
            if let prior, reportIsCurrent, metadataIsCurrent, !prior.needsMetadataSave,
               prior.sourceInventory == entry.sourceInventory,
               prior.reportKey == entry.reportKey,
               prior.hasWindowScopedRows == entry.hasWindowScopedRows,
               entry.breakdowns == nil || prior.breakdowns != nil
            {
                return prior
            }
            var persisted = entry
            persisted.contentFingerprint = Self.contentFingerprint(entry)
            if let prior, reportIsCurrent, let stamp = prior.persistedStamp,
               let fingerprint = persisted.contentFingerprint,
               fingerprint == (prior.contentFingerprint ?? Self.contentFingerprint(prior)),
               Self.sameQuotaSlices(prior.report.quotaSlices, entry.report.quotaSlices)
            {
                // Progress records change source stamps without changing accounting. Keep the large report
                // immutable and bind its new refresh metadata to that exact committed artifact.
                persisted.persistedStamp = stamp
                persisted.metadataStamp = Self.persistMetadata(entry, reportStamp: stamp, at: metadataURL)
                persisted.needsMetadataSave = persisted.metadataStamp == nil
            } else {
                persisted.persistedStamp = Self.persist(entry, canonicalCachePath: canonicalCachePath)
                if let stamp = persisted.persistedStamp,
                   FileManager.default.fileExists(atPath: metadataURL.path)
                {
                    persisted.metadataStamp = Self.persistMetadata(entry, reportStamp: stamp, at: metadataURL)
                    persisted.needsMetadataSave = persisted.metadataStamp == nil
                }
            }
            return self.installUnlocked(key: key, entry: persisted)
        }
        CostUsageClaudeFragments.shared.discardDecodedHeader(at: url)
        CostUsageClaudeFragments.shared.evict(at: URL(fileURLWithPath: canonicalCachePath))
        return shared
    }

    #if DEBUG
    func evict(provider: UsageProvider, canonicalCachePath: String) {
        let key = "\(provider.rawValue)|\(canonicalCachePath)"
        self.lock.withLock { self.entries.removeAll { $0.key == key } }
    }

    #endif

    private func installUnlocked(key: String, entry: Entry) -> Entry {
        self.entries.removeAll { $0.key == key }
        self.entries.append((key: key, entry: entry))
        if self.entries.count > self.capacity { self.entries.removeFirst() }
        return entry
    }

    static func reportMemoFileURL(cacheFileURL: URL) -> URL {
        cacheFileURL.deletingPathExtension().appendingPathExtension("report-memo.json")
    }

    private static func loadPersisted(canonicalCachePath: String) -> Entry? {
        let url = Self.reportMemoFileURL(cacheFileURL: URL(fileURLWithPath: canonicalCachePath))
        guard let stamp = CostUsageClaudeFileStamp.read(at: url) else { return nil }
        // A current refresh record replaces the source list next to the report, so read just one of them.
        let refresh = Self.loadMetadata(
            reportStamp: stamp,
            reportPath: url.path,
            at: url.appendingPathExtension("metadata"))
        guard let loaded = try? CostUsageClaudeFragments.shared.load(
            at: url,
            withValues: refresh == nil,
            legacy: { data in
                var envelope = try JSONDecoder().decode(PersistedEnvelope.self, from: data)
                let inventory = envelope.sourceInventory
                envelope.sourceInventory = [:]
                return (envelope, inventory)
            })
        else { return nil }
        defer { CostUsageClaudeFragments.shared.discardDecodedHeader(at: url) }
        let envelope: PersistedEnvelope = loaded.0
        guard envelope.version == Self.persistedVersion,
              envelope.reportSemanticsVersion == Self.reportSemanticsVersion,
              Self.hasValidIncompleteCounts(envelope.report),
              stamp == CostUsageClaudeFileStamp.read(at: url)
        else { return nil }
        return Entry(
            sourceInventory: refresh?.inventory ?? loaded.1,
            reportKey: refresh?.metadata.reportKey ?? envelope.reportKey,
            report: CostUsageDailyReport(
                data: envelope.report.data,
                summary: envelope.report.summary,
                hourly: (envelope.hourly ?? []).map(\.hourlyValue),
                quotaSlices: envelope.quotaSlices?.values ?? []),
            breakdowns: envelope.breakdowns,
            hasWindowScopedRows: refresh?.metadata.hasWindowScopedRows ?? (envelope.hasWindowScopedRows == true),
            persistedStamp: stamp,
            metadataStamp: refresh?.stamp)
    }

    private static func loadMetadata(reportStamp: CostUsageClaudeFileStamp, reportPath: String, at url: URL)
        -> (metadata: RefreshMetadata, inventory: [String: CostUsageClaudeFileStamp], stamp: CostUsageClaudeFileStamp)?
    {
        guard let stamp = CostUsageClaudeFileStamp.read(at: url) else { return nil }
        let loaded: (RefreshMetadata, [String: CostUsageClaudeFileStamp])? = try? CostUsageClaudeFragments.shared
            .load(at: url, legacy: { _ in throw CocoaError(.fileReadCorruptFile) })
        guard let (metadata, inventory) = loaded,
              metadata.version == 1,
              reportStamp.matchesPersisted(metadata.reportStamp, atPath: reportPath),
              stamp == CostUsageClaudeFileStamp.read(at: url)
        else { return nil }
        return (metadata, inventory, stamp)
    }

    private static func sameQuotaSlices(_ lhs: [CostUsageTimedEntry], _ rhs: [CostUsageTimedEntry]) -> Bool {
        lhs == rhs && zip(lhs, rhs).allSatisfy { lhs, rhs in
            lhs.timestamp.timeIntervalSince1970.bitPattern == rhs.timestamp.timeIntervalSince1970.bitPattern
                && lhs.costUSD?.bitPattern == rhs.costUSD?.bitPattern
        }
    }

    private static func contentFingerprint(_ entry: Entry) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(ReportContent(
            report: entry.report,
            hourly: entry.report.hourly.map(CostUsageCodexPreviousReport.HourlyEntry.init),
            breakdowns: entry.breakdowns))
    }

    private static func persistMetadata(
        _ entry: Entry,
        reportStamp: CostUsageClaudeFileStamp,
        at url: URL) -> CostUsageClaudeFileStamp?
    {
        try? CostUsageClaudeFragments.shared.save(
            header: RefreshMetadata(
                reportStamp: reportStamp,
                reportKey: entry.reportKey,
                hasWindowScopedRows: entry.hasWindowScopedRows),
            values: entry.sourceInventory,
            at: url)
    }

    private static func hasValidIncompleteCounts(_ report: CostUsageDailyReport) -> Bool {
        let counts = report.data.flatMap { $0.modelBreakdowns ?? [] }.compactMap(\.incompleteRequestCount)
        return counts.allSatisfy { $0 >= 0 } && CheckedSum.integers(counts) != nil
    }

    private static func persist(_ entry: Entry, canonicalCachePath: String) -> CostUsageClaudeFileStamp? {
        let url = Self.reportMemoFileURL(cacheFileURL: URL(fileURLWithPath: canonicalCachePath))
        let envelope = PersistedEnvelope(
            version: Self.persistedVersion,
            reportSemanticsVersion: Self.reportSemanticsVersion,
            sourceInventory: [:],
            reportKey: entry.reportKey,
            report: entry.report,
            hourly: entry.report.hourly.map(CostUsageCodexPreviousReport.HourlyEntry.init),
            quotaSlices: QuotaSlices(values: entry.report.quotaSlices),
            hasWindowScopedRows: entry.hasWindowScopedRows,
            breakdowns: entry.breakdowns)
        return try? CostUsageClaudeFragments.shared.save(
            header: envelope,
            values: entry.sourceInventory,
            at: url)
    }
}

#if DEBUG
extension CostUsageScanner {
    enum ClaudeScanWork: Sendable {
        case inventoryURL
        case cacheDecode
        case transcriptParse(startOffset: Int64)
        case reconcile
        case cacheEncode
        case fragmentEncode
        case artifactRead
        case artifactWrite
        case reprice
        case quotaEncodingBatch(Int)
        case groupedRowCopies(Int)
        case normalizationCacheMiss
        case identifierTrim
        case vertexMetadataWalk
        case claudeLineDecode
        case claudeCostCalculation
        case catalogModelLookup(found: Bool)
    }

    @TaskLocal static var observeClaudeScanWorkForTesting: (@Sendable (ClaudeScanWork) -> Void)?

    static func recordClaudeScanWork(_ work: ClaudeScanWork) {
        self.observeClaudeScanWorkForTesting?(work)
    }
}
#endif

struct CostUsageClaudeCache: Codable {
    var usage = CostUsageCache() {
        didSet { self.contentID = UUID() }
    }

    var sourceFileIDs: [String: String] = [:] {
        didSet { self.contentID = UUID() }
    }

    var sourceDayBounds: [String: CostUsageClaudeDayBounds] = [:] {
        didSet { self.contentID = UUID() }
    }

    /// First cwd per session key in each transcript, so one file can attribute several sessions.
    var sourceProjectPaths: [String: [String: String]] = [:] {
        didSet { self.contentID = UUID() }
    }

    /// Set when the rows are complete for the stored scan window under this configuration. It lives with the rows, so
    /// a lost or outdated report costs a rebuild from them instead of reading every transcript again.
    var windowScope: CostUsageClaudeReportMemoKey.ScanConfiguration? {
        didSet {
            if oldValue != self.windowScope { self.contentID = UUID() }
        }
    }

    final class File: Codable, Equatable {
        let usage: CostUsageFileUsage?
        let sourceID: String?
        let sourceKey: String?
        let dayBounds: CostUsageClaudeDayBounds?
        let projectPaths: [String: String]?
        private let metadata: Data
        private enum CodingKeys: CodingKey { case usage, sourceID, sourceKey, dayBounds, projectPaths }

        init(
            usage: CostUsageFileUsage?,
            sourceID: String?,
            sourceKey: String?,
            dayBounds: CostUsageClaudeDayBounds? = nil,
            projectPaths: [String: String]? = nil,
            encoder: JSONEncoder) throws
        {
            self.usage = usage
            self.sourceID = sourceID
            self.sourceKey = sourceKey
            self.dayBounds = dayBounds
            self.projectPaths = projectPaths
            var metadata = usage
            metadata?.claudeRows = nil
            self.metadata = try encoder.encode(metadata)
        }

        convenience init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try self.init(
                usage: container.decodeIfPresent(CostUsageFileUsage.self, forKey: .usage),
                sourceID: container.decodeIfPresent(String.self, forKey: .sourceID),
                sourceKey: container.decodeIfPresent(String.self, forKey: .sourceKey),
                dayBounds: container.decodeIfPresent(CostUsageClaudeDayBounds.self, forKey: .dayBounds),
                projectPaths: container.decodeIfPresent([String: String].self, forKey: .projectPaths),
                encoder: encoder)
        }

        static func == (lhs: File, rhs: File) -> Bool {
            if lhs === rhs { return true }
            guard lhs.metadata == rhs.metadata, lhs.dayBounds == rhs.dayBounds, lhs.projectPaths == rhs.projectPaths,
                  self.sameString(lhs.sourceID, rhs.sourceID),
                  self.sameString(lhs.sourceKey, rhs.sourceKey) else { return false }
            let left = lhs.usage?.claudeRows, right = rhs.usage?.claudeRows
            guard let left, let right else { return left == nil && right == nil }
            guard left.count == right.count else { return false }
            if left.withUnsafeBufferPointer({ buffer in
                right.withUnsafeBufferPointer { buffer.baseAddress == $0.baseAddress }
            }) { return true }
            return zip(left, right).allSatisfy { a, b in
                a == b && Self.sameString(a.dayKey, b.dayKey) && Self.sameString(a.model, b.model)
                    && Self.sameString(a.sessionId, b.sessionId) && Self.sameString(a.messageId, b.messageId)
                    && Self.sameString(a.requestId, b.requestId)
            }
        }

        private static func sameString(_ lhs: String?, _ rhs: String?) -> Bool {
            guard let lhs, let rhs else { return lhs == nil && rhs == nil }
            return lhs.hasSameBytes(as: rhs)
        }
    }

    func split() throws -> (Self, [String: File]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var files: [String: File] = .init(minimumCapacity: self.usage.files.count)
        for path in Array(self.usage.files.keys) + self.sourceFileIDs.keys.filter({ self.usage.files[$0] == nil }) {
            let sourceKey = self.sourceFileIDs.index(forKey: path).map { self.sourceFileIDs[$0].key }
            let file = try File(
                usage: self.usage.files[path],
                sourceID: self.sourceFileIDs[path],
                sourceKey: sourceKey,
                dayBounds: self.sourceDayBounds[path],
                projectPaths: self.sourceProjectPaths[path],
                encoder: encoder)
            files[path] = self.fileRecords[path].flatMap { $0 == file ? $0 : nil } ?? file
        }
        var header = self
        header.usage.files = [:]
        header.sourceFileIDs = [:]
        header.sourceDayBounds = [:]
        header.sourceProjectPaths = [:]
        header.fileRecords = [:]
        header.contentID = self.contentID
        return (header, files)
    }

    mutating func join(_ files: [String: File]) {
        let contentID = self.contentID
        self.usage.files = files.reduce(into: .init(minimumCapacity: files.count)) { $0[$1.key] = $1.value.usage }
        self.sourceFileIDs = files.reduce(into: .init(minimumCapacity: files.count)) { identities, entry in
            if let identity = entry.value.sourceID { identities[entry.value.sourceKey ?? entry.key] = identity }
        }
        self.sourceDayBounds = files.reduce(into: .init(minimumCapacity: files.count)) { bounds, entry in
            bounds[entry.value.sourceKey ?? entry.key] = entry.value.dayBounds
        }
        self.sourceProjectPaths = files.reduce(into: [:]) { paths, entry in
            paths[entry.value.sourceKey ?? entry.key] = entry.value.projectPaths
        }
        self.fileRecords = files
        self.contentID = contentID
    }

    private var fileRecords: [String: File] = [:]
    private(set) var contentID = UUID() // String equality cannot establish byte-identical JSON.

    private enum CodingKeys: String, CodingKey { case sourceFileIDs, sourceDayBounds, sourceProjectPaths, windowScope }

    init() {}

    init(from decoder: any Decoder) throws {
        self.usage = try CostUsageCache(from: decoder)
        self.sourceFileIDs = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent([String: String].self, forKey: .sourceFileIDs) ?? [:]
        self.sourceDayBounds = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent([String: CostUsageClaudeDayBounds].self, forKey: .sourceDayBounds) ?? [:]
        self.sourceProjectPaths = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent([String: [String: String]].self, forKey: .sourceProjectPaths) ?? [:]
        self.windowScope = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent(CostUsageClaudeReportMemoKey.ScanConfiguration.self, forKey: .windowScope)
    }

    func encode(to encoder: any Encoder) throws {
        try self.usage.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(self.sourceFileIDs, forKey: .sourceFileIDs)
        if !self.sourceDayBounds.isEmpty {
            try container.encode(self.sourceDayBounds, forKey: .sourceDayBounds)
        }
        if !self.sourceProjectPaths.isEmpty {
            try container.encode(self.sourceProjectPaths, forKey: .sourceProjectPaths)
        }
        try container.encodeIfPresent(self.windowScope, forKey: .windowScope)
    }
}

/// Avoid repeating long field names for every retained response.
extension CostUsageScanner.ClaudeUsageRow {
    enum CodingKeys: String, CodingKey {
        case dayKey = "d"
        case model = "m"
        case sessionId = "s"
        case messageId = "i"
        case requestId = "r"
        case timestampUnixMs = "t"
        case isSidechain = "b"
        case pathRole = "p"
        case input = "in"
        case cacheRead = "cr"
        case cacheCreate = "cc"
        case cacheCreate1h = "ch"
        case cacheCreateUnknown = "cu"
        case output = "out"
        case costNanos = "c"
        case costPriced = "priced"
        case isIncomplete = "partial"
        case isVertexAI = "v"
    }
}

/// Claude and Vertex retain their transcript cache. Codex deliberately has no route
/// through this JSON I/O boundary; its only persistence authority is `CostUsageStore`.
enum CostUsageClaudeCacheIO {
    /// v8 retains provider identity and unknown cache-write durations; v9 recounts assistant lines larger than
    /// 512 KB that earlier parsers skipped. Older artifacts rebuild from transcripts.
    private static let schemaVersion = 9

    #if DEBUG
    @TaskLocal static var readForTesting: (@Sendable (URL, Data.ReadingOptions) -> Data?)?

    #endif

    // Provider-specific by design: Claude/Vertex share shards but keep separate artifacts and report windows.

    static func cacheFileURL(
        provider: UsageProvider,
        cacheRoot: URL? = nil,
        reportContext: CostUsageReportContext = .regular) -> URL
    {
        precondition(provider == .claude || provider == .vertexai)
        let root = cacheRoot ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("CodexBar", isDirectory: true)
        // Parsing filters dates before selecting duplicate responses, so independent report windows
        // need their own rows.
        let suffix = reportContext == .spendDashboard ? "-history" : ""
        return root
            .appendingPathComponent("cost-usage", isDirectory: true)
            .appendingPathComponent("\(provider.rawValue)\(suffix)-v6.json", isDirectory: false)
    }

    static func load(
        provider: UsageProvider,
        cacheRoot: URL? = nil,
        reportContext: CostUsageReportContext = .regular,
        calendar: Calendar? = nil) -> CostUsageClaudeCache
    {
        let url = self.cacheFileURL(provider: provider, cacheRoot: cacheRoot, reportContext: reportContext)
        let key = url.standardizedFileURL.resolvingSymlinksInPath()
        guard let loaded = try? CostUsageClaudeFragments.shared.load(at: key, legacy: { data in
            let decoder = JSONDecoder()
            decoder.userInfo[CostUsageRowStringPool.key] = CostUsageRowStringPool()
            return try decoder.decode(CostUsageClaudeCache.self, from: data).split()
        }) else { return CostUsageClaudeCache() }
        var cache: CostUsageClaudeCache = loaded.0
        cache.join(loaded.1)
        guard cache.usage.version == self.schemaVersion,
              calendar == nil || cache.usage.timeZoneIdentifier == calendar?.timeZone.identifier
        else { return CostUsageClaudeCache() }
        return cache
    }

    static func save(
        provider: UsageProvider,
        cache: CostUsageClaudeCache,
        cacheRoot: URL? = nil,
        reportContext: CostUsageReportContext = .regular,
        calendar: Calendar = .current,
        checkCancellation: CostUsageScanner.CancellationCheck? = nil) throws -> CostUsageClaudeFileStamp?
    {
        let url = self.cacheFileURL(provider: provider, cacheRoot: cacheRoot, reportContext: reportContext)
        var cache = cache
        let timeZoneID = calendar.timeZone.identifier
        if cache.usage.version != self.schemaVersion { cache.usage.version = self.schemaVersion }
        if cache.usage.timeZoneIdentifier?.utf8.elementsEqual(timeZoneID.utf8) != true {
            cache.usage.timeZoneIdentifier = timeZoneID
        }
        let key = url.standardizedFileURL.resolvingSymlinksInPath()
        try checkCancellation?()
        if let stamp = CostUsageClaudeFragments.shared.currentStamp(contentID: cache.contentID, at: key) {
            return stamp
        }
        #if DEBUG
        CostUsageScanner.recordClaudeScanWork(.cacheEncode)
        #endif
        let (header, files) = try cache.split()
        return try CostUsageClaudeFragments.shared.save(
            header: header, values: files, at: key, contentID: cache.contentID, checkCancellation: checkCancellation)
    }

    static func read(at url: URL, options: Data.ReadingOptions = []) -> Data? {
        #if DEBUG
        CostUsageScanner.recordClaudeScanWork(.artifactRead)
        if let readForTesting { return readForTesting(url, options) }
        #endif
        return try? Data(contentsOf: url, options: options)
    }
}
