import Foundation

public enum CodebuffProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [CodebuffAPIFetchStrategy()] })))

    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: true,
        environmentProjections: [
            .apiKey(
                CodebuffSettingsReader.apiTokenKey,
                precedence: .environment,
                environmentHasValue: { CodebuffSettingsReader.apiKey(environment: $0) != nil }),
        ],
        tokenResolver: { kind, environment, authFileURL in
            guard kind == .primary else { return nil }
            if let token = CodebuffSettingsReader.apiKey(environment: environment) {
                return ProviderTokenResolution(token: token, source: .environment)
            }
            guard let token = CodebuffSettingsReader.authToken(authFileURL: authFileURL) else { return nil }
            return ProviderTokenResolution(token: token, source: .authFile)
        },
        authDetector: { environment, _ in
            CodebuffSettingsReader.apiKey(environment: environment) == nil ? [] : ["api"]
        })

    private static let displayName = "Codebuff"
    private static let spec = PluginProviderSpec(
        id: .codebuff,
        displayName: Self.displayName,
        sessionLabel: "Credits",
        weeklyLabel: "Weekly",
        supportsCredits: true,
        creditsHint: "Credit balance from the Codebuff API",
        dashboardURL: "https://www.codebuff.com/usage",
        color: ProviderColor(hex: 0x00FF95),
        confetti: [0x00FF95, 0xFFFFFF, 0x000000],
        noDataMessage: "\(Self.displayName) cost summary is not yet supported.",
        aliases: ["manicode"])
}

struct CodebuffAPIFetchStrategy: ProviderFetchStrategy {
    let id: String = "codebuff.api"
    let kind: ProviderFetchKind = .apiToken

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let resolution = ProviderTokenResolver.resolution(for: .codebuff, environment: context.env) else {
            throw CodebuffUsageError.missingCredentials
        }
        let usage = try await CodebuffUsageFetcher.fetchUsage(
            apiKey: resolution.token,
            environment: context.env,
            includeSubscription: Self.shouldFetchSubscription(for: resolution))
        return self.makeResult(
            usage: usage.toUsageSnapshot(),
            sourceLabel: "api")
    }

    static func shouldFetchSubscription(for resolution: ProviderTokenResolution) -> Bool {
        resolution.source == .authFile
    }
}

/// Errors related to Codebuff settings.
public enum CodebuffSettingsError: LocalizedError, Sendable, Equatable {
    case missingToken
    case invalidEndpointOverride(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            "Codebuff API token not configured. Set CODEBUFF_API_KEY or run `codebuff login` to " +
                "populate ~/.config/manicode/credentials.json."
        case let .invalidEndpointOverride(key):
            "Codebuff endpoint override \(key) must use HTTPS or a bare host."
        }
    }
}
