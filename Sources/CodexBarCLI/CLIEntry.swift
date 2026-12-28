import CodexBarCore
import Commander
#if os(Linux)
import CoreFoundation
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
enum CodexBarCLI {
    static func main() async {
        if CodexBarCoreResourceSmoke.isRequested() {
            #if canImport(Darwin)
            Darwin.exit(CodexBarCoreResourceSmoke.run())
            #elseif canImport(Glibc)
            Glibc.exit(CodexBarCoreResourceSmoke.run())
            #elseif canImport(Musl)
            Musl.exit(CodexBarCoreResourceSmoke.run())
            #endif
        }
        self.serveOrEnableKeychainACLInspectionSubprocess()
        self.configureLinuxTimeZoneIfNeeded()

        let rawArgv = Array(CommandLine.arguments.dropFirst())
        let argv = Self.effectiveArgv(rawArgv)
        let outputPreferences = CLIOutputPreferences.from(argv: argv)
        let errorOutputPreferences: CLIOutputPreferences? = argv.first == "dashboard" ? nil : outputPreferences

        Self.handleImmediateCommands(argv)

        let program = Program(descriptors: Self.commandDescriptors(for: argv.first))

        do {
            HTTPDiskStorage.disable()
            ProviderNetworkProxy.configureCLI(environment: ProcessInfo.processInfo.environment)
            let invocation = try program.resolve(arguments: argv)
            Self.bootstrapLogging(path: invocation.path, values: invocation.parsedValues)
            UserProviderPluginRegistry.refresh()
            switch invocation.path {
            case ["cards"], ["usage"]:
                await self.runUsageDisplay(path: invocation.path, values: invocation.parsedValues)
            case let path where path.first == "codex-accounts":
                await self.runCodexAccounts(path: path, values: invocation.parsedValues)
            case ["cost"]:
                await self.runCost(invocation.parsedValues)
            case ["sessions", "list"]:
                await self.runSessions(invocation.parsedValues)
            case ["sessions", "focus"]:
                await self.runSessionsFocus(invocation.parsedValues)
            case ["dashboard"]:
                await self.runDashboard(invocation.parsedValues)
            case ["snapshot"]:
                try await self.runSnapshot(invocation.parsedValues)
            case ["serve"]:
                await self.runServe(invocation.parsedValues)
            case let path where path.first == "config":
                await self.runConfig(path: path, values: invocation.parsedValues)
            case let path where path.first == "hooks":
                await self.runHooks(path: path, values: invocation.parsedValues)
            case ["cache", "clear"]:
                self.runCacheClear(invocation.parsedValues)
            case ["cookie", "refresh"]:
                await self.runCookieRefreshWithTermination(invocation.parsedValues)
            case ["diagnose"]:
                let signalMonitor = CLITerminationSignalMonitor { signalNumber in
                    CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
                }
                defer { signalMonitor.cancel() }
                await self.runDiagnose(invocation.parsedValues)
            case ["guard"]:
                await self.runGuard(invocation.parsedValues)
            case let path where path.first == "plugin":
                self.runPluginSecret(path: path, values: invocation.parsedValues)
            case let path where path.first == "plugins":
                await self.runPlugins(path: path, values: invocation.parsedValues)
            default:
                Self.exit(
                    code: .failure,
                    message: "Unknown command",
                    output: outputPreferences,
                    kind: .args)
            }
        } catch let error as CommanderProgramError {
            let exitCode: ExitCode = argv.first == "guard" ? .usage : .failure
            Self.exit(
                code: exitCode,
                message: argv.starts(with: ["plugin", "secret"])
                    ? "Use codexbar plugin secret set|unset <plugin> <key>; pipe the value into stdin."
                    : error.description,
                output: errorOutputPreferences,
                kind: .args)
        } catch {
            Self.exit(
                code: .failure,
                message: error.localizedDescription,
                output: errorOutputPreferences,
                kind: .runtime)
        }
    }

