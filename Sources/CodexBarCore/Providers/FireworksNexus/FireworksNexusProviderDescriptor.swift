import Foundation

public enum FireworksNexusProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .fireworksnexus,
        displayName: "Fireworks Nexus",
        shortDisplayName: "Nexus",
        sessionLabel: "5-hour",
        weeklyLabel: "Monthly",
        dashboardURL: "https://nexus.fireworks.ai/home",
        color: .init(hex: 0x895BF6),
        confetti: [0x895BF6, 0xBCA6FF],
        noDataMessage: "No cost history data.",
        environmentKey: "FIREWORKS_NEXUS_API_KEY",
        presentation: ProviderUsagePresentation(
            rateWindowLabeler: { metadata, snapshot, _ in
                ProviderRateWindowLabels(
                    primary: snapshot.primary?.title ?? metadata.sessionLabel,
                    secondary: snapshot.secondary?.title ?? metadata.weeklyLabel,
                    tertiary: "",
                    showsTertiary: false)
            },
            primaryBindingQuotaLanes: [.secondary]),
        aliases: ["nexus"],
        apiKeyField: .init(
            id: "fireworksnexus-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            placeholder: "fw_...",
            action: ("fireworksnexus-home", "Usage Dashboard", "https://nexus.fireworks.ai/home")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
