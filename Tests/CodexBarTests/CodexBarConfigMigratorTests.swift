import Foundation
import Testing
@testable import CodexBar
@testable import CodexBarCore

@Suite(.serialized)
struct CodexBarConfigMigratorTests {
    @Test
    func `first launch preserves legacy order toggles and cookie precedence in saved bytes`() throws {
        let store = testConfigStore(suiteName: "legacy-order-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent()) }
        let defaults = InMemoryUserDefaults(values: [
            "providerOrder": ["claude", "unknown", "claude", "codex"],
            "providerToggles": ["claude": false, "codex": true],
            "codexCookieSource": "manual",
            "openAIWebAccessEnabled": false,
        ])
        var expected = CodexBarConfig.makeDefault().normalized()
        var claude = try #require(expected.providerConfig(for: .claude))
        claude.enabled = false
        claude.claudeResetCreditsVisibilityMigrated = true
        var codex = try #require(expected.providerConfig(for: .codex))
        codex.enabled = true
        codex.cookieSource = .manual
        expected.providers = [claude, codex] + expected.providers.filter { $0.id != .claude && $0.id != .codex }

        let stores = Self.legacyStores(secrets: CountingLegacySecretStore(), accountStore: CountingTokenAccountStore())
        _ = try Self.migrate(configStore: store, defaults: defaults, stores: stores)
        #expect(try Data(contentsOf: store.fileURL) == store.encodedData(for: expected))
    }

    @Test
    func `startup migration preserves a concurrent secret rotation without clearing legacy stores`() throws {
        let store = testConfigStore(suiteName: "migration-race-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent()) }
        let original = CodexBarConfig.makeDefault()
        try store.save(original)
        var rotated = original
        var provider = try #require(rotated.providerConfig(for: .fireworks))
        provider.pluginSecrets = ["TOKEN": "synthetic-rotated"]
        rotated.setProviderConfig(provider)
        let secrets = CountingLegacySecretStore(token: "synthetic-legacy")
        secrets.beforeNextLoad = { try store.save(rotated) }
        let result = try CodexBarConfigMigrator.loadOrMigrate(
            configStore: store,
            userDefaults: InMemoryUserDefaults(),
            keychainAccessDisabled: false,
            stores: Self.legacyStores(secrets: secrets, accountStore: CountingTokenAccountStore()))
        #expect(try store.load()?.providerConfig(for: .fireworks)?.pluginSecrets?["TOKEN"] == "synthetic-rotated")
        #expect(result.config.providerConfig(for: .fireworks)?.pluginSecrets?["TOKEN"] == "synthetic-rotated")
        #expect(secrets.clearAttempts == 0)
    }

    @Test
    func `completed legacy migrations erase retired Antigravity accounts in each config file`() throws {
        let defaults = InMemoryUserDefaults(values: [CodexBarConfigMigrator.legacyMigrationCompletedKey: true])
        let stores = Self.legacyStores(secrets: CountingLegacySecretStore(), accountStore: CountingTokenAccountStore())
        let account = ProviderTokenAccount(
            id: UUID(), label: "Retired", token: "synthetic-retired", addedAt: 0, lastUsed: nil)
        var claude = ProviderConfig(id: .claude)
        claude.claudeResetCreditsVisibilityMigrated = true
        let raw = CodexBarConfig(providers: [
            ProviderConfig(
                id: .antigravity,
                source: .oauth,
                tokenAccounts: ProviderTokenAccountData(version: 1, accounts: [account], activeIndex: 0)),
            claude,
        ])
        for _ in 0..<2 {
            let store = testConfigStore(suiteName: "antigravity-retirement-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent()) }
            try FileManager.default.createDirectory(
                at: store.fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            try raw.encodedData().write(to: store.fileURL)
            _ = try Self.migrate(configStore: store, defaults: defaults, stores: stores)
            let saved = try CodexBarConfig.decode(from: Data(contentsOf: store.fileURL))
            #expect(saved.providerConfig(for: .antigravity)?.source == .auto)
            #expect(saved.providerConfig(for: .antigravity)?.tokenAccounts == nil)
        }
    }

    @Test
    func `shared legacy migration preserves provider fields and configured values`() throws {
        let defaults = InMemoryUserDefaults(values: [
            "minimaxAPIRegion": "cn",
            "opencodeWorkspaceID": "legacy-workspace",
        ])
        let store = testConfigStore(suiteName: "shared-legacy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: store.fileURL.deletingLastPathComponent()) }
        var config = CodexBarConfig.makeDefault()
        config.setProviderConfig(ProviderConfig(id: .minimax, apiKey: "configured-token"))
        config.setProviderConfig(ProviderConfig(id: .opencode, workspaceID: "configured-workspace"))
        try store.save(config)
        let secrets = CountingLegacySecretStore(token: "  fixture-legacy-token  ")
        let migrated = try Self.migrate(
            configStore: store,
            defaults: defaults,
            stores: Self.legacyStores(secrets: secrets, accountStore: CountingTokenAccountStore()))

        #expect(migrated.providerConfig(for: .minimax)?.apiKey == "configured-token")
        #expect(migrated.providerConfig(for: .minimax)?.region == "cn")
        #expect(migrated.providerConfig(for: .minimax)?.cookieHeader == "fixture-legacy-token")
        #expect(migrated.providerConfig(for: .opencode)?.workspaceID == "configured-workspace")
        #expect(migrated.providerConfig(for: .opencode)?.cookieHeader == "fixture-legacy-token")
        #expect(migrated.providerConfig(for: .kimi)?.cookieHeader == "fixture-legacy-token")
    }

    @Test
    @MainActor
    func `queued writes cannot replace a repair after a failed reload`() async throws {
        let configStore = testConfigStore(suiteName: "queued-repair-\(UUID().uuidString)")
        let directory = configStore.fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try configStore.save(CodexBarConfig.makeDefault())
        let secrets = CountingLegacySecretStore()
        let settings = SettingsStore(
            userDefaults: InMemoryUserDefaults(),
            configStore: configStore,
            zaiTokenStore: secrets,
            syntheticTokenStore: secrets,
            codexCookieStore: secrets,
            claudeCookieStore: secrets,
            cursorCookieStore: secrets,
            opencodeCookieStore: secrets,
            factoryCookieStore: secrets,
            minimaxCookieStore: secrets,
            minimaxAPITokenStore: secrets,
            kimiTokenStore: secrets,
            augmentCookieStore: secrets,
            ampCookieStore: secrets,
            copilotTokenStore: secrets,
            tokenAccountStore: CountingTokenAccountStore(),
            performInitialProviderDetection: false)
        let barrier = AsyncStream<Void>.makeStream()
        defer { barrier.continuation.finish() }
        settings.configPersistWriteTask = Task.detached { for await _ in barrier.stream {} }
        settings._test_configPersistenceUsesDebounce = true
        settings.updateProviderConfig(provider: .claude) { $0.apiKey = "fixture-queued-old-token" }
        let queued = try #require(settings.persistPendingConfigForTermination())

        try Data(#"{"version":1,"providers":["#.utf8).write(to: configStore.fileURL)
        settings.reloadConfig(reason: "fixture-corruption", origin: .localFile)
        var repaired = CodexBarConfig.makeDefault()
        repaired.setProviderConfig(ProviderConfig(id: .claude, apiKey: "fixture-queued-repaired-token"))
        try configStore.save(repaired)
        settings.reloadConfig(reason: "fixture-repair", origin: .localFile)

        barrier.continuation.finish()
        await queued.value
        #expect(try configStore.load()?.providerConfig(for: .claude)?.apiKey == "fixture-queued-repaired-token")
        settings.updateProviderConfig(provider: .claude) { $0.enabled = false }
        await settings.configPersistTask?.value
        #expect(try configStore.load()?.providerConfig(for: .claude)?.apiKey == "fixture-queued-repaired-token")
    }

    @Test
    @MainActor
    func `failed runtime reload preserves repaired config until a successful reload`() async throws {
        let configStore = testConfigStore(suiteName: "corrupt-reload-\(UUID().uuidString)")
        let directory = configStore.fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try configStore.save(CodexBarConfig.makeDefault())
        let secrets = CountingLegacySecretStore()
        let settings = SettingsStore(
            userDefaults: InMemoryUserDefaults(),
            configStore: configStore,
            zaiTokenStore: secrets,
            syntheticTokenStore: secrets,
            codexCookieStore: secrets,
            claudeCookieStore: secrets,
            cursorCookieStore: secrets,
            opencodeCookieStore: secrets,
            factoryCookieStore: secrets,
            minimaxCookieStore: secrets,
            minimaxAPITokenStore: secrets,
            kimiTokenStore: secrets,
            augmentCookieStore: secrets,
            ampCookieStore: secrets,
            copilotTokenStore: secrets,
            tokenAccountStore: CountingTokenAccountStore(),
            performInitialProviderDetection: false)
        settings._test_configPersistenceUsesDebounce = true
        settings.updateProviderConfig(provider: .claude) { $0.enabled = false }
        try Data(#"{"version":1,"providers":["#.utf8).write(to: configStore.fileURL)
        settings.reloadConfig(reason: "fixture-corruption", origin: .localFile)

        var repaired = CodexBarConfig.makeDefault()
        repaired.setProviderConfig(ProviderConfig(id: .claude, apiKey: "fixture-runtime-repaired-token"))
        try configStore.save(repaired)
        settings.updateProviderConfig(provider: .claude) { $0.enabled = true }
        #expect(settings.persistPendingConfigForTermination() == nil)
        await settings.configPersistTask?.value
        #expect(try configStore.load()?.providerConfig(for: .claude)?.apiKey == "fixture-runtime-repaired-token")

        settings.reloadConfig(reason: "fixture-repair", origin: .localFile)
        settings.updateProviderConfig(provider: .claude) { $0.enabled = false }
        await settings.configPersistTask?.value
        #expect(try configStore.load()?.providerConfig(for: .claude)?.apiKey == "fixture-runtime-repaired-token")
        #expect(try configStore.load()?.providerConfig(for: .claude)?.enabled == false)
    }

    @Test
    func `persistence preserves a config that became unreadable after loading`() throws {
        let configStore = testConfigStore(suiteName: "corrupt-save-\(UUID().uuidString)")
        let directory = configStore.fileURL.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: directory) }
        try configStore.save(CodexBarConfig.makeDefault())
        let loaded = try #require(try configStore.load())
        let corrupt = Data(#"{"version":1,"providers":["#.utf8)
        try corrupt.write(to: configStore.fileURL)

        #expect(throws: (any Error).self) {
            try SettingsStore.writeConfig(
                loaded,
                to: configStore,
                watcher: nil,
                permit: SettingsConfigPersistenceCoordinator().makeWritePermit())
        }
        #expect(try Data(contentsOf: configStore.fileURL) == corrupt)
    }

    @Test
    @MainActor
    func `settings startup and edits cannot overwrite a corrupt config`() throws {
        let defaults = InMemoryUserDefaults()
        let configStore = testConfigStore(suiteName: "corrupt-startup-\(UUID().uuidString)")
        let directory = configStore.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let corrupt = Data(#"{"version":1,"providers":["#.utf8)
        try corrupt.write(to: configStore.fileURL)
        let secrets = CountingLegacySecretStore()
        let settings = SettingsStore(
            userDefaults: defaults,
            configStore: configStore,
            zaiTokenStore: secrets,
            syntheticTokenStore: secrets,
            codexCookieStore: secrets,
            claudeCookieStore: secrets,
            cursorCookieStore: secrets,
            opencodeCookieStore: secrets,
            factoryCookieStore: secrets,
            minimaxCookieStore: secrets,
            minimaxAPITokenStore: secrets,
            kimiTokenStore: secrets,
            augmentCookieStore: secrets,
            ampCookieStore: secrets,
            copilotTokenStore: secrets,
            tokenAccountStore: CountingTokenAccountStore(),
            performInitialProviderDetection: false)
        #expect(!settings.openAIWebAccessEnabled)
        #expect(try Data(contentsOf: configStore.fileURL) == corrupt)
        settings.updateProviderConfig(provider: .claude) { $0.enabled = true }
        #expect(try Data(contentsOf: configStore.fileURL) == corrupt)

        try Data().write(to: configStore.fileURL)
        settings.reloadConfig(reason: "incomplete-repair", origin: .localFile)
        var repaired = CodexBarConfig.makeDefault()
        repaired.setProviderConfig(ProviderConfig(id: .claude, apiKey: "fixture-repaired-token"))
        try configStore.save(repaired)
        settings.updateProviderConfig(provider: .claude) { $0.enabled = false }
        #expect(try configStore.load()?.providerConfig(for: .claude)?.apiKey == "fixture-repaired-token")

        settings.reloadConfig(reason: "fixture-repair", origin: .localFile)
        settings.updateProviderConfig(provider: .claude) { $0.enabled = true }
        #expect(try configStore.load()?.providerConfig(for: .claude)?.apiKey == "fixture-repaired-token")
        #expect(try configStore.load()?.providerConfig(for: .claude)?.enabled == true)
    }

    @Test
    func `corrupt config is preserved without reading or clearing legacy stores`() throws {
        let defaults = InMemoryUserDefaults(values: ["showOptionalCreditsAndExtraUsage": false])
        let configStore = testConfigStore(suiteName: "corrupt-config-\(UUID().uuidString)")
        let directory = configStore.fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let corrupt = Data(#"{"providers":[{"id":"claude","apiKey":"fixture-secret"}],"version":1"#.utf8)
        try corrupt.write(to: configStore.fileURL)
        let secrets = CountingLegacySecretStore(token: "fixture-legacy-token")
        let accounts = CountingTokenAccountStore()
        let stores = Self.legacyStores(secrets: secrets, accountStore: accounts)

        #expect(throws: (any Error).self) {
            try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)
        }

        #expect(try Data(contentsOf: configStore.fileURL) == corrupt)
        #expect(secrets.loadCount == 0)
        #expect(secrets.clearAttempts == 0)
        #expect(accounts.loadCount == 0)
        #expect(!defaults.bool(forKey: Self.legacyMigrationCompletedKey))

        var repaired = CodexBarConfig.makeDefault()
        repaired.setProviderConfig(ProviderConfig(id: .claude, apiKey: "fixture-repaired-token"))
        try configStore.save(repaired)
        let migrated = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)
        #expect(migrated.providerConfig(for: .claude)?.apiKey == "fixture-repaired-token")
        #expect(migrated.providerConfig(for: .zai)?.apiKey == "fixture-legacy-token")
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey))
    }

    @Test(arguments: [false, true])
    @MainActor
    func `settings applies stored keychain policy before legacy migration`(disabled: Bool) throws {
        let suite = "CodexBarConfigMigratorTests-keychain-startup-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(disabled, forKey: "debugDisableKeychainAccess")

        let previousOverride = KeychainAccessGate.currentOverrideForTesting
        defer {
            if let previousOverride {
                KeychainAccessGate.isDisabled = previousOverride
            } else {
                KeychainAccessGate.resetOverrideForTesting()
            }
        }
        KeychainAccessGate.isDisabled = !disabled
        let secrets = CountingLegacySecretStore()
        let store = SettingsStore(
            userDefaults: defaults,
            configStore: testConfigStore(suiteName: suite),
            zaiTokenStore: secrets,
            syntheticTokenStore: secrets,
            codexCookieStore: secrets,
            claudeCookieStore: secrets,
            cursorCookieStore: secrets,
            opencodeCookieStore: secrets,
            factoryCookieStore: secrets,
            minimaxCookieStore: secrets,
            minimaxAPITokenStore: secrets,
            kimiTokenStore: secrets,
            augmentCookieStore: secrets,
            ampCookieStore: secrets,
            copilotTokenStore: secrets,
            tokenAccountStore: CountingTokenAccountStore(),
            keychainAccessPolicy: .live,
            performInitialProviderDetection: false)

        #expect(store.debugDisableKeychainAccess == disabled)
        #expect(!secrets.keychainAccessOverridesAtLoad.isEmpty)
        #expect(secrets.keychainAccessOverridesAtLoad.allSatisfy { $0 == disabled })
    }

    @Test
    func `legacy Moonshot key is bound to its selected region`() throws {
        let suite = "CodexBarConfigMigratorTests-moonshot-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let configStore = testConfigStore(suiteName: suite)
        var config = CodexBarConfig.makeDefault()
        config.setProviderConfig(ProviderConfig(
            id: .moonshot,
            apiKey: "legacy-china-token",
            region: MoonshotRegion.china.rawValue))
        try configStore.save(config)

        let migrated = try CodexBarConfigMigrator.loadOrMigrate(
            configStore: configStore,
            userDefaults: defaults,
            keychainAccessDisabled: false,
            stores: Self.legacyStores(
                secrets: CountingLegacySecretStore(),
                accountStore: CountingTokenAccountStore()))

        #expect(migrated.config.providerConfig(for: .moonshot)?.apiKeyRegion == MoonshotRegion.china.rawValue)
        #expect(try configStore.load()?.providerConfig(for: .moonshot)?.apiKeyRegion == MoonshotRegion.china.rawValue)
    }

    @Test
    func `legacy secret migration completion flag skips repeated scans`() throws {
        let suite = "CodexBarConfigMigratorTests-skip-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let secrets = CountingLegacySecretStore()
        let accountStore = CountingTokenAccountStore()
        let stores = Self.legacyStores(secrets: secrets, accountStore: accountStore)
        let configStore = testConfigStore(suiteName: suite)

        _ = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)

        let firstSecretLoads = secrets.loadCount
        let firstAccountLoads = accountStore.loadCount
        #expect(firstSecretLoads > 0)
        #expect(firstAccountLoads == 1)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey) == true)

        _ = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)

        #expect(secrets.loadCount == firstSecretLoads)
        #expect(accountStore.loadCount == firstAccountLoads)
    }

