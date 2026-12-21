import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct CodexMenuBarPinTests {
    private func account(
        _ id: String,
        workspace: String? = "personal",
        fingerprint: String? = "current",
        source: CodexActiveSource = .liveSystem)
        -> CodexVisibleAccount
    {
        let storedID: UUID? = if case let .managedAccount(id) = source {
            id
        } else { nil }
        return CodexVisibleAccount(
            id: id,
            email: "\(id)@example.org",
            workspaceAccountID: workspace,
            authFingerprint: fingerprint,
            storedAccountID: storedID,
            selectionSource: source,
            isActive: id == "a",
            isLive: source == .liveSystem,
            canReauthenticate: true,
            canRemove: false)
    }

    private func record(_ account: CodexVisibleAccount, used: Double, error: String? = nil)
        -> CodexAccountUsageSnapshot
    {
        let weekly = RateWindow(
            usedPercent: used, windowMinutes: 10080, resetsAt: Date().addingTimeInterval(3600), resetDescription: nil)
        return CodexAccountUsageSnapshot(
            account: account,
            snapshot: UsageSnapshot(primary: nil, secondary: weekly, updatedAt: Date()),
            error: error,
            sourceLabel: "oauth")
    }

    @Test
    func `two pins keep their weekly usage after reordering`() throws {
        let first = self.account("a")
        let second = self.account("b")
        let firstKey = try #require(CodexMenuBarPin.key(first))
        let secondKey = try #require(CodexMenuBarPin.key(second))
        let pins = CodexMenuBarPin.adding(secondKey, to: CodexMenuBarPin.adding(firstKey, to: []))
        let accounts = CodexMenuBarPin.uniqueAccounts([second, first.withCustomName("Renamed")])
        let rows = [self.record(second, used: 31), self.record(first, used: 72)]
        let values = pins.map { $0.reading(account: accounts[$0.owner], records: rows)?.secondary?.usedPercent }
        #expect(values == [72, 31])
        #expect(pins.map(\.number) == [1, 2])
        #expect(pins[0].id != pins[1].id)
    }

    @Test
    func `pins reject missing ambiguous and failed account readings`() throws {
        let account = self.account("a")
        let key = try #require(CodexMenuBarPin.key(account))
        let pin = try #require(CodexMenuBarPin.adding(key, to: []).first)
        let old = self.record(account, used: 12)
        #expect(pin.reading(account: nil, records: [old]) == nil)
        #expect(pin.reading(account: self.account("a", workspace: "work"), records: [old]) == nil)
        #expect(pin.reading(account: account, records: [self.record(self.account("b"), used: 31)]) == nil)
        #expect(pin.reading(account: account, records: [self.record(account, used: 15, error: "expired")]) == nil)
        #expect(pin.reading(account: account, records: [old, old]) == nil)
        #expect(CodexMenuBarPin.uniqueAccounts([account, account]).isEmpty)
        #expect(CodexMenuBarPin.key(self.account("a", workspace: nil)) == nil)
    }

    @Test
    func `managed OAuth rotation preserves usage but changing the source invalidates it`() throws {
        let source = CodexActiveSource.managedAccount(id: UUID())
        let saved = self.account("a", source: source)
        let key = try #require(CodexMenuBarPin.key(saved))
        let pin = try #require(CodexMenuBarPin.adding(key, to: []).first)
        let fresh = self.record(self.account("a", fingerprint: "rotated", source: source), used: 12)
        #expect(pin.reading(account: saved, records: [fresh])?.secondary?.usedPercent == 12)
        #expect(pin.reading(account: self.account("a"), records: [fresh]) == nil)
    }

    @Test
    func `a saved reading cannot outlive missing managed auth or cross account identities`() throws {
        let source = CodexActiveSource.managedAccount(id: UUID())
        let account = self.account("a", source: source)
        let key = try #require(CodexMenuBarPin.key(account))
        let pin = try #require(CodexMenuBarPin.adding(key, to: []).first)
        let old = self.record(account, used: 72)
        let missing = self.account("a", fingerprint: nil, source: source)
        #expect(pin.reading(account: missing, records: [old]) == nil)
        let other = ProviderIdentitySnapshot(
            providerID: .codex, accountEmail: "b@example.org", accountOrganization: nil, loginMethod: nil)
        let mismatch = CodexAccountUsageSnapshot(
            account: account, snapshot: old.snapshot?.withIdentity(other), error: nil, sourceLabel: "oauth")
        #expect(pin.reading(account: account, records: [mismatch]) == nil)
    }

    @Test
    func `a weekly percentage expires at its reset time`() {
        let now = Date()
        let weekly = MenuBarLayoutRenderWindow(RateWindow(
            usedPercent: 100, windowMinutes: 10080, resetsAt: now, resetDescription: nil))
        #expect(CodexMenuBarPin.currentWindow(weekly, now: now.addingTimeInterval(-1))?.usedPercent == 100)
        #expect(CodexMenuBarPin.currentWindow(weekly, now: now) == nil)
        #expect(CodexMenuBarPin.currentWindow(weekly, now: now.addingTimeInterval(1)) == nil)
    }

    @Test
    func `pin display ignores publication timestamps and expires without another fetch`() {
        let now = Date()
        let reset = now.addingTimeInterval(60)
        let options = MenuBarLayoutRendererTests().options(now: .distantPast)
        func display(at time: Date) -> CodexMenuBarPin.Display {
            let weekly = RateWindow(usedPercent: 31, windowMinutes: 10080, resetsAt: reset, resetDescription: nil)
            let snapshot = UsageSnapshot(primary: nil, secondary: weekly, updatedAt: time)
            return CodexMenuBarPin.Display(
                snapshot: snapshot, title: "Account 2", options: options, gap: .regular, now: time)
        }
        let first = display(at: now)
        #expect(first.nextReset == reset)
        #expect(first == display(at: now.addingTimeInterval(10)))
        #expect(first != display(at: reset))
        #expect(display(at: reset).weekly == nil)
        #expect(display(at: reset).nextReset == nil)
    }

    @Test
    func `stacked rows and widgets keep the same six accounts as the refresh batch`() throws {
        let settings = testSettingsStore(suiteName: UUID().uuidString, userDefaults: InMemoryUserDefaults())
        settings.codexUsageDataSource = .oauth
        settings.mergeIcons = false
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let accounts = (0...6).map { self.account(String($0)) }
        let active = accounts[0].id
        let initial = store.limitedCodexVisibleAccounts(accounts, activeVisibleAccountID: active)
        let omitted = try #require(accounts.first { !initial.contains($0) })
        try settings.setCodexMenuBarPin(#require(CodexMenuBarPin.key(omitted)), enabled: true)
        let refreshed = store.limitedCodexVisibleAccounts(
            accounts, activeVisibleAccountID: active, pinnedIDs: store.pinnedCodexAccountIDs(in: accounts))
        let displayed = store.limitedCodexVisibleAccounts(accounts, activeVisibleAccountID: active)
        #expect(displayed == refreshed)
        #expect(displayed.count == 6)
        #expect(displayed.contains(omitted))
        #expect(displayed.contains(accounts[0]))
        #expect(store.limitedCodexVisibleAccounts(accounts, activeVisibleAccountID: active, pinnedIDs: []) == initial)
    }

    @Test
    func `local preferences are bounded and contain no display names`() throws {
        let defaults = InMemoryUserDefaults()
        let keys = (0...4).compactMap { CodexMenuBarPin.key(self.account(String($0))) }
        var pins = keys.reduce([CodexMenuBarPin]()) { CodexMenuBarPin.adding($1, to: $0) }
        #expect(pins.count == 4)
        let removed = pins.remove(at: 1)
        #expect(CodexMenuBarPin.adding(pins[0].owner, to: pins) == pins)
        pins = CodexMenuBarPin.adding(keys[4], to: pins)
        #expect(pins.last?.number == removed.number)
        #expect(pins.last?.id != removed.id)
        let data = try JSONEncoder().encode(pins)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("example.org"))
        defaults.set(data, forKey: CodexMenuBarPin.defaultsKey)
        #expect(CodexMenuBarPin.load(from: defaults) == pins)
        try defaults.set(JSONEncoder().encode([pins[0], pins[0]]), forKey: CodexMenuBarPin.defaultsKey)
        #expect(CodexMenuBarPin.load(from: defaults).isEmpty)
    }
}
