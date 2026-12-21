import Foundation

public enum WarpProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: .apiToken(
            strategyID: "warp.api",
            resolveToken: { ProviderTokenResolver.token(for: .warp, environment: $0) },
            missingCredentialsError: { WarpUsageError.missingCredentials },
            loadUsage: { apiKey, _ in
                try await WarpUsageFetcher.fetchUsage(apiKey: apiKey).toUsageSnapshot()
            }))

    /// Consume monthly credits before add-ons. Keep monthly as the headline when both are empty.
    public static func usesAddOnCredits(monthly: Double?, addOn: Double?) -> Bool {
        guard let monthly else { return addOn != nil }
        return monthly <= 0 && (addOn ?? 0) > 0
    }

    private static let credentials = ProviderCredentialAdapter.apiKey(
        environmentKey: WarpSettingsReader.apiKeyEnvironmentKeys[0],
        resolve: WarpSettingsReader.apiKey)

    private static let displayName = "Warp"
    private static let spec = PluginProviderSpec(
        id: .warp,
        displayName: Self.displayName,
        sessionLabel: "Credits",
        weeklyLabel: "Add-on credits",
        usesDetailBackedWindow: true,
        dashboardURL: "https://docs.warp.dev/reference/cli/api-keys",
        color: ProviderColor(hex: 0x938BB4),
        confetti: [0xC7AEFF, 0x1C1A26, 0xFFFFFF],
        noDataMessage: "\(Self.displayName) cost summary is not available.",
        widgetSelectable: true,
        presentation: ProviderUsagePresentation(
            iconDecorations: [.warp],
            treatsExhaustedSecondaryIconWindowAsMissing: true,
            semanticWindowResolver: { snapshot in
                ProviderSemanticWindows(session: snapshot.primary, weekly: snapshot.secondary)
            },
            menuBarLayoutSecondaryLabel: "Add-on credits",
            automaticSelectionPrioritizesExhaustedWindow: false,
            switcherUsesAutomaticMenuBarWindow: true,
            menuBarWindowResolver: { context in
                guard context.metric == .automatic else { return .unhandled }
                let snapshot = context.snapshot
                let useAddOn = Self.usesAddOnCredits(
                    monthly: snapshot.primary?.remainingPercent,
                    addOn: snapshot.secondary?.remainingPercent)
                return .resolved(useAddOn ? snapshot.secondary : snapshot.primary)
            },
            menuCard: ProviderMenuCardPresentation(
                showsPrimaryBalanceDescription: true,
                showsSecondaryBalanceDescription: true,
                hidesPrimaryResetWithoutDate: true),
            menu: ProviderMenuDescriptorPresentation(
                primaryDescriptionIsDetail: { _ in true },
                secondaryDescriptionMode: .resetOverride)),
        aliases: ["warp-ai", "warp-terminal"])
}
