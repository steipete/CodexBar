import CodexBarCore
import Foundation

@MainActor
extension UsageStore {
    nonisolated static func automaticStorageRefreshInterval(lowPowerModeEnabled: Bool) -> TimeInterval {
        BackgroundWorkPowerPolicy.automaticInterval(
            5 * 60,
            lowPowerModeEnabled: lowPowerModeEnabled) ?? 5 * 60
    }

    func storageFootprint(for provider: UsageProvider) -> ProviderStorageFootprint? {
        guard self.settings.providerStorageFootprintsEnabled else { return nil }
        return self.providerStorageFootprints[provider.instanceID]
    }

    func storageFootprintText(for provider: UsageProvider) -> String? {
        guard let footprint = self.storageFootprint(for: provider) else { return nil }
        if footprint.hasLocalData {
            return UsageFormatter.byteCountString(footprint.totalBytes)
        }
        return "No local data found"
    }

    func refreshStorageFootprintsForOverview() {
        self.scheduleStorageFootprintRefreshForOverview()
    }

    func scheduleStorageFootprintRefreshForOverview(force: Bool = false) {
        self.scheduleStorageFootprintRefresh(for: self.enabledFirstPartyProvidersForDisplay(), force: force)
    }

    func scheduleStorageFootprintRefresh(for providers: [UsageProvider], force: Bool = false) {
        guard self.settings.providerStorageFootprintsEnabled else {
            self.clearStorageFootprints()
            return
        }
        let providers = Set(providers).sorted { $0.rawValue < $1.rawValue }
        let managedAccountsOverride = self.managedCodexAccountsForStorageOverride
        let requestKey = Self.storageRefreshRequestKey(
            for: providers,
            managedAccountsOverride: managedAccountsOverride)
        guard !requestKey.isEmpty else {
            self.clearStorageFootprints()
            return
        }

        if self.storageRefreshTask != nil,
           self.storageRefreshInFlightRequestKey == nil || self.storageRefreshInFlightRequestKey == requestKey
        {
            return
        }
        if !force, self.lastStorageRefreshRequestKey == requestKey,
           let lastStorageRefreshAt,
           Date().timeIntervalSince(lastStorageRefreshAt) < Self.automaticStorageRefreshInterval(
               lowPowerModeEnabled: self.settings.backgroundWorkLowPowerModeEnabled)
        {
            return
        }

        self.storageRefreshTask?.cancel()
        self.storageRefreshGeneration &+= 1
        let generation = self.storageRefreshGeneration
        self.storageRefreshInFlightRequestKey = requestKey
        let environment = self.environmentBase

        self.storageRefreshTask = Task.detached(priority: .utility) { [weak self] in
            let managedAccounts = managedAccountsOverride
                ?? (try? FileManagedCodexAccountStore().loadAccounts().accounts) ?? []
            let footprints = Self.scanStorageFootprints(
                for: providers,
                environment: environment,
                managedAccounts: managedAccounts)

            await MainActor.run { [weak self] in
                guard let self,
                      !Task.isCancelled,
                      generation == self.storageRefreshGeneration
                else { return }

                if footprints.isEmpty {
                    self.clearStorageFootprints(requestKey: requestKey)
                } else {
                    self.applyStorageFootprints(footprints, requestKey: requestKey)
                }
            }
        }
    }

    private func finishStorageRefresh(requestKey: String?) {
        self.storageRefreshTask = nil
        self.storageRefreshInFlightRequestKey = nil
        self.lastStorageRefreshRequestKey = requestKey
        self.lastStorageRefreshAt = requestKey == nil ? nil : Date()
    }

    private func clearStorageFootprints(requestKey: String? = nil) {
        if requestKey == nil { self.storageRefreshTask?.cancel() }
        self.finishStorageRefresh(requestKey: requestKey)
        if !self.providerStorageFootprints.isEmpty { self.providerStorageFootprints.removeAll() }
    }

    private func applyStorageFootprints(_ footprints: [ProviderStorageFootprint], requestKey: String) {
        var updated = self.providerStorageFootprints
        for footprint in footprints {
            let id = footprint.provider.instanceID
            // Reuse the existing footprint when only its scan timestamp would change.
            if updated[id]?.hasSameContents(as: footprint) == true { continue }
            updated[id] = footprint
        }
        // Only republish the observable footprints when a value actually changed. Storage scans run
        // on every menu open and roughly every 5 minutes; an unconditional re-assignment wakes
        // `menuObservationToken` -> `invalidateMenus` churn (clearing menu caches) even when the
        // scanned bytes are identical.
        if updated != self.providerStorageFootprints {
            self.providerStorageFootprints = updated
        }
        self.finishStorageRefresh(requestKey: requestKey)
    }

    private nonisolated static func scanStorageFootprints(
        for providers: [UsageProvider],
        environment: [String: String],
        managedAccounts: [ManagedCodexAccount]) -> [ProviderStorageFootprint]
    {
        let candidates = providers.map { provider in
            let paths = ProviderStoragePathCatalog.candidatePaths(
                for: provider,
                environment: environment,
                managedCodexAccounts: managedAccounts)
            return (provider, paths)
        }

        let scanner = ProviderStorageScanner()
        var footprints: [ProviderStorageFootprint] = []
        var pathCache: [String: ProviderStorageFootprint] = [:]
        for (provider, paths) in candidates where !paths.isEmpty {
            if Task.isCancelled { return footprints }
            let pathKey = paths.joined(separator: "\u{1f}")
            if let cached = pathCache[pathKey] {
                footprints.append(cached.replacingProvider(provider))
            } else {
                let footprint = scanner.scan(provider: provider, candidatePaths: paths)
                pathCache[pathKey] = footprint
                footprints.append(footprint)
            }
        }
        return footprints
    }

    private nonisolated static func storageRefreshRequestKey(
        for uniqueProviders: [UsageProvider],
        managedAccountsOverride: [ManagedCodexAccount]?)
        -> String
    {
        let providerKey = uniqueProviders.map(\.rawValue).joined(separator: ",")
        guard uniqueProviders.contains(.codex) else { return providerKey }

        let managedAccountsRevision: String
        if let managedAccountsOverride {
            managedAccountsRevision = Set(managedAccountsOverride.map(\.managedHomePath))
                .sorted()
                .joined(separator: "\u{1f}")
        } else {
            let fileURL = FileManagedCodexAccountStore.defaultURL()
            let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            let modificationDate = (attributes?[.modificationDate] as? Date)?
                .timeIntervalSinceReferenceDate.bitPattern ?? 0
            let fileNumber = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
            let fileSize = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            managedAccountsRevision = "\(fileNumber):\(modificationDate):\(fileSize)"
        }
        return "\(providerKey)\u{1e}\(managedAccountsRevision)"
    }
}
