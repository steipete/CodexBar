import CodexBarCore
import Foundation
import SwiftUI

struct DoubaoProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .doubao

    @MainActor
    func defaultSourceLabel(context: ProviderSourceLabelContext) -> String? {
        self.resolvedSourceMode(settings: context.settings).rawValue
    }

    @MainActor
    func sourceMode(context: ProviderSourceModeContext) -> ProviderSourceMode {
        self.resolvedSourceMode(settings: context.settings)
    }

    @MainActor
    private func resolvedSourceMode(settings: SettingsStore) -> ProviderSourceMode {
        let configured = settings.providerConfig(for: self.id)?.source ?? .auto
        return DoubaoProviderDescriptor.descriptor.fetchPlan.sourceModes.contains(configured) ? configured : .auto
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            ProviderSettingsPickerDescriptor(
                id: "doubao-usage-source",
                title: "Usage source",
                subtitle: "Auto honors configured API credentials first, otherwise uses arkcli.",
                binding: Binding(
                    get: { self.resolvedSourceMode(settings: context.settings).rawValue },
                    set: { raw in
                        let mode = ProviderSourceMode(rawValue: raw) ?? .auto
                        guard mode != self.resolvedSourceMode(settings: context.settings) else { return }
                        context.store.clearProviderState(self.id)
                        context.settings.updateProviderConfig(provider: self.id) { $0.source = mode }
                    }),
                options: [
                    .init(id: ProviderSourceMode.auto.rawValue, title: "Auto"),
                    .init(id: ProviderSourceMode.cli.rawValue, title: "CLI (arkcli)"),
                    .init(id: ProviderSourceMode.api.rawValue, title: "API"),
                ],
                isVisible: nil,
                onChange: nil),
        ]
    }

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "doubao-api-token",
                title: "API key / Access key ID",
                subtitle: "Without configured API credentials, install and authenticate 'arkcli' for "
                    + "Coding/Agent Plan usage. Existing API credentials remain authoritative.",
                kind: .secure,
                placeholder: "ark-... or AKLT...",
                binding: context.binding(\.doubaoAPIToken),
                actions: [
                    ProviderSettingsActionDescriptor.openURL(
                        id: "doubao-open-dashboard",
                        title: "Open Volcengine Ark Console",
                        url: URL(string: "https://console.volcengine.com/ark/")),
                ],
                isVisible: nil),
            ProviderSettingsFieldDescriptor(
                id: "doubao-secret-access-key",
                title: "Secret access key",
                subtitle: "Optional. Only needed if arkcli is unavailable and you use Volcengine AK/SK signing.",
                kind: .secure,
                placeholder: "",
                binding: context.binding(\.doubaoSecretAccessKey),
                actions: [],
                isVisible: nil),
            ProviderSettingsFieldDescriptor(
                id: "doubao-region",
                title: "Region",
                subtitle: "Volcengine Ark region. Defaults to cn-beijing.",
                kind: .plain,
                placeholder: DoubaoSettingsReader.defaultRegion,
                binding: context.binding(\.doubaoRegion),
                actions: [],
                isVisible: nil),
        ]
    }
}
