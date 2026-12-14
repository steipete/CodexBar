import Foundation

#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

/// CodexBar-owned persistence for local Workspaces attribution. This database
/// never attaches to or writes Codex's state database; it only imports typed
/// catalog/cache values after those sources have been read successfully.
struct CodexWorkspaceUsageSidecar: Sendable {
    private static let schemaVersion = 5
    private static let snapshotPayloadFormatVersion = 3
    private let cacheRoot: URL?

    private struct RolloutSourceIdentity: Equatable {
        let mtimeUnixMs: Int64
        let size: Int64
        let parsedBytes: Int64
        let sessionID: String
        let producerKey: String
        let pricingKey: String
        let contentFingerprint: String

        static func from(_ usage: CostUsageFileUsage, cache: CostUsageCache) -> Self {
            Self(
                mtimeUnixMs: usage.mtimeUnixMs,
                size: usage.size,
                parsedBytes: usage.parsedBytes ?? -1,
                sessionID: usage.codexSession?.sessionId ?? usage.sessionId ?? "",
                producerKey: CostUsageStore.cacheGeneration,
                pricingKey: cache.codexPricingKey ?? "",
                contentFingerprint: usage.codexWorkspaceUsageFingerprintValue())
        }

        var legacyFingerprint: String {
            [
                "version=3",
                "mtime=\(self.mtimeUnixMs)",
                "size=\(self.size)",
                "parsed=\(self.parsedBytes)",
                "session=\(self.sessionID)",
                "producer=\(self.producerKey)",
                "pricing=\(self.pricingKey)",
                "content=\(self.contentFingerprint)",
            ].joined(separator: "|")
        }
    }

    init(cacheRoot: URL? = nil) {
        self.cacheRoot = cacheRoot
    }

