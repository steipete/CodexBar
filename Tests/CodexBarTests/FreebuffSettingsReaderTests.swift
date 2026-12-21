@testable import CodexBarCore
import Foundation
#if os(macOS)
import LocalAuthentication
import Security
#endif
import Testing

struct FreebuffSettingsReaderTests {
    @Test
    func `reads default profile token`() throws {
        let contents = #"{"default":{"authToken":"default-token","fingerprintId":"fp-1"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let token = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        #expect(token == "default-token")
    }

    @Test
    func `falls back to top level auth token`() throws {
        let contents = #"{"authToken":"file-token","fingerprintId":"fp-1"}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let token = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        #expect(token == "file-token")
    }

    @Test
    func `environment key wins`() throws {
        let contents = #"{"default":{"authToken":"file-token"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let env = [FreebuffSettingsReader.apiTokenKey: "env-token"]
        let resolution = ProviderTokenResolver.resolution(
            for: .freebuff,
            environment: env,
            authFileURL: url)
        #expect(resolution?.token == "env-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `keychain pointer profile requires preflight and fails when item is missing`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let events = LockIsolated<[String]>([])
        #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
            try Self.withSyntheticKeychain(outcome: .notFound, events: events) {
                _ = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
            }
        }
        #expect(events.value == ["preflight"])
        #expect(FreebuffSettingsReader.isKeychainTokenStored(authFileURL: url, environment: [:]))
    }

    @Test(arguments: [ProviderInteraction.background, .userInitiated])
    func `trusted keychain item is read without UI or an explanation`(interaction: ProviderInteraction) throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let events = LockIsolated<[String]>([])
        let token = try Self.withSyntheticKeychain(
            outcome: .allowed,
            interaction: interaction,
            events: events)
        {
            try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        }
        #expect(token == "keychain-token")
        #expect(events.value == ["preflight", "read no-ui"])
        #expect(FreebuffSettingsReader.keychainService == "freebuff-cli")
    }

    @Test
    func `manual refresh grants access with one explanation`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let events = LockIsolated<[String]>([])
        let token = try Self.withSyntheticKeychain(
            outcome: .interactionRequired,
            interaction: .userInitiated,
            events: events)
        {
            try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        }
        #expect(token == "keychain-token")
        #expect(events.value == ["preflight", "explain freebuffToken", "read interactive"])
    }

    @Test(arguments: [ProviderInteraction.background, .userInitiated])
    func `untrusted keychain item never prompts in the background`(interaction: ProviderInteraction) throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let events = LockIsolated<[String]>([])
        #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
            try Self.withSyntheticKeychain(
                outcome: .interactionRequired,
                interaction: .background,
                events: events)
            {
                _ = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
            }
        }
        #expect(events.value == ["preflight"])

        if interaction == .userInitiated {
            #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
                try Self.withSyntheticKeychain(
                    outcome: .interactionRequired,
                    interaction: interaction,
                    explainsPrompt: false,
                    events: events)
                {
                    _ = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
                }
            }
        }
    }

    @Test
    func `keychain token is cached after the first read`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let events = LockIsolated<[String]>([])
        let first = try Self.withSyntheticKeychain(outcome: .allowed, events: events) {
            try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        }
        let second = try Self.withSyntheticKeychain(outcome: .notFound, events: events) {
            try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        }
        #expect(first == "keychain-token")
        #expect(second == "keychain-token")
        #expect(events.value == ["preflight", "read no-ui"])

        FreebuffSettingsReader.clearCachedKeychainToken(authFileURL: url, environment: [:])
        #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
            try Self.withSyntheticKeychain(outcome: .notFound, events: events) {
                _ = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
            }
        }
    }

    @Test
    func `cache is invalidated when the credentials profile changes`() throws {
        let initial = #"{"default":{"tokenStore":"keychain","email":"first@example.com","fingerprintId":"fp-1"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: initial)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let events = LockIsolated<[String]>([])
        let first = try Self.withSyntheticKeychain(
            outcome: .allowed,
            readToken: "first-token",
            events: events)
        {
            try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        }
        #expect(first == "first-token")

        let updated = #"{"default":{"tokenStore":"keychain","email":"second@example.com","fingerprintId":"fp-2"}}"#
        try updated.write(to: url, atomically: true, encoding: .utf8)

        let second = try Self.withSyntheticKeychain(
            outcome: .allowed,
            readToken: "second-token",
            events: events)
        {
            try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
        }
        #expect(second == "second-token")
        #expect(events.value == ["preflight", "read no-ui", "preflight", "read no-ui"])
        FreebuffSettingsReader.clearCachedKeychainToken(authFileURL: url, environment: [:])
    }

    @Test
    func `repeated manual reads share one allowance`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try BrowserCookieAccessGate.withIsolatedStateForTesting {
            try BrowserCookieAccessGate.withExplicitRetry {
                let firstEvents = LockIsolated<[String]>([])
                let first = try Self.withSyntheticKeychain(
                    outcome: .interactionRequired,
                    interaction: .userInitiated,
                    events: firstEvents)
                {
                    try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
                }
                #expect(first == "keychain-token")
                #expect(firstEvents.value == ["preflight", "explain freebuffToken", "read interactive"])

                FreebuffSettingsReader.clearCachedKeychainToken(authFileURL: url, environment: [:])
                let secondEvents = LockIsolated<[String]>([])
                #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
                    try Self.withSyntheticKeychain(
                        outcome: .interactionRequired,
                        interaction: .userInitiated,
                        events: secondEvents)
                    {
                        _ = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
                    }
                }
                #expect(secondEvents.value == ["preflight"])
            }
        }
    }

    @Test
    func `a denied prompt is recorded and suppresses the next manual read`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try BrowserCookieAccessGate.withIsolatedStateForTesting {
            let deniedEvents = LockIsolated<[String]>([])
            #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
                try Self.withSyntheticKeychain(
                    outcome: .interactionRequired,
                    interaction: .userInitiated,
                    readStatus: errSecUserCanceled,
                    events: deniedEvents)
                {
                    _ = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
                }
            }
            #expect(deniedEvents.value == ["preflight", "explain freebuffToken", "read interactive"])

            let retryEvents = LockIsolated<[String]>([])
            #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
                try Self.withSyntheticKeychain(
                    outcome: .interactionRequired,
                    interaction: .userInitiated,
                    events: retryEvents)
                {
                    _ = try FreebuffSettingsReader.authToken(authFileURL: url, environment: [:])
                }
            }
            #expect(retryEvents.value == ["preflight"])
        }
    }

    @Test
    func `background keychain query forbids prompts`() throws {
        let noPrompt = FreebuffSettingsReader.keychainQuery(account: "/tmp/credentials.json", allowInteraction: false)
        #expect(noPrompt[kSecUseAuthenticationUI as String] as? String == KeychainNoUIQuery.uiFailPolicyForTesting())
        let interactive = FreebuffSettingsReader.keychainQuery(account: "/tmp/credentials.json", allowInteraction: true)
        #expect(interactive[kSecUseAuthenticationUI as String] == nil)
    }

    @Test
    func `relative config dir override is ignored`() throws {
        let home = URL(fileURLWithPath: "/tmp/freebuff-home-\(UUID().uuidString)", isDirectory: true)
        let relative = FreebuffSettingsReader.credentialsFileURL(
            environment: ["FREEBUFF_CONFIG_DIR": "relative/config"],
            homeDirectory: home)
        #expect(relative.path.hasSuffix("/.config/manicode/credentials.json"))

        let absoluteDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("freebuff-config-\(UUID().uuidString)", isDirectory: true)
        let absolute = FreebuffSettingsReader.credentialsFileURL(
            environment: ["FREEBUFF_CONFIG_DIR": absoluteDir.path],
            homeDirectory: home)
        #expect(absolute.deletingLastPathComponent().path == absoluteDir.path)
        #expect(absolute.lastPathComponent == "credentials.json")
    }

    @Test
    func `endpoint override rejects plain HTTP`() {
        #expect(throws: FreebuffSettingsError.invalidEndpointOverride("FREEBUFF_API_URL")) {
            try FreebuffSettingsReader.validateEndpointOverrides(
                environment: ["FREEBUFF_API_URL": "http://www.freebuff.com"])
        }
        #expect(FreebuffSettingsReader.apiURL(
            environment: ["FREEBUFF_API_URL": "http://www.freebuff.com"]).scheme == "https")
    }

    @Test
    func `api URL honors HTTPS override and defaults to codebuff`() {
        let defaultURL = FreebuffSettingsReader.apiURL(environment: [:])
        #expect(defaultURL.absoluteString == "https://www.codebuff.com")

        let override = FreebuffSettingsReader.apiURL(
            environment: ["FREEBUFF_API_URL": "https://staging.freebuff.com"])
        #expect(override.host() == "staging.freebuff.com")
    }

    @Test
    func `descriptor uses freebuff metadata and fetch modes`() {
        let descriptor = ProviderDescriptorRegistry.descriptor(for: .freebuff)
        #expect(descriptor.metadata.dashboardURL == "https://www.freebuff.com")
        #expect(descriptor.metadata.displayName == "Freebuff")
        #expect(descriptor.metadata.cliName == "freebuff")
        #expect(descriptor.fetchPlan.sourceModes == [.auto, .api])
    }

    // MARK: - Helpers

    /// Records explanation alerts and secret reads in order; no real Keychain item is touched.
    private static func withSyntheticKeychain<T>(
        outcome: KeychainAccessPreflight.Outcome,
        interaction: ProviderInteraction = .userInitiated,
        explainsPrompt: Bool = true,
        disabled: Bool = false,
        readStatus: OSStatus = errSecSuccess,
        readToken: String = "keychain-token",
        events: LockIsolated<[String]>,
        operation: @escaping () throws -> T) throws -> T
    {
        let record: @Sendable (String) -> Void = { events.setValue(events.value + [$0]) }
        let read: @Sendable ([String: Any]) -> (OSStatus, Data?) = { query in
            if let context = query[kSecUseAuthenticationContext as String] as? LAContext {
                #expect(context.interactionNotAllowed == true)
                #expect(query[kSecUseAuthenticationUI as String] as? String ==
                    KeychainNoUIQuery.uiFailPolicyForTesting())
                record("read no-ui")
            } else {
                #expect(query[kSecUseAuthenticationUI as String] == nil)
                record("read interactive")
            }
            return (readStatus, Data(readToken.utf8))
        }
        return try BrowserCookieAccessGate.withIsolatedStateForTesting {
            try BrowserCookieAccessGate.withExplicitRetry {
                try KeychainAccessGate.withTaskOverrideForTesting(disabled) {
                    try KeychainAccessPreflight.withCheckGenericPasswordOverrideForTesting { service, _ in
                        #expect(service == FreebuffSettingsReader.keychainService)
                        record("preflight")
                        return outcome
                    } operation: {
                        try KeychainPromptHandler.withHandlerForTesting(
                            explainsPrompt ? { record("explain \($0.kind)") } : nil)
                        {
                            try FreebuffSettingsReader.$keychainReadOverrideForTesting.withValue(read) {
                                try ProviderInteractionContext.$current.withValue(
                                    interaction,
                                    operation: operation)
                            }
                        }
                    }
                }
            }
        }
    }

    private func writeTempFile(named name: String, contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent(name, isDirectory: false)
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}
