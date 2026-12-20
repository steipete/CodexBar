import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
struct CodexMenuBarPinTests {
    private func account(_ id: String, workspace: String? = "personal", fingerprint: String = "current")
        -> CodexVisibleAccount
    {
        CodexVisibleAccount(
            id: id,
            email: "\(id)@example.org",
            workspaceAccountID: workspace,
            authFingerprint: fingerprint,
            storedAccountID: nil,
            selectionSource: .liveSystem,
            isActive: id == "a",
            isLive: true,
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
    func twoPinsKeepTheirWeeklyUsageAfterReordering() throws {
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
    func neverUsesAnotherAccountOrAnExpiredReading() throws {
        let account = self.account("a")
        let key = try #require(CodexMenuBarPin.key(account))
        let pin = try #require(CodexMenuBarPin.adding(key, to: []).first)
        let old = self.record(account, used: 12)
        #expect(pin.reading(account: nil, records: [old]) == nil)
        #expect(pin.reading(account: self.account("a", workspace: "work"), records: [old]) == nil)
        #expect(pin.reading(account: self.account("a", fingerprint: "rotated"), records: [old]) == nil)
        #expect(pin.reading(account: account, records: [self.record(self.account("b"), used: 31)]) == nil)
        #expect(pin.reading(account: account, records: [self.record(account, used: 15, error: "expired")]) == nil)
        #expect(pin.reading(account: account, records: [old, old]) == nil)
        #expect(CodexMenuBarPin.uniqueAccounts([account, account]).isEmpty)
        #expect(CodexMenuBarPin.key(self.account("a", workspace: nil)) == nil)
    }

    @Test
    func localPreferencesAreBoundedAndContainNoDisplayNames() throws {
        let suite = "CodexMenuBarPinTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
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
