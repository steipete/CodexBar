import Foundation

/// Read only the CLI's active bearer credential and selected billing workspace. The CLI owns renewal.
struct HiggsfieldSession {
    let token: String
    let workspaceID: String

    private struct Credentials: Decodable {
        let accessToken: String
        let tokenType: String
        let expiresAt: TimeInterval
    }

    private struct Config: Decodable {
        let workspaceId: UUID
    }

    static func read(_ environment: [String: String]) -> Self? {
        let home = SettingsValue.cleaned(environment["HOME"]).map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let isolated = ProcessInfo.processInfo.environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1"
        if isolated || TestProcessSafety.isRunning {
            guard home.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.path
            else { return nil }
        }
        let directory = home.appendingPathComponent(".config/higgsfield")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let workspace: UUID
        if let override = SettingsValue.cleaned(environment["HIGGSFIELD_WORKSPACE_ID"]) {
            guard let id = UUID(uuidString: override) else { return nil }
            workspace = id
        } else {
            let config = directory.appendingPathComponent("config.json")
            guard let selection = try? decoder.decode(Config.self, from: Data(contentsOf: config)) else { return nil }
            workspace = selection.workspaceId
        }
        let file = directory.appendingPathComponent("credentials.json")
        guard let credentials = try? decoder.decode(Credentials.self, from: Data(contentsOf: file)),
              credentials.tokenType.lowercased() == "bearer",
              credentials.expiresAt > Date().timeIntervalSince1970,
              let token = SettingsValue.cleaned(credentials.accessToken),
              !token.contains(where: \.isWhitespace) else { return nil }
        return Self(token: token, workspaceID: workspace.uuidString.lowercased())
    }
}
