import Foundation

public enum HiggsfieldProviderDescriptor {
    static let signIn = "Run higgsfield auth login and select a workspace with higgsfield workspace set <id>."
    static let diagnosticMessages = [
        Self.signIn,
        "Higgsfield is rate limiting requests. Try again later.",
        "Higgsfield request failed. Try refreshing later.",
        "Higgsfield returned an unrecognized response. Update CodexBar and try again.",
    ]

    public static let spec = PluginProviderSpec(
        id: .higgsfield,
        displayName: "Higgsfield",
        sessionLabel: "Credits",
        weeklyLabel: "Credits",
        balanceOnly: true,
        dashboardURL: "https://higgsfield.ai/me/settings",
        color: .init(hex: 0xC4FF38),
        confetti: [0xC4FF38, 0x161616, 0xFFFFFF],
        progressColorStyle: .label,
        noDataMessage: "No cost history data.",
        settingsSection: .init(HiggsfieldSettingsKey.self, credentialSettings: { context in
            context.config?.higgsfieldCreditCycles ?? [:]
        }),
        history: .unavailable,
        burnDownWidgetSelectable: false,
        presentation: ProviderUsagePresentation(
            rateWindowLabeler: { metadata, snapshot, _ in
                ProviderRateWindowLabels(
                    primary: snapshot.dataConfidence == .estimated ? "Estimated" : metadata.sessionLabel,
                    secondary: metadata.weeklyLabel,
                    tertiary: "",
                    showsTertiary: false)
            },
            menuBarBalanceDetailLabels: ["Balance"]))

    public static let descriptor = Self.spec.makeDescriptor(
        credentials: ProviderCredentialAdapter(
            requiresAPIKeyForAPISource: false,
            tokenResolver: { kind, environment, _ in
                guard kind == .primary, let session = HiggsfieldSession.read(environment) else { return nil }
                return ProviderTokenResolution(token: session.token, source: .authFile)
            },
            authDetector: { environment, _ in HiggsfieldSession.read(environment) == nil ? [] : ["oauth"] },
            missingCredentialMessage: { _ in UsageFormatter.localized(Self.signIn) }),
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .oauth],
            pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                // The app shows the adapter's setup hint. The CLI needs a classified error if the script is skipped.
                context.runtime == .cli ? [Self.strategy, MissingSession()] : [Self.strategy]
            })))

    private struct MissingSession: ProviderFetchStrategy {
        let id = "higgsfield.login"
        let kind = ProviderFetchKind.oauth

        func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
            throw ProviderFetchClassifiedError(
                kind: .missingCredential,
                message: UsageFormatter.localized(HiggsfieldProviderDescriptor.signIn))
        }
    }

    private static let strategy = ScriptFetchStrategy(
        id: "higgsfield.js",
        provider: .higgsfield,
        bundledPlugin: "higgsfield",
        secretKey: "ACCESS_TOKEN",
        sourceLabel: "oauth",
        kind: .oauth,
        resolveValues: { context in
            guard let session = HiggsfieldSession.read(context.env) else { return nil }
            let labels = ["Estimated plan credits", "Extra credits", "Plan credits"]
            let messages = Dictionary(uniqueKeysWithValues: (Self.diagnosticMessages + labels).map {
                ($0, UsageFormatter.localized($0))
            })
            let data = try? JSONEncoder().encode(messages)
            let cycles = context.settings?[HiggsfieldSettingsKey.self]
            let cycle = cycles?[HiggsfieldCreditCycle.workspaceKey(session.workspaceID)]
            var settings = cycle?.scriptSettings() ?? [:]
            settings["WORKSPACE_ID"] = session.workspaceID
            settings["MESSAGES"] = data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            return .init(
                settings: settings,
                secrets: ["ACCESS_TOKEN": session.token])
        },
        isEnabled: { _ in true })
}
