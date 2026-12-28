import Foundation

public enum OpenCodexUsageFanOut {
    public static func snapshotsBySubscription(
        entries: [OpenCodexUsageEntry],
        now: Date,
        historyDays: Int,
        calendar: Calendar,
        customPricing: CostUsageCustomPricing = .empty) -> [UsageProvider: CostUsageTokenSnapshot]
    {
        var grouped: [UsageProvider: [OpenCodexUsageEntry]] = [:]
        for entry in entries {
            guard case let .subscription(provider) = OpenCodexRouteDispatcher.route(
                provider: entry.provider,
                modelName: entry.model)
            else {
                continue
            }
            grouped[provider, default: []].append(entry)
        }
        guard !grouped.isEmpty else { return [:] }
        // Resolve the models.dev catalog and the custom-pricing overlay once for all providers; each snapshot then
        // prices its entries against this shared context instead of re-reading both per pricing call (see
        // `OpenCodexUsageAggregator.snapshot`). A missing catalog is passed as an empty one for the same reason.
        let catalog = CostUsagePricing.modelsDevCatalog() ?? ModelsDevCatalog(providers: [:])
        let overlay = CostUsagePricing.customPricingOverlay()
        return grouped.mapValues { providerEntries in
            OpenCodexUsageAggregator.snapshot(
                entries: providerEntries,
                now: now,
                historyDays: historyDays,
                calendar: calendar,
                customPricing: customPricing,
                modelsDevCatalog: catalog,
                customPricingOverlay: overlay)
        }
    }

    public static func mergeSnapshots(
        _ base: CostUsageTokenSnapshot,
        _ supplement: CostUsageTokenSnapshot,
        now: Date,
        historyDays: Int,
        calendar: Calendar) -> CostUsageTokenSnapshot
    {
        let mergedReport = CostUsageDailyReport.merged([
            CostUsageDailyReport(
                data: base.daily,
                summary: nil,
                hourly: base.hourly,
                quotaSlices: base.quotaSlices),
            CostUsageDailyReport(
                data: supplement.daily,
                summary: nil,
                hourly: supplement.hourly,
                quotaSlices: supplement.quotaSlices),
        ], calendar: calendar)
        var sessions = base.sessions
        var sessionIDs = Set(sessions.map(\.id))
        for session in supplement.sessions where sessionIDs.insert(session.id).inserted {
            sessions.append(session)
        }
        var projects = base.projects
        var projectNames = Set(projects.map(\.name))
        for project in supplement.projects where projectNames.insert(project.name).inserted {
            projects.append(project)
        }
        let baseDays = max(1, base.historyDays)
        let supplementDays = max(1, supplement.historyDays)
        let baseBounds = CostReportingPeriod.rolling(days: baseDays).bounds(now: base.updatedAt, calendar: calendar)
        let supplementBounds = CostReportingPeriod.rolling(days: supplementDays).bounds(
            now: supplement.updatedAt,
            calendar: calendar)
        let hasCommonOverlap = baseBounds.overlaps(supplementBounds)
        let widenedHistoryDays = max(baseDays, supplementDays, max(1, historyDays))
        // When both feeds overlap (even after a reporting-day rollover where the supplement ended on
        // a newer day than the last native scan), preserve their common scan interval as `historyDays`
        // and flag any entries outside that overlap so SpendDashboard keeps measured totals, ledger
        // rows, and heatmap points without inflating covered days or dropping the combined source.
        let effectiveHistoryDays: Int
        let coverageUpdatedAt: Date
        let hasSupplementalOutsideCoverage: Bool
        if hasCommonOverlap {
            let commonLower = max(baseBounds.lowerBound, supplementBounds.lowerBound)
            let commonUpper = min(baseBounds.upperBound, supplementBounds.upperBound)
            let commonBounds = commonLower...commonUpper
            let commonDays: Int = if let first = calendar.ordinality(of: .day, in: .era, for: commonLower),
                                     let last = calendar.ordinality(of: .day, in: .era, for: commonUpper)
            {
                max(1, last - first + 1)
            } else {
                max(1, (calendar.dateComponents([.day], from: commonLower, to: commonUpper).day ?? 0) + 1)
            }
            effectiveHistoryDays = commonDays
            if baseBounds.upperBound == supplementBounds.upperBound {
                coverageUpdatedAt = max(base.updatedAt, supplement.updatedAt)
            } else {
                coverageUpdatedAt = baseBounds.upperBound < supplementBounds.upperBound
                    ? base.updatedAt
                    : supplement.updatedAt
            }
            let commonCoversMergedEntries = mergedReport.data.allSatisfy { entry in
                guard let date = CostUsageLocalDay.date(fromKey: entry.date, calendar: calendar) else { return false }
                return commonBounds.contains(date)
            }
            hasSupplementalOutsideCoverage = !commonCoversMergedEntries
        } else {
            effectiveHistoryDays = widenedHistoryDays
            coverageUpdatedAt = max(base.updatedAt, supplement.updatedAt)
            hasSupplementalOutsideCoverage = false
        }
        // When any merged day lost its token total (e.g. a cost-only native row merged with a
        // counted OpenCodex row), the pre-grouping summary token sum no longer reconciles with
        // daily rows; drop summary.totalTokens so complete supplemental days survive while the
        // mixed day stays unknown.
        let hasNonIncompleteNilTokens = mergedReport.data.contains {
            $0.totalTokens == nil && !$0.hasOnlyIncompleteRequests
        }
        let reportForSnapshot: CostUsageDailyReport = if hasNonIncompleteNilTokens,
                                                         let summary = mergedReport.summary
        {
            CostUsageDailyReport(
                data: mergedReport.data,
                summary: CostUsageDailyReport.Summary(
                    totalInputTokens: summary.totalInputTokens,
                    totalOutputTokens: summary.totalOutputTokens,
                    cacheReadTokens: summary.cacheReadTokens,
                    cacheCreationTokens: summary.cacheCreationTokens,
                    reasoningTokens: summary.reasoningTokens,
                    totalTokens: nil,
                    totalCostUSD: summary.totalCostUSD),
                hourly: mergedReport.hourly,
                quotaSlices: mergedReport.quotaSlices)
        } else {
            mergedReport
        }
        var snapshot = CostUsageFetcher.tokenSnapshot(
            from: reportForSnapshot,
            now: now,
            historyDays: effectiveHistoryDays,
            calendar: calendar,
            historyCoverageIsEstablished: base.historyCoverageIsEstablished
                && supplement.historyCoverageIsEstablished
                && hasCommonOverlap,
            historyScanIsPartial: base.historyScanIsPartial
                || supplement.historyScanIsPartial
                || !hasCommonOverlap,
            hasSettledMissingParentGap: base.hasSettledMissingParentGap
                && supplement.historyIsFullyScanned
                && hasCommonOverlap,
            projects: projects,
            sessions: sessions,
            updatedAt: coverageUpdatedAt)
        snapshot.hasSupplementalActivityOutsideCoverage = base.hasSupplementalActivityOutsideCoverage
            || supplement.hasSupplementalActivityOutsideCoverage
            || hasSupplementalOutsideCoverage
        return snapshot
    }
}
