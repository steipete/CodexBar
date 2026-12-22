import Foundation

public enum AlibabaCodingPlanProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: AlibabaCodingPlanSettingsReader.apiTokenKey,
        resolve: AlibabaCodingPlanSettingsReader.apiToken,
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
                pipeline: ProviderFetchPipeline(resolveStrategies: self.resolveStrategies)),
            cli: ProviderCLIConfig(
                name: "alibaba-coding-plan",
                aliases: ["alibaba", "bailian"],
                versionDetector: nil,
                browserSupportExemption: { sourceMode, environment, settings in
                    guard sourceMode.usesWeb else { return false }
                    let alibaba = settings?.alibaba
                    switch alibaba?.cookieSource ?? .auto {
                    case .off:
                        return false
                    case .manual:
                        return CookieHeaderNormalizer.normalize(alibaba?.manualCookieHeader) != nil
                    case .auto:
                        return CookieHeaderNormalizer.normalize(
                            AlibabaCodingPlanSettingsReader.cookieHeader(environment: environment ?? [:])) != nil
                    }
                }))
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

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        guard context.settings?.alibaba?.cookieSource != .off else { return false }

        if AlibabaCodingPlanSettingsReader.cookieHeader(environment: context.env) != nil {
            return true
        }

        if let settings = context.settings?.alibaba,
           settings.cookieSource == .manual
        {
            return CookieHeaderNormalizer.normalize(settings.manualCookieHeader) != nil
        }

        let region = context.settings?.alibaba?.apiRegion ?? .international
        if (try? Self.resolveCookies(context: context, region: region, allowCached: true)) != nil { return true }
        return region == .international &&
            (try? Self.resolveCookies(context: context, region: .chinaMainland, allowCached: true)) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let region = context.settings?.alibaba?.apiRegion ?? .international
        func load(_ target: AlibabaCodingPlanAPIRegion) async throws -> AlibabaCodingPlanUsageSnapshot {
            let headers = try Self.resolveCookies(context: context, region: target, allowCached: true)
            do {
                return try await AlibabaCodingPlanUsageFetcher.fetchUsageOnce(
                    cookies: headers, region: target, environment: context.env)
            } catch let error as AlibabaCodingPlanUsageError
                where (error == .invalidCredentials || error == .loginRequired) &&
                context.settings?.alibaba?.cookieSource != .manual &&
                AlibabaCodingPlanSettingsReader.cookieHeader(environment: context.env) == nil
            {
                CookieHeaderCache.clear(provider: .alibaba, scope: target.cookieCacheScope)
                let refreshed = try Self.resolveCookies(context: context, region: target, allowCached: false)
                return try await AlibabaCodingPlanUsageFetcher.fetchUsageOnce(
                    cookies: refreshed, region: target, environment: context.env)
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
        allowCached: Bool) throws -> AlibabaCodingPlanCookies
    {
        if let settings = context.settings?.alibaba, settings.cookieSource == .manual {
            guard let header = CookieHeaderNormalizer.normalize(settings.manualCookieHeader) else {
                throw AlibabaCodingPlanSettingsError.invalidCookie
            }
            return AlibabaCodingPlanCookies(header: header)
        }
        if let header = CookieHeaderNormalizer.normalize(
            AlibabaCodingPlanSettingsReader.cookieHeader(environment: context.env))
        {
            return AlibabaCodingPlanCookies(header: header)
        }

        #if os(macOS)
        if allowCached, let cached = CookieHeaderCache.load(provider: .alibaba, scope: region.cookieCacheScope),
           let headers = AlibabaCodingPlanCookies(cached: cached.cookieHeader)
        {
            return headers
        }
        let session = try AlibabaCodingPlanCookieImporter.importSession(
            browserDetection: context.browserDetection, region: region)
        guard let headers = AlibabaCodingPlanCookies(cookies: session.cookies, region: region) else {
            throw AlibabaCodingPlanSettingsError.missingCookie()
        }
        if let encoded = try? JSONEncoder().encode(headers) {
            CookieHeaderCache.store(
                provider: .alibaba,
                scope: region.cookieCacheScope,
                cookieHeader: encoded.base64EncodedString(),
                sourceLabel: session.sourceLabel)
        }
        return headers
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
