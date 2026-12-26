import Foundation

public enum FireworksNexusProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        // Provider-specific by design: The underscore reserves a built-in ID no local plugin could have used.
        id: .fireworks_nexus,
        displayName: "Fireworks Nexus",
        shortDisplayName: "Nexus",
        sessionLabel: "5-hour",
        weeklyLabel: "Monthly",
        dashboardURL: "https://nexus.fireworks.ai/home",
        color: .init(hex: 0x895BF6),
        confetti: [0x895BF6, 0xBCA6FF],
        noDataMessage: "No cost history data.",
        // The longer quota changes slots when there is no active five-hour session.
        burnDownWidgetSelectable: false,
        environmentKey: "FIREWORKS_NEXUS_API_KEY",
        presentation: ProviderUsagePresentation(
            rateWindowLabeler: { metadata, snapshot, _ in
                ProviderRateWindowLabels(
                    primary: snapshot.primary?.title ?? metadata.sessionLabel,
                    secondary: snapshot.secondary?.title ?? metadata.weeklyLabel,
                    tertiary: "",
                    showsTertiary: false)
            },
            semanticWindowResolver: { snapshot in
                // The plugin promotes the trial or monthly allowance when the five-hour session ends.
                let primary = snapshot.primary?.measured
                let hasSession = primary?.title == "5-hour" || (primary?.title == nil && primary?.windowMinutes == 300)
                return ProviderSemanticWindows(
                    session: hasSession ? primary : nil,
                    weekly: snapshot.secondary?.measured ?? (hasSession ? nil : primary))
            },
            usesSemanticQuotaWarnings: true,
            menuBarLayoutPrimaryLabel: "5-hour",
            // One saved menu bar choice covers the trial and the paid billing period.
            menuBarLayoutSecondaryLabel: "Plan",
            primaryBindingQuotaLanes: [.secondary]),
        apiKeyField: .init(
            id: "fireworks_nexus-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            placeholder: "fw_...",
            action: ("fireworks_nexus-home", "Usage Dashboard", "https://nexus.fireworks.ai/home")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
