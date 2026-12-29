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

extension CostUsageScanner {
    final class CodexArchives {
        fileprivate struct Scope: Equatable {
            let roots: [String]
            let cache: String?
            let timeZone: String
            let since: String
            let until: String

            func isHome(roots: [String], cache: String?) -> Bool {
                self.roots == roots && self.cache == cache
            }
        }

        fileprivate struct Backfill {
            var root = 0
            var date: Date?
            var paths: [(name: String, path: String, modified: Int64)] = []
            var forks: [String] = []
            var reader: CodexArchiveReader?
        }

        /// Unfinished work of a few homes, because the spend overview takes turns between accounts: with one place,
        /// two large archives would push each other out and never finish. A memory warning releases all of them.
        final class Pause: Sendable {
            static let shared = Pause()
            private static let maxHomes = 4
            private let state = CostUsageScanExecutor.LockedState<[(scope: Scope, backfill: Backfill)]>([])

            func discard() {
                self.state.withLock { $0 = [] }
            }

            var readerCount: Int {
                self.state.withLock { $0.count { $0.backfill.reader != nil } }
            }

            /// How far the search for archives of a home got. Nothing in the ledger shows that yet.
            func progress(roots: [URL], cacheRoot: URL?) -> String? {
                self.state.withLock { homes in
                    homes.first { $0.scope.isHome(roots: roots.map(\.path), cache: cacheRoot?.path) }.map {
                        "\($0.backfill.root)|\($0.backfill.date?.timeIntervalSince1970 ?? 0)|\($0.backfill.paths.count)"
                    }
                }
            }

            fileprivate func take(_ scope: Scope) -> Backfill? {
                self.state.withLock { homes in
                    homes.firstIndex { $0.scope == scope }.map { homes.remove(at: $0).backfill }
                }
            }

            fileprivate func park(_ backfill: Backfill, for scope: Scope) {
                self.state.withLock { homes in
                    homes.removeAll { $0.scope.isHome(roots: scope.roots, cache: scope.cache) }
                    homes = homes.suffix(Self.maxHomes - 1) + [(scope, backfill)]
                }
            }

            /// Other days need another search.
            fileprivate func discardOtherDays(than scope: Scope) {
                self.state.withLock { homes in
                    homes.removeAll { $0.scope.isHome(roots: scope.roots, cache: scope.cache) && $0.scope != scope }
                }
            }
        }

        private(set) var resolved: Set<String> = []
        private(set) var waitingForParent = false
        private let scope: Scope
        private let enabled: Bool
        private let paused: Pause
        private let range: CostUsageDayRange
        private var backfill = Backfill()
        private(set) var pending = false
        private(set) var wasResumed = false

        /// The last day with usage that is still missing. Archives are read by the day their session began.
        var pendingUntil: String? {
            guard self.pending else { return nil }
            guard self.backfill.root == self.scope.roots.count else { return "9999-12-31" }
            return self.backfill.paths.map(\.modified).max().map {
                CostUsageDayRange.dayKey(
                    from: Date(timeIntervalSince1970: TimeInterval($0)), calendar: self.range.calendar)
            }
        }

        init(roots: [URL], options: Options, range: CostUsageDayRange) {
            let scope = Scope(
                roots: roots.map(\.path),
                cache: options.cacheRoot?.path,
                timeZone: range.calendar.timeZone.identifier,
                since: range.scanSinceKey,
                until: range.scanUntilKey)
            self.scope = scope
            self.range = range
            self.enabled = options.readCodexArchives && !Thread.isMainThread
            self.paused = options.codexArchivePause
            self.paused.discardOtherDays(than: scope)
        }

