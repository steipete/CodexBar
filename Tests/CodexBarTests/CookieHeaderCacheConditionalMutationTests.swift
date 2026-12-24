import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct CookieHeaderCacheConditionalMutationTests {
    #if os(macOS)
    @Test
    func `pinned browser writes and rejections preserve the automatic legacy session`() throws {
        let choice = try #require(OpenCodeProviderDescriptor.descriptor.automaticCookieBrowser(
            id: "brave",
            source: .auto))
        self.withIsolatedCookieCache {
            let legacy = CookieHeaderCache.Entry(
                cookieHeader: "session=automatic", storedAt: Date(timeIntervalSince1970: 1), sourceLabel: "Chrome")
            let url = CookieHeaderCache.legacyURL(for: .opencode)
            CookieHeaderCache.store(legacy, to: url)
            BrowserCookieSelection.$current.withValue(choice) {
                CookieHeaderCache.store(provider: .opencode, cookieHeader: "session=pinned", sourceLabel: "Brave")
            }
            #expect(CookieHeaderCache.loadLegacyEntry(for: .opencode) == legacy)
            CookieHeaderCache.store(legacy, to: url)
            BrowserCookieSelection.$current.withValue(choice) {
                let pinned = CookieHeaderCache.load(provider: .opencode)
                #expect(pinned?.cookieHeader == "session=pinned")
                #expect(CookieHeaderCache.clearIfCurrent(provider: .opencode, expected: pinned))
            }
            #expect(CookieHeaderCache.load(provider: .opencode) == legacy)
        }
    }

    @Test
    func `temporary keychain read permits fresh replacement when legacy state is unchanged`() {
        self.withIsolatedCookieCache {
            let legacy = CookieHeaderCache.Entry(
                cookieHeader: "sessionKey=sk-ant-legacy",
                storedAt: Date(timeIntervalSince1970: 1),
                sourceLabel: "Legacy")
            CookieHeaderCache.store(legacy, to: CookieHeaderCache.legacyURL(for: .claude))

            let observation = KeychainCacheStore.withLoadFailureStatusOverrideForTesting(errSecInteractionNotAllowed) {
                CookieHeaderCache.observeForConditionalMutation(provider: .claude)
            }
            let replaced = CookieHeaderCache.storeIfObservationCurrent(
                provider: .claude,
                expected: observation,
                cookieHeader: "sessionKey=sk-ant-fresh",
                sourceLabel: "Safari")

            #expect(observation.entry == nil)
            #expect(replaced)
            #expect(CookieHeaderCache.load(provider: .claude)?.cookieHeader == "sessionKey=sk-ant-fresh")
            #expect(!CookieHeaderCache.hasLegacyEntryForTesting(provider: .claude))
        }
    }

    @Test
    func `temporary keychain read does not overwrite a concurrent keychain entry`() {
        self.withIsolatedCookieCache {
            let observation = KeychainCacheStore.withLoadFailureStatusOverrideForTesting(errSecInteractionNotAllowed) {
                CookieHeaderCache.observeForConditionalMutation(provider: .claude)
            }
            CookieHeaderCache.store(
                provider: .claude,
                cookieHeader: "sessionKey=sk-ant-concurrent",
                sourceLabel: "Chrome")

            let replaced = CookieHeaderCache.storeIfObservationCurrent(
                provider: .claude,
                expected: observation,
                cookieHeader: "sessionKey=sk-ant-fresh",
                sourceLabel: "Safari")

            #expect(!replaced)
            #expect(CookieHeaderCache.load(provider: .claude)?.cookieHeader == "sessionKey=sk-ant-concurrent")
        }
    }

    @Test
    func `observable store failure preserves the current cookie entry`() {
        self.withIsolatedCookieCache {
            let initiallyStored = CookieHeaderCache.storeResult(
                provider: .cursor,
                cookieHeader: "WorkosCursorSessionToken=existing",
                sourceLabel: "Chrome")

            let replaced = KeychainCacheStore.withStoreFailureStatusOverrideForTesting(errSecInteractionNotAllowed) {
                CookieHeaderCache.storeResult(
                    provider: .cursor,
                    cookieHeader: "WorkosCursorSessionToken=replacement",
                    sourceLabel: "Comet")
            }

            #expect(initiallyStored)
            #expect(!replaced)
            #expect(CookieHeaderCache.load(provider: .cursor)?.cookieHeader ==
                "WorkosCursorSessionToken=existing")
        }
    }
    #endif

    @Test
    func `legacy clear failure still permits replacing the keychain entry`() {
        self.withIsolatedCookieCache {
            CookieHeaderCache.store(
                provider: .claude,
                cookieHeader: "sessionKey=sk-ant-stale",
                sourceLabel: "Chrome")
            let stale = CookieHeaderCache.load(provider: .claude)
            #expect(stale != nil)
            guard let stale else { return }

            CookieHeaderCache.store(
                CookieHeaderCache.Entry(
                    cookieHeader: "sessionKey=sk-ant-legacy",
                    storedAt: Date(timeIntervalSince1970: 1),
                    sourceLabel: "Legacy"),
                to: CookieHeaderCache.legacyURL(for: .claude))

            let cleared = CookieHeaderCache.$legacyRemovalFailureOverride.withValue(true) {
                CookieHeaderCache.clearIfCurrent(provider: .claude, expected: stale)
            }
            let replaced = CookieHeaderCache.storeIfCurrent(
                provider: .claude,
                expected: stale,
                cookieHeader: "sessionKey=sk-ant-fresh",
                sourceLabel: "Safari")

            #expect(!cleared)
            #expect(replaced)
            #expect(CookieHeaderCache.load(provider: .claude)?.cookieHeader == "sessionKey=sk-ant-fresh")
            #expect(!CookieHeaderCache.hasLegacyEntryForTesting(provider: .claude))
        }
    }

    @Test
    func `interactive mutation gate invalidates an earlier background observation`() {
        self.withIsolatedCookieCache {
            let scope = CookieHeaderCache.Scope.providerVariant(UUID().uuidString)
            CookieHeaderCache.store(
                provider: .cursor,
                scope: scope,
                cookieHeader: "fixtureSession=original",
                sourceLabel: "Original")
            let observation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor, scope: scope)
            let gate = CookieHeaderCache.beginConditionalMutationGate(provider: .cursor, scope: scope)

            #expect(!CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: observation,
                cookieHeader: "fixtureSession=background-during-login",
                sourceLabel: "Background"))
            #expect(CookieHeaderCache.storeResult(
                provider: .cursor,
                scope: scope,
                cookieHeader: "fixtureSession=selected",
                sourceLabel: "Interactive login"))
            CookieHeaderCache.endConditionalMutationGate(gate)

            #expect(!CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: observation,
                cookieHeader: "fixtureSession=background-after-login",
                sourceLabel: "Background"))
            #expect(CookieHeaderCache.load(provider: .cursor, scope: scope)?.cookieHeader == "fixtureSession=selected")
        }
    }

    @Test
    func `owned clear observation accepts fallback but preserves gate generation`() {
        self.withIsolatedCookieCache {
            let scope = CookieHeaderCache.Scope.providerVariant(UUID().uuidString)
            CookieHeaderCache.store(
                provider: .cursor,
                scope: scope,
                cookieHeader: "fixtureSession=stale",
                sourceLabel: "Stale")
            let stale = CookieHeaderCache.load(provider: .cursor, scope: scope)
            let observation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor, scope: scope)

            #expect(CookieHeaderCache.clearIfCurrent(provider: .cursor, scope: scope, expected: stale))
            let afterClear = observation.afterOwnedClear()
            #expect(CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: afterClear,
                cookieHeader: "fixtureSession=browser-fallback",
                sourceLabel: "Browser fallback"))

            let nextObservation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor, scope: scope)
            let fallback = CookieHeaderCache.load(provider: .cursor, scope: scope)
            #expect(CookieHeaderCache.clearIfCurrent(provider: .cursor, scope: scope, expected: fallback))
            let gate = CookieHeaderCache.beginConditionalMutationGate(provider: .cursor, scope: scope)
            CookieHeaderCache.endConditionalMutationGate(gate)

            #expect(!CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: nextObservation.afterOwnedClear(),
                cookieHeader: "fixtureSession=late-background",
                sourceLabel: "Background"))
        }
    }

    @Test
    func `observation captured during cancelled interactive mutation remains stale`() {
        self.withIsolatedCookieCache {
            let scope = CookieHeaderCache.Scope.providerVariant(UUID().uuidString)
            CookieHeaderCache.store(
                provider: .cursor,
                scope: scope,
                cookieHeader: "fixtureSession=original",
                sourceLabel: "Original")
            let gate = CookieHeaderCache.beginConditionalMutationGate(provider: .cursor, scope: scope)
            let observation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor, scope: scope)

            #expect(!CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: observation,
                cookieHeader: "fixtureSession=background-during-login",
                sourceLabel: "Background"))
            CookieHeaderCache.endConditionalMutationGate(gate)

            #expect(!CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: observation,
                cookieHeader: "fixtureSession=background-after-cancel",
                sourceLabel: "Background"))
            #expect(CookieHeaderCache.load(provider: .cursor, scope: scope)?.cookieHeader == "fixtureSession=original")
        }
    }

    @Test
    func `nested interactive mutation gate blocks until outer flow ends`() {
        self.withIsolatedCookieCache {
            let scope = CookieHeaderCache.Scope.providerVariant(UUID().uuidString)
            CookieHeaderCache.store(
                provider: .cursor,
                scope: scope,
                cookieHeader: "fixtureSession=original",
                sourceLabel: "Original")
            let outerGate = CookieHeaderCache.beginConditionalMutationGate(provider: .cursor, scope: scope)
            let runnerGate = CookieHeaderCache.beginConditionalMutationGate(provider: .cursor, scope: scope)
            CookieHeaderCache.endConditionalMutationGate(runnerGate)

            let whileOuterGateIsActive = CookieHeaderCache.observeForConditionalMutation(
                provider: .cursor,
                scope: scope)
            #expect(!CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: whileOuterGateIsActive,
                cookieHeader: "fixtureSession=background",
                sourceLabel: "Background"))
            CookieHeaderCache.endConditionalMutationGate(outerGate)

            let afterOuterGateEnds = CookieHeaderCache.observeForConditionalMutation(provider: .cursor, scope: scope)
            #expect(CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: afterOuterGateEnds,
                cookieHeader: "fixtureSession=late-background",
                sourceLabel: "Background"))
            #expect(CookieHeaderCache.load(provider: .cursor, scope: scope)?.cookieHeader ==
                "fixtureSession=late-background")
        }
    }

    @Test
    func `independent coordinators do not invalidate each others observations`() {
        self.withIsolatedCookieCache {
            let scope = CookieHeaderCache.Scope.providerVariant(UUID().uuidString)
            let refreshCoordinator = CookieHeaderCache.ConditionalMutationCoordinator()
            let loginCoordinator = CookieHeaderCache.ConditionalMutationCoordinator()
            CookieHeaderCache.store(
                provider: .cursor,
                scope: scope,
                cookieHeader: "fixtureSession=original",
                sourceLabel: "Original")
            let observation = CookieHeaderCache.observeForConditionalMutation(
                provider: .cursor,
                scope: scope,
                coordinator: refreshCoordinator)
            let loginGate = CookieHeaderCache.beginConditionalMutationGate(
                provider: .cursor,
                scope: scope,
                coordinator: loginCoordinator)
            defer { CookieHeaderCache.endConditionalMutationGate(loginGate) }

            #expect(CookieHeaderCache.storeIfObservationCurrent(
                provider: .cursor,
                scope: scope,
                expected: observation,
                cookieHeader: "fixtureSession=refreshed",
                sourceLabel: "Background"))
            #expect(CookieHeaderCache.load(provider: .cursor, scope: scope)?.cookieHeader ==
                "fixtureSession=refreshed")
        }
    }

    @Test
    func `cookie cache persists while Keychain access is disabled`() {
        KeychainCacheStore.resetDisabledAccessMemoryStoreForTesting()
        defer {
            KeychainCacheStore.resetDisabledAccessMemoryStoreForTesting()
            KeychainAccessGate.resetOverrideForTesting()
        }

        KeychainAccessGate.withTaskOverrideForTesting(true) {
            KeychainCacheStore.withDisabledAccessMemoryStoreForTesting(true) {
                KeychainCacheStore.withServiceOverrideForTesting("cookie-disabled-\(UUID().uuidString)") {
                    let observation = CookieHeaderCache.observeForConditionalMutation(provider: .cursor)
                    #expect(CookieHeaderCache.storeIfObservationCurrent(
                        provider: .cursor,
                        expected: observation,
                        cookieHeader: "WorkosCursorSessionToken=disabled-keychain",
                        sourceLabel: "Safari"))
                    #expect(CookieHeaderCache.load(provider: .cursor)?.cookieHeader ==
                        "WorkosCursorSessionToken=disabled-keychain")
                }
            }
        }
    }

    @Test
    func `interactive mutation gate still blocks stores while Keychain access is disabled`() {
        KeychainCacheStore.resetDisabledAccessMemoryStoreForTesting()
        defer {
            KeychainCacheStore.resetDisabledAccessMemoryStoreForTesting()
            KeychainAccessGate.resetOverrideForTesting()
        }

        KeychainAccessGate.withTaskOverrideForTesting(true) {
            KeychainCacheStore.withDisabledAccessMemoryStoreForTesting(true) {
                KeychainCacheStore.withServiceOverrideForTesting("cookie-disabled-gate-\(UUID().uuidString)") {
                    let scope = CookieHeaderCache.Scope.providerVariant(UUID().uuidString)
                    CookieHeaderCache.store(
                        provider: .cursor,
                        scope: scope,
                        cookieHeader: "fixtureSession=original",
                        sourceLabel: "Original")
                    let observation = CookieHeaderCache.observeForConditionalMutation(
                        provider: .cursor,
                        scope: scope)
                    let gate = CookieHeaderCache.beginConditionalMutationGate(provider: .cursor, scope: scope)

                    #expect(!CookieHeaderCache.storeIfObservationCurrent(
                        provider: .cursor,
                        scope: scope,
                        expected: observation,
                        cookieHeader: "fixtureSession=background-during-login",
                        sourceLabel: "Background"))
                    #expect(CookieHeaderCache.load(provider: .cursor, scope: scope)?.cookieHeader ==
                        "fixtureSession=original")
                    CookieHeaderCache.endConditionalMutationGate(gate)
                }
            }
        }
    }

    private func withIsolatedCookieCache<T>(_ operation: () -> T) -> T {
        KeychainCacheStore.withServiceOverrideForTesting("cookie-conditional-\(UUID().uuidString)") {
            let legacyBase = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
            return CookieHeaderCache.withLegacyBaseURLOverrideForTesting(legacyBase) {
                KeychainCacheStore.setTestStoreForTesting(true)
                defer { KeychainCacheStore.setTestStoreForTesting(false) }
                return operation()
            }
        }
    }
}
