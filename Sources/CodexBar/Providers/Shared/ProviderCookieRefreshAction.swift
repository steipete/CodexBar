import CodexBarCore
import Foundation

@MainActor
enum ProviderCookieRefreshAction {
    enum Outcome: Equatable {
        case refreshed
        case failed
    }

    static func descriptor(
        provider: UsageProvider,
        cookieSource: @escaping () -> ProviderCookieSource,
        expectedSourceLabel: String = "web",
        additionalVisibility: @escaping () -> Bool = { true },
        context: ProviderSettingsContext) -> ProviderSettingsActionDescriptor
    {
        ProviderSettingsActionDescriptor(
            id: "\(provider.rawValue)-reimport-cookie",
            title: "Refresh",
            style: .bordered,
            isVisible: { cookieSource() == .auto && additionalVisibility() },
            perform: {
                await self.perform(provider: provider, expectedSourceLabel: expectedSourceLabel, context: context)
            })
    }

    static func trailingText(
        provider: UsageProvider,
        cookieSource: ProviderCookieSource,
        scope: CookieHeaderCache.Scope? = nil,
        context: ProviderSettingsContext) -> String?
    {
        self.trailingText(provider: provider, cookieSource: cookieSource, scopes: [scope], context: context)
    }

    static func trailingText(
        provider: UsageProvider,
        cookieSource: ProviderCookieSource,
        scopes: [CookieHeaderCache.Scope?],
        context: ProviderSettingsContext) -> String?
    {
        guard cookieSource != .manual else { return nil }
        if let status = context.statusText(self.statusID(provider)) {
            return status
        }
        let entries = scopes.compactMap { CookieHeaderCache.loadForDisplay(provider: provider, scope: $0) }
        return entries.max(by: { $0.storedAt < $1.storedAt }).map {
            ProviderCookieSourceUI.cachedTrailingText(entry: $0)
        }
    }

    static func refresh(
        provider: UsageProvider,
        operation: () async -> Bool) async -> Outcome
    {
        await ProviderSettingsRefreshInteraction.perform {
            guard let gate = CookieHeaderCache.beginRefreshReadSuppression(provider: provider) else {
                return .failed
            }
            defer { CookieHeaderCache.endRefreshReadSuppression(gate) }

            let validated = await operation()
            guard validated, !Task.isCancelled else { return .failed }

            let commit = CookieHeaderCache.commitRefreshReadSuppression(gate)
            guard commit.committedCount == commit.stagedCount,
                  commit.failedCount == 0
            else { return .failed }
            return .refreshed
        }
    }

    private static func perform(
        provider: UsageProvider,
        expectedSourceLabel: String,
        context: ProviderSettingsContext) async
    {
        context.setStatusText(self.statusID(provider), L("Refreshing"))
        let previousUpdatedAt = context.store.snapshot(for: provider.instanceID)?.updatedAt
        let outcome = await self.refresh(provider: provider) {
            await context.store.refreshProvider(provider, allowDisabled: true)
            guard context.store.error(for: provider) == nil,
                  context.store.lastSourceLabels[provider.instanceID] == expectedSourceLabel,
                  let updatedAt = context.store.snapshot(for: provider.instanceID)?.updatedAt
            else { return false }
            return previousUpdatedAt.map { updatedAt != $0 } ?? true
        }
        context.setStatusText(self.statusID(provider), outcome == .refreshed ? nil : L("Failed"))
    }

    private static func statusID(_ provider: UsageProvider) -> String {
        "\(provider.rawValue)-cookie-refresh-status"
    }
}
