import AppKit
import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCLI
@testable import CodexBarCore

@MainActor
struct MorseProviderTests {
    @Test
    func `Morse is an opt in key balance provider using the shared API key field`() throws {
        let descriptor = MorseProviderDescriptor.descriptor
        #expect(!descriptor.metadata.defaultEnabled)
        #expect(!descriptor.metadata.balanceOnly)
        #expect(descriptor.metadata.usesDetailBackedWindow)
        #expect(!descriptor.metadata.burnDownWidgetSelectable)
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
        #expect(!descriptor.tokenCost.supportsTokenCost)
        #expect(descriptor.history == .unavailable)
        #expect(ProviderSelection(argument: "morse")?.asList == [.morse])
        let credentials = try #require(descriptor.credentials)
        let environment = credentials.applyConfig(
            base: ["MORSE_API_KEY": "environment-fixture"],
            config: ProviderConfig(id: .morse, apiKey: "sk_morse_fixture"))
        #expect(environment["MORSE_API_KEY"] == "sk_morse_fixture")
        #expect(credentials.resolveToken(environment: environment)?.token == "sk_morse_fixture")
        let values = try #require(MorseProviderDescriptor.spec.scriptValues(
            ProviderCutoverTestSupport.context(environment: ["MORSE_API_KEY": "sk_morse_fixture"])))
        let encoded = try #require(values.settings["MESSAGES"]?.data(using: .utf8))
        let messages = try JSONDecoder().decode([String: String].self, from: encoded)
        #expect(Set(messages.keys) == Set(MorseProviderDescriptor.diagnosticMessages))
        for message in MorseProviderDescriptor.diagnosticMessages {
            #expect(messages[message] == UsageFormatter.localized(message))
            #expect(L(message, language: "it") != message)
        }
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(suite: "MorseProviderTests")
        let implementation = try #require(ProviderCatalog.implementation(for: .morse))
        #expect(!implementation.isAvailable(context: .init(
            provider: .morse, settings: fixture.settings, environment: [:])))
        let fields = implementation.settingsFields(context: fixture.settingsContext(provider: .morse))
        #expect(fields.map(\.id) == ["morse-api-key"])
        #expect(fields.map(\.kind) == [.secure])
        fields[0].binding.wrappedValue = "sk_morse_fixture"
        #expect(fixture.settings.providerConfig(for: .morse)?.apiKey == "sk_morse_fixture")
        #expect(implementation.isAvailable(context: .init(
            provider: .morse, settings: fixture.settings, environment: [:])))
    }

    @Test
    func `spend limit meter keeps amounts without reset text or monthly pace`() throws {
        let now = Date(timeIntervalSince1970: 1_792_540_800)
        let snapshot = try UsageSnapshot(
            primary: RateWindow(
                usedPercent: 25, windowMinutes: nil, resetsAt: nil, resetDescription: "$1.25 / $5.00"),
            secondary: nil,
            details: [ProviderDetailSection(title: "Credits", rows: [.init(label: "Remaining", value: "$3.75")])],
            updatedAt: now)
        func card(_ value: UsageSnapshot?) throws -> UsageMenuCardView.Model {
            try UsageMenuCardView.Model.make(.init(
                provider: .morse,
                metadata: #require(ProviderDefaults.metadata[.morse]),
                snapshot: value,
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
        }
        let model = try card(snapshot)
        #expect(model.metrics.count == 1)
        #expect(model.metrics.first?.title == "Limit")
        #expect(model.metrics.first?.percent == 25)
        #expect(model.metrics.first?.detailText == "$1.25 / $5.00")
        #expect(model.metrics.first?.resetText == nil)
        #expect(model.metrics.first?.pacePercent == nil)
        #expect(model.providerCost == nil)

        let text = CLIRenderer.renderText(
            provider: .morse,
            snapshot: snapshot,
            credits: nil,
            context: RenderContext(header: "Morse", status: nil, useColor: false, resetStyle: .countdown),
            now: now)
        #expect(text.contains("$1.25 / $5.00"))
        #expect(!text.contains("Resets $"))
        guard let directory = ProcessInfo.processInfo.environment["CODEXBAR_MORSE_PROOF_DIR"] else { return }
        for after in [false, true] {
            let preview = try card(after ? snapshot : nil)
            let renderer = ImageRenderer(content: UsageMenuCardView(model: preview, width: 380)
                .environment(\.locale, Locale(identifier: "en_US_POSIX"))
                .environment(\.colorScheme, .light).background(Color.white))
            renderer.scale = 2
            let bitmap = try NSBitmapImageRep(cgImage: #require(renderer.cgImage))
            try #require(bitmap.representation(using: .png, properties: [:])).write(
                to: URL(fileURLWithPath: directory)
                    .appendingPathComponent(after ? "morse-after.png" : "morse-before.png"))
        }
    }
}
