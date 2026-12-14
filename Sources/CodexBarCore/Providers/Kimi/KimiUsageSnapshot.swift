import Foundation

public struct KimiUsageSnapshot: Sendable {
    public let weekly: KimiUsageDetail?
    public let rateLimit: KimiUsageDetail?
    var rateLimitWindow: KimiWindow?
    var subscriptionBalance: KimiCreditBalance?
    var subscriptionCodeWeeklyLimit: KimiSubscriptionRateLimit?
    var giftBalances: [KimiCreditBalance]?
    var codeUsagePools: KimiCodeUsagePools?
    public internal(set) var planName: String?
    public let updatedAt: Date

    private static func usageCounts(_ detail: KimiUsageDetail) -> (used: Int, limit: Int, isReliable: Bool)? {
        guard let limit = Int(detail.limit), limit > 0 else { return nil }

        // Used is authoritative and may exceed the limit during overage; remaining must describe a valid balance.
        if let used = detail.used.flatMap(Int.init), used >= 0 {
            return (used, limit, true)
        }

        if let remaining = detail.remaining.flatMap(Int.init), (0...limit).contains(remaining) {
            return (limit - remaining, limit, true)
        }

        // Preserve the legacy 0% gauge for a valid limit, but withhold duration so invalid counters cannot create pace.
        return (0, limit, false)
    }

    private static func quotaWindow(
        _ pool: KimiRatioPool?,
        detail: KimiUsageDetail?,
        minutes: Int,
        countWindowMinutes: Int?,
        description: (Int, Int, Int?) -> String) -> RateWindow?
    {
        let ratio = pool?.window(minutes: minutes)
        guard let detail, let counts = Self.usageCounts(detail) else { return ratio }
        let duration = counts.isReliable ? countWindowMinutes : nil
        let percent = (Double(counts.used) / Double(counts.limit) * 100).clamped(to: 0...100)
        // Only a higher count reading from the same period can override a ratio.
        if let ratio, duration != minutes || percent <= ratio.usedPercent { return ratio }
        let reset = ISO8601DateParser.parse(detail.resetTime)
        // Legacy and ratio reset clocks can differ by about 1.45 seconds.
        if let ratio {
            guard let reset, let ratioReset = ratio.resetsAt,
                  abs(reset.timeIntervalSince(ratioReset)) <= 2 else { return ratio }
        }
        return RateWindow(
            usedPercent: percent,
            windowMinutes: duration,
            resetsAt: reset,
            resetDescription: description(counts.used, counts.limit, duration))
    }

    private static func rateLimitDescription(used: Int, limit: Int, windowMinutes: Int?) -> String {
        guard let windowMinutes else { return "Rate: \(used)/\(limit)" }
        if windowMinutes.isMultiple(of: 60) {
            let hours = windowMinutes / 60
            return "Rate: \(used)/\(limit) per \(hours) \(hours == 1 ? "hour" : "hours")"
        }
        return "Rate: \(used)/\(limit) per \(windowMinutes) \(windowMinutes == 1 ? "minute" : "minutes")"
    }
}

extension KimiUsageSnapshot {
    public init(weekly: KimiUsageDetail?, rateLimit: KimiUsageDetail?, updatedAt: Date) {
        self.init(weekly: weekly, rateLimit: rateLimit, subscriptionBalance: nil, updatedAt: updatedAt)
    }

    public func toUsageSnapshot() -> UsageSnapshot {
        let weeklyWindow = Self.quotaWindow(
            self.codeUsagePools?.weekly,
            detail: self.weekly,
            minutes: KimiProviderDescriptor.weeklyWindowMinutes,
            countWindowMinutes: KimiProviderDescriptor.weeklyWindowMinutes,
            description: { used, limit, _ in "\(used)/\(limit) requests" })
        let rateLimitWindow = Self.quotaWindow(
            self.codeUsagePools?.session,
            detail: self.rateLimit,
            minutes: KimiProviderDescriptor.sessionWindowMinutes,
            countWindowMinutes: self.rateLimitWindow.map(\.durationMinutes)
                ?? KimiProviderDescriptor.sessionWindowMinutes,
            description: Self.rateLimitDescription)

        let monthlyPool = self.monthlyPool()
        let monthlyWindow = monthlyPool.map {
            NamedRateWindow(id: "kimi-monthly", title: "Total usage", window: $0.window)
        }

        let subscriptionCodeWeeklyWindow = self.subscriptionCodeWeeklyLimit.flatMap { limit -> NamedRateWindow? in
            guard limit.enabled != false, let ratio = limit.ratio, ratio.isFinite else { return nil }
            let window = RateWindow(
                usedPercent: (ratio * 100).clamped(to: 0...100),
                windowMinutes: KimiProviderDescriptor.weeklyWindowMinutes,
                resetsAt: ISO8601DateParser.parse(limit.resetTime),
                resetDescription: nil)
            guard !Self.isEquivalentToWeeklyWindow(window, weeklyWindow: weeklyWindow) else { return nil }
            return NamedRateWindow(id: "kimi-code-7d", title: "Code 7-day", window: window)
        }

        let extraRateWindows = [monthlyWindow, subscriptionCodeWeeklyWindow].compactMap(\.self)
        return UsageSnapshot(
            primary: weeklyWindow,
            secondary: rateLimitWindow,
            extraRateWindows: extraRateWindows.isEmpty ? nil : extraRateWindows,
            details: Self.monthlyBreakdownDetails(
                usedRatio: monthlyPool?.usedRatio,
                codeUsedRatio: monthlyPool?.codeUsedRatio) + self.giftDetails(),
            updatedAt: self.updatedAt,
            identity: ProviderIdentitySnapshot(
                providerID: .kimi,
                accountEmail: nil,
                accountOrganization: nil,
                loginMethod: self.planName))
    }

