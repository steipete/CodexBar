import Foundation

public enum DoubaoProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: true,
        usesRegion: true,
        usesSecretKey: true,
        environmentOverride: Self.applyCredentialConfig,
        tokenResolver: { kind, environment, _ in
            guard kind == .primary, let token = DoubaoSettingsReader.apiKey(environment: environment) else {
                return nil
            }
            return ProviderTokenResolution(token: token, source: .environment)
        },
        tokenAccountSupport: TokenAccountSupport(
            title: "Doubao API-key accounts",
            subtitle: "Store labeled Ark API keys. AK/SK pairs and arkcli profiles are not supported here.",
            placeholder: "Ark API key",
            injection: .environment(key: DoubaoSettingsReader.apiKeyEnvironmentKeys[0]),
            requiresManualCookieSource: false,
            cookieName: nil,
            environmentKeysToScrub: DoubaoSettingsReader.apiKeyEnvironmentKeys
                + DoubaoSettingsReader.accessKeyIDEnvironmentKeys
                + DoubaoSettingsReader.secretAccessKeyEnvironmentKeys),
        diagnosticSummary: { account, config, environment, _ in
            var modes = account == nil ? [] : ["tokenAccount"]
            let resolved = account == nil ? Self.applyCredentialConfig(base: environment, config: config) : environment
            if Self.hasConfiguredAPICredentials(environment: resolved) { modes.append("api") }
            return ProviderDiagnosticAuthSummary(configured: !modes.isEmpty, modes: modes)
        },
        selectedAccountSourceModeResolver: { base, account, _ in account == nil ? base : .api })

    public static func primaryLabel(window: RateWindow?) -> String? {
        guard window?.windowMinutes == nil,
              window?.resetDescription?.localizedCaseInsensitiveContains("request") == true
        else {
            return nil
        }
        return "Requests"
    }

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .doubao,
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .doubao,
                displayName: "Doubao",
                sessionLabel: "5-hour",
                weeklyLabel: "Weekly",
                opusLabel: "Monthly",
                supportsOpus: true,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Doubao usage",
                cliName: "doubao",
                defaultEnabled: false,
                widgetSelectable: false,
                debugLogUnavailableMessage: "Doubao debug log not yet implemented",
                dashboardURL: "https://console.volcengine.com/ark/region:ark+cn-beijing/openManagement?LLM=%7B%7D&advancedActiveKey=subscribe",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .doubao),
                iconResourceName: "ProviderIcon-doubao",
                color: ProviderColor(hex: 0x3370FF),
                confettiPalette: [
                    ProviderColor(hex: 0x0057FF),
                    ProviderColor(hex: 0xEFC5BA),
                    ProviderColor(hex: 0x493530),
                ],
                widgetColor: ProviderColor(hex: 0x2D88FF)),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Doubao cost summary is not available." }),
            pace: .calendarMonthResetWindow,
            presentation: ProviderUsagePresentation(
                iconWindowResolver: { context in
                    ProviderUsageWindowPair(
                        primary: context.snapshot.primary ?? Self.agentPlanWindow(
                            in: context.snapshot,
                            id: Self.agentSessionWindowID)?.window,
                        secondary: context.snapshot.secondary ?? Self.agentPlanWindow(
                            in: context.snapshot,
                            id: Self.agentWeeklyWindowID)?.window)
                },
                menuBarWindowResolver: self.menuBarWindow,
                widgetRowResolver: self.widgetRows,
                primaryBindingQuotaLanes: [.secondary, .tertiary]),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli, .api],
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "doubao",
                aliases: ["volcengine", "ark", "bytedance"],
                versionDetector: nil))
    }

    private static let agentSessionWindowID = "doubao-agent-session"
    private static let agentWeeklyWindowID = "doubao-agent-weekly"
    private static let agentMonthlyWindowID = "doubao-agent-monthly"
    private static let personalAgentPlanWindowIDs = [
        agentSessionWindowID,
        agentWeeklyWindowID,
        agentMonthlyWindowID,
    ]

    private static func agentPlanWindow(in snapshot: UsageSnapshot, id: String) -> NamedRateWindow? {
        snapshot.extraRateWindows?.first(where: { $0.id == id && $0.usageKnown })
    }

    private static func menuBarWindow(
        context: ProviderMenuBarWindowContext) -> ProviderMenuBarWindowResolution
    {
        let snapshot = context.snapshot
        guard snapshot.primary == nil, snapshot.secondary == nil, snapshot.tertiary == nil else {
            return .unhandled
        }
        let session = Self.agentPlanWindow(in: snapshot, id: Self.agentSessionWindowID)?.window
        let weekly = Self.agentPlanWindow(in: snapshot, id: Self.agentWeeklyWindowID)?.window
        let monthly = Self.agentPlanWindow(in: snapshot, id: Self.agentMonthlyWindowID)?.window
        switch context.metric {
        case .automatic:
            return .automaticCandidates([session, weekly, monthly].compactMap(\.self))
        case .primary:
            return .resolved(session ?? weekly ?? monthly)
        case .secondary:
            return .resolved(weekly ?? session ?? monthly)
        case .tertiary:
            return .resolved(monthly ?? session ?? weekly)
        case .primaryAndSecondary:
            return .resolved(ProviderUsagePresentation.mostConstrained(session, weekly))
        case .average:
            if context.supportsAverage, let session, let weekly {
                return .resolved(RateWindow(
                    usedPercent: (session.usedPercent + weekly.usedPercent) / 2,
                    windowMinutes: nil,
                    resetsAt: nil,
                    resetDescription: nil))
            }
            return .resolved(session ?? weekly ?? monthly)
        default:
            return .unhandled
        }
    }

    private static func widgetRows(
        _ rows: [WidgetSnapshot.WidgetUsageRowSnapshot],
        snapshot: UsageSnapshot,
        metric _: ProviderMenuBarMetric) -> [WidgetSnapshot.WidgetUsageRowSnapshot]
    {
        guard rows.allSatisfy({ $0.percentLeft == nil }) else { return rows }
        let agentRows = Self.personalAgentPlanWindowIDs.compactMap { id -> WidgetSnapshot.WidgetUsageRowSnapshot? in
            guard let namedWindow = Self.agentPlanWindow(in: snapshot, id: id) else { return nil }
            return WidgetSnapshot.WidgetUsageRowSnapshot(
                id: namedWindow.id,
                title: namedWindow.title,
                percentLeft: namedWindow.window.remainingPercent,
                window: namedWindow.window)
        }
        return agentRows.isEmpty ? rows : agentRows
    }

    private static func applyCredentialConfig(
        base: [String: String],
        config: ProviderConfig?) -> [String: String]
    {
        guard let config else { return base }
        var environment = base
        if let region = config.sanitizedRegion {
            environment[DoubaoSettingsReader.regionEnvironmentKeys[0]] = region
        }
        let apiKey = config.sanitizedAPIKey
        if let apiKey, !apiKey.hasPrefix("AKLT") {
            for key in DoubaoSettingsReader.accessKeyIDEnvironmentKeys
                + DoubaoSettingsReader.secretAccessKeyEnvironmentKeys
            {
                environment.removeValue(forKey: key)
            }
            environment[DoubaoSettingsReader.apiKeyEnvironmentKeys[0]] = apiKey
            return environment
        }
        let accessKeyID = apiKey ?? DoubaoSettingsReader.accessKeyID(environment: base)
        let secretAccessKey = config.sanitizedSecretKey ?? DoubaoSettingsReader.secretAccessKey(environment: base)
        if let accessKeyID, let secretAccessKey {
            if apiKey != nil || config.sanitizedSecretKey != nil {
                for key in DoubaoSettingsReader.apiKeyEnvironmentKeys {
                    environment.removeValue(forKey: key)
                }
            }
            environment[DoubaoSettingsReader.accessKeyIDEnvironmentKeys[0]] = accessKeyID
            environment[DoubaoSettingsReader.secretAccessKeyEnvironmentKeys[0]] = secretAccessKey
            let region = config.sanitizedRegion
                ?? SettingsValue.first(in: base, keys: DoubaoSettingsReader.regionEnvironmentKeys)
            if let region {
                environment[DoubaoSettingsReader.regionEnvironmentKeys[0]] = region
            }
        }
        return environment
    }

    static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .auto:
            // Persisted credentials identify a specific account. Do not let an ambient arkcli
            // session silently replace it with another account in auto mode.
            if self.hasConfiguredAPICredentials(environment: context.env) {
                [DoubaoAPIFetchStrategy()]
            } else {
                [DoubaoCLIFetchStrategy()]
            }
        case .cli:
            // Explicit CLI source: arkcli only, no API fallback.
            [DoubaoCLIFetchStrategy()]
        case .api:
            // Explicit API source: AK/SK signed or API key probe only, no SSO fallback.
            [DoubaoAPIFetchStrategy()]
        case .web, .oauth, .statusline:
            []
        }
    }

    fileprivate static func hasConfiguredAPICredentials(environment: [String: String]) -> Bool {
        DoubaoSettingsReader.codingPlanCredentials(environment: environment) != nil ||
            ProviderTokenResolver.token(for: .doubao, environment: environment) != nil
    }
}

