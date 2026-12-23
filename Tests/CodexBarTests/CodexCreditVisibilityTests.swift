import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI

@MainActor
struct CodexCreditVisibilityTests {
    @Test(arguments: [false, true])
    func `widget and menu bar distinguish unavailable credits from confirmed zero`(balanceReadSucceeded: Bool) {
        let credits = Self.credits(balanceReadSucceeded: balanceReadSucceeded)
        let context = CodexConsumerProjection.Context(
            snapshot: Self.snapshot,
            rawUsageError: nil,
            liveCredits: credits,
            rawCreditsError: nil,
            liveDashboard: nil,
            rawDashboardError: nil,
            dashboardAttachmentAuthorized: false,
            dashboardRequiresLogin: false,
            now: Self.now)

        for surface in [CodexConsumerProjection.Surface.widget, .menuBar] {
            let projection = CodexConsumerProjection.make(surface: surface, context: context)
            #expect(projection.credits?.remaining == (balanceReadSucceeded ? 0 : nil))
            #expect(projection.menuBarFallback == .none)
        }
    }

    @Test(arguments: [false, true])
    func `monthly credits remain available when the purchased balance is zero`(balanceReadSucceeded: Bool) {
        let credits = CreditsSnapshot(
            remaining: 0,
            events: [],
            updatedAt: Self.now,
            codexCreditLimit: CodexCreditLimitSnapshot(
                used: 100,
                limit: 1000,
                remainingPercent: 90,
                resetsAt: nil,
                updatedAt: Self.now),
            balanceReadSucceeded: balanceReadSucceeded,
            creditsAvailable: true)
        let projection = CodexConsumerProjection.make(
            surface: .menuBar,
            context: CodexConsumerProjection.Context(
                snapshot: nil,
                rawUsageError: nil,
                liveCredits: credits,
                rawCreditsError: nil,
                liveDashboard: nil,
                rawDashboardError: nil,
                dashboardAttachmentAuthorized: false,
                dashboardRequiresLogin: false,
                now: Self.now))

        #expect(projection.credits?.remaining == 900)
    }

    @Test(arguments: [false, true])
    func `CLI text and cards never print an unread balance as zero`(balanceReadSucceeded: Bool) {
        let credits = Self.credits(balanceReadSucceeded: balanceReadSucceeded)
        let output = CLIRenderer.renderText(
            provider: .codex,
            snapshot: Self.snapshot,
            credits: credits,
            context: RenderContext(header: "Codex", status: nil, useColor: false, resetStyle: .absolute))
        let cardLines = CLIRenderer.collectCardInfoLines(
            provider: .codex,
            snapshot: Self.snapshot,
            credits: credits,
            notes: [],
            useColor: false,
            now: Self.now)

        #expect(output.contains("Credits: 0 left") == balanceReadSucceeded)
        #expect(cardLines.contains { $0.contains("Credits: 0 left") } == balanceReadSucceeded)
    }

    @Test(arguments: [false, true])
    func `dashboard omits an unread balance and retains a confirmed zero`(balanceReadSucceeded: Bool) throws {
        let payload = ProviderPayload(
            provider: .codex,
            account: nil,
            version: nil,
            source: "oauth",
            status: nil,
            usage: Self.snapshot,
            credits: Self.credits(balanceReadSucceeded: balanceReadSucceeded),
            antigravityPlanInfo: nil,
            openaiDashboard: nil,
            error: nil)
        let dashboard = DashboardSnapshotBuilder.makeSnapshot(
            usagePayloads: [payload],
            costPayloads: [],
            config: CodexBarConfig(providers: [ProviderConfig(id: .codex, enabled: true)]),
            identityMode: .none,
            generatedAt: Self.now,
            refreshInterval: 60,
            codexBarVersion: nil)

        let provider = try #require(dashboard.providers.first)
        #expect(provider.credits?.remaining == (balanceReadSucceeded ? 0 : nil))
    }

    @Test(arguments: [false, true])
    func `menu card distinguishes unavailable credits from confirmed zero`(balanceReadSucceeded: Bool) throws {
        let credits = Self.credits(balanceReadSucceeded: balanceReadSucceeded)
        let title = try Self.cardCreditsLine(credits: credits, snapshot: Self.snapshot)
        #expect(title.contains("0 left") == balanceReadSucceeded)
        #expect(title.contains("Unavailable") == !balanceReadSucceeded)
    }

    @Test(arguments: [false, true])
    func `menu card honors attached hidden balance and newer workspace recovery`(hasCap: Bool) throws {
        let old = CreditsSnapshot(
            remaining: 1234,
            events: [],
            updatedAt: Self.now.addingTimeInterval(-60),
            codexCreditLimit: hasCap ? CodexCreditLimitSnapshot(
                used: 300,
                limit: 400,
                remainingPercent: 25,
                resetsAt: nil,
                updatedAt: Self.now.addingTimeInterval(-60)) : nil,
            balanceIsWorkspace: true)
        let previous = CodexExtraUsageCost.attaching(to: Self.snapshot, credits: old)
        let attached = CodexExtraUsageCost.attaching(to: previous, credits: CreditsSnapshot(
            remaining: 0,
            events: [],
            updatedAt: Self.now,
            balanceReadSucceeded: false,
            creditsAvailable: true))
        let hiddenTitle = try Self.cardCreditsLine(credits: old, snapshot: attached)

        #expect(hiddenTitle.contains("Unavailable") == !hasCap)
        #expect(hiddenTitle.contains("100 left") == hasCap)
        #expect(!hiddenTitle.contains("1,234"))

        for balance in [0.0, 42.0] {
            let recovered = CreditsSnapshot(
                remaining: balance,
                events: [],
                updatedAt: Self.now.addingTimeInterval(60),
                codexCreditLimit: old.codexCreditLimit,
                balanceIsWorkspace: true)
            let title = try Self.cardCreditsLine(credits: recovered, snapshot: attached)
            #expect(title == "\(Int(balance)) left")
            #expect(!title.contains("Unavailable"))
        }
    }

    private static func cardCreditsLine(credits: CreditsSnapshot, snapshot: UsageSnapshot) throws -> String {
        let projection = CodexConsumerProjection.make(surface: .liveCard, context: .init(
            snapshot: snapshot,
            rawUsageError: nil,
            liveCredits: credits,
            rawCreditsError: nil,
            liveDashboard: nil,
            rawDashboardError: nil,
            dashboardAttachmentAuthorized: false,
            dashboardRequiresLogin: false,
            now: Self.now))
        return try #require(UsageMenuCardView.Model.creditsLine(
            metadata: CodexProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            credits: projection.credits?.snapshot,
            error: projection.credits?.userFacingError))
    }

    private static let now = Date(timeIntervalSince1970: 1_700_000_000)

    private static var snapshot: UsageSnapshot {
        UsageSnapshot(
            primary: RateWindow(usedPercent: 50, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: now)
    }

    private static func credits(balanceReadSucceeded: Bool) -> CreditsSnapshot {
        CreditsSnapshot(
            remaining: 0,
            events: [],
            updatedAt: self.now,
            balanceReadSucceeded: balanceReadSucceeded,
            creditsAvailable: true)
    }
}
