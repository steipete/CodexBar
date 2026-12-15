import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct SakanaMenuCardModelTests {
    @Test
    func `pay as you go renders in the live menu card`() throws {
        let model = try Self.model(showOptionalUsage: true)

        #expect(model.providerDetails.first?.title == "Extra usage")
        #expect(model.providerDetails.first?.rows.first?.value == "$12.34")
        #expect(model.providerDetails.first?.rows.last?.value == "$5.67")
    }

    @Test
    func `pay as you go hides immediately when optional usage is disabled`() throws {
        let model = try Self.model(showOptionalUsage: false)

        #expect(model.providerCost == nil)
        #expect(model.providerDetails.isEmpty)
        #expect(model.metrics.map(\.title) == ["5-hour", "Weekly"])
    }

    private static func model(showOptionalUsage: Bool) throws -> UsageMenuCardView.Model {
        let now = Date(timeIntervalSince1970: 0)
        let snapshot = try sakanaMenuSnapshot(now: now)
        let metadata = try #require(ProviderDefaults.metadata[.sakana])

        return ProviderMenuCardTestFixture.make(
            provider: .sakana,
            metadata: metadata,
            snapshot: snapshot,
            usageBarsShowUsed: true,
            showOptionalCreditsAndExtraUsage: showOptionalUsage,
            hidePersonalInfo: false,
            now: now)
    }
}

private func sakanaMenuSnapshot(now: Date) throws -> UsageSnapshot {
    try UsageSnapshot(
        primary: RateWindow(usedPercent: 10, windowMinutes: 300, resetsAt: nil, resetDescription: nil),
        secondary: RateWindow(usedPercent: 20, windowMinutes: 10080, resetsAt: nil, resetDescription: nil),
        tertiary: nil,
        details: [ProviderDetailSection(title: "Extra usage", rows: [
            ProviderDetailSection.Row(label: "Balance", value: "$12.34"),
            ProviderDetailSection.Row(label: "Usage", value: "$5.67", secondaryValue: "Jun 02, 2026 - Jul 01, 2026"),
        ])],
        updatedAt: now,
        identity: ProviderIdentitySnapshot(
            providerID: .sakana, accountEmail: nil, accountOrganization: nil, loginMethod: "Standard $20/mo"))
}

@MainActor
@Suite(.serialized)
struct SakanaAppSourceTests {
    @Test(arguments: [ProviderSourceMode.auto, .api, .cli, .web])
    func `app honors configured source when other credentials exist`(source: ProviderSourceMode) async throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(
            suite: "SakanaAppSourceTests-\(source.rawValue)")
        fixture.settings.updateProviderConfig(provider: .sakana) { config in
            config.source = source
            config.cookieHeader = "session=fixture-cookie"
            config.apiKey = "fixture-api-key"
        }

        let resolved = ProviderRegistry.resolvedSourceMode(
            provider: .sakana, settings: fixture.settings, account: nil)
        #expect(resolved == source)
        let spec = try #require(fixture.store.providerSpecs[.sakana])
        let fetchContext = spec.makeFetchContext()
        #expect(fetchContext.sourceMode == source)
        let strategies = await spec.descriptor.fetchPlan.pipeline.resolveStrategies(fetchContext)
        switch source {
        case .api:
            #expect(strategies.map(\.id) == ["sakana.api"])
        case .cli:
            #expect(strategies.map(\.id) == ["sakana.cli", "sakana.cli.pty"])
        case .web:
            #expect(strategies.map(\.id) == ["sakana.js"])
        case .auto:
            #expect(strategies.map(\.id) == ["sakana.api", "sakana.cli", "sakana.cli.pty", "sakana.js"])
        default:
            Issue.record("Unexpected Sakana source \(source.rawValue)")
        }
    }

    @Test
    func `unsupported stored source falls back to auto`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "SakanaAppSourceTests-invalid")
        fixture.settings.updateProviderConfig(provider: .sakana) { $0.source = .oauth }

        #expect(ProviderRegistry.resolvedSourceMode(
            provider: .sakana, settings: fixture.settings, account: nil) == .auto)
    }
}
