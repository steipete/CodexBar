import Foundation
import Testing
@testable import CodexBarCore

struct CodexProviderDescriptorTests {
    @Test
    func `icons and history agree on duplicate lanes and keep the later window`() {
        let now = Date(timeIntervalSince1970: 1000)
        let presentation = CodexProviderDescriptor.descriptor.presentation
        for (minutes, lane) in [(300, ProviderPlanUtilizationSeries.session), (10080, .weekly), (43200, .monthly)] {
            let first = RateWindow(usedPercent: 10, windowMinutes: minutes, resetsAt: nil, resetDescription: nil)
            let last = RateWindow(usedPercent: 20, windowMinutes: minutes, resetsAt: nil, resetDescription: nil)
            let snapshot = UsageSnapshot(primary: first, secondary: last, updatedAt: now, identity: nil)
            let windows = presentation.iconWindows(context: .init(
                snapshot: snapshot, secondaryOverrideWindowID: nil, now: now))
            #expect(windows == ProviderUsageWindowPair(primary: last, secondary: nil))
            #expect(presentation.planUtilizationSeries(snapshot: snapshot) == [lane])
        }
    }

    @Test
    func `usage dashboard resolves the Codex usage overview tab`() throws {
        let metadata = try #require(ProviderDefaults.metadata[.codex])
        let dashboardURL = try #require(metadata.dashboardURL)
        let url = try #require(URL(string: dashboardURL))
        #expect(url.absoluteString == "https://chatgpt.com/settings/usage?tab=overview")
        #expect(url.query == "tab=overview")
    }
}
