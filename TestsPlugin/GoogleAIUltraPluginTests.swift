import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GoogleAIUltraPluginTests {
    private static let now = Date(timeIntervalSince1970: 1_797_000_000) // 2026-12-11T14:40:00Z

    @Test(arguments: BundledPluginTestSupport.engines)
    func `remaining share becomes a monthly allowance window with model shares`(
        engine: ProviderPluginEngineKind) async throws
    {
        let usage = try await Self.fetch(engine, body: #"""
        {
          "remainingPercentage": 62.44,
          "resetTime": "2027-01-09T08:00:00Z",
          "modelUsages": [
            {"modelId": "gemini-3-flash", "usedPercentage": 12.5},
            {"modelId": "models/gemini-3.1-pro", "usedPercentage": 87.5},
            {"modelId": "unused-model", "usedPercentage": 0},
            {"modelId": "bad model id", "usedPercentage": 5},
            {"modelId": "gemini-text", "usedPercentage": "private-response-marker"},
            "private-response-marker"
          ]
        }
        """#)
        #expect(usage.primary?.usedPercent == 37.6)
        // 2026-12-09 to 2027-01-09 is 31 days.
        #expect(usage.primary?.windowMinutes == 44640)
        #expect(usage.primary?.resetsAt == Date(timeIntervalSince1970: 1_799_481_600))
        #expect(usage.secondary == nil)
        #expect(usage.providerCost == nil)
        #expect(usage.details.map(\.title) == ["Share of usage by model"])
        #expect(usage.details.first?.rows.map(\.label) == ["models/gemini-3.1-pro", "gemini-3-flash"])
        #expect(usage.details.first?.rows.map(\.value) == ["87.5%", "12.5%"])
        #expect(usage.identity?.providerID == .googleaiultra)
        #expect(usage.identity?.accountEmail == "dev@example.com")
        #expect(usage.identity?.loginMethod == nil)
        #expect(usage.dataConfidence == .exact)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `unused and exhausted allowances stay within bounds`(engine: ProviderPluginEngineKind) async throws {
        let unusedBody = #"""
        {"remainingPercentage": 100, "modelUsages": [{"modelId": "gemini-3-flash", "usedPercentage": 100}]}
        """#
        let unused = try await Self.fetch(engine, body: unusedBody, email: "")
        #expect(unused.primary?.usedPercent == 0)
        #expect(unused.primary?.resetsAt == nil)
        #expect(unused.primary?.windowMinutes == 43200)
        #expect(unused.details.isEmpty)
        #expect(unused.identity?.accountEmail == nil)

        let exhausted = try await Self.fetch(engine, body: #"{"remainingPercentage": -3, "resetTime": 5}"#)
        #expect(exhausted.primary?.usedPercent == 100)
        #expect(exhausted.primary?.resetsAt == nil)

        let overfull = try await Self.fetch(engine, body: #"{"remainingPercentage": 250}"#)
        #expect(overfull.primary?.usedPercent == 0)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `reset times without a zone or in the past are not shown`(engine: ProviderPluginEngineKind) async throws {
        for resetTime in ["2027-01-09T08:00:00", "2020-01-09T08:00:00Z", "soon", ""] {
            let usage = try await Self.fetch(
                engine, body: #"{"remainingPercentage": 40, "resetTime": "\#(resetTime)"}"#)
            #expect(usage.primary?.usedPercent == 60)
            #expect(usage.primary?.resetsAt == nil)
        }
        let offset = try await Self.fetch(
            engine, body: #"{"remainingPercentage": 40, "resetTime": "2027-01-09T09:00:00+01:00"}"#)
        #expect(offset.primary?.resetsAt == Date(timeIntervalSince1970: 1_799_481_600))
        // A cycle ending on 1 March covers February's 28 days.
        let february = try await Self.fetch(
            engine, body: #"{"remainingPercentage": 40, "resetTime": "2027-03-01T08:00:00Z"}"#)
        #expect(february.primary?.windowMinutes == 40320)
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `invalid allowance responses do not expose server contents`(engine: ProviderPluginEngineKind) async {
        for body in [
            "private-response-marker", "[]", "null", "{}", #"{"remainingPercentage":null}"#,
            #"{"remainingPercentage":"private-response-marker"}"#, #"{"remainingPercentage":true}"#,
        ] {
            await #expect {
                try await Self.fetch(engine, body: body)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == .parseFailure &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `HTTP failures are classified without retries or server messages`(engine: ProviderPluginEngineKind) async {
        for status in [401, 403, 429, 500, 404] {
            let kind: ProviderFetchClassifiedError.Kind = switch status {
            case 401: .authenticationExpired
            case 403: .permissionDenied
            case 429: .rateLimited
            case 500: .providerUnavailable
            default: .apiFailure
            }
            await #expect {
                try await Self.fetch(engine, body: "private-response-marker", status: status)
            } throws: { error in
                (error as? ProviderFetchClassifiedError)?.kind == kind &&
                    !error.localizedDescription.contains("private-response-marker")
            }
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a rejected token names the recovery that fits its source`(engine: ProviderPluginEngineKind) async {
        // An override token wins over the Hermes sign-in, so renewing that sign-in would change nothing.
        await #expect {
            try await Self.fetch(engine, body: "{}", status: 401, tokenSource: "env")
        } throws: { error in
            let message = error.localizedDescription
            return (error as? ProviderFetchClassifiedError)?.kind == .authenticationExpired &&
                message.contains("GOOGLE_AI_ULTRA_ACCESS_TOKEN") && !message.contains("hermes auth refresh")
        }
        for source in ["hermes", ""] {
            await #expect {
                try await Self.fetch(engine, body: "{}", status: 401, tokenSource: source)
            } throws: { error in
                let message = error.localizedDescription
                return (error as? ProviderFetchClassifiedError)?.kind == .authenticationExpired &&
                    message.contains("hermes auth refresh google-ai-ultra") &&
                    !message.contains("GOOGLE_AI_ULTRA_ACCESS_TOKEN")
            }
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        body: String,
        status: Int = 200,
        email: String = "dev@example.com",
        tokenSource: String = "hermes") async throws -> UsageSnapshot
    {
        let calls = RequestCount()
        let runtime = try BundledPluginTestSupport.runtime(
            "googleaiultra", engine: engine, wallClock: Self.now, transport: ProviderHTTPTransportHandler { request in
                await calls.increment()
                #expect(
                    request.url?.absoluteString
                        == "https://generativelanguage.googleapis.com/v1alpha:getUsagePerUserQuota")
                #expect(request.httpMethod == "GET")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer google_fixture")
                #expect(request.httpBody == nil)
                let url = try #require(request.url)
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            })
        #expect(runtime.manifest.endpoints == [.fixed("https://generativelanguage.googleapis.com")])
        #expect(runtime.manifest.capabilities == [.httpStatus])
        do {
            let usage = try await runtime.fetchUsage(
                settings: ["ACCOUNT_EMAIL": email, "TOKEN_SOURCE": tokenSource],
                secrets: ["GOOGLE_AI_ULTRA_ACCESS_TOKEN": "google_fixture"])
            #expect(await calls.value == 1)
            return usage
        } catch {
            #expect(await calls.value == 1)
            throw error
        }
    }

    private actor RequestCount {
        var value = 0
        func increment() { self.value += 1 }
    }
}
