import CodexBarCore
import Testing
@testable import CodexBar

@MainActor
struct MenuDescriptorUpdateAndVersionTests {
    @Test(arguments: [false, true], [false, true])
    func `update availability and readiness select exactly one action`(available: Bool, ready: Bool) {
        let descriptor = self.descriptor(available: available, ready: ready, version: "1.2.3")
        let actions = descriptor.sections.flatMap(\.entries).compactMap { entry -> MenuDescriptor.MenuAction? in
            guard case let .action(_, action) = entry else { return nil }
            return action
        }

        #expect(actions.contains(.installUpdate) == ready)
        #expect(actions.contains(.checkForUpdates) == (available && !ready))
        #expect(actions.contains(.refresh))
        #expect(actions.contains(.settings))
        #expect(actions.contains(.about))
        #expect(actions.contains(.quit))
    }

    @Test(arguments: ["", "1.2.3", "1.2.3beta4"])
    func `about label includes only a known short version`(version: String) {
        let descriptor = self.descriptor(available: false, ready: false, version: version)
        let labels = descriptor.sections.flatMap(\.entries).compactMap { entry -> String? in
            guard case let .action(label, .about) = entry else { return nil }
            return label
        }

        #expect(labels == [L("About CodexBar") + (version.isEmpty ? "" : " (v\(version))")])
    }

    @Test
    func `update actions have distinct menu symbols`() {
        #expect(MenuDescriptor.MenuAction.checkForUpdates.systemImageName == "arrow.triangle.2.circlepath.circle")
        #expect(MenuDescriptor.MenuAction.installUpdate.systemImageName == "arrow.down.circle")
    }

    @Test(arguments: [false, true])
    func `plugin dashboard action requires an approved destination`(approved: Bool) {
        let descriptor = self.descriptor(
            available: false, ready: false, version: "", pluginDashboardAvailable: approved)
        let dashboards = descriptor.sections.flatMap(\.entries).filter { entry in
            guard case .action(_, .dashboard) = entry else { return false }
            return true
        }
        #expect(dashboards.count == (approved ? 1 : 0))
    }

    private func descriptor(
        available: Bool,
        ready: Bool,
        version: String,
        pluginDashboardAvailable: Bool = false) -> MenuDescriptor
    {
        let settings = testSettingsStore(
            suiteName: "MenuDescriptorUpdateAndVersionTests",
            userDefaults: InMemoryUserDefaults(),
            config: testConfigWithAllProvidersDisabled())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            environmentBase: [:])
        return MenuDescriptor.build(
            provider: nil,
            store: store,
            account: AccountInfo(email: nil, plan: nil),
            updateReady: ready,
            canCheckForUpdates: available,
            versionText: version,
            includeContextualActions: false,
            pluginDashboardAvailable: pluginDashboardAvailable)
    }
}
