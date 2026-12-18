import CoreFoundation
import Foundation

/// One local-calendar day of Grok session-token activity.
public struct GrokLocalDailyBucket: Sendable, Equatable {
    public let date: String
    public let totalTokens: Int
    public let sessionCount: Int
    public let models: [String]
    public let costUSD: Double?
    let estimatedCount: Int
    let unpricedCount: Int

    public init(
        date: String,
        totalTokens: Int,
        sessionCount: Int,
        models: [String],
        costUSD: Double? = nil,
        estimatedCount: Int? = nil,
        unpricedCount: Int? = nil)
    {
        self.date = date
        self.totalTokens = totalTokens
        self.sessionCount = sessionCount
        self.models = models
        self.costUSD = costUSD
        self.estimatedCount = estimatedCount ?? (costUSD == nil ? 0 : sessionCount)
        self.unpricedCount = unpricedCount ?? (costUSD == nil ? sessionCount : 0)
    }
}

/// Aggregated stats from local `~/.grok/sessions/<encoded_cwd>/<session_id>/` usage files.
/// Used as a local fallback view when the JSON-RPC billing call is unavailable.
public struct GrokLocalSessionSummary: Sendable {
    public let totalTokens: Int
    public let daily: [GrokLocalDailyBucket]
    public let scannedAt: Date

    private let calendar: Calendar

    public init(
        totalTokens: Int, daily: [GrokLocalDailyBucket] = [], scannedAt: Date = .init(), calendar: Calendar = .current)
    {
        self.totalTokens = totalTokens
        self.daily = daily
        self.scannedAt = scannedAt
        self.calendar = calendar
    }

    /// API equivalents use public rates for the recorded tokens. SuperGrok credits remain a separate quota.
    public func toCostUsageTokenSnapshot(historyDays: Int) -> CostUsageTokenSnapshot? {
        let entries = self.daily.map { bucket in
            CostUsageDailyReport.Entry(
                date: bucket.date,
                inputTokens: nil,
                outputTokens: nil,
                totalTokens: bucket.totalTokens,
                requestCount: bucket.estimatedCount + bucket.unpricedCount,
                costUSD: bucket.costUSD,
                modelsUsed: bucket.models.isEmpty ? nil : bucket.models,
                modelBreakdowns: nil,
                unpricedRequestCount: bucket.unpricedCount,
                estimatedRequestCount: bucket.estimatedCount)
        }
        guard !entries.isEmpty else { return nil }
        let todayKey = GrokLocalSessionScanner.dayKey(for: self.scannedAt, calendar: self.calendar)
        let today = self.daily.first { $0.date == todayKey }
        let totalCost = CostUsageDailyReport.summary(for: entries).totalCostUSD
        var snapshot = CostUsageTokenSnapshot(
            sessionTokens: today?.totalTokens,
            sessionCostUSD: today?.costUSD,
            last30DaysTokens: self.totalTokens,
            last30DaysCostUSD: totalCost,
            historyDays: historyDays,
            historyCoverageIsEstablished: true,
            costProvenance: totalCost == nil ? .unknown : .listPriceEstimate,
            daily: entries,
            updatedAt: self.scannedAt)
        snapshot.bucketCalendar = self.calendar
        return snapshot
    }
}

public enum GrokLocalSessionScanner {
    public static let defaultLookbackDays = 30

