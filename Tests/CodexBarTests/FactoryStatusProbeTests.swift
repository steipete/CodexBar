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
    func `unused feature configs retain their keys and encode as null`() throws {
        let data = Data(#"{"configs":{"nested":{"list":[1,true]},"flag":false,"empty":null}}"#.utf8)
        let flags = try JSONDecoder().decode(FactoryFeatureFlags.self, from: data)
        let encoded = try JSONEncoder().encode(flags)
        let json = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: [String: NSNull]])
        #expect(json["configs"]?.keys.sorted() == ["empty", "flag", "nested"])
    }

    @Test
    func `maps usage snapshot windows and login method`() {
        let periodEnd = Date(timeIntervalSince1970: 1_738_368_000) // Feb 1, 2025
        let snapshot = FactoryStatusSnapshot(
            standardUserTokens: 50,
            standardOrgTokens: 0,
            standardAllowance: 100,
            premiumUserTokens: 25,
            premiumOrgTokens: 0,
            premiumAllowance: 50,
            periodStart: nil,
            periodEnd: periodEnd,
            planName: "Pro",
            tier: "enterprise",
            organizationName: "Acme",
            accountEmail: "user@example.com",
            userId: "user-1",
            rawJSON: nil)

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
            orgTokens: 72_311_737,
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
        orgTokens: Int64 = 0,
        allowance: Int64,
        ratio: Double? = nil,
        premiumRatio: Double? = nil,
        plan: String? = nil) -> FactoryStatusSnapshot
    {
        FactoryStatusSnapshot(
            standardUserTokens: tokens,
            standardOrgTokens: orgTokens,
            standardAllowance: allowance,
            standardUsedRatio: ratio,
            premiumUserTokens: 0,
            premiumOrgTokens: 0,
            premiumAllowance: 0,
            premiumUsedRatio: premiumRatio,
            periodStart: nil,
            periodEnd: nil,
            planName: plan,
            tier: nil,
            organizationName: nil,
            accountEmail: nil,
            userId: nil,
            rawJSON: nil)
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
