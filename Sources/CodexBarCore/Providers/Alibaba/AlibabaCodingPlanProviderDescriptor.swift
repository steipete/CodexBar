import Foundation

public enum AlibabaCodingPlanProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: AlibabaCodingPlanSettingsReader.apiTokenKey,
        resolve: AlibabaCodingPlanSettingsReader.apiToken,
        authDetector: { environment, settings in
            var modes = AlibabaCodingPlanSettingsReader.apiToken(environment: environment) == nil ? [] : ["api"]
            if AlibabaCodingPlanWebFetchStrategy.explicitCookie(environment, settings?.alibaba) != nil {
                modes.append("web")
            }
            return modes
        },
        usesRegion: true,
        configValidator: ProviderCredentialAdapter.regionValidator(
            displayName: "Alibaba Coding Plan",
            isValid: { AlibabaCodingPlanAPIRegion(rawValue: $0) != nil }))

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .alibaba,
            settingsSection: .init(
                AlibabaCodingPlanProviderSettingsKey.self,
                cookieSettings: { settings in
                    CookieProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualCookieHeader)
                },
                credentialSettings: { context in
                    let settings = context.cookieSettings(for: .alibaba)
                    let region = context.config?.sanitizedRegion
                        .flatMap(AlibabaCodingPlanAPIRegion.init(rawValue:)) ?? .international
                    return AlibabaCodingPlanProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualCookieHeader,
                        apiRegion: region)
                }),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .alibaba,
                displayName: "Alibaba",
                sessionLabel: "5-hour",
                weeklyLabel: "Weekly",
                opusLabel: "Monthly",
                supportsOpus: true,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Alibaba usage",
                cliName: "alibaba-coding-plan",
                defaultEnabled: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                sharePlanLabels: [
                    "lite": "Lite", "coding plan lite": "Lite", "pro": "Pro", "active pro": "Pro",
                    "alibaba coding plan pro": "Pro", "starter": "Starter", "enterprise": "Enterprise",
                ],
                debugLogUnavailableMessage: "Alibaba Coding Plan debug log not yet implemented",
                usesDetailBackedWindow: true,
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: AlibabaCodingPlanAPIRegion.international.dashboardURL.absoluteString,
                statusPageURL: nil,
                statusLinkURL: "https://status.aliyun.com"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .alibaba),
                iconResourceName: "ProviderIcon-alibaba",
                color: ProviderColor(red: 1.0, green: 106 / 255, blue: 0),
                confettiPalette: [
                    ProviderColor(hex: 0xFF6A00),
                    ProviderColor(hex: 0x111111),
                    ProviderColor(hex: 0xFFFFFF),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Alibaba Coding Plan cost summary is not supported." }),
            pace: .calendarMonthResetWindow,
            presentation: ProviderUsagePresentation(
                primaryBindingQuotaLanes: [.secondary, .tertiary],
                menuCard: .oneConsoleQuota),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web, .api],
                hasDirectWebSource: { AlibabaCodingPlanWebFetchStrategy.explicitCookie($0) != nil },
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "alibaba-coding-plan",
                aliases: ["alibaba", "bailian"],
                versionDetector: nil))
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .web:
            return [AlibabaCodingPlanWebFetchStrategy()]
        case .api:
            return [AlibabaCodingPlanAPIFetchStrategy()]
        case .cli, .oauth, .statusline:
            return []
        case .auto:
            break
        }

        if context.settings?.alibaba?.cookieSource == .off {
            return [AlibabaCodingPlanAPIFetchStrategy()]
        }

        return [AlibabaCodingPlanWebFetchStrategy(), AlibabaCodingPlanAPIFetchStrategy()]
    }
}

struct AlibabaCodingPlanWebFetchStrategy: ProviderFetchStrategy {
    let id: String = "alibaba-coding-plan.web"
    let kind: ProviderFetchKind = .web
    var transport: any ProviderHTTPTransport = ProviderHTTPClient.shared

    static func explicitCookie(_ context: ProviderFetchContext) -> String? {
        self.explicitCookie(context.env, context.settings?.alibaba)
    }

