import Foundation

public enum QwenCloudProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter(authDetector: { environment, _ in
        QwenCloudSettingsReader.cookieHeader(environment: environment) == nil ? [] : ["web"]
    })

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .qwencloud,
            settingsSection: .init(QwenCloudProviderSettingsKey.self, cookieSettings: QwenCloudProviderSettings.self),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .qwencloud,
                displayName: "Qwen Cloud",
                sessionLabel: "5-hour",
                weeklyLabel: "Weekly",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Qwen Cloud usage",
                cliName: "qwen-cloud",
                defaultEnabled: false,
                debugLogUnavailableMessage: "Qwen Cloud debug log not yet implemented",
                usesDetailBackedWindow: true,
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: QwenCloudUsageFetcher.dashboardURL.absoluteString,
                statusPageURL: nil,
                statusLinkURL: "https://status.alibabacloud.com"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .qwencloud),
                iconResourceName: "ProviderIcon-qwencloud",
                color: ProviderColor(hex: 0x615CED),
                confettiPalette: [
                    ProviderColor(hex: 0x615CED),
                    ProviderColor(hex: 0x8B86F5),
                    ProviderColor(hex: 0xFFFFFF),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Qwen Cloud cost summary is not supported." }),
            presentation: ProviderUsagePresentation(
                rateWindowLabeler: { metadata, snapshot, _ in
                    let primary = snapshot.primary?.title ??
                        (snapshot.primary?.windowMinutes == 30 * 24 * 60 ? "Monthly" : metadata.sessionLabel)
                    return ProviderRateWindowLabels(
                        primary: primary,
                        secondary: metadata.weeklyLabel,
                        tertiary: metadata.opusLabel ?? "Sonnet",
                        showsTertiary: metadata.supportsOpus)
                },
                extraRateWindowSelector: { $0.extraRateWindows ?? [] },
                primaryBindingQuotaLanes: [.secondary],
                menuCard: .oneConsoleQuota),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web],
                pipeline: ProviderFetchPipeline(
                    resolveStrategies: self.resolveStrategies,
                    resolveFallbackError: QwenCloudTeamFetchStrategy.fallbackError)),
            cli: ProviderCLIConfig(
                name: "qwen-cloud",
                aliases: ["qwencloud", "qwen", "qwen-token-plan"],
                versionDetector: nil,
                browserSupportExemption: { sourceMode, environment, settings in
                    sourceMode.usesWeb && settings?.qwenCloud?.cookieSource != .off &&
                        QwenCloudWebFetchStrategy.hasExplicitCookie(environment, settings?.qwenCloud)
                }))
    }

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        guard context.sourceMode.usesWeb, context.settings?.qwenCloud?.cookieSource != .off else { return [] }
        let session = QwenCloudSession()
        let resolve: QwenCloudTeamFetchStrategy.CookieResolver = { try await session.resolve($0, allowCached: $1) }
        return [
            QwenCloudTeamFetchStrategy(cookieResolver: resolve),
            QwenCloudWebFetchStrategy(cookieResolver: resolve),
        ]
    }
}

/// Team and Individual run sequentially in one pipeline. Keep the candidate in memory
/// across fallback, even when Team could not validate it for the persistent cache.
private actor QwenCloudSession {
    private var candidate: OneConsoleSession<QwenCloudCookieHeaders>?

    func resolve(
        _ context: ProviderFetchContext,
        allowCached: Bool) throws -> OneConsoleSession<QwenCloudCookieHeaders>
    {
        if allowCached, let candidate { return candidate }
        let session = try QwenCloudWebFetchStrategy.resolveCookieHeaders(context: context, allowCached: allowCached)
        self.candidate = session
        return session
    }
}

struct QwenCloudWebFetchStrategy: ProviderFetchStrategy {
    var cookieResolver: QwenCloudTeamFetchStrategy.CookieResolver = Self.resolveCookieHeaders
    private static let log = CodexBarLog.logger("qwen-cloud")

