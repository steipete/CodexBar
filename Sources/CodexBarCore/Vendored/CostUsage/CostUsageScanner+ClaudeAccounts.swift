import Foundation

extension CostUsageScanner {
    struct ClaudeAccountRoots {
        let available: [(key: String, roots: [URL])]

        init?(cache: CostUsageCache, declarations: [ClaudeCostDeclaration], scannedRoots: [URL]) {
            guard !declarations.isEmpty, !cache.files.isEmpty,
                  cache.files.values.allSatisfy({ $0.claudeRows != nil })
            else { return nil }
            self.available = declarations.map { ($0.accountKey, $0.scannedProjectsRoots(in: scannedRoots)) }
        }

        func owner(of path: String) -> String {
            let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            let owners = Set(self.available.filter { declaration in
                declaration.roots.contains { ClaudeCostDeclaration.contains($0, url) }
            }.map(\.key))
            return owners.count > 1 ? ClaudeCostDeclaration.shared
                : owners.first ?? ClaudeCostDeclaration.unassigned
        }

        var emptyGroups: [String: [Int32]] {
            let keys = Set(self.available.filter { !$0.roots.isEmpty }.map(\.key))
                .union([ClaudeCostDeclaration.shared, ClaudeCostDeclaration.unassigned])
            return Dictionary(uniqueKeysWithValues: keys.map { ($0, []) })
        }
    }

    static func claudeAccountReport(
        cache: CostUsageCache,
        rows: ReconciledClaudeRows,
        daily: CostUsageDailyReport,
        range: CostUsageDayRange,
        pricingResolver: CostUsagePricing.ClaudeResolver) -> CostUsageDailyReport
    {
        guard !rows.indexesByAccount.isEmpty else { return daily }
        let unresolved = Set(daily.data.flatMap { entry in
            (entry.modelBreakdowns ?? []).filter { $0.costUSD == nil }.map {
                ClaudeDayModelKey(day: entry.date, model: $0.modelName)
            }
        })
        var buckets: [String: [String: CostUsageDailyReport.Entry]] = [:]
        for (key, indexes) in rows.indexesByAccount where !indexes.isEmpty {
            let report = Self.buildClaudeReportFromCache(
                cache: cache,
                rows: rows,
                indexes: indexes,
                range: range,
                pricingResolver: pricingResolver,
                hasCompleteRows: true,
                includesTemporal: false,
                countsRequests: true,
                unresolvedDayModels: unresolved)
            for entry in report.data {
                buckets[entry.date, default: [:]][key] = entry
            }
        }
        let entries = daily.data.map { original in
            var entry = original
            var dayBuckets = buckets[entry.date] ?? [:]
            for key in rows.indexesByAccount.keys where dayBuckets[key] == nil {
                dayBuckets[key] = Self.emptyClaudeAccountEntry(day: entry.date)
            }
            entry.claudeAccountCosts = dayBuckets
            return entry
        }
        return CostUsageDailyReport(
            data: entries, summary: daily.summary, hourly: daily.hourly, quotaSlices: daily.quotaSlices)
    }

    private static func emptyClaudeAccountEntry(day: String) -> CostUsageDailyReport.Entry {
        CostUsageDailyReport.Entry(
            date: day,
            inputTokens: 0,
            outputTokens: 0,
            totalTokens: 0,
            requestCount: 0,
            costUSD: 0,
            modelsUsed: [],
            modelBreakdowns: [])
    }

    static func claudeUnassignedReport(
        _ report: CostUsageDailyReport, declarations: [ClaudeCostDeclaration], scannedRoots: [URL])
        -> CostUsageDailyReport
    {
        guard !declarations.isEmpty else { return report }
        let keys = Set(declarations.filter { !$0.scannedProjectsRoots(in: scannedRoots).isEmpty }.map(\.accountKey))
            .union([ClaudeCostDeclaration.shared])
        let entries = report.data.map { original in
            var entry = original
            var buckets = [ClaudeCostDeclaration.unassigned: original]
            for key in keys {
                buckets[key] = Self.emptyClaudeAccountEntry(day: entry.date)
            }
            entry.claudeAccountCosts = buckets
            return entry
        }
        return CostUsageDailyReport(
            data: entries, summary: report.summary, hourly: report.hourly, quotaSlices: report.quotaSlices)
    }
}
