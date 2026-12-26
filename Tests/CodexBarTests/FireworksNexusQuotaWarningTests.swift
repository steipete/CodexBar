import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct FireworksNexusQuotaWarningTests {
    @Test(arguments: ["Monthly", "Trial"])
    func `Nexus plan warnings follow the allowance across session changes`(title: String) async throws {
        let provider = UsageProvider.fireworks_nexus
        let settings = testSettingsStore(suiteName: "nexus-plan-warnings")
        defer { settings.configFileWatcher?.stop() }
        settings.quotaWarningNotificationsEnabled = true
        settings.setQuotaWarningWindowEnabled(.session, enabled: false)
        settings.setQuotaWarningWindowEnabled(.weekly, enabled: true)
        settings.setQuotaWarningThresholds(.weekly, thresholds: [10])
        let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        settings.setHooksEnabled(true)
        settings.addHookRule(HookRule(
            event: .quotaLow,
            provider: provider.rawValue,
            threshold: 0.90,
            executable: "/bin/sh",
            arguments: ["-c", #"printf '%s' "$CODEXBAR_WINDOW" >> "$1""#, "fixture", output.path]))

        let notifier = ClaudeExtraWindowQuotaWarningTests.SessionQuotaNotifierSpy()
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            sessionQuotaNotifier: notifier,
            startupBehavior: .testing,
            environmentBase: [:])
        defer { store.stopSharedSpendDashboardPublication() }
        let now = Date()
        let session = RateWindow(
            usedPercent: 80, windowMinutes: 300, resetsAt: nil, resetDescription: nil, title: "5-hour")
        func plan(_ used: Double) -> RateWindow {
            RateWindow(
                usedPercent: used,
                windowMinutes: title == "Trial" ? 10080 : 44640,
                resetsAt: nil,
                resetDescription: nil,
                title: title)
        }
        let open = UsageSnapshot(primary: session, secondary: plan(20), updatedAt: now)
        let closed = UsageSnapshot(primary: plan(95), secondary: nil, updatedAt: now.addingTimeInterval(1))
        let reopened = UsageSnapshot(primary: session, secondary: plan(95), updatedAt: now.addingTimeInterval(2))
        for usage in [open, closed, reopened] {
            store.handleQuotaWarningTransitions(provider: provider, snapshot: usage)
        }
        #expect(notifier.quotaWarningPosts.count == 1)
        let event = try #require(notifier.quotaWarningPosts.first?.event)
        #expect(event.window == .weekly)
        #expect(event.windowDisplayLabel == title)
        #expect(event.currentRemaining == 5)
        try await requireEventually { (try? Data(contentsOf: output).isEmpty) == false }
        let hookWindow = try String(contentsOf: output, encoding: .utf8)
        #expect(hookWindow == title)

        for usage in [open, closed] {
            let card = try ProviderMenuCardTestFixture.make(
                provider: provider,
                metadata: #require(ProviderDefaults.metadata[provider]),
                snapshot: usage,
                quotaWarningThresholds: [.session: [], .weekly: [10]],
                now: now)
            let allowance = try #require(card.metrics.last)
            #expect(allowance.warningMarkerPercents == [10])
            if usage.secondary != nil {
                #expect(card.metrics.first?.warningMarkerPercents.isEmpty == true)
            }
        }
    }
}
