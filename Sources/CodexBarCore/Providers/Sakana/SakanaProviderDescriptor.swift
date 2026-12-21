import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SakanaProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api, .web],
            pipeline: ProviderFetchPipeline(resolveStrategies: Self.resolveStrategies)))
    public static let spec = PluginProviderSpec(
        id: .sakana,
        displayName: "Sakana AI",
        shortDisplayName: "Sakana",
        sessionLabel: "5-hour",
        weeklyLabel: "Weekly",
        sharePlanLabels: [
            "standard": "Standard",
            "standard $20/mo": "Standard",
            "pro": "Pro",
            "enterprise": "Enterprise",
        ],
        debugLogUnavailableMessage: "Sakana AI debug log not yet implemented",
        dashboardURL: "https://console.sakana.ai/billing",
        color: ProviderColor(hex: 0x2975DB),
        confetti: [0xE10600, 0x0D0D0D, 0xFFFFFF],
        noDataMessage: "Sakana AI cost summary is not supported.",
        environmentKey: SakanaSettingsReader.apiKeyKey,
        presentation: ProviderUsagePresentation(
            optionalDetails: ProviderOptionalDetailsPresentation(hidesAllWithoutOptionalUsage: true)),
        aliases: ["sakana-ai"],
        webSource: .init(
            settingsSection: nil,
            timeout: .web(minimum: 20, maximum: 90, padding: 1, nonFinite: 15),
            transport: Self.transport,
            browserSupportExemption: { sourceMode, environment, _ in
                sourceMode == .auto ||
                    (sourceMode == .web && environment.flatMap(SakanaSettingsReader.cookieHeader) != nil)
            },
            resolveValues: Self.scriptValues,
            field: .init(
                id: "sakana-cookie",
                title: "Cookie header",
                subtitle: "Stored in ~/.codexbar/config.json. Copy the Sakana AI console Cookie request header.",
                placeholder: "Cookie: ...",
                action: (
                    id: "sakana-open-dashboard",
                    title: "Open Sakana AI Console",
                    url: "https://console.sakana.ai/billing")),
            detailLine: "api / web",
            availability: {
                SakanaSettingsReader.cookieHeader(environment: $0) != nil
                    || SakanaSettingsReader.apiKey(environment: $0) != nil
            }),
        apiKeyField: .init(
            id: "sakana-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            placeholder: "Paste API key…",
            action: (
                id: "sakana-open-api-keys",
                title: "Open API keys",
                url: "https://console.sakana.ai/api-keys")))

    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: SakanaSettingsReader.apiKeyKey,
        additionalProjections: [.cookieHeader(SakanaSettingsReader.cookieHeaderKey)],
        resolve: SakanaSettingsReader.apiKey,
        missingCredentialMessage: { _ in
            "Add a Sakana API key in CodexBar Settings, set CODEXBAR_SAKANA_API_KEY, or add a Cookie header."
        })

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .auto where SakanaSettingsReader.cookieHeader(environment: context.env) != nil, .web:
            // A saved console session was the sole source before API support. Keep that account pinned.
            guard let web = self.spec.webSource else { return [] }
            return [self.spec.webStrategy(web, context: context)]
        case .auto, .api: return [self.api]
        case .cli, .oauth, .statusline: return []
        }
    }

    private static let api = ScriptFetchStrategy(
        id: "sakana.api",
        provider: .sakana,
        bundledPlugin: "sakana-api",
        secretKey: SakanaSettingsReader.apiKeyKey,
        sourceLabel: "api",
        transport: Self.transport,
        resolveValues: { context in
            guard let key = SakanaSettingsReader.apiKey(environment: context.env) else { return nil }
            return .init(
                settings: ["OPTIONAL_USAGE": String(context.includeOptionalUsage)],
                secrets: [SakanaSettingsReader.apiKeyKey: key])
        },
        isEnabled: { _ in true })

    private static let transport: ProviderHTTPClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        return ProviderHTTPClient(session: ProviderHTTPClient.redirectGuardedSession(configuration: configuration))
    }()

    private static func scriptValues(_ context: ProviderFetchContext) -> ScriptFetchStrategy.Values? {
        guard let cookie = SakanaSettingsReader.cookieHeader(environment: context.env) else { return nil }
        let timeout = context.webTimeout.isFinite ? min(90, max(1, context.webTimeout)) : 15
        return .init(
            settings: ["OPTIONAL_USAGE": String(context.includeOptionalUsage), "TIMEOUT": String(timeout)],
            secrets: [SakanaSettingsReader.cookieHeaderKey: cookie])
    }
}
