import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GoogleAIUltraPluginTests {
    private static let now = Date(timeIntervalSince1970: 1_797_000_000)

    private static func runtime(_ engine: ProviderPluginEngineKind) throws -> ProviderPluginRuntime {
        try BundledPluginTestSupport.runtime(
            "googleaiultra", engine: engine, wallClock: self.now, transport: ProviderHTTPTransportHandler { _ in
                Issue.record("The Hermes export must be parsed offline")
                throw URLError(.unsupportedURL)
            })
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Hermes report needs no network origin or secret`(engine: ProviderPluginEngineKind) throws {
        let runtime = try Self.runtime(engine)
        #expect(runtime.manifest.endpoints.isEmpty)
        #expect(runtime.manifest.auth == nil)
        #expect(runtime.manifest.capabilities.isEmpty)
        let origin = try #require(URL(string: "https://example.com"))
        #expect(try !runtime.manifest.allowedOrigin(for: origin, settings: [:]))
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `Hermes already reports used percent and may omit the reset`(engine: ProviderPluginEngineKind) async throws {
        let runtime = try Self.runtime(engine)
        let report = #"""
        {"provider":"google-ai-ultra","source":"google","unavailable_reason":null,
         "windows":[{"label":"Monthly allowance","used_percent":37.6,"resets_at":"2027-01-09T08:00:00+00:00"}]}
        """#
        let usage = try await runtime.fetchUsage(settings: ["REPORT": report], now: Self.now)
        #expect(usage.primary?.usedPercent == 37.6)
        #expect(usage.primary?.windowMinutes == 44640)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_799_481_600))
        #expect(usage.secondary == nil)
        #expect(usage.details.isEmpty)
        #expect(usage.identity?.accountEmail == nil)
        let unused = try await runtime.fetchUsage(settings: ["REPORT": #"""
        {"provider":"google-ai-ultra","source":"google",
         "windows":[{"label":"Monthly allowance","used_percent":0,"resets_at":null}]}
        """#], now: Self.now)
        #expect(unused.primary?.usedPercent == 0)
        #expect(unused.primary?.resetsAt == nil)
        #expect(unused.primary?.windowMinutes == nil)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `foreign invalid and expired reports never display an allowance or raw diagnostics`(
        engine: ProviderPluginEngineKind) async throws
    {
        let runtime = try Self.runtime(engine)
        let window = #"{"label":"Monthly allowance","used_percent":50}"#
        let prefix = #""provider":"google-ai-ultra","source":"google""#
        let reports: [(String, ProviderFetchClassifiedError.Kind)] = [
            (#"{"provider":"another","source":"google","windows":[\#(window)]}"#, .parseFailure),
            (#"{\#(prefix),"windows":[{"label":"Monthly allowance","used_percent":true}]}"#, .parseFailure),
            (#"{\#(prefix),"windows":[],"unavailable_reason":"private-marker"}"#, .providerUnavailable),
            (#"""
            {\#(prefix),"windows":[{"label":"Monthly allowance","used_percent":50,"resets_at":"2020-01-01T00:00:00Z"}]}
            """#, .providerUnavailable),
        ]
        for (report, kind) in reports {
            await #expect {
                try await runtime.fetchUsage(settings: ["REPORT": report], now: Self.now)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-marker")
            }
        }
    }
}
