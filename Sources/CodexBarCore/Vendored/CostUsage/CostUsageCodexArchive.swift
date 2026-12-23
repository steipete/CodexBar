import CZstd
import Foundation

/// Each scan owns its decoder exclusively. Only an unfinished frame is parked between utility-queue slices.
/// On process exit the ledger retains completed files and the next scan restarts just the unfinished frame.
final class CodexArchiveReader {
    enum Failure: Error {
        case invalidFrame
        case unavailable
    }

    private let decoder: OpaquePointer
    private var handle: FileHandle?
    private(set) var finished = false
    private(set) var offset: Int64 = 0
    var prefix: CostUsageScanner.CodexParseResult?
    var stamp: CostUsageScanner.CodexFileMetadata?

    init() throws {
        guard let decoder = CBZstdCreate() else { throw Failure.unavailable }
        self.decoder = decoder
    }

    deinit {
        try? self.handle?.close()
        CBZstdFree(self.decoder)
    }

    func begin(_ metadata: CostUsageScanner.CodexFileMetadata) throws {
        // Like a plain session, an archive can be a link to a file on another disk.
        let url = URL(fileURLWithPath: metadata.path, isDirectory: false).resolvingSymlinksInPath()
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Failure.invalidFrame
        }
        try self.handle?.close()
        let file = try FileHandle(forReadingFrom: url)
        self.handle = file
        self.finished = false
        self.offset = 0
        self.prefix = nil
        self.stamp = metadata
        try Self.check(CBZstdReset(self.decoder, file.fileDescriptor))
    }

    func read(_ capacity: Int) throws -> Data {
        var chunk = Data(count: capacity)
        let count = chunk.withUnsafeMutableBytes { CBZstdRead(self.decoder, $0.baseAddress, $0.count) }
        try Self.check(count)
        self.finished = count == 0
        self.offset += Int64(count)
        chunk.count = Int(count)
        return chunk
    }

    private static func check(_ code: Int32) throws {
        if code == -1 { throw Failure.invalidFrame }
        if code < 0 { throw Failure.unavailable }
    }
}

/// Local to one ledger reconciliation. One directory listing replaces two existence probes per stored rollout.
struct CodexArchiveDirectories {
    private var names: [Substring: Set<String>] = [:]

    mutating func contains(_ path: String) -> Bool {
        guard let slash = path.lastIndex(of: "/"), path.hasSuffix(".jsonl") else { return false }
        let directory = path[..<slash]
        let name = String(path[path.index(after: slash)...])
        if self.names[directory] == nil {
            self.names[directory] = Set((try? FileManager.default.contentsOfDirectory(atPath: String(directory))) ?? [])
        }
        guard let entries = self.names[directory], entries.contains(name + ".zst") else { return false }
        // A plain sibling can be a dangling link to an offline disk.
        return !entries.contains(name) || CostUsageScanner.isArchivedCodexRollout(path)
    }
}

/// A logical archive path has no file of its own. Resolve its containing folder once per root check.
struct CodexArchiveRoots {
    let roots: [URL]
    private var allowed: [Substring: Bool] = [:]

    init(roots: [URL]) {
        self.roots = roots
    }

    mutating func contains(_ path: String) -> Bool {
        guard let slash = path.lastIndex(of: "/") else { return false }
        let directory = path[..<slash]
        if let allowed = self.allowed[directory] { return allowed }
        let allowed = CostUsageScanner.isWithinCodexRoots(
            fileURL: URL(fileURLWithPath: path, isDirectory: false), roots: self.roots)
        self.allowed[directory] = allowed
        return allowed
    }
}

extension CostUsageScanner {
    final class CodexArchives {
        private struct Scope: Hashable {
            let roots: [String]
            let cache: String?
            let timeZone: String
            let since: String
            let until: String
        }

        private static let paused = CostUsageScanExecutor.LockedState<[Scope: CodexArchiveReader]>([:])

