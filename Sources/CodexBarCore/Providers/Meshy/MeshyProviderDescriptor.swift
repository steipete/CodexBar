import Foundation

public enum MeshyProviderDescriptor {
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "Meshy is rate limiting requests. Try again later.",
        "Meshy request failed. Try refreshing later.",
        "Meshy returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .meshy,
        displayName: "Meshy",
        sessionLabel: "Credits",
        weeklyLabel: "Credits",
        balanceOnly: true,
        dashboardURL: "https://www.meshy.ai/developers/keys",
        color: .init(hex: 0xB3F12A),
        confetti: [0xB3F12A, 0xE1FAAC],
        noDataMessage: "No cost history data.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        environmentKey: "MESHY_API_KEY",
        missingCredentialMessage: { _ in UsageFormatter.localized("Check your API key in Settings.") },
        scriptSettings: { _ in
            let messages = Dictionary(uniqueKeysWithValues: Self.diagnosticMessages.map {
                ($0, UsageFormatter.localized($0))
            })
            let data = try? JSONEncoder().encode(messages)
            return [
                "MESSAGES": data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}",
                "CLIENT_VERSION": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                    as? String ?? "0.0.0",
            ]
        },
        apiKeyField: .init(
            id: "meshy-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("meshy-api-keys", "API keys", "https://www.meshy.ai/developers/keys")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
