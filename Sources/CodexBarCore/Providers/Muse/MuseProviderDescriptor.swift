import Foundation

public enum MuseProviderDescriptor {
    public static let descriptor: ProviderDescriptor = Self.makeDescriptor()

    /// Both quota sources use the Muse CLI login. Detection never executes a command or asks for a secret.
    private static let credentials = ProviderCredentialAdapter(
        requiresAPIKeyForAPISource: false,
        authDetector: { environment, _ in
            MuseCredentials.hasLogin(environment: environment) ? ["oauth"] : []
        },
        missingCredentialMessage: { _ in
            "Muse Code login not found. Run `muse login`, then refresh CodexBar."
        })

    /// Keep the subscription details and menu bars in sync when Muse specifies a custom period.
    static func windowLabel(minutes: Int) -> String {
        switch minutes {
        case 300: "5 hours"
        case 10080: "Weekly"
        case _ where minutes.isMultiple(of: 1440): "\(minutes / 1440)d"
        case _ where minutes.isMultiple(of: 60): "\(minutes / 60)h"
        default: "\(minutes)m"
        }
    }

    static func makeDescriptor() -> ProviderDescriptor {
        ProviderDescriptor(
            id: .muse,
            settingsSection: .init(
                MuseProviderSettingsKey.self,
                cookieSettings: { settings in
                    .init(cookieSource: settings.cookieSource, manualCookieHeader: settings.manualCookieHeader)
                },
                credentialSettings: { context in
                    // Browser sessions are opt-in for Muse: without an explicit source or pasted header, stay Off.
                    let header = context.config?.sanitizedCookieHeader
                    return MuseProviderSettings(
                        cookieSource: context.config?.cookieSource ?? (header == nil ? .off : .manual),
                        manualCookieHeader: header,
                        webTeamID: context.config?.sanitizedWorkspaceID)
                }),
            credentials: self.credentials,
            // `workspaceID` holds the user-selected dev.meta.ai team for the browser-team quota.
            config: ProviderConfigCapabilities(workspaceIDValidationOrder: 8),
            metadata: ProviderMetadata(
                id: .muse,
                displayName: "Muse Code",
                sessionLabel: "5 hours",
                weeklyLabel: "Weekly",
                opusLabel: nil,
                supportsOpus: false,
                supportsCredits: false,
                creditsHint: "Muse Code subscription 5-hour and weekly windows.",
                toggleTitle: "Show Muse Code usage",
                cliName: "muse",
                defaultEnabled: false,
                widgetSelectable: false,
                browserCookieOrder: ProviderBrowserCookieDefaults.defaultImportOrder,
                dashboardURL: "https://dev.meta.ai",
                subscriptionDashboardURL: "https://dev.meta.ai",
                statusPageURL: nil),
            branding: ProviderBranding(
                iconStyle: .init(provider: .muse),
                iconResourceName: "ProviderIcon-muse",
                color: ProviderColor(red: 6 / 255, green: 104 / 255, blue: 225 / 255),
                confettiPalette: [
                    ProviderColor(hex: 0x0668E1),
                    ProviderColor(hex: 0x8B5CF6),
                    ProviderColor(hex: 0xFFFFFF),
                ]),
            tokenCost: ProviderTokenCostConfig(
                supportsTokenCost: true,
                noDataMessage: { "No readable Muse session token history found." },
                menuHintLines: [.estimate],
                supportsTokenSnapshot: true,
                showsHintInProviderDetails: true,
                chartEstimateDisclaimer: .estimate,
                presentation: .costWhenAvailable),
            // Muse CLI reports a tier but no account. The previous OAuth login may belong to someone else.
            history: .init(alwaysTracksPlanUtilization: false, requiresSnapshotIdentity: true),
            presentation: ProviderUsagePresentation(
                rateWindowLabeler: { metadata, snapshot, _ in
                    ProviderRateWindowLabels(
                        primary: snapshot.primary?.windowMinutes.map(Self.windowLabel) ?? metadata.sessionLabel,
                        secondary: snapshot.secondary?.windowMinutes.map(Self.windowLabel) ?? metadata.weeklyLabel,
                        tertiary: metadata.opusLabel ?? "Sonnet",
                        showsTertiary: metadata.supportsOpus)
                },
                menuCard: ProviderMenuCardPresentation(supportsInlineTokenCostDashboard: true)),
            fetchPlan: ProviderFetchPlan(
                sourceModes: [.auto, .cli, .oauth],
                pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                    switch context.sourceMode {
                    case .auto:
                        [MuseOAuthFetchStrategy(), MuseCLIFetchStrategy()]
                    case .cli:
                        [MuseCLIFetchStrategy()]
                    case .oauth:
                        [MuseOAuthFetchStrategy()]
                    default:
                        []
                    }
                })),
            cli: ProviderCLIConfig(
                name: "muse",
                aliases: ["muse-code"],
                versionDetector: nil,
                supportsCostCommand: true))
    }
}

struct MuseOAuthFetchStrategy: ProviderFetchStrategy {
    let id: String = "muse.oauth"
    let kind: ProviderFetchKind = .oauth

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        MuseCredentials.hasLogin(environment: context.env)
    }

    /// Keep working OAuth and browser-team lookups on their original path. Muse may rewrite its
    /// login even for an empty allowance, so only consult the CLI when CodexBar's own grant is gone.
    /// Muse reads the same Keychain: while that is locked, starting it in the background could show an unlock dialog.
    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto, let error = error as? MuseUsageError else { return false }
        switch error {
        case .keychainAccessNotGranted, .missingCredentials: return true
        case .keychainUnavailable, .keychainAccessDisabled, .invalidCredentials, .parseFailed: return false
        }
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        // Only the app’s explicit OAuth mode can request a grant on a manual refresh.
        let token = try MuseCredentials.accessToken(
            environment: context.env, allowKeychainPrompt: context.sourceMode == .oauth)
        // The key request (15 s) and the bounded dev.meta.ai fallback (5 × 8 s) fit one 60 s deadline.
        let runtime = try ProviderPluginRuntime(bundledPlugin: "muse", timeout: 60)
        let cookies = ProviderPluginCookieBroker(
            provider: .muse, domains: runtime.manifest.cookieDomains, context: context)
        // Reading the browser session is opt-in: an unconfigured Muse provider keeps its CLI-token-only behavior.
        let settings = context.settings?[MuseProviderSettingsKey.self]
        let cookieSource = settings?.cookieSource ?? .off
        let result = try await runtime.fetchResult(
            settings: settings?.webTeamID.map { ["MUSE_WEB_TEAM_ID": $0] } ?? [:],
            secrets: ["MUSE_DEVICE_TOKEN": token],
            sourceMode: context.sourceMode,
            cookieSource: cookieSource,
            cookieInvalidator: { cookies.rejectCookie(domain: $0) },
            cookieSessionResolver: { try cookies.nextSession(domain: $0, cachedOnly: $1) },
            cookieSessionInvalidator: { cookies.rejectCookie(domain: $0, id: $1) },
            cookieResolver: { _, domain in try cookies.cookieHeader(domain: domain) })
        return self.makeResult(usage: result.usage, sourceLabel: result.sourceLabel ?? "oauth")
    }
}
