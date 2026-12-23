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

    private static let ompReport = #"""
    {
      "generatedAt": 1672531200500,
      "reports": [
        {
          "provider": "google-ai-ultra",
          "fetchedAt": 1672531200123,
          "limits": [
            {
              "id": "monthly",
              "label": "Monthly allowance",
              "window": {
                "id": "monthly",
                "label": "Monthly",
                "resetsAt": 1675238400000
              },
              "amount": {
                "used": 22.2,
                "limit": 100,
                "remaining": 77.8,
                "usedFraction": 0.222,
                "remainingFraction": 0.778,
                "unit": "percent"
              },
              "status": "ok"
            }
          ],
          "metadata": {
            "accountId": "106631297742629003054",
            "email": "ultra@example.com"
          }
        }
      ],
      "accountsWithoutUsage": [],
      "disabledCredentials": []
    }
    """#

    @Test
    func `OMP reports used percent, reset month duration, and account identity`() throws {
        let reset = Date(timeIntervalSince1970: 1_675_238_400)
        let data = Data(Self.ompReport.utf8)
        let usage = try GoogleAIUltraOMPCLIFetchStrategy.parse(data, now: reset.addingTimeInterval(-1))
        #expect(usage.primary?.usedPercent == 22.2)
        #expect(usage.primary?.remainingPercent == 77.8)
        #expect(usage.primary?.resetsAt == reset)
        #expect(usage.primary?.windowMinutes == 44640)
        #expect(abs(usage.updatedAt.timeIntervalSince1970 - 1_672_531_200.123) < 0.001)
        #expect(usage.identity?.accountEmail == "ultra@example.com")
        #expect(usage.identity?.accountID == "106631297742629003054")
        #expect(usage.secondary == nil)

        #expect(throws: ProviderFetchClassifiedError.self) {
            try GoogleAIUltraOMPCLIFetchStrategy.parse(data, now: reset)
        }

        let withoutReset = Self.ompReport.replacingOccurrences(
            of: #""resetsAt": 1675238400000"#,
            with: #""resetsAt": null"#)
        let parsedWithoutReset = try GoogleAIUltraOMPCLIFetchStrategy.parse(
            Data(withoutReset.utf8),
            now: reset.addingTimeInterval(-1))
        #expect(parsedWithoutReset.primary?.resetsAt == nil)
        #expect(parsedWithoutReset.primary?.windowMinutes == nil)

        let fractionOnly = Self.ompReport.replacingOccurrences(
            of: #""used": 22.2,"#,
            with: #""used": null,"#)
        let parsedFraction = try GoogleAIUltraOMPCLIFetchStrategy.parse(
            Data(fractionOnly.utf8),
            now: reset.addingTimeInterval(-1))
        #expect(abs((parsedFraction.primary?.usedPercent ?? -1) - 22.2) < 0.0001)
    }

    @Test
    func `OMP empty, unavailable, and malformed JSON fail closed without leaking diagnostics`() {
        let now = Date(timeIntervalSince1970: 1_675_238_399)
        let inputs: [(String, ProviderFetchClassifiedError.Kind)] = [
            (#"{"reports":[],"accountsWithoutUsage":[],"disabledCredentials":[]}"#, .authenticationExpired),
            (
                #"{"reports":[],"accountsWithoutUsage":[],"disabledCredentials":[{"provider":"google-ai-ultra"}]}"#,
                .authenticationExpired),
            (
                #"{"reports":[],"accountsWithoutUsage":[{"provider":"google-ai-ultra"}],"disabledCredentials":[]}"#,
                .providerUnavailable),
            (#"{"error":"not signed in private-marker"}"#, .authenticationExpired),
            (#"{"error":"private-marker failure"}"#, .providerUnavailable),
            ("{broken", .parseFailure),
            (Self.ompReport.replacingOccurrences(of: "google-ai-ultra", with: "another"), .parseFailure),
            (Self.ompReport.replacingOccurrences(of: "22.2", with: "true"), .parseFailure),
            (Self.ompReport.replacingOccurrences(of: "22.2", with: "101"), .parseFailure),
            (
                Self.ompReport.replacingOccurrences(of: "1675238400000", with: #""invalid""#),
                .parseFailure),
            (
                Self.ompReport.replacingOccurrences(of: "1672531200123", with: "1900000000000"),
                .parseFailure),
        ]
        for (json, kind) in inputs {
            #expect {
                try GoogleAIUltraOMPCLIFetchStrategy.parse(Data(json.utf8), now: now)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    @Test
    func `OMP CLI succeeds standalone and discovers signed-in named profiles`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let personalAgentDir = home
            .appendingPathComponent(".omp/profiles/personal/agent", isDirectory: true)
        try FileManager.default.createDirectory(at: personalAgentDir, withIntermediateDirectories: true)
        try #require(FileManager.default.createFile(
            atPath: personalAgentDir.appendingPathComponent("agent.db").path,
            contents: Data()))

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000) - 10000
        let resetMs = Int64(Date().addingTimeInterval(86400 * 10).timeIntervalSince1970 * 1000)
        let ompPayload = [
            #"{"reports":[{"provider":"google-ai-ultra","fetchedAt":"#,
            "\(nowMs)",
            #","limits":[{"id":"monthly","label":"Monthly allowance","window":{"resetsAt":"#,
            "\(resetMs)",
            #"},"amount":{"used":15.7,"usedFraction":0.157,"unit":"percent"}}],"#,
            #""metadata":{"email":"ultra@example.com"}}],"#,
            #""accountsWithoutUsage":[],"disabledCredentials":[]}"#,
        ].joined()
        let ompScript = """
        #!/bin/sh
        if [ "$1" = "--profile" ] && [ "$2" = "personal" ]; then
          shift 2
          case "$*" in
            *"--no-extensions"*)
              printf '%s' '\(ompPayload)'
              exit 0
              ;;
          esac
        fi
        printf '{"reports":[],"accountsWithoutUsage":[],"disabledCredentials":[]}'
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("omp").path,
            contents: Data(ompScript.utf8),
            attributes: [.posixPermissions: 0o700]))

        let descriptor = GoogleAIUltraProviderDescriptor.descriptor
        let discoveredContext = ProviderCutoverTestSupport.context(
            environment: ["HOME": home.path, "PATH": home.path],
            runtime: .cli)
        let discovered = await descriptor.fetchOutcome(context: discoveredContext)
        guard case let .success(result) = discovered.result else {
            Issue.record("Expected OMP named profile discovery to succeed: \(discovered.result)")
            return
        }
        #expect(result.sourceLabel == "OMP CLI")
        #expect(result.usage.primary?.usedPercent == 15.7)
        #expect(result.usage.identity?.accountEmail == "ultra@example.com")

        // Explicit OMP_PROFILE must not fall back to other named profiles.
        let explicitOtherContext = ProviderCutoverTestSupport.context(
            environment: ["HOME": home.path, "PATH": home.path, "OMP_PROFILE": "work"],
            runtime: .cli)
        let explicitOther = await descriptor.fetchOutcome(context: explicitOtherContext)
        guard case let .failure(otherError) = explicitOther.result else {
            Issue.record("Expected explicit unsigned profile to fail without probing other profiles")
            return
        }
        #expect((otherError as? ProviderFetchClassifiedError)?.kind == .authenticationExpired)

        // Invalid OMP_PROFILE fails closed.
        let invalidProfileContext = ProviderCutoverTestSupport.context(
            environment: ["HOME": home.path, "PATH": home.path, "OMP_PROFILE": "../escape"],
            runtime: .cli)
        let invalidProfile = await descriptor.fetchOutcome(context: invalidProfileContext)
        guard case let .failure(invalidError) = invalidProfile.result else {
            Issue.record("Expected invalid OMP_PROFILE to fail closed")
            return
        }
        #expect((invalidError as? ProviderFetchClassifiedError)?.kind == .providerUnavailable)
    }

    @Test
    func `Hermes falls back to OMP when Hermes is signed out and combines dual failures safely`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let hermesSignedOut = """
        #!/bin/sh
        echo 'not signed in private-hermes-marker' >&2
        exit 1
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("hermes").path,
            contents: Data(hermesSignedOut.utf8),
            attributes: [.posixPermissions: 0o700]))

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000) - 10000
        let resetMs = Int64(Date().addingTimeInterval(86400 * 10).timeIntervalSince1970 * 1000)
        let ompPayload = [
            #"{"reports":[{"provider":"google-ai-ultra","fetchedAt":"#,
            "\(nowMs)",
            #","limits":[{"id":"monthly","label":"Monthly allowance","window":{"resetsAt":"#,
            "\(resetMs)",
            #"},"amount":{"used":41.5,"usedFraction":0.415,"unit":"percent"}}]}],"#,
            #""accountsWithoutUsage":[],"disabledCredentials":[]}"#,
        ].joined()
        let ompSignedIn = """
        #!/bin/sh
        printf '%s' '\(ompPayload)'
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("omp").path,
            contents: Data(ompSignedIn.utf8),
            attributes: [.posixPermissions: 0o700]))

        let context = ProviderCutoverTestSupport.context(
            environment: ["HOME": home.path, "PATH": home.path],
            runtime: .cli)
        let descriptor = GoogleAIUltraProviderDescriptor.descriptor
        let fallback = await descriptor.fetchOutcome(context: context)
        guard case let .success(result) = fallback.result else {
            Issue.record("Expected fallback from signed-out Hermes to signed-in OMP: \(fallback.result)")
            return
        }
        #expect(result.sourceLabel == "OMP CLI")
        #expect(result.usage.primary?.usedPercent == 41.5)

        // When both CLIs are signed out, surface combined guidance without leaking diagnostics.
        let ompSignedOut = """
        #!/bin/sh
        printf '{"reports":[],"accountsWithoutUsage":[],"disabledCredentials":[]}'
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("omp").path,
            contents: Data(ompSignedOut.utf8),
            attributes: [.posixPermissions: 0o700]))
        let bothSignedOut = await descriptor.fetchOutcome(context: context)
        guard case let .failure(error) = bothSignedOut.result else {
            Issue.record("Expected failure when both Hermes and OMP are signed out")
            return
        }
        #expect((error as? ProviderFetchClassifiedError)?.kind == .authenticationExpired)
        #expect(error.localizedDescription.contains("Hermes Agent or OMP"))
        #expect(!error.localizedDescription.contains("private-hermes-marker"))

        // When Hermes has an operational failure while OMP is simply unsigned, preserve Hermes's failure.
        let hermesBroken = """
        #!/bin/sh
        echo 'plugin failed' >&2
        exit 1
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("hermes").path,
            contents: Data(hermesBroken.utf8),
            attributes: [.posixPermissions: 0o700]))
        let preserved = await descriptor.fetchOutcome(context: context)
        guard case let .failure(preservedError) = preserved.result else {
            Issue.record("Expected failure when Hermes is broken and OMP is unsigned")
            return
        }
        #expect((preservedError as? ProviderFetchClassifiedError)?.kind == .providerUnavailable)
        #expect(preservedError.localizedDescription.contains("Hermes"))
    }
}
