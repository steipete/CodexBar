import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore
#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif

struct AntigravityLocalBreakdownsTests {
    private typealias Fixture = AntigravityLocalFixture

    @Test
    func `trajectory metadata decodes file URIs with exact precedence and rejects invalid URIs`() throws {
        let primaryOnly = Self.trajectoryMetadataBlob(field1Sub1: "file:///Users/dev/project-one")
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(primaryOnly) == "/Users/dev/project-one")

        let allThree = Self.trajectoryMetadataBlob(
            field1Sub1: "file:///Users/dev/project-primary",
            field1Sub2: "file:///Users/dev/project-repo",
            field7: "file:///Users/dev/project-root")
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(allThree) == "/Users/dev/project-primary")

        let rootOverRepo = Self.trajectoryMetadataBlob(
            field1Sub1: nil,
            field1Sub2: "file:///Users/dev/project-repo",
            field7: "file:///Users/dev/project-root")
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(rootOverRepo) == "/Users/dev/project-root")

        let repoFallback = Self.trajectoryMetadataBlob(
            field1Sub1: nil,
            field1Sub2: "file:///Users/dev/project-repo",
            field7: nil)
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(repoFallback) == "/Users/dev/project-repo")

        let localhostAndDots = Self.trajectoryMetadataBlob(
            field1Sub1: "file://localhost/Users/dev/nested/../project-clean")
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(localhostAndDots) == "/Users/dev/project-clean")

        // Invalid #1.#1 URI falls through to valid #7 URI.
        let invalidPrimaryFallsBack = Self.trajectoryMetadataBlob(
            field1Sub1: "https://example.com/not-local",
            field1Sub2: "file:///Users/dev/project-repo",
            field7: "file:///Users/dev/project-root")
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(invalidPrimaryFallsBack)
            == "/Users/dev/project-root")

        // Reject non-file://, remote host, empty, and scheme-only URIs.
        for rejected in [
            "https://example.com/repo",
            "http://localhost/repo",
            "file://remote-host/share/repo",
            "",
            "   ",
            "file://",
            "/Users/dev/raw-path-without-scheme",
        ] {
            #expect(AntigravityProtoReader.localFilePath(from: rejected) == nil)
            let blob = Self.trajectoryMetadataBlob(field1Sub1: rejected, field1Sub2: rejected, field7: rejected)
            #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(blob) == nil)
        }

        // Percent-encoded paths, trailing slashes, uppercase scheme/localhost, and root path normalize consistently.
        #expect(AntigravityProtoReader.localFilePath(from: "file:///Users/dev/my%20project") == "/Users/dev/my project")
        #expect(AntigravityProtoReader
            .localFilePath(from: "file:///Users/dev/my%20project/") == "/Users/dev/my project")
        #expect(AntigravityProtoReader.localFilePath(from: "file:///Users/dev/repo/") == "/Users/dev/repo")
        #expect(AntigravityProtoReader.localFilePath(from: "FILE:///Users/dev/repo") == "/Users/dev/repo")
        #expect(AntigravityProtoReader.localFilePath(from: "file://LOCALHOST/Users/dev/repo/") == "/Users/dev/repo")
        #expect(AntigravityProtoReader.localFilePath(from: "FILE://LOCALHOST/Users/dev/my%20project/")
            == "/Users/dev/my project")
        #expect(AntigravityProtoReader.localFilePath(from: "file:///") == "/")
    }

    @Test
    func `trailing slash and percent encoded uris merge into same project and malformed proto fails soft`()
        async throws
    {
        let fixture = try Fixture()
        let encodedDB = try fixture.database("session-encoded", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(
            at: encodedDB,
            blob: Self.trajectoryMetadataBlob(field1Sub1: "file:///Users/dev/my%20repo/"))

        let uppercaseDB = try fixture.database("session-uppercase", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(
            at: uppercaseDB,
            blob: Self.trajectoryMetadataBlob(field7: "FILE://LOCALHOST/Users/dev/my%20repo"))

        // Truncated outer protobuf after a valid #1.#1 prefix must fail soft to Unknown project.
        let validPrefix = Self.trajectoryMetadataBlob(field1Sub1: "file:///Users/dev/should-not-commit")
        let outerTruncated = validPrefix + [0x22, 0x10, 0x01, 0x02]
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(outerTruncated) == nil)
        let outerTruncDB = try fixture.database("session-outer-trunc", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(at: outerTruncDB, blob: outerTruncated)

        // Truncated inner field #1 message must fail soft to Unknown project.
        let innerTruncated = Fixture.message(1, [0x0A, 0x1E, 0x66, 0x69, 0x6C, 0x65])
        #expect(try AntigravityProtoReader.parseTrajectoryProjectPath(innerTruncated) == nil)
        let innerTruncDB = try fixture.database("session-inner-trunc", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(at: innerTruncDB, blob: innerTruncated)

        // Empty 0-byte BLOB fails soft to Unknown project without marking scan incomplete.
        let emptyBlobDB = try fixture.database("session-empty-blob", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(at: emptyBlobDB, blob: [])

        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.projectPathsBySession["session-encoded"] == "/Users/dev/my repo")
        #expect(report.projectPathsBySession["session-uppercase"] == "/Users/dev/my repo")
        #expect(report.projectPathsBySession["session-outer-trunc"] == nil)
        #expect(report.projectPathsBySession["session-inner-trunc"] == nil)
        #expect(report.projectPathsBySession["session-empty-blob"] == nil)

        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.detailsAreComplete)
        #expect(snapshot.projects.count == 2)
        let mergedProject = try #require(snapshot.projects.first { $0.path == "/Users/dev/my repo" })
        #expect(mergedProject.name == "my repo")
        #expect(mergedProject.totalTokens == 374)
        let unknownProject = try #require(snapshot.projects.first { $0.path == nil })
        #expect(unknownProject.totalTokens == 561)
    }

    @Test
    func `cross db same session deduplication and summary workspace fallback behavior`() async throws {
        let fixture = try Fixture()
        // Same session stem across two roots: first root wins for projectPath when both have metadata,
        // while identical events deduplicate cleanly without inflating totals.
        let root0Dup = try fixture.database(
            "session-dup",
            rootIndex: 0,
            blobs: [Fixture.blob(model: "fixture-model-a", response: "resp-dup")])
        try Self.insertTrajectoryMetadata(
            at: root0Dup,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-first"))

        let root1Dup = try fixture.database(
            "session-dup",
            rootIndex: 1,
            blobs: [Fixture.blob(model: "fixture-model-a", response: "resp-dup")])
        try Self.insertTrajectoryMetadata(
            at: root1Dup,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-second"))

        // When first root lacks trajectory_metadata_blob, second root populates projectPath.
        _ = try fixture.database(
            "session-fill",
            rootIndex: 0,
            blobs: [Fixture.blob(model: "fixture-model-a", response: "resp-fill")])
        let root1Fill = try fixture.database(
            "session-fill",
            rootIndex: 1,
            blobs: [Fixture.blob(model: "fixture-model-a", response: "resp-fill")])
        try Self.insertTrajectoryMetadata(
            at: root1Fill,
            blob: Self.trajectoryMetadataBlob(field1Sub1: "file:///Users/dev/project-second-only"))

        // Session with no trajectory_metadata_blob stays Unknown project even if conversation_summaries.db
        // carries workspace_uris.
        _ = try fixture.database(
            "session-summary-only",
            rootIndex: 0,
            blobs: [Fixture.blob(model: "fixture-model-a", response: "resp-summary")])

        let summaryDBURL = fixture.root
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
        try Self.createConversationSummariesDB(at: summaryDBURL, rows: [
            (
                id: "session-summary-only",
                title: "Summary title",
                preview: "",
                workspaceURIs: #"["file:///Users/dev/ignored-summary-uri"]"#),
        ])

        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.detailsAreComplete)
        #expect(snapshot.last30DaysTokens == 561)
        let sessionsByID = Dictionary(uniqueKeysWithValues: snapshot.sessions.map { ($0.sessionID, $0) })
        #expect(sessionsByID["session-dup"]?.projectPath == "/Users/dev/project-first")
        #expect(sessionsByID["session-fill"]?.projectPath == "/Users/dev/project-second-only")
        #expect(sessionsByID["session-summary-only"]?.projectPath == nil)
        #expect(sessionsByID["session-summary-only"]?.title == "Summary title")
    }

    @Test
    func `checked sum boundary marks details incomplete without overflow`() throws {
        let dayOne = AntigravityProtoReader.ParsedTurn(
            usage: .init(newInput: Int.max - 10, cacheRead: 0, output: 0, reasoning: 0),
            timestampMs: 1_787_832_000_000,
            model: "fixture-model-a")
        let dayTwo = AntigravityProtoReader.ParsedTurn(
            usage: .init(newInput: 50, cacheRead: 0, output: 0, reasoning: 0),
            timestampMs: 1_787_745_600_000,
            model: "fixture-model-a")
        let event1 = try #require(AntigravityLocalReader.Event(
            session: "session-overflow",
            row: 0,
            turn: dayOne,
            cacheWrite: 0))
        let event2 = try #require(AntigravityLocalReader.Event(
            session: "session-overflow",
            row: 1,
            turn: dayTwo,
            cacheWrite: 0))
        let reportResult = AntigravityLocalReader.DailyReportResult(
            report: .init(data: [], summary: nil),
            coverage: .complete,
            statistics: .init(),
            reconciledEvents: [event1, event2],
            projectPathsBySession: ["session-overflow": "/Users/dev/project-overflow"])

        let breakdowns = try AntigravityLocalBreakdowns.build(
            from: reportResult,
            allowedDays: ["2026-08-27", "2026-08-26"],
            calendar: Fixture.calendar,
            pricing: nil)
        #expect(!breakdowns.isComplete)
        #expect(breakdowns.sessions.count == 1)
        #expect(breakdowns.sessions.first?.totalTokens == nil)
        #expect(breakdowns.sessions.first?.inputTokens == nil)
        #expect(breakdowns.projects.count == 1)
        #expect(breakdowns.projects.first?.totalTokens == nil)
    }

    @Test
    func `workspaceless databases stay complete and roll into unknown project`() async throws {
        let fixture = try Fixture()
        // DB without trajectory_metadata_blob table at all.
        try fixture.database("session-no-table", blobs: [Fixture.blob(model: "fixture-model-a")])
        // DB with trajectory_metadata_blob table but no URI in payload.
        let emptyMetaURL = try fixture.database("session-empty-uri", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(at: emptyMetaURL, blob: Self.trajectoryMetadataBlob(
            field1Sub1: nil,
            field1Sub2: nil,
            field7: nil))

        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.projectPathsBySession.isEmpty)

        let snapshot = try await fixture.snapshot()
        #expect(snapshot.historyCoverageIsEstablished)
        #expect(snapshot.detailsAreComplete)
        #expect(snapshot.projects.count == 1)
        let unknownProject = try #require(snapshot.projects.first)
        #expect(unknownProject.name == CostUsageProjectBreakdown.unknownProjectName)
        #expect(unknownProject.path == nil)
        #expect(unknownProject.totalTokens == 374)
        #expect(snapshot.sessions.count == 2)
        #expect(snapshot.sessions.allSatisfy { $0.projectPath == nil && $0.projectName == nil })
    }

    @Test
    func `oversized or non blob trajectory metadata fails soft without scan exhaustion`() throws {
        let fixture = try Fixture()

        // 1. Non-blob data column (TEXT instead of BLOB).
        let textDB = try fixture.database("session-text-meta", blobs: [Fixture.blob(model: "fixture-model-a")])
        let textConn = try Fixture.open(textDB)
        try Fixture.execute(textConn, "CREATE TABLE trajectory_metadata_blob (id TEXT PRIMARY KEY, data BLOB)")
        try Fixture.execute(
            textConn,
            "INSERT INTO trajectory_metadata_blob (id, data) VALUES ('main', 'file:///Users/dev/ignored')")
        sqlite3_close(textConn)

        // 2. Oversized blob (> 1 MiB metadataBlobBytes cap).
        let oversizedDB = try fixture.database("session-oversized", blobs: [Fixture.blob(model: "fixture-model-a")])
        let hugeText = String(repeating: "a", count: 1_100_000)
        let hugeBlob = Fixture.message(4, Array(hugeText.utf8))
            + Self.trajectoryMetadataBlob(field7: "file:///Users/dev/too-large")
        try Self.insertTrajectoryMetadata(at: oversizedDB, blob: hugeBlob)

        let report = try fixture.report()
        #expect(report.coverage == .complete)
        #expect(report.projectPathsBySession["session-text-meta"] == nil)
        #expect(report.projectPathsBySession["session-oversized"] == nil)

        // 3. Tight blobBytes clamps metadataPayloadLimit below metadata size and fails soft without exhausting,
        // while tight databaseBytes for required usage never starves optional metadata.
        let tightFixture = try Fixture()
        let genBlob = Fixture.blob(model: "fixture-model-a")
        let tightDB = try tightFixture.database("session-tight-budget", blobs: [genBlob])
        let paddedMeta = Fixture.message(4, Array(String(repeating: "x", count: 256).utf8))
            + Self.trajectoryMetadataBlob(field7: "file:///Users/dev/tight-budget")
        try Self.insertTrajectoryMetadata(at: tightDB, blob: paddedMeta)

        var tightBlobLimits = AntigravityLocalReader.Limits()
        tightBlobLimits.blobBytes = max(genBlob.count, 128)
        let tightBlobReport = try tightFixture.report(limits: tightBlobLimits)
        #expect(tightBlobReport.coverage == .complete)
        #expect(tightBlobReport.projectPathsBySession["session-tight-budget"] == nil)

        var tightDBLimits = AntigravityLocalReader.Limits()
        tightDBLimits.databaseBytes = genBlob.count
        let tightDBReport = try tightFixture.report(limits: tightDBLimits)
        #expect(tightDBReport.coverage == .complete)
        #expect(tightDBReport.projectPathsBySession["session-tight-budget"] == "/Users/dev/tight-budget")
    }

    @Test
    func `optional trajectory metadata does not starve required usage reads across multiple databases`() throws {
        let fixture = try Fixture()
        let genBlob = Fixture.blob(model: "fixture-model-a", label: "label-000001a")
        #expect(genBlob.count == 64)
        let metaBlob = Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-alpha-00000")
        #expect(metaBlob.count == 39)

        let firstDB = try fixture.database("session-first", blobs: [genBlob])
        try Self.insertTrajectoryMetadata(at: firstDB, blob: metaBlob)
        let secondDB = try fixture.database("session-second", blobs: [genBlob])
        try Self.insertTrajectoryMetadata(at: secondDB, blob: metaBlob)

        // Required usage is 64 + 64 = 128 <= 144, whereas charging metadata (64 + 39 + 64 = 167 > 144) would exhaust.
        var limits = AntigravityLocalReader.Limits()
        limits.bytes = 144
        let report = try fixture.report(limits: limits)
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 374)
        #expect(report.statistics.attemptedBytes == 128)
        #expect(report.projectPathsBySession["session-first"] == "/Users/dev/project-alpha-00000")
        #expect(report.projectPathsBySession["session-second"] == "/Users/dev/project-alpha-00000")

        let breakdowns = try AntigravityLocalBreakdowns.build(
            from: report,
            allowedDays: Set(report.report.data.map(\.date)),
            calendar: Fixture.calendar,
            pricing: nil)
        #expect(breakdowns.isComplete)
        #expect(breakdowns.sessions.count == 2)
        #expect(breakdowns.projects.compactMap(\.totalTokens).reduce(0, +) == 374)

        // Exhausting the separate metadata corpus allowance fails soft for later DB metadata while keeping usage.
        let budget = AntigravityLocalReader.Budget(limits: limits, cancellation: {})
        let cappedSource = try AntigravityLocalReader.readDatabases(
            [firstDB, secondDB],
            budget: budget,
            metadataCorpusBytes: 40)
        #expect(cappedSource.isComplete)
        #expect(cappedSource.events.count == 2)
        #expect(cappedSource.projectPathsBySession["session-first"] == "/Users/dev/project-alpha-00000")
        #expect(cappedSource.projectPathsBySession["session-second"] == nil)
    }

    @Test
    func `conversation summaries enrich titles best effort and fail soft when missing locked or corrupt`()
        async throws
    {
        // Happy path: title, preview fallback, and 256-char bound.
        let fixture = try Fixture()
        let urlA = try fixture.database("session-titled", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(
            at: urlA,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-alpha"))
        let urlB = try fixture.database("session-preview", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(
            at: urlB,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-alpha"))
        let urlC = try fixture.database("session-long-title", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(
            at: urlC,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-alpha"))

        let summaryDBURL = fixture.root
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
        try Self.createConversationSummariesDB(at: summaryDBURL, rows: [
            (id: "session-titled", title: "  Fix breakdown math  ", preview: "Unused preview", workspaceURIs: "[]"),
            (id: "session-preview", title: "   ", preview: "  Fallback preview line  ", workspaceURIs: "[]"),
            (id: "session-long-title", title: String(repeating: "z", count: 320), preview: "", workspaceURIs: "[]"),
        ])

        let enriched = try await fixture.snapshot()
        let sessionsByID = Dictionary(uniqueKeysWithValues: enriched.sessions.map { ($0.sessionID, $0) })
        #expect(sessionsByID["session-titled"]?.title == "Fix breakdown math")
        #expect(sessionsByID["session-preview"]?.title == "Fallback preview line")
        #expect(sessionsByID["session-long-title"]?.title == String(repeating: "z", count: 256))
        #expect(enriched.detailsAreComplete)
        #expect(enriched.last30DaysTokens == 561)

        // Missing conversation_summaries.db leaves titles nil with complete coverage and identical totals.
        try FileManager.default.removeItem(at: summaryDBURL)
        let missing = try await fixture.snapshot()
        #expect(missing.sessions.allSatisfy { $0.title == nil })
        #expect(missing.detailsAreComplete)
        #expect(missing.historyCoverageIsEstablished)
        #expect(missing.last30DaysTokens == 561)

        // Corrupt conversation_summaries.db in CLI home (outside reader databaseRoots) fails soft end-to-end.
        let cliSummaryDBURL = fixture.root
            .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db", isDirectory: false)
        try FileManager.default.createDirectory(
            at: cliSummaryDBURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        try Data("not-a-sqlite-database".utf8).write(to: cliSummaryDBURL, options: .atomic)
        let corrupt = try await fixture.snapshot()
        #expect(corrupt.sessions.allSatisfy { $0.title == nil })
        #expect(corrupt.detailsAreComplete)
        #expect(corrupt.historyCoverageIsEstablished)
        #expect(corrupt.last30DaysTokens == 561)

        // Locked conversation_summaries.db fails soft after at most one busy wait without stalling per session.
        let lockedFixture = try Fixture()
        let lockedSessionIDs = (1...25).map { String(format: "session-locked-%02d", $0) }
        for sessionID in lockedSessionIDs {
            let dbURL = try lockedFixture.database(sessionID, blobs: [Fixture.blob(model: "fixture-model-a")])
            try Self.insertTrajectoryMetadata(
                at: dbURL,
                blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-locked"))
        }
        let lockedSummaryURL = lockedFixture.root
            .appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db", isDirectory: false)
        try Self.createConversationSummariesDB(
            at: lockedSummaryURL,
            rows: lockedSessionIDs.map { (id: $0, title: "Locked title", preview: "", workspaceURIs: "[]") })
        let lockConn = try Fixture.open(lockedSummaryURL)
        defer { sqlite3_close(lockConn) }
        try Fixture.execute(lockConn, "BEGIN EXCLUSIVE")
        let clock = ContinuousClock()
        let lockedElapsed = try await clock.measure {
            let locked = try await lockedFixture.snapshot()
            #expect(locked.sessions.count == 25)
            #expect(locked.sessions.allSatisfy { $0.title == nil })
            #expect(locked.detailsAreComplete)
            #expect(locked.historyCoverageIsEstablished)
            #expect(locked.last30DaysTokens == 25 * 187)
        }
        _ = sqlite3_exec(lockConn, "ROLLBACK", nil, nil, nil)
        #expect(lockedElapsed < .milliseconds(1500))

        // Direct AntigravityLocalBreakdowns.build also fails soft quickly if
        // .gemini/antigravity/conversation_summaries.db is locked or corrupt.
        let lockedReportResult = try lockedFixture.report()
        let lockedAllowedDays = Set(lockedReportResult.report.data.map(\.date))
        try FileManager.default.removeItem(at: lockedSummaryURL)
        let lockedAppSummaryURL = lockedFixture.root
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
        try Self.createConversationSummariesDB(
            at: lockedAppSummaryURL,
            rows: lockedSessionIDs.map { (id: $0, title: "Locked app title", preview: "", workspaceURIs: "[]") })
        let appLockConn = try Fixture.open(lockedAppSummaryURL)
        defer { sqlite3_close(appLockConn) }
        try Fixture.execute(appLockConn, "BEGIN EXCLUSIVE")
        let directLockedElapsed = try clock.measure {
            let directLocked = try AntigravityLocalBreakdowns.build(
                from: lockedReportResult,
                allowedDays: lockedAllowedDays,
                calendar: Fixture.calendar,
                pricing: nil,
                context: lockedFixture.context)
            #expect(directLocked.isComplete)
            #expect(directLocked.sessions.count == 25)
            #expect(directLocked.sessions.allSatisfy { $0.title == nil })
        }
        _ = sqlite3_exec(appLockConn, "ROLLBACK", nil, nil, nil)
        #expect(directLockedElapsed < .milliseconds(1000))

        let reportResult = try fixture.report()
        let allowedDays = Set(reportResult.report.data.map(\.date))
        try FileManager.default.removeItem(at: cliSummaryDBURL)
        try Data("not-a-sqlite-database".utf8).write(to: summaryDBURL, options: .atomic)
        let directCorrupt = try AntigravityLocalBreakdowns.build(
            from: reportResult,
            allowedDays: allowedDays,
            calendar: Fixture.calendar,
            pricing: nil,
            context: fixture.context)
        #expect(directCorrupt.isComplete)
        #expect(directCorrupt.sessions.allSatisfy { $0.title == nil })
    }

    @Test
    func `project and session breakdowns partition daily report exactly across mixed pricing and windows`()
        async throws
    {
        let fixture = try Fixture()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {
            "google": {
                "id": "google",
                "name": "Google",
                "models": {
                    "gemini-fixture-a": {
                        "id": "gemini-fixture-a",
                        "cost": {"input": 1.0, "output": 2.0, "cache_read": 0.25}
                    }
                }
            }
        }
        """#.utf8))
        let cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        #expect(ModelsDevCache.save(catalog: catalog, fetchedAt: Fixture.now, cacheRoot: cacheRoot))

        // Day 1: 2026-08-27 12:00 UTC (in 7d and 30d)
        let dayToday: UInt64 = 1_787_832_000
        // Day 2: 2026-08-25 12:00 UTC (in 7d and 30d)
        let dayTwoDaysAgo: UInt64 = dayToday - 2 * 86400
        // Day 3: 2026-08-15 12:00 UTC (outside 7d, inside 30d)
        let dayTwelveDaysAgo: UInt64 = dayToday - 12 * 86400

        // Project Alpha: two sessions across two days, priced + unpriced turns.
        let alphaA = try fixture.database("alpha-session-1", blobs: [
            Fixture.blob(
                model: "gemini-fixture-a",
                input: 120,
                output: 40,
                cacheRead: 60,
                reasoning: 10,
                response: "r1",
                seconds: dayToday),
            Fixture.blob(
                model: "unpriced-fictional-model",
                input: 30,
                output: 15,
                cacheRead: 5,
                reasoning: 5,
                response: "r2",
                seconds: dayTwoDaysAgo),
        ])
        try Self.insertTrajectoryMetadata(
            at: alphaA,
            blob: Self.trajectoryMetadataBlob(field1Sub1: "file:///Users/dev/project-alpha"))

        let alphaB = try fixture.database("alpha-session-2", blobs: [
            Fixture.blob(
                model: "gemini-fixture-a",
                input: 80,
                output: 20,
                cacheRead: 40,
                reasoning: 4,
                response: "r3",
                seconds: dayToday - 300),
        ])
        try Self.insertTrajectoryMetadata(
            at: alphaB,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-alpha"))

        // Project Beta: unpriced only + an older event outside 7-day window.
        let beta = try fixture.database("beta-session-1", blobs: [
            Fixture.blob(
                model: "unpriced-fictional-model",
                input: 50,
                output: 25,
                cacheRead: 10,
                reasoning: 5,
                response: "r4",
                seconds: dayTwoDaysAgo - 600),
        ])
        try Self.insertTrajectoryMetadata(
            at: beta,
            blob: Self.trajectoryMetadataBlob(field1Sub2: "file:///Users/dev/project-beta"))

        let olderBeta = try fixture.database("beta-session-old", blobs: [
            Fixture.blob(
                model: "gemini-fixture-a",
                input: 200,
                output: 50,
                cacheRead: 100,
                reasoning: 20,
                response: "r5",
                seconds: dayTwelveDaysAgo),
        ])
        try Self.insertTrajectoryMetadata(
            at: olderBeta,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-beta"))

        // Unknown workspace-less session on today.
        try fixture.database("unknown-session-1", blobs: [
            Fixture.blob(
                model: "gemini-fixture-a",
                input: 40,
                output: 10,
                cacheRead: 20,
                reasoning: 2,
                response: "r6",
                seconds: dayToday - 600),
        ])

        for historyDays in [30, 7] {
            let snapshot = try await Self.snapshot(in: fixture, historyDays: historyDays)
            try Self.assertPartitionParity(snapshot: snapshot)

            // Windowing check: 7-day window omits beta-session-old from 12 days ago.
            if historyDays == 7 {
                #expect(!snapshot.sessions.contains { $0.sessionID == "beta-session-old" })
                let betaProject = try #require(snapshot.projects.first { $0.path == "/Users/dev/project-beta" })
                #expect(betaProject.totalCostUSD == nil)
                #expect(betaProject.totalTokens == 90)
            } else {
                #expect(snapshot.sessions.contains { $0.sessionID == "beta-session-old" })
                let betaProject = try #require(snapshot.projects.first { $0.path == "/Users/dev/project-beta" })
                #expect(betaProject.totalTokens == 460)
                #expect(betaProject.totalCostUSD != nil)
            }
        }
    }

    private static func assertPartitionParity(snapshot: CostUsageTokenSnapshot) throws {
        #expect(snapshot.detailsAreComplete)
        #expect(snapshot.historyCoverageIsEstablished)

        let projectTokens = snapshot.projects.compactMap(\.totalTokens).reduce(0, +)
        let sessionTokens = snapshot.sessions.compactMap(\.totalTokens).reduce(0, +)
        #expect(projectTokens == snapshot.last30DaysTokens)
        #expect(sessionTokens == snapshot.last30DaysTokens)

        let projectCost = snapshot.projects.compactMap(\.totalCostUSD).reduce(0, +)
        let sessionCost = snapshot.sessions.compactMap(\.costUSD).reduce(0, +)
        let dailyCost = snapshot.last30DaysCostUSD ?? 0
        #expect(abs(projectCost - dailyCost) < 1e-9)
        #expect(abs(sessionCost - dailyCost) < 1e-9)

        let sessionRequests = snapshot.sessions.compactMap(\.requestCount).reduce(0, +)
        let dailyRequests = snapshot.daily.compactMap(\.requestCount).reduce(0, +)
        #expect(sessionRequests == dailyRequests)

        for project in snapshot.projects {
            #expect(project.sources.count == 1)
            #expect(project.sources[0].name == project.name)
            #expect(project.sources[0].path == project.path)
            #expect(project.sources[0].totalTokens == project.totalTokens)
        }

        for dailyEntry in snapshot.daily {
            let dayEntries = snapshot.projects.flatMap { $0.daily.filter { $0.date == dailyEntry.date } }
            #expect(!dayEntries.isEmpty)
            #expect(dayEntries.compactMap(\.totalTokens).reduce(0, +) == dailyEntry.totalTokens)
            #expect(dayEntries.compactMap(\.inputTokens).reduce(0, +) == dailyEntry.inputTokens)
            #expect(dayEntries.compactMap(\.outputTokens).reduce(0, +) == dailyEntry.outputTokens)
            #expect(dayEntries.compactMap(\.cacheReadTokens).reduce(0, +) == dailyEntry.cacheReadTokens)
            #expect(dayEntries.compactMap(\.cacheCreationTokens).reduce(0, +) == dailyEntry.cacheCreationTokens)
            #expect(dayEntries.compactMap(\.reasoningTokens).reduce(0, +) == dailyEntry.reasoningTokens)
            #expect(dayEntries.compactMap(\.requestCount).reduce(0, +) == dailyEntry.requestCount)
            #expect(dayEntries.compactMap(\.unpricedRequestCount).reduce(0, +)
                == (dailyEntry.unpricedRequestCount ?? 0))
            #expect(dayEntries.compactMap(\.estimatedRequestCount).reduce(0, +)
                == (dailyEntry.estimatedRequestCount ?? 0))
            let dayProjectCosts = dayEntries.compactMap(\.costUSD)
            if let expectedCost = dailyEntry.costUSD {
                #expect(abs(dayProjectCosts.reduce(0, +) - expectedCost) < 1e-9)
            } else {
                #expect(dayProjectCosts.isEmpty)
            }
        }

        for session in snapshot.sessions {
            let input = try #require(session.inputTokens)
            let output = try #require(session.outputTokens)
            let total = try #require(session.totalTokens)
            #expect(input + output == total)
            #expect(input >= (session.cachedInputTokens ?? 0))
            #expect(output >= (session.reasoningTokens ?? 0))
        }
    }

    @Test
    func `cli cost grouping and menu chart view expose antigravity local breakdowns`() async throws {
        #expect(CodexBarCLI.costGroupingProviders.contains(.antigravity))
        #expect(CostHistoryChartMenuView.showsLocalBreakdowns(provider: .antigravity))

        let fixture = try Fixture()
        let url = try fixture.database("session-cli", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(
            at: url,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-cli"))

        let snapshot = try await fixture.snapshot()
        let payload = CodexBarCLI.makeCostPayload(
            provider: .antigravity,
            snapshot: snapshot,
            error: nil,
            calendar: Fixture.calendar)
        #expect(payload.projects.count == 1)
        #expect(payload.projects.first?.name == "project-cli")
        #expect(payload.projects.first?.path == "/Users/dev/project-cli")
        #expect(payload.projects.first?.totalTokens == 187)

        // Unpriced snapshot with groupBy .project and .session still renders grouped rows with unavailable cost hint.
        #expect(snapshot.last30DaysCostUSD == nil)
        let unpricedProjectText = CodexBarCLI.renderCostText(
            provider: .antigravity,
            snapshot: snapshot,
            groupBy: .project,
            useColor: false,
            calendar: Fixture.calendar)
        #expect(unpricedProjectText.contains("Antigravity Token History"))
        #expect(unpricedProjectText.contains("Projects ("))
        #expect(unpricedProjectText.contains("project-cli:"))
        #expect(unpricedProjectText.contains("/Users/dev/project-cli"))
        #expect(unpricedProjectText.contains("187 tokens"))
        #expect(unpricedProjectText.contains("Local token history · dollar costs unavailable"))

        let unpricedSessionText = CodexBarCLI.renderCostText(
            provider: .antigravity,
            snapshot: snapshot,
            groupBy: .session,
            useColor: false,
            calendar: Fixture.calendar)
        #expect(unpricedSessionText.contains("Antigravity Token History"))
        #expect(unpricedSessionText.contains("Conversations ("))
        #expect(unpricedSessionText.contains("Session session-cli:"))
        #expect(unpricedSessionText.contains("187 tokens"))
        #expect(unpricedSessionText.contains("Local token history · dollar costs unavailable"))

        // Priced snapshot with groupBy .project and .session renders API-rate estimate header and dollar amounts.
        let pricedFixture = try Fixture()
        let catalog = try JSONDecoder().decode(ModelsDevCatalog.self, from: Data(#"""
        {
            "google": {
                "id": "google",
                "name": "Google",
                "models": {
                    "gemini-fixture-a": {
                        "id": "gemini-fixture-a",
                        "cost": {"input": 1.0, "output": 2.0, "cache_read": 0.25}
                    }
                }
            }
        }
        """#.utf8))
        #expect(ModelsDevCache.save(
            catalog: catalog,
            fetchedAt: Fixture.now,
            cacheRoot: pricedFixture.root.appendingPathComponent("scanner-cache")))
        let pricedURL = try pricedFixture.database(
            "session-priced",
            blobs: [Fixture.blob(model: "gemini-fixture-a")])
        try Self.insertTrajectoryMetadata(
            at: pricedURL,
            blob: Self.trajectoryMetadataBlob(field7: "file:///Users/dev/project-priced"))

        let pricedSnapshot = try await pricedFixture.snapshot()
        #expect(pricedSnapshot.last30DaysCostUSD != nil)

        let pricedProjectText = CodexBarCLI.renderCostText(
            provider: .antigravity,
            snapshot: pricedSnapshot,
            groupBy: .project,
            useColor: false,
            calendar: Fixture.calendar)
        #expect(pricedProjectText.contains("Antigravity Cost (API-rate estimate)"))
        #expect(pricedProjectText.contains("Projects ("))
        #expect(pricedProjectText.contains("project-priced: $"))
        #expect(pricedProjectText.contains("/Users/dev/project-priced"))
        #expect(!pricedProjectText.contains("dollar costs unavailable"))

        let pricedSessionText = CodexBarCLI.renderCostText(
            provider: .antigravity,
            snapshot: pricedSnapshot,
            groupBy: .session,
            useColor: false,
            calendar: Fixture.calendar)
        #expect(pricedSessionText.contains("Antigravity Cost (API-rate estimate)"))
        #expect(pricedSessionText.contains("Conversations ("))
        #expect(pricedSessionText.contains("Session sess...n-priced: $"))
        #expect(!pricedSessionText.contains("dollar costs unavailable"))
    }
}

extension AntigravityLocalBreakdownsTests {
    @Test
    func `executor cancellation aborts breakdown summary lookup when Task has no cancellation`() async throws {
        let fixture = try Fixture()
        let sessionCount = 20
        var summaryRows: [(id: String, title: String, preview: String, workspaceURIs: String)] = []
        var sessionIDs = Set<String>()
        for index in 1...sessionCount {
            let sessionID = String(format: "session-cancel-%03d", index)
            sessionIDs.insert(sessionID)
            try fixture.database(sessionID, blobs: [Fixture.blob(model: "fixture-model-a")])
            summaryRows.append((
                id: sessionID,
                title: "Summary \(index)",
                preview: "",
                workspaceURIs: "[]"))
        }
        let summaryURL = fixture.root
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
        try Self.createConversationSummariesDB(at: summaryURL, rows: summaryRows)

        let reportResult = try fixture.report()
        let allowedDays = Set(reportResult.report.data.map(\.date))

        // 1. On an executor GCD queue (where Task.isCancelled is false), checkCancellation stops readSummaryTitles
        // before querying all sessions and propagates CancellationError.
        final class CancellationState: @unchecked Sendable {
            private let lock = NSLock()
            private var _checks = 0
            private var _taskIsCancelledOnQueue = true

            var checks: Int {
                self.lock.withLock { self._checks }
            }

            var taskIsCancelledOnQueue: Bool {
                self.lock.withLock { self._taskIsCancelledOnQueue }
            }

            func recordQueueState(_ value: Bool) {
                self.lock.withLock { self._taskIsCancelledOnQueue = value }
            }

            func incrementAndCheck(limit: Int) throws {
                let count = self.lock.withLock {
                    self._checks += 1
                    return self._checks
                }
                if count >= limit {
                    throw CancellationError()
                }
            }
        }
        let immutableSessionIDs = sessionIDs
        let unitState = CancellationState()
        await #expect(throws: CancellationError.self) {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                DispatchQueue(label: "com.codexbar.test.antigravity.cancellation").async {
                    do {
                        unitState.recordQueueState(Task.isCancelled)
                        _ = try AntigravityLocalBreakdowns.readSummaryTitles(
                            for: immutableSessionIDs,
                            context: fixture.context)
                        {
                            try unitState.incrementAndCheck(limit: 3)
                        }
                        continuation.resume()
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
        #expect(!unitState.taskIsCancelledOnQueue)
        #expect(unitState.checks == 3)

        // 2. Cancelling the enclosing Task around CostUsageScanExecutor.run propagates into
        // AntigravityLocalBreakdowns.build even though CostUsageScanExecutor executes off-Task on GCD.
        let (enteredStream, enteredContinuation) = AsyncStream<Void>.makeStream()
        let allowBuild = DispatchSemaphore(value: 0)
        let executorState = CancellationState()
        let task = Task {
            try await CostUsageScanExecutor.run { checkCancellation in
                let scanned = try AntigravityLocalReader.makeDailyReportWithStatus(
                    context: fixture.context,
                    calendar: Fixture.calendar,
                    pricing: nil,
                    checkCancellation: checkCancellation)
                enteredContinuation.yield()
                enteredContinuation.finish()
                allowBuild.wait()
                executorState.recordQueueState(Task.isCancelled)
                _ = try AntigravityLocalBreakdowns.build(
                    from: scanned,
                    allowedDays: allowedDays,
                    calendar: Fixture.calendar,
                    pricing: nil,
                    context: fixture.context,
                    checkCancellation: checkCancellation)
            }
        }
        for await _ in enteredStream {
            break
        }
        task.cancel()
        allowBuild.signal()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(!executorState.taskIsCancelledOnQueue)
    }

    @Test
    func `tight scan deadline isolates metadata timeout from required usage report`() throws {
        let fixture = try Fixture()
        let dbURL = try fixture.database("session-timeout", blobs: [Fixture.blob(model: "fixture-model-a")])
        try Self.insertTrajectoryMetadata(
            at: dbURL,
            blob: Self.trajectoryMetadataBlob(field1Sub1: "file:///Users/dev/project-timeout"))

        // Under a 20 ms scan deadline, hitting a metadata timeout must fail soft on metadata without
        // throwing ScanFailure.exhausted or dropping the 187-token required daily usage report.
        var limits = AntigravityLocalReader.Limits()
        limits.duration = 0.020
        let fullResult = try AntigravityLocalReader.makeDailyReportWithStatus(
            context: fixture.context,
            calendar: Fixture.calendar,
            pricing: nil,
            limits: limits,
            metadataDuration: 0)
        #expect(fullResult.coverage == .complete)
        #expect(fullResult.isComplete)
        #expect(!fullResult.metadataIsComplete)
        #expect(fullResult.report.summary?.totalTokens == 187)
        #expect(fullResult.projectPathsBySession.isEmpty)

        // When metadata consumes 25 ms after required reads finished in 5 ms under a 20 ms deadline,
        // MetadataPausedClock keeps required reads within budget while metadata times out cleanly.
        var now = 0.0
        var pausedAt: TimeInterval?
        var pausedTotal = 0.0
        var metadataElapsed = 0.0
        let requiredBudget = AntigravityLocalReader.Budget(
            limits: limits,
            clock: {
                if let pausedAt {
                    return pausedAt - pausedTotal
                }
                return now - pausedTotal
            },
            cancellation: {})
        now = 0.005
        let cappedSource = try AntigravityLocalReader.readDatabases(
            [dbURL],
            budget: requiredBudget,
            metadataDuration: limits.duration,
            metadataClock: {
                if let pausedAt {
                    return metadataElapsed + max(0, now - pausedAt)
                }
                return metadataElapsed
            },
            pauseRequiredClock: {
                pausedAt = now
                now += 0.025
            },
            resumeRequiredClock: {
                if let start = pausedAt {
                    let delta = max(0, now - start)
                    pausedTotal += delta
                    metadataElapsed += delta
                    pausedAt = nil
                }
            })
        try requiredBudget.check()
        #expect(cappedSource.isComplete)
        #expect(!cappedSource.metadataIsComplete)
        #expect(cappedSource.events.count == 1)
        #expect(cappedSource.projectPathsBySession.isEmpty)

        // Real cancellation (CancellationError) inside metadata must still propagate, not fail soft.
        struct ProbeCancelError: Error {}
        var cancelChecks = 0
        let cancelBudget = AntigravityLocalReader.Budget(
            limits: limits,
            cancellation: {
                cancelChecks += 1
                if pausedAt != nil {
                    throw ProbeCancelError()
                }
            })
        pausedAt = nil
        #expect(throws: ProbeCancelError.self) {
            _ = try AntigravityLocalReader.readDatabases(
                [dbURL],
                budget: cancelBudget,
                pauseRequiredClock: { pausedAt = 1.0 },
                resumeRequiredClock: { pausedAt = nil })
        }
        #expect(cancelChecks > 0)
    }

    @Test
    func `summary title lookup bounds oversized column values and isolates short usable titles`() throws {
        let fixture = try Fixture()
        let summaryURL = fixture.root
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
        let oversizedTitle = String(repeating: "t", count: 128 * 1024)
        let oversizedPreview = String(repeating: "p", count: 2 * 1024 * 1024)
        try Self.createConversationSummariesDB(at: summaryURL, rows: [
            (id: "session-a", title: "Usable Title", preview: oversizedPreview, workspaceURIs: "[]"),
            (id: "session-b", title: oversizedTitle, preview: "Usable Preview Fallback", workspaceURIs: "[]"),
            (id: "session-c", title: oversizedTitle, preview: oversizedPreview, workspaceURIs: "[]"),
            (id: "session-d", title: "Neighbor Title", preview: "", workspaceURIs: "[]"),
        ])

        let titles = try AntigravityLocalBreakdowns.readSummaryTitles(
            for: ["session-a", "session-b", "session-c", "session-d"],
            context: fixture.context)
        #expect(titles["session-a"] == "Usable Title")
        #expect(titles["session-b"] == "Usable Preview Fallback")
        #expect(titles["session-c"] == nil)
        #expect(titles["session-d"] == "Neighbor Title")
    }

    @Test
    func `idle WAL conversation summaries in read only directory recover via immutable fallback unless WAL is active`()
        throws
    {
        let fixture = try Fixture()
        let summaryDir = fixture.root.appendingPathComponent(".gemini/antigravity", isDirectory: true)
        let summaryURL = summaryDir.appendingPathComponent("conversation_summaries.db", isDirectory: false)
        try Self.createConversationSummariesDB(at: summaryURL, rows: [
            (id: "session-wal-ok", title: "Recovered WAL Title", preview: "", workspaceURIs: "[]"),
        ])

        do {
            let walConn = try Fixture.open(summaryURL)
            defer { sqlite3_close(walConn) }
            try Fixture.execute(walConn, "PRAGMA journal_mode=WAL")
        }
        // An idle WAL database created without an uncommitted transaction leaves no -wal or -shm sidecars.
        #expect(!FileManager.default.fileExists(atPath: summaryURL.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: summaryURL.path + "-shm"))

        let activeWalURL = URL(fileURLWithPath: summaryURL.path + "-wal")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: summaryDir.path)
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: activeWalURL.path)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: summaryDir.path)

        let recovered = try AntigravityLocalBreakdowns.readSummaryTitles(
            for: ["session-wal-ok"],
            context: fixture.context)
        #expect(recovered["session-wal-ok"] == "Recovered WAL Title")

        // When a -wal sidecar exists alongside a declined read-only open, SQLiteIdleDatabaseState rejects
        // immutable fallback so potentially active/uncheckpointed WAL state is not trusted blindly.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: summaryDir.path)
        #expect(FileManager.default.createFile(atPath: activeWalURL.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: activeWalURL.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: summaryDir.path)

        let blockedWithWal = try AntigravityLocalBreakdowns.readSummaryTitles(
            for: ["session-wal-ok"],
            context: fixture.context)
        #expect(blockedWithWal["session-wal-ok"] == nil)
    }

    @Test
    func `session model breakdowns preserve per model token activity across merged requests and models`()
        throws
    {
        let fixture = try Fixture()
        let dayOne: UInt64 = 1_787_832_000
        let dayTwo: UInt64 = dayOne - 86400
        try fixture.database("session-models", blobs: [
            Fixture.blob(
                model: "gemini-fixture-a",
                input: 100,
                output: 30,
                cacheRead: 50,
                reasoning: 7,
                response: "r1",
                seconds: dayOne),
            Fixture.blob(
                model: "gemini-fixture-a",
                input: 200,
                output: 40,
                cacheRead: 80,
                reasoning: 10,
                response: "r2",
                seconds: dayTwo),
            Fixture.blob(
                model: "gemini-fixture-b",
                input: 50,
                output: 20,
                cacheRead: 10,
                reasoning: 5,
                response: "r3",
                seconds: dayOne),
        ])

        let reportResult = try fixture.report()
        let allowedDays = Set(reportResult.report.data.map(\.date))
        let breakdowns = try AntigravityLocalBreakdowns.build(
            from: reportResult,
            allowedDays: allowedDays,
            calendar: Fixture.calendar,
            pricing: nil,
            context: fixture.context)

        let session = try #require(breakdowns.sessions.first { $0.sessionID == "session-models" })
        #expect(session.modelBreakdowns.count == 2)
        let modelA = try #require(session.modelBreakdowns.first { $0.modelName == "gemini-fixture-a" })
        #expect(modelA.inputTokens == 300)
        #expect(modelA.outputTokens == 70)
        #expect(modelA.cacheReadTokens == 130)
        #expect(modelA.cacheCreationTokens == 0)
        #expect(modelA.reasoningTokens == 17)
        #expect(modelA.totalTokens == 517)
        #expect(modelA.requestCount == 2)

        let modelB = try #require(session.modelBreakdowns.first { $0.modelName == "gemini-fixture-b" })
        #expect(modelB.inputTokens == 50)
        #expect(modelB.outputTokens == 20)
        #expect(modelB.cacheReadTokens == 10)
        #expect(modelB.cacheCreationTokens == 0)
        #expect(modelB.reasoningTokens == 5)
        #expect(modelB.totalTokens == 85)
        #expect(modelB.requestCount == 1)
    }

    @Test
    func `summary lookup progress handler interrupts expensive views on cancellation and timeout`() throws {
        let fixture = try Fixture()
        let summaryURL = fixture.root
            .appendingPathComponent(".gemini/antigravity/conversation_summaries.db", isDirectory: false)
        try FileManager.default.createDirectory(
            at: summaryURL.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        do {
            let db = try Fixture.open(summaryURL)
            defer { sqlite3_close(db) }
            try Fixture.execute(
                db,
                """
                CREATE VIEW conversation_summaries AS
                WITH RECURSIVE cnt(x) AS (
                    SELECT 1
                    UNION ALL
                    SELECT x + 1 FROM cnt WHERE x < 50000000
                )
                SELECT
                    'session-cte' AS conversation_id,
                    'CTE Title' AS title,
                    '' AS preview,
                    '[]' AS workspace_uris
                FROM cnt
                WHERE x = 50000000
                """)
        }

        let clock = ContinuousClock()
        let cancelAfter = ProcessInfo.processInfo.systemUptime + 0.05
        let cancelElapsed = clock.measure {
            #expect(throws: CancellationError.self) {
                _ = try AntigravityLocalBreakdowns.readSummaryTitles(
                    for: ["session-cte"],
                    context: fixture.context,
                    maxDuration: 5.0)
                {
                    if ProcessInfo.processInfo.systemUptime >= cancelAfter {
                        throw CancellationError()
                    }
                }
            }
        }
        #expect(cancelElapsed < .seconds(1))

        let timeoutElapsed = try clock.measure {
            let titles = try AntigravityLocalBreakdowns.readSummaryTitles(
                for: ["session-cte"],
                context: fixture.context,
                maxDuration: 0.05)
            #expect(titles.isEmpty)
        }
        #expect(timeoutElapsed < .seconds(1))
    }

    private static func snapshot(in fixture: Fixture, historyDays: Int) async throws -> CostUsageTokenSnapshot {
        var options = CostUsageScanner.Options()
        options.calendar = Fixture.calendar
        options.cacheRoot = fixture.root.appendingPathComponent("scanner-cache")
        return try await CostUsageFetcher.loadTokenSnapshot(
            provider: .antigravity,
            environment: fixture.environment,
            now: Fixture.now,
            forceRefresh: true,
            historyDays: historyDays,
            allowPricingRefresh: false,
            refreshPricingInBackground: false,
            includePiSessions: false,
            scannerOptions: options)
    }

    private static func trajectoryMetadataBlob(
        field1Sub1: String? = nil,
        field1Sub2: String? = nil,
        field7: String? = nil) -> [UInt8]
    {
        var nested: [UInt8] = []
        if let field1Sub1 {
            nested += Fixture.message(1, Array(field1Sub1.utf8))
        }
        if let field1Sub2 {
            nested += Fixture.message(2, Array(field1Sub2.utf8))
        }
        var root: [UInt8] = []
        if !nested.isEmpty {
            root += Fixture.message(1, nested)
        }
        if let field7 {
            root += Fixture.message(7, Array(field7.utf8))
        }
        return root
    }

    private static func insertTrajectoryMetadata(at url: URL, blob: [UInt8], id: String = "main") throws {
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(
            database,
            "CREATE TABLE IF NOT EXISTS trajectory_metadata_blob (id TEXT PRIMARY KEY DEFAULT 'main', data BLOB)")
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(
            database,
            "INSERT OR REPLACE INTO trajectory_metadata_blob (id, data) VALUES (?, ?)",
            -1,
            &statement,
            nil) == SQLITE_OK
        else {
            throw AntigravityLocalReader.ScanFailure.invalid
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, id, -1, transient)
        let status = blob.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, 2, bytes.baseAddress, Int32(bytes.count), transient)
            return sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else {
            throw AntigravityLocalReader.ScanFailure.invalid
        }
    }

    private static func createConversationSummariesDB(
        at url: URL,
        rows: [(id: String, title: String, preview: String, workspaceURIs: String)]) throws
    {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let database = try Fixture.open(url)
        defer { sqlite3_close(database) }
        try Fixture.execute(
            database,
            """
            CREATE TABLE IF NOT EXISTS conversation_summaries (
                conversation_id TEXT PRIMARY KEY,
                title TEXT NOT NULL DEFAULT '',
                preview TEXT NOT NULL DEFAULT '',
                workspace_uris TEXT NOT NULL DEFAULT '[]'
            )
            """)
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for row in rows {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(
                database,
                """
                INSERT OR REPLACE INTO conversation_summaries
                    (conversation_id, title, preview, workspace_uris)
                VALUES (?, ?, ?, ?)
                """,
                -1,
                &statement,
                nil) == SQLITE_OK
            else {
                throw AntigravityLocalReader.ScanFailure.invalid
            }
            sqlite3_bind_text(statement, 1, row.id, -1, transient)
            sqlite3_bind_text(statement, 2, row.title, -1, transient)
            sqlite3_bind_text(statement, 3, row.preview, -1, transient)
            sqlite3_bind_text(statement, 4, row.workspaceURIs, -1, transient)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw AntigravityLocalReader.ScanFailure.invalid
            }
        }
    }
}
