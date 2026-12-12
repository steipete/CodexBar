import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

#if os(macOS)

// MARK: - Cursor Usage Event Models

/// One page of `POST /api/dashboard/get-filtered-usage-events`.
///
/// `totalUsageEventsCount` reports the total number of events matching the query
/// so pagination can stop once every page has been collected.
struct CursorUsageEventsPage: Decodable, Sendable {
    let totalUsageEventsCount: Int?
    let usageEventsDisplay: [CursorUsageEvent]

    private enum CodingKeys: String, CodingKey {
        case totalUsageEventsCount
        case usageEventsDisplay
    }

    private struct ResponseKey: CodingKey {
        let stringValue: String
        var intValue: Int? {
            nil
        }

        init?(stringValue: String) {
            self.stringValue = stringValue
        }

        init?(intValue _: Int) {
            nil
        }
    }

    init(from decoder: Decoder) throws {
        // Empty queries omit both fields; empty terminal pages retain the query's total count.
        // Inspect every key so error envelopes cannot masquerade as confirmed empty usage.
        let responseKeys = try decoder.container(keyedBy: ResponseKey.self).allKeys
        if responseKeys.isEmpty {
            self.totalUsageEventsCount = 0
            self.usageEventsDisplay = []
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedCount = CursorEventNumber.int64(container, .totalUsageEventsCount)
            .flatMap(Int.init(exactly:))
        if let decodedCount, decodedCount < 0 {
            throw DecodingError.dataCorruptedError(
                forKey: .totalUsageEventsCount,
                in: container,
                debugDescription: "Grok Build usage event count cannot be negative")
        }
        self.totalUsageEventsCount = decodedCount
        if decodedCount != nil,
           responseKeys.count == 1,
           responseKeys.first?.stringValue == CodingKeys.totalUsageEventsCount.rawValue
        {
            self.usageEventsDisplay = []
            return
        }
        self.usageEventsDisplay = try container.decode([CursorUsageEvent].self, forKey: .usageEventsDisplay)
    }
}

/// A single account usage event as returned by the Cursor dashboard API.
struct CursorUsageEvent: Decodable, Sendable, Hashable {
    /// Event time in Unix milliseconds (the API serializes this as a string).
    let timestampMS: Int64?
    let model: String?
    let tokenUsage: CursorEventTokenUsage?
    let kind: String?
    let requestsCosts: Double?
    let usageBasedCosts: String?
    let isTokenBasedCall: Bool?
    let owningUser: String?
    let owningTeam: String?
    let cursorTokenFee: Double?
    let isChargeable: Bool?
    let isHeadless: Bool?
    /// What the plan actually deducts, in cents. Distinct from the notional token cost.
    let chargedCents: Double?

    private enum CodingKeys: String, CodingKey {
        case timestamp
        case model
        case tokenUsage
        case kind
        case requestsCosts
        case usageBasedCosts
        case isTokenBasedCall
        case owningUser
        case owningTeam
        case cursorTokenFee
        case isChargeable
        case isHeadless
        case chargedCents
    }

