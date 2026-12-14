import Foundation

struct PiFamilySessionRecord: Equatable, Sendable {
    let id: String
    let cwd: String?
    let sessionName: String?
    let startedAt: Date?
    let modifiedAt: Date
    let url: URL
}

enum PiFamilySessionRootLayout: Hashable, Sendable {
    case projectDirectories
    case direct
}

struct OMPSessionResolvedRoot: Hashable, Sendable {
    let url: URL
    let layout: PiFamilySessionRootLayout
}

enum PiFamilySessionFileParser {
    private static let maximumReadSize = 16 * 1024

    static func parse(
        url: URL,
        dialect: AgentSession.Dialect,
        modifiedAt: Date,
        now: Date) -> PiFamilySessionRecord?
    {
        guard let data = readPrefix(from: url) else { return nil }
        let lines = data.split(separator: 0x0A)
        guard let firstLine = lines.first, let first = Self.jsonObject(from: firstLine) else { return nil }

        let hasTitle = dialect == .omp && first["type"] as? String == "title"
        let header = hasTitle ? lines.dropFirst().first.flatMap(Self.jsonObject) : first
        guard let header, header["type"] as? String == "session", let id = header["id"] as? String else { return nil }
        // Provider-specific by design: Pi session files require the upstream v3 header contract.
        if dialect == .pi, header["version"] as? Int != 3 {
            return nil
        }

        let rawTitle = switch dialect {
        case .pi:
            Self.latestPiSessionName(in: url, prefixLines: lines)
        case .omp:
            (hasTitle ? first : header)["title"] as? String
        }
        let sessionName = rawTitle.flatMap(Self.sanitizedTitle)
        let startedAt = ISO8601DateParser.parse(header["timestamp"] as? String)

        return PiFamilySessionRecord(
            id: id,
            cwd: header["cwd"] as? String,
            sessionName: sessionName,
            startedAt: startedAt,
            modifiedAt: min(modifiedAt, now),
            url: url)
    }

    private static func latestPiSessionName(in url: URL, prefixLines: [Data]) -> String? {
        let latest = Self.latestPiSessionName(in: prefixLines[...])
        guard let handle = try? FileHandle(forReadingFrom: url) else { return latest }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size > UInt64(Self.maximumReadSize) else { return latest }

        let tailReadSize = 64 * 1024
        let offset = size > UInt64(tailReadSize) ? size - UInt64(tailReadSize) : 0
        do {
            try handle.seek(toOffset: offset)
            guard let tail = try handle.read(upToCount: tailReadSize) else { return latest }
            let lines = tail.split(separator: 0x0A).dropFirst(offset > 0 ? 1 : 0)
            return Self.latestPiSessionName(in: lines) ?? latest
        } catch {
            return latest
        }
    }

    private static func latestPiSessionName(in lines: ArraySlice<Data>) -> String? {
        for line in lines.reversed() {
            if let entry = jsonObject(from: line),
               entry["type"] as? String == "session_info",
               let name = entry["name"] as? String
            {
                return name
            }
        }
        return nil
    }

    private static func readPrefix(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.maximumReadSize) else { return nil }
        // At the read limit the final unterminated line may be a partial record.
        guard data.count == Self.maximumReadSize else { return data }
        guard let newline = data.lastIndex(of: 0x0A) else { return nil }
        return data[..<newline]
    }

    private static func jsonObject(from data: Data) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func sanitizedTitle(_ value: String) -> String? {
        var result = ""
        for scalar in value.unicodeScalars {
            guard !CharacterSet.controlCharacters.contains(scalar),
                  !CharacterSet.newlines.contains(scalar)
            else { continue }
            guard result.unicodeScalars.count < 64 else { break }
            result.unicodeScalars.append(scalar)
        }
        return result.isEmpty ? nil : result
    }
}

// swiftlint:disable:next type_body_length
struct PiFamilySessionScanner: Sendable {
    struct ScanInput: Sendable {
        let processes: [AgentProcessRecord]
        let cwdByPID: [Int32: String]
        @ProcessEnvironment private(set) var environment: [String: String]
        let now: Date
        let host: String
        let config: SessionScanConfig
    }

    private struct SessionRoot: Hashable, Sendable {
        let url: URL
        let layout: PiFamilySessionRootLayout
        var missingIsKnownEmpty = false
        var preserveAfterProcessExit = false
        /// Identifies a durable selector that can replace an older retained root.
        var retentionKey: String?
    }

    private struct SessionRootResolution {
        static let incomplete = Self(roots: [], isComplete: false)

        static func resolved(_ root: SessionRoot) -> Self {
            Self(roots: [root], isComplete: true)
        }

        let roots: [SessionRoot]
        let isComplete: Bool
    }

    struct CostSessionRoot: Hashable, Sendable {
        let url: URL
        let missingIsKnownEmpty: Bool
        let resolutionIsComplete: Bool
        let preserveAfterProcessExit: Bool
        let retentionKeys: Set<String>

