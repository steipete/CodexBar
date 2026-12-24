import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct WorkBuddyAppSettingsTests {
    @Test
    func `maintaining saved WorkBuddy sessions preserves Off`() throws {
        let settings = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: #function).settings
        settings.addTokenAccount(provider: .workbuddy, label: "Team", token: "session=team")
        let account = try #require(settings.selectedTokenAccount(for: .workbuddy))
        settings.setCookieSource(.off, provider: .workbuddy)
        settings.updateTokenAccount(provider: .workbuddy, accountID: account.id, label: "Work")
        #expect(settings.providerConfig(for: .workbuddy)?.cookieSource == .off)
        settings.addTokenAccount(provider: .workbuddy, label: "Other", token: "session=other")
        settings.setActiveTokenAccountIndex(0, for: .workbuddy)
        #expect(settings.providerConfig(for: .workbuddy)?.cookieSource == .off)
    }

    @Test
    func `saved WorkBuddy sessions isolate credentials and results while sharing one user agent`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: #function)
        let settings = fixture.settings
        let store = fixture.store
        let descriptor = try #require(ProvidersPane(settings: settings, store: store)
            .tokenAccountDescriptor(for: .workbuddy))
        settings.setCookieSource(.manual, provider: .workbuddy)
        #expect(descriptor.isVisible?() == true)
        settings.updateProviderConfig(provider: .workbuddy) {
            $0.workBuddyUserAgent = "Fixture Browser"
            $0.cookieHeader = "session=other"
        }
        for label in ["First", "Second"] {
            settings.addTokenAccount(provider: .workbuddy, label: label, token: "session=\(label)")
        }
        let cli = try TokenAccountCLIContext(
            selection: .init(label: nil, index: nil, allAccounts: true),
            config: settings.configSnapshot,
            verbose: false,
            baseEnvironment: [:])
        let accounts = try cli.resolvedAccounts(for: .workbuddy)
        #expect(accounts.map(\.label) == ["First", "Second"])
        for account in accounts {
            let app = ProviderRegistry.makeSettingsSnapshot(
                provider: .workbuddy, settings: settings, tokenOverride: .init(provider: .workbuddy, account: account))
            for snapshot in [app, cli.settingsSnapshot(for: .workbuddy, account: account)] {
                #expect(snapshot?.workbuddy?.cookies.manualCookieHeader == account.token)
                #expect(snapshot?.workbuddy?.manualUserAgent == "Fixture Browser")
            }
        }
        let first = try #require(accounts.first)
        let second = try #require(accounts.last)
        let usage = UsageSnapshot(
            primary: .init(usedPercent: 30, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
            secondary: nil,
            updatedAt: .now)
        store.cacheTokenAccountSnapshot(provider: .workbuddy, account: first, snapshot: usage, sourceLabel: "web")
        store.accountSnapshots[.workbuddy, default: []].append(.init(
            account: second,
            snapshot: nil,
            error: "Expired",
            sourceLabel: nil,
            cacheKey: store.tokenAccountSnapshotCacheKey(provider: .workbuddy, account: second)))
        settings.setActiveTokenAccountIndex(1, for: .workbuddy)
        store.activateCachedTokenAccountSnapshot(provider: .workbuddy, accountID: second.id)
        #expect(store.snapshots[.workbuddy] == nil)
        #expect(store.errors[.workbuddy] == "Expired")
        settings.setActiveTokenAccountIndex(0, for: .workbuddy)
        store.activateCachedTokenAccountSnapshot(provider: .workbuddy, accountID: first.id)
        #expect(store.snapshots[.workbuddy]?.primary?.usedPercent == 30)
        #expect(store.errors[.workbuddy] == nil)
        settings.setCookieSource(.auto, provider: .workbuddy)
        #expect(store.tokenAccounts(for: .workbuddy).isEmpty)
        settings.setCookieSource(.off, provider: .workbuddy)
        let off = ProviderRegistry.makeSettingsSnapshot(provider: .workbuddy, settings: settings, tokenOverride: nil)
        #expect(off.workbuddy?.cookies.cookieSource == .off)
    }

    @Test
    func `WorkBuddy user agent is visible only for manual cookies and stays in its config`() throws {
        let fixture = try ProviderSettingsDescriptorTests()
            .makeSettingsFixture(suite: "ProviderSettingsDescriptorTests-workbuddy-user-agent")
        let implementation = try #require(ProviderCatalog.implementation(for: .workbuddy))
        let context = fixture.settingsContext(provider: .workbuddy)
        let picker = try #require(implementation.settingsPickers(context: context).first)
        let field = try #require(implementation.settingsFields(context: context)
            .first { $0.id == "workbuddy-user-agent" })
        picker.binding.wrappedValue = "auto"
        #expect(field.isVisible?() == false)
        picker.binding.wrappedValue = "manual"
        #expect(field.isVisible?() == true)
        #expect(field.kind == .plain)
        field.binding.wrappedValue = "Mozilla/5.0 Edge fixture"
        #expect(fixture.settings.providerConfig(for: .workbuddy)?.workBuddyUserAgent == "Mozilla/5.0 Edge fixture")
        #expect(fixture.settings.providerConfig(for: .cursor)?.workBuddyUserAgent == nil)
        let contribution = try #require(implementation.settingsSnapshot(context: .init(
            settings: fixture.settings, tokenOverride: nil)))
        let snapshot = ProviderSettingsSnapshot(contributions: [contribution])
        #expect(snapshot.workbuddy?.manualUserAgent == "Mozilla/5.0 Edge fixture")
        #expect(snapshot.workbuddy?.cookies.cookieSource == .manual)
        field.binding.wrappedValue = ""
        #expect(fixture.settings.providerConfig(for: .workbuddy)?.workBuddyUserAgent == nil)
        picker.binding.wrappedValue = "off"
        #expect(field.isVisible?() == false)
    }
}
