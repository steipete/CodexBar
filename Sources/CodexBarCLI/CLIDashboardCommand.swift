#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import CodexBarCore
import Commander
import Foundation

struct DashboardOptions: CommanderParsable {
    @Flag(names: [.short("v"), .long("verbose")], help: "Enable verbose logging")
    var verbose: Bool = false

    @Flag(name: .long("json-output"), help: "Emit machine-readable logs")
    var jsonOutput: Bool = false

    @Option(name: .long("log-level"), help: "Set log level (trace|verbose|debug|info|warning|error|critical)")
    var logLevel: String?

    @Flag(name: .long("pretty"), help: "Pretty-print JSON output")
    var pretty: Bool = false

    @Flag(name: .long("no-cost"), help: UsageFormatter.localized("Skip cost refresh"))
    var noCost: Bool = false

    @Option(
        name: .long("timeout"),
        help: "Overall fetch timeout in seconds, 0...86400 (default 30; 0 disables)")
    var timeout: Double?

    @Option(
        name: .long("identity"),
        help: "Account identity detail: full (default) or redacted. Use redacted when the snapshot may leave a " +
            "trusted, private surface.")
    var identity: String?

    @Option(
        name: .long("output"),
        help: "Write the snapshot atomically to this file (0644) instead of stdout. " +
            "The parent directory must already exist; it is not created.")
    var output: String?
}

struct DashboardSnapshotResult {
    let payload: DashboardSnapshotPayload
    let usageCacheKeys: [String?]
}

/// Collects the stable dashboard-v1 payload independently of its transport.
/// The CLI command encodes it directly while `codexbar serve` wraps it in the
/// existing authenticated HTTP cache.
struct DashboardSnapshotProducer: Sendable {
    let collectUsage: @Sendable ([UsageProvider]) async throws -> UsageCommandOutput
    let collectCost: @Sendable ([UsageProvider], CodexBarConfig) async -> [CostPayload]
    let now: @Sendable () -> Date
    var collectAccounts: @Sendable (CodexBarConfig, UsageProvider) async -> DashboardAccountsInput? = { _, _ in nil }
    var weeklyWorkDays: @Sendable () -> Int? = { nil }
    var usageBarsShowUsed: @Sendable () -> Bool = { false }
    var allAccounts = false

    func collect(
        config: CodexBarConfig,
        refreshInterval: TimeInterval,
        codexBarVersion: String?,
        identityMode: DashboardIdentityMode? = nil,
        providers requestedProviders: [UsageProvider]? = nil,
        includeCost: Bool = true) async throws -> DashboardSnapshotResult
    {
        let selection = requestedProviders.map(ProviderSelection.custom) ?? CodexBarCLI.defaultProviderSelection(
            enabled: config.enabledProviders().compactMap(\.firstPartyProvider))
        let usageOutput = try await self.collectUsage(selection.asList)
        let costPayloads: [CostPayload] = if includeCost {
            await self.collectCost(CodexBarCLI.costProviders(from: selection), config)
        } else {
            []
        }
        var accountCollections: [UsageProvider: DashboardAccountsInput] = [:]
        for provider in selection.asList {
            if let collection = await self.collectAccounts(config, provider) {
                accountCollections[provider] = DashboardAccountsInput(
                    accounts: collection.accounts,
                    adapterError: collection.adapterError,
                    weeklyWorkDays: self.weeklyWorkDays())
            }
        }
        let generatedAt = self.now()

        let payload = DashboardSnapshotBuilder.makeSnapshot(
            usagePayloads: usageOutput.payload,
            costPayloads: costPayloads,
            config: config,
            identityMode: identityMode ?? (self.allAccounts ? .none : .full),
            generatedAt: generatedAt,
            refreshInterval: refreshInterval,
            codexBarVersion: codexBarVersion,
            accountCollections: accountCollections,
            usageBarsShowUsed: self.usageBarsShowUsed(),
            allAccounts: self.allAccounts)
        return DashboardSnapshotResult(
            payload: payload,
            usageCacheKeys: DashboardSnapshotBuilder.selectedPayloads(
                usageOutput.payload, allAccounts: self.allAccounts).map(\.cacheAccountKey))
    }

