import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import CodexBarCore

struct OllamaModelUsageTests {
    private static func suspendUntilCancelled() async throws {
        let (pending, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        for await _ in pending {}
        try Task.checkCancellation()
    }

    private static let collectingOptions = ProviderPluginContextOptions(
        optionalRequestTimeoutSeconds: nil,
        waitForOptionalDeadline: { _, _ in try await Self.suspendUntilCancelled() },
        waitForHTTPDeadline: { _, _ in try await Self.suspendUntilCancelled() })

    @Test(arguments: [200, 429])
    func `recent activity reports model cost independently of monthly activity`(recentStatus: Int) async throws {
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "ollama-api",
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let isRecent = url.query?.contains("range=24h") == true
                let body: String = if isRecent {
                    #"{"totals":{"groups":[{"model":"model-recent","request_count":2,"usage_usd":0.125}]}}"#
                } else if url.path == "/api/usage" {
                    #"{"totals":{"groups":[{"model":"model-month","request_count":8}]}}"#
                } else {
                    #"{"included":{"allowance_usd":60,"balance_usd":45}}"#
                }
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: isRecent ? recentStatus : 200, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            },
            timeout: 120,
            contextOptions: Self.collectingOptions)
        let usage = try await runtime.fetchUsage(secrets: ["OLLAMA_API_KEY": "fixture-key"])
        #expect(usage.primary?.usedPercent == 25)
        #expect(usage.details.contains { $0.title == "Models (last 30 days)" })
        let recent = usage.details.first { $0.title == "Models (last 24 hours)" }
        if recentStatus == 200 {
            #expect(recent?.rows.first?.label == "model-recent")
            #expect(recent?.rows.first?.value == "2 requests · $0.13")
        } else {
            #expect(recent == nil)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func `expired optional model activity does not hide the balance`() async throws {
        let options = ProviderPluginContextOptions(
            optionalRequestTimeoutSeconds: nil,
            waitForOptionalDeadline: { _, budget in
                #expect(budget == .seconds(1))
            },
            waitForHTTPDeadline: { _, budget in
                if budget == .seconds(1) { return }
                try await Self.suspendUntilCancelled()
            })
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "ollama-api",
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                if url.path == "/api/usage" {
                    try await Self.suspendUntilCancelled()
                }
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(#"{"included":{"allowance_usd":60,"balance_usd":45}}"#.utf8), response)
            },
            timeout: 120,
            contextOptions: options)
        let usage = try await runtime.fetchUsage(secrets: ["OLLAMA_API_KEY": "fixture-key"])
        #expect(usage.primary?.usedPercent == 25)
        #expect(!usage.details.contains { $0.title == "Models (last 30 days)" })
        #expect(!usage.details.contains { $0.title == "Models (last 24 hours)" })
    }

    @Test(.timeLimit(.minutes(1)))
    func `production deadlines bound slow model activity`() async throws {
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "ollama-api",
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                if url.path == "/api/usage" {
                    try await Task.sleep(for: .seconds(30))
                }
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(#"{"included":{"allowance_usd":60,"balance_usd":45}}"#.utf8), response)
            })
        let started = ContinuousClock.now
        let usage = try await runtime.fetchUsage(secrets: ["OLLAMA_API_KEY": "fixture-key"])
        #expect(usage.primary?.usedPercent == 25)
        #expect(ContinuousClock.now - started < .seconds(15))
    }

    @Test(arguments: [200, 429])
    func `model activity does not disturb monthly balance`(status: Int) async throws {
        let runtime = try ProviderPluginRuntime(
            bundledPlugin: "ollama-api",
            transport: ProviderHTTPTransportHandler { request in
                let url = try #require(request.url)
                let activity = url.path == "/api/usage"
                let body = activity
                    ? #"{"totals":{"groups":[{"model":"model-a","request_count":4,"usage_usd":1.25}]}}"#
                    : #"{"included":{"allowance_usd":60,"balance_usd":45}}"#
                let response = try #require(HTTPURLResponse(
                    url: url, statusCode: activity ? status : 200, httpVersion: nil, headerFields: nil))
                return (Data(body.utf8), response)
            },
            timeout: 120,
            contextOptions: Self.collectingOptions)
        let usage = try await runtime.fetchUsage(secrets: ["OLLAMA_API_KEY": "fixture-key"])
        #expect(usage.primary?.usedPercent == 25)
        let rows = usage.details.first { $0.title == "Models (last 30 days)" }?.rows
        if status == 200 {
            #expect(rows?.first?.label == "model-a")
            #expect(rows?.first?.value == "4 requests · $1.25")
        } else {
            #expect(rows == nil)
        }
    }
}
