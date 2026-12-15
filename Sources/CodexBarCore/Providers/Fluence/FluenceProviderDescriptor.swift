import Foundation

public enum FluenceProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in
                [ScriptFetchStrategy(
                    id: "fluence.js",
                    provider: .fluence,
                    bundledPlugin: "fluence",
                    sourceLabel: "api",
                    validateContext: { context in
                        guard Self.credentials.resolveToken(environment: context.env) != nil else {
                            throw ProviderFetchClassifiedError(
                                kind: .missingCredential,
                                message: FluenceSettingsError.missingToken.localizedDescription)
                        }
                        try FluenceSettingsReader.validateEndpointOverrides(environment: context.env)
                    },
                    resolveValues: { context in
                        // Keep the sole strategy available so missing credentials receive an actionable error.
                        Self.scriptValues(environment: context.env) ?? .init()
                    },
                    isEnabled: { _ in true })]
            })))

    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: FluenceSettingsReader.envKey,
        apiKeyDebugLabel: FluenceSettingsReader.envKey,
        additionalProjections: [.enterpriseHost(FluenceSettingsReader.apiURLEnvironmentKey)],
        resolve: FluenceSettingsReader.apiToken,
        tokenAccountSupport: TokenAccountSupport(
            title: "API keys",
            subtitle: "Store multiple Fluence API keys.",
            placeholder: "fl-...",
            injection: .environment(key: FluenceSettingsReader.envKey),
            requiresManualCookieSource: false,
            cookieName: nil),
        configValidator: { config in
            guard let raw = config.sanitizedEnterpriseHost,
                  ProviderEndpointOverrideValidator.normalizedHTTPSURL(from: raw) == nil
            else { return [] }
            return [CodexBarConfigIssue(
                severity: .error,
                provider: .fluence,
                field: "enterpriseHost",
                code: "invalid_enterprise_host",
                message: FluenceSettingsError.invalidEndpointOverride(
                    FluenceSettingsReader.apiURLEnvironmentKey).errorDescription ?? "Invalid Fluence API URL.")]
        },
        missingCredentialMessage: { _ in FluenceSettingsError.missingToken.errorDescription })

    private static let displayName = "Fluence"
    private static let spec = PluginProviderSpec(
        id: .fluence,
        displayName: Self.displayName,
        sessionLabel: "Month",
        weeklyLabel: "Usage",
        supportsCredits: true,
        creditsHint: "Prepaid balance from Fluence API",
        dashboardURL: "https://inference.fluence.cloud/app/usage",
        statusLinkURL: nil,
        color: ProviderColor(hex: 0x0FA3A3),
        confetti: [0x0FA3A3, 0x45C4BE, 0x075E63],
        widgetColor: ProviderColor(hex: 0x0FA3A3),
        noDataMessage: "Fluence history requires a key with usage:read.",
        supportsTokenCost: false,
        chartCalendar: CostUsageBucketTimeZone.calendar(identifier: "UTC"),
        isCostUsageUnavailable: { $0.costUsage == nil },
        widgetSelectable: true,
        config: ProviderConfigCapabilities(supportsEnterpriseHost: true),
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
        presentation: ProviderUsagePresentation(
            costPresenter: { snapshot in
                var replacedRows: [String: Set<String>] = [:]
                if snapshot.providerCost?.balance != nil {
                    replacedRows["Balance"] = ["Available"]
                }
                if snapshot.providerCost?.period == "This month (Fluence)" {
                    replacedRows["Spend"] = ["This month"]
                }
                return ProviderCostPresentation(
                    showsGenericFallback: false,
                    menuCardStyle: .payAsYouGoSpend,
                    replacedDetailRows: replacedRows)
            },
            menuBarBalanceDetailLabels: ["Available"],
            menuCard: ProviderMenuCardPresentation(
                showsCreditsSection: false,
                primaryDescriptionPlacement: .reset),
            planRow: ProviderPlanRowPresentation(label: "Balance", stripsBalancePrefix: true)),
        aliases: ["fl"])

    static func scriptValues(environment: [String: String]) -> ScriptFetchStrategy.Values? {
        guard let token = self.credentials.resolveToken(environment: environment)?.token else { return nil }
        return .init(
            settings: [FluenceSettingsReader.apiURLEnvironmentKey:
                FluenceSettingsReader.apiURL(environment: environment).absoluteString],
            secrets: [FluenceSettingsReader.envKey: token])
    }
}

/// Errors related to Fluence settings
public enum FluenceSettingsError: LocalizedError, Sendable, Equatable {
    case missingToken
    case invalidEndpointOverride(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            "Enter a Fluence API key in Settings or set FLUENCE_API_KEY."
        case let .invalidEndpointOverride(key):
            "Fluence endpoint override \(key) must use HTTPS or a bare host."
        }
    }
}
