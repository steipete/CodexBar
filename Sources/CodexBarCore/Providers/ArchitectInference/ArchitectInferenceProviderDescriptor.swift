import Foundation

public enum ArchitectInferenceProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .architectinference,
        displayName: "Architect Inference",
        sessionLabel: "Balance",
        weeklyLabel: "Balance",
        toggleTitle: "Show Architect Inference balance",
        balanceOnly: true,
        dashboardURL: "https://architect.co",
        color: .init(hex: 0x1C2B46),
        confetti: [0x1C2B46, 0x0C1828, 0xFFFFFF],
        noDataMessage: "No settled Architect Inference receipts in this period.",
        supportsTokenCost: true,
        showsCostMenuSection: false,
        environmentKey: "ARCHITECT_INFERENCE_API_KEY",
        environmentAliases: ["ARCHITECT_API_KEY"],
        missingCredentialMessage: { _ in
            "Set an Architect Inference API key in Settings or ARCHITECT_INFERENCE_API_KEY."
        },
        presentation: ProviderUsagePresentation(menuBarBalanceDetailLabels: ["Balance"]),
        apiKeyField: .init(
            id: "architectinference-api-key",
            title: "Architect Inference API key",
            subtitle: "Create a read-scope key in Architect. Saved in CodexBar's local config file. " +
                "Or set ARCHITECT_INFERENCE_API_KEY.",
            action: (
                "architectinference-api-keys",
                "Open Architect Inference API keys",
                "https://inference.ai.exchange/keys")),
        availability: .configuredKey)
}