    @Test
    func `legacy migration completion waits for successful cleanup`() throws {
        let suite = "CodexBarConfigMigratorTests-cleanup-failure-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let secrets = CountingLegacySecretStore(token: "legacy-token", throwOnStore: true)
        let accountStore = CountingTokenAccountStore()
        let stores = Self.legacyStores(secrets: secrets, accountStore: accountStore)
        let configStore = testConfigStore(suiteName: suite)

        _ = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)

        let firstSecretLoads = secrets.loadCount
        #expect(firstSecretLoads > 0)
        #expect(secrets.clearAttempts > 0)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey) == false)

        secrets.throwOnStore = false
        _ = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)

        #expect(secrets.loadCount > firstSecretLoads)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey) == true)
    }

    @Test
    func `legacy stores are kept when migrated config save fails`() throws {
        let suite = "CodexBarConfigMigratorTests-save-failure-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-tests", isDirectory: true)
            .appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let blockedDirectory = base.appendingPathComponent("blocked")
        try Data("not a directory".utf8).write(to: blockedDirectory)

        let secrets = CountingLegacySecretStore(token: "legacy-token")
        let accountStore = CountingTokenAccountStore()
        let stores = Self.legacyStores(secrets: secrets, accountStore: accountStore)
        let configStore = CodexBarConfigStore(
            fileURL: blockedDirectory.appendingPathComponent("config.json"))

        _ = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)

        #expect(secrets.clearAttempts == 0)
        #expect(try secrets.loadToken() == "legacy-token")
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey) == false)

        try FileManager.default.removeItem(at: blockedDirectory)
        _ = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)

        #expect(secrets.clearAttempts > 0)
        #expect(try secrets.loadToken() == nil)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey) == true)
    }

    @Test
    func `all legacy load failures defer cleanup and retry on the next launch`() throws {
        let suite = "CodexBarConfigMigratorTests-load-failure-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let secrets = CountingLegacySecretStore(throwOnLoad: true)
        let accountStore = CountingTokenAccountStore(throwOnLoad: true)
        let stores = Self.legacyStores(secrets: secrets, accountStore: accountStore)
        let configStore = testConfigStore(suiteName: suite)

        _ = try CodexBarConfigMigrator.loadOrMigrate(
            configStore: configStore,
            userDefaults: defaults,
            keychainAccessDisabled: false,
            stores: stores)

        let failedSecretLoads = secrets.loadCount
        let failedAccountLoads = accountStore.loadCount
        #expect(failedSecretLoads > 0)
        #expect(failedAccountLoads == 1)
        #expect(secrets.clearAttempts == 0)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey) == false)

        secrets.throwOnLoad = false
        accountStore.throwOnLoad = false
        _ = try CodexBarConfigMigrator.loadOrMigrate(
            configStore: configStore,
            userDefaults: defaults,
            keychainAccessDisabled: false,
            stores: stores)

        #expect(secrets.loadCount > failedSecretLoads)
        #expect(accountStore.loadCount > failedAccountLoads)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey))
    }

    @Test
    func `mixed legacy load results persist successes without clearing until retry succeeds`() throws {
        let suite = "CodexBarConfigMigratorTests-mixed-load-failure-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let readableSecrets = CountingLegacySecretStore(token: "legacy-token")
        let unreadableSecrets = CountingLegacySecretStore(throwOnLoad: true)
        let accountStore = CountingTokenAccountStore()
        let stores = Self.legacyStores(
            secrets: readableSecrets,
            accountStore: accountStore,
            syntheticTokenStore: unreadableSecrets)
        let configStore = testConfigStore(suiteName: suite)

        let first = try CodexBarConfigMigrator.loadOrMigrate(
            configStore: configStore,
            userDefaults: defaults,
            keychainAccessDisabled: false,
            stores: stores)

        #expect(first.config.providerConfig(for: .zai)?.apiKey == "legacy-token")
        #expect(try configStore.load()?.providerConfig(for: .zai)?.apiKey == "legacy-token")
        #expect(readableSecrets.clearAttempts == 0)
        #expect(unreadableSecrets.clearAttempts == 0)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey) == false)

        let firstUnreadableLoadCount = unreadableSecrets.loadCount
        unreadableSecrets.throwOnLoad = false
        _ = try CodexBarConfigMigrator.loadOrMigrate(
            configStore: configStore,
            userDefaults: defaults,
            keychainAccessDisabled: false,
            stores: stores)

        #expect(unreadableSecrets.loadCount > firstUnreadableLoadCount)
        #expect(readableSecrets.clearAttempts > 0)
        #expect(unreadableSecrets.clearAttempts > 0)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey))
    }

    private static let legacyMigrationCompletedKey = "codexbar.legacySecretsMigrationCompleted"

    @Test(arguments: [false, true])
    func `disabled keychain migration preserves sources and retries after access returns`(
        hidesToken: Bool) throws
    {
        let suite = "CodexBarConfigMigratorTests-deferred-keychain-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("fixture-cookie=manual", forKey: "kimiManualCookieHeader")
        let configStore = testConfigStore(suiteName: suite)
        let secrets = CountingLegacySecretStore(token: "legacy-fixture-token")
        secrets.hideTokenOnLoad = hidesToken
        let stores = Self.legacyStores(secrets: secrets, accountStore: CountingTokenAccountStore())

        let deferred = try CodexBarConfigMigrator.loadOrMigrate(
            configStore: configStore,
            userDefaults: defaults,
            keychainAccessDisabled: true,
            stores: stores)

        #expect(deferred.config.providerConfig(for: .kimi)?.cookieHeader != nil)
        #expect(try configStore.load()?.providerConfig(for: .kimi)?.cookieHeader != nil)
        #expect(!defaults.bool(forKey: Self.legacyMigrationCompletedKey))
        #expect(secrets.clearAttempts == 0)

        secrets.hideTokenOnLoad = false
        let recovered = try Self.migrate(configStore: configStore, defaults: defaults, stores: stores)

        #expect(recovered.providerConfig(for: .zai)?.apiKey == "legacy-fixture-token")
        #expect(try configStore.load()?.providerConfig(for: .zai)?.apiKey == "legacy-fixture-token")
        #expect(secrets.clearAttempts > 0)
        #expect(try secrets.loadToken() == nil)
        #expect(defaults.bool(forKey: Self.legacyMigrationCompletedKey))
    }

    private static func migrate(
        configStore: CodexBarConfigStore,
        defaults: UserDefaults,
        stores: CodexBarConfigMigrator.LegacyStores) throws -> CodexBarConfig
    {
        try CodexBarConfigMigrator.loadOrMigrate(
            configStore: configStore,
            userDefaults: defaults,
            keychainAccessDisabled: false,
            stores: stores).config
    }

    private static func legacyStores(
        secrets: CountingLegacySecretStore,
        accountStore: CountingTokenAccountStore,
        syntheticTokenStore: CountingLegacySecretStore? = nil) -> CodexBarConfigMigrator.LegacyStores
    {
        CodexBarConfigMigrator.LegacyStores(
            zaiTokenStore: secrets,
            syntheticTokenStore: syntheticTokenStore ?? secrets,
            codexCookieStore: secrets,
            claudeCookieStore: secrets,
            cursorCookieStore: secrets,
            opencodeCookieStore: secrets,
            factoryCookieStore: secrets,
            minimaxCookieStore: secrets,
            minimaxAPITokenStore: secrets,
            kimiTokenStore: secrets,
            augmentCookieStore: secrets,
            ampCookieStore: secrets,
            copilotTokenStore: secrets,
            tokenAccountStore: accountStore)
    }
}

