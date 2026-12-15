import Foundation
import Testing
@testable import CodexBarCore

struct SakanaProviderTests {
    @Test
    func `CLI credential file supplies the bearer key and honors SAKANA_HOME`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sakanaHome = root.appendingPathComponent("sakana")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: sakanaHome, withIntermediateDirectories: true)
        try Self.writeVault(
            to: sakanaHome.appendingPathComponent("credentials.json"),
            apiKey: "  'cli-key'  ")

        #expect(SakanaSettingsReader.cliAPIKey(environment: ["SAKANA_HOME": sakanaHome.path]) == "cli-key")
        #expect(SakanaSettingsReader.cliAPIKey(environment: ["HOME": root.path]) == nil)
    }

    @Test
    func `CLI credential parsing fails soft for missing malformed and absent keys`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("credentials.json")

        #expect(SakanaSettingsReader.cliAPIKey(environment: [:], credentialsFileURL: path) == nil)
        try Data("not json {".utf8).write(to: path)
        #expect(SakanaSettingsReader.cliAPIKey(environment: [:], credentialsFileURL: path) == nil)
        try Data(#"{"version":1,"credentials":{"gws/api_key":"other"}}"#.utf8).write(to: path)
        #expect(SakanaSettingsReader.cliAPIKey(environment: [:], credentialsFileURL: path) == nil)
    }

    @Test
    func `automatic fetch chooses API then CLI credentials then cookie`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sakanaHome = root.appendingPathComponent("sakana")
        try FileManager.default.createDirectory(at: sakanaHome, withIntermediateDirectories: true)
        try Self.writeVault(to: sakanaHome.appendingPathComponent("credentials.json"), apiKey: "cli-key")

        let descriptor = SakanaProviderDescriptor.descriptor
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api, .cli, .web])

        let apiContext = ProviderFetchContext.sakana(environment: ["SAKANA_API_KEY": "api-key"])
        let apiStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(apiContext)
        #expect(apiStrategies.map(\.id) == ["sakana.api", "sakana.cli", "sakana.cli.pty", "sakana.js"])
        #expect(await apiStrategies[0].isAvailable(apiContext))

        let cliContext = ProviderFetchContext.sakana(environment: ["SAKANA_HOME": sakanaHome.path])
        let cliStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(cliContext)
        #expect(await !cliStrategies[0].isAvailable(cliContext))
        #expect(await cliStrategies[1].isAvailable(cliContext))

        let cookieContext = ProviderFetchContext.sakana(environment: ["SAKANA_COOKIE": "session=fixture"])
        let cookieStrategies = await descriptor.fetchPlan.pipeline.resolveStrategies(cookieContext)
        #expect(await !cookieStrategies[0].isAvailable(cookieContext))
        #expect(await !cookieStrategies[1].isAvailable(cookieContext))
        #expect(await cookieStrategies[3].isAvailable(cookieContext))
    }

    @Test
    func `explicit source modes never fall through to another credential`() async {
        let descriptor = SakanaProviderDescriptor.descriptor
        let environment = [
            "SAKANA_API_KEY": "api-key",
            "SAKANA_COOKIE": "session=fixture",
        ]
        for (source, expected) in [
            (ProviderSourceMode.api, ["sakana.api"]),
            (.cli, ["sakana.cli", "sakana.cli.pty"]),
            (.web, ["sakana.js"]),
        ] {
            let context = ProviderFetchContext.sakana(source: source, environment: environment)
            let strategies = await descriptor.fetchPlan.pipeline.resolveStrategies(context)
            #expect(strategies.map(\.id) == expected)
        }
    }

    @Test
    func `Auto only falls through after an API credential failure`() async throws {
        let environment = ["SAKANA_API_KEY": "api-key"]
        let context = ProviderFetchContext.sakana(environment: environment)
        let pipeline = SakanaProviderDescriptor.descriptor.fetchPlan.pipeline
        let strategy = try #require(await pipeline.resolveStrategies(context).first)
        let rejected = ProviderFetchClassifiedError(kind: .authenticationExpired, message: "fixture")
        let unavailable = ProviderFetchClassifiedError(kind: .providerUnavailable, message: "fixture")
        #expect(strategy.shouldFallback(on: rejected, context: context))
        #expect(!strategy.shouldFallback(on: unavailable, context: context))
        #expect(!strategy.shouldFallback(on: CancellationError(), context: context))
        #expect(!strategy.shouldFallback(
            on: rejected, context: .sakana(source: .api, environment: environment)))
    }

    @Test
    func `Auto PTY auth failure falls back while explicit CLI reports the error`() async throws {
        let context = ProviderFetchContext.sakana(environment: [:])
        let strategies = await SakanaProviderDescriptor.descriptor.fetchPlan.pipeline.resolveStrategies(context)
        let pty = try #require(strategies.first { $0.id == "sakana.cli.pty" })
        let missing = SakanaCLIError.missingCredentials
        #expect(pty.shouldFallback(on: missing, context: context))
        #expect(!pty.shouldFallback(on: CancellationError(), context: context))
        #expect(!pty.shouldFallback(on: missing, context: .sakana(source: .cli, environment: [:])))
    }

    @Test
    func `Sakana CLI usage panel maps plan quotas reset text and balance`() throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let snapshot = try SakanaCLIParser.parse(
            """
            \u{1B}[2J\u{1B}[H
                Plan        Subscription, then pay-as-you-go
                Window      ██████░░░░ 10.5% · resets in 2h 14m (Fri 10:43)
                Week        ███░░░░░░░ 32% · resets in 3d 4h (Mon 00:00)
                Balance     $12.34
            """,
            now: now)

        #expect(snapshot.identity?.loginMethod == "Subscription, then pay-as-you-go")
        #expect(snapshot.primary?.usedPercent == 10.5)
        #expect(snapshot.primary?.windowMinutes == 300)
        #expect(snapshot.primary?.resetDescription == "resets in 2h 14m (Fri 10:43)")
        #expect(snapshot.secondary?.usedPercent == 32)
        #expect(snapshot.secondary?.windowMinutes == 10080)
        #expect(snapshot.detailRow(label: "Balance")?.value == "$12.34")
        #expect(snapshot.detailRow(label: "Balance")?.usageValue == 12.34)
        #expect(snapshot.updatedAt == now)
    }

    @Test
    func `Sakana CLI parser keeps the less-than quota qualifier`() throws {
        let snapshot = try SakanaCLIParser.parse(
            """
                Plan        Subscription
                Window      ██░░░░░░░░  <1% · resets in 2h 14m (Fri 10:43)
                Week        ███░░░░░░░  32% · resets in 3d 4h (Mon 00:00)
            """)

        let primary = try #require(snapshot.primary)
        #expect(primary.usedPercent > 0)
        #expect(primary.usedPercent < 1)
        #expect(UsageFormatter.percentString(primary.usedPercent) == "<1%")
        #expect(snapshot.secondary?.usedPercent == 32)
    }

    @Test
    func `Sakana CLI parser rejects signed out and empty panels`() {
        #expect(throws: SakanaCLIError.missingCredentials) {
            try SakanaCLIParser.parse("Error: no API key configured (run `sakana login`)")
        }
        #expect(throws: SakanaCLIError.missingCredentials) {
            try SakanaCLIParser.parse("\u{1B}]7501;state=blocked:kind=auth:app=sakana-code\u{1B}\\")
        }
        #expect(throws: SakanaCLIError.parseFailed) {
            try SakanaCLIParser.parse("Usage is not available right now")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `Sakana CLI PTY uses isolated home and parses usage without cookies`() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("sakana")
        let log = root.appendingPathComponent("environment.log")
        let script = """
        #!/bin/sh
        printf '%s\\n' "$SAKANA_HOME" > '\(log.path)'
        printf 'SAKANA_API_KEY=%s\\n' "${SAKANA_API_KEY-<unset>}" >> '\(log.path)'
        printf 'SAKANA_BASE_URL=%s\\n' "${SAKANA_BASE_URL-<unset>}" >> '\(log.path)'
        printf 'SAKANA_CONSOLE_URL=%s\\n' "${SAKANA_CONSOLE_URL-<unset>}" >> '\(log.path)'
        printf 'SAKANA_COOKIE=%s\\n' "${SAKANA_COOKIE-<unset>}" >> '\(log.path)'
        printf '%s %s\\n' "$1" "$2" >> '\(log.path)'
        read -r command
        printf '%s\\n' \\
          '    Plan        Subscription' \\
          '    Window      10.5% · resets in 2h 14m (Fri 10:43)' \\
          '    Week        32%' \\
          '    Balance     $12.34'
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let snapshot = try await SakanaCLIProbe().fetch(environment: [
            "HOME": root.path,
            "SAKANA_CLI_PATH": executable.path,
            "SAKANA_API_KEY": "configured-key",
            "SAKANA_BASE_URL": "https://override.example.invalid/v1",
            "SAKANA_CONSOLE_URL": "https://console.example.invalid",
            "SAKANA_COOKIE": "session=cookie",
        ])
        #expect(snapshot.primary?.usedPercent == 10.5)
        #expect(snapshot.secondary?.usedPercent == 32)
        #expect(snapshot.detailRow(label: "Balance")?.value == "$12.34")
        let environmentLog = try String(contentsOf: log, encoding: .utf8)
        #expect(environmentLog.contains("codexbar-sakana-"))
        #expect(!environmentLog.contains("\(root.path)/.sakana"))
        #expect(environmentLog.contains("-C "))
        #expect(environmentLog.contains("SAKANA_API_KEY=<unset>"))
        #expect(environmentLog.contains("SAKANA_BASE_URL=https://api.sakana.ai/v1"))
        #expect(environmentLog.contains("SAKANA_CONSOLE_URL=<unset>"))
        #expect(environmentLog.contains("SAKANA_COOKIE=<unset>"))
        #expect(!environmentLog.contains("configured-key"))
        #expect(!environmentLog.contains("override.example.invalid"))
    }

    @Test
    func `availability checks configured credentials without a login shell`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let sakanaHome = root.appendingPathComponent("sakana")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sakanaHome, withIntermediateDirectories: true)
        try Self.writeVault(to: sakanaHome.appendingPathComponent("credentials.json"), apiKey: "cli-key")

        // Any interactive-login-shell discovery leaves this marker behind.
        let shellMarker = root.appendingPathComponent("shell-ran")
        let shell = root.appendingPathComponent("shell")
        try Data("#!/bin/sh\nprintf 'ran\\n' >> '\(shellMarker.path)'\n".utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        func environment(_ extra: [String: String] = [:]) -> [String: String] {
            [
                "HOME": home.path,
                "SHELL": shell.path,
                "PATH": root.appendingPathComponent("empty-bin").path,
            ].merging(extra) { _, value in value }
        }

        let availability = try #require(SakanaProviderDescriptor.spec.webSource?.availability)
        #expect(availability(environment(["SAKANA_COOKIE": "session=fixture"])))
        #expect(availability(environment(["SAKANA_API_KEY": "api-key"])))
        #expect(availability(environment(["SAKANA_HOME": sakanaHome.path])))

        let binary = home.appendingPathComponent(".local/bin/sakana")
        try FileManager.default.createDirectory(
            at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        #expect(availability(environment()))

        #expect(!FileManager.default.fileExists(atPath: shellMarker.path))
    }

    private static func writeVault(to url: URL, apiKey: String) throws {
        let payload = """
        {"version":1,"credentials":{"system/api_key":"\(apiKey)"}}
        """
        try Data(payload.utf8).write(to: url)
    }
}

extension ProviderFetchContext {
    fileprivate static func sakana(
        source: ProviderSourceMode = .auto,
        environment: [String: String]) -> ProviderFetchContext
    {
        let environment = ["SAKANA_HOME": "/__codexbar_sakana_fixture__"]
            .merging(environment) { _, value in value }
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: source,
            includeCredits: false,
            includeOptionalUsage: true,
            webTimeout: 15,
            webDebugDumpHTML: false,
            verbose: false,
            env: environment,
            settings: nil,
            fetcher: UsageFetcher(environment: environment),
            claudeFetcher: SakanaUnusedClaudeFetcher(),
            browserDetection: BrowserDetection(cacheTTL: 0))
    }
}

private struct SakanaUnusedClaudeFetcher: ClaudeUsageFetching {
    func detectVersion() -> String? { nil }

    func loadLatestUsage(model _: String) async throws -> ClaudeUsageSnapshot {
        throw ProviderPluginError.script("unused")
    }

    func debugRawProbe(model _: String) async -> String { "unused" }
}
