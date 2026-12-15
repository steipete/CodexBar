import Foundation

public struct SakanaCLIProbe: Sendable {
    static let officialAPIBaseURL = "https://api.sakana.ai/v1"

    public init() {}

    public func fetch(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date()) async throws -> UsageSnapshot
    {
        guard let executable = Self.executable(
            environment: environment,
            loginPATH: LoginShellPathCache.shared.current)
        else {
            throw SakanaCLIError.notInstalled
        }
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("codexbar-sakana-\(UUID().uuidString)", isDirectory: true)
        let sakanaHome = temporaryRoot.appendingPathComponent("home", isDirectory: true)
        let workspace = temporaryRoot.appendingPathComponent("workspace", isDirectory: true)
        try FileManager.default.createDirectory(at: sakanaHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)

        // The signed CLI owns its Keychain login and uses its bundled official endpoint. Strip every
        // SAKANA_* override from CodexBar's environment — including the API key projected from
        // provider settings and SAKANA_BASE_URL/SAKANA_CONSOLE_URL — so another account's key or an
        // endpoint override cannot reach the child, then pin the official API base explicitly.
        var commandEnvironment = environment.filter { !$0.key.uppercased().hasPrefix("SAKANA_") }
        commandEnvironment["SAKANA_HOME"] = sakanaHome.path
        commandEnvironment["SAKANA_BASE_URL"] = Self.officialAPIBaseURL
        commandEnvironment["SAKANA_DISABLE_AUTOUPDATE"] = "1"
        commandEnvironment["NO_COLOR"] = "1"
        commandEnvironment["TERM"] = "xterm-256color"
        commandEnvironment["PATH"] = PathBuilder.effectivePATH(
            purposes: [.tty], env: environment, loginPATH: LoginShellPathCache.shared.current)

        let task = Task.detached {
            defer { try? FileManager.default.removeItem(at: temporaryRoot) }
            let options = TTYCommandRunner.Options(
                rows: 100,
                cols: 160,
                timeout: 20,
                workingDirectory: workspace,
                extraArgs: ["-C", workspace.path],
                baseEnvironment: commandEnvironment,
                initialDelay: 0.5,
                stopOnSubstrings: [
                    "Plan",
                    "Usage is not available right now",
                    "no API key configured",
                    "state=blocked:kind=auth",
                ],
                settleAfterStop: 0.5,
                returnOnEmptyProcessExit: true)
            return try TTYCommandRunner().run(binary: executable, send: "/usage\n", options: options)
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        return try SakanaCLIParser.parse(result.text, now: now)
    }

    public static func executable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        loginPATH: [String]? = nil) -> String?
    {
        self.resolveExecutable(environment: environment, loginPATH: loginPATH, shellDiscovery: true)
    }

    /// Filesystem-only lookup for availability checks. `PluginCookieProviderImplementation.isAvailable`
    /// runs on the main actor and repeats every second, so that path must never spawn an interactive
    /// login shell; the async fetch path keeps full `command -v`/alias discovery.
    public static func installedExecutable(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        loginPATH: [String]? = LoginShellPathCache.shared.current) -> String?
    {
        self.resolveExecutable(environment: environment, loginPATH: loginPATH, shellDiscovery: false)
    }

    private static func resolveExecutable(
        environment: [String: String],
        loginPATH: [String]?,
        shellDiscovery: Bool) -> String?
    {
        if environment["SAKANA_CLI_PATH"] != nil {
            guard let path = SettingsValue.cleaned(environment["SAKANA_CLI_PATH"]),
                  FileManager.default.isExecutableProgram(atPath: path) else { return nil }
            return path
        }
        let home = SettingsValue.cleaned(environment["HOME"]).map {
            NSString(string: $0).expandingTildeInPath
        } ?? NSHomeDirectory()
        return BinaryLocator.resolveBinary(
            name: "sakana",
            overrideKey: "SAKANA_CLI_PATH",
            env: environment,
            loginPATH: loginPATH,
            commandV: { tool, shell, timeout, fileManager in
                guard shellDiscovery else { return nil }
                return ShellCommandLocator.commandV(tool, shell, timeout, fileManager)
            },
            aliasResolver: { tool, shell, timeout, fileManager, home in
                guard shellDiscovery else { return nil }
                return ShellCommandLocator.resolveAlias(tool, shell, timeout, fileManager, home)
            },
            wellKnownPaths: [
                "\(home)/.local/bin/sakana",
                "/opt/homebrew/bin/sakana",
                "/usr/local/bin/sakana",
            ],
            fileManager: .default,
            home: home)
    }
}