        init(
            url: URL,
            missingIsKnownEmpty: Bool,
            resolutionIsComplete: Bool = true,
            preserveAfterProcessExit: Bool = false,
            retentionKey: String? = nil,
            retentionKeys: Set<String> = [])
        {
            self.url = url
            self.missingIsKnownEmpty = missingIsKnownEmpty
            self.resolutionIsComplete = resolutionIsComplete
            self.preserveAfterProcessExit = preserveAfterProcessExit
            self.retentionKeys = retentionKeys.union(retentionKey.map { [$0] } ?? [])
        }
    }

    enum RetainedSettingsRootResolution: Sendable {
        case resolved(url: URL, retentionKey: String)
        case removed
        case unavailable
    }

    static func scan(
        input: ScanInput,
        directoryBudget: inout DirectoryMetadataScanBudget) -> [AgentSession]
    {
        let now = input.now
        let config = input.config
        // Provider-specific by design: Pi-family sessions are correlated only with Pi provider processes.
        let liveProcesses = Array(AgentSessionCorrelation.newestProcessesFirst(
            input.processes.filter { AgentPSOutputParser.provider(for: $0) == .pi })
            .prefix(max(0, config.maxProcessCount)))
        var recordsByRoot: [String: [PiFamilySessionRecord]] = [:]
        var usedRecordURLs = Set<String>()
        var sessions: [AgentSession] = []

        for process in liveProcesses {
            let selectors = ProcessSelectors(process)
            guard let dialect = selectors.dialect else { continue }
            let cwd = input.cwdByPID[process.pid]
            var record: PiFamilySessionRecord?
            if let processStartedAt = process.startedAt, let cwd, !cwd.isEmpty {
                let processStandardizedCWD = Self.standardizedPath(cwd)
                let roots = Self.sessionRoots(for: selectors, dialect: dialect, cwd: cwd)
                for root in roots {
                    guard directoryBudget.hasTimeRemaining() else { break }
                    let canonicalRoot = OMPSessionRootResolver.canonicalURL(root.url)
                    let rootKey = "\(dialect.rawValue):\(root.layout):\(canonicalRoot.path)"
                    let rootRecords: [PiFamilySessionRecord]
                    if let cached = recordsByRoot[rootKey] {
                        rootRecords = cached
                    } else {
                        let discovered = Self.records(
                            in: canonicalRoot,
                            now: now,
                            dialect: dialect,
                            layout: root.layout,
                            directoryBudget: &directoryBudget)
                        recordsByRoot[rootKey] = discovered
                        rootRecords = discovered
                    }

                    if let candidate = rootRecords.first(where: { candidate in
                        guard candidate.modifiedAt >= processStartedAt,
                              let recordCWD = candidate.cwd,
                              !recordCWD.isEmpty,
                              Self.standardizedPath(recordCWD) == processStandardizedCWD
                        else { return false }
                        return !usedRecordURLs.contains(OMPSessionRootResolver.canonicalURL(candidate.url).path)
                    }) {
                        record = candidate
                        usedRecordURLs.insert(OMPSessionRootResolver.canonicalURL(candidate.url).path)
                        break
                    }
                }
            }

            // Provider-specific by design: this branch emits a Pi-family AgentSession with its fixed provider identity.
            sessions.append(AgentSession(
                id: record?.id ?? "pid:\(process.pid)",
                provider: .pi,
                dialect: dialect,
                source: .cli,
                state: config.state(
                    lastActivityAt: record?.modifiedAt,
                    now: now,
                    hasLiveProcess: true),
                pid: process.pid,
                cwd: cwd,
                projectName: Self.projectName(cwd),
                sessionName: record?.sessionName,
                startedAt: record?.startedAt ?? process.startedAt,
                lastActivityAt: record?.modifiedAt,
                transcriptPath: record?.url.path,
                host: input.host))
        }

        var seen = Set<String>()
        return sessions
            .sorted { lhs, rhs in
                if lhs.state != rhs.state {
                    return lhs.state == .active
                }
                let lhsDate = lhs.lastActivityAt ?? lhs.startedAt ?? .distantPast
                let rhsDate = rhs.lastActivityAt ?? rhs.startedAt ?? .distantPast
                if lhsDate != rhsDate {
                    return lhsDate > rhsDate
                }
                return (lhs.pid ?? Int32.min) > (rhs.pid ?? Int32.min)
            }
            .filter { seen.insert("\($0.host):\($0.id)").inserted }
    }

    private struct ProcessSelectors {
        let dialect: AgentSession.Dialect?
        let sessionDirectory: String?
        let profile: String?
        @ProcessEnvironment private(set) var environment: [String: String]?

        init(_ context: PiSessionProcessContext) {
            self.init(AgentProcessRecord(
                pid: 0,
                ppid: 0,
                startedAt: nil,
                command: context.command,
                arguments: context.arguments,
                piSelectorEnvironment: context.selectorEnvironment))
        }

