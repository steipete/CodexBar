import CodexBarCore
import Foundation

extension UsageStore {
    private struct ResetBoundaryRefreshCandidate {
        var refreshAt: Date
        var boundaryRefreshAt: Date
    }

    func scheduleResetBoundaryRefreshIfNeeded(
        normalRefreshInterval: TimeInterval?,
        now: Date = Date())
    {
        let minimumAutomaticRefreshInterval = self.settings.backgroundWorkLowPowerModeEnabled
            ? BackgroundWorkPowerPolicy.lowPowerMinimumInterval
            : nil
        guard let candidate = Self.nextResetBoundaryRefreshCandidate(
            snapshots: self.snapshots,
            normalRefreshInterval: normalRefreshInterval,
            minimumAutomaticRefreshInterval: minimumAutomaticRefreshInterval,
            attemptedBoundaryRefreshes: self.attemptedResetBoundaryRefreshes,
            now: now)
        else {
            self.cancelResetBoundaryRefresh()
            return
        }

        let refreshAt = candidate.refreshAt
        if let scheduledResetBoundaryRefreshAt,
           abs(scheduledResetBoundaryRefreshAt.timeIntervalSince(refreshAt)) < 1
        {
            return
        }

        self.cancelResetBoundaryRefresh()
        self.scheduledResetBoundaryRefreshAt = refreshAt
        self.resetBoundaryRefreshTask = Task.detached(priority: .utility) { [weak self] in
            let delay = max(0, refreshAt.timeIntervalSince(Date()))
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await self?.runResetBoundaryRefresh(boundaryRefreshAt: candidate.boundaryRefreshAt)
        }
    }

    func runResetBoundaryRefresh(boundaryRefreshAt: Date) async {
        self.resetBoundaryRefreshTask = nil
        self.scheduledResetBoundaryRefreshAt = nil
        guard Self.shouldRecordResetBoundaryAttempt(isRefreshing: self.isRefreshing) else { return }
        // Mark the boundary before the pass so runRefresh cannot schedule the same stale boundary again.
        self.recordAttemptedResetBoundaryRefresh(boundaryRefreshAt)
        await self.runRefresh(
            startupConnectivityRetryAttempt: nil,
            waitForRefreshAvailability: true)
    }

    private func recordAttemptedResetBoundaryRefresh(_ refreshAt: Date) {
        self.attemptedResetBoundaryRefreshes.insert(refreshAt)
        if self.attemptedResetBoundaryRefreshes.count > 64,
           let oldest = self.attemptedResetBoundaryRefreshes.min()
        {
            self.attemptedResetBoundaryRefreshes.remove(oldest)
        }
    }

    func cancelResetBoundaryRefresh() {
        self.resetBoundaryRefreshTask?.cancel()
        self.resetBoundaryRefreshTask = nil
        self.scheduledResetBoundaryRefreshAt = nil
    }

    nonisolated static func nextResetBoundaryRefreshDate(
        snapshots: [ProviderInstanceID: UsageSnapshot],
        normalRefreshInterval: TimeInterval?,
        minimumAutomaticRefreshInterval: TimeInterval? = nil,
        attemptedBoundaryRefreshes: Set<Date> = [],
        now: Date)
        -> Date?
    {
        self.nextResetBoundaryRefreshCandidate(
            snapshots: snapshots,
            normalRefreshInterval: normalRefreshInterval,
            minimumAutomaticRefreshInterval: minimumAutomaticRefreshInterval,
            attemptedBoundaryRefreshes: attemptedBoundaryRefreshes,
            now: now)?
            .refreshAt
    }

    nonisolated static func shouldRecordResetBoundaryAttempt(isRefreshing: Bool) -> Bool {
        !isRefreshing
    }

    private nonisolated static func nextResetBoundaryRefreshCandidate(
        snapshots: [ProviderInstanceID: UsageSnapshot],
        normalRefreshInterval: TimeInterval?,
        minimumAutomaticRefreshInterval: TimeInterval?,
        attemptedBoundaryRefreshes: Set<Date> = [],
        now: Date)
        -> ResetBoundaryRefreshCandidate?
    {
        guard let normalRefreshInterval else { return nil }
        let normalRefreshDate = now.addingTimeInterval(normalRefreshInterval)
        let minimumDelay = max(Self.resetBoundaryRefreshMinimumDelaySeconds, minimumAutomaticRefreshInterval ?? 0)
        let earliest = now.addingTimeInterval(minimumDelay)
        guard earliest <= normalRefreshDate else { return nil }
        var next: ResetBoundaryRefreshCandidate?
        for snapshot in snapshots.values {
            for window in snapshot.allRateWindows() {
                guard let resetsAt = window.resetsAt else { continue }
                let boundary = resetsAt.addingTimeInterval(Self.resetBoundaryRefreshGraceSeconds)
                guard snapshot.updatedAt < boundary, boundary <= normalRefreshDate,
                      !attemptedBoundaryRefreshes.contains(boundary) else { continue }
                let refreshAt = max(boundary, earliest)
                if let next, next.refreshAt <= refreshAt { continue }
                next = ResetBoundaryRefreshCandidate(refreshAt: refreshAt, boundaryRefreshAt: boundary)
            }
        }
        return next
    }
}

extension UsageSnapshot {
    fileprivate func allRateWindows() -> [RateWindow] {
        [self.primary, self.secondary, self.tertiary].compactMap(\.self) +
            (self.extraRateWindows?.map(\.window) ?? [])
    }
}