public enum SakanaCLIError: LocalizedError, Sendable, Equatable {
    case notInstalled
    case missingCredentials
    case parseFailed

    public var errorDescription: String? {
        switch self {
        case .notInstalled:
            "Sakana Code CLI is not installed. Install `sakana` or set SAKANA_API_KEY."
        case .missingCredentials:
            "Sakana Code is not signed in. Run `sakana login` or set SAKANA_API_KEY."
        case .parseFailed:
            "Sakana CLI /usage returned no recognizable quota data. Open `sakana` and retry `/usage`."
        }
    }
}

enum SakanaCLIParser {
    static func parse(_ output: String, now: Date = Date()) throws -> UsageSnapshot {
        if output.contains("state=blocked:kind=auth") {
            throw SakanaCLIError.missingCredentials
        }
        let rendered = TextParsing.stripANSICodes(ClaudeCLIScreen.render(output))
        if rendered
            .range(of: "no API key configured|not signed in|run `sakana login`", options: .regularExpression) != nil
        {
            throw SakanaCLIError.missingCredentials
        }
        let lines = rendered.split(whereSeparator: \.isNewline).map { line in
            line.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        }
        let plan = lines.first(where: { $0.hasPrefix("Plan ") }).map {
            String($0.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let primary = try self.window(lines: lines, label: "Window", minutes: 300)
        let secondary = try self.window(lines: lines, label: "Week", minutes: 10080)
        let details = try self.balanceDetails(lines: lines)
        guard plan != nil || primary != nil || secondary != nil || !details.isEmpty else {
            throw SakanaCLIError.parseFailed
        }
        return UsageSnapshot(
            primary: primary,
            secondary: secondary,
            details: details,
            updatedAt: now,
            identity: plan.map {
                ProviderIdentitySnapshot(
                    providerID: .sakana,
                    accountEmail: nil,
                    accountOrganization: nil,
                    loginMethod: $0)
            })
    }

    private static func window(lines: [String], label: String, minutes: Int) throws -> RateWindow? {
        guard let line = lines.first(where: { $0.hasPrefix("\(label) ") }) else { return nil }
        guard let parsed = TextParsing.firstNumber(pattern: #"([0-9]+(?:\.[0-9]+)?)%"#, text: line) else {
            throw SakanaCLIError.parseFailed
        }
        // Sakana Code renders `<1%` for positive quota usage below 0.5%. Keep a sub-1 value so
        // percent formatters render `<1%` instead of publishing an exact 1%.
        let qualified = line.range(of: #"<\s*[0-9]+(?:\.[0-9]+)?%"#, options: .regularExpression) != nil
        let usedPercent = qualified ? min(parsed, 1) * 0.25 : parsed
        let resetDescription = line.range(of: "resets in ", options: .caseInsensitive).map {
            String(line[$0.lowerBound...])
        }
        return RateWindow(
            usedPercent: usedPercent,
            windowMinutes: minutes,
            resetsAt: nil,
            resetDescription: resetDescription)
    }

    private static func balanceDetails(lines: [String]) throws -> [ProviderDetailSection] {
        guard let line = lines.first(where: { $0.hasPrefix("Balance ") }) else { return [] }
        let value = String(line.dropFirst(8)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw SakanaCLIError.parseFailed }
        let amount = TextParsing.firstNumber(pattern: #"\$([0-9]+(?:\.[0-9]+)?)"#, text: value)
        return try [ProviderDetailSection(title: "Extra usage", rows: [
            ProviderDetailSection.Row(label: "Balance", value: value, usageValue: amount),
        ])]
    }
}
