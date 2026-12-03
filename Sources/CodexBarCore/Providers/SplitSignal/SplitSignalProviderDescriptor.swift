import Foundation

public enum SplitSignalProviderDescriptor {
    static let diagnosticMessages = [
        "Check your SplitSignal API key in Settings.",
        "SplitSignal is rate limiting requests. Try again later.",
        "SplitSignal request failed. Try refreshing later.",
        "SplitSignal returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .splitsignal,
        displayName: "SplitSignal",
        sessionLabel: "Allowance",
        weeklyLabel: "Usage",
        usesDetailBackedWindow: true,
        dashboardURL: "https://consumer.splitsignal.ai/#/usage",
        color: .init(hex: 0xFF5A1F),
        confetti: [0xFF5A1F, 0x161616, 0xFFFFFF],
        progressColorStyle: .label,
        noDataMessage: "SplitSignal balance is reported by /api/balance.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        environmentKey: "SPLITSIGNAL_API_KEY",
        missingCredentialMessage: { _ in UsageFormatter.localized("Check your SplitSignal API key in Settings.") },
        menuBarMetrics: .init(supported: [.automatic, .primary]),
        presentation: ProviderUsagePresentation(
            menuBarBalanceDetailLabels: ["Remaining"],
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
            id: "splitsignal-api-key",
            title: "API key",
            subtitle: "SplitSignal ss_… consumer API key.",
            action: ("splitsignal-api-keys", "API keys", "https://consumer.splitsignal.ai/#/keys")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
