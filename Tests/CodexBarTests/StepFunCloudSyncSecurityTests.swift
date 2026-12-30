import CloudKit
import CodexBarCore
import Foundation
import Testing
@testable import CodexBar

struct StepFunCloudSyncSecurityTests {
    @Test
    func `stepfun manual token stored in region is redacted from plaintext intent payload`() throws {
        let config = ProviderConfig(
            id: .stepfun,
            enabled: true,
            apiKey: "alice@example.invalid",
            cookieHeader: "secret-password",
            cookieSource: .manual,
            region: "Oasis-Token=top-secret-stepfun-token")

        let payload = ProviderIntentPayload(config: config)
        let encoded = try CanonicalSyncJSON.string(payload)
        let secretsDisabled = try ProviderIntentPayload.secretFields(for: config, includeSecrets: false)
        let secretsEnabled = try ProviderIntentPayload.secretFields(for: config, includeSecrets: true)

        #expect(CodexBarSyncSchema.currentVersion >= 2)
        #expect(payload.schemaVersion == CodexBarSyncSchema.currentVersion)
        #expect(payload.region == nil)
        #expect(!encoded.contains("top-secret-stepfun-token"))
        #expect(!encoded.contains("Oasis-Token"))
        #expect(secretsDisabled.isEmpty)
        #expect(secretsEnabled[ProviderIntentSecretField.manualToken.rawValue] ==
            "Oasis-Token=top-secret-stepfun-token")
    }

    @Test
    func `applying stepfun intent preserves local manual token when secret syncing is disabled`() throws {
        let local = ProviderConfig(
            id: .stepfun,
            enabled: false,
            cookieSource: .manual,
            region: "local-stepfun-secret")

        // Even an older client's plaintext payload with a region field must not clobber local StepFun tokens.
        let legacyRemote = try CanonicalSyncJSON.decode(
            ProviderIntentPayload.self,
            from: """
            {"schemaVersion":1,"provider":"stepfun","enabled":true,"region":"unencrypted-remote-token"}
            """)
        let appliedFromLegacy = try legacyRemote.applying(to: local, secretFields: [:]) { _, _ in true }
        #expect(appliedFromLegacy.enabled == true)
        #expect(appliedFromLegacy.region == "local-stepfun-secret")

        let currentRemote = ProviderIntentPayload(config: ProviderConfig(
            id: .stepfun,
            enabled: true,
            region: "remote-stepfun-secret"))
        let appliedWithoutSecrets = try currentRemote.applying(to: local, secretFields: [:]) { _, _ in true }
        #expect(appliedWithoutSecrets.region == "local-stepfun-secret")
    }

    @Test
    func `stepfun manual token syncs and clears via encrypted secret fields when enabled`() throws {
        let remoteConfig = ProviderConfig(
            id: .stepfun,
            enabled: true,
            cookieSource: .manual,
            region: "remote-stepfun-secret")
        let payload = ProviderIntentPayload(config: remoteConfig)
        let secrets = try ProviderIntentPayload.secretFields(for: remoteConfig, includeSecrets: true)

        let local = ProviderConfig(id: .stepfun, enabled: false, region: "old-local-secret")
        let applied = try payload.applying(to: local, secretFields: secrets) { _, _ in true }
        #expect(applied.region == "remote-stepfun-secret")

        let clearedConfig = ProviderConfig(id: .stepfun, enabled: true, region: nil)
        let clearSecrets = try ProviderIntentPayload.secretFields(
            for: clearedConfig,
            includeSecrets: true,
            previouslyUploadedFields: [ProviderIntentSecretField.manualToken.rawValue])
        #expect(clearSecrets[ProviderIntentSecretField.manualToken.rawValue]?.isEmpty == true)

        let cleared = try ProviderIntentPayload(config: clearedConfig)
            .applying(to: applied, secretFields: clearSecrets) { _, _ in true }
        #expect(cleared.region == nil)
    }

    @Test
    func `stepfun manual token edits mark provider sync content dirty`() throws {
        let previous = ProviderConfig(id: .stepfun, enabled: true, region: "token-a")
        let current = ProviderConfig(id: .stepfun, enabled: true, region: "token-b")
        #expect(try CloudSyncDirtyState.providerSyncContentChanged(
            from: previous,
            previousSuppressedEnableIntents: [],
            to: current,
            currentSuppressedEnableIntents: []))
    }

    @Test
    func `providers without manualTokenField continue syncing plaintext region`() throws {
        let remote = ProviderConfig(id: .minimax, enabled: true, region: "cn")
        let payload = ProviderIntentPayload(config: remote)
        let secrets = try ProviderIntentPayload.secretFields(for: remote, includeSecrets: true)

        #expect(payload.region == "cn")
        #expect(secrets[ProviderIntentSecretField.manualToken.rawValue] == nil)

        let local = ProviderConfig(id: .minimax, enabled: false, region: "global")
        let applied = try payload.applying(to: local, secretFields: [:]) { _, _ in true }
        #expect(applied.region == "cn")
    }

    @Test
    @MainActor
    func `sync engine retains uploaded manualToken field name across system-fields persistence for deletion`() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("StepFunCloudSyncSecurityTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let syncFileURL = directory.appendingPathComponent("engine-state.json")
        let persistence = CloudSyncPersistence(fileURL: syncFileURL)
        let settings = testSettingsStore(
            suiteName: "StepFunCloudSyncSecurityTests",
            userDefaults: InMemoryUserDefaults(),
            keychainAccessPolicy: .init(setDisabled: { _ in }, isExplicitlyDisabled: { true }))
        let initialEngine = CloudSyncEngine(
            settings: settings,
            state: CloudSyncState(),
            persistence: persistence)

        let uploadedConfig = ProviderConfig(
            id: .stepfun,
            enabled: true,
            cookieSource: .manual,
            region: "Oasis-Token=persisted-secret")
        let uploadedRecord = try #require(
            initialEngine.preparedProviderIntentRecord(for: uploadedConfig, includeSecrets: true))
        #expect((uploadedRecord["schemaVersion"] as? NSNumber)?.intValue == CodexBarSyncSchema.currentVersion)
        #expect(uploadedRecord.encryptedValues[ProviderIntentSecretField.manualToken.rawValue] as? String ==
            "Oasis-Token=persisted-secret")

        // Simulate CloudKit save confirmation: only system fields and metadata (never secret values) persist.
        var envelope = persistence.load()
        CloudSyncPersistence.cacheSystemFields(of: uploadedRecord, in: &envelope)
        try persistence.save(envelope)

        let persistedText = try String(contentsOf: syncFileURL, encoding: .utf8)
        #expect(!persistedText.contains("persisted-secret"))
        #expect(persistence.load().recordMetadata[uploadedRecord.recordID.recordName]?.uploadedSecretFields ==
            [ProviderIntentSecretField.manualToken.rawValue])

        // Reconstruct engine from disk (record decoded from system fields has empty encryptedValues).
        let relaunchedEngine = CloudSyncEngine(
            settings: settings,
            state: CloudSyncState(),
            persistence: persistence)
        let clearedConfig = ProviderConfig(id: .stepfun, enabled: true, cookieSource: .manual, region: nil)
        let deletionRecord = try #require(
            relaunchedEngine.preparedProviderIntentRecord(for: clearedConfig, includeSecrets: true))
        #expect(
            (deletionRecord.encryptedValues[ProviderIntentSecretField.manualToken.rawValue] as? String)?
                .isEmpty == true)

        let payloadString = try #require(deletionRecord["payload"] as? String)
        let decodedPayload = try CanonicalSyncJSON.decode(ProviderIntentPayload.self, from: payloadString)
        let secretFields = Dictionary(uniqueKeysWithValues: deletionRecord.encryptedValues.allKeys().compactMap { key in
            (deletionRecord.encryptedValues[key] as? String).map { (key, $0) }
        })
        let applied = try decodedPayload.applying(to: uploadedConfig, secretFields: secretFields) { _, _ in true }
        #expect(applied.region == nil)

        // Confirming the deletion save clears the persisted uploaded-field marker.
        var postDeleteEnvelope = persistence.load()
        CloudSyncPersistence.cacheSystemFields(of: deletionRecord, in: &postDeleteEnvelope)
        try persistence.save(postDeleteEnvelope)
        #expect(persistence.load().recordMetadata[deletionRecord.recordID.recordName]?.uploadedSecretFields == nil)
    }
}
