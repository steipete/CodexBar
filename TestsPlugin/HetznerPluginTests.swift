import Foundation
import Testing
@testable import CodexBarCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HetznerPluginTests {
    private static let pricingURL = "https://api.hetzner.cloud/v1/pricing"
    private static let tokensURL = "https://api.hetzner.com/v1/inference_tokens?per_page=50&page="
    private static let credential = "fixture-key"

    @Test(arguments: BundledPluginTestSupport.engines)
    func `all pages contribute reported net spend in the billing currency`(
        engine: ProviderPluginEngineKind) async throws
    {
        let firstToken = Self.token(id: 658_676_205_486_081, net: "2.1400", cap: "10.00")
        let secondToken = Self.token(id: 658_676_205_486_082, net: "0.3600")
        let usage = try await Self.fetch(engine, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#),
            .init(Self.tokensURL + "1", Self.page(firstToken, next: 2, count: 2)),
            .init(Self.tokensURL + "2", Self.page(secondToken, number: 2, count: 2)),
        ])

        #expect(usage.providerCost?.used == 2.50)
        #expect(usage.providerCost?.currencyCode == "EUR")
        #expect(usage.providerCost?.period == "This month (UTC, excl. VAT)")
        #expect(usage.providerCost?.limit == 0)
        #expect(usage.providerCost?.balance == nil)
        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.details.count == 1)
        let rows = usage.details.flatMap(\.rows)
        #expect(rows.map(\.label) == ["This month (UTC, excl. VAT)"])
        #expect(rows.map(\.value) == ["€2.50"])
        #expect(rows.allSatisfy { $0.secondaryValue == nil })
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `empty projects and reported zero retain the billing currency`(engine: ProviderPluginEngineKind) async throws {
        for tokens in ["", Self.token(id: 1, net: "0.0000")] {
            let usage = try await Self.fetch(engine, replies: [
                .init(Self.pricingURL, #"{"pricing":{"currency":"USD"}}"#),
                .init(Self.tokensURL + "1", Self.page(tokens, count: tokens.isEmpty ? 0 : 1)),
            ])
            #expect(usage.providerCost?.used == 0)
            #expect(usage.providerCost?.currencyCode == "USD")
            #expect(usage.details.flatMap(\.rows).map(\.value) == ["$0.00"])
        }
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `bad pages and missing currency fail instead of returning a partial total`(
        engine: ProviderPluginEngineKind) async
    {
        let pricing = Self.Reply(Self.pricingURL, #"{"pricing":{"currency":"EUR"}}"#)
        let token = Self.token(id: 1, net: "2.14")
        let first = Self.Reply(Self.tokensURL + "1", Self.page(token, next: 2, count: 2))
        await Self.expectFailure(.parseFailure, engine, replies: [.init(Self.pricingURL, #"{"pricing":{}}"#)])
        await Self.expectFailure(.parseFailure, engine, replies: [
            pricing,
            first,
            .init(
                Self.tokensURL + "2",
                Self.page(token, number: 2, count: 2)),
        ])
        await Self.expectFailure(.parseFailure, engine, replies: [
            pricing,
            .init(
                Self.tokensURL + "1",
                Self.page(Self.token(id: 1, net: "NaN"), count: 1)),
        ])
        await Self.expectFailure(.parseFailure, engine, replies: [
            pricing,
            .init(
                Self.tokensURL + "1",
                Self.page(token, next: 1, count: 2)),
        ])
        await Self.expectFailure(.permissionDenied, engine, replies: [
            pricing,
            first,
            .init(
                Self.tokensURL + "2",
                "private-response",
                status: 403),
        ])
        await Self.expectFailure(.authenticationExpired, engine, replies: [
            .init(Self.pricingURL, "private-response", status: 401),
        ])
    }

    @Test(arguments: BundledPluginTestSupport.engines)
    func `a UTC month boundary restarts collection`(engine: ProviderPluginEngineKind) async throws {
        let oldMonth = Self.token(id: 1, net: "13.37")
        let newMonth = Self.token(id: 1, net: "0.01")
        let clock = """
        let hetznerClockReads = 0;
        Date.now = () => Date.parse(hetznerClockReads++ === 0 ? "2026-12-31T23:59:59Z" : "2027-01-01T00:00:00Z");
        """
        let usage = try await Self.fetch(engine, clock: clock, replies: [
            .init(Self.pricingURL, #"{"pricing":{"currency":"USD"}}"#),
            .init(Self.tokensURL + "1", Self.page(oldMonth, count: 1)),
            .init(Self.tokensURL + "1", Self.page(newMonth, count: 1)),
        ])
        #expect(usage.providerCost?.used == 0.01)
        #expect(usage.details.flatMap(\.rows).map(\.value) == ["$0.01"])
    }

    private static func token(id: Int, net: String, cap: String? = nil) -> String {
        let costCap = cap.map { #"{"net":"\#($0)"}"# } ?? "null"
        return """
        {"id":\(id),"name":"token-\(id)","usage":{"net":"\(net)","gross":"20.00"},"cost_cap":\(costCap)}
        """
    }

    private static func page(_ tokens: String, number: Int = 1, next: Int? = nil, count: Int) -> String {
        let nextPage = next.map(String.init) ?? "null"
        return """
        {"inference_tokens":[\(tokens)],
         "meta":{"pagination":{"page":\(number),"next_page":\(nextPage),"total_entries":\(count)}}}
        """
    }

    private struct Reply: Sendable {
        let url: String
        let body: String
        let status: Int

        init(_ url: String, _ body: String, status: Int = 200) {
            self.url = url
            self.body = body
            self.status = status
        }
    }

    private actor FixtureTransport {
        private let replies: [Reply]
        private(set) var requests = 0

        init(_ replies: [Reply]) {
            self.replies = replies
        }

        func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
            let reply = try #require(self.replies.indices.contains(self.requests) ? self.replies[self.requests] : nil)
            self.requests += 1
            #expect(request.url?.absoluteString == reply.url)
            #expect(request.httpMethod == "GET")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(HetznerPluginTests.credential)")
            return try BundledPluginTestSupport.response(request, body: reply.body, status: reply.status)
        }
    }

    private static func fetch(
        _ engine: ProviderPluginEngineKind,
        clock: String = "",
        replies: [Reply]) async throws -> UsageSnapshot
    {
        let fixture = FixtureTransport(replies)
        let bundle = try #require(CodexBarCoreResources.bundle)
        let url = try #require(bundle.url(forResource: "hetzner", withExtension: "js"))
        let source = try String(contentsOf: url, encoding: .utf8)
        let runtime = try ProviderPluginRuntime(
            source: clock + "\n" + source,
            resourceBundle: bundle,
            transport: ProviderHTTPTransportHandler { try await fixture.respond($0) },
            timeout: BundledPluginTestSupport.timeout,
            contextOptions: BundledPluginTestSupport.contextOptions,
            engine: engine)
        let usage = try await runtime.fetchUsage(secrets: ["HETZNER_PROJECT_API_TOKEN": Self.credential])
        #expect(await fixture.requests == replies.count)
        return usage
    }

    private static func expectFailure(
        _ kind: ProviderFetchClassifiedError.Kind,
        _ engine: ProviderPluginEngineKind,
        replies: [Reply]) async
    {
        do {
            _ = try await self.fetch(engine, replies: replies)
            Issue.record("Expected a classified Hetzner failure")
        } catch let error as ProviderFetchClassifiedError {
            #expect(error.kind == kind)
            #expect(!error.message.contains("private-response"))
        } catch {
            Issue.record("Unexpected failure: \(error)")
        }
    }
}
