import Foundation

public enum DeepSeekProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter(
        environmentProjections: [
            .cookieHeader(DeepSeekSettingsReader.platformTokenEnvironmentKey),
            ProviderCredentialEnvironmentProjection(
                key: DeepSeekSettingsReader.profileIDEnvironmentKey,
                value: { $0.sanitizedDeepSeekProfileID }),
            ProviderCredentialEnvironmentProjection(
                key: DeepSeekSettingsReader.profileScopeEnvironmentKey,
                value: { $0.sanitizedDeepSeekProfileScope }),
        ],
        tokenResolver: { kind, environment, _ in
            guard kind == .primary, let token = DeepSeekSettingsReader.apiKey(environment: environment) else {
                return nil
            }
            return ProviderTokenResolution(token: token, source: .environment)
        },
        tokenAccountSupport: TokenAccountSupport(
            title: "API tokens",
            subtitle: "Store multiple DeepSeek API keys.",
            placeholder: "Paste API key…",
            injection: .environment(key: DeepSeekSettingsReader.apiKeyEnvironmentKey),
            requiresManualCookieSource: false,
            cookieName: nil,
            environmentKeysToScrub: DeepSeekSettingsReader.apiKeyEnvironmentKeys),
        authDetector: { environment, _ in
            var modes = DeepSeekSettingsReader.apiKey(environment: environment) == nil ? [] : ["api"]
            if DeepSeekSettingsReader.platformToken(environment: environment) != nil { modes.append("web") }
            return modes
        },
        missingCredentialMessage: { _ in DeepSeekUsageError.missingCredentials.errorDescription })

    private static let optionalResolutionJoinGrace: Duration = .seconds(5)
    private static let platformResolutionJoinGrace: Duration = .seconds(20)

    struct FetchOperations: Sendable {
        let fetchUsage: @Sendable (String, String?, Bool) async throws -> DeepSeekUsageSnapshot
        let resolveAutomaticSession:
            @Sendable (String?, Bool, Bool, Bool, BrowserDetection, Bool) async
            -> DeepSeekPlatformTokenImporter.Resolution

        static var live: FetchOperations {
            FetchOperations(
                fetchUsage: DeepSeekUsageFetcher.fetchUsage,
                resolveAutomaticSession: { profileID, explicit, includeBalance, includeOptional, detection, verbose in
                    let logger: (@Sendable (String) -> Void)? = if verbose {
                        { print($0) }
                    } else {
                        nil
                    }
                    return await DeepSeekPlatformTokenImporter.resolveAutomaticSession(
                        selectedProfileID: profileID,
                        requiresExplicitSelection: explicit,
                        includePlatformBalance: includeBalance,
                        includeOptionalUsage: includeOptional,
                        browserDetection: detection,
                        logger: logger)
                })
        }
    }

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .deepseek,
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .deepseek,
                displayName: "DeepSeek",
                sessionLabel: "Balance",
                weeklyLabel: "Balance",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show DeepSeek usage",
                cliName: "deepseek",
                defaultEnabled: false,
                widgetSelectable: true,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                balanceOnly: true,
                usesDetailBackedWindow: true,
                browserCookieOrder: nil,
                dashboardURL: "https://platform.deepseek.com/usage",
                statusPageURL: nil,
                statusLinkURL: "https://status.deepseek.com"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .deepseek),
                iconResourceName: "ProviderIcon-deepseek",
                color: ProviderColor(hex: 0x4D6BFE),
                confettiPalette: [
                    ProviderColor(hex: 0x4D6BFE),
                    ProviderColor(hex: 0x3982FF),
                    ProviderColor(hex: 0x020E36),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: true,
                noDataMessage: { "Detailed usage unavailable." },
                isUsageUnavailable: { $0.costUsage == nil },
                showsCostMenuSection: false,
                primaryValue: .latestDaily,
                showsRequestHistory: false),
            presentation: ProviderUsagePresentation(
                menuCard: ProviderMenuCardPresentation(
                    usageNotesResolver: { context in
                        if context.isRefreshing {
                            return .localized([])
                        }
                        let credentialNote: [String]? = switch context.snapshot?.deepseekDetailedUsageState {
                        case .webSessionRequired:
                            ["Sign in to DeepSeek Platform in a Chromium-based browser for detailed usage."]
                        case .profileSelectionRequired:
                            ["Select a DeepSeek browser profile in Settings."]
                        default: nil
                        }
                        if context.snapshot?.primary == nil, let credentialNote {
                            return .localized(credentialNote)
                        }
                        guard context.costSummaryInlineEnabled, context.showOptionalUsage else {
                            return .unhandled
                        }
                        guard context.snapshot?.details.isEmpty == false else {
                            return .localized(credentialNote ?? ["Detailed usage unavailable."])
                        }
                        return .unhandled
                    },
                    showsPrimaryBalanceDescription: true,
                    hidesPrimaryResetWithoutDate: true,
                    movePrimaryDetailToStatus: { _ in true }),
                optionalDetails: ProviderOptionalDetailsPresentation(
                    hidesAllWithoutOptionalUsage: true,
                    costSummaryTitles: ["Usage", "Spend"])),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .api, .web],
                hasDirectWebSource: { Self.platformToken($0) != nil },
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "deepseek",
                aliases: ["deep-seek", "ds"],
                versionDetector: nil),
            configNormalizer: { config in
                config.deepseekProfileID = config.sanitizedDeepSeekProfileID
                config.deepseekProfileScope = config.sanitizedDeepSeekProfileScope
            })
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .api:
            [DeepSeekAPIFetchStrategy()]
        case .web:
            [DeepSeekPlatformFetchStrategy()]
        case .auto:
            if ProviderTokenResolver.token(for: .deepseek, environment: context.env) != nil {
                [DeepSeekAPIFetchStrategy()]
            } else {
                [DeepSeekPlatformFetchStrategy()]
            }
        case .cli, .oauth, .statusline:
            []
        }
    }

    static func loadUsage(
        apiKey: String,
        context: ProviderFetchContext,
        optionalResolutionJoinGrace: Duration = DeepSeekProviderDescriptor.optionalResolutionJoinGrace,
        operations: FetchOperations = .live) async throws -> UsageSnapshot
    {
        guard context.includeOptionalUsage else {
            return try await operations.fetchUsage(apiKey, nil, false).toUsageSnapshot()
        }
        if let session = DeepSeekSettingsReader.scopedPlatformToken(
            environment: context.env,
            selectedTokenAccountID: context.selectedTokenAccountID,
            apiKey: apiKey)
        {
            return try await operations.fetchUsage(apiKey, session, true).toUsageSnapshot()
        }

        let resolutionTask = self.resolveSession(
            apiKey: apiKey, context: context, includeBalance: false, operations: operations)
        let resolutionJoin = BoundedTaskJoin(sourceTask: resolutionTask)

        let balance: DeepSeekUsageSnapshot
        do {
            balance = try await operations.fetchUsage(apiKey, nil, false)
        } catch {
            resolutionTask.cancel()
            throw error
        }

        switch await resolutionJoin.value(joinGrace: optionalResolutionJoinGrace) {
        case let .value(resolution):
            try Task.checkCancellation()
            return self.combinedSnapshot(balance: balance, resolution: resolution)
        case .timedOut:
            try Task.checkCancellation()
        case let .failure(error):
            if error is CancellationError || Task.isCancelled {
                throw error
            }
        }
        return self.combinedSnapshot(balance: balance, resolution: .unavailable)
    }

    private static func combinedSnapshot(
        balance: DeepSeekUsageSnapshot,
        resolution: DeepSeekPlatformTokenImporter.Resolution) -> UsageSnapshot
    {
        DeepSeekUsageSnapshot(
            hasBalance: balance.hasBalance,
            isAvailable: balance.isAvailable,
            currency: balance.currency,
            totalBalance: balance.totalBalance,
            grantedBalance: balance.grantedBalance,
            toppedUpBalance: balance.toppedUpBalance,
            usageSummary: resolution.selectedSummary,
            detailedUsageState: resolution.detailedUsageState,
            platformProfiles: resolution.profiles,
            platformBalanceOwner: balance.platformBalanceOwner,
            updatedAt: balance.updatedAt).toUsageSnapshot()
    }

    private static func resolveSession(
        apiKey: String?,
        context: ProviderFetchContext,
        includeBalance: Bool,
        operations: FetchOperations) -> Task<DeepSeekPlatformTokenImporter.Resolution, Error>
    {
        let profileSelection = DeepSeekSettingsReader.profileSelection(
            environment: context.env,
            selectedTokenAccountID: context.selectedTokenAccountID,
            apiKey: apiKey)
        return Task {
            await operations.resolveAutomaticSession(
                profileSelection.profileID,
                profileSelection.requiresExplicitSelection,
                includeBalance,
                context.includeOptionalUsage,
                context.browserDetection,
                context.verbose)
        }
    }

    private static func platformToken(_ context: ProviderFetchContext) -> String? {
        DeepSeekSettingsReader.scopedPlatformToken(
            environment: context.env,
            selectedTokenAccountID: context.selectedTokenAccountID,
            apiKey: ProviderTokenResolver.token(for: .deepseek, environment: context.env))
    }

    static let profileSelectionRequired = ProviderFetchClassifiedError(
        kind: .missingCredential,
        message: "Choose a DeepSeek browser profile in CodexBar Settings, or use an API key with --source api.")

    static func loadPlatformUsage(
        context: ProviderFetchContext,
        resolutionJoinGrace: Duration = DeepSeekProviderDescriptor.platformResolutionJoinGrace,
        operations: FetchOperations = .live) async throws -> UsageSnapshot
    {
        if let session = self.platformToken(context) {
            return try await DeepSeekUsageFetcher.fetchPlatformUsage(
                platformToken: session,
                includeOptionalUsage: context.includeOptionalUsage).toUsageSnapshot()
        }

        let apiKey = ProviderTokenResolver.token(for: .deepseek, environment: context.env)
        let resolutionTask = self.resolveSession(
            apiKey: apiKey, context: context, includeBalance: true, operations: operations)
        let resolutionJoin = BoundedTaskJoin(sourceTask: resolutionTask)
        let resolution: DeepSeekPlatformTokenImporter.Resolution
        switch await resolutionJoin.value(joinGrace: resolutionJoinGrace) {
        case let .value(value):
            resolution = value
        case .timedOut:
            let timeout = DeepSeekUsageError.networkError("Browser session resolution timed out")
            if let transport = DeepSeekPlatformTransportError(
                owner: nil,
                underlyingError: URLError(.timedOut),
                description: timeout.localizedDescription)
            {
                throw transport
            }
            throw timeout
        case let .failure(error):
            throw error
        }
        try Task.checkCancellation()
        if resolution.selectedBalance == nil, resolution.detailedUsageState == .unavailable {
            if let error = resolution.selectedTransportError { throw error }
            throw DeepSeekUsageError.networkError("Browser session resolution unavailable")
        }
        if context.runtime == .cli, resolution.selectedBalance == nil {
            switch resolution.detailedUsageState {
            case .profileSelectionRequired:
                throw self.profileSelectionRequired
            case .webSessionRequired:
                throw DeepSeekUsageError.invalidPlatformToken
            case .notRequested, .available, .unavailable:
                break
            }
        }
        let balance = resolution.selectedBalance ?? DeepSeekUsageSnapshot(
            hasBalance: false,
            isAvailable: false,
            currency: resolution.selectedSummary?.currency ?? "USD",
            totalBalance: 0,
            grantedBalance: 0,
            toppedUpBalance: 0,
            updatedAt: resolution.selectedSummary?.updatedAt ?? Date())
        return self.combinedSnapshot(balance: balance, resolution: resolution)
    }
}

private struct DeepSeekAPIFetchStrategy: ProviderFetchStrategy {
    let id = "deepseek.api"
    let kind: ProviderFetchKind = .apiToken

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode == .api || ProviderTokenResolver.token(for: .deepseek, environment: context.env) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let apiKey = ProviderTokenResolver.token(for: .deepseek, environment: context.env) else {
            throw DeepSeekUsageError.missingCredentials
        }
        let usage = try await DeepSeekProviderDescriptor.loadUsage(apiKey: apiKey, context: context)
        return self.makeResult(usage: usage, sourceLabel: "api")
    }
}

private struct DeepSeekPlatformFetchStrategy: ProviderFetchStrategy {
    let id = "deepseek.web"
    let kind: ProviderFetchKind = .web

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let usage = try await DeepSeekProviderDescriptor.loadPlatformUsage(context: context)
        return self.makeResult(usage: usage, sourceLabel: "web")
    }
}
