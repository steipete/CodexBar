import Foundation

/// Offline Antigravity CLI store (tokscale lesson): counts local SQLite conversations
/// at `~/.gemini/antigravity-cli/conversations/*.db` without requiring a running
/// CLI session. Used as a last-resort fallback when documented quota sources fail.
public enum AntigravityOfflineStore {
    /// Resolve the base Gemini home directory. Mirrors tokscale's `GEMINI_CLI_HOME`
    /// override: if the env var is set and non-empty, use it; otherwise `~/.gemini`.
    public static func geminiHomeDirectory(home: URL, env: [String: String]) -> URL {
        if let override = env["GEMINI_CLI_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty
        {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        // Provider-specific by design: CLI home path is a fixed external contract.
        return home.appendingPathComponent(".gemini", isDirectory: true)
    }

    /// Explicit Gemini homes only; no process inspection or recursive profile discovery.
    public static func geminiHomeDirectories(
        home: URL,
        env: [String: String],
        additionalProfileHomes: [String]) -> [URL]
    {
        let primary = self.geminiHomeDirectory(home: home, env: env)
        guard !additionalProfileHomes.isEmpty else { return [primary] }
        let additional = self.profileHomeDirectories(home: home, paths: additionalProfileHomes)
        var seen = Set<String>()
        return ([primary] + additional).filter {
            seen.insert($0.standardizedFileURL.resolvingSymlinksInPath().path).inserted
        }
    }

    private static func profileHomeDirectories(home: URL, paths: [String]) -> [URL] {
        paths.compactMap { raw -> URL? in
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.contains("\0") else { return nil }
            if path == "~" { return home }
            if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
            guard path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    public static func orcaSessionsDirectories(
        home: URL,
        env: [String: String],
        additionalProfileHomes: [String] = []) -> [URL]
    {
        #if os(macOS)
        let config = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        #else
        let config = self.orcaConfigDirectory(home: home, env: env)
        #endif
        let primary = config.appendingPathComponent("orca/agy-sessions", isDirectory: true)
        let additional = self.profileHomeDirectories(home: home, paths: additionalProfileHomes)
            .compactMap { url -> URL? in
                let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
                if resolved.lastPathComponent == "agy-sessions" { return resolved }
                let child = resolved.appendingPathComponent("agy-sessions", isDirectory: true)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: child.path, isDirectory: &isDirectory),
                      isDirectory.boolValue
                else { return nil }
                return child
            }
        var seen = Set<String>()
        return ([primary] + additional).filter {
            seen.insert($0.standardizedFileURL.resolvingSymlinksInPath().path).inserted
        }
    }

    static func orcaConfigDirectory(home: URL, env: [String: String]) -> URL {
        if let path = env["XDG_CONFIG_HOME"], !path.isEmpty, path.hasPrefix("/"), !path.contains("\0") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return home.appendingPathComponent(".config", isDirectory: true)
    }

    public static func conversationsDirectory(home: URL, env: [String: String] = [:]) -> URL {
        self.geminiHomeDirectory(home: home, env: env)
            .appendingPathComponent("antigravity-cli", isDirectory: true)
            .appendingPathComponent("conversations", isDirectory: true)
    }

    public static func appDataDirectory(home: URL, env: [String: String] = [:]) -> URL {
        self.geminiHomeDirectory(home: home, env: env)
            .appendingPathComponent("antigravity", isDirectory: true)
    }

    /// Tokscale cache alternative: `~/.config/tokscale/antigravity-cache/sessions`
    public static func tokscaleCacheDirectory(home: URL) -> URL {
        home.appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("tokscale", isDirectory: true)
            .appendingPathComponent("antigravity-cache", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    /// Count offline conversations (`.db` files). Cheap, no SQLite open.
    public static func countConversations(
        home: URL,
        env: [String: String] = [:],
        fileManager: FileManager = .default) -> Int
    {
        let primary = self.conversationsDirectory(home: home, env: env)
        let appData = self.appDataDirectory(home: home, env: env)
        let appDataConversations = appData.appendingPathComponent("conversations", isDirectory: true)
        let primaryCount = self.countFiles(in: primary, extension: "db", fileManager: fileManager)
        let appDataCount = self.countFiles(in: appData, extension: "db", fileManager: fileManager)
        let appDataConvCount = self.countFiles(in: appDataConversations, extension: "db", fileManager: fileManager)
        let orcaCount = self.orcaSessionsDirectories(home: home, env: env).reduce(0) { total, root in
            guard let sessions = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]) else { return total }
            return total + sessions.reduce(0) { count, session in
                guard let values = try? session.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { return count }
                let conversations = session.appendingPathComponent("conversations", isDirectory: true)
                guard let directory = try? conversations.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      directory.isDirectory == true, directory.isSymbolicLink != true else { return count }
                return count + self.countFiles(in: conversations, extension: "db", fileManager: fileManager)
            }
        }
        let totalDB = primaryCount + appDataCount + appDataConvCount + orcaCount
        if totalDB > 0 { return totalDB }
        // Fallback to tokscale JSONL cache (also counts as offline availability)
        let cache = self.tokscaleCacheDirectory(home: home)
        return self.countFiles(in: cache, extension: "jsonl", fileManager: fileManager)
    }

    public static func hasOfflineData(
        home: URL,
        env: [String: String] = [:],
        fileManager: FileManager = .default) -> Bool
    {
        self.countConversations(home: home, env: env, fileManager: fileManager) > 0
    }

    private static func countFiles(in directory: URL, extension suffix: String, fileManager: FileManager) -> Int {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]) else { return 0 }
        return contents.count { url in
            guard url.pathExtension.lowercased() == suffix,
                  let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
            else { return false }
            return values.isRegularFile == true
        }
    }
}
