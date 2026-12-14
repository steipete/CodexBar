import Foundation

public enum WindsurfProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .windsurf,
            settingsSection: .init(
                WindsurfProviderSettingsKey.self,
                cookieSettings: { settings in
                    CookieProviderSettings(
                        cookieSource: settings.cookieSource,
                        manualCookieHeader: settings.manualCookieHeader)
                },
                credentialSettings: { context in
                    let cookies = context.cookieSettings(for: .windsurf)
                    return WindsurfProviderSettings(
                        usageDataSource: context.config?.source
                            .flatMap { WindsurfUsageDataSource(rawValue: $0.rawValue) }
                            ?? .auto,
                        cookieSource: cookies.cookieSource,
                        manualCookieHeader: cookies.manualCookieHeader)
                }),
            metadata: ProviderMetadata(
                id: .windsurf,
                displayName: "Windsurf",
                sessionLabel: "Daily",
                weeklyLabel: "Weekly",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show Windsurf usage",
                cliName: "windsurf",
                defaultEnabled: false,
                widgetSelectable: false,
                sharePlanLabels: [
                    "free": "Free", "pro": "Pro", "team": "Teams", "teams": "Teams",
                    "enterprise": "Enterprise", "ultimate": "Ultimate",
                ],
                dashboardURL: "https://windsurf.com/subscription/usage",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .windsurf),
                iconResourceName: "ProviderIcon-windsurf",
                color: ProviderColor(red: 52 / 255, green: 232 / 255, blue: 187 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x000000),
                    ProviderColor(hex: 0x09B6A2),
                    ProviderColor(hex: 0x34E8BB),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "Windsurf cost summary is not supported." }),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web, .cli],
                pipeline: ProviderFetchPipeline(resolveStrategies: { _ in
                    [WindsurfWebFetchStrategy(), WindsurfLocalFetchStrategy()]
                })),
            cli: ProviderCLIConfig(
                name: "windsurf",
                versionDetector: nil))
    }
}

struct WindsurfWebFetchStrategy: ProviderFetchStrategy {
    let id: String = "windsurf.web"
    let kind: ProviderFetchKind = .web

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode.usesWeb && context.settings?.windsurf?.cookieSource != .off
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        #if os(macOS)
        let settings = context.settings?.windsurf
        let usage = try await WindsurfWebFetcher.fetchUsage(
            browserDetection: context.browserDetection,
            cookieSource: settings?.cookieSource ?? .auto,
            manualSessionInput: settings?.manualCookieHeader,
            timeout: context.webTimeout,
            logger: context.verbose ? { print($0) } : nil)
        return self.makeResult(usage: usage, sourceLabel: "windsurf-web")
        #else
        throw WindsurfStatusProbeError.notSupported
        #endif
    }

    func shouldFallback(on _: Error, context: ProviderFetchContext) -> Bool {
        context.sourceMode == .auto
    }
}

struct WindsurfLocalFetchStrategy: ProviderFetchStrategy {
    let id: String = "windsurf.local"
    let kind: ProviderFetchKind = .localProbe

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        context.sourceMode != .web
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        try self.makeResult(usage: WindsurfStatusProbe().fetch().toUsageSnapshot(), sourceLabel: "local")
    }
}
