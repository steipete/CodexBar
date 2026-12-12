import CodexBarCore

struct HiggsfieldProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .higgsfield

    @MainActor
    func isAvailable(context: ProviderAvailabilityContext) -> Bool {
        HiggsfieldProviderDescriptor.descriptor.credentials?.resolveToken(environment: context.environment) != nil
    }
}
