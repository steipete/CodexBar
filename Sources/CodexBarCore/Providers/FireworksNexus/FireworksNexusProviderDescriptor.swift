import Foundation

public enum FireworksNexusProviderDescriptor {
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "Fireworks Nexus rejected this API key. Use a Nexus API key from nexus.fireworks.ai/settings/api-keys.",
        "Fireworks Nexus is rate limiting requests. Try again later.",
        "Fireworks Nexus request failed. Try refreshing later.",
        "Fireworks Nexus returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .fireworksnexus,
        displayName: "Fireworks Nexus",
        sessionLabel: "Session",
        weeklyLabel: "Monthly",
        dashboardURL: "https://nexus.fireworks.ai",
        color: .init(hex: 0x7A155C),
        confetti: [0x7A155C, 0xE51765, 0xF9F7F5],
        progressColorStyle: .label,
        noDataMessage: "No cost history data.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        environmentKey: "FIREWORKS_NEXUS_API_KEY",
        environmentAliases: ["NEXUS_API_KEY"],
        missingCredentialMessage: { _ in UsageFormatter.localized("Check your API key in Settings.") },
        aliases: ["nexus", "fireworks-nexus", "fwnexus"],
        timeout: 45,
        scriptSettings: { _ in
            let messages = Dictionary(uniqueKeysWithValues: Self.diagnosticMessages.map {
                ($0, UsageFormatter.localized($0))
            })
            let data = try? JSONEncoder().encode(messages)
            return ["MESSAGES": data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"]
        },
        apiKeyField: .init(
            id: "fireworksnexus-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("fireworksnexus-api-keys", "API keys", "https://nexus.fireworks.ai/settings/api-keys")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
