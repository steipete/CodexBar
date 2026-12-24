import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct OpenGatewayPluginTests {
    /// Documented `GET /v1/credits` schema with synthetic values.
    static let fullFixture = #"""
    {
      "object": "credits", "currency": "USD",
      "balance": 10, "credit_limit": 5, "available_balance": 15,
      "model_credits": [
        {"models": ["gpt-x", "claude-y"], "remaining": 2.5, "expires_at": "2027-01-15T00:00:00Z"}
      ],
      "key": {
        "status": "active", "suspension_reason": null,
        "spending_limit": {
          "enforcement": "hard", "as_of": "2026-12-24T11:00:00Z",
          "daily": {
            "limit": 10, "spent": 2.5, "remaining": 7.5,
            "resets_at": "2026-12-25T00:00:00Z", "as_of": "2026-12-24T11:00:00Z"
          },
          "weekly": {"limit": 50, "spent": 12},
          "monthly": {"limit": 200, "spent": 40, "resets_at": "2027-01-01T00:00:00Z"}
        }
      }
    }
    """#

    @Test(arguments: BundledPluginTestSupport.engines)
    func `credits, limits, details, and cost usage are parsed`(engine: ProviderPluginEngineKind) async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let snapshot = try await Self.fetch(engine, now: now)
        let primary = try #require(snapshot.primary)
        #expect(primary.usedPercent == 25)
        #expect(primary.windowMinutes == 1440)
        #expect(primary.resetDescription == "$2.50 / $10.00")
        #expect(primary.resetsAt == Date(timeIntervalSince1970: 1_798_156_800))
        let secondary = try #require(snapshot.secondary)
        #expect(abs(secondary.usedPercent - 24) < 0.000_001)
        #expect(secondary.windowMinutes == 10080)
        #expect(secondary.resetDescription == "$12.00 / $50.00")
        #expect(secondary.resetsAt == nil)
        let tertiary = try #require(snapshot.tertiary)
        #expect(abs(tertiary.usedPercent - 20) < 0.000_001)
        #expect(tertiary.windowMinutes == nil)
        #expect(tertiary.resetDescription == "$40.00 / $200.00")
        #expect(tertiary.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
        let cost = try #require(snapshot.providerCost)
        #expect(cost.used == 2.5)
        #expect(cost.limit == 10)
        #expect(cost.currencyCode == "USD")
        #expect(cost.period == "Daily limit")
        #expect(cost.resetsAt == Date(timeIntervalSince1970: 1_798_156_800))
        let sections = snapshot.details
        #expect(sections.map(\.title) == ["Balance", "Spend"])
        let balanceRows = try #require(sections.first).rows
        #expect(balanceRows.map(\.label) == [
            "Balance", "General balance", "Credit line", "Model credits", "Key status",
        ])
        #expect(balanceRows.map(\.value) == [
            "$15.00", "$10.00", "$5.00", "$2.50 · Expires 2027-01-15", "active",
        ])
        #expect(balanceRows[3].secondaryValue == "gpt-x, claude-y")
        let spendRows = sections.last?.rows ?? []
        #expect(spendRows.map(\.label) == ["Spent today", "Daily limit", "Weekly limit", "Monthly limit"])
        #expect(spendRows.map(\.value) == [
            "$2.50", "$2.50 of $10.00", "$12.00 of $50.00", "$40.00 of $200.00",
        ])
        #expect(abs((spendRows[1].progress?.usedPercent ?? -1) - 25) < 0.000_001)
        #expect(spendRows[1].usageValue == 2.5)
        #expect(abs((spendRows[2].progress?.usedPercent ?? -1) - 24) < 0.000_001)
        #expect(spendRows[2].usageValue == 12)
        #expect(abs((spendRows[3].progress?.usedPercent ?? -1) - 20) < 0.000_001)
        #expect(spendRows[3].usageValue == 40)
        let costUsage = try #require(snapshot.costUsage)
        #expect(costUsage.currencyCode == "USD")
        #expect(costUsage.historyDays == 1)
        #expect(costUsage.costProvenance == .vendorMetered)
        #expect(costUsage.last30DaysCostUSD == 2.5)
        #expect(costUsage.meteredCostUSD == nil)
        let day = try #require(costUsage.daily.first)
        #expect(day.date == Self.localDay(now))
        #expect(day.costUSD == 2.5)
        #expect(day.inputTokens == 0)
        #expect(day.outputTokens == 0)
        #expect(day.totalTokens == 0)
        #expect(day.requestCount == 0)
        #expect(day.estimatedRequestCount == nil)
        #expect(snapshot.identity?.loginMethod == "API key")
        #expect(snapshot.dataConfidence == .exact)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `daily limit without stored reset uses the next UTC day`(engine: ProviderPluginEngineKind) async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let body = #"""
        {"object":"credits","currency":"USD","balance":20,"credit_limit":0,"available_balance":20,
         "key":{"status":"active","spending_limit":{"daily":{"limit":8,"spent":4}}}}
        """#
        let snapshot = try await Self.fetch(engine, body: body, now: now)
        let primary = try #require(snapshot.primary)
        #expect(primary.usedPercent == 50)
        #expect(primary.resetsAt == nil)
        #expect(primary.resetDescription == "$4.00 / $8.00")
        let cost = try #require(snapshot.providerCost)
        #expect(cost.resetsAt == Date(timeIntervalSince1970: 1_798_156_800))
        #expect(snapshot.secondary == nil)
        #expect(snapshot.tertiary == nil)
        let spendRows = try #require(snapshot.details.last).rows
        #expect(spendRows.map(\.label) == ["Spent today", "Daily limit"])
        #expect(spendRows[0].value == "$4.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `limits without a daily amount keep the estimated today path`(engine: ProviderPluginEngineKind) async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let body = #"""
        {"object":"credits","currency":"USD","balance":20,"credit_limit":0,"available_balance":20,
         "key":{"status":"active","spending_limit":{"daily":{"limit":0,"spent":4},
         "weekly":{"limit":50,"spent":5},"monthly":null}}}
        """#
        let snapshot = try await Self.fetch(engine, body: body, now: now)
        #expect(snapshot.primary == nil)
        let secondary = try #require(snapshot.secondary)
        #expect(secondary.usedPercent == 10)
        #expect(secondary.windowMinutes == 10080)
        #expect(snapshot.tertiary == nil)
        #expect(snapshot.providerCost == nil)
        let spendRows = try #require(snapshot.details.last).rows
        #expect(spendRows.map(\.label) == ["Estimated spend today", "Weekly limit"])
        #expect(spendRows[0].value == "$0.00")
        #expect(spendRows[1].value == "$5.00 of $50.00")
        let costUsage = try #require(snapshot.costUsage)
        #expect(costUsage.costProvenance == .vendorMetered)
        #expect(costUsage.last30DaysCostUSD == 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `optional rows appear only when present and negatives are accepted`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let minimal = try await Self.fetch(engine, body: Self.credits(balance: 20, available: 20), now: now)
        #expect(minimal.details.first?.rows.map(\.label) == ["Balance", "Key status"])
        #expect(minimal.details.first?.rows.map(\.value) == ["$20.00", "active"])
        #expect(minimal.providerCost == nil)

        let suspended = try await Self.fetch(
            engine,
            body: #"""
            {"object":"credits","currency":"USD","balance":-3,"credit_limit":2,"available_balance":-1,
             "model_credits":null,"key":{"status":"suspended","suspension_reason":"billing hold"}}
            """#,
            now: now)
        let rows = try #require(suspended.details.first).rows
        #expect(rows.map(\.label) == ["Balance", "General balance", "Credit line", "Key status", "Suspension reason"])
        #expect(rows[0].value.contains("1.00"))
        #expect(rows[1].value.contains("3.00"))
        #expect(rows[2].value == "$2.00")
        #expect(rows[3].value == "suspended")
        #expect(rows[4].value == "billing hold")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `model credits fill the available detail row budget`(engine: ProviderPluginEngineKind) async throws {
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let credits = (1...30).map { index in
            #"{"models":["model-\#(index)"],"remaining":1,"expires_at":"2027-01-15T00:00:00Z"}"#
        }.joined(separator: ",")
        let body = """
        {"object":"credits","currency":"USD","balance":20,"credit_limit":0,"available_balance":20,
         "model_credits":[\(credits)],"key":{"status":"active"}}
        """
        let snapshot = try await Self.fetch(engine, body: body, now: now)
        let rows = try #require(snapshot.details.first).rows
        #expect(rows.count == 24)
        #expect(rows.last?.label == "Key status")
        #expect(rows.last?.value == "active")
        #expect(rows.filter { $0.label == "Model credits" }.count == 22)
        #expect(rows[1].value == "$1.00 · Expires 2027-01-15")
        #expect(rows[1].secondaryValue == "model-1")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `balance changes accumulate into an estimated local day with top ups ignored`(
        engine: ProviderPluginEngineKind) async throws
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let noon = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))
        let tomorrow = noon.addingTimeInterval(2 * 86400)

        let first = try await Self.fetch(
            engine, body: Self.credits(balance: 100, available: 100), now: noon, directory: directory)
        #expect(first.details.last?.rows.map(\.label) == ["Estimated spend today"])
        #expect(first.details.last?.rows.first?.value == "$0.00")
        #expect(first.costUsage?.last30DaysCostUSD == 0)

        let second = try await Self.fetch(
            engine, body: Self.credits(balance: 90, available: 90), now: noon, directory: directory)
        #expect(second.details.last?.rows.first?.value == "$10.00")
        let estimatedCostUsage = try #require(second.costUsage)
        #expect(estimatedCostUsage.last30DaysCostUSD == 10)
        #expect(estimatedCostUsage.costProvenance == .listPriceEstimate)
        #expect(estimatedCostUsage.meteredCostUSD == nil)
        let estimatedDay = try #require(estimatedCostUsage.daily.first)
        #expect(estimatedDay.date == Self.localDay(noon))
        #expect(estimatedDay.costUSD == 10)
        #expect(estimatedDay.estimatedRequestCount == nil)

        let topUp = try await Self.fetch(
            engine, body: Self.credits(balance: 120, available: 120), now: noon, directory: directory)
        #expect(topUp.details.last?.rows.first?.value == "$10.00")
        #expect(topUp.costUsage?.last30DaysCostUSD == 10)

        let spentAgain = try await Self.fetch(
            engine, body: Self.credits(balance: 110, available: 110), now: noon, directory: directory)
        #expect(spentAgain.details.last?.rows.first?.value == "$20.00")
        #expect(spentAgain.costUsage?.last30DaysCostUSD == 20)

        let nextDay = try await Self.fetch(
            engine, body: Self.credits(balance: 105, available: 105), now: tomorrow, directory: directory)
        #expect(nextDay.details.last?.rows.first?.value == "$0.00")
        #expect(nextDay.costUsage?.daily.first?.date == Self.localDay(tomorrow))
        #expect(nextDay.costUsage?.last30DaysCostUSD == 0)

        let nextDaySpend = try await Self.fetch(
            engine, body: Self.credits(balance: 100, available: 100), now: tomorrow, directory: directory)
        #expect(nextDaySpend.details.last?.rows.first?.value == "$5.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `corrupt stored estimates reset without failing the fetch`(engine: ProviderPluginEngineKind) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stateFile = directory.appendingPathComponent("opengateway.json")
        try Data(#"{"version":1,"values":{"opengateway.today":"{broken"}}"#.utf8).write(to: stateFile)
        let noon = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))

        let first = try await Self.fetch(
            engine, body: Self.credits(balance: 90, available: 90), now: noon, directory: directory)
        #expect(first.details.last?.rows.first?.value == "$0.00")
        let saved = try Data(contentsOf: stateFile)
        let payload = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        let values = try #require(payload["values"] as? [String: String])
        let state = try #require(values["opengateway.today"])
        #expect(state.contains("\"estimate\":0"))
        #expect(state.contains("\"lastAvailable\":90"))

        let second = try await Self.fetch(
            engine, body: Self.credits(balance: 80, available: 80), now: noon, directory: directory)
        #expect(second.details.last?.rows.first?.value == "$10.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `storage failures preserve the in memory estimate`(engine: ProviderPluginEngineKind) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateFile = directory.appendingPathComponent("opengateway.json")
        try FileManager.default.createDirectory(at: stateFile, withIntermediateDirectories: true)
        let noon = try #require(ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z"))

        let snapshot = try await Self.fetch(
            engine, body: Self.credits(balance: 90, available: 90), now: noon, directory: directory)
        #expect(snapshot.details.last?.rows.map(\.label) == ["Estimated spend today"])
        #expect(snapshot.details.last?.rows.first?.value == "$0.00")
        #expect(snapshot.details.first?.rows.first?.value == "$90.00")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed credit payloads fail closed without echoing the body`(
        engine: ProviderPluginEngineKind) async
    {
        let base = #""object":"credits","currency":"USD","key":{"status":"active"}"#
        for body in [
            "private-response", "null", "[]", "42", "{}",
            #"{"object":"other","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active"}}"#,
            #"{"object":"credits","currency":"EUR","balance":1,"available_balance":1,"key":{"status":"active"}}"#,
            #"{\#(base),"available_balance":1}"#,
            #"{\#(base),"balance":"private-response","available_balance":1}"#,
            #"{\#(base),"balance":1e400,"available_balance":1}"#,
            #"{\#(base),"balance":1,"credit_limit":-1,"available_balance":1}"#,
            #"{\#(base),"balance":1,"available_balance":"private-response"}"#,
            #"{\#(base),"balance":1,"available_balance":1,"model_credits":{}}"#,
            #"{\#(base),"balance":1,"available_balance":1,"model_credits":["private-response"]}"#,
            #"{\#(base),"balance":1,"available_balance":1,"model_credits":[{"models":[],"remaining":1,"expires_at":"2027-01-15T00:00:00Z"}]}"#,
            #"{\#(base),"balance":1,"available_balance":1,"model_credits":[{"models":[1],"remaining":1,"expires_at":"2027-01-15T00:00:00Z"}]}"#,
            #"{\#(base),"balance":1,"available_balance":1,"model_credits":[{"models":["gpt-x"],"remaining":-1,"expires_at":"2027-01-15T00:00:00Z"}]}"#,
            #"{\#(base),"balance":1,"available_balance":1,"model_credits":[{"models":["gpt-x"],"remaining":1,"expires_at":"yesterday"}]}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active"}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":[]}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"private-response"}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":5}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"suspended","suspension_reason":5}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":[]}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":{"enforcement":"private-response"}}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":{"as_of":"yesterday"}}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":{"daily":"private-response"}}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":{"daily":{"limit":"private-response","spent":1}}}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":{"daily":{"limit":5,"spent":-1}}}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":{"daily":{"limit":5,"spent":1,"remaining":"private-response"}}}}"#,
            #"{"object":"credits","currency":"USD","balance":1,"available_balance":1,"key":{"status":"active","spending_limit":{"daily":{"limit":5,"spent":1,"resets_at":"yesterday"}}}}"#,
        ] {
            await Self.expectFailure(body, engine: engine, kind: .parseFailure) { message in
                #expect(!message.contains("private-response"))
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP errors keep their classification without echoing the body`(engine: ProviderPluginEngineKind) async {
        for (code, kind) in [
            (401, ProviderFetchClassifiedError.Kind.authenticationExpired), (403, .permissionDenied),
            (429, .rateLimited), (503, .providerUnavailable), (400, .apiFailure), (404, .apiFailure),
        ] {
            await Self.expectFailure("private-response", engine: engine, code: code, kind: kind) { message in
                if code == 403 { #expect(message.contains("active")) }
            }
        }
    }

    @Test
    func `credentials stay explicit and provider defaults off`() throws {
        let descriptor = OpenGatewayProviderDescriptor.descriptor
        let credentials = try #require(descriptor.credentials)
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(!descriptor.metadata.balanceOnly)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(!descriptor.tokenCost.showsCostMenuSection)
        #expect(descriptor.tokenCost.noDataMessage().contains("estimated"))
        #expect(credentials.resolveToken(environment: ["OPENGATEWAY_API_KEY": "fixture-key"])?.token == "fixture-key")
        #expect(
            credentials.resolveToken(environment: ["OPENGATEWAY_API_KEY": " 'fixture-key' "])?.token == "fixture-key")
        #expect(credentials.resolveToken(environment: ["OPENGATEWAY_API_KEY": "  "]) == nil)
        #expect(credentials.resolveToken(environment: ["OTHER_API_KEY": "fixture-key"]) == nil)
    }

    private static func credits(balance: Double, available: Double) -> String {
        #"{"object":"credits","currency":"USD","balance":\#(balance),"credit_limit":0,"# +
            #""available_balance":\#(available),"key":{"status":"active"}}"#
    }

    private static func localDay(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0)
    }

    private static func expectFailure(
        _ body: String,
        engine: ProviderPluginEngineKind,
        code: Int = 200,
        kind: ProviderFetchClassifiedError.Kind,
        message check: (String) -> Void = { _ in }) async
    {
        do {
            _ = try await self.fetch(engine, body: body, status: code, now: Date())
            Issue.record("Expected classified failure for \(body)")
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
        body: String = Self.fullFixture,
        status: Int = 200,
        now: Date,
        directory: URL? = nil) async throws -> UsageSnapshot
    {
        let storage = directory ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            if directory == nil { try? FileManager.default.removeItem(at: storage) }
        }
        let runtime = try BundledPluginTestSupport.runtime(
            "opengateway", engine: engine, transport: ProviderHTTPTransportHandler { request in
                #expect(request.url?.absoluteString == "https://apis.opengateway.ai/v1/credits")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
                #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
                return try BundledPluginTestSupport.response(request, body: body, status: status)
            },
            storageDirectory: storage)
        return try await runtime.fetchUsage(
            secrets: ["OPENGATEWAY_API_KEY": "fixture-key"], now: now)
    }
}
