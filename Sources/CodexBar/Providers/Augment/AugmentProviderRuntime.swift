import CodexBarCore
import Foundation

@MainActor
final class AugmentProviderRuntime: ProviderRuntime {
    let id: UsageProvider = .augment
    private var keepaliveGeneration = UUID()
    private(set) var keepalive: AugmentSessionKeepalive?
    #if DEBUG
    var _test_clearCookieCache: (() -> Void)?
    private(set) var _test_keepaliveStopCount = 0
    #endif

    nonisolated init() {}

    func start(context: ProviderRuntimeContext) {
        self.updateKeepalive(context: context)
    }

    func stop(context: ProviderRuntimeContext) {
        guard let keepalive = self.keepalive else { return }
        self.keepaliveGeneration = UUID()
        context.store.retireCredentialNotifications(provider: .augment)
        keepalive.stop()
        self.keepalive = nil
        #if DEBUG
        self._test_keepaliveStopCount += 1
        #endif
        context.store.augmentLogger.info("Augment keepalive stopped (provider disabled)")
    }

    func settingsDidChange(context: ProviderRuntimeContext) {
        self.updateKeepalive(context: context)
    }

    func providerDidFail(context: ProviderRuntimeContext, provider: UsageProvider, error: Error) {
        guard provider == .augment else { return }
        let message = error.localizedDescription
        guard message.contains("session expired"), let keepalive = self.keepalive else { return }
        context.store.augmentLogger.warning("Augment session expired; triggering recovery")
        Task { [weak self, weak keepalive] in
            guard let self, let keepalive, self.keepalive === keepalive else { return }
            await self.forceRefresh(context: context)
        }
    }

    func perform(action: ProviderRuntimeAction, context: ProviderRuntimeContext) async {
        switch action {
        case .forceSessionRefresh:
            await self.forceRefresh(context: context)
        case .openAIWebAccessToggled:
            break
        }
    }

    private func updateKeepalive(context: ProviderRuntimeContext) {
        if context.store.isEnabled(.augment) {
            if self.keepalive == nil { self.startKeepalive(context: context) }
        } else {
            self.stop(context: context)
        }
    }

    private func startKeepalive(context: ProviderRuntimeContext) {
        context.store.augmentLogger.info(
            "Augment keepalive check",
            metadata: [
                "enabled": context.store.isEnabled(.augment) ? "1" : "0",
                "available": context.store.isProviderAvailable(.augment) ? "1" : "0",
            ])

        guard context.store.isEnabled(.augment) else {
            context.store.augmentLogger.warning("Augment keepalive not started (provider disabled)")
            return
        }

        let logger: (String) -> Void = { [augmentLogger = context.store.augmentLogger] message in
            augmentLogger.verbose(message)
        }

        let onSessionRecovered: () async -> Void = { [weak store = context.store] in
            guard let store, !Task.isCancelled, store.isEnabled(.augment) else { return }
            store.augmentLogger.info("Augment session recovered; refreshing usage")
            await store.refreshProvider(.augment)
        }

        let generation = UUID()
        self.keepaliveGeneration = generation
        self.keepalive = AugmentSessionKeepalive(
            logger: logger,
            onSessionRecovered: onSessionRecovered,
            onLoginRequired: { [weak self, weak store = context.store] in
                guard let self, let store, store.isEnabled(.augment),
                      self.keepaliveGeneration == generation else { return }
                store.handleCredentialOutcome(
                    provider: .augment,
                    result: .failure(AugmentStatusProbeError.sessionExpired),
                    isCurrent: { [weak self] in self?.keepaliveGeneration == generation })
            })
        self.keepalive?.start()
        context.store.augmentLogger.info("Augment keepalive started")
    }

    private func forceRefresh(context: ProviderRuntimeContext) async {
        guard !Task.isCancelled, context.store.isEnabled(.augment) else { return }
        context.store.augmentLogger.info("Augment force refresh requested")
        self.clearCookieCache()
        if self.keepalive == nil {
            context.store.augmentLogger.warning("Augment keepalive not running; starting")
            self.startKeepalive(context: context)
        }
        await self.keepalive?.forceRefresh()
    }

    private func clearCookieCache() {
        #if DEBUG
        if let override = self._test_clearCookieCache {
            override()
            return
        }
        #endif
        CookieHeaderCache.clear(provider: .augment)
    }
}
