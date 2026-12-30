import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

struct StepFunCacheFixtures: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool {
        true
    }

    func provideScope(
        for _: Test,
        testCase _: Test.Case?,
        performing function: @Sendable () async throws -> Void) async throws
    {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        try await CookieHeaderCache.withLegacyBaseURLOverrideForTesting(base) {
            try await KeychainCacheStore.withServiceOverrideForTesting(UUID().uuidString) {
                try await KeychainCacheStore.withImplicitTestStoreForTesting(operation: function)
            }
        }
    }
}

@Suite(StepFunCacheFixtures())
@MainActor
struct StepFunCredentialAndAvailabilityTests {
    @Test
    func `manual availability follows the selected token account and respects Off`() {
        let settings = testSettingsStore(suiteName: #function)
        let store = testUsageStore(settings: settings, fetcherEnvironment: [:], environmentBase: [:])
        settings.stepfunCookieSource = .manual
        settings.addTokenAccount(provider: .stepfun, label: "Main", token: "Oasis-Token=acct-tok")
        #expect(settings.stepfunToken.isEmpty)
        #expect(store.isProviderAvailable(.stepfun))
        settings.stepfunCookieSource = .off
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).cookieSource == .off)
        #expect(!store.isProviderAvailable(.stepfun))
    }

    @Test
    func `Off and empty Manual ignore environment credentials`() {
        let settings = testSettingsStore(suiteName: #function)
        let store = testUsageStore(
            settings: settings, fetcherEnvironment: [:], environmentBase: ["STEPFUN_TOKEN": "env-tok"])
        settings.stepfunCookieSource = .off
        #expect(!store.isProviderAvailable(.stepfun))
        settings.stepfunCookieSource = .manual
        #expect(!store.isProviderAvailable(.stepfun))
    }

    @Test
    func `clearing username clears saved password so it is never sent as manual Oasis-Token`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.stepfunUsername = "alice@example.com"
        settings.stepfunPassword = "secret-password"
        #expect(settings.stepfunPassword == "secret-password")

        settings.stepfunUsername = ""
        #expect(settings.stepfunPassword.isEmpty)

        settings.stepfunCookieSource = .manual
        let snapshot = settings.stepfunSettingsSnapshot(tokenOverride: nil)
        #expect(snapshot.manualToken.isEmpty)
        #expect(snapshot.password.isEmpty)
    }

    @Test
    func `password entered without username is never promoted to legacy manual token`() {
        var config = ProviderConfig(id: .stepfun, cookieSource: .manual)
        config.stepfunPassword = "secret-password"
        let resolved = StepFunProviderDescriptor.settings(.init(config: config, account: nil))
        #expect(resolved.manualToken.isEmpty)
        #expect(resolved.password.isEmpty)
    }

    @Test
    func `legacy session stays a token when switching to Auto and entering a username`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.updateProviderConfig(provider: .stepfun) {
            $0.cookieSource = .manual
            $0.cookieHeader = "legacy-session"
        }
        settings.stepfunCookieSource = .auto
        #expect(settings.stepfunPassword.isEmpty)
        settings.stepfunUsername = "user@example.invalid"
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).password.isEmpty)
        settings.stepfunCookieSource = .manual
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).manualToken == "legacy-session")
    }

    @Test
    func `legacy manual token in cookieHeader does not leak into stepfunPassword`() {
        let config = ProviderConfig(
            id: .stepfun,
            cookieHeader: "legacy-oasis-token",
            cookieSource: .manual)
        #expect(config.stepfunPassword == nil)
        let resolved = StepFunProviderDescriptor.settings(.init(config: config, account: nil))
        #expect(resolved.manualToken == "legacy-oasis-token")
        #expect(resolved.password.isEmpty)
    }

    @Test
    func `credential edits invalidate only affected cached logins`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.stepfunUsername = "alice@example.invalid"
        settings.stepfunRegion = .international
        settings.stepfunPassword = "old-password"
        func scope(_ region: StepFunRegion) -> CookieHeaderCache.Scope? {
            settings.providerConfig(for: .stepfun)?.stepfunCacheScope(for: region)
        }
        let oldScope = scope(.international)
        for region in StepFunRegion.allCases {
            CookieHeaderCache.store(
                provider: .stepfun,
                scope: scope(region),
                cookieHeader: region.rawValue,
                sourceLabel: "login")
        }
        func cached(_ region: StepFunRegion) -> String? {
            CookieHeaderCache.load(provider: .stepfun, scope: scope(region))?.cookieHeader
        }

        settings.stepfunUsername = "  alice@example.invalid "
        settings.stepfunPassword = " old-password "
        #expect(cached(.international) == "intl")
        settings.stepfunPassword = "replacement"
        #expect(CookieHeaderCache.load(provider: .stepfun, scope: oldScope) == nil)
        // A login that started before the edit finishes late.
        CookieHeaderCache.store(provider: .stepfun, scope: oldScope, cookieHeader: "late", sourceLabel: "login")
        #expect(cached(.international) == nil)
        #expect(settings.stepfunSettingsSnapshot(tokenOverride: nil).cacheScope == scope(.international))
        #expect(cached(.chinaMainland) == "cn")
        settings.stepfunUsername = "bob@example.invalid"
        #expect(cached(.chinaMainland) == nil)
    }

    @Test
    func `writing password after switching region invalidates previous password owner session`() {
        let settings = testSettingsStore(suiteName: #function)
        settings.stepfunUsername = "alice@example.invalid"
        settings.stepfunRegion = .chinaMainland
        settings.stepfunPassword = "old-password"

        func scope(_ region: StepFunRegion) -> CookieHeaderCache.Scope? {
            settings.providerConfig(for: .stepfun)?.stepfunCacheScope(for: region)
        }
        let cnOldScope = scope(.chinaMainland)
        let intlOldScope = scope(.international)
        for region in StepFunRegion.allCases {
            CookieHeaderCache.store(
                provider: .stepfun,
                scope: scope(region),
                cookieHeader: region.rawValue,
                sourceLabel: "login")
        }

        settings.stepfunRegion = .international
        settings.stepfunPassword = "replacement"

        #expect(CookieHeaderCache.load(provider: .stepfun, scope: cnOldScope) == nil)
        #expect(CookieHeaderCache.load(provider: .stepfun, scope: intlOldScope) == nil)
        #expect(scope(.chinaMainland) != cnOldScope)
        #expect(scope(.international) != intlOldScope)
    }
}
