import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct SplitSignalProviderTests {
    @Test
    func `SplitSignal is an opt in allowance provider using the shared API key field`() throws {
        let descriptor = SplitSignalProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(!descriptor.metadata.balanceOnly)
        #expect(descriptor.metadata.usesDetailBackedWindow)
        #expect(!descriptor.metadata.burnDownWidgetSelectable)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(!descriptor.tokenCost.supportsTokenCost)
        #expect(descriptor.history == .unavailable)
        #expect(ProviderSelection(argument: "splitsignal")?.asList == [.splitsignal])
        let credentials = try #require(descriptor.credentials)
        let environment = credentials.applyConfig(
            base: ["SPLITSIGNAL_API_KEY": "environment-fixture"],
            config: ProviderConfig(id: .splitsignal, apiKey: "ss_fixture"))
        #expect(environment["SPLITSIGNAL_API_KEY"] == "ss_fixture")
        #expect(credentials.resolveToken(environment: environment)?.token == "ss_fixture")
        let values = try #require(SplitSignalProviderDescriptor.spec.scriptValues(
            ProviderCutoverTestSupport.context(environment: ["SPLITSIGNAL_API_KEY": "ss_fixture"])))
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(SplitSignalProviderDescriptor.diagnosticMessages))
        for message in SplitSignalProviderDescriptor.diagnosticMessages {
            #expect(messages[message] == UsageFormatter.localized(message))
        }
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "SplitSignalProviderTests")
        let implementation = try #require(ProviderCatalog.implementation(for: .splitsignal))
        #expect(!implementation.isAvailable(context: .init(
            provider: .splitsignal, settings: fixture.settings, environment: [:])))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .splitsignal))
        #expect(fields.map(\.id) == ["splitsignal-api-key"])
        #expect(fields.map(\.kind) == [.secure])
        fields[0].binding.wrappedValue = "ss_fixture"
        #expect(fixture.settings.providerConfig(for: .splitsignal)?.apiKey == "ss_fixture")
        #expect(implementation.isAvailable(context: .init(
            provider: .splitsignal, settings: fixture.settings, environment: [:])))
    }

    @Test
    func `allowance meter keeps amounts without reset text or monthly pace`() throws {
        let now = Date(timeIntervalSince1970: 1_792_540_800)
        let snapshot = try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: "$2.50 / $10.00"),
            secondary: nil,
            details: [ProviderDetailSection(title: "Allowance", rows: [.init(label: "Remaining", value: "$7.50")])],
            updatedAt: now)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .splitsignal,
            metadata: #require(ProviderDefaults.metadata[.splitsignal]),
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
        #expect(model.metrics.count == 1)
        #expect(model.metrics.first?.title == "Allowance")
        #expect(model.metrics.first?.percent == 25)
        #expect(model.metrics.first?.detailText == "$2.50 / $10.00")
        #expect(model.metrics.first?.resetText == nil)
        #expect(model.metrics.first?.pacePercent == nil)
        #expect(model.providerCost == nil)

        let text = CLIRenderer.renderText(
            provider: .splitsignal,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: "SplitSignal", status: nil, useColor: false, resetStyle: .countdown),
            now: now)
        #expect(text.contains("$2.50 / $10.00"))
        #expect(!text.contains("Resets $"))
    }
}
