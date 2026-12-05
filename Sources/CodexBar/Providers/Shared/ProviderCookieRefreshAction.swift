import CodexBarCore
import Foundation

/// The provider whose cookie Refresh is running, so `sourceMode(context:)` can force the web source.
enum ProviderCookieRefreshScope {
    @TaskLocal static var provider: UsageProvider?
}

@MainActor
enum ProviderCookieRefreshAction {
    enum Outcome: Equatable {
        case refreshed
        case failed
    }

    static func descriptor(
        provider: UsageProvider,
        cookieSource: @escaping () -> ProviderCookieSource,
        additionalVisibility: @escaping () -> Bool = { true },
        context: ProviderSettingsContext) -> ProviderSettingsActionDescriptor
    {
        ProviderSettingsActionDescriptor(
            id: "\(provider.rawValue)-reimport-cookie",
            title: "Refresh",
            style: .bordered,
            isVisible: { cookieSource() == .auto && additionalVisibility() },
            perform: {
                await self.perform(provider: provider, context: context)
            })
    }

    static func trailingText(
        provider: UsageProvider,
        cookieSource: ProviderCookieSource,
        scope: CookieHeaderCache.Scope? = nil,
        context: ProviderSettingsContext) -> String?
    {
        guard cookieSource != .manual else { return nil }
        return context.statusText(self.statusID(provider)) ?? ProviderCookieSourceUI
            .cachedTrailingText(provider: provider, scope: scope)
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

    private static func perform(provider: UsageProvider, context: ProviderSettingsContext) async {
        context.setStatusText(self.statusID(provider), L("Refreshing"))
        let previousUpdatedAt = context.store.snapshot(for: provider.instanceID)?.updatedAt
        let outcome = await self.refresh(provider: provider) {
            await ProviderCookieRefreshScope.$provider.withValue(provider) {
                await context.store.refreshProvider(provider, allowDisabled: true)
            }
            guard context.store.error(for: provider) == nil,
                  context.store.lastSourceLabels[provider.instanceID] == "web",
                  let updatedAt = context.store.snapshot(for: provider.instanceID)?.updatedAt
            else { return false }
            return previousUpdatedAt.map { updatedAt != $0 } ?? true
        }
        context.setStatusText(self.statusID(provider), outcome == .refreshed ? nil : L("Failed"))
    }

    static func clearStatus(provider: UsageProvider, context: ProviderSettingsContext) {
        context.setStatusText(self.statusID(provider), nil)
    }

    static func statusID(_ provider: UsageProvider) -> String {
        "\(provider.rawValue)-cookie-refresh-status"
    }
}