        static func reset(under root: URL) {
            let prefix = root.standardizedFileURL.path + "/"
            self.paused.withLock { readers in
                readers = readers.filter { !$0.key.roots.contains(where: { $0.hasPrefix(prefix) }) }
            }
        }

        private(set) var resolved: Set<String> = []
        private let scope: Scope
        private let range: CostUsageDayRange
        private var reader: CodexArchiveReader?
        private var paths: [(name: String, path: String)] = []
        private(set) var pending = false

        init(roots: [URL], cacheRoot: URL?, range: CostUsageDayRange) {
            self.scope = Scope(
                roots: roots.map(\.path),
                cache: cacheRoot?.path,
                timeZone: range.calendar.timeZone.identifier,
                since: range.sinceKey,
                until: range.untilKey)
            self.range = range
        }

        func discover(roots: [URL], cache: CostUsageCache, check: CancellationCheck?) throws {
            var visited = Set<String>()
            for root in roots {
                let root = root.resolvingSymlinksInPath()
                guard visited.insert(root.path).inserted else { continue }
                try self.list(root.path, cache: cache, check: check)
                let calendar = self.range.calendar
                var date = CostUsageScanner.firstPartitionDate(
                    root: root,
                    sinceKey: self.range.sinceKey,
                    calendar: calendar)
                guard let end = CostUsageScanner.parseDayKey(self.range.untilKey, calendar: calendar) else { continue }
                while date <= end {
                    try check?()
                    let dir = CostUsageScanner.codexPartitionDirectory(root: root, date: date, calendar: calendar)
                    // Only the configured root may be a link. A partition link can cross Codex homes.
                    if dir.resolvingSymlinksInPath().path == dir.path {
                        try self.list(dir.path, cache: cache, check: check)
                    }
                    guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
                    date = next
                }
            }
            self.paths.sort { $0.name > $1.name }
            self.reader = Self.paused.withLock { readers in
                let reader = readers.removeValue(forKey: self.scope)
                readers = readers.filter { $0.key.roots != self.scope.roots || $0.key.cache != self.scope.cache }
                return reader
            }
            if let path = self.reader?.stamp?.path.dropLast(4),
               let index = self.paths.firstIndex(where: { $0.path == path })
            {
                self.paths.insert(self.paths.remove(at: index), at: 0)
            }
        }

        private func list(_ directory: String, cache: CostUsageCache, check: CancellationCheck?) throws {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
            let base = CostUsageScanner.codexPathKey(standardizedPath: directory) + "/"
            for (index, name) in names.enumerated() {
                if index.isMultiple(of: 256) { try check?() }
                guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl.zst") else { continue }
                let path = base + name.dropLast(4)
                if let usage = cache.files[path], usage.codexArchived == true,
                   usage.codexScanComplete != false, !usage.hasBufferedCodexForkRetryLines,
                   usage.codexScanFileId == "zstd"
                {
                    continue
                }
                if let day = CostUsageScanner.dayKeyFromFilename(name), !self.range.contains(day) { continue }
                self.paths.append((name, path))
            }
        }

        private func includeRequestedParents(_ index: CodexSessionFileIndex) {
            guard let parents = index.persistedState.archiveParentPaths, !parents.isEmpty else { return }
            var listed = Set(self.paths.map(\.path))
            let roots = self.scope.roots.map { URL(fileURLWithPath: $0, isDirectory: true) }
            for (id, path) in parents where listed.insert(path).inserted {
                let file = URL(fileURLWithPath: path, isDirectory: false)
                guard file.lastPathComponent.hasPrefix("rollout-"), file.lastPathComponent.hasSuffix("-\(id).jsonl"),
                      CostUsageScanner.isWithinCodexRoots(fileURL: file, roots: roots)
                else {
                    index.finishArchiveLookup(path: path)
                    continue
                }
                self.paths.append((file.lastPathComponent, path))
            }
        }

