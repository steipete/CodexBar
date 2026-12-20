import Foundation

public enum FreebuffProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [FreebuffAPIFetchStrategy()] })))

    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: true,
        environmentProjections: [
            .apiKey(
                FreebuffSettingsReader.apiTokenKey,
                precedence: .environment,
                environmentHasValue: { FreebuffSettingsReader.apiKey(environment: $0) != nil }),
        ],
        tokenResolver: { kind, environment, authFileURL in
            guard kind == .primary else { return nil }
            if let token = FreebuffSettingsReader.apiKey(environment: environment) {
                return ProviderTokenResolution(token: token, source: .environment)
            }
            let storedToken = (try? FreebuffSettingsReader.authToken(
                authFileURL: authFileURL,
                environment: environment,
                allowKeychainInteraction: ProviderInteractionContext.current == .userInitiated)) ?? nil
            guard let token = storedToken else { return nil }
            return ProviderTokenResolution(token: token, source: .authFile)
        },
        authDetector: { environment, _ in
            FreebuffSettingsReader.apiKey(environment: environment) == nil ? [] : ["api"]
        })

    private static let spec = PluginProviderSpec(
        id: .freebuff,
        displayName: "Freebuff",
        sessionLabel: "Freebucks",
        weeklyLabel: "Wallet",
        supportsCredits: true,
        creditsHint: "Daily Freebucks from the Freebuff API",
        dashboardURL: "https://www.freebuff.com",
        color: ProviderColor(hex: 0xE8B44A),
        confetti: [0xE8B44A, 0xFFFFFF],
        noDataMessage: "Freebuff usage needs a Freebuff login (`freebuff login`).",
        aliases: ["fb"])
}

struct FreebuffAPIFetchStrategy: ProviderFetchStrategy {
    let id: String = "freebuff.api"
    let kind: ProviderFetchKind = .apiToken

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let resolution = ProviderTokenResolver.resolution(for: .freebuff, environment: context.env) else {
            if FreebuffSettingsReader.isKeychainTokenStored(environment: context.env) {
                throw FreebuffUsageError.keychainTokenUnsupported
            }
            throw FreebuffUsageError.missingCredentials
        }
        let usage: FreebuffUsageSnapshot
        do {
            usage = try await FreebuffUsageFetcher.fetchUsage(
                apiKey: resolution.token,
                environment: context.env)
        } catch FreebuffUsageError.unauthorized {
            FreebuffSettingsReader.clearCachedKeychainToken(environment: context.env)
            throw FreebuffUsageError.unauthorized
        }
        return self.makeResult(
            usage: usage.toUsageSnapshot(),
            sourceLabel: "api")
    }
}
