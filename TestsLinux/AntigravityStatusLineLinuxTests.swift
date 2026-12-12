import Foundation
import Testing
@testable import CodexBarCore

#if os(Linux)
struct AntigravityStatusLineLinuxTests {
    private static let event = #"""
    {"email":"private@example.test","quota":{
      "gemini-session":{"remaining_fraction":0.25,"reset_in_seconds":600},
      "gemini-weekly":{"remaining_fraction":0.5,"reset_in_seconds":86400},
      "3p-session":{"remaining_fraction":1},"3p-weekly":{"remaining_fraction":1}}}
    """#

    @Test
    func `real callback and fetch share the overridden HOME and capture time`() async throws {
        let home = try self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let captured = try await self.runCallback(Self.event, home: home)
        #expect(captured.stdout.isEmpty)
        #expect(captured.stderr.isEmpty)
        let url = AntigravityStatusLine.fileURL(home: home)
        let snapshot = try AntigravityStatusLine.read(from: url)
        let contents = try String(contentsOf: url, encoding: .utf8)
        #expect(!contents.contains("private@example.test"))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        let context = self.context(home: home)
        let first = try await AntigravityStatusLineFetchStrategy().fetch(context)
        let second = try await AntigravityStatusLineFetchStrategy().fetch(context)
        #expect(first.observedAt == snapshot.capturedAt)
        #expect(second.observedAt == first.observedAt)
        #expect(first.usage.updatedAt >= snapshot.capturedAt)
        #expect(first.usage.extraRateWindows?.count == 4)
        #expect(first.usage.extraRateWindows?.first { $0.id.hasSuffix("gemini-session") }?
            .window.remainingPercent == 25)
        #expect(first.withDiagnostic("fixture").observedAt == snapshot.capturedAt)
        #expect(first.markingMonthlyLimitEnrichmentFailed().observedAt == snapshot.capturedAt)
    }

    @Test
    func `malformed callback keeps the previous snapshot and explains how to resume`() async throws {
        let home = try self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        _ = try await self.runCallback(Self.event, home: home)
        let url = AntigravityStatusLine.fileURL(home: home)
        let before = try Data(contentsOf: url)
        do {
            _ = try await self.runCallback("{private-event", home: home)
            Issue.record("Malformed quota JSON must fail")
        } catch let SubprocessRunnerError.nonZeroExit(code, stderr) {
            #expect(code == 1)
            #expect(stderr.contains("not valid quota JSON"))
            #expect(stderr.contains("re-enable the status line or restart agy"))
            #expect(!stderr.contains("private-event"))
            #expect(!stderr.contains(home.path))
        }
        #expect(try Data(contentsOf: url) == before)
    }

    @Test
    func `failed save supplies a safe recovery action`() async throws {
        let home = try self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // A file in place of the parent directory fails reliably even when tests run as root.
        try Data("fixture".utf8).write(to: home.appendingPathComponent(".codexbar"))
        do {
            _ = try await self.runCallback(Self.event, home: home)
            Issue.record("Saving into a non-directory must fail")
        } catch let SubprocessRunnerError.nonZeroExit(code, stderr) {
            #expect(code == 1)
            #expect(stderr.contains("free disk space and HOME directory permissions"))
            #expect(stderr.contains("re-enable the status line or restart agy"))
            #expect(!stderr.contains(home.path))
            #expect(!stderr.contains("private@example.test"))
        }
    }

    @Test(arguments: [[String: String](), ["HOME": ""]])
    func `missing or empty HOME uses the same system home fallback`(environment: [String: String]) {
        #expect(AntigravityStatusLine.homeURL(environment: environment) == FileManager.default
            .homeDirectoryForCurrentUser)
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-statusline-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func runCallback(_ event: String, home: URL) async throws -> SubprocessResult {
        let inputURL = home.appendingPathComponent("event.json")
        try Data(event.utf8).write(to: inputURL)
        let input = try FileHandle(forReadingFrom: inputURL)
        defer { try? input.close() }
        let binary = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent().appendingPathComponent("CodexBarCLI")
        return try await SubprocessRunner.run(
            binary: binary.path,
            arguments: ["antigravity-statusline"],
            environment: ["PATH": "/usr/bin:/bin", "HOME": home.path, "CODEXBAR_DISABLE_KEYCHAIN_ACCESS": "1"],
            timeout: 15,
            standardInput: input,
            label: "antigravity-statusline-fixture")
    }

    private func context(home: URL) -> ProviderFetchContext {
        let environment = ["HOME": home.path]
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: .statusline,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: nil,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: StubClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0))
    }

    private struct StubClaudeFetcher: ClaudeUsageFetching {
        func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
            throw ClaudeUsageError.parseFailed("unused fixture")
        }

        func debugRawProbe(model _: String) async -> String { "unused fixture" }
        func detectVersion() -> String? { nil }
    }
}
#endif