    static func live(context: DashboardSnapshotContext) -> Self {
        Self(
            collectUsage: { providers in
                try await CodexBarCLI.serveUsageOutput(
                    selection: .custom(providers),
                    context: context.usage,
                    collectsDashboardAccounts: true)
            },
            collectCost: { providers, config in
                let costFetcher = CostUsageFetcher(calendar: context.costCollection.calendar)
                let piSessionProcessContexts = await CodexBarCLI.piSessionProcessContextsForCost(
                    providers: providers,
                    includePiSessions: true)
                return await CodexBarCLI.collectConfiguredCostPayloads(
                    providers: providers,
                    config: config,
                    context: context.costCollection)
                { provider, cursorCookieHeaderOverride in
                    do {
                        let snapshot = try await costFetcher.loadTokenSnapshot(
                            provider: provider,
                            antigravityAdditionalProfileHomes:
                            config.providerConfig(for: provider.instanceID)?.antigravityAdditionalProfileHomes ?? [],
                            now: context.costCollection.snapshotDate,
                            forceRefresh: false,
                            historyDays: context.costCollection.period.days(
                                now: context.costCollection.snapshotDate, calendar: context.costCollection.calendar),
                            cursorCookieHeaderOverride: cursorCookieHeaderOverride,
                            refreshPricingInBackground: context.costRefreshesPricingInBackground,
                            includePiSessions: CodexBarCLI.costIncludePiSessions(
                                provider: provider,
                                selectedProviders: providers,
                                groupBy: .none,
                                format: .json,
                                includePiSessions: true),
                            piSessionProcessContexts: piSessionProcessContexts).reporting(context.costCollection.period)
                        return CodexBarCLI.makeCostPayload(
                            provider: provider,
                            snapshot: snapshot,
                            error: nil,
                            calendar: context.costCollection.calendar)
                    } catch {
                        return CodexBarCLI.makeCostPayload(provider: provider, snapshot: nil, error: error)
                    }
                }
            },
            now: { Date() },
            collectAccounts: { config, provider in
                // Provider-specific by design: Codex projects saved metadata; Claude uses its opt-in adapter.
                if provider == .codex {
                    return context.usage.includeAllAccounts ? nil : DashboardManagedCodexAccounts
                        .collect(config: config)
                }
                // Provider-specific by design: Claude uses its opt-in subprocess adapter.
                guard provider == .claude, CodexBarCLI.dashboardClaudeSwapIsEligible(config: config) else { return nil }
                let path = config.providerConfig(for: .claude)?.sanitizedClaudeSwapExecutablePath ?? ""
                let source = config.providerConfig(for: .claude)?.resolvedClaudeSwapSource ?? .claudeSwap
                let timeout = min(
                    ClaudeSwapAccountReader.defaultTimeout,
                    context.usage.providerTimeout ?? ClaudeSwapAccountReader.defaultTimeout)
                do {
                    let list = try await ClaudeSwapAccountReader.readAccountList(
                        executablePath: path,
                        source: source,
                        timeout: timeout)
                    let accounts = ClaudeSwapAccountProjection.accountSnapshots(
                        from: list,
                        source: source,
                        previousAccounts: ClaudeSwapRetainedUsageStore.load())
                    ClaudeSwapRetainedUsageStore.save(accounts)
                    return DashboardAccountsInput(
                        accounts: accounts,
                        adapterError: nil,
                        weeklyWorkDays: nil)
                } catch {
                    let diagnostic = CLIClaudeSwapText.sanitizeDiagnostic(error.localizedDescription)
                    return DashboardAccountsInput(
                        accounts: nil,
                        adapterError: diagnostic.isEmpty ? "\(source.label) list failed." : diagnostic,
                        weeklyWorkDays: nil)
                }
            },
            weeklyWorkDays: { CodexBarCLI.weeklyProgressWorkDaysFromDefaults() },
            usageBarsShowUsed: { CodexBarCLI.usageBarsShowUsedFromDefaults() },
            allAccounts: context.usage.includeAllAccounts)
    }
}

extension CodexBarCLI {
    static let dashboardCostRefreshesPricingInBackground = false

