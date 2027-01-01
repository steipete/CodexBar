import Foundation
import Testing
@testable import CodexBar

struct AccountUsageSnapshotTests {
    private let now = Date(timeIntervalSince1970: 1000)
    private let fixture = """
    {"version":1,"updatedAt":990,"groups":[
      {"provider":"codex","accounts":[
        {"id":"a","label":"A","state":"ready","windows":[
          {"title":"Session","remaining":0,"resetAt":1010},{"title":"Weekly","remaining":80}]},
        {"id":"b","label":"B","state":"ready","windows":[{"title":"Session","remaining":70}]},
        {"id":"c","label":"C","state":"disabled","windows":[]},
        {"id":"d","label":"D","state":"signIn","cachedAt":900,"windows":[{"title":"Session","remaining":99}]}
      ]},
      {"provider":"antigravity","accounts":[
        {"id":"e","label":"E","state":"ready","windows":[
          {"title":"Gemini","remaining":12.5},{"title":"Claude","remaining":50}]}
      ]}
    ]}
    """

    @Test
    func `Overview includes every account and averages only known readings`() throws {
        let snapshot = try #require(AccountUsageSnapshot.decode(Data(self.fixture.utf8), now: self.now))
        let codex = snapshot.groups[0]
        let session = codex.summary(for: .session, at: self.now)
        #expect(session.coverage == "2/4")
        #expect(session.average == 35)
        #expect(codex.accounts[0].reading(for: .session, at: self.now) == 0)
        #expect(codex.accounts[0].reading(for: .weekly, at: self.now) == 80)
        #expect(codex.accounts[1].reading(for: .weekly, at: self.now) == nil)
        #expect(codex.accounts.last?.cachedAt != nil)
        #expect(codex.accounts.last?.reading(for: .session, at: self.now) == nil)
        #expect(codex.summary(for: .weekly, at: self.now).average == 80)
        #expect(codex.summary(for: .gemini, at: self.now).average == nil)
        #expect(codex.accounts.map { $0.reading(for: .weekly, at: self.now) } == [80, nil, nil, nil])
        let antigravity = snapshot.groups[1]
        #expect(antigravity.summary(for: .gemini, at: self.now).average == 12.5)
        #expect(antigravity.accounts.first?.reading(for: .claude, at: self.now) == 50)
    }

    @Test
    func `Expired and invalid quota readings do not enter summaries`() throws {
        let input = self.fixture.replacingOccurrences(of: "70", with: "101")
        let snapshot = try #require(AccountUsageSnapshot.decode(Data(input.utf8), now: self.now))
        let later = self.now.addingTimeInterval(10)
        #expect(snapshot.groups[0].summary(for: .session, at: later).average == nil)
        #expect(snapshot.groups[0].accounts.allSatisfy { $0.reading(for: .session, at: later) == nil })
        #expect(!snapshot.isStale(at: later))
        #expect(snapshot.isStale(at: self.now.addingTimeInterval(901)))
    }

    @Test
    func `Only a current exhausted week blocks the session in rows and averages`() throws {
        let input = self.fixture
            .replacingOccurrences(of: "remaining\":0,", with: "remaining\":93,")
            .replacingOccurrences(of: "remaining\":80", with: "remaining\":0,\"resetAt\":1005")
            .replacingOccurrences(of: "remaining\":12.5", with: "remaining\":0")
        let snapshot = try #require(AccountUsageSnapshot.decode(Data(input.utf8), now: self.now))
        let codex = snapshot.groups[0]
        #expect(codex.accounts[0].reading(for: .session, at: self.now) == 0)
        #expect(codex.summary(for: .session, at: self.now).average == 35)
        let reset = self.now.addingTimeInterval(5)
        #expect(codex.accounts[0].reading(for: .session, at: reset) == 93)
        #expect(codex.summary(for: .weekly, at: reset).average == nil)
        #expect(snapshot.groups[1].accounts[0].reading(for: .claude, at: self.now) == 50)
    }

    @Test
    func `All 31 accounts fit together and include sign in and disabled rows`() {
        let rows = (0..<31).map { index in
            let state: AccountUsageRow.State = index < 16 ? .ready : (index < 30 ? .signIn : .disabled)
            let window = AccountUsageWindow(metric: .weekly, remaining: 0, resetAt: self.now.addingTimeInterval(1))
            return AccountUsageRow(
                id: String(index), label: "Account", state: state, windows: state == .ready ? [window] : [])
        }
        let group = AccountUsageGroup(provider: .codex, accounts: rows)
        #expect(group.isValid)
        #expect(group.statusCounts(at: self.now).map(\.count) == [16, 14, 1])
        #expect(group.statusCounts(at: self.now.addingTimeInterval(1)).last?.state == .unavailable)
        #expect(group.summary(for: .session, at: self.now).average == nil)
        let layout = AccountUsageListLayout(count: rows.count, screenHeight: 1030)
        #expect(layout.height >= CGFloat(rows.count) * layout.rowHeight + 60)
        #expect(layout.height <= 670)
        let small = AccountUsageListLayout(count: 500, screenHeight: 720)
        #expect(small.height <= 360)
        #expect(small.rowHeight >= 19)
    }

    @Test
    func `Malformed exports and mixed provider windows fail closed`() {
        for (original, replacement) in [
            ("Session", "Gemini"), ("\"b\"", "\"a\""), ("disabled", "ready"),
            ("990", "2020"), ("antigravity", "unknown"), ("version\":1", "version\":2"),
        ] {
            let input = self.fixture.replacingOccurrences(of: original, with: replacement)
            #expect(AccountUsageSnapshot.decode(Data(input.utf8), now: self.now) == nil)
        }
        #expect(AccountUsageSnapshot.decode(Data(), now: self.now) == nil)
        #expect(AccountUsageSnapshot.decode(Data(repeating: 32, count: 524_289), now: self.now) == nil)
    }
}
