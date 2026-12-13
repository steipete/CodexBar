import Foundation

struct OpenRouterProviderSettings: Sendable {
    let managementAPIKey: String?
}

enum OpenRouterProviderSettingsKey: ProviderSettingsSectionKey {
    static let providerID: ProviderInstanceID = .openrouter
    typealias Section = OpenRouterProviderSettings
}

public enum OpenRouterProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: OpenRouterSettingsReader.envKey,
        apiKeyDebugLabel: OpenRouterSettingsReader.envKey,
        additionalProjections: [.enterpriseHost(OpenRouterSettingsReader.apiURLEnvironmentKey)],
        resolve: OpenRouterSettingsReader.apiToken,
        tokenAccountSupport: TokenAccountSupport(
            title: "API keys",
            subtitle: "Store multiple OpenRouter API keys.",
            placeholder: "sk-or-v1-...",
            injection: .environment(key: OpenRouterSettingsReader.envKey),
            requiresManualCookieSource: false,
            cookieName: nil),
        configValidator: { config in
            guard let raw = config.sanitizedEnterpriseHost,
                  ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw) == nil
            else { return [] }
            return [CodexBarConfigIssue(
                severity: .error,
                provider: .openrouter,
                field: "enterpriseHost",
                code: "invalid_enterprise_host",
                message: OpenRouterSettingsError.invalidEndpointOverride(
                    OpenRouterSettingsReader.apiURLEnvironmentKey).errorDescription ?? "Invalid OpenRouter API URL.")]
        },
        missingCredentialMessage: { _ in OpenRouterSettingsError.missingToken.errorDescription })

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .openrouter,
            menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
            settingsSection: .init(OpenRouterProviderSettingsKey.self, credentialSettings: { context in
                OpenRouterProviderSettings(
                    managementAPIKey: context.config?.pluginSecrets?[
                        OpenRouterSettingsReader.managementAPIKeyEnvironmentKey,
                    ])
            }),
            credentials: self.credentials,
            config: ProviderConfigCapabilities(supportsEnterpriseHost: true),
            metadata: ProviderMetadata(
                id: .openrouter,
                displayName: "OpenRouter",
                sessionLabel: "Credits",
                weeklyLabel: "Usage",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: true,
                creditsHint: "Credit balance from OpenRouter API",
                toggleTitle: "Show OpenRouter usage",
                cliName: "openrouter",
                defaultEnabled: false,
                widgetSelectable: true,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                dashboardURL: "https://openrouter.ai/activity",
                statusPageURL: nil,
                statusLinkURL: "https://status.openrouter.ai"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .openrouter),
                iconResourceName: "ProviderIcon-openrouter",
                color: ProviderColor(red: 100 / 255, green: 103 / 255, blue: 242 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x96A5B9),
                    ProviderColor(hex: 0x161616),
                    ProviderColor(hex: 0xFFFFFF),
                ],
                widgetColor: ProviderColor(red: 111 / 255, green: 66 / 255, blue: 193 / 255)),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: true,
                noDataMessage: { "OpenRouter 30-day spend requires a management API key." },
                chartCalendar: CostUsageBucketTimeZone.calendar(identifier: "UTC")),
            presentation: ProviderUsagePresentation(
                costPresenter: { snapshot in
                    var replacedRows: [String: Set<String>] = [:]
                    if snapshot.providerCost?.balance != nil {
                        replacedRows["Credits"] = ["Remaining"]
                    }
                    if snapshot.providerCost?.period == "This month (API key)" {
                        replacedRows["API key"] = ["This month"]
                    }
                    if snapshot.providerCost?.period == "Total account usage" {
                        replacedRows["Credits", default: []].insert("Used")
                    }
                    return ProviderCostPresentation(
                        showsGenericFallback: false,
                        menuCardStyle: .payAsYouGoSpend,
                        replacedDetailRows: replacedRows)
                },
                menuBarBalanceDetailLabels: ["Remaining"],
                menuCard: ProviderMenuCardPresentation(
                    showsCreditsSection: false,
                    primaryDescriptionPlacement: .reset),
                planRow: ProviderPlanRowPresentation(label: "Balance", stripsBalancePrefix: true)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .api],
                pipeline: ProviderFetchPipeline(resolveStrategies: { _ in
                    [ScriptFetchStrategy(
                        id: "openrouter.js",
                        provider: .openrouter,
                        bundledPlugin: "openrouter",
                        sourceLabel: "api",
                        validateContext: { context in
                            guard self.credentials.resolveToken(environment: context.env) != nil else {
                                throw ProviderFetchClassifiedError(
                                    kind: .missingCredential,
                                    message: OpenRouterSettingsError.missingToken.localizedDescription)
                            }
                            try OpenRouterSettingsReader.validateEndpointOverrides(environment: context.env)
                        },
                        resolveValues: { context in
                            // Keep the sole strategy available so missing credentials receive an actionable error.
                            self.scriptValues(environment: context.env, settings: context.settings) ?? .init()
                        },
                        isEnabled: { _ in true })]
                })),
            cli: ProviderCLIConfig(
                name: "openrouter",
                aliases: ["or"],
                versionDetector: nil))
    }

    static func scriptValues(
        environment: [String: String],
        settings providerSettings: ProviderSettingsSnapshot?) -> ScriptFetchStrategy.Values?
    {
        guard let token = self.credentials.resolveToken(environment: environment)?.token else { return nil }
        var settings = [
            OpenRouterSettingsReader.apiURLEnvironmentKey:
                OpenRouterSettingsReader.apiURL(environment: environment).absoluteString,
            OpenRouterSettingsReader.clientTitleEnvironmentKey:
                OpenRouterSettingsReader.clientTitle(environment: environment),
        ]
        if let referer = OpenRouterSettingsReader.httpReferer(environment: environment) {
            settings[OpenRouterSettingsReader.httpRefererEnvironmentKey] = referer
        }
        var secrets = [OpenRouterSettingsReader.envKey: token]
        let configuredManagementKey = providerSettings?[OpenRouterProviderSettingsKey.self]?.managementAPIKey
        if let managementKey = OpenRouterSettingsReader.managementAPIKey(
            environment: environment,
            configured: configuredManagementKey)
        {
            secrets[OpenRouterSettingsReader.managementAPIKeyEnvironmentKey] = managementKey
        }
        return ScriptFetchStrategy.Values(settings: settings, secrets: secrets)
    }
}

/// Errors related to OpenRouter settings
public enum OpenRouterSettingsError: LocalizedError, Sendable, Equatable {
    case missingToken
    case invalidEndpointOverride(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            "Enter a regular API key or a Management API key in the API key field, or set OPENROUTER_API_KEY. "
                + "In Settings, the optional Management API key field does not replace it."
        case let .invalidEndpointOverride(key):
            "OpenRouter endpoint override \(key) must use HTTPS or a bare host."
        }
    }
}
