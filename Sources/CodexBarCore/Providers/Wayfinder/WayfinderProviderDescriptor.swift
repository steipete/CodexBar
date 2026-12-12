import Foundation

public enum WayfinderProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [WayfinderGatewayFetchStrategy()] })))

    private static let credentials = ProviderCredentialAdapter(
        requiresAPIKeyForAPISource: false,
        environmentProjections: [
            .enterpriseHost(WayfinderSettingsReader.baseURLEnvironmentKey),
        ])

    private static let displayName = "Wayfinder"
    private static let spec = PluginProviderSpec(
        id: .wayfinder,
        displayName: Self.displayName,
        sessionLabel: "Savings",
        weeklyLabel: "Requests",
        debugLogUnavailableMessage: "\(Self.displayName) debug log not yet implemented",
        dashboardURL: WayfinderSettingsReader.dashboardURL(environment: [:]).absoluteString,
        color: ProviderColor(hex: 0x10A37F),
        confetti: [0x10A37F, 0xBD6A13, 0x0D0D0D],
        noDataMessage: "\(Self.displayName) savings are reported by its local gateway.",
        config: ProviderConfigCapabilities(supportsEnterpriseHost: true),
        aliases: ["wayfinder-router"])
}

struct WayfinderGatewayFetchStrategy: ProviderFetchStrategy {
    let id = "wayfinder.api"
    let kind: ProviderFetchKind = .apiToken

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try WayfinderSettingsReader.validateEndpointOverride(environment: context.env)
        let usage = try await WayfinderUsageFetcher.fetchUsage(
            baseURL: WayfinderSettingsReader.baseURL(environment: context.env))
        return self.makeResult(usage: usage.toUsageSnapshot(), sourceLabel: "api")
    }
}
