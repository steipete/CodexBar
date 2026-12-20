import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct VercelTokenPassPluginTests {
    static let now = Date(timeIntervalSince1970: 1_795_000_000)
    static let monthlyReset = "2026-12-01T00:00:00.000Z"
    static let windowReset = "2026-11-15T17:00:00.000Z"

    static func fixture(tokenPass: String? = nil, includeTokenPassKey: Bool = true) -> String {
        let tokenPassField = includeTokenPassKey ? #","token_pass":\#(tokenPass ?? "null")"# : ""
        return #"{"balance":"95.50","total_used":"4.50"\#(tokenPassField)}"#
    }

    static func window(
        limit: String = #""4.00""#,
        used: String = #""1.25""#,
        startedAt: String = "null",
        resetsAt: String = "null") -> String
    {
        #"{"limit":\#(limit),"used":\#(used),"started_at":\#(startedAt),"resets_at":\#(resetsAt)}"#
    }

    static func pass(
        remaining: String? = #""12.34""#,
        resetsAt: String = #""2026-12-01T00:00:00.000Z""#,
        window: String? =
            #"{"limit":"4.00","used":"1.25","started_at":"2026-11-15T12:00:00.000Z","# +
            #""resets_at":"2026-11-15T17:00:00.000Z"}"#) -> String
    {
        #"{"remaining":\#(remaining ?? "null"),"resets_at":\#(resetsAt),"window":\#(window ?? "null")}"#
    }

    static func fetch(
        tokenPass: String? = nil,
        includeTokenPassKey: Bool = true,
        rawBody: String? = nil,
        engine: ProviderPluginEngineKind) async throws -> UsageSnapshot
    {
        let body = rawBody ?? Self.fixture(tokenPass: tokenPass, includeTokenPassKey: includeTokenPassKey)
        let runtime = try BundledPluginTestSupport.runtime(
            "vercel",
            engine: engine,
            transport: ProviderHTTPTransportHandler { request in
                #expect(request.url?.absoluteString == "https://ai-gateway.vercel.sh/v1/credits")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key")
                let response = try #require(HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "application/json", "Retry-After": "0"]))
                return (Data(body.utf8), response)
            })
        return try await runtime.fetchUsage(
            secrets: ["AI_GATEWAY_API_KEY": "fixture-key"],
            now: Self.now)
    }

    static func expectedMonthDay(_ iso: String) -> String {
        let date = ISO8601DateParser.parse(iso)!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let components = calendar.dateComponents([.month, .day], from: date)
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[components.month! - 1]) \(components.day!)"
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `token pass 5-hour window and remaining credit are reported`(engine: ProviderPluginEngineKind) async throws {
        let snapshot = try await Self.fetch(tokenPass: Self.pass(), engine: engine)

        #expect(snapshot.details.count == 2)
        #expect(snapshot.details.first?.title == "Team credits")
        #expect(snapshot.details.first?.rows.map(\.label) == ["Available balance", "Lifetime spend"])
        #expect(snapshot.details.first?.rows.map(\.value) == ["$95.50", "$4.50"])

        let tokenPass = try #require(snapshot.details.last)
        #expect(tokenPass.title == "Token Pass")
        #expect(tokenPass.rows.map(\.label) == ["Remaining credit", "Monthly reset", "5-hour window"])
        #expect(tokenPass.rows.map(\.value) == [
            "$12.34",
            Self.expectedMonthDay("2026-12-01T00:00:00Z"),
            "$1.25 / $4.00",
        ])

        let primary = try #require(snapshot.primary)
        #expect(primary.title == "Token Pass 5-hour")
        #expect(abs(primary.usedPercent - 31.25) < 0.0001)
        #expect(primary.windowMinutes == 300)
        #expect(primary.resetsAt == ISO8601DateParser.parse(Self.windowReset))
        #expect(primary.resetDescription == "$1.25 / $4.00")
        #expect(snapshot.identity?.loginMethod == "API")
        #expect(snapshot.dataConfidence == .exact)

        let descriptor = ProviderDescriptorRegistry.descriptor(for: .vercel)
        let labels = descriptor.presentation.rateWindowLabels(
            metadata: descriptor.metadata,
            snapshot: snapshot,
            now: Self.now)
        #expect(labels.primary == "Token Pass 5-hour")
        let untitled = UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: Self.now)
        #expect(descriptor.presentation.rateWindowLabels(
            metadata: descriptor.metadata,
            snapshot: untitled,
            now: Self.now).primary == "Personal budget")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `token pass plus without a 5-hour window reports remaining and monthly reset only`(
        engine: ProviderPluginEngineKind) async throws
    {
        let omittedWindow = #"{"remaining":"7.00","resets_at":"\#(Self.monthlyReset)"}"#
        for tokenPass in [Self.pass(remaining: #""7.00""#, window: "null"), omittedWindow] {
            let snapshot = try await Self.fetch(tokenPass: tokenPass, engine: engine)

            #expect(snapshot.primary == nil)
            #expect(snapshot.secondary == nil)
            #expect(snapshot.tertiary == nil)
            let tokenPassSection = try #require(snapshot.details.last)
            #expect(tokenPassSection.title == "Token Pass")
            #expect(tokenPassSection.rows.map(\.label) == ["Remaining credit", "Monthly reset"])
            #expect(tokenPassSection.rows.map(\.value) == [
                "$7.00",
                Self.expectedMonthDay("2026-12-01T00:00:00Z"),
            ])
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `omitted nullable token pass fields stay unavailable`(engine: ProviderPluginEngineKind) async throws {
        let tokenPass = #"{"resets_at":"\#(Self.monthlyReset)"}"#
        let snapshot = try await Self.fetch(tokenPass: tokenPass, engine: engine)

        #expect(snapshot.primary == nil)
        let tokenPassSection = try #require(snapshot.details.last)
        #expect(tokenPassSection.rows.map(\.label) == ["Remaining credit", "Monthly reset"])
        #expect(tokenPassSection.rows.first?.value == "Unavailable")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unreadable token pass remaining stays unavailable instead of zero`(
        engine: ProviderPluginEngineKind) async throws
    {
        let pass = Self.pass(remaining: nil)
        let snapshot = try await Self.fetch(tokenPass: pass, engine: engine)

        let tokenPass = try #require(snapshot.details.last)
        #expect(tokenPass.rows.first?.label == "Remaining credit")
        #expect(tokenPass.rows.first?.value == "Unavailable")
        #expect(snapshot.primary?.title == "Token Pass 5-hour")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `window without reset timestamps keeps usage percentage without inventing a reset`(
        engine: ProviderPluginEngineKind) async throws
    {
        let window = #"{"limit":"4.00","used":"2.00","started_at":null,"resets_at":null}"#
        let snapshot = try await Self.fetch(tokenPass: Self.pass(window: window), engine: engine)

        let primary = try #require(snapshot.primary)
        #expect(primary.usedPercent == 50)
        #expect(primary.windowMinutes == 300)
        #expect(primary.resetsAt == nil)
        #expect(primary.resetDescription == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `absent or null token pass keeps team credits unchanged`(engine: ProviderPluginEngineKind) async throws {
        for body in [
            Self.fixture(includeTokenPassKey: false),
            Self.fixture(tokenPass: "null"),
        ] {
            let snapshot = try await Self.fetch(rawBody: body, engine: engine)
            #expect(snapshot.primary == nil)
            #expect(snapshot.details.count == 1)
            #expect(snapshot.details.first?.title == "Team credits")
            #expect(snapshot.details.first?.rows.map(\.value) == ["$95.50", "$4.50"])
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed token pass values fail closed without echoing response data`(
        engine: ProviderPluginEngineKind) async throws
    {
        let malformed = [
            #""private-response""#,
            "[]",
            "{}",
            #"{"remaining":"12.34","window":null}"#,
            #"{"remaining":12.34,"resets_at":"\#(Self.monthlyReset)","window":null}"#,
            #"{"remaining":"-1.00","resets_at":"\#(Self.monthlyReset)","window":null}"#,
            #"{"remaining":"private-response","resets_at":"\#(Self.monthlyReset)","window":null}"#,
            #"{"remaining":"12.34","resets_at":"private-response","window":null}"#,
            #"{"remaining":"12.34","resets_at":"\#(Self.monthlyReset)","window":"none"}"#,
            #"{"remaining":"12.34","resets_at":"\#(Self.monthlyReset)","window":{}}"#,
            Self.pass(window: Self.window(used: #""-1.00""#)),
            Self.pass(window: Self.window(resetsAt: "12")),
            Self.pass(window: Self.window(startedAt: #""private-response""#)),
            Self.pass(window: Self.window(resetsAt: #""private-response""#)),
        ]
        for tokenPass in malformed {
            do {
                _ = try await Self.fetch(tokenPass: tokenPass, engine: engine)
                Issue.record("Expected malformed token_pass to fail: \(tokenPass)")
            } catch let error as ProviderFetchClassifiedError {
                #expect(error.kind == .parseFailure)
                #expect(!error.message.contains("private-response"))
            }
        }
    }
}