        func discover(roots: [URL], cache: CostUsageCache, budget: CodexScanBudget?, check: CancellationCheck?) throws {
            // A pass that may not read archives continues too. Otherwise it would wait for a listing that
            // nobody finishes, or for an archive that another process has read by now.
            let parked = self.paused.take(self.scope)
            self.wasResumed = parked != nil
            self.backfill = parked ?? Backfill()
            let calendar = self.range.calendar
            guard self.backfill.root < roots.count,
                  let end = CostUsageScanner.parseDayKey(self.range.scanUntilKey, calendar: calendar)
            else { return }
            var visited = Set<String>()
            for (index, root) in roots.enumerated() {
                let root = root.resolvingSymlinksInPath()
                guard visited.insert(root.path).inserted, index >= self.backfill.root else { continue }
                if self.backfill.date == nil { try self.list(root.path, cache: cache, check: check) }
                var date = self.backfill.date ?? CostUsageScanner.firstPartitionDate(
                    root: root,
                    sinceKey: self.range.scanSinceKey,
                    calendar: calendar)
                while date <= end {
                    try check?()
                    let dir = CostUsageScanner.codexPartitionDirectory(root: root, date: date, calendar: calendar)
                    // Only the configured root may be a link. A partition link can cross Codex homes.
                    if dir.resolvingSymlinksInPath().path == dir.path {
                        try self.list(dir.path, cache: cache, check: check)
                    }
                    guard let next = calendar.date(byAdding: .day, value: 1, to: date) else { break }
                    date = next
                    if budget?.shouldStopBeforeNextFile() == true {
                        self.backfill.root = index
                        self.backfill.date = date
                        self.pending = true
                        return
                    }
                }
                self.backfill.date = nil
            }
            self.backfill.root = roots.count
            self.backfill.paths.sort { $0.name < $1.name }
        }

        /// A known fork can contain today's requests even when its start date is
        /// outside discovery. Keep the active decoder at the end of the stack.
        func enqueueDisplacedForks(_ paths: [String], check: CancellationCheck?) throws {
            guard !paths.isEmpty, !self.pending else { return }
            var queued = Set(self.backfill.paths.map(\.path))
            queued.formUnion(self.backfill.forks)
            var entries: [(name: String, path: String, modified: Int64)] = []
            for path in paths.sorted() where queued.insert(path).inserted {
                try check?()
                guard let stamp = try? CostUsageClaudeFileStamp.readIfPresent(atPath: path + ".zst") else { continue }
                entries.append(((path as NSString).lastPathComponent + ".zst", path, stamp.modifiedSeconds))
            }
            self.backfill.paths.insert(contentsOf: entries, at: 0)
        }

        private func list(_ directory: String, cache: CostUsageCache, check: CancellationCheck?) throws {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
            let base = CostUsageScanner.codexPathKey(standardizedPath: directory) + "/"
            for (index, name) in names.enumerated() {
                if index.isMultiple(of: 256) { try check?() }
                guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl.zst") else { continue }
                let path = base + name.dropLast(4)
                // Keep indexed plain rollouts. Older "zstd" rows may cover just the first report window.
                if let usage = cache.files[path], usage.codexScanComplete != false,
                   usage.size > 0, !usage.hasBufferedCodexForkRetryLines,
                   usage.codexScanFileId != "zstd", usage.codexScanFileId != "zstd:unreadable"
                {
                    continue
                }
                if let day = CostUsageScanner.dayKeyFromFilename(name), !self.range.scans(day) { continue }
                guard let stamp = try? CostUsageClaudeFileStamp.readIfPresent(atPath: path + ".zst") else { continue }
                self.backfill.paths.append((name, path, stamp.modifiedSeconds))
            }
        }

        var needsBudget: Bool {
            self.enabled && !self.pending && !self.backfill.paths.isEmpty
        }

