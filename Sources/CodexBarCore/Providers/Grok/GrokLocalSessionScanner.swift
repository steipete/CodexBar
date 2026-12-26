import CoreFoundation
import Foundation

/// One local-calendar day of Grok session-token activity.
public struct GrokLocalDailyBucket: Sendable, Equatable {
    public let date: String
    public let totalTokens: Int
    public let sessionCount: Int
    public let models: [String]
    public let costUSD: Double?
    fileprivate var pricedTokens: Int?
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
        if costUSD == nil { self.pricedTokens = 0 }
        self.estimatedCount = estimatedCount ?? (costUSD == nil ? 0 : sessionCount)
        self.unpricedCount = unpricedCount ?? (costUSD == nil ? sessionCount : 0)
    }
}

/// Aggregated stats from the local Grok CLI and agent-host session directories.
/// Used as a local fallback view when the JSON-RPC billing call is unavailable.
public struct GrokLocalSessionSummary: Sendable {
    public let totalTokens: Int
    public let daily: [GrokLocalDailyBucket]
    public let scannedAt: Date

    private let calendar: Calendar
    var isPartial = false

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
            var entry = CostUsageDailyReport.Entry(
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
            // A folded child's price may cover tokens counted only in its unpriced parent.
            if !self.isPartial { entry.pricedTokens = bucket.pricedTokens }
            return entry
        }
        guard !entries.isEmpty || self.isPartial else { return nil }
        let todayKey = GrokLocalSessionScanner.dayKey(for: self.scannedAt, calendar: self.calendar)
        let today = self.daily.first { $0.date == todayKey }
        let totalCost = CostUsageDailyReport.summary(for: entries).totalCostUSD
        var snapshot = CostUsageTokenSnapshot(
            sessionTokens: today?.totalTokens,
            sessionCostUSD: today?.costUSD,
            last30DaysTokens: entries.isEmpty ? nil : self.totalTokens,
            last30DaysCostUSD: totalCost,
            historyDays: historyDays,
            historyCoverageIsEstablished: !self.isPartial,
            historyScanIsPartial: self.isPartial,
            costProvenance: totalCost == nil ? .unknown : .listPriceEstimate,
            daily: entries,
            updatedAt: self.scannedAt)
        snapshot.bucketCalendar = self.calendar
        return snapshot
    }
}

public enum GrokLocalSessionScanner {
    public static let defaultLookbackDays = 30
    private static let maximumFoldGap: TimeInterval = 30 * 60

    /// Prefer completed turns in both CLI layouts. Legacy signals lose tokens after compaction.
    public static func summarize(
        env: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        lookbackDays: Int = defaultLookbackDays,
        now: Date = .init(),
        calendar: Calendar = .current) -> GrokLocalSessionSummary
    {
        self.scan(
            env: env,
            fileManager: fileManager,
            lookbackDays: lookbackDays,
            now: now,
            calendar: calendar,
            budget: Scan(pricing: .load(environment: env)))
    }

    static func scan(
        env: [String: String],
        fileManager: FileManager = .default,
        lookbackDays: Int = defaultLookbackDays,
        now: Date = .init(),
        calendar: Calendar = .current,
        budget: Scan,
        cancelled: () -> Bool = { false }) -> GrokLocalSessionSummary
    {
        var scan = budget
        let home = GrokCredentialsStore.grokHomeURL(env: env, fileManager: fileManager)
        let today = calendar.startOfDay(for: now)
        let lookbackCutoff = calendar.date(byAdding: .day, value: -(max(1, lookbackDays) - 1), to: today) ?? today
        let lookbackEnd = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        var totalTokens = 0
        var days: [String: Day] = [:]

        let window = lookbackCutoff..<lookbackEnd
        // A turn at the cutoff may contain work that finished just before midnight.
        let scanWindow = lookbackCutoff.addingTimeInterval(-Self.maximumFoldGap)..<lookbackEnd
        var sessions = scan.sessions(home: home, fileManager: fileManager, window: scanWindow, cancelled: cancelled)
        scan.reconcileChildren(in: &sessions, window: scanWindow)
        for session in sessions.values {
            var sessionDays = Set<String>()
            for turn in session.turns where window.contains(turn.endedAt) {
                guard turn.totalTokens <= Int.max - totalTokens else {
                    scan.partial = true
                    continue
                }
                scan.partial = scan.partial || turn.partial
                totalTokens += turn.totalTokens
                let day = CostUsageLocalDay.key(from: turn.endedAt, calendar: calendar)
                days[day, default: Day()].add(turn)
                sessionDays.insert(day)
            }
            for day in sessionDays {
                days[day, default: Day()].sessions += 1
            }
        }

        let daily = days.sorted { $0.key < $1.key }.map { $0.value.bucket(date: $0.key) }
        var summary = GrokLocalSessionSummary(
            totalTokens: totalTokens,
            daily: daily,
            scannedAt: now,
            calendar: calendar)
        summary.isPartial = scan.partial
        return summary
    }

