import Foundation

public enum MiMoProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()

    static let apiKey: @Sendable ([String: String]) -> String? = { SettingsValue.cleaned($0["MIMO_API_KEY"]) }
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "MiMo is rate limiting requests. Try again later.",
        "MiMo request failed. Try refreshing later.",
        "MiMo returned an unrecognized response. Update CodexBar and try again.",
    ]

    static func apiStrategy(transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) -> ScriptFetchStrategy {
        ScriptFetchStrategy(
            id: "mimo.api",
            provider: .mimo,
            bundledPlugin: "mimo",
            secretKey: "MIMO_API_KEY",
            sourceLabel: "api",
            transport: transport,
            resolveValues: { context in
                guard let key = Self.apiKey(context.env) else { return nil }
                let messages = Dictionary(uniqueKeysWithValues: Self.diagnosticMessages.map {
                    ($0, UsageFormatter.localized($0))
                })
                let encoded = try? JSONEncoder().encode(messages)
                return .init(
                    settings: [
                        "REGION": context.env["MIMO_TOKEN_PLAN_REGION"] ?? "cn",
                        "MESSAGES": encoded.flatMap { String(data: $0, encoding: .utf8) } ?? "{}",
                    ],
                    secrets: ["MIMO_API_KEY": key])
            }, isEnabled: { _ in true })
    }

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .mimo,
            settingsSection: .init(MiMoProviderSettingsKey.self, cookieSettings: MiMoProviderSettings.self),
            credentials: .apiKey(
                environmentKey: "MIMO_API_KEY",
                additionalProjections: [.region("MIMO_TOKEN_PLAN_REGION")],
                resolve: self.apiKey,
                usesRegion: true,
                configValidator: ProviderCredentialAdapter.regionValidator(
                    displayName: "Xiaomi MiMo", isValid: { ["cn", "sgp"].contains($0) })),
            metadata: ProviderMetadata(
                id: .mimo,
                displayName: "Xiaomi MiMo",
                shortDisplayName: "MiMo",
                sessionLabel: "Credits",
                weeklyLabel: "Window",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: true,
                creditsHint: "Token plan credits usage.",
                toggleTitle: "Show Xiaomi MiMo token plan & balance",
                cliName: "mimo",
                defaultEnabled: false,
                widgetSelectable: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                debugLogUnavailableMessage: "Xiaomi MiMo debug log not yet implemented",
                usesDetailBackedWindow: true,
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://mimo.mi.com/platform/console/balance",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .mimo),
                iconResourceName: "ProviderIcon-mimo",
                color: ProviderColor(red: 1.0, green: 105 / 255, blue: 0),
                confettiPalette: [
                    ProviderColor(hex: 0x3D3834),
                    ProviderColor(hex: 0x736B68),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Xiaomi MiMo cost summary is not supported." }),
            pace: .calendarMonthResetWindow,
            presentation: ProviderUsagePresentation(
                identityPresenter: { provider, snapshot in
                    let balance = snapshot.detailRow(label: "Balance")?.value
                    guard let plan = snapshot.loginMethod(for: provider),
                          !plan.isEmpty,
                          !plan.localizedCaseInsensitiveContains("balance:")
                    else {
                        return ProviderIdentityPresentation(badge: balance, plan: nil)
                    }
                    let display = UsageFormatter.cleanPlanName(plan)
                    return ProviderIdentityPresentation(badge: balance ?? display, plan: display)
                },
                menuCard: ProviderMenuCardPresentation(
                    creditsVisibility: .hiddenWhenUsageSnapshotPresent,
                    showsPrimaryBalanceDescription: true,
                    hidesPrimaryResetWithoutDate: true),
                menu: ProviderMenuDescriptorPresentation(primaryDescriptionIsDetail: { _ in true }),
                planRow: ProviderPlanRowPresentation(stripsBalancePrefix: true)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .api, .web],
                pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                    if context.sourceMode == .api || (context.sourceMode == .auto && Self.apiKey(context.env) != nil) {
                        return [Self.apiStrategy()]
                    }
                    if context.sourceMode == .web {
                        return [MiMoWebFetchStrategy()]
                    }
                    return [MiMoWebFetchStrategy(), MiMoLocalFetchStrategy()]
                })),
            cli: ProviderCLIConfig(
                name: "mimo",
                aliases: ["xiaomi-mimo"],
                versionDetector: nil,
                browserSupportExemption: { sourceMode, environment, settings in
                    if sourceMode.usesWeb,
                       settings?.mimo?.cookieSource == .manual,
                       MiMoCookieHeader.normalizedHeader(from: settings?.mimo?.manualCookieHeader) != nil
                    {
                        return true
                    }
                    guard sourceMode == .auto, let environment else { return false }
                    return MiMoLocalUsageFallback.cacheExists(environment: environment)
                }))
    }
}

