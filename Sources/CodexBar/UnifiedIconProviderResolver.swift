import CodexBarCore

struct UnifiedIconContext: Equatable, Sendable {
    let source: UnifiedIconSource
    let focusedProvider: UsageProvider?
    let isMergedMenuOpen: Bool
    let isStacked: Bool

    func nextProvider(
        after current: ProviderInstanceID?,
        mergeIcons: Bool,
        enabledProviders: [ProviderInstanceID]) -> ProviderInstanceID?
    {
        guard mergeIcons, !self.isStacked, !self.isMergedMenuOpen, self.source == .currentSelection,
              !enabledProviders.isEmpty else { return nil }
        guard let current, let index = enabledProviders.firstIndex(of: current) else {
            return enabledProviders.first
        }
        return enabledProviders[(index + 1) % enabledProviders.count]
    }

    func resolve(
        fallback: ProviderInstanceID,
        mergeIcons: Bool,
        enabledProviders: Set<UsageProvider>) -> ProviderInstanceID
    {
        guard mergeIcons,
              !self.isStacked,
              !self.isMergedMenuOpen,
              self.source == .frontmostApp,
              let focusedProvider = self.focusedProvider,
              enabledProviders.contains(focusedProvider)
        else { return fallback }
        return focusedProvider.instanceID
    }

    static func currentSelectionProvider(
        selected: ProviderInstanceID?,
        enabled: Set<ProviderInstanceID>) -> ProviderInstanceID?
    {
        guard let selected, enabled.contains(selected) else { return nil }
        return selected
    }
}
