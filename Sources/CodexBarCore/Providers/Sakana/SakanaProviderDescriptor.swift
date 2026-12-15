import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SakanaProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api, .cli, .web],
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
                guard sourceMode == .auto || sourceMode == .web else { return false }
                if sourceMode == .auto { return true }
                return environment.flatMap(SakanaSettingsReader.cookieHeader) != nil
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
            detailLine: "api / cli / web",
            availability: {
                // Availability is evaluated on the main actor and refreshed about once a second, so
                // configured credentials come first and executable discovery never shells out.
                SakanaSettingsReader.apiKey(environment: $0) != nil
                    || SakanaSettingsReader.cliAPIKey(environment: $0) != nil
                    || SakanaSettingsReader.cookieHeader(environment: $0) != nil
                    || SakanaCLIProbe.installedExecutable(environment: $0) != nil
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

    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: true,
        environmentProjections: [
            .apiKey(SakanaSettingsReader.apiKeyKey),
            .cookieHeader(SakanaSettingsReader.cookieHeaderKey),
        ],
        tokenResolver: { kind, environment, authFileURL in
            guard kind == .primary else { return nil }
            if let key = SakanaSettingsReader.apiKey(environment: environment) {
                return ProviderTokenResolution(token: key, source: .environment)
            }
            guard let key = SakanaSettingsReader.cliAPIKey(
                environment: environment, credentialsFileURL: authFileURL) else { return nil }
            return ProviderTokenResolution(token: key, source: .authFile)
        },
        authDetector: { environment, _ in
            var modes: [String] = []
            if SakanaSettingsReader.apiKey(environment: environment) != nil { modes.append("api") }
            if SakanaSettingsReader.cliAPIKey(environment: environment) != nil { modes.append("cli") }
            if SakanaSettingsReader.cookieHeader(environment: environment) != nil { modes.append("web") }
            return modes
        },
        missingCredentialMessage: { _ in
            "Sakana credentials not found. Run `sakana login`, set SAKANA_API_KEY, or add a Cookie header."
        })

    private static func resolveStrategies(context: ProviderFetchContext) async -> [any ProviderFetchStrategy] {
        switch context.sourceMode {
        case .auto:
            [
                self.apiStrategy(source: .api),
                self.apiStrategy(source: .cli),
                SakanaCLIFetchStrategy(),
                self.webStrategy(context),
            ]
        case .api:
            [self.apiStrategy(source: .api)]
        case .cli:
            [self.apiStrategy(source: .cli), SakanaCLIFetchStrategy()]
        case .web:
            [self.webStrategy(context)]
        case .oauth, .statusline:
            []
        }
    }

    private static func apiStrategy(source: ProviderSourceMode) -> any ProviderFetchStrategy {
        let script = ScriptFetchStrategy(
            id: "sakana.\(source.rawValue)",
            provider: .sakana,
            bundledPlugin: "sakana",
            secretKey: SakanaSettingsReader.apiKeyKey,
            sourceLabel: source.rawValue,
            kind: source == .cli ? .cli : .apiToken,
            transport: Self.transport,
            resolveValues: { context in
                let key = switch source {
                case .cli: SakanaSettingsReader.cliAPIKey(environment: context.env)
                default: SakanaSettingsReader.apiKey(environment: context.env)
                }
                guard let key else { return nil }
                return .init(
                    settings: [
                        "SOURCE_MODE": source.rawValue,
                        "OPTIONAL_USAGE": String(context.includeOptionalUsage),
                    ],
                    secrets: [SakanaSettingsReader.apiKeyKey: key])
            },
            isEnabled: { _ in true })
        return SakanaAPISourceStrategy(script: script)
    }

    private static func webStrategy(_ context: ProviderFetchContext) -> ScriptFetchStrategy {
        self.spec.webStrategy(self.spec.webSource!, context: context)
    }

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
            settings: [
                "SOURCE_MODE": "web",
                "OPTIONAL_USAGE": String(context.includeOptionalUsage),
                "TIMEOUT": String(timeout),
            ],
            secrets: [SakanaSettingsReader.cookieHeaderKey: cookie])
    }
}

private struct SakanaAPISourceStrategy: ProviderFetchStrategy {
    let script: ScriptFetchStrategy

    var id: String {
        self.script.id
    }

    var kind: ProviderFetchKind {
        self.script.kind
    }

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        await self.script.isAvailable(context)
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try await self.script.fetch(context)
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto,
              let error = error as? ProviderFetchClassifiedError else { return false }
        return error.kind == .authenticationExpired || error.kind == .missingCredential
    }
}

private struct SakanaCLIFetchStrategy: ProviderFetchStrategy {
    let id = "sakana.cli.pty"
    let kind = ProviderFetchKind.cli

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        SakanaSettingsReader.cliAPIKey(environment: context.env) == nil
            && SakanaCLIProbe.executable(
                environment: context.env,
                loginPATH: LoginShellPathCache.shared.current) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let snapshot = try await SakanaCLIProbe().fetch(environment: context.env)
        return self.makeResult(usage: snapshot, sourceLabel: "cli")
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto else { return false }
        return !(error is CancellationError) && (error as? URLError)?.code != .cancelled
    }
}
