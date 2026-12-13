import Foundation
import Testing
@testable import CodexBarCore

struct GoogleAIUltraSettingsReaderTests {
    private static let now = Date(timeIntervalSince1970: 1_797_000_000)

    private static func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("google-ai-ultra-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    @discardableResult
    private static func writeStore(_ json: String, hermesHome: URL) throws -> URL {
        let url = hermesHome.appendingPathComponent(GoogleAIUltraSettingsReader.accountStoreRelativePath)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
        return url
    }

    /// Mirrors what Hermes Agent writes. CodexBar reads neither the refresh token nor the signing key, wherever
    /// Hermes keeps them.
    private static func storeJSON(
        token: String? = "file-token",
        expiresIn: TimeInterval = 3000,
        signInExpiresIn: TimeInterval? = 500_000,
        activeKey: String = "active_sub",
        active: String = "1001") -> String
    {
        let expiresAt = Int(Self.now.timeIntervalSince1970 + expiresIn)
        let signIn = signInExpiresIn.map {
            ", \"refresh_token_expires_at\": \(Int(Self.now.timeIntervalSince1970 + $0))"
        }
        let access = token.map { "\"access_token\": \"\($0)\"," } ?? ""
        return """
        {
          "schema_version": 1,
          "\(activeKey)": "\(active)",
          "accounts": {
            "1000": {"sub": "1000", "email": "other@example.com", "access_token": "other-token", "expires_at": 1},
            "1001": {
              "sub": "1001", "email": "dev@example.com", \(access)
              "expires_at": \(expiresAt)\(signIn ?? ""),
              "storage_backend": "keychain",
              "refresh_token_ref": "keychain:hermes-agent.google-ai-ultra:refresh-token:1001",
              "dpop_private_key_ref": "keychain:hermes-agent.google-ai-ultra:dpop-private-key:1001"
            }
          }
        }
        """
    }

    @Test
    func `reads the active account from the Hermes account store`() throws {
        let home = try Self.makeHome()
        let path = try Self.writeStore(Self.storeJSON(), hermesHome: home.appendingPathComponent(".hermes"))
        let credential = try GoogleAIUltraSettingsReader.resolveCredential(
            environment: ["HOME": home.path], now: Self.now)
        #expect(credential.token == "file-token")
        #expect(credential.email == "dev@example.com")
        #expect(credential.source == .accountStore(path.path))
        #expect(credential.expiresAt == Self.now.addingTimeInterval(3000))
        #expect(GoogleAIUltraSettingsReader.credential(environment: ["HOME": home.path], now: Self.now) == credential)
    }

    @Test
    func `legacy active account key is accepted`() throws {
        let home = try Self.makeHome()
        try Self.writeStore(
            Self.storeJSON(activeKey: "active_account_sub"), hermesHome: home.appendingPathComponent(".hermes"))
        let credential = try GoogleAIUltraSettingsReader.resolveCredential(
            environment: ["HOME": home.path], now: Self.now)
        #expect(credential.token == "file-token")
    }

    @Test
    func `environment token overrides the Hermes account store`() throws {
        let home = try Self.makeHome()
        try Self.writeStore(Self.storeJSON(expiresIn: -10), hermesHome: home.appendingPathComponent(".hermes"))
        let credential = try GoogleAIUltraSettingsReader.resolveCredential(
            environment: ["HOME": home.path, "GOOGLE_AI_ULTRA_ACCESS_TOKEN": " 'env-token' "], now: Self.now)
        #expect(credential.token == "env-token")
        #expect(credential.source == .environment)
        #expect(credential.email == nil)
        #expect(credential.expiresAt == nil)
    }

    @Test
    func `HERMES_HOME is the exclusive credential root`() throws {
        let home = try Self.makeHome()
        try Self.writeStore(Self.storeJSON(token: "default-token"), hermesHome: home.appendingPathComponent(".hermes"))
        let custom = home.appendingPathComponent("custom-hermes", isDirectory: true)
        let environment = ["HOME": home.path, "HERMES_HOME": custom.path]
        #expect(throws: GoogleAIUltraUsageError.missingCredentials) {
            try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        }
        let path = try Self.writeStore(Self.storeJSON(token: "custom-token"), hermesHome: custom)
        let credential = try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        #expect(credential.token == "custom-token")
        #expect(credential.source == .accountStore(path.path))
    }

