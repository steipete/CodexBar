import Foundation

public enum LongCatProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()
    private static let credentials = ProviderCredentialAdapter(environmentProjections: [
        .cookieHeader(LongCatSettingsReader.cookieHeaderKey, onlyWhenManual: true),
    ], authDetector: { environment, settings in
        Self.cookieSettings(environment, settings?.longcat).manualCookieHeader == nil ? [] : ["web"]
    })

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .longcat,
            settingsSection: .init(LongCatProviderSettingsKey.self, cookieSettings: LongCatProviderSettings.self),
            credentials: self.credentials,
            metadata: ProviderMetadata(
                id: .longcat,
                displayName: "LongCat",
                sessionLabel: "Quota",
                weeklyLabel: "Fuel Pack",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "",
                toggleTitle: "Show LongCat usage",
                cliName: "longcat",
                defaultEnabled: false,
                widgetSelectable: false,
                isPrimaryProvider: false,
                usesAccountFallback: false,
                usesDetailBackedWindow: true,
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://longcat.chat/platform/",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .longcat),
                iconResourceName: "ProviderIcon-longcat",
                color: ProviderColor(hex: 0x29E154),
                confettiPalette: [
                    ProviderColor(hex: 0x29E154),
                    ProviderColor(hex: 0x111111),
                    ProviderColor(hex: 0xFFFFFF),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: false,
                noDataMessage: { "LongCat cost summary is not supported." }),
            presentation: ProviderUsagePresentation(
                menuCard: ProviderMenuCardPresentation(
                    showsPrimaryBalanceDescription: true,
                    showsSecondaryBalanceDescription: true,
                    hidesPrimaryResetWithoutDate: true)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .web],
                hasDirectWebSource: { Self.cookieSettings($0).manualCookieHeader != nil },
                pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [Self.webStrategy()] })),
            cli: ProviderCLIConfig(
                name: "longcat",
                aliases: ["long-cat", "lc"],
                versionDetector: nil,
                allowsBrowserCookieImport: {
                    // Read the bundled policy only on explicit cookie refresh, never during registration.
                    guard let plugin = try? ProviderPluginRuntime(bundledPlugin: "longcat") else { return false }
                    return plugin.manifest.cookiePolicy?.allowsImportAttempt(runtime: .cli, interaction: .userInitiated)
                        ?? false
                }))
    }
}

extension LongCatProviderDescriptor {
    static func webStrategy(transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) -> ScriptFetchStrategy {
        ScriptFetchStrategy(
            id: "longcat.web",
            provider: .longcat,
            bundledPlugin: "longcat",
            sourceLabel: "web",
            kind: .web,
            transport: transport,
            cookieSettings: self.cookieSettings,
            resolveValues: { _ in .init() },
            isEnabled: { _ in true })
    }

    static func cookieSettings(_ context: ProviderFetchContext) -> ProviderSettingsSnapshot.CookieProviderSettings {
        self.cookieSettings(context.env, context.settings?.longcat)
    }

    private static func cookieSettings(
        _ environment: [String: String],
        _ settings: LongCatProviderSettings?) -> CookieProviderSettings
    {
        let source = settings?.cookieSource ?? .auto
        guard source != .off else { return .init(cookieSource: .off, manualCookieHeader: nil) }
        let manual = source == .manual ? settings?.manualCookieHeader : nil
        let raw = manual?.isEmpty == false ? manual : LongCatSettingsReader.cookieHeader(environment: environment)
        if let header = CookieHeaderNormalizer.normalize(raw), header.contains("=") {
            return .init(cookieSource: .manual, manualCookieHeader: header)
        }
        return .init(cookieSource: source, manualCookieHeader: nil)
    }
}
