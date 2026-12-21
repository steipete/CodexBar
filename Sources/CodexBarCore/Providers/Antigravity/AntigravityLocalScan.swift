import Foundation

extension AntigravityLocalReader {
    struct Context: Sendable {
        let home: URL
        let additionalProfileHomes: [String]
        @ProcessEnvironment private(set) var environment: [String: String]

        init(environment: [String: String], additionalProfileHomes: [String] = []) {
            self.additionalProfileHomes = additionalProfileHomes
            self.environment = environment
            self.home = environment["HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? FileManager.default.homeDirectoryForCurrentUser
        }

        var databaseRoots: [URL] {
            AntigravityOfflineStore.geminiHomeDirectories(
                home: self.home, env: self.environment, additionalProfileHomes: self.additionalProfileHomes)
                .enumerated().flatMap { index, home in
                    if index > 0 {
                        // Keep the Orca layout name whether it belongs to the selection or its target.
                        for candidate in [home, home.standardizedFileURL.resolvingSymlinksInPath()] {
                            if candidate.lastPathComponent == "agy-sessions" { return [candidate] }
                            if candidate.deletingLastPathComponent().lastPathComponent == "agy-sessions" {
                                guard !candidate.lastPathComponent.hasPrefix("."),
                                      (try? home.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
                                else { return [] }
                                return [candidate.appendingPathComponent("conversations", isDirectory: true)]
                            }
                        }
                    }
                    return [
                        "antigravity-cli/conversations", "antigravity", "antigravity/conversations",
                        "antigravity-acp/conversations",
                    ].map {
                        home.appendingPathComponent($0, isDirectory: true)
                    }
                }
        }

        var cacheRoot: URL {
            let config = self.environment["TOKSCALE_CONFIG_DIR"].flatMap { $0.isEmpty ? nil : $0 }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? self.home.appendingPathComponent(".config/tokscale", isDirectory: true)
            return config.appendingPathComponent("antigravity-cache/sessions", isDirectory: true)
        }

        var scanCacheURL: URL {
            #if os(macOS)
            let directory = "Library/Caches"
            #else
            let directory = ".cache"
            #endif
            return self.home.appendingPathComponent(directory)
                .appendingPathComponent("CodexBar/cost-usage/antigravity-v1.json")
                .standardizedFileURL.resolvingSymlinksInPath()
        }
    }

    struct Limits: Sendable, Codable, Equatable {
        var databases = 500
        var directoryEntries = 10000
        var rowsPerDatabase = 10000
        var rows = 100_000
        var blobBytes = 16 * 1024 * 1024
        var databaseBytes = 64 * 1024 * 1024
        var bytes = 512 * 1024 * 1024
        var schemaEntries = 128
        var schemaColumns = 64
        var schemaBytes = 64 * 1024
        var duration: TimeInterval = 30
    }

    struct Statistics: Sendable {
        var directoryEntries = 0
        var files = 0
        var rows = 0
        var attemptedBytes = 0
        var materializedPayloadBytes = 0
        var schemaEntries = 0
        var schemaColumns = 0
        var schemaBytes = 0
        var sqliteHandlesOpened = 0
        var sqliteHandlesClosed = 0
        /// Sidecar-less WAL databases that the ordinary read-only open declined and an immutable open read.
        var immutableFallbacks = 0
        /// Databases in a declared root whose schema has no gen_metadata table; skipped without affecting coverage.
        var foreignDatabases = 0
    }

    enum ScanFailure: Error {
        case exhausted
        /// Schema-budget exhaustion (bytes, entries, or columns). Unlike hard row/byte/duration exhaustion,
        /// schema exhaustion preserves already-decoded rows as partial history instead of withholding the report.
        case schemaExhausted
        case invalid
    }

    /// One budget belongs to one executor job, including discovery and fallback.
    final class Budget {
        let limits: Limits
        let cancellation: () throws -> Void
        let clock: () -> TimeInterval
        let started: TimeInterval
        var statistics = Statistics()
        /// Schema text inspected in the current database. The schema allowance applies to each database,
        /// like the entry and column limits, so a long history of small schemas never adds up to it.
        private(set) var databaseSchemaBytes = 0

        init(
            limits: Limits,
            clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
            cancellation: @escaping () throws -> Void)
        {
            self.limits = limits
            self.clock = clock
            self.started = clock()
            self.cancellation = cancellation
        }

        func check() throws {
            try self.cancellation()
            guard self.clock() - self.started < self.limits.duration else { throw ScanFailure.exhausted }
        }

        func chargeBytes(_ count: Int) throws {
            try self.check()
            let (attempted, overflow) = self.statistics.attemptedBytes.addingReportingOverflow(count)
            self.statistics.attemptedBytes = overflow ? Int.max : attempted
            guard !overflow, attempted <= self.limits.bytes else { throw ScanFailure.exhausted }
        }

        func chargeRow() throws {
            try self.check()
            self.statistics.rows += 1
            guard self.statistics.rows <= self.limits.rows else { throw ScanFailure.exhausted }
        }

        func beginDatabase() {
            self.databaseSchemaBytes = 0
        }

        func chargeSchemaBytes(_ count: Int) throws {
            try self.check()
            let (total, totalOverflow) = self.statistics.schemaBytes.addingReportingOverflow(count)
            self.statistics.schemaBytes = totalOverflow ? Int.max : total
            let (attempted, overflow) = self.databaseSchemaBytes.addingReportingOverflow(count)
            self.databaseSchemaBytes = overflow ? Int.max : attempted
            guard !overflow, attempted <= self.limits.schemaBytes else { throw ScanFailure.schemaExhausted }
        }
    }

    struct Discovery {
        var paths: [URL] = []
        var isComplete = true
    }

    static func discover(roots: [URL], extension suffix: String, budget: Budget) throws -> Discovery {
        var result = Discovery()
        var seen = Set<String>()
        func scan(_ root: URL, isSessionRoot: Bool = false) throws {
            try budget.check()
            guard seen.insert(root.path).inserted else { return }
            do {
                let values = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    result.isComplete = false
                    return
                }
            } catch {
                // ENOENT means absent. Permission errors and invalid roots must block fallback.
                if (error as NSError).code == NSFileReadNoSuchFileError { return }
                result.isComplete = false
                return
            }
            var enumerationFailed = false
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: isSessionRoot ? [.isDirectoryKey, .isSymbolicLinkKey] : [.isRegularFileKey],
                options: [.skipsSubdirectoryDescendants],
                errorHandler: { _, _ in
                    enumerationFailed = true
                    return false
                })
            else {
                result.isComplete = false
                return
            }
            while true {
                try budget.check()
                guard let url = enumerator.nextObject() as? URL else { break }
                budget.statistics.directoryEntries += 1
                guard budget.statistics.directoryEntries <= budget.limits.directoryEntries else {
                    throw ScanFailure.exhausted
                }
                guard !url.lastPathComponent.hasPrefix(".") else { continue }
                if isSessionRoot {
                    do {
                        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                        guard values.isDirectory == true, values.isSymbolicLink != true else { continue }
                    } catch {
                        result.isComplete = false
                        continue
                    }
                    try scan(url.appendingPathComponent("conversations", isDirectory: true))
                    continue
                }
                guard url.pathExtension.lowercased() == suffix else { continue }
                // SQLite limits bound new reads, not the lifetime inventory of cached conversations.
                guard suffix == "db" || result.paths.count < budget.limits.databases else {
                    throw ScanFailure.exhausted
                }
                do {
                    let values = try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
                    guard values.isRegularFile == true else {
                        result.isComplete = false
                        continue
                    }
                    result.paths.append(url)
                } catch {
                    result.isComplete = false
                }
            }
            if enumerationFailed { result.isComplete = false }
        }
        for root in roots {
            // A selected session must obey the same no-link rule as one discovered under agy-sessions.
            let isOrcaSession = root.lastPathComponent == "conversations" &&
                root.pathComponents.dropLast(2).last == "agy-sessions"
            let directory = isOrcaSession
                ? root.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent("conversations")
                : root.resolvingSymlinksInPath()
            try scan(directory, isSessionRoot: root.lastPathComponent == "agy-sessions")
        }
        result.paths.sort { $0.path < $1.path }
        return result
    }
}

extension CostUsageFetcher {
    package static func antigravityHistoryScope(
        environment: [String: String], additionalProfileHomes: [String]) -> String
    {
        let context = AntigravityLocalReader.Context(
            environment: environment, additionalProfileHomes: additionalProfileHomes)
        return Set((context.databaseRoots + [context.cacheRoot])
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().path })
            .sorted().joined(separator: "\0")
    }
}
