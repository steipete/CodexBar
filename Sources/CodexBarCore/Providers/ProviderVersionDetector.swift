#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

public enum ProviderVersionDetector {
    fileprivate struct ClaudeExecutableFingerprint: Equatable, Hashable {
        let realPath: String
        let modificationDate: Date
        let fileSize: UInt64
        let inode: UInt64
    }

    fileprivate struct ClaudeVersionCacheEntry {
        let fingerprint: ClaudeExecutableFingerprint
        let version: String
        let cachedAt: Date
    }

    fileprivate final class PendingDetection {
        let group = DispatchGroup()
        var result: String?
    }

    static let claudeVersionCacheTTL: TimeInterval = 30 * 60
    public final class ClaudeState: @unchecked Sendable {
        fileprivate let lock = NSLock()
        fileprivate var claudeVersionCache: ClaudeVersionCacheEntry?
        fileprivate var claudePendingDetections: [ClaudeExecutableFingerprint: PendingDetection] = [:]

        #if DEBUG
        public var whichHook: ((String) -> String?)?
        public var attributesHook: ((String) -> [FileAttributeKey: Any]?)?
        public var runClaudeVersionHook: ((String) throws -> TTYCommandRunner.Result?)?
        public var nowHook: (() -> Date)?
        #endif

        public init() {}
    }

    @TaskLocal public static var claudeState = ClaudeState()

    #if DEBUG
    public static func resetHooksAndCache() {
        self.claudeState.lock.lock()
        self.claudeState.claudeVersionCache = nil
        self.claudeState.claudePendingDetections.removeAll()
        self.claudeState.whichHook = nil
        self.claudeState.attributesHook = nil
        self.claudeState.runClaudeVersionHook = nil
        self.claudeState.nowHook = nil
        self.claudeState.lock.unlock()
    }
    #endif

    private static func currentDate() -> Date {
        #if DEBUG
        return self.claudeState.nowHook?() ?? Date()
        #else
        return Date()
        #endif
    }

