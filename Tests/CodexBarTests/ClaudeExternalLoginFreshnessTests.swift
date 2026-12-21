import Foundation
import Testing
@testable import CodexBarCore

#if os(macOS)
import LocalAuthentication
import Security

@Suite(ClaudeOAuthDefaultsFixtures())
struct ClaudeExternalLoginFreshnessTests {
    private static let failureDate = Date(timeIntervalSince1970: 1_600_000_000)
    private static let loginDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test
    func `new Keychain metadata replaces missing credentials without requesting the payload`() throws {
        try self.withFixture(directKeychainReadConsent: true) { _, environment, key in
            ClaudeOAuthDefaultsFixtures.defaults.set(Self.failureDate, forKey: key)
            self.withMetadata(Self.loginDate) {
                for _ in 0..<2 {
                    let error = self.loadError(environment)
                    #expect(error.localizedDescription.contains("Claude Code credentials changed"))
                    #expect(error.localizedDescription.contains("Refresh"))
                    #expect(!error.localizedDescription.contains("Run `claude`"))
                    #expect(ClaudeOAuthDefaultsFixtures.defaults.object(forKey: key) as? Date == Self.failureDate)
                }
            }
        }
    }

    @Test
    func `new Keychain metadata without direct read consent points to Claude settings`() throws {
        try self.withFixture(directKeychainReadConsent: false) { _, environment, key in
            ClaudeOAuthDefaultsFixtures.defaults.set(Self.failureDate, forKey: key)
            self.withMetadata(Self.loginDate) {
                for interaction in [ProviderInteraction.background, .userInitiated, .background] {
                    let error = ProviderInteractionContext.$current.withValue(interaction) {
                        self.loadError(environment) as? ClaudeOAuthUnreadableCredentialsError
                    }
                    #expect(error != nil)
                    let message = error?.localizedDescription ?? ""
                    #expect(ClaudeOAuthUnreadableCredentialsError.matches(description: message))
                    #expect(message.contains("CodexBar Settings → Providers → Claude"))
                    #expect(!message.contains("Refresh"))
                    #expect(!message.contains("Run `claude`"))
                    #expect(ClaudeOAuthDefaultsFixtures.defaults.object(forKey: key) as? Date == Self.failureDate)
                }
            }
        }
    }

