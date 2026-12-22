import Foundation

/// The device login belongs to Muse. Its CLI can query the allowance even after a token rotation
/// removes CodexBar from the Keychain item's signing-team list.
struct MuseCLIFetchStrategy: ProviderFetchStrategy {
    let id = "muse.cli"
    let kind: ProviderFetchKind = .cli

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        if context.sourceMode == .cli { return true }
        return MuseCredentials.usesKeychainLogin(environment: context.env)
            && Self.executable(environment: context.env) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard !KeychainAccessGate.isDisabled else { throw MuseUsageError.keychainAccessDisabled }
        guard let binary = Self.executable(environment: context.env) else {
            throw SubprocessRunnerError.binaryNotFound("muse")
        }
        let snapshot = try await Self.fetchUsage(binary: binary, environment: context.env)
        return self.makeResult(usage: snapshot, sourceLabel: "cli", observedAt: snapshot.updatedAt)
    }

    func shouldFallback(on error: Error, context: ProviderFetchContext) -> Bool {
        guard context.sourceMode == .auto, let error = error as? MuseCLIError else { return false }
        switch error {
        case .unsupported:
            return true
        case .noUsage:
            // The existing opt-in team lookup can fill a window omitted by the CLI.
            return (context.settings?[MuseProviderSettingsKey.self]?.cookieSource ?? .off) != .off
        case .noAllowance, .malformed, .failed:
            return false
        }
    }

    /// A silent OAuth fallback cannot repair a denied grant. Keep the actionable CLI diagnostic.
    static func fallbackError(previous: Error?, current: Error) -> Error {
        guard let previous = previous as? MuseCLIError else { return current }
        switch current as? MuseUsageError {
        case .keychainAccessNotGranted, .keychainUnavailable, .missingCredentials: return previous
        default: return current
        }
    }

    static func executable(environment: [String: String]) -> String? {
        if let path = SettingsValue.cleaned(environment["MUSE_CLI_PATH"]) {
            guard path.hasPrefix("/"), FileManager.default.isExecutableProgram(atPath: path) else { return nil }
            return path
        }
        let path = PathBuilder.effectivePATH(purposes: [.tty], env: environment)
        let home = MuseCredentials.homeDirectory(environment: environment).path
        return BinaryLocator.find(
            "muse",
            in: path.split(separator: ":").map(String.init) + [
                "\(home)/.local/bin",
                "/opt/homebrew/bin",
                "/usr/local/bin",
            ],
            fileManager: .default)
    }

    static func fetchUsage(
        binary: String,
        environment: [String: String],
        timeout: TimeInterval = 15) async throws -> UsageSnapshot
    {
        let allowed: Set = [
            "HOME", "PATH", "USER", "TMPDIR", "LANG", "LC_ALL", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
            "TBH_CREDENTIAL_BACKEND",
            "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY", "https_proxy", "http_proxy", "all_proxy", "no_proxy",
        ]
        var env = environment.filter { allowed.contains($0.key) }
        env[MuseCredentials.authPathEnvironmentKey] = MuseCredentials.authFileURL(
            environment: environment, homeDirectory: FileManager.default.homeDirectoryForCurrentUser).path
        env["MUSE_NO_AUTO_UPDATE"] = "1"
        env["MUSE_LOGIN"] = "0"
        env["NO_COLOR"] = "1"
        let started = ProcessInfo.processInfo.systemUptime
        do {
            // Older builds can treat an unknown subcommand as a model prompt. Check the command
            // list before passing any positional argument, even for an explicitly selected CLI.
            let help = try await SubprocessRunner.run(
                binary: binary,
                arguments: ["--help"],
                environment: env,
                timeout: min(5, timeout),
                maxOutputBytes: 64 * 1024,
                standardInput: FileHandle.nullDevice,
                label: "muse help")
            guard Self.supportsUsage(help.stdout) else { throw MuseCLIError.unsupported }
            try Task.checkCancellation()
            let remaining = timeout - (ProcessInfo.processInfo.systemUptime - started)
            guard remaining > 0 else { throw SubprocessRunnerError.timedOut("muse usage") }
            let result = try await SubprocessRunner.run(
                binary: binary,
                arguments: ["usage", "--json"],
                environment: env,
                timeout: remaining,
                maxOutputBytes: 64 * 1024,
                standardInput: FileHandle.nullDevice,
                label: "muse usage")
            return try MuseCLIUsage.parse(result.stdout)
        } catch let SubprocessRunnerError.nonZeroExit(_, stderr) {
            // The CLI's stdout/stderr may include account details. Never surface either verbatim.
            if stderr.contains("unrecognized subcommand 'usage'") || stderr.contains("unknown command \"usage\"") {
                throw MuseCLIError.unsupported
            }
            if stderr.lowercased().contains("muse usage: not logged in") {
                throw MuseUsageError.missingCredentials
            }
            throw MuseCLIError.failed
        }
    }

    static func supportsUsage(_ help: String) -> Bool {
        var inCommands = false
        for line in help.split(whereSeparator: \.isNewline) {
            if !line.hasPrefix(" "), !line.hasPrefix("\t") {
                inCommands = line.trimmingCharacters(in: .whitespaces) == "Commands:"
                continue
            }
            guard inCommands else { continue }
            if line.split(maxSplits: 1, whereSeparator: \.isWhitespace).first == "usage" { return true }
        }
        return false
    }
}

