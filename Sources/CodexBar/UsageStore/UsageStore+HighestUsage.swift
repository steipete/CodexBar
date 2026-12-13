import CodexBarCore
import Foundation

@MainActor
extension UsageStore {
    /// Returns the enabled candidate closest to depletion, using the same forecast as Auto.
    /// Excludes providers that are fully rate-limited.
    func providerWithHighestUsage(
        candidateProviders: [UsageProvider]? = nil,
        usageSource: (@MainActor (UsageProvider) -> MenuBarUsageSource)? = nil,
        now: Date = Date())
        -> (provider: UsageProvider, usedPercent: Double)?
    {
        let candidateSet = candidateProviders.map(Set.init)
        var highest: (provider: UsageProvider, selection: AutomaticQuotaSelection.Selection)?
        for provider in self.enabledFirstPartyProvidersForDisplay() {
            guard candidateSet?.contains(provider) ?? true else { continue }
            let source = usageSource?(provider) ?? .local(self.menuBarSnapshot(for: provider.instanceID))
            guard self.isEnabled(provider) || source.isFleet,
                  let snapshot = source.snapshot else { continue }
            let preference = self.settings.menuBarMetricPreference(for: provider, snapshot: snapshot)
            let automatic = preference == .automatic
            // Provider-specific by design: Codex projection retains source pace slots after lane reclassification.
            let selection: AutomaticQuotaSelection.Selection? = if provider == .codex, automatic, !source.isFleet {
                self.codexConsumerProjection(
                    surface: .menuBar,
                    snapshotOverride: snapshot,
                    now: now).automaticMenuBarSelection()
            } else if let window = self.menuBarMetricWindowForHighestUsage(
                provider: provider,
                snapshot: snapshot,
                effectivePreference: preference,
                includeLocalDerivedData: !source.isFleet,
                now: now)
            {
                AutomaticQuotaSelection.selection(
                    candidate: .init(
                        window: window,
                        paceSlot: automatic ? AutomaticQuotaSelection.paceSlot(for: window, in: snapshot) : nil),
                    provider: provider,
                    now: now,
                    dataConfidence: snapshot.dataConfidence)
            } else {
                nil
            }
            guard let selection else { continue }
            if selection.window.usedPercent >= 100, self.shouldExcludeFromHighestUsage(
                provider: provider,
                snapshot: snapshot,
                effectivePreference: preference,
                includeLocalDerivedData: !source.isFleet,
                now: now)
            {
                continue
            }
            let priority = automatic
                ? selection
                : AutomaticQuotaSelection.Selection(candidate: selection.candidate, eta: nil)
            if highest.map({ AutomaticQuotaSelection.precedes($0.selection, priority) }) ?? true {
                highest = (provider, priority)
            }
        }
        return highest.map { ($0.provider, $0.selection.window.usedPercent) }
    }

    private func menuBarMetricWindowForHighestUsage(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        effectivePreference: MenuBarMetricPreference,
        includeLocalDerivedData: Bool,
        now: Date) -> RateWindow?
    {
        // Provider-specific by design: these paths depend on live Codex projection and Antigravity user policy.
        if provider == .antigravity,
           effectivePreference == .automatic,
           !self.settings.antigravityPrioritizeExhaustedQuotas
        {
            return Self.mostConstrainedAntigravityQuotaSummaryWindow(snapshot: snapshot)
        }
        if includeLocalDerivedData, provider == .codex {
            return self.codexMenuBarMetricWindow(snapshot: snapshot, now: now)
        }
        return MenuBarMetricWindowResolver.rateWindow(
            preference: effectivePreference,
            provider: provider,
            snapshot: snapshot,
            supportsAverage: self.settings.menuBarMetricSupportsAverage(for: provider),
            antigravityPrioritizeExhaustedQuotas: self.settings.antigravityPrioritizeExhaustedQuotas,
            now: now)
    }

    private func shouldExcludeFromHighestUsage(
        provider: UsageProvider,
        snapshot: UsageSnapshot,
        effectivePreference: MenuBarMetricPreference,
        includeLocalDerivedData: Bool,
        now: Date)
        -> Bool
    {
        // Provider-specific by design: exclusion mirrors each provider's multi-lane resolver and optional quotas.
        if provider == .codex || provider == .claude, effectivePreference == .primaryAndSecondary {
            if provider == .codex,
               self.codexConsumerProjection(
                   surface: includeLocalDerivedData ? .menuBar : .overrideCard,
                   snapshotOverride: snapshot,
                   now: now).hasBindingWeeklyCap
            {
                return true
            }
            // A Claude spend-limit-only snapshot has no real session/weekly lanes; the metric resolves to
            // the spend-limit window, so reaching here (metricPercent >= 100) means the spend limit itself
            // is exhausted. Mirror that resolver fallback and exclude, instead of inspecting the raw 0%
            // placeholder primary that would otherwise keep it eligible.
            if provider == .claude, MenuBarMetricWindowResolver.claudeSpendLimitWindow(snapshot: snapshot) != nil {
                return true
            }
            // Ignore synthesized placeholder lanes (e.g. Claude web's null `five_hour` 0% session) so a
            // fully exhausted weekly-only account is excluded rather than kept eligible by a phantom 0%.
            return [snapshot.primary, snapshot.secondary]
                .compactMap(\.self)
                .allSatisfy { $0.isSyntheticPlaceholder || $0.usedPercent >= 100 }
        }
        if provider == .antigravity, effectivePreference == .automatic {
            if self.settings.antigravityPrioritizeExhaustedQuotas {
                return MenuBarMetricWindowResolver.antigravityQuotaSummaryFamiliesAreAllBlocked(snapshot: snapshot)
            }
            let windows = Self.antigravityRenderedQuotaSummaryWindows(snapshot: snapshot)
            return windows.allSatisfy { $0.usedPercent >= 100 }
        }
        if provider == .copilot,
           effectivePreference == .automatic,
           let primary = snapshot.primary,
           let secondary = snapshot.secondary
        {
            // In automatic mode Copilot can have one depleted lane while another still has quota.
            return primary.usedPercent >= 100 && secondary.usedPercent >= 100
        }
        func allWindowsExhausted() -> Bool {
            [snapshot.primary, snapshot.secondary, snapshot.tertiary]
                .compactMap(\.self).allSatisfy { $0.usedPercent >= 100 }
        }
        if provider == .cursor,
           effectivePreference == .automatic
        {
            return allWindowsExhausted()
        }
        if effectivePreference == .automatic,
           MenuBarMetricWindowResolver.automaticSelectionPrioritizesExhaustedWindow(for: provider)
        {
            return allWindowsExhausted()
        }
        return true
    }

    private nonisolated static func mostConstrainedAntigravityQuotaSummaryWindow(
        snapshot: UsageSnapshot)
        -> RateWindow?
    {
        let windows = self.antigravityRenderedQuotaSummaryWindows(snapshot: snapshot)

        let usableWindows = windows.filter { $0.usedPercent < 100 }
        if let maxUsable = usableWindows.max(by: { $0.usedPercent < $1.usedPercent }) {
            return maxUsable
        }
        return windows.max(by: { $0.usedPercent < $1.usedPercent })
    }

    private nonisolated static func antigravityRenderedQuotaSummaryWindows(
        snapshot: UsageSnapshot)
        -> [RateWindow]
    {
        let windows = IconRemainingResolver.resolvedWindows(snapshot: snapshot, style: .antigravity)
        return [windows.primary, windows.secondary].compactMap(\.self)
    }
}
