import Foundation

public enum LumoProviderDescriptor {
    public static let descriptor = ProviderDescriptor(
        id: .lumo,
        credentials: Self.credentials,
        metadata: ProviderMetadata(
            id: .lumo,
            displayName: "Proton Lumo",
            sessionLabel: "Balance",
            weeklyLabel: "Balance",
            opusLabel: nil,
            supportsOpus: false,
            supportsCredits: false,
            creditsHint: "",
            toggleTitle: "Show Proton Lumo balance",
            cliName: "lumo",
            defaultEnabled: false,
            widgetSelectable: false,
            burnDownWidgetSelectable: false,
            isPrimaryProvider: false,
            usesAccountFallback: false,
            balanceOnly: true,
            browserCookieOrder: nil,
            dashboardURL: "https://lumo.proton.me/docs/api#api-usage",
            statusPageURL: nil),
        branding: ProviderBranding(
            iconStyle: .init(provider: .lumo),
            iconResourceName: "ProviderIcon-lumo",
            color: ProviderColor(hex: 0x6D4AFF),
            confettiPalette: [
                ProviderColor(hex: 0x6D4AFF),
                ProviderColor(hex: 0x4A2DC5),
                ProviderColor(hex: 0xEFEBFF),
            ]),
        tokenCost: ProviderTokenCostConfig(
            supportsTokenCost: false,
            noDataMessage: { "Proton Lumo cost summary is not available." }),
        presentation: ProviderUsagePresentation(menuBarBalanceDetailLabels: ["Balance"]),
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .web],
            // Lumo reads a copied Lumo Code login or a manual cookie over plain HTTP, never a browser.
            hasDirectWebSource: { _ in true },
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [LumoFetchStrategy()] })),
        cli: ProviderCLIConfig(name: "lumo", aliases: ["proton-lumo", "lumo-code"], versionDetector: nil))

    /// Projects the configured manual cookie into `LUMO_COOKIE`. The Lumo Code file login is read at fetch time.
    private static let credentials = ProviderCredentialAdapter(
        environmentProjections: [.cookieHeader(LumoSession.cookieEnvironmentKey)],
        authDetector: { environment, _ in
            guard let session = try? LumoSession.resolve(environment: environment) else { return [] }
            switch session.source {
            case .cli: return ["cli"]
            case .cookie: return ["cookie"]
            }
        },
        missingCredentialMessage: { _ in LumoUsageError.signIn })
}

struct LumoFetchStrategy: ProviderFetchStrategy {
    let id = "lumo.session"
    let kind = ProviderFetchKind.web
    var transport: any ProviderHTTPTransport = ProviderHTTPClient.shared

    // Always available so a missing or invalid login reports the setup guidance instead of a generic error.

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        do {
            let session = try LumoSession.resolve(environment: context.env)
            let usage = try await LumoUsageFetcher(transport: self.transport).fetch(session: session)
            let label = if case .cli = session.source { "Lumo Code" } else { "cookie" }
            return self.makeResult(usage: usage, sourceLabel: label)
        } catch let error as LumoUsageError {
            throw error.classified
        }
    }
}
