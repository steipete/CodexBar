import Foundation

public enum GoogleAIUltraProviderDescriptor {
    public static let descriptor = ProviderDescriptor(
        id: .googleaiultra,
        menuBarMetrics: ProviderMenuBarMetricCapabilities(supported: [.automatic, .primary]),
        metadata: ProviderMetadata(
            id: .googleaiultra,
            displayName: "Google AI Ultra",
            shortDisplayName: "AI Ultra",
            sessionLabel: "Monthly allowance",
            weeklyLabel: "Monthly allowance",
            opusLabel: nil,
            supportsOpus: false,
            supportsCredits: false,
            creditsHint: "",
            toggleTitle: "Show Google AI Ultra usage",
            cliName: "googleaiultra",
            defaultEnabled: false,
            widgetSelectable: false,
            burnDownWidgetSelectable: false,
            dashboardURL: "https://aistudio.google.com/docs/google-ai-plan-in-other-apps",
            statusPageURL: nil,
            statusLinkURL: nil),
        branding: ProviderBranding(
            iconStyle: .init(provider: .googleaiultra),
            iconResourceName: "ProviderIcon-googleaiultra",
            color: ProviderColor(hex: 0x4285F4),
            confettiPalette: [.init(hex: 0x4285F4), .init(hex: 0xEA4335), .init(hex: 0xFBBC04)]),
        tokenCost: ProviderTokenCostConfig(
            supportsTokenCost: false,
            noDataMessage: { "Google AI Ultra cost summary is not available." }),
        history: .unavailable,
        fetchPlan: ProviderFetchPlan(
            sourceModes: [.auto, .cli],
            pipeline: ProviderFetchPipeline(
                resolveStrategies: GoogleAIUltraCLIFetchStrategy.strategies,
                resolveFallbackError: GoogleAIUltraCLIFetchStrategy.fallbackError)),
        cli: ProviderCLIConfig(name: "googleaiultra", aliases: ["google-ai-ultra", "ai-ultra"], versionDetector: nil))
}

enum GoogleAIUltraCLIFetchStrategy: String, ProviderFetchStrategy {
    case hermes = "Hermes"
    case omp = "OMP"

    var id: String {
        self == .hermes ? "googleaiultra.cli" : "googleaiultra.omp"
    }

    var kind: ProviderFetchKind {
        .cli
    }

    static func strategies(_ context: ProviderFetchContext) -> [any ProviderFetchStrategy] {
        if SettingsValue.cleaned(context.env["HERMES_CLI_PATH"]) != nil { return [hermes] }
        if SettingsValue.cleaned(context.env["OMP_CLI_PATH"]) != nil { return [omp] }
        if self.profile(in: context.env) != nil { return [omp, hermes] }
        return [hermes, omp]
    }

    func shouldFallback(on error: Error, context _: ProviderFetchContext) -> Bool {
        self == .hermes || error as? ProviderFetchClassifiedError == Self.missing
    }

    static func fallbackError(_ prior: Error?, _ next: Error) -> Error {
        guard let prior = prior as? ProviderFetchClassifiedError, prior != missing,
              let error = next as? ProviderFetchClassifiedError else { return next }
        if error == Self.missing { return prior }
        guard error.kind == .authenticationExpired else { return error }
        guard prior.kind == .authenticationExpired else { return prior }
        return ProviderFetchClassifiedError(
            kind: .authenticationExpired, message: "Sign in to Google AI Ultra in Hermes Agent or OMP, then refresh.")
    }

