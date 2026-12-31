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
        #expect(descriptor.id == .fireworks_nexus)
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(!descriptor.metadata.balanceOnly)
        #expect(!descriptor.metadata.burnDownWidgetSelectable)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(descriptor.presentation.optionalDetails.hiddenTitlesWithoutOptionalUsage == ["Extra usage"])
        #expect(descriptor.presentation.menuBarLayoutPrimaryLabel == "Session")
        #expect(descriptor.presentation.menuBarLayoutSecondaryLabel == "Plan")
        #expect(ProviderUsageItemID.detailSection("Extra usage").requiresOptionalUsage(for: .fireworks_nexus))
        #expect(!ProviderUsageItemID.detailSection("Nexus plan").requiresOptionalUsage(for: .fireworks_nexus))
        #expect(!descriptor.tokenCost.supportsTokenCost)
        #expect(descriptor.history == .unavailable)
        #expect(FireworksNexusProviderDescriptor.spec.timeout == 130)
        let missingKeyMessage = "Set a Nexus API key in Settings or FIREWORKS_NEXUS_API_KEY."
        #expect(descriptor.fetchPlan.unavailableMessage == missingKeyMessage)
        #expect(FireworksNexusProviderDescriptor.spec.missingCredentialMessage?([:])
            == UsageFormatter.localized(missingKeyMessage))
        #expect(ProviderFetchError.noAvailableStrategy(.fireworks_nexus).localizedDescription
            == UsageFormatter.localized(missingKeyMessage))
        #expect(L(missingKeyMessage, language: "it") != missingKeyMessage)
        #expect(L("Trial", language: "it") != "Trial")
        #expect(ProviderSelection(argument: "fireworks_nexus")?.asList == [.fireworks_nexus])
        #expect(ProviderSelection(argument: "nexus") == nil)
        #expect(ProviderSelection(argument: "fireworksnexus") == nil)
        #expect(ProviderSelection(argument: "fireworks-nexus") == nil)
        #expect(ProviderSelection(argument: "fwnexus") == nil)
        #expect(!ProviderInstanceID.isValidLocalID("fireworks_nexus"))
        #expect(ProviderInstanceID(rawValue: "fireworks_nexus")?.firstPartyProvider == .fireworks_nexus)
        #expect(FireworksNexusProviderDescriptor.spec.apiKey(environment: ["NEXUS_API_KEY": "alias"]) == "alias")
        let credentials = try #require(descriptor.credentials)
        let environment = credentials.applyConfig(
            base: ["FIREWORKS_NEXUS_API_KEY": "environment-fixture"],
            config: ProviderConfig(id: .fireworks_nexus, apiKey: "fw_nexus_fixture"))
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
        let implementation = try #require(ProviderCatalog.implementation(for: .fireworks_nexus))
        #expect(!implementation.isAvailable(context: .init(
            provider: .fireworks_nexus, settings: fixture.settings, environment: [:])))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .fireworks_nexus))
        #expect(fields.map(\.id) == ["fireworks_nexus-api-key"])
        #expect(fields.map(\.kind) == [.secure])
        fields[0].binding.wrappedValue = "fw_nexus_fixture"
        #expect(fixture.settings.providerConfig(for: .fireworks_nexus)?.apiKey == "fw_nexus_fixture")
        #expect(implementation.isAvailable(context: .init(
            provider: .fireworks_nexus, settings: fixture.settings, environment: [:])))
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
            details: [
                ProviderDetailSection(title: "Nexus plan", rows: [.init(label: "Plan", value: "Pro")]),
                ProviderDetailSection(title: "Extra usage", rows: [.init(label: "Status", value: "Off")]),
            ],
            updatedAt: now,
            dataConfidence: .percentOnly)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .fireworks_nexus,
            metadata: #require(ProviderDefaults.metadata[.fireworks_nexus]),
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

    @Test
    func `quota warning windows keep the Session and Monthly labels`() throws {
        let now = Date(timeIntervalSince1970: 1_798_671_600)
        let snapshot = try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 12,
                windowMinutes: 300,
                resetsAt: nil,
                resetDescription: nil,
                title: "Session"),
            secondary: RateWindow(
                usedPercent: 48.87,
                windowMinutes: 11520,
                resetsAt: nil,
                resetDescription: nil,
                title: "Monthly"),
            updatedAt: now)
        let presentation = FireworksNexusProviderDescriptor.descriptor.presentation
        let semantic = try #require(presentation.quotaWarningWindows(snapshot: snapshot))
        #expect(semantic.session?.title == "Session")
        #expect(semantic.weekly?.title == "Monthly")
        let labels = presentation.rateWindowLabels(
            metadata: FireworksNexusProviderDescriptor.descriptor.metadata,
            snapshot: snapshot,
            now: now)
        #expect(labels.primary == "Session")
        #expect(labels.secondary == "Monthly")
        #expect(MenuBarPercentWindowPreference.weekly.label(for: .fireworks_nexus, snapshot: snapshot) == "Plan")
        let trialSnapshot = UsageSnapshot(
            primary: snapshot.primary,
            secondary: RateWindow(
                usedPercent: 48.87,
                windowMinutes: 11520,
                resetsAt: nil,
                resetDescription: nil,
                title: "Trial"),
            updatedAt: now)
        #expect(presentation.rateWindowLabels(
            metadata: FireworksNexusProviderDescriptor.descriptor.metadata,
            snapshot: trialSnapshot,
            now: now).secondary == "Trial")
        #expect(MenuBarPercentWindowPreference.weekly.label(for: .fireworks_nexus, snapshot: trialSnapshot) == "Plan")
    }
}
