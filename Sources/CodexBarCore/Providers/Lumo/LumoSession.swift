import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Ported from L-K-M/LLimit (LumoSession.swift and CredentialDiscovery.scanLumoCode), released under the Unlicense.

/// Only a copied Lumo Code file login or a single dashboard `AUTH-<uid>=<token>` cookie can read the credit
/// balance. The machine API key, refresh token and conversation encryption key are never read or stored.
package struct LumoSession: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case cli(clientID: String)
        case cookie
    }

    static let cookieEnvironmentKey = "LUMO_COOKIE"
    static let homeEnvironmentKey = "LUMO_HOME"
    static let cliClientIDs: Set<String> = ["linux-lumo-cli", "macos-lumo-cli"]
    static let productionAPIURL = "https://lumo.proton.me/api"
    static let creditPath = "payments/v5/products/lumo-credit"
    private static let maximumFileBytes = 65_536

    let uid: String
    let token: String
    let source: Source

    init(uid: String, token: String, source: Source) throws {
        let alphabet = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_".utf8)
        let tokenAlphabet = alphabet.union(".+/=~".utf8)
        guard (1...256).contains(uid.utf8.count), uid.utf8.allSatisfy(alphabet.contains),
              (1...8192).contains(token.utf8.count), token.utf8.allSatisfy(tokenAlphabet.contains),
              !token.hasPrefix("=")
        else { throw LumoUsageError.invalidCredential }
        if case let .cli(clientID) = source, !Self.cliClientIDs.contains(clientID) {
            throw LumoUsageError.invalidCredential
        }
        self.uid = uid
        self.token = token
        self.source = source
    }

    /// Accepts exactly one `AUTH-<uid>=<token>` cookie, optionally prefixed with `Cookie:`.
    /// General Cookie headers, refresh cookies and extra pairs are rejected.
    static func parseCookie(_ raw: String) throws -> Self {
        var cookie = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cookie.lowercased().hasPrefix("cookie:") {
            cookie = String(cookie.dropFirst("cookie:".count)).trimmingCharacters(in: .whitespaces)
        }
        guard cookie.hasPrefix("AUTH-"), let separator = cookie.firstIndex(of: "=") else {
            throw LumoUsageError.invalidCredential
        }
        let uid = String(cookie[cookie.index(cookie.startIndex, offsetBy: 5)..<separator])
        let token = String(cookie[cookie.index(after: separator)...])
        return try Self(uid: uid, token: token, source: .cookie)
    }

    /// Resolves the manual cookie first (an invalid manual cookie fails instead of falling back), then the
    /// read-only Lumo Code file login.
    static func resolve(environment: [String: String]) throws -> Self {
        if let cookie = SettingsValue.cleaned(environment[Self.cookieEnvironmentKey]) {
            return try Self.parseCookie(cookie)
        }
        if let session = Self.readCLILogin(environment: environment) { return session }
        throw LumoUsageError.missingCredential
    }

    static func readCLILogin(environment: [String: String]) -> Self? {
        guard let directory = Self.cliDirectory(environment: environment) else { return nil }
        let decoder = JSONDecoder()
        guard let accountData = Self.readFile(directory.appendingPathComponent("account.json")),
              let account = try? decoder.decode(AccountFile.self, from: accountData),
              account.store == "file",
              account.apiURL == Self.productionAPIURL,
              let clientID = account.clientID, Self.cliClientIDs.contains(clientID),
              let credentialsData = Self.readFile(directory.appendingPathComponent("credentials.json")),
              let credentials = try? decoder.decode(CredentialsFile.self, from: credentialsData),
              let uid = credentials.tokens?.uid,
              let token = credentials.tokens?.accessToken
        else { return nil }
        return try? Self(uid: uid, token: token, source: .cli(clientID: clientID))
    }

    private static func cliDirectory(environment: [String: String]) -> URL? {
        if let lumoHome = SettingsValue.cleaned(environment[Self.homeEnvironmentKey]) {
            guard lumoHome.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: lumoHome, isDirectory: true)
        }
        let realHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let isolated = ProcessInfo.processInfo.environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1"
        guard let home = SettingsValue.cleaned(environment["HOME"]).map({ URL(fileURLWithPath: $0) }) else {
            // Ambient test contexts must never discover the user's real Lumo Code login.
            return TestProcessSafety.isRunning || isolated ? nil : FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".lumo", isDirectory: true)
        }
        if TestProcessSafety.isRunning || isolated, home.standardizedFileURL.path == realHome { return nil }
        return home.appendingPathComponent(".lumo", isDirectory: true)
    }

    private static func readFile(_ url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url), data.count <= Self.maximumFileBytes else { return nil }
        return data
    }

    private struct AccountFile: Decodable {
        let store: String?
        let apiURL: String?
        let clientID: String?

        enum CodingKeys: String, CodingKey {
            case store
            case apiURL = "api_url"
            case clientID = "client_id"
        }
    }

    /// Decodes only the session uid and access token; other credential fields are ignored.
    private struct CredentialsFile: Decodable {
        struct Tokens: Decodable {
            let uid: String?
            let accessToken: String?

            enum CodingKeys: String, CodingKey {
                case uid
                case accessToken = "access_token"
            }
        }

        let tokens: Tokens?
    }

    func request() -> URLRequest {
        let url = URL(string: Self.productionAPIURL + "/")!.appendingPathComponent(Self.creditPath)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.protonmail.v1+json", forHTTPHeaderField: "Accept")
        request.setValue(self.uid, forHTTPHeaderField: "x-pm-uid")
        switch self.source {
        case let .cli(clientID):
            request.setValue("\(clientID)@0.6.7", forHTTPHeaderField: "x-pm-appversion")
            request.setValue("Bearer \(self.token)", forHTTPHeaderField: "Authorization")
        case .cookie:
            request.setValue("web-lumo@2.1.2.0", forHTTPHeaderField: "x-pm-appversion")
            request.setValue("AUTH-\(self.uid)=\(self.token)", forHTTPHeaderField: "Cookie")
        }
        return request
    }
}
