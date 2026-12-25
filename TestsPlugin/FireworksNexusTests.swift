import Foundation
import Testing
@testable import CodexBarCore

struct FireworksNexusTests {
    private typealias Step = ResultFixtureTransport.Step
    private static let base = "/v1/accounts/personal"
    private static let account = Step(
        "/v1/accounts",
        #"{"accounts":[{"name":"accounts/personal","productivityOnly":true}]}"#)
    private static let seat = Step(
        "\(base)/users",
        #"{"users":[{"name":"accounts/personal/users/seat","serviceAccount":false}]}"#)
    private static let usagePath = "\(base)/users/seat/nexusPlanUsage"
    private static let key = ["FIREWORKS_API_KEY": "fixture-key"]
    private static let now = Date(timeIntervalSince1970: 1_735_779_600) // 2025-01-02 01:00 UTC

    private static func plans(_ level: String = "STANDARD", trial: Bool = false) -> Step {
        let state = trial ? "CANCELING" : "ACTIVE"
        let pass = trial ? "2025-01-08T00:00:00Z" : "2024-12-01T00:00:00Z"
        let end = trial ? pass : "2025-02-01T00:00:00Z"
        return Step("\(self.base)/nexusPlans", """
        {"nexusPlans":[{"tier":"PRO","state":"ENDED"},{"tier":"PRO","level":"\(level)","state":"\(state)",
        "passEndTime":"\(pass)","currentPeriodEndTime":"\(end)"}]}
        """)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `an active Nexus Pass reports the session and trial windows without persisting a billing slug`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ResultFixtureTransport([
            Self.account, Self.plans(trial: true), Self.seat,
            Step(Self.usagePath, """
            {"name":"accounts/personal/users/seat/nexusPlanUsage",
             "rollingWindow":{"usedPercent":12.5,"startTime":"2025-01-02T00:00:00Z","endTime":"2025-01-02T05:00:00Z"},
             "monthly":{"usedPercent":6,"startTime":"2025-01-01T00:00:00Z","endTime":"2025-01-08T00:00:00Z"}}
            """),
        ])
        let result = try await HostResultProviderTests.runtime("fireworks", transport: transport, engine: engine)
            .fetchResult(secrets: Self.key, now: Self.now)
        let usage = result.usage
        #expect(result.persist.isEmpty && result.sourceLabel == "api · Nexus")
        #expect(usage.identity?.loginMethod == "Nexus Pro trial")
        #expect(usage.primary?.usedPercent == 12.5 && usage.primary?.windowMinutes == 300)
        #expect(usage.primary?.resetsAt == ISO8601DateParser.parse("2025-01-02T05:00:00Z"))
        #expect(usage.secondary?.usedPercent == 6 && usage.secondary?.windowMinutes == 10080)
        #expect(usage.secondary?.resetsAt == ISO8601DateParser.parse("2025-01-08T00:00:00Z"))
        #expect(usage.subscriptionExpiresAt == usage.secondary?.resetsAt && usage.subscriptionRenewsAt == nil)
        #expect(usage.providerCost == nil && usage.dataConfidence == .percentOnly)
        let descriptor = FireworksProviderDescriptor.descriptor
        let labels = descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: usage)
        #expect(labels.primary == "5-hour" && labels.secondary == "Trial")
        let requests = await transport.requests
        #expect(requests.count == 4)
        #expect(requests.allSatisfy {
            $0.url?.host == "api.fireworks.ai" && $0.httpMethod == "GET" &&
                $0.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key"
        })
    }

    @Test(arguments: ProviderPluginTransportTests.engines, ["STANDARD", "MAX", "ULTRA"])
    func `saved accounts with empty billing show the current paid level when no session is open`(
        engine: ProviderPluginEngineKind, level: String) async throws
    {
        let transport = ResultFixtureTransport([
            Step("\(Self.base)/billing/summary", #"{"lineItems":[]}"#),
            Self.account, Self.plans(level), Self.seat,
            Step(Self.usagePath, """
            {"name":"accounts/personal/users/seat/nexusPlanUsage","rollingWindow":null,
             "monthly":{"usedPercent":0,"startTime":"2025-01-01T00:00:00Z","endTime":"2025-02-01T00:00:00Z"}}
            """),
        ])
        let result = try await HostResultProviderTests.runtime("fireworks", transport: transport, engine: engine)
            .fetchResult(settings: ["ACCOUNT_SLUG": "personal"], secrets: Self.key, now: Self.now)
        let usage = result.usage
        let label = level == "STANDARD" ? "Pro" : level.capitalized
        #expect(usage.identity?.loginMethod == "Nexus \(label)")
        #expect(usage.primary?.title == "Monthly" && usage.primary?.usedPercent == 0)
        #expect(usage.primary?.windowMinutes == 31 * 1440 && usage.secondary == nil)
        #expect(usage.subscriptionRenewsAt == ISO8601DateParser.parse("2025-02-01T00:00:00Z"))
        #expect(usage.subscriptionExpiresAt == nil)
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `other coding accounts keep billing without enumerating seats`(
        engine: ProviderPluginEngineKind) async throws
    {
        let transport = ResultFixtureTransport([
            Self.account,
            Step("\(Self.base)/nexusPlans", #"{"nexusPlans":[{"tier":"TEAMS","state":"ACTIVE"}]}"#),
            Step("\(Self.base)/billing/summary", HostResultProviderTests.spend),
        ])
        let result = try await HostResultProviderTests.runtime("fireworks", transport: transport, engine: engine)
            .fetchResult(secrets: Self.key, now: Self.now)
        #expect(result.usage.providerCost?.used == 0.53)
        #expect(result.usage.identity == nil && result.usage.primary == nil)
        #expect(result.persist == ["ACCOUNT_SLUG": "personal"])
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `Nexus refuses ambiguous service and cross-account seats before fetching usage`(
        engine: ProviderPluginEngineKind) async throws
    {
        for body in [
            #"{"users":[{"name":"accounts/personal/users/a"},{"name":"accounts/personal/users/b"}]}"#,
            #"{"users":[{"name":"accounts/personal/users/a"}],"nextPageToken":"more"}"#,
            #"{"users":[{"name":"accounts/personal/users/bot","serviceAccount":true}]}"#,
            #"{"users":[{"name":"accounts/another/users/a"}]}"#,
            #"{"users":[{"name":"accounts/personal/users/.."}]}"#,
        ] {
            let transport = ResultFixtureTransport([Self.account, Self.plans(), Step("\(Self.base)/users", body)])
            await #expect(throws: ProviderFetchClassifiedError.self) {
                try await HostResultProviderTests.runtime("fireworks", transport: transport, engine: engine)
                    .fetchResult(secrets: Self.key, now: Self.now)
            }
            #expect(await transport.requests.count == 3)
        }
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `Nexus rejects malformed or mismatched windows instead of reporting a full quota`(
        engine: ProviderPluginEngineKind) async throws
    {
        for body in [
            #"{"name":"accounts/personal/users/seat/nexusPlanUsage","monthly":null}"#,
            #"{"name":"accounts/personal/users/seat/nexusPlanUsage","monthly":{"usedPercent":-1}}"#,
            #"{"name":"accounts/personal/users/seat/nexusPlanUsage","monthly":{"usedPercent":3,"endTime":"bad"}}"#,
            #"{"name":"accounts/personal/users/other/nexusPlanUsage","monthly":{"usedPercent":0}}"#,
        ] {
            let transport = ResultFixtureTransport([Self.account, Self.plans(), Self.seat, Step(Self.usagePath, body)])
            await #expect(throws: ProviderFetchClassifiedError.self) {
                try await HostResultProviderTests.runtime("fireworks", transport: transport, engine: engine)
                    .fetchResult(secrets: Self.key, now: Self.now)
            }
        }
    }
}
