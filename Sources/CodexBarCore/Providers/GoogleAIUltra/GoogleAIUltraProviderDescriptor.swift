import Foundation

public enum GoogleAIUltraProviderDescriptor {
    public static let guideURL = "https://aistudio.google.com/docs/google-ai-plan-in-other-apps"
    static let accountEmailSettingKey = "ACCOUNT_EMAIL"
    static let tokenSourceSettingKey = "TOKEN_SOURCE"

    public static let descriptor = Self.spec.makeDescriptor(
        credentials: Self.credentials,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .api],
            pipeline: ProviderFetchPipeline(resolveStrategies: { context in
                // The app shows the adapter's setup hint. The CLI needs a classified error when no sign-in exists.
                context.runtime == .cli
                    ? [GoogleAIUltraAPIFetchStrategy(), MissingSignIn()]
                    : [GoogleAIUltraAPIFetchStrategy()]
            })))

    private struct MissingSignIn: ProviderFetchStrategy {
        let id = "googleaiultra.login"
        let kind = ProviderFetchKind.apiToken

        func fetch(_: ProviderFetchContext) async throws -> ProviderFetchResult {
            throw ProviderFetchClassifiedError(
                kind: .missingCredential,
                message: GoogleAIUltraUsageError.missingCredentials.errorDescription ?? "")
        }
    }

    private static let credentials = ProviderCredentialAdapter(
        supportsAPIKeyOverride: false,
        requiresAPIKeyForAPISource: false,
        tokenResolver: { kind, environment, _ in
            guard kind == .primary,
                  let credential = GoogleAIUltraSettingsReader.credential(environment: environment)
            else {
                return nil
            }
            let source: ProviderTokenSource = credential.source == .environment ? .environment : .authFile
            return ProviderTokenResolution(token: credential.token, source: source)
        },
        authDetector: { environment, _ in
            // An expired access token still counts, so the card can say how to renew it.
            GoogleAIUltraSettingsReader.isSignedIn(environment: environment) ? ["api"] : []
        },
        missingCredentialMessage: { environment in
            GoogleAIUltraSettingsReader.unavailableMessage(environment: environment)
        })

    public static let spec = PluginProviderSpec(
        id: .googleaiultra,
        displayName: "Google AI Ultra",
        shortDisplayName: "AI Ultra",
        sessionLabel: "Monthly allowance",
        weeklyLabel: "Monthly allowance",
        dashboardURL: Self.guideURL,
        color: ProviderColor(hex: 0x4285F4),
        confetti: [0x4285F4, 0xEA4335, 0xFBBC04],
        noDataMessage: "Google AI Ultra cost summary is not available.",
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
        aliases: ["google-ai-ultra", "ai-ultra"])
}

struct GoogleAIUltraAPIFetchStrategy: ProviderFetchStrategy {
    let id = "googleaiultra.api"
    let kind: ProviderFetchKind = .apiToken
    private let transport: any ProviderHTTPTransport

    init(transport: any ProviderHTTPTransport = ProviderHTTPClient.shared) {
        self.transport = transport
    }

    /// Available whenever some sign-in exists, even an expired one, so the fetch surfaces the specific expiry
    /// error instead of a bare "unavailable".
    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        do {
            _ = try GoogleAIUltraSettingsReader.resolveCredential(environment: context.env)
            return true
        } catch GoogleAIUltraUsageError.missingCredentials {
            return false
        } catch {
            return true
        }
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        // Hermes owns sign-in and renewal, and CodexBar never starts it. The plugin owns the one usage request
        // and its projection.
        let credential = try GoogleAIUltraSettingsReader.resolveCredential(environment: context.env)
        let strategy = ScriptFetchStrategy(
            id: "googleaiultra.js",
            provider: .googleaiultra,
            bundledPlugin: "googleaiultra",
            secretKey: GoogleAIUltraSettingsReader.accessTokenEnvironmentKey,
            sourceLabel: "api",
            transport: self.transport,
            resolveValues: { _ in
                ScriptFetchStrategy.Values(
                    settings: [
                        GoogleAIUltraProviderDescriptor.accountEmailSettingKey: credential.email ?? "",
                        GoogleAIUltraProviderDescriptor.tokenSourceSettingKey: credential.source.label,
                    ],
                    secrets: [GoogleAIUltraSettingsReader.accessTokenEnvironmentKey: credential.token])
            },
            isEnabled: { _ in true })
        let result = try await strategy.fetch(context)
        let trace = "credential=\(credential.source.label)"
        if context.verbose, context.runtime != .cli {
            // The app presents diagnostics as warnings. Successful connection traces belong in the log.
            CodexBarLog.logger(LogCategories.provider(.googleaiultra)).verbose(trace)
        }
        return self.makeResult(
            usage: result.usage,
            sourceLabel: "api",
            diagnostic: context.runtime == .cli && context.verbose ? trace : nil)
    }

    func shouldFallback(on _: Error, context _: ProviderFetchContext) -> Bool {
        false
    }
}
