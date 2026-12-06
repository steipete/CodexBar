import Foundation

public enum UncensoredLabsProviderDescriptor {
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "UncensoredLabs is rate limiting requests. Try again later.",
        "UncensoredLabs request failed. Try refreshing later.",
        "UncensoredLabs returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .uncensoredlabs,
        displayName: "UncensoredLabs",
        sessionLabel: "Limit",
        weeklyLabel: "Usage",
        usesDetailBackedWindow: true,
        dashboardURL: "https://uncensoredlabs.dev/dashboard/billing",
        color: .init(hex: 0x080808),
        confetti: [0x080808, 0xF0EFEB],
        progressColorStyle: .label,
        noDataMessage: "No cost history data.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        environmentKey: "UNCENSOREDLABS_API_KEY",
        missingCredentialMessage: { _ in UsageFormatter.localized("Check your API key in Settings.") },
        menuBarMetrics: .init(supported: [.automatic, .primary]),
        presentation: ProviderUsagePresentation(
            menuBarBalanceDetailLabels: ["Balance"],
            menuCard: ProviderMenuCardPresentation(
                primaryDescriptionPlacement: .detail,
                hidesPrimaryResetWithoutDate: true)),
        scriptSettings: { _ in
            let messages = Dictionary(uniqueKeysWithValues: Self.diagnosticMessages.map {
                ($0, UsageFormatter.localized($0))
            })
            let data = try? JSONEncoder().encode(messages)
            return ["MESSAGES": data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"]
        },
        apiKeyField: .init(
            id: "uncensoredlabs-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("uncensoredlabs-api-keys", "API keys", "https://uncensoredlabs.dev/dashboard/keys")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