    let id: String = "qwen-cloud.web"
    let kind: ProviderFetchKind = .web

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        let settings = context.settings?.qwenCloud
        guard settings?.cookieSource != .off else { return false }
        #if os(macOS)
        if settings?.cookieSource != .manual { return true }
        #endif
        return Self.hasExplicitCookie(context.env, settings)
    }

    fileprivate static func hasExplicitCookie(
        _ environment: [String: String]?,
        _ settings: QwenCloudProviderSettings?) -> Bool
    {
        if let environment, QwenCloudSettingsReader.cookieHeader(environment: environment) != nil { return true }
        return settings?.cookieSource == .manual && CookieHeaderNormalizer
            .normalize(settings?.manualCookieHeader) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try await OneConsoleSession.validated(
            provider: .qwencloud,
            resolve: { try await self.cookieResolver(context, $0) },
            fetch: { headers in
                let usage = try await QwenCloudUsageFetcher.fetchUsage(
                    apiCookieHeader: headers.apiCookieHeader,
                    dashboardCookieHeader: headers.dashboardCookieHeader,
                    environment: context.env)
                return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "web")
            })
    }

    func diagnostic(forPriorFailure error: Error) -> String? {
        error is QwenCloudTeamUnavailable ? nil : "Team usage unavailable: \(error.localizedDescription)"
    }

    private static func logHeaders(
        _ message: String,
        _ headers: QwenCloudCookieHeaders,
        metadata: [String: String] = [:])
    {
        let api = headers.apiCookieNames
        let dashboard = headers.dashboardCookieNames
        var fields = metadata
        fields["apiCookieNames"] = api.joined(separator: ",")
        fields["dashboardCookieNames"] = dashboard.joined(separator: ",")
        fields["hasSecToken"] = api.contains("sec_token") || dashboard.contains("sec_token") ? "1" : "0"
        self.log.info(message, metadata: fields)
    }

    static func resolveCookieHeaders(
        context: ProviderFetchContext,
        allowCached: Bool) throws -> OneConsoleSession<QwenCloudCookieHeaders>
    {
        if let settings = context.settings?.qwenCloud,
           settings.cookieSource == .manual
        {
            guard let headers = QwenCloudCookieHeaders(singleHeader: settings.manualCookieHeader) else {
                self.log.warning("Qwen Cloud manual cookie header is invalid")
                throw QwenCloudSettingsError.invalidCookie
            }
            Self.logHeaders("Qwen Cloud using manual cookie header", headers)
            return .init(headers: headers, source: .uncached)
        }

        if let envCookie = QwenCloudSettingsReader.cookieHeader(environment: context.env),
           let headers = QwenCloudCookieHeaders(singleHeader: envCookie)
        {
            Self.logHeaders("Qwen Cloud using environment cookie header", headers)
            return .init(headers: headers, source: .uncached)
        }

        #if os(macOS)
        // Cached headers no longer carry domain information.
        guard QwenCloudSettingsReader.hostOverride(environment: context.env) == nil,
              QwenCloudSettingsReader.quotaURL(environment: context.env) == nil
        else { throw QwenCloudSettingsError.missingCookie() }
        if allowCached,
           let cached = CookieHeaderCache.load(provider: .qwencloud),
           let headers = QwenCloudCookieHeaders(qwenCloudCachedHeader: cached.cookieHeader)
        {
            Self.logHeaders(
                "Qwen Cloud using cached browser cookie header",
                headers,
                metadata: ["source": cached.sourceLabel])
            return .init(headers: headers, source: .cached)
        }

        do {
            var importLogLines = 0
            let session = try QwenCloudCookieImport.importSession(
                browserDetection: context.browserDetection,
                logger: { _ in importLogLines += 1 })
            let rawCookieNames = session.cookies.map(\.name).filter { !$0.isEmpty }.uniquedSorted()
            guard let headers = QwenCloudCookieHeader.headers(
                from: session.cookies,
                environment: context.env)
            else {
                Self.log.warning(
                    "Qwen Cloud browser cookie header was empty",
                    metadata: [
                        "source": session.sourceLabel,
                        "rawCookieNames": rawCookieNames.joined(separator: ","),
                    ])
                throw QwenCloudSettingsError.missingCookie(
                    details: "No Qwen Cloud browser cookies were available after import.")
            }
            Self.logHeaders("Qwen Cloud imported browser cookies", headers, metadata: [
                "source": session.sourceLabel,
                "rawCookieNames": rawCookieNames.joined(separator: ","),
                "importLogLines": "\(importLogLines)",
            ])
            return .init(
                headers: headers,
                source: .imported(header: headers.cacheQwenCloudCookieHeader(), label: session.sourceLabel))
        } catch {
            Self.log.warning(
                "Qwen Cloud cookie resolution failed",
                metadata: ["error": error.localizedDescription])
            throw QwenCloudSettingsError.missingCookie(details: Self.missingCookieDetails(from: error))
        }
        #else
        throw QwenCloudSettingsError.missingCookie()
        #endif
    }

    private static func missingCookieDetails(from error: Error) -> String? {
        if let error = error as? AliyunOneConsoleCookieImportError {
            return error.details
        }
        let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? nil : message
    }
}
