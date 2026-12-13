import Foundation

public enum JetBrainsProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .cli],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [JetBrainsStatusFetchStrategy()] })))

    private static let displayName = "JetBrains AI"
    private static let spec = PluginProviderSpec(
        id: .jetbrains,
        displayName: Self.displayName,
        shortDisplayName: "JetBrains",
        sessionLabel: "Current",
        weeklyLabel: "Refill",
        debugLogUnavailableMessage: "\(Self.displayName) debug log not yet implemented",
        dashboardURL: nil,
        color: ProviderColor(hex: 0xFF3399),
        confetti: [0x6B57FF, 0x21D789, 0x000000],
        noDataMessage: "\(Self.displayName) cost summary is not supported.",
        settingsSection: .init(JetBrainsProviderSettingsKey.self, credentialSettings: { _ in
            JetBrainsProviderSettings(ideBasePath: nil)
        }),
        presentation: ProviderUsagePresentation(menuBarBalanceDetailLabels: ["Remaining"]))
}

struct JetBrainsStatusFetchStrategy: ProviderFetchStrategy {
    let id: String = "jetbrains.local"
    let kind: ProviderFetchKind = .localProbe

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let probe = JetBrainsStatusProbe(settings: context.settings)
        let snap = try await probe.fetch()
        let usage = try snap.toUsageSnapshot()
        return self.makeResult(
            usage: usage,
            sourceLabel: "local")
    }
}
