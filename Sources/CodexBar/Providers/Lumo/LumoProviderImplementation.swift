import CodexBarCore

struct LumoProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .lumo

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        (try? LumoSession.resolve(environment: context.environment)) != nil
    }
}