        init(_ process: AgentProcessRecord) {
            self.dialect = AgentPSOutputParser.piDialect(for: process)
            let tokens = process.arguments ?? process.command.split(whereSeparator: \.isWhitespace).map(String.init)
            self.sessionDirectory = PiFamilySessionScanner.commandLineValue("--session-dir", in: tokens)
            self.profile = PiFamilySessionScanner.commandLineValue("--profile", in: tokens)
            if var environment = process.piSelectorEnvironment {
                // Relative HOME cannot be resolved against the scanner's own working directory.
                if let home = environment["HOME"], !home.hasPrefix("/") {
                    environment.removeValue(forKey: "HOME")
                }
                self.environment = environment
            } else {
                self.environment = self.sessionDirectory?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .hasPrefix("/") == true ? [:] : nil
            }
        }
    }

    private static func sessionRoots(
        for selectors: ProcessSelectors,
        dialect: AgentSession.Dialect,
        cwd: String) -> [SessionRoot]
    {
        guard let environment = selectors.environment else { return [] }
        // Provider-specific by design: Pi and OMP use different on-disk session-root contracts.
        return switch dialect {
        case .pi:
            self.piSessionRootResolution(selectors: selectors, cwd: cwd, environment: environment).roots
        case .omp:
            self.ompSessionRootResolution(selectors: selectors, cwd: cwd, environment: environment).roots
        }
    }

    /// Resolves the same Pi-family roots used by live-session discovery for historical cost scans.
    /// Keeping this in one resolver prevents the menu and cost surfaces from silently reading different stores.
    static func costSessionRoots(
        environment: [String: String],
        baseDirectory: URL? = nil) -> [CostSessionRoot]
    {
        self.costSessionRoots(
            environment: environment,
            baseDirectories: baseDirectory.map { [$0] })
    }

    /// Resolves historical roots for every known Pi project directory. Project-level Pi settings are
    /// relative to the process working directory, so a single app-wide current directory is not enough
    /// when several Pi processes are active in different projects.
    static func costSessionRoots(
        environment: [String: String],
        baseDirectories: [URL]? = nil,
        processContexts: [PiSessionProcessContext] = [],
        logger: CodexBarLogger = CodexBarLog.logger(LogCategories.tokenCost)) -> [CostSessionRoot]
    {
        var configuredCWDs = baseDirectories ?? []
        if configuredCWDs.isEmpty || !processContexts.isEmpty {
            // Live process roots augment the scanner's normal working directory so default and project history
            // remain visible after a process starts or exits.
            configuredCWDs.insert(
                URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
                at: 0)
        }
        var seenCWDs = Set<String>()
        let uniqueCWDs = configuredCWDs.map(OMPSessionRootResolver.canonicalURL)
            .filter { seenCWDs.insert($0.path).inserted }
        let processes = processContexts.map { (ProcessSelectors($0), $0.workingDirectory) }
        let hasExplicitProcessProfile = processes.contains { selectors, _ in
            selectors.dialect == .omp && (selectors.profile != nil ||
                selectors.environment?["OMP_PROFILE"] != nil || selectors.environment?["PI_PROFILE"] != nil)
        }
        // Provider-specific by design: historical cost scans must resolve both Pi dialects through the shared root
        // resolver.
        let dialects: [AgentSession.Dialect] = [.pi, .omp]
        var output: [CostSessionRoot] = []
        var outputIndexByPath: [String: Int] = [:]
        var skippedContexts = 0

        func appendCostRoot(_ root: CostSessionRoot) {
            let canonical = OMPSessionRootResolver.canonicalURL(root.url)
            let candidate = CostSessionRoot(
                url: canonical,
                missingIsKnownEmpty: root.missingIsKnownEmpty,
                resolutionIsComplete: root.resolutionIsComplete,
                preserveAfterProcessExit: root.preserveAfterProcessExit,
                retentionKeys: root.retentionKeys)
            guard let index = outputIndexByPath[canonical.path] else {
                outputIndexByPath[canonical.path] = output.count
                output.append(candidate)
                return
            }

            // A shared root can be discovered through both dialects. Preserve the strictest
            // availability contract and all durable provenance when those discoveries converge.
            let existing = output[index]
            output[index] = CostSessionRoot(
                url: canonical,
                missingIsKnownEmpty: existing.missingIsKnownEmpty && candidate.missingIsKnownEmpty,
                resolutionIsComplete: existing.resolutionIsComplete && candidate.resolutionIsComplete,
                preserveAfterProcessExit: existing.preserveAfterProcessExit || candidate.preserveAfterProcessExit,
                retentionKeys: existing.retentionKeys.union(candidate.retentionKeys))
        }

        for dialect in dialects {
            var roots: [SessionRoot] = []
            var rootResolutionIsComplete = true
            var hasExplicitSelection = Self.hasExplicitCostRootSelection(dialect: dialect, environment: environment)
            for (selectors, workingDirectory) in processes where selectors.dialect == dialect {
                let explicit = Self.hasExplicitProcessRootSelection(dialect: dialect, selectors: selectors)
                hasExplicitSelection = hasExplicitSelection || explicit
                // Unreadable discovery alone must not block otherwise readable history.
                guard let processEnvironment = selectors.environment else {
                    if explicit {
                        rootResolutionIsComplete = false
                    } else {
                        skippedContexts += 1
                    }
                    continue
                }
                // Only selectors independent of CWD may resolve after working-directory discovery fails.
                guard let contextCWD = workingDirectory?.path ??
                    (Self.hasCWDIndependentRootSelection(in: selectors, environment: processEnvironment) ? "/" : nil)
                else {
                    rootResolutionIsComplete = false
                    continue
                }
                let resolution: SessionRootResolution = switch dialect {
                // Provider-specific by design: this branch resolves the Pi dialect's session roots.
                case .pi:
                    Self.piSessionRootResolution(
                        selectors: selectors,
                        cwd: contextCWD,
                        environment: processEnvironment,
                        preserveSettingsRoot: workingDirectory != nil)
                case .omp:
                    Self.ompSessionRootResolution(
                        selectors: selectors,
                        cwd: contextCWD,
                        environment: processEnvironment,
                        suppressProfileDiscovery: hasExplicitProcessProfile)
                }
                // Only explicit selectors and settings survive process exit. Inherited roots must be re-resolved.
                for var root in resolution.roots {
                    if explicit {
                        root.preserveAfterProcessExit = true
                        root.retentionKey = root.retentionKey ?? Self.processRetentionKey(
                            dialect: dialect, selectors: selectors, cwd: contextCWD, environment: processEnvironment)
                    }
                    roots.append(root)
                }
                rootResolutionIsComplete = rootResolutionIsComplete && resolution.isComplete
            }
            for cwdURL in uniqueCWDs {
                let resolution: SessionRootResolution = switch dialect {
                // Provider-specific by design: this branch resolves the Pi dialect's session roots.
                case .pi:
                    Self.piSessionRootResolution(cwd: cwdURL.path, environment: environment)
                case .omp:
                    Self.ompSessionRootResolution(
                        cwd: cwdURL.path,
                        environment: environment,
                        suppressProfileDiscovery: hasExplicitProcessProfile)
                }
                roots.append(contentsOf: resolution.roots)
                rootResolutionIsComplete = rootResolutionIsComplete && resolution.isComplete
            }
            for root in roots {
                appendCostRoot(CostSessionRoot(
                    url: root.url,
                    missingIsKnownEmpty: root.missingIsKnownEmpty,
                    resolutionIsComplete: true,
                    preserveAfterProcessExit: root.preserveAfterProcessExit,
                    retentionKey: root.retentionKey))
            }
            if !rootResolutionIsComplete || (roots.isEmpty && hasExplicitSelection) {
                let unresolved = Self.unresolvedCostSessionRoot(for: dialect)
                appendCostRoot(CostSessionRoot(
                    url: unresolved,
                    missingIsKnownEmpty: false,
                    resolutionIsComplete: false))
            }
        }
        if skippedContexts > 0 {
            logger.warning(
                "Pi cost discovery skipped process contexts with unreadable environments",
                metadata: ["skippedContexts": String(skippedContexts)])
        }
        return output
    }

