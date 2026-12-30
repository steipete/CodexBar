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
}
