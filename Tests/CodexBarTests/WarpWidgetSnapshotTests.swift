import CodexBarCore
import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarWidget

struct WarpWidgetSnapshotTests {
    enum SnapshotShape: String, CaseIterable, Sendable {
        case usageRows
        case legacy
    }

    struct HeadlineFixture: Sendable {
        let used: Int
        let bonus: Int
        let bonusTotal: Int
        let unlimited: Bool
        let headlineID: String
        let remaining: Double
    }

    @Test(arguments: SnapshotShape.allCases, [
        HeadlineFixture(
            used: 1500,
            bonus: 770,
            bonusTotal: 1000,
            unlimited: false,
            headlineID: "secondary",
            remaining: 77),
        HeadlineFixture(used: 375, bonus: 0, bonusTotal: 1000, unlimited: false, headlineID: "primary", remaining: 75),
        HeadlineFixture(
            used: 1500,
            bonus: 1000,
            bonusTotal: 1000,
            unlimited: false,
            headlineID: "secondary",
            remaining: 100),
        HeadlineFixture(used: 1500, bonus: 0, bonusTotal: 1000, unlimited: false, headlineID: "primary", remaining: 0),
        HeadlineFixture(used: 1500, bonus: 0, bonusTotal: 0, unlimited: false, headlineID: "primary", remaining: 0),
        HeadlineFixture(
            used: 375,
            bonus: 770,
            bonusTotal: 1000,
            unlimited: false,
            headlineID: "primary",
            remaining: 75),
        HeadlineFixture(
            used: 1500,
            bonus: 770,
            bonusTotal: 1000,
            unlimited: true,
            headlineID: "primary",
            remaining: 100),
        HeadlineFixture(
            used: 135,
            bonus: 100,
            bonusTotal: 1000,
            unlimited: false,
            headlineID: "primary",
            remaining: 91),
    ])
    func `widget headlines follow monthly then add-on credits`(
        shape: SnapshotShape,
        fixture: HeadlineFixture)
    {
        let entry = Self.entry(
            used: fixture.used,
            bonus: fixture.bonus,
            bonusTotal: fixture.bonusTotal,
            unlimited: fixture.unlimited,
            shape: shape)
        let lanes = WidgetTileLane.lanes(for: entry)
        let plan = WidgetTilePlan.make(lanes: lanes, maxSecondaryLanes: 5)

        #expect(plan.hero?.id == fixture.headlineID)
        #expect(abs((plan.hero?.remainingPercent ?? -1) - fixture.remaining) < 0.001)
        #expect(plan.hero?.title == (fixture.headlineID == "primary" ? "Credits" : "Add-on credits"))
        #expect(lanes.map(\.id) == (fixture.bonusTotal > 0 ? ["primary", "secondary"] : ["primary"]))
        #expect(lanes.filter(\.isHeadlineCandidate).map(\.id) == [fixture.headlineID])
    }

