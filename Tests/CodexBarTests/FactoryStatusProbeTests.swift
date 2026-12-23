import Foundation
import Testing
@testable import CodexBarCore

struct FactoryProviderDescriptorTests {
    @Test
    func `descriptor keeps legacy labels by default`() {
        let metadata = FactoryProviderDescriptor.descriptor.metadata

        #expect(metadata.sessionLabel == "Standard")
        #expect(metadata.weeklyLabel == "Premium")
        #expect(metadata.opusLabel == nil)
        #expect(!metadata.supportsOpus)
    }
}

struct FactoryStatusSnapshotTests {
    @Test
    func `maps usage snapshot windows and login method`() {
        let periodEnd = Date(timeIntervalSince1970: 1_738_368_000) // Feb 1, 2025
        let snapshot = FactoryStatusSnapshot(
            standardUserTokens: 50,
            standardAllowance: 100,
            premiumUserTokens: 25,
            premiumAllowance: 50,
            periodEnd: periodEnd,
            planName: "Pro",
            tier: "enterprise",
            organizationName: "Acme",
            userId: "user-1")

        let usage = snapshot.toUsageSnapshot()

        #expect(usage.primary?.usedPercent == 50)
        #expect(usage.primary?.resetsAt == periodEnd)
        #expect(usage.primary?.resetDescription?.hasPrefix("Resets ") == true)
        #expect(usage.secondary?.usedPercent == 50)
        #expect(usage.loginMethod(for: .factory) == "Factory Enterprise - Pro")
    }

    @Test(arguments: [
        (Self.snapshot(tokens: 50_000_000, allowance: 2_000_000_000_000), 50.0),
        (Self.snapshot(tokens: 0, allowance: 0, ratio: 10), 10),
        (Self.snapshot(tokens: 50_000_000, allowance: 100_000_000), 50),
        (Self.snapshot(tokens: 50_000_000, allowance: 100_000_000, ratio: 1.5, premiumRatio: -0.5), 50),
        (Self.snapshot(tokens: 100_000_000, allowance: 100_000_000, ratio: 1.0005), 100),
    ] as [(FactoryStatusSnapshot, Double)])
    func `maps unlimited missing invalid and clamped usage ratios`(snapshot: FactoryStatusSnapshot, expected: Double) {
        #expect(snapshot.toUsageSnapshot().primary?.usedPercent == expected)
    }

    @Test(arguments: [
        (Self.snapshot(
            tokens: 72_311_737,
            allowance: 0,
            ratio: 0.3615586850,
            premiumRatio: 0,
            plan: "Max"), 36.0, 37.0, false),
        (Self.snapshot(tokens: 5_826_293, allowance: 20_000_000, ratio: 0, premiumRatio: 0), 29, 30, true),
    ] as [(FactoryStatusSnapshot, Double, Double, Bool)])
    func `uses published ratio or falls back from zero to usage`(
        snapshot: FactoryStatusSnapshot, lowerBound: Double, upperBound: Double, checksPremium: Bool)
    {
        let usage = snapshot.toUsageSnapshot()
        #expect(usage.primary?.usedPercent ?? 0 > lowerBound)
        #expect(usage.primary?.usedPercent ?? 0 < upperBound)
        if checksPremium { #expect(usage.secondary?.usedPercent == 0) }
    }

    private static func snapshot(
        tokens: Int64,
        allowance: Int64,
        ratio: Double? = nil,
        premiumRatio: Double? = nil,
        plan: String? = nil) -> FactoryStatusSnapshot
    {
        FactoryStatusSnapshot(
            standardUserTokens: tokens,
            standardAllowance: allowance,
            standardUsedRatio: ratio,
            premiumUserTokens: 0,
            premiumAllowance: 0,
            premiumUsedRatio: premiumRatio,
            periodEnd: nil,
            planName: plan,
            tier: nil,
            organizationName: nil,
            userId: nil)
    }
}

struct FactoryStatusProbeWorkOSTests {
    @Test
    func `detects missing refresh token payload`() {
        let payload = Data("""
        {"error":"invalid_request","error_description":"Missing refresh token."}
        """.utf8)

        #expect(FactoryStatusProbe.isMissingWorkOSRefreshToken(payload))
    }
}
