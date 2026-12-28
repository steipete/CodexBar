import CodexBarCore
import Foundation

struct SpendSourcePublication: Sendable, Equatable {
    enum Role: Sendable, Equatable {
        case subscription
        case enrichment
        case localHistory
    }

    enum State: Sendable, Equatable {
        case loading
        case available
        case confirmedEmpty
        case unavailable
        case staleLastKnown
    }

    let id: String
    let provider: ProviderInstanceID?
    let displayName: String
    let role: Role
    let state: State
    var verifiedScanWindow: OpenCodeGoUsageSnapshot.LocalDailyScan?
}

struct SpendDashboardPublication: Sendable {
    let revision: UInt64
    let generation: UInt64
    let configuration: SpendDashboardConfiguration?
    let loadedAt: Date
    let isRefreshing: Bool
    let inputs: [SpendDashboardModel.ProviderInput]
    let sources: [SpendSourcePublication]

    static let empty = SpendDashboardPublication(
        revision: 0,
        generation: 0,
        configuration: nil,
        loadedAt: .distantPast,
        isRefreshing: false,
        inputs: [],
        sources: [])

    func model(
        requestedDays: Int,
        reportingPeriod: CostReportingPeriod? = nil,
        now: Date,
        calendar: Calendar,
        preferredCurrencyCode: String,
        hiddenSourceIDs: Set<String> = [],
        hideNativeCodexWhenOpenCodexPresent: Bool = false,
        selectedDay: Date? = nil,
        includeOverviewTrend: Bool = false,
        overviewMissingProviderReasons: [ProviderInstanceID: String] = [:],
        providerScope: Set<UsageProvider>? = nil) -> SpendDashboardModel
    {
        let staleSourceIDs = Set(self.sources.compactMap { source in
            source.state == .staleLastKnown ? source.id : nil
        })
        let inputs = self.inputs.filter { input in
            (providerScope.map { scope in input.provider.firstPartyProvider.map(scope.contains) ?? false } ?? true) &&
                !staleSourceIDs.contains(input.id)
        }
        let missing: Set<ProviderInstanceID>? = includeOverviewTrend ? Set((providerScope ?? []).filter { provider in
            let expected = self.coverageSources(
                for: provider,
                hiddenSourceIDs: hiddenSourceIDs,
                hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent)
            let localHistory = self.sources.filter {
                $0.provider == provider.instanceID
                    && $0.role == .localHistory
                    && !hiddenSourceIDs.contains($0.id)
            }
            let candidates = expected + localHistory
            if candidates.isEmpty {
                return self.expectsSubscription(for: provider, hiddenSourceIDs: hiddenSourceIDs)
            }
            return candidates.contains { source in
                source.state != .confirmedEmpty && !inputs.contains { $0.id == source.id }
            }
        }.map(\.instanceID)) : nil
        var verifiedScanWindows: [ProviderInstanceID: OpenCodeGoUsageSnapshot.LocalDailyScan] = [:]
        if includeOverviewTrend {
            if let providerScope {
                for provider in providerScope {
                    let expected = self.coverageSources(
                        for: provider,
                        hiddenSourceIDs: hiddenSourceIDs,
                        hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent)
                    for source in expected where source.state == .available || source.state == .confirmedEmpty {
                        if let scan = source.verifiedScanWindow {
                            verifiedScanWindows[provider.instanceID] = scan
                        }
                    }
                }
            } else {
                for source in self.sources
                    where !hiddenSourceIDs.contains(source.id)
                    && (source.state == .available || source.state == .confirmedEmpty)
                {
                    if let provider = source.provider, let scan = source.verifiedScanWindow {
                        verifiedScanWindows[provider] = scan
                    }
                }
            }
        }
        return SpendDashboardModel.build(
            inputs: inputs,
            requestedDays: requestedDays,
            reportingPeriod: reportingPeriod,
            now: now,
            calendar: calendar,
            preferredCurrencyCode: preferredCurrencyCode,
            hiddenSourceIDs: hiddenSourceIDs,
            hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent,
            overviewMissingProviders: missing,
            overviewMissingProviderReasons: overviewMissingProviderReasons,
            overviewVerifiedScanWindows: verifiedScanWindows,
            selectedDay: selectedDay)
    }

    private func expectsSubscription(for provider: UsageProvider, hiddenSourceIDs: Set<String>) -> Bool {
        !hiddenSourceIDs.contains(provider.rawValue) && !self.sources.contains {
            $0.provider == provider.instanceID &&
                ($0.role == .subscription || ($0.role == .localHistory && !hiddenSourceIDs.contains($0.id)))
        }
    }

