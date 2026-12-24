import Foundation

public enum KiroProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .kiro,
            metadata: ProviderMetadata(
                id: .kiro,
                displayName: "Kiro",
                sessionLabel: "Credits",
                weeklyLabel: "Bonus",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Kiro usage",
                cliName: "kiro",
                defaultEnabled: false,
                widgetSelectable: true,
                debugLogUnavailableMessage: "Kiro debug log not yet implemented",
                dashboardURL: "https://app.kiro.dev/account/usage",
                statusPageURL: nil,
                statusLinkURL: "https://health.aws.amazon.com/health/status"),
            branding: ProviderBranding(
                iconStyle: .init(provider: .kiro),
                iconResourceName: "ProviderIcon-kiro",
                color: ProviderColor(hex: 0x9046FF),
                confettiPalette: [
                    ProviderColor(hex: 0x9046FF),
                    ProviderColor(hex: 0xCAA9FF),
                    ProviderColor(hex: 0x2B2B2B),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Kiro cost summary is not supported." }),
            pace: .calendarMonthResetWindow,
            presentation: ProviderUsagePresentation(
                identityPresenter: { provider, snapshot in
                    // Kiro's login method is how the user signed in. Its plan is already a detail row.
                    let auth = snapshot.loginMethod(for: provider).map {
                        ProviderIdentityPresentation.Detail(label: "Auth", value: $0)
                    }
                    return ProviderIdentityPresentation(
                        badge: snapshot.detailRow(label: "Plan")?.value,
                        plan: nil,
                        details: [auth].compactMap(\.self))
                },
                menuBarWindowResolver: { context in
                    guard context.metric == .automatic else { return .unhandled }
                    return .resolved(
                        ProviderUsagePresentation.exhausted(context.snapshot.primary, context.snapshot.secondary)
                            ?? context.snapshot.primary ?? context.snapshot.secondary)
                },
                menuCard: ProviderMenuCardPresentation(primaryDetailKind: .kiroCredits)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli],
                unavailableMessage: "Kiro usage requires the Kiro CLI. " +
                    "Install it from https://kiro.dev/docs/cli/ and run 'kiro-cli login' first.",
                pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [KiroCLIFetchStrategy()] })),
            cli: ProviderCLIConfig(
                name: "kiro",
                aliases: ["kiro-cli"],
                versionDetector: { _ in KiroStatusProbe.detectVersion() }))
    }
}

struct KiroCLIFetchStrategy: ProviderFetchStrategy {
    let id: String = "kiro.cli"
    let kind: ProviderFetchKind = .cli

    private let checkConnectivity: @Sendable () async throws -> Void
    private let makeProbe: @Sendable () -> KiroStatusProbe

    init(
        checkConnectivity: @escaping @Sendable () async throws -> Void = {
            try await KiroUsageLimitsAPI.ensureReachable()
        },
        makeProbe: @escaping @Sendable () -> KiroStatusProbe = { KiroStatusProbe() })
    {
        self.checkConnectivity = checkConnectivity
        self.makeProbe = makeProbe
    }

    func isAvailable(_: ProviderFetchContext) async -> Bool {
        TTYCommandRunner.which("kiro-cli") != nil
    }

    func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
        if ProviderInteractionContext.current == .background {
            try await self.checkConnectivity()
        }
        let snap = try await self.makeProbe().fetch()
        return self.makeResult(
            usage: snap.toUsageSnapshot(),
            sourceLabel: "cli")
    }
}
