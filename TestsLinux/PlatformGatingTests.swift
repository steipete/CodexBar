import Foundation
import Testing
@testable import CodexBarCLI
@testable import CodexBarCore

@Suite(.serialized)
struct PlatformGatingTests {
    @Test
    func `shell probe requests a detached Linux session`() {
        #if os(Linux)
        #expect(ShellCommandLocator.shellSpawnFlags == 0x80)
        #else
        #expect(Bool(true))
        #endif
    }

    @Test
    func ampAutoSource_doesNotRequireWebSupport() async {
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .amp))
    }

    @Test
    func `Perplexity manual and environment sessions bypass browser support`() async {
        let manual = ProviderSettingsSnapshot.make(
            perplexity: .init(cookieSource: .manual, manualCookieHeader: "authjs.session-token=fixture"))
        let automatic = ProviderSettingsSnapshot.make(
            perplexity: .init(cookieSource: .auto, manualCookieHeader: nil))
        let off = ProviderSettingsSnapshot.make(
            perplexity: .init(cookieSource: .off, manualCookieHeader: nil))
        for source in [ProviderSourceMode.auto, .web] {
            #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                source, provider: .perplexity, environment: [:], settings: manual))
            for environment in [
                ["PERPLEXITY_COOKIE": "authjs.session-token=fixture"],
                ["PERPLEXITY_SESSION_TOKEN": "fixture"],
            ] {
                #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                    source, provider: .perplexity, environment: environment, settings: automatic))
                #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                    source, provider: .perplexity, environment: environment, settings: off))
            }
            #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                source, provider: .perplexity, environment: [:], settings: automatic))
        }
    }

    @Test
    func `explicit cookies allow direct web requests while Off and browser discovery stay gated`() async {
        let header = "session=fixture"
        let cases: [(UsageProvider, String, (ProviderCookieSource) -> ProviderSettingsSnapshot)] = [
            (.longcat, LongCatSettingsReader.cookieHeaderKey, { .make(longcat: .init(
                cookieSource: $0, manualCookieHeader: header)) }),
            (.alibaba, AlibabaCodingPlanSettingsReader.cookieHeaderKey, { .make(alibaba: .init(
                cookieSource: $0, manualCookieHeader: header)) }),
            (.alibabatokenplan, AlibabaTokenPlanSettingsReader.cookieHeaderKey, { .make(alibabaTokenPlan: .init(
                cookieSource: $0, manualCookieHeader: header)) }),
        ]
        for (provider, key, settings) in cases {
            for mode in [ProviderSourceMode.auto, .web] {
                let env = [key: header]
                #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                    mode, provider: provider, settings: settings(.manual)))
                #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
                    mode, provider: provider, environment: env))
                // Token Plan can still use the Bailian CLI in Auto, even with cookies disabled.
                let needsBrowser = provider != .alibabatokenplan || mode == .web
                #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                    mode, provider: provider, settings: settings(.auto)) == needsBrowser)
                #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
                    mode, provider: provider, environment: env, settings: settings(.off)) == needsBrowser)
            }
        }
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(.cli, provider: .alibabatokenplan))
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .alibabatokenplan,
            environment: [AlibabaTokenPlanSettingsReader.cookieHeaderKey: header],
            settings: .make(alibabaTokenPlan: .init(cookieSource: .manual, manualCookieHeader: nil))))
    }

    @Test
    func `ollama manual cookie allows auto and web sources`() async {
        let manualCookieSettings = ProviderSettingsSnapshot.make(
            ollama: .init(cookieSource: .manual, manualCookieHeader: "__Secure-session=manual"))

        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .auto,
            provider: .ollama,
            settings: manualCookieSettings))
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .ollama,
            settings: manualCookieSettings))
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(
            .web,
            provider: .ollama,
            settings: ProviderSettingsSnapshot.make(
                ollama: .init(cookieSource: .manual, manualCookieHeader: "   "))))
    }

    @Test
    func claudeAutoSource_allowsPlannerToFallBackToCLI() async {
        #expect(await !CodexBarCLI.sourceModeRequiresWebSupport(.auto, provider: .claude))
        #expect(await CodexBarCLI.sourceModeRequiresWebSupport(.web, provider: .claude))
    }

    @Test
    func claudeAutoPipeline_skipsUnsupportedWebAndUsesCLI() async throws {
        #if os(Linux)
        let binaryURL = try Self.makeClaudeCLI(loggedIn: true)
        defer { try? FileManager.default.removeItem(at: binaryURL) }
        let context = self.makeClaudeAutoContext(env: ["CLAUDE_CLI_PATH": binaryURL.path])
        let cliFetchOverride: ClaudeStatusProbe.FetchOverride = { _, _, _ in
            Self.makeClaudeStatus()
        }
        let outcome = await ClaudeCLIResolver.withResolvedBinaryPathOverrideForTesting(binaryURL.path) {
            await ClaudeCLIAuthStatusProbe.withResultOverrideForTesting(true) {
                await ClaudeStatusProbe.withFetchOverrideForTesting(cliFetchOverride) {
                    await ClaudeProviderDescriptor.makeDescriptor().fetchPlan.fetchOutcome(
                        context: context,
                        provider: .claude)
                }
            }
        }
        let result = try outcome.result.get()

        #expect(result.strategyID == "claude.cli")
        #expect(outcome.attempts.map(\.strategyID) == ["claude.web", "claude.oauth", "claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [false, false, true])
        #else
        #expect(Bool(true))
        #endif
    }

    @Test
    func claudeAutoPipeline_withoutCLIReportsNoAvailableStrategy() async {
        #if os(Linux)
        let context = self.makeClaudeAutoContext()
        let outcome = await ClaudeCLIResolver.withResolvedBinaryPathOverrideForTesting(
            "/definitely/missing/claude")
        {
            await ClaudeProviderDescriptor.makeDescriptor().fetchPlan.fetchOutcome(
                context: context,
                provider: .claude)
        }

        switch outcome.result {
        case .success:
            Issue.record("Expected Claude auto without a CLI to report no available strategy")
        case let .failure(error):
            guard let fetchError = error as? ProviderFetchError else {
                Issue.record("Expected ProviderFetchError, got \(error)")
                return
            }
            switch fetchError {
            case let .noAvailableStrategy(provider):
                #expect(provider == .claude)
            }
        }
        #expect(outcome.attempts.map(\.strategyID) == ["claude.web", "claude.oauth", "claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [false, false, false])
        #else
        #expect(Bool(true))
        #endif
    }

    @Test(arguments: [ProviderSourceMode.auto, .cli])
    func `Claude CLI runtime skips logged out interactive fallback`(sourceMode: ProviderSourceMode) async throws {
        #if os(Linux)
        let invocationLog = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-cli-runtime-invocations-\(UUID().uuidString).log")
        let binaryURL = try Self.makeClaudeCLI(loggedIn: false, invocationLog: invocationLog)
        defer {
            try? FileManager.default.removeItem(at: binaryURL)
            try? FileManager.default.removeItem(at: invocationLog)
        }
        let context = self.makeClaudeContext(
            sourceMode: sourceMode,
            env: ["CLAUDE_CLI_PATH": binaryURL.path])
        let cliFetchOverride: ClaudeStatusProbe.FetchOverride = { _, _, _ in
            Issue.record("Logged-out Claude CLI reached the interactive usage probe")
            return Self.makeClaudeStatus()
        }

        let outcome = await ClaudeCLIAuthStatusProbe.withTimeoutOverrideForTesting(20) {
            await ClaudeStatusProbe.withFetchOverrideForTesting(cliFetchOverride) {
                await ClaudeProviderDescriptor.makeDescriptor().fetchPlan.fetchOutcome(
                    context: context,
                    provider: .claude)
            }
        }

        switch outcome.result {
        case .success:
            Issue.record("Expected logged-out Claude CLI to report no available strategy")
        case let .failure(error):
            guard let fetchError = error as? ProviderFetchError else {
                Issue.record("Expected ProviderFetchError, got \(error)")
                return
            }
            switch fetchError {
            case let .noAvailableStrategy(provider):
                #expect(provider == .claude)
            }
        }
        let expectedStrategyIDs = sourceMode == .auto ? ["claude.web", "claude.oauth", "claude.cli"] : ["claude.cli"]
        #expect(outcome.attempts.map(\.strategyID) == expectedStrategyIDs)
        #expect(outcome.attempts.allSatisfy { !$0.wasAvailable })
        let invocations = try String(contentsOf: invocationLog, encoding: .utf8)
        #expect(invocations == "auth status --json\n")
        #else
        #expect(Bool(true))
        #endif
    }

    @Test
    func `Claude CLI runtime delegates unavailable auth status to owner executable`() async throws {
        let invocationLog = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-cli-runtime-invocations-\(UUID().uuidString).log")
        let binaryURL = try Self.makeClaudeCLI(loggedIn: nil, invocationLog: invocationLog)
        defer {
            try? FileManager.default.removeItem(at: binaryURL)
            try? FileManager.default.removeItem(at: invocationLog)
        }
        let context = self.makeClaudeContext(
            sourceMode: .cli,
            env: ["CLAUDE_CLI_PATH": binaryURL.path])
        let cliFetchOverride: ClaudeStatusProbe.FetchOverride = { _, _, _ in
            Self.makeClaudeStatus()
        }

        let outcome = await ClaudeStatusProbe.withFetchOverrideForTesting(cliFetchOverride) {
            await ClaudeProviderDescriptor.makeDescriptor().fetchPlan.fetchOutcome(
                context: context,
                provider: .claude)
        }
        let result = try outcome.result.get()

        #expect(result.strategyID == "claude.cli")
        #expect(outcome.attempts.map(\.strategyID) == ["claude.cli"])
        #expect(outcome.attempts.map(\.wasAvailable) == [true])
        #expect(try String(contentsOf: invocationLog, encoding: .utf8) == "auth status --json\n")
    }

    @Test
    func claudeOAuthUsageDoesNotDetectCLIVersion() {
        #expect(!CodexBarCLI.shouldDetectVersion(
            provider: .claude,
            result: self.makeResult(kind: .oauth)))
        #expect(CodexBarCLI.shouldDetectVersion(
            provider: .claude,
            result: self.makeResult(kind: .cli)))
        #expect(CodexBarCLI.shouldDetectVersion(
            provider: .codex,
            result: self.makeResult(kind: .oauth)))
    }

    @Test
    func claudeWebFetcher_isNotSupportedOnLinux() async {
        #if os(Linux)
        let error = await #expect(throws: ClaudeWebAPIFetcher.FetchError.self) {
            _ = try await ClaudeWebAPIFetcher.fetchUsage()
        }
        let isExpectedError = error.map { thrown in
            if case .notSupportedOnThisPlatform = thrown { return true }
            return false
        } ?? false
        #expect(isExpectedError)
        #else
        #expect(Bool(true))
        #endif
    }

    @Test
    func claudeWebFetcher_hasSessionKey_isFalseOnLinux() {
        #if os(Linux)
        #expect(ClaudeWebAPIFetcher.hasSessionKey(cookieHeader: nil) == false)
        #else
        #expect(Bool(true))
        #endif
    }

    @Test
    func claudeWebFetcher_sessionKeyInfo_throwsOnLinux() {
        #if os(Linux)
        let error = #expect(throws: ClaudeWebAPIFetcher.FetchError.self) {
            _ = try ClaudeWebAPIFetcher.sessionKeyInfo()
        }
        let isExpectedError = error.map { thrown in
            if case .notSupportedOnThisPlatform = thrown { return true }
            return false
        } ?? false
        #expect(isExpectedError)
        #else
        #expect(Bool(true))
        #endif
    }

    @Test
    func `custom pricing test detector is safe on Linux without test markers`() {
        #if os(Linux)
        let pricing = CostUsageCustomPricing.load(environment: [:])
        #expect(pricing.fingerprint == "none" || !pricing.fingerprint.isEmpty)
        #else
        #expect(Bool(true))
        #endif
    }

    @Test
    func `OpenCodex usage log URL resolution is safe on Linux without test markers`() {
        #if os(Linux)
        // Under test runner, ProcessInfo has test markers, so isRunningTests returns true safely and returns nil
        // without crashing
        let logURL = OpenCodexUsageLog.usageLogURL(environment: [:])
        #expect(logURL == nil)
        let overriddenURL = OpenCodexUsageLog.usageLogURL(environment: ["OPENCODEX_HOME": "/tmp/test"])
        #expect(overriddenURL?.path == "/tmp/test/usage.jsonl")
        #else
        #expect(Bool(true))
        #endif
    }

    private func makeClaudeAutoContext(env: [String: String] = [:]) -> ProviderFetchContext {
        self.makeClaudeContext(sourceMode: .auto, env: env)
    }

    private func makeClaudeContext(
        sourceMode: ProviderSourceMode,
        env: [String: String] = [:]) -> ProviderFetchContext
    {
        let browserDetection = BrowserDetection(cacheTTL: 0)
        let usageDataSource: ClaudeUsageDataSource = sourceMode == .cli ? .cli : .auto
        return ProviderFetchContext(
            runtime: .cli,
            sourceMode: sourceMode,
            includeCredits: false,
            webTimeout: 1,
            webDebugDumpHTML: false,
            verbose: false,
            env: env,
            settings: ProviderSettingsSnapshot.make(claude: .init(
                usageDataSource: usageDataSource,
                webExtrasEnabled: false,
                cookieSource: .auto,
                manualCookieHeader: nil)),
            fetcher: UsageFetcher(environment: env),
            claudeFetcher: ClaudeUsageFetcher(browserDetection: browserDetection),
            browserDetection: browserDetection)
    }

    private static func makeClaudeCLI(loggedIn: Bool?, invocationLog: URL? = nil) throws -> URL {
        if let invocationLog {
            try Data().write(to: invocationLog)
        }
        let binaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("claude-cli-runtime-\(UUID().uuidString)")
        let recordInvocation = invocationLog.map { "printf '%s\\n' \"$*\" >> '\($0.path)'" } ?? ""
        let authStatusJSON = loggedIn.map { #"{"loggedIn":\#($0)}"# } ?? "not-json"
        let script = """
        #!/bin/sh
        \(recordInvocation)
        if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
          printf '%s\\n' '\(authStatusJSON)'
        fi
        """
        try FakeExecutable.install(script, at: binaryURL)
        return binaryURL
    }

    private static func makeClaudeStatus() -> ClaudeStatusSnapshot {
        ClaudeStatusSnapshot(
            sessionPercentLeft: 80,
            weeklyPercentLeft: nil,
            opusPercentLeft: nil,
            accountEmail: nil,
            accountOrganization: nil,
            loginMethod: nil,
            primaryResetDescription: nil,
            secondaryResetDescription: nil,
            opusResetDescription: nil,
            rawText: "stub")
    }

    private func makeResult(kind: ProviderFetchKind) -> ProviderFetchResult {
        ProviderFetchResult(
            usage: UsageSnapshot(
                primary: nil,
                secondary: nil,
                updatedAt: Date(timeIntervalSince1970: 0)),
            credits: nil,
            dashboard: nil,
            sourceLabel: "test",
            strategyID: "test",
            strategyKind: kind)
    }
}
