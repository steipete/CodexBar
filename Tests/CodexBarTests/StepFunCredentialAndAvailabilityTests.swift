import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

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
    func `changing username clears cached sessions across all StepFun regions`() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        CookieHeaderCache.withLegacyBaseURLOverrideForTesting(base) {
            KeychainCacheStore.withServiceOverrideForTesting(UUID().uuidString) {
                KeychainCacheStore.withImplicitTestStoreForTesting {
                    let settings = testSettingsStore(suiteName: #function)
                    settings.stepfunUsername = "alice@example.invalid"

                    for region in StepFunRegion.allCases {
                        CookieHeaderCache.store(
                            provider: .stepfun,
                            scope: region.cookieCacheScope,
                            cookieHeader: "token-\(region.rawValue)",
                            sourceLabel: "login")
                    }

                    // Setting the same normalized value must keep existing regional caches intact.
                    settings.stepfunUsername = "  alice@example.invalid  "
                    for region in StepFunRegion.allCases {
                        #expect(CookieHeaderCache.load(
                            provider: .stepfun,
                            scope: region.cookieCacheScope)?.cookieHeader == "token-\(region.rawValue)")
                    }

                    settings.stepfunUsername = "bob@example.invalid"
                    for region in StepFunRegion.allCases {
                        #expect(CookieHeaderCache.load(
                            provider: .stepfun,
                            scope: region.cookieCacheScope) == nil)
                    }
                }
            }
        }
    }

    @Test
    func `changing password clears only the active StepFun region cache`() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        CookieHeaderCache.withLegacyBaseURLOverrideForTesting(base) {
            KeychainCacheStore.withServiceOverrideForTesting(UUID().uuidString) {
                KeychainCacheStore.withImplicitTestStoreForTesting {
                    let settings = testSettingsStore(suiteName: #function)
                    settings.stepfunUsername = "alice@example.invalid"
                    settings.stepfunRegion = .international
                    settings.stepfunPassword = "old-password"

                    CookieHeaderCache.store(
                        provider: .stepfun,
                        scope: StepFunRegion.chinaMainland.cookieCacheScope,
                        cookieHeader: "mainland-token",
                        sourceLabel: "login")
                    CookieHeaderCache.store(
                        provider: .stepfun,
                        scope: StepFunRegion.international.cookieCacheScope,
                        cookieHeader: "intl-token",
                        sourceLabel: "login")

                    // Setting the same normalized password must keep both caches intact.
                    settings.stepfunPassword = "  old-password  "
                    #expect(CookieHeaderCache.load(
                        provider: .stepfun,
                        scope: StepFunRegion.chinaMainland.cookieCacheScope)?.cookieHeader == "mainland-token")
                    #expect(CookieHeaderCache.load(
                        provider: .stepfun,
                        scope: StepFunRegion.international.cookieCacheScope)?.cookieHeader == "intl-token")

                    settings.stepfunPassword = "new-password"
                    #expect(CookieHeaderCache.load(
                        provider: .stepfun,
                        scope: StepFunRegion.chinaMainland.cookieCacheScope)?.cookieHeader == "mainland-token")
                    #expect(CookieHeaderCache.load(
                        provider: .stepfun,
                        scope: StepFunRegion.international.cookieCacheScope) == nil)
                }
            }
        }
    }
}