    private static func profile(in environment: [String: String]) -> String? {
        environment["OMP_PROFILE"] ?? environment["PI_PROFILE"]
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let binary = self.binary(in: context.env) else { throw Self.missing }
        var arguments = ["usage", "--provider", "google-ai-ultra", "--json"]
        var environment = context.env
        if self == .omp {
            arguments.append("--no-extensions")
            switch OMPSessionRootResolver.normalizedProfile(Self.profile(in: environment)) {
            case .default: break
            case let .named(name): arguments.insert(contentsOf: ["--profile", name], at: 0)
            case .invalid:
                throw ProviderFetchClassifiedError(kind: .providerUnavailable, message: "Invalid OMP profile name.")
            }
            // OMP owns its login. Do not pass ambient provider credentials to the fallback CLI.
            let allowed: Set = [
                "HOME", "PATH", "USER", "TMPDIR", "LANG", "LC_ALL", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
                "XDG_CACHE_HOME", "XDG_STATE_HOME", "PI_CODING_AGENT_DIR", "PI_CONFIG_DIR", "OMP_PROFILE", "PI_PROFILE",
                "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
                "https_proxy", "http_proxy", "all_proxy", "no_proxy",
            ]
            environment = environment.filter { allowed.contains($0.key) }
            // CLIUsageCommand changes the working directory before launching OMP.
            if let dir = environment["PI_CODING_AGENT_DIR"], !dir.isEmpty, !dir.hasPrefix("/") {
                environment["PI_CODING_AGENT_DIR"] = URL(fileURLWithPath: dir, isDirectory: true).standardizedFileURL
                    .path
            }
        }
        let data: Data
        do {
            data = try await CLIUsageCommand.run(
                binary: binary,
                arguments: arguments,
                environment: environment,
                label: "\(self.rawValue.lowercased())-usage")
        } catch let error as SubprocessRunnerError {
            switch error {
            case .binaryNotFound: throw Self.missing
            case let .nonZeroExit(_, stderr) where CLIUsageCommand.requiresSignIn(stderr): throw self.signedOut
            case .timedOut:
                throw ProviderFetchClassifiedError(
                    kind: .providerUnavailable, message: "\(self.rawValue) usage timed out.")
            case .outputTooLarge: throw self.invalid
            case .launchFailed, .nonZeroExit: throw self.unavailable
            }
        }
        let usage = try self.parse(data)
        return self.makeResult(usage: usage, sourceLabel: "\(self.rawValue) CLI", observedAt: usage.updatedAt)
    }

    private func binary(in environment: [String: String]) -> String? {
        let name = self.rawValue.lowercased()
        let key = "\(name.uppercased())_CLI_PATH"
        let home = environment["HOME"] ?? NSHomeDirectory()
        let isolated = TestProcessSafety.isRunning ||
            environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1"
        if isolated, home == NSHomeDirectory() || !home.hasPrefix("/") || home == "/" { return nil }
        if let path = SettingsValue.cleaned(environment[key]) {
            guard path.hasPrefix("/"), !isolated || path.hasPrefix(home + "/") else { return nil }
            if FileManager.default.isExecutableProgram(atPath: path) { return path }
            if self == .omp { return nil }
        }
        if isolated {
            let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            return BinaryLocator.find(
                name, in: paths.filter { $0 == home || $0.hasPrefix(home + "/") }, fileManager: .default)
        }
        let paths = ["\(home)/.local/bin/\(name)", "/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"]
        return BinaryLocator.resolveBinary(
            name: name,
            overrideKey: key,
            env: environment,
            loginPATH: LoginShellPathCache.shared.current,
            commandV: ShellCommandLocator.commandV,
            aliasResolver: ShellCommandLocator.resolveAlias,
            wellKnownPaths: self == .omp ? ["\(home)/.bun/bin/omp"] + paths : paths,
            fileManager: .default,
            home: home)
    }

    private static let missing = ProviderFetchClassifiedError(
        kind: .providerUnavailable, message: "CLI not found. Install Hermes Agent or OMP and sign in.")
    private var signedOut: ProviderFetchClassifiedError {
        .init(kind: .authenticationExpired, message: "Sign in to Google AI Ultra in \(self.rawValue), then refresh.")
    }

    private var unavailable: ProviderFetchClassifiedError {
        let update = self == .hermes ? "the Hermes Google plugin" : "OMP"
        return .init(
            kind: .providerUnavailable,
            message: "\(self.rawValue) usage unavailable. Check your Google AI Ultra sign-in and update \(update).")
    }

    private var invalid: ProviderFetchClassifiedError {
        .init(kind: .parseFailure, message: "Invalid \(self.rawValue) usage report.")
    }

    private struct HermesReport: Decodable {
        struct Window: Decodable {
            let label: String
            let usedPercent: Double?
            let resetsAt: String?
        }

        let provider: String?
        let source: String?
        let fetchedAt: String?
        let windows: [Window]?
        let unavailableReason: String?
        let error: String?
    }

