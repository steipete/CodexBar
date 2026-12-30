import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct FireworksNexusProviderTests {
    @Test
    func `Fireworks Nexus is an opt in API key provider with shared settings plumbing`() throws {
        let descriptor = FireworksNexusProviderDescriptor.descriptor
        #expect(descriptor.id == .fireworksnexus)
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(!descriptor.metadata.balanceOnly)
        #expect(!descriptor.metadata.burnDownWidgetSelectable)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(!descriptor.tokenCost.supportsTokenCost)
        #expect(descriptor.history == .unavailable)
        #expect(FireworksNexusProviderDescriptor.spec.timeout == 45)
        #expect(ProviderSelection(argument: "nexus")?.asList == [.fireworksnexus])
        #expect(ProviderSelection(argument: "fireworks-nexus")?.asList == [.fireworksnexus])
        #expect(ProviderSelection(argument: "fwnexus")?.asList == [.fireworksnexus])
        #expect(FireworksNexusProviderDescriptor.spec.apiKey(environment: ["NEXUS_API_KEY": "alias"]) == "alias")
        let credentials = try #require(descriptor.credentials)
        let environment = credentials.applyConfig(
            base: ["FIREWORKS_NEXUS_API_KEY": "environment-fixture"],
            config: ProviderConfig(id: .fireworksnexus, apiKey: "fw_nexus_fixture"))
        #expect(environment["FIREWORKS_NEXUS_API_KEY"] == "fw_nexus_fixture")
        #expect(credentials.resolveToken(environment: environment)?.token == "fw_nexus_fixture")
        let values = try #require(FireworksNexusProviderDescriptor.spec.scriptValues(
            ProviderCutoverTestSupport.context(environment: ["FIREWORKS_NEXUS_API_KEY": "fw_nexus_fixture"])))
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(FireworksNexusProviderDescriptor.diagnosticMessages))
        for message in FireworksNexusProviderDescriptor.diagnosticMessages {
            #expect(messages[message] == UsageFormatter.localized(message))
            #expect(L(message, language: "it") != message)
        }
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "FireworksNexusProviderTests")
        let implementation = try #require(ProviderCatalog.implementation(for: .fireworksnexus))
        #expect(!implementation.isAvailable(context: .init(
            provider: .fireworksnexus, settings: fixture.settings, environment: [:])))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .fireworksnexus))
        #expect(fields.map(\.id) == ["fireworksnexus-api-key"])
        #expect(fields.map(\.kind) == [.secure])
        fields[0].binding.wrappedValue = "fw_nexus_fixture"
        #expect(fixture.settings.providerConfig(for: .fireworksnexus)?.apiKey == "fw_nexus_fixture")
        #expect(implementation.isAvailable(context: .init(
            provider: .fireworksnexus, settings: fixture.settings, environment: [:])))
    }

    @Test
    func `session and monthly meters keep their labels and percent only confidence`() throws {
        let now = Date(timeIntervalSince1970: 1_798_671_600)
        let snapshot = try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 12,
                windowMinutes: 300,
                resetsAt: Date(timeIntervalSince1970: 1_798_671_600),
                resetDescription: nil,
                title: "Session"),
            secondary: RateWindow(
                usedPercent: 48.87,
                windowMinutes: 11520,
                resetsAt: Date(timeIntervalSince1970: 1_798_761_600),
                resetDescription: nil,
                title: "Monthly"),
            details: [ProviderDetailSection(title: "Nexus plan", rows: [
                .init(label: "Plan", value: "Pro"),
                .init(label: "Extra usage", value: "Off"),
            ])],
            updatedAt: now,
            dataConfidence: .percentOnly)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .fireworksnexus,
            metadata: #require(ProviderDefaults.metadata[.fireworksnexus]),
            snapshot: snapshot,
            credits: nil,
            creditsError: nil,
            dashboardError: nil,
            tokenSnapshot: nil,
            tokenError: nil,
            account: AccountInfo(email: nil, plan: nil),
            isRefreshing: false,
            lastError: nil,
            usageBarsShowUsed: true,
            resetTimeDisplayStyle: .countdown,
            tokenCostUsageEnabled: false,
            showOptionalCreditsAndExtraUsage: true,
            hidePersonalInfo: false,
            paceVisible: true,
            now: now))
        #expect(model.metrics.map(\.title) == ["Session", "Monthly"])
        #expect(model.metrics.map(\.percent) == [12, 48.87])
        #expect(model.providerCost == nil)
    }
}
