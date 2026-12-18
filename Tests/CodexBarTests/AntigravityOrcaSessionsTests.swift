import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityOrcaSessionsTests {
    private typealias Fixture = AntigravityLocalFixture

    @discardableResult
    private func addDatabase(
        _ fixture: Fixture,
        root: URL,
        session: String,
        name: String,
        input: UInt64 = 100) throws -> URL
    {
        let source = try fixture.database(name, blobs: [Fixture.blob(model: "gemini-2.5-pro", input: input)])
        let directory = root.appendingPathComponent("\(session)/conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(name).db")
        try FileManager.default.moveItem(at: source, to: destination)
        return destination
    }

    private func report(_ fixture: Fixture, homes: [String] = []) throws -> AntigravityLocalReader.DailyReportResult {
        try AntigravityLocalReader.makeDailyReportWithStatus(
            context: .init(environment: fixture.environment, additionalProfileHomes: homes),
            calendar: Fixture.calendar,
            clock: { 0 })
    }

    @Test
    func `default Orca sessions aggregate with Gemini history and offline count`() throws {
        let fixture = try Fixture()
        let root = try #require(fixture.context.orcaSessionRoots.first)
        try self.addDatabase(fixture, root: root, session: "one", name: "orca")
        try fixture.database("gemini", blobs: [Fixture.blob(model: "gemini-2.5-pro")])
        let report = try self.report(fixture)
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 374)
        #expect(AntigravityOfflineStore.countConversations(home: fixture.root, env: fixture.environment) == 2)
    }

    @Test
    func `copies deduplicate and conflicting copies contradict evidence`() throws {
        let fixture = try Fixture()
        let root = try #require(fixture.context.orcaSessionRoots.first)
        let copy = try self.addDatabase(fixture, root: root, session: "one", name: "same")
        let primary = fixture.context.databaseRoots[0].appendingPathComponent("same.db")
        try FileManager.default.copyItem(at: copy, to: primary)
        let matching = try self.report(fixture)
        #expect(matching.coverage == .complete)
        #expect(matching.report.summary?.totalTokens == 187)
        try FileManager.default.removeItem(at: primary)
        try fixture.database("same", blobs: [Fixture.blob(model: "gemini-2.5-pro", input: 200)])
        let conflicting = try self.report(fixture)
        #expect(conflicting.coverage == .partial)
        #expect(conflicting.evidenceIsContradicted)
    }

    @Test
    func `missing roots and conversations and linked sessions do not reduce coverage`() throws {
        let fixture = try Fixture()
        try fixture.database("primary", blobs: [Fixture.blob(model: "gemini-2.5-pro")])
        #expect(try self.report(fixture).coverage == .complete)
        let root = try #require(fixture.context.orcaSessionRoots.first)
        let other = fixture.root.appendingPathComponent("other")
        try self.addDatabase(fixture, root: other, session: "real", name: "excluded")
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked"), withDestinationURL: other.appendingPathComponent("real"))
        let report = try self.report(fixture)
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 187)
        #expect(AntigravityOfflineStore.countConversations(home: fixture.root, env: fixture.environment) == 1)
    }

    @Test
    func `new Orca session retains cached conversations`() throws {
        let fixture = try Fixture()
        let root = try #require(fixture.context.orcaSessionRoots.first)
        try self.addDatabase(fixture, root: root, session: "one", name: "first")
        let first = try self.report(fixture)
        #expect(first.coverage == .complete)
        #expect(first.statistics.sqliteHandlesOpened == 1)
        try self.addDatabase(fixture, root: root, session: "two", name: "second")
        let second = try self.report(fixture)
        #expect(second.coverage == .complete)
        #expect(second.report.summary?.totalTokens == 374)
        #expect(second.statistics.sqliteHandlesOpened == 1)
    }

    @Test
    func `custom Orca root parent and individual session homes are supported`() throws {
        let fixture = try Fixture()
        let parent = fixture.root.appendingPathComponent("custom")
        let root = parent.appendingPathComponent("agy-sessions")
        try self.addDatabase(fixture, root: root, session: "one", name: "first")
        try self.addDatabase(fixture, root: root, session: "two", name: "second")
        for path in [root.path, parent.path] {
            let report = try self.report(fixture, homes: [path])
            #expect(report.coverage == .complete)
            #expect(report.report.summary?.totalTokens == 374)
        }
        let session = try self.report(fixture, homes: [root.appendingPathComponent("one").path])
        #expect(session.coverage == .complete)
        #expect(session.report.summary?.totalTokens == 187)
        let overlap = try self.report(fixture, homes: [root.path, root.appendingPathComponent("one").path])
        #expect(overlap.coverage == .complete)
        #expect(overlap.report.summary?.totalTokens == 374)
        #expect(overlap.statistics.files == 2)
        let alias = fixture.root.appendingPathComponent("orca-history")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let aliased = try self.report(fixture, homes: [alias.path])
        #expect(aliased.coverage == .complete)
        #expect(aliased.report.summary?.totalTokens == 374)
        #expect(aliased.statistics.files == 2)
    }

    @Test
    func `linked conversations directory makes discovery incomplete`() throws {
        let fixture = try Fixture()
        try fixture.database("primary", blobs: [Fixture.blob(model: "gemini-2.5-pro")])
        let root = try #require(fixture.context.orcaSessionRoots.first)
        let session = root.appendingPathComponent("linked")
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: session.appendingPathComponent("conversations"),
            withDestinationURL: fixture.context.databaseRoots[0])
        #expect(try self.report(fixture).coverage == .partial)
        #expect(AntigravityOfflineStore.countConversations(home: fixture.root, env: fixture.environment) == 1)
    }

    @Test
    func `Orca session entries consume the shared discovery budget`() throws {
        let fixture = try Fixture()
        let root = try #require(fixture.context.orcaSessionRoots.first)
        try self.addDatabase(fixture, root: root, session: "one", name: "first")
        var limits = AntigravityLocalReader.Limits()
        limits.directoryEntries = 1
        let budget = AntigravityLocalReader.Budget(limits: limits, clock: { 0 }, cancellation: {})
        #expect(throws: AntigravityLocalReader.ScanFailure.self) {
            try AntigravityLocalReader.discover(roots: [], orcaSessionRoots: [root], extension: "db", budget: budget)
        }
    }

    @Test
    func `XDG config requires an absolute nonempty path`() throws {
        let fixture = try Fixture()
        let fallback = fixture.root.appendingPathComponent(".config")
        #expect(AntigravityOfflineStore.orcaConfigDirectory(home: fixture.root, env: [:]).path == fallback.path)
        #expect(AntigravityOfflineStore.orcaConfigDirectory(
            home: fixture.root, env: ["XDG_CONFIG_HOME": "relative"]).path == fallback.path)
        #expect(AntigravityOfflineStore.orcaConfigDirectory(
            home: fixture.root, env: ["XDG_CONFIG_HOME": "/tmp/custom"]).path == "/tmp/custom")
    }
}
