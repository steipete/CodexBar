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
    private static let key = ["FIREWORKS_NEXUS_API_KEY": "fixture-key"]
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

    @Test
    func `the bundled selector preserves existing local Nexus IDs and saved settings`() throws {
        let selectors = ProviderDescriptorRegistry.cliNameMap
        let bundled = try #require(ProviderInstanceID(rawValue: "fireworks_nexus"))
        #expect(bundled.firstPartyProvider == .fireworks_nexus)
        #expect(selectors[bundled.rawValue] == .fireworks_nexus)
        #expect(!ProviderInstanceID.isValidLocalID(bundled.rawValue))
        #expect(ProviderInstanceID(rawValue: "other_plugin") == nil)
        for id in ["fireworksnexus", "fireworks-nexus", "nexus"] {
            let instance = try #require(ProviderInstanceID(rawValue: id))
            #expect(instance.firstPartyProvider == nil)
            #expect(selectors[id] == nil)
            let legacy = """
            {"version":1,"providers":[{"id":"\(id)","enabled":true,"pluginSettings":{"PLAN":"trial"},
            "pluginSecrets":{"KEY":"fixture"}}]}
            """
            let loaded = try CodexBarConfig.decode(from: Data(legacy.utf8)).normalized()
            let stored = try JSONSerialization.jsonObject(with: loaded.encodedData()) as? [String: Any]
            let entries = try #require(stored?["providers"] as? [[String: Any]])
            let local = try #require(entries.first { $0["id"] as? String == id })
            #expect(local["enabled"] as? Bool == true)
            #expect(local["pluginSettings"] as? [String: String] == ["PLAN": "trial"])
            #expect(local["pluginSecrets"] as? [String: String] == ["KEY": "fixture"])
            #expect(loaded.providerConfig(for: bundled)?.enabled != true)
        }
    }

    @Test(arguments: ProviderPluginTransportTests.engines)
    func `an active Nexus Pass reports the session and trial windows`(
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
        let result = try await BundledPluginTestSupport.runtime("fireworks_nexus", engine: engine, transport: transport)
            .fetchResult(secrets: Self.key, now: Self.now)
        let usage = result.usage
        #expect(result.persist.isEmpty)
        #expect(usage.identity?.loginMethod == "Nexus Pro trial")
        #expect(usage.primary?.usedPercent == 12.5 && usage.primary?.windowMinutes == 300)
        #expect(usage.primary?.resetsAt == ISO8601DateParser.parse("2025-01-02T05:00:00Z"))
        #expect(usage.secondary?.usedPercent == 6 && usage.secondary?.windowMinutes == 10080)
        #expect(usage.secondary?.resetsAt == ISO8601DateParser.parse("2025-01-08T00:00:00Z"))
        #expect(usage.subscriptionExpiresAt == usage.secondary?.resetsAt && usage.subscriptionRenewsAt == nil)
        #expect(usage.providerCost == nil && usage.dataConfidence == .percentOnly)
        let descriptor = FireworksNexusProviderDescriptor.descriptor
        let labels = descriptor.presentation.rateWindowLabels(metadata: descriptor.metadata, snapshot: usage)
        #expect(labels.primary == "5-hour" && labels.secondary == "Trial")
        let windows = descriptor.presentation.semanticWindows(snapshot: usage)
        #expect(windows.session == usage.primary && windows.weekly == usage.secondary)
        let requests = await transport.requests
        #expect(requests.count == 4)
        #expect(requests.allSatisfy {
            $0.url?.host == "api.fireworks.ai" && $0.httpMethod == "GET" &&
                $0.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-key"
        })
    }

    @Test(arguments: ProviderPluginTransportTests.engines, ["STANDARD", "MAX", "ULTRA"])
    func `paid plans show the current level when no session is open`(
        engine: ProviderPluginEngineKind, level: String) async throws
    {
        let transport = ResultFixtureTransport([
            Self.account, Self.plans(level), Self.seat,
            Step(Self.usagePath, """
            {"name":"accounts/personal/users/seat/nexusPlanUsage","rollingWindow":null,
             "monthly":{"usedPercent":0,"startTime":"2025-01-01T00:00:00Z","endTime":"2025-02-01T00:00:00Z"}}
            """),
        ])
        let result = try await BundledPluginTestSupport.runtime("fireworks_nexus", engine: engine, transport: transport)
            .fetchResult(secrets: Self.key, now: Self.now)
        let usage = result.usage
        let label = level == "STANDARD" ? "Pro" : level.capitalized
        #expect(usage.identity?.loginMethod == "Nexus \(label)")
        #expect(usage.primary?.title == "Monthly" && usage.primary?.usedPercent == 0)
        #expect(usage.primary?.windowMinutes == 31 * 1440 && usage.secondary == nil)
        #expect(usage.subscriptionRenewsAt == ISO8601DateParser.parse("2025-02-01T00:00:00Z"))
        let windows = FireworksNexusProviderDescriptor.descriptor.presentation.semanticWindows(snapshot: usage)
        #expect(windows.session == nil && windows.weekly == usage.primary)
        #expect(usage.subscriptionExpiresAt == nil)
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
                try await BundledPluginTestSupport.runtime("fireworks_nexus", engine: engine, transport: transport)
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
                try await BundledPluginTestSupport.runtime("fireworks_nexus", engine: engine, transport: transport)
                    .fetchResult(secrets: Self.key, now: Self.now)
            }
        }
    }
}
