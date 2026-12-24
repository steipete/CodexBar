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
    func `a stale Hermes override still finds Hermes on PATH`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("hermes").path,
            contents: Data("#!/bin/sh\nprintf '%s' '\(Self.report)'".utf8),
            attributes: [.posixPermissions: 0o700]))
        let context = ProviderCutoverTestSupport.context(
            environment: ["HOME": home.path, "PATH": home.path, "HERMES_CLI_PATH": home.path + "/gone"],
            runtime: .cli)
        let usage = try await GoogleAIUltraProviderDescriptor.descriptor.fetchOutcome(context: context).result.get()
        #expect(usage.sourceLabel == "Hermes CLI")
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

        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("omp").path,
            contents: Data("#!/bin/sh\nprintf '%s' '\(Self.ompWithoutReset)'".utf8),
            attributes: [.posixPermissions: 0o700]))
        let fallback = try await descriptor.fetchOutcome(context: context).result.get()
        #expect(fallback.sourceLabel == "OMP CLI")
        #expect(fallback.usage.primary?.usedPercent == 22.2)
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
                try GoogleAIUltraCLIFetchStrategy.hermes.parse(Data(json.utf8))
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    @Test
    func `Hermes reports used percent and the month ending at its reset`() throws {
        let withoutReset = try GoogleAIUltraCLIFetchStrategy.hermes.parse(Data(Self.report.utf8))
        #expect(withoutReset.primary?.resetsAt == nil)
        #expect(abs(withoutReset.updatedAt.timeIntervalSince1970 - 1_672_531_200.123) < 0.001)

        let report = Self.report.replacingOccurrences(
            of: #""resets_at":null"#, with: #""resets_at":"2023-02-01T08:00:00+00:00""#)
        let data = Data(report.utf8)
        let reset = Date(timeIntervalSince1970: 1_675_238_400)
        let usage = try GoogleAIUltraCLIFetchStrategy.hermes.parse(data, now: reset.addingTimeInterval(-1))
        #expect(usage.primary?.usedPercent == 37.6)
        #expect(usage.primary?.remainingPercent == 62.4)
        #expect(usage.primary?.resetsAt == reset)
        #expect(usage.primary?.windowMinutes == 44640)
        #expect(usage.identity == nil)
        #expect(usage.secondary == nil)
        #expect(throws: ProviderFetchClassifiedError.self) {
            try GoogleAIUltraCLIFetchStrategy.hermes.parse(data, now: reset)
        }
    }

    private static let ompAccount = #"""
    {"provider":"google-ai-ultra","fetchedAt":1672531200123,
      "limits":[{"id":"monthly","window":{"resetsAt":1675238400000},
        "amount":{"used":22.2,"usedFraction":0.222,"unit":"percent"}}],
      "metadata":{"accountId":"example-id","email":"ultra@example.com"}}
    """#
    private static let ompReport = #"{"reports":[\#(ompAccount)]}"#

    private static let ompWithoutReset = ompReport.replacingOccurrences(of: "1675238400000", with: "null")

    @Test
    func `OMP reports one monthly allowance with its own account and optional reset`() throws {
        let reset = Date(timeIntervalSince1970: 1_675_238_400)
        let omp = GoogleAIUltraCLIFetchStrategy.omp
        let usage = try omp.parse(Data(Self.ompReport.utf8), now: reset.addingTimeInterval(-1))
        #expect(usage.primary?.usedPercent == 22.2)
        #expect(usage.primary?.resetsAt == reset)
        #expect(usage.primary?.windowMinutes == 44640)
        #expect(abs(usage.updatedAt.timeIntervalSince1970 - 1_672_531_200.123) < 0.001)
        #expect(usage.identity?.accountEmail == "ultra@example.com")
        #expect(usage.identity?.accountID == "example-id")
        #expect(throws: ProviderFetchClassifiedError.self) { try omp.parse(Data(Self.ompReport.utf8), now: reset) }
        let fraction = Self.ompWithoutReset.replacingOccurrences(of: #""used":22.2,"#, with: "")
        let parsed = try omp.parse(Data(fraction.utf8))
        #expect(parsed.primary?.resetsAt == nil)
        #expect(abs((parsed.primary?.usedPercent ?? -1) - 22.2) < 0.0001)
    }

    @Test
    func `OMP rejects malformed reports without exposing diagnostics`() {
        let now = Date(timeIntervalSince1970: 1_675_238_399)
        let multiple = #"{"reports":[\#(Self.ompAccount),\#(Self.ompAccount)]}"#
        #expect {
            try GoogleAIUltraCLIFetchStrategy.omp.parse(Data(multiple.utf8), now: now)
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                error.localizedDescription.contains("OMP profile") && error.localizedDescription.contains("one")
        }
        let inputs: [(String, ProviderFetchClassifiedError.Kind)] = [
            (#"{"reports":[],"disabledCredentials":[{"provider":"google-ai-ultra"}]}"#, .authenticationExpired),
            (#"{"reports":[],"accountsWithoutUsage":[{"provider":"google-ai-ultra"}]}"#, .providerUnavailable),
            (#"{"error":"private-marker"}"#, .providerUnavailable),
            (Self.ompReport.replacingOccurrences(of: "google-ai-ultra", with: "another"), .parseFailure),
            (Self.ompReport.replacingOccurrences(of: "22.2", with: "101"), .parseFailure),
            (Self.ompReport.replacingOccurrences(of: "1675238400000", with: "1e18"), .parseFailure),
            (Self.ompReport.replacingOccurrences(of: "1675238400000", with: "1e30"), .parseFailure),
            (Self.ompReport.replacingOccurrences(of: "1672531200123", with: "1900000000000"), .parseFailure),
        ]
        for (json, kind) in inputs {
            #expect {
                try GoogleAIUltraCLIFetchStrategy.omp.parse(Data(json.utf8), now: now)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }

    @Test
    func `OMP uses only the default or explicitly selected profile`() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let agent = home.appendingPathComponent(".omp/profiles/personal/agent")
        try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
        try Data().write(to: agent.appendingPathComponent("agent.db"))
        let command = "usage --provider google-ai-ultra --json --no-extensions"
        let script = """
        #!/bin/sh
        echo "$*" >> "$HOME/calls"
        echo "$PI_CODING_AGENT_DIR" > "$HOME/agent-dir"
        [ -z "$GOOGLE_AI_ULTRA_ACCESS_TOKEN" ] || exit 1
        case "$*" in
          "\(command)") echo '{"reports":[]}' ;;
          "--profile personal \(command)") printf '%s' '\(Self.ompWithoutReset)' ;;
          *) exit 1 ;;
        esac
        """
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("omp").path,
            contents: Data(script.utf8),
            attributes: [.posixPermissions: 0o700]))

        let descriptor = GoogleAIUltraProviderDescriptor.descriptor
        func fetch(_ extra: [String: String]) async -> ProviderFetchOutcome {
            var env = ["HOME": home.path, "PATH": home.path, "GOOGLE_AI_ULTRA_ACCESS_TOKEN": "synthetic"]
            env.merge(extra) { _, new in new }
            return await descriptor.fetchOutcome(context: ProviderCutoverTestSupport.context(environment: env))
        }
        let unselected = await fetch([:])
        guard case let .failure(error) = unselected.result else {
            Issue.record("Refresh searched an unselected named OMP profile")
            return
        }
        #expect((error as? ProviderFetchClassifiedError)?.kind == .authenticationExpired)
        let explicitDefault = await fetch([
            "OMP_PROFILE": "",
            "PI_PROFILE": "personal",
            "PI_CODING_AGENT_DIR": "./omp-agent",
        ])
        let directory = try String(contentsOf: home.appendingPathComponent("agent-dir"), encoding: .utf8)
        #expect(directory == "\(FileManager.default.currentDirectoryPath)/omp-agent\n")
        #expect(throws: ProviderFetchClassifiedError.self) { try explicitDefault.result.get() }
        let selected = try? await fetch(["PI_PROFILE": "personal"]).result.get()
        #expect(selected?.sourceLabel == "OMP CLI")
        #expect(selected?.usage.primary?.usedPercent == 22.2)
        let invalid = await fetch(["OMP_PROFILE": "../escape"])
        #expect(throws: ProviderFetchClassifiedError.self) { try invalid.result.get() }
        try #require(FileManager.default.createFile(
            atPath: home.appendingPathComponent("omp").path,
            contents: Data("#!/missing/interpreter\n".utf8),
            attributes: [.posixPermissions: 0o700]))
        let broken = await fetch(["OMP_PROFILE": "personal"])
        #expect {
            try broken.result.get()
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.message.contains("OMP usage unavailable") == true
        }
        let calls = try String(contentsOf: home.appendingPathComponent("calls"), encoding: .utf8)
        #expect(calls == "\(command)\n\(command)\n--profile personal \(command)\n")
    }
}
