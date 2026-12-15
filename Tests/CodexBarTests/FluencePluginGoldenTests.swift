import Foundation
import Testing
@testable import CodexBarCore

struct FluencePluginGoldenTests {
    @Test(arguments: BundledPluginTestSupport.engines)
    func `plan percentage is whole percent and account supplies balance`(
        engine: ProviderPluginEngineKind) async throws
    {
        let key = FluenceTestSupport.keyBody.replacingOccurrences(
            of: #""plan":null"#, with: #""plan":"# + FluenceTestSupport.plan)
        let snapshot = try await FluenceTestSupport.snapshot(engine: engine, keyBody: key)
        #expect(snapshot.primary?.usedPercent == 15.6)
        #expect(snapshot.primary?.resetsAt == ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z"))
        #expect(snapshot.primary?.windowMinutes == 25200)
        #expect(snapshot.identity?.loginMethod == "Balance: $25.00")
        #expect(snapshot.identity?.providerID == .fluence)
        #expect(snapshot.providerCost == nil)
        #expect(snapshot.detailRow(label: "Plan")?.value == "fixture-plan (month, active)")
        #expect(snapshot.detailRow(label: "Included usage")?.value == "$100.00")
        #expect(snapshot.detailRow(label: "Plan used")?.value == "15.6%")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `plan reset seconds round up to representable window minutes`(
        engine: ProviderPluginEngineKind) async throws
    {
        let plan = FluenceTestSupport.plan.replacingOccurrences(
            of: "2027-01-01T00:00:00Z", with: "2027-01-01T00:00:30Z")
        let key = FluenceTestSupport.keyBody.replacingOccurrences(of: #""plan":null"#, with: #""plan":"# + plan)
        let snapshot = try await FluenceTestSupport.snapshot(engine: engine, keyBody: key)
        #expect(snapshot.primary?.usedPercent == 15.6)
        #expect(snapshot.primary?.windowMinutes == 25201)
        #expect(snapshot.identity != nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `key cap supplies quota without spend summary`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await FluenceTestSupport.snapshot(
            engine: engine, keyBody: #"{"data":{"plan":null,"limit":30,"usage":5,"limit_remaining":null}}"#)
        #expect(try abs(#require(snapshot.primary?.usedPercent) - 100.0 / 6) < 0.00001)
        #expect(snapshot.providerCost == nil)
        #expect(snapshot.detailRow(label: "API key limit")?.value == "$30.00")
        #expect(snapshot.detailRow(label: "API key used")?.value == "$5.00")
        #expect(snapshot.detailRow(label: "API key remaining")?.value == "$25.00")
        #expect(snapshot.detailRow(label: "Plan")?.value == "No plan")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `uncapped current month spend uses daily nano charges`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await FluenceTestSupport.snapshot(engine: engine)
        #expect(snapshot.primary == nil)
        #expect(try abs(#require(snapshot.providerCost?.used) - 2.023146567) < 0.000000001)
        #expect(snapshot.providerCost?.period == "This month (Fluence)")
        #expect(snapshot.providerCost?.balance == 25)
        let presentation = FluenceProviderDescriptor.descriptor.presentation.cost(snapshot: snapshot)
        #expect(presentation.replacedDetailRows["Balance"] == ["Available"])
        #expect(presentation.replacedDetailRows["Spend"] == ["This month"])
        #expect(snapshot.detailRow(label: "Today")?.value == "$0.02")
        #expect(snapshot.detailRow(label: "This week")?.value == "$0.02")
        #expect(snapshot.detailRow(label: "This month")?.value == "$2.02")
        #expect(snapshot.details.first { $0.title == "Spend" }?.chart?.points.count == 3)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `account scope failure preserves usage and quota`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await FluenceTestSupport.snapshot(
            engine: engine, keyBody: #"{"data":{"limit":30,"usage":5,"limit_remaining":null}}"#,
            accountStatus: 403)
        #expect(snapshot.identity == nil)
        #expect(snapshot.detailRow(label: "Available")?.value == "Unavailable right now")
        #expect(snapshot.detailRow(label: "Available")?.secondaryValue == "Requires account:read")
        #expect(snapshot.primary != nil)
        #expect(snapshot.costUsage != nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `usage scope failure preserves key meter`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await FluenceTestSupport.snapshot(
            engine: engine, keyBody: #"{"data":{"limit":30,"usage":5,"limit_remaining":null}}"#,
            summaryStatus: 403)
        #expect(snapshot.detailRow(label: "Last 30 days")?.secondaryValue == "Requires usage:read")
        #expect(snapshot.costUsage == nil)
        #expect(snapshot.providerCost == nil)
        #expect(snapshot.primary != nil)
        #expect(snapshot.identity != nil)
        #expect(!snapshot.details.contains { $0.title == "Spend" })
    }

