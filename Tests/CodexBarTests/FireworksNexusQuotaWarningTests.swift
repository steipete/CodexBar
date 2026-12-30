import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct FireworksNexusQuotaWarningTests {
    @Test
    func `Nexus Monthly warnings and hooks use the provider label`() async throws {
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
            usedPercent: 80, windowMinutes: 300, resetsAt: nil, resetDescription: nil, title: "Session")
        func plan(_ used: Double) -> RateWindow {
            RateWindow(
                usedPercent: used,
                windowMinutes: 11520,
                resetsAt: nil,
                resetDescription: nil,
                title: "Monthly")
        }
        let open = UsageSnapshot(primary: session, secondary: plan(20), updatedAt: now)
        let closed = UsageSnapshot(primary: nil, secondary: plan(95), updatedAt: now.addingTimeInterval(1))
        let reopened = UsageSnapshot(primary: session, secondary: plan(95), updatedAt: now.addingTimeInterval(2))
        for usage in [open, closed, reopened] {
            store.handleQuotaWarningTransitions(provider: provider, snapshot: usage)
        }
        #expect(notifier.quotaWarningPosts.count == 1)
        let event = try #require(notifier.quotaWarningPosts.first?.event)
        #expect(event.window == .weekly)
        #expect(event.windowDisplayLabel == "Monthly")
        #expect(event.currentRemaining == 5)
        try await requireEventually { (try? Data(contentsOf: output).isEmpty) == false }
        let hookWindow = try String(contentsOf: output, encoding: .utf8)
        #expect(hookWindow == "Monthly")
    }

    @Test
    func `Nexus quota warning settings name the Monthly lane but keep the weekly key`() {
        let settings = testSettingsStore(suiteName: "nexus-plan-settings-labels")
        defer { settings.configFileWatcher?.stop() }
        settings.quotaWarningNotificationsEnabled = true
        settings.setQuotaWarningOverride(
            provider: .fireworks_nexus,
            window: .weekly,
            thresholds: [60, 10],
            enabled: true)

        CodexBarLocalizationOverride.$appLanguage.withValue("en") {
            let view = ProviderQuotaWarningSettingsView(provider: .fireworks_nexus, settings: settings)
            #expect(view.windowDisplayName(.session) == "Session")
            #expect(view.windowDisplayName(.weekly) == "Monthly")
            #expect(view.overrideMode(for: .weekly) == .custom)
            #expect(ProviderQuotaWarningSettingsView(provider: .codex, settings: settings)
                .windowDisplayName(.weekly) == "Weekly")
            #expect(ProviderQuotaWarningSettingsView(provider: .mistral, settings: settings)
                .windowDisplayName(.weekly) == "Weekly")
        }

        #expect(settings.quotaWarningEnabled(provider: .fireworks_nexus, window: .weekly))
        #expect(settings.resolvedQuotaWarningThresholds(provider: .fireworks_nexus, window: .weekly) == [60, 10])
        #expect(settings.hasQuotaWarningOverride(provider: .fireworks_nexus, window: .weekly))
    }
}