    init(
        timestampMS: Int64?,
        model: String?,
        tokenUsage: CursorEventTokenUsage?,
        kind: String? = nil,
        requestsCosts: Double? = nil,
        usageBasedCosts: String? = nil,
        isTokenBasedCall: Bool? = nil,
        owningUser: String? = nil,
        owningTeam: String? = nil,
        cursorTokenFee: Double? = nil,
        isChargeable: Bool? = nil,
        isHeadless: Bool? = nil,
        chargedCents: Double? = nil)
    {
        self.timestampMS = timestampMS
        self.model = model
        self.tokenUsage = tokenUsage
        self.kind = kind
        self.requestsCosts = requestsCosts
        self.usageBasedCosts = usageBasedCosts
        self.isTokenBasedCall = isTokenBasedCall
        self.owningUser = owningUser
        self.owningTeam = owningTeam
        self.cursorTokenFee = cursorTokenFee
        self.isChargeable = isChargeable
        self.isHeadless = isHeadless
        self.chargedCents = chargedCents
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.timestampMS = CursorEventNumber.int64(container, .timestamp)
        self.model = (try? container.decode(String.self, forKey: .model)).flatMap { $0.isEmpty ? nil : $0 }
        self.tokenUsage = try? container.decode(CursorEventTokenUsage.self, forKey: .tokenUsage)
        self.kind = try? container.decode(String.self, forKey: .kind)
        self.requestsCosts = CursorEventNumber.double(container, .requestsCosts)
        self.usageBasedCosts = try? container.decode(String.self, forKey: .usageBasedCosts)
        self.isTokenBasedCall = try? container.decode(Bool.self, forKey: .isTokenBasedCall)
        self.owningUser = CursorEventNumber.string(container, .owningUser)
        self.owningTeam = CursorEventNumber.string(container, .owningTeam)
        self.cursorTokenFee = CursorEventNumber.double(container, .cursorTokenFee)
        self.isChargeable = try? container.decode(Bool.self, forKey: .isChargeable)
        self.isHeadless = try? container.decode(Bool.self, forKey: .isHeadless)
        self.chargedCents = CursorEventNumber.double(container, .chargedCents)
    }

    var validTimestampMS: Int64? {
        guard let timestampMS = self.timestampMS, timestampMS > 0 else { return nil }
        return timestampMS
    }

    var isGrokBotModel: Bool {
        guard let normalized = self.model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return false
        }
        return normalized == "grok-bot" || normalized.hasPrefix("grok-bot-")
    }
}

/// Token counts and the authoritative token-cost carried by each usage event.
///
/// `totalCents` matches public vendor list pricing, so it is used directly as the
/// cost (converted to USD). Token counts mirror ccusage's mapping, with
/// `cacheWriteTokens` treated as cache-creation input.
struct CursorEventTokenUsage: Decodable, Sendable, Hashable {
    enum Cost: Sendable, Hashable {
        case valid(Double)
        case omitted
        case invalid
    }

    let inputTokens: Int
    let outputTokens: Int
    let cacheWriteTokens: Int
    let cacheReadTokens: Int
    let cost: Cost

    var totalCents: Double? {
        switch self.cost {
        case let .valid(cents):
            cents
        case .omitted, .invalid:
            nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case inputTokens
        case outputTokens
        case cacheWriteTokens
        case cacheReadTokens
        case totalCents
    }

    init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cost: Cost)
    {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.cacheReadTokens = cacheReadTokens
        self.cost = cost
    }

    init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        cacheReadTokens: Int = 0,
        totalCents: Double?,
        isTotalCentsInvalid: Bool = false)
    {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.cacheReadTokens = cacheReadTokens
        if isTotalCentsInvalid {
            self.cost = .invalid
        } else if let totalCents {
            if totalCents >= 0, totalCents.isFinite {
                self.cost = .valid(totalCents)
            } else {
                self.cost = .invalid
            }
        } else {
            self.cost = .omitted
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.inputTokens = CursorEventNumber.int(container, .inputTokens)
        self.outputTokens = CursorEventNumber.int(container, .outputTokens)
        self.cacheWriteTokens = CursorEventNumber.int(container, .cacheWriteTokens)
        self.cacheReadTokens = CursorEventNumber.int(container, .cacheReadTokens)
        self.cost = Self.decodeCost(from: container, key: .totalCents)
    }

    private static func decodeCost(
        from container: KeyedDecodingContainer<CodingKeys>,
        key: CodingKeys) -> Cost
    {
        guard container.contains(key) else { return .omitted }
        if (try? container.decodeNil(forKey: key)) == true {
            return .omitted
        }
        if let value = try? container.decode(Double.self, forKey: key) {
            return (value >= 0 && value.isFinite) ? .valid(value) : .invalid
        }
        if let value = try? container.decode(Int.self, forKey: key) {
            return value >= 0 ? .valid(Double(value)) : .invalid
        }
        if let value = try? container.decode(String.self, forKey: key) {
            guard let parsed = Double(value), parsed.isFinite, parsed >= 0 else {
                return .invalid
            }
            return .valid(parsed)
        }
        return .invalid
    }

    var totalTokens: Int {
        var total = 0
        for value in [self.inputTokens, self.outputTokens, self.cacheWriteTokens, self.cacheReadTokens] {
            guard value >= 0 else { return 0 }
            let (sum, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return 0 }
            total = sum
        }
        return total
    }

    var hasTokens: Bool {
        self.totalTokens > 0
    }
}

