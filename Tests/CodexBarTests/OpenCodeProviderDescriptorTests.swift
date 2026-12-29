import Foundation
import Testing
@testable import CodexBarCore

struct OpenCodeProviderDescriptorTests {
    @Test
    func `dashboard links use the official auth entry point`() {
        #expect(OpenCodeProviderDescriptor.descriptor.metadata.dashboardURL == "https://opencode.ai/auth")
        #expect(OpenCodeGoProviderDescriptor.descriptor.metadata.dashboardURL == "https://opencode.ai/auth")
    }

    @Test
    func `monthly quota is advertised for the menu card picker pace and plan history`() {
        let descriptor = OpenCodeProviderDescriptor.descriptor
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let monthly = RateWindow(
            usedPercent: 8,
            windowMinutes: 30 * 24 * 60,
            resetsAt: now.addingTimeInterval(29 * 24 * 60 * 60),
            resetDescription: nil)
        let snapshot = UsageSnapshot(
            primary: RateWindow(usedPercent: 5, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: RateWindow(usedPercent: 16, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
            tertiary: monthly,
            updatedAt: now,
            identity: nil)
        let labels = descriptor.presentation.rateWindowLabels(
            metadata: descriptor.metadata,
            snapshot: snapshot,
            now: now)

        #expect(descriptor.metadata.opusLabel == "Monthly")
        #expect(descriptor.metadata.supportsOpus)
        #expect(descriptor.menuBarMetrics.supports(.tertiary))
        #expect(labels.tertiary == "Monthly")
        #expect(labels.showsTertiary)
        #expect(descriptor.pace.supportsResetWindowPace(window: monthly, now: now))
        #expect(descriptor.presentation.planUtilizationSeries(snapshot: snapshot) == [.session, .weekly, .monthly])
    }

    @Test
    func `pay as you go monthly budget does not advertise stale session history`() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let usage = OpenCodeUsageSnapshot.payAsYouGo(
            .init(monthlyUsageUSD: 15, monthlyLimitUSD: 20, balanceUSD: nil),
            updatedAt: now).toUsageSnapshot()

        #expect(OpenCodeProviderDescriptor.descriptor.presentation.planUtilizationSeries(snapshot: usage)?
            .isEmpty == true)
    }
}