    @Test(arguments: BundledPluginTestSupport.engines, [
        #"""
        {"stats":{"days":[{"day":"2026-12-14","input_tokens":"1","output_tokens":"1","cached_tokens":"2",
        "requests":1,"charged_nano":"1"}]}}
        """#,
        #"""
        {"stats":{"days":[{"day":"2026-02-30","input_tokens":"1","output_tokens":"1",
        "requests":1,"charged_nano":"1"}]}}
        """#,
        #"""
        {"stats":{"days":[{"day":"not-a-day","input_tokens":"1","output_tokens":"1",
        "requests":1,"charged_nano":"1"}]}}
        """#,
        #"""
        {"stats":{"days":[{"day":"2026-12-14","input_tokens":"NaN","output_tokens":"1",
        "requests":1,"charged_nano":"1"}]}}
        """#,
        #"""
        {"stats":{"days":[{"day":"2026-12-14","input_tokens":"1","output_tokens":"1",
        "requests":1,"charged_nano":-1}]}}
        """#,
    ])
    func `invalid summary preserves key data`(engine: ProviderPluginEngineKind, body: String) async throws {
        let snapshot = try await FluenceTestSupport.snapshot(engine: engine, summaryBody: body)
        #expect(snapshot.detailRow(label: "Last 30 days")?.secondaryValue == "Response was invalid")
        #expect(snapshot.costUsage == nil)
        #expect(snapshot.detailRow(label: "API key used")?.value == "$0.00")
        #expect(snapshot.identity != nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `all failed sources throw classified API failure`(engine: ProviderPluginEngineKind) async throws {
        do {
            _ = try await FluenceTestSupport.snapshot(
                engine: engine, keyStatus: 401, accountStatus: 403, summaryStatus: 503)
            Issue.record("All failed sources unexpectedly produced usage")
        } catch {
            #expect((error as? ProviderFetchClassifiedError)?.kind == .apiFailure)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `nano strings and numbers retain exact daily history without model breakdowns`(
        engine: ProviderPluginEngineKind) async throws
    {
        let snapshot = try await FluenceTestSupport.snapshot(engine: engine)
        let history = try #require(snapshot.costUsage)
        #expect(history.daily.last?.date == "2026-12-14")
        #expect(history.updatedAt == ISO8601DateFormatter().date(from: "2026-12-14T12:00:00Z"))
        #expect(history.historyDays == 30)
        #expect(history.daily.count == 3)
        #expect(history.last30DaysTokens == 6114655)
        #expect(history.last30DaysRequests == 59)
        #expect(history.daily.last?.cacheReadTokens == 5758720)
        #expect(history.daily.last?.reasoningTokens == 8075)
        #expect(history.daily.allSatisfy { $0.modelBreakdowns == nil || $0.modelBreakdowns?.isEmpty == true } == true)
        #expect(snapshot.detailRow(label: "Models")?.value == "2")
        #expect(snapshot.detailRow(label: "Avg TTFT")?.value == "5781 ms")
        let numeric = try await FluenceTestSupport.snapshot(
            engine: engine, accountBody: FluenceTestSupport.accountBody.replacingOccurrences(
                of: #""25000000000""#, with: "25000000000"))
        #expect(numeric.identity?.loginMethod == "Balance: $25.00")
        let earlier = try await FluenceTestSupport.snapshot(
            engine: engine, summaryBody: FluenceTestSupport.summaryBody.replacingOccurrences(
                of: "2026-12-14", with: "2026-12-12"))
        #expect(earlier.costUsage?.daily.last?.date == "2026-12-13")
        #expect(earlier.costUsage?.updatedAt == ISO8601DateFormatter().date(from: "2026-12-13T12:00:00Z"))
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `key remaining wins over lifetime usage and is clamped for quota`(
        engine: ProviderPluginEngineKind) async throws
    {
        let snapshot = try await FluenceTestSupport.snapshot(
            engine: engine,
            keyBody: #"{"data":{"limit":30,"usage":50,"limit_remaining":40,"limit_reset":"monthly"}}"#)
        #expect(snapshot.primary?.usedPercent == 0)
        #expect(snapshot.detailRow(label: "Reset window")?.value == "monthly")
        #expect(snapshot.detailRow(label: "API key used")?.value == "$50.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `overlong history and unsafe aggregates remain source diagnostics`(
        engine: ProviderPluginEngineKind) async throws
    {
        let row = #"{"day":"2026-12-14","input_tokens":"1","output_tokens":"1","requests":1,"charged_nano":"1"}"#
        let oversized = "{\"stats\":{\"days\":[" + Array(repeating: row, count: 401).joined(separator: ",") + "]}}"
        let overflow = #"""
        {"stats":{"days":[
        {"day":"2026-12-13","input_tokens":"5000000000000000","output_tokens":"0","requests":1,"charged_nano":"1"},
        {"day":"2026-12-14","input_tokens":"5000000000000000","output_tokens":"0","requests":1,"charged_nano":"1"}]}}
        """#
        for body in [oversized, overflow] {
            let snapshot = try await FluenceTestSupport.snapshot(engine: engine, summaryBody: body)
            #expect(snapshot.detailRow(label: "Last 30 days")?.secondaryValue == "Response was invalid")
            #expect(snapshot.costUsage == nil)
            #expect(snapshot.identity != nil)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `empty successful history does not invent spend or a quota`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await FluenceTestSupport.snapshot(engine: engine, summaryBody: #"{"stats":{"days":[]}}"#)
        #expect(snapshot.costUsage == nil)
        #expect(snapshot.primary == nil)
        #expect(snapshot.providerCost == nil)
        #expect(!snapshot.details.contains { $0.title == "Spend" })
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `timeout and transport failures keep safe per-source diagnostics`(
        engine: ProviderPluginEngineKind) async throws
    {
        let failures: [(URLError.Code, String)] = [
            (.timedOut, "Request timed out"), (.notConnectedToInternet, "Request failed"),
        ]
        for (code, message) in failures {
            let snapshot = try await FluenceTestSupport.snapshot(
                engine: engine, transportErrorPath: "/v1/account", transportError: code)
            #expect(snapshot.detailRow(label: "Available")?.secondaryValue == message)
            #expect(snapshot.costUsage != nil)
        }
    }
}
