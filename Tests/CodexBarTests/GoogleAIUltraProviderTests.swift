import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct GoogleAIUltraProviderTests {
    private static let report = #"""
    {"provider":"google-ai-ultra","source":"google","title":"Account limits","plan":null,
     "fetched_at":"2023-01-01T00:00:00.123456+00:00","details":[],"unavailable_reason":null,
     "windows":[{"label":"Monthly allowance","used_percent":37.6,"resets_at":null,"detail":null}]}
    """#

    @MainActor
    @Test
    func `overlapping refreshes run Hermes once and the next refresh reads again`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        [ "$*" = "usage --provider google-ai-ultra --json" ] || exit 1
        echo called >> "$HOME/spawns"
        if [ ! -f "$HOME/done" ]; then /bin/sleep 0.5; fi
        echo '\(Self.report)'
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("hermes").path,
            contents: Data(script.utf8),
            attributes: [.posixPermissions: 0o700]))
        let environment = ["HOME": home.path, "PATH": home.path]
        let settings = testSettingsStore(
            suiteName: "hermes-spawn",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        settings.openAIWebAccessEnabled = false
        settings.providerDetectionCompleted = true
        settings.refreshFrequency = .oneMinute
        settings.backgroundWorkLowPowerModePreference = .off
        settings.setProviderEnabled(
            provider: .googleaiultra, metadata: GoogleAIUltraProviderDescriptor.descriptor.metadata, enabled: true)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: environment),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: environment)
        let spawns = home.appendingPathComponent("spawns")
        let first = Task { await store.refreshProvider(.googleaiultra) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: spawns.path), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshProvider(.googleaiultra)
        }
        await first.value
        try Data().write(to: home.appendingPathComponent("done"))
        await store.refreshProvider(.googleaiultra)
        let snapshot = try #require(store.snapshot(for: .googleaiultra))
        #expect(snapshot.primary?.usedPercent == 37.6)
        #expect(snapshot.primary?.resetsAt == nil)
        #expect(abs(snapshot.updatedAt.timeIntervalSince1970 - 1_672_531_200.123) < 0.001)
        #expect(try String(contentsOf: spawns, encoding: .utf8) == "called\n")
        await ProviderInteractionContext.$current.withValue(.userInitiated) {
            await store.refreshProvider(.googleaiultra)
        }
        #expect(try String(contentsOf: spawns, encoding: .utf8) == "called\ncalled\n")
        store.hermesUsageStartedAt = .now - .seconds(61)
        await store.refreshProvider(.googleaiultra)
        #expect(try String(contentsOf: spawns, encoding: .utf8) == "called\ncalled\ncalled\n")
    }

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
