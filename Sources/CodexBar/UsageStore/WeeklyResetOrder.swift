import CodexBarCore
import Foundation

enum WeeklyResetOrder {
    static func nextReset(in snapshot: UsageSnapshot?, now: Date) -> Date? {
        snapshot?.measuredRateWindows.compactMap { window -> Date? in
            guard window.windowMinutes == 7 * 24 * 60,
                  let reset = window.resetsAt,
                  reset.timeIntervalSinceReferenceDate.isFinite,
                  reset > now
            else { return nil }
            return reset
        }.min()
    }

    static func sorted<Row>(_ rows: [Row], nextReset: (Row) -> Date?) -> [Row] {
        rows.map { (row: $0, reset: nextReset($0)) }
            .sorted { lhs, rhs in
                guard let lhsReset = lhs.reset else { return false }
                guard let rhsReset = rhs.reset else { return true }
                return lhsReset < rhsReset
            }
            .map(\.row)
    }
}

extension UsageStore {
    func providersOrderedByWeeklyReset(_ providers: [ProviderInstanceID], now: Date = .now) -> [ProviderInstanceID] {
        WeeklyResetOrder.sorted(providers) {
            WeeklyResetOrder.nextReset(in: self.menuBarSnapshot(for: $0), now: now)
        }
    }
}
