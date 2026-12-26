import Foundation

public enum HetznerProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .hetzner,
        displayName: "Hetzner",
        sessionLabel: "API key limit",
        weeklyLabel: "Usage",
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
        unavailableMessage: "Set a read-only Hetzner project API token in Settings or HETZNER_PROJECT_API_TOKEN.",
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
        presentation: ProviderUsagePresentation(
            identityPresenter: { provider, snapshot in
                let plan = snapshot.loginMethod(for: provider)
                return ProviderIdentityPresentation(badge: plan, plan: plan)
            },
            costPresenter: { _ in
                .init(
                    showsGenericFallback: false,
                    menuCardStyle: .payAsYouGoSpend,
                    replacedDetailRows: ["Spend": ["Est. project invoice (excl. VAT)"]])
            },
            semanticWindowResolver: { ProviderSemanticWindows(session: $0.primary, weekly: nil) },
            menuBarLayoutPrimaryLabel: "API key limit",
            menuBarBalanceDetailLabels: ["Est. project invoice (excl. VAT)"],
            automaticMenuBarShowsBalance: true,
            menuBarWindowResolver: { context in
                context.metric == .automatic ? .resolved(nil) : .unhandled
            },
            menuCard: ProviderMenuCardPresentation(
                providerCostIsRequiredUsage: true,
                primaryDescriptionPlacement: .detail)),
        timeout: 45,
        apiKeyField: .init(
            id: "hetzner-project-api-token",
            title: "Project API token",
            subtitle: "Use a read-only token from your Hetzner project's Security settings.",
            placeholder: "Paste project API token…"),
        availability: .configuredKey)
}
