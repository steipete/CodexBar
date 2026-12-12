import Foundation

extension CostUsageScanner {
    // Attribute across every retained copy, including losing responses, then price only the existing winners.
    // swiftlint:disable:next function_parameter_count
    static func claudeAccountReport(
        cache: CostUsageCache,
        rows: [ClaudeUsageRow],
        daily: CostUsageDailyReport,
        declarations: [ClaudeCostDeclaration],
        scannedRoots: [URL],
        range: CostUsageDayRange,
        pricingResolver: CostUsagePricing.ClaudeResolver) -> CostUsageDailyReport
    {
        guard !declarations.isEmpty, !cache.files.isEmpty,
              cache.files.values.allSatisfy({ $0.claudeRows != nil })
        else { return daily }
        let available = declarations.map { declaration in
            (key: declaration.accountKey, roots: declaration.scannedProjectsRoots(in: scannedRoots))
        }
        var ownership: [ClaudeRowKey: String] = [:]
        for (path, file) in cache.files {
            let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            let owners = Set(available.filter { declaration in
                declaration.roots.contains { ClaudeCostDeclaration.contains($0, url) }
            }.map(\.key))
            let owner = owners.count > 1 ? ClaudeCostDeclaration.shared
                : owners.first ?? ClaudeCostDeclaration.unassigned
            for row in file.claudeRows ?? [] {
                guard let key = Self.claudeCanonicalRowKey(row) else { continue }
                if let previous = ownership[key], previous != owner {
                    ownership[key] = ClaudeCostDeclaration.shared
                } else {
                    ownership[key] = owner
                }
            }
        }
        let grouped = Dictionary(grouping: rows) { row in
            guard Self.claudeTrimmedNonEmpty(row.messageId) != nil,
                  let key = Self.claudeCanonicalRowKey(row)
            else { return ClaudeCostDeclaration.unassigned }
            return ownership[key] ?? ClaudeCostDeclaration.unassigned
        }
        let unresolved = Set(daily.data.flatMap { entry in
            (entry.modelBreakdowns ?? []).filter { $0.costUSD == nil }.map {
                ClaudeDayModelKey(day: entry.date, model: $0.modelName)
            }
        })
        var buckets: [String: [String: CostUsageDailyReport.Entry]] = [:]
        for (key, bucketRows) in grouped {
            let report = Self.buildClaudeReportFromCache(
                cache: cache,
                rows: bucketRows,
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
        let keys = Set(available.filter { !$0.roots.isEmpty }.map(\.key))
            .union([ClaudeCostDeclaration.shared, ClaudeCostDeclaration.unassigned])
        let entries = daily.data.map { original in
            var entry = original
            var dayBuckets = buckets[entry.date] ?? [:]
            for key in keys where dayBuckets[key] == nil {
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
