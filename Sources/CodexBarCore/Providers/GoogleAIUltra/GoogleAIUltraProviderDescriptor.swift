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
            pipeline: ProviderFetchPipeline(resolveStrategies: { _ in [GoogleAIUltraCLIFetchStrategy()] })),
        cli: ProviderCLIConfig(name: "googleaiultra", aliases: ["google-ai-ultra", "ai-ultra"], versionDetector: nil))
}

struct GoogleAIUltraCLIFetchStrategy: ProviderFetchStrategy {
    let id = "googleaiultra.cli"
    let kind = ProviderFetchKind.cli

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
                    kind: .providerUnavailable, message: "Hermes CLI not found. Install Hermes Agent and sign in.")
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

    private static func hermes(in environment: [String: String]) -> String? {
        let home = environment["HOME"] ?? NSHomeDirectory()
        if TestProcessSafety.isRunning || environment[ProviderSessionStoreFile.isolationEnvironmentKey] == "1" {
            // Tests must never discover an installed Hermes through the ambient login shell.
            guard home != NSHomeDirectory(), home.hasPrefix("/"), home != "/" else { return nil }
            let paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            return BinaryLocator.find(
                "hermes",
                in: paths.filter { $0 == home || $0.hasPrefix(home + "/") },
                fileManager: .default)
        }
        return BinaryLocator.resolveBinary(
            name: "hermes",
            overrideKey: "HERMES_CLI_PATH",
            env: environment,
            loginPATH: LoginShellPathCache.shared.current,
            commandV: ShellCommandLocator.commandV,
            aliasResolver: ShellCommandLocator.resolveAlias,
            wellKnownPaths: ["\(home)/.local/bin/hermes", "/opt/homebrew/bin/hermes", "/usr/local/bin/hermes"],
            fileManager: .default,
            home: home)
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
              let capturedAt = ISO8601DateParser.parse(report.fetchedAt), capturedAt <= now,
              let monthly = report.windows?.filter({ $0.label == "Monthly allowance" }), monthly.count == 1,
              let used = monthly[0].usedPercent, (0...100).contains(used)
        else { throw Self.invalid }

        var reset: Date?
        var minutes: Int?
        if let raw = monthly[0].resetsAt {
            guard let date = ISO8601DateParser.parse(raw) else { throw Self.invalid }
            guard date > now else { throw Self.unavailable }
            reset = date
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            if let start = calendar.date(byAdding: .month, value: -1, to: date) {
                minutes = Int(date.timeIntervalSince(start) / 60)
            }
        }
        let primary = RateWindow(
            usedPercent: used,
            windowMinutes: minutes,
            resetsAt: reset,
            resetDescription: nil,
            title: "Monthly allowance")
        return UsageSnapshot(primary: primary, secondary: nil, updatedAt: capturedAt, dataConfidence: .exact)
    }
}
