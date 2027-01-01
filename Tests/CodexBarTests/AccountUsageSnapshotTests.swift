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
        #expect(codex.accounts.last?.cachedAt != nil)
        #expect(codex.accounts.last?.remaining == nil)
        #expect(codex.summary(for: .weekly, at: self.now).average == 80)
        #expect(codex.summary(for: .gemini, at: self.now).average == nil)
        #expect(codex.displaying(.weekly, at: self.now).accounts.map(\.remaining) == [80, nil, nil, nil])
        let antigravity = snapshot.groups[1]
        #expect(antigravity.summary(for: .gemini, at: self.now).average == 12.5)
        #expect(antigravity.displaying(.claude, at: self.now).accounts.first?.remaining == 50)
    }

    @Test
    func `Expired and invalid quota readings do not enter summaries`() throws {
        let input = self.fixture.replacingOccurrences(of: "70", with: "101")
        let snapshot = try #require(AccountUsageSnapshot.decode(Data(input.utf8), now: self.now))
        let later = self.now.addingTimeInterval(10)
        #expect(snapshot.groups[0].summary(for: .session, at: later).average == nil)
        #expect(snapshot.groups[0].displaying(.session, at: later).accounts.allSatisfy { $0.remaining == nil })
        #expect(!snapshot.isStale(at: later))
        #expect(snapshot.isStale(at: self.now.addingTimeInterval(901)))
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
