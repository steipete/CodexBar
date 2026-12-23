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
        let additional = additionalProfileHomes.compactMap { raw -> URL? in
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !path.contains("\0") else { return nil }
            if path == "~" { return home }
            if path.hasPrefix("~/") { return home.appendingPathComponent(String(path.dropFirst(2))) }
            guard path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        var seen = Set<String>()
        return ([primary] + additional).filter {
            seen.insert($0.standardizedFileURL.resolvingSymlinksInPath().path).inserted
        }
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
        let total = self.databaseDirectories(home: home, env: env).reduce(0) { count, directory in
            count + self.files(in: directory, fileManager: fileManager).count { $0.pathExtension.lowercased() == "db" }
        }
        if total > 0 { return total }
        // Fall back to the tokscale JSONL cache only when no databases exist.
        return self.files(in: self.tokscaleCacheDirectory(home: home), fileManager: fileManager)
            .count { $0.pathExtension.lowercased() == "jsonl" }
    }

    public static func hasOfflineData(
        home: URL,
        env: [String: String] = [:],
        fileManager: FileManager = .default) -> Bool
    {
        self.databaseDirectories(home: home, env: env).contains { directory in
            self.files(in: directory, fileManager: fileManager).contains { $0.pathExtension.lowercased() == "db" }
        } || self.files(in: self.tokscaleCacheDirectory(home: home), fileManager: fileManager)
            .contains { $0.pathExtension.lowercased() == "jsonl" }
    }

    private static func databaseDirectories(home: URL, env: [String: String]) -> [URL] {
        let appData = self.appDataDirectory(home: home, env: env)
        return [
            self.conversationsDirectory(home: home, env: env),
            appData,
            appData.appendingPathComponent("conversations", isDirectory: true),
        ]
    }

    private static func files(in directory: URL, fileManager: FileManager) -> [URL] {
        (try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [],
            options: [.skipsHiddenFiles])) ?? []
    }
}
