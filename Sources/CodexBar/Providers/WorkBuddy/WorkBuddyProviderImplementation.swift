import CodexBarCore
import SwiftUI

struct WorkBuddyProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .workbuddy
    private let plugin = PluginCookieProviderImplementation(spec: WorkBuddyProviderDescriptor.spec)

    @MainActor
    func presentation(context: ProviderPresentationContext) -> ProviderPresentation {
        self.plugin.presentation(context: context)
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        var config = context.settings.providerConfig(for: self.id) ?? ProviderConfig(id: self.id.instanceID)
        config.cookieSource = context.settings.resolvedCookieSource(provider: self.id, fallback: .auto)
        let account = ProviderTokenAccountSelection.selectedAccount(
            provider: self.id, settings: context.settings, override: context.tokenOverride)
        return WorkBuddyProviderDescriptor.descriptor.settingsSection.credentialContribution(
            context: .init(config: config, account: account))
    }

    @MainActor
    func tokenAccountsVisibility(context: ProviderSettingsContext, support: TokenAccountSupport) -> Bool {
        self.plugin.tokenAccountsVisibility(context: context, support: support)
    }

    @MainActor
    func applyTokenAccountCookieSource(settings: SettingsStore) {
        guard settings.resolvedCookieSource(provider: self.id, fallback: .auto) != .off else { return }
        self.plugin.applyTokenAccountCookieSource(settings: settings)
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        self.plugin.settingsPickers(context: context)
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        self.plugin.settingsFields(context: context) + [ProviderSettingsFieldDescriptor(
            id: "workbuddy-user-agent",
            title: "User-Agent",
            subtitle: "Optional. Paste the User-Agent value from the same request as the Cookie.",
            kind: .plain,
            placeholder: nil,
            binding: Binding(
                get: { context.settings.providerConfig(for: self.id)?.workBuddyUserAgent ?? "" },
                set: { value in
                    context.settings.updateProviderConfig(provider: self.id) {
                        $0.workBuddyUserAgent = value.isEmpty ? nil : value
                    }
                }),
            actions: [],
            isVisible: { context.settings.resolvedCookieSource(provider: self.id, fallback: .auto) == .manual })]
    }
}
