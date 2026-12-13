import CodexBarCore
import Foundation

/// Reset-time backfill for Codex rate windows: rebuilds raw snapshot slots from cached lane data so
/// missing reset timestamps survive refreshes without disturbing fresh quota values.
extension UsageStore {
    nonisolated static func codexPlanChanged(from previous: UsageSnapshot?, to current: UsageSnapshot) -> Bool {
        guard let previousPlan = CodexWeeklyResetConfirmation.normalizedPlan(previous),
              let currentPlan = CodexWeeklyResetConfirmation.normalizedPlan(current)
        else { return false }
        return previousPlan != currentPlan
    }

    nonisolated static func codexBackfillingResetWindows(
        _ snapshot: UsageSnapshot,
        from cached: UsageSnapshot) -> UsageSnapshot
    {
        guard !self.codexPlanChanged(from: cached, to: snapshot) else { return snapshot }
        let primary = self.codexBackfilledSlotWindow(
            slotWindow: snapshot.primary,
            lane: .session,
            snapshot: snapshot,
            cached: cached)
        let secondary = self.codexBackfilledSlotWindow(
            slotWindow: snapshot.secondary,
            lane: .weekly,
            snapshot: snapshot,
            cached: cached)
        guard primary != snapshot.primary || secondary != snapshot.secondary else { return snapshot }
        return snapshot.with(primary: primary, secondary: secondary)
    }

    /// Rebuilds one raw snapshot slot during reset backfill. Monthly-classified windows live outside
    /// the session/weekly lane lookup, so a fresh 30-day window must be preserved in place (with its
    /// own reset backfill) instead of being dropped or overwritten by a stale cached lane window.
    private nonisolated static func codexBackfilledSlotWindow(
        slotWindow: RateWindow?,
        lane: CodexConsumerProjection.RateLane,
        snapshot: UsageSnapshot,
        cached: UsageSnapshot) -> RateWindow?
    {
        if let slotWindow, slotWindow.windowMinutes == CodexConsumerProjection.monthlyWindowMinutes {
            return self.codexBackfillingResetWindow(slotWindow, from: self.monthlyRateWindow(in: cached))
        }
        return self.codexBackfillingResetWindow(
            CodexConsumerProjection.sourceRateWindow(for: lane, snapshot: snapshot),
            from: CodexConsumerProjection.sourceRateWindow(for: lane, snapshot: cached))
    }

    nonisolated static func codexMergedResetBackfillSnapshot(
        _ snapshots: [UsageSnapshot],
        now: Date = Date()) -> UsageSnapshot?
    {
        func preferred(_ lane: CodexConsumerProjection.RateLane) -> RateWindow? {
            // Equal observation times favor the later input. Monthly can also occupy the tertiary slot.
            var best: (window: RateWindow, updatedAt: Date)?
            for snapshot in snapshots {
                let window = lane == .monthly
                    ? Self.monthlyRateWindow(in: snapshot)
                    : CodexConsumerProjection.sourceRateWindow(for: lane, snapshot: snapshot)
                guard let window, (window.resetsAt ?? .distantPast) > now else { continue }
                if let best, best.updatedAt != snapshot.updatedAt, !(best.updatedAt < snapshot.updatedAt) {
                    continue
                }
                best = (window, snapshot.updatedAt)
            }
            return best?.window
        }

        var primary = preferred(.session)
        var secondary = preferred(.weekly)
        let monthly = preferred(.monthly)
        if let monthly, let monthlyReset = monthly.resetsAt {
            if primary == nil {
                primary = monthly
            } else if secondary == nil {
                secondary = monthly
            } else if let primaryReset = primary?.resetsAt, monthlyReset > primaryReset {
                primary = monthly
            } else if let secondaryReset = secondary?.resetsAt, monthlyReset > secondaryReset {
                secondary = monthly
            }
        }
        guard primary != nil || secondary != nil else { return nil }
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            updatedAt: snapshots.map(\.updatedAt).max() ?? now)
    }

    private nonisolated static func monthlyRateWindow(in snapshot: UsageSnapshot) -> RateWindow? {
        [snapshot.primary, snapshot.secondary, snapshot.tertiary]
            .compactMap(\.self)
            .first { $0.windowMinutes == CodexConsumerProjection.monthlyWindowMinutes }
    }

    private nonisolated static func codexBackfillingResetWindow(
        _ window: RateWindow?,
        from cached: RateWindow?) -> RateWindow?
    {
        guard let cached,
              let resetsAt = cached.resetsAt,
              resetsAt > Date()
        else {
            return window
        }
        if let window {
            return window.backfillingResetTime(from: cached)
        }
        guard let windowMinutes = cached.windowMinutes, windowMinutes > 0 else { return nil }
        return RateWindow(
            usedPercent: cached.usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt,
            resetDescription: cached.resetDescription)
    }
}

extension ProviderFetchOutcome {
    nonisolated func backfillingCodexResetWindows(from cached: UsageSnapshot?) -> ProviderFetchOutcome {
        guard let cached, case let .success(result) = self.result else { return self }
        return self.replacingUsage(UsageStore.codexBackfillingResetWindows(
            result.usage.scoped(to: .codex),
            from: cached))
    }
}
