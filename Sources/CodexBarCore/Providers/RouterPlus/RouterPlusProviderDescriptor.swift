import Foundation

public enum RouterPlusProviderDescriptor {
    static let diagnosticMessages = [
        "Check your RouterPlus API key in the console and try again.",
        "RouterPlus serves this account from another region that CodexBar does not support yet.",
        "RouterPlus refused access. Check the key and account restrictions in the RouterPlus console.",
        "RouterPlus is rate limiting requests. Try again later.",
        "RouterPlus request failed. Try refreshing later.",
        "RouterPlus returned an unrecognized response. Update CodexBar and try again.",
        "RouterPlus did not report an account balance for this key. Use a key from the default workspace.",
        "RouterPlus Pass plan must be pass, plus, or max.",
        "RouterPlus Pass renewal day must be 1–31.",
        "RouterPlus Pass allowance must be a positive USD amount.",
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
        missingCredentialMessage: { _ in
            UsageFormatter.localized("Check your RouterPlus API key in the console and try again.")
        },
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
            id: "routerplus-api-key",
            title: "API key",
            subtitle: "Stored in the CodexBar config file.",
            action: ("routerplus-api-keys", "API keys", "https://app.routerplus.com/console/keys")),
        configFields: [
            .init(
                id: "routerplus-management-key",
                key: "ROUTERPLUS_MANAGEMENT_KEY",
                title: "Management API key",
                subtitle: "Optional read-scope management key for the monthly Pass ledger. " +
                    "Or set ROUTERPLUS_MANAGEMENT_KEY.",
                placeholder: "tm_mk_…",
                kind: .secure),
            .init(
                id: "routerplus-session-cookie",
                key: "ROUTERPLUS_SESSION_COOKIE",
                title: "Console session cookie",
                subtitle: "Optional signed-in RouterPlus console Cookie header for the exact Pass allowance. " +
                    "Or set ROUTERPLUS_SESSION_COOKIE.",
                placeholder: "Cookie: …",
                kind: .secure),
            .init(
                id: "routerplus-pass-plan",
                key: "ROUTERPLUS_PASS_PLAN",
                title: "Pass plan",
                subtitle: "RouterPlus Pass plan: pass, plus, or max. Or set ROUTERPLUS_PASS_PLAN.",
                placeholder: "pass",
                kind: .plain),
            .init(
                id: "routerplus-pass-renewal-day",
                key: "ROUTERPLUS_PASS_RENEWAL_DAY",
                title: "Pass renewal day",
                subtitle: "UTC day of month (1–31) when the Pass renews. Or set ROUTERPLUS_PASS_RENEWAL_DAY.",
                placeholder: "1",
                kind: .plain),
            .init(
                id: "routerplus-pass-allowance",
                key: "ROUTERPLUS_PASS_ALLOWANCE_USD",
                title: "Pass allowance (USD)",
                subtitle: "Optional Pass allowance override in USD. Or set ROUTERPLUS_PASS_ALLOWANCE_USD.",
                placeholder: "125",
                kind: .plain),
        ],
        configNormalizer: { config in
            guard var secrets = config.pluginSecrets else { return }
            func cleaned(_ value: String?) -> String? {
                let value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
                return value?.isEmpty == false ? value : nil
            }
            var modified = false
            let managementKey = "ROUTERPLUS_MANAGEMENT_KEY"
            let cookieKey = "ROUTERPLUS_SESSION_COOKIE"
            let cookieAliases = ["COOKIE_HEADER", "COOKIE", "SESSION_COOKIE", "ROUTERPLUS_COOKIE"]
            if cleaned(secrets[cookieKey]) == nil,
               let alias = cookieAliases.first(where: { cleaned(secrets[$0]) != nil }),
               let cookie = cleaned(secrets[alias])
            {
                secrets[cookieKey] = cookie
                secrets.removeValue(forKey: alias)
                modified = true
            }
            if config.sanitizedAPIKey == nil {
                let preferred = ["ROUTERPLUS_API_KEY", "API_KEY", "TM_API_KEY", "TOKEN"]
                let knownKey = preferred.first { cleaned(secrets[$0]) != nil }
                let fallbackKey = secrets.keys
                    .filter { key in
                        let upper = key.uppercased()
                        if upper == managementKey || upper == cookieKey ||
                            upper.contains("COOKIE") || upper.contains("SESSION")
                        { return false }
                        let value = cleaned(secrets[key]) ?? ""
                        let lower = value.lowercased()
                        return !lower.hasPrefix("cookie:") && !lower.hasPrefix("session=") && !value.contains(";")
                    }
                    .sorted()
                    .first { cleaned(secrets[$0]) != nil }
                if let sourceKey = knownKey ?? fallbackKey, let apiKey = cleaned(secrets[sourceKey]) {
                    config.apiKey = apiKey
                    secrets.removeValue(forKey: sourceKey)
                    modified = true
                }
            }
            if modified {
                config.pluginSecrets = secrets.isEmpty ? nil : secrets
            }
        },
        showsAPIDetail: true,
        availability: .configuredKey)
}
