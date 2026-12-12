import Foundation
import Testing
@testable import CodexBarCore

/// The retained-usage cache gained a provenance field, and CodexBar upgrades in
/// place over an existing file. These cover both directions of that change: a
/// payload written by an older build must still load, and the new field must
/// survive the round-trip rather than being laundered back into live data.
struct ClaudeSwapRetainedCacheCompatibilityTests {
    /// `JSONDecoder` defaults to `.deferredToDate`, so the fixture below stores
    /// this instant as seconds since the 2001 reference date, not since 1970.
    private let updatedAt = Date(timeIntervalSinceReferenceDate: 803_851_200)

    /// Exactly the shape an older build wrote: no `usesLastKnownUsage` key.
    private var legacyPayload: Data {
        Data("""
        [{
          "opaqueID": "1",
          "accountFingerprint": "abc123",
          "primary": {"usedPercent": 42, "resetsAt": null},
          "updatedAt": 803851200
        }]
        """.utf8)
    }

    @Test
    func `a cache written before the provenance field still loads`() throws {
        let account = try #require(ClaudeSwapRetainedUsageStore.decode(self.legacyPayload).first)

        #expect(account.id.opaqueID == "1")
        #expect(account.snapshot?.primary?.usedPercent == 42)
        #expect(account.snapshot?.updatedAt == self.updatedAt)
        #expect(account.usesLastKnownUsage == false)
    }

    @Test(arguments: [false, true])
    func `disk round trip preserves provenance without changing legacy live records`(lastKnown: Bool) throws {
        let data = try #require(ClaudeSwapRetainedUsageStore.encode([self.account(usesLastKnownUsage: lastKnown)]))
        let decoded = try #require(ClaudeSwapRetainedUsageStore.decode(data).first)

        #expect(decoded.usesLastKnownUsage == lastKnown)
        if lastKnown {
            #expect(decoded.snapshot?.primary?.usedPercent == 71)
        } else {
            let text = try #require(String(data: data, encoding: .utf8))
            #expect(!text.contains("usesLastKnownUsage"))
        }
    }

    private func account(usesLastKnownUsage: Bool) -> ProviderAccountUsageSnapshot {
        ProviderAccountUsageSnapshot(
            id: ProviderAccountIdentity(
                source: ClaudeSwapAccountProjection.sourceName,
                opaqueID: "1"),
            provider: .claude,
            displayLabel: "a@b.c",
            accountEmail: "a@b.c",
            isActive: false,
            usesLastKnownUsage: usesLastKnownUsage,
            snapshot: UsageSnapshot(
                primary: RateWindow(usedPercent: 71, windowMinutes: nil, resetsAt: nil, resetDescription: nil),
                secondary: nil,
                updatedAt: self.updatedAt,
                identity: nil),
            error: nil,
            sourceLabel: ClaudeSwapAccountProjection.sourceLabel)
    }
}
