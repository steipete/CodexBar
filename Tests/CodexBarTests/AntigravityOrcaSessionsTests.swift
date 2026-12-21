import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityOrcaSessionsTests {
    private typealias Fixture = AntigravityLocalFixture

    private func addDatabase(
        _ fixture: Fixture,
        root: URL,
        session: String,
        name: String) throws
    {
        let source = try fixture.database(name, blobs: [Fixture.blob()])
        let directory = root.appendingPathComponent("\(session)/conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent("\(name).db")
        try FileManager.default.moveItem(at: source, to: destination)
    }

    private func report(_ fixture: Fixture, homes: [String] = []) throws -> AntigravityLocalReader.DailyReportResult {
        try AntigravityLocalReader.makeDailyReportWithStatus(
            context: .init(environment: fixture.environment, additionalProfileHomes: homes),
            calendar: Fixture.calendar,
            clock: { 0 })
    }

    @Test
    func `Orca history requires selection and reuses cached conversations across sessions`() throws {
        let fixture = try Fixture()
        let root = fixture.root.appendingPathComponent("Library/Application Support/orca/agy-sessions")
        try fixture.database("primary", blobs: [Fixture.blob()])
        try self.addDatabase(fixture, root: root, session: "one", name: "first")
        #expect(try self.report(fixture).report.summary?.totalTokens == 187)
        let alias = fixture.root.appendingPathComponent("orca-history")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root)
        let selected = try self.report(fixture, homes: [alias.path])
        #expect(selected.coverage == .complete)
        #expect(selected.report.summary?.totalTokens == 374)
        try self.addDatabase(fixture, root: root, session: "two", name: "second")
        let updated = try self.report(fixture, homes: [root.path, alias.path])
        #expect(updated.report.summary?.totalTokens == 561)
        #expect(updated.statistics.sqliteHandlesOpened == 1)
        let session = root.appendingPathComponent("one")
        #expect(try self.report(fixture, homes: [session.path]).report.summary?.totalTokens == 374)
        #expect(try self.report(fixture).report.summary?.totalTokens == 187)
    }

    @Test
    func `Orca sessions share discovery limits and exclude hidden and linked directories`() throws {
        let fixture = try Fixture()
        let root = fixture.root.appendingPathComponent("agy-sessions")
        let storage = fixture.root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root, withDestinationURL: storage)
        try self.addDatabase(fixture, root: root, session: "one", name: "first")
        var limits = AntigravityLocalReader.Limits()
        limits.directoryEntries = 1
        let context = AntigravityLocalReader.Context(
            environment: fixture.environment,
            additionalProfileHomes: [root.path])
        let budget = AntigravityLocalReader.Budget(limits: limits, clock: { 0 }, cancellation: {})
        #expect(throws: AntigravityLocalReader.ScanFailure.self) {
            try AntigravityLocalReader.discover(roots: context.databaseRoots, extension: "db", budget: budget)
        }

        try self.addDatabase(fixture, root: root, session: ".hidden", name: "excluded")
        let manager = FileManager.default
        let hidden = root.appendingPathComponent(".hidden")
        let alias = root.appendingPathComponent("alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: root.appendingPathComponent("one"))
        #expect(try self.report(fixture, homes: [alias.path, hidden.path]).coverage == .unavailable)
        let report = try self.report(fixture, homes: [root.path])
        #expect(report.coverage == .complete)
        #expect(report.report.summary?.totalTokens == 187)

        let linked = root.appendingPathComponent("linked")
        try manager.createDirectory(at: linked, withIntermediateDirectories: true)
        try manager.createSymbolicLink(
            at: linked.appendingPathComponent("conversations"),
            withDestinationURL: hidden.appendingPathComponent("conversations"))
        let incomplete = try self.report(fixture, homes: [root.path])
        #expect(incomplete.coverage == .partial)
        #expect(incomplete.report.summary?.totalTokens == 187)
        #expect(try self.report(fixture, homes: [linked.path]).coverage == .partial)
    }
}
