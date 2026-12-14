import CodexBarCore
import Foundation

struct ReplicateProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .replicate

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        !support.requiresManualCookieSource || context.settings.replicateCookieSource == .manual
            || !context.settings.tokenAccounts(for: .replicate).isEmpty
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        settings.replicateCookieSource = .manual
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [ProviderCookieSourceUI.picker(
            id: "replicate-cookie-source",
            context: context,
            source: \.replicateCookieSource,
            allowsOff: false,
            subtitles: {
                .init(
                    auto: "Automatic imports browser cookies from replicate.com.",
                    manual: "Paste a Cookie header captured from the billing page.",
                    off: "Replicate cookies are disabled.")
            })]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        let field = ReplicateProviderDescriptor.cookieField
        return [ProviderSettingsFieldDescriptor(
            id: field.id,
            title: field.title,
            subtitle: field.subtitle,
            kind: .secure,
            placeholder: field.placeholder,
            binding: context.settings.providerConfigBinding(provider: .replicate, field: .cookieHeader),
            actions: [.openURL(
                id: "replicate-open-billing",
                title: "Open Replicate Billing",
                url: URL(string: "https://replicate.com/account/billing"))],
            isVisible: { context.settings.replicateCookieSource == .manual })]
    }
}