    private static func runUsageDisplay(path: [String], values: ParsedValues) async {
        let signalMonitor = CLITerminationSignalMonitor { signalNumber in
            CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
        }
        defer { signalMonitor.cancel() }
        switch path {
        case ["cards"]:
            await self.runCards(values)
        default:
            await self.runUsage(values)
        }
    }

    private static func runCookieRefreshWithTermination(_ values: ParsedValues) async {
        let signalMonitor = CLITerminationSignalMonitor { signalNumber in
            CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
        }
        defer { signalMonitor.cancel() }
        await self.runCookieRefresh(values)
    }

    static func commandDescriptor(
        _ name: String,
        _ abstract: String,
        options: some CommanderParsable) -> CommandDescriptor
    {
        CommandDescriptor(
            name: name,
            abstract: abstract,
            discussion: nil,
            signature: CommandSignature.describe(options).flattened())
    }

    private static func hooksCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "hooks",
            abstract: "Run external commands on quota/provider events",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                self.commandDescriptor("list", "List configured hooks", options: HooksOptions()),
                self.commandDescriptor("enable", "Enable hooks", options: HooksOptions()),
                self.commandDescriptor("disable", "Disable hooks", options: HooksOptions()),
                self.commandDescriptor("test", "Fire matching hooks for an event", options: HooksTestOptions()),
                self.commandDescriptor(
                    "watch",
                    "Poll providers and fire hooks on quota/status changes",
                    options: HooksWatchOptions()),
            ],
            defaultSubcommandName: "list")
    }

    private static func handleImmediateCommands(_ argv: [String]) {
        // This callback runs on interactive agy state changes; it needs no config, plugins, or provider startup.
        if argv == ["antigravity-statusline"] {
            do {
                try AntigravityStatusLine.capture(from: .standardInput)
            } catch {
                self.writeStderr(AntigravityStatusLine.captureFailureDescription(error) + "\n")
                self.platformExit(1)
            }
            self.platformExit(0)
        }
        // Fast path: global help/version before building descriptors.
        if let helpIndex = argv.firstIndex(where: { $0 == "-h" || $0 == "--help" }) {
            let command = helpIndex == 0 ? argv.dropFirst().first : argv.first
            Self.printHelp(for: command)
        }
        if argv.contains("-V") || argv.contains("--version") {
            Self.printVersion()
        }
    }

    static func commandDescriptors(for command: String? = nil) -> [CommandDescriptor] {
        let factories: [(name: String, make: () -> CommandDescriptor)] = [
            ("codex-accounts", Self.codexAccountsCommandDescriptor),
            ("cards", {
                Self.commandDescriptor("cards", "Print usage as a terminal card grid", options: CardsOptions())
            }),
            ("usage", {
                Self.commandDescriptor("usage", "Print usage as text or JSON", options: UsageOptions())
            }),
            ("guard", {
                Self.commandDescriptor(
                    "guard",
                    "Exit non-zero when a provider lacks quota headroom (for gating scripts)",
                    options: GuardOptions())
            }),
            ("cost", {
                Self.commandDescriptor("cost", "Print local cost usage as text or JSON", options: CostOptions())
            }),
            ("sessions", {
                CommandDescriptor(
                    name: "sessions",
                    abstract: "List live Codex, Claude Code, pi, and OMP sessions",
                    discussion: nil,
                    signature: CommandSignature(),
                    subcommands: [
                        Self.commandDescriptor(
                            "list",
                            "List live Codex, Claude Code, pi, and OMP sessions",
                            options: SessionsOptions()),
                        Self.commandDescriptor(
                            "focus",
                            "Focus the window for a session",
                            options: SessionsFocusOptions()),
                    ],
                    defaultSubcommandName: "list")
            }),
            ("serve", {
                Self.commandDescriptor(
                    "serve",
                    "Serve usage, cost, and dashboard JSON over HTTP",
                    options: ServeOptions())
            }),
            ("dashboard", {
                Self.commandDescriptor(
                    "dashboard",
                    "Print a dashboard-v1 snapshot as JSON",
                    options: DashboardOptions())
            }),
            ("snapshot", {
                Self.commandDescriptor(
                    "snapshot",
                    "Export the macOS usage share card as PNG",
                    options: SnapshotOptions())
            }),
            ("config", Self.configCommandDescriptor),
            ("hooks", Self.hooksCommandDescriptor),
            ("cache", {
                CommandDescriptor(
                    name: "cache",
                    abstract: "Cache management",
                    discussion: nil,
                    signature: CommandSignature(),
                    subcommands: [
                        Self.commandDescriptor(
                            "clear",
                            "Clear cookies, cost caches and stored usage history",
                            options: CacheOptions()),
                    ],
                    defaultSubcommandName: "clear")
            }),
            ("cookie", Self.cookieCommandDescriptor),
            ("diagnose", {
                Self.commandDescriptor(
                    "diagnose",
                    "Run provider diagnostic and emit safe JSON export",
                    options: DiagnoseOptions())
            }),
            ("plugins", Self.pluginsCommandDescriptor),
            ("plugin", Self.pluginCommandDescriptor),
        ]
        // Build option signatures only for the command being invoked.
        if let factory = factories.first(where: { $0.name == command }) {
            return [factory.make()]
        }
        return factories.map { $0.make() }
    }

    private static func configCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "config",
            abstract: "Config utilities",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                self.commandDescriptor("validate", "Validate config file", options: CLICommonOptions()),
                self.commandDescriptor("dump", "Print normalized config JSON", options: ConfigDumpOptions()),
                self.commandDescriptor("providers", "List provider enablement", options: CLICommonOptions()),
                self.commandDescriptor("enable", "Enable a provider", options: ConfigProviderToggleOptions()),
                self.commandDescriptor("disable", "Disable a provider", options: ConfigProviderToggleOptions()),
                self.commandDescriptor(
                    "login",
                    UsageFormatter.localized("Authentication"),
                    options: ConfigLoginOptions()),
                self.commandDescriptor("set-api-key", "Store a provider API key", options: ConfigSetAPIKeyOptions()),
                self.commandDescriptor(
                    "set-cookie",
                    "Store a provider manual cookie",
                    options: ConfigSetCookieOptions()),
                self.commandDescriptor(
                    "clear-credential",
                    "Clear a provider API key or manual cookie",
                    options: ConfigClearCredentialOptions()),
                self.commandDescriptor("set-source", "Store a provider data source", options: ConfigSetSourceOptions()),
                preferencesCommandDescriptor(),
            ],
            defaultSubcommandName: "validate")
    }

    private static func pluginsCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "plugins",
            abstract: "List or fetch user-installed provider plugins",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(
                    name: "list",
                    abstract: "List discovered local plugins",
                    discussion: nil,
                    signature: CommandSignature()),
                self.commandDescriptor(
                    "fetch",
                    "Fetch one plugin, interactively approving network access when needed",
                    options: PluginFetchOptions()),
            ],
            defaultSubcommandName: "list")
    }

    private static func cookieCommandDescriptor() -> CommandDescriptor {
        CommandDescriptor(
            name: "cookie",
            abstract: "Cookie management",
            discussion: nil,
            signature: CommandSignature(),
            subcommands: [
                CommandDescriptor(
                    name: "refresh",
                    abstract: "Re-import browser cookie for a provider",
                    discussion: "Clears the provider cookie cache and re-imports through its browser-backed " +
                        "web strategy. Prompt-capable browsers require --allow-keychain-prompt.",
                    signature: CommandSignature.describe(CookieOptions())),
            ],
            defaultSubcommandName: "refresh")
    }

    // MARK: - Helpers

    static func linuxTimeZoneBootstrapIdentifier(
        currentValue: String?,
        localTimeReadable: Bool,
        resolvedLocalTimePath: String?) -> String?
    {
        guard currentValue == nil, localTimeReadable else { return nil }
        return self.linuxTimeZoneIdentifier(from: resolvedLocalTimePath)
    }

    static func linuxTimeZoneIdentifier(from resolvedLocalTimePath: String?) -> String? {
        guard let resolvedLocalTimePath,
              let marker = resolvedLocalTimePath.range(of: "/zoneinfo/")
        else { return nil }

        var identifier = String(resolvedLocalTimePath[marker.upperBound...])
        for prefix in ["posix/", "right/"] where identifier.hasPrefix(prefix) {
            identifier.removeFirst(prefix.count)
        }

        let components = identifier.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." })
        else { return nil }
        return identifier
    }

    private static func serveOrEnableKeychainACLInspectionSubprocess() {
        #if os(macOS)
        if KeychainACLInspectionSubprocess.isRequested() {
            Darwin.exit(KeychainACLInspectionSubprocess.run())
        }
        KeychainACLInspectionSubprocess.enableForCurrentExecutable()
        #endif
    }

    private static func configureLinuxTimeZoneIfNeeded() {
        #if os(Linux)
        let currentValue = getenv("TZ").map { String(cString: $0) }
        let localTimeReadable = access("/etc/localtime", R_OK) == 0
        let resolvedLocalTimePath = self.resolvedLinuxLocalTimePath()
        guard let identifier = self.linuxTimeZoneBootstrapIdentifier(
            currentValue: currentValue,
            localTimeReadable: localTimeReadable,
            resolvedLocalTimePath: resolvedLocalTimePath)
        else { return }

        guard self.primeCoreFoundationTimeZone(identifier: identifier, filePath: "/etc/localtime") else { return }

        // FoundationEssentials reads the IANA identifier while legacy formatters use the
        // CoreFoundation cache primed above when /usr/share/zoneinfo is unavailable.
        setenv("TZ", identifier, 0)
        #endif
    }

    static func primeCoreFoundationTimeZone(identifier: String, filePath: String) -> Bool {
        #if os(Linux)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: filePath)), !data.isEmpty else { return false }
        guard let name = identifier.withCString({
            CFStringCreateWithCString(nil, $0, CFStringBuiltInEncodings.UTF8.rawValue)
        }) else { return false }
        guard let timeZoneData = data.withUnsafeBytes({ rawBuffer -> CFData? in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            return CFDataCreate(nil, bytes.baseAddress, bytes.count)
        }) else { return false }
        return CFTimeZoneCreate(nil, name, timeZoneData) != nil
        #else
        return false
        #endif
    }

    private static func resolvedLinuxLocalTimePath() -> String? {
        #if os(Linux)
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard realpath("/etc/localtime", &buffer) != nil else { return nil }
        return buffer.withUnsafeBufferPointer { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return nil }
            return String(cString: baseAddress)
        }
        #else
        return nil
        #endif
    }

    private static func bootstrapLogging(path: [String], values: ParsedValues) {
        CodexBarLog.bootstrapIfNeeded(self.loggingConfiguration(path: path, values: values))
    }

    static func loggingConfiguration(path: [String], values: ParsedValues) -> CodexBarLog.Configuration {
        let isJSON = values.flags.contains("jsonOutput") || values.flags.contains("jsonOnly")
        let verbose = values.flags.contains("verbose")
        let rawLevel = values.options["logLevel"]?.last
        let level = Self.resolvedLogLevel(verbose: verbose, rawLevel: rawLevel)
        let destination: CodexBarLog.Destination = path == ["diagnose"] ? .discard : .stderr
        return .init(destination: destination, level: level, json: isJSON)
    }

    static func resolvedLogLevel(verbose: Bool, rawLevel: String?) -> CodexBarLog.Level {
        CodexBarLog.parseLevel(rawLevel) ?? (verbose ? .debug : .error)
    }

    static func effectiveArgv(_ argv: [String]) -> [String] {
        guard let first = argv.first else { return ["usage"] }
        if first.hasPrefix("-") {
            return ["usage"] + argv
        }
        return argv
    }
}
