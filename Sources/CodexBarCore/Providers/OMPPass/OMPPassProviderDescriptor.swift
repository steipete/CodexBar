import Foundation

public enum OMPPassProviderDescriptor {
    static let diagnosticMessages = [
        "Check your API key in Settings.",
        "No active OMP Pass on this account.",
        "OMP Pass is rate limiting requests. Try again later.",
        "OMP Pass request failed. Try refreshing later.",
        "OMP Pass returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .omppass,
        displayName: "OMP Pass",
        sessionLabel: "5-hour",
        weeklyLabel: "Weekly",
        dashboardURL: "https://cloud.stencil.so/",
        color: .init(hex: 0xF97316),
        confetti: [0xF97316, 0xFAFAFA, 0x0D0D0D],
        noDataMessage: "No cost history data.",
        environmentKey: "STENCIL_API_KEY",
        missingCredentialMessage: { _ in UsageFormatter.localized("Check your API key in Settings.") },
        tokenAccountSupport: TokenAccountSupport(
            title: "API keys",
            subtitle: "Store multiple OMP Pass API keys.",
            placeholder: "Paste API key…",
            injection: .environment(key: "STENCIL_API_KEY"),
            requiresManualCookieSource: false,
            cookieName: nil),
        presentation: ProviderUsagePresentation(primaryBindingQuotaLanes: [.secondary]),
        aliases: ["omp-pass", "stencil"],
        scriptSettings: { _ in
            let messages = Dictionary(uniqueKeysWithValues: Self.diagnosticMessages.map {
                ($0, UsageFormatter.localized($0))
            })
            let data = try? JSONEncoder().encode(messages)
            return ["MESSAGES": data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"]
        },
        apiKeyField: .init(
            id: "omppass-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("omppass-api-keys", "API keys", "https://cloud.stencil.so/")),
        showsAPIDetail: true,
        availability: .configuredKeyOrAccount,
        observesTokenAccounts: true)
}
