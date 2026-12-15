import CodexBarCore
import Foundation

struct FluenceProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .fluence

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "api" }
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext) -> ProviderSettingsSnapshotContribution? {
        let section = ProviderDescriptorRegistry.descriptor(for: self.id).settingsSection
        return section.credentialContribution(
            context: ProviderCredentialSettingsContext(
                config: context.settings.providerConfig(for: self.id),
                account: nil)) ?? section.defaultContribution
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        FluenceSettingsReader.apiToken(environment: context.environment) != nil ||
            !context.settings[providerConfig: .fluence, field: .apiKey]
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "fluence-api-key",
                title: "API key",
                subtitle: "Required. Enter your Fluence API key.",
                kind: .secure,
                placeholder: "fl-...",
                binding: context.providerConfigBinding(.apiKey),
                actions: [],
                isVisible: nil),
            ProviderSettingsFieldDescriptor(
                id: "fluence-api-url",
                title: "API URL",
                subtitle: "Optional. Defaults to the hosted Fluence API.",
                kind: .plain,
                placeholder: "https://api.fluence.cloud/v1",
                binding: context.providerConfigBinding(.endpoint),
                actions: [],
                isVisible: nil),
        ]
    }
}