    private struct OMPEnvelope: Decodable {
        struct Account: Decodable {
            let provider: String
        }

        struct Report: Decodable {
            let provider: String
            let fetchedAt: Date
            let limits: [Limit]
            let metadata: Metadata?
        }

        struct Metadata: Decodable {
            let accountId: String?
            let email: String?
        }

        struct Limit: Decodable {
            let id: String
            let window: Window?
            let amount: Amount
        }

        struct Window: Decodable {
            let resetsAt: Date?
        }

        struct Amount: Decodable {
            let unit: String
            let used: Double?
            let usedFraction: Double?
        }

        let reports: [Report]?
        let accountsWithoutUsage: [Account]?
        let error: String?
    }

    func parse(_ data: Data, now: Date = Date()) throws -> UsageSnapshot {
        let decoder = JSONDecoder()
        let capturedAt: Date
        let used: Double
        var reset: Date?
        var identity: ProviderIdentitySnapshot?
        switch self {
        case .hermes:
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            guard let report = try? decoder.decode(HermesReport.self, from: data) else { throw self.invalid }
            if let reason = report.error ?? report.unavailableReason {
                throw CLIUsageCommand.requiresSignIn(reason) ? self.signedOut : self.unavailable
            }
            guard report.provider == "google-ai-ultra", report.source == "google",
                  let date = ISO8601DateParser.parse(report.fetchedAt),
                  let monthly = report.windows?.filter({ $0.label == "Monthly allowance" }), monthly.count == 1,
                  let percent = monthly[0].usedPercent else { throw self.invalid }
            capturedAt = date
            used = percent
            if let raw = monthly[0].resetsAt {
                guard let date = ISO8601DateParser.parse(raw) else { throw self.invalid }
                reset = date
            }
        case .omp:
            decoder.dateDecodingStrategy = .millisecondsSince1970
            guard let envelope = try? decoder.decode(OMPEnvelope.self, from: data) else { throw self.invalid }
            if let reason = envelope.error {
                throw CLIUsageCommand.requiresSignIn(reason) ? self.signedOut : self.unavailable
            }
            guard let reports = envelope.reports else { throw self.invalid }
            if reports.isEmpty {
                let hasAccount = envelope.accountsWithoutUsage?.contains { $0.provider == "google-ai-ultra" }
                throw hasAccount == true ? self.unavailable : self.signedOut
            }
            if reports.count(where: { $0.provider == "google-ai-ultra" }) > 1 {
                throw ProviderFetchClassifiedError(
                    kind: .parseFailure,
                    message: "Multiple Google AI Ultra accounts. Use an OMP profile with one Ultra account.")
            }
            guard reports.count == 1, let report = reports.first, report.provider == "google-ai-ultra",
                  report.fetchedAt.timeIntervalSince1970 > 0 else { throw self.invalid }
            let monthly = report.limits.filter { $0.id == "monthly" }
            guard monthly.count == 1, let limit = monthly.first, limit.amount.unit == "percent",
                  let percent = limit.amount.used ?? limit.amount.usedFraction.map({ $0 * 100 })
            else { throw self.invalid }
            capturedAt = report.fetchedAt
            used = percent
            reset = limit.window?.resetsAt
            if let metadata = report.metadata {
                identity = ProviderIdentitySnapshot(
                    providerID: .googleaiultra,
                    accountEmail: SettingsValue.cleaned(metadata.email),
                    accountOrganization: nil,
                    loginMethod: nil,
                    accountID: SettingsValue.cleaned(metadata.accountId))
            }
        }
        guard capturedAt <= now, (0...100).contains(used) else { throw self.invalid }
        var minutes: Int?
        if let reset {
            guard reset <= .distantFuture else { throw self.invalid }
            guard reset > now else { throw self.unavailable }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            if let start = calendar.date(byAdding: .month, value: -1, to: reset) {
                minutes = Int(reset.timeIntervalSince(start) / 60)
            }
        }
        let primary = RateWindow(
            usedPercent: used,
            windowMinutes: minutes,
            resetsAt: reset,
            resetDescription: nil,
            title: "Monthly allowance")
        return UsageSnapshot(
            primary: primary, secondary: nil, updatedAt: capturedAt, identity: identity, dataConfidence: .exact)
    }
}
