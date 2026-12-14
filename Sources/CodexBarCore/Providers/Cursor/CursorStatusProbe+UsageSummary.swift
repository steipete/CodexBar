import Foundation

#if os(macOS) || os(Linux)
extension CursorStatusProbe {
    func parseUsageSummary(
        _ summary: CursorUsageSummary,
        userInfo: CursorUserInfo?,
        rawJSON: String?,
        requestUsage: CursorUsageResponse? = nil,
        sandUsage: CursorSandUsageStatus? = nil,
        unifiedUsage: CursorUnifiedUsageStatus? = nil,
        identityFallback: CursorSessionIdentity? = nil,
        teamBudget: CursorTeamSpend.Budget? = nil) -> CursorStatusSnapshot
    {
        let teamBudget = summary.isTeamPlan ? teamBudget : nil
        let plan = summary.individualUsage?.plan
        /// Plan amounts default to zero. Personal and pooled caps need both fields.
        func cap(_ used: Int?, _ limit: Int?) -> (used: Int, limit: Int)? {
            guard let used, let limit else { return nil }
            return (used, limit)
        }
        func percent(_ budget: (used: Int, limit: Int)?) -> Double? {
            guard let budget, budget.limit > 0 else { return nil }
            return UsagePercent(used: Double(budget.used), limit: Double(budget.limit)).displayClamped
        }
        let planCents = (used: plan?.used ?? 0, limit: plan?.limit ?? 0)
        let overall = cap(summary.individualUsage?.overall?.used, summary.individualUsage?.overall?.limit)
        let pooled = cap(summary.teamUsage?.pooled?.used, summary.teamUsage?.pooled?.limit)

        // Cursor already reports percentage units, including fractions below 1%.
        let autoPercent = teamBudget == nil ? plan?.autoPercentUsed.map { UsagePercent(raw: $0).displayClamped } : nil
        let apiPercent = teamBudget == nil ? plan?.apiPercentUsed.map { UsagePercent(raw: $0).displayClamped } : nil
        let planPercentUsed: Double = if let teamBudget {
            UsagePercent(used: teamBudget.usedUSD, limit: teamBudget.limitUSD).displayClamped
        } else if let total = plan?.totalPercentUsed {
            UsagePercent(raw: total).displayClamped
        } else if let autoPercent, let apiPercent {
            (autoPercent + apiPercent) / 2
        } else {
            autoPercent ?? apiPercent ?? percent(planCents) ?? percent(overall) ?? percent(pooled) ?? 0
        }

        // Unlike percentages, dollars can come from a cap with a zero limit.
        let cents = planCents.limit > 0 || planCents.used > 0 ? planCents : overall ?? pooled ?? (used: 0, limit: 0)
        let personal = summary.individualUsage?.onDemand
        let team = summary.teamUsage?.onDemand
        let requests = teamBudget == nil ? requestUsage?.gpt4 : nil
        return CursorStatusSnapshot(
            planPercentUsed: planPercentUsed,
            autoPercentUsed: autoPercent,
            apiPercentUsed: apiPercent,
            planUsedUSD: teamBudget?.usedUSD ?? Double(cents.used) / 100,
            planLimitUSD: teamBudget?.limitUSD ?? Double(cents.limit) / 100,
            onDemandUsedUSD: Double(personal?.used ?? 0) / 100,
            onDemandLimitUSD: personal?.limit.map { Double($0) / 100 },
            teamOnDemandUsedUSD: team?.used.map { Double($0) / 100 },
            teamOnDemandLimitUSD: team?.limit.map { Double($0) / 100 },
            billingCycleStart: ISO8601DateParser.parse(summary.billingCycleStart),
            billingCycleEnd: ISO8601DateParser.parse(summary.billingCycleEnd),
            membershipType: summary.membershipType,
            accountEmail: userInfo?.email ?? identityFallback?.email,
            accountID: userInfo?.sub ?? identityFallback?.subject,
            accountName: userInfo?.name,
            rawJSON: rawJSON,
            sandUsage: sandUsage,
            unifiedUsage: summary.usesUnifiedPersonalBilling ? unifiedUsage : nil,
            requestsUsed: requests?.numRequestsTotal ?? requests?.numRequests,
            requestsLimit: requests?.maxRequestUsage)
    }
}
#endif
