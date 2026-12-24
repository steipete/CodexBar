#if canImport(SQLite3)
import SQLite3
#elseif canImport(CSQLite3)
import CSQLite3
#endif
import Foundation

public struct CodexThreadMetadata: Equatable, Sendable {
    public let title: String?
    public let agentPath: String?

    public init(title: String?, agentPath: String?) {
        self.title = title
        self.agentPath = agentPath
    }
}

public struct CodexThreadMetadataReader: Sendable {
    public let databaseURL: URL
    private let sessionIndexURL: URL?

    public init(
        codexHomeDirectory: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resolvedWorkingDirectory: URL? = nil,
        fileManager: FileManager = .default)
    {
        let sqliteHomeDirectory = Self.sqliteHomeDirectory(
            codexHomeDirectory: codexHomeDirectory,
            environment: environment,
            resolvedWorkingDirectory: resolvedWorkingDirectory)
        self.databaseURL = Self.databaseURL(sqliteHomeDirectory: sqliteHomeDirectory, fileManager: fileManager)
        self.sessionIndexURL = codexHomeDirectory.appendingPathComponent("session_index.jsonl")
    }

    public init(databaseURL: URL) {
        self.databaseURL = databaseURL
        self.sessionIndexURL = nil
    }

    static func databaseURL(sqliteHomeDirectory: URL, fileManager: FileManager) -> URL {
        let candidates = (try? fileManager.contentsOfDirectory(
            at: sqliteHomeDirectory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])) ?? []
        return candidates
            .filter { $0.pathExtension == "sqlite" && $0.deletingPathExtension().lastPathComponent.hasPrefix("state_") }
            .max { Self.stateVersion($0) < Self.stateVersion($1) }
            ?? sqliteHomeDirectory.appendingPathComponent("state_5.sqlite")
    }

    public func metadata(for sessionIDs: Set<String>) -> [String: CodexThreadMetadata] {
        self.metadata(for: sessionIDs, indexedNames: self.sessionIndexNames(for: sessionIDs))
    }

    func metadata(
        for sessionIDs: Set<String>,
        indexedNames: [String: String])
        -> [String: CodexThreadMetadata]
    {
        guard !sessionIDs.isEmpty else { return [:] }
        var result: [String: CodexThreadMetadata] = [:]
        for id in sessionIDs {
            if let name = indexedNames[id] {
                result[id] = CodexThreadMetadata(title: name, agentPath: nil)
            }
        }
        #if canImport(SQLite3) || canImport(CSQLite3)
        var database: OpaquePointer?
        guard sqlite3_open_v2(self.databaseURL.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let database
        else {
            sqlite3_close(database)
            return result
        }
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 100)

        // Bound prompt-sized fallback titles before Swift conversion; SQLite counts Unicode code points for TEXT.
        let boundedTitle = "substr(title, 1, 256)"
        let queries = [
            "SELECT \(boundedTitle), agent_path FROM threads WHERE id = ?1 LIMIT 1",
            "SELECT \(boundedTitle), NULL FROM threads WHERE id = ?1 LIMIT 1",
        ]
        var statement: OpaquePointer?
        for query in queries where statement == nil {
            statement = try? CostUsageStore.prepare(database, query)
        }
        guard let statement else { return result }
        defer { sqlite3_finalize(statement) }

        for sessionID in sessionIDs {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            CostUsageStore.bind(sessionID, to: statement, at: 1)
            guard sqlite3_step(statement) == SQLITE_ROW else { continue }
            let title = indexedNames[sessionID] ?? Self.string(statement, column: 0)
            let agentPath = Self.string(statement, column: 1)
            if title != nil || agentPath != nil {
                result[sessionID] = CodexThreadMetadata(title: title, agentPath: agentPath)
            }
        }
        #endif
        return result
    }

    private func sessionIndexNames(for sessionIDs: Set<String>) -> [String: String] {
        guard let sessionIndexURL else { return [:] }
        return Self.sessionIndexNames(at: sessionIndexURL, for: sessionIDs)
    }

    static func indexedThreadNames(
        codexHomeDirectory: URL,
        sessionIDs: Set<String>)
        -> [String: String]
    {
        self.sessionIndexNames(
            at: codexHomeDirectory.appendingPathComponent("session_index.jsonl"),
            for: sessionIDs)
    }

    private static func sessionIndexNames(
        at sessionIndexURL: URL,
        for sessionIDs: Set<String>)
        -> [String: String]
    {
        guard !sessionIDs.isEmpty else { return [:] }
        let decoder = JSONDecoder()
        var names: [String: String] = [:]
        _ = try? CostUsageJsonl.scan(
            fileURL: sessionIndexURL,
            maxLineBytes: 64 * 1024,
            prefixBytes: 64 * 1024)
        { line in
            guard !line.wasTruncated,
                  let entry = try? decoder.decode(SessionIndexEntry.self, from: line.bytes),
                  sessionIDs.contains(entry.id)
            else { return }
            let name = entry.threadName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                names[entry.id] = name
            }
        }
        return names
    }

    private static func stateVersion(_ url: URL) -> Int {
        Int(url.deletingPathExtension().lastPathComponent.dropFirst("state_".count)) ?? 0
    }

    static func sqliteHomeDirectory(
        codexHomeDirectory: URL,
        environment: [String: String],
        resolvedWorkingDirectory: URL?)
        -> URL
    {
        self.sqliteHomeResolver(
            codexHomeDirectory: codexHomeDirectory, environment: environment)(resolvedWorkingDirectory)
    }

    static func sqliteHomeResolver(
        codexHomeDirectory: URL,
        environment: [String: String]) -> (URL?) -> URL
    {
        if let configured = self.configuredSQLiteHome(codexHomeDirectory: codexHomeDirectory) {
            return { _ in configured }
        }
        guard let path = environment["CODEX_SQLITE_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty else { return { _ in codexHomeDirectory } }
        if (path as NSString).isAbsolutePath {
            let home = URL(fileURLWithPath: path, isDirectory: true)
            return { _ in home }
        }
        return { $0?.appendingPathComponent(path, isDirectory: true) ?? codexHomeDirectory }
    }

    private static func configuredSQLiteHome(codexHomeDirectory: URL) -> URL? {
        // Only the user config is stable after a rollout is written. Codex can also apply trusted
        // project, managed, profile, and invocation layers, but their effective values are not
        // persisted in rollout metadata and may have changed by the time CodexBar scans it. Do not
        // read arbitrary project config here: an untrusted checkout could redirect us to unrelated
        // files. Explicit names from session_index.jsonl and agent paths persisted in rollouts take
        // precedence; this database lookup is a best-effort title fallback.
        let configURL = codexHomeDirectory.appendingPathComponent("config.toml")
        guard let handle = try? FileHandle(forReadingFrom: configURL) else { return nil }
        defer { try? handle.close() }
        // Hardly any config sets the key, and splitting a long one into lines is slow.
        guard let data = try? handle.read(upToCount: 256 * 1024),
              data.range(of: Data("sqlite_home".utf8)) != nil,
              let contents = String(data: data, encoding: .utf8),
              let rawPath = CodexConfigTOML.rootString("sqlite_home", in: contents),
              (rawPath as NSString).isAbsolutePath
        else { return nil }
        return URL(fileURLWithPath: rawPath, isDirectory: true)
    }

    private struct SessionIndexEntry: Decodable {
        let id: String
        let threadName: String

        private enum CodingKeys: String, CodingKey {
            case id
            case threadName = "thread_name"
        }
    }

    #if canImport(SQLite3) || canImport(CSQLite3)
    static func string(_ statement: OpaquePointer?, column: Int32) -> String? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL,
              let value = sqlite3_column_text(statement, column)
        else { return nil }
        let string = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
        return string.isEmpty ? nil : string
    }
    #endif
}