    private struct Day {
        var sessions = 0
        var tokens = 0
        var models: [String: Int] = [:]
        var costUSD = 0.0
        var pricedTokens = 0
        var estimated = 0
        var unpriced = 0

        mutating func add(_ turn: UsageTurn) {
            self.tokens += turn.totalTokens
            for model in turn.models {
                self.models[model, default: 0] += 1
            }
            if let cost = turn.costUSD {
                self.costUSD += cost
                self.pricedTokens += turn.totalTokens
                self.estimated += 1
            } else {
                self.unpriced += 1
            }
        }

        func bucket(date: String) -> GrokLocalDailyBucket {
            var bucket = GrokLocalDailyBucket(
                date: date,
                totalTokens: self.tokens,
                sessionCount: self.sessions,
                models: self.models.sorted { $0.value > $1.value }.map(\.key),
                costUSD: self.estimated > 0 ? self.costUSD : nil,
                estimatedCount: self.estimated,
                unpricedCount: self.unpriced)
            bucket.pricedTokens = self.pricedTokens
            return bucket
        }
    }

    fileprivate struct Session {
        var turns: [UsageTurn] = []
        var parent: String?
        var signals = false

        mutating func mergeMigratedTurns(_ newer: Session) {
            // Match copies one-for-one without letting missing price information change identity.
            var copies = Dictionary(grouping: newer.turns, by: \.key)
            for index in self.turns.indices {
                let key = self.turns[index].key
                guard let copy = copies[key]?.popLast() else { continue }
                if copy.costUSD != nil { self.turns[index].costUSD = copy.costUSD }
                self.turns[index].partial = self.turns[index].partial || copy.partial
            }
            self.turns += copies.values.joined()
        }
    }

    fileprivate struct UsageTurn {
        struct Key: Hashable {
            let end: Date
            let tokens: Int
            let models: [String]
        }

        var key: Key {
            Key(end: self.endedAt, tokens: self.totalTokens, models: self.models)
        }

        let endedAt: Date
        let totalTokens: Int
        let models: [String]
        var partial = false
        var costUSD: Double?
    }

    /// Cache decoded usage only, never session content. Pricing edits invalidate the affected estimates.
    private final class CachedFile {
        let stamp: LocalUsageFileStamp
        let summary: LocalUsageFileStamp?
        let pricing: String
        let session: Session
        let partial: Bool

        init(
            stamp: LocalUsageFileStamp,
            summary: LocalUsageFileStamp?,
            pricing: String,
            session: Session,
            partial: Bool)
        {
            self.stamp = stamp
            self.summary = summary
            self.pricing = pricing
            self.session = session
            self.partial = partial
        }
    }

    private static let files = CostUsageScanExecutor.LockedState({
        let cache = NSCache<NSURL, CachedFile>()
        cache.countLimit = 20000
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }())

    struct Scan {
        let pricing: CostUsageCustomPricing
        var remainingBytes = 64 * 1024 * 1024
        var forceRefresh = false
        var partial = false
        let deadline = ContinuousClock.now + .seconds(5)

