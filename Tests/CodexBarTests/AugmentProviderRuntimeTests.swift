import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

@MainActor
@Suite(.serialized)
struct AugmentProviderRuntimeTests {
    @Test
    func `failed automatic session search discards the old keepalive deadline`() throws {
        let settings = testSettingsStore(suiteName: "Augment-missing-session", userDefaults: InMemoryUserDefaults())
        let metadata = try #require(ProviderRegistry.shared.metadata[.augment])
        settings.setProviderEnabled(provider: .augment, metadata: metadata, enabled: true)
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let runtime = AugmentProviderRuntime()
        let context = ProviderRuntimeContext(provider: .augment, settings: settings, store: store)
        runtime.start(context: context)
        defer { runtime.stop(context: context) }
        let keepalive = try #require(runtime.keepalive)
        keepalive.nextSessionCheck = .distantFuture
        runtime.providerDidFail(context: context, provider: .augment, error: AugmentStatusProbeError.noSessionCookie)
        #expect(keepalive.nextSessionCheck == nil)
    }

    @Test
    func `disabled forced refresh leaves cookie cache untouched`() async {
        let settings = testSettingsStore(suiteName: "Augment-disabled-force", userDefaults: InMemoryUserDefaults())
        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing,
            environmentBase: [:])
        var clearCount = 0
        let runtime = AugmentProviderRuntime()
        runtime._test_clearCookieCache = { clearCount += 1 }
        let context = ProviderRuntimeContext(provider: .augment, settings: settings, store: store)
        await runtime.perform(action: .forceSessionRefresh, context: context)
        #expect(clearCount == 0)
        #expect(runtime.keepalive == nil)
    }

    @Test
    func `repeated stop only reports a running keepalive once`() throws {
        let settings = testSettingsStore(suiteName: "AugmentProviderRuntimeTests")
        let metadata = try #require(ProviderRegistry.shared.metadata[.augment])
        settings.setProviderEnabled(provider: .augment, metadata: metadata, enabled: true)

        let store = UsageStore(
            fetcher: UsageFetcher(environment: [:]),
            browserDetection: BrowserDetection(cacheTTL: 0),
            settings: settings,
            startupBehavior: .testing)
        let runtime = AugmentProviderRuntime()
        let context = ProviderRuntimeContext(provider: .augment, settings: settings, store: store)
        defer { runtime.stop(context: context) }

        runtime.start(context: context)
        #expect(runtime.keepalive != nil)
        runtime.stop(context: context)
        settings.setProviderEnabled(provider: .augment, metadata: metadata, enabled: false)
        runtime.stop(context: context)
        runtime.settingsDidChange(context: context)

        #expect(runtime.keepalive == nil)
        #expect(runtime._test_keepaliveStopCount == 1)
    }
}
