import AppKit
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct OllamaActivityTests {
    private static func context(
        runtime: CodexBarCore.ProviderRuntime = .app,
        optional: Bool = true,
        complete: Bool = false) -> ProviderFetchContext
    {
        ProviderFetchTestFixture.make(
            runtime: runtime,
            sourceMode: .api,
            includeOptionalUsage: optional,
            requiresOptionalUsageCompleteness: complete,
            env: ["OLLAMA_API_KEY": "fixture-key"])
    }

    @Test
    func `background, hidden and diagnostic requests only fetch balance`() async throws {
        let strategy = OllamaProviderDescriptor.apiStrategy(
            transport: OllamaAPIBalanceTests.transport(OllamaAPIBalanceTests.fixture))
        _ = try await strategy.fetch(Self.context())
        _ = try await strategy.fetch(Self.context(runtime: .cli))
        _ = try await ProviderInteractionContext.$current.withValue(.userInitiated) {
            try await strategy.fetch(Self.context(optional: false))
        }
    }

    @MainActor
    @Test
    func `explicit usage shows model activity alongside the original quota and wallet`() async throws {
        let strategy = OllamaProviderDescriptor.apiStrategy(transport: ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            let body: String
            switch url.query {
            case "range=24h&group_by=model":
                body = """
                {"totals":{"groups":[{"model":"fixture-model","request_count":2,"usage_usd":0.125,
                "input_tokens":55137620,"cached_input_tokens":52061312,"output_tokens":397487}]}}
                """
            case "range=30d&group_by=model":
                let buckets = (1...31).map { day in
                    let date = String(format: "2026-10-%02d", day)
                    return #"{"from":"\#(date)T00:00:00Z","request_count":\#(day % 7)}"#
                }
                body = """
                {"totals":{"groups":[{"model":"fixture-model","request_count":90}]},
                "buckets":[\(buckets.joined(separator: ","))]}
                """
            default:
                body = """
                {"included":{"balance_usd":"52.50","allowance_usd":60},"purchased":{"balance_usd":"18.25"}}
                """
            }
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        })
        let before = try await strategy.fetch(Self.context()).usage
        let after = try await ProviderInteractionContext.$current.withValue(.userInitiated) {
            try await strategy.fetch(Self.context()).usage
        }
        let cli = try await strategy.fetch(Self.context(runtime: .cli, complete: true)).usage
        #expect(cli.details == after.details)
        #expect(before.details.map(\.title) == ["Credits"])
        #expect(before.primary == after.primary)
        #expect(MenuBarLayoutBalanceResolver.balance(provider: .ollama, snapshot: after) == "$18.25")
        #expect(Self.card(after, optional: false).providerDetails == Self.card(before).providerDetails)
        #expect(Self.card(after).providerDetails.count == 4)
        #expect(Self.card(after).providerDetails.last?.chart?.points.count == 31)
        guard let path = ProcessInfo.processInfo.environment["CODEXBAR_LAYOUT_OVERRIDE_SCREENSHOT_DIR"] else { return }
        for (stage, snapshot) in [("before", before), ("after", after)] {
            let view = UsageMenuCardView(model: Self.card(snapshot), width: MenuLayoutScreenshotRenderTests.width)
                .environment(\.colorScheme, .dark)
                .background(Color(nsColor: .windowBackgroundColor))
            let hosting = NSHostingView(rootView: AnyView(view))
            hosting.appearance = NSAppearance(named: .darkAqua)
            let png = try #require(MenuLayoutScreenshotRenderTests.pngData(hosting: hosting))
            try png.write(to: URL(fileURLWithPath: path).appendingPathComponent("ollama-\(stage).png"))
        }
    }

    @MainActor
    private static func card(_ snapshot: UsageSnapshot, optional: Bool = true) -> UsageMenuCardView.Model {
        UsageMenuCardView.Model.make(.init(
            provider: .ollama,
            metadata: OllamaProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: "API key"),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .absolute,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: optional,
            hidePersonalInfo: true,
            usesLiveSubtitle: false,
            now: snapshot.updatedAt))
    }
}
