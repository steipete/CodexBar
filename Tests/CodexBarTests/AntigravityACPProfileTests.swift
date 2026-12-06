import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityACPProfileTests {
    @Test
    func `selected ACP profile contributes history once and removal excludes it`() throws {
        let primary = try AntigravityLocalFixture()
        let profile = try AntigravityLocalFixture()
        try primary.database(blobs: [AntigravityLocalFixture.blob()])
        let database = try profile.database("acp-session", blobs: [AntigravityLocalFixture.blob(input: 200)])
        let home = profile.root.appendingPathComponent(".gemini")
        let acp = home.appendingPathComponent("antigravity-acp/conversations")
        try FileManager.default.createDirectory(at: acp, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: database, to: acp.appendingPathComponent(database.lastPathComponent))

        func report(_ homes: [String]) throws -> AntigravityLocalReader.DailyReportResult {
            try AntigravityLocalReader.makeDailyReportWithStatus(
                context: .init(environment: primary.environment, additionalProfileHomes: homes),
                calendar: AntigravityLocalFixture.calendar,
                clock: { 0 })
        }
        let selected = try report([home.path, home.path])
        #expect(selected.coverage == .complete)
        #expect(selected.report.summary?.totalTokens == 474)
        #expect(selected.statistics.files == 2)
        let removed = try report([])
        #expect(removed.coverage == .complete)
        #expect(removed.report.summary?.totalTokens == 187)
    }
}
