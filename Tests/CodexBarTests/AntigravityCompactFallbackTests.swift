import Foundation
import Testing
@testable import CodexBarCore

struct AntigravityCompactFallbackTests {
    @Test
    func `model quota reset proximity does not imply window duration`() throws {
        let resetTime = Date().addingTimeInterval(2 * 60 * 60)
        let snapshot = AntigravityStatusSnapshot(
            modelQuotas: [
                AntigravityModelQuota(
                    label: "Gemini 3.1 Pro (Low)",
                    modelId: "MODEL_PLACEHOLDER_M36",
                    remainingFraction: 0.5,
                    resetTime: resetTime,
                    resetDescription: nil),
            ],
            accountEmail: nil,
            accountPlan: nil)

        let usage = try snapshot.toUsageSnapshot()

        #expect(usage.primary?.windowMinutes == nil)
        #expect(usage.primary?.resetsAt == resetTime)
    }

    @Test(arguments: [
        (AntigravityModelQuotaSource.local, 0.36, "antigravity-compact-fallback-MODEL_PLACEHOLDER_NEW", 64.0),
        (.remote, 0.36, "MODEL_PLACEHOLDER_NEW", 64.0),
        (.local, 1.0, "antigravity-compact-fallback-MODEL_PLACEHOLDER_NEW", 0.0),
    ])
    func `unclassified models retain source specific fallback identity`(
        source: AntigravityModelQuotaSource, remaining: Double, expectedID: String, used: Double) throws
    {
        let snapshot = AntigravityStatusSnapshot(
            modelQuotas: [AntigravityModelQuota(
                label: "Experimental Model",
                modelId: "MODEL_PLACEHOLDER_NEW",
                remainingFraction: remaining,
                resetTime: nil,
                resetDescription: nil)],
            accountEmail: nil,
            accountPlan: nil,
            source: source)

        let usage = try snapshot.toUsageSnapshot()

        #expect(usage.primary == nil)
        #expect(usage.secondary == nil)
        #expect(usage.tertiary == nil)
        #expect(usage.extraRateWindows?.map(\.id) == [expectedID])
        #expect(usage.extraRateWindows?.map(\.title) == ["Experimental Model"])
        #expect(usage.extraRateWindows?.map(\.window.usedPercent) == [used])
    }
}
