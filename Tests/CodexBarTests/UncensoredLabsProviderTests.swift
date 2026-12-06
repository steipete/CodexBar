import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct UncensoredLabsProviderTests {
    @Test
    func `UncensoredLabs is an opt in credits and key limit provider using the shared API key field`() throws {
        let descriptor = UncensoredLabsProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(!descriptor.metadata.balanceOnly)
        #expect(descriptor.metadata.usesDetailBackedWindow)
        #expect(!descriptor.metadata.burnDownWidgetSelectable)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(!descriptor.tokenCost.supportsTokenCost)
        #expect(descriptor.history == .unavailable)
        #expect(ProviderSelection(argument: "uncensoredlabs")?.asList == [.uncensoredlabs])
        let credentials = try #require(descriptor.credentials)
        let environment = credentials.applyConfig(
            base: ["UNCENSOREDLABS_API_KEY": "environment-fixture"],
            config: ProviderConfig(id: .uncensoredlabs, apiKey: "ul_fixture"))
        #expect(environment["UNCENSOREDLABS_API_KEY"] == "ul_fixture")
        #expect(credentials.resolveToken(environment: environment)?.token == "ul_fixture")
        let values = try #require(UncensoredLabsProviderDescriptor.spec.scriptValues(
            ProviderCutoverTestSupport.context(environment: ["UNCENSOREDLABS_API_KEY": "ul_fixture"])))
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(UncensoredLabsProviderDescriptor.diagnosticMessages))
        for message in UncensoredLabsProviderDescriptor.diagnosticMessages {
            #expect(messages[message] == UsageFormatter.localized(message))
            #expect(L(message, language: "it") != message)
        }
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "UncensoredLabsProviderTests")
        let implementation = try #require(ProviderCatalog.implementation(for: .uncensoredlabs))
        #expect(!implementation.isAvailable(context: .init(
            provider: .uncensoredlabs, settings: fixture.settings, environment: [:])))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .uncensoredlabs))
        #expect(fields.map(\.id) == ["uncensoredlabs-api-key"])
        #expect(fields.map(\.kind) == [.secure])
        fields[0].binding.wrappedValue = "ul_fixture"
        #expect(fixture.settings.providerConfig(for: .uncensoredlabs)?.apiKey == "ul_fixture")
        #expect(implementation.isAvailable(context: .init(
            provider: .uncensoredlabs, settings: fixture.settings, environment: [:])))
    }

    @Test
    func `key limit meter keeps amounts without reset text or monthly pace`() throws {
        let now = Date(timeIntervalSince1970: 1_796_537_700)
        let snapshot = try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 55, windowMinutes: nil, resetsAt: nil, resetDescription: "$5.50 / $10.00"),
            secondary: nil,
            details: [
                ProviderDetailSection(title: "Credits", rows: [.init(label: "Balance", value: "$10.40")]),
                ProviderDetailSection(
                    title: "API key",
                    rows: [
                        .init(label: "Remaining", value: "$4.50"),
                        .init(label: "Limit", value: "$10.00"),
                        .init(label: "Total usage", value: "$5.00"),
                    ]),
            ],
            updatedAt: now)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .uncensoredlabs,
            metadata: #require(ProviderDefaults.metadata[.uncensoredlabs]),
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
        #expect(model.metrics.first?.title == "Limit")
        #expect(model.metrics.first?.percent == 55)
        #expect(model.metrics.first?.detailText == "$5.50 / $10.00")
        #expect(model.metrics.first?.resetText == nil)
        #expect(model.metrics.first?.pacePercent == nil)
        #expect(model.providerCost == nil)

        let text = CLIRenderer.renderText(
            provider: .uncensoredlabs,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: "UncensoredLabs", status: nil, useColor: false, resetStyle: .countdown),
            now: now)
        #expect(text.contains("$5.50 / $10.00"))
        #expect(!text.contains("Resets $"))
    }
}
