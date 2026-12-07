#if canImport(JavaScriptCore)
import Foundation
import Testing
@testable import CodexBarCore

struct UserProviderPluginTimeZoneTests {
    @Test
    func `a local calendar community plugin receives the configured bucket time zone`() async throws {
        let fixture = try UserProviderPluginTests.Fixture()
        defer { fixture.remove() }
        _ = try fixture.write(name: "local-meter.js", source: """
        defineProvider({
          id: "local-meter",
          name: "Local Meter",
          endpoints: ["https://local.example"],
          settings: [],
          async fetchUsage(ctx) {
            return {
              identity: { loginMethod: ctx.env.timeZone },
              costUsage: {
                currency: "USD", historyDays: 1, calendar: "local", windowEnd: "2026-07-17",
                entries: [{ date: "2026-07-17", inputTokens: 6, outputTokens: 4, requests: 1, cost: 2 }],
              },
            };
          },
        });
        """)
        let plugin = try #require(UserProviderPluginRegistry.refresh(
            loader: fixture.loader(transport: UserProviderPluginTests.RecordingTransport(responseJSON: "{}"))).first?
            .plugin)
        try fixture.approvals.record(plugin.approvalBinding(settings: [:]))
        // 2026-07-16T12:00Z is already 2026-07-17 in Kiritimati (UTC+14) but still 07-16 in most other zones.
        let now = Date(timeIntervalSince1970: 1_784_203_200)
        let zone = try #require(TimeZone(identifier: "Pacific/Kiritimati"))

        let snapshot = try await plugin.fetchUsage(
            settings: [:],
            secrets: [:],
            approvalStore: fixture.approvals,
            now: now,
            timeZone: zone)

        let cost = try #require(snapshot.costUsage)
        #expect(snapshot.identity?.loginMethod == "Pacific/Kiritimati")
        #expect(cost.bucketTimeZone?.identifier == "Pacific/Kiritimati")
        #expect(cost.sessionTokens == 10)
        #expect(cost.sessionCostUSD == 2)
        #expect(cost.updatedAt == now)
    }
}
#endif
