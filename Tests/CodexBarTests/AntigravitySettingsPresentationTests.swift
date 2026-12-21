import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
@Suite(.serialized)
struct AntigravitySettingsPresentationTests {
    @Test
    func `Antigravity login uses only the configured executable and a literal login argument`() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("User's agy $HOME").path
        try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: "/usr/bin/true")
        let command = await AntigravityProviderImplementation.loginCommand(environment: ["ANTIGRAVITY_CLI_PATH": path])
        #expect(command == "'\(directory.path)/User'\\''s agy $HOME' login")
        #expect(await AntigravityProviderImplementation.loginCommand(environment: ["ANTIGRAVITY_CLI_PATH": ""]) == nil)
    }

    @Test(arguments: ["cli", "statusline", "offline"], [nil, "running"] as [String?])
    func `settings identify the successful usage source independently of process detection`(
        source: String,
        detectedVersion: String?) throws
    {
        try Self.withFixture { settings, store in
            store.lastSourceLabels[.antigravity] = source
            store.versions[.antigravity] = detectedVersion
            let pane = ProvidersPane(provider: .antigravity, settings: settings, store: store)

            #expect(pane.providerSubtitle(.antigravity).hasPrefix("\(source)\n"))
            #expect(ProviderDetailView<EmptyView>.versionText(provider: .antigravity, store: store) == nil)
            #expect(store.version(for: .antigravity) == detectedVersion)
        }
    }

    @Test(arguments: AntigravityUsageDataSource.allCases)
    func `settings use the selected source before any successful fetch`(source: AntigravityUsageDataSource) throws {
        try Self.withFixture { settings, store in
            settings.antigravityUsageDataSource = source
            let pane = ProvidersPane(provider: .antigravity, settings: settings, store: store)

            #expect(pane.providerSubtitle(.antigravity) == "\(source.rawValue)\n\(L("usage_not_fetched_yet"))")
            #expect(ProviderDetailView<EmptyView>.versionText(provider: .antigravity, store: store) == nil)
        }
    }

    @Test
    func `settings retain source and failure state after an unsuccessful refresh`() throws {
        try Self.withFixture { settings, store in
            store.lastSourceLabels[.antigravity] = "cli"
            store.errors[.antigravity] = "Synthetic quota refresh failed."
            let pane = ProvidersPane(provider: .antigravity, settings: settings, store: store)

            #expect(pane.providerSubtitle(.antigravity) == "cli\n\(L("last_fetch_failed"))")
            #expect(pane.providerErrorDisplay(.antigravity)?.full == "Synthetic quota refresh failed.")
            #expect(ProviderDetailView<EmptyView>.versionText(provider: .antigravity, store: store) == nil)
        }
    }

    @Test
    func `offline diagnostics remain visible without marking the successful fallback stale`() throws {
        try Self.withFixture { settings, store in
            store.lastSourceLabels[.antigravity] = "offline"
            store.snapshots[.antigravity] = Self.snapshot()
            store.diagnostics[.antigravity] = "Live Antigravity usage is unavailable; showing offline data."
            let pane = ProvidersPane(provider: .antigravity, settings: settings, store: store)

            #expect(pane.providerSubtitle(.antigravity).hasPrefix("offline\n"))
            #expect(!store.isStale(provider: .antigravity))
            #expect(!pane.providerSubtitle(.antigravity).contains(L("last_fetch_failed")))
            #expect(pane.providerErrorDisplay(.antigravity)?.full == store.diagnostic(for: .antigravity))
        }
    }

    @Test(arguments: [nil, "1.2.3"] as [String?])
    func `providers with version detection retain the shared version row`(detectedVersion: String?) throws {
        try Self.withFixture { _, store in
            store.versions[.codex] = detectedVersion
            #expect(ProviderDetailView<EmptyView>.versionText(provider: .codex, store: store) ==
                (detectedVersion ?? L("not detected")))
        }
    }

    private static func snapshot() -> UsageSnapshot {
        UsageSnapshot(primary: nil, secondary: nil, updatedAt: Date())
    }

    private static func withFixture(_ operation: (SettingsStore, UsageStore) throws -> Void) throws {
        try #require(SettingsStore.isRunningTests)
        let defaults = InMemoryUserDefaults()
        let settings = testSettingsStore(
            suiteName: "AntigravitySettingsPresentationTests",
            userDefaults: defaults,
            config: testConfigWithAllProvidersDisabled(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        defer {
            settings.configPersistTask?.cancel()
            settings.configFileWatcher?.stop()
        }
        settings.providerDetectionCompleted = true
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        try operation(settings, store)
        #expect(defaults.object(forKey: AppGroupSupport.migrationVersionKey) == nil)
        #expect(SettingsStore.sharedDefaults == nil)
    }
}
