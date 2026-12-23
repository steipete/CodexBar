import Foundation
import Testing
@testable import CodexBarCore

struct GeminiStatusProbeTests {
    private static func usage(_ quotas: (model: String, left: Double, reset: String)...) -> UsageSnapshot {
        GeminiStatusSnapshot(
            modelQuotas: quotas.map {
                GeminiModelQuota(modelId: $0.model, percentLeft: $0.left, resetTime: nil, resetDescription: $0.reset)
            },
            accountEmail: nil,
            accountPlan: nil).toUsageSnapshot()
    }

    @Test
    func `tier grouping ignores case and keeps the first reset on a tie`() {
        let usage = Self.usage(("GEMINI-test-pro", 12.5, "first"), ("gemini-other-pro", 12.5, "later"))
        #expect(usage.primary?.remainingPercent == 12.5)
        #expect(usage.primary?.resetDescription == "first")
    }

    @Test
    func `to usage snapshot creates separate flash and flash lite meters`() {
        let usage = Self.usage(
            ("gemini-2.5-flash", 99.8, "Resets in 20h 37m"),
            ("gemini-2.5-flash-lite", 99.8, "Resets in 20h 37m"),
            ("gemini-2.5-pro", 100, "Resets in 24h"),
            ("gemini-3-pro-preview", 100, "Resets in 24h"))

        #expect(usage.primary?.remainingPercent == 100.0)
        #expect(usage.secondary?.remainingPercent == 99.8)
        #expect(usage.tertiary?.remainingPercent == 99.8)
        #expect(usage.primary?.windowMinutes == 1440)
        #expect(usage.secondary?.windowMinutes == 1440)
        #expect(usage.tertiary?.windowMinutes == 1440)
        #expect(usage.secondary?.resetDescription == "Resets in 20h 37m")
        #expect(usage.tertiary?.resetDescription == "Resets in 20h 37m")
    }

    @Test
    func `to usage snapshot does not let flash lite contaminate flash bucket`() {
        let usage = Self.usage(
            ("gemini-2.5-flash", 91, "Resets in 12h"),
            ("gemini-2.5-flash-lite", 33, "Resets in 6h"),
            ("gemini-2.5-pro", 80, "Resets in 24h"))

        #expect(usage.secondary?.remainingPercent == 91.0)
        #expect(usage.tertiary?.remainingPercent == 33.0)
        #expect(usage.secondary?.resetDescription == "Resets in 12h")
        #expect(usage.tertiary?.resetDescription == "Resets in 6h")
    }

    @Test
    func `to usage snapshot omits tertiary when no flash lite exists`() {
        let usage = Self.usage(
            ("gemini-2.5-flash", 85, "Resets in 12h"),
            ("gemini-2.5-pro", 95, "Resets in 24h"))

        #expect(usage.secondary?.remainingPercent == 85.0)
        #expect(usage.tertiary == nil)
    }

    @Test
    func `to usage snapshot uses lowest remaining quota per tier`() {
        let usage = Self.usage(
            ("gemini-a-flash", 91, "Resets in 12h"),
            ("gemini-b-flash", 74, "Resets in 10h"),
            ("gemini-c-flash-lite", 66, "Resets in 9h"),
            ("gemini-d-flash-lite", 42, "Resets in 7h"),
            ("gemini-e-pro", 88, "Resets in 24h"),
            ("gemini-f-pro", 97, "Resets in 25h"))

        #expect(usage.primary?.remainingPercent == 88.0)
        #expect(usage.secondary?.remainingPercent == 74.0)
        #expect(usage.tertiary?.remainingPercent == 42.0)
        #expect(usage.secondary?.resetDescription == "Resets in 10h")
        #expect(usage.tertiary?.resetDescription == "Resets in 7h")
    }

    // MARK: - Live API test

    @Test
    func `live gemini fetch`() async throws {
        guard ProcessInfo.processInfo.environment["LIVE_GEMINI_FETCH"] == "1" else {
            return
        }
        let probe = GeminiStatusProbe()
        let snap = try await probe.fetch()
        print(
            """
            Live Gemini usage (via API):
            models: \(snap.modelQuotas.map { "\($0.modelId): \($0.percentLeft)%" }.joined(separator: ", "))
            lowest: \(snap.modelQuotas.map(\.percentLeft).min() ?? -1)% left
            """)
        #expect(!snap.modelQuotas.isEmpty)
    }
}