    func subscriptionCount(
        providerScope: Set<UsageProvider>,
        hiddenSourceIDs: Set<String> = [],
        hideNativeCodexWhenOpenCodexPresent: Bool = false) -> Int
    {
        providerScope.reduce(into: 0) { count, provider in
            let coverageSources = self.coverageSources(
                for: provider,
                hiddenSourceIDs: hiddenSourceIDs,
                hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent)
            count += coverageSources.count
            if coverageSources.isEmpty, self.expectsSubscription(for: provider, hiddenSourceIDs: hiddenSourceIDs) {
                count += 1
            }
        }
    }

    func knownCostSubscriptionCount(
        model: SpendDashboardModel,
        providerScope: Set<UsageProvider>,
        hiddenSourceIDs: Set<String> = [],
        hideNativeCodexWhenOpenCodexPresent: Bool = false) -> Int
    {
        let knownInputIDs = Set(model.groups.lazy.flatMap(\.providers).compactMap { row in
            row.totalCost == nil ? nil : row.id
        })
        return self.knownSubscriptionCount(
            knownInputIDs: knownInputIDs,
            providerScope: providerScope,
            hiddenSourceIDs: hiddenSourceIDs,
            hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent)
    }

    func knownTokenSubscriptionCount(
        model: SpendDashboardModel,
        providerScope: Set<UsageProvider>,
        hiddenSourceIDs: Set<String> = [],
        hideNativeCodexWhenOpenCodexPresent: Bool = false) -> Int
    {
        let knownInputIDs = Set(model.groups.lazy.flatMap(\.providers).compactMap { row in
            row.totalTokens == nil ? nil : row.id
        })
        return self.knownSubscriptionCount(
            knownInputIDs: knownInputIDs,
            providerScope: providerScope,
            hiddenSourceIDs: hiddenSourceIDs,
            hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent)
    }

    private func knownSubscriptionCount(
        knownInputIDs: Set<String>,
        providerScope: Set<UsageProvider>,
        hiddenSourceIDs: Set<String>,
        hideNativeCodexWhenOpenCodexPresent: Bool) -> Int
    {
        providerScope.reduce(into: 0) { count, provider in
            count += self.coverageSources(
                for: provider,
                hiddenSourceIDs: hiddenSourceIDs,
                hideNativeCodexWhenOpenCodexPresent: hideNativeCodexWhenOpenCodexPresent)
                .count { source in
                    source.state == .confirmedEmpty ||
                        (source.state == .available && knownInputIDs.contains(source.id))
                }
        }
    }

    private func coverageSources(
        for provider: UsageProvider,
        hiddenSourceIDs: Set<String>,
        hideNativeCodexWhenOpenCodexPresent: Bool) -> [SpendSourcePublication]
    {
        let subscriptions = self.sources.filter { $0.provider == provider.instanceID && $0.role == .subscription }
        let rosterSources = subscriptions.filter { !hiddenSourceIDs.contains($0.id) }
        // Provider-specific by design: OpenCodex replaces Codex coverage only with a canonical Codex payload.
        guard provider == .codex else { return rosterSources }
        let visibleOpenCodexInputIDs: Set<String> = Set(self.inputs.compactMap { input -> String? in
            guard input.provider == .codex,
                  input.sourceKind == .openCodex,
                  !hiddenSourceIDs.contains(input.id)
            else { return nil }
            return input.id
        })
        let inputBackedEnrichmentSources = self.sources.filter {
            $0.provider == .codex &&
                $0.role == .enrichment &&
                visibleOpenCodexInputIDs.contains($0.id)
        }
        let canonicalReplacement = inputBackedEnrichmentSources.first {
            $0.id == SpendDashboardModel.openCodexSourceID
        }
        if hideNativeCodexWhenOpenCodexPresent,
           let canonicalReplacement,
           canonicalReplacement.state == SpendSourcePublication.State.available
        {
            return [canonicalReplacement]
        }
        if rosterSources.isEmpty, !inputBackedEnrichmentSources.isEmpty {
            return inputBackedEnrichmentSources
        }
        // Provider-specific by design: only canonical Codex enrichment can replace Codex subscription coverage.
        guard subscriptions.isEmpty,
              !hiddenSourceIDs.contains(SpendDashboardModel.openCodexSourceID),
              let openCodexObservation = self.sources.first(where: {
                  $0.id == SpendDashboardModel.openCodexSourceID &&
                      $0.provider == .codex &&
                      $0.role == .enrichment
              })
        else { return rosterSources }
        return openCodexObservation.state == .confirmedEmpty ? [openCodexObservation] : rosterSources
    }
}
