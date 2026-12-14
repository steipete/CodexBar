import Foundation

public enum ReplicateProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .web],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [ReplicateWebFetchStrategy()] })))

    private static let credentials = ProviderCredentialAdapter(tokenAccountSupport: TokenAccountSupport(
        title: "Session tokens",
        subtitle: "Store multiple Replicate Cookie headers.",
        placeholder: "Cookie: …",
        injection: .cookieHeader,
        requiresManualCookieSource: true,
        cookieName: nil))

    package static let cookieField = PluginProviderSpec.SecureField(
        id: "replicate-cookie-header",
        title: "Cookie header",
        subtitle: "Paste the Cookie header from a billing-page request. It must contain sessionid.",
        placeholder: "sessionid=…; csrftoken=…")

    private static let displayName = "Replicate"
    private static let spec = PluginProviderSpec(
        id: .replicate,
        displayName: Self.displayName,
        sessionLabel: "Spend",
        weeklyLabel: "Spend",
        dashboardURL: "https://replicate.com/account/billing",
        color: ProviderColor(hex: 0x000000),
        confetti: [0x000000, 0x525252, 0xFFFFFF],
        noDataMessage: "\(Self.displayName) spend comes from the billing summary page; cost history is not tracked.",
        menuBarMetrics: .automaticOnly,
        presentation: ProviderUsagePresentation(
            costPresenter: { _ in ProviderCostPresentation(showsGenericFallback: false, menuCardStyle: .hidden) }),
        aliases: ["r8"],
        webSource: .init(
            settingsSection: .init(ReplicateProviderSettingsKey.self, cookieSettings: ReplicateProviderSettings.self),
            browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
            browserSupportExemption: { _, _, settings in settings?.replicate?.cookieSource == .manual },
            field: Self.cookieField))
}
