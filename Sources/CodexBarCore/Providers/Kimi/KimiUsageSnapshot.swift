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
        if let rawUsed = detail.used,
           let used = Int(rawUsed),
           used >= 0
        {
            return (used, limit, true)
        }

        if let rawRemaining = detail.remaining,
           let remaining = Int(rawRemaining),
           (0...limit).contains(remaining)
        {
            return (limit - remaining, limit, true)
        }

        // Preserve the legacy 0% gauge for a valid limit, but withhold duration so invalid counters cannot create pace.
        return (0, limit, false)
    }

    private func resolvedRatioWindow(
        _ pool: KimiRatioPool?,
        detail: KimiUsageDetail?,
        minutes: Int,
        countWindowMinutes: Int?) -> RateWindow?
    {
        guard let window = pool?.window(minutes: minutes) else { return nil }
        // Conflicting readings for the same period use the more-exhausted quota.
        // Legacy and ratio reset clocks can differ by about 1.45 seconds.
        if countWindowMinutes == minutes,
           let detail,
           let counts = Self.usageCounts(detail), counts.isReliable,
           (Double(counts.used) / Double(counts.limit) * 100).clamped(to: 0...100) > window.usedPercent,
           let countReset = ISO8601DateParser.parse(detail.resetTime),
           let ratioReset = window.resetsAt,
           abs(countReset.timeIntervalSince(ratioReset)) <= 2
        {
            return nil
        }
        return window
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
        // Prefer ratio pools unless matching counters report more usage.
        let weeklyWindow = self.resolvedRatioWindow(
            self.codeUsagePools?.weekly,
            detail: self.weekly,
            minutes: KimiProviderDescriptor.weeklyWindowMinutes,
            countWindowMinutes: KimiProviderDescriptor.weeklyWindowMinutes)
            ?? self.weekly.flatMap { weekly -> RateWindow? in
                guard let counts = Self.usageCounts(weekly) else { return nil }
                return RateWindow(
                    usedPercent: (Double(counts.used) / Double(counts.limit) * 100).clamped(to: 0...100),
                    windowMinutes: counts.isReliable ? KimiProviderDescriptor.weeklyWindowMinutes : nil,
                    resetsAt: ISO8601DateParser.parse(weekly.resetTime),
                    resetDescription: "\(counts.used)/\(counts.limit) requests")
            }

        // Parse rate limit if available
        let rateLimitWindow = self.resolvedRatioWindow(
            self.codeUsagePools?.session,
            detail: self.rateLimit,
            minutes: KimiProviderDescriptor.sessionWindowMinutes,
            countWindowMinutes: self.rateLimitWindow.map(\.durationMinutes)
                ?? KimiProviderDescriptor.sessionWindowMinutes)
            ?? self.rateLimit.flatMap { rateLimit -> RateWindow? in
                guard let counts = Self.usageCounts(rateLimit) else { return nil }
                let apiWindowMinutes = self.rateLimitWindow.map(\.durationMinutes)
                    ?? KimiProviderDescriptor.sessionWindowMinutes
                let windowMinutes = counts.isReliable ? apiWindowMinutes : nil
                return RateWindow(
                    usedPercent: (Double(counts.used) / Double(counts.limit) * 100).clamped(to: 0...100),
                    windowMinutes: windowMinutes,
                    resetsAt: ISO8601DateParser.parse(rateLimit.resetTime),
                    resetDescription: Self.rateLimitDescription(
                        used: counts.used,
                        limit: counts.limit,
                        windowMinutes: windowMinutes))
            }

        let monthlyPool = self.monthlyPool()
        let monthlyWindow = monthlyPool.map {
            NamedRateWindow(id: "kimi-monthly", title: "Total usage", window: $0.window)
        }

        let subscriptionCodeWeeklyWindow = self.subscriptionCodeWeeklyLimit.flatMap { limit -> NamedRateWindow? in
            guard limit.enabled != false else { return nil }
            guard let ratio = limit.ratio, ratio.isFinite else { return nil }
            let window = RateWindow(
                usedPercent: (ratio * 100).clamped(to: 0...100),
                windowMinutes: KimiProviderDescriptor.weeklyWindowMinutes,
                resetsAt: ISO8601DateParser.parse(limit.resetTime),
                resetDescription: nil)
            return NamedRateWindow(id: "kimi-code-7d", title: "Code 7-day", window: window)
        }

        // The membership 7-day Code ratio and the FEATURE_CODING weekly detail report the same
        // underlying quota through two endpoints. When they agree, the extra row only duplicates
        // the primary lane, so keep it just for the cases where it genuinely diverges.
        let showsDistinctCodeWeeklyWindow = subscriptionCodeWeeklyWindow.map { codeWeekly in
            !Self.isEquivalentToWeeklyWindow(codeWeekly.window, weeklyWindow: weeklyWindow)
        } ?? false

        let extraRateWindows = [
            monthlyWindow,
            showsDistinctCodeWeeklyWindow ? subscriptionCodeWeeklyWindow : nil,
        ].compactMap(\.self)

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
        guard balance.feature == nil || balance.feature == "FEATURE_OMNI" else { return nil }
        guard balance.type == nil || balance.type == "SUBSCRIPTION" else { return nil }
        guard let ratio = balance.amountUsedRatio, ratio.isFinite else { return nil }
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
                value: UsageFormatter.canonicalUsageLine(
                    remaining: (1 - ratio) * 100,
                    used: ratio * 100,
                    showUsed: true),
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
                value: UsageFormatter.canonicalUsageLine(
                    remaining: (1 - ratio) * 100,
                    used: ratio * 100,
                    showUsed: false),
                secondaryValue: expiresAt
                    .map { "Expires \($0.formatted(date: .abbreviated, time: .shortened))" },
                progress: try? .init(used: ratio, total: 1))
        }
        return rows.isEmpty ? [] : [.makeSection(title: "Bonus credits", rows: rows)]
    }

    private static func isEquivalentToWeeklyWindow(_ window: RateWindow, weeklyWindow: RateWindow?) -> Bool {
        // Suppress only on positive evidence: unreliable weekly counters deliberately withhold
        // windowMinutes, and two lanes without reset timestamps cannot be proven to be the same quota.
        guard let weeklyWindow, weeklyWindow.windowMinutes != nil else { return false }
        guard abs(window.usedPercent - weeklyWindow.usedPercent) <= 1 else { return false }
        guard let codeReset = window.resetsAt, let weeklyReset = weeklyWindow.resetsAt else { return false }
        return abs(codeReset.timeIntervalSince(weeklyReset)) <= 5 * 60
    }
}
