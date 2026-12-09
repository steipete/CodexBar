import Foundation

public enum NousProviderDescriptor {
    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [NousAPIFetchStrategy()] })))

    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: false,
        requiresAPIKeyForAPISource: false,
        tokenResolver: { kind, environment, _ in
            guard kind == .primary, let credential = NousSettingsReader.credential(environment: environment) else {
                return nil
            }
            let source: ProviderTokenSource = credential.source == .environment ? .environment : .authFile
            return ProviderTokenResolution(token: credential.token, source: source)
        },
        authDetector: { environment, _ in
            NousSettingsReader.credential(environment: environment) == nil ? [] : ["api"]
        },
        missingCredentialMessage: { environment in
            NousSettingsReader.unavailableMessage(environment: environment)
        })

    public static let spec = PluginProviderSpec(
        id: .nous,
        displayName: "Nous Portal",
        shortDisplayName: "Nous",
        sessionLabel: "Daily",
        weeklyLabel: "Weekly",
        opusLabel: "Monthly",
        dashboardURL: "https://portal.nousresearch.com/usage",
        subscriptionDashboardURL: "https://portal.nousresearch.com/manage-subscription",
        color: ProviderColor(hex: 0xD6A55C),
        confetti: [0xD6A55C, 0x1C1B1A, 0xF3EADB],
        noDataMessage: "Nous Portal cost summary is not available.",
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary, .secondary, .tertiary]),
        presentation: ProviderUsagePresentation(
            rateWindowLabeler: { metadata, snapshot, _ in
                // Accounts without usage windows still get one legacy monthly-credit meter with no window length.
                let legacyCredits = snapshot.primary != nil && snapshot.primary?.windowMinutes == nil
                return ProviderRateWindowLabels(
                    primary: legacyCredits ? "Monthly credits" : metadata.sessionLabel,
                    secondary: metadata.weeklyLabel,
                    tertiary: metadata.opusLabel ?? "Monthly",
                    showsTertiary: metadata.supportsOpus)
            },
            extraRateWindowSelector: { $0.extraRateWindows ?? [] },
            semanticWindowResolver: { ProviderSemanticWindows(session: $0.primary, weekly: $0.secondary) },
            menuBarBalanceDetailLabels: ["Total usable", "Top-up credits"],
            // A full weekly or monthly window stops paid models even while today's window has room.
            primaryBindingQuotaLanes: [.secondary, .tertiary],
            planRow: ProviderPlanRowPresentation(label: "Plan")),
        aliases: ["nous-portal", "hermes"])
}

struct NousAPIFetchStrategy: ProviderFetchStrategy {
    let id = "nous.api"
    let kind: ProviderFetchKind = .apiToken
    private let transport: any ProviderHTTPTransport

    init(transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) {
        self.transport = transport
    }

    /// Available whenever some Nous credential exists, even an expired one, so the fetch surfaces the specific
    /// expiry or trust error instead of a bare "unavailable".
    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        do {
            _ = try NousSettingsReader.resolveCredential(environment: context.env)
            return true
        } catch NousUsageError.missingCredentials {
            return false
        } catch {
            return true
        }
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        // Hermes owns credential discovery and renewal; the plugin owns HTTP and billing projection.
        let credential = try NousSettingsReader.resolveCredential(environment: context.env)
        let strategy = ScriptFetchStrategy(
            id: "nous.js",
            provider: .nous,
            bundledPlugin: "nous",
            secretKey: NousSettingsReader.accessTokenEnvironmentKey,
            sourceLabel: "api",
            transport: self.transport,
            resolveValues: { _ in
                ScriptFetchStrategy.Values(
                    settings: ["PORTAL_URL": credential.portalBaseURL.absoluteString],
                    secrets: [NousSettingsReader.accessTokenEnvironmentKey: credential.token])
            },
            isEnabled: { _ in true })
        let result = try await strategy.fetch(context)
        let trace = "portal=\(credential.portalBaseURL.host ?? "?") credential=\(credential.source.label)"
        let diagnostic: String?
        if let rejected = credential.rejectedPortalHost {
            diagnostic = "\(trace) rejectedStoredHost=\(rejected)"
        } else if context.runtime == .cli, context.verbose {
            diagnostic = trace
        } else {
            // The app presents diagnostics as warnings. Successful connection traces belong in the log.
            diagnostic = nil
            if context.verbose {
                CodexBarLog.logger(LogCategories.provider(.nous)).verbose(trace)
            }
        }
        return self.makeResult(
            usage: result.usage,
            sourceLabel: "api",
            diagnostic: diagnostic)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}
