import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

private enum DoubaoProviderTestError: Error {
    case signedFailed
    case arkShouldNotRun
}

struct DoubaoProviderTests {
    @Test(arguments: [false, true], [false, true])
    func `icon windows fall back to agent plan without changing snapshot identity`(
        hasCodingSession: Bool,
        hasCodingWeekly: Bool)
    {
        let now = Date(timeIntervalSince1970: 42)
        var quotas: [DoubaoCodingPlanUsage.Quota] = [
            .init(level: "agent_5h", percent: 0, resetTime: now),
            .init(level: "agent_weekly", percent: 31, resetTime: now),
            .init(level: "agent_monthly", percent: 72, resetTime: now),
        ]
        if hasCodingSession {
            quotas.append(.init(level: "session", percent: 10, resetTime: nil))
        }
        if hasCodingWeekly {
            quotas.append(.init(level: "weekly", percent: 20, resetTime: nil))
        }
        let snapshot = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: quotas)
            .toUsageSnapshot(updatedAt: now)
        let windows = DoubaoProviderDescriptor.descriptor.presentation.iconWindows(context: .init(
            snapshot: snapshot, secondaryOverrideWindowID: nil, now: now))

        #expect(windows.primary?.usedPercent == (hasCodingSession ? 10 : 0))
        #expect(windows.secondary?.usedPercent == (hasCodingWeekly ? 20 : 31))
        #expect(windows.primary?.windowMinutes == 300)
        #expect(windows.secondary?.windowMinutes == 10080)
        #expect(windows.primary?.resetsAt == (hasCodingSession ? nil : now))
        #expect(windows.secondary?.resetsAt == (hasCodingWeekly ? nil : now))
        #expect(snapshot.primary?.usedPercent == (hasCodingSession ? 10 : nil))
        #expect(snapshot.secondary?.usedPercent == (hasCodingWeekly ? 20 : nil))
        #expect(snapshot.tertiary == nil)
        #expect(snapshot.extraRateWindows?.map(\.id) == [
            "doubao-agent-session", "doubao-agent-weekly", "doubao-agent-monthly",
        ])
    }

    @Test(arguments: ["session", "agent_5h", "agent_weekly", "agent_monthly", "agent_team_5h"])
    func `icon windows preserve missing lanes`(level: String) {
        let now = Date(timeIntervalSince1970: 42)
        let snapshot = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: level, percent: 25, resetTime: nil),
        ]).toUsageSnapshot(updatedAt: now)
        let windows = DoubaoProviderDescriptor.descriptor.presentation.iconWindows(context: .init(
            snapshot: snapshot, secondaryOverrideWindowID: nil, now: now))

        #expect(windows.primary?.usedPercent == (["session", "agent_5h"].contains(level) ? 25 : nil))
        #expect(windows.secondary?.usedPercent == (level == "agent_weekly" ? 25 : nil))
    }

    @Test
    func `menu bar windows fall back to personal agent plan when coding windows are absent`() {
        let now = Date(timeIntervalSince1970: 42)
        let agentOnly = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: "agent_5h", percent: 12, resetTime: nil),
            .init(level: "agent_weekly", percent: 31, resetTime: nil),
            .init(level: "agent_monthly", percent: 72, resetTime: nil),
            .init(level: "agent_team_5h", percent: 95, resetTime: nil),
        ]).toUsageSnapshot(updatedAt: now)

        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .automatic, provider: .doubao, snapshot: agentOnly, supportsAverage: false, now: now)?
            .usedPercent == 72)
        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .primary, provider: .doubao, snapshot: agentOnly, supportsAverage: false, now: now)?
            .usedPercent == 12)
        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .secondary, provider: .doubao, snapshot: agentOnly, supportsAverage: false, now: now)?
            .usedPercent == 31)
        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .tertiary, provider: .doubao, snapshot: agentOnly, supportsAverage: false, now: now)?
            .usedPercent == 72)

        let teamOnly = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: "agent_team_5h", percent: 25, resetTime: nil),
        ]).toUsageSnapshot(updatedAt: now)
        for preference in [MenuBarMetricPreference.automatic, .primary, .secondary, .tertiary] {
            #expect(MenuBarMetricWindowResolver.rateWindow(
                preference: preference, provider: .doubao, snapshot: teamOnly, supportsAverage: false, now: now) == nil)
        }

        let codingAndAgent = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: "session", percent: 10, resetTime: nil),
            .init(level: "weekly", percent: 20, resetTime: nil),
            .init(level: "agent_5h", percent: 0, resetTime: nil),
            .init(level: "agent_weekly", percent: 31, resetTime: nil),
            .init(level: "agent_monthly", percent: 72, resetTime: nil),
        ]).toUsageSnapshot(updatedAt: now)
        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .automatic, provider: .doubao, snapshot: codingAndAgent, supportsAverage: false, now: now)?
            .usedPercent == 20)
        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .primary, provider: .doubao, snapshot: codingAndAgent, supportsAverage: false, now: now)?
            .usedPercent == 10)
        #expect(MenuBarMetricWindowResolver.rateWindow(
            preference: .secondary, provider: .doubao, snapshot: codingAndAgent, supportsAverage: false, now: now)?
            .usedPercent == 20)
    }

    @Test
    @MainActor
    func `widget rows fall back to personal agent plan only when coding windows are absent`() async throws {
        let now = Date(timeIntervalSince1970: 42)
        let settings = testSettingsStore(suiteName: #function, userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])

        let agentOnly = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: "agent_5h", percent: 12, resetTime: now),
            .init(level: "agent_weekly", percent: 31, resetTime: now),
            .init(level: "agent_monthly", percent: 72, resetTime: now),
            .init(level: "agent_team_5h", percent: 95, resetTime: now),
        ]).toUsageSnapshot(updatedAt: now)
        let agentRows = store.widgetUsageRows(provider: .doubao, snapshot: agentOnly, now: now)
        #expect(agentRows.map(\.id) == ["doubao-agent-session", "doubao-agent-weekly", "doubao-agent-monthly"])
        #expect(agentRows.map(\.title) == ["5-hour", "Weekly", "Monthly"])
        #expect(agentRows.compactMap(\.percentLeft) == [88, 69, 28])
        #expect(agentRows.allSatisfy { $0.window != nil })
        store._setSnapshotForTesting(agentOnly, provider: .doubao)
        var publication: WidgetSnapshot?
        store._test_widgetSnapshotSaveOverride = { publication = $0 }
        defer { store._test_widgetSnapshotSaveOverride = nil }
        store.persistWidgetSnapshot(reason: "agent-only")
        await store.widgetSnapshotPersistTask?.value
        let entry = try #require(publication?.entries.first { $0.provider == .doubao })
        #expect([entry.primary, entry.secondary, entry.tertiary].compactMap { $0?.usedPercent } == [12, 31, 72])

        let teamOnly = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: "agent_team_5h", percent: 25, resetTime: nil),
        ]).toUsageSnapshot(updatedAt: now)
        #expect(store.widgetUsageRows(provider: .doubao, snapshot: teamOnly, now: now).isEmpty)

        let codingAndAgent = DoubaoCodingPlanUsage(status: nil, updateTime: nil, quotas: [
            .init(level: "session", percent: 10, resetTime: nil),
            .init(level: "weekly", percent: 20, resetTime: nil),
            .init(level: "agent_5h", percent: 0, resetTime: nil),
            .init(level: "agent_weekly", percent: 31, resetTime: nil),
            .init(level: "agent_monthly", percent: 72, resetTime: nil),
        ]).toUsageSnapshot(updatedAt: now)
        let codingRows = store.widgetUsageRows(provider: .doubao, snapshot: codingAndAgent, now: now)
        #expect(codingRows.map(\.id) == ["primary", "secondary"])
        #expect(codingRows.compactMap(\.percentLeft) == [90, 80])
    }

    @Test
    func `usage snapshot exposes request usage window`() {
        let resetDate = Date(timeIntervalSince1970: 1_742_771_200)
        let snapshot = DoubaoUsageSnapshot(
            remainingRequests: 80,
            limitRequests: 100,
            resetTime: resetDate,
            updatedAt: resetDate,
            apiKeyValid: true)

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary?.usedPercent == 20)
        #expect(usage.primary?.resetDescription == "20/100 requests")
        #expect(usage.primary?.resetsAt == resetDate)
        #expect(usage.identity?.providerID == .doubao)
    }

    @Test
    func `usage snapshot omits unknown request limit when headers are absent`() {
        let now = Date(timeIntervalSince1970: 1_742_771_200)
        let snapshot = DoubaoUsageSnapshot(
            remainingRequests: 0,
            limitRequests: 0,
            resetTime: nil,
            updatedAt: now,
            apiKeyValid: true)

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary == nil)
        #expect(usage.rateLimitsUnavailable(for: .doubao))
    }

    @Test
    func `primary label preserves ark request windows`() {
        let arkWindow = RateWindow(
            usedPercent: 30,
            windowMinutes: nil,
            resetsAt: nil,
            resetDescription: "3/10 requests")
        let codingPlanWindow = RateWindow(
            usedPercent: 30,
            windowMinutes: 5 * 60,
            resetsAt: nil,
            resetDescription: "30% used")
        let unavailableWindow = RateWindow(
            usedPercent: 0,
            windowMinutes: nil,
            resetsAt: nil,
            resetDescription: "No usage data")

        #expect(DoubaoProviderDescriptor.primaryLabel(window: arkWindow) == "Requests")
        #expect(DoubaoProviderDescriptor.primaryLabel(window: codingPlanWindow) == nil)
        #expect(DoubaoProviderDescriptor.primaryLabel(window: unavailableWindow) == nil)
    }

    // MARK: - CLI strategy tests

    @Test
    func `cli strategy returns usage from arkcli`() async throws {
        let expectedDate = Date(timeIntervalSince1970: 42)
        let context = Self.makeContext(
            sourceMode: .cli,
            environment: ["ARKCLI_PATH": "/trusted/arkcli"])
        let strategy = DoubaoCLIFetchStrategy(
            cliUsageLoader: { environment in
                #expect(environment["ARKCLI_PATH"] == "/trusted/arkcli")
                return DoubaoUsageSnapshot(
                    remainingRequests: 0,
                    limitRequests: 0,
                    resetTime: nil,
                    updatedAt: expectedDate,
                    apiKeyValid: true,
                    codingPlanUsage: DoubaoCodingPlanUsage(
                        status: "subscribed",
                        updateTime: expectedDate,
                        quotas: [
                            DoubaoCodingPlanUsage.Quota(level: "session", percent: 42.0, resetTime: nil),
                        ]))
            })

        let result = try await strategy.fetch(context)

        #expect(result.sourceLabel == "cli")
        #expect(result.strategyID == "doubao.cli")
        #expect(result.strategyKind == .cli)
        #expect(result.usage.primary?.usedPercent == 42.0)
    }

    @Test
    func `cli strategy does not cross authentication sources on failure`() {
        let context = Self.makeContext(sourceMode: .auto)
        let strategy = DoubaoCLIFetchStrategy(
            cliUsageLoader: { _ in
                throw DoubaoProviderTestError.signedFailed
            })

        #expect(strategy.shouldFallback(on: DoubaoProviderTestError.signedFailed, context: context) == false)
    }

    @Test
    func `cli strategy does not fall back in explicit cli mode`() {
        let context = Self.makeContext(sourceMode: .cli)
        let strategy = DoubaoCLIFetchStrategy(
            cliUsageLoader: { _ in
                throw DoubaoProviderTestError.signedFailed
            })

        #expect(strategy.shouldFallback(on: DoubaoProviderTestError.signedFailed, context: context) == false)
    }

    @Test
    func `cli cancellation does not fall back to api`() {
        let context = Self.makeContext(sourceMode: .auto)
        let strategy = DoubaoCLIFetchStrategy(
            cliUsageLoader: { _ in
                throw CancellationError()
            })

        #expect(strategy.shouldFallback(on: CancellationError(), context: context) == false)
    }

    // MARK: - API strategy tests

    @Test
    func `api strategy uses ak/sk signed credentials when available`() async throws {
        let expectedDate = Date(timeIntervalSince1970: 99)
        let context = Self.makeContext(
            sourceMode: .api,
            environment: [
                DoubaoSettingsReader.accessKeyIDEnvironmentKeys[0]: "AKLTtest",
                DoubaoSettingsReader.secretAccessKeyEnvironmentKeys[0]: "secret123",
            ])
        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { credentials in
                #expect(credentials.accessKeyID == "AKLTtest")
                #expect(credentials.secretAccessKey == "secret123")
                return DoubaoUsageSnapshot(
                    remainingRequests: 0,
                    limitRequests: 0,
                    resetTime: nil,
                    updatedAt: expectedDate,
                    apiKeyValid: true,
                    codingPlanUsage: DoubaoCodingPlanUsage(
                        status: "subscribed",
                        updateTime: expectedDate,
                        quotas: [
                            DoubaoCodingPlanUsage.Quota(level: "session", percent: 15.0, resetTime: nil),
                        ]))
            },
            arkUsageLoader: { _ in
                Issue.record("Ark probe should not run when signed credentials succeed")
                throw DoubaoProviderTestError.arkShouldNotRun
            })

        let result = try await strategy.fetch(context)

        #expect(result.sourceLabel == "api")
        #expect(result.strategyID == "doubao.api")
        #expect(result.strategyKind == .apiToken)
        #expect(result.usage.primary?.usedPercent == 15.0)
    }

    @Test
    func `api strategy falls back to ark key probe when signed credentials fail`() async throws {
        let expectedDate = Date(timeIntervalSince1970: 42)
        let context = Self.makeContext(
            sourceMode: .api,
            environment: [
                DoubaoSettingsReader.accessKeyIDEnvironmentKeys[0]: "AKLTtest",
                DoubaoSettingsReader.secretAccessKeyEnvironmentKeys[0]: "secret123",
                DoubaoSettingsReader.apiKeyEnvironmentKeys[0]: "ark-env",
            ])
        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { _ in
                throw DoubaoProviderTestError.signedFailed
            },
            arkUsageLoader: { apiKey in
                #expect(apiKey == "ark-env")
                return DoubaoUsageSnapshot(
                    remainingRequests: 7,
                    limitRequests: 10,
                    resetTime: expectedDate,
                    updatedAt: expectedDate,
                    apiKeyValid: true)
            })

        let result = try await strategy.fetch(context)

        #expect(result.sourceLabel == "api")
        #expect(result.usage.primary?.usedPercent == 30)
        #expect(DoubaoProviderDescriptor.primaryLabel(window: result.usage.primary) == "Requests")
    }

    @Test
    func `api strategy does not fall back to cli on failure`() {
        let context = Self.makeContext(sourceMode: .api)
        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { _ in
                throw DoubaoProviderTestError.signedFailed
            },
            arkUsageLoader: { _ in
                throw DoubaoProviderTestError.signedFailed
            })

        #expect(strategy.shouldFallback(on: DoubaoProviderTestError.signedFailed, context: context) == false)
    }

    @Test
    func `api strategy uses ark key probe when no ak/sk credentials`() async throws {
        let expectedDate = Date(timeIntervalSince1970: 42)
        let context = Self.makeContext(
            sourceMode: .api,
            environment: [
                DoubaoSettingsReader.apiKeyEnvironmentKeys[0]: "ark-env",
            ])
        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { _ in
                Issue.record("Signed loader should not run without AK/SK credentials")
                throw DoubaoProviderTestError.signedFailed
            },
            arkUsageLoader: { apiKey in
                #expect(apiKey == "ark-env")
                return DoubaoUsageSnapshot(
                    remainingRequests: 7,
                    limitRequests: 10,
                    resetTime: expectedDate,
                    updatedAt: expectedDate,
                    apiKeyValid: true)
            })

        let result = try await strategy.fetch(context)

        #expect(result.sourceLabel == "api")
        #expect(result.usage.primary?.usedPercent == 30)
    }

    @Test
    func `api strategy cancellation does not fall back to ark key`() async {
        let context = Self.makeContext(
            sourceMode: .api,
            environment: [
                DoubaoSettingsReader.accessKeyIDEnvironmentKeys[0]: "AKLTtest",
                DoubaoSettingsReader.secretAccessKeyEnvironmentKeys[0]: "secret123",
            ])
        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { _ in
                throw CancellationError()
            },
            arkUsageLoader: { _ in
                Issue.record("Ark fallback should not run after cancellation")
                throw DoubaoProviderTestError.arkShouldNotRun
            })

        await #expect(throws: CancellationError.self) {
            try await strategy.fetch(context)
        }
    }

    @Test
    func `api strategy surfaces signed error when no api key available`() async {
        // AK/SK credentials present but signed request fails, and no Ark API key
        // is configured. The signed error (not a generic "missing key") should surface.
        let context = Self.makeContext(
            sourceMode: .api,
            environment: [
                DoubaoSettingsReader.accessKeyIDEnvironmentKeys[0]: "AKLTtest",
                DoubaoSettingsReader.secretAccessKeyEnvironmentKeys[0]: "secret123",
            ])
        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { _ in
                throw DoubaoUsageError.apiError(403, "SignatureExpired")
            },
            arkUsageLoader: { _ in
                Issue.record("Ark probe should not run when no API key is configured")
                throw DoubaoProviderTestError.arkShouldNotRun
            })

        await #expect {
            try await strategy.fetch(context)
        } throws: { error in
            guard case let DoubaoUsageError.apiError(code, _) = error else { return false }
            return code == 403
        }
    }

    // MARK: - resolveStrategies routing tests

    @Test
    func `auto mode uses cli when api credentials are absent`() async {
        let context = Self.makeContext(sourceMode: .auto)
        let strategies = await DoubaoProviderDescriptor.resolveStrategies(context: context)

        #expect(strategies.count == 1)
        #expect(strategies[0].id == "doubao.cli")
        #expect(strategies[0].kind == .cli)
    }

    @Test
    func `auto mode preserves configured api account over ambient cli`() async {
        let context = Self.makeContext(
            sourceMode: .auto,
            environment: [
                DoubaoSettingsReader.apiKeyEnvironmentKeys[0]: "ark-configured-account",
                "ARKCLI_PATH": "/ambient/other-account/arkcli",
            ])
        let strategies = await DoubaoProviderDescriptor.resolveStrategies(context: context)

        #expect(strategies.count == 1)
        #expect(strategies[0].id == "doubao.api")
        #expect(strategies[0].kind == .apiToken)
    }

    @Test
    func `explicit cli mode returns only cli strategy`() async {
        let context = Self.makeContext(sourceMode: .cli)
        let strategies = await DoubaoProviderDescriptor.resolveStrategies(context: context)

        #expect(strategies.count == 1)
        #expect(strategies[0].id == "doubao.cli")
        #expect(strategies[0].kind == .cli)
    }

    @Test
    func `explicit api mode returns only api strategy`() async {
        let context = Self.makeContext(sourceMode: .api)
        let strategies = await DoubaoProviderDescriptor.resolveStrategies(context: context)

        #expect(strategies.count == 1)
        #expect(strategies[0].id == "doubao.api")
        #expect(strategies[0].kind == .apiToken)
    }

    @Test
    func `configured AK SK scrubs ambient Ark API keys`() async throws {
        let base = [
            "ARK_API_KEY": "ark-ambient-key",
            "VOLCENGINE_API_KEY": "volc-ambient-key",
            "DOUBAO_API_KEY": "doubao-ambient-key",
            "UNRELATED": "kept",
        ]
        let config = ProviderConfig(
            id: .doubao,
            apiKey: "AKLT-configured-ak",
            secretKey: "configured-sk")
        let adapter = try #require(DoubaoProviderDescriptor.descriptor.credentials)
        let resolved = adapter.applyConfig(base: base, config: config)

        #expect(resolved[DoubaoSettingsReader.accessKeyIDEnvironmentKeys[0]] == "AKLT-configured-ak")
        #expect(resolved[DoubaoSettingsReader.secretAccessKeyEnvironmentKeys[0]] == "configured-sk")
        for key in DoubaoSettingsReader.apiKeyEnvironmentKeys {
            #expect(resolved[key] == nil)
        }
        #expect(resolved["UNRELATED"] == "kept")

        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { _ in throw DoubaoProviderTestError.signedFailed },
            arkUsageLoader: { _ in throw DoubaoProviderTestError.arkShouldNotRun })
        await #expect(throws: DoubaoProviderTestError.signedFailed) {
            try await strategy.fetch(Self.makeContext(environment: resolved))
        }
    }

    @Test
    func `region-only config preserves ambient AK SK and Ark API key`() throws {
        let base = [
            "VOLCENGINE_ACCESS_KEY_ID": "AKLT-ambient-ak",
            "VOLCENGINE_SECRET_ACCESS_KEY": "ambient-sk",
            "ARK_API_KEY": "ark-ambient-key",
        ]
        let config = ProviderConfig(id: .doubao, region: "cn-shanghai")
        let adapter = try #require(DoubaoProviderDescriptor.descriptor.credentials)
        let resolved = adapter.applyConfig(base: base, config: config)

        #expect(resolved["VOLCENGINE_ACCESS_KEY_ID"] == "AKLT-ambient-ak")
        #expect(resolved["VOLCENGINE_SECRET_ACCESS_KEY"] == "ambient-sk")
        #expect(resolved["ARK_API_KEY"] == "ark-ambient-key")
        #expect(resolved[DoubaoSettingsReader.regionEnvironmentKeys[0]] == "cn-shanghai")
    }

    @Test(arguments: [true, false])
    func `partial saved credentials cannot select another API or CLI account`(accessOnly: Bool) async throws {
        let base = [
            "ARK_API_KEY": "ark-ambient-key",
            "VOLCENGINE_API_KEY": "volc-ambient-key",
            "DOUBAO_API_KEY": "doubao-ambient-key",
            "VOLCENGINE_ACCESS_KEY_ID": "AKLT-ambient-ak",
            "VOLC_SECRETKEY": "ambient-sdk-sk",
            "UNRELATED": "kept",
        ]
        let config = ProviderConfig(
            id: .doubao, apiKey: accessOnly ? "AKLT-configured" : nil, secretKey: accessOnly ? nil : "configured-sk")
        let adapter = try #require(DoubaoProviderDescriptor.descriptor.credentials)
        let resolved = adapter.applyConfig(base: base, config: config)
        #expect(resolved["UNRELATED"] == "kept")
        #expect(DoubaoSettingsReader.accessKeyID(environment: resolved) == nil)
        #expect(DoubaoSettingsReader.secretAccessKey(environment: resolved) == nil)
        #expect(DoubaoSettingsReader.apiKey(environment: resolved) == nil)
        let context = Self.makeContext(sourceMode: .auto, environment: resolved)
        let strategies = await DoubaoProviderDescriptor.resolveStrategies(context: context)
        #expect(strategies.map(\.id) == ["doubao.api"])
        let strategy = DoubaoAPIFetchStrategy(
            signedUsageLoader: { _ in throw DoubaoProviderTestError.signedFailed },
            arkUsageLoader: { _ in throw DoubaoProviderTestError.arkShouldNotRun })
        #expect(await strategy.isAvailable(context))
        await #expect {
            try await strategy.fetch(context)
        } throws: { error in
            error.localizedDescription.contains("Save both Volcengine keys")
        }
    }

    @Test
    func `rate limit reset header parses milliseconds and fractional durations`() async throws {
        let cases: [(header: String, expectedSeconds: TimeInterval)] = [
            ("500ms", 0.5),
            ("1m30.5s", 90.5),
            ("1h2m500ms", 3720.5),
        ]
        for testCase in cases {
            let transport = ProviderHTTPTransportStub { request in
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "x-ratelimit-limit-requests": "100",
                        "x-ratelimit-remaining-requests": "80",
                        "x-ratelimit-reset-requests": testCase.header,
                    ]))
                return (Data("{}".utf8), response)
            }
            let snapshot = try await DoubaoUsageFetcher.fetchUsage(apiKey: "fixture-key", session: transport)
            let resetTime = try #require(snapshot.resetTime)
            #expect(resetTime == snapshot.updatedAt.addingTimeInterval(testCase.expectedSeconds))
        }
    }

    private static func makeContext(
        sourceMode: ProviderSourceMode = .api,
        environment: [String: String] = [:])
        -> ProviderFetchContext
    {
        let browserDetection = BrowserDetection(cacheTTL: 0)
        return ProviderFetchTestFixture.make(
            runtime: .app,
            sourceMode: sourceMode,
            env: environment,
            claudeFetcher: ProviderTestClaudeFetcher(error: DoubaoProviderTestError.signedFailed),
            browserDetection: browserDetection)
    }
}
