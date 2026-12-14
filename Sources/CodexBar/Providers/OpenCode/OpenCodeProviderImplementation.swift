import CodexBarCore
import Foundation

struct OpenCodeProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .opencode

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "web" }
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        .opencode(context.settings.opencodeSettingsSnapshot(tokenOverride: context.tokenOverride))
    }

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        guard support.requiresManualCookieSource else { return true }
        if !context.settings.tokenAccounts(for: context.provider).isEmpty {
            return true
        }
        return context.settings.opencodeCookieSource == .manual
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        if settings.opencodeCookieSource != .manual {
            settings.opencodeCookieSource = .manual
        }
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            context.openCodeCookiePicker(
                id: "opencode-cookie-source",
                provider: .opencode,
                providerName: "OpenCode",
                source: \.opencodeCookieSource),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            context.openCodeWorkspaceField(id: "opencode-workspace-id", workspace: \.opencodeWorkspaceID),
        ]
    }
}

extension ProviderSettingsContext {
    @MainActor
    func openCodeCookiePicker(
        id: String,
        provider: UsageProvider,
        providerName: String,
        source: ReferenceWritableKeyPath<SettingsStore, ProviderCookieSource>) -> ProviderSettingsPickerDescriptor
    {
        ProviderCookieSourceUI.picker(
            id: id,
            context: self,
            source: source,
            allowsOff: false,
            subtitles: {
                .init(
                    auto: L("Automatic imports browser cookies from opencode.ai."),
                    manual: L("Paste a Cookie header captured from %@.", "the billing page"),
                    off: L("%@ cookies are disabled.", providerName))
            },
            trailingText: {
                ProviderCookieRefreshAction.trailingText(
                    provider: provider,
                    cookieSource: self.settings[keyPath: source],
                    context: self)
            },
            trailingActions: [
                ProviderCookieRefreshAction.descriptor(
                    provider: provider,
                    cookieSource: { self.settings[keyPath: source] },
                    context: self),
            ])
    }

    @MainActor
    func openCodeWorkspaceField(
        id: String,
        workspace: ReferenceWritableKeyPath<SettingsStore, String>) -> ProviderSettingsFieldDescriptor
    {
        ProviderSettingsFieldDescriptor(
            id: id,
            title: "Workspace ID",
            subtitle: "Optional override if workspace lookup fails.",
            kind: .plain,
            placeholder: "wrk_…",
            binding: self.binding(workspace),
            actions: [],
            isVisible: nil)
    }
}