        fileprivate mutating func sessions(
            home: URL, fileManager: FileManager, window: Range<Date>, cancelled: () -> Bool) -> [String: Session]
        {
            var result: [String: Session] = [:]
            var visited = 0
            for (path, depth) in [("agent-host/sessions", 1), ("sessions", 2)] {
                let root = home.appendingPathComponent(path, isDirectory: true)
                guard fileManager.fileExists(atPath: root.path) else { continue }
                let failed = CostUsageScanExecutor.LockedState(false)
                let entries = fileManager.enumerator(
                    at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
                { _, _ in
                    failed.withLock { $0 = true }
                    return true
                }
                while let entries, let url = entries.nextObject() as? URL {
                    visited += 1
                    guard visited <= 20000, ContinuousClock.now < self.deadline, !cancelled() else {
                        self.partial = true
                        return result
                    }
                    guard entries.level == depth else { continue }
                    entries.skipDescendants()
                    guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                    let id = url.lastPathComponent
                    let legacy = depth == 2
                    var session = self.read(url.appendingPathComponent("usage.json"), window: window, legacy: legacy)
                    if legacy, session == nil, result[id] == nil {
                        session = self.read(url.appendingPathComponent("signals.json"), window: window, legacy: true)
                    }
                    guard var session, !session.turns.isEmpty else { continue }
                    if let other = result[id] { session.mergeMigratedTurns(other) }
                    result[id] = session
                }
                self.partial = self.partial || failed.withLock { $0 }
            }
            return result
        }

        /// Grok persists session deltas, including child tokens. Long gaps can indicate a resumed session.
        fileprivate mutating func reconcileChildren(in sessions: inout [String: Session], window: Range<Date>) {
            var children: [String: [String]] = [:]
            for (id, session) in sessions {
                guard let parent = session.parent, sessions[parent]?.signals == false, parent != id else { continue }
                children[parent, default: []].append(id)
            }
            // Visit parents first. A nested turn can already be priced by a more distant ancestor.
            var pending = Array(Set(children.keys).subtracting(children.values.joined()))
            var kept: [String: [UsageTurn]] = [:]
            var charges: [String: [Int: (date: Date, priced: Bool)]] = [:]
            while let parent = pending.popLast() {
                guard let ids = children.removeValue(forKey: parent), let ledger = sessions[parent] else { continue }
                pending += ids.filter { children[$0] != nil }
                let inherited = charges.removeValue(forKey: parent)
                var candidates = ledger.turns.enumerated().filter { window.contains($0.element.endedAt) }
                    .sorted { $0.element.endedAt < $1.element.endedAt }[...]
                var ordered: [(id: String, offset: Int, turn: UsageTurn)] = []
                for id in ids {
                    guard let session = sessions[id] else { continue }
                    kept[id] = []
                    for (offset, turn) in session.turns.enumerated() where window.contains(turn.endedAt) {
                        ordered.append((id, offset, turn))
                    }
                }
                ordered.sort { $0.turn.endedAt < $1.turn.endedAt }
                // Check possible later folds once, then allocate each parent's tokens in completion order.
                if !self.partial {
                    var remaining = candidates
                    var largest: [String: Int] = [:]
                    for (_, _, child) in ordered.reversed() where child.totalTokens > 0 {
                        while let turn = remaining.last?.element, turn.endedAt >= child.endedAt {
                            remaining.removeLast()
                            for model in turn.models {
                                largest[model] = max(largest[model] ?? 0, turn.totalTokens)
                            }
                        }
                        if !child.models.isEmpty,
                           child.models.allSatisfy({ largest[$0, default: 0] >= child.totalTokens })
                        {
                            self.partial = true
                            break
                        }
                    }
                }
                var consumed = 0
                for (id, offset, child) in ordered {
                    while let turn = candidates.first?.element, turn.endedAt < child.endedAt {
                        candidates.removeFirst()
                        consumed = 0
                    }
                    if let (slot, turn) = candidates.first, !child.models.isEmpty,
                       turn.endedAt.timeIntervalSince(child.endedAt) <= maximumFoldGap,
                       child.totalTokens <= turn.totalTokens - consumed,
                       child.models.allSatisfy(turn.models.contains)
                    {
                        consumed += child.totalTokens
                        let (date, priced) = inherited?[slot] ?? (turn.endedAt, turn.costUSD != nil)
                        if children[id] != nil {
                            charges[id, default: [:]][offset] = (date, priced || child.costUSD != nil)
                        }
                        if !priced, let cost = child.costUSD {
                            kept[id, default: []].append(UsageTurn(
                                endedAt: date,
                                totalTokens: 0,
                                models: child.models,
                                costUSD: cost))
                        }
                        continue
                    }
                    kept[id, default: []].append(child)
                }
            }
            if !children.isEmpty { self.partial = true }
            for (id, turns) in kept {
                sessions[id]?.turns = turns
            }
        }

        private mutating func read(_ url: URL, window: Range<Date>, legacy: Bool) -> Session? {
            let signals = url.lastPathComponent == "signals.json"
            guard let stamp = LocalUsageFileStamp.read(at: url) else { return nil }
            let modified = Date(timeIntervalSince1970: Double(stamp.modifiedSeconds))
            guard modified >= window.lowerBound, !signals || modified < window.upperBound else { return nil }
            let metadata = url.deletingLastPathComponent().appendingPathComponent("summary.json")
            let summary = legacy ? LocalUsageFileStamp.read(at: metadata) : nil
            let fingerprint = signals ? "" : self.pricing.fingerprint
            if !self.forceRefresh, let cached = files.withLock({ $0.object(forKey: url as NSURL) }),
               cached.stamp == stamp, cached.summary == summary, cached.pricing == fingerprint
            {
                self.partial = self.partial || cached.partial
                return cached.session.turns.isEmpty ? nil : cached.session
            }
            guard stamp.size <= 8 * 1024 * 1024, stamp.size <= self.remainingBytes else {
                // A skipped log is not a legacy session. Signals would move its lifetime total into today.
                self.partial = true
                return Session()
            }
            guard let json = self.object(url, stamp: stamp) else { return nil }
            let turns: [UsageTurn]
            var incomplete: Bool
            if signals {
                turns = GrokLocalSessionScanner.signals(json, modified: modified)
                incomplete = turns.isEmpty
            } else {
                let records = json["turns"] as? [Any]
                turns = (records ?? []).compactMap { record in
                    guard let row = record as? [String: Any] else { return nil }
                    return GrokLocalSessionScanner.turn(row, pricing: self.pricing)
                }
                incomplete = records?.count != turns.count
            }
            var session = Session(turns: turns, signals: signals)
            if !turns.isEmpty, let summary {
                guard let info = self.object(metadata, stamp: summary) else { return session }
                if (info["session_kind"] as? String)?.hasPrefix("subagent") == true {
                    session.parent = info["parent_session_id"] as? String
                    if session.parent == nil { incomplete = true }
                }
            }
            self.partial = self.partial || incomplete
            let cached = CachedFile(
                stamp: stamp, summary: summary, pricing: fingerprint, session: session, partial: incomplete)
            files.withLock { $0.setObject(cached, forKey: url as NSURL, cost: Int(stamp.size) + turns.count * 128) }
            return turns.isEmpty ? nil : session
        }

        private mutating func object(_ url: URL, stamp: LocalUsageFileStamp) -> [String: Any]? {
            guard stamp.size <= 8 * 1024 * 1024, stamp.size <= self.remainingBytes,
                  let handle = stamp.openForReading(url)
            else {
                self.partial = true
                return nil
            }
            defer { try? handle.close() }
            self.remainingBytes -= Int(stamp.size)
            guard let data = try? handle.read(upToCount: Int(stamp.size) + 1), data.count == stamp.size,
                  LocalUsageFileStamp.read(at: url) == stamp,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                self.partial = true
                return nil
            }
            return json
        }
    }