        /// The archive frame is immutable, but the first read may only have seen a parent
        /// prefix. Verify its cutoff before skipping the frame on the next pass.
        private func keepCompletedFork(
            _ path: String, context: CodexFileScanContext, cache: inout CostUsageCache) throws -> Bool
        {
            guard cache.files[path]?.hasPartialCodexParent == true else { return true }
            let file = URL(fileURLWithPath: path, isDirectory: false)
            guard CostUsageScanner.hydrateCodexScanHistory(for: file, context: context, cache: &cache),
                  let usage = cache.files[path] else { throw CostUsageStore.StoreError.invalidData }
            let resolver = context.resources.inheritedResolver
            switch try resolver.refreshForkDependency(usage) {
            case .waitForParent:
                self.waitingForParent = true
                return true
            case let .validated(key):
                cache.files[path]?.forkBaselineDependencyKey = key
                resolver.updateCachedUsage(fileURL: file, usage: cache.files[path])
                return true
            case .useExistingChecks:
                return false
            }
        }

        func scan(context: CodexFileScanContext, cache: inout CostUsageCache, state: inout CodexScanState) throws {
            defer {
                if self.pending {
                    self.paused.park(self.backfill, for: self.scope)
                }
            }
            guard !self.pending else { return }
            // A verified frame is immutable. Keep all its days even when the first report is narrow.
            var context = context
            context.range = context.range.retainingScanWindow(since: "0001-01-01", until: "9999-12-31")
            let budget = context.scanBudget
            var visited = false
            while let (_, path, _) = self.backfill.paths.last {
                try context.checkCancellation?()
                if visited, budget?.shouldStopBeforeNextFile() == true {
                    self.pending = true
                    break
                }
                visited = true
                defer { if !self.pending { self.backfill.paths.removeLast() } }
                if let usage = cache.files[path], usage.codexScanComplete != false, usage.size > 0,
                   usage.codexScanFileId != "zstd", usage.codexScanFileId != "zstd:unreadable",
                   try self.keepCompletedFork(path, context: context, cache: &cache)
                {
                    if usage.codexArchived == true, usage.hasBufferedCodexForkRetryLines {
                        self.backfill.forks.append(path)
                    }
                    continue
                }
                guard !FileManager.default.fileExists(atPath: path) else { continue }
                let file = URL(fileURLWithPath: path, isDirectory: false)
                let archive = URL(fileURLWithPath: path + ".zst", isDirectory: false)
                let stamp = CostUsageScanner.codexFileMetadata(fileURL: archive)
                guard stamp.fileId != nil else { continue }
                if let cached = cache.files[path], cached.codexScanFileId == "zstd:unreadable",
                   cached.size == stamp.size, cached.mtimeUnixMs == stamp.mtimeUnixMs { continue }
                let allowance = budget?.archiveAllowance ?? .max
                guard self.enabled, allowance > 0 else {
                    self.pending = true
                    break
                }
                budget?.fileAttempts += 1
                context.workRecorder?.recordCodexFileScanAttempt(path: path)
                do {
                    let reader = try self.backfill.reader ?? CodexArchiveReader()
                    self.backfill.reader = reader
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
                        self.pending = true
                        cache.files[path] = Self.unfinishedArchive(
                            stamp, retaining: cache.files[path], offset: reader.offset)
                        break
                    }
                    let expected = UUID(uuidString: String(file.lastPathComponent.dropLast(6).suffix(36)))
                    guard let id = parsed.sessionId, !id.isEmpty,
                          expected == nil || UUID(uuidString: id) == expected,
                          parsed.parsedBytes == reader.offset
                    else { throw CodexArchiveReader.Failure.invalidFrame }
                    if let previous = cache.files[path]?.sessionId, previous != id {
                        throw CodexArchiveReader.Failure.invalidFrame
                    }
                    try self.publish(
                        parsed,
                        file: file,
                        modified: stamp.mtimeUnixMs,
                        context: context,
                        cache: &cache,
                        state: &state)
                    if cache.files[path]?.hasBufferedCodexForkRetryLines == true { self.backfill.forks.append(path) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    cache.files[path] = Self.unfinishedArchive(stamp, retaining: cache.files[path], offset: nil)
                }
            }
            if !self.pending {
                try self.replay(afterReading: visited, context: context, cache: &cache, state: &state)
            }
        }

