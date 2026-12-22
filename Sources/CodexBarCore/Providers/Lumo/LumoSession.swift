import Foundation

/// Adapted from L-K-M/LLimit's LumoSession and CredentialDiscovery.scanLumoCode (Unlicense).
package struct LumoSession {
    let uid: String
    let token: String
    let clientID: String?

    private init?(uid: String, token: String, clientID: String? = nil) {
        guard (1...256).contains(uid.utf8.count), (1...8192).contains(token.utf8.count),
              uid.wholeMatch(of: /[A-Za-z0-9_-]+/) != nil,
              token.first != "=", token.wholeMatch(of: #/[A-Za-z0-9_.+/=~-]+/#) != nil else { return nil }
        self.uid = uid
        self.token = token
        self.clientID = clientID
    }

    package static func read(_ environment: [String: String]) -> Self? {
        if let cookie = SettingsValue.cleaned(environment["LUMO_COOKIE"]) {
            // Reject the entire header if it contains anything besides the one AUTH cookie.
            guard cookie.utf8.count <= 8500,
                  let match = cookie.wholeMatch(of: /(?:(?i:cookie:)[ \t]*)?AUTH-([^=]+)=(.+)/) else { return nil }
            return Self(uid: String(match.1), token: String(match.2))
        }
        let home = SettingsValue.cleaned(environment["HOME"]) ?? FileManager.default.homeDirectoryForCurrentUser.path
        let path = SettingsValue.cleaned(environment["LUMO_HOME"]) ?? home + "/.lumo"
        guard path.hasPrefix("/") else { return nil }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let isolated = environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1" ||
            ProcessInfo.processInfo.environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1"
        if isolated || TestProcessSafety.isRunning {
            let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            guard directory.standardizedFileURL.path
                .hasPrefix(FileManager.default.temporaryDirectory.standardizedFileURL.path + "/"),
                directory.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else { return nil }
        }

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
            let file = directory.appendingPathComponent(name)
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                  let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 65537), data.count <= 65536 else { return nil }
            return try? decoder.decode(type, from: data)
        }

        guard let account = load(Account.self, "account.json"), account.store == "file",
              account.apiUrl == "https://lumo.proton.me/api",
              ["linux-lumo-cli", "macos-lumo-cli"].contains(account.clientId),
              let tokens = load(Credentials.self, "credentials.json")?.tokens else { return nil }
        return Self(uid: tokens.uid, token: tokens.accessToken, clientID: account.clientId)
    }

    private struct Account: Decodable {
        let store: String
        let apiUrl: String
        let clientId: String
    }

    private struct Credentials: Decodable {
        struct Tokens: Decodable {
            let uid: String
            let accessToken: String
        }

        let tokens: Tokens
    }
}
