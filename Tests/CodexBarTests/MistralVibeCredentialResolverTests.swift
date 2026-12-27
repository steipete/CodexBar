import Foundation
import Testing
@testable import CodexBarCore

struct MistralVibeCredentialResolverTests {
    private static let defaultIssuer = "https://auth.mistral.ai"
    private static let defaultClientID = "829da7e7-628f-4795-829a-8cca609c76d4"
    private static let defaultAudience = "https://api.mistral.ai"

    @Test
    func `parses dotenv values with export quotes comments and overrides`() {
        let content = """
        # Comment line
        MISTRAL_API_KEY=first-key # inline comment
        export MISTRAL_API_KEY="second-key"
        """
        #expect(MistralVibeCredentialResolver.parseDotEnvValue(content: content, name: "MISTRAL_API_KEY")
            == "second-key")

        let singleQuoted = "export 'MISTRAL_API_KEY' = 'single-val'"
        #expect(MistralVibeCredentialResolver.parseDotEnvValue(content: singleQuoted, name: "MISTRAL_API_KEY")
            == "single-val")

        let cleared = """
        MISTRAL_API_KEY=old-key
        MISTRAL_API_KEY=
        """
        #expect(MistralVibeCredentialResolver.parseDotEnvValue(content: cleared, name: "MISTRAL_API_KEY") == nil)
    }

    @Test
    func `decodes hex encoded JSON from macOS Keychain`() {
        let json = #"{"version":1,"subject":"sub-1"}"#
        let hex = Data(json.utf8).map { String(format: "%02x", $0) }.joined()
        #expect(MistralVibeCredentialResolver.decodeStoredJSON(hex) == json)
        #expect(MistralVibeCredentialResolver.decodeStoredJSON(json) == json)
        #expect(MistralVibeCredentialResolver.decodeStoredJSON("not-hex") == "not-hex")
    }

    @Test
    func `extracts numeric JWT claims safely`() {
        let token = Self.makeJWT(payload: ["iat": 1_700_000_000, "exp": 1_800_000_000, "flag": true])
        #expect(MistralVibeCredentialResolver.jwtNumericClaim(token: token, name: "iat") == 1_700_000_000)
        #expect(MistralVibeCredentialResolver.jwtNumericClaim(token: token, name: "exp") == 1_800_000_000)
        #expect(MistralVibeCredentialResolver.jwtNumericClaim(token: "invalid.token", name: "exp") == nil)
    }

    @Test
    func `skips local discovery when environment has no HOME or VIBE_HOME`() {
        let resolver = Self.resolver(
            files: ["/Users/fixture/.vibe/.env": "MISTRAL_API_KEY=dotenv-key"],
            keyring: ["ai.mistral.vibe|MISTRAL_API_KEY": "keychain-key"])
        #expect(resolver.resolve(environment: [:]) == .missing)
        #expect(resolver.resolve(environment: ["MISTRAL_API_KEY": "env-key"]) == .credential(.apiKey("env-key")))
        #expect(resolver.resolve(environment: ["MISTRAL_API_KEY": "bad\r\nkey"]) == .invalidAPIKey)
    }

    @Test
    func `resolves Vibe dotenv and Keychain API keys with precedence`() {
        let vibeHome = "/tmp/vibe-home"
        let dotenvResolver = Self.resolver(
            files: ["\(vibeHome)/.env": "MISTRAL_API_KEY=dotenv-key"],
            keyring: ["ai.mistral.vibe|MISTRAL_API_KEY": "keychain-key"])
        #expect(dotenvResolver.resolve(environment: ["VIBE_HOME": vibeHome]) == .credential(.apiKey("dotenv-key")))

        let keychainResolver = Self.resolver(
            files: [:],
            keyring: ["ai.mistral.vibe|MISTRAL_API_KEY": "keychain-key"])
        #expect(keychainResolver.resolve(environment: ["VIBE_HOME": vibeHome]) == .credential(.apiKey("keychain-key")))
        #expect(keychainResolver.resolve(environment: [
            "VIBE_HOME": vibeHome,
            "VIBE_TEST_DISABLE_KEYRING": "1",
        ]) == .missing)
    }

    @Test
    func `resolves OIDC tokens and selects freshest entry between Keychain and fallback`() throws {
        let vibeHome = "/tmp/vibe-oidc"
        let olderToken = Self.makeJWT(payload: ["iat": 1_700_000_100, "exp": 1_900_000_000])
        let newerToken = Self.makeJWT(payload: ["iat": 1_700_000_200, "exp": 1_900_000_500])

        let olderJSON = Self.makeOIDCJSON(idToken: olderToken, expiresAt: 1_900_000_000, orgID: "org-old")
        let newerJSON = Self.makeOIDCJSON(
            idToken: newerToken,
            expiresAt: 1_900_000_500,
            orgID: "org-new",
            workspaceID: "ws-new")
        let hexNewer = Data(newerJSON.utf8).map { String(format: "%02x", $0) }.joined()
        let fileJSON = try Self.makeTokenStoreFile([
            MistralVibeCredentialResolver.oidcFallbackEntry: olderJSON,
        ])

        let resolver = Self.resolver(
            platform: .macOS,
            files: ["\(vibeHome)/oidc_tokens.json": fileJSON],
            keyring: ["ai.mistral.vibe.oidc|\(MistralVibeCredentialResolver.oidcTokenEntry)": hexNewer])

        let resolved = resolver.resolve(environment: ["VIBE_HOME": vibeHome])
        let expected = try MistralVibeCredential.OIDC(
            idToken: newerToken,
            audience: #require(URL(string: Self.defaultAudience)),
            expiresAt: Date(timeIntervalSince1970: 1_900_000_500),
            organizationID: "org-new",
            workspaceID: "ws-new")
        #expect(resolved == .credential(.oidc(expected)))
    }

    @Test
    func `respects auth mechanism precedence including explicit OIDC ignore shell key`() throws {
        let vibeHome = "/tmp/vibe-mech"
        let idToken = Self.makeJWT(payload: ["iat": 1_700_000_100, "exp": 1_900_000_000])
        let tokenJSON = Self.makeOIDCJSON(idToken: idToken, expiresAt: 1_900_000_000, orgID: "org-1")
        let fileJSON = try Self.makeTokenStoreFile([
            MistralVibeCredentialResolver.oidcTokenEntry: tokenJSON,
        ])
        let mechanismJSON = #"{"mechanism":"oidc","source":"explicit","ignore_shell_api_key":true}"#

        let resolver = Self.resolver(files: [
            "\(vibeHome)/auth_mechanism.json": mechanismJSON,
            "\(vibeHome)/oidc_tokens.json": fileJSON,
            "\(vibeHome)/.env": "MISTRAL_API_KEY=dotenv-key",
        ])

        let baseEnv = ["VIBE_HOME": vibeHome, "MISTRAL_API_KEY": "shell-key"]
        if case let .credential(.oidc(oidc)) = resolver.resolve(environment: baseEnv) {
            #expect(oidc.idToken == idToken)
            #expect(oidc.organizationID == "org-1")
        } else {
            Issue.record("Expected explicit OIDC mechanism to override shell MISTRAL_API_KEY")
        }

        var ciEnv = baseEnv
        ciEnv["CI"] = "true"
        #expect(resolver.resolve(environment: ciEnv) == .credential(.apiKey("shell-key")))

        var forcedAPIEnv = baseEnv
        forcedAPIEnv["VIBE_AUTH_MECHANISM"] = "api_key"
        #expect(resolver.resolve(environment: forcedAPIEnv) == .credential(.apiKey("shell-key")))

        let disabledOIDC = resolver.resolve(environment: [
            "VIBE_HOME": vibeHome,
            "VIBE_CLI_OIDC_ENABLED": "false",
        ])
        #expect(try disabledOIDC == .credential(.oidc(MistralVibeCredential.OIDC(
            idToken: idToken,
            audience: #require(URL(string: Self.defaultAudience)),
            expiresAt: Date(timeIntervalSince1970: 1_900_000_000),
            organizationID: "org-1",
            workspaceID: nil))))
    }

    @Test
    func `auto mode falls back to dotenv when OIDC is disabled`() throws {
        let vibeHome = "/tmp/vibe-auto-fallback"
        let idToken = Self.makeJWT(payload: ["iat": 1_700_000_100, "exp": 1_900_000_000])
        let fileJSON = try Self.makeTokenStoreFile([
            MistralVibeCredentialResolver.oidcTokenEntry: Self.makeOIDCJSON(
                idToken: idToken,
                expiresAt: 1_900_000_000,
                orgID: "org-1"),
        ])
        let resolver = Self.resolver(files: [
            "\(vibeHome)/oidc_tokens.json": fileJSON,
            "\(vibeHome)/.env": "MISTRAL_API_KEY=dotenv-key",
        ])
        #expect(resolver.resolve(environment: [
            "VIBE_HOME": vibeHome,
            "VIBE_CLI_OIDC_ENABLED": "0",
        ]) == .credential(.apiKey("dotenv-key")))
    }

    @Test
    func `configured CodexBar API key takes precedence over Vibe ignore shell key`() throws {
        let vibeHome = "/tmp/vibe-config-key"
        let idToken = Self.makeJWT(payload: ["iat": 1_700_000_100, "exp": 1_900_000_000])
        let tokenJSON = Self.makeOIDCJSON(idToken: idToken, expiresAt: 1_900_000_000, orgID: "org-1")
        let fileJSON = try Self.makeTokenStoreFile([
            MistralVibeCredentialResolver.oidcTokenEntry: tokenJSON,
        ])
        let mechanismJSON = #"{"mechanism":"oidc","source":"explicit","ignore_shell_api_key":true}"#

        let resolver = Self.resolver(files: [
            "\(vibeHome)/auth_mechanism.json": mechanismJSON,
            "\(vibeHome)/oidc_tokens.json": fileJSON,
        ])

        let config = ProviderConfig(id: .mistral, apiKey: "configured-codexbar-key")
        let env = ProviderConfigEnvironment.applyAPIKeyOverride(
            base: ["VIBE_HOME": vibeHome, "MISTRAL_API_KEY": "shell-key"],
            provider: .mistral,
            config: config)
        #expect(resolver.resolve(environment: env) == .credential(.apiKey("configured-codexbar-key")))
    }

    @Test
    func `preserves requested OIDC workspace ID when cached tenant does not match`() throws {
        let vibeHome = "/tmp/vibe-ws-selection"
        let idToken = Self.makeJWT(payload: ["iat": 1_700_000_100, "exp": 1_900_000_000])
        let tokenJSON = Self.makeOIDCJSON(
            idToken: idToken,
            expiresAt: 1_900_000_000,
            orgID: "org-default",
            workspaceID: "ws-default",
            selection: "")
        let fileJSON = try Self.makeTokenStoreFile([
            MistralVibeCredentialResolver.oidcTokenEntry: tokenJSON,
        ])
        let resolver = Self.resolver(files: ["\(vibeHome)/oidc_tokens.json": fileJSON])

        let resolved = resolver.resolve(environment: [
            "VIBE_HOME": vibeHome,
            "VIBE_CLI_OIDC_WORKSPACE_ID": "ws-target",
        ])
        let expected = try MistralVibeCredential.OIDC(
            idToken: idToken,
            audience: #require(URL(string: Self.defaultAudience)),
            expiresAt: Date(timeIntervalSince1970: 1_900_000_000),
            organizationID: nil,
            workspaceID: "ws-target")
        #expect(resolved == .credential(.oidc(expected)))
    }

    private static func resolver(
        platform: MistralVibeCredentialResolver.Platform = .macOS,
        files: [String: String],
        keyring: [String: String] = [:]) -> MistralVibeCredentialResolver
    {
        MistralVibeCredentialResolver(dependencies: .init(
            platform: platform,
            readFile: { path, _, _ in files[path] },
            readKeyring: { service, account in keyring["\(service)|\(account)"] }))
    }

    private static func makeJWT(payload: [String: Any]) -> String {
        let header = Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8)
        let body = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return "\(Self.base64URL(header)).\(Self.base64URL(body)).sig"
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func makeOIDCJSON(
        idToken: String,
        expiresAt: Double,
        orgID: String? = nil,
        workspaceID: String? = nil,
        selection: String = "") -> String
    {
        var payload: [String: Any] = [
            "version": 1,
            "issuer": Self.defaultIssuer,
            "client_id": Self.defaultClientID,
            "audience": Self.defaultAudience,
            "subject": "user-123",
            "access_token": "access-123",
            "id_token": idToken,
            "expires_at": expiresAt,
        ]
        if let orgID {
            payload["tenant"] = [
                "selection": selection,
                "organization_id": orgID,
                "workspace_id": workspaceID ?? "",
            ]
        }
        let data = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        return String(bytes: data, encoding: .utf8) ?? "{}"
    }

    private static func makeTokenStoreFile(_ entries: [String: String]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: ["version": 1, "entries": entries])
        return try #require(String(bytes: data, encoding: .utf8))
    }
}
