import Foundation

public enum NanoGPTProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .nanogpt,
        displayName: "NanoGPT",
        sessionLabel: "Daily input tokens",
        weeklyLabel: "Weekly input tokens",
        dashboardURL: "https://nano-gpt.com/usage",
        color: .init(hex: 0x0EA5B7),
        confetti: [0x0EA5B7, 0x11E9BB],
        noDataMessage: "NanoGPT usage is not available.",
        environmentKey: "NANOGPT_API_KEY",
        missingCredentialMessage: { _ in "Set a NanoGPT management token or API key in Settings, or NANOGPT_API_KEY." },
        menuBarMetrics: .init(supported: [.automatic, .primary, .secondary]),
        aliases: ["nano-gpt"],
        apiKeyField: .init(
            id: "nanogpt-api-key",
            title: "NanoGPT management token or API key",
            subtitle: "A usage-only management token reads subscription limits; an inference API key also reads balance.",
            action: ("nanogpt-api-keys", "API keys", "https://nano-gpt.com/api")),
        showsAPIDetail: true)
}
