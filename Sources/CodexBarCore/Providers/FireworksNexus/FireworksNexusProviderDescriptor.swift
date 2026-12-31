import Foundation

public enum FireworksNexusProviderDescriptor {
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "Fireworks Nexus rejected this API key. Use a Nexus API key from nexus.fireworks.ai/settings/api-keys.",
        "Fireworks Nexus rejected this API key. Replace it in Settings or the environment variable you used.",
        "Fireworks found no active Nexus plan for this key. Check your plan at nexus.fireworks.ai/plans.",
        "Fireworks Nexus is rate limiting requests. Try again later.",
        "Fireworks Nexus request failed. Try refreshing later.",
        "Fireworks Nexus could not process this request. Check your Nexus API key and plan, then try again.",
        "Fireworks Nexus returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        // Provider-specific by design: the underscore reserves a built-in ID that local plugins cannot use.
        id: .fireworks_nexus,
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
        missingCredentialMessage: { _ in
            UsageFormatter.localized("Set a Nexus API key in Settings or FIREWORKS_NEXUS_API_KEY.")
        },
        fetchPlanUnavailableMessage: "Set a Nexus API key in Settings or FIREWORKS_NEXUS_API_KEY.",
        presentation: ProviderUsagePresentation(
            rateWindowLabeler: { metadata, snapshot, _ in
                ProviderRateWindowLabels(
                    primary: snapshot.primary?.title ?? metadata.sessionLabel,
                    secondary: snapshot.secondary?.title ?? metadata.weeklyLabel,
                    tertiary: "",
                    showsTertiary: false)
            },
            semanticWindowResolver: { snapshot in
                ProviderSemanticWindows(
                    session: snapshot.primary?.measured,
                    weekly: snapshot.secondary?.measured)
            },
            usesSemanticQuotaWarnings: true,
            menuBarLayoutPrimaryLabel: "Session",
            menuBarLayoutSecondaryLabel: "Plan",
            optionalDetails: ProviderOptionalDetailsPresentation(hiddenTitlesWithoutOptionalUsage: ["Extra usage"])),
        // Three required reads (verify, users, usage) each allow a 15s attempt, one retry, and
        // up to a 10s Retry-After delay: 3 × (15 + 10 + 15) = 120s, plus scheduling margin.
        timeout: 130,
        scriptSettings: { _ in
            let messages = Dictionary(uniqueKeysWithValues: Self.diagnosticMessages.map {
                ($0, UsageFormatter.localized($0))
            })
            let data = try? JSONEncoder().encode(messages)
            return ["MESSAGES": data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"]
        },
        apiKeyField: .init(
            id: "fireworks_nexus-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("fireworks_nexus-api-keys", "API keys", "https://nexus.fireworks.ai/settings/api-keys")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