    private static func signals(_ json: [String: Any], modified: Date) -> [UsageTurn] {
        guard json["totalTokensBeforeCompaction"] != nil || json["contextTokensUsed"] != nil,
              let before = self.counter(json["totalTokensBeforeCompaction"] ?? 0),
              let context = self.counter(json["contextTokensUsed"] ?? 0), context <= Int.max - before
        else { return [] }
        let primary = (json["primaryModelId"] as? String).map { [$0] } ?? []
        let models = (primary + (json["modelsUsed"] as? [String] ?? []))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return [UsageTurn(endedAt: modified, totalTokens: before + context, models: models)]
    }

    private static func turn(_ record: [String: Any], pricing: CostUsageCustomPricing) -> UsageTurn? {
        guard let timestamp = record["endedAt"] as? String,
              let endedAt = CostUsageScanner.dateFromTimestamp(timestamp)
        else { return nil }
        let usage = record["modelUsage"] as? [String: [String: Any]] ?? [:]
        let usageModels = Array(usage.keys)
        let totalTokens: Int
        if let total = record["totalTokens"] {
            guard let tokens = self.counter(total) else { return nil }
            totalTokens = tokens
        } else {
            // Agent-host turns can contain only per-model counters.
            guard !usage.isEmpty else { return nil }
            var sum = 0
            for row in usage.values {
                guard let tokens = self.modelTokens(row), tokens <= Int.max - sum else { return nil }
                sum += tokens
            }
            totalTokens = sum
        }
        let primary = (record["primaryModelId"] as? String).map { [$0] } ?? []
        let models = (usageModels.isEmpty ? primary : usageModels)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return UsageTurn(
            endedAt: endedAt,
            totalTokens: totalTokens,
            models: models.sorted(),
            partial: record["usageIsIncomplete"] as? Bool == true,
            costUSD: self.estimate(record, models: models, totalTokens: totalTokens, pricing: pricing))
    }

