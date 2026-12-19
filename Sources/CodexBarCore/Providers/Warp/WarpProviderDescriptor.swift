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
                // Warp consumes monthly credits first, then available add-on credits.
                let windows = [context.snapshot.primary, context.snapshot.secondary].compactMap(\.self)
                return .resolved(windows.first { $0.remainingPercent > 0 } ?? windows.first)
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
