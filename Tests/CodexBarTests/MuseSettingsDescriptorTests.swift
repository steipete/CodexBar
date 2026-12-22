import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

extension ProviderSettingsDescriptorTests {
    @Test
    func `Muse readings without email neither inherit nor change another account history`() async throws {
        let fixture = try self.makeSettingsFixture(suite: "Muse-history")
        fixture.settings.historicalTrackingEnabled = true
        let store = fixture.store
        let usage = try MuseCLIUsage.parse(Data(#"{"schemaVersion":1,"allowance":{"window":{"usedPercent":41}}}"#.utf8))
        let prior = try MuseCLIUsage.parse(Data(
            #"{"schemaVersion":1,"allowance":{"window":{"usedPercent":41,"resetsAtMs":2000000000000}}}"#.utf8))
        let identified = prior.withIdentity(.init(
            providerID: .muse, accountEmail: "one@example.test", accountOrganization: nil, loginMethod: "Pro"))
        #expect(usage.backfillingResetTimes(from: identified, now: Date(timeIntervalSince1970: 1_999_999_000))
            .primary?.resetsAt == nil)
        let legacy = planSeries(
            name: .session,
            windowMinutes: 300,
            entries: [planEntry(at: usage.updatedAt.addingTimeInterval(-7200), usedPercent: 99)])
        store.planUtilizationHistory[.muse] = PlanUtilizationHistoryBuckets(unscoped: [legacy])
        store.snapshots[.muse] = identified
        #expect(store.planUtilizationHistory(for: .muse).isEmpty)
        await store.recordPlanUtilizationHistorySample(provider: .muse, snapshot: identified)
        #expect(!store.planUtilizationHistory(for: .muse).isEmpty)
        let previous = store.planUtilizationHistory[.muse]
        #expect(previous?.unscoped == [legacy])
        store.snapshots[.muse] = usage
        await store.recordPlanUtilizationHistorySample(
            provider: .muse, snapshot: usage, now: usage.updatedAt.addingTimeInterval(7200))
        #expect(store.planUtilizationHistorySelection(for: .muse).histories.isEmpty)
        #expect(store.planUtilizationHistory[.muse] == previous)
    }

    @Test
    func `Muse defaults to Auto and displays the actual refresh source`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-muse-source")
        let implementation = MuseProviderImplementation()
        let context = try ProviderPresentationContext(
            provider: .muse,
            settings: fixture.settings,
            store: fixture.store,
            metadata: #require(ProviderDefaults.metadata[.muse]))
        #expect(ProviderRegistry.resolvedSourceMode(provider: .muse, settings: fixture.settings, account: nil) == .auto)
        for mode in [ProviderSourceMode.cli, .oauth] {
            fixture.settings.updateProviderConfig(provider: .muse) { $0.source = mode }
            #expect(ProviderRegistry
                .resolvedSourceMode(provider: .muse, settings: fixture.settings, account: nil) == mode)
        }
        let presentation = implementation.presentation(context: context)
        for label in ["cli", "oauth", "oauth+web"] {
            fixture.store.lastSourceLabels[.muse] = label
            #expect(presentation.detailLine(context) == label)
        }
    }

    @Test
    func `Muse browser team quota is opt in and the chosen team reaches the snapshot`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-muse")
        let implementation = MuseProviderImplementation()
        let context = fixture.settingsContext(provider: .muse)
        let picker = try #require(implementation.settingsPickers(context: context).first)
        let team = try #require(implementation.settingsPickers(context: context).first { $0.id == "muse-web-team-id" })
        let snapshotContext = ProviderSettingsSnapshotContext(settings: fixture.settings, tokenOverride: nil)
        #expect(picker.binding.wrappedValue == "off")
        #expect(team.isVisible?() == false)
        let defaults = try ProviderSettingsSnapshot(
            contributions: [#require(implementation.settingsSnapshot(context: snapshotContext))])
        #expect(defaults[MuseProviderSettingsKey.self]?.cookieSource == .off)
        #expect(defaults[MuseProviderSettingsKey.self]?.webTeamID == nil)
        picker.binding.wrappedValue = "auto"
        team.binding.wrappedValue = " 424242424242 "
        #expect(team.isVisible?() == true)
        #expect(fixture.settings.providerConfig(for: .muse)?.workspaceID == "424242424242")
        let chosen = try ProviderSettingsSnapshot(
            contributions: [#require(implementation.settingsSnapshot(context: snapshotContext))])
        #expect(chosen[MuseProviderSettingsKey.self]?.cookieSource == .auto)
        #expect(chosen[MuseProviderSettingsKey.self]?.webTeamID == "424242424242")
    }

    @Test
    func `Muse team picker never chooses the first visible team`() throws {
        let fixture = try self.makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-muse-teams")
        fixture.settings.museCookieSource = .auto
        fixture.store.snapshots[.muse] = try UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [.init(title: "Browser teams", rows: [
                .init(label: "Status", value: "Choose a browser team"),
                .init(label: "Alpha", value: "11"),
                .init(label: "Beta", value: "22"),
            ])],
            updatedAt: Date())
        let implementation = MuseProviderImplementation()
        let context = fixture.settingsContext(provider: .muse)
        let picker = try #require(implementation.settingsPickers(context: context)
            .first { $0.id == "muse-web-team-id" })
        #expect(picker.options.map(\.id) == ["", "11", "22"])
        #expect(picker.options.last?.title == "Beta (22)")
        #expect(picker.binding.wrappedValue.isEmpty)
        picker.binding.wrappedValue = "22"
        #expect(fixture.settings.museWebTeamID == "22")
        fixture.store.snapshots[.muse] = nil
        let unavailable = try #require(implementation.settingsPickers(context: context)
            .first { $0.id == "muse-web-team-id" })
        #expect(unavailable.binding.wrappedValue == "22")
        #expect(unavailable.options.map(\.id) == ["", "22"])
        #expect(unavailable.options.last?.title.contains("unavailable") == true)
    }
}
