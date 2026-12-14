import CodexBarCore
import Foundation

struct DeepInfraProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .deepinfra

    @MainActor
    func presentation(context _: ProviderPresentationContext) -> ProviderPresentation {
        ProviderPresentation { _ in "api" }
    }

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        DeepInfraSettingsReader.apiKey(environment: context.environment) != nil ||
            !context.settings.tokenAccounts(for: self.id).isEmpty
    }
}