    private static func unresolvedCostSessionRoot(for dialect: AgentSession.Dialect) -> URL {
        // Keep an unresolved selection visible to the cost scanner without ever enumerating a
        // real directory. The completion flag is the source of truth; this path is only a stable
        // cache-key component and a defensive placeholder.
        URL(fileURLWithPath: "/.codexbar-unresolved-\(dialect.rawValue)", isDirectory: true)
    }

    private static func hasExplicitCostRootSelection(
        dialect: AgentSession.Dialect,
        environment: [String: String]) -> Bool
    {
        // Provider-specific by design: these environment keys select Pi-family history roots rather than generic
        // policy.
        let keys: [String] = switch dialect {
        case .pi:
            ["PI_CODING_AGENT_SESSION_DIR", "PI_CODING_AGENT_DIR"]
        case .omp:
            [
                "PI_CODING_AGENT_SESSION_DIR",
                "PI_CONFIG_DIR",
                "PI_CODING_AGENT_DIR",
                "OMP_PROFILE",
                "PI_PROFILE",
            ]
        }
        return keys.contains { Self.nonEmpty(environment[$0]) != nil }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    private static func hasExplicitProcessRootSelection(
        dialect: AgentSession.Dialect,
        selectors: ProcessSelectors) -> Bool
    {
        switch dialect {
        case .pi:
            selectors.sessionDirectory != nil
        case .omp:
            selectors.sessionDirectory != nil || selectors.profile != nil
        }
    }

    private static func hasCWDIndependentRootSelection(
        in selectors: ProcessSelectors,
        environment: [String: String]) -> Bool
    {
        if let selector = selectors.sessionDirectory ?? self.nonEmpty(environment["PI_CODING_AGENT_SESSION_DIR"]) {
            return self.isCWDIndependentPath(selector, environment: environment)
        }
        // Provider-specific by design: only Pi resolves an agent directory without a profile here.
        if selectors.dialect == .pi, let selector = self.nonEmpty(environment["PI_CODING_AGENT_DIR"]) {
            return self.isCWDIndependentPath(selector, environment: environment)
        }
        guard selectors.dialect == .omp,
              let profile = selectors.profile ?? environment["OMP_PROFILE"] ?? environment["PI_PROFILE"]
        else { return false }
        return OMPSessionRootResolver.canResolveNamedProfileWithoutWorkingDirectory(
            profile,
            environment: environment)
    }

    private static func isCWDIndependentPath(_ value: String, environment: [String: String]) -> Bool {
        self.isAbsoluteOrHomeRelative(value) && self.pathURL(value, cwd: "/", home: environment["HOME"]) != nil
    }

    private static func isAbsoluteOrHomeRelative(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("/") || trimmed == "~" || trimmed.hasPrefix("~/")
    }

    static func processRootSelectorKey(_ context: PiSessionProcessContext) -> String {
        let selectors = ProcessSelectors(context)
        // Model, prompt and presentation arguments do not select another history store.
        let components = [
            selectors.dialect?.rawValue ?? "unknown",
            context.workingDirectory?.standardizedFileURL.path ?? "<unresolved-cwd>",
            selectors.sessionDirectory ?? "<default-session-dir>",
            selectors.profile ?? "<default-profile>",
            PiProcessEnvironment.scopeKey(context.selectorEnvironment),
        ]
        return components.map { "\($0.utf8.count):\($0)" }.joined()
    }

    private static func processRetentionKey(
        dialect: AgentSession.Dialect,
        selectors: ProcessSelectors,
        cwd: String,
        environment: [String: String]) -> String?
    {
        if let selector = selectors.sessionDirectory,
           let url = pathURL(selector, cwd: cwd, home: environment["HOME"])
        {
            return "process:" + dialect.rawValue + ":session-dir:" + url.path
        }
        if dialect == .omp, let profile = selectors.profile {
            return "process:omp:profile:" + profile
        }
        return nil
    }

    private static func settingsRetentionKey(
        _ settingsURL: URL,
        sessionDirectory: String,
        resolvingDirectory: String,
        home: String?) -> String
    {
        let base = if self.isAbsoluteOrHomeRelative(sessionDirectory) {
            ""
        } else {
            ":base=" + OMPSessionRootResolver.canonicalURL(
                URL(fileURLWithPath: resolvingDirectory, isDirectory: true)).path
        }
        let homeEvidence = home.map { ":home=" + Data($0.utf8).base64EncodedString() } ?? ""
        return "settings:" + OMPSessionRootResolver.canonicalURL(settingsURL).path + base + homeEvidence
    }

    static func retainedSettingsRootResolution(retentionKey: String) -> RetainedSettingsRootResolution {
        let prefix = "settings:"
        guard retentionKey.hasPrefix(prefix) else { return .unavailable }
        var payload = String(retentionKey.dropFirst(prefix.count))
        guard !payload.isEmpty else { return .unavailable }

        let capturedHome: String?
        if let homeRange = payload.range(of: ":home=", options: .backwards) {
            guard let data = Data(base64Encoded: String(payload[homeRange.upperBound...])),
                  let home = String(data: data, encoding: .utf8), home.hasPrefix("/")
            else { return .unavailable }
            capturedHome = home
            payload = String(payload[..<homeRange.lowerBound])
        } else {
            capturedHome = nil
        }

        let baseMarker = ":base="
        let settingsPath: String
        let resolvingDirectory: String?
        if let baseRange = payload.range(of: baseMarker, options: .backwards) {
            settingsPath = String(payload[..<baseRange.lowerBound])
            let base = String(payload[baseRange.upperBound...])
            resolvingDirectory = base.isEmpty ? nil : base
        } else {
            settingsPath = payload
            resolvingDirectory = Self.inferredSettingsResolvingDirectory(
                for: URL(fileURLWithPath: settingsPath, isDirectory: false))
        }
        guard settingsPath.hasPrefix("/") else { return .unavailable }

        let settingsURL = URL(fileURLWithPath: settingsPath, isDirectory: false)
        switch Self.sessionDirectoryResolution(in: settingsURL) {
        case .missing:
            let fileManager = FileManager.default
            guard (try? fileManager.destinationOfSymbolicLink(atPath: settingsURL.path)) == nil else {
                return .unavailable
            }
            let parent = settingsURL.deletingLastPathComponent()
            switch Self.profileDirectoryInspection(parent) {
            case .readableDirectory:
                return .removed
            case .missing:
                // An absent .pi folder proves removal only while its owning project is reachable.
                guard (try? fileManager.destinationOfSymbolicLink(atPath: parent.path)) == nil,
                      let project = Self.inferredSettingsResolvingDirectory(for: settingsURL),
                      case .readableDirectory = Self.profileDirectoryInspection(
                          URL(fileURLWithPath: project, isDirectory: true))
                else { return .unavailable }
                return .removed
            case .notDirectory, .unavailable:
                return .unavailable
            }
        case .noSessionDirectory:
            return .removed
        case .unavailable:
            return .unavailable
        case let .configured(sessionDirectory):
            guard let resolvingDirectory = resolvingDirectory ??
                (self.isAbsoluteOrHomeRelative(sessionDirectory) ? "/" : nil)
            else {
                // A legacy global relative selector had no project provenance. Retain its old root
                // as unresolved rather than guessing which process directory originally resolved it.
                return .unavailable
            }
            // A retained process selector must not expand tilde using the GUI process's HOME.
            guard let url = Self.pathURL(
                sessionDirectory,
                cwd: resolvingDirectory,
                home: capturedHome)
            else {
                return .unavailable
            }
            return .resolved(
                url: OMPSessionRootResolver.canonicalURL(url),
                retentionKey: Self.settingsRetentionKey(
                    settingsURL,
                    sessionDirectory: sessionDirectory,
                    resolvingDirectory: resolvingDirectory,
                    home: capturedHome))
        }
    }

    private static func inferredSettingsResolvingDirectory(for settingsURL: URL) -> String? {
        let parent = settingsURL.deletingLastPathComponent()
        // Provider-specific by design: only Pi project settings use the `.pi/settings.json` path.
        guard parent.lastPathComponent == ".pi" else { return nil }
        let grandparent = parent.deletingLastPathComponent()
        // Project settings live at <project>/.pi/settings.json. Global settings use the
        // separate <home>/.pi/agent/settings.json layout and never reach this helper.
        return OMPSessionRootResolver.canonicalURL(grandparent).path
    }

    private static func ompSessionRootResolution(
        selectors: ProcessSelectors? = nil,
        cwd: String,
        environment: [String: String],
        suppressProfileDiscovery: Bool = false) -> SessionRootResolution
    {
        // OMP falls back to the environment if an explicit path cannot be expanded.
        for case let path? in [selectors?.sessionDirectory, environment["PI_CODING_AGENT_SESSION_DIR"]] {
            if let url = self.pathURL(path, cwd: cwd, home: environment["HOME"]) {
                return .resolved(SessionRoot(url: url, layout: .direct))
            }
        }

        guard let home = homeURL(environment) else { return .incomplete }
        var safeEnvironment = ["HOME": home.path]
        for key in [
            "PI_CONFIG_DIR",
            "PI_CODING_AGENT_DIR",
            "XDG_DATA_HOME",
            "OMP_PROFILE",
            "PI_PROFILE",
        ] {
            safeEnvironment[key] = environment[key]
        }
        if suppressProfileDiscovery,
           safeEnvironment["OMP_PROFILE"] == nil,
           safeEnvironment["PI_PROFILE"] == nil
        {
            // A live named profile is authoritative for this scan. Keep the ambient default root,
            // but do not broaden it to unrelated profiles discovered on disk.
            safeEnvironment["OMP_PROFILE"] = "default"
        }
        if let profile = selectors?.profile {
            safeEnvironment["OMP_PROFILE"] = profile
        }

        let usesDefaultRoot = selectors?.sessionDirectory == nil && selectors?.profile == nil &&
            !Self.hasExplicitCostRootSelection(dialect: .omp, environment: environment)
        let baseDirectory = URL(fileURLWithPath: cwd, isDirectory: true)
        var resolvedRoots = OMPSessionRootResolver.resolvedSessionRoots(
            environment: safeEnvironment,
            baseDirectory: baseDirectory).map { root in
            let canonical = OMPSessionRootResolver.canonicalURL(root.url)
            return SessionRoot(
                url: canonical,
                layout: root.layout,
                missingIsKnownEmpty: usesDefaultRoot && OMPSessionRootResolver.canonicalURL(
                    home.appendingPathComponent(".omp/agent/sessions", isDirectory: true)) == canonical)
        }
        var profileDiscoveryIsComplete = true

        if safeEnvironment["OMP_PROFILE"] == nil,
           safeEnvironment["PI_PROFILE"] == nil
        {
            let profileParents = OMPSessionRootResolver.profileDiscoveryDirectories(
                environment: safeEnvironment,
                baseDirectory: baseDirectory)
            for parent in profileParents {
                let resolution = Self.profileSessionRoots(in: parent)
                resolvedRoots.append(contentsOf: resolution.roots)
                profileDiscoveryIsComplete = profileDiscoveryIsComplete && resolution.isComplete
            }
        }

        var seen = Set<String>()
        let roots: [SessionRoot] = resolvedRoots.compactMap { root in
            let canonical = OMPSessionRootResolver.canonicalURL(root.url)
            guard seen.insert(canonical.path).inserted else { return nil }
            return SessionRoot(
                url: canonical,
                layout: root.layout,
                missingIsKnownEmpty: root.missingIsKnownEmpty,
                preserveAfterProcessExit: root.preserveAfterProcessExit,
                retentionKey: root.retentionKey)
        }
        return SessionRootResolution(
            roots: roots,
            isComplete: profileDiscoveryIsComplete)
    }

    private static func piSessionRootResolution(
        selectors: ProcessSelectors? = nil,
        cwd: String,
        environment: [String: String],
        preserveSettingsRoot: Bool = false) -> SessionRootResolution
    {
        if let path = selectors?.sessionDirectory ?? nonEmpty(environment["PI_CODING_AGENT_SESSION_DIR"]) {
            guard let url = pathURL(path, cwd: cwd, home: environment["HOME"]) else { return .incomplete }
            return .resolved(SessionRoot(url: url, layout: .direct))
        }
        if let agentDirectory = Self.nonEmpty(environment["PI_CODING_AGENT_DIR"]) {
            guard let agentRoot = pathURL(agentDirectory, cwd: cwd, home: environment["HOME"])
            else { return .incomplete }
            return .resolved(SessionRoot(
                url: agentRoot.appendingPathComponent("sessions", isDirectory: true),
                layout: .projectDirectories))
        }

        guard let home = Self.homeURL(environment) else { return .incomplete }
        // Provider-specific by design: Pi's settings paths are distinct from OMP's profile roots.
        let agent = home.appendingPathComponent(".pi/agent", isDirectory: true)
        let project = URL(fileURLWithPath: cwd, isDirectory: true).appendingPathComponent(".pi", isDirectory: true)
        for directory in [project, agent] {
            let settings = directory.appendingPathComponent("settings.json")
            switch Self.sessionDirectoryResolution(in: settings) {
            case let .configured(value):
                guard let url = Self.pathURL(value, cwd: cwd, home: home.path) else { return .incomplete }
                return .resolved(SessionRoot(
                    url: url,
                    layout: .direct,
                    preserveAfterProcessExit: preserveSettingsRoot,
                    retentionKey: Self.settingsRetentionKey(
                        settings, sessionDirectory: value, resolvingDirectory: cwd, home: home.path)))
            case .unavailable:
                return .incomplete
            case .missing, .noSessionDirectory:
                continue
            }
        }

        return .resolved(SessionRoot(
            url: agent.appendingPathComponent("sessions", isDirectory: true),
            layout: .projectDirectories,
            missingIsKnownEmpty: true))
    }

    private enum ProfileDirectoryInspection {
        case missing
        case notDirectory
        case readableDirectory
        case unavailable
    }

    private static func profileDirectoryInspection(_ url: URL) -> ProfileDirectoryInspection {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return .missing
        }
        guard isDirectory.boolValue else { return .notDirectory }
        guard fileManager.isReadableFile(atPath: url.path) else {
            return .unavailable
        }
        return .readableDirectory
    }