/// Result of fetching Cursor usage for a window.
///
/// `daily` carries the API-rate per-day, per-model breakdown (vendor list price from
/// `tokenUsage.totalCents`). `meteredCostUSD` is what Cursor's plan actually deducts over the
/// same window (sum of each event's `chargedCents`); it is `nil` when any valid event omits
/// its metered amount, so callers never mistake a partial sum for the complete window total.
struct CursorCostFetchResult: Sendable {
    let daily: CostUsageDailyReport
    let meteredCostUSD: Double?
    let grokBot: CursorGrokBotSpend?

    init(
        daily: CostUsageDailyReport,
        meteredCostUSD: Double?,
        grokBot: CursorGrokBotSpend? = nil)
    {
        self.daily = daily
        self.meteredCostUSD = meteredCostUSD
        self.grokBot = grokBot
    }
}

/// Lenient numeric decoding because Cursor serializes some numbers as strings.
private enum CursorEventNumber {
    static func string<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> String? {
        if let value = try? container.decode(String.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Int64.self, forKey: key) {
            return String(value)
        }
        return nil
    }

    static func int<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int {
        if let value = try? container.decode(Int.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Double.self, forKey: key) {
            return Int(exactly: value) ?? 0
        }
        if let value = try? container.decode(String.self, forKey: key) {
            return Int(value) ?? Double(value).flatMap(Int.init(exactly:)) ?? 0
        }
        return 0
    }

    static func double<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Double? {
        if let value = try? container.decode(Double.self, forKey: key) {
            return value.isFinite ? value : nil
        }
        if let value = try? container.decode(Int.self, forKey: key) {
            return Double(value)
        }
        if let value = try? container.decode(String.self, forKey: key) {
            guard let decoded = Double(value), decoded.isFinite else { return nil }
            return decoded
        }
        return nil
    }

    static func int64<K: CodingKey>(_ container: KeyedDecodingContainer<K>, _ key: K) -> Int64? {
        if let value = try? container.decode(Int64.self, forKey: key) {
            return value
        }
        if let value = try? container.decode(Double.self, forKey: key) {
            return Int64(exactly: value)
        }
        if let value = try? container.decode(String.self, forKey: key) {
            return Int64(value) ?? Double(value).flatMap(Int64.init(exactly:))
        }
        return nil
    }
}

// MARK: - Cursor Usage Events Fetcher

/// Fetches Cursor token-cost data from the cookie-authenticated dashboard API.
///
/// The caller supplies a resolved `Cookie` header (see ``CursorStatusProbe``); this
/// type only knows how to page the usage endpoints and shape them into a
/// ``CursorCostFetchResult``. Keeping the network surface separate from session
/// resolution makes the mapping unit-testable with a stubbed transport.
struct CursorUsageEventsFetcher: Sendable {
    let baseURL: URL
    let transport: any ProviderHTTPTransport
    var timeout: TimeInterval
    var pageSize: Int
    /// Hard cap so a paging bug can never loop forever (200 * 1000 = 200k events).
    var maxPages: Int

    init(
        baseURL: URL = URL(string: "https://cursor.com")!,
        transport: any ProviderHTTPTransport = ProviderHTTPClient.shared,
        timeout: TimeInterval = 30,
        pageSize: Int = 1000,
        maxPages: Int = 200)
    {
        self.baseURL = baseURL
        self.transport = transport
        self.timeout = timeout
        self.pageSize = pageSize
        self.maxPages = maxPages
    }

