import Foundation

public enum ApertureProviderDescriptor {
    private static let endpointKey = "APERTURE_BASE_URL"

    public static let descriptor = Self.spec.makeDescriptor()
    public static let spec = PluginProviderSpec(
        id: .aperture,
        displayName: "Tailscale Aperture",
        shortDisplayName: "Aperture",
        sessionLabel: "Quota",
        weeklyLabel: "Usage",
        usesDetailBackedWindow: true,
        dashboardURL: nil,
        color: .init(hex: 0x6366F1),
        confetti: [0x6366F1, 0xA5B4FC],
        noDataMessage: "No cost history data.",
        history: .unavailable,
        burnDownWidgetSelectable: false,
        missingCredentialMessage: { _ in UsageFormatter.localized("Set the Aperture HTTPS URL in Settings.") },
        configValidator: { config in
            guard let host = config.sanitizedEnterpriseHost, Self.validatedEndpoint(host) == nil else { return [] }
            return [CodexBarConfigIssue(
                severity: .error,
                provider: .aperture,
                field: "enterpriseHost",
                code: "invalid_enterprise_host",
                message: "Enter an Aperture HTTPS URL without credentials, a query, or a fragment.")]
        },
        menuBarMetrics: .init(supported: [.automatic, .primary]),
        presentation: ProviderUsagePresentation(
            menuCard: ProviderMenuCardPresentation(
                primaryDescriptionPlacement: .detail,
                hidesPrimaryResetWithoutDate: true)),
        aliases: ["tailscale-aperture"],
        endpoint: .init(
            environmentKey: Self.endpointKey,
            requirement: .required(.validated),
            resolve: { Self.validatedEndpoint($0[Self.endpointKey]) },
            field: .init(
                id: "aperture-base-url",
                title: "Aperture HTTPS URL",
                subtitle: "Connect to Tailscale to fetch Aperture usage.",
                placeholder: nil),
            opensAsDashboard: true),
        requiresAPIKeyForFetch: false,
        showsAPIDetail: true,
        availability: .configuredEndpoint)

    private static func validatedEndpoint(_ raw: String?) -> URL? {
        let value = SettingsValue.cleaned(raw)
        guard let url = ProviderEndpointOverrideValidator().validatedURL(value),
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }
}
