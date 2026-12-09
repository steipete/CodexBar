import CodexBarCore
import Testing
@testable import CodexBar

@MainActor
struct MenuDescriptorVisibleSectionsTests {
    @Test
    func `usage and identity never add visible action sections`() {
        let settings = testSettingsStore(
            suiteName: "MenuDescriptorVisibleSectionsTests",
            userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        store._setSnapshotForTesting(UsageSnapshot(
            primary: RateWindow(usedPercent: 25, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: .distantPast,
            identity: ProviderIdentitySnapshot(
                providerID: .synthetic,
                accountEmail: "fixture@example.com",
                accountOrganization: nil,
                loginMethod: "Fixture")), provider: .synthetic)

        let descriptor = MenuDescriptor.build(
            provider: .synthetic,
            store: store,
            settings: settings,
            account: AccountInfo(email: nil, plan: nil),
            updateReady: false,
            versionText: "",
            includeContextualActions: false,
            pluginDashboardAvailable: true)
        // This is the section filter used by addActionableSections, including width measurement.
        let visible = descriptor.sections.filter { $0.entries.contains(where: \.isActionable) }
        let actions = visible.flatMap(\.entries).compactMap { entry -> MenuDescriptor.MenuAction? in
            guard case let .action(_, action) = entry else { return nil }
            return action
        }
        #expect(visible.count == 2)
        #expect(actions == [.dashboard, .refresh, .settings, .about, .quit])
    }
}