        func scan(context: CodexFileScanContext, cache: inout CostUsageCache, state: inout CodexScanState) throws {
            // A verified frame is immutable. Keep all its days even when the first report is narrow.
            var context = context
            context.range = context.range.retainingScanWindow(since: "0001-01-01", until: "9999-12-31")
            self.includeRequestedParents(context.resources.fileIndex)
            var forks: [String] = []
            let budget = context.scanBudget
            var attempted = false
            for (_, path) in self.paths {
                try context.checkCancellation?()
                if let usage = cache.files[path], usage.codexArchived == true,
                   !usage.hasUnreadableArchive,
                   usage.codexScanComplete == true, usage.hasBufferedCodexForkRetryLines
                {
                    forks.append(path)
                    continue
                }
                guard !FileManager.default.fileExists(atPath: path) else { continue }
                let file = URL(fileURLWithPath: path, isDirectory: false)
                let archive = file.appendingPathExtension("zst")
                let stamp = CostUsageScanner.codexFileMetadata(fileURL: archive)
                guard stamp.fileId != nil else { continue }
                if let cached = cache.files[path], cached.hasUnreadableArchive,
                   cached.size == stamp.size, cached.mtimeUnixMs == stamp.mtimeUnixMs
                {
                    // chmod does not change the size or mtime.
                    guard cached.codexScanFileId == "zstd:denied",
                          FileManager.default.isReadableFile(atPath: archive.path) else { continue }
                }
                var allowance = budget?.archiveAllowance ?? .max
                // Even an expensive inventory must leave an idle pass one cancellable chunk to advance.
                let canStart = !attempted && budget?.bytesConsumed == 0
                guard allowance > 0, canStart || budget?.shouldStopBeforeNextFile() != true else {
                    if let reader, reader.prefix != nil { Self.paused.withLock { $0[self.scope] = reader } }
                    self.pending = true
                    break
                }
                // A new byte-limited process cannot seek into a frame. Finish one previously interrupted
                // archive, still checking cancellation every chunk. Timed scans resume the parked decoder.
                if !attempted, budget?.hasTimeLimit == false, self.reader?.prefix == nil,
                   let cached = cache.files[path], cached.codexScanFileId == "zstd:partial",
                   cached.size == stamp.size, cached.mtimeUnixMs == stamp.mtimeUnixMs
                {
                    allowance = .max
                }
                attempted = true
                budget?.fileAttempts += 1
                context.workRecorder?.recordCodexFileScanAttempt(path: path)
                do {
                    let reader = try self.reader ?? CodexArchiveReader()
                    self.reader = reader
                    if reader.stamp != stamp || reader.prefix == nil { try reader.begin(stamp) }
                    let start = reader.offset
                    defer { budget?.consume(workBytes: max(1, reader.offset - start)) }
                    let parsed = try reader.parse(file: file, context: context, allowance: allowance)
                    guard stamp == CostUsageScanner.codexFileMetadata(fileURL: archive),
                          !FileManager.default.fileExists(atPath: path)
                    else {
                        self.pending = true
                        break
                    }
                    guard reader.finished else {
                        reader.prefix = parsed
                        Self.paused.withLock { $0[self.scope] = reader }
                        self.pending = true
                        cache.files[path] = Self.unfinishedArchive(
                            stamp, retaining: cache.files[path], offset: reader.offset)
                        break
                    }
                    context.resources.fileIndex.finishArchiveLookup(path: path)
                    try Self.verifyReplacement(parsed, prior: cache.files[path])
                    try self.publish(
                        parsed,
                        file: file,
                        modified: stamp.mtimeUnixMs,
                        context: context,
                        cache: &cache,
                        state: &state)
                    if cache.files[path]?.hasBufferedCodexForkRetryLines == true { forks.append(path) }
                } catch CodexArchiveReader.Failure.invalidFrame {
                    cache.files[path] = Self.unfinishedArchive(stamp, retaining: cache.files[path], offset: nil)
                } catch is CancellationError {
                    throw CancellationError()
                } catch where !FileManager.default.isReadableFile(atPath: archive.path) &&
                    FileManager.default.fileExists(atPath: archive.path)
                {
                    var denied = Self.unfinishedArchive(stamp, retaining: cache.files[path], offset: nil)
                    denied.codexScanFileId = "zstd:denied"
                    cache.files[path] = denied
                } catch {
                    self.pending = true
                }
            }
            try self.replay(forks, context: context, cache: &cache, state: &state)
            // A newly decoded archive can itself request a parent during this slice.
            if let parents = context.resources.fileIndex.persistedState.archiveParentPaths,
               parents.values.contains(where: { path in !self.paths.contains { $0.path == path } })
            {
                self.pending = true
            }
        }