// MARK: - CLI strategy (arkcli SSO)

struct DoubaoCLIFetchStrategy: ProviderFetchStrategy {
    let id: String = "doubao.cli"
    let kind: ProviderFetchKind = .cli
    private(set) var cliUsageLoader: @Sendable ([String: String]) async throws -> DoubaoUsageSnapshot = { environment in
        try await DoubaoUsageFetcher.fetchCodingPlanUsage(environment: environment)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let usage = try await self.cliUsageLoader(context.env)
        return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "cli")
    }
}

// MARK: - API strategy (AK/SK signed + Ark API key probe)

struct DoubaoAPIFetchStrategy: ProviderFetchStrategy {
    let id: String = "doubao.api"
    let kind: ProviderFetchKind = .apiToken
    private(set) var signedUsageLoader: @Sendable (DoubaoCodingPlanCredentials) async throws -> DoubaoUsageSnapshot = {
        try await DoubaoUsageFetcher.fetchCodingPlanUsage(credentials: $0)
    }

    private(set) var arkUsageLoader: @Sendable (String) async throws -> DoubaoUsageSnapshot = {
        try await DoubaoUsageFetcher.fetchUsage(apiKey: $0)
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode == .api || DoubaoProviderDescriptor.hasConfiguredAPICredentials(environment: context.env)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let apiKey = ProviderTokenResolver.token(for: .doubao, environment: context.env)
        if let credentials = DoubaoSettingsReader.codingPlanCredentials(environment: context.env) {
            do {
                let usage = try await self.signedUsageLoader(credentials)
                return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "api")
            } catch {
                if apiKey == nil || error is CancellationError || (error as? URLError)?.code == .cancelled
                    || Task.isCancelled
                {
                    throw error
                }
            }
        }

        guard let apiKey else { throw DoubaoUsageError.missingCredentials }
        let usage = try await self.arkUsageLoader(apiKey)
        return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "api")
    }
}