enum MuseCLIError: LocalizedError, Equatable {
    case unsupported
    case noUsage
    case noAllowance
    case malformed
    case failed

    var errorDescription: String? {
        switch self {
        case .unsupported: "Update Muse Code to 1.4.13 or later to read subscription usage."
        case .noUsage: "Muse Code did not report usage for this window. Check your plan with `muse usage`."
        case .noAllowance: "Muse Code did not report a subscription allowance. Check your plan with `muse usage`."
        case .malformed: "Muse Code returned an unrecognized usage response. Check your Muse CLI version."
        case .failed: "Muse Code usage query failed. Check your login with `muse usage`."
        }
    }
}

/// Schema v1 reports percentages used and timestamps in milliseconds, unlike the OAuth response.
enum MuseCLIUsage {
    private struct Response: Decodable {
        let schemaVersion: Int
        let allowance: Allowance?
        let reason: String?
    }

    private struct Allowance: Decodable {
        let tier: String?
        let window: Period?
        let weekly: Period?
        let asOfMs: Double?
    }

    private struct Period: Decodable {
        let usedPercent: Double
        let resetsAtMs: Double?
        let windowDurationMins: Int?

        func rateWindow(defaultMinutes: Int) throws -> RateWindow {
            let minutes = self.windowDurationMins ?? defaultMinutes
            guard minutes > 0, minutes <= 525_600 else { throw MuseCLIError.malformed }
            return RateWindow(
                usedPercent: min(100, max(0, self.usedPercent)),
                windowMinutes: minutes,
                resetsAt: MuseCLIUsage.date(self.resetsAtMs),
                resetDescription: nil)
        }
    }

    private static func date(_ milliseconds: Double?) -> Date? {
        guard let milliseconds, milliseconds > 0, milliseconds <= 64_092_211_200_000 else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }

    static func parse(_ output: String, now: Date = Date()) throws -> UsageSnapshot {
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(output.utf8)),
              response.schemaVersion == 1 else { throw MuseCLIError.malformed }
        guard let allowance = response.allowance else {
            switch SettingsValue.cleaned(response.reason) {
            case nil: throw MuseCLIError.malformed
            case "not_logged_in": throw MuseUsageError.missingCredentials
            case "server_sent_no_usage", "no_usage": throw MuseCLIError.noUsage
            default: throw MuseCLIError.noAllowance
            }
        }
        guard SettingsValue.cleaned(response.reason) == nil else { throw MuseCLIError.malformed }
        let primary = try allowance.window?.rateWindow(defaultMinutes: 300)
        let secondary = try allowance.weekly?.rateWindow(defaultMinutes: 10080)
        guard primary != nil || secondary != nil else { throw MuseCLIError.malformed }

        let plan = SettingsValue.cleaned(allowance.tier)
        var rows: [ProviderDetailSection.Row] = []
        if let plan { try rows.append(.init(label: "Plan", value: plan)) }
        for window in [primary, secondary].compactMap(\.self) {
            guard let minutes = window.windowMinutes else { continue }
            try rows.append(.init(
                label: MuseProviderDescriptor.windowLabel(minutes: minutes),
                value: "\(Int(window.usedPercent.rounded()))%"))
        }
        return try UsageSnapshot(
            primary: primary,
            secondary: secondary,
            details: [.init(title: "Subscription", rows: rows)],
            updatedAt: min(self.date(allowance.asOfMs) ?? now, now),
            identity: ProviderIdentitySnapshot(
                providerID: .muse, accountEmail: nil, accountOrganization: nil, loginMethod: plan ?? "Muse login"),
            dataConfidence: .exact)
    }
}
