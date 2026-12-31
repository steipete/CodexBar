import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct FireworksNexusPluginTests {
    private static let usageFixture = """
    {"monthly":{"startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z","usedPercent":48.87},\
    "name":"accounts/acct/users/user/nexusPlanUsage","overageStatus":"OVERAGE_STATUS_DISABLED",\
    "rollingWindow":{"startTime":"2026-12-30T18:00:00Z","endTime":"2026-12-30T23:00:00Z","usedPercent":12}}
    """

    private static let monthlyOnlyFixture = """
    {"monthly":{"startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z","usedPercent":0},\
    "overageStatus":"OVERAGE_STATUS_ACTIVE","rollingWindow":null}
    """

    private static let plansFixture = """
    {"nexusPlans":[{"tier":"PRO","state":"ACTIVE"},{"tier":"MAX","state":"ENDED"}]}
    """

    @Test(arguments: BundledPluginTestSupport.engines)
    func `session and monthly windows, plan, and extra usage are parsed`(
        engine: ProviderPluginEngineKind) async throws
    {
        let snapshot = try await Self.fetch(engine)
        let primary = try #require(snapshot.primary)
        #expect(primary.usedPercent == 12)
        #expect(primary.windowMinutes == 300)
        #expect(primary.resetsAt == Date(timeIntervalSince1970: 1_798_671_600))
        let secondary = try #require(snapshot.secondary)
        #expect(abs(secondary.usedPercent - 48.87) < 0.000_001)
        #expect(secondary.windowMinutes == 11520)
        #expect(secondary.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(primary.title == "Session")
        #expect(secondary.title == "Monthly")
        #expect(snapshot.subscriptionExpiresAt == nil && snapshot.subscriptionRenewsAt == nil)
        #expect(snapshot.details.map(\.title) == ["Nexus plan", "Extra usage"])
        let planRows = try #require(snapshot.details.first).rows
        #expect(planRows.map(\.label) == ["Plan"])
        #expect(planRows.map(\.value) == ["Pro"])
        let extraRows = try #require(snapshot.details.last).rows
        #expect(extraRows.map(\.label) == ["Status"])
        #expect(extraRows.map(\.value) == ["Off"])
        #expect(snapshot.dataConfidence == .percentOnly)
        #expect(snapshot.identity == nil)
        #expect(snapshot.providerCost == nil)
        #expect(snapshot.tertiary == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a null rolling window omits the session without inventing a reset`(
        engine: ProviderPluginEngineKind) async throws
    {
        let snapshot = try await Self.fetch(engine, usageBody: Self.monthlyOnlyFixture)
        #expect(snapshot.primary == nil)
        #expect(snapshot.secondary?.usedPercent == 0)
        #expect(snapshot.details.first { $0.title == "Extra usage" }?.rows.first?.value == "On")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `plan lookup failure keeps the usage windows`(engine: ProviderPluginEngineKind) async throws {
        for body in ["private-response", "null", "[]"] {
            let snapshot = try await Self.fetch(engine, plansBody: body, plansStatus: 200)
            #expect(snapshot.primary?.usedPercent == 12)
            #expect(snapshot.secondary?.usedPercent == 48.87)
            #expect(snapshot.detailRow(label: "Plan") == nil)
            #expect(snapshot.details.first { $0.title == "Extra usage" }?.rows.first?.value == "Off")
        }
        let failed = try await Self.fetch(engine, plansBody: "private-response", plansStatus: 500)
        #expect(failed.secondary?.usedPercent == 48.87)
        #expect(failed.detailRow(label: "Plan") == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `active plan wins over a newer ended plan and unknown tiers stay sanitized`(
        engine: ProviderPluginEngineKind) async throws
    {
        let body = #"{"nexusPlans":[{"tier":"PRO","state":"ENDED"},{"tier":"TEAMS","state":"CANCELING"}]}"#
        let team = try await Self.fetch(engine, plansBody: body)
        #expect(team.detailRow(label: "Plan")?.value == "Team")
        let unknown = try await Self.fetch(engine, plansBody: #"{"nexusPlans":[{"tier":"CUSTOM","state":"ACTIVE"}]}"#)
        #expect(unknown.detailRow(label: "Plan") == nil)
        let unsafe = try await Self.fetch(
            engine,
            plansBody: #"{"nexusPlans":[{"tier":"private-response-marker","state":"ACTIVE"}]}"#)
        #expect(unsafe.detailRow(label: "Plan") == nil)
        let ended = try await Self.fetch(engine, plansBody: #"{"nexusPlans":[{"tier":"PRO","state":"ENDED"}]}"#)
        #expect(ended.detailRow(label: "Plan") == nil)
        let unknownState = try await Self.fetch(
            engine,
            plansBody: #"{"nexusPlans":[{"tier":"PRO","state":"PENDING"}]}"#)
        #expect(unknownState.detailRow(label: "Plan") == nil)
        let constructorTier = try await Self.fetch(
            engine,
            plansBody: #"{"nexusPlans":[{"tier":"constructor","state":"ACTIVE"}]}"#)
        #expect(constructorTier.detailRow(label: "Plan") == nil)
        #expect(constructorTier.primary?.usedPercent == 12)
        #expect(constructorTier.secondary?.usedPercent == 48.87)
        for level in ["constructor", "toString"] {
            let body = #"{"nexusPlans":[{"tier":"PRO","level":"\#(level)","state":"ACTIVE"}]}"#
            let snapshot = try await Self.fetch(engine, plansBody: body)
            #expect(snapshot.detailRow(label: "Plan")?.value == "Pro")
            #expect(snapshot.primary?.usedPercent == 12)
            #expect(snapshot.secondary?.usedPercent == 48.87)
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a future pass end labels the allowance Trial and reports its expiry`(
        engine: ProviderPluginEngineKind) async throws
    {
        let now = Date(timeIntervalSince1970: 1_798_671_600)
        let trialBody = #"{"nexusPlans":[{"tier":"PRO","level":"STANDARD","state":"CANCELING","passEndTime":"2027-01-07T00:00:00Z","currentPeriodEndTime":"2027-01-07T00:00:00Z"}]}"#
        let trial = try await Self.fetch(engine, plansBody: trialBody, wallClock: now)
        #expect(trial.secondary?.title == "Trial")
        #expect(trial.secondary?.usedPercent == 48.87)
        #expect(trial.secondary?.resetsAt == Date(timeIntervalSince1970: 1_798_761_600))
        #expect(trial.subscriptionExpiresAt == Date(timeIntervalSince1970: 1_799_280_000))
        #expect(trial.subscriptionRenewsAt == nil)
        #expect(trial.primary?.usedPercent == 12)
        #expect(trial.detailRow(label: "Plan")?.value == "Pro")

        let paidBody = #"{"nexusPlans":[{"tier":"PRO","state":"ACTIVE","passEndTime":"2026-12-01T00:00:00Z","currentPeriodEndTime":"2027-02-01T02:00:00Z"}]}"#
        let paid = try await Self.fetch(engine, plansBody: paidBody, wallClock: now)
        #expect(paid.secondary?.title == "Monthly")
        #expect(paid.subscriptionExpiresAt == nil)
        #expect(paid.subscriptionRenewsAt == Date(timeIntervalSince1970: 1_801_447_200))

        let invalid = try await Self.fetch(
            engine,
            plansBody: #"{"nexusPlans":[{"tier":"PRO","state":"ACTIVE","passEndTime":"not-a-date"}]}"#,
            wallClock: now)
        #expect(invalid.secondary?.title == "Monthly")
        #expect(invalid.primary?.usedPercent == 12)
        #expect(invalid.secondary?.usedPercent == 48.87)
        #expect(invalid.subscriptionExpiresAt == nil && invalid.subscriptionRenewsAt == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `paid plan level names Max and Ultra on an active Pro tier`(engine: ProviderPluginEngineKind) async throws {
        let max = try await Self.fetch(
            engine,
            plansBody: #"{"nexusPlans":[{"tier":"PRO","level":"MAX","state":"ACTIVE"}]}"#)
        #expect(max.detailRow(label: "Plan")?.value == "Max")
        let ultra = try await Self.fetch(
            engine,
            plansBody: #"{"nexusPlans":[{"tier":"PRO","level":"ULTRA","state":"ACTIVE"}]}"#)
        #expect(ultra.detailRow(label: "Plan")?.value == "Ultra")
        let standard = try await Self.fetch(
            engine,
            plansBody: #"{"nexusPlans":[{"tier":"PRO","level":"STANDARD","state":"ACTIVE"}]}"#)
        #expect(standard.detailRow(label: "Plan")?.value == "Pro")
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `malformed usage responses fail closed without disclosing the response`(
        engine: ProviderPluginEngineKind) async
    {
        for body in [
            "not-json", "[]", "{}", #"{"monthly":null}"#,
            #"{"monthly":{"usedPercent":"private-response-marker","startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z"}}"#,
            #"{"monthly":{"usedPercent":-1,"startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z"}}"#,
            #"{"monthly":{"usedPercent":1e309,"startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z"}}"#,
            #"{"monthly":{"usedPercent":5,"startTime":"not-a-date","endTime":"2027-01-01T00:00:00Z"}}"#,
            #"{"monthly":{"usedPercent":5,"startTime":"2027-01-01T00:00:00Z","endTime":"2026-12-24T00:00:00Z"}}"#,
            #"{"monthly":{"usedPercent":5,"endTime":"2027-01-01T00:00:00Z"}}"#,
            #"{"monthly":{"usedPercent":5,"startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z"},"rollingWindow":{"usedPercent":5}}"#,
            #"{"monthly":{"usedPercent":5,"startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z"},"overageStatus":1}"#,
            #"{"monthly":{"usedPercent":5,"startTime":"2026-12-24T00:00:00Z","endTime":"2027-01-01T00:00:00Z"}}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, usageBody: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unresolvable accounts and users fail without exposing identities`(
        engine: ProviderPluginEngineKind) async
    {
        let badHeaders: [[String: String]] = [
            ["x-fireworks-developer-email": "dev@example.com"],
            ["x-fireworks-account-id": "acct"],
            ["x-fireworks-account-id": "../acct", "x-fireworks-developer-email": "dev@example.com"],
            ["x-fireworks-account-id": "acct", "x-fireworks-developer-email": "not-an-email"],
            ["x-fireworks-account-id": "acct", "x-fireworks-developer-email": #"dev"@example.com"#],
        ]
        for headers in badHeaders {
            await #expect {
                try await Self.fetch(engine, verifyHeaders: headers)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                    !error.localizedDescription.contains("example.com")
            }
        }
        for body in [
            "not-json", "[]", "{}", #"{"users":[]}"#,
            #"{"users":[{"name":"accounts/acct/users/one"},{"name":"accounts/acct/users/two"}]}"#,
            #"{"users":[{"name":"accounts/other/users/one"}]}"#,
            #"{"users":[{"name":"accounts/acct/users/private-response-marker!"}]}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, usersBody: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP failures are classified without retrying or exposing server messages`(
        engine: ProviderPluginEngineKind) async
    {
        let stages: [(String, Int, ProviderFetchClassifiedError.Kind)] = [
            ("verify", 401, .authenticationExpired),
            ("verify", 403, .permissionDenied),
            ("verify", 429, .rateLimited),
            ("verify", 500, .providerUnavailable),
            ("verify", 404, .apiFailure),
            ("users", 401, .authenticationExpired),
            ("users", 403, .permissionDenied),
            ("users", 500, .providerUnavailable),
            ("usage", 401, .authenticationExpired),
            ("usage", 403, .permissionDenied),
            ("usage", 404, .apiFailure),
            ("usage", 429, .rateLimited),
            ("usage", 500, .providerUnavailable),
            ("usage", 400, .apiFailure),
        ]
        for (stage, status, kind) in stages {
            await #expect {
                try await Self.fetch(engine, failureStage: stage, failureStatus: status)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `missing Nexus plans explain the plan instead of only the key`(engine: ProviderPluginEngineKind) async {
        for (status, kind) in [(403, ProviderFetchClassifiedError.Kind.permissionDenied), (404, .apiFailure)] {
            await #expect {
                try await Self.fetch(engine, failureStage: "usage", failureStatus: status)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    error.localizedDescription.contains("no active Nexus plan") &&
                    error.localizedDescription.contains("nexus.fireworks.ai/plans") &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `rejected keys and unexpected requests explain recovery`(engine: ProviderPluginEngineKind) async {
        await #expect {
            try await Self.fetch(engine, failureStage: "verify", failureStatus: 401)
        } throws: { error in
            let message = error.localizedDescription
            return (error as? ProviderFetchClassifiedError)?.kind == .authenticationExpired &&
                message.contains("rejected this API key") &&
                message.contains("Settings") &&
                message.contains("environment variable")
        }
        for stage in ["verify", "usage"] {
            await #expect {
                try await Self.fetch(engine, failureStage: stage, failureStatus: 400)
            } throws: { error in
                let message = error.localizedDescription
                return (error as? ProviderFetchClassifiedError)?.kind == .apiFailure &&
                    message.contains("could not process this request") &&
                    !message.contains("HTTP 400") &&
                    !message.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `diagnostics use the host supplied translation`(engine: ProviderPluginEngineKind) async {
        await #expect {
            try await Self.fetch(engine, failureStage: "usage", failureStatus: 500, messages: [
                "Fireworks Nexus request failed. Try refreshing later.": "Localized fixture failure.",
            ])
        } throws: { error in
            (error as? ProviderFetchClassifiedError)?.kind == .providerUnavailable &&
                error.localizedDescription == "Localized fixture failure."
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        verifyHeaders: [String: String] = [
            "x-fireworks-account-id": "accounts/acct",
            "x-fireworks-developer-email": "dev@example.com",
        ],
        usersBody: String = #"{"users":[{"name":"accounts/acct/users/user"}]}"#,
        usageBody: String = FireworksNexusPluginTests.usageFixture,
        plansBody: String = FireworksNexusPluginTests.plansFixture,
        plansStatus: Int = 200,
        failureStage: String? = nil,
        failureStatus: Int = 200,
        messages: [String: String] = [:],
        wallClock: Date? = nil) async throws -> UsageSnapshot
    {
        let runtime = try BundledPluginTestSupport.runtime(
            "fireworks_nexus",
            engine: engine,
            wallClock: wallClock,
            transport: ProviderHTTPTransportHandler { request in
                #expect(request.url?.host == "api.fireworks.ai")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fw_nexus_fixture")
                let path = request.url?.path ?? ""
                let stage =
                    if path.hasSuffix("/verifyApiKey") {
                        "verify"
                    } else if path.hasSuffix("/nexusPlanUsage") {
                        "usage"
                    } else if path.hasSuffix("/nexusPlans") {
                        "plans"
                    } else if path.hasSuffix("/users") {
                        "users"
                    } else {
                        "other"
                    }
                let status = failureStage == stage ? failureStatus : (stage == "plans" ? plansStatus : 200)
                let body: String =
                    if failureStage == stage || status >= 400 {
                        "private-response-marker"
                    } else {
                        switch stage {
                        case "verify": ""
                        case "users": usersBody
                        case "usage": usageBody
                        case "plans": plansBody
                        default: ""
                        }
                    }
                let headers = stage == "verify" ? verifyHeaders : ["Content-Type": "application/json"]
                let response = try #require(HTTPURLResponse(
                    url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers))
                return (Data(body.utf8), response)
            },
            contextOptions: ProviderPluginContextOptions(
                optionalRequestTimeoutSeconds: nil,
                waitForOptionalDeadline: { _, _ in
                    let (pending, release) = AsyncStream<Void>.makeStream()
                    defer { release.finish() }
                    for await _ in pending {}
                    try Task.checkCancellation()
                }))
        let encoded = try String(decoding: JSONEncoder().encode(messages), as: UTF8.self)
        return try await runtime.fetchUsage(
            settings: ["MESSAGES": encoded],
            secrets: ["FIREWORKS_NEXUS_API_KEY": "fw_nexus_fixture"])
    }
}