    @Test
    func `newer credentials file still reports credentialsChanged when Keychain read consent is off`() throws {
        try self.withFixture(directKeychainReadConsent: false) { file, environment, _ in
            try Data("metadata only".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Self.loginDate], ofItemAtPath: file.path)
            self.withMetadata(Self.loginDate.addingTimeInterval(60)) {
                let error = ClaudeOAuthCredentialsStore.credentialChangeError(
                    since: Self.failureDate,
                    now: Self.loginDate.addingTimeInterval(120),
                    environment: environment)
                guard let credentialsError = error as? ClaudeOAuthCredentialsError,
                      case let .credentialsChanged(changedAt) = credentialsError
                else {
                    Issue.record("A newer credentials file does not need Keychain consent")
                    return
                }
                #expect(changedAt == Self.loginDate)
            }
        }
    }

    @Test(arguments: [nil, Self.failureDate, Self.failureDate.addingTimeInterval(-1), Date.distantFuture])
    func `absent older equal and future metadata do not claim a new login`(date: Date?) throws {
        try self.withFixture { _, environment, key in
            ClaudeOAuthDefaultsFixtures.defaults.set(Self.failureDate, forKey: key)
            self.withMetadata(date) {
                guard case ClaudeOAuthCredentialsError.notFound = self.loadError(environment) else {
                    Issue.record("Only a newer observed timestamp may replace the missing-credential error")
                    return
                }
            }
        }
    }

    @Test
    func `first failure records a baseline and readable credentials clear it`() throws {
        try self.withFixture { file, environment, key in
            _ = self.loadError(environment)
            #expect(ClaudeOAuthDefaultsFixtures.defaults.object(forKey: key) is Date)
            try Data("""
            {"claudeAiOauth":{"accessToken":"synthetic-external-login",
            "expiresAt":4102444800000,"scopes":["user:profile"]}}
            """.utf8).write(to: file)
            _ = try ClaudeOAuthCredentialsStore.loadRecord(environment: environment, allowKeychainPrompt: false)
            #expect(ClaudeOAuthDefaultsFixtures.defaults.object(forKey: key) == nil)
        }
    }

    @Test(arguments: [errSecInteractionNotAllowed, errSecAuthFailed, errSecItemNotFound])
    func `unavailable metadata fails soft without reading a credential`(queryStatus: OSStatus) throws {
        try self.withFixture { _, environment, key in
            ClaudeOAuthDefaultsFixtures.defaults.set(Self.failureDate, forKey: key)
            self.withMetadata(Self.loginDate, queryStatus: queryStatus) {
                guard case ClaudeOAuthCredentialsError.notFound = self.loadError(environment) else {
                    Issue.record("Failed metadata queries must not assert that a login happened")
                    return
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func `file mtime is available with Keychain disabled and custom profiles ignore the global item`(
        customProfile: Bool) throws
    {
        try self.withFixture(customProfile: customProfile) { file, environment, _ in
            try Data("not a credential payload".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Self.loginDate], ofItemAtPath: file.path)
            let metadataQuery: @Sendable ([String: Any]) -> (OSStatus, AnyObject?, Double) = { query in
                #expect(customProfile)
                #expect(query[kSecAttrService as String] as? String != "Claude Code-credentials")
                #expect(query[kSecReturnData as String] as? Bool != true)
                #expect(query[kSecUseAuthenticationContext as String] != nil)
                return (errSecItemNotFound, nil, 0)
            }
            KeychainAccessGate.withTaskOverrideForTesting(!customProfile) {
                ClaudeOAuthKeychainQueryTiming.$copyMatchingOverride.withValue(metadataQuery) {
                    #expect(ClaudeOAuthCredentialsStore.credentialModificationDates(environment: environment).file
                        == Self.loginDate)
                }
            }
        }
    }

    @Test
    func `freshness compares the file and every matching item without requiring a persistent reference`() throws {
        try self.withFixture(directKeychainReadConsent: true) { file, environment, _ in
            try Data("metadata only".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Self.failureDate], ofItemAtPath: file.path)
            self.withMetadata(Self.loginDate) {
                let dates = ClaudeOAuthCredentialsStore.credentialModificationDates(environment: environment)
                #expect(dates.file == Self.failureDate)
                #expect(dates.keychain == Self.loginDate)
            }
            try FileManager.default.setAttributes(
                [.modificationDate: Self.loginDate.addingTimeInterval(1)], ofItemAtPath: file.path)
            self.withMetadata(Self.loginDate) {
                let error = ClaudeOAuthCredentialsStore.credentialChangeError(
                    since: Self.failureDate, now: Date(), environment: environment)
                guard let credentials = error as? ClaudeOAuthCredentialsError,
                      case let .credentialsChanged(date) = credentials
                else {
                    Issue.record("Expected the newest credential date")
                    return
                }
                #expect(date == Self.loginDate.addingTimeInterval(1))
            }
        }
    }

    private func withFixture(
        customProfile: Bool = false,
        directKeychainReadConsent: Bool = false,
        operation: (URL, [String: String], String) throws -> Void) throws
    {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let directory = root.appendingPathComponent(customProfile ? "custom" : ".claude")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = directory.appendingPathComponent(".credentials.json")
        var environment = ["HOME": root.path]
        if customProfile { environment["CLAUDE_CONFIG_DIR"] = directory.path }
        try KeychainCacheStore.withServiceOverrideForTesting("synthetic-login-\(UUID())") {
            KeychainCacheStore.setTestStoreForTesting(true)
            defer { KeychainCacheStore.setTestStoreForTesting(false) }
            try ClaudeOAuthCredentialsStore.withCredentialsURLOverrideForTesting(file) {
                let profile = ClaudeOAuthCredentialsStore.credentialsProfileIdentifier(environment: environment)
                try KeychainAccessGate.withTaskOverrideForTesting(false) {
                    try ClaudeOAuthCredentialsStore.withIsolatedMemoryCacheForTesting {
                        try ClaudeOAuthCredentialsStore.withIsolatedCredentialsFileTrackingForTesting {
                            try ClaudeOAuthDirectKeychainReadConsent.withTaskOverrideForTesting(
                                directKeychainReadConsent)
                            {
                                try ClaudeOAuthKeychainPromptPreference.withTaskOverrideForTesting(.onlyOnUserAction) {
                                    try ProviderInteractionContext.$current.withValue(.background) {
                                        try ClaudeOAuthCredentialsStore
                                            .withClaudeKeychainFingerprintStoreOverrideForTesting(
                                                .init())
                                            {
                                                try operation(
                                                    file,
                                                    environment,
                                                    "ClaudeOAuthLastCredentialFailure." + profile)
                                            }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func loadError(_ environment: [String: String]) -> any Error {
        do {
            _ = try ClaudeOAuthCredentialsStore.loadRecord(environment: environment, allowKeychainPrompt: false)
            Issue.record("Expected missing credentials in the isolated profile")
        } catch {
            return error
        }
        return ClaudeOAuthCredentialsError.notFound
    }

    private func withMetadata(_ date: Date?, queryStatus: OSStatus = errSecSuccess, operation: () -> Void) {
        ClaudeOAuthKeychainQueryTiming.$copyMatchingOverride.withValue({ query in
            #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
            #expect(query[kSecAttrService as String] as? String == "Claude Code-credentials")
            #expect(query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String)
            #expect(query[kSecReturnAttributes as String] as? Bool == true)
            #expect(query[kSecReturnData as String] == nil)
            #expect(query[kSecReturnRef as String] == nil)
            #expect(query[kSecReturnPersistentRef as String] == nil)
            #expect((query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true)
            #expect(query[kSecUseAuthenticationUI as String] as? String == KeychainNoUIQuery.uiFailPolicyForTesting())
            let rows: [[String: Any]] = date.map {
                [[kSecAttrModificationDate as String: Self.failureDate], [kSecAttrModificationDate as String: $0]]
            } ?? []
            return (queryStatus, rows as NSArray, 0)
        }, operation: operation)
    }
}
#endif