    /// Walk `~/.grok/sessions/<encoded_cwd>/<session_id>/` and aggregate stats. `usage.json` records every turn, so
    /// it is preferred; `signals.json` only keeps a session-level figure and drops most tokens after compaction.
    public static func summarize(
        env: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        lookbackDays: Int = defaultLookbackDays,
        now: Date = .init(),
        calendar: Calendar = .current) -> GrokLocalSessionSummary
    {
        let root = GrokCredentialsStore.grokHomeURL(env: env, fileManager: fileManager)
            .appendingPathComponent("sessions", isDirectory: true)
        let rootEnum = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])

        let today = calendar.startOfDay(for: now)
        let lookbackCutoff = calendar.date(byAdding: .day, value: -(max(1, lookbackDays) - 1), to: today) ?? today
        let lookbackEnd = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        var totalTokens = 0
        var days: [String: Day] = [:]

        while let rootEnum, let sessionURL = rootEnum.nextObject() as? URL {
            guard rootEnum.level == 2 else { continue }
            // Session artifacts can be large; only the session's own usage files describe its usage.
            rootEnum.skipDescendants()
            guard (try? sessionURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let turns = Self.usageTurns(in: sessionURL, notBefore: lookbackCutoff)
                ?? Self.signals(in: sessionURL, window: lookbackCutoff..<lookbackEnd)
            var sessionDays = Set<String>()
            for turn in turns where turn.endedAt >= lookbackCutoff && turn.endedAt < lookbackEnd {
                totalTokens += turn.totalTokens
                guard let day = Self.dayKey(for: turn.endedAt, calendar: calendar) else { continue }
                days[day, default: Day()].add(turn)
                sessionDays.insert(day)
            }
            for day in sessionDays {
                days[day, default: Day()].sessions += 1
            }
        }

        let daily = days.sorted { $0.key < $1.key }.map { $0.value.bucket(date: $0.key) }
        return GrokLocalSessionSummary(
            totalTokens: totalTokens,
            daily: daily,
            scannedAt: now,
            calendar: calendar)
    }

    private struct Day {
        var sessions = 0
        var tokens = 0
        var models: [String: Int] = [:]
        var costUSD = 0.0
        var estimated = 0
        var unpriced = 0

        mutating func add(_ turn: UsageTurn) {
            self.tokens += turn.totalTokens
            for model in turn.models {
                self.models[model, default: 0] += 1
            }
            if let cost = turn.costUSD {
                self.costUSD += cost
                self.estimated += 1
            } else {
                self.unpriced += 1
            }
        }

        func bucket(date: String) -> GrokLocalDailyBucket {
            GrokLocalDailyBucket(
                date: date,
                totalTokens: self.tokens,
                sessionCount: self.sessions,
                models: self.models.sorted { $0.value > $1.value }.map(\.key),
                costUSD: self.estimated > 0 ? self.costUSD : nil,
                estimatedCount: self.estimated,
                unpricedCount: self.unpriced)
        }
    }

    private struct UsageTurn {
        let endedAt: Date
        let totalTokens: Int
        let models: [String]
        var costUSD: Double?
    }

    private static func signals(in session: URL, window: Range<Date>) -> [UsageTurn] {
        let url = session.appendingPathComponent("signals.json")
        let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey])
        let mtime = attrs?.contentModificationDate ?? Date.distantPast
        guard window.contains(mtime),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }

        let beforeCompaction = (json["totalTokensBeforeCompaction"] as? Int) ?? 0
        let contextUsed = (json["contextTokensUsed"] as? Int) ?? 0
        let primary = (json["primaryModelId"] as? String).map { [$0] } ?? []
        let models = (primary + (json["modelsUsed"] as? [String] ?? []))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return [UsageTurn(endedAt: mtime, totalTokens: beforeCompaction + contextUsed, models: models)]
    }

    /// Returns nil when `usage.json` is missing, too old for the window, or holds no readable turn.
    private static func usageTurns(in session: URL, notBefore cutoff: Date) -> [UsageTurn]? {
        let url = session.appendingPathComponent("usage.json")
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let modified, modified >= cutoff,
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = json["turns"] as? [[String: Any]]
        else { return nil }
        let turns = records.compactMap { record -> UsageTurn? in
            guard let timestamp = record["endedAt"] as? String,
                  let endedAt = CostUsageScanner.dateFromTimestamp(timestamp),
                  let totalTokens = Self.counter(record["totalTokens"])
            else { return nil }
            let usageModels = (record["modelUsage"] as? [String: Any]).map { Array($0.keys) } ?? []
            let primary = (record["primaryModelId"] as? String).map { [$0] } ?? []
            let models = (usageModels.isEmpty ? primary : usageModels)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return UsageTurn(
                endedAt: endedAt,
                totalTokens: totalTokens,
                models: models,
                costUSD: Self.estimate(record, models: models, totalTokens: totalTokens))
        }
        return turns.isEmpty ? nil : turns
    }

    /// Grok CLI's costUsdTicks can reflect discounts. Price the tokens independently at public API rates.
    private static func estimate(_ turn: [String: Any], models: [String], totalTokens: Int) -> Double? {
        if models.count == 1, let model = models.first {
            return self.estimate(model: model, usage: turn, tokens: totalTokens)
        }
        guard let usage = turn["modelUsage"] as? [String: [String: Any]], !usage.isEmpty else { return nil }
        var remaining = totalTokens
        var cost = 0.0
        for (model, row) in usage {
            guard let tokens = Self.counter(row["totalTokens"]), tokens <= remaining,
                  let amount = Self.estimate(model: model, usage: row, tokens: tokens) else { return nil }
            remaining -= tokens
            cost += amount
        }
        return remaining == 0 ? cost : nil
    }

    private static func estimate(model: String, usage: [String: Any], tokens: Int) -> Double? {
        let name = model.hasSuffix("-build") ? String(model.dropLast("-build".count)) : model
        // A turn may span many calls. Only a single call establishes the size of its prompt.
        guard let rates = GrokListPricing.rates(model: name, applyContextTier: Self.counter(usage["modelCalls"]) == 1),
              let input = Self.counter(usage["inputTokens"]), input <= tokens,
              let output = Self.counter(usage["outputTokens"]), output == tokens - input,
              let cached = Self.counter(usage["cachedReadTokens"]), cached <= input,
              usage["cacheCreationTokens"] == nil || Self.counter(usage["cacheCreationTokens"]) == 0
        else { return nil }
        // Cached reads are already in input. Reasoning tokens are already in output.
        return CostUsagePricing.codexCostUSD(
            pricing: rates,
            inputTokens: input,
            cachedInputTokens: cached,
            outputTokens: output)
    }

    private static func counter(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let count = number as? Int, count >= 0 else { return nil }
        return count
    }

    public static func summarizeOffMainThread(
        env: [String: String],
        lookbackDays: Int = defaultLookbackDays,
        now: Date = .init(),
        calendar: Calendar = .current) async throws -> GrokLocalSessionSummary
    {
        try await CostUsageScanExecutor.run { checkCancellation in
            try checkCancellation()
            let summary = Self.summarize(env: env, lookbackDays: lookbackDays, now: now, calendar: calendar)
            try checkCancellation()
            return summary
        }
    }

    package static func dayKey(for date: Date, calendar: Calendar) -> String? {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return nil
        }
        return CostUsageLocalDay.key(year: year, month: month, day: day)
    }
}
