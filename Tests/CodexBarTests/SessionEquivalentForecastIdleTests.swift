import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
extension SessionEquivalentForecastTests {
    @Test
    func `exhausted weekly quota skips idle history scans until it recovers`() {
        let store = UsageStorePlanUtilizationTests.makeStore()
        let fixture = Self.historyFixture(burns: [4, 8, 6, 10])
        store.planUtilizationHistory[.claude] = PlanUtilizationHistoryBuckets(unscoped: fixture.histories)
        let start = fixture.currentSessionReset.addingTimeInterval(-3600)
        let session = paceWindow(0, minutes: 300, resetsAt: nil)
        let reset = start.addingTimeInterval(2 * 24 * 3600)
        let exhausted = paceWindow(100, minutes: 10080, resetsAt: reset)

        for minute in 0..<60 {
            #expect(store.sessionEquivalentForecast(
                provider: .claude,
                sessionWindow: session,
                weeklyWindow: exhausted,
                now: start.addingTimeInterval(Double(minute * 60))) == nil)
        }
        #expect(store.sessionEquivalentHistoryScanCount == 0)
        #expect(store.sessionEquivalentForecast(
            provider: .claude,
            sessionWindow: session,
            weeklyWindow: paceWindow(60, minutes: 10080, resetsAt: reset),
            now: start.addingTimeInterval(3600)) != nil)
        #expect(store.sessionEquivalentHistoryScanCount == 1)
    }

    @Test
    func `unchanged sample keeps the learned forecast scan`() async throws {
        let store = UsageStorePlanUtilizationTests.makeStore()
        store.settings.historicalTrackingEnabled = true
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let snapshot = Self.standardSnapshot(now: now)
        let windows = try #require(store.sessionEquivalentWindows(provider: .zai, snapshot: snapshot))
        for _ in 0..<2 {
            await store.recordPlanUtilizationHistorySample(provider: .zai, snapshot: snapshot, now: now)
            _ = store.sessionEquivalentForecast(
                provider: .zai,
                sessionWindow: windows.session,
                weeklyWindow: windows.weekly,
                historyIdentity: windows.historyIdentity,
                now: now)
        }
        #expect(store.sessionEquivalentHistoryScanCount == 1)
    }

    @Test
    func `usage store preserves learned forecast while current session is idle`() throws {
        let store = UsageStorePlanUtilizationTests.makeStore()
        let fixture = Self.historyFixture(burns: [4, 8, 6, 10])
        store.planUtilizationHistory[.claude] = PlanUtilizationHistoryBuckets(unscoped: fixture.histories)
        let now = fixture.currentSessionReset.addingTimeInterval(-3600)
        let session = paceWindow(0, minutes: 300, resetsAt: nil)
        let weekly = paceWindow(60, minutes: 10080, resetsAt: now.addingTimeInterval(2 * 24 * 3600))

        let forecast = try #require(store.sessionEquivalentForecast(
            provider: .claude,
            sessionWindow: session,
            weeklyWindow: weekly,
            now: now))

        #expect(forecast.sampleCount == 4)
        #expect(forecast.estimatedWindowsToExhaustWeekly > 0)
    }

    @Test
    func `idle forecast cache refreshes after a historical session completes`() throws {
        let store = UsageStorePlanUtilizationTests.makeStore()
        let fixture = Self.historyFixture(burns: [5, 5, 5])
        store.planUtilizationHistory[.claude] = PlanUtilizationHistoryBuckets(unscoped: fixture.histories)
        store.planUtilizationHistoryRevision = 1
        let thirdReset = fixture.currentSessionReset.addingTimeInterval(-5 * 3600)
        let beforeReset = thirdReset.addingTimeInterval(-61)
        let afterReset = thirdReset.addingTimeInterval(61)
        let session = paceWindow(0, minutes: 300, resetsAt: nil)
        let weekly = paceWindow(15, minutes: 10080, resetsAt: afterReset.addingTimeInterval(2 * 24 * 3600))

        #expect(store.sessionEquivalentForecast(
            provider: .claude,
            sessionWindow: session,
            weeklyWindow: weekly,
            now: beforeReset) == nil)
        #expect(store.sessionEquivalentHistoryScanCount == 1)

        let forecast = try #require(store.sessionEquivalentForecast(
            provider: .claude,
            sessionWindow: session,
            weeklyWindow: weekly,
            now: afterReset))
        #expect(forecast.sampleCount == 3)
        #expect(store.sessionEquivalentHistoryScanCount == 2)
    }
}
