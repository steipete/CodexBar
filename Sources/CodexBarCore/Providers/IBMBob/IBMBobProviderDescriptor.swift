import Foundation

public enum IBMBobProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: .apiToken(
            strategyID: "ibmbob.api",
            resolveToken: { IBMBobSettingsReader.apiKey(environment: $0) },
            missingCredentialsError: { IBMBobUsageError.missingCredentials },
            loadUsage: { apiKey, _ in
                try await IBMBobUsageFetcher.fetchUsage(apiKey: apiKey).toUsageSnapshot()
            }))

    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: IBMBobSettingsReader.apiKeyEnvironmentKey,
        resolve: IBMBobSettingsReader.apiKey,
        tokenAccountSupport: TokenAccountSupport(
            title: "API keys",
            subtitle: "Store multiple IBM Bob API keys.",
            placeholder: "Paste API key…",
            injection: .environment(key: IBMBobSettingsReader.apiKeyEnvironmentKey),
            requiresManualCookieSource: false,
            cookieName: nil),
        missingCredentialMessage: { _ in IBMBobUsageError.missingCredentials.errorDescription })

    private static let displayName = "IBM Bob"
    private static let spec = PluginProviderSpec(
        id: .ibmbob,
        displayName: Self.displayName,
        shortDisplayName: "IBM Bob",
        sessionLabel: "Monthly Bobcoins",
        weeklyLabel: "Monthly Bobcoins",
        creditsHint: "Bobcoin usage from the IBM Bob API.",
        dashboardURL: "https://bob.ibm.com",
        subscriptionDashboardURL: "https://bob.ibm.com",
        changelogURL: "https://bob.ibm.com/docs/ide/changelog",
        statusLinkURL: "https://status.bob.ibm.com",
        color: ProviderColor(hex: 0x0E61FA),
        confetti: [0x0E61FA, 0xA16EFB, 0x001D6C],
        noDataMessage: "\(Self.displayName) usage is reported in Bobcoins.",
        aliases: ["ibm-bob", "bob", "bobshell"])
}
