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
    static func readIfPresent(at url: URL) throws -> Self? {
        var info = stat()
        guard url.path.withCString({ fstatat(AT_FDCWD, $0, &info, 0) }) == 0 else {
            let code = errno
            if code == ENOENT || code == ENOTDIR { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return nil }
        #if os(Linux)
        let modifiedTime = info.st_mtim
        #else
        let modifiedTime = info.st_mtimespec
        #endif
        return Self(
            fileID: "\(info.st_dev):\(info.st_ino)",
            size: Int64(info.st_size),
            modifiedSeconds: Int64(modifiedTime.tv_sec),
            modifiedNanoseconds: Int64(modifiedTime.tv_nsec))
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

    struct ScanConfiguration: Equatable, Sendable {
        let provider: UsageProvider
        let providerFilter: String
        let timeZoneIdentifier: String
        let roots: [String]
    }
}

final class CostUsageClaudeReportMemo: @unchecked Sendable {
    typealias BoundaryWinners = [String: [CostUsageScanner.ClaudeUsageRow]]

    struct Entry {
        let sourceInventory: [String: CostUsageClaudeFileStamp]
        let reportKey: CostUsageClaudeReportMemoKey
        var report: CostUsageDailyReport
        let breakdowns: ClaudeReportBreakdowns?
        /// Established by a full rebuild or continuation of certified rows for this memo's scan window.
        let hasWindowScopedRows: Bool
        var persistedStamp: CostUsageClaudeFileStamp?
        var metadataStamp: CostUsageClaudeFileStamp?
        var needsMetadataSave = false
        var contentFingerprint: Data?
        var boundaryWinners: BoundaryWinners?

        func certifiesWindow(reportKey: CostUsageClaudeReportMemoKey, cache: CostUsageCache) -> Bool {
            self.certifiesStoredWindow(reportKey: reportKey, cache: cache)
                && self.reportKey.scanSinceKey == reportKey.scanSinceKey
                && self.reportKey.scanUntilKey == reportKey.scanUntilKey
        }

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
        var quotaSlices: CostUsageQuotaEvents?
        var hasWindowScopedRows: Bool?
        var breakdowns: ClaudeReportBreakdowns?
        var boundaryWinners: BoundaryWinners?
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

    func menuProjection(
        path: String,
        key: CostUsageClaudeReportMemoKey,
        inventory: [String: CostUsageClaudeFileStamp],
        cacheRoot: URL?) -> ClaudeReportProjections?
    {
        var key = key
        var menu = self.entry(provider: key.provider, canonicalCachePath: path)
        // On upgrade both released memos can still be current. Keep using them until the first change.
        if menu == nil {
            let url = CostUsageClaudeCacheIO.cacheFileURL(provider: key.provider, cacheRoot: cacheRoot)
            key.cacheArtifactStamp = CostUsageClaudeFileStamp.read(at: url)
            let legacy = self.entry(
                provider: key.provider, canonicalCachePath: url.standardizedFileURL.resolvingSymlinksInPath().path)
            if legacy?.hasWindowScopedRows == true { menu = legacy }
        }
        guard let menu, menu.reportKey == key, menu.sourceInventory == inventory,
              let breakdowns = menu.breakdowns else { return nil }
        return ClaudeReportProjections(daily: menu.report, breakdowns: breakdowns)
    }

    @discardableResult
    func store(
        provider: UsageProvider,
        canonicalCachePath: String,
        sourceInventory: [String: CostUsageClaudeFileStamp],
        reportKey: CostUsageClaudeReportMemoKey,
        report: CostUsageDailyReport,
        breakdowns: ClaudeReportBreakdowns? = nil,
        hasWindowScopedRows: Bool = false,
        boundaryWinners: BoundaryWinners? = nil) -> Entry
    {
        let key = "\(provider.rawValue)|\(canonicalCachePath)"
        var report = report
        if case let .entries(entries) = report.quotaEvents {
            report.quotaEvents = .compacting(entries)
        }
        let entry = Entry(
            sourceInventory: sourceInventory,
            reportKey: reportKey,
            report: report,
            breakdowns: breakdowns,
            hasWindowScopedRows: hasWindowScopedRows,
            boundaryWinners: boundaryWinners)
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
               prior.boundaryWinners == entry.boundaryWinners,
               Self.sameQuotaSlices(prior.report.quotaEvents, entry.report.quotaEvents)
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
        var shared = entry
        if !entry.report.quotaEvents.isEmpty, let prior = self.entries.last(where: {
            // Reports retain their own window certificates; only identical event sequences share storage.
            $0.entry.reportKey.scanConfiguration == entry.reportKey.scanConfiguration
                && $0.entry.reportKey.pricingArtifactStamp == entry.reportKey.pricingArtifactStamp
                && $0.entry.sourceInventory == entry.sourceInventory
                && Self.sameQuotaSlices($0.entry.report.quotaEvents, entry.report.quotaEvents)
        })?.entry {
            shared.report.quotaEvents = prior.report.quotaEvents
        }
        self.entries.removeAll { $0.key == key }
        self.entries.append((key: key, entry: shared))
        if self.entries.count > self.capacity { self.entries.removeFirst() }
        return shared
    }

    static func reportMemoFileURL(cacheFileURL: URL) -> URL {
        cacheFileURL.deletingPathExtension().appendingPathExtension("report-memo.json")
    }

    private static func loadPersisted(canonicalCachePath: String) -> Entry? {
        let url = Self.reportMemoFileURL(cacheFileURL: URL(fileURLWithPath: canonicalCachePath))
        let stamp = CostUsageClaudeFileStamp.read(at: url)
        guard let loaded = try? CostUsageClaudeFragments.shared.load(at: url, legacy: { data in
            var envelope = try JSONDecoder().decode(PersistedEnvelope.self, from: data)
            let inventory = envelope.sourceInventory
            envelope.sourceInventory = [:]
            return (envelope, inventory)
        }) else { return nil }
        defer { CostUsageClaudeFragments.shared.discardDecodedHeader(at: url) }
        var envelope: PersistedEnvelope = loaded.0
        envelope.sourceInventory = loaded.1
        guard envelope.version == Self.persistedVersion,
              envelope.reportSemanticsVersion == Self.reportSemanticsVersion,
              Self.hasValidIncompleteCounts(envelope.report),
              stamp == CostUsageClaudeFileStamp.read(at: url)
        else { return nil }
        var entry = Entry(
            sourceInventory: envelope.sourceInventory,
            reportKey: envelope.reportKey,
            report: CostUsageDailyReport(
                data: envelope.report.data,
                summary: envelope.report.summary,
                hourly: (envelope.hourly ?? []).map(\.hourlyValue)),
            breakdowns: envelope.breakdowns,
            hasWindowScopedRows: envelope.hasWindowScopedRows == true,
            persistedStamp: stamp)
        entry.report.quotaEvents = envelope.quotaSlices ?? .entries([])
        let metadataURL = url.appendingPathExtension("metadata")
        if let stamp, let metadataStamp = CostUsageClaudeFileStamp.read(at: metadataURL),
           let loaded: (RefreshMetadata, [String: CostUsageClaudeFileStamp]) = try? CostUsageClaudeFragments.shared
               .load(
                   at: metadataURL,
                   legacy: { _ in throw CocoaError(.fileReadCorruptFile) }),
               loaded.0.version == 1, loaded.0.reportStamp == stamp,
               metadataStamp == CostUsageClaudeFileStamp.read(at: metadataURL),
               stamp == CostUsageClaudeFileStamp.read(at: url)
        {
            entry = Entry(
                sourceInventory: loaded.1,
                reportKey: loaded.0.reportKey,
                report: entry.report,
                breakdowns: entry.breakdowns,
                hasWindowScopedRows: loaded.0.hasWindowScopedRows,
                persistedStamp: stamp,
                metadataStamp: metadataStamp)
        }
        entry.boundaryWinners = envelope.boundaryWinners
        return entry
    }

    private static func sameQuotaSlices(_ lhs: CostUsageQuotaEvents, _ rhs: CostUsageQuotaEvents) -> Bool {
        if case let .packed(a) = lhs, case let .packed(b) = rhs { return a.eventsV1 == b.eventsV1 }
        let left = lhs.values
        let right = rhs.values
        return left == right && zip(left, right).allSatisfy { lhs, rhs in
            lhs.timestamp.timeIntervalSince1970.bitPattern == rhs.timestamp.timeIntervalSince1970.bitPattern
                && lhs.costUSD?.bitPattern == rhs.costUSD?.bitPattern
        }
    }

    private static func contentFingerprint(_ entry: Entry) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(ReportContent(
            report: entry.report,
            hourly: entry.report.hourly.map(CostUsageCodexPreviousReport.HourlyEntry.init),
            breakdowns: entry.breakdowns)) else { return nil }
        return Data(SHA256.hash(data: data))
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
            quotaSlices: entry.report.quotaEvents,
            hasWindowScopedRows: entry.hasWindowScopedRows,
            breakdowns: entry.breakdowns,
            boundaryWinners: entry.boundaryWinners)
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
            return lhs.utf8.elementsEqual(rhs.utf8)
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

    private enum CodingKeys: String, CodingKey { case sourceFileIDs, sourceDayBounds, sourceProjectPaths }

    init() {}

    init(from decoder: any Decoder) throws {
        self.usage = try CostUsageCache(from: decoder)
        self.sourceFileIDs = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent([String: String].self, forKey: .sourceFileIDs) ?? [:]
        self.sourceDayBounds = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent([String: CostUsageClaudeDayBounds].self, forKey: .sourceDayBounds) ?? [:]
        self.sourceProjectPaths = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent([String: [String: String]].self, forKey: .sourceProjectPaths) ?? [:]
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

/// Keep large Claude event blocks in their validated wire representation until a quota consumer asks for them.
enum CostUsageQuotaEvents: Sendable, Codable, Equatable {
    case entries([CostUsageTimedEntry])
    case packed(Packed)

    static func compacting(_ entries: [CostUsageTimedEntry]) -> Self {
        guard entries.count > 4096, let packed = try? Packed(entries) else { return .entries(entries) }
        return .packed(packed)
    }

    var isEmpty: Bool {
        switch self {
        case let .entries(entries): entries.isEmpty
        case let .packed(packed): packed.eventsV1.isEmpty
        }
    }

    var values: [CostUsageTimedEntry] {
        switch self {
        case let .entries(entries): entries
        case let .packed(block): block.unpack()
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        if case let .packed(a) = lhs, case let .packed(b) = rhs, a.eventsV1 == b.eventsV1 { return true }
        return lhs.values == rhs.values
    }

    init(from decoder: Decoder) throws {
        guard var container = try? decoder.unkeyedContainer() else {
            let packed = try Packed(from: decoder)
            try packed.validate()
            self = .packed(packed)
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
        self = Self.compacting(values)
    }

    func encode(to encoder: Encoder) throws {
        if case let .packed(packed) = self {
            try packed.encode(to: encoder)
            return
        }

        let values = self.values
        if values.count > 4096 {
            try Packed(values, requireExactTime: false).encode(to: encoder)
            return
        }
        #if DEBUG
        CostUsageScanner.recordClaudeScanWork(.quotaEncodingBatch(values.count))
        #endif
        var container = encoder.unkeyedContainer()
        for value in values {
            let wire = CostUsageCodexPreviousReport.QuotaSlice(value)
            #if DEBUG
            CostUsageClaudeReportMemo.observeWireEntriesForTesting?(1)
            #endif
            try container.encode(wire)
        }
    }

    /// Keep the existing JSON array for small reports. A large array builds a JSON object index per
    /// event on every launch. Pack just those events, preserving the original millisecond and cost bits.
    struct Packed: Codable, Sendable {
        let eventsV1: Data
        let checksum: Data

        static let stride = 25

        init(_ values: [CostUsageTimedEntry], requireExactTime: Bool = true) throws {
            var data = Data(count: values.count * Self.stride)
            try data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for (index, value) in values.enumerated() {
                    guard value.costUSD?.isFinite != false,
                          let milliseconds = Int64(exactly: (value.timestamp.timeIntervalSince1970 * 1000)
                              .rounded()),
                          !requireExactTime || Date(timeIntervalSince1970: Double(milliseconds) / 1000) == value
                              .timestamp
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

        func validate() throws {
            guard self.eventsV1.count.isMultiple(of: Self.stride),
                  self.checksum == Data(SHA256.hash(data: self.eventsV1))
            else { throw CocoaError(.fileReadCorruptFile) }
            try self.eventsV1.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for offset in Swift.stride(from: 0, to: bytes.count, by: Self.stride) {
                    let bits = bytes.loadUnaligned(fromByteOffset: offset + 16, as: UInt64.self)
                    guard bytes[offset + 24] < 16, Double(bitPattern: UInt64(littleEndian: bits)).isFinite
                    else { throw CocoaError(.fileReadCorruptFile) }
                }
            }
        }

        func unpack() -> [CostUsageTimedEntry] {
            self.eventsV1.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var entries: [CostUsageTimedEntry] = []
                entries.reserveCapacity(bytes.count / Self.stride)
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
                    entries.append(CostUsageTimedEntry(
                        timestamp: Date(timeIntervalSince1970: Double(time) / 1000),
                        totalTokens: flags & 1 == 0 ? nil : Int(tokens),
                        costUSD: flags & 2 == 0 ? nil : cost,
                        tokensAreComplete: flags & 4 != 0,
                        costIsComplete: flags & 8 != 0))
                }
                return entries
            }
        }
    }
}
