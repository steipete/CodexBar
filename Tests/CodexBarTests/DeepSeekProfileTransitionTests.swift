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
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suite),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        settings.updateProviderConfig(provider: .deepseek) { $0.source = .web }
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            environmentBase: [DeepSeekSettingsReader.apiKeyEnvironmentKey: apiKey])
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

        let context = Self.settingsContext(settings: settings, store: store)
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

    @Test(arguments: [("double", "\"sk-abc123\""), ("single", "'sk-abc123'")])
    func `quoted token account profile scope matches fetch expected scope`(
        quoteStyle: String,
        rawToken: String) throws
    {
        let suite = "DeepSeekProfileTransitionTests-quoted-token-\(quoteStyle)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suite),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        settings.addTokenAccount(provider: .deepseek, label: "Quoted", token: rawToken)
        let account = try #require(settings.selectedTokenAccount(for: .deepseek))
        #expect(account.token == rawToken)

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            environmentBase: [:])
        store.snapshots[.deepseek] = UsageSnapshot(
            primary: nil,
            secondary: nil,
            deepseekDetailedUsageState: .profileSelectionRequired,
            deepseekPlatformProfiles: [
                DeepSeekPlatformProfile(id: "chrome:Default", name: "Chrome — Personal"),
                DeepSeekPlatformProfile(id: "chrome:Profile 2", name: "Chrome — Work"),
            ],
            updatedAt: Date())

        let context = Self.settingsContext(settings: settings, store: store)
        let picker = try #require(DeepSeekProviderImplementation().settingsPickers(context: context).first)
        picker.binding.wrappedValue = "chrome:Profile 2"

        let fetchEnvironment = ProviderEnvironmentResolver.resolve(
            base: store.environmentBase,
            provider: .deepseek,
            config: settings.providerConfig(for: .deepseek),
            selectedAccount: account)
        let fetchAPIKey = try #require(DeepSeekSettingsReader.apiKey(environment: fetchEnvironment))
        #expect(fetchAPIKey == "sk-abc123")

        let expectedScope = try #require(DeepSeekSettingsReader.profileScope(
            selectedTokenAccountID: account.id,
            apiKey: fetchAPIKey))
        let persistedScope = settings.providerConfig(for: .deepseek)?.sanitizedDeepSeekProfileScope
        #expect(persistedScope == expectedScope)

        let selection = DeepSeekSettingsReader.profileSelection(
            environment: fetchEnvironment,
            selectedTokenAccountID: account.id,
            apiKey: fetchAPIKey)
        #expect(selection == DeepSeekSettingsReader.ProfileSelection(
            profileID: "chrome:Profile 2",
            requiresExplicitSelection: false))
        #expect(picker.binding.wrappedValue == "chrome:Profile 2")
    }

    @Test
    func `quotes only token account overrides environment key for profile scope`() throws {
        let suite = "DeepSeekProfileTransitionTests-quotes-only-token"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suite),
            zaiTokenStore: NoopZaiTokenStore(),
            syntheticTokenStore: NoopSyntheticTokenStore())
        settings.addTokenAccount(provider: .deepseek, label: "EmptyQuoted", token: "\"\"")
        let account = try #require(settings.selectedTokenAccount(for: .deepseek))

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            environmentBase: [DeepSeekSettingsReader.apiKeyEnvironmentKey: "sk-env-fallback"])
        store.snapshots[.deepseek] = UsageSnapshot(
            primary: RateWindow(
                usedPercent: 0,
                windowMinutes: nil,
                resetsAt: nil,
                resetDescription: "$8.06 from previous profile"),
            secondary: nil,
            deepseekDetailedUsageState: .profileSelectionRequired,
            deepseekPlatformProfiles: [
                DeepSeekPlatformProfile(id: "chrome:Default", name: "Chrome — Personal"),
                DeepSeekPlatformProfile(id: "chrome:Profile 2", name: "Chrome — Work"),
            ],
            updatedAt: Date())

        let context = Self.settingsContext(settings: settings, store: store)
        let picker = try #require(DeepSeekProviderImplementation().settingsPickers(context: context).first)
        picker.binding.wrappedValue = "chrome:Profile 2"

        let fetchEnvironment = ProviderEnvironmentResolver.resolve(
            base: store.environmentBase,
            provider: .deepseek,
            config: settings.providerConfig(for: .deepseek),
            selectedAccount: account)
        let fetchAPIKey = DeepSeekSettingsReader.apiKey(environment: fetchEnvironment)
        #expect(fetchAPIKey == nil)

        let expectedScope = try #require(DeepSeekSettingsReader.profileScope(
            selectedTokenAccountID: account.id,
            apiKey: fetchAPIKey))
        #expect(settings.providerConfig(for: .deepseek)?.sanitizedDeepSeekProfileScope == expectedScope)
        #expect(store.deepseekProfileTransitionSnapshot?.primary?.resetDescription == "Refreshing")
    }

    private static func settingsContext(
        settings: SettingsStore,
        store: UsageStore) -> ProviderSettingsContext
    {
        ProviderSettingsContext(
            provider: .deepseek,
            settings: settings,
            store: store,
            statusText: { _ in nil },
            setStatusText: { _, _ in },
            runLoginFlow: {})
    }
}
