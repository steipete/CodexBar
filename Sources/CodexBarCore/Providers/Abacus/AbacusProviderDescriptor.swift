import Foundation

#if os(macOS)
import SweetCookieKit
#endif

public enum AbacusProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .web],
            pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                [Self.scriptStrategy(timeout: context.webTimeout)]
            })))

    static let maximumCookieCandidates = 5
    private static let credentials = ProviderCredentialAdapter(tokenAccountSupport: TokenAccountSupport(
        title: "Session tokens",
        subtitle: "Store multiple Abacus AI Cookie headers.",
        placeholder: "Cookie: …",
        injection: .cookieHeader,
        requiresManualCookieSource: true,
        cookieName: nil))

    private static let displayName = "Abacus AI"
    private static let spec = PluginProviderSpec(
        id: .abacus,
        displayName: Self.displayName,
        shortDisplayName: "Abacus",
        sessionLabel: "Credits",
        weeklyLabel: "Weekly",
        sharePlanLabels: ["basic": "Basic", "pro": "Pro", "team": "Team", "enterprise": "Enterprise"],
        cliName: "abacusai",
        usesDetailBackedWindow: true,
        browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
        dashboardURL: "https://apps.abacus.ai/chatllm/admin/compute-points-usage",
        color: ProviderColor(hex: 0x814EE8),
        confetti: [0x814EE8, 0xC64AF9, 0xFFFFFF],
        noDataMessage: "\(Self.displayName) cost summary is not supported.",
        settingsSection: .init(AbacusProviderSettingsKey.self, cookieSettings: AbacusProviderSettings.self),
        presentation: ProviderUsagePresentation(
            semanticWindowResolver: { .init(session: $0.primary, weekly: nil) },
            menuBarLayoutPrimaryLabel: "Credits",
            menuCard: ProviderMenuCardPresentation(usesAbacusPace: true),
            menu: ProviderMenuDescriptorPresentation(
                primaryDescriptionIsDetail: { _ in true },
                showsPrimaryWeeklyPace: true)),
        aliases: ["abacus-ai"])

    static func refreshTimeout(for requestTimeout: TimeInterval) -> TimeInterval {
        min(90, requestTimeout * Double(self.maximumCookieCandidates) + min(requestTimeout, 5))
    }

    static func scriptStrategy(
        timeout: TimeInterval = 15,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) -> ScriptFetchStrategy
    {
        let requestTimeout = min(90, max(1, timeout))
        return ScriptFetchStrategy(
            id: "abacus.js",
            provider: .abacus,
            bundledPlugin: "abacus",
            sourceLabel: "web",
            kind: .web,
            transport: transport,
            timeout: Self.refreshTimeout(for: requestTimeout),
            cookieImport: { context, _, batch in
                #if os(macOS)
                guard batch < 2 else { return nil }
                let browsers = batch == 0 ? [Browser.chrome] :
                    (ProviderBrowserCookieDefaults.defaultImportOrder ?? Browser.defaultImportOrder)
                    .filter { $0 != .chrome }
                guard !browsers.isEmpty else { return nil }
                return AbacusCookieImporter.importSessions(
                    browserDetection: context.browserDetection, preferredBrowsers: browsers)
                    .map { ($0.cookieHeader, $0.sourceLabel) }
                #else
                return nil
                #endif
            },
            resolveValues: { context in
                guard context.settings?.abacus?.cookieSource != .off else { return nil }
                return .init(settings: [
                    "REQUEST_TIMEOUT": String(requestTimeout),
                    "MAX_COOKIE_CANDIDATES": String(Self.maximumCookieCandidates),
                ])
            }, isEnabled: { _ in true })
    }
}