    @Test
    func `named profile inherits the root profile sign-in`() throws {
        let home = try Self.makeHome()
        let root = home.appendingPathComponent(".hermes", isDirectory: true)
        let profile = root.appendingPathComponent("profiles/work", isDirectory: true)
        let rootPath = try Self.writeStore(Self.storeJSON(token: "root-token"), hermesHome: root)
        let environment = ["HOME": home.path, "HERMES_HOME": profile.path]

        var credential = try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        #expect(credential.token == "root-token")
        #expect(credential.source == .accountStore(rootPath.path))

        // A profile store without accounts still inherits; one with accounts wins.
        let profilePath = try Self.writeStore(#"{"schema_version": 1, "accounts": {}}"#, hermesHome: profile)
        credential = try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        #expect(credential.token == "root-token")
        try Self.writeStore(Self.storeJSON(token: "profile-token"), hermesHome: profile)
        credential = try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        #expect(credential.token == "profile-token")
        #expect(credential.source == .accountStore(profilePath.path))
    }

    @Test
    func `expired access token names the Hermes refresh command instead of fetching`() throws {
        let home = try Self.makeHome()
        let path = try Self.writeStore(
            Self.storeJSON(expiresIn: 30), hermesHome: home.appendingPathComponent(".hermes"))
        let environment = ["HOME": home.path]
        #expect(throws: GoogleAIUltraUsageError.accessTokenExpired(path.path)) {
            try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        }
        #expect(GoogleAIUltraSettingsReader.credential(environment: environment, now: Self.now) == nil)
        let message = try #require(GoogleAIUltraUsageError.accessTokenExpired(path.path).errorDescription)
        #expect(message.contains("hermes auth refresh google-ai-ultra"))
        // With several Google accounts Hermes needs the account named, so the message says where to find it.
        #expect(message.contains("hermes auth list google-ai-ultra"))
        #expect(!message.contains("file-token"))
    }

