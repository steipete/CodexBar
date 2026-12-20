import CodexBarCore
import Foundation
import Testing

struct ProviderTokenResolverTests {
    @Test
    func `zai resolution uses environment token`() {
        let env = [ZaiSettingsReader.apiTokenKey: "token"]
        let resolution = ProviderTokenResolver.resolution(for: .zai, environment: env)
        #expect(resolution?.token == "token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `copilot resolution trims token`() {
        let env = ["COPILOT_API_TOKEN": "  token  "]
        let resolution = ProviderTokenResolver.resolution(for: .copilot, environment: env)
        #expect(resolution?.token == "token")
    }

    @Test
    func `warp resolution uses environment token`() {
        let env = ["WARP_API_KEY": "wk-test-token"]
        let resolution = ProviderTokenResolver.resolution(for: .warp, environment: env)
        #expect(resolution?.token == "wk-test-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `warp resolution trims token`() {
        let env = ["WARP_API_KEY": "  wk-token  "]
        let resolution = ProviderTokenResolver.resolution(for: .warp, environment: env)
        #expect(resolution?.token == "wk-token")
    }

    @Test
    func `warp resolution returns nil when missing`() {
        let env: [String: String] = [:]
        let resolution = ProviderTokenResolver.resolution(for: .warp, environment: env)
        #expect(resolution == nil)
    }

    @Test
    func `doubao resolution uses first supported environment token`() {
        let env = ["ARK_API_KEY": "ark-token"]
        let resolution = ProviderTokenResolver.resolution(for: .doubao, environment: env)
        #expect(resolution?.token == "ark-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `doubao settings reader trims quoted token`() {
        let env = ["DOUBAO_API_KEY": " 'doubao-token' "]
        #expect(DoubaoSettingsReader.apiKey(environment: env) == "doubao-token")
    }

    @Test
    func `kilo resolution prefers environment over auth file`() throws {
        let fileURL = try self.makeKiloAuthFile(contents: #"{"kilo":{"access":"file-token"}}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let env = [KiloSettingsReader.apiTokenKey: "env-token"]
        let resolution = ProviderTokenResolver.resolution(for: .kilo, environment: env, authFileURL: fileURL)

        #expect(resolution?.token == "env-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `kilo resolution falls back to auth file`() throws {
        let fileURL = try self.makeKiloAuthFile(contents: #"{"kilo":{"access":"file-token"}}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let resolution = ProviderTokenResolver.resolution(for: .kilo, environment: [:], authFileURL: fileURL)

        #expect(resolution?.token == "file-token")
        #expect(resolution?.source == .authFile)
    }

    @Test
    func `kilo resolution returns nil for malformed auth file`() throws {
        let fileURL = try self.makeKiloAuthFile(contents: #"{not-json}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let resolution = ProviderTokenResolver.resolution(for: .kilo, environment: [:], authFileURL: fileURL)
        #expect(resolution == nil)
    }

    private func makeKiloAuthFile(contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("auth.json", isDirectory: false)
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    @Test
    func `codebuff resolution prefers environment over credentials file`() throws {
        let fileURL = try self.makeCodebuffCredentialsFile(
            contents: #"{"authToken":"file-token"}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let env = [CodebuffSettingsReader.apiTokenKey: "env-token"]
        let resolution = ProviderTokenResolver.resolution(
            for: .codebuff,
            environment: env,
            authFileURL: fileURL)

        #expect(resolution?.token == "env-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `codebuff resolution falls back to credentials file`() throws {
        let fileURL = try self.makeCodebuffCredentialsFile(
            contents: #"{"authToken":"file-token","fingerprintId":"fp"}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let resolution = ProviderTokenResolver.resolution(
            for: .codebuff,
            environment: [:],
            authFileURL: fileURL)

        #expect(resolution?.token == "file-token")
        #expect(resolution?.source == .authFile)
    }

    @Test
    func `codebuff resolution returns nil for malformed credentials file`() throws {
        let fileURL = try self.makeCodebuffCredentialsFile(contents: #"{not-json}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let resolution = ProviderTokenResolver.resolution(
            for: .codebuff,
            environment: [:],
            authFileURL: fileURL)
        #expect(resolution == nil)
    }

    @Test
    func `poe resolution uses manual api key`() {
        let env = [PoeProviderDescriptor.spec.environmentKey: "manual-key"]
        let resolution = ProviderTokenResolver.resolution(for: .poe, environment: env)
        #expect(resolution?.token == "manual-key")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `freebuff resolution prefers environment over credentials file`() throws {
        let fileURL = try self.makeFreebuffCredentialsFile(
            contents: #"{"default":{"authToken":"file-token"}}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let env = [FreebuffSettingsReader.apiTokenKey: "env-token"]
        let resolution = ProviderTokenResolver.resolution(
            for: .freebuff,
            environment: env,
            authFileURL: fileURL)

        #expect(resolution?.token == "env-token")
        #expect(resolution?.source == .environment)
    }

    @Test
    func `freebuff resolution falls back to credentials file`() throws {
        let fileURL = try self.makeFreebuffCredentialsFile(
            contents: #"{"default":{"authToken":"file-token","fingerprintId":"fp"}}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let resolution = ProviderTokenResolver.resolution(
            for: .freebuff,
            environment: [:],
            authFileURL: fileURL)

        #expect(resolution?.token == "file-token")
        #expect(resolution?.source == .authFile)
    }

    @Test
    func `freebuff resolution returns nil when both sources are missing`() throws {
        let fileURL = try self.makeFreebuffCredentialsFile(contents: #"{not-json}"#)
        defer { try? FileManager.default.removeItem(at: fileURL.deletingLastPathComponent()) }

        let resolution = ProviderTokenResolver.resolution(
            for: .freebuff,
            environment: [:],
            authFileURL: fileURL)
        #expect(resolution == nil)
    }

    private func makeFreebuffCredentialsFile(contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("credentials.json", isDirectory: false)
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    private func makeCodebuffCredentialsFile(contents: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("credentials.json", isDirectory: false)
        try contents.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}
