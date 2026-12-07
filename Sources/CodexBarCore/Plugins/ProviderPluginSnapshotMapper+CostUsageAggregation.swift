import Foundation

extension ProviderPluginSnapshotMapper {
    struct CostUsageParsedEntry {
        let date: String
        let inputTokens: Int
        let outputTokens: Int
        let cacheReadTokens: Int?
        let cacheWriteTokens: Int?
        let reasoningTokens: Int?
        let requests: Int
        /// `nil` marks a row whose spend is unavailable, such as a tool-only day.
        let cost: Double?
        let estimatedCost: Double
        let model: String?
    }

    struct CostUsageAccumulator {
        var inputTokens = 0
        var outputTokens = 0
        var cacheReadTokens: Int?
        var cacheWriteTokens: Int?
        var reasoningTokens = 0
        var hasReasoningTokens = false
        var requests = 0
        /// Sum of the priced rows; only meaningful as a total while `costIsComplete`.
        var cost = 0.0
        var costIsComplete = true
        var estimatedCost = 0.0
        var estimatedRequests = 0

        var uncachedInputTokens: Int {
            self.inputTokens - (self.cacheReadTokens ?? 0) - (self.cacheWriteTokens ?? 0)
        }
    }

    struct CostUsageAggregation {
        let daily: [CostUsageDailyReport.Entry]
        let totalTokens: Int
        let totalRequests: Int
        /// Sum of priced rows; the complete spend total only while `costIsComplete`.
        let totalCost: Double
        let totalEstimatedCost: Double
        let costIsComplete: Bool
        let hasPricedRow: Bool
    }