    @Test
    func `an expired token fails the fetch without a request and is left for Hermes Agent to renew`() async throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        // The stored token expired long ago by the real clock, which the fetch uses.
        let path = try Self.writeStore(
            Self.storeJSON(expiresIn: -400_000_000, signInExpiresIn: nil),
            hermesHome: home.appendingPathComponent(".hermes"))
        let before = try Data(contentsOf: path)
        let requests = RequestCount()
        let transport = ProviderHTTPTransportHandler { request in
            await requests.increment()
            throw URLError(.badURL, userInfo: [NSURLErrorFailingURLErrorKey: request.url as Any])
        }
        for runtime in [ProviderRuntime.app, .cli] {
            let context = ProviderCutoverTestSupport.context(environment: ["HOME": home.path], runtime: runtime)
            let strategy = GoogleAIUltraAPIFetchStrategy(transport: transport)
            #expect(await strategy.isAvailable(context))
            await #expect(throws: GoogleAIUltraUsageError.accessTokenExpired(path.path)) {
                try await strategy.fetch(context)
            }
        }
        #expect(await requests.value == 0)
        #expect(try Data(contentsOf: path) == before)
    }

    private actor RequestCount {
        var value = 0
        func increment() { self.value += 1 }
    }

    @Test
    func `ended sign-in asks to sign in again`() throws {
        let home = try Self.makeHome()
        let path = try Self.writeStore(
            Self.storeJSON(signInExpiresIn: -5), hermesHome: home.appendingPathComponent(".hermes"))
        #expect(throws: GoogleAIUltraUsageError.signInExpired(path.path)) {
            try GoogleAIUltraSettingsReader.resolveCredential(environment: ["HOME": home.path], now: Self.now)
        }
        let message = try #require(GoogleAIUltraUsageError.signInExpired(path.path).errorDescription)
        #expect(message.contains("hermes auth add google-ai-ultra"))
    }

    @Test
    func `missing or unusable stores report what to do`() throws {
        let home = try Self.makeHome()
        let environment = ["HOME": home.path]
        #expect(throws: GoogleAIUltraUsageError.missingCredentials) {
            try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        }
        #expect(GoogleAIUltraSettingsReader.unavailableMessage(environment: environment)?
            .contains("hermes auth add google-ai-ultra") == true)

        let hermes = home.appendingPathComponent(".hermes")
        let path = try Self.writeStore("not json", hermesHome: hermes)
        #expect(throws: GoogleAIUltraUsageError.accountStoreInvalid(path.path)) {
            try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        }
        for store in [Self.storeJSON(active: "missing"), Self.storeJSON(token: nil), Self.storeJSON(token: "  ")] {
            try Self.writeStore(store, hermesHome: hermes)
            #expect(throws: GoogleAIUltraUsageError.accountStoreInvalid(path.path)) {
                try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
            }
        }
        // Signed out: the store exists but holds no accounts.
        try Self.writeStore(#"{"schema_version": 1, "accounts": {}}"#, hermesHome: hermes)
        #expect(throws: GoogleAIUltraUsageError.missingCredentials) {
            try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        }
    }

    @Test
    func `the CLI explains how to sign in when no sign-in exists`() async throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let context = ProviderCutoverTestSupport.context(environment: ["HOME": home.path], runtime: .cli)
        let pipeline = GoogleAIUltraProviderDescriptor.descriptor.fetchPlan.pipeline
        let outcome = await pipeline.fetch(context: context, provider: .googleaiultra)
        guard case let .failure(error) = outcome.result else {
            Issue.record("Expected a missing credential error")
            return
        }
        #expect((error as? ProviderFetchClassifiedError)?.kind == .missingCredential)
        #expect(error.localizedDescription.contains("hermes auth add google-ai-ultra"))
    }

    @Test
    func `sign-in status tells a renewable token from a missing or ended sign-in`() throws {
        let home = try Self.makeHome()
        let hermes = home.appendingPathComponent(".hermes")
        let environment = ["HOME": home.path]
        func status() -> GoogleAIUltraSettingsReader.SignInStatus {
            GoogleAIUltraSettingsReader.signInStatus(environment: environment, now: Self.now)
        }
        func signedIn() -> Bool {
            GoogleAIUltraSettingsReader.isSignedIn(environment: environment, now: Self.now)
        }
        #expect(status() == .unavailable(.missingCredentials))
        #expect(!signedIn())

        let path = try Self.writeStore(Self.storeJSON(), hermesHome: hermes)
        #expect(status() == .ready(
            email: "dev@example.com",
            signInExpiresAt: Self.now.addingTimeInterval(500_000)))
        #expect(signedIn())

        // Expired access token inside a valid sign-in: it still counts, so the card can say how to renew it.
        try Self.writeStore(Self.storeJSON(expiresIn: 30), hermesHome: hermes)
        #expect(status() == .needsRenewal(path: path.path))
        #expect(signedIn())

        try Self.writeStore(Self.storeJSON(signInExpiresIn: -1), hermesHome: hermes)
        #expect(status() == .unavailable(.signInExpired(path.path)))
        #expect(!signedIn())
    }

    @Test
    func `a home inside a Git repository is read from the protected location Hermes uses`() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let repository = home.appendingPathComponent("work/project", isDirectory: true)
        let hermes = repository.appendingPathComponent(".hermes-home", isDirectory: true)
        try FileManager.default.createDirectory(
            at: repository.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hermes, withIntermediateDirectories: true)
        let environment = ["HOME": home.path, "HERMES_HOME": hermes.path]

        // Hermes never writes inside the repository, so a file left there is not the sign-in.
        try Self.writeStore(Self.storeJSON(token: "stale-repository-token"), hermesHome: hermes)
        #expect(throws: GoogleAIUltraUsageError.missingCredentials) {
            try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        }

        let protected = try Self.writeProtectedStore(Self.storeJSON(), hermesHome: hermes, userHome: home)
        let credential = try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        #expect(credential.token == "file-token")
        #expect(credential.source == .accountStore(protected.path))
    }

    @Test
    func `the protected location is the fallback for a home outside a repository`() throws {
        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let hermes = home.appendingPathComponent(".hermes", isDirectory: true)
        try FileManager.default.createDirectory(at: hermes, withIntermediateDirectories: true)
        let environment = ["HOME": home.path]

        // Hermes also moves the file when it was started from a project folder that contains its home.
        let protected = try Self.writeProtectedStore(
            Self.storeJSON(token: "protected-token"), hermesHome: hermes, userHome: home)
        let fallback = try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        #expect(fallback.source == .accountStore(protected.path))

        let standard = try Self.writeStore(Self.storeJSON(), hermesHome: hermes)
        let preferred = try GoogleAIUltraSettingsReader.resolveCredential(environment: environment, now: Self.now)
        #expect(preferred.token == "file-token")
        #expect(preferred.source == .accountStore(standard.path))
    }

    @Test
    func `the protected folder name and path resolution match Hermes`() throws {
        // First 16 hex digits of the SHA-256 of the resolved home path, as Hermes computes them.
        #expect(
            GoogleAIUltraSettingsReader.protectedStoreDirectoryName(resolvedHome: "/srv/project/.hermes")
                == "7efe97e6d1047cc9")
        #expect(
            GoogleAIUltraSettingsReader.protectedStoreDirectoryName(resolvedHome: "/Users/dev/.hermes")
                == "8a47ea7b81f625b1")

        let home = try Self.makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let root = GoogleAIUltraSettingsReader.resolvingSymlinks(home.path)
        let target = home.appendingPathComponent("target/inner", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: home.appendingPathComponent("absolute").path, withDestinationPath: target.path)
        try FileManager.default.createSymbolicLink(
            atPath: home.appendingPathComponent("relative").path, withDestinationPath: "target/inner")
        // Links are followed, missing parts are kept as written, and `..` applies after a link is followed.
        for link in ["absolute", "relative"] {
            #expect(
                GoogleAIUltraSettingsReader.resolvingSymlinks(home.path + "/\(link)/missing/file")
                    == root + "/target/inner/missing/file")
            #expect(GoogleAIUltraSettingsReader.resolvingSymlinks(home.path + "/\(link)/../x") == root + "/target/x")
        }
        #expect(GoogleAIUltraSettingsReader.resolvingSymlinks("/") == "/")

        #expect(!GoogleAIUltraSettingsReader.isInsideGitRepository(target.path))
        // A worktree marks its root with a `.git` file instead of a folder.
        try Data("gitdir: elsewhere".utf8).write(to: home.appendingPathComponent("target/.git"))
        #expect(GoogleAIUltraSettingsReader.isInsideGitRepository(target.path))
        #expect(!GoogleAIUltraSettingsReader.isInsideGitRepository(home.appendingPathComponent("other").path))
    }

    @discardableResult
    private static func writeProtectedStore(_ json: String, hermesHome: URL, userHome: URL) throws -> URL {
        let folder = GoogleAIUltraSettingsReader.protectedStoreDirectoryName(
            resolvedHome: GoogleAIUltraSettingsReader.resolvingSymlinks(hermesHome.path))
        let url = userHome
            .appendingPathComponent(GoogleAIUltraSettingsReader.protectedStoreRelativePath, isDirectory: true)
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("google_accounts.json")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
        return url
    }

    @Test
    func `expiry times accept whole seconds and numeric strings only`() {
        #expect(GoogleAIUltraSettingsReader.unixSeconds(1_797_000_000) == Self.now)
        #expect(GoogleAIUltraSettingsReader.unixSeconds("1797000000") == Self.now)
        for invalid: Any? in [nil, true, 0, -5, "soon", ["1797000000"]] {
            #expect(GoogleAIUltraSettingsReader.unixSeconds(invalid) == nil)
        }
    }
}