    private static func resolveRealPath(_ path: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        if realpath(path, &buffer) != nil {
            return buffer.withUnsafeBufferPointer { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else { return path }
                return String(cString: baseAddress)
            }
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }

    private static func getClaudeFingerprint(forPath path: String) -> ClaudeExecutableFingerprint? {
        let resolvedPath = self.resolveRealPath(path)
        #if DEBUG
        let attributesOpt = self.claudeState.attributesHook != nil ? self.claudeState
            .attributesHook?(resolvedPath) : try? FileManager.default
            .attributesOfItem(atPath: resolvedPath)
        #else
        let attributesOpt = try? FileManager.default.attributesOfItem(atPath: resolvedPath)
        #endif
        guard let attributes = attributesOpt else {
            return nil
        }
        guard let modificationDate = attributes[.modificationDate] as? Date,
              let fileSize = (attributes[.size] as? NSNumber)?.uint64Value,
              let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        else {
            return nil
        }
        return ClaudeExecutableFingerprint(
            realPath: resolvedPath,
            modificationDate: modificationDate,
            fileSize: fileSize,
            inode: inode)
    }

    private static func runClaudeVersionCommand(path: String) -> String? {
        let run: (String) throws -> TTYCommandRunner.Result? = { binary in
            try TTYCommandRunner().run(
                binary: binary,
                send: "",
                options: TTYCommandRunner.Options(
                    timeout: 5.0,
                    extraArgs: ["--version"],
                    initialDelay: 0.0,
                    useProviderProbeWorkingDirectory: true))
        }
        #if DEBUG
        let commandResult = try? (self.claudeState.runClaudeVersionHook ?? run)(path)
        #else
        let commandResult = try? run(path)
        #endif

        guard let commandResult,
              commandResult.completion == .processExited(status: 0)
        else { return nil }
        let trimmed = TextParsing.stripANSICodes(commandResult.text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func installedClaudeVersion(path: String) -> String? {
        let binary = URL(fileURLWithPath: self.resolveRealPath(path))
        let parent = binary.deletingLastPathComponent()
        // Provider-specific by design: Claude's native and Homebrew versioned installation paths.
        let version: String? = if parent.lastPathComponent == "versions",
                                  parent.deletingLastPathComponent().lastPathComponent == "claude"
        {
            binary.lastPathComponent
        } else if parent.deletingLastPathComponent().lastPathComponent == "claude-code",
                  binary.lastPathComponent == "claude"
        {
            parent.lastPathComponent
        } else {
            nil
        }
        if let version, version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil {
            return version
        }
        for root in [parent, parent.deletingLastPathComponent()] {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("package.json")),
                  let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = package["name"] as? String,
                  name == "@anthropic-ai/claude-code" || name.hasPrefix("@anthropic-ai/claude-code-"),
                  let version = package["version"] as? String,
                  version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil
            else { continue }
            return version
        }
        return nil
    }

    public static func claudeBinaryResolvable(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool
    {
        self.claudeBinaryPath(environment: environment, allowCommandExecution: true) != nil
    }

    private static func claudeBinaryPath(environment: [String: String], allowCommandExecution: Bool) -> String? {
        #if DEBUG
        if let whichHook = self.claudeState.whichHook {
            return whichHook("claude")
        }
        #endif
        return allowCommandExecution ? ClaudeCLIResolver.resolvedBinaryPath(environment: environment)
            : BinaryLocator.resolveClaudeBinary(
                env: environment, commandV: { _, _, _, _ in nil }, aliasResolver: { _, _, _, _, _ in nil })
    }

    public static func claudeVersion(
        environment: [String: String] = ProcessInfo.processInfo.environment) -> String?
    {
        self.claudeVersion(environment: environment, allowCommandExecution: true)
    }

    static func claudeVersion(environment: [String: String], allowCommandExecution: Bool) -> String? {
        guard let path = self.claudeBinaryPath(environment: environment, allowCommandExecution: allowCommandExecution)
        else { return nil }
        if let version = self.installedClaudeVersion(path: path) { return version }

        guard let fingerprint = getClaudeFingerprint(forPath: path) else {
            guard allowCommandExecution, ClaudeCLIBackgroundAvailability.allowsOpaqueChildExecution(
                binary: path,
                environment: environment)
            else { return nil }
            return self.runClaudeVersionCommand(path: path)
        }
        self.claudeState.lock.lock()
        let now = self.currentDate()
        let cacheAge = self.claudeState.claudeVersionCache.map { now.timeIntervalSince($0.cachedAt) }
        if let cached = self.claudeState.claudeVersionCache,
           cached.fingerprint == fingerprint,
           let cacheAge,
           cacheAge >= 0,
           cacheAge < self.claudeVersionCacheTTL
        {
            self.claudeState.lock.unlock()
            return cached.version
        }
        self.claudeState.claudeVersionCache = nil
        guard allowCommandExecution else {
            self.claudeState.lock.unlock()
            return nil
        }

        if let pending = self.claudeState.claudePendingDetections[fingerprint] {
            self.claudeState.lock.unlock()
            pending.group.wait()
            self.claudeState.lock.lock()
            let result = pending.result
            self.claudeState.lock.unlock()
            return result
        }

        guard ClaudeCLIBackgroundAvailability.allowsOpaqueChildExecution(
            binary: path,
            environment: environment)
        else {
            self.claudeState.lock.unlock()
            return nil
        }

        let pending = PendingDetection()
        pending.group.enter()
        self.claudeState.claudePendingDetections[fingerprint] = pending
        self.claudeState.lock.unlock()

        let result = self.runClaudeVersionCommand(path: path)
        let completedAt = self.currentDate()

        self.claudeState.lock.lock()
        pending.result = result
        if let version = result {
            self.claudeState.claudeVersionCache = ClaudeVersionCacheEntry(
                fingerprint: fingerprint,
                version: version,
                cachedAt: completedAt)
        }
        self.claudeState.claudePendingDetections.removeValue(forKey: fingerprint)
        pending.group.leave()
        self.claudeState.lock.unlock()

        return result
    }

    public static func codexVersion() -> String? {
        guard let path = TTYCommandRunner.which(CodexProviderDescriptor.descriptor.cli.name) else { return nil }
        let candidates = [
            ["--version"],
            ["version"],
            ["-v"],
        ]
        for args in candidates {
            if let version = Self.run(path: path, args: args) {
                return version
            }
        }
        return nil
    }

    public static func geminiVersion() -> String? {
        let env = ProcessInfo.processInfo.environment
        guard let path = BinaryLocator.resolveGeminiBinary(env: env, loginPATH: nil)
            ?? TTYCommandRunner.which(GeminiProviderDescriptor.descriptor.cli.name) else { return nil }
        let candidates = [
            ["--version"],
            ["-v"],
        ]
        for args in candidates {
            if let version = Self.run(path: path, args: args) {
                return version
            }
        }
        return nil
    }

    /// Provider-specific by design: Kimi ships its CLI in dedicated standalone installation directories.
    public static func kimiVersion() -> String? {
        self.kimiVersion(
            environment: ProcessInfo.processInfo.environment,
            home: FileManager.default.homeDirectoryForCurrentUser,
            pathLookup: { TTYCommandRunner.which("kimi") })
    }

    static func kimiVersion(environment: [String: String], home: URL, pathLookup: () -> String?) -> String? {
        let codeHome = environment["KIMI_CODE_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".kimi-code")
        let paths: [String?] = [
            pathLookup(),
            codeHome.appendingPathComponent("bin/kimi").path,
            home.appendingPathComponent(".local/bin/kimi").path,
        ]
        let candidates = paths.compactMap(\.self)
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            if let version = Self.run(path: path, args: ["--version"]) {
                return version
            }
        }
        return nil
    }

    static func run(
        path: String,
        args: [String],
        timeout: TimeInterval = 2.0,
        environment: [String: String]? = nil,
        mergeStandardError: Bool = false) -> String?
    {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        proc.environment = environment
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = mergeStandardError ? out : FileHandle.nullDevice
        proc.standardInput = nil
        let outputCapture = ProcessPipeCapture(pipe: out)
        outputCapture.start()

        let exitSemaphore = DispatchSemaphore(value: 0)
        proc.terminationHandler = { _ in
            exitSemaphore.signal()
        }

        do {
            try proc.run()
        } catch {
            outputCapture.stop()
            return nil
        }
        defer { ProcessExitRelease.afterExit(proc) }

        let didExit = exitSemaphore.wait(timeout: .now() + timeout) == .success
        if !didExit, !Self.forceExit(proc, exitSemaphore: exitSemaphore) {
            outputCapture.stop()
            return nil
        }

        let data = outputCapture.finishSynchronously(timeout: 0.25)
        guard proc.terminationStatus == 0,
              let text = ProcessPipeCapture.decodeUTF8(data)
                  .split(whereSeparator: \.isNewline).first
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func forceExit(_ proc: Process, exitSemaphore: DispatchSemaphore) -> Bool {
        guard proc.isRunning else { return true }

        proc.terminate()
        if exitSemaphore.wait(timeout: .now() + 0.5) == .success {
            return true
        }

        guard proc.isRunning else { return true }
        kill(proc.processIdentifier, SIGKILL)
        return exitSemaphore.wait(timeout: .now() + 1.0) == .success
    }
}
