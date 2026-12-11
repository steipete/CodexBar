import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct ClaudeDuetCreditTests {
    /// Synthetic dollar amounts and dates, with the field names observed in the Claude Web usage response.
    private static let payload = Data(#"""
    {"five_hour":{"utilization":12},"seven_day":{"utilization":34},
     "iguana_necktie":{"limit_dollars":100,"remaining_dollars":75},
     "maple_sundial":{"started":true,"listed_only":true,"limit_dollars":500,"remaining_dollars":375.25,
                       "resets_at":"2099-12-12T14:00:00+00:00","ends_at":"2100-01-09T07:59:59+00:00"}}
    """#.utf8)

    @Test(arguments: [true, false])
    func `web fetch publishes Duet from the existing usage response`(showOptional: Bool) async throws {
        let transport = ProviderHTTPTransportHandler { request in
            let url = try #require(request.url)
            let data: Data
            switch url.path {
            case "/api/organizations":
                data = Data(#"[{"uuid":"org-fixture","name":"Personal","capabilities":["chat"]}]"#.utf8)
            case "/api/organizations/org-fixture/usage":
                data = Self.payload
            case "/api/account", "/api/organizations/org-fixture/overage_spend_limit":
                data = Data("{}".utf8)
            default:
                Issue.record("Unexpected endpoint: \(url.path)")
                data = Data("{}".utf8)
            }
            return try (data, #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [:])))
        }
        let browser = BrowserDetection(cacheTTL: 0)
        let fetcher = ClaudeUsageFetcher(
            browserDetection: browser,
            dataSource: .web,
            manualCookieHeader: "sessionKey=sk-ant-fixture-token",
            includePrepaidBalance: false)
        let context = ProviderFetchContext(
            runtime: .cli,
            sourceMode: .web,
            includeCredits: false,
            includeOptionalUsage: showOptional,
            webTimeout: 10,
            webDebugDumpHTML: false,
            verbose: false,
            env: [:],
            settings: nil,
            fetcher: UsageFetcher(environment: [:]),
            claudeFetcher: fetcher,
            browserDetection: browser)
        let result = try await ClaudeWebHTTPTransport.$overrideForTesting.withValue(transport) {
            try await ClaudeWebFetchStrategy(browserDetection: browser, usageLoader: { _ in
                try await fetcher.loadLatestUsage()
            }).fetch(context)
        }
        let snapshot = result.usage
        #expect(result.sourceLabel == "web")
        #expect(snapshot.primary?.usedPercent == 12)
        #expect(snapshot.secondary?.usedPercent == 34)
        guard showOptional else {
            #expect(snapshot.details.isEmpty)
            return
        }
        let cloudRow = try #require(snapshot.details.first { $0.title == "Cloud credits" }?.rows.first)
        #expect(cloudRow.usageValue == 75)
        #expect(cloudRow.progress?.total == 100)
        let restored = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(snapshot))
        let row = try #require(restored.details.first { $0.title == "Claude Duet credit" }?.rows.first)
        #expect(row.usageValue == 375.25)
        #expect(row.progress?.used == 124.75)
        #expect(row.progress?.total == 500)
        #expect(row.secondaryValue == "Resets 2099-12-12T14:00:00Z")
    }

    @Test(arguments: [
        "null", "{}", "[]",
        #"""
        {"started":false,"limit_dollars":500,"remaining_dollars":500,
         "resets_at":"2099-12-12T14:00:00Z","ends_at":"2100-01-09T07:59:59Z"}
        """#,
        #"""
        {"started":true,"limit_dollars":500,"remaining_dollars":501,
         "resets_at":"2099-12-12T14:00:00Z","ends_at":"2100-01-09T07:59:59Z"}
        """#,
        #"""
        {"started":true,"limit_dollars":0,"remaining_dollars":0,
         "resets_at":"2099-12-12T14:00:00Z","ends_at":"2100-01-09T07:59:59Z"}
        """#,
        #"""
        {"started":true,"limit_dollars":500,"remaining_dollars":100,
         "resets_at":"not-a-date","ends_at":"2100-01-09T07:59:59Z"}
        """#,
    ])
    func `missing invalid or inactive Duet does not break normal usage`(block: String) throws {
        let data = Data(#"{"five_hour":{"utilization":12},"maple_sundial":\#(block)}"#.utf8)
        let web = try ClaudeWebAPIFetcher._parseUsageResponseForTesting(data)
        #expect(web.duetCredit == nil)
        #expect(web.sessionPercentUsed == 12)
    }

    @MainActor
    @Test
    func `retained Duet menu row formats local reset and stops at the boundary`() throws {
        let web = try ClaudeWebAPIFetcher._parseUsageResponseForTesting(Self.payload)
        let credit = try #require(web.duetCredit)
        let beforeReset = credit.resetsAt.addingTimeInterval(-1)
        let section = try #require(credit.detailSection(now: beforeReset))
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 12, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            tertiary: nil,
            details: [section],
            updatedAt: beforeReset)
        let retained = try JSONDecoder().decode(UsageSnapshot.self, from: JSONEncoder().encode(snapshot))
        try CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let current = try Self.menuModel(retained, now: beforeReset, showOptional: true)
            let row = try #require(current.providerDetails.first?.rows.first)
            #expect(row.label == "Claude Duet credit")
            let reset = UsageFormatter.resetDescription(from: credit.resetsAt, now: beforeReset)
            #expect(row.secondaryValue == "Resets \(reset)")
            #expect(try Self.menuModel(retained, now: beforeReset, showOptional: false).providerDetails.isEmpty)
            #expect(try Self.menuModel(retained, now: credit.resetsAt, showOptional: true).providerDetails.isEmpty)

            if let path = ProcessInfo.processInfo.environment["CODEXBAR_DUET_CREDIT_PROOF"] {
                let view = UsageMenuCardView(model: current, width: 330)
                    .padding(12)
                    .environment(\.colorScheme, .light)
                    .background(Color(nsColor: .windowBackgroundColor))
                let hosting = NSHostingView(rootView: view)
                hosting.appearance = NSAppearance(named: .aqua)
                try #require(MenuLayoutScreenshotRenderTests.pngDataWithWindow(hosting: hosting))
                    .write(to: URL(fileURLWithPath: path))
            }
        }
        #expect(credit.detailSection(now: credit.resetsAt) == nil)
    }

    @Test
    func `zero credit stays visible until the promotion ends before the reset`() throws {
        let credit = try #require(ClaudeDuetCreditSnapshot.parse([
            "started": true,
            "limit_dollars": 500,
            "remaining_dollars": 0,
            "resets_at": "2100-01-12T14:00:00Z",
            "ends_at": "2100-01-09T07:59:59Z",
        ]))
        let section = try #require(credit.detailSection(now: credit.endsAt.addingTimeInterval(-1)))
        let row = try #require(section.rows.first)
        #expect(row.usageValue == 0)
        #expect(row.progress?.usedPercent == 100)
        #expect(row.secondaryValue == "Expires 2100-01-09T07:59:59Z")
        #expect(ClaudeDuetCreditSnapshot.detailTiming(in: row)?.deadline == credit.endsAt)
        #expect(credit.detailSection(now: credit.endsAt) == nil)
    }

    @MainActor
    private static func menuModel(
        _ snapshot: UsageSnapshot,
        now: Date,
        showOptional: Bool) throws -> UsageMenuCardView.Model
    {
        try UsageMenuCardView.Model.make(.init(
            provider: .claude,
            metadata: #require(ProviderDefaults.metadata[.claude]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: false,
            resetTimeDisplayStyle: .absolute,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: showOptional,
            hidePersonalInfo: false,
            usesLiveSubtitle: false,
            now: now))
    }
}