        /// Compression may add a suffix or reveal days outside the original scan. A stale
        /// or unrelated sibling must not erase requests that survive only in the ledger.
        private static func verifyReplacement(_ parsed: CodexParseResult, prior: CostUsageFileUsage?) throws {
            guard let prior, let rows = prior.codexRows, !rows.isEmpty else { return }
            if let id = prior.sessionId, parsed.sessionId != id { throw CodexArchiveReader.Failure.invalidFrame }
            // A confirmation can move behind later counts. Only unconfirmed counts keep source order.
            let responses = parsed.requestLedgerState?.mirroredResponses
            let confirmed = Set(parsed.rows.compactMap(\.responseID))
            var remaining = parsed.rows[...]
            for row in rows {
                if let id = row.responseID ?? row.requestMirrorKeys?.first.flatMap({ responses?[$0] }) {
                    guard confirmed.contains(id) else { throw CodexArchiveReader.Failure.invalidFrame }
                    continue
                }
                guard let index = remaining.firstIndex(where: {
                    guard $0.responseID == nil else { return false }
                    return $0.timestampUnixMs == row.timestampUnixMs && $0.model == row.model &&
                        $0.input == row.input && $0.cached == row.cached && $0.output == row.output
                }) else { throw CodexArchiveReader.Failure.invalidFrame }
                remaining = remaining[(index + 1)...]
            }
        }

        /// Keep any verified plain prefix until a complete frame replaces it. A nil offset means the
        /// frame is unreadable and should only be retried after its stamp changes.
        private static func unfinishedArchive(
            _ stamp: CodexFileMetadata, retaining cached: CostUsageFileUsage?, offset: Int64?) -> CostUsageFileUsage
        {
            var usage = cached ?? CostUsageFileUsage(mtimeUnixMs: stamp.mtimeUnixMs, size: stamp.size, days: [:])
            usage.mtimeUnixMs = stamp.mtimeUnixMs
            usage.size = stamp.size
            usage.codexScanFileId = offset == nil ? "zstd:unreadable" : "zstd:partial"
            usage.codexScanComplete = offset == nil
            usage.codexArchived = true
            if usage.days.isEmpty {
                usage.parsedBytes = offset ?? 0
                usage.codexCostCacheComplete = offset == nil
            }
            return usage
        }

        private func replay(
            _ forks: [String],
            context: CodexFileScanContext,
            cache: inout CostUsageCache,
            state: inout CodexScanState) throws
        {
            for path in forks {
                try context.checkCancellation?()
                guard let usage = cache.files[path], let parent = usage.forkedFromId else { continue }
                let file = URL(fileURLWithPath: path, isDirectory: false)
                guard CostUsageScanner.hydrateCodexScanHistory(for: file, context: context, cache: &cache) else {
                    self.pending = true
                    continue
                }
                let resolver = context.resources.inheritedResolver
                if let key = usage.forkBaselineDependencyKey,
                   try key == resolver.currentDependencyKey(for: parent) { continue }
                let parsed = try CostUsageScanner.parseCodexFileCancellable(
                    fileURL: file,
                    range: context.range,
                    startOffset: usage.size,
                    initialBufferedSubagentLines: usage.codexBufferedSubagentLines,
                    initialBufferedUnresolvedForkLines: usage.codexBufferedUnresolvedForkLines,
                    initialRequestLedgerState: usage.codexRequestLedgerState,
                    maxBytesToRead: 0,
                    inheritedTotalsResolver: resolver.inheritedTotals(for:atOrBefore:),
                    checkCancellation: context.checkCancellation)
                var replay = parsed
                replay.tokenSnapshots = cache.files[path]?.codexTokenSnapshots ?? []
                try self.publish(
                    replay,
                    file: file,
                    modified: usage.mtimeUnixMs,
                    context: context,
                    cache: &cache,
                    state: &state)
            }
        }

