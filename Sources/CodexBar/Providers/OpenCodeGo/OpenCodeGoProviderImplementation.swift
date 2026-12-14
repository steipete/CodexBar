import CodexBarCore
import Foundation

struct OpenCodeGoProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .opencodego

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { context in
            context.store.sourceLabel(for: context.provider)
        }
    }

    @MainActor
    func defaultSourceLabel(context: ProviderSourceLabelContext) -> String? {
        context.settings.providerConfig(for: .opencodego)?.source?.rawValue
    }

    @MainActor
    func sourceMode(context: ProviderSourceModeContext) -> ProviderSourceMode {
        context.settings.providerConfig(for: .opencodego)?.source ?? .auto
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        .opencodego(context.settings.opencodegoSettingsSnapshot(tokenOverride: context.tokenOverride))
    }

    @MainActor
    func tokenAccountsVisibility(context _: ProviderSettingsContext, support _: TokenAccountSupport) -> Bool {
        true
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        guard let account = settings.selectedTokenAccount(for: .opencodego),
              TokenAccountSupportCatalog.envOverride(for: .opencodego, token: account.token) == nil
        else { return }
        if settings.opencodegoCookieSource != .manual {
            settings.opencodegoCookieSource = .manual
        }
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            context.openCodeCookiePicker(
                id: "opencodego-cookie-source",
                provider: .opencodego,
                providerName: "OpenCode Go",
                source: \.opencodegoCookieSource),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "opencodego-api-key",
                title: "API key",
                subtitle: "Preferred for Go usage limits. Also reads OPENCODE_API_KEY.",
                kind: .secure,
                placeholder: "OpenCode API key",
                binding: context.providerConfigBinding(.apiKey),
                actions: [],
                isVisible: nil),
            context.openCodeWorkspaceField(id: "opencodego-workspace-id", workspace: \.opencodegoWorkspaceID),
        ]
    }
}
