import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct ArchitectInferencePluginTests {
    /// Documented `GET /v1/exchange/balance` fields with synthetic values.
    static let balanceFixture =
        #"{"deposited":120,"credited":5,"withdrawn":20,"held":1.5,"spent":103.5,"available":3.5}"#
    static let emptyReceipts = #"{"receipts":[],"next_cursor":null}"#

    @Test(arguments: BundledPluginTestSupport.engines)
    func `receipts paginate, aggregate meters, and stop at local midnight`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try Self.localNoon()
        let midnight = Calendar.current.startOfDay(for: now)
        let settled = Self.receipt(
            created: Self.timestamp(midnight.addingTimeInterval(7200)),
            status: "settled",
            charge: "1.25",
            meters: #"{"uncached_input":100,"cache_read":50,"cache_write_short":10,"cache_write_long":5,"generation":20}"#,
            reasoning: "7")
        let credited = Self.receipt(
            created: Self.timestamp(midnight.addingTimeInterval(3600)),
            status: "credited",
            charge: "0.75",
            meters: #"{"uncached_input":10,"generation":4}"#)
        let pending = Self.receipt(
            created: Self.timestamp(midnight.addingTimeInterval(2700)),
            status: "pending",
            charge: "0.5")
        let released = Self.receipt(
            created: Self.timestamp(midnight.addingTimeInterval(1800)),
            status: "released")
        let reserved = Self.receipt(
            created: Self.timestamp(midnight.addingTimeInterval(900)),
            status: "reserved",
            charge: "0.25")
        let pageOne = Self.page([settled, credited, pending, released, reserved], nextCursor: "next page&x=1")
        let old = Self.receipt(
            created: Self.timestamp(midnight.addingTimeInterval(-3600), fraction: ".123456789"),
            status: "settled",
            charge: "9.99")
        let skipped = Self.receipt(
            created: Self.timestamp(midnight.addingTimeInterval(600)),
            status: "settled",
            charge: "0.5")
        let pageTwo = Self.page([old, skipped], nextCursor: "page-3")
        let log = URLLog()

        let snapshot = try await Self.fetch(
            engine, now: now, log: log,
            receipts: { cursor in
                switch cursor {
                case nil: (pageOne, 200)
                case "next page&x=1": (pageTwo, 200)
                default: ("unexpected cursor", 500)
                }
            })
        #expect(log.values == [
            "https://router.inference.ai.exchange/v1/exchange/balance",
            "https://router.inference.ai.exchange/v1/exchange/receipts?limit=500",
            "https://router.inference.ai.exchange/v1/exchange/receipts?limit=500&cursor=next%20page%26x%3D1",
        ])
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary == nil)
        #expect(snapshot.tertiary == nil)
        #expect(snapshot.providerCost == nil)
        let sections = snapshot.details
        #expect(sections.map(\.title) == ["Balance", "Spend"])
        let balanceRows = try #require(sections.first).rows
        #expect(balanceRows.map(\.label) == ["Balance", "Held", "Deposited", "Credited", "Spent", "Withdrawn"])
        #expect(balanceRows.map(\.value) == ["$3.50", "$1.50", "$120.00", "$5.00", "$103.50", "$20.00"])
        let spendRows = sections.last?.rows ?? []
        #expect(spendRows.map(\.label) == ["Spent today", "Receipts today", "Pending receipts"])
        #expect(spendRows.map(\.value) == ["$2.00", "3", "2"])
        let costUsage = try #require(snapshot.costUsage)
        #expect(costUsage.currencyCode == "USD")
        #expect(costUsage.historyDays == 1)
        #expect(costUsage.costProvenance == .vendorMetered)
        #expect(costUsage.last30DaysCostUSD == 2)
        #expect(costUsage.last30DaysTokens == 199)
        #expect(costUsage.meteredCostUSD == nil)
        let day = try #require(costUsage.daily.first)
        #expect(day.date == Self.localDay(now))
        #expect(day.inputTokens == 110)
        #expect(day.cacheReadTokens == 50)
        #expect(day.cacheCreationTokens == 15)
        #expect(day.outputTokens == 24)
        #expect(day.reasoningTokens == 7)
        #expect(day.totalTokens == 199)
        #expect(day.requestCount == 2)
        #expect(day.costUSD == 2)
        #expect(day.estimatedRequestCount == nil)
        #expect(snapshot.identity?.loginMethod == "API key")
        #expect(snapshot.dataConfidence == .exact)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `zero receipts still publish zero today cost and optional balance rows stay absent`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try Self.localNoon()
        let snapshot = try await Self.fetch(
            engine, now: now, balance: #"{"available":0}"#,
            receipts: { _ in (Self.emptyReceipts, 200) })
        #expect(snapshot.details.first?.rows.map(\.label) == ["Balance"])
        #expect(snapshot.details.first?.rows.first?.value == "$0.00")
        #expect(snapshot.details.last?.rows.map(\.label) == ["Spent today", "Receipts today"])
        #expect(snapshot.details.last?.rows.map(\.value) == ["$0.00", "0"])
        let costUsage = try #require(snapshot.costUsage)
        #expect(costUsage.costProvenance == .vendorMetered)
        #expect(costUsage.last30DaysCostUSD == 0)
        #expect(costUsage.last30DaysTokens == 0)
        let day = try #require(costUsage.daily.first)
        #expect(day.date == Self.localDay(now))
        #expect(day.costUSD == 0)
        #expect(day.totalTokens == 0)
        #expect(day.requestCount == 0)
        #expect(day.inputTokens == 0)
        #expect(day.outputTokens == 0)

        let nullable = try await Self.fetch(
            engine, now: now,
            balance: #"{"available":4,"held":null,"deposited":10,"credited":null,"spent":6,"withdrawn":null}"#,
            receipts: { _ in (#"{"receipts":[]}"#, 200) })
        #expect(nullable.details.first?.rows.map(\.label) == ["Balance", "Deposited", "Spent"])
        #expect(nullable.details.first?.rows.map(\.value) == ["$4.00", "$10.00", "$6.00"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `an old first receipt stops before later receipts and an empty cursor ends paging`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try Self.localNoon()
        let midnight = Calendar.current.startOfDay(for: now)
        let log = URLLog()
        let page = Self.page(
            [
                Self.receipt(
                    created: Self.timestamp(midnight.addingTimeInterval(-60)),
                    status: "settled",
                    charge: "9.99"),
                Self.receipt(
                    created: Self.timestamp(midnight.addingTimeInterval(60)),
                    status: "settled",
                    charge: "0.5"),
            ],
            nextCursor: "page-2")
        let snapshot = try await Self.fetch(
            engine, now: now, log: log, receipts: { _ in (page, 200) })
        #expect(log.values.filter { $0.contains("/receipts") }.count == 1)
        #expect(snapshot.details.last?.rows.map(\.label) == ["Spent today", "Receipts today"])
        #expect(snapshot.details.last?.rows.map(\.value) == ["$0.00", "0"])
        #expect(snapshot.costUsage?.last30DaysCostUSD == 0)

        let emptyCursorLog = URLLog()
        let single = Self.page(
            [Self.receipt(
                created: Self.timestamp(midnight.addingTimeInterval(60)),
                status: "credited",
                charge: "1.5")],
            nextCursor: "")
        let singleSnapshot = try await Self.fetch(
            engine, now: now, log: emptyCursorLog, receipts: { _ in (single, 200) })
        #expect(emptyCursorLog.values.filter { $0.contains("/receipts") }.count == 1)
        #expect(singleSnapshot.details.last?.rows.map(\.value) == ["$1.50", "1"])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `ten receipt pages mark the scan partial without fetching an eleventh`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try Self.localNoon()
        let today = Self.timestamp(Calendar.current.startOfDay(for: now).addingTimeInterval(60))
        let counter = Counter()
        let log = URLLog()
        let snapshot = try await Self.fetch(
            engine, now: now, log: log,
            receipts: { _ in
                counter.increment()
                let page = counter.value
                guard page <= 10 else { return (#"{"receipts":[]}"#, 500) }
                let body = Self.page(
                    [Self.receipt(created: today, status: "settled", charge: "0.25")],
                    nextCursor: "page-\(page + 1)")
                return (body, 200)
            })
        #expect(counter.value == 10)
        #expect(log.values.filter { $0.contains("/receipts") }.count == 10)
        let spendRows = try #require(snapshot.details.last).rows
        #expect(spendRows.map(\.label) == ["Spent today", "Receipts today", "Receipt scan"])
        #expect(spendRows.map(\.value) == ["$2.50", "10", "Partial (page limit)"])
        let costUsage = try #require(snapshot.costUsage)
        #expect(costUsage.last30DaysCostUSD == 2.5)
        #expect(costUsage.daily.first?.requestCount == 10)
        #expect(costUsage.daily.first?.costUSD == 2.5)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed balance payloads fail closed without echoing the body`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try Self.localNoon()
        for balance in [
            "private-response", "null", "[]", "42", "{}",
            #"{"available":"private-response"}"#,
            #"{"available":1e400}"#,
            #"{"available":10,"held":"private-response"}"#,
            #"{"available":10,"held":[]}"#,
            #"{"available":10,"credited":true}"#,
        ] {
            await Self.expectFailure(
                engine, now: now, balance: balance, receipts: { _ in (Self.emptyReceipts, 200) },
                kind: .parseFailure)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed receipt payloads and meters fail closed without echoing the body`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try Self.localNoon()
        let today = Self.timestamp(Calendar.current.startOfDay(for: now).addingTimeInterval(60))
        let bodies = [
            "private-response", "null", "[]", "42", "{}",
            #"{"receipts":{}}"#,
            #"{"receipts":["private-response"]}"#,
            Self.page([#"{"settlement_status":"settled","buyer_charge_usd":1}"#]),
            Self.page([#"{"created_at":123,"settlement_status":"settled","buyer_charge_usd":1}"#]),
            Self.page([#"{"created_at":"yesterday","settlement_status":"settled","buyer_charge_usd":1}"#]),
            Self
                .page(
                    [
                        #"{"created_at":"2026-12-24T01:53:26.302509706","settlement_status":"settled","buyer_charge_usd":1}"#,
                    ]),
            Self.page([Self.receipt(created: today, status: "private-response", charge: "1")]),
            Self.page([#"{"created_at":"\#(today)","buyer_charge_usd":1}"#]),
            Self.page([Self.receipt(created: today, status: "reserved", charge: #""private-response""#)]),
            Self.page([Self.receipt(created: today, status: "released", charge: #""private-response""#)]),
            Self.page([Self.receipt(created: today, status: "settled")]),
            Self.page([Self.receipt(created: today, status: "settled", charge: "null")]),
            Self.page([Self.receipt(created: today, status: "settled", charge: "-0.01")]),
            Self.page([Self.receipt(created: today, status: "settled", charge: #""private-response""#)]),
            Self.page([Self.receipt(created: today, status: "settled", charge: "1", meters: "[]")]),
            Self.page([Self.receipt(created: today, status: "settled", charge: "1", meters: #""private-response""#)]),
            Self.page([
                Self.receipt(
                    created: today, status: "settled", charge: "1",
                    meters: #"{"uncached_input":"private-response"}"#),
            ]),
            Self.page([
                Self.receipt(created: today, status: "settled", charge: "1", meters: #"{"uncached_input":-1}"#),
            ]),
            Self.page([
                Self.receipt(created: today, status: "settled", charge: "1", meters: #"{"cache_read":1.5}"#),
            ]),
            Self.page([
                Self.receipt(created: today, status: "settled", charge: "1", reasoning: "-1"),
            ]),
            Self.page([
                Self.receipt(created: today, status: "settled", charge: "1", reasoning: "1.5"),
            ]),
            #"{"receipts":[],"next_cursor":42}"#,
            #"{"receipts":[],"next_cursor":true}"#,
        ]
        for body in bodies {
            await Self.expectFailure(
                engine, now: now, balance: #"{"available":10}"#, receipts: { _ in (body, 200) },
                kind: .parseFailure)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP errors keep their classification on both endpoints without echoing the body`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try Self.localNoon()
        for (code, kind) in [
            (401, ProviderFetchClassifiedError.Kind.authenticationExpired), (403, .permissionDenied),
            (429, .rateLimited), (503, .providerUnavailable), (400, .apiFailure), (404, .apiFailure),
        ] {
            await Self.expectFailure(
                engine, now: now, balance: "private-response", balanceStatus: code,
                receipts: { _ in (Self.emptyReceipts, 200) }, kind: kind)
            { message in
                if code == 403 { #expect(message.contains("read scope")) }
            }
            await Self.expectFailure(
                engine, now: now, balance: Self.balanceFixture, balanceStatus: 200,
                receipts: { _ in ("private-response", code) }, kind: kind)
            { message in
                if code == 403 { #expect(message.contains("read scope")) }
            }
        }
    }

    @Test
    func `credentials stay explicit, aliased, and provider defaults off`() throws {
        let descriptor = ArchitectInferenceProviderDescriptor.descriptor
        let credentials = try #require(descriptor.credentials)
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.metadata.balanceOnly)
        #expect(descriptor.menuBarMetrics == .automaticOnly)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(!descriptor.tokenCost.showsCostMenuSection)
        #expect(descriptor.tokenCost.noDataMessage() == "No settled Architect Inference receipts in this period.")
        #expect(
            credentials.resolveToken(environment: ["ARCHITECT_INFERENCE_API_KEY": "fixture-key"])?.token
                == "fixture-key")
        #expect(credentials.resolveToken(environment: ["ARCHITECT_API_KEY": "fixture-key"])?.token == "fixture-key")
        #expect(credentials.resolveToken(environment: ["ARCHITECT_API_KEY": " 'alias' "])?.token == "alias")
        #expect(credentials.resolveToken(environment: ["ARCHITECT_INFERENCE_API_KEY": "  "]) == nil)
        #expect(credentials.resolveToken(environment: ["OTHER_API_KEY": "fixture-key"]) == nil)
    }

    private static func localNoon() throws -> Date {
        let calendar = Calendar.current
        let components = DateComponents(year: 2026, month: 12, day: 24, hour: 12)
        return try #require(calendar.date(from: components))
    }

    private static func localDay(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0)
    }

    private static func timestamp(_ date: Date, fraction: String = ".302509706") -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: date) + fraction + "Z"
    }

    private static func receipt(
        created: String,
        status: String,
        charge: String? = nil,
        meters: String? = nil,
        reasoning: String? = nil) -> String
    {
        var fields = [
            #""created_at":"\#(created)""#,
            #""settlement_status":"\#(status)""#,
        ]
        if let charge { fields.append(#""buyer_charge_usd":\#(charge)"#) }
        if let meters { fields.append(#""meters":\#(meters)"#) }
        if let reasoning { fields.append(#""reasoning_tokens":\#(reasoning)"#) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    private static func page(_ receipts: [String], nextCursor: String? = nil) -> String {
        let cursor = nextCursor.map { #","next_cursor":"\#($0)""# } ?? ""
        return #"{"receipts":[\#(receipts.joined(separator: ","))]\#(cursor)}"#
    }

    private static func expectFailure(
        _ engine: ProviderPluginEngineKind,
        now: Date,
        balance: String,
        balanceStatus: Int = 200,
        receipts: @escaping @Sendable (String?) -> (String, Int),
        kind: ProviderFetchClassifiedError.Kind,
        message check: (String) -> Void = { _ in }) async
    {
        do {
            _ = try await self.fetch(
                engine,
                now: now,
                balance: balance,
                balanceStatus: balanceStatus,
                receipts: receipts)
            Issue.record("Expected classified failure for \(balance)")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == kind)
            #expect(!error.message.contains("private-response"))
            #expect(!error.message.contains("fixture-key"))
            check(error.message)
        } catch {
            Issue.record("Unexpected failure: \(error)")
        }
    }

    static func fetch(
        _ engine: ProviderPluginEngineKind,
        now: Date,
        balance: String = Self.balanceFixture,
        balanceStatus: Int = 200,
        log: URLLog? = nil,
        receipts: (@Sendable (String?) -> (String, Int))? = nil) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "architectinference", engine: engine, transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
                #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
                log?.append(url.absoluteString)
                if url.path == "/v1/exchange/balance" {
                    return try BundledPluginTestSupport.response(request, body: balance, status: balanceStatus)
                }
                #expect(url.path == "/v1/exchange/receipts")
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                #expect(items.first { $0.name == "limit" }?.value == "500")
                let cursor = items.first { $0.name == "cursor" }?.value
                let (body, status) = receipts?(cursor) ?? (Self.emptyReceipts, 200)
                return try BundledPluginTestSupport.response(request, body: body, status: status)
            })
        return try await runtime.fetchUsage(
            secrets: ["ARCHITECT_INFERENCE_API_KEY": "fixture-key"], now: now)
    }
}

/// Serializes received request URLs for assertion after an async fetch.
final class URLLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []

    func append(_ value: String) {
        self.lock.withLock { self.items.append(value) }
    }

    var values: [String] {
        self.lock.withLock { self.items }
    }
}
