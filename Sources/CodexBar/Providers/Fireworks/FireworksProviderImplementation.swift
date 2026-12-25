import CodexBarCore
import Foundation

struct FireworksProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .fireworks

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "api" }
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext)
        -> ProviderSettingsSnapshotContribution?
    {
        .fireworks(.init(accountSlug: context.settings.fireworksAccountSlug))
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        FireworksSettingsReader.apiKey(environment: context.environment) != nil ||
            context.settings.providerConfig(for: self.id)?.sanitizedAPIKey != nil
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "fireworks-api-key",
                title: "API key",
                subtitle: "Create a key at app.fireworks.ai/settings. The same key authorizes billing reads.",
                kind: .secure,
                placeholder: "fw_...",
                binding: context.binding(\.fireworksAPIToken),
                actions: [],
                isVisible: nil),
            ProviderSettingsFieldDescriptor(
                id: "fireworks-account-slug",
                title: "Account slug",
                subtitle: "Optional when the API key can access one account; CodexBar discovers it automatically. "
                    + "For multiple accounts, find the slug in the app.fireworks.ai home account switcher or run "
                    + "firectl whoami.",
                kind: .plain,
                placeholder: "x0mh0x",
                binding: context.binding(\.fireworksAccountSlug),
                actions: [
                    ProviderSettingsActionDescriptor.openURL(
                        id: "fireworks-open-billing",
                        title: "Open Fireworks",
                        url: FireworksProviderDescriptor.spec.dashboardURL.flatMap(URL.init(string:))),
                ],
                isVisible: nil),
        ]
    }
}
