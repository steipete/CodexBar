import Foundation

public enum LumoProviderDescriptor {
    public static let spec = PluginProviderSpec(
        id: .lumo,
        displayName: "Proton Lumo",
        sessionLabel: "Balance",
        weeklyLabel: "Balance",
        balanceOnly: true,
        dashboardURL: "https://lumo.proton.me/docs/api#api-usage",
        color: ProviderColor(hex: 0x6D4AFF),
        confetti: [0x6D4AFF, 0x4A2DC5, 0xEFEBFF],
        noDataMessage: "No cost history data.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        presentation: ProviderUsagePresentation(menuBarBalanceDetailLabels: ["Balance"]),
        aliases: ["proton-lumo", "lumo-code"])

    public static let descriptor = Self.spec.makeDescriptor(
        credentials: ProviderCredentialAdapter(
            environmentProjections: [.cookieHeader("LUMO_COOKIE")],
            authDetector: { environment, _ in
                guard let session = LumoSession.read(environment) else { return [] }
                return [session.clientID == nil ? "web" : "cli"]
            },
            missingCredentialMessage: { _ in Self.signIn }),
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .web],
            // Both routes use direct HTTP. Even setup errors need no browser on Linux.
            hasDirectWebSource: { _ in true },
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [Self.strategy] })))

    private static let signIn = "Use a Lumo Code file login or set LUMO_COOKIE to one AUTH-<UID>=<value> cookie."

    private static let strategy = ScriptFetchStrategy(
        id: "lumo.js",
        provider: .lumo,
        bundledPlugin: "lumo",
        kind: .web,
        transport: UserProviderPluginHTTPClient(maximumResponseBytes: 65536),
        resolveValues: { context in
            guard let session = LumoSession.read(context.env) else { return .init() }
            return .init(
                settings: session.clientID.map { ["CLIENT_ID": $0] } ?? [:],
                secrets: ["UID": session.uid, "TOKEN": session.token])
        },
        isEnabled: { _ in true })
}
