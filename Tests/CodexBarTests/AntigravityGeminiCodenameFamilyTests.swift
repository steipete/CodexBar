import Foundation
import Testing
@testable import CodexBarCore

/// Gemini models can be labeled by tier and effort without "Pro" or "Flash" in the name,
/// and the wire model id may be an opaque placeholder. Those rows still draw from the
/// shared Gemini pool and must not fall through to the unknown family.
struct AntigravityGeminiCodenameFamilyTests {
    private static let geminiReset = Date(timeIntervalSince1970: 1_800_000_000)
    private static let claudeReset = Date(timeIntervalSince1970: 1_800_010_000)

    private static func quota(
        _ label: String,
        id: String,
        fraction: Double,
        reset: Date) -> AntigravityModelQuota
    {
        AntigravityModelQuota(
            label: label,
            modelId: id,
            remainingFraction: fraction,
            resetTime: reset,
            resetDescription: nil)
    }

    private static let geminiRows = [
        ("Gemini 9 Example (High)", "MODEL_PLACEHOLDER_X1"),
        ("Gemini 9 Example (Medium)", "MODEL_PLACEHOLDER_X2"),
        ("Gemini 9 Example (Low)", "MODEL_PLACEHOLDER_X3"),
        ("Gemini 9 Sample (High)", "MODEL_PLACEHOLDER_X4"),
    ].map { Self.quota($0.0, id: $0.1, fraction: 0.07, reset: Self.geminiReset) }

    private static func usage(
        _ models: [AntigravityModelQuota],
        source: AntigravityModelQuotaSource) throws -> UsageSnapshot
    {
        try AntigravityStatusSnapshot(
            modelQuotas: models,
            accountEmail: nil,
            accountPlan: nil,
            source: source).toUsageSnapshot()
    }

    @Test(arguments: [AntigravityModelQuotaSource.remote, .local])
    func `codename gemini rows populate the gemini pool`(source: AntigravityModelQuotaSource) throws {
        let usage = try Self.usage(Self.geminiRows, source: source)

        let primary = try #require(usage.primary)
        #expect(abs(primary.usedPercent - 93) < 0.001)
        #expect(primary.resetsAt == Self.geminiReset)
        // Pool members are summarized by the representative instead of one row per effort tier.
        #expect(usage.extraRateWindows?.isEmpty ?? true)
    }

    @Test(arguments: [AntigravityModelQuotaSource.remote, .local])
    func `codename gemini rows keep claude in the secondary pool`(source: AntigravityModelQuotaSource) throws {
        let claude = Self.quota("Claude Sonnet 4.5", id: "MODEL_PLACEHOLDER_C1", fraction: 0.4, reset: Self.claudeReset)
        let usage = try Self.usage(Self.geminiRows + [claude], source: source)

        #expect(abs((usage.primary?.usedPercent ?? -1) - 93) < 0.001)
        #expect(abs((usage.secondary?.usedPercent ?? -1) - 60) < 0.001)
        #expect(usage.secondary?.resetsAt == Self.claudeReset)
    }

    @Test
    func `non gemini placeholder rows stay outside the gemini pool`() throws {
        let other = Self.quota(
            "Example Router (High)",
            id: "MODEL_PLACEHOLDER_R1",
            fraction: 0.5,
            reset: Self.geminiReset)
        let usage = try Self.usage(Self.geminiRows + [other], source: .local)

        #expect(abs((usage.primary?.usedPercent ?? -1) - 93) < 0.001)
        #expect(usage.extraRateWindows?.map(\.id) == ["MODEL_PLACEHOLDER_R1"])
    }
}
