import Foundation

extension AntigravityLocalReader {
    private struct ConversationStamp: Codable, Equatable {
        let database: CostUsageClaudeFileStamp
        let wal: CostUsageClaudeFileStamp?

        static func read(at url: URL) -> Self? {
            let resolved = url.resolvingSymlinksInPath()
            guard let database = CostUsageClaudeFileStamp.read(at: resolved) else { return nil }
            do {
                let walURL = URL(fileURLWithPath: resolved.path + "-wal")
                let wal = try CostUsageClaudeFileStamp.readIfPresent(at: walURL)
                guard wal != nil || !FileManager.default.fileExists(atPath: walURL.path) else { return nil }
                return Self(database: database, wal: wal)
            } catch {
                return nil
            }
        }

        func matchesPersisted(_ prior: Self, at url: URL) -> Bool {
            if self == prior { return true }
            guard CostUsageClaudeFileStamp.isRegularNonSymlink(atPath: url.path) else { return false }
            guard self.database.matchesPersisted(prior.database, atPath: url.path) else { return false }
            switch (self.wal, prior.wal) {
            case (nil, nil):
                return true
            case let (currentWal?, priorWal?):
                return currentWal.matchesPersisted(priorWal, atPath: url.path + "-wal")
            default:
                return false
            }
        }
    }

    private struct CachedConversation: CostUsageClaudeShardValue {
        let stamp: ConversationStamp
        let source: SourceResult
    }

    private struct ScanCacheHeader: Codable {
        // Bump when parsing or timestamp-recovery semantics change. Prices are resolved after loading.
        var version = 1
        let roots: [String]
        let limits: Limits
        // Scheduling only: completeness is always derived from current source stamps and validated results.
        var lastAttemptedPath: String?
    }

    static func readDatabasesIncrementally(
        _ paths: [URL], context: Context, budget: Budget) throws -> SourceResult
    {
        let cacheURL = context.scanCacheURL
        let fragments = CostUsageClaudeFragments.shared
        let loaded: (ScanCacheHeader, [String: CachedConversation])? = try? fragments.load(at: cacheURL) { _ in
            throw CocoaError(.fileReadCorruptFile)
        }
        var header = ScanCacheHeader(
            roots: Array(Set(context.databaseRoots.map { $0.resolvingSymlinksInPath().path })).sorted(),
            limits: budget.limits)
        var cached: [String: CachedConversation] = [:]
        if let loaded, loaded.0.version == header.version,
           loaded.0.roots == header.roots, loaded.0.limits == header.limits
        {
            header.lastAttemptedPath = loaded.0.lastAttemptedPath
            for url in paths {
                try budget.cancellation()
                if let prior = loaded.1[url.path],
                   let current = ConversationStamp.read(at: url),
                   current.matchesPersisted(prior.stamp, at: url)
                {
                    cached[url.path] = CachedConversation(stamp: current, source: prior.source)
                }
            }
        }
        let cursor = header.lastAttemptedPath ?? ""
        let ordered = paths.filter { $0.path > cursor } + paths.filter { $0.path <= cursor }
        for url in ordered where cached[url.path]?.source.isComplete != true {
            do {
                try budget.check()
                guard budget.statistics.files < budget.limits.databases else { break }
                header.lastAttemptedPath = url.path
                let before = ConversationStamp.read(at: url)
                let source = try self.readDatabases([url], budget: budget)
                guard let before, ConversationStamp.read(at: url) == before, !source.evidenceIsUnstable else {
                    cached.removeValue(forKey: url.path)
                    continue
                }
                cached[url.path] = CachedConversation(stamp: before, source: source)
            } catch ScanFailure.exhausted {
                break
            }
        }
        var result = SourceResult()
        for url in paths {
            try budget.cancellation()
            guard let conversation = cached[url.path], ConversationStamp.read(at: url) == conversation.stamp else {
                cached.removeValue(forKey: url.path)
                result.isComplete = false
                continue
            }
            result.events.append(contentsOf: conversation.source.events)
            result.isComplete = result.isComplete && conversation.source.isComplete
            result.containsHistorySource = result.containsHistorySource || conversation.source.containsHistorySource
        }
        try budget.cancellation()
        var cancelled = false
        do {
            _ = try fragments.save(header: header, values: cached, at: cacheURL, checkCancellation: {
                do { try budget.cancellation() } catch {
                    cancelled = true
                    throw error
                }
            })
        } catch {
            // Cache I/O is best effort; cancellation must still reach the executor.
            if cancelled { throw error }
        }
        try budget.cancellation()
        return result
    }
}
