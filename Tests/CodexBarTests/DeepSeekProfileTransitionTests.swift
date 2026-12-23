import Foundation
import SwiftUI
import Testing
@testable import CodexBar
@testable import CodexBarCore

@MainActor
struct DeepSeekProfileTransitionTests {
    @Test(arguments: [false, true])
    func `forced web profile transition clears stale balance with an api key`(
        isCancellation: Bool) async throws
    {
        let apiKey = "test-deepseek-api-key"
        let suite = "DeepSeekProfileTransitionTests-forced-web-\(isCancellation)"
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(
            suite: suite, environmentBase: [DeepSeekSettingsReader.apiKeyEnvironmentKey: apiKey])
        fixture.settings.updateProviderConfig(provider: .deepseek) { $0.source = .web }
        let store = fixture.store
        store.snapshots[.deepseek] = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 0,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: "$8.06 from previous profile"),
            secondary: nil,
            deepseekPlatformProfiles: [
                DeepSeekPlatformProfile(id: "chrome:Default", name: "Chrome — Personal"),
                DeepSeekPlatformProfile(id: "chrome:Profile 2", name: "Chrome — Work"),
            ],
            updatedAt: Date())

        let context = fixture.settingsContext(provider: .deepseek)
        let picker = try #require(DeepSeekProviderImplementation().settingsPickers(context: context).first)
        picker.binding.wrappedValue = "chrome:Profile 2"

        #expect(store.deepseekProfileTransitionSnapshot?.primary?.resetDescription == "Refreshing")
        #expect(store.deepseekProfileTransitionSnapshot?.primary?.resetDescription?.contains("$8.06") == false)

        let outcome = if isCancellation {
            ProviderFetchOutcome(result: .failure(CancellationError()), attempts: [])
        } else {
            ProviderFetchOutcome(result: .failure(DeepSeekUsageError.apiError("offline")), attempts: [])
        }
        await store.applySelectedOutcome(outcome, provider: .deepseek, account: nil, fallbackSnapshot: nil)

        #expect(store.deepseekProfileTransitionSnapshot?.primary?.resetDescription == "Unavailable")
        #expect(store.deepseekProfileTransitionSnapshot?.primary?.resetDescription?.contains("$8.06") == false)
    }

    @Test(arguments: ["\"sk-fixture\"", "'sk-fixture'", "\"\""])
    func `profile picker and refresh share the resolved token account`(token: String) throws {
        let fixture = try ProviderSettingsDescriptorTests().makeSettingsFixture(
            suite: "DeepSeekQuotedKey-\(UUID().uuidString)",
            environmentBase: ["DEEPSEEK_API_KEY": "sk-ambient", "DEEPSEEK_KEY": "sk-alias"])
        let settings = fixture.settings
        settings.addTokenAccount(provider: .deepseek, label: "Quoted", token: token)
        let account = try #require(settings.selectedTokenAccount(for: .deepseek))
        let store = fixture.store
        store.snapshots[.deepseek] = UsageSnapshot(
            primary: RateWindow(usedPercent: 0, windowMinutes: nil, resetsAt: nil, resetDescription: "Previous"),
            secondary: nil,
            deepseekDetailedUsageState: .profileSelectionRequired,
            deepseekPlatformProfiles: [DeepSeekPlatformProfile(id: "chrome:Default", name: "Chrome")],
            updatedAt: Date())

        let picker = try #require(DeepSeekProviderImplementation().settingsPickers(
            context: fixture.settingsContext(provider: .deepseek)).first)
        picker.binding.wrappedValue = "chrome:Default"
        let environment = ProviderRegistry.makeEnvironment(
            base: store.environmentBase, provider: .deepseek, settings: settings, tokenOverride: nil)
        let key = DeepSeekSettingsReader.apiKey(environment: environment)
        #expect(key == (token == "\"\"" ? nil : "sk-fixture"))
        let selection = DeepSeekSettingsReader.profileSelection(
            environment: environment, selectedTokenAccountID: account.id, apiKey: key)
        #expect(selection.profileID == "chrome:Default")
        if key == nil {
            #expect(store.deepseekProfileTransitionSnapshot?.primary?.resetDescription == "Refreshing")
        }
    }
}
