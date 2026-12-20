@testable import CodexBarCore
import Foundation
#if os(macOS)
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
    func `keychain pointer profile returns keychain error`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
            _ = try FreebuffSettingsReader.authToken(
                authFileURL: url,
                environment: [:],
                keychainReader: { _ in nil })
        }
        #expect(FreebuffSettingsReader.isKeychainTokenStored(authFileURL: url, environment: [:]))
    }

    @Test
    func `keychain pointer profile reads the CLI keychain item`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var requestedAccount: String?
        let token = try FreebuffSettingsReader.authToken(
            authFileURL: url,
            environment: [:],
            keychainReader: { account in
                requestedAccount = account
                return "keychain-token"
            })
        #expect(token == "keychain-token")
        #expect(requestedAccount == url.path)
        #expect(FreebuffSettingsReader.keychainService == "freebuff-cli")
    }

    @Test
    func `keychain token is cached after the first read`() throws {
        let contents = #"{"default":{"tokenStore":"keychain"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: contents)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var reads = 0
        let first = try FreebuffSettingsReader.authToken(
            authFileURL: url,
            environment: [:],
            allowKeychainInteraction: true,
            keychainReader: { _ in
                reads += 1
                return "cached-token"
            })
        let second = try FreebuffSettingsReader.authToken(
            authFileURL: url,
            environment: [:],
            keychainReader: { _ in
                reads += 1
                return nil
            })
        #expect(first == "cached-token")
        #expect(second == "cached-token")
        #expect(reads == 1)

        FreebuffSettingsReader.clearCachedKeychainToken(authFileURL: url, environment: [:])
        #expect(throws: FreebuffUsageError.keychainTokenUnsupported) {
            _ = try FreebuffSettingsReader.authToken(
                authFileURL: url,
                environment: [:],
                keychainReader: { _ in nil })
        }
    }

    @Test
    func `cache is invalidated when the credentials profile changes`() throws {
        let initial = #"{"default":{"tokenStore":"keychain","email":"first@example.com","fingerprintId":"fp-1"}}"#
        let url = try self.writeTempFile(named: "credentials.json", contents: initial)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        var reads = 0
        let first = try FreebuffSettingsReader.authToken(
            authFileURL: url,
            environment: [:],
            keychainReader: { _ in
                reads += 1
                return "first-token"
            })
        #expect(first == "first-token")

        let updated = #"{"default":{"tokenStore":"keychain","email":"second@example.com","fingerprintId":"fp-2"}}"#
        try updated.write(to: url, atomically: true, encoding: .utf8)

        let second = try FreebuffSettingsReader.authToken(
            authFileURL: url,
            environment: [:],
            keychainReader: { _ in
                reads += 1
                return "second-token"
            })
        #expect(second == "second-token")
        #expect(reads == 2)
        FreebuffSettingsReader.clearCachedKeychainToken(authFileURL: url, environment: [:])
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

    private func writeTempFile(named name: String, contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent(name, isDirectory: false)
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}
