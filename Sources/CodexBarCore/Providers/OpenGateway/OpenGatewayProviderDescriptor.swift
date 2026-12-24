import Foundation

public enum OpenGatewayProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .opengateway,
        displayName: "OpenGateway",
        sessionLabel: "Balance",
        weeklyLabel: "Balance",
        toggleTitle: "Show OpenGateway balance",
        dashboardURL: "https://opengateway.ai/billing",
        color: .init(hex: 0x0085FF),
        confetti: [0x0085FF, 0x22D3EE, 0x8CC2F7],
        noDataMessage: "OpenGateway has no usage API; today's spend is estimated from the balance change.",
        supportsTokenCost: true,
        showsCostMenuSection: false,
        environmentKey: "OPENGATEWAY_API_KEY",
        missingCredentialMessage: { _ in "Set an OpenGateway API key in Settings or OPENGATEWAY_API_KEY." },
        menuBarMetrics: .init(supported: [.automatic, .primary, .secondary, .tertiary, .extraUsage]),
        presentation: ProviderUsagePresentation(menuBarBalanceDetailLabels: ["Balance"]),
        apiKeyField: .init(
            id: "opengateway-api-key",
            title: "OpenGateway API key",
            subtitle: "Saved in CodexBar's local config file. Or set OPENGATEWAY_API_KEY.",
            action: ("opengateway-api-keys", "Open OpenGateway API keys", "https://opengateway.ai/api-keys")),
        availability: .configuredKey)
}