    /// The shared monthly pool behind Total usage, with the Kimi Code share reported by the same source.
    private func monthlyPool() -> (window: RateWindow, usedRatio: Double, codeUsedRatio: Double?)? {
        if let pool = self.codeUsagePools?.monthly,
           let usedRatio = pool.usedRatio,
           let window = pool.window(minutes: ProviderPaceCapability.monthlyWindowSentinelMinutes)
        {
            return (window, usedRatio, self.codeUsagePools?.monthlyCode?.usedRatio)
        }
        guard let balance = self.subscriptionBalance else { return nil }
        // Total usage = shared subscription pool (`amountUsedRatio`), not the Code-only
        // `kimiCodeUsedRatio`: the pool is shared across features, so amountUsedRatio is the
        // real "subscription remaining". Matches the official "Total usage" lane.
        guard balance.feature == nil || balance.feature == "FEATURE_OMNI",
              balance.type == nil || balance.type == "SUBSCRIPTION",
              let ratio = balance.amountUsedRatio, ratio.isFinite else { return nil }
        let window = RateWindow(
            usedPercent: (ratio * 100).clamped(to: 0...100),
            windowMinutes: ProviderPaceCapability.monthlyWindowSentinelMinutes,
            resetsAt: ISO8601DateParser.parse(balance.expireTime),
            resetDescription: nil)
        return (window, ratio, balance.kimiCodeUsedRatio)
    }

    /// Splits Total usage into Kimi Code and everything else drawing on the same pool (chat, agents, ...).
    /// Both shares consume one limit, so they stay detail rows instead of becoming extra quota windows.
    private static func monthlyBreakdownDetails(usedRatio: Double?, codeUsedRatio: Double?) -> [ProviderDetailSection] {
        guard let usedRatio, usedRatio >= 0,
              let codeUsedRatio, codeUsedRatio.isFinite, codeUsedRatio >= 0 else { return [] }
        let rows = [
            ("kimi-monthly-code", "Kimi Code", codeUsedRatio),
            ("kimi-monthly-other", "Other features", max(0, usedRatio - codeUsedRatio)),
        ].map { id, label, ratio in
            ProviderDetailSection.Row.makeRow(
                id: id,
                label: label,
                value: "\(UsageFormatter.percentString(ratio * 100)) used",
                progress: try? .init(used: ratio, total: 1))
        }
        return [.makeSection(title: "Total usage", rows: rows)]
    }

    /// Gifts expire without replenishing and are independent of the monthly blocking quota.
    private func giftDetails() -> [ProviderDetailSection] {
        let rows = (self.giftBalances ?? []).compactMap { balance -> ProviderDetailSection.Row? in
            guard balance.feature == nil || balance.feature == "FEATURE_OMNI",
                  balance.type == nil || balance.type == "GIFT",
                  let ratio = balance.amountUsedRatio, ratio.isFinite, ratio >= 0 else { return nil }
            let expiresAt = ISO8601DateParser.parse(balance.expireTime)
            if let expiresAt, expiresAt <= self.updatedAt { return nil }
            let name = balance.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .makeRow(
                label: name.flatMap { $0.isEmpty ? nil : $0 } ?? "Bonus credits",
                value: "\(UsageFormatter.percentString((1 - ratio) * 100)) left",
                secondaryValue: expiresAt
                    .map { "Expires \($0.formatted(date: .abbreviated, time: .shortened))" },
                progress: try? .init(used: ratio, total: 1))
        }
        return rows.isEmpty ? [] : [.makeSection(title: "Bonus credits", rows: rows)]
    }

    private static func isEquivalentToWeeklyWindow(_ window: RateWindow, weeklyWindow: RateWindow?) -> Bool {
        // Suppress only on positive evidence: unreliable weekly counters deliberately withhold
        // windowMinutes, and two lanes without reset timestamps cannot be proven to be the same quota.
        guard let weeklyWindow, weeklyWindow.windowMinutes != nil,
              abs(window.usedPercent - weeklyWindow.usedPercent) <= 1, let codeReset = window.resetsAt,
              let weeklyReset = weeklyWindow.resetsAt else { return false }
        return abs(codeReset.timeIntervalSince(weeklyReset)) <= 5 * 60
    }
}