    private static func profileSessionRoots(in profilesDirectory: URL) -> SessionRootResolution {
        switch self.profileDirectoryInspection(profilesDirectory) {
        case .missing:
            return SessionRootResolution(roots: [], isComplete: true)
        case .notDirectory, .unavailable:
            return .incomplete
        case .readableDirectory:
            break
        }

        let profiles: [URL]
        do {
            profiles = try FileManager.default.contentsOfDirectory(
                at: profilesDirectory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])
        } catch {
            return .incomplete
        }

        var roots: [SessionRoot] = []
        var isComplete = true
        let canonicalProfilesDirectory = OMPSessionRootResolver.canonicalURL(profilesDirectory)
        for profile in profiles {
            guard roots.count < 64 else {
                isComplete = false
                break
            }
            let canonicalProfile = OMPSessionRootResolver.canonicalURL(profile)
            guard OMPSessionRootResolver.isWithin(
                root: canonicalProfilesDirectory,
                candidate: canonicalProfile)
            else { continue }
            switch Self.profileDirectoryInspection(canonicalProfile) {
            case .missing, .notDirectory:
                continue
            case .unavailable:
                isComplete = false
                continue
            case .readableDirectory:
                break
            }
            let layouts: [(String, PiFamilySessionRootLayout)] = [
                ("sessions", .direct),
                ("agent/sessions", .projectDirectories),
            ]
            for (path, layout) in layouts {
                let sessions = canonicalProfile.appendingPathComponent(path, isDirectory: true)
                switch Self.profileDirectoryInspection(sessions) {
                case .readableDirectory:
                    roots.append(SessionRoot(url: sessions, layout: layout))
                case .unavailable:
                    isComplete = false
                case .missing, .notDirectory:
                    break
                }
            }
        }
        return SessionRootResolution(
            roots: roots.sorted { $0.url.path < $1.url.path },
            isComplete: isComplete)
    }

    private enum PiSettingsSessionDirectoryResolution {
        case missing
        case noSessionDirectory
        case configured(String)
        case unavailable
    }

    private static func sessionDirectoryResolution(in settingsURL: URL) -> PiSettingsSessionDirectoryResolution {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: settingsURL.path, isDirectory: &isDirectory) else {
            return .missing
        }
        guard !isDirectory.boolValue,
              let values = try? settingsURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true,
              let fileSize = values.fileSize,
              fileSize <= 1024 * 1024,
              let data = try? Data(contentsOf: settingsURL, options: [.mappedIfSafe]),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return .unavailable
        }
        guard let rawValue = object["sessionDir"] else { return .noSessionDirectory }
        guard let sessionDir = rawValue as? String,
              !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return .unavailable
        }
        return .configured(sessionDir)
    }

    private static func commandLineValue(_ flag: String, in tokens: [String]) -> String? {
        let prefix = flag + "="
        for index in tokens.indices {
            if tokens[index] == flag, index + 1 < tokens.count {
                let value = tokens[index + 1]
                return value.hasPrefix("-") ? nil : value
            }
            if tokens[index].hasPrefix(prefix) {
                let value = String(tokens[index].dropFirst(prefix.count))
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    private static func pathURL(_ path: String, cwd: String, home: String?) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "~" || trimmed.hasPrefix("~/") {
            guard let home, home.hasPrefix("/") else { return nil }
        }
        let expanded: String = if trimmed == "~", let home {
            home
        } else if trimmed.hasPrefix("~/"), let home {
            URL(fileURLWithPath: home, isDirectory: true)
                .appendingPathComponent(String(trimmed.dropFirst(2)), isDirectory: true).path
        } else {
            trimmed
        }
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        return URL(fileURLWithPath: cwd, isDirectory: true)
            .appendingPathComponent(expanded, isDirectory: true).standardizedFileURL
    }

    private static func homeURL(_ environment: [String: String]) -> URL? {
        guard let home = environment["HOME"], !home.isEmpty else { return nil }
        return URL(fileURLWithPath: home, isDirectory: true).standardizedFileURL
    }

    private static func records(
        in root: URL,
        now: Date,
        dialect: AgentSession.Dialect,
        layout: PiFamilySessionRootLayout,
        directoryBudget: inout DirectoryMetadataScanBudget) -> [PiFamilySessionRecord]
    {
        let fileManager = FileManager.default
        var records: [PiFamilySessionRecord] = []
        let canonicalRoot = OMPSessionRootResolver.canonicalURL(root)

        guard directoryBudget.hasTimeRemaining() else { return [] }
        let projectDirectories: [URL]
        switch layout {
        case .direct:
            projectDirectories = [canonicalRoot]
        case .projectDirectories:
            let directories = directoryBudget.childDirectories(in: canonicalRoot, fileManager: fileManager)
            projectDirectories = directoryBudget.compactMapWhileTimeRemains(directories) { directory in
                let canonical = OMPSessionRootResolver.canonicalURL(directory)
                return OMPSessionRootResolver.isWithin(root: canonicalRoot, candidate: canonical) ? canonical : nil
            }.sorted { $0.path < $1.path }
        }

        for projectDirectory in projectDirectories {
            guard directoryBudget.hasTimeRemaining() else { break }
            let entries = directoryBudget.files(in: projectDirectory, fileManager: fileManager)
            let files = directoryBudget.compactMapWhileTimeRemains(entries) { entry -> URL? in
                guard entry.pathExtension == "jsonl" else { return nil }
                let file = OMPSessionRootResolver.canonicalURL(entry)
                guard OMPSessionRootResolver.isWithin(root: canonicalRoot, candidate: file),
                      Self.isDirectFile(in: file, projectDirectory: projectDirectory)
                else { return nil }
                return file
            }.sorted { $0.path < $1.path }

            for file in files {
                guard directoryBudget.hasTimeRemaining() else { break }
                guard let values = try? file.resourceValues(
                    forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                    values.isRegularFile == true,
                    let modifiedAt = values.contentModificationDate,
                    let record = PiFamilySessionFileParser.parse(
                        url: file,
                        dialect: dialect,
                        modifiedAt: modifiedAt,
                        now: now)
                else { continue }
                records.append(record)
            }
        }

        var seenURLs = Set<String>()
        var seenIDs = Set<String>()
        return records
            .sorted { lhs, rhs in
                if lhs.modifiedAt != rhs.modifiedAt {
                    return lhs.modifiedAt > rhs.modifiedAt
                }
                if lhs.id != rhs.id {
                    return lhs.id < rhs.id
                }
                return lhs.url.path < rhs.url.path
            }
            .filter {
                seenURLs.insert(OMPSessionRootResolver.canonicalURL($0.url).path).inserted &&
                    seenIDs.insert($0.id).inserted
            }
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func projectName(_ cwd: String?) -> String? {
        guard let cwd, !cwd.isEmpty else { return nil }
        let name = URL(fileURLWithPath: cwd).standardizedFileURL.lastPathComponent
        return name.isEmpty ? nil : name
    }

    private static func isDirectFile(in file: URL, projectDirectory: URL) -> Bool {
        file.deletingLastPathComponent().standardizedFileURL.path == projectDirectory.path
    }
}