private final class CountingLegacySecretStore: ZaiTokenStoring, SyntheticTokenStoring, CookieHeaderStoring,
    MiniMaxCookieStoring, MiniMaxAPITokenStoring, KimiTokenStoring,
    CopilotTokenStoring,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var token: String?
    var throwOnLoad: Bool
    var throwOnStore: Bool
    var hideTokenOnLoad = false
    var beforeNextLoad: (() throws -> Void)?
    private(set) var loadCount = 0
    private(set) var clearAttempts = 0
    private(set) var keychainAccessOverridesAtLoad: [Bool?] = []

    init(token: String? = nil, throwOnLoad: Bool = false, throwOnStore: Bool = false) {
        self.token = token
        self.throwOnLoad = throwOnLoad
        self.throwOnStore = throwOnStore
    }

    func loadToken() throws -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        let beforeLoad = self.beforeNextLoad
        self.beforeNextLoad = nil
        try beforeLoad?()
        self.loadCount += 1
        self.keychainAccessOverridesAtLoad.append(KeychainAccessGate.currentOverrideForTesting)
        if self.throwOnLoad {
            throw TestStoreError.loadFailed
        }
        return self.hideTokenOnLoad ? nil : self.token
    }

    func storeToken(_ token: String?) throws {
        try self.store(token)
    }

    func loadCookieHeader() throws -> String? {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.loadCount += 1
        self.keychainAccessOverridesAtLoad.append(KeychainAccessGate.currentOverrideForTesting)
        if self.throwOnLoad {
            throw TestStoreError.loadFailed
        }
        return self.hideTokenOnLoad ? nil : self.token
    }

    func storeCookieHeader(_ header: String?) throws {
        try self.store(header)
    }

    private func store(_ value: String?) throws {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.clearAttempts += value == nil ? 1 : 0
        if self.throwOnStore {
            throw TestStoreError.storeFailed
        }
        self.token = value
    }
}

private final class CountingTokenAccountStore: ProviderTokenAccountStoring, @unchecked Sendable {
    private let lock = NSLock()
    var throwOnLoad: Bool
    private(set) var loadCount = 0

    init(throwOnLoad: Bool = false) {
        self.throwOnLoad = throwOnLoad
    }

    func loadAccounts() throws -> [UsageProvider: ProviderTokenAccountData] {
        self.lock.lock()
        defer { self.lock.unlock() }
        self.loadCount += 1
        if self.throwOnLoad {
            throw TestStoreError.loadFailed
        }
        return [:]
    }

    func storeAccounts(_: [UsageProvider: ProviderTokenAccountData]) throws {}

    func ensureFileExists() throws -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("codexbar-empty-accounts.json")
    }
}

private enum TestStoreError: Error {
    case loadFailed
    case storeFailed
}
