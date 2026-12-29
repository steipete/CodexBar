import Foundation

public enum RouterPlusProviderDescriptor {
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "RouterPlus serves this account from another region that CodexBar does not support yet.",
        "RouterPlus refused access. Check the key and account restrictions in the RouterPlus console.",
        "RouterPlus is rate limiting requests. Try again later.",
        "RouterPlus request failed. Try refreshing later.",
        "RouterPlus returned an unrecognized response. Update CodexBar and try again.",
        "RouterPlus did not report an account balance for this key. Use a key from the default workspace.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .routerplus,
        displayName: "RouterPlus",
        sessionLabel: "Credits",
        weeklyLabel: "Credits",
        balanceOnly: true,
        dashboardURL: "https://app.routerplus.com/console/usage",
        color: .init(hex: 0x315CDA),
        confetti: [0x315CDA, 0xC4B5FD],
        noDataMessage: "No cost history data.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        environmentKey: "ROUTERPLUS_API_KEY",
        missingCredentialMessage: { _ in UsageFormatter.localized("Check your API key in Settings.") },
        scriptSettings: { _ in
            let messages = Dictionary(uniqueKeysWithValues: Self.diagnosticMessages.map {
                ($0, UsageFormatter.localized($0))
            })
            let data = try? JSONEncoder().encode(messages)
            return ["MESSAGES": data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"]
        },
        apiKeyField: .init(
            id: "routerplus-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("routerplus-api-keys", "API keys", "https://app.routerplus.com/console/keys")),
        showsAPIDetail: true,
        availability: .configuredKey)
}
