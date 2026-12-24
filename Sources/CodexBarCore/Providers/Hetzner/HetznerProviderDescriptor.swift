import Foundation

public enum HetznerProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .hetzner,
        displayName: "Hetzner",
        sessionLabel: "Spend",
        weeklyLabel: "Spend",
        dashboardURL: "https://console.hetzner.com/",
        color: .init(hex: 0xD50C2D),
        confetti: [0xD50C2D, 0xFF687E],
        noDataMessage: "Hetzner reports current-month spending for listed inference tokens.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        environmentKey: "HETZNER_PROJECT_API_TOKEN",
        missingCredentialMessage: { _ in
            "Set a read-only Hetzner project API token in Settings or HETZNER_PROJECT_API_TOKEN."
        },
        menuBarMetrics: .automaticOnly,
        presentation: ProviderUsagePresentation(
            costPresenter: { _ in
                .init(
                    showsGenericFallback: false,
                    menuCardStyle: .payAsYouGoSpend,
                    replacedDetailRows: ["Spend": ["This month (UTC, excl. VAT)"]])
            },
            menuCard: ProviderMenuCardPresentation(providerCostIsRequiredUsage: true)),
        apiKeyField: .init(
            id: "hetzner-project-api-token",
            title: "Project API token",
            subtitle: "Use a read-only token from your Hetzner project's Security settings.",
            placeholder: "Paste project API token…"))
}
