import CodexBarCore
import Foundation
import os
import Testing
@testable import CodexBar

@MainActor
struct GoogleWorkspaceStatusNetworkTests {
    @Test
    func `Codex and OpenAI API reuse the same status feed`() throws {
        let refresh = ProviderStatusRefresh()
        let transport = ProviderHTTPTransportStub { _ in throw URLError(.cancelled) }
        let codex = try #require(ProviderDefaults.metadata[.codex])
        let api = try #require(ProviderDefaults.metadata[.openai])
        let first = try #require(refresh.request(for: codex, transport: transport))
        let second = try #require(refresh.request(for: api, transport: transport))
        #expect(first == second)
    }

    @Test
    func `Workspace providers share one request even when the first waiter cancels`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            try Task.checkCancellation()
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data("[]".utf8), response)
        }
        let refresh = ProviderStatusRefresh()
        let gemini = try #require(ProviderDefaults.metadata[.gemini])
        let antigravity = try #require(ProviderDefaults.metadata[.antigravity])
        let first = try #require(refresh.request(for: gemini, transport: transport))
        let waiter = Task { try await first.value }
        waiter.cancel()
        let second = try #require(refresh.request(for: antigravity, transport: transport))
        _ = try await waiter.value
        #expect(try await second.value.status.indicator == .none)
        #expect(await transport.requests().count == 1)
        let next = try #require(ProviderStatusRefresh().request(for: gemini, transport: transport))
        _ = try await next.value
        #expect(await transport.requests().count == 2)
    }

    @Test
    func `fetchWorkspaceStatus uses shared client`() async throws {
        let transport = ProviderHTTPTransportStub { request in
            let response = try HTTPURLResponse(
                url: #require(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"])!
            let body = Data(#"""
            [
              {
                "begin": "2026-05-10T10:00:00+00:00",
                "end": null,
                "affected_products": [
                  {"title": "Gemini", "id": "npdyhgECDJ6tB66MxXyo"}
                ],
                "most_recent_update": {
                  "when": "2026-05-10T10:15:00+00:00",
                  "status": "SERVICE_OUTAGE",
                  "text": "**Summary**\nGemini API error.\n"
                }
              }
            ]
            """#.utf8)
            return (body, response)
        }

        let status = try await ProviderStatusFetcher.fetchWorkspaceStatus(
            productID: "npdyhgECDJ6tB66MxXyo",
            transport: transport)

        #expect(status.indicator == .critical)
        #expect(status.description == "Gemini API error.")
        let requests = await transport.requests()
        #expect(requests.count == 1)
        #expect(requests.first?.url?.host == "www.google.com")
    }

    @Test
    func `fetchWorkspaceStatus decodes off the main thread when called from the main actor`() async throws {
        // The incidents feed can run to hundreds of kilobytes; decoding it on the main
        // actor stalls the UI for 150-340ms per Google-status provider per refresh (#1399).
        let decodedOffMainThread = OSAllocatedUnfairLock(initialState: false)
        let transport = ProviderHTTPTransportStub { request in
            let response = try HTTPURLResponse(
                url: #require(request.url),
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"])!
            return (Data("[]".utf8), response)
        }

        let status = try await ProviderStatusFetcher.fetchWorkspaceStatus(
            productID: "npdyhgECDJ6tB66MxXyo",
            transport: transport,
            beforeDecoding: {
                decodedOffMainThread.withLock { $0 = !Thread.isMainThread }
            })

        #expect(status.indicator == .none)
        #expect(decodedOffMainThread.withLock { $0 })
    }
}
