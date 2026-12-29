import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct RouterPlusProviderTests {
    @Test
    func `API key uses the standard secure field and configured availability`() throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "RouterPlusProviderTests")
        let implementation = try #require(ProviderCatalog.implementation(for: .routerplus))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .routerplus))
        let field = try #require(fields.first)
        #expect(fields.count == 1)
        #expect(field.kind == .secure)
        #expect(field.title == "API key")
        #expect(ProviderSelection(argument: "ROUTERPLUS")?.asList == [.routerplus])
        #expect(!implementation.isAvailable(context: .init(
            provider: .routerplus, settings: fixture.settings, environment: [:])))
        field.binding.wrappedValue = "tm_vk_fixture"
        #expect(fixture.settings[providerConfig: .routerplus, field: .apiKey] == "tm_vk_fixture")
        #expect(implementation.isAvailable(context: .init(
            provider: .routerplus, settings: fixture.settings, environment: [:])))
        let descriptor = RouterPlusProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(descriptor.metadata.balanceOnly)
        #expect(!descriptor.metadata.burnDownWidgetSelectable)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(!descriptor.tokenCost.supportsTokenCost)
        #expect(descriptor.history == .unavailable)
        let credentials = try #require(descriptor.credentials)
        let environment = credentials.applyConfig(
            base: ["ROUTERPLUS_API_KEY": "environment-fixture"],
            config: ProviderConfig(id: .routerplus, apiKey: "tm_vk_fixture"))
        #expect(environment["ROUTERPLUS_API_KEY"] == "tm_vk_fixture")
        #expect(credentials.resolveToken(environment: environment)?.token == "tm_vk_fixture")
    }

    @Test
    func `balance rows render without a quota meter in the menu and CLI`() throws {
        let now = Date(timeIntervalSince1970: 1_792_540_800)
        let snapshot = try UsageSnapshot(
            primary: nil,
            secondary: nil,
            details: [ProviderDetailSection(
                title: "Credits",
                rows: [
                    .init(label: "Balance", value: "-$10.00"),
                    .init(label: "Spent", value: "$60.00"),
                    .init(label: "Credited", value: "$50.00"),
                ])],
            updatedAt: now)
        let model = try UsageMenuCardView.Model.make(.init(
            provider: .routerplus,
            metadata: #require(ProviderDefaults.metadata[.routerplus]),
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
        #expect(model.metrics.isEmpty)
        #expect(model.providerCost == nil)

        let text = CLIRenderer.renderText(
            provider: .routerplus,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: "RouterPlus", status: nil, useColor: false, resetStyle: .countdown),
            now: now)
        #expect(text.contains("-$10.00"))
        #expect(text.contains("$60.00"))
        #expect(!text.contains("Resets"))
    }

    @Test
    func `diagnostics use app translations before entering the plugin`() throws {
        configureUsageFormatterLocalizationProvider()
        defer {
            UsageFormatter.clearLocalizationProvider()
            UsageFormatter.clearLocaleProvider()
        }
        CodexBarLocalizationOverride.$appLanguage.withValue("it") {
            #expect(UsageFormatter
                .localized("Check your API key in Settings.") == "Controlla la chiave API nelle Impostazioni.")
            #expect(L("Show RouterPlus usage", language: "de") == "Nutzung von RouterPlus anzeigen")
            for message in RouterPlusProviderDescriptor.diagnosticMessages {
                #expect(UsageFormatter.localized(message) != message)
            }
        }
        let values = try #require(RouterPlusProviderDescriptor.spec.scriptValues(
            ProviderCutoverTestSupport.context(environment: ["ROUTERPLUS_API_KEY": "tm_vk_fixture"])))
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(RouterPlusProviderDescriptor.diagnosticMessages))
        for message in RouterPlusProviderDescriptor.diagnosticMessages {
            #expect(messages[message] == UsageFormatter.localized(message))
        }
    }
}
