import CodexBarCore
import Foundation

extension SpendDashboardSource {
    static func mergingOpenCodexInputsAfterRefreshingPricing(
        _ inputs: [SpendDashboardModel.ProviderInput],
        request: SpendDashboardLoadRequest,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        entryLoader: (@Sendable (URL) throws -> [OpenCodexUsageEntry])? = nil,
        pricingRefresher: @escaping @Sendable ([OpenCodexUsageEntry], Date) async -> Void = { entries, now in
            await OpenCodexUsageStore.refreshPricingIfNeeded(entries: entries, now: now)
        }) async -> (
        inputs: [SpendDashboardModel.ProviderInput],
        observation: SpendDashboardLoadResult.OpenCodexObservation)
    {
        let loaded = self.loadOpenCodex(request: request, environment: environment, entryLoader: entryLoader)
        if !loaded.entries.isEmpty {
            await pricingRefresher(loaded.entries, request.now)
        }
        return self.mergeOpenCodex(inputs, request: request, loaded: loaded)
    }

    static func mergingOpenCodexInputsWithObservation(
        _ inputs: [SpendDashboardModel.ProviderInput],
        request: SpendDashboardLoadRequest,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        entryLoader: ((URL) throws -> [OpenCodexUsageEntry])? = nil) -> (
        inputs: [SpendDashboardModel.ProviderInput],
        observation: SpendDashboardLoadResult.OpenCodexObservation)
    {
        let loaded = self.loadOpenCodex(request: request, environment: environment, entryLoader: entryLoader)
        return self.mergeOpenCodex(inputs, request: request, loaded: loaded)
    }

    private typealias OpenCodexLoad = (
        entries: [OpenCodexUsageEntry], observation: SpendDashboardLoadResult.OpenCodexObservation)

    private static func loadOpenCodex(
        request: SpendDashboardLoadRequest,
        environment: [String: String],
        entryLoader: ((URL) throws -> [OpenCodexUsageEntry])?) -> OpenCodexLoad
    {
        guard request.configuration.openCodexUsageLogsEnabled,
              !request.configuration.hiddenSourceIDs.contains(SpendDashboardModel.openCodexSourceID)
        else {
            return ([], .disabled)
        }
        guard let logURL = OpenCodexUsageLog.usageLogURL(environment: environment) else {
            return ([], .unavailable)
        }
        do {
            let entries = try entryLoader?(logURL) ?? OpenCodexUsageStore(cacheRoot: OpenCodexUsageLog.cacheRoot())
                .loadEntries(logURL: logURL)
            return (entries, entries.isEmpty ? .confirmedEmpty : .available)
        } catch {
            return ([], .unavailable)
        }
    }

    private static func mergeOpenCodex(
        _ inputs: [SpendDashboardModel.ProviderInput],
        request: SpendDashboardLoadRequest,
        loaded: OpenCodexLoad) -> (
        inputs: [SpendDashboardModel.ProviderInput],
        observation: SpendDashboardLoadResult.OpenCodexObservation)
    {
        var merged = inputs.filter { $0.id != SpendDashboardModel.openCodexSourceID }
        guard !loaded.entries.isEmpty else { return (merged, loaded.observation) }

        let snapshots = OpenCodexUsageFanOut.snapshotsBySubscription(
            entries: loaded.entries,
            now: request.now,
            historyDays: Self.scanDays,
            calendar: request.configuration.bucketCalendar)
        var published = false

        for (provider, supplement) in snapshots {
            guard Self.shouldPublishOpenCodexSnapshot(supplement) else { continue }
            published = true
            // Provider-specific by design: hide-native keeps OpenCodex on its own Codex row
            // so visibleInputs can drop overlapping native Codex snapshots.
            let separate = provider == .codex && request.configuration.hideNativeCodexCostWhenOpenCodexPresent
            if !separate, let index = Self.preferredMergeIndex(for: provider, in: merged) {
                merged[index] = Self.mergeProviderInput(
                    merged[index],
                    supplement: supplement,
                    request: request)
            } else {
                merged.append(SpendDashboardModel.ProviderInput(
                    id: separate ? SpendDashboardModel.openCodexSourceID : nil,
                    provider: provider,
                    displayName: ProviderDescriptorRegistry.descriptor(for: provider).metadata.displayName,
                    snapshot: supplement,
                    sourceKind: .openCodex))
            }
        }
        return (merged, published ? .available : .confirmedEmpty)
    }

    static func preferredMergeIndex(
        for provider: UsageProvider,
        in inputs: [SpendDashboardModel.ProviderInput]) -> Int?
    {
        // Provider-specific by design: OpenCodex fan-out merges into the native Codex subscription row when exactly one
        // exists.
        let matching = inputs.indices.filter { inputs[$0].provider == provider.instanceID }
        if matching.count == 1 { return matching.first }
        guard provider != .codex else { return nil }
        return matching.first { inputs[$0].sourceKind == .native }
    }

    private static func mergeProviderInput(
        _ input: SpendDashboardModel.ProviderInput,
        supplement: CostUsageTokenSnapshot,
        request: SpendDashboardLoadRequest) -> SpendDashboardModel.ProviderInput
    {
        var merged = SpendDashboardModel.ProviderInput(
            id: input.id,
            providerID: input.provider,
            displayName: input.displayName,
            modelProviderName: input.modelProviderName,
            snapshot: OpenCodexUsageFanOut.mergeSnapshots(
                input.snapshot,
                supplement,
                now: request.now,
                historyDays: self.scanDays,
                calendar: request.configuration.bucketCalendar),
            tokenActivityCache: input.tokenActivityCache,
            sourceKind: input.sourceKind)
        merged.overviewSourceSnapshots = (input.overviewSourceSnapshots ?? [input.snapshot]) + [supplement]
        return merged
    }

    static func shouldPublishOpenCodexSnapshot(_ snapshot: CostUsageTokenSnapshot) -> Bool {
        !snapshot.daily.isEmpty || !snapshot.sessions.isEmpty
    }
}
