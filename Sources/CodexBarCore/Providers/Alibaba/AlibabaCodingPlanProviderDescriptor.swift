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

        #if os(macOS)
        let region = context.settings?.alibaba?.apiRegion ?? .international
        if let cached = CookieHeaderCache.load(provider: .alibaba, scope: region.cookieCacheScope),
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return true
        }
        if AlibabaCodingPlanCookieImporter.hasSession(browserDetection: context.browserDetection) {
            return true
        }
        return false
        #else
        return false
        #endif
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let cookieSource = context.settings?.alibaba?.cookieSource ?? .auto
        let region = context.settings?.alibaba?.apiRegion ?? .international
        let usesBrowserCookies = cookieSource != .manual
            && AlibabaCodingPlanSettingsReader.cookieHeader(environment: context.env) == nil
        let cookieHeader = try Self.resolveCookieHeader(context: context, allowCached: true, region: region)
        let fallbackCookieHeader: String? = if usesBrowserCookies, region == .international {
            try? Self.resolveCookieHeader(context: context, allowCached: true, region: .chinaMainland)
        } else {
            nil
        }
        let allowAlternateFallback = !usesBrowserCookies || fallbackCookieHeader != nil
        do {
            let usage = try await AlibabaCodingPlanUsageFetcher.fetchUsage(
                cookieHeader: cookieHeader,
                region: region,
                fallbackCookieHeader: fallbackCookieHeader,
                allowAlternateRegionFallback: allowAlternateFallback,
                environment: context.env)
            return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "web")
        } catch let error as AlibabaCodingPlanUsageError
            where (error == .invalidCredentials || error == .loginRequired) && cookieSource != .manual
        {
            #if os(macOS)
            CookieHeaderCache.clear(provider: .alibaba, scope: region.cookieCacheScope)
            if region == .international {
                CookieHeaderCache.clear(
                    provider: .alibaba,
                    scope: AlibabaCodingPlanAPIRegion.chinaMainland.cookieCacheScope)
            }
            let refreshedHeader = try Self.resolveCookieHeader(context: context, allowCached: false, region: region)
            let refreshedFallback: String? = if usesBrowserCookies, region == .international {
                try? Self.resolveCookieHeader(context: context, allowCached: false, region: .chinaMainland)
            } else {
                nil
            }
            let usage = try await AlibabaCodingPlanUsageFetcher.fetchUsage(
                cookieHeader: refreshedHeader,
                region: region,
                fallbackCookieHeader: refreshedFallback,
                allowAlternateRegionFallback: !usesBrowserCookies || refreshedFallback != nil,
                environment: context.env)
            return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "web")
            #else
            throw AlibabaCodingPlanUsageError.invalidCredentials
            #endif
        }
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
        case .loginRequired:
            return true
        case .invalidCredentials:
            return true
        case .apiKeyUnavailableInRegion:
            return false
        case let .apiError(message):
            return message.contains("HTTP 404") || message.contains("HTTP 403")
        case .networkError:
            return true
        case .parseFailed:
            return false
        }
    }

    static func resolveCookieHeader(
        context: ProviderFetchContext,
        allowCached: Bool,
        region overrideRegion: AlibabaCodingPlanAPIRegion? = nil) throws -> String
    {
        if let settings = context.settings?.alibaba,
           settings.cookieSource == .manual
        {
            guard let header = CookieHeaderNormalizer.normalize(settings.manualCookieHeader) else {
                throw AlibabaCodingPlanSettingsError.invalidCookie
            }
            return header
        }

        if let envCookie = AlibabaCodingPlanSettingsReader.cookieHeader(environment: context.env),
           let normalized = CookieHeaderNormalizer.normalize(envCookie)
        {
            return normalized
        }

        #if os(macOS)
        let region = overrideRegion ?? context.settings?.alibaba?.apiRegion ?? .international
        if allowCached,
           let cached = CookieHeaderCache.load(provider: .alibaba, scope: region.cookieCacheScope),
           !cached.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return cached.cookieHeader
        }

        let session = try AlibabaCodingPlanCookieImporter.importSession(browserDetection: context.browserDetection)
        let targetURL = AlibabaCodingPlanUsageFetcher.resolveConsoleQuotaURL(region: region, environment: context.env)
        guard let scopedHeader = OneConsoleCookieHeaderBuilder.header(
            from: session.cookies,
            targetURL: targetURL)
        else {
            throw AlibabaCodingPlanSettingsError.missingCookie()
        }
        CookieHeaderCache.store(
            provider: .alibaba,
            scope: region.cookieCacheScope,
            cookieHeader: scopedHeader,
            sourceLabel: session.sourceLabel)
        return scopedHeader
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