        /// Whether usage of these days can be missing because the archive of a session cannot be read.
        static func hidesUsage(path: String, usage: CostUsageFileUsage, range: CostUsageDayRange) -> Bool {
            guard usage.codexScanFileId == "zstd:unreadable" else { return false }
            let modified = Date(timeIntervalSince1970: TimeInterval(usage.mtimeUnixMs) / 1000)
            let start = CostUsageScanner.dayKeyFromFilename((path as NSString).lastPathComponent)
            return (start ?? range.untilKey) <= range.untilKey
                && CostUsageDayRange.dayKey(from: modified, calendar: range.calendar) >= range.sinceKey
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
            if let offset { usage.parsedBytes = offset }
            if usage.days.isEmpty {
                usage.codexCostCacheComplete = offset == nil
            }
            return usage
        }

        private func replay(
            afterReading: Bool,
            context: CodexFileScanContext,
            cache: inout CostUsageCache,
            state: inout CodexScanState) throws
        {
            var mayYield = afterReading
            while let path = self.backfill.forks.last {
                try context.checkCancellation?()
                if mayYield, context.scanBudget?.shouldStopBeforeNextFile() == true {
                    self.pending = true
                    return
                }
                mayYield = true
                defer { if !self.pending { self.backfill.forks.removeLast() } }
                guard let usage = cache.files[path], usage.hasBufferedCodexForkRetryLines,
                      let parent = usage.forkedFromId else { continue }
                let resolver = context.resources.inheritedResolver
                if let key = usage.forkBaselineDependencyKey,
                   try key == resolver.currentDependencyKey(for: parent) { continue }
                let file = URL(fileURLWithPath: path, isDirectory: false)
                guard self.enabled,
                      CostUsageScanner.hydrateCodexScanHistory(for: file, context: context, cache: &cache)
                else {
                    self.pending = true
                    return
                }
                let parsed = try CostUsageScanner.parseCodexFileCancellable(
                    fileURL: file,
                    range: context.range,
                    startOffset: usage.size,
                    initialBufferedSubagentLines: usage.codexBufferedSubagentLines,
                    initialBufferedUnresolvedForkLines: usage.codexBufferedUnresolvedForkLines,
                    initialRequestLedgerState: cache.files[path]?.codexRequestLedgerState,
                    maxBytesToRead: 0,
                    inheritedResolver: resolver,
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
                fileId: "zstd:complete")
            // A verified archive frame may contain an already priced tail. Retain exact matching
            // request prices without retaining the former parser checkpoint or row ownership.
            try context.resources.scanHistoryHydrator.loadRows([path], cache: &cache)
            let retainedPricing = CostUsageScanner.codexArchivePendingPricing(
                cached: cache.files[path],
                metadata: metadata,
                sessionId: parsed.sessionId,
                preserveCachedRows: !context.dropDeferredCodexRows)
            CostUsageScanner.dropCachedCodexFile(path: path, cached: cache.files[path], cache: &cache)
            context.resources.scanHistoryHydrator.removeHistory(path: path)
            try CostUsageScanner.rescanCodexFile(
                input: CodexFileScanInput(fileURL: file, metadata: metadata, cached: nil),
                context: context,
                cache: &cache,
                state: &state,
                archiveResult: parsed,
                retainedArchivePricing: retainedPricing)
            let usage = cache.files[path]
            if usage?.hasPartialCodexParent == true { self.waitingForParent = true }
            context.resources.inheritedResolver.updateCachedUsage(fileURL: file, usage: usage)
            context.resources.scanHistoryHydrator.update(path: path, usage: usage)
            if let id = usage?.sessionId { self.resolved.insert(id) }
        }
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
            inheritedResolver: resolver,
            checkCancellation: context.checkCancellation)
        // A later slice has a new resolver which may have visited a different child.
        // Keep the key from the slice that actually observed this fork's parent.
        if result.forkAccountingState != nil {
            result.archiveForkDependencyKey = previous?.archiveForkDependencyKey
                ?? result.forkedFromId.flatMap { resolver.dependencyKeyUsed(for: $0) }
        }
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