    @Test(arguments: SnapshotShape.allCases)
    func `unlimited monthly plans show Unlimited as detail with a full Credits bar`(shape: SnapshotShape) {
        let entry = Self.entry(used: 1500, bonus: 770, bonusTotal: 1000, unlimited: true, shape: shape)
        let rows = WidgetUsageRow.rows(for: entry)
        let plan = WidgetTilePlan.make(lanes: WidgetTileLane.lanes(for: entry), maxSecondaryLanes: 5)

        #expect(rows.first?.percentLeft == 100)
        #expect(rows.first?.resetDescription == nil)
        #expect(rows.first?.resetsAt == nil)
        #expect(rows.first?.detail == "Unlimited")
        #expect(plan.hero?.id == "primary")
        #expect(plan.hero?.title == "Credits")
        #expect(plan.hero?.remainingPercent == 100)
        #expect(plan.hero?.detail == "Unlimited")
        #expect(WidgetLaneCopy.reset(
            resetsAt: plan.hero?.resetsAt,
            resetDescription: plan.hero?.resetDescription) == nil)
        #expect(plan.lanes.map(\.id) == ["secondary"])
        #expect(WidgetFallbackHero.make(for: entry) == nil)
    }

    @Test(arguments: SnapshotShape.allCases)
    func `credit counts and add-on expiry are not widget reset captions`(shape: SnapshotShape) throws {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = WarpUsageSnapshot(
            requestLimit: 1500,
            requestsUsed: 375,
            nextRefreshTime: expiry.addingTimeInterval(3600),
            isUnlimited: false,
            updatedAt: expiry,
            bonusCreditsRemaining: 770,
            bonusCreditsTotal: 1000,
            bonusNextExpiration: expiry,
            bonusNextExpirationRemaining: 200).toUsageSnapshot()
        let entry = Self.entry(from: snapshot, shape: shape)
        let rows = WidgetUsageRow.rows(for: entry)
        let primary = try #require(rows.first { $0.id == "primary" })
        let secondary = try #require(rows.first { $0.id == "secondary" })

        #expect(primary.resetDescription == nil)
        #expect(primary.detail == nil)
        #expect(primary.resetsAt == snapshot.primary?.resetsAt)
        #expect(secondary.resetDescription == nil)
        #expect(secondary.detail == nil)
        #expect(WidgetLaneCopy.reset(
            resetsAt: secondary.resetsAt,
            resetDescription: secondary.resetDescription) == nil)
        #expect(snapshot.primary?.resetDescription?.contains("credits") == true)
        #expect(snapshot.secondary?.resetDescription?.contains("expires on") == true)
    }

    @Test(arguments: SnapshotShape.allCases)
    func `legacy and current snapshots keep the same Warp headline policy`(shape: SnapshotShape) throws {
        let original = Self.entry(used: 375, bonus: 100, bonusTotal: 1000, unlimited: false, shape: shape)
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.ProviderEntry.self, from: data)
        #expect((decoded.usageRows == nil) == (shape == .legacy))
        let plan = WidgetTilePlan.make(lanes: WidgetTileLane.lanes(for: decoded), maxSecondaryLanes: 5)
        #expect(plan.hero?.id == "primary")
        #expect(plan.hero?.remainingPercent == 75)
        #expect(plan.lanes.map(\.id) == ["secondary"])
    }

    @Test
    func `missing monthly window still headlines add-on credits`() {
        let entry = WidgetSnapshot.ProviderEntry(
            provider: .warp,
            updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            primary: nil,
            secondary: RateWindow(usedPercent: 23, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            tertiary: nil,
            creditsRemaining: nil,
            codeReviewRemainingPercent: nil,
            tokenUsage: nil,
            dailyUsage: [])
        let plan = WidgetTilePlan.make(lanes: WidgetTileLane.lanes(for: entry), maxSecondaryLanes: 5)
        #expect(plan.hero?.id == "secondary")
        #expect(plan.hero?.remainingPercent == 77)
    }

    @Test
    func `switcher includes Warp once it is widget selectable`() {
        let entry = Self.entry(used: 375, bonus: 770, bonusTotal: 1000, unlimited: false, shape: .usageRows)
        let snapshot = WidgetSnapshot(
            entries: [entry],
            enabledProviders: [.warp],
            generatedAt: entry.updatedAt)
        #expect(CodexBarSwitcherTimelineProvider.supportedProviders(from: snapshot) == [.warp])
    }

    @Test
    func `metric credits left stays unavailable for Warp quota windows`() {
        let entry = Self.entry(used: 375, bonus: 770, bonusTotal: 1000, unlimited: false, shape: .usageRows)
        #expect(CompactMetricFormatter.display(for: entry, metric: .credits).value == WidgetFormat.unavailable)
    }

    struct PublicationHeadline: Sendable {
        let used: Int
        let bonus: Int
        let headlineID: String
        let remaining: Double
    }

    @Test(arguments: [
        PublicationHeadline(used: 135, bonus: 100, headlineID: "primary", remaining: 91),
        PublicationHeadline(used: 1500, bonus: 770, headlineID: "secondary", remaining: 77),
    ])
    @MainActor
    func `published Warp snapshots keep lane IDs and monthly then add-on headlines`(
        fixture: PublicationHeadline) async throws
    {
        let publication = WidgetSnapshotFixture()
        let metadata = try #require(ProviderRegistry.shared.metadata[.warp])
        publication.store.settings.setProviderEnabled(provider: .warp, metadata: metadata, enabled: true)
        publication.store._setSnapshotForTesting(
            WarpUsageSnapshot(
                requestLimit: 1500,
                requestsUsed: fixture.used,
                nextRefreshTime: nil,
                isUnlimited: false,
                updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                bonusCreditsRemaining: fixture.bonus,
                bonusCreditsTotal: 1000).toUsageSnapshot(),
            provider: .warp)

        await publication.persist(reason: "warp-publication-headline-test")

        let snapshot = try #require(publication.snapshots.last)
        let entry = try #require(snapshot.entries.first { $0.provider == .warp })
        let plan = WidgetTilePlan.make(lanes: WidgetTileLane.lanes(for: entry), maxSecondaryLanes: 5)

        #expect(snapshot.enabledProviders.contains(.warp))
        #expect(entry.usageRows?.map(\.id) == ["primary", "secondary"])
        #expect(entry.usageRows?.map(\.title) == ["Credits", "Add-on credits"])
        #expect(plan.hero?.id == fixture.headlineID)
        #expect(abs((plan.hero?.remainingPercent ?? -1) - fixture.remaining) < 0.001)
        #expect(plan.hero?.title == (fixture.headlineID == "primary" ? "Credits" : "Add-on credits"))
        #expect(plan.lanes.map(\.id) == [fixture.headlineID == "primary" ? "secondary" : "primary"])
    }

    private static func entry(
        used: Int,
        bonus: Int,
        bonusTotal: Int,
        unlimited: Bool,
        shape: SnapshotShape) -> WidgetSnapshot.ProviderEntry
    {
        self.entry(
            from: WarpUsageSnapshot(
                requestLimit: 1500,
                requestsUsed: used,
                nextRefreshTime: nil,
                isUnlimited: unlimited,
                updatedAt: Date(timeIntervalSince1970: 1_800_000_000),
                bonusCreditsRemaining: bonus,
                bonusCreditsTotal: bonusTotal).toUsageSnapshot(),
            shape: shape)
    }

    private static func entry(
        from snapshot: UsageSnapshot,
        shape: SnapshotShape) -> WidgetSnapshot.ProviderEntry
    {
        let usageRows: [WidgetSnapshot.WidgetUsageRowSnapshot]? = switch shape {
        case .legacy:
            nil
        case .usageRows:
            [
                snapshot.primary.map {
                    WidgetSnapshot.WidgetUsageRowSnapshot(
                        id: "primary",
                        title: "Credits",
                        percentLeft: $0.remainingPercent)
                },
                snapshot.secondary.map {
                    WidgetSnapshot.WidgetUsageRowSnapshot(
                        id: "secondary",
                        title: "Add-on credits",
                        percentLeft: $0.remainingPercent)
                },
            ].compactMap(\.self)
        }
        return WidgetSnapshot.ProviderEntry(
            provider: .warp,
            updatedAt: snapshot.updatedAt,
            primary: snapshot.primary,
            secondary: snapshot.secondary,
            tertiary: nil,
            usageRows: usageRows,
            creditsRemaining: nil,
            codeReviewRemainingPercent: nil,
            tokenUsage: nil,
            dailyUsage: [])
    }
}