        // swiftlint:disable:next function_parameter_count
        private func publish(
            _ parsed: CodexParseResult,
            file: URL,
            modified: Int64,
            context: CodexFileScanContext,
            cache: inout CostUsageCache,
            state: inout CodexScanState) throws
        {
            let path = file.path
            let metadata = CodexFileMetadata(
                path: path,
                mtimeUnixMs: modified,
                size: parsed.parsedBytes,
                fileId: "zstd")
            CostUsageScanner.dropCachedCodexFile(path: path, cached: cache.files[path], cache: &cache)
            context.resources.scanHistoryHydrator.removeHistory(path: path)
            try CostUsageScanner.rescanCodexFile(
                input: CodexFileScanInput(fileURL: file, metadata: metadata, cached: nil),
                context: context,
                cache: &cache,
                state: &state,
                archiveResult: parsed)
            let usage = cache.files[path]
            context.resources.inheritedResolver.updateCachedUsage(fileURL: file, usage: usage)
            context.resources.scanHistoryHydrator.update(path: path, usage: usage)
            if let id = usage?.sessionId { self.resolved.insert(id) }
        }
    }
}

extension CostUsageFileUsage {
    fileprivate var hasUnreadableArchive: Bool {
        self.codexScanFileId == "zstd:unreadable" || self.codexScanFileId == "zstd:denied"
    }
}

extension CodexArchiveReader {
    func parse(
        file: URL, context: CostUsageScanner.CodexFileScanContext, allowance: Int64) throws
        -> CostUsageScanner.CodexParseResult
    {
        let previous = self.prefix
        self.prefix = nil
        let resolver = context.resources.inheritedResolver
        var result = try CostUsageScanner.parseCodexFileCancellable(
            fileURL: file,
            range: context.range,
            startOffset: self.offset,
            initialModel: previous?.lastModel,
            initialSessionID: previous?.bufferedSubagentLines == nil && previous?.bufferedUnresolvedForkLines == nil
                ? previous?.sessionId : nil,
            initialTotals: previous?.lastCountedTotals,
            initialRawTotalsBaseline: previous?.lastRawTotalsBaseline,
            initialRawTotalsWatermark: previous?.lastRawTotalsWatermark,
            initialSeenRawTotals: previous?.seenRawTotals ?? [],
            initialHasDivergentTotals: previous?.hasDivergentTotals ?? false,
            initialHasInterleavedTotals: previous?.hasInterleavedTotals ?? false,
            initialCodexTurnID: previous?.lastCodexTurnID,
            initialCodexUsageRowIndex: previous?.nextUsageRowIndex ?? 0,
            initialBufferedSubagentLines: previous?.bufferedSubagentLines,
            initialBufferedUnresolvedForkLines: previous?.bufferedUnresolvedForkLines,
            initialJSONLResumeState: previous?.jsonlResumeState,
            initialForkAccountingState: previous?.forkAccountingState,
            initialRequestLedgerState: previous?.requestLedgerState,
            initialRequestLedgerRows: previous?.rows ?? [],
            archive: self,
            maxBytesToRead: allowance,
            shouldStopReading: { context.scanBudget?.shouldYield(additionalBytes: $0) == true },
            inheritedTotalsResolver: resolver.inheritedTotals(for:atOrBefore:),
            checkCancellation: context.checkCancellation)
        if let previous {
            let replaced = result.replacedLegacyRowIndices
            result.rows = previous.rows.filter { row in !replaced.contains(row.eventIndex ?? -1) } + result.rows
            result.tokenSnapshots = previous.tokenSnapshots + result.tokenSnapshots
            result.codexSession = previous.codexSession.merging(result.codexSession)
            result.projectPath = result.projectPath ?? previous.projectPath
        }
        return result
    }
}