    func loadLatestSnapshot(
        scopeSignature: String,
        historyDays: Int,
        rootsFingerprint: [String: Int64]? = nil,
        cache: CostUsageCache? = nil,
        catalog: CodexThreadCatalog? = nil) -> CodexLocalProjectUsageSnapshot?
    {
        #if canImport(SQLite3) || canImport(CSQLite3)
        guard let db = self.open(readOnly: true) else { return nil }
        defer { sqlite3_close(db) }
        let sql = """
        SELECT snapshot_payloads.payload,
               index_state.roots_fingerprint,
               index_state.catalog_fingerprint,
               index_state.cache_producer_key,
               index_state.pricing_key,
               index_state.cache_fingerprint,
               snapshot_payloads.payload_format_version
        FROM snapshot_payloads
        JOIN index_state ON index_state.scope_signature = snapshot_payloads.scope_signature
        WHERE snapshot_payloads.scope_signature = ?
          AND snapshot_payloads.history_days = ?
          AND snapshot_payloads.is_complete = 1
        ORDER BY updated_at_ms DESC
        LIMIT 1
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { return nil }
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(scopeSignature, to: statement, at: 1)
        sqlite3_bind_int64(statement, 2, Int64(historyDays))
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_int(statement, 6) == Self.snapshotPayloadFormatVersion,
              let data = CostUsageStore.columnData(statement, at: 0),
              let snapshot = try? JSONDecoder.codexLocalProjectUsageSidecar.decode(
                  CodexLocalProjectUsageSnapshot.self,
                  from: data)
        else { return nil }
        // Snapshots written before project-level detail was persisted can still
        // contain valid totals, but cannot render a selected project's chart or
        // sessions. Keep the sidecar's normalized rows and rebuild only this
        // presentation payload on the next background refresh.
        guard snapshot.hasInspectorDetail, snapshot.modelsAnalytics != nil else { return nil }
        if let rootsFingerprint {
            guard let rootsData = CostUsageStore.columnData(statement, at: 1),
                  (try? JSONDecoder().decode([String: Int64].self, from: rootsData)) == rootsFingerprint
            else { return nil }
        }
        if let cache {
            guard CostUsageStore.columnText(statement, at: 3) == CostUsageStore.cacheGeneration,
                  CostUsageStore.columnText(statement, at: 4) == cache.codexPricingKey,
                  CostUsageStore.columnText(statement, at: 5) == Self.cacheFingerprint(cache)
            else { return nil }
        }
        if let catalog, CostUsageStore.columnText(statement, at: 2) != catalog.fingerprint {
            return nil
        }
        return snapshot
        #else
        return nil
        #endif
    }

    func synchronize(
        snapshot: CodexLocalProjectUsageSnapshot,
        cache: CostUsageCache,
        catalog: CodexThreadCatalog,
        catalogIsComplete: Bool = true,
        rootsFingerprint: [String: Int64]) throws
    {
        #if canImport(SQLite3) || canImport(CSQLite3)
        try self.writeSources(cache, catalog: catalog, catalogIsComplete: catalogIsComplete) { db in
            try self.storeSnapshot(snapshot, cache: cache, catalog: catalog, rootsFingerprint: rootsFingerprint, db: db)
        }
        #endif
    }

    /// Imports only source deltas. Callers can then aggregate from
    /// `usageCache(roots:)` before committing a new complete snapshot.
    func synchronizeSources(
        cache: CostUsageCache,
        catalog: CodexThreadCatalog,
        catalogIsComplete: Bool = true) throws
    {
        #if canImport(SQLite3) || canImport(CSQLite3)
        try self.writeSources(cache, catalog: catalog, catalogIsComplete: catalogIsComplete)
        #endif
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private func writeSources(
        _ cache: CostUsageCache,
        catalog: CodexThreadCatalog,
        catalogIsComplete: Bool,
        storeSnapshot: (OpaquePointer) throws -> Void = { _ in }) throws
    {
        guard let db = self.open(readOnly: false) else { throw SidecarError.openFailed }
        defer { sqlite3_close(db) }
        try Self.ensureSchema(db)
        try Self.execute(db, "BEGIN IMMEDIATE")
        do {
            let generation = UUID().uuidString
            try self.upsertCatalog(catalog, generation: generation, db: db)
            if catalogIsComplete {
                try self.pruneCatalog(generation: generation, db: db)
            }
            try self.importChangedRollouts(cache, catalog: catalog, generation: generation, db: db)
            try self.markMissingRollouts(generation: generation, db: db)
            try storeSnapshot(db)
            try Self.execute(db, "COMMIT")
        } catch {
            try? Self.execute(db, "ROLLBACK")
            throw error
        }
    }
    #endif

    /// Rehydrates only the attribution fields and daily usage rows needed by
    /// the existing project aggregator. The scanner remains authoritative for
    /// JSONL cursors and token deltas; this avoids another walk of its cache.
    func usageCache(roots: [String: Int64]) throws -> CostUsageCache {
        #if canImport(SQLite3) || canImport(CSQLite3)
        guard let db = self.open(readOnly: true) else { throw SidecarError.openFailed }
        defer { sqlite3_close(db) }
        let sql = """
        SELECT r.rollout_path,
               COALESCE(c.id, r.session_id),
               COALESCE(c.cwd, r.cwd),
               COALESCE(c.title, c.preview, r.title),
               COALESCE(c.created_at_ms, r.started_at_ms),
               COALESCE(c.updated_at_ms, r.latest_activity_ms),
               COALESCE(c.model, r.last_model),
               r.forked_from_id,
               r.project_path,
               r.canonical_project_path,
               d.day,
               d.model,
               d.input_tokens,
               d.cached_input_tokens,
               d.output_tokens,
               d.cost_nanos,
               d.standard_tokens,
               d.priority_tokens
        FROM usage_rollouts r
        LEFT JOIN catalog_threads c ON c.id = r.session_id OR c.rollout_path = r.rollout_path
        JOIN usage_daily d ON d.rollout_path = r.rollout_path
        WHERE r.is_present = 1
        ORDER BY r.rollout_path, d.day, d.model
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }

        var cache = CostUsageCache()
        cache.roots = roots
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let path = CostUsageStore.columnText(statement, at: 0),
                  let day = CostUsageStore.columnText(statement, at: 10),
                  let model = CostUsageStore.columnText(statement, at: 11)
            else { continue }

