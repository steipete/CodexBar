import CodexBarCore

struct LumoProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .lumo

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        LumoSession.read(context.environment) != nil
    }
}