struct MiMoWebFetchStrategy: ProviderFetchStrategy {
    let id: String = "mimo.web"
    let kind: ProviderFetchKind = .web

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        guard context.settings?.mimo?.cookieSource != .off else { return false }
        if context.settings?.mimo?.cookieSource == .manual {
            return Self.resolveManualCookieHeader(context: context) != nil
        }
        // Fetch resolves the session so missing-cookie and browser-permission errors stay actionable.
        return true
    }

    static func shouldFallbackToLocal(error: Error) -> Bool {
        if let settingsError = error as? MiMoSettingsError {
            switch settingsError {
            case .missingCookie, .invalidCookie:
                return true
            case .invalidEndpointOverride:
                return false
            }
        }
        guard let mimoError = error as? MiMoUsageError else { return false }
        switch mimoError {
        case .invalidCredentials, .loginRequired: return true
        case .parseFailed, .networkError: return false
        }
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard context.settings?.mimo?.cookieSource != .off else {
            throw MiMoSettingsError.missingCookie()
        }
        if context.settings?.mimo?.cookieSource == .manual {
            guard let manualCookie = Self.resolveManualCookieHeader(context: context) else {
                throw MiMoSettingsError.invalidCookie
            }
            let snapshot = try await MiMoUsageFetcher.fetchUsage(
                cookieHeader: manualCookie,
                environment: context.env)
            return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "web")
        }
        #if os(macOS)
        var lastError: Error?

        if let cached = CookieHeaderCache.load(provider: .mimo),
           let cachedHeader = MiMoCookieHeader.normalizedHeader(from: cached.cookieHeader)
        {
            do {
                let snapshot = try await MiMoUsageFetcher.fetchUsage(
                    cookieHeader: cachedHeader,
                    environment: context.env)
                return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "web")
            } catch {
                guard Self.shouldRetryNextSession(for: error) else {
                    throw error
                }
                CookieHeaderCache.clear(provider: .mimo)
                lastError = error
            }
        }

        let sessions = try MiMoCookieImporter.sessionCandidates(browserDetection: context.browserDetection)
        for session in sessions {
            do {
                let snapshot = try await MiMoUsageFetcher.fetchUsage(
                    cookieHeader: session.cookieHeader,
                    environment: context.env)
                CookieHeaderCache.store(
                    provider: .mimo,
                    cookieHeader: session.cookieHeader,
                    sourceLabel: session.sourceLabel)
                return self.makeResult(usage: snapshot.toUsageSnapshot(), sourceLabel: "web")
            } catch {
                guard Self.shouldRetryNextSession(for: error) else {
                    throw error
                }
                lastError = error
                continue
            }
        }

        if let lastError {
            throw lastError
        }
        throw MiMoSettingsError.missingCookie()
        #else
        throw MiMoSettingsError.missingCookie()
        #endif
    }

    func shouldFallback(on error: Error, context _: ProviderFetchContext) -> Bool {
        Self.shouldFallbackToLocal(error: error)
    }

    private static func resolveManualCookieHeader(context: ProviderFetchContext) -> String? {
        guard context.settings?.mimo?.cookieSource == .manual else { return nil }
        return MiMoCookieHeader.normalizedHeader(from: context.settings?.mimo?.manualCookieHeader)
    }

    private static func shouldRetryNextSession(for error: Error) -> Bool {
        if error is DecodingError {
            return true
        }
        guard let mimoError = error as? MiMoUsageError else {
            return false
        }
        switch mimoError {
        case .invalidCredentials, .loginRequired, .parseFailed:
            return true
        case .networkError:
            return false
        }
    }
}

enum MiMoLocalUsageError: LocalizedError {
    case invalidCache(String)

    var errorDescription: String? {
        switch self {
        case let .invalidCache(path):
            "Xiaomi MiMo local usage cache is unreadable or malformed: \(path)"
        }
    }
}

struct MiMoLocalFetchStrategy: ProviderFetchStrategy {
    let id: String = "mimo.local"
    let kind: ProviderFetchKind = .localProbe

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        MiMoLocalUsageFallback.cacheExists(environment: context.env)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let path = MiMoLocalUsageFallback.cachePath(environment: context.env)
        guard let snapshot = MiMoLocalUsageFallback.snapshot(cachePath: path) else {
            throw MiMoLocalUsageError.invalidCache(path)
        }
        return self.makeResult(usage: snapshot.toUsageSnapshot(includeBalance: false), sourceLabel: "local")
    }
}
