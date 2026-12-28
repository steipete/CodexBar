import Foundation

struct OpenRouterProviderSettings: Sendable {
    let managementAPIKey: String?
}

enum OpenRouterProviderSettingsKey: ProviderSettingsSectionKey {
    static let providerID: ProviderInstanceID = .openrouter
    typealias Section = OpenRouterProviderSettings
}

public enum OpenRouterProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in
                [ScriptFetchStrategy(
                    id: "openrouter.js",
                    provider: .openrouter,
                    bundledPlugin: "openrouter",
                    sourceLabel: "api",
                    validateContext: { context in
                        guard Self.credentials.resolveToken(environment: context.env) != nil else {
                            throw ProviderFetchClassifiedError(
                                kind: .missingCredential,
                                message: OpenRouterSettingsError.missingToken.localizedDescription)
                        }
                        try OpenRouterSettingsReader.validateEndpointOverrides(environment: context.env)
                    },
                    resolveValues: { context in
                        // Keep the sole strategy available so missing credentials receive an actionable error.
                        Self.scriptValues(environment: context.env, settings: context.settings) ?? .init()
                    },
                    isEnabled: { _ in true })]
            })))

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

    private static let displayName = "OpenRouter"
    private static let spec = PluginProviderSpec(
        id: .openrouter,
        displayName: Self.displayName,
        sessionLabel: "Credits",
        weeklyLabel: "Usage",
        supportsCredits: true,
        creditsHint: "Credit balance from OpenRouter API",
        dashboardURL: "https://openrouter.ai/activity",
        statusLinkURL: "https://status.openrouter.ai",
        color: ProviderColor(hex: 0x6467F2),
        confetti: [0x96A5B9, 0x161616, 0xFFFFFF],
        widgetColor: ProviderColor(hex: 0x6F42C1),
        noDataMessage: "\(Self.displayName) 30-day spend requires a management API key.",
        supportsTokenCost: true,
        chartCalendar: CostUsageBucketTimeZone.calendar(identifier: "UTC"),
        isCostUsageUnavailable: { $0.costUsage == nil },
        settingsSection: .init(OpenRouterProviderSettingsKey.self, credentialSettings: { context in
            OpenRouterProviderSettings(
                managementAPIKey: context.config?
                    .pluginSecrets?[OpenRouterSettingsReader.managementAPIKeyEnvironmentKey])
        }),
        widgetSelectable: true,
        config: ProviderConfigCapabilities(supportsEnterpriseHost: true),
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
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
        aliases: ["or"])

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
        settings[OpenRouterSettingsReader.httpRefererEnvironmentKey] =
            OpenRouterSettingsReader.httpReferer(environment: environment)
        var secrets = [OpenRouterSettingsReader.envKey: token]
        secrets[OpenRouterSettingsReader.managementAPIKeyEnvironmentKey] = OpenRouterSettingsReader.managementAPIKey(
            environment: environment,
            configured: providerSettings?[OpenRouterProviderSettingsKey.self]?.managementAPIKey)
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
