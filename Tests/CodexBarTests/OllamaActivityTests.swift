import AppKit
import os.lock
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
    func `disabling optional usage requests only the balance once`() async throws {
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let balance = OllamaAPIBalanceTests.transport(OllamaAPIBalanceTests.fixture)
        let strategy = OllamaProviderDescriptor.apiStrategy(transport: ProviderHTTPTransportHandler { request in
            calls.withLock { $0 += 1 }
            return try await balance.data(for: request)
        })
        let usage = try await strategy.fetch(Self.context(optional: false)).usage
        #expect(calls.withLock { $0 } == 1)
        #expect(usage.primary?.usedPercent == 12.5)
        #expect(usage.detailRow(label: "Credit balance")?.value == "$18.25")
    }

    @MainActor
    @Test
    func `two consecutive background refreshes keep both model periods and the daily chart`() async throws {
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
        let before = try await strategy.fetch(Self.context(optional: false)).usage
        let manual = try await ProviderInteractionContext.$current.withValue(.userInitiated) {
            try await strategy.fetch(Self.context()).usage
        }
        let first = try await strategy.fetch(Self.context()).usage
        let after = try await strategy.fetch(Self.context()).usage
        for snapshot in [first, after] {
            #expect(snapshot.details.map(\.title) == [
                "Credits", "Models (last 24 hours)", "Models (last 30 days)", "Daily requests (UTC)",
            ])
            #expect(snapshot.details == manual.details)
            #expect(Self.card(snapshot).providerDetails.last?.chart?.points.count == 31)
        }
        let cli = try await strategy.fetch(Self.context(runtime: .cli, complete: true)).usage
        let diagnostic = try await strategy.fetch(Self.context(runtime: .cli)).usage
        #expect(cli.details == after.details)
        #expect(diagnostic.details == after.details)
        #expect(before.details.map(\.title) == ["Credits"])
        #expect(before.primary == after.primary)
        #expect(MenuBarLayoutBalanceResolver.balance(provider: .ollama, snapshot: after) == "$18.25")
        #expect(Self.card(after, optional: false).providerDetails == Self.card(before).providerDetails)
        #expect(Self.card(after).providerDetails.count == 4)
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