    /// Dashboard-only claude-swap eligibility: Claude enabled and the integration switched on.
    /// (Cards have their own eligibility in CLIClaudeSwapCards; serve /usage stays untouched.)
    static func dashboardClaudeSwapIsEligible(config: CodexBarConfig) -> Bool {
        // Provider-specific by design: only enabled Claude rows can expose claude-swap accounts.
        config.enabledProviders().compactMap(\.firstPartyProvider).contains(.claude)
            && config.providerConfig(for: .claude)?.claudeSwapEnabled == true
    }

    static func runDashboard(_ values: ParsedValues) async {
        guard let timeout = decodeDashboardTimeout(from: values) else {
            exit(
                code: .failure,
                message: "--timeout must be a finite number of seconds from 0 through 86400.",
                kind: .args)
        }
        guard let identityMode = decodeDashboardIdentityMode(from: values) else {
            exit(
                code: .failure,
                message: "--identity must be redacted or full.",
                kind: .args)
        }
        guard let outputDestination = decodeDashboardOutputDestination(from: values) else {
            exit(
                code: .failure,
                message: "--output requires a non-empty file path.",
                kind: .args)
        }

        let configSnapshot: CLIServeConfigSnapshot
        do {
            configSnapshot = try Self.loadServeConfigSnapshot()
        } catch {
            Self.exit(code: .failure, message: error.localizedDescription, kind: .config)
        }

        let providerOperations = CLIServeOperationCoordinator<UsageCommandOutput>()
        let costOperations = CLIServeOperationCoordinator<CostPayload>()
        let signalMonitor = CLITerminationSignalMonitor { signalNumber in
            CLITerminationSignalMonitor.terminateActiveHelpersAndReraise(signalNumber)
        }
        defer { signalMonitor.cancel() }

        let startedAt = ContinuousClock().now
        let providerTimeout = Self.serveProviderTimeout(requestTimeout: timeout)
        let context = DashboardSnapshotContext(
            config: configSnapshot.config,
            usage: ServeUsageContext(
                config: configSnapshot.config,
                configFingerprint: configSnapshot.cacheToken,
                refreshInterval: 0,
                providerTimeout: providerTimeout,
                providerDeadline: Self.serveProviderDeadline(
                    startedAt: startedAt,
                    requestTimeout: timeout),
                providerOperations: providerOperations,
                includeAllCodexAccounts: false,
                persistCLISessions: false),
            costCollection: ServeCostCollectionContext(
                configFingerprint: configSnapshot.cacheToken,
                providerTimeout: providerTimeout,
                requestDeadline: Self.serveRequestDeadline(
                    startedAt: startedAt,
                    requestTimeout: timeout),
                now: { ContinuousClock().now },
                providerOperations: costOperations),
            costRefreshesPricingInBackground: Self.dashboardCostRefreshesPricingInBackground,
            codexBarVersion: Self.currentVersion())

        let result: DashboardSnapshotResult
        do {
            result = try await DashboardSnapshotProducer.live(context: context).collect(
                config: context.config,
                refreshInterval: context.usage.refreshInterval,
                codexBarVersion: context.codexBarVersion,
                identityMode: identityMode,
                includeCost: !values.flags.contains("noCost"))
        } catch {
            await Self.shutdownDashboardRuntime(
                providerOperations: providerOperations,
                costOperations: costOperations)
            Self.exit(code: .failure, message: error.localizedDescription)
        }

        await Self.shutdownDashboardRuntime(
            providerOperations: providerOperations,
            costOperations: costOperations)

        guard let json = Self.encodeJSON(result.payload, pretty: values.flags.contains("pretty")) else {
            Self.exit(code: .failure, message: "Could not encode dashboard snapshot.")
        }
        switch outputDestination {
        case .stdout:
            print(json)
        case let .file(path):
            do {
                // Match stdout shape: the published document ends with a newline.
                try Self.writeDashboardSnapshotAtomically(Data((json + "\n").utf8), toPath: path)
            } catch {
                Self.exit(code: .failure, message: error.localizedDescription)
            }
        }
    }

    enum DashboardOutputDestination: Equatable {
        case stdout
        case file(String)
    }

