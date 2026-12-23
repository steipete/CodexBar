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
                resolveStrategies: Self.resolveStrategies,
                resolveFallbackError: Self.resolveFallbackError)),
        cli: ProviderCLIConfig(name: "googleaiultra", aliases: ["google-ai-ultra", "ai-ultra"], versionDetector: nil))

    private static func resolveStrategies(_ context: ProviderFetchContext) -> [any ProviderFetchStrategy] {
        let hasHermesOverride = Self.hasValue(context.env["HERMES_CLI_PATH"])
        let hasOMPOverride = Self.hasValue(context.env["OMP_CLI_PATH"])
        let hasOMPProfile = Self.hasValue(context.env["OMP_PROFILE"] ?? context.env["PI_PROFILE"])
        if hasOMPOverride, !hasHermesOverride {
            return [GoogleAIUltraOMPCLIFetchStrategy()]
        }
        if hasOMPProfile, !hasHermesOverride, GoogleAIUltraOMPCLIFetchStrategy.omp(in: context.env) != nil {
            return [GoogleAIUltraOMPCLIFetchStrategy()]
        }
        if hasHermesOverride, !hasOMPOverride, !hasOMPProfile {
            return [GoogleAIUltraCLIFetchStrategy()]
        }
        return [GoogleAIUltraCLIFetchStrategy(), GoogleAIUltraOMPCLIFetchStrategy()]
    }

    private static func resolveFallbackError(_ prior: Error?, _ next: Error) -> Error {
        guard let priorError = prior as? ProviderFetchClassifiedError,
              let nextError = next as? ProviderFetchClassifiedError
        else { return next }
        if priorError.kind == .authenticationExpired, nextError.kind == .authenticationExpired {
            return ProviderFetchClassifiedError(
                kind: .authenticationExpired,
                message: "Sign in to Google AI Ultra in Hermes Agent or OMP, then refresh.")
        }
        if priorError.kind != .authenticationExpired, nextError.kind == .authenticationExpired {
            return priorError
        }
        return nextError
    }

    static func hasValue(_ raw: String?) -> Bool {
        guard let raw else { return false }
        return !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

private enum GoogleAIUltraAllowanceSnapshot {
    struct Input {
        let usedPercent: Double
        let resetsAt: Date?
        let updatedAt: Date
        let identity: ProviderIdentitySnapshot?

        init(
            usedPercent: Double,
            resetsAt: Date?,
            updatedAt: Date,
            identity: ProviderIdentitySnapshot? = nil)
        {
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
            self.updatedAt = updatedAt
            self.identity = identity
        }
    }

    struct Errors {
        let invalid: ProviderFetchClassifiedError
        let unavailable: ProviderFetchClassifiedError
    }

    static func make(_ input: Input, now: Date, errors: Errors) throws -> UsageSnapshot {
        guard input.updatedAt <= now, input.usedPercent.isFinite, (0...100).contains(input.usedPercent) else {
            throw errors.invalid
        }
        var minutes: Int?
        if let resetsAt = input.resetsAt {
            guard resetsAt > now else { throw errors.unavailable }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            if let start = calendar.date(byAdding: .month, value: -1, to: resetsAt) {
                minutes = Int(resetsAt.timeIntervalSince(start) / 60)
            }
        }
        let primary = RateWindow(
            usedPercent: input.usedPercent,
            windowMinutes: minutes,
            resetsAt: input.resetsAt,
            resetDescription: nil,
            title: "Monthly allowance")
        return UsageSnapshot(
            primary: primary,
            secondary: nil,
            updatedAt: input.updatedAt,
            identity: input.identity,
            dataConfidence: .exact)
    }

    static func resolveBinary(
        name: String,
        overrideKey: String,
        wellKnownPaths: [String],
        in environment: [String: String]) -> String?
    {
        let home = environment["HOME"] ?? NSHomeDirectory()
        if TestProcessSafety.isRunning || environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1" {
            // Tests must never discover an installed binary through the ambient login shell.
            guard home != NSHomeDirectory(), home.hasPrefix("/"), home != "/" else { return nil }
            if let override = environment[overrideKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
               override == home || override.hasPrefix(home + "/"),
               FileManager.default.isExecutableProgram(atPath: override)
            {
                return override
            }
            let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            return BinaryLocator.find(
                name,
                in: paths.filter { $0 == home || $0.hasPrefix(home + "/") },
                fileManager: .default)
        }
        return BinaryLocator.resolveBinary(
            name: name,
            overrideKey: overrideKey,
            env: environment,
            loginPATH: LoginShellPathCache.shared.current,
            commandV: ShellCommandLocator.commandV,
            aliasResolver: ShellCommandLocator.resolveAlias,
            wellKnownPaths: wellKnownPaths,
            fileManager: .default,
            home: home)
    }
}

struct GoogleAIUltraCLIFetchStrategy: ProviderFetchStrategy {
    let id = "googleaiultra.cli"
    let kind = ProviderFetchKind.cli

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        // Skip Hermes when only OMP is installed; keep it available when neither is installed to show setup guidance.
        Self.hermes(in: context.env) != nil || GoogleAIUltraOMPCLIFetchStrategy.omp(in: context.env) == nil
    }

    func shouldFallback(on _: Error, context: ProviderFetchContext) -> Bool {
        GoogleAIUltraOMPCLIFetchStrategy.omp(in: context.env) != nil
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        let data: Data
        do {
            data = try await CLIUsageCommand.run(
                binary: Self.hermes(in: context.env),
                arguments: ["usage", "--provider", "google-ai-ultra", "--json"],
                environment: context.env,
                label: "hermes-usage")
        } catch let error as SubprocessRunnerError {
            switch error {
            case .binaryNotFound:
                throw ProviderFetchClassifiedError(
                    kind: .providerUnavailable,
                    message: "Hermes or OMP CLI not found. Install Hermes Agent or OMP and sign in.")
            case let .nonZeroExit(_, stderr) where CLIUsageCommand.requiresSignIn(stderr):
                throw Self.signedOut
            case .timedOut:
                throw ProviderFetchClassifiedError(kind: .providerUnavailable, message: "Hermes usage timed out.")
            case .outputTooLarge:
                throw Self.invalid
            case .launchFailed, .nonZeroExit:
                throw Self.unavailable
            }
        }
        let usage = try Self.parse(data)
        return self.makeResult(usage: usage, sourceLabel: "Hermes CLI", observedAt: usage.updatedAt)
    }

    static func hermes(in environment: [String: String]) -> String? {
        let home = environment["HOME"] ?? NSHomeDirectory()
        return GoogleAIUltraAllowanceSnapshot.resolveBinary(
            name: "hermes",
            overrideKey: "HERMES_CLI_PATH",
            wellKnownPaths: ["\(home)/.local/bin/hermes", "/opt/homebrew/bin/hermes", "/usr/local/bin/hermes"],
            in: environment)
    }

    private static let signedOut = ProviderFetchClassifiedError(
        kind: .authenticationExpired, message: "Sign in to Google AI Ultra in Hermes Agent, then refresh.")
    private static let unavailable = ProviderFetchClassifiedError(
        kind: .providerUnavailable,
        message: "Hermes usage unavailable. Check your Google AI Ultra sign-in and update the Hermes Google plugin.")
    private static let invalid = ProviderFetchClassifiedError(
        kind: .parseFailure, message: "Invalid Hermes usage report.")

    private struct Report: Decodable {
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

    static func parse(_ data: Data, now: Date = Date()) throws -> UsageSnapshot {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let report = try? decoder.decode(Report.self, from: data) else { throw Self.invalid }
        if let reason = report.error ?? report.unavailableReason {
            throw CLIUsageCommand.requiresSignIn(reason) ? Self.signedOut : Self.unavailable
        }
        guard report.provider == "google-ai-ultra", report.source == "google",
              let capturedAt = ISO8601DateParser.parse(report.fetchedAt),
              let monthly = report.windows?.filter({ $0.label == "Monthly allowance" }), monthly.count == 1,
              let used = monthly[0].usedPercent
        else { throw Self.invalid }

        var reset: Date?
        if let raw = monthly[0].resetsAt {
            guard let date = ISO8601DateParser.parse(raw) else { throw Self.invalid }
            reset = date
        }
        return try GoogleAIUltraAllowanceSnapshot.make(
            .init(usedPercent: used, resetsAt: reset, updatedAt: capturedAt),
            now: now,
            errors: .init(invalid: Self.invalid, unavailable: Self.unavailable))
    }
}

struct GoogleAIUltraOMPCLIFetchStrategy: ProviderFetchStrategy {
    let id = "googleaiultra.omp"
    let kind = ProviderFetchKind.cli

    private static let maxDiscoveredProfiles = 16

    func isAvailable(_ context: ProviderFetchContext) async -> Bool {
        Self.omp(in: context.env) != nil || GoogleAIUltraProviderDescriptor.hasValue(context.env["OMP_CLI_PATH"])
    }

    func fetch(_ context: ProviderFetchContext) async throws -> ProviderFetchResult {
        guard let binary = Self.omp(in: context.env) else {
            throw ProviderFetchClassifiedError(
                kind: .providerUnavailable,
                message: "OMP CLI not found. Install OMP and sign in to Google AI Ultra.")
        }

        let explicitProfile = context.env["OMP_PROFILE"] ?? context.env["PI_PROFILE"]
        if let explicitProfile, !explicitProfile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            switch OMPSessionRootResolver.normalizedProfile(explicitProfile) {
            case .invalid:
                throw ProviderFetchClassifiedError(
                    kind: .providerUnavailable,
                    message: "Invalid OMP profile name.")
            case .default:
                let usage = try await self.runOMP(binary: binary, profile: nil, environment: context.env)
                return self.makeResult(usage: usage, sourceLabel: "OMP CLI", observedAt: usage.updatedAt)
            case let .named(profile):
                let usage = try await self.runOMP(binary: binary, profile: profile, environment: context.env)
                return self.makeResult(usage: usage, sourceLabel: "OMP CLI", observedAt: usage.updatedAt)
            }
        }

        var candidateProfiles: [String?] = [nil]
        let hasCustomAgentDir = !(context.env["PI_CODING_AGENT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if !hasCustomAgentDir {
            candidateProfiles.append(contentsOf: Self.discoveredProfiles(in: context.env).map(Optional.some))
        }

        var bestError: ProviderFetchClassifiedError?
        for profile in candidateProfiles {
            try Task.checkCancellation()
            do {
                let usage = try await self.runOMP(binary: binary, profile: profile, environment: context.env)
                return self.makeResult(usage: usage, sourceLabel: "OMP CLI", observedAt: usage.updatedAt)
            } catch let error as FatalRunError {
                throw error.classified
            } catch let error as ProviderFetchClassifiedError {
                let shouldReplace = bestError == nil ||
                    (bestError?.kind == .authenticationExpired && error.kind != .authenticationExpired)
                if shouldReplace {
                    bestError = error
                }
            }
        }

        throw bestError ?? Self.signedOut
    }

    private struct FatalRunError: Error {
        let classified: ProviderFetchClassifiedError
    }

    private func runOMP(
        binary: String,
        profile: String?,
        environment: [String: String]) async throws -> UsageSnapshot
    {
        var arguments: [String] = []
        if let profile {
            arguments.append(contentsOf: ["--profile", profile])
        }
        arguments.append(contentsOf: ["usage", "--provider", "google-ai-ultra", "--json", "--no-extensions"])

        let data: Data
        do {
            data = try await CLIUsageCommand.run(
                binary: binary,
                arguments: arguments,
                environment: environment,
                label: "omp-usage")
        } catch let error as SubprocessRunnerError {
            switch error {
            case .binaryNotFound:
                throw FatalRunError(classified: ProviderFetchClassifiedError(
                    kind: .providerUnavailable,
                    message: "OMP CLI not found. Install OMP and sign in to Google AI Ultra."))
            case let .nonZeroExit(_, stderr) where CLIUsageCommand.requiresSignIn(stderr):
                throw Self.signedOut
            case .timedOut:
                throw FatalRunError(classified: Self.timedOut)
            case .outputTooLarge:
                throw Self.invalid
            case .launchFailed:
                throw FatalRunError(classified: Self.unavailable)
            case .nonZeroExit:
                throw Self.unavailable
            }
        }
        return try Self.parse(data)
    }

    static func omp(in environment: [String: String]) -> String? {
        let home = environment["HOME"] ?? NSHomeDirectory()
        return GoogleAIUltraAllowanceSnapshot.resolveBinary(
            name: "omp",
            overrideKey: "OMP_CLI_PATH",
            wellKnownPaths: [
                "\(home)/.bun/bin/omp",
                "\(home)/.local/bin/omp",
                "/opt/homebrew/bin/omp",
                "/usr/local/bin/omp",
            ],
            in: environment)
    }

    static func discoveredProfiles(
        in environment: [String: String],
        fileManager: FileManager = .default) -> [String]
    {
        let roots = OMPSessionRootResolver.profileDiscoveryDirectories(environment: environment, baseDirectory: nil)
        var profiles = Set<String>()
        for root in roots {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles])
            else { continue }
            for entry in entries {
                guard case let .named(name) = OMPSessionRootResolver.normalizedProfile(entry.lastPathComponent) else {
                    continue
                }
                let hasAgentDB = fileManager.fileExists(
                    atPath: entry.appendingPathComponent("agent", isDirectory: true)
                        .appendingPathComponent("agent.db").path) ||
                    fileManager.fileExists(atPath: entry.appendingPathComponent("agent.db").path)
                if hasAgentDB {
                    profiles.insert(name)
                }
            }
        }
        return Array(profiles.sorted().prefix(Self.maxDiscoveredProfiles))
    }

    private static let signedOut = ProviderFetchClassifiedError(
        kind: .authenticationExpired, message: "Sign in to Google AI Ultra in OMP, then refresh.")
    private static let timedOut = ProviderFetchClassifiedError(
        kind: .providerUnavailable, message: "OMP usage timed out.")
    private static let unavailable = ProviderFetchClassifiedError(
        kind: .providerUnavailable,
        message: "OMP usage unavailable. Check your Google AI Ultra sign-in and update OMP.")
    private static let invalid = ProviderFetchClassifiedError(
        kind: .parseFailure, message: "Invalid OMP usage report.")

    private struct Envelope: Decodable {
        struct Report: Decodable {
            struct Limit: Decodable {
                struct Window: Decodable {
                    let id: String?
                    let label: String?
                    let resetsAt: Double?
                }

                struct Amount: Decodable {
                    let used: Double?
                    let usedFraction: Double?
                    let unit: String?
                }

                let id: String?
                let label: String?
                let window: Window?
                let amount: Amount?
            }

            struct Metadata: Decodable {
                let accountId: String?
                let email: String?
            }

            let provider: String?
            let fetchedAt: Double?
            let limits: [Limit]?
            let metadata: Metadata?
        }

        struct AccountEntry: Decodable {
            let provider: String?
        }

        let reports: [Report]?
        let accountsWithoutUsage: [AccountEntry]?
        let disabledCredentials: [AccountEntry]?
        let error: String?
    }

    static func parse(_ data: Data, now: Date = Date()) throws -> UsageSnapshot {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { throw self.invalid }
        if let reason = envelope.error {
            throw CLIUsageCommand.requiresSignIn(reason) ? Self.signedOut : Self.unavailable
        }
        guard let reports = envelope.reports else { throw Self.invalid }
        if reports.isEmpty {
            let hasDisabled = envelope.disabledCredentials?.contains {
                $0.provider == nil || $0.provider == "google-ai-ultra"
            } ?? false
            if hasDisabled { throw Self.signedOut }
            let hasAccountWithoutUsage = envelope.accountsWithoutUsage?.contains {
                $0.provider == nil || $0.provider == "google-ai-ultra"
            } ?? false
            throw hasAccountWithoutUsage ? Self.unavailable : Self.signedOut
        }
        guard reports.allSatisfy({ $0.provider == "google-ai-ultra" }),
              let report = reports.first,
              let fetchedAtMs = report.fetchedAt, fetchedAtMs.isFinite, fetchedAtMs > 0
        else { throw Self.invalid }

        let capturedAt = Date(timeIntervalSince1970: fetchedAtMs / 1000)
        guard let monthly = report.limits?.filter({ $0.id == "monthly" || $0.label == "Monthly allowance" }),
              monthly.count == 1
        else { throw Self.invalid }

        let limit = monthly[0]
        let used: Double
        if limit.amount?.unit == "percent", let rawUsed = limit.amount?.used {
            used = rawUsed
        } else if let fraction = limit.amount?.usedFraction, fraction.isFinite, (0...1).contains(fraction) {
            used = fraction * 100
        } else {
            throw Self.invalid
        }

        var reset: Date?
        if let resetsAtMs = limit.window?.resetsAt {
            guard resetsAtMs.isFinite, resetsAtMs > 0 else { throw Self.invalid }
            reset = Date(timeIntervalSince1970: resetsAtMs / 1000)
        }

        let email = report.metadata?.email?.trimmingCharacters(in: .whitespacesAndNewlines)
        let accountID = report.metadata?.accountId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEmail = (email?.isEmpty == false) ? email : nil
        let normalizedAccountID = (accountID?.isEmpty == false) ? accountID : nil
        let identity: ProviderIdentitySnapshot? = if normalizedEmail != nil || normalizedAccountID != nil {
            ProviderIdentitySnapshot(
                providerID: .googleaiultra,
                accountEmail: normalizedEmail,
                accountOrganization: nil,
                loginMethod: nil,
                accountID: normalizedAccountID)
        } else {
            nil
        }

        return try GoogleAIUltraAllowanceSnapshot.make(
            .init(usedPercent: used, resetsAt: reset, updatedAt: capturedAt, identity: identity),
            now: now,
            errors: .init(invalid: Self.invalid, unavailable: Self.unavailable))
    }
}
