import CodexBarCore
import Foundation

struct AntigravityProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .antigravity

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation(showsVersionInSettings: false) { context in
            context.store.sourceLabel(for: context.provider)
        }
    }

    @MainActor
    func defaultSourceLabel(context: ProviderSourceLabelContext) -> String? {
        context.settings.antigravityUsageDataSource.rawValue
    }

    @MainActor
    func sourceMode(context: ProviderSourceModeContext) -> ProviderSourceMode {
        switch context.settings.antigravityUsageDataSource {
        case .auto: .auto
        case .statusline: .statusline
        }
    }

    @MainActor
    func settingsToggles(context: ProviderSettingsContext) -> [ProviderSettingsToggleDescriptor] {
        [
            ProviderSettingsToggleDescriptor(
                id: "antigravity-prioritize-exhausted-quotas",
                title: "Prioritize exhausted quotas",
                subtitle: "Optional. In Automatic mode, let exhausted five-hour or weekly lanes outrank " +
                    "still-usable model families. Applies to the menu bar and Overview ranking.",
                binding: context.binding(\.antigravityPrioritizeExhaustedQuotas),
                statusText: nil,
                actions: [],
                isVisible: nil,
                onChange: nil,
                onAppDidBecomeActive: nil,
                onAppearWhenEnabled: nil),
        ]
    }

    @MainActor
    func settingsPickers(context: ProviderSettingsContext) -> [ProviderSettingsPickerDescriptor] {
        [
            ProviderSettingsPickerDescriptor(
                id: "antigravity-usage-source",
                title: "Usage source",
                subtitle: context.settings.antigravityUsageDataSource == .statusline ?
                    "Set agy’s statusLine command to codexbar antigravity-statusline. " +
                    "The menu shows the last quota received from the CLI." :
                    "Auto runs agy usage --json (v1.5.22 or later), then reads a configured statusLine snapshot, " +
                    "then counts offline conversations. Live quota follows agy’s own login; " +
                    "saved Google accounts are no longer used.",
                binding: context.rawValueBinding(\.antigravityUsageDataSource, fallback: .auto),
                options: AntigravityUsageDataSource.allCases.map {
                    ProviderSettingsPickerOption(id: $0.rawValue, title: $0.displayName)
                },
                isVisible: nil,
                onChange: nil,
                trailingText: {
                    guard context.settings.antigravityUsageDataSource == .auto else { return nil }
                    let label = context.store.sourceLabel(for: .antigravity)
                    return label == "auto" ? nil : label
                }),
        ]
    }

    @MainActor
    func settingsDirectoryLists(context: ProviderSettingsContext) -> [ProviderSettingsDirectoryListDescriptor] {
        [ProviderSettingsDirectoryListDescriptor(
            id: "antigravity-profile-homes",
            title: "Additional Gemini profile homes",
            subtitle: "Optional. Select each profile's Gemini folder (usually .gemini; for T3 Code, " +
                "the profile folder containing antigravity-acp) to combine local token and cost history. " +
                "The primary home is always included. Does not change sign-in or quotas.",
            binding: context.binding(\.antigravityAdditionalProfileHomes))]
    }
}
