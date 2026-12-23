import Foundation
import Testing
@testable import CodexBarCore

@Suite(.serialized)
struct ClaudeOAuthPendingCacheClearStoreTests {
    @Test
    func `new unlocked invalidation rejects a completed transaction`() throws {
        let key = "pending"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let domain = root.appendingPathComponent("preferences").path
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ClaudeOAuthPendingCacheClearUserDefaultsStore(
            domain: domain, key: key, lockURL: root.appendingPathComponent("cache.lock"))
        store.markPending(profileIdentifier: "profile")
        let fallbackKey = key + ".unlocked-profile.profile"
        let committed = store.withCacheTransaction(profileIdentifier: "profile") { pending in
            pending = false
            defaults.set("newer-invalidation", forKey: fallbackKey)
            defaults.synchronize()
        }
        #expect(!committed)
        #expect(store.isPending(profileIdentifier: "profile"))
        #expect(defaults.string(forKey: fallbackKey) == "newer-invalidation")
    }

    @Test(arguments: [false, true])
    func `failed write generation survives reload and changes on invalidation`(legacy: Bool) throws {
        let key = "pending"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let domain = root.appendingPathComponent("preferences").path
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { try? FileManager.default.removeItem(at: root) }
        if legacy {
            defaults.set(true, forKey: key)
            defaults.synchronize()
        }
        let first = ClaudeOAuthPendingCacheClearUserDefaultsStore(
            domain: domain, key: key, lockURL: root.appendingPathComponent("cache.lock"))
        let second = ClaudeOAuthPendingCacheClearUserDefaultsStore(
            domain: domain, key: key, lockURL: root.appendingPathComponent("cache.lock"))
        first.withCacheTransaction(profileIdentifier: "profile", includingGeneration: { pending, cleanup, recheck, id in
            #expect(id == nil)
            pending = true
            cleanup = false
            recheck = false
            id = "fixture-write-generation"
        })
        second.withCacheTransaction(profileIdentifier: "profile", includingGeneration: { pending, _, _, id in
            #expect(pending)
            #expect(id == "fixture-write-generation")
            id = nil
        })
        first.withCacheTransaction(profileIdentifier: "profile", includingGeneration: { pending, _, _, id in
            #expect(pending)
            #expect(id != nil)
            #expect(id != "fixture-write-generation")
            pending = false
        })
        #expect(!second.isPending)
    }

    @Test
    func `legacy ownership recheck persists for only its invalidated profile`() throws {
        let key = "pending"
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        let domain = tempDirectory.appendingPathComponent("preferences").path
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        let lockURL = tempDirectory.appendingPathComponent("cache.lock")
        let store = ClaudeOAuthPendingCacheClearUserDefaultsStore(
            domain: domain,
            key: key,
            lockURL: lockURL)
        store.withCacheTransaction(
            profileIdentifier: "profile-a",
            includingLegacyState: { profilePending, legacyCleanupPending, legacyRecheckPending in
                #expect(!profilePending)
                #expect(!legacyCleanupPending)
                #expect(!legacyRecheckPending)
                legacyRecheckPending = true
            })

        let reloadedStore = ClaudeOAuthPendingCacheClearUserDefaultsStore(
            domain: domain,
            key: key,
            lockURL: lockURL)
        #expect(reloadedStore.isPending(profileIdentifier: "profile-a"))
        #expect(!reloadedStore.isPending(profileIdentifier: "profile-b"))
        reloadedStore.withCacheTransaction(
            profileIdentifier: "profile-a",
            includingLegacyState: { profilePending, legacyCleanupPending, legacyRecheckPending in
                #expect(!profilePending)
                #expect(!legacyCleanupPending)
                #expect(legacyRecheckPending)
                legacyRecheckPending = false
            })
        #expect(!reloadedStore.isPending)
    }

    @Test
    func `profile lock failure remains owned by the invalidated profile`() throws {
        let key = "pending"
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        let blockedLockDirectory = tempDirectory.appendingPathComponent("not-a-directory")
        try Data().write(to: blockedLockDirectory)
        let domain = tempDirectory.appendingPathComponent("preferences").path
        let userDefaults = try #require(UserDefaults(suiteName: domain))
        defer { try? FileManager.default.removeItem(at: tempDirectory) }

        let store = ClaudeOAuthPendingCacheClearUserDefaultsStore(
            domain: domain,
            key: key,
            lockURL: blockedLockDirectory.appendingPathComponent("cache.lock"))
        store.markPending(profileIdentifier: "profile-a")
        userDefaults.synchronize()

        #expect(userDefaults.object(forKey: key) == nil)

        try FileManager.default.removeItem(at: blockedLockDirectory)
        try FileManager.default.createDirectory(at: blockedLockDirectory, withIntermediateDirectories: true)

        #expect(store.isPending(profileIdentifier: "profile-a"))
        #expect(!store.isPending(profileIdentifier: "profile-b"))
        store.withCacheTransaction(profileIdentifier: "profile-b") { pending in
            #expect(!pending)
        }
        #expect(store.isPending(profileIdentifier: "profile-a"))
        #expect(!store.isPending(profileIdentifier: "profile-b"))

        store.withCacheTransaction(profileIdentifier: "profile-a") { pending in
            #expect(pending)
            pending = false
        }
        #expect(!store.isPending)
    }
}
