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
                menuCard: ProviderMenuCardPresentation(showsPrimaryBalanceDescription: true)),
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
    private struct ResolvedCookieSession {
        let cookies: AlibabaCodingPlanCookies
        let usedCached: Bool
        let importedSourceLabel: String?
    }

    let id: String = "alibaba-coding-plan.web"
    let kind: ProviderFetchKind = .web
    private let transport: any ProviderHTTPTransport

    init(transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) {
        self.transport = transport
    }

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
        if (context.settings?.alibaba?.cookieSource ?? .auto) != .auto {
            return Self.explicitCookie(context) != nil
        }
        let region = context.settings?.alibaba?.apiRegion ?? .international
        if (try? Self.resolveCookies(
            context: context, region: region, allowCached: true, persistToCache: false)) != nil
        {
            return true
        }
        return region == .international &&
            (try? Self.resolveCookies(
                context: context, region: .chinaMainland, allowCached: true, persistToCache: false)) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let region = context.settings?.alibaba?.apiRegion ?? .international
        func load(_ target: AlibabaCodingPlanAPIRegion) async throws -> AlibabaCodingPlanUsageSnapshot {
            let resolved = try Self.resolveCookieSession(
                context: context, region: target, allowCached: true, persistToCache: false)
            do {
                let snapshot = try await AlibabaCodingPlanUsageFetcher.fetchUsageOnce(
                    cookies: resolved.cookies, region: target, environment: context.env, transport: self.transport)
                if let sourceLabel = resolved.importedSourceLabel {
                    Self.persistCookies(resolved.cookies, region: target, sourceLabel: sourceLabel)
                }
                return snapshot
            } catch let error as AlibabaCodingPlanUsageError
                where resolved.usedCached &&
                (error == .invalidCredentials || error == .loginRequired) &&
                context.settings?.alibaba?.cookieSource != .manual &&
                AlibabaCodingPlanSettingsReader.cookieHeader(environment: context.env) == nil
            {
                CookieHeaderCache.clear(provider: .alibaba, scope: target.cookieCacheScope)
                let refreshed = try Self.resolveCookieSession(
                    context: context, region: target, allowCached: false, persistToCache: false)
                let snapshot = try await AlibabaCodingPlanUsageFetcher.fetchUsageOnce(
                    cookies: refreshed.cookies, region: target, environment: context.env, transport: self.transport)
                if let sourceLabel = refreshed.importedSourceLabel {
                    Self.persistCookies(refreshed.cookies, region: target, sourceLabel: sourceLabel)
                }
                return snapshot
            }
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
        allowCached: Bool,
        persistToCache: Bool = true) throws -> AlibabaCodingPlanCookies
    {
        try self.resolveCookieSession(
            context: context,
            region: region,
            allowCached: allowCached,
            persistToCache: persistToCache).cookies
    }

    private static func resolveCookieSession(
        context: ProviderFetchContext,
        region: AlibabaCodingPlanAPIRegion,
        allowCached: Bool,
        persistToCache: Bool) throws -> ResolvedCookieSession
    {
        if let header = explicitCookie(context) {
            return ResolvedCookieSession(
                cookies: AlibabaCodingPlanCookies(header: header),
                usedCached: false,
                importedSourceLabel: nil)
        }
        if context.settings?.alibaba?.cookieSource == .manual { throw AlibabaCodingPlanSettingsError.invalidCookie }
        if context.settings?.alibaba?.cookieSource == .off { throw AlibabaCodingPlanSettingsError.missingCookie() }

        #if os(macOS)
        if allowCached, let cached = CookieHeaderCache.load(provider: .alibaba, scope: region.cookieCacheScope),
           let headers = AlibabaCodingPlanCookies(cached: cached.cookieHeader)
        {
            return ResolvedCookieSession(cookies: headers, usedCached: true, importedSourceLabel: nil)
        }
        let session = try AlibabaCodingPlanCookieImporter.importSession(
            browserDetection: context.browserDetection, region: region)
        guard let headers = AlibabaCodingPlanCookies(cookies: session.cookies, region: region) else {
            throw AlibabaCodingPlanSettingsError.missingCookie()
        }
        if persistToCache {
            self.persistCookies(headers, region: region, sourceLabel: session.sourceLabel)
        }
        return ResolvedCookieSession(cookies: headers, usedCached: false, importedSourceLabel: session.sourceLabel)
        #else
        throw AlibabaCodingPlanSettingsError.missingCookie()
        #endif
    }

    private static func persistCookies(
        _ cookies: AlibabaCodingPlanCookies,
        region: AlibabaCodingPlanAPIRegion,
        sourceLabel: String)
    {
        if let encoded = try? JSONEncoder().encode(cookies) {
            CookieHeaderCache.store(
                provider: .alibaba,
                scope: region.cookieCacheScope,
                cookieHeader: encoded.base64EncodedString(),
                sourceLabel: sourceLabel)
        }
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
