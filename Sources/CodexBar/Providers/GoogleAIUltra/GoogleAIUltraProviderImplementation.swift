import CodexBarCore

struct GoogleAIUltraProviderImplementation: ProviderImplementation {
    let id: UsageProvider = .googleaiultra
}

extension UsageStore {
    /// Hermes can return a cached observation. Space launches by actual start time, including failed attempts.
    func beginHermesUsageIfDue() -> Bool {
        guard self.providerSpecs[.googleaiultra]?.isEnabled() == true else { return true }
        let now = ContinuousClock.now
        if ProviderInteractionContext.current == .background,
           self.lastFetchAttempts[.googleaiultra] != nil,
           let last = self.hermesUsageStartedAt,
           let interval = self.normalRefreshIntervalForHeuristics(),
           now - last < .seconds(interval)
        {
            return false
        }
        self.hermesUsageStartedAt = now
        return true
    }
}