    /// Fetch usage events for the given window (or all history when both bounds are nil)
    /// and shape them into the API-rate per-day report plus the Cursor-metered window total.
    ///
    /// A single fetch backs both numbers, so they always cover the exact same window.
    func fetchUsage(
        cookieHeader: String,
        since: Date?,
        until: Date?,
        calendar: Calendar = .current,
        logger: ((String) -> Void)? = nil) async throws -> CursorCostFetchResult
    {
        let events = try await self.fetchAllEvents(
            cookieHeader: cookieHeader,
            since: since,
            until: until,
            logger: logger)
        return CursorCostFetchResult(
            daily: Self.makeDailyReport(from: events, calendar: calendar),
            meteredCostUSD: Self.meteredCostUSD(from: events),
            grokBot: Self.grokBotSpend(from: events))
    }

    private func fetchAllEvents(
        cookieHeader: String,
        since: Date?,
        until: Date?,
        logger: ((String) -> Void)?) async throws -> [CursorUsageEvent]
    {
        var pages: [[CursorUsageEvent]] = []
        var expectedTotal: Int?
        var completed = false
        for page in 1...self.maxPages {
            let response = try await self.fetchPage(
                cookieHeader: cookieHeader,
                page: page,
                since: since,
                until: until)
            let pageEvents = response.usageEventsDisplay
            if let total = response.totalUsageEventsCount {
                if let expectedTotal, expectedTotal != total {
                    throw CostUsageError.cursorPaginationInconsistent(
                        expected: expectedTotal,
                        received: total)
                }
                expectedTotal = total
            }
            if pageEvents.isEmpty {
                completed = true
                break
            }
            pages.append(pageEvents)
            let received = pages.reduce(0) { $0 + $1.count }
            logger?("[cursor-cost] page \(page): \(pageEvents.count) events (\(received) raw total)")
            if pageEvents.count < self.pageSize {
                completed = true
                break
            }
        }
        let rawEvents = pages.flatMap(\.self)
        // A full final page at the safety cap is ambiguous even when its raw count reaches the
        // reported total: Cursor can repeat rows at page boundaries. Require an empty/short page
        // to prove completion before publishing a window total.
        if !completed {
            throw CostUsageError.cursorPaginationIncomplete(expected: expectedTotal, received: rawEvents.count)
        }
        guard let expectedTotal else { return rawEvents }
        guard rawEvents.count >= expectedTotal else {
            throw CostUsageError.cursorPaginationIncomplete(expected: expectedTotal, received: rawEvents.count)
        }
        guard rawEvents.count > expectedTotal else { return rawEvents }

        // The endpoint exposes no stable event ID. Reconcile only the exact number of duplicate
        // rows proven by its authoritative count, choosing matches at adjacent page boundaries.
        // Equal rows remain distinct when the reported count includes both of them.
        var removalsRemaining = rawEvents.count - expectedTotal
        var reconciled = pages.first ?? []
        for index in pages.indices.dropFirst() {
            let page = pages[index]
            let overlap = Self.boundaryOverlap(previousPage: pages[index - 1], currentPage: page)
            let removalCount = min(overlap, removalsRemaining)
            reconciled.append(contentsOf: page.dropFirst(removalCount))
            removalsRemaining -= removalCount
        }
        guard removalsRemaining == 0, reconciled.count == expectedTotal else {
            throw CostUsageError.cursorPaginationInconsistent(
                expected: expectedTotal,
                received: rawEvents.count)
        }
        return reconciled
    }

