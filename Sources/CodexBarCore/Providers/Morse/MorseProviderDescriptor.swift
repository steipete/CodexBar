import Foundation

public enum MorseProviderDescriptor {
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "Morse is rate limiting requests. Try again later.",
        "Morse request failed. Try refreshing later.",
        "Morse returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .morse,
        displayName: "Morse",
        sessionLabel: "Limit",
        weeklyLabel: "Usage",
        usesDetailBackedWindow: true,
        dashboardURL: "https://console.trymorse.ai",
        color: .init(hex: 0x44566B),
        confetti: [0x44566B, 0x1A1D23, 0xA9BACD],
        progressColorStyle: .label,
        noDataMessage: "No cost history data.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        environmentKey: "MORSE_API_KEY",
        missingCredentialMessage: { _ in UsageFormatter.localized("Check your API key in Settings.") },
        menuBarMetrics: .init(supported: [.automatic, .primary]),
        presentation: ProviderUsagePresentation(
            menuBarBalanceDetailLabels: ["Balance", "Remaining"],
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
            id: "morse-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("morse-api-keys", "API keys", "https://console.trymorse.ai/keys")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
