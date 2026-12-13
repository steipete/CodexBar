import Foundation
import Testing
@testable import CodexBarCore

struct GoogleAIUltraProviderTests {
    private static let report = #"""
    {"provider":"google-ai-ultra","source":"google","title":"Account limits","plan":null,
     "fetched_at":"2023-01-01T00:00:00.123456+00:00","details":[],"unavailable_reason":null,
     "windows":[{"label":"Monthly allowance","used_percent":37.6,"resets_at":null,"detail":null}]}
    """#

    @Test
    func `missing CLI and signed out Hermes give safe and distinct setup guidance`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let context = ProviderCutoverTestSupport.context(
            environment: ["HOME": home.path, "PATH": home.path],
            runtime: .cli)
        let descriptor = GoogleAIUltraProviderDescriptor.descriptor
        let missing = await descriptor.fetchOutcome(context: context)
        guard case let .failure(error) = missing.result else {
            Issue.record("Expected a missing CLI error")
            return
        }
        #expect(error.localizedDescription.contains("Install Hermes Agent"))
        let script = """
        #!/bin/sh
        echo 'No account usage available for provider private-marker: no credential is configured for it' >&2
        exit 1
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("hermes").path,
            contents: Data(script.utf8),
            attributes: [.posixPermissions: 0o700]))
        let signedOut = await descriptor.fetchOutcome(context: context)
        guard case let .failure(error) = signedOut.result else {
            Issue.record("Expected a signed-out error")
            return
        }
        #expect((error as? ProviderFetchClassifiedError)?.kind == .authenticationExpired)
        #expect(error.localizedDescription.contains("Sign in"))
        #expect(!error.localizedDescription.contains("private-marker"))
    }

    @Test
    func `unavailable and malformed JSON never become quota or expose diagnostics`() {
        let inputs: [(String, ProviderFetchClassifiedError.Kind)] = [
            (#"{"error":"not signed in private-marker"}"#, .authenticationExpired),
            (#"{"unavailable_reason":"private-marker","windows":[]}"#, .providerUnavailable),
            ("{broken", .parseFailure),
            (Self.report.replacingOccurrences(of: "google-ai-ultra", with: "another"), .parseFailure),
            (Self.report.replacingOccurrences(of: "37.6", with: "true"), .parseFailure),
            (Self.report.replacingOccurrences(of: "37.6", with: "101"), .parseFailure),
            (
                Self.report.replacingOccurrences(of: #""resets_at":null"#, with: #""resets_at":"invalid""#),
                .parseFailure),
        ]
        for (json, kind) in inputs {
            #expect {
                try GoogleAIUltraCLIFetchStrategy.parse(Data(json.utf8))
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    @Test
    func `Hermes reports used percent and the month ending at its reset`() throws {
        let withoutReset = try GoogleAIUltraCLIFetchStrategy.parse(Data(Self.report.utf8))
        #expect(withoutReset.primary?.resetsAt == nil)
        #expect(abs(withoutReset.updatedAt.timeIntervalSince1970 - 1_672_531_200.123) < 0.001)

        let report = Self.report.replacingOccurrences(
            of: #""resets_at":null"#, with: #""resets_at":"2023-02-01T08:00:00+00:00""#)
        let data = Data(report.utf8)
        let reset = Date(timeIntervalSince1970: 1_675_238_400)
        let usage = try GoogleAIUltraCLIFetchStrategy.parse(data, now: reset.addingTimeInterval(-1))
        #expect(usage.primary?.usedPercent == 37.6)
        #expect(usage.primary?.remainingPercent == 62.4)
        #expect(usage.primary?.resetsAt == reset)
        #expect(usage.primary?.windowMinutes == 44640)
        #expect(usage.identity == nil)
        #expect(usage.secondary == nil)
        #expect(throws: ProviderFetchClassifiedError.self) {
            try GoogleAIUltraCLIFetchStrategy.parse(data, now: reset)
        }
    }
}