    static func explicitCookie(
        _ environment: [String: String],
        _ settings: AlibabaCodingPlanProviderSettings?) -> String?
    {
        (settings?.cookieSource ?? .auto).explicitAlibabaCookie(
            manual: settings?.manualCookieHeader,
            environment: AlibabaCodingPlanSettingsReader.cookieHeader(environment: environment))
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        #if os(macOS)
        if (context.settings?.alibaba?.cookieSource ?? .auto) == .auto { return true }
        #endif
        return Self.explicitCookie(context) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let region = context.settings?.alibaba?.apiRegion ?? .international
        func load(_ target: AlibabaCodingPlanAPIRegion) async throws -> AlibabaCodingPlanUsageSnapshot {
            try await OneConsoleSession.validated(
                provider: .alibaba,
                scope: target.cookieCacheScope,
                resolve: { try Self.resolveCookies(context: context, region: target, allowCached: $0) },
                fetch: { headers in
                    try await AlibabaCodingPlanUsageFetcher.fetchUsageOnce(
                        cookies: headers, region: target, environment: context.env, transport: self.transport)
                })
        }
        let usage = try await AlibabaCodingPlanUsageFetcher.fetchUsage(region: region, load: load)
        return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "web")
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto else { return false }

        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,
                 .cannotFindHost,
                 .cannotConnectToHost,
                 .networkConnectionLost,
                 .dnsLookupFailed,
                 .secureConnectionFailed,
                 .serverCertificateHasBadDate,
                 .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid,
                 .clientCertificateRejected,
                 .clientCertificateRequired,
                 .cannotLoadFromNetwork,
                 .internationalRoamingOff,
                 .callIsActive,
                 .dataNotAllowed,
                 .requestBodyStreamExhausted,
                 .resourceUnavailable,
                 .notConnectedToInternet:
                return true
            default:
                break
            }
        }

        if let settingsError = error as? AlibabaCodingPlanSettingsError {
            switch settingsError {
            case .missingCookie, .invalidCookie:
                return true
            case .missingToken:
                return false
            }
        }

        guard let alibabaError = error as? AlibabaCodingPlanUsageError else { return false }
        switch alibabaError {
        case .loginRequired, .invalidCredentials, .networkError:
            return true
        case .parseFailed, .apiKeyUnavailableInRegion:
            return false
        case let .apiError(message):
            return message.contains("HTTP 404") || message.contains("HTTP 403")
        }
    }

    static func resolveCookies(
        context: ProviderFetchContext,
        region: AlibabaCodingPlanAPIRegion,
        allowCached: Bool) throws -> OneConsoleSession<AlibabaCodingPlanCookies>
    {
        if let header = explicitCookie(context) { return .init(headers: .init(header: header), source: .uncached) }
        if context.settings?.alibaba?.cookieSource == .manual { throw AlibabaCodingPlanSettingsError.invalidCookie }
        if context.settings?.alibaba?.cookieSource == .off { throw AlibabaCodingPlanSettingsError.missingCookie() }

        #if os(macOS)
        if allowCached, let cached = CookieHeaderCache.load(provider: .alibaba, scope: region.cookieCacheScope),
           let headers = AlibabaCodingPlanCookies(cached: cached.cookieHeader)
        {
            return .init(headers: headers, source: .cached)
        }
        let session = try AlibabaCodingPlanCookieImporter.importSession(
            browserDetection: context.browserDetection, region: region)
        guard let headers = AlibabaCodingPlanCookies(cookies: session.cookies, region: region) else {
            throw AlibabaCodingPlanSettingsError.missingCookie()
        }
        let encoded = try JSONEncoder().encode(headers).base64EncodedString()
        return .init(headers: headers, source: .imported(header: encoded, label: session.sourceLabel))
        #else
        throw AlibabaCodingPlanSettingsError.missingCookie()
        #endif
    }
}

struct AlibabaCodingPlanAPIFetchStrategy: ProviderFetchStrategy {
    let id: String = "alibaba-coding-plan.api"
    let kind: ProviderFetchKind = .apiToken

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        ProviderTokenResolver.token(for: .alibaba, environment: context.env) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let apiKey = ProviderTokenResolver.token(for: .alibaba, environment: context.env) else {
            throw AlibabaCodingPlanSettingsError.missingToken
        }
        let region = context.settings?.alibaba?.apiRegion ?? .international
        let usage = try await AlibabaCodingPlanUsageFetcher.fetchUsage(
            apiKey: apiKey,
            region: region,
            environment: context.env)
        return self.makeResult(
            usage: usage.toUsageSnapshot(),
            sourceLabel: "api")
    }
}