    /// Grok CLI's costUsdTicks can reflect discounts. Price the tokens independently at public API rates.
    private static func estimate(
        _ turn: [String: Any],
        models: [String],
        totalTokens: Int,
        pricing: CostUsageCustomPricing) -> Double?
    {
        if let rows = turn["modelUsage"] {
            guard let usage = rows as? [String: Any], usage.isEmpty || usage.count == models.count else { return nil }
        }
        if models.count == 1, let model = models.first,
           let cost = self.estimate(model: model, usage: turn, tokens: totalTokens, pricing: pricing)
        {
            return cost
        }
        guard let usage = turn["modelUsage"] as? [String: [String: Any]], !usage.isEmpty else { return nil }
        var remaining = totalTokens
        var cost = 0.0
        for (model, counters) in usage {
            var row = counters
            if usage.count == 1, row["modelCalls"] == nil {
                row["modelCalls"] = turn["modelCalls"]
            }
            guard let tokens = Self.modelTokens(row), tokens <= remaining,
                  let amount = Self.estimate(model: model, usage: row, tokens: tokens, pricing: pricing)
            else { return nil }
            remaining -= tokens
            cost += amount
        }
        return remaining == 0 && cost.isFinite ? cost : nil
    }

    private static func estimate(
        model: String, usage: [String: Any], tokens: Int, pricing: CostUsageCustomPricing) -> Double?
    {
        guard let input = counter(usage["inputTokens"]), input <= tokens,
              let output = counter(usage["outputTokens"]), output == tokens - input,
              let cached = counter(usage["cachedReadTokens"]), cached <= input,
              let written = counter(usage["cacheCreationTokens"] ?? 0), written <= input - cached
        else { return nil }
        let name = model.hasSuffix("-build") ? String(model.dropLast("-build".count)) : model
        // Cached reads and writes are part of input. Reasoning is already included in output.
        // Provider-specific by design: Grok CLI build aliases share xAI API prices, never account data.
        let custom = pricing.rates(providerID: "grok", model: model)
            ?? pricing.rates(providerID: "xai", model: name)
        if let rates = custom {
            return CostUsageCustomPricing.costUSD(
                rates: rates,
                inputTokens: input - cached - written,
                outputTokens: output,
                cacheReadTokens: cached,
                cacheWriteTokens: written).flatMap { $0.isFinite ? $0 : nil }
        }
        // A large aggregate cannot establish the context tier of its individual calls.
        guard written == 0, let rates = GrokListPricing.rates(model: name),
              input <= rates.thresholdTokens ?? Int.max || Self.counter(usage["modelCalls"]) == 1
        else { return nil }
        return CostUsagePricing.codexCostUSD(
            pricing: rates,
            inputTokens: input,
            cachedInputTokens: cached,
            outputTokens: output)
    }

    private static func modelTokens(_ row: [String: Any]) -> Int? {
        if let total = row["totalTokens"] { return self.counter(total) }
        guard let input = self.counter(row["inputTokens"]), let output = self.counter(row["outputTokens"]),
              output <= Int.max - input else { return nil }
        return input + output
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
        calendar: Calendar = .current,
        forceRefresh: Bool = false) async throws -> GrokLocalSessionSummary
    {
        try await CostUsageScanExecutor.run { checkCancellation in
            try checkCancellation()
            let summary = Self.scan(
                env: env,
                lookbackDays: lookbackDays,
                now: now,
                calendar: calendar,
                budget: Scan(pricing: .load(environment: env), forceRefresh: forceRefresh),
                cancelled: { (try? checkCancellation()) == nil })
            try checkCancellation()
            return summary
        }
    }

    package static func dayKey(for date: Date, calendar: Calendar) -> String? {
        CostUsageLocalDay.key(from: date, calendar: calendar)
    }
}
