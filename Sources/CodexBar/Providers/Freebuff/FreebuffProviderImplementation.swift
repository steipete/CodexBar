import CodexBarCore
import Foundation

struct FreebuffProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .freebuff

    @MainActor
    func settingsFields(context: ProviderSettingsContext) -> [ProviderSettingsFieldDescriptor] {
        [
            ProviderSettingsFieldDescriptor(
                id: "freebuff-api-key",
                title: "API key",
                subtitle: "Stored in ~/.codexbar/config.json. You can also provide FREEBUFF_API_KEY or let " +
                    "CodexBar read the `freebuff login` credentials file or its macOS Keychain item.",
                kind: .secure,
                placeholder: "fb_...",
                binding: context.providerConfigBinding(.apiKey),
                actions: [
                    ProviderSettingsActionDescriptor.openURL(
                        id: "freebuff-open-dashboard",
                        title: "Open Freebuff Dashboard",
                        url: URL(string: "https://www.freebuff.com")),
                ],
                isVisible: nil),
        ]
    }
}
