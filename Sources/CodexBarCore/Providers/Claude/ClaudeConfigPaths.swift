import Foundation

/// Resolves Claude-owned files from the fetch environment, matching Claude Code's profile boundary.
public enum ClaudeConfigPaths {
    public static let configDirectoryEnvironmentKey = "CLAUDE_CONFIG_DIR"
    public static let secureStorageDirectoryEnvironmentKey = "CLAUDE_SECURESTORAGE_CONFIG_DIR"

    /// Claude treats `CLAUDE_CONFIG_DIR` as one literal directory. Empty means the default `~/.claude` root.
    public static func configRoot(
        environment: [String: String],
        workingDirectory: URL? = nil) -> URL
    {
        if let configuredRoot = self.nonemptyLiteral(environment[self.configDirectoryEnvironmentKey]) {
            return self.directoryURL(configuredRoot, workingDirectory: workingDirectory)
        }
        return self.homeDirectory(environment: environment, workingDirectory: workingDirectory)
            .appendingPathComponent(".claude", isDirectory: true)
    }

    /// Local cost sources only; account credentials and cswap's private metadata are never read.
    public static func costProjectsRoots(
        accountConfigDirectory: String? = nil,
        environment: [String: String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        workingDirectory: URL? = nil) -> [URL]
    {
        if let directory = self.nonemptyLiteral(accountConfigDirectory) {
            return [self.directoryURL(directory, workingDirectory: workingDirectory)
                .appendingPathComponent("projects", isDirectory: true)]
        }
        var pathEnvironment = environment
        if pathEnvironment["HOME"]?.isEmpty ?? true {
            pathEnvironment["HOME"] = homeDirectory.path
        }
        let ownerHome = self.homeDirectory(environment: pathEnvironment, workingDirectory: workingDirectory)
        let configRoot = self.configRoot(environment: pathEnvironment, workingDirectory: workingDirectory)
        var roots = [configRoot.appendingPathComponent("projects", isDirectory: true)]
        if environment[self.configDirectoryEnvironmentKey]?.isEmpty ?? true {
            roots.insert(ownerHome.appendingPathComponent(".config/claude/projects", isDirectory: true), at: 0)
            roots.append(contentsOf: ClaudeDesktopProjectsLocator.roots(
                homeDirectory: ownerHome, fileManager: fileManager, includeAuditFiles: true))
        }

        let legacy = ownerHome.appendingPathComponent(".claude-swap-backup/sessions", isDirectory: true)
        #if os(Linux)
        let xdg = environment["XDG_DATA_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? ownerHome.appendingPathComponent(".local/share", isDirectory: true)
        let swapRoots = [legacy, xdg.appendingPathComponent("claude-swap/sessions", isDirectory: true)]
        #else
        let swapRoots = [legacy]
        #endif
        // cswap run stores profiles one level below sessions; shared-history projects may be symlinks.
        for root in swapRoots {
            let slots = (try? fileManager.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for slot in slots.sorted(by: { $0.path < $1.path }) {
                let parts = slot.lastPathComponent.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, let number = Int(parts[0]), number > 0 else { continue }
                let projects = slot.appendingPathComponent("projects", isDirectory: true)
                var isDirectory: ObjCBool = false
                if fileManager.fileExists(atPath: projects.path, isDirectory: &isDirectory), isDirectory.boolValue {
                    roots.append(projects)
                }
            }
        }
        var seen: Set<String> = []
        return roots.map(\.standardizedFileURL).filter { seen.insert($0.resolvingSymlinksInPath().path).inserted }
    }

    public static func accountConfigURL(
        environment: [String: String],
        workingDirectory: URL? = nil) -> URL
    {
        let root = self.configRoot(environment: environment, workingDirectory: workingDirectory)
        let profileConfig = root.appendingPathComponent(".config.json")
        if FileManager.default.fileExists(atPath: profileConfig.path) {
            return profileConfig
        }

        if self.nonemptyLiteral(environment[self.configDirectoryEnvironmentKey]) != nil {
            return root.appendingPathComponent(".claude.json")
        }
        return self.homeDirectory(environment: environment, workingDirectory: workingDirectory)
            .appendingPathComponent(".claude.json")
    }

    public static func credentialsURL(
        environment: [String: String],
        workingDirectory: URL? = nil) -> URL
    {
        var profile = environment
        if let secureRoot = environment[self.secureStorageDirectoryEnvironmentKey] {
            profile[self.configDirectoryEnvironmentKey] = secureRoot
        }
        return self.configRoot(environment: profile, workingDirectory: workingDirectory)
            .appendingPathComponent(".credentials.json")
    }

    public static func homeDirectory(
        environment: [String: String],
        workingDirectory: URL? = nil) -> URL
    {
        if let rawHome = self.nonemptyLiteral(environment["HOME"]) {
            return self.directoryURL(rawHome, workingDirectory: workingDirectory)
        }
        return FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    }

    private static func nonemptyLiteral(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    static func fallbackProfileDirectory(_ temporary: URL = FileManager.default.temporaryDirectory) -> URL {
        var info = stat()
        guard lstat(temporary.path, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0
        else { return .currentDirectory() }
        return temporary
    }

    private static func directoryURL(_ path: String, workingDirectory: URL?) -> URL {
        // `NSString.isAbsolutePath` treats `~/...` as absolute and Foundation expands it. Claude receives the
        // environment value directly, so only a leading POSIX slash is absolute here.
        if path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }

        // Keep relative profiles anchored to the original root even when auth launches in a private subfolder.
        // `appendingPathComponent` keeps `~` literal instead of applying shell-style expansion.
        let base = workingDirectory ?? ClaudeStatusProbe.availableProbeDirectory()
            ?? self.fallbackProfileDirectory()
        return base.appendingPathComponent(path, isDirectory: true).standardizedFileURL
    }
}