            Self.readDaily(
                statement,
                day: day,
                model: model,
                into: &cache.files[path, default: Self.fileUsage(statement)])
        }
        let eventSQL = """
        SELECT e.rollout_path, e.day, e.canonical_model, e.raw_model, e.turn_id, e.event_index,
               e.timestamp_ms, e.input_tokens, e.cached_input_tokens, e.output_tokens,
               e.known_cost_nanos, e.unpriced_tokens, e.pricing_model, e.pricing_mode,
               e.reasoning_tokens
        FROM usage_events e
        JOIN usage_rollouts r ON r.rollout_path = e.rollout_path
        WHERE r.is_present = 1 AND r.event_detail_complete = 1
        ORDER BY e.rollout_path, e.event_index
        """
        guard let eventStatement = try? CostUsageStore.prepare(db, eventSQL) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(eventStatement) }
        while sqlite3_step(eventStatement) == SQLITE_ROW {
            guard let path = CostUsageStore.columnText(eventStatement, at: 0),
                  let day = CostUsageStore.columnText(eventStatement, at: 1),
                  let canonicalModel = CostUsageStore.columnText(eventStatement, at: 2)
            else { continue }
            if cache.files[path]?.codexRows == nil {
                cache.files[path]?.codexRows = []
            }
            cache.files[path]?.codexRows?.append(CostUsageScanner.CodexUsageRow(
                day: day,
                model: canonicalModel,
                rawModel: CostUsageStore.columnText(eventStatement, at: 3),
                turnID: CostUsageStore.columnText(eventStatement, at: 4),
                eventIndex: CostUsageStore.columnInt64(eventStatement, at: 5).map(Int.init),
                timestampUnixMs: CostUsageStore.columnInt64(eventStatement, at: 6),
                input: Int(sqlite3_column_int64(eventStatement, 7)),
                cached: Int(sqlite3_column_int64(eventStatement, 8)),
                output: Int(sqlite3_column_int64(eventStatement, 9)),
                reasoning: CostUsageStore.columnInt64(eventStatement, at: 14).map(Int.init),
                knownCostNanos: CostUsageStore.columnInt64(eventStatement, at: 10),
                unpricedTokens: CostUsageStore.columnInt64(eventStatement, at: 11).map(Int.init),
                pricingModel: CostUsageStore.columnText(eventStatement, at: 12),
                pricingMode: CostUsageStore.columnText(eventStatement, at: 13)))
        }
        return cache
        #else
        return CostUsageCache()
        #endif
    }

    func clear() {
        let url = self.databaseURL()
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal"))
        try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm"))
    }

    private func databaseURL() -> URL {
        let root = self.cacheRoot ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return root
            .appendingPathComponent("local-usage", isDirectory: true)
            .appendingPathComponent("codex-workspaces-v1.sqlite", isDirectory: false)
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    private func open(readOnly: Bool) -> OpaquePointer? {
        let url = self.databaseURL()
        if !readOnly {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
        }
        var db: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        sqlite3_busy_timeout(db, 250)
        if !readOnly {
            guard sqlite3_exec(db, "PRAGMA journal_mode = WAL", nil, nil, nil) == SQLITE_OK,
                  sqlite3_exec(db, "PRAGMA synchronous = NORMAL", nil, nil, nil) == SQLITE_OK
            else {
                sqlite3_close(db)
                return nil
            }
        }
        return db
    }

    private static func ensureSchema(_ db: OpaquePointer) throws {
        let current = (try? CostUsageStore.scalarInt(db, "PRAGMA user_version")) ?? 0
        guard current == 0 || current == Self.schemaVersion else {
            throw SidecarError.incompatibleSchema
        }
        guard current == 0 else { return }
        // The nullable Standard/Priority cost columns remain only to preserve the v5 schema.
        // Readers and writers intentionally ignore them; estimates are resolved from tokens.
        try Self.execute(db, """
        CREATE TABLE IF NOT EXISTS schema_meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS catalog_threads (
            id TEXT PRIMARY KEY,
            rollout_path TEXT NOT NULL,
            cwd TEXT,
            title TEXT,
            preview TEXT,
            model_provider TEXT,
            model TEXT,
            reasoning_effort TEXT,
            created_at_ms INTEGER,
            updated_at_ms INTEGER,
            archived INTEGER NOT NULL,
            source_fingerprint TEXT,
            last_seen_generation TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS usage_rollouts (
            rollout_path TEXT PRIMARY KEY,
            fingerprint TEXT NOT NULL,
            session_id TEXT,
            cwd TEXT,
            title TEXT,
            started_at_ms INTEGER,
            latest_activity_ms INTEGER,
            last_model TEXT,
            project_path TEXT,
            canonical_project_path TEXT,
            forked_from_id TEXT,
            source_mtime_ms INTEGER,
            source_size INTEGER,
            source_parsed_bytes INTEGER,
            source_session_id TEXT,
            source_producer_key TEXT,
            source_pricing_key TEXT,
            content_fingerprint TEXT,
            event_detail_complete INTEGER NOT NULL DEFAULT 0,
            is_present INTEGER NOT NULL DEFAULT 1,
            last_seen_generation TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS usage_daily (
            rollout_path TEXT NOT NULL,
            day TEXT NOT NULL,
            model TEXT NOT NULL,
            input_tokens INTEGER NOT NULL,
            cached_input_tokens INTEGER NOT NULL,
            output_tokens INTEGER NOT NULL,
            cost_nanos INTEGER,
            standard_tokens INTEGER,
            priority_tokens INTEGER,
            standard_cost_nanos INTEGER,
            priority_cost_nanos INTEGER,
            priority_surcharge_nanos INTEGER,
            PRIMARY KEY (rollout_path, day, model)
        );
        CREATE TABLE IF NOT EXISTS usage_events (
            rollout_path TEXT NOT NULL,
            event_index INTEGER NOT NULL,
            timestamp_ms INTEGER NOT NULL,
            day TEXT NOT NULL,
            canonical_model TEXT NOT NULL,
            raw_model TEXT,
            turn_id TEXT,
            input_tokens INTEGER NOT NULL,
            cached_input_tokens INTEGER NOT NULL,
            output_tokens INTEGER NOT NULL,
            known_cost_nanos INTEGER,
            unpriced_tokens INTEGER NOT NULL,
            pricing_model TEXT,
            pricing_mode TEXT,
            reasoning_tokens INTEGER,
            PRIMARY KEY (rollout_path, event_index)
        );
        CREATE TABLE IF NOT EXISTS snapshot_payloads (
            scope_signature TEXT NOT NULL,
            history_days INTEGER NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            is_complete INTEGER NOT NULL,
            payload_format_version INTEGER NOT NULL DEFAULT 1,
            payload BLOB NOT NULL,
            PRIMARY KEY (scope_signature, history_days)
        );
        CREATE TABLE IF NOT EXISTS index_state (
            scope_signature TEXT PRIMARY KEY,
            roots_fingerprint TEXT NOT NULL,
            catalog_fingerprint TEXT,
            cache_producer_key TEXT,
            pricing_key TEXT,
            cache_fingerprint TEXT,
            last_success_ms INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS usage_daily_rollout_day ON usage_daily (rollout_path, day);
        CREATE INDEX IF NOT EXISTS usage_events_timestamp ON usage_events (timestamp_ms);
        CREATE INDEX IF NOT EXISTS usage_events_model_timestamp ON usage_events (canonical_model, timestamp_ms);
        CREATE INDEX IF NOT EXISTS usage_events_turn ON usage_events (turn_id);
        CREATE INDEX IF NOT EXISTS usage_rollouts_session ON usage_rollouts (session_id);
        CREATE INDEX IF NOT EXISTS catalog_threads_rollout ON catalog_threads (rollout_path);
        """)
        try Self.execute(db, "PRAGMA user_version = \(Self.schemaVersion)")
    }

    private func upsertCatalog(
        _ catalog: CodexThreadCatalog,
        generation: String,
        db: OpaquePointer) throws
    {
        let sql = """
        INSERT INTO catalog_threads (
            id, rollout_path, cwd, title, preview, model_provider, model, reasoning_effort,
            created_at_ms, updated_at_ms, archived, source_fingerprint, last_seen_generation
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            rollout_path = excluded.rollout_path,
            cwd = excluded.cwd,
            title = excluded.title,
            preview = excluded.preview,
            model_provider = excluded.model_provider,
            model = excluded.model,
            reasoning_effort = excluded.reasoning_effort,
            created_at_ms = excluded.created_at_ms,
            updated_at_ms = excluded.updated_at_ms,
            archived = excluded.archived,
            source_fingerprint = excluded.source_fingerprint,
            last_seen_generation = excluded.last_seen_generation
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        for entry in catalog.entriesById.values {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            CostUsageStore.bind(entry.id, to: statement, at: 1)
            CostUsageStore.bind(entry.rolloutPath, to: statement, at: 2)
            CostUsageStore.bind(entry.cwd, to: statement, at: 3)
            CostUsageStore.bind(entry.title, to: statement, at: 4)
            CostUsageStore.bind(entry.preview, to: statement, at: 5)
            CostUsageStore.bind(entry.modelProvider, to: statement, at: 6)
            CostUsageStore.bind(entry.model, to: statement, at: 7)
            CostUsageStore.bind(entry.reasoningEffort, to: statement, at: 8)
            CostUsageStore.bind(entry.createdAtUnixMs, to: statement, at: 9)
            CostUsageStore.bind(entry.updatedAtUnixMs, to: statement, at: 10)
            sqlite3_bind_int(statement, 11, entry.archived ? 1 : 0)
            CostUsageStore.bind(catalog.fingerprint, to: statement, at: 12)
            CostUsageStore.bind(generation, to: statement, at: 13)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw SidecarError.writeFailed }
        }
    }

    /// A complete catalog generation is authoritative: entries absent from it
    /// must no longer override rollout-derived metadata. Unavailable reads
    /// deliberately skip this deletion so the last-good attribution remains.
    private func pruneCatalog(generation: String, db: OpaquePointer) throws {
        guard let statement = try? CostUsageStore.prepare(
            db,
            "DELETE FROM catalog_threads WHERE last_seen_generation != ?")
        else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(generation, to: statement, at: 1)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.sqliteFailure(db) }
    }

    private func importChangedRollouts(
        _ cache: CostUsageCache,
        catalog: CodexThreadCatalog,
        generation: String,
        db: OpaquePointer) throws
    {
        let existing = try Self.existingRolloutSourceIdentities(db: db)
        guard let touchStatement = try? CostUsageStore.prepare(
            db,
            "UPDATE usage_rollouts SET is_present = 1, last_seen_generation = ? WHERE rollout_path = ?")
        else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(touchStatement) }

        for (path, usage) in cache.files {
            let identity = RolloutSourceIdentity.from(usage, cache: cache)
            if existing[path] == identity {
                try Self.touchRollout(path: path, generation: generation, statement: touchStatement)
                continue
            }
            let catalogEntry = catalog.entry(
                sessionId: usage.codexSession?.sessionId ?? usage.sessionId,
                rolloutPath: path)
            try Self.deleteUsage(path: path, db: db)
            let complete = Self.hasCompleteEventDetail(usage)
            try Self.upsertRollout(
                path: path,
                usage: usage,
                catalogEntry: catalogEntry,
                identity: identity,
                eventDetailComplete: complete,
                generation: generation,
                db: db)
            try Self.insertDaily(path: path, usage: usage, db: db)
            if complete, let rows = usage.codexRows {
                try Self.insertEvents(path: path, rows: rows, db: db)
            }
        }
    }

    private func markMissingRollouts(generation: String, db: OpaquePointer) throws {
        guard let statement = try? CostUsageStore.prepare(
            db,
            "UPDATE usage_rollouts SET is_present = 0 WHERE last_seen_generation != ?")
        else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(generation, to: statement, at: 1)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw SidecarError.writeFailed }
    }

    private func storeSnapshot(
        _ snapshot: CodexLocalProjectUsageSnapshot,
        cache: CostUsageCache,
        catalog: CodexThreadCatalog,
        rootsFingerprint: [String: Int64],
        db: OpaquePointer) throws
    {
        let data = try JSONEncoder.codexLocalProjectUsageSidecar.encode(snapshot)
        let updatedAt = Int64((snapshot.updatedAt.timeIntervalSince1970 * 1000).rounded())
        let sql = """
        INSERT INTO snapshot_payloads (
            scope_signature, history_days, updated_at_ms, is_complete, payload_format_version, payload
        ) VALUES (?, ?, ?, 1, ?, ?)
        ON CONFLICT(scope_signature, history_days) DO UPDATE SET
            updated_at_ms = excluded.updated_at_ms,
            is_complete = 1,
            payload_format_version = excluded.payload_format_version,
            payload = excluded.payload
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(snapshot.scopeSignature, to: statement, at: 1)
        sqlite3_bind_int64(statement, 2, Int64(snapshot.historyDays))
        sqlite3_bind_int64(statement, 3, updatedAt)
        sqlite3_bind_int(statement, 4, Int32(Self.snapshotPayloadFormatVersion))
        CostUsageStore.bind(data, to: statement, at: 5)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw SidecarError.writeFailed }

        let stateSQL = """
        INSERT INTO index_state (
            scope_signature, roots_fingerprint, catalog_fingerprint, cache_producer_key, pricing_key, cache_fingerprint,
            last_success_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(scope_signature) DO UPDATE SET
            roots_fingerprint = excluded.roots_fingerprint,
            catalog_fingerprint = COALESCE(excluded.catalog_fingerprint, index_state.catalog_fingerprint),
            cache_producer_key = excluded.cache_producer_key,
            pricing_key = excluded.pricing_key,
            cache_fingerprint = excluded.cache_fingerprint,
            last_success_ms = excluded.last_success_ms
        """
        guard let state = try? CostUsageStore.prepare(db, stateSQL) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(state) }
        CostUsageStore.bind(snapshot.scopeSignature, to: state, at: 1)
        let rootsData = try JSONEncoder().encode(rootsFingerprint)
        CostUsageStore.bind(rootsData, to: state, at: 2)
        CostUsageStore.bind(catalog.fingerprint, to: state, at: 3)
        CostUsageStore.bind(CostUsageStore.cacheGeneration, to: state, at: 4)
        CostUsageStore.bind(cache.codexPricingKey, to: state, at: 5)
        CostUsageStore.bind(Self.cacheFingerprint(cache), to: state, at: 6)
        sqlite3_bind_int64(state, 7, updatedAt)
        guard sqlite3_step(state) == SQLITE_DONE else { throw SidecarError.writeFailed }
    }

    // Source fields remain explicit so the sidecar never reconstructs parser state.
    // swiftlint:disable:next function_parameter_count
    private static func upsertRollout(
        path: String,
        usage: CostUsageFileUsage,
        catalogEntry: CodexThreadCatalogEntry?,
        identity: RolloutSourceIdentity,
        eventDetailComplete: Bool,
        generation: String,
        db: OpaquePointer) throws
    {
        let session = usage.codexSession
        let sql = """
        INSERT INTO usage_rollouts (
            rollout_path, fingerprint, session_id, cwd, title, started_at_ms, latest_activity_ms, last_model,
            project_path, canonical_project_path, forked_from_id,
            source_mtime_ms, source_size, source_parsed_bytes, source_session_id, source_producer_key,
            source_pricing_key, content_fingerprint, event_detail_complete, is_present, last_seen_generation
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?)
        ON CONFLICT(rollout_path) DO UPDATE SET
            fingerprint = excluded.fingerprint,
            session_id = COALESCE(excluded.session_id, usage_rollouts.session_id),
            cwd = COALESCE(excluded.cwd, usage_rollouts.cwd),
            title = COALESCE(excluded.title, usage_rollouts.title),
            started_at_ms = COALESCE(excluded.started_at_ms, usage_rollouts.started_at_ms),
            latest_activity_ms = COALESCE(excluded.latest_activity_ms, usage_rollouts.latest_activity_ms),
            last_model = COALESCE(excluded.last_model, usage_rollouts.last_model),
            project_path = COALESCE(excluded.project_path, usage_rollouts.project_path),
            canonical_project_path = COALESCE(excluded.canonical_project_path, usage_rollouts.canonical_project_path),
            forked_from_id = COALESCE(excluded.forked_from_id, usage_rollouts.forked_from_id),
            source_mtime_ms = excluded.source_mtime_ms,
            source_size = excluded.source_size,
            source_parsed_bytes = excluded.source_parsed_bytes,
            source_session_id = excluded.source_session_id,
            source_producer_key = excluded.source_producer_key,
            source_pricing_key = excluded.source_pricing_key,
            content_fingerprint = excluded.content_fingerprint,
            event_detail_complete = excluded.event_detail_complete,
            is_present = 1,
            last_seen_generation = excluded.last_seen_generation
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        CostUsageStore.bind(path, to: statement, at: 1)
        CostUsageStore.bind(identity.legacyFingerprint, to: statement, at: 2)
        CostUsageStore.bind(catalogEntry?.id ?? session?.sessionId ?? usage.sessionId, to: statement, at: 3)
        CostUsageStore.bind(catalogEntry?.cwd ?? session?.cwd, to: statement, at: 4)
        CostUsageStore.bind(catalogEntry?.title ?? session?.title, to: statement, at: 5)
        CostUsageStore.bind(catalogEntry?.createdAtUnixMs ?? session?.startedAtUnixMs, to: statement, at: 6)
        CostUsageStore.bind(catalogEntry?.updatedAtUnixMs ?? session?.latestActivityUnixMs, to: statement, at: 7)
        CostUsageStore.bind(catalogEntry?.model ?? usage.lastModel, to: statement, at: 8)
        CostUsageStore.bind(usage.projectPath, to: statement, at: 9)
        CostUsageStore.bind(usage.canonicalProjectPath, to: statement, at: 10)
        CostUsageStore.bind(
            catalogEntry == nil ? session?.forkedFromId ?? usage.forkedFromId : usage.forkedFromId,
            to: statement,
            at: 11)
        sqlite3_bind_int64(statement, 12, identity.mtimeUnixMs)
        sqlite3_bind_int64(statement, 13, identity.size)
        sqlite3_bind_int64(statement, 14, identity.parsedBytes)
        CostUsageStore.bind(identity.sessionID, to: statement, at: 15)
        CostUsageStore.bind(identity.producerKey, to: statement, at: 16)
        CostUsageStore.bind(identity.pricingKey, to: statement, at: 17)
        CostUsageStore.bind(identity.contentFingerprint, to: statement, at: 18)
        sqlite3_bind_int(statement, 19, eventDetailComplete ? 1 : 0)
        CostUsageStore.bind(generation, to: statement, at: 20)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.sqliteFailure(db) }
    }

    private static func insertDaily(path: String, usage: CostUsageFileUsage, db: OpaquePointer) throws {
        let sql = """
        INSERT INTO usage_daily (
            rollout_path, day, model, input_tokens, cached_input_tokens, output_tokens, cost_nanos,
            standard_tokens, priority_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        for (day, models) in usage.days {
            for (model, values) in models {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                CostUsageStore.bind(path, to: statement, at: 1)
                CostUsageStore.bind(day, to: statement, at: 2)
                CostUsageStore.bind(model, to: statement, at: 3)
                sqlite3_bind_int64(statement, 4, Int64(max(0, values[safe: 0] ?? 0)))
                sqlite3_bind_int64(statement, 5, Int64(max(0, values[safe: 1] ?? 0)))
                sqlite3_bind_int64(statement, 6, Int64(max(0, values[safe: 2] ?? 0)))
                // Preserve only source-authoritative money in the sidecar.
                CostUsageStore.bind(usage.codexCostNanos?[day]?[model], to: statement, at: 7)
                CostUsageStore.bind(usage.codexStandardTokens?[day]?[model], to: statement, at: 8)
                CostUsageStore.bind(usage.codexPriorityTokens?[day]?[model], to: statement, at: 9)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.sqliteFailure(db) }
            }
        }
    }

    private static func insertEvents(path: String, rows: [CostUsageScanner.CodexUsageRow], db: OpaquePointer) throws {
        let sql = """
        INSERT INTO usage_events (
            rollout_path, event_index, timestamp_ms, day, canonical_model, raw_model, turn_id,
            input_tokens, cached_input_tokens, output_tokens, known_cost_nanos, unpriced_tokens,
            pricing_model, pricing_mode, reasoning_tokens
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(rollout_path, event_index) DO UPDATE SET
            timestamp_ms = excluded.timestamp_ms,
            day = excluded.day,
            canonical_model = excluded.canonical_model,
            raw_model = excluded.raw_model,
            turn_id = excluded.turn_id,
            input_tokens = excluded.input_tokens,
            cached_input_tokens = excluded.cached_input_tokens,
            output_tokens = excluded.output_tokens,
            known_cost_nanos = excluded.known_cost_nanos,
            unpriced_tokens = excluded.unpriced_tokens,
            pricing_model = excluded.pricing_model,
            pricing_mode = excluded.pricing_mode,
            reasoning_tokens = excluded.reasoning_tokens
        """
        guard let statement = try? CostUsageStore.prepare(db, sql) else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        for row in rows {
            guard let eventIndex = row.eventIndex, let timestampUnixMs = row.timestampUnixMs else { continue }
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            CostUsageStore.bind(path, to: statement, at: 1)
            sqlite3_bind_int64(statement, 2, Int64(eventIndex))
            sqlite3_bind_int64(statement, 3, timestampUnixMs)
            CostUsageStore.bind(row.day, to: statement, at: 4)
            CostUsageStore.bind(row.model, to: statement, at: 5)
            CostUsageStore.bind(row.rawModel, to: statement, at: 6)
            CostUsageStore.bind(row.turnID, to: statement, at: 7)
            sqlite3_bind_int64(statement, 8, Int64(max(0, row.input)))
            sqlite3_bind_int64(statement, 9, Int64(max(0, row.cached)))
            sqlite3_bind_int64(statement, 10, Int64(max(0, row.output)))
            CostUsageStore.bind(row.knownCostNanos, to: statement, at: 11)
            sqlite3_bind_int64(statement, 12, Int64(max(0, row.unpricedTokens ?? 0)))
            CostUsageStore.bind(row.pricingModel, to: statement, at: 13)
            CostUsageStore.bind(row.pricingMode, to: statement, at: 14)
            CostUsageStore.bind(row.reasoning.map(Int64.init), to: statement, at: 15)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.sqliteFailure(db) }
        }
    }

    private static func deleteUsage(path: String, db: OpaquePointer) throws {
        for table in ["usage_daily", "usage_events"] {
            guard let statement = try? CostUsageStore.prepare(db, "DELETE FROM \(table) WHERE rollout_path = ?")
            else { throw SidecarError.statementFailed }
            defer { sqlite3_finalize(statement) }
            CostUsageStore.bind(path, to: statement, at: 1)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.sqliteFailure(db) }
        }
    }

    private static func hasCompleteEventDetail(_ usage: CostUsageFileUsage) -> Bool {
        guard let rows = usage.codexRows, !rows.isEmpty else { return usage.days.isEmpty }
        return rows.allSatisfy { $0.eventIndex != nil && $0.timestampUnixMs != nil }
    }

    private static func touchRollout(path: String, generation: String, statement: OpaquePointer) throws {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        CostUsageStore.bind(generation, to: statement, at: 1)
        CostUsageStore.bind(path, to: statement, at: 2)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw SidecarError.writeFailed }
    }

    private static func existingRolloutSourceIdentities(
        db: OpaquePointer) throws -> [String: RolloutSourceIdentity]
    {
        guard let statement = try? CostUsageStore.prepare(
            db,
            """
            SELECT rollout_path, source_mtime_ms, source_size, source_parsed_bytes, source_session_id,
                   source_producer_key, source_pricing_key, content_fingerprint
            FROM usage_rollouts
            WHERE event_detail_complete = 1
            """)
        else { throw SidecarError.statementFailed }
        defer { sqlite3_finalize(statement) }
        var identities: [String: RolloutSourceIdentity] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let path = CostUsageStore.columnText(statement, at: 0),
                  let contentFingerprint = CostUsageStore.columnText(statement, at: 7)
            else { continue }
            identities[path] = RolloutSourceIdentity(
                mtimeUnixMs: CostUsageStore.columnInt64(statement, at: 1) ?? Int64.min,
                size: CostUsageStore.columnInt64(statement, at: 2) ?? Int64.min,
                parsedBytes: CostUsageStore.columnInt64(statement, at: 3) ?? Int64.min,
                sessionID: CostUsageStore.columnText(statement, at: 4) ?? "",
                producerKey: CostUsageStore.columnText(statement, at: 5) ?? "",
                pricingKey: CostUsageStore.columnText(statement, at: 6) ?? "",
                contentFingerprint: contentFingerprint)
        }
        return identities
    }

    private static func cacheFingerprint(_ cache: CostUsageCache) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for (path, usage) in cache.files.sorted(by: { $0.key < $1.key }) {
            let identity = RolloutSourceIdentity.from(usage, cache: cache)
            for byte in "\(path)|\(identity.legacyFingerprint)\n".utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
        }
        return String(hash, radix: 16)
    }

    private static func readDaily(
        _ statement: OpaquePointer,
        day: String,
        model: String,
        into usage: inout CostUsageFileUsage)
    {
        usage.days[day, default: [:]][model] = [
            Int(sqlite3_column_int64(statement, 12)),
            Int(sqlite3_column_int64(statement, 13)),
            Int(sqlite3_column_int64(statement, 14)),
        ]
        func assign<T: FixedWidthInteger>(_ column: Int32, to map: inout [String: [String: T]]?) {
            guard let value = CostUsageStore.columnInt64(statement, at: column) else { return }
            if map == nil { map = [:] }
            map?[day, default: [:]][model] = T(value)
        }

        // This legacy-named field carries only source-authoritative cost; estimates resolve on read.
        assign(15, to: &usage.codexCostNanos)
        assign(16, to: &usage.codexStandardTokens)
        assign(17, to: &usage.codexPriorityTokens)
    }

    private static func fileUsage(_ statement: OpaquePointer) -> CostUsageFileUsage {
        let sessionId = CostUsageStore.columnText(statement, at: 1)
        let forkedFromId = CostUsageStore.columnText(statement, at: 7)
        return CostUsageFileUsage(
            mtimeUnixMs: 0,
            size: 0,
            days: [:],
            lastModel: CostUsageStore.columnText(statement, at: 6),
            sessionId: sessionId,
            forkedFromId: forkedFromId,
            projectPath: CostUsageStore.columnText(statement, at: 8),
            canonicalProjectPath: CostUsageStore.columnText(statement, at: 9),
            codexCostCacheComplete: true,
            codexSession: CostUsageCodexSessionMetadata(
                sessionId: sessionId,
                forkedFromId: forkedFromId,
                cwd: CostUsageStore.columnText(statement, at: 2),
                title: CostUsageStore.columnText(statement, at: 3),
                startedAtUnixMs: CostUsageStore.columnInt64(statement, at: 4),
                latestActivityUnixMs: CostUsageStore.columnInt64(statement, at: 5)))
    }

    private static func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw SidecarError.writeFailed }
    }

    private static func sqliteFailure(_ db: OpaquePointer) -> SidecarError {
        guard let message = sqlite3_errmsg(db) else { return .writeFailed }
        return .sqlite(String(cString: message))
    }

    private enum SidecarError: Error {
        case openFailed
        case incompatibleSchema
        case statementFailed
        case writeFailed
        case sqlite(String)
    }
    #endif
}

extension JSONDecoder {
    static var codexLocalProjectUsageSidecar: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }
}

extension JSONEncoder {
    static var codexLocalProjectUsageSidecar: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        return encoder
    }
}