    static func aggregateCostUsageEntries(
        _ parsedEntries: [CostUsageParsedEntry]) throws -> CostUsageAggregation
    {
        var grouped: [String: CostUsageAccumulator] = [:]
        for entry in parsedEntries {
            let key = "\(entry.date)\u{1F}\(entry.model ?? "")"
            var accumulator = grouped[key] ?? CostUsageAccumulator()
            accumulator.inputTokens = try self.checkedSum(
                accumulator.inputTokens, entry.inputTokens, path: "costUsage input token total")
            accumulator.outputTokens = try self.checkedSum(
                accumulator.outputTokens, entry.outputTokens, path: "costUsage output token total")
            if let cacheReadTokens = entry.cacheReadTokens {
                accumulator.cacheReadTokens = try self.checkedSum(
                    accumulator.cacheReadTokens ?? 0, cacheReadTokens, path: "costUsage cache read token total")
            }
            if let cacheWriteTokens = entry.cacheWriteTokens {
                accumulator.cacheWriteTokens = try self.checkedSum(
                    accumulator.cacheWriteTokens ?? 0, cacheWriteTokens, path: "costUsage cache write token total")
            }
            if let reasoningTokens = entry.reasoningTokens {
                accumulator.reasoningTokens = try self.checkedSum(
                    accumulator.reasoningTokens, reasoningTokens, path: "costUsage reasoning token total")
                accumulator.hasReasoningTokens = true
            }
            accumulator.requests = try self.checkedSum(
                accumulator.requests, entry.requests, path: "costUsage request total")
            if let cost = entry.cost { accumulator.cost += cost } else { accumulator.costIsComplete = false }
            accumulator.estimatedCost += entry.estimatedCost
            if entry.estimatedCost > 0 {
                accumulator.estimatedRequests = try self.checkedSum(
                    accumulator.estimatedRequests, entry.requests, path: "costUsage estimated request total")
            }
            guard accumulator.cost.isFinite, accumulator.estimatedCost.isFinite else {
                throw ProviderPluginError.invalidSnapshot("costUsage cost total overflowed")
            }
            grouped[key] = accumulator
        }

        var dailyGrouped: [String: CostUsageAccumulator] = [:]
        var breakdownsByDate: [String: [CostUsageDailyReport.ModelBreakdown]] = [:]
        for key in grouped.keys.sorted() {
            let parts = key.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
            let date = String(parts[0])
            let model = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]) : nil
            let accumulator = grouped[key]!
            let totalTokens = try self.checkedSum(
                accumulator.inputTokens, accumulator.outputTokens, path: "costUsage token total")
            if let breakdown = model.map({
                CostUsageDailyReport.ModelBreakdown(
                    modelName: $0,
                    costUSD: accumulator.costIsComplete ? accumulator.cost : nil,
                    totalTokens: totalTokens,
                    requestCount: accumulator.requests,
                    inputTokens: accumulator.uncachedInputTokens,
                    outputTokens: accumulator.outputTokens,
                    cacheReadTokens: accumulator.cacheReadTokens,
                    cacheCreationTokens: accumulator.cacheWriteTokens,
                    reasoningTokens: accumulator.hasReasoningTokens ? accumulator.reasoningTokens : nil)
            }) {
                breakdownsByDate[date, default: []].append(breakdown)
            }
            var daily = dailyGrouped[date] ?? CostUsageAccumulator()
            daily.inputTokens = try self.checkedSum(
                daily.inputTokens, accumulator.inputTokens, path: "costUsage daily input token total")
            daily.outputTokens = try self.checkedSum(
                daily.outputTokens, accumulator.outputTokens, path: "costUsage daily output token total")
            if let cacheReadTokens = accumulator.cacheReadTokens {
                daily.cacheReadTokens = try self.checkedSum(
                    daily.cacheReadTokens ?? 0, cacheReadTokens, path: "costUsage daily cache read token total")
            }
            if let cacheWriteTokens = accumulator.cacheWriteTokens {
                daily.cacheWriteTokens = try self.checkedSum(
                    daily.cacheWriteTokens ?? 0, cacheWriteTokens, path: "costUsage daily cache write token total")
            }
            daily.reasoningTokens = try self.checkedSum(
                daily.reasoningTokens, accumulator.reasoningTokens, path: "costUsage daily reasoning token total")
            daily.hasReasoningTokens = daily.hasReasoningTokens || accumulator.hasReasoningTokens
            daily.requests = try self.checkedSum(
                daily.requests, accumulator.requests, path: "costUsage daily request total")
            daily.estimatedRequests = try self.checkedSum(
                daily.estimatedRequests,
                accumulator.estimatedRequests,
                path: "costUsage daily estimated request total")
            daily.cost += accumulator.cost
            daily.costIsComplete = daily.costIsComplete && accumulator.costIsComplete
            daily.estimatedCost += accumulator.estimatedCost
            guard daily.cost.isFinite, daily.estimatedCost.isFinite else {
                throw ProviderPluginError.invalidSnapshot("costUsage daily cost total overflowed")
            }
            dailyGrouped[date] = daily
        }

        let daily = try dailyGrouped.keys.sorted().map { date in
            let accumulator = dailyGrouped[date]!
            let totalTokens = try self.checkedSum(
                accumulator.inputTokens, accumulator.outputTokens, path: "costUsage token total")
            let breakdowns = breakdownsByDate[date]
            return CostUsageDailyReport.Entry(
                date: date,
                inputTokens: accumulator.uncachedInputTokens,
                outputTokens: accumulator.outputTokens,
                cacheReadTokens: accumulator.cacheReadTokens,
                cacheCreationTokens: accumulator.cacheWriteTokens,
                reasoningTokens: accumulator.hasReasoningTokens ? accumulator.reasoningTokens : nil,
                totalTokens: totalTokens,
                requestCount: accumulator.requests,
                costUSD: accumulator.costIsComplete ? accumulator.cost : nil,
                modelsUsed: breakdowns?.map(\.modelName),
                modelBreakdowns: breakdowns,
                estimatedRequestCount: accumulator.estimatedRequests > 0 ? accumulator.estimatedRequests : nil)
        }
        let totalTokens = try daily.compactMap(\.totalTokens).reduce(0) {
            try self.checkedSum($0, $1, path: "costUsage token total")
        }
        let totalRequests = try daily.compactMap(\.requestCount).reduce(0) {
            try self.checkedSum($0, $1, path: "costUsage request total")
        }
        let costIsComplete = daily.allSatisfy { $0.costUSD != nil }
        // Rows on a day with unavailable spend still price their own metered/estimated split.
        let totalCost = costIsComplete
            ? daily.compactMap(\.costUSD).reduce(0, +)
            : parsedEntries.compactMap(\.cost).reduce(0, +)
        let totalEstimatedCost = parsedEntries.reduce(0) { $0 + $1.estimatedCost }
        guard totalCost.isFinite, totalEstimatedCost.isFinite else {
            throw ProviderPluginError.invalidSnapshot("costUsage cost total overflowed")
        }
        return CostUsageAggregation(
            daily: daily,
            totalTokens: totalTokens,
            totalRequests: totalRequests,
            totalCost: totalCost,
            totalEstimatedCost: totalEstimatedCost,
            costIsComplete: costIsComplete,
            hasPricedRow: parsedEntries.contains { $0.cost != nil })
    }
}
