import CodexBarCore
import Foundation

struct MoonshotProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .moonshot

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "api" }
    }

    @MainActor
    func settingsSnapshot(context: ProviderSettingsSnapshotContext)
        -> ProviderSettingsSnapshotContribution?
    {
        .moonshot(.init(region: context.settings.configuredMoonshotRegion))
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        let region = context.settings.configuredMoonshotRegion
            ?? MoonshotSettingsReader.region(environment: context.environment)
        return MoonshotSettingsReader.apiKey(for: region, environment: context.environment) != nil
            || !context.settings.moonshotAPIToken.isEmpty
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        let binding = context.rawValueBinding(\.moonshotRegion, fallback: .international)
        let options = MoonshotRegion.allCases.map {
            ProviderSettingsPickerOption(id: $0.rawValue, title: $0.displayName)
        }

        return [
            ProviderSettingsPickerDescriptor(
                id: "moonshot-api-region",
                title: "API region",
                subtitle: "Open-platform balance only. Keys are bound to the selected regional host and cannot be " +
                    "sent to the other region.",
                binding: binding,
                options: options,
                isVisible: nil,
                onChange: nil),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "moonshot-api-key",
                title: "Open Platform API key",
                subtitle: "Use a key issued for the selected region. Changing regions leaves the other key " +
                    "unavailable until you switch back or replace it.",
                kind: .secure,
                placeholder: "sk-...",
                binding: context.binding(\.moonshotAPIToken),
                actions: [
                    ProviderSettingsActionDescriptor.openURL(
                        id: "moonshot-open-dashboard",
                        title: "Open regional console",
                        url: context.settings.moonshotRegion.consoleURL),
                ],
                isVisible: nil),
        ]
    }
}
