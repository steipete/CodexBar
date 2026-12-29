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
        #expect(fields.map(\.id) == [
            "routerplus-api-key",
            "routerplus-management-key",
            "routerplus-session-cookie",
            "routerplus-pass-plan",
            "routerplus-pass-renewal-day",
            "routerplus-pass-allowance",
        ])
        #expect(field.kind == .secure)
        #expect(field.title == "API key")
        try #require(fields.first { $0.id == "routerplus-management-key" }).binding.wrappedValue = "tm_mk_fixture"
        try #require(fields.first { $0.id == "routerplus-pass-plan" }).binding.wrappedValue = "plus"
        #expect(fixture.settings.providerConfig(for: .routerplus)?.pluginSecrets?["ROUTERPLUS_MANAGEMENT_KEY"]
            == "tm_mk_fixture")
        #expect(fixture.settings.providerConfig(for: .routerplus)?.pluginSettings?["ROUTERPLUS_PASS_PLAN"] == "plus")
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
    func `legacy user plugin secret migrates to the built-in API key`() throws {
        var legacy = ProviderConfig(id: .routerplus, pluginSecrets: ["ROUTERPLUS_API_KEY": " tm_vk_legacy "])
        legacy.enabled = true
        let normalized = try #require(CodexBarConfig(providers: [legacy]).normalized().providerConfig(for: .routerplus))
        #expect(normalized.apiKey == "tm_vk_legacy")
        #expect(normalized.pluginSecrets == nil)
        #expect(normalized.enabled == true)
        let whitespaceOnly = ProviderConfig(
            id: .routerplus,
            apiKey: "  ",
            pluginSecrets: ["ROUTERPLUS_API_KEY": "tm_vk_whitespace"])
        #expect(CodexBarConfig(providers: [whitespaceOnly]).normalized()
            .providerConfig(for: .routerplus)?.apiKey == "tm_vk_whitespace")
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "RouterPlusProviderTests")
        fixture.settings.updateProviderConfig(provider: .routerplus) { config in
            config.pluginSecrets = ["ROUTERPLUS_API_KEY": "tm_vk_legacy"]
        }
        #expect(fixture.settings.providerConfig(for: .routerplus)?.apiKey == "tm_vk_legacy")
        fixture.settings[providerConfig: .routerplus, field: .apiKey] = ""
        #expect(fixture.settings.providerConfig(for: .routerplus)?.apiKey == nil)
        #expect(fixture.settings.providerConfig(for: .routerplus)?.pluginSecrets == nil)
        let generic = ProviderConfig(id: .routerplus, pluginSecrets: ["TOKEN": "tm_vk_generic"])
        #expect(CodexBarConfig(providers: [generic]).normalized()
            .providerConfig(for: .routerplus)?.apiKey == "tm_vk_generic")
        let cookieOnly = ProviderConfig(
            id: .routerplus,
            pluginSecrets: ["COOKIE_HEADER": "Cookie: session=legacy"])
        let normalizedCookie = try #require(CodexBarConfig(providers: [cookieOnly]).normalized()
            .providerConfig(for: .routerplus))
        #expect(normalizedCookie.apiKey == nil)
        #expect(normalizedCookie.pluginSecrets == ["ROUTERPLUS_SESSION_COOKIE": "Cookie: session=legacy"])
        let keyAndCookie = ProviderConfig(
            id: .routerplus,
            pluginSecrets: ["ROUTERPLUS_API_KEY": "tm_vk_fixture", "COOKIE_HEADER": "session=fixture"])
        let normalizedKeyAndCookie = try #require(CodexBarConfig(providers: [keyAndCookie]).normalized()
            .providerConfig(for: .routerplus))
        #expect(normalizedKeyAndCookie.apiKey == "tm_vk_fixture")
        #expect(normalizedKeyAndCookie.pluginSecrets == ["ROUTERPLUS_SESSION_COOKIE": "session=fixture"])
        let cookieLikeFallback = ProviderConfig(
            id: .routerplus,
            pluginSecrets: ["CREDENTIAL": "session=fixture"])
        #expect(CodexBarConfig(providers: [cookieLikeFallback]).normalized()
            .providerConfig(for: .routerplus)?.apiKey == nil)
        let combined = ProviderConfig(
            id: .routerplus,
            pluginSecrets: ["ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture", "ROUTERPLUS_API_KEY": "tm_vk_combined"])
        let normalizedCombined = try #require(CodexBarConfig(providers: [combined]).normalized()
            .providerConfig(for: .routerplus))
        #expect(normalizedCombined.apiKey == "tm_vk_combined")
        #expect(normalizedCombined.pluginSecrets == ["ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture"])
        var builtIn = ProviderConfig(id: .routerplus)
        builtIn.pluginSecrets = ["ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture"]
        #expect(CodexBarConfig(providers: [builtIn]).normalized()
            .providerConfig(for: .routerplus)?.apiKey == nil)
    }

    @Test
    func `Pass ledger window renders in the menu and CLI`() throws {
        let now = Date(timeIntervalSince1970: 1_798_452_000)
        let snapshot = try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 10,
                windowMinutes: 43200,
                resetsAt: Date(timeIntervalSince1970: 1_800_921_600),
                resetDescription: "$31.20 / $312.00"),
            secondary: nil,
            details: [ProviderDetailSection(
                title: "RouterPlus Pass",
                rows: [
                    .init(label: "Usage", value: "$31.20"),
                    .init(label: "Limit", value: "$312.00"),
                    .init(label: "Remaining", value: "$280.80"),
                    .init(label: "Plan", value: "Pass Plus"),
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
        #expect(model.metrics.count == 1)
        #expect(model.metrics.first?.percent == 10)
        #expect(model.metrics.first?.detailText == "$31.20 / $312.00")
        let text = CLIRenderer.renderText(
            provider: .routerplus,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: "RouterPlus", status: nil, useColor: false, resetStyle: .countdown),
            now: now)
        #expect(text.contains("31.20") && text.contains("312.00"))
        #expect(text.contains("Resets"))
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
            ProviderCutoverTestSupport.context(environment: [
                "ROUTERPLUS_API_KEY": "tm_vk_fixture",
                "ROUTERPLUS_MANAGEMENT_KEY": "tm_mk_fixture",
                "ROUTERPLUS_PASS_PLAN": "plus",
            ])))
        #expect(values.settings["ROUTERPLUS_PASS_PLAN"] == "plus")
        #expect(values.secrets["ROUTERPLUS_MANAGEMENT_KEY"] == "tm_mk_fixture")
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(RouterPlusProviderDescriptor.diagnosticMessages))
        for message in RouterPlusProviderDescriptor.diagnosticMessages {
            #expect(messages[message] == UsageFormatter.localized(message))
        }
    }
}