    private func fetchPage(
        cookieHeader: String,
        page: Int,
        since: Date?,
        until: Date?) async throws -> CursorUsageEventsPage
    {
        var request = URLRequest(url: self.baseURL.appendingPathComponent("/api/dashboard/get-filtered-usage-events"))
        request.httpMethod = "POST"
        request.timeoutInterval = self.timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        // Cursor enforces CSRF on these POST endpoints: a matching Origin is required.
        request.setValue(self.originHeader, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONEncoder().encode(FilteredUsageRequest(
            page: page,
            pageSize: self.pageSize,
            // All-history scans use Date.distantPast locally. Cursor rejects that negative
            // timestamp with HTTP 500; the Unix epoch still includes all Cursor usage.
            startDate: Self.millisString(since.map { max($0, Date(timeIntervalSince1970: 0)) }),
            endDate: Self.millisString(until)))
        let (data, response) = try await self.transport.data(for: request)
        try Self.validate(response)
        return try JSONDecoder().decode(CursorUsageEventsPage.self, from: data)
    }

    // MARK: Request Building

    private struct FilteredUsageRequest: Encodable {
        let page: Int
        let pageSize: Int
        let startDate: String?
        let endDate: String?
    }

    private var originHeader: String {
        guard let scheme = self.baseURL.scheme, let host = self.baseURL.host else {
            return "https://cursor.com"
        }
        return "\(scheme)://\(host)"
    }

    private static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw CursorStatusProbeError.networkError("Invalid response")
        }
        switch http.statusCode {
        case 200: return
        case 401: throw CursorStatusProbeError.notLoggedIn
        case 403: throw CursorStatusProbeError.costRequestForbidden
        default: throw CursorStatusProbeError.networkError("HTTP \(http.statusCode)")
        }
    }

    private static func millisString(_ date: Date?) -> String? {
        date.map { String(Int64(($0.timeIntervalSince1970 * 1000).rounded())) }
    }

    /// The endpoint exposes no stable event ID. Detect exact overlap only at adjacent page
    /// boundaries; the caller uses the authoritative total count to decide whether removal is valid.
    private static func boundaryOverlap(
        previousPage: [CursorUsageEvent],
        currentPage: [CursorUsageEvent]) -> Int
    {
        let limit = min(previousPage.count, currentPage.count)
        guard limit > 0 else { return 0 }
        for count in stride(from: limit, through: 1, by: -1)
            where previousPage.suffix(count).elementsEqual(currentPage.prefix(count))
        {
            return count
        }
        return 0
    }

    // MARK: Mapping

    /// Cursor-metered spend in USD: the sum of each event's `chargedCents` (what the plan
    /// deducts), distinct from the API-rate `tokenUsage.totalCents`. Returns `nil` when no
    /// valid event omitted `chargedCents`, so callers never publish a partial lower-bound total.
    static func meteredCostUSD(from events: [CursorUsageEvent]) -> Double? {
        var totalCents = 0.0
        var sawValidEvent = false
        for event in events {
            guard event.validTimestampMS != nil else { continue }
            sawValidEvent = true
            guard let cents = event.chargedCents, cents >= 0 else { return nil }
            let nextTotal = totalCents + cents
            guard nextTotal.isFinite else { return nil }
            totalCents = nextTotal
        }
        return sawValidEvent ? totalCents / 100.0 : nil
    }

    /// Grok Bot slice of `meteredCostUSD` and request count. Returns `nil` when there are no
    /// valid Grok Bot events or any omits `chargedCents`, matching ``meteredCostUSD(from:)``.
    static func grokBotSpend(from events: [CursorUsageEvent]) -> CursorGrokBotSpend? {
        let grokBotEvents = events.filter { $0.validTimestampMS != nil && $0.isGrokBotModel }
        guard let chargedUSD = Self.meteredCostUSD(from: grokBotEvents) else { return nil }
        return CursorGrokBotSpend(chargedUSD: chargedUSD, requests: grokBotEvents.count)
    }

    /// Group usage events into per-day, per-model cost entries.
    ///
    /// Events without token usage (or with all-zero token counts) are skipped, matching
    /// ccusage. `totalCents / 100` is the authoritative cost and `cacheWriteTokens` maps
    /// to cache-creation input.
    static func makeDailyReport(
        from events: [CursorUsageEvent],
        calendar: Calendar = .current,
        modelsDevCatalog: ModelsDevCatalog? = nil,
        cacheRoot: URL? = nil) -> CostUsageDailyReport
    {
        var days: [String: [String: ModelAccumulator]] = [:]
        var resolvedCatalog = modelsDevCatalog
        for event in events {
            guard let timestampMS = event.validTimestampMS,
                  let usage = event.tokenUsage,
                  usage.hasTokens
            else { continue }
            let date = Date(timeIntervalSince1970: Double(timestampMS) / 1000.0)
            let dayKey = CostUsageLocalDay.key(from: date, calendar: calendar)
            let model = event.model ?? "unknown"
            var estimatedCents: Double?
            if usage.cost == .omitted {
                // Resolve lazily once; an explicit empty catalog prevents per-lookup cache reads.
                let catalog = resolvedCatalog ?? ModelsDevCache.load(cacheRoot: cacheRoot).artifact?.catalog
                    ?? ModelsDevCatalog(providers: [:])
                resolvedCatalog = catalog
                estimatedCents = Self.estimatedListPriceCents(
                    for: usage, eventDate: date, model: model, modelsDevCatalog: catalog)
            }
            var modelsForDay = days[dayKey] ?? [:]
            var accumulator = modelsForDay[model] ?? ModelAccumulator()
            accumulator.add(usage, estimatedCents: estimatedCents)
            modelsForDay[model] = accumulator
            days[dayKey] = modelsForDay
        }

        let entries = days.keys.sorted().map { dayKey in
            Self.makeEntry(date: dayKey, models: days[dayKey] ?? [:])
        }
        return CostUsageDailyReport(data: entries, summary: Self.makeSummary(from: entries))
    }

    private struct ModelAccumulator {
        var inputTokens: Int? = 0
        var outputTokens: Int? = 0
        var cacheReadTokens: Int? = 0
        var cacheCreationTokens: Int? = 0
        var costUSD: Double?
        var costInvalid = false
        var pricedRequests = 0
        var requestCount: Int? = 0
        var estimatedRequests = 0
        var unpricedRequests = 0

        mutating func add(
            _ usage: CursorEventTokenUsage,
            estimatedCents: Double? = nil)
        {
            self.inputTokens = Self.checkedSum(self.inputTokens, usage.inputTokens)
            self.outputTokens = Self.checkedSum(self.outputTokens, usage.outputTokens)
            self.cacheReadTokens = Self.checkedSum(self.cacheReadTokens, usage.cacheReadTokens)
            self.cacheCreationTokens = Self.checkedSum(self.cacheCreationTokens, usage.cacheWriteTokens)
            switch usage.cost {
            case let .valid(totalCents):
                self.costUSD = Self.checkedKnownCostSum(
                    self.costUSD,
                    totalCents,
                    alreadyInvalid: &self.costInvalid)
                self.pricedRequests += 1

            case .omitted:
                if let estimatedCents {
                    self.costUSD = Self.checkedKnownCostSum(
                        self.costUSD,
                        estimatedCents,
                        alreadyInvalid: &self.costInvalid)
                    self.estimatedRequests += 1
                } else {
                    self.unpricedRequests += 1
                }

            case .invalid:
                self.costInvalid = true
                self.costUSD = nil
                self.unpricedRequests += 1
            }
            self.requestCount = Self.checkedSum(self.requestCount, 1)
        }

        var totalTokens: Int? {
            Self.checkedSum([
                self.inputTokens,
                self.outputTokens,
                self.cacheReadTokens,
                self.cacheCreationTokens,
            ])
        }

        private static func checkedSum(_ lhs: Int?, _ rhs: Int) -> Int? {
            guard let lhs else { return nil }
            let (sum, overflow) = lhs.addingReportingOverflow(rhs)
            return overflow ? nil : sum
        }

        static func checkedSum(_ values: [Int?]) -> Int? {
            values.reduce(0 as Int?) { partial, value in
                guard let value else { return nil }
                return Self.checkedSum(partial, value)
            }
        }

        static func checkedKnownCostSum(
            _ lhsUSD: Double?,
            _ rhsCents: Double?,
            alreadyInvalid: inout Bool) -> Double?
        {
            if alreadyInvalid {
                return nil
            }
            guard let rhsCents else { return lhsUSD }
            guard rhsCents >= 0, rhsCents.isFinite else {
                alreadyInvalid = true
                return nil
            }
            let sum = (lhsUSD ?? 0) + rhsCents / 100.0
            guard sum.isFinite else {
                alreadyInvalid = true
                return nil
            }
            return sum
        }
    }

    private static func makeEntry(date: String, models: [String: ModelAccumulator]) -> CostUsageDailyReport.Entry {
        var inputTokens: Int? = 0
        var outputTokens: Int? = 0
        var cacheReadTokens: Int? = 0
        var cacheCreationTokens: Int? = 0
        var requestCount: Int? = 0
        var costUSD: Double?
        var pricedRequestCount = 0
        var estimatedRequestCount = 0
        var unpricedRequestCount = 0
        var breakdowns: [CostUsageDailyReport.ModelBreakdown] = []

        for (model, accumulator) in models {
            inputTokens = ModelAccumulator.checkedSum([inputTokens, accumulator.inputTokens])
            outputTokens = ModelAccumulator.checkedSum([outputTokens, accumulator.outputTokens])
            cacheReadTokens = ModelAccumulator.checkedSum([cacheReadTokens, accumulator.cacheReadTokens])
            cacheCreationTokens = ModelAccumulator.checkedSum([cacheCreationTokens, accumulator.cacheCreationTokens])
            requestCount = ModelAccumulator.checkedSum([requestCount, accumulator.requestCount])
            costUSD = Self.checkedKnownUSDTotal(costUSD, accumulator.costUSD)
            pricedRequestCount += accumulator.pricedRequests
            estimatedRequestCount += accumulator.estimatedRequests
            unpricedRequestCount += accumulator.unpricedRequests
            breakdowns.append(CostUsageDailyReport.ModelBreakdown(
                modelName: model,
                costUSD: accumulator.costUSD,
                totalTokens: accumulator.totalTokens,
                requestCount: accumulator.requestCount))
        }

        return CostUsageDailyReport.Entry(
            date: date,
            inputTokens: inputTokens,
            outputTokens: outputTokens,
            cacheReadTokens: cacheReadTokens,
            cacheCreationTokens: cacheCreationTokens,
            totalTokens: ModelAccumulator.checkedSum([
                inputTokens,
                outputTokens,
                cacheReadTokens,
                cacheCreationTokens,
            ]),
            requestCount: requestCount,
            costUSD: costUSD,
            modelsUsed: models.keys.sorted(),
            modelBreakdowns: Self.sortedBreakdowns(breakdowns),
            unpricedRequestCount: unpricedRequestCount > 0 ? unpricedRequestCount : nil,
            unmeteredRequestCount: nil,
            estimatedRequestCount: estimatedRequestCount > 0 ? estimatedRequestCount : nil,
            // Coverage must not lose valid requests just because an invalid cost from the
            // same model failed the whole aggregate closed; carry the per-event count.
            pricedRequestCount: pricedRequestCount > 0 ? pricedRequestCount : nil)
    }

    /// List-price estimate for events whose vendor omitted totalCents, resolved through
    /// cached and bundled catalog tables without any network access.
    /// Cursor counters are disjoint: input excludes cached reads and writes.
    /// Codex/OpenAI treats cache tokens as a subset of total input, so they are folded
    /// into the input count for that route only. Claude bills input and cache tokens
    /// disjointly, so the original counters are preserved for the Claude fallback.
    /// Cursor emits dotted Claude aliases such as "claude-4.5-sonnet"; the bundled
    /// Claude catalog keys on "claude-sonnet-4-5", so the alias order is swapped before
    /// that lookup. Grok models then try the models.dev `xai` catalog with disjoint counters,
    /// and finally bundled xAI and Cursor Composer list prices for exact model IDs.
    private static func estimatedListPriceCents(
        for usage: CursorEventTokenUsage,
        eventDate: Date,
        model: String,
        modelsDevCatalog: ModelsDevCatalog) -> Double?
    {
        guard usage.cost == .omitted else { return nil }
        if let usd = CostUsagePricing.codexCostUSD(
            model: model,
            inputTokens: usage.inputTokens + usage.cacheReadTokens + usage.cacheWriteTokens,
            cachedInputTokens: usage.cacheReadTokens,
            outputTokens: usage.outputTokens,
            cacheWriteInputTokens: usage.cacheWriteTokens,
            pricingDate: eventDate,
            modelsDevCatalog: modelsDevCatalog,
            customPricing: .empty)
        {
            return usd * 100
        }
        if let usd = CostUsagePricing.claudeCostUSD(
            model: Self.cursorClaudeCatalogModel(model),
            inputTokens: usage.inputTokens,
            cacheReadInputTokens: usage.cacheReadTokens,
            cacheCreationInputTokens: usage.cacheWriteTokens,
            outputTokens: usage.outputTokens,
            pricingDate: eventDate,
            modelsDevCatalog: modelsDevCatalog)
        {
            return usd * 100
        }
        // Provider-specific by design: Cursor Grok usage events are priced from models.dev's xAI
        // catalog after Codex/Claude miss; this is an estimate route, not Grok provider ownership.
        if model.hasPrefix("grok-"),
           let usd = CostUsagePricing.providerCostUSD(
               providerID: "xai",
               model: model,
               inputTokens: usage.inputTokens,
               cachedInputTokens: usage.cacheReadTokens,
               cacheWriteInputTokens: usage.cacheWriteTokens,
               outputTokens: usage.outputTokens,
               pricingDate: eventDate,
               catalog: modelsDevCatalog,
               customPricing: .empty)
        {
            return usd * 100
        }
        if let usd = CursorBundledListPricing.costUSD(
            model: model,
            inputTokens: usage.inputTokens,
            cacheReadTokens: usage.cacheReadTokens,
            cacheWriteTokens: usage.cacheWriteTokens,
            outputTokens: usage.outputTokens)
        {
            return usd * 100
        }
        return nil
    }

    private static func cursorClaudeCatalogModel(_ model: String) -> String {
        guard let match = model.wholeMatch(of: /^claude-(\d+)\.(\d+)-(sonnet|opus|haiku)(-.*)?$/) else { return model }
        return "claude-\(match.3)-\(match.1)-\(match.2)\(match.4 ?? "")"
    }

    private static func makeSummary(from entries: [CostUsageDailyReport.Entry]) -> CostUsageDailyReport.Summary {
        var totalInput: Int? = 0
        var totalOutput: Int? = 0
        var totalCacheRead: Int? = 0
        var totalCacheCreation: Int? = 0
        var totalTokens: Int? = 0
        var totalCost: Double? = entries.isEmpty ? 0 : nil
        for entry in entries {
            totalInput = ModelAccumulator.checkedSum([totalInput, entry.inputTokens])
            totalOutput = ModelAccumulator.checkedSum([totalOutput, entry.outputTokens])
            totalCacheRead = ModelAccumulator.checkedSum([totalCacheRead, entry.cacheReadTokens])
            totalCacheCreation = ModelAccumulator.checkedSum([totalCacheCreation, entry.cacheCreationTokens])
            totalTokens = ModelAccumulator.checkedSum([totalTokens, entry.totalTokens])
            totalCost = Self.checkedKnownUSDTotal(totalCost, entry.costUSD)
        }
        return CostUsageDailyReport.Summary(
            totalInputTokens: totalInput,
            totalOutputTokens: totalOutput,
            cacheReadTokens: totalCacheRead,
            cacheCreationTokens: totalCacheCreation,
            totalTokens: totalTokens,
            totalCostUSD: totalCost)
    }

    private static func checkedKnownUSDTotal(_ lhs: Double?, _ rhs: Double?) -> Double? {
        switch (lhs, rhs) {
        case let (left?, right?):
            let sum = left + right
            return sum.isFinite ? sum : nil
        case let (left?, nil):
            return left
        case let (nil, right?):
            return right
        case (nil, nil):
            return nil
        }
    }

    private static func sortedBreakdowns(
        _ breakdowns: [CostUsageDailyReport.ModelBreakdown]) -> [CostUsageDailyReport.ModelBreakdown]
    {
        breakdowns.sorted { lhs, rhs in
            let lhsCost = lhs.costUSD ?? -1
            let rhsCost = rhs.costUSD ?? -1
            if lhsCost != rhsCost {
                return lhsCost > rhsCost
            }
            let lhsTokens = lhs.totalTokens ?? -1
            let rhsTokens = rhs.totalTokens ?? -1
            if lhsTokens != rhsTokens {
                return lhsTokens > rhsTokens
            }
            return lhs.modelName < rhs.modelName
        }
    }
}

#endif
