import CodexBarCore
import Foundation

struct GoogleAIUltraProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .googleaiultra

    @MainActor
    func settingsActions(context _: ProviderSettingsContext) -> [ProviderSettingsActionsDescriptor] {
        [
            ProviderSettingsActionsDescriptor(
                id: "googleaiultra-hermes",
                title: "Usage source",
                subtitle: "Run the command in Terminal to update the monthly allowance from Hermes Agent.",
                actions: [
                    ProviderSettingsActionDescriptor(
                        id: "googleaiultra-copy",
                        title: "Copy update command",
                        style: .bordered,
                        isVisible: nil,
                        perform: { MenuPasteboardCopy.perform(GoogleAIUltraProviderDescriptor.exportCommand) }),
                    .openURL(
                        id: "googleaiultra-guide",
                        title: "Open Google's guide",
                        url: URL(string: GoogleAIUltraProviderDescriptor.guideURL)),
                ],
                isVisible: nil),
        ]
    }
}