    /// `nil` means the flag was given with an empty path (an args error);
    /// an absent flag keeps the historical stdout behavior.
    static func decodeDashboardOutputDestination(from values: ParsedValues) -> DashboardOutputDestination? {
        guard let raw = values.options["output"]?.last else { return .stdout }
        guard !raw.isEmpty else { return nil }
        return .file(raw)
    }

    /// Atomically publish the snapshot: stage a temp file in the destination
    /// directory, fsync, then `rename(2)` over the target so readers (e.g. a
    /// static webroot) never observe a partial document. The file is world-
    /// readable (`0644`) — dashboard snapshots are meant to be served. The
    /// parent directory must already exist; it is deliberately not created.
    static func writeDashboardSnapshotAtomically(_ data: Data, toPath path: String) throws {
        let url = URL(fileURLWithPath: path)
        let directory = url.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(ENOENT),
                userInfo: [
                    NSFilePathErrorKey: path,
                    NSLocalizedDescriptionKey:
                        "--output directory does not exist: \(directory.path) (parent directories are not created)",
                ])
        }

        let staged = directory.appendingPathComponent(
            ".\(url.lastPathComponent).codexbar-dashboard-\(UUID().uuidString)", isDirectory: false)
        let descriptor = staged.path.withCString {
            open($0, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o644))
        }
        guard descriptor >= 0 else { throw Self.dashboardOutputPOSIXError(errno, path: staged.path) }

        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var handleOpen = true
        do {
            // Force 0644 even if umask narrowed the O_CREAT mode.
            guard fchmod(descriptor, mode_t(0o644)) == 0 else {
                throw Self.dashboardOutputPOSIXError(errno, path: staged.path)
            }
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            handleOpen = false

            let renamed = staged.path.withCString { src in
                url.path.withCString { dst in rename(src, dst) }
            }
            guard renamed == 0 else { throw Self.dashboardOutputPOSIXError(errno, path: url.path) }
        } catch {
            if handleOpen { try? handle.close() }
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    private static func dashboardOutputPOSIXError(_ code: Int32, path: String) -> Error {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [
                NSFilePathErrorKey: path,
                NSLocalizedDescriptionKey: "Could not write --output file \(path): \(String(cString: strerror(code)))",
            ])
    }

    /// One-shot snapshots retain their full default; the flag accepts full or redacted identity.
    static func decodeDashboardIdentityMode(from values: ParsedValues) -> DashboardIdentityMode? {
        guard let raw = values.options["identity"]?.last else { return .full }
        switch raw.lowercased() {
        case DashboardIdentityMode.redacted.rawValue:
            return .redacted
        case DashboardIdentityMode.full.rawValue:
            return .full
        default:
            return nil
        }
    }

    /// True when the caller passed `--identity` explicitly. `serve` uses this to tell an
    /// explicit choice apart from the absent flag, which follows the app's privacy setting.
    static func dashboardIdentityFlagPresent(in values: ParsedValues) -> Bool {
        values.options["identity"]?.last != nil
    }

    /// Identity detail for one dashboard snapshot request. An explicit `--identity` wins,
    /// so a scripted client keeps the mode it asked for. Expanded snapshots are private
    /// without the flag; ordinary snapshots still follow the app privacy setting.
    static func resolveDashboardIdentityMode(
        configured: DashboardIdentityMode?,
        hidesPersonalInfo: Bool,
        allAccounts: Bool = false) -> DashboardIdentityMode
    {
        if let configured {
            return configured
        }
        if allAccounts { return .none }
        return hidesPersonalInfo ? .redacted : .full
    }

    static func decodeDashboardTimeout(from values: ParsedValues) -> TimeInterval? {
        let raw = values.options["timeout"]?.last ?? String(Int(Self.defaultServeRequestTimeout))
        guard let timeout = TimeInterval(raw),
              timeout.isFinite,
              timeout >= 0,
              timeout <= 86400
        else {
            return nil
        }
        return timeout
    }

    private static func shutdownDashboardRuntime(
        providerOperations: CLIServeOperationCoordinator<UsageCommandOutput>,
        costOperations: CLIServeOperationCoordinator<CostPayload>) async
    {
        await providerOperations.shutdown()
        await costOperations.shutdown()
        await ProviderCLISessionLifecycle.shutdownPersistentSessions()
        TTYCommandRunner.terminateActiveProcessesForAppShutdown()
    }
}
