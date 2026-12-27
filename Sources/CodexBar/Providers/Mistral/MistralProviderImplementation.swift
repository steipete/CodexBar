import CodexBarCore
import Foundation

struct MistralProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .mistral

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { context in
            context.store.sourceLabel(for: context.provider)
        }
    }

    @MainActor
    func sourceMode(context: ProviderSourceModeContext) -> ProviderSourceMode {
        switch context.settings.providerConfig(for: context.provider)?.source ?? .auto {
        case .api: .api
        case .web: .web
        default: .auto
        }
    }

    @MainActor
    func defaultSourceLabel(context: ProviderSourceLabelContext) -> String? {
        context.settings.providerConfig(for: context.provider)?.source == .api ? "api" : "web"
    }

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        guard support.requiresManualCookieSource else { return true }
        if !context.settings.tokenAccounts(for: context.provider).isEmpty { return true }
        return context.settings.mistralCookieSource == .manual
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        if settings.providerConfig(for: self.id)?.source == .api {
            settings.updateProviderConfig(provider: self.id) { $0.source = .web }
        }
        if settings.mistralCookieSource != .manual {
            settings.mistralCookieSource = .manual
        }
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            context.apiWebSourcePicker(apiTitle: "API / Vibe CLI"),
            ProviderCookieSourceUI.picker(
                id: "mistral-cookie-source",
                context: context,
                source: \.mistralCookieSource,
                allowsOff: true,
                subtitles: {
                    .init(
                        auto: L("Automatic imports browser cookies from admin.mistral.ai."),
                        manual: L("Paste a Cookie header captured from %@.", "the billing page"),
                        off: L("%@ cookies are disabled.", "Mistral"))
                },
                trailingText: {
                    ProviderCookieSourceUI.cachedTrailingText(provider: .mistral)
                }),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "mistral-api-key",
                title: "API key",
                subtitle: "Optional when signed in with Mistral Vibe CLI. "
                    + "Also reads MISTRAL_API_KEY and ~/.vibe/.env.",
                kind: .secure,
                placeholder: "Paste API key…",
                binding: context.providerConfigBinding(.apiKey),
                actions: [
                    ProviderSettingsActionDescriptor.openURL(
                        id: "mistral-open-api-keys",
                        title: "Open API keys",
                        url: URL(string: "https://admin.mistral.ai/organization/api-keys")),
                ],
                isVisible: { context.settings.providerConfig(for: .mistral)?.source != .web }),
            ProviderSettingsFieldDescriptor(
                id: "mistral-cookie-header",
                title: "Cookie header",
                subtitle: "Paste the Cookie header from a request to admin.mistral.ai. "
                    + "Must contain an ory_session_* cookie.",
                kind: .secure,
                placeholder: "ory_session_…=…; csrftoken=…",
                binding: context.binding(\.mistralCookieHeader),
                actions: [
                    ProviderSettingsActionDescriptor.openURL(
                        id: "mistral-open-console",
                        title: "Open Mistral Admin",
                        url: URL(string: "https://admin.mistral.ai/organization/usage")),
                ],
                isVisible: {
                    context.settings.mistralCookieSource == .manual &&
                        context.settings.providerConfig(for: .mistral)?.source != .api
                }),
        ]
    }
}
